import Foundation

@main
struct ProxyAPIChecks {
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
        await expectFailure { _ = try await ProxyAPI(port: port, secret: "wrong").version() }
        let group = "选择 /?+⚡️"
        let snapshot = try await api.snapshot()
        precondition(snapshot.mode == "rule" && snapshot.groups.first?.name == group)
        precondition(snapshot.groups.first?.selectable == true && snapshot.groups.first?.nodes == ["DIRECT", "REJECT"])
        precondition(snapshot.groups.first?.selected == "DIRECT")
        precondition(snapshot.rules == ["DomainSuffix test.invalid → REJECT", "Match → DIRECT"])
        precondition(snapshot.upload >= 4 && snapshot.connections.count == 1)
        let connection = snapshot.connections[0]
        precondition(connection.title.contains("127.0.0.1:") && connection.detail.contains("DIRECT"))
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
        try await api.reload(path: args[3])
        let reloaded = try await api.snapshot()
        precondition(reloaded.mode == "direct" && reloaded.rules == ["Match → REJECT"])
        print("PASS: isolated Mihomo \(version), authentication, traffic, disconnect, mode, selection and hot reload")
    }
}
