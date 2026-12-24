import Foundation

// A real signed runner and anonymous XPC channel, but no launchd registration,
// root privileges, production settings or actual changes to network services.
private final class MockNetwork: ProxyPreferences {
    var values: [String: Any] = [:]
    func currentService() throws -> String { "test" }
    func update(service: String, restoring: Bool, _ edit: (inout [String: Any]) throws -> Void) throws {
        try edit(&values)
    }
}

@main
enum ProxyRoutingChecks {
    static func main() throws {
        precondition(geteuid() != 0)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        runner.arguments = [folder.path]
        let input = Pipe()
        runner.standardInput = input
        try Data("allow-lan: false\nrules: ['MATCH,DIRECT']\n".utf8)
            .write(to: folder.appendingPathComponent("config.yaml"))
        try runner.run()
        defer { try? input.fileHandleForWriting.close() }
        let network = MockNetwork()
        let session = ProxyRoutingSession(lease: try ProxyLease(directory: folder, backend: network))
        let daemon = RoutingDaemon(session: session)
        let listener = NSXPCListener.anonymous()
        listener.delegate = daemon
        listener.resume()
        defer { listener.invalidate(); withExtendedLifetime(daemon) {} }
        func call(_ port: Int, _ pid: pid_t) throws {
            let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
            connection.remoteObjectInterface = NSXPCInterface(with: ProxyRoutingService.self)
            connection.resume()
            defer { connection.invalidate() }
            try ProxyRouting.send(connection, port: port, runner: pid)
        }
        do { try call(17890, getpid()); fatalError("accepted unrelated executable") }
        catch ProxySystemError.unavailable {}
        let pid = runner.processIdentifier
        let journal = ProxyLease.record(in: folder)
        for _ in 0..<3 {
            try call(17890, pid)
            precondition(FileManager.default.fileExists(atPath: journal.path))
            try call(0, pid)
            precondition(!FileManager.default.fileExists(atPath: journal.path))
        }
        try call(17890, pid)
        try call(17890, pid)
        try input.fileHandleForWriting.close()
        runner.waitUntilExit()
        for _ in 0..<150 where FileManager.default.fileExists(atPath: journal.path) { Thread.sleep(forTimeInterval: 0.02) }
        precondition(!FileManager.default.fileExists(atPath: journal.path))
        print("PASS: XPC rejects wrong runner, accepts signed runner, toggles, reconnects and restores on exit")
    }
}
