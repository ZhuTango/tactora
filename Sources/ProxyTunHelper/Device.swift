import Foundation
import SystemConfiguration

protocol ProxyTunDevice {
    var descriptor: FileHandle { get }
    var name: String { get }
    func configure(ipv6: Bool) throws
    func route(_ route: ProxyTunRoute) throws
    func routeIPv6() throws
    func interceptDNS() throws
    func release()
}

final class ProxyTunLease {
    private let device: ProxyTunDevice
    let ipv6: Bool
    private(set) var active = false
    private var closed = false
    var descriptor: FileHandle { device.descriptor }
    var name: String { device.name }

    init(device: ProxyTunDevice, ipv6: Bool) throws {
        guard ProxyTunIdentity.isDevice(device.name) else { throw ProxyTunError.device }
        self.device = device
        self.ipv6 = ipv6
        do { try device.configure(ipv6: ipv6) }
        catch { release(); throw error }
    }

    func activate(automatic: Bool, interceptDNS: Bool, excluding: String) throws {
        guard !active, !closed else { throw ProxyTunError.device }
        do {
            let plan = try ProxyTunRoute.plan(excluding: excluding)
            if automatic {
                for route in plan { try device.route(route) }
                if ipv6 { try device.routeIPv6() }
                if interceptDNS { try device.interceptDNS() }
            }
            active = true
        } catch {
            release()
            throw error
        }
    }

    func release() {
        guard !closed else { return }
        closed = true
        active = false
        device.release()
    }

    deinit { release() }
}

final class ProxyTunKernelDevice: ProxyTunDevice {
    let descriptor: FileHandle
    let name: String
    private var dns: SCDynamicStore?

    init() throws {
        let fd = socket(AF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL)
        guard fd >= 0 else { throw ProxyTunError.device }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var info = ctl_info()
        _ = withUnsafeMutableBytes(of: &info.ctl_name) { bytes in
            "com.apple.net.utun_control".withCString { strlcpy(bytes.baseAddress!, $0, bytes.count) }
        }
        // CTLIOCGINFO = _IOWR('N', 3, struct ctl_info); unavailable as a Swift macro.
        let request = UInt(0xc0004e03) | UInt(MemoryLayout<ctl_info>.size << 16)
        guard ioctl(fd, request, &info) == 0 else { throw ProxyTunError.device }
        var control = sockaddr_ctl()
        control.sc_len = UInt8(MemoryLayout<sockaddr_ctl>.size)
        control.sc_family = UInt8(AF_SYSTEM)
        control.ss_sysaddr = UInt16(AF_SYS_CONTROL)
        control.sc_id = info.ctl_id
        control.sc_unit = 0 // Allocate a new utun. Never open an existing interface.
        let result = withUnsafePointer(to: &control) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_ctl>.size))
            }
        }
        guard result == 0, let assigned = Self.name(of: fd) else { throw ProxyTunError.device }
        descriptor = handle
        name = assigned
    }

    private static func name(of fd: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: Int(IFNAMSIZ) + 1)
        var length = socklen_t(IFNAMSIZ)
        // UTUN_OPT_IFNAME
        guard getsockopt(fd, SYSPROTO_CONTROL, 2, &bytes, &length) == 0 else { return nil }
        let text = String(cString: bytes)
        return ProxyTunIdentity.isDevice(text) ? text : nil
    }

    private enum Tool: String { case route = "/sbin/route", interface = "/sbin/ifconfig" }

    private func run(_ tool: Tool, _ args: [String]) throws {
        guard Self.name(of: descriptor.fileDescriptor) == name else { throw ProxyTunError.device }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool.rawValue)
        process.arguments = args
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        guard done.wait(timeout: .now() + 2) == .success else {
            if process.isRunning { process.terminate() }
            throw ProxyTunError.route
        }
        guard process.terminationStatus == 0 else { throw ProxyTunError.route }
    }

    func configure(ipv6: Bool) throws {
        try run(.interface, [name, "inet", "198.18.0.1", "198.18.0.2", "netmask", "255.255.255.252", "mtu", "1500", "up"])
        if ipv6 { try run(.interface, [name, "inet6", "fdfe:dcba:9876::1", "prefixlen", "126", "up"]) }
    }

    func route(_ route: ProxyTunRoute) throws {
        try run(.route, ["-n", "add", "-inet", route.cidr, "-interface", name])
    }

    func routeIPv6() throws {
        try run(.route, ["-n", "add", "-inet6", "2000::/3", "-interface", name])
    }

    func interceptDNS() throws {
        // A session-owned supplemental resolver vanishes on exit, including a
        // daemon crash. Never rewrite persistent user DNS or network preferences.
        let key = "State:/Network/Service/\(UUID().uuidString)/DNS" as CFString
        let settings: [String: Any] = ["ServerAddresses": ["198.18.0.2"], "SupplementalMatchDomains": [""],
                                       "SupplementalMatchOrders": [1], "SearchOrder": 1]
        guard let store = SCDynamicStoreCreate(nil, "Tactora TUN" as CFString, nil, nil),
              SCDynamicStoreAddTemporaryValue(store, key, settings as CFDictionary) else { throw ProxyTunError.dns }
        dns = store
    }

    func release() {
        dns = nil
        // Interface-scoped routes disappear with the utun. Do not delete by
        // prefix: another network manager could have replaced that route.
        try? run(.interface, [name, "down"])
        try? descriptor.close()
    }
}
