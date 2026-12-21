import Foundation

@main
struct ProxyAPIChecks {
    actor LogCount {
        var count = 0
        func add(_ log: ProxyLog) {
            precondition(!log.message.isEmpty)
            count += 1
        }
    }

    static func expectFailure(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            fatalError("operation should have failed")
        } catch {
            precondition(!error.localizedDescription.contains("PRIVATE"))
        }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let port = Int(args[2])!
        let secret = readLine()!
        let api = ProxyAPI(port: port, secret: secret)
        if args[1] == "mock" {
            await expectFailure { _ = try await ProxyAPI(port: -1, secret: secret).version() }
            await expectFailure { _ = try await ProxyAPI(port: port, secret: "").version() }
            await expectFailure { _ = try await ProxyAPI(port: port, secret: "a\r\nb").version() }
            await expectFailure { try await api.reload(path: "https://example.invalid") }
            await expectFailure { try await api.setMode("unsupported") }
            await expectFailure { try await api.closeConnection(id: "..") }
            await expectFailure { _ = try await api.delay(node: "x", url: "file:///PRIVATE") }
            await expectFailure { _ = try await api.delays(nodes: ["x"], url: "https://PRIVATE@invalid") }
            await expectFailure { _ = try await api.dnsQuery("test.invalid", type: "INVALID") }
            let answers = try await api.dnsQuery("test.invalid", type: "a")
            precondition(answers == ["127.0.0.1"])
            try await api.flushDNS()
            try await api.closeConnections(ids: ["first", "second", "first"])
            await expectFailure { _ = try await api.version() } // Redirect
            await expectFailure { _ = try await api.version() } // Malformed reply
            await expectFailure { _ = try await api.version() } // Reflected server error
            let nodes = (0..<10).map { "节点/ #?+%\($0)" }
            let delays = try await api.delays(nodes: nodes + [nodes[0], "timeout"])
            precondition(delays.count == 11 && delays["timeout"] == -1)
            precondition(nodes.allSatisfy { delays[$0] == 42 })
            let canceled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await api.delays(nodes: nodes)
            }
            do {
                _ = try await canceled.value
                fatalError("batch did not cancel")
            } catch is CancellationError {}
            print("PASS: controller isolation, error redaction, encoded node names and bounded delay tests")
            return
        }

        let version = try await api.version()
        precondition(!version.isEmpty)
        try await api.setInterface("lo0")
        try await api.setInterface("")
        try await api.flushDNS()
        let dns = try await api.dnsQuery("probe.invalid", type: "A")
        precondition(dns == ["127.0.0.1"])
        await expectFailure { _ = try await ProxyAPI(port: port, secret: "wrong").version() }
        let group = "选择 /?+⚡️"
        let snapshot = try await api.snapshot()
        precondition(snapshot.mode == "rule" && snapshot.groups.first?.name == group)
        precondition(snapshot.groups.first?.selectable == true && snapshot.groups.first?.nodes == ["DIRECT", "REJECT"])
        precondition(snapshot.groups.first?.selected == "DIRECT")
        precondition(snapshot.groups.first?.type == "Selector" && snapshot.nodeTypes["DIRECT"] == "Direct")
        precondition(snapshot.rules == ["DomainSuffix test.invalid → REJECT", "Match → DIRECT"])
        precondition(snapshot.upload >= 4 && snapshot.connections.count == 1)
        let connection = snapshot.connections[0]
        precondition(connection.title.contains("127.0.0.1:") && connection.detail.contains("DIRECT"))
        precondition(connection.start != nil && connection.upload >= 4 && connection.route == "DIRECT")
        precondition(connection.destinationIP == "127.0.0.1" && connection.network == "tcp")
        print(connection.process.isEmpty ? "NOTE: process attribution unavailable" : "PASS: real process attribution")
        try await api.closeConnection(id: connection.id)
        for _ in 0..<20 {
            if try await api.traffic().connections.isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let closed = try await api.traffic()
        precondition(closed.connections.isEmpty)
        try await api.select(group: group, node: "REJECT")
        try await api.setMode("Global")
        let changed = try await api.snapshot()
        precondition(changed.mode == "global" && changed.groups.first?.name == "GLOBAL")
        precondition(changed.groups.first { $0.name == group }?.selected == "REJECT")
        let direct = try await api.delay(node: "DIRECT", url: args[4])
        let measured = try await api.groupDelays(group: group, url: args[4])
        precondition(direct > 0 && measured["DIRECT"] ?? 0 > 0)
        let tested = try await api.snapshot()
        precondition(tested.nodeDelays["DIRECT"] ?? 0 > 0)
        let logs = LogCount()
        let stream = Task { try await api.streamLogs { await logs.add($0) } }
        for _ in 0..<8 {
            try await Task.sleep(nanoseconds: 100_000_000)
            try await api.reload(path: args[3])
            if await logs.count > 0 { break }
        }
        stream.cancel()
        do { try await stream.value } catch is CancellationError {}
        let received = await logs.count
        precondition(received > 0)
        let reloaded = try await api.snapshot()
        precondition(reloaded.mode == "direct" && reloaded.rules == ["Match → REJECT"])
        print("PASS: isolated Mihomo \(version), controls, traffic, interface, local delay probes and live logs")
    }
}
