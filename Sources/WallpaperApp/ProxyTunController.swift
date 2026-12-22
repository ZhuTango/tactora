import AppKit
import ServiceManagement
import SwiftUI

private final class ProxyTunReply<Value>: @unchecked Sendable {
    private var continuation: CheckedContinuation<Value, Error>?
    private let lock = NSLock()
    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }
    func finish(_ result: Result<Value, Error>) {
        lock.withLock {
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}

private final class ProxyTunClient {
    private let channel = NSXPCConnection(machServiceName: ProxyTunIdentity.label, options: .privileged)
    init() throws {
        channel.remoteObjectInterface = NSXPCInterface(with: ProxyTunService.self)
        channel.setCodeSigningRequirement(try ProxyTunIdentity.requirement(ProxyTunIdentity.label))
        channel.resume()
    }

    func call<T>(_ body: (ProxyTunService, @escaping (T) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let result = ProxyTunReply(continuation)
            guard let proxy = channel.remoteObjectProxyWithErrorHandler({ _ in
                result.finish(.failure(ProxyTunError.interrupted))
            }) as? ProxyTunService else { result.finish(.failure(ProxyTunError.interrupted)); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { result.finish(.failure(ProxyTunError.interrupted)) }
            body(proxy) { result.finish(.success($0)) }
        }
    }
    func close() { channel.invalidate() }
    deinit { channel.invalidate() }
}

@MainActor
final class ProxyTunController: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published private(set) var device = ""
    @Published private(set) var problem: ProxyTunError?
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published var options: ProxyTunOptions {
        didSet { defaults.set(try? JSONEncoder().encode(options), forKey: Self.settingsKey) }
    }

    private static let settingsKey = "proxy.tun.options"
    private let defaults: UserDefaults
    private let runtime: URL
    private var client: ProxyTunClient?
    private var transport: ProxyTunTransport?
    private var generation = 0
    private var primary = ""
    private var hasIPv6 = false
    private var desired: (port: Int, api: ProxyAPI)?
    private var monitor: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var sleeping = false
    private var service: SMAppService { .daemon(plistName: ProxyTunIdentity.plist) }
    var serviceReady: Bool { service.status == .enabled }
    // A temporarily sleeping or reconnecting tunnel still owns an XPC session.
    var requiresContinuousSession: Bool { enabled || busy || desired != nil }

    init(runtimeURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        runtime = runtimeURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tactora/Proxy/config.yaml")
        options = defaults.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(ProxyTunOptions.self, from: $0) }
            ?? ProxyTunOptions()
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.sleeping = true
                    self?.release()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.sleeping = false }
            }
        ]
    }

    deinit {
        monitor?.cancel()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    func refresh() { status = service.status }

    private func register() throws {
        _ = try ProxyTunIdentity.requirement(ProxyTunIdentity.label)
        if service.status == .notRegistered || service.status == .notFound {
            do { try service.register() } catch { refresh(); throw ProxyTunError.permission }
        }
        refresh()
        guard status == .enabled else { throw ProxyTunError.permission }
    }

    enum Maintenance { case install, repair, remove }
    func maintain(_ operation: Maintenance) async {
        guard !busy, !enabled else { return }
        busy = true
        problem = nil
        defer { refresh(); busy = false }
        do {
            if operation != .install {
                stop()
                if service.status == .enabled || service.status == .requiresApproval { try await service.unregister() }
            }
            if operation != .remove { try register() }
        } catch { problem = error as? ProxyTunError ?? .permission }
    }

    private func release() {
        generation &+= 1
        transport?.stop()
        transport = nil
        client?.close()
        client = nil
        ProxyTunBinding.interfaceName = nil
        device = ""
        enabled = false
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        desired = nil
        release()
    }

    func setEnabled(_ value: Bool, port: Int, api: ProxyAPI?) async throws {
        guard !busy else { throw ProxyTunError.interrupted }
        busy = true
        problem = nil
        defer { busy = false }
        if !value {
            let bound = desired?.api
            if let client { _ = try? await client.call { service, done in service.deactivate(reply: done) } }
            stop()
            try await bound?.setInterface("")
            return
        }
        guard !enabled else { return }
        guard let api, (1...65535).contains(port) else { throw ProxyTunError.unavailable }
        do {
            if options.autoRoute { _ = try ProxyTunRoute.plan(excluding: options.exclusions) }
            try register()
            try await connect(port: port, api: api)
            desired = (port, api)
            startMonitor()
        } catch {
            problem = error as? ProxyTunError ?? .interrupted
            throw problem ?? .interrupted
        }
    }

    // The secondary transport has no listening controller. Recreate it on
    // DNS changes using a fresh descriptor and the already approved service.
    func reloadProfile() async throws {
        guard let desired, let client, enabled, !busy else { return }
        busy = true
        defer { busy = false }
        let start = generation
        do {
            let released: Bool = try await client.call { service, done in service.deactivate(reply: done) }
            guard released, start == generation else { throw ProxyTunError.interrupted }
            transport?.stop()
            enabled = false
            try await connect(port: desired.port, api: desired.api)
        } catch {
            if self.desired != nil && !sleeping {
                stop()
                try? await desired.api.setInterface("")
                problem = error as? ProxyTunError ?? .interrupted
            }
            throw error
        }
    }

    private func connect(port: Int, api: ProxyAPI) async throws {
        guard !sleeping, let physical = ProxyTunIdentity.physicalInterface() else { throw ProxyTunError.network }
        let session = try client ?? ProxyTunClient()
        let forwarder = ProxyTunTransport()
        client = session
        transport = forwarder
        let start = generation
        do {
            let (fd, name, ipv6): (FileHandle?, String, Bool) = try await session.call { service, done in
                service.prepare { done(($0, $1, $2)) }
            }
            defer { try? fd?.close() }
            guard generation == start, let fd, ProxyTunIdentity.isDevice(name) else { throw ProxyTunError.device }
            ProxyTunBinding.interfaceName = physical
            do { try await api.setInterface(physical) } catch { throw ProxyTunError.core }
            guard generation == start else { throw ProxyTunError.interrupted }
            try await forwarder.start(runtime: runtime, descriptor: fd, device: name, physical: physical,
                                      ipv6: ipv6, port: port, options: options)
            guard generation == start, physical == ProxyTunIdentity.physicalInterface() else { throw ProxyTunError.network }
            let settings = options
            let ok: Bool = try await session.call { service, done in
                service.activate(settings.autoRoute, interceptDNS: settings.hijackDNS,
                                 excluding: settings.autoRoute ? settings.exclusions : "", reply: done)
            }
            guard generation == start, forwarder.running, ok else { throw ProxyTunError.route }
            primary = physical
            hasIPv6 = ipv6
            device = name
            enabled = true
        } catch {
            if generation == start {
                release()
                try? await api.setInterface("")
            }
            throw error
        }
    }

    private func startMonitor() {
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                await self?.tick()
            }
        }
    }

    private func tick() async {
        guard let desired, !sleeping, !busy else { return }
        let current = ProxyTunIdentity.physicalInterface()
        if enabled && (primary != current || ProxyTunIdentity.hasIPv6(primary) != hasIPv6) {
            release()
            try? await desired.api.setInterface("")
            return
        }
        guard current != nil else { return }
        if !enabled {
            busy = true
            defer { busy = false }
            do { try await connect(port: desired.port, api: desired.api) }
            catch {
                if sleeping || self.desired == nil { return }
                problem = error as? ProxyTunError ?? .interrupted
                stop()
            }
            return
        }
        let start = generation
        let live: Bool? = try? await client?.call { service, done in service.heartbeat(reply: done) }
        guard generation == start, !sleeping else { return }
        if live != true || transport?.running != true {
            problem = .interrupted
            stop()
            try? await desired.api.setInterface("")
        }
    }
}
