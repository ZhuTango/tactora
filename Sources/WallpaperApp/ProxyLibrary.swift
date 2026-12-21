import CryptoKit
import Foundation

struct ProxyProblem: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct ProxyQuota: Codable, Equatable, Sendable {
    let upload: Int64
    let download: Int64
    let total: Int64?
    let expire: Date?
    var used: Int64 { upload > Int64.max - download ? .max : upload + download }
    var remaining: Int64? { total.map { max(0, $0 - used) } }

    init?(_ header: String?) {
        guard let header, header.utf8.count <= 4096 else { return nil }
        var values: [String: Int64] = [:]
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, let value = Int64(pair[1]), value >= 0 else { continue }
            values[pair[0].lowercased()] = value
        }
        guard !Set(values.keys).isDisjoint(with: ["upload", "download", "total", "expire"]) else { return nil }
        upload = values["upload"] ?? 0
        download = values["download"] ?? 0
        total = values["total"].flatMap { $0 > 0 ? $0 : nil }
        expire = values["expire"].flatMap { (1...253402300799).contains($0) ? Date(timeIntervalSince1970: Double($0)) : nil }
    }
}

struct ProxyDownload: Sendable {
    let body: Data
    var quota: ProxyQuota?
}

struct ProxyDNSSettings: Codable, Equatable, Sendable {
    var advanced = false
    var fakeIP = false
    var ipv6 = false
    var domestic = "https://dns.alidns.com/dns-query\nhttps://doh.pub/dns-query"
    var overseas = "https://1.1.1.1/dns-query\ntls://8.8.8.8"
    var splitByRegion = true
    var excluded = "*.lan\n*.local\nlocalhost\n+.apple.com\ntime.*.com"
}

struct ProxyEntry: Identifiable, Codable, Sendable {
    let id: UUID
    var name: String
    var source: Data
    var address: URL?
    var vergeSnapshot: Bool?
    var updated = Date()
    var rules: [String] = []
    var dns: ProxyDNSSettings?
    var quota: ProxyQuota?
    var updateHours: Int?
    var viaProxy: Bool?
    var nodeCount: Int?
    var overrideYAML: Data?
    var resources: [URL: Data]?
    var previous: Data?

    var updatable: Bool { address != nil || resources?.isEmpty == false }

    func isDue(at date: Date = Date()) -> Bool {
        let hours = updateHours ?? 12
        return updatable && hours > 0 && date.timeIntervalSince(updated) >= Double(hours) * 3600
    }

