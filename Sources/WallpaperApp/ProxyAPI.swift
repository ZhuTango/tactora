import Foundation

struct ProxyGroup: Sendable {
    let name: String
    let selected: String
    let nodes: [String]
    let selectable: Bool
    var type = "Selector"
}

struct ProxyConnection: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let detail: String
    var process = ""
    var processPath = ""
    var host = ""
    var network = ""
    var inbound = ""
    var sourceIP = ""
    var sourcePort = ""
    var destinationIP = ""
    var destinationPort = ""
    var rule = ""
    var rulePayload = ""
    var chains: [String] = []
    var upload: Int64 = 0
    var download: Int64 = 0
    var start: Date?

    var app: String {
        if let bundle = processPath.split(separator: "/").first(where: { $0.hasSuffix(".app") }) {
            return String(bundle.dropLast(4))
        }
        return process.isEmpty ? (processPath as NSString).lastPathComponent : process
    }
    var route: String { chains.reversed().joined(separator: " → ") }
}

struct ProxyLog: Identifiable, Sendable {
    let id = UUID()
    let date = Date()
    let level: String
    let message: String

    // Do not display authentication headers, subscription links or local home paths.
    private static let privateParts = try! NSRegularExpression(
        pattern: #"(?i)[a-z][a-z0-9+.-]*://[^\s]+|/Users/[^/\s]+|(?:bearer|authorization|token|secret|password|api[-_]key|cookie)[\s:=]+[^\r\n]+"#)

    init(level: String, message: String) {
        self.level = ["debug", "info", "warning", "error"].contains(level) ? level : "info"
        let text = String(message.prefix(2048))
        self.message = Self.privateParts.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "•••")
    }
}

struct ProxySnapshot: Sendable {
    let mode: String
    let groups: [ProxyGroup]
    let connections: [ProxyConnection]
    let upload: Int64
    let download: Int64
    let rules: [String]
    var matchTarget: String? = nil
    var nodeTypes: [String: String] = [:]
    var nodeDelays: [String: Int] = [:]
}

private enum ProxyAPIError: LocalizedError {
    case invalid, unreachable, unauthorized, timeout, rejected, unreadable

    var errorDescription: String? {
        switch self {
        case .invalid: return "代理控制参数无效。"
        case .unreachable: return "无法连接方寸的代理内核。"
        case .unauthorized: return "代理内核身份验证失败，请重启内核。"
        case .timeout: return "代理请求超时，请稍后重试。"
        case .rejected: return "代理内核未能执行操作，请检查节点和配置。"
        case .unreadable: return "无法读取代理内核的响应。"
        }
    }
}

private final class ProxyLocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Only the controller of the private local core is addressed here. Node tests are
/// performed by Mihomo, through the chosen node, never by the app's URLSession.
final class ProxyAPI: Sendable {
    private let port: Int
    private let secret: String
    private let session: URLSession

    init(port: Int, secret: String) {
        self.port = port
        self.secret = secret
        session = Self.session(timeout: 10)
    }

    private static func session(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        config.timeoutIntervalForResource = timeout
        return URLSession(configuration: config, delegate: ProxyLocalOnly(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func component(_ name: String) throws -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard !name.isEmpty, name != ".", name != "..",
              let encoded = name.addingPercentEncoding(withAllowedCharacters: safe) else { throw ProxyAPIError.invalid }
        return encoded
    }

    private func authorized(_ path: String, timeout: TimeInterval) throws -> URLRequest {
        try Task.checkCancellation()
        guard (1...65535).contains(port), !secret.isEmpty, secret.utf8.allSatisfy({ (33...126).contains($0) }),
              let url = URL(string: "http://127.0.0.1:\(port)/\(path)") else { throw ProxyAPIError.invalid }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        return request
    }

    @discardableResult
    private func request(_ path: String, method: String = "GET", body: [String: String]? = nil,
                         timeout: TimeInterval = 4) async throws -> Data {
        var request = try authorized(path, timeout: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        // Never pass through URL errors, response bodies or decoder details. They
        // may contain private node names, hostnames or subscription metadata.
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ProxyAPIError.unreadable }
            switch http.statusCode {
            case 200...299: return data
            case 401, 403: throw ProxyAPIError.unauthorized
            case 408, 504: throw ProxyAPIError.timeout
            default: throw ProxyAPIError.rejected
            }
        } catch let error as ProxyAPIError { throw error }
        catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .timedOut { throw ProxyAPIError.timeout }
            throw ProxyAPIError.unreachable
        }
    }

    private func read<T: Decodable>(_ type: T.Type, _ path: String, timeout: TimeInterval = 4) async throws -> T {
        let data = try await request(path, timeout: timeout)
        guard let result = try? JSONDecoder().decode(type, from: data) else { throw ProxyAPIError.unreadable }
        return result
    }

