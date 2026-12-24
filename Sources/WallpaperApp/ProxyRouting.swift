import Foundation
import ServiceManagement

// The only privileged operations are acquiring and releasing a loopback proxy.
// A client cannot supply paths, saved settings, executable names or service IDs.
@objc protocol ProxyRoutingService {
    func setProxy(_ port: Int, runner: Int32, reply: @escaping (Int32) -> Void)
}

enum ProxyRouting {
    static let label = ProxyTunIdentity.app + ".proxy-system"
    static let binaryID = ProxyTunIdentity.app + ".TactoraProxyGuard"
    static var service: SMAppService { .daemon(plistName: label + ".plist") }
    static var ready: Bool { service.status == .enabled }

    static func register(explicit: Bool = false) throws {
        let daemon = service
        if daemon.status == .enabled { return }
        let key = "proxy.systemRegistrationAttempted"
        guard daemon.status == .notRegistered || daemon.status == .notFound,
              explicit || !UserDefaults.standard.bool(forKey: key) else { throw ProxySystemError.approval }
        _ = try ProxyTunIdentity.requirement(binaryID)
        UserDefaults.standard.set(true, forKey: key)
        do { try daemon.register() } catch {
            if daemon.status != .enabled { throw ProxySystemError.approval }
        }
        guard daemon.status == .enabled else { throw ProxySystemError.approval }
    }

    // Called off the main thread by ProxyEngine. Serialize with start, stop and
    // update handoff; never let an unavailable daemon block the engine forever.
    static func request(port: Int, runner: pid_t) throws {
        let connection = NSXPCConnection(machServiceName: label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: ProxyRoutingService.self)
        connection.setCodeSigningRequirement(try ProxyTunIdentity.requirement(binaryID))
        connection.resume()
        defer { connection.invalidate() }
        try send(connection, port: port, runner: runner)
    }

    static func send(_ connection: NSXPCConnection, port: Int, runner: pid_t) throws {
        let result = Reply()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in
            result.finish(ProxySystemError.helper.rawValue)
        }) as? ProxyRoutingService else { throw ProxySystemError.helper }
        proxy.setProxy(port, runner: runner) { result.finish($0) }
        try result.wait()
    }

    private final class Reply: @unchecked Sendable {
        private let lock = NSLock()
        private let signal = DispatchSemaphore(value: 0)
        private var code: Int32?
        func finish(_ value: Int32) {
            lock.withLock {
                guard code == nil else { return }
                code = value
                signal.signal()
            }
        }
        func wait() throws {
            guard signal.wait(timeout: .now() + 10) == .success,
                  let value = lock.withLock({ code }) else { throw ProxySystemError.helper }
            if value != 0 { throw ProxySystemError(rawValue: value) ?? .helper }
        }
    }
}

// Owned by the daemon's serial queue. The runner survives a signed app update,
// but exits on loss of its last FIFO writer, including a crash of the main app.
final class ProxyRoutingSession {
    private let lease: ProxyLease
    private(set) var owner: (user: uid_t, runner: pid_t, port: Int)?

    init(lease: ProxyLease) { self.lease = lease }

    func apply(user: uid_t, runner: pid_t, port: Int, alive: () -> Bool) throws {
        guard user != 0, runner > 1, port == 0 || (1024...65535).contains(port) else {
            throw ProxySystemError.unavailable
        }
        if let owner {
            guard owner.user == user, owner.runner == runner else { throw ProxySystemError.busy }
            if port == owner.port && alive() { return }
            guard port == 0 else { throw ProxySystemError.busy }
        }
        try release()
        guard port != 0 else { return }
        guard alive() else { throw ProxySystemError.unavailable }
        try lease.enable(port: port)
        owner = (user, runner, port)
        guard alive() else {
            try release()
            throw ProxySystemError.unavailable
        }
    }

    func release() throws {
        try lease.restore()
        owner = nil
    }
}
