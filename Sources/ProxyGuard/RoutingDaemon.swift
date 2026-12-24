import Foundation
import Security

final class RoutingDaemon: NSObject, NSXPCListenerDelegate, ProxyRoutingService {
    private let queue = DispatchQueue(label: ProxyRouting.label)
    private let session: ProxyRoutingSession
    private var monitor: DispatchSourceProcess?
    private var idleSince = ContinuousClock.now
    private let timer: DispatchSourceTimer
    private var shutdown: DispatchSourceSignal?

    init(session: ProxyRoutingSession) {
        self.session = session
        timer = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.checkOwner() }
        timer.resume()
        if geteuid() == 0 {
            signal(SIGTERM, SIG_IGN)
            let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
            stop.setEventHandler { [weak self] in self?.release(); exit(0) }
            shutdown = stop
            stop.resume()
        }
    }

    private static func consoleUser() -> uid_t? {
        var info = stat()
        guard stat("/dev/console", &info) == 0, info.st_uid != 0 else { return nil }
        return info.st_uid
    }

    private static func validRunner(_ pid: pid_t, user: uid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        var code: SecCode?, requirement: SecRequirement?
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == user,
              let rule = try? ProxyTunIdentity.requirement(ProxyTunIdentity.app + ".TactoraProxyRunner"),
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess,
              let code, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private func release() {
        do {
            try session.release()
            monitor?.cancel()
            monitor = nil
            idleSince = .now
        } catch { NSLog("System proxy restoration pending") }
    }

    private func checkOwner() {
        if let owner = session.owner {
            if Self.consoleUser() != owner.user || kill(owner.runner, 0) != 0 { release() }
        } else {
            // Also recover a journal left by sudden power loss or a failed commit.
            do { try session.release() } catch { return }
            if idleSince.duration(to: .now) > .seconds(30) { exit(0) }
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == Self.consoleUser() else { return false }
        connection.exportedInterface = NSXPCInterface(with: ProxyRoutingService.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func setProxy(_ port: Int, runner: Int32, reply: @escaping (Int32) -> Void) {
        guard let uid = NSXPCConnection.current()?.effectiveUserIdentifier else {
            reply(ProxySystemError.authorization.rawValue); return
        }
        queue.async { [self] in
            self.idleSince = .now
            guard uid == Self.consoleUser() else { reply(ProxySystemError.authorization.rawValue); return }
            do {
                try self.session.apply(user: uid, runner: runner, port: port) {
                    Self.validRunner(runner, user: uid)
                }
                self.monitor?.cancel()
                self.monitor = nil
                if port != 0 {
                    let source = DispatchSource.makeProcessSource(identifier: runner, eventMask: .exit, queue: self.queue)
                    source.setEventHandler { [weak self] in
                        if self?.session.owner?.runner == runner { self?.release() }
                    }
                    self.monitor = source
                    source.resume()
                }
                reply(0)
            } catch { reply((error as? ProxySystemError ?? .helper).rawValue) }
        }
    }
}
