import Foundation

// Exercise NSXPC's descriptor encoding without registering the launch daemon.
private final class LocalService: NSObject, NSXPCListenerDelegate, ProxyTunService {
    private let pipe = Pipe()
    private var client: NSXPCConnection?
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection candidate: NSXPCConnection) -> Bool {
        client = candidate
        candidate.exportedInterface = NSXPCInterface(with: ProxyTunService.self)
        candidate.exportedObject = self
        candidate.resume()
        return true
    }
    func prepare(reply: @escaping (FileHandle?, String, Bool) -> Void) {
        pipe.fileHandleForWriting.write(Data([42]))
        reply(pipe.fileHandleForReading, "utun9876", true)
    }
    func activate(_ automatic: Bool, interceptDNS: Bool, excluding: String, reply: @escaping (Bool) -> Void) { reply(false) }
    func deactivate(reply: @escaping (Bool) -> Void) { reply(true) }
    func heartbeat(reply: @escaping (Bool) -> Void) { reply(true) }

    func checkTransfer() {
        let listener = NSXPCListener.anonymous()
        listener.delegate = self
        listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: ProxyTunService.self)
        connection.resume()
        let ready = DispatchSemaphore(value: 0)
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in fatalError(error.localizedDescription) } as! ProxyTunService
        proxy.prepare { descriptor, name, ipv6 in
            precondition(descriptor?.readData(ofLength: 1) == Data([42]) && name == "utun9876" && ipv6)
            ready.signal()
        }
        precondition(ready.wait(timeout: .now() + 3) == .success)
        connection.invalidate()
        listener.invalidate()
        print("PASS: app-to-service XPC descriptor transfer over isolated listener")
    }
}

private final class Fixture: ProxyTunDevice {
    let descriptor = FileHandle.nullDevice
    var name = "utun9876"
    var events: [String] = []
    var failOn: String?
    func configure(ipv6: Bool) throws { events.append("prepare") }
    func route(_ route: ProxyTunRoute) throws {
        events.append(route.cidr)
        if failOn == route.cidr { throw ProxyTunError.route }
    }
    func routeIPv6() throws { events.append("v6") }
    func interceptDNS() throws { events.append("dns") }
    func release() { events.append("release") }
}

@main enum ProxyTunChecks {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let service = LocalService()
        withExtendedLifetime(service) { service.checkTransfer() }
        for name in ["", "en0", "utun", "utun1 extra", "utun42\n", "utun9;echo", "utun９"] {
            precondition(!ProxyTunIdentity.isDevice(name))
        }
        for text in ["0.0.0.0/0", "192.168.0.1/24", "1.2.3.4/33", "1.2.3.4", "8.8.8.8/32;id", "::1/128",
                     String(repeating: "10.0.0.0/8 ", count: 9), "10.0.0.0\0x/8"] {
            precondition((try? ProxyTunRoute.plan(excluding: text)) == nil)
        }
        let routes = try ProxyTunRoute.plan(excluding: "10.0.0.0/8, 192.168.0.0/16\n172.16.0.0/12 10.1.0.0/16")
        let ranges = routes.map { UInt64($0.address)..<(UInt64($0.address) + (1 << (32 - $0.prefix))) }
        for (i, range) in ranges.enumerated() {
            precondition(ranges.dropFirst(i+1).allSatisfy { !$0.overlaps(range) })
        }
        let excluded: [UInt64] = [0x0a000001, 0x0affffff, 0xc0a80001, 0xac1fffff]
        for ip in excluded { precondition(!ranges.contains(where: { $0.contains(ip) })) }
        let volume = ranges.reduce(UInt64(0)) { $0 + UInt64($1.count) }
        precondition(volume == 4_294_967_296 - 16_777_216 - 65_536 - 1_048_576)
        print("PASS: strict CIDR subtraction, no overlaps, malformed routes and devices refused")

        let fixture = Fixture()
        let lease = try ProxyTunLease(device: fixture, ipv6: true)
        precondition(fixture.events == ["prepare"])
        try lease.activate(automatic: true, interceptDNS: true, excluding: "")
        precondition(fixture.events == ["prepare", "0.0.0.0/1", "128.0.0.0/1", "v6", "dns"])
        lease.release()
        lease.release()
        precondition(fixture.events.filter { $0 == "release" }.count == 1)
        let failure = Fixture()
        failure.failOn = "128.0.0.0/1"
        let failing = try ProxyTunLease(device: failure, ipv6: false)
        do { try failing.activate(automatic: true, interceptDNS: true, excluding: ""); fatalError("Expected failure") }
        catch ProxyTunError.route {}
        precondition(failure.events.last == "release" && !failure.events.contains("dns") && !failing.active)
        let manual = Fixture()
        let passive = try ProxyTunLease(device: manual, ipv6: false)
        try passive.activate(automatic: false, interceptDNS: true, excluding: "")
        precondition(manual.events == ["prepare"])
        print("PASS: two-phase activation, DNS ordering, manual mode, rollback and repeatable release")

        for stack in ProxyTunOptions.Stack.allCases {
            var options = ProxyTunOptions()
            options.stack = stack
            let input = Data(#"{"dns":{"enable":true,"listen":"0.0.0.0:53","nameserver":["127.0.0.1"],"default-nameserver":["127.0.0.1"],"enhanced-mode":"redir-host"},"secret":"PRIVATE","mixed-port":1234,"external-controller":"0.0.0.0:8080","proxies":[{"password":"PRIVATE"}]}"#.utf8)
            let data = try options.rendered(port: 19991, device: "utun9876", physical: "lo0", ipv6: false, profile: input)
            let config = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let tun = config["tun"] as! [String: Any]
            let dns = config["dns"] as! [String: Any]
            precondition(tun["file-descriptor"] as? Int == 3 && tun["auto-route"] as? Bool == false)
            precondition(tun["stack"] as? String == stack.rawValue.lowercased())
            precondition(dns["listen"] == nil && config["mixed-port"] == nil && config["external-controller"] == nil)
            precondition(data.range(of: Data("PRIVATE".utf8)) == nil)
            try data.write(to: directory.appendingPathComponent(stack.rawValue + ".json"))
            let changed = Data(#"{"dns":{"enable":true,"nameserver":["127.0.0.2"],"enhanced-mode":"fake-ip","fake-ip-range":"198.18.0.1/16"}}"#.utf8)
            let updated = try options.rendered(port: 19991, device: "utun9876", physical: "lo0", ipv6: false, profile: changed)
            precondition(updated.range(of: Data("127.0.0.2".utf8)) != nil && updated.range(of: Data("fake-ip".utf8)) != nil)
        }
        print("PASS: sanitized sidecar, actual DNS profile selection, no API or public port")
    }
}
