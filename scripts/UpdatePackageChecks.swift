import CryptoKit
import Foundation

@main
struct UpdatePackageChecks {
    static let files = FileManager.default
    static let binary = URL(fileURLWithPath: CommandLine.arguments[0])
    static let folder = files.temporaryDirectory.appendingPathComponent("Tactora-package-" + UUID().uuidString)
    static let candidate = folder.appendingPathComponent("方寸.app")
    static let installed = folder.appendingPathComponent("旧版.app")
    static let zip = folder.appendingPathComponent("package.zip")

    static func run(_ path: String, _ arguments: [String], in directory: URL? = nil) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.currentDirectoryURL = directory
        task.arguments = arguments
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        precondition(task.terminationStatus == 0, "fixture setup failed: \(path)")
    }

    static func sign(_ url: URL, suffix: String? = nil, identity: String? = nil) throws {
        let id = suffix.map { ["--identifier", "local.tango.macbglive." + $0] } ?? []
        try run("/usr/bin/codesign", ["--force", "--sign", identity ?? CommandLine.arguments[1]] + id + [url.path])
    }

    static func version(_ version: String, build: Int, minimum: String = "13.0") throws {
        let info = [
            "CFBundleExecutable": "Tactora", "CFBundleIdentifier": "local.tango.macbglive",
            "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": minimum,
            "CFBundleShortVersionString": version, "CFBundleVersion": String(build)
        ]
        try PropertyListEncoder().encode(info).write(to: candidate.appendingPathComponent("Contents/Info.plist"))
        try sign(candidate)
    }

    static func reject(_ scenario: String, _ operation: () throws -> Void) {
        do { try operation(); fatalError("Accepted \(scenario)") }
        catch { print("PASS: rejected \(scenario)") }
    }

    static func digest() throws -> String {
        SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
    }

    static func main() throws {
        let args = CommandLine.arguments
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        if args.count == 6 {
            let app = try UpdatePackage.prepare(archive: URL(fileURLWithPath: args[2]), sha256: args[3],
                                                 installed: URL(fileURLWithPath: args[1]), stage: folder,
                                                 version: args[4], build: Int(args[5])!)
            precondition(files.fileExists(atPath: app.path))
            print("PASS: signed archive \(args[4]) (\(args[5])) against installation")
            return
        }
        let executables = candidate.appendingPathComponent("Contents/MacOS")
        try files.createDirectory(at: executables, withIntermediateDirectories: true)
        try files.copyItem(at: binary, to: executables.appendingPathComponent("Tactora"))
        for name in ["TactoraFanHelper", "TactoraKeyboardHelper", "TactoraProxyGuard",
                     "TactoraProxyRunner", "TactoraProxyTunHelper", "mihomo"] {
            let helper = executables.appendingPathComponent(name)
            let id = ["TactoraFanHelper": "fan-helper", "TactoraKeyboardHelper": "keyboard-helper",
                      "TactoraProxyTunHelper": "proxy-tun"][name] ?? name
            try files.copyItem(at: binary, to: helper)
            try sign(helper, suffix: id)
        }
        try version("1.9.0", build: 70)
        try files.copyItem(at: candidate, to: installed)
        let updater = executables.appendingPathComponent("TactoraUpdater")
        try files.copyItem(at: binary, to: updater)
        try sign(updater, suffix: "TactoraUpdater")
        func validate(_ version: String, _ build: Int?) throws {
            try UpdatePackage.validate(installed: installed, candidate: candidate, version: version, build: build)
        }
        try version("1.9.0", build: 71)
        try validate("1.9.0", 71)
        try version("1.10.0", build: 72)
        try validate("1.10.0", nil)
        print("PASS: same-version build, semantic ordering, new signed helper")

        let stage = folder.appendingPathComponent("升级暂存")
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        func prepare(_ sha: String) throws {
            _ = try UpdatePackage.prepare(archive: zip, sha256: sha, installed: installed,
                                          stage: stage, version: "1.10.0", build: 72)
        }
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", candidate.path, zip.path])
        reject("wrong SHA-256") { try prepare(String(repeating: "0", count: 64)) }
        try prepare(digest().uppercased())
        let ready = stage.appendingPathComponent("方寸.app")
        try UpdatePackage.validate(installed: installed, candidate: ready, version: "1.10.0", build: 72)
        try files.removeItem(at: ready)
        print("PASS: signed ZIP, extraction, verification before replacement")
        try Data("keep".utf8).write(to: stage.appendingPathComponent("outside"))
        try Data("bad".utf8).write(to: folder.appendingPathComponent("outside"))
        try run("/usr/bin/zip", ["-q", zip.path, "../outside"], in: candidate)
        let traversalDigest = try digest()
        reject("parent traversal in ZIP") { try prepare(traversalDigest) }
        let contents = try Data(contentsOf: stage.appendingPathComponent("outside"))
        precondition(contents == Data("keep".utf8))
        try files.removeItem(at: stage.appendingPathComponent("outside"))
        try files.removeItem(at: zip)
        let link = candidate.appendingPathComponent("escape")
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: "../../")
        try run("/usr/bin/tar", ["--format=zip", "-cf", zip.path, "-C", folder.path, "方寸.app"])
        let unsafeDigest = try digest()
        reject("symlink in ZIP") { try prepare(unsafeDigest) }
        try files.removeItem(at: link)
        let leftovers = try files.contentsOfDirectory(atPath: stage.path)
        precondition(leftovers.isEmpty)
        reject("unexpected version") { try validate("2.0.0", nil) }
        reject("unexpected build") { try validate("1.10.0", 73) }
        try version("1.8.99", build: 100)
        reject("version rollback") { try validate("1.8.99", nil) }
        try version("1.10.0", build: 70)
        reject("non-increasing build") { try validate("1.10.0", nil) }
        try version("1.10.0", build: 72, minimum: "999.0")
        reject("incompatible OS") { try validate("1.10.0", 72) }
        try sign(updater, suffix: "TactoraUpdater", identity: "-")
        try version("1.10.0", build: 72)
        reject("ad-hoc updater") { try validate("1.10.0", 72) }
        try sign(updater, suffix: "TactoraUpdater")
        try version("1.10.0", build: 72)
        try validate("1.10.0", 72)
        try Data("changed".utf8).write(to: updater)
        reject("tampered helper") { try validate("1.10.0", 72) }
    }

}
