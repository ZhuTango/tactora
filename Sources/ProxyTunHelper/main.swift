import Foundation

/// One authenticated console session, one device, no launch-on-login daemon.
final class ProxyTunDaemon: NSObject, NSXPCListenerDelegate, ProxyTunService {
    private let queue = DispatchQueue(label: ProxyTunIdentity.label)
    private var client: NSXPCConnection?
    private var lease: ProxyTunLease?
    private var physical: String?
    private var heartbeatAt = Date()
    private var timer: DispatchSourceTimer?

    override init() {
        super.init()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard Date().timeIntervalSince(self.heartbeatAt) < 16 else { self.finish(); return }
            if let client = self.client, !self.valid(client) { self.finish() }
        }
        self.timer = timer
        timer.resume()
    }

    private func valid(_ candidate: NSXPCConnection) -> Bool {
        var console = stat()
        return stat("/dev/console", &console) == 0 && console.st_uid != 0
            && candidate.effectiveUserIdentifier == console.st_uid
            && (physical == nil || physical == ProxyTunIdentity.physicalInterface())
    }

    private func finish() {
        lease?.release()
        client?.invalidate()
        exit(0)
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection candidate: NSXPCConnection) -> Bool {
        queue.sync {
            guard client == nil, valid(candidate) else { return false }
            client = candidate
            candidate.exportedInterface = NSXPCInterface(with: ProxyTunService.self)
            candidate.exportedObject = self
            candidate.invalidationHandler = { [weak self] in
                self?.queue.async { [weak self] in self?.finish() }
            }
            candidate.interruptionHandler = candidate.invalidationHandler
            candidate.resume()
            return true
        }
    }

    func prepare(reply: @escaping (FileHandle?, String, Bool) -> Void) {
        queue.async {
            guard self.lease == nil, let client = self.client, self.valid(client),
                  let name = ProxyTunIdentity.physicalInterface() else { reply(nil, "", false); return }
            do {
                let lease = try ProxyTunLease(device: ProxyTunKernelDevice(), ipv6: ProxyTunIdentity.hasIPv6(name))
                self.lease = lease
                self.physical = name
                self.heartbeatAt = Date()
                reply(lease.descriptor, lease.name, lease.ipv6)
            } catch { reply(nil, "", false) }
        }
    }

    func activate(_ automatic: Bool, interceptDNS: Bool, excluding: String, reply: @escaping (Bool) -> Void) {
        queue.async {
            guard let lease = self.lease, let client = self.client, self.valid(client) else { reply(false); return }
            do {
                try lease.activate(automatic: automatic, interceptDNS: interceptDNS, excluding: excluding)
                self.heartbeatAt = Date()
                reply(true)
            } catch { reply(false) }
        }
    }

    func heartbeat(reply: @escaping (Bool) -> Void) {
        queue.async {
            self.heartbeatAt = Date()
            reply(self.lease?.active == true)
        }
    }

    func deactivate(reply: @escaping (Bool) -> Void) {
        queue.async {
            self.lease?.release()
            self.lease = nil
            self.physical = nil
            self.heartbeatAt = Date()
            reply(true)
        }
    }
}

@main
struct ProxyTunMain {
    static func main() throws {
        guard geteuid() == 0, CommandLine.arguments.count == 1 else { exit(77) }
        let listener = NSXPCListener(machServiceName: ProxyTunIdentity.label)
        listener.setConnectionCodeSigningRequirement(try ProxyTunIdentity.requirement(ProxyTunIdentity.app))
        let daemon = ProxyTunDaemon()
        listener.delegate = daemon
        listener.resume()
        withExtendedLifetime((listener, daemon)) { dispatchMain() }
    }
}
