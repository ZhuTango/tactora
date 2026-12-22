import CryptoKit
import Foundation
import Security

/// Shared by the running app and the independent installer. Never execute a
/// program from the archive to decide whether to trust it.
enum UpdatePackage {
    private static let identifier = "local.tango.macbglive"
    private static let appName = "方寸.app"
    private static let files = FileManager.default
    private static let helpers = [
        "TactoraFanHelper": "fan-helper", "TactoraKeyboardHelper": "keyboard-helper",
        "TactoraUpdater": "TactoraUpdater", "TactoraProxyTunHelper": "proxy-tun",
        "TactoraProxyRunner": "TactoraProxyRunner", "TactoraProxyGuard": "TactoraProxyGuard",
        "mihomo": "mihomo"
    ]

    private enum Failure: String, LocalizedError {
        case archive = "安装包格式或内容异常，请重新下载。"
        case checksum = "安装包 SHA-256 校验失败，请重新下载。"
        case version = "安装包与目标版本不符，或构建号没有更新。"
        case incompatible = "安装包不支持当前 Mac 或 macOS 版本。"
        case identity = "方寸或其辅助程序的签名无效，或与当前版本不匹配。"
        var errorDescription: String? { rawValue }
    }

    static func prepare(archive: URL, sha256: String, installed: URL, stage: URL,
                        version: String, build: Int?) throws -> URL {
        let scratch = stage.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }

        // Use a private snapshot so a local source cannot change between the
        // digest check, archive inspection and extraction.
        let zip = scratch.appendingPathComponent("update.zip")
        try files.copyItem(at: archive, to: zip)
        let values = try zip.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, (4...512 * 1024 * 1024).contains(size)
        else { throw Failure.archive }
        let bytes = try Data(contentsOf: zip, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256.lowercased() else { throw Failure.checksum }
        guard bytes.starts(with: [0x50, 0x4b, 3, 4]) else { throw Failure.archive }
        try extract(zip, in: scratch)
        let unpacked = scratch.appendingPathComponent(appName, isDirectory: true)
        try validate(installed: installed, candidate: unpacked, version: version, build: build)
        let candidate = stage.appendingPathComponent(appName, isDirectory: true)
        try files.moveItem(at: unpacked, to: candidate)
        return candidate
    }

    private static func extract(_ zip: URL, in directory: URL) throws {
        // macOS bsdtar enforces its own traversal and symlink checks. Also
        // reject links and unexpected roots before writing any archive entry.
        func tar(_ options: [String]) throws -> String {
            let task = Process(), pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            task.arguments = options
            task.environment = ["LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            try task.run()
            defer { if task.isRunning { task.terminate() } }
            var data = Data()
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                data.append(chunk)
                guard data.count < 4 * 1024 * 1024 else { throw Failure.archive }
            }
            task.waitUntilExit()
            guard task.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else { throw Failure.archive }
            return output
        }
        let listing = try tar(["-tvf", zip.path, "--numeric-owner"])
        var remaining = 1024 * 1024 * 1024
        for entry in listing.split(separator: "\n") {
            // mode, links, uid, gid, bytes, month, day, time/year, path
            let fields = entry.split(separator: " ", maxSplits: 8)
            guard fields.count == 9, entry.first == "-" || entry.first == "d",
                  let size = Int(fields[4]), (0...remaining).contains(size),
                  fields[8].hasPrefix(appName + "/"), !fields[8].contains("\\"),
                  !fields[8].split(separator: "/").contains("..") else { throw Failure.archive }
            remaining -= size
        }
        _ = try tar(["-xkf", zip.path, "--no-same-owner", "--no-same-permissions", "--no-acls",
                     "--no-xattrs", "--no-fflags", "--no-mac-metadata", "--exclude=._*", "-C", directory.path, appName])
    }

    static func validate(installed: URL, candidate: URL, version: String, build: Int?) throws {
        let old = try signature(installed, identifier)
        let new = try signature(candidate, identifier, matching: old)
        let current = try info(installed), next = try info(candidate)
        guard next.version == version, next.build > current.build, build == nil || next.build == build,
              try !components(next.version).lexicographicallyPrecedes(components(current.version))
        else { throw Failure.version }
        try checkArchitecture(candidate.appendingPathComponent("Contents/MacOS/Tactora"))
        for (name, suffix) in helpers {
            let path = "Contents/MacOS/" + name, id = identifier + "." + suffix
            let previous = installed.appendingPathComponent(path)
            let replacement = candidate.appendingPathComponent(path)
            let original = files.fileExists(atPath: previous.path) ? try signature(previous, id) : nil
            let helper = try signature(replacement, id, matching: original)
            guard helper.leaf == new.leaf else { throw Failure.identity }
            try checkArchitecture(replacement)
        }
    }

    private static func components(_ version: String, system: Bool = false) throws -> [UInt] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (system ? 1...3 : 3...3).contains(parts.count) else { throw Failure.version }
        return try parts.map {
            guard $0.allSatisfy({ $0.isASCII && $0.isNumber }), let number = UInt($0) else { throw Failure.version }
            return number
        }
    }

    private static func info(_ app: URL) throws -> (version: String, build: Int) {
        // Avoid Bundle's process-wide cache during an atomic replacement.
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier, info["CFBundleExecutable"] as? String == "Tactora",
              let version = info["CFBundleShortVersionString"] as? String,
              let value = info["CFBundleVersion"] as? String, let build = Int(value), build > 0
        else { throw Failure.version }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let host = [UInt(os.majorVersion), UInt(os.minorVersion), UInt(os.patchVersion)]
        guard let minimum = info["LSMinimumSystemVersion"] as? String,
              try !host.lexicographicallyPrecedes(components(minimum, system: true)) else { throw Failure.incompatible }
        return (version, build)
    }

    private static func checkArchitecture(_ executable: URL) throws {
        #if arch(arm64)
        let cpu = CPU_TYPE_ARM64
        #else
        let cpu = CPU_TYPE_X86_64
        #endif
        guard files.isExecutableFile(atPath: executable.path),
              let supported = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [Int32],
              supported.contains(cpu) else { throw Failure.incompatible }
    }

    private struct Signature {
        let leaf: Data
        let requirement: SecRequirement
    }

    private static func signature(_ url: URL, _ id: String, matching old: Signature? = nil) throws -> Signature {
        var code: SecStaticCode?, info: CFDictionary?, requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, old?.requirement) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any], details[kSecCodeInfoIdentifier as String] as? String == id,
              let certificates = details[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let first = certificates.first else { throw Failure.identity }
        let leaf = SecCertificateCopyData(first) as Data
        if let old, old.leaf != leaf { throw Failure.identity }
        return Signature(leaf: leaf, requirement: requirement)
    }
}
