import Foundation

// The executable doubles as a stub TactoraProxyGuard; no test instantiates
// MacProxyPreferences or applies changes to the machine's network services.
private final class StubPreferences: ProxyPreferences {
    var primary = "service-A"
    var updating: [String] = []
    var applyFailures = 0
    var deny = false
    var config: [String: Any] = ["HTTPEnable": 0, "HTTPProxy": "old.local", "HTTPPort": 8111,
                                  "ExceptionsList": ["*.example"], "ProxyAutoConfigURLString": "private"]
    func currentService() throws -> String { primary }

    func update(service: String, restoring: Bool, _ edit: (inout [String: Any]) throws -> Void) throws {
        if deny { throw ProxySystemError.authorization }
        updating.append(service)
        var staged = config
        try edit(&staged)
        config = staged
        if applyFailures > 0 {
            applyFailures -= 1
            throw ProxySystemError.apply
        }
    }
}

@main
private enum ProxySystemChecks {
    static let port = 39788

    static func expect(_ failure: ProxySystemError, _ action: () throws -> Void) {
        do { try action(); fatalError("Expected \(failure)") }
        catch { precondition(error as? ProxySystemError == failure, error.localizedDescription) }
    }

    static func main() throws {
        var retry = ProxyStartupRetry()
        precondition(!retry.pending)
        retry.failed(ProxySystemError.unavailable, now: .now - .seconds(2))
        precondition(retry.ready)
        retry.failed(ProxySystemError.busy)
        precondition(retry.pending && !retry.ready)
        for error in [ProxySystemError.conflict, .authorization, .approval, .journal, .apply, .restore, .helper] {
            retry.failed(ProxySystemError.unavailable)
            retry.failed(error)
            precondition(!retry.pending)
        }
        let now = ContinuousClock.now
        for (active, conflict, expected) in [(true, false, false), (false, true, false), (false, false, true)] {
            retry.connected(now: now)
            precondition(!retry.needsRepair(active: false, conflict: false, now: now))
            precondition(retry.needsRepair(active: active, conflict: conflict, now: now + .seconds(15)) == expected)
            precondition(!retry.needsRepair(active: false, conflict: false, now: now + .seconds(16)))
        }
        retry.connected(now: now)
        precondition(!retry.needsRepair(active: false, conflict: false, now: now + .seconds(60)))
        print("PASS: network readiness retry and one-time startup verification")
        let args = CommandLine.arguments
        if (args[0] as NSString).lastPathComponent == "TactoraProxyGuard" {
            let backend = StubPreferences()
            if args[2] == "39789" { backend.deny = true }
            exit(ProxyLease.runGuard(directory: URL(fileURLWithPath: args[1]),
                                     port: Int(args[2])!, backend: backend))
        }
        if args.count == 3 && args[1] == "crash" {
            let proxy = ProxySystem(directory: URL(fileURLWithPath: args[2]), recoveryBackend: StubPreferences.init)
            try proxy.enable(port: port)
            precondition(proxy.isEnabled)
            _exit(0) // Simulate sudden death without cleanup or object destruction.
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ProxyLease.record(in: dir)
        let backend = StubPreferences()
        let initial = backend.config
        var lease: ProxyLease? = try ProxyLease(directory: dir, backend: backend)
        expect(.busy) { _ = try ProxyLease(directory: dir, backend: backend) }
        expect(.unavailable) { try lease!.enable(port: 65536) }

        for key in ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"] {
            backend.config = initial
            backend.config[key] = 1
            expect(.conflict) { try lease!.enable(port: port) }
            precondition(!FileManager.default.fileExists(atPath: file.path))
        }
        print("PASS: refuse competing proxies, PAC, invalid ports and concurrent ownership")

        backend.config = initial
        try lease!.enable(port: port)
        for name in ["HTTP", "HTTPS", "SOCKS"] {
            precondition(backend.config[name + "Enable"] as? Int == 1)
            precondition(backend.config[name + "Proxy"] as? String == "127.0.0.1")
            precondition(backend.config[name + "Port"] as? Int == port)
        }
        let journal = try Data(contentsOf: file)
        precondition(journal.range(of: Data("private".utf8)) == nil)
        try lease!.restore()
        try lease!.restore()
        precondition((backend.config as NSDictionary).isEqual(to: initial))
        try lease!.enable(port: port)
        try FileManager.default.removeItem(at: file)
        try lease!.restore()
        precondition((backend.config as NSDictionary).isEqual(to: initial))
        print("PASS: enable and idempotent restoration preserve disabled values, missing keys and bypasses")

        try lease!.enable(port: port)
        lease = nil
        backend.primary = "service-B"
        backend.config["HTTPPort"] = 9000
        backend.config["ExceptionsList"] = ["*.changed"]
        lease = try ProxyLease(directory: dir, backend: backend)
        try lease!.restore()
        precondition(backend.updating.last == "service-A")
        precondition(backend.config["HTTPPort"] as? Int == 9000 && backend.config["HTTPEnable"] as? Int == 1)
        precondition(backend.config["ExceptionsList"] as? [String] == ["*.changed"])
        precondition(backend.config["HTTPSPort"] == nil && backend.config["SOCKSPort"] == nil)
        print("PASS: journal recovery after service change preserves other apps' edits")

        backend.config = initial
        backend.applyFailures = 1
        expect(.apply) { try lease!.enable(port: port) }
        precondition((backend.config as NSDictionary).isEqual(to: initial))
        backend.applyFailures = 2
        expect(.restore) { try lease!.enable(port: port) }
        precondition(FileManager.default.fileExists(atPath: file.path))
        try lease!.restore()
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try Data("invalid".utf8).write(to: file)
        expect(.journal) { try lease!.restore() }
        try FileManager.default.removeItem(at: file)
        try lease!.enable(port: port)
        lease = nil
        let recovery = ProxySystem(directory: dir, recoveryBackend: { backend })
        try recovery.recover()
        precondition(!recovery.isEnabled && (backend.config as NSDictionary).isEqual(to: initial))
        print("PASS: rollback, failed restore retry, corrupt journal and app restart recovery")

        do {
            let daemonDir = dir.appendingPathComponent("daemon")
            let session = ProxyRoutingSession(lease: try ProxyLease(directory: daemonDir, backend: backend))
            func apply(_ user: uid_t, _ pid: pid_t, _ value: Int) throws {
                try session.apply(user: user, runner: pid, port: value) { true }
            }
            expect(.unavailable) { try apply(0, 100, port) }
            expect(.unavailable) { try apply(501, 1, port) }
            expect(.unavailable) { try apply(501, 100, 80) }
            expect(.unavailable) { try apply(501, 100, 65536) }
            expect(.unavailable) {
                try session.apply(user: 501, runner: 100, port: port) { false }
            }
            let previous = ProxySystem(directory: dir, route: { try apply(501, $1, $0) })
            try previous.enable(port: port, runner: 100)
            precondition(previous.isEnabled && previous.updateEndpoint == nil)
            let count = backend.updating.count
            let next = ProxySystem(directory: dir, route: { try apply(501, $1, $0) })
            try next.enable(port: port, runner: 100)
            precondition(backend.updating.count == count)
            expect(.busy) { try apply(502, 100, 0) }
            expect(.busy) { try apply(501, 101, 0) }
            expect(.busy) { try apply(501, 100, port + 1) }
            backend.applyFailures = 1
            expect(.restore) { try next.disable() }
            precondition(next.isEnabled)
            try next.disable()
            precondition(!next.isEnabled && (backend.config as NSDictionary).isEqual(to: initial))
            var checks = 0
            expect(.unavailable) {
                try session.apply(user: 501, runner: 100, port: port) { checks += 1; return checks == 1 }
            }
            precondition(session.owner == nil && (backend.config as NSDictionary).isEqual(to: initial))
            let lease = ProxyUpdateLease(runner: .init(pid: 100, inode: 123), guardProcess: nil, routedByDaemon: true)
            let decoded = try JSONDecoder().decode(ProxyUpdateLease.self, from: JSONEncoder().encode(lease))
            precondition(decoded == lease)
            print("PASS: daemon ownership, runner loss, release retry, no repeated writes during upgrade")
        }
        let system = ProxySystem(directory: dir, recoveryBackend: StubPreferences.init)
        expect(.authorization) { try system.enable(port: 39789) }
        try system.enable(port: port)
        precondition(system.isEnabled)
        try system.disable()
        precondition(!system.isEnabled)
        print("PASS: guard IPC propagates authorization errors and restores on normal stop")

        var previous: ProxySystem? = ProxySystem(directory: dir, recoveryBackend: StubPreferences.init)
        try previous!.enable(port: port)
        let endpoint = previous!.updateEndpoint!
        let keepAlive = try endpoint.openWriter(.guardProcess, in: dir)
        previous = nil
        precondition(system.isEnabled)
        expect(.busy) { try system.recover() }
        try system.resume(endpoint)
        try keepAlive.close()
        precondition(system.updateEndpoint == endpoint && system.isEnabled)
        try system.disable()
        precondition(!system.isEnabled)
        print("PASS: update transfers the original system guard without restoring its journal until explicitly stopped")

        let client = Process()
        client.executableURL = Bundle.main.executableURL!
        client.arguments = ["crash", dir.path]
        try client.run()
        client.waitUntilExit()
        precondition(client.terminationStatus == 0)
        for _ in 0..<100 where system.isEnabled { Thread.sleep(forTimeInterval: 0.02) }
        precondition(!system.isEnabled)
        print("PASS: guard restores after abrupt application exit")
    }
}
