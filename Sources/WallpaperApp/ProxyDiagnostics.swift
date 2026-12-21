import Foundation
import Darwin
import Network

/// Diagnostic exports deliberately contain no user-provided strings, request
/// addresses, node metadata, controller responses or log messages.
struct ProxyDiagnostics: Encodable, Sendable {
    struct Probe: Encodable, Sendable {
        let dns: Bool
        let directMilliseconds: Int
        let nodeMilliseconds: Int?
    }

    let time = Date()
    let pathAvailable: Bool?
    let coreRunning: Bool
    let controllerReady: Bool
    let socksReady: Bool
    let systemEnabled: Bool
    let systemMatched: Bool
    let otherProxy: Bool
    let tunRunning: Bool
    let groupCount: Int
    let ruleCount: Int
    let connectionCount: Int
    var probe: Probe?

    func report() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }

    static func networkAvailable() async -> Bool? {
        let path = NWPathMonitor()
        let updates = AsyncStream.makeStream(of: Bool.self)
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            updates.continuation.finish()
        }
        path.pathUpdateHandler = { updates.continuation.yield($0.status == .satisfied) }
        path.start(queue: DispatchQueue(label: "Tactora.ProxyPath"))
        defer { timeout.cancel(); path.cancel(); updates.continuation.finish() }
        var iterator = updates.stream.makeAsyncIterator()
        return await iterator.next()
    }

    static func local(api: ProxyAPI?, port: Int) async -> (controller: Bool, socks: Bool) {
        guard let api, let version = try? await api.version(), !version.isEmpty else { return (false, false) }
        guard (1...65535).contains(port) else { return (true, false) }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return (true, false) }
        defer { close(fd) }
        var flag: Int32 = 1
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ready = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        let greeting: [UInt8] = [5, 1, 0]
        var reply = [UInt8](repeating: 0, count: 2)
        return (true, ready && send(fd, greeting, 3, 0) == 3 &&
                recv(fd, &reply, 2, MSG_WAITALL) == 2 && reply == [5, 0])
    }

    /// External tests are only run on an explicit button press. The target is
    /// never sourced from a downloaded profile, and is omitted from reports.
    static func test(api: ProxyAPI, node: String?, url: String) async throws -> Probe {
        let target = try ProxyAPI.testTarget(url)
        let host = URL(string: target)!.host!
        async let dns = try? api.dnsQuery(host, type: "A")
        async let ping = api.delays(nodes: ["DIRECT"] + (node.map { [$0] } ?? []), url: target)
        let results = try await ping
        let answers = await dns
        try Task.checkCancellation()
        return Probe(dns: !(answers ?? []).isEmpty, directMilliseconds: results["DIRECT"] ?? -1,
                     nodeMilliseconds: node.flatMap { results[$0] })
    }
}
