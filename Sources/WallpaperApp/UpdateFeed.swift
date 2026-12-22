import Foundation

struct UpdateVersion: Comparable, Sendable {
    let numbers: [UInt]
    init(_ string: String) throws {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
        numbers = try parts.map {
            guard !$0.isEmpty, $0.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = UInt($0), String(number) == $0 else { throw URLError(.cannotParseResponse) }
            return number
        }
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
}

struct UpdateOffer: Sendable {
    let version: String
    let build: Int?
    let archive: URL
    let sha256: String

    static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    static var inbox: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tactora/Updates", isDirectory: true)
    }

    private struct Local: Decodable {
        let version: String
        let build: Int
        let sha256: String
    }

    static func local(newerThan installed: String, build: Int, directory: URL = inbox) throws -> Self? {
        let manifest = directory.appendingPathComponent("latest.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
        let item = try JSONDecoder().decode(Local.self, from: Data(contentsOf: manifest))
        guard item.build > build, try UpdateVersion(item.version) >= UpdateVersion(installed) else { return nil }
        let filename = "Tactora-\(item.version)-build\(item.build)-\(architecture).zip"
        let url = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Self(version: item.version, build: item.build, archive: url, sha256: item.sha256)
    }
}

struct OnlineRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
    }
    let tag_name: String
    let assets: [Asset]
    var version: String { String(tag_name.dropFirst()) }

    func isNewer(than installed: String) throws -> Bool {
        guard tag_name.first == "v" else { throw URLError(.cannotParseResponse) }
        return try UpdateVersion(installed) < UpdateVersion(version)
    }

    func offer(architecture: String = UpdateOffer.architecture) throws -> UpdateOffer? {
        guard tag_name.first == "v" else { throw URLError(.cannotParseResponse) }
        _ = try UpdateVersion(version)
        let filename = "Tactora-\(version)-\(architecture).zip"
        let expected = "https://github.com/ZhuTango/tactora/releases/download/\(tag_name)/\(filename)"
        guard let asset = assets.first(where: { $0.name == filename && $0.browser_download_url.absoluteString == expected })
        else { return nil }
        guard let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw URLError(.cannotDecodeContentData) }
        return UpdateOffer(version: version, build: nil, archive: asset.browser_download_url,
                           sha256: String(digest.dropFirst(7)))
    }

    static func latest() async throws -> Self {
        let endpoint = URL(string: "https://api.github.com/repos/ZhuTango/tactora/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Tactora-Update-Check", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == endpoint else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

final class UpdateDownload: NSObject, URLSessionDownloadDelegate {
    private let report: @Sendable (Int64, Int64) -> Void
    private static let limit: Int64 = 512 * 1024 * 1024

    init(report: @escaping @Sendable (Int64, Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let hosts = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        completionHandler(request.url?.scheme == "https" && hosts.contains(request.url?.host ?? "") ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if max(totalBytesExpectedToWrite, totalBytesWritten) > Self.limit { downloadTask.cancel(); return }
        report(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func fetch(_ url: URL) async throws -> URL {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Tactora-Update", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await URLSession.shared.download(for: request, delegate: self)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= Self.limit else {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        return file
    }
}
