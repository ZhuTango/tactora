import Foundation

struct ProxyTunOptions: Codable, Equatable {
    enum Stack: String, CaseIterable, Codable {
        case system = "System", gvisor = "gVisor", mixed = "Mixed"
    }
    var stack: Stack = .mixed
    var autoRoute = true
    var hijackDNS = true
    var exclusions = ""

    func rendered(port: Int, device: String, physical: String, ipv6: Bool, profile: Data) throws -> Data {
        guard (1...65535).contains(port), ProxyTunIdentity.isDevice(device),
              let config = try JSONSerialization.jsonObject(with: profile) as? [String: Any],
              let managedDNS = config["dns"] as? [String: Any],
              let resolvers = managedDNS["nameserver"] as? [String], !resolvers.isEmpty,
              managedDNS["enable"] as? Bool == true else { throw ProxyTunError.dns }
        let fields = Set(["enable", "ipv6", "enhanced-mode", "default-nameserver", "nameserver", "nameserver-policy",
                          "proxy-server-nameserver", "fallback", "fallback-filter", "fake-ip-filter", "fake-ip-range"])
        let dns = managedDNS.filter { fields.contains($0.key) }
        // All packets are sent to the primary core. DNS exits through the pinned
        // physical interface, while the SOCKS hop must explicitly stay on lo0.
        let outbound: [String: Any] = ["name": "Tactora", "type": "socks5", "server": "127.0.0.1",
                                       "port": port, "udp": true, "interface-name": "lo0"]
        let tun: [String: Any] = [
            "enable": true, "device": device, "file-descriptor": 3, "stack": stack.rawValue.lowercased(),
            "mtu": 1500, "auto-route": false, "auto-detect-interface": false, "dns-mode": "disabled",
            // Keep the user process out of privileged utun queue configuration.
            "recvmsgx": false, "sendmsgx": false,
            "inet6-address": ipv6 ? ["fdfe:dcba:9876::1/126"] : [],
            "dns-hijack": hijackDNS ? ["any:53", "tcp://any:53"] : []
        ]
        let sidecar: [String: Any] = [
            "allow-lan": false, "mode": "rule", "log-level": "info", "ipv6": ipv6,
            "interface-name": physical, "dns": dns, "tun": tun, "proxies": [outbound], "rules": ["MATCH,Tactora"],
            "geo-auto-update": false,
            "geox-url": ["geoip": "about:blank", "mmdb": "about:blank", "asn": "about:blank", "geosite": "about:blank"]
        ]
        return try JSONSerialization.data(withJSONObject: sidecar, options: [.withoutEscapingSlashes, .sortedKeys])
    }
}

private final class ProxyTunReadiness: @unchecked Sendable {
    private let lock = NSLock()
    private let marker: Data
    private var tail = Data()
    private var listening = false

    init(name: String) { marker = Data("Tun adapter listening at: \(name)(fd=3)".utf8) }

    var ready: Bool { lock.withLock { listening } }
    func consume(_ data: Data) {
        lock.withLock {
            guard !listening else { return }
            tail.append(data)
            listening = tail.range(of: marker) != nil
            tail = tail.suffix(marker.count)
        }
    }
}

/// Runs under the user's account. No controller, public listener, subscription,
/// command, or user-supplied path crosses into the privileged service.
@MainActor
final class ProxyTunTransport {
    private var process: Process?
    private var writer: FileHandle?
    private var output: FileHandle?
    var running: Bool { process?.isRunning == true }

    func start(runtime: URL, descriptor: FileHandle, device: String, physical: String, ipv6: Bool,
               port: Int, options: ProxyTunOptions) async throws {
        guard let executable = Bundle.main.executableURL, geteuid() != 0 else { throw ProxyTunError.forwarder }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Tactora-TUN-" + UUID().uuidString)
        let profile = folder.appendingPathComponent("config.yaml")
        let files = FileManager.default
        let data = try options.rendered(port: port, device: device, physical: physical, ipv6: ipv6,
                                        profile: Data(contentsOf: runtime))
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: profile) }
        let runner = Process()
        runner.executableURL = executable.deletingLastPathComponent().appendingPathComponent("TactoraProxyRunner")
        runner.arguments = [folder.path, "--tun"]
        let input = Pipe(), log = Pipe(), readiness = ProxyTunReadiness(name: device)
        runner.standardInput = input
        runner.standardOutput = log
        runner.standardError = descriptor
        runner.terminationHandler = { _ in try? FileManager.default.removeItem(at: folder) }
        do {
            try data.write(to: profile, options: .atomic)
            if data.range(of: Data("geosite:".utf8)) != nil {
                let source = runtime.deletingLastPathComponent().appendingPathComponent("GeoSite.dat")
                try files.copyItem(at: source, to: folder.appendingPathComponent("GeoSite.dat"))
            }
            try runner.run()
        } catch {
            try? files.removeItem(at: folder)
            throw ProxyTunError.forwarder
        }
        try? descriptor.close()
        writer = input.fileHandleForWriting
        process = runner
        output = log.fileHandleForReading
        output?.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { readiness.consume(data) }
        }
        // A live process alone does not indicate a working tun. Mihomo can
        // start successfully while logging a listener initialization failure.
        for _ in 0..<100 {
            guard running else { throw ProxyTunError.forwarder }
            if readiness.ready { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw ProxyTunError.forwarder
    }

    func stop() {
        try? writer?.close()
        writer = nil
        output?.readabilityHandler = nil
        output = nil
        process = nil
    }
}
