import CryptoKit
import Foundation

protocol IMEOfflineModel {
    static var source: URL { get }
    static var checksum: String { get }
    static var length: Int { get }
    static var destination: URL { get }
}

enum IMEModel: IMEOfflineModel {
    static let name = "wanxiang-lts-zh-hans.gram"
    static let source = URL(string: "https://github.com/amzxyz/rime-wanxiang-data/releases/download/LTS/" + name)!
    static let checksum = "8faf066988a00fdd31e0d80f231e0b8db8ea78f3412b3214c700fd3ebb53af0e"
    static let length = 383_924_268
    static let destination = IMEPreferences.dataDirectory.appendingPathComponent(name)

}

enum IMEAIModel: IMEOfflineModel {
    static let source = URL(string: "https://registry.ollama.ai/v2/library/qwen2.5/blobs/sha256:" + checksum)!
    static let checksum = "c5396e06af294bd101b30dce59131a76d2b773e76950acc870eda801d3ab0515"
    static let length = 397_807_936
    static let destination = IMEPreferences.root.appendingPathComponent("qwen2.5-0.5b.gguf")
    static var isSupported: Bool {
        #if arch(arm64)
        if #available(macOS 13.3, *) { return true }
        #endif
        return false
    }
}

extension IMEOfflineModel {
    static var isInstalled: Bool {
        guard let values = try? destination.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink == false && values.fileSize == length
    }

    static func download() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (temporary, response) = try await session.download(from: source)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        try install(temporary)
    }

    static func install(_ file: URL) throws {
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == length else { throw URLError(.cannotDecodeContentData) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == checksum else {
            throw URLError(.cannotDecodeContentData)
        }
        try Task.checkCancellation()
        try IMEPreferences.makeDirectory(destination.deletingLastPathComponent())
        let fm = FileManager.default
        let stage = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: stage) }
        try fm.copyItem(at: file, to: stage)
        try Task.checkCancellation()
        guard rename(stage.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        IMEPreferences.notify()
    }

    static func remove() throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        IMEPreferences.notify()
    }
}
