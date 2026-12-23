import CryptoKit
import Foundation

enum IMEOfficialArtwork {
    private struct Asset {
        let name: String
        let byteCount: Int
        let sha256: String
    }

    private static let assets = [
        Asset(name: "changli-498d3608.png", byteCount: 866_544,
              sha256: "498d360886f42e459173bdc67a6e435edecea1c39080f86dabaed7951cb210b9"),
        Asset(name: "changli-72d264b6.png", byteCount: 2_305_386,
              sha256: "72d264b680076e53c70262149f5b94c8b71dde1a15b01c8857be24101c20b8df")
    ]

    private static let wallpaper = Asset(name: "changli-4c909364.png", byteCount: 985_781,
        sha256: "4c9093641d227328715a56a9a24c04bf4fe736dc01c7efedc3d4772d88b31e2c")

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }

    static func fetch(wallpaperOnly: Bool = false) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 35
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let directory = IMEPreferences.root.appendingPathComponent("Artwork", isDirectory: true)
        var verified: [(URL, Data)] = []
        for asset in wallpaperOnly ? [wallpaper] : assets {
            try Task.checkCancellation()
            let data = try await download(asset, using: session)
            verified.append((directory.appendingPathComponent(asset.name), data))
        }

        // Leave existing artwork intact if either download fails verification.
        try Task.checkCancellation()
        try IMEPreferences.makeDirectory(directory)
        for (destination, data) in verified {
            try data.write(to: destination, options: .atomic)
        }
    }

    private static func download(_ asset: Asset, using session: URLSession) async throws -> Data {
        guard let url = URL(string: "https://mc.kurogames.com/static4.0/assets/\(asset.name)") else {
            throw URLError(.badURL)
        }
        let (bytes, response) = try await session.bytes(from: url)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard response.expectedContentLength <= asset.byteCount else {
            throw URLError(.dataLengthExceedsMaximum)
        }

        // Also bound the decoded body in case Content-Length is absent or misleading.
        var data = Data(capacity: asset.byteCount)
        for try await byte in bytes {
            guard data.count < asset.byteCount else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        guard data.count == asset.byteCount,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == asset.sha256 else {
            throw URLError(.cannotDecodeContentData)
        }
        return data
    }
}