    func version() async throws -> String {
        struct Version: Decodable { let version: String }
        return try await read(Version.self, "version", timeout: 2).version
    }

    func streamLogs(_ receive: @escaping @Sendable (ProxyLog) async -> Void) async throws {
        struct Event: Decodable { let type, payload: String }
        let request = try authorized("logs?level=debug", timeout: 300)
        let stream = Self.session(timeout: 86_400)
        defer { stream.invalidateAndCancel() }
        do {
            try await withTaskCancellationHandler {
                let (bytes, response) = try await stream.bytes(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ProxyAPIError.rejected }
                let decoder = JSONDecoder()
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.utf8.count <= 64 * 1024,
                          let event = try? decoder.decode(Event.self, from: Data(line.utf8)) else { continue }
                    let text = event.payload.replacingOccurrences(of: secret, with: "•••")
                    await receive(ProxyLog(level: event.type, message: text))
                }
            } onCancel: { stream.invalidateAndCancel() }
        } catch {
            try Task.checkCancellation()
            throw ProxyAPIError.unreachable
        }
    }

    func dnsQuery(_ domain: String, type: String) async throws -> [String] {
        struct DNSRecord: Decodable { let data: String? }
        struct Response: Decodable { let Answer: [DNSRecord]?; let Status: Int? }
        let kind = type.uppercased()
        guard ["A", "AAAA", "CNAME", "MX", "NS", "TXT", "HTTPS", "SRV"].contains(kind),
              domain.utf8.count <= 254, domain.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              domain.rangeOfCharacter(from: CharacterSet(charactersIn: "/:?@#")) == nil else {
            throw ProxyAPIError.invalid
        }
        let value = try await read(Response.self, "dns/query?name=\(component(domain))&type=\(kind)", timeout: 8)
        guard value.Status == nil || value.Status == 0 else { throw ProxyAPIError.rejected }
        return value.Answer?.compactMap(\.data) ?? []
    }

    func flushDNS() async throws {
        try await request("cache/dns/flush", method: "POST")
    }

    func setInterface(_ name: String) async throws {
        struct Config: Decodable {
            let interfaceName: String
            enum CodingKeys: String, CodingKey { case interfaceName = "interface-name" }
        }
        try await request("configs", method: "PATCH", body: ["interface-name": name])
        guard try await read(Config.self, "configs").interfaceName == name else { throw ProxyAPIError.rejected }
    }

    func setMode(_ mode: String) async throws {
        let value = mode.lowercased()
        guard ["rule", "global", "direct"].contains(value) else { throw ProxyAPIError.invalid }
        try await request("configs", method: "PATCH", body: ["mode": value])
    }

    /// The caller prepares and validates the generated local profile with mihomo -t first.
    func reload(path: String) async throws {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw ProxyAPIError.invalid }
        try await request("configs?force=true", method: "PUT", body: ["path": path], timeout: 10)
    }

    func select(group: String, node: String) async throws {
        guard !node.isEmpty else { throw ProxyAPIError.invalid }
        try await request("proxies/\(component(group))", method: "PUT", body: ["name": node])
    }

    func closeConnection(id: String) async throws {
        try await request("connections/\(component(id))", method: "DELETE")
    }

    func closeConnections(ids: [String]) async throws {
        // Never DELETE /connections indiscriminately: new connections may have opened
        // between the user reviewing the filtered set and confirming the action.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, id) in Set(ids).enumerated() {
                if index >= 4 { _ = try await group.next() }
                try Task.checkCancellation()
                group.addTask { try await self.closeConnection(id: id) }
            }
            try await group.waitForAll()
        }
    }

    static let defaultTestURL = "https://www.gstatic.com/generate_204"

    static func testTarget(_ input: String?) throws -> String {
        let value = input?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty { return defaultTestURL }
        guard value.utf8.count <= 2048, let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.fragment == nil else {
            throw ProxyAPIError.invalid
        }
        return url.absoluteString
    }

    func delay(node: String, url: String? = nil) async throws -> Int {
        struct Delay: Decodable { let delay: Int }
        let target = try Self.testTarget(url)
        let path = "proxies/\(try component(node))/delay?timeout=5000&url=\(try component(target))"
        let result = try await read(Delay.self, path, timeout: 7)
        guard result.delay > 0 else { throw ProxyAPIError.timeout }
        return result.delay
    }

    func groupDelays(group: String, url: String? = nil) async throws -> [String: Int] {
        let target = try Self.testTarget(url)
        let path = "group/\(try component(group))/delay?timeout=5000&url=\(try component(target))"
        return try await read([String: Int].self, path, timeout: 8)
    }

    /// A failed test is -1. Only keep four live requests, even for large subscriptions.
    func delays(nodes: [String], url: String? = nil) async throws -> [String: Int] {
        try Task.checkCancellation()
        let target = try Self.testTarget(url)
        var seen = Set<String>()
        let unique = nodes.filter { seen.insert($0).inserted }
        return try await withThrowingTaskGroup(of: (String, Int).self) { group in
            var results = [String: Int]()
            for (index, node) in unique.enumerated() {
                if group.isCancelled || Task.isCancelled { throw CancellationError() }
                if index >= 4, let (key, value) = try await group.next() {
                    results[key] = value
                }
                group.addTask {
                    let value = (try? await self.delay(node: node, url: target)) ?? -1
                    try Task.checkCancellation()
                    return (node, value)
                }
            }
            for try await (node, value) in group { results[node] = value }
            return results
        }
    }

    func traffic() async throws -> (upload: Int64, download: Int64, connections: [ProxyConnection]) {
        struct Metadata: Decodable {
            let process, processPath, host, destinationIP, destinationPort, network, sourceIP, sourcePort, type: String?
        }
        struct Connection: Decodable {
            let id: String
            let metadata: Metadata
            let chains: [String]?
            let rule, rulePayload, start: String?
            let upload, download: Int64?
        }
        struct Traffic: Decodable {
            let uploadTotal, downloadTotal: Int64
            let connections: [Connection]?
        }
        let info = try await read(Traffic.self, "connections")
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let regular = ISO8601DateFormatter()
        let rows = (info.connections ?? []).map { connection in
            let meta = connection.metadata
            let host = [meta.host, meta.destinationIP].compactMap { $0 }.first { !$0.isEmpty } ?? "—"
            let address = host + (meta.destinationPort.map { ":\($0)" } ?? "")
            let title = [meta.process, address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let route = connection.chains?.reversed().joined(separator: " → ")
            let detail = [meta.network?.uppercased(), connection.rule, route]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return ProxyConnection(id: connection.id, title: title, detail: detail,
                                   process: meta.process ?? "", processPath: meta.processPath ?? "",
                                   host: meta.host ?? "", network: meta.network ?? "", inbound: meta.type ?? "",
                                   sourceIP: meta.sourceIP ?? "", sourcePort: meta.sourcePort ?? "",
                                   destinationIP: meta.destinationIP ?? "", destinationPort: meta.destinationPort ?? "",
                                   rule: connection.rule ?? "", rulePayload: connection.rulePayload ?? "",
                                   chains: connection.chains ?? [], upload: max(connection.upload ?? 0, 0),
                                   download: max(connection.download ?? 0, 0),
                                   start: connection.start.flatMap { fractional.date(from: $0) ?? regular.date(from: $0) })
        }
        return (info.uploadTotal, info.downloadTotal, rows)
    }

    func snapshot() async throws -> ProxySnapshot {
        struct Config: Decodable { let mode: String }
        struct Probe: Decodable { let delay: Int }
        struct Entry: Decodable {
            let type: String
            let all: [String]?
            let now: String?
            let hidden: Bool?
            let history: [Probe]?
        }
        struct Proxies: Decodable { let proxies: [String: Entry] }
        struct Rule: Decodable { let type, payload, proxy: String }
        struct Rules: Decodable { let rules: [Rule]? }

        async let config = read(Config.self, "configs")
        async let list = read(Proxies.self, "proxies")
        async let info = traffic()
        async let rules = read(Rules.self, "rules")
        let (settings, entries, stats, routing) = try await (config, list, info, rules)
        let mode = settings.mode.lowercased()
        let groups = entries.proxies.compactMap { name, entry -> ProxyGroup? in
            guard let nodes = entry.all, entry.hidden != true else { return nil }
            return ProxyGroup(name: name, selected: entry.now ?? "", nodes: nodes,
                              selectable: entry.type.lowercased() == "selector", type: entry.type)
        }.sorted { a, b in
            if a.name == "GLOBAL" { return mode == "global" && b.name != "GLOBAL" }
            if b.name == "GLOBAL" { return mode != "global" }
            if a.selectable != b.selectable { return a.selectable }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let descriptions = (routing.rules ?? []).map {
            [$0.type, $0.payload].filter { !$0.isEmpty }.joined(separator: " ") + " → " + $0.proxy
        }
        return ProxySnapshot(mode: mode, groups: groups, connections: stats.connections, upload: stats.upload,
                             download: stats.download, rules: descriptions,
                             matchTarget: routing.rules?.first { $0.type.lowercased() == "match" }?.proxy,
                             nodeTypes: entries.proxies.mapValues(\.type),
                             nodeDelays: entries.proxies.compactMapValues { $0.history?.last?.delay })
    }
}
