import AppKit
import Carbon
import Security

/// Installs the separately signed input method for this user. macOS handles opt-in.
struct IMEInstaller: Sendable {
    static let bundleID = "local.tango.macbglive.inputmethod.Tactora"
    static let embedded = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TactoraIME.app")
    static let destination = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Input Methods/TactoraIME.app")
    enum Failure: Error {
        case invalidPackage, differentSigner, occupied, registration(OSStatus), rollback(URL)

        @MainActor var message: String {
            let english = AppLanguage.english
            switch self {
            case .invalidPackage:
                return english ? "Unable to verify the input method. Reinstall Tactora and try again." : "无法验证输入法组件，请重新安装方寸后再试。"
            case .differentSigner:
                return english ? "Tactora and the input method must have the same signing certificate." : "输入法与方寸的签名证书不一致，已停止安装。"
            case .occupied:
                return english ? "Another or unverified item occupies the installation path. No files were replaced." : "目标位置存在其他或未经验证的文件，未覆盖。"
            case let .registration(status):
                return english ? "macOS could not register the input method (\(status)). Log out, sign in and try again." : "macOS 无法注册输入法（\(status)）。请注销，重新登录后重试。"
            case let .rollback(url):
                return english ? "Could not restore the previous version. The backup is at \(url.path)." : "恢复旧版失败，已保留备份于 \(url.path)。"
            }
        }
    }

    @MainActor static var isEnabled: Bool {
        let filter: [String: Any] = [
            kTISPropertyBundleID as String: bundleID,
            kTISPropertyInputSourceIsSelectCapable as String: true,
            kTISPropertyInputSourceIsEnabled as String: true
        ]
        return (TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource])?.isEmpty == false
    }

    /// User-initiated enablement. Never select the new source or disable a
    /// different keyboard. macOS may require confirmation in Keyboard Settings.
    @MainActor static func enable() async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            guard try signer(at: destination, inputMethod: true) == signer(at: Bundle.main.bundleURL, inputMethod: false)
            else { throw Failure.differentSigner }
        }.value
        if isEnabled { return true }
        let status = TISRegisterInputSource(destination as CFURL)
        guard status == noErr else { throw Failure.registration(status) }
        for kind in [kTISTypeKeyboardInputMethodModeEnabled as String, kTISTypeKeyboardInputMode as String] {
            let filter: [String: Any] = [kTISPropertyBundleID as String: bundleID,
                                         kTISPropertyInputSourceType as String: kind as Any,
                                         kTISPropertyInputSourceIsEnabled as String: false,
                                         kTISPropertyInputSourceIsEnableCapable as String: true]
            let sources = TISCreateInputSourceList(filter as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
            for source in sources ?? [] { _ = TISEnableInputSource(source) }
        }
        return isEnabled
    }

    static func build(at url: URL) -> String? {
        // Bundle caches metadata by URL even after an atomic replacement.
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == bundleID else { return nil }
        return info["CFBundleVersion"] as? String
    }

    private static func signer(at url: URL, inputMethod: Bool) throws -> Data {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.invalidPackage
        }
        if inputMethod {
            let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
            guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw Failure.invalidPackage }
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              !inputMethod || fields[kSecCodeInfoIdentifier as String] as? String == bundleID,
              let certificate = (fields[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else {
            throw Failure.invalidPackage
        }
        return SecCertificateCopyData(certificate) as Data
    }

    @MainActor static func install() async throws {
        let fm = FileManager.default
        let folder = destination.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: folder, create: true)
        var keepBackup = false
        defer { if !keepBackup { try? fm.removeItem(at: staging) } }
        let staged = staging.appendingPathComponent(destination.lastPathComponent)
        let replacing = fm.fileExists(atPath: destination.path)
        try await Task.detached(priority: .userInitiated) {
            let host = try signer(at: Bundle.main.bundleURL, inputMethod: false)
            if replacing {
                guard (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      (try? signer(at: destination, inputMethod: true)) == host else { throw Failure.occupied }
            }
            try FileManager.default.copyItem(at: embedded, to: staged)
            guard (try? staged.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  try signer(at: staged, inputMethod: true) == host else { throw Failure.differentSigner }
        }.value
        do {
            try commit(staged: staged, to: destination, replacing: replacing) { TISRegisterInputSource($0 as CFURL) }
        } catch Failure.rollback(let backup) {
            keepBackup = true
            throw Failure.rollback(backup)
        }
    }

    /// The old package stays at the staging URL until the system accepts the new one.
    static func commit(staged: URL, to target: URL, replacing: Bool, register: (URL) -> OSStatus) throws {
        let operation = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(staged.path, target.path, operation) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let result = register(target)
        guard result != noErr else { return }
        guard renamex_np(target.path, staged.path, operation) == 0 else { throw Failure.rollback(staged) }
        if replacing { _ = register(target) }
        throw Failure.registration(result)
    }
}
