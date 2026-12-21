import CryptoKit
import Foundation

struct ProxyProblem: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct ProxyEntry: Identifiable, Codable, Sendable {
    let id: UUID
    let name: String
    var source: Data
    var address: URL?
    var vergeSnapshot: Bool?
    var updated = Date()
    var rules: [String] = []

    init(source: Data, name: String, address: URL? = nil) {
        self.id = UUID()
        self.name = name
        self.source = source
        self.address = address
    }
}

struct ProxyLibrary: Codable, Sendable {
    var entries: [ProxyEntry] = []
    var selected: UUID?
    var mode = "rule"
    var autoStart = false
    var autoSystem = false
    var autoUpdate = false

    var current: ProxyEntry? { entries.first { $0.id == selected } }

    static func load(in directory: URL) throws -> ProxyLibrary {
        let file = directory.appendingPathComponent("profiles.plist")
        guard FileManager.default.fileExists(atPath: file.path) else { return ProxyLibrary() }
        guard let library = try? PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file)),
              library.entries.isEmpty || library.current != nil else {
            throw ProxyProblem("无法读取本地代理配置，原文件已保留。")
        }
        return library
    }

    func save(in directory: URL) throws {
        let file = directory.appendingPathComponent("profiles.plist")
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try ProxyFiles.write(encoder.encode(self), to: file)
    }
}

enum ProxyFiles {
    static let limit = 8 * 1024 * 1024

    static func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    // The parent directory is already private before any atomic staging file is created.
    static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func imported(_ file: URL) throws -> ProxyEntry {
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, (1...limit).contains(size) else {
            throw ProxyProblem("请选择不超过 8 MB 的非空 YAML 文件。")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit else {
            throw ProxyProblem("配置超过 8 MB。")
        }
        return ProxyEntry(source: data, name: file.deletingPathExtension().lastPathComponent)
    }

    static func subscriptionURL(_ input: String) throws -> URL {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw ProxyProblem("请输入有效的 HTTP 或 HTTPS 订阅地址。")
        }
        return url
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    // Scope plain HTTP to subscriptions without relaxing App Transport Security
    // for the rest of the app. Pass the URL over stdin, never via argv or a shell.
    private static func httpSubscription(_ url: URL) async throws -> Data {
        let text = url.absoluteString
        guard text.utf8.count <= 16_384, !text.contains("\\"), !text.contains("\""),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { throw URLError(.badURL) }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-q", "--silent", "--globoff", "--proto", "=http",
                             "--user-agent", "clash.meta/Tactora", "--max-time", "45",
                             "--max-filesize", String(limit), "--write-out", "%{http_code}", "--config", "-"]
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        return try await withTaskCancellationHandler {
            defer {
                try? input.fileHandleForWriting.close()
                try? output.fileHandleForReading.close()
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
            }
            try Task.checkCancellation()
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try input.fileHandleForWriting.write(contentsOf: Data("url = \"\(text)\"\n".utf8))
            try input.fileHandleForWriting.close()
            var body = Data()
            for try await byte in output.fileHandleForReading.bytes {
                guard body.count < limit + 3 else { throw URLError(.dataLengthExceedsMaximum) }
                body.append(byte)
            }
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0, body.count > 3, body.suffix(3) == Data("200".utf8)
            else { throw URLError(.badServerResponse) }
            body.removeLast(3)
            return body
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    static func download(_ url: URL, geo: Bool = false) async throws -> Data {
        let url = try subscriptionURL(url.absoluteString)
        if url.scheme?.lowercased() == "http" {
            guard !geo else { throw ProxyProblem("地理规则数据仅支持 HTTPS。") }
            do { return try await httpSubscription(url) }
            catch {
                try Task.checkCancellation()
                throw ProxyProblem("HTTP 订阅获取失败。请检查网络、有效期和地址，使用不跳转且不超过 8 MB 的直链。")
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("clash.meta/Tactora", forHTTPHeaderField: "User-Agent")
        if geo { request.setValue("application/octet-stream", forHTTPHeaderField: "Accept") }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= Int64(limit) else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            guard !data.isEmpty else { throw URLError(.zeroByteResource) }
            return data
        } catch {
            try Task.checkCancellation()
            // URLSession errors may contain the entire subscription token.
            throw ProxyProblem(geo ? "无法获取地理规则数据，请检查 GitHub 网络连接。" :
                                "订阅获取失败。请检查网络、有效期和地址，使用不跳转且小于 8 MB 的 HTTPS 链接。")
        }
    }

    // Only fetch databases actually referenced by the sanitized, rendered rules.
    static func ensureGeo(for config: Data, directory: URL) async throws {
        guard let object = try JSONSerialization.jsonObject(with: config) as? [String: Any],
              let rules = object["rules"] as? [String] else { throw ProxyProblem("无法解析分流规则。") }
        let commit = "059d45f8c72b53c3c2b18eb46acfab8cb2cb67e4"
        let resources = [
            (["GEOIP,", "SRC-GEOIP,"], "Country.mmdb", "5f1f154a7e42033876932006ecec6439569d021de000c7e00a6d32a7b7514cd9"),
            (["GEOSITE,"], "GeoSite.dat", "2b349a80639f4bff8c31b8fe485d8149343c169028beaeded16599f2585fbce4")
        ]
        for (prefixes, file, hash) in resources where rules.contains(where: { rule in prefixes.contains { rule.hasPrefix($0) } }) {
            let target = directory.appendingPathComponent(file)
            func valid(_ data: Data) -> Bool { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == hash }
            if let existing = try? Data(contentsOf: target), valid(existing) { continue }
            let url = URL(string: "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/\(commit)/\(file.lowercased())")!
            let data = try await download(url, geo: true)
            guard valid(data) else { throw ProxyProblem("地理规则文件校验失败，已取消导入。") }
            try write(data, to: target)
        }
    }
}
