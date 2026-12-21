import Foundation

struct ProxyGroup: Sendable {
    let name: String
    let selected: String
    let nodes: [String]
    let selectable: Bool
}

struct ProxyConnection: Sendable {
    let id: String
    let title: String
    let detail: String
}

struct ProxySnapshot: Sendable {
    let mode: String
    let groups: [ProxyGroup]
    let connections: [ProxyConnection]
    let upload: Int64
    let download: Int64
    let rules: [String]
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
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        config.timeoutIntervalForResource = 10
        session = URLSession(configuration: config, delegate: ProxyLocalOnly(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func component(_ name: String) throws -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard !name.isEmpty, name != ".", name != "..",
              let encoded = name.addingPercentEncoding(withAllowedCharacters: safe) else { throw ProxyAPIError.invalid }
        return encoded
    }

    @discardableResult
    private func request(_ path: String, method: String = "GET", body: [String: String]? = nil,
                         timeout: TimeInterval = 4) async throws -> Data {
        try Task.checkCancellation()
        guard (1...65535).contains(port), !secret.isEmpty, secret.utf8.allSatisfy({ (33...126).contains($0) }),
              let url = URL(string: "http://127.0.0.1:\(port)/\(path)") else { throw ProxyAPIError.invalid }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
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

    func delay(node: String) async throws -> Int {
        struct Delay: Decodable { let delay: Int }
        let target = "https://www.gstatic.com/generate_204"
        let path = "proxies/\(try component(node))/delay?timeout=5000&url=\(try component(target))"
        let result = try await read(Delay.self, path, timeout: 7)
        guard result.delay > 0 else { throw ProxyAPIError.timeout }
        return result.delay
    }

    /// A failed test is -1. Only keep four live requests, even for large subscriptions.
    func delays(nodes: [String]) async throws -> [String: Int] {
        try Task.checkCancellation()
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
                    let value = (try? await self.delay(node: node)) ?? -1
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
            let process, host, destinationIP, destinationPort, network: String?
        }
        struct Connection: Decodable {
            let id: String
            let metadata: Metadata
            let chains: [String]?
            let rule: String?
        }
        struct Traffic: Decodable {
            let uploadTotal, downloadTotal: Int64
            let connections: [Connection]?
        }
        let info = try await read(Traffic.self, "connections")
        let rows = (info.connections ?? []).map { connection in
            let meta = connection.metadata
            let host = [meta.host, meta.destinationIP].compactMap { $0 }.first { !$0.isEmpty } ?? "—"
            let address = host + (meta.destinationPort.map { ":\($0)" } ?? "")
            let title = [meta.process, address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let route = connection.chains?.reversed().joined(separator: " → ")
            let detail = [meta.network?.uppercased(), connection.rule, route]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return ProxyConnection(id: connection.id, title: title, detail: detail)
        }
        return (info.uploadTotal, info.downloadTotal, rows)
    }

    func snapshot() async throws -> ProxySnapshot {
        struct Config: Decodable { let mode: String }
        struct Entry: Decodable {
            let type: String
            let all: [String]?
            let now: String?
            let hidden: Bool?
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
                              selectable: entry.type.lowercased() == "selector")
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
                             download: stats.download, rules: descriptions)
    }
}