    func checkpoint() throws -> Data {
        var copy = self
        copy.previous = nil
        return try PropertyListEncoder().encode(copy)
    }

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
    static func provider(_ url: URL, proxy: Int?) async throws -> Data {
        guard url.scheme?.lowercased() == "https", let host = url.host,
              host.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil else {
            throw ProxyProblem("提供器地址不安全。")
        }
        // Pin the vetted address for this request. A second DNS lookup by
        // curl could otherwise turn a remote provider into a local request.
        let address = await Task.detached(priority: .utility) { () -> String? in
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var head: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &head) == 0, let head else { return nil }
            defer { freeaddrinfo(head) }
            var cursor: UnsafeMutablePointer<addrinfo>? = head
            while let ptr = cursor {
                cursor = ptr.pointee.ai_next
                let value = ptr.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                let a = value >> 24, b = (value >> 16) & 255
                guard ![0, 10, 127].contains(a), a < 224,
                      !(a == 169 && b == 254), !(a == 172 && (16...31).contains(b)),
                      !(a == 100 && (64...127).contains(b)), !(a == 198 && [18,19].contains(b)),
                      !(a == 192 && [0,168].contains(b)) else { continue }
                return "\(a).\(b).\((value >> 8) & 255).\(value & 255)"
            }
            return nil
        }.value
        guard let address else { throw ProxyProblem("远程提供器未解析到公网 IPv4 地址。") }
        do {
            return try await curlDownload(url, proxy: proxy, endpoint: host + ":443:" + address + ":443").body
        } catch {
            try Task.checkCancellation()
            throw ProxyProblem("远程节点或规则集下载失败。请检查提供器链接。")
        }
    }

    private static func curlDownload(_ url: URL, proxy: Int?, endpoint: String? = nil) async throws -> ProxyDownload {
        let text = url.absoluteString
        guard text.utf8.count <= 16_384, !text.contains("\\"), !text.contains("\""),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { throw URLError(.badURL) }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-q", "--silent", "--globoff", "--include", "--suppress-connect-headers",
                             "--proto", endpoint == nil ? "=http" : "=https",
                             "--user-agent", "clash.meta/Tactora", "--max-time", "45",
                             "--max-filesize", String(limit), "--write-out", "%{http_code}", "--config", "-"]
        if let proxy { process.arguments! += ["--proxy", "http://127.0.0.1:\(proxy)"] }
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
            let connection = endpoint.map { "connect-to = \"\($0)\"\n" } ?? ""
            try input.fileHandleForWriting.write(contentsOf: Data((connection + "url = \"\(text)\"\n").utf8))
            try input.fileHandleForWriting.close()
            var body = Data()
            for try await byte in output.fileHandleForReading.bytes {
                guard body.count < limit + 65536 + 3 else { throw URLError(.dataLengthExceedsMaximum) }
                body.append(byte)
            }
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0, body.count > 3, body.suffix(3) == Data("200".utf8)
            else { throw URLError(.badServerResponse) }
            body.removeLast(3)
            guard let boundary = body.range(of: Data("\r\n\r\n".utf8)), boundary.upperBound <= 65536 else {
                throw URLError(.badServerResponse)
            }
            let header = String(decoding: body[..<boundary.lowerBound], as: UTF8.self)
                .components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("subscription-userinfo:") }
            let content = body[boundary.upperBound...]
            guard !content.isEmpty, content.count <= limit else { throw URLError(.badServerResponse) }
            return ProxyDownload(body: Data(content), quota: ProxyQuota(header.map { String($0.dropFirst(22)) }))
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    static func download(_ url: URL, geo: Bool = false) async throws -> Data {
        try await fetch(url, geo: geo).body
    }

    static func fetch(_ url: URL, geo: Bool = false, proxy: Int? = nil) async throws -> ProxyDownload {
        let url = try subscriptionURL(url.absoluteString)
        if let proxy, !(1...65535).contains(proxy) { throw ProxyProblem("代理内核未运行。") }
        if url.scheme?.lowercased() == "http" {
            guard !geo else { throw ProxyProblem("地理规则数据仅支持 HTTPS。") }
            do { return try await curlDownload(url, proxy: proxy) }
            catch {
                try Task.checkCancellation()
                throw ProxyProblem("HTTP 订阅获取失败。请检查网络、有效期和地址，使用不跳转且不超过 8 MB 的直链。")
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        if let proxy {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": proxy,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": proxy,
                "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
            ]
        }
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
            return ProxyDownload(body: data, quota: ProxyQuota(http.value(forHTTPHeaderField: "Subscription-Userinfo")))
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
              var rules = object["rules"] as? [String] else { throw ProxyProblem("无法解析分流规则。") }
        if let providers = object["rule-providers"] as? [String: [String: Any]] {
            for provider in providers.values where provider["behavior"] as? String == "classical" {
                rules += provider["payload"] as? [String] ?? []
            }
        }
        if let dns = object["dns"] as? [String: Any], dns["nameserver-policy"] != nil { rules.append("GEOSITE,cn,DIRECT") }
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

extension ProxyDNSSettings {
    func configuration() throws -> [String: Any] {
        func lines(_ text: String) -> [String] {
            text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        func servers(_ text: String) throws -> [String] {
            let list = lines(text)
            guard (1...12).contains(list.count) else { throw ProxyProblem("请为每组填写 1 至 12 个 DNS 地址。") }
            for value in list {
                if IPv4AddressIsValid(value) { continue }
                guard value.utf8.count <= 1024, let components = URLComponents(string: value),
                      let scheme = components.scheme, ["https", "tls", "udp", "tcp"].contains(scheme),
                      components.user == nil, components.password == nil, components.fragment == nil,
                      components.host?.isEmpty == false, (1...65535).contains(components.port ?? 443) else {
                    throw ProxyProblem("DNS 地址支持 IPv4、https://、tls://、udp:// 和 tcp://。")
                }
            }
            return list
        }
        let active = advanced ? self : ProxyDNSSettings()
        let home = try servers(active.domestic), abroad = try servers(active.overseas)
        var config: [String: Any] = [
            "enable": true, "ipv6": active.ipv6,
            "enhanced-mode": active.fakeIP ? "fake-ip" : "redir-host",
            "default-nameserver": ["223.5.5.5", "119.29.29.29"],
            "proxy-server-nameserver": home,
            "nameserver": home
        ]
        if active.splitByRegion {
            if advanced {
                config["nameserver"] = abroad
                config["nameserver-policy"] = ["geosite:cn": home, "+.cn": home]
            } else {
                // A fresh installation remains usable without a GeoSite download.
                config["fallback"] = abroad
                config["fallback-filter"] = ["geoip": false, "ipcidr": ["0.0.0.0/8", "240.0.0.0/4"]] as [String: Any]
            }
        }
        if active.fakeIP {
            config["fake-ip-range"] = "198.18.0.1/16"
            config["fake-ip-filter"] = lines(active.excluded)
        }
        return config
    }

    private func IPv4AddressIsValid(_ value: String) -> Bool {
        var address = in_addr()
        return inet_pton(AF_INET, value, &address) == 1
    }
}
