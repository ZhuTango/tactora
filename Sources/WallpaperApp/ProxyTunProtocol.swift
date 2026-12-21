import Foundation
import Security
import CryptoKit
import SystemConfiguration

/// The daemon never receives an executable, profile, port, route destination,
/// gateway or interface name. It vends a single system-assigned device.
@objc protocol ProxyTunService {
    func prepare(reply: @escaping (FileHandle?, String, Bool) -> Void)
    func activate(_ automatic: Bool, interceptDNS: Bool, excluding: String, reply: @escaping (Bool) -> Void)
    func deactivate(reply: @escaping (Bool) -> Void)
    func heartbeat(reply: @escaping (Bool) -> Void)
}

enum ProxyTunError: Error, LocalizedError, Equatable {
    case unavailable, invalidExclusions, permission, signature, device, route, core, forwarder, dns, network, interrupted

    func text(_ english: Bool) -> String {
        switch self {
        case .unavailable: return english ? "Start the proxy core first." : "请先启动代理内核。"
        case .invalidExclusions: return english ? "Use up to eight IPv4 CIDRs (/8–/32), with at most 96 resulting routes." : "请输入最多 8 个 IPv4 网段（/8 至 /32），拆分后不得超过 96 条路由。"
        case .permission: return english ? "Allow the background service in System Settings, then try again." : "请在系统设置中允许方寸后台服务，然后重新开启。"
        case .signature: return english ? "A stable signing certificate is required for TUN." : "虚拟网卡需要使用固定证书签名的方寸。"
        case .device: return english ? "Cannot create the virtual interface. Check the service and other VPNs." : "无法创建虚拟网卡，请检查辅助服务与其他 VPN。"
        case .route: return english ? "Route setup failed. Check for other VPNs or conflicting routes." : "添加路由失败，请检查其他 VPN 或冲突路由。"
        case .core: return english ? "Failed to bind the proxy core to the physical interface." : "无法将代理内核绑定到实际网卡。"
        case .forwarder: return english ? "The TUN transport did not start. No routes were activated." : "虚拟网卡转发进程启动失败，未接管路由。"
        case .dns: return english ? "Choose DNS servers that do not use the system resolver." : "请设置独立的 DNS 服务器，避免向系统解析器重复转发。"
        case .network: return english ? "Connect to Wi-Fi or Ethernet and disconnect other VPNs first." : "请先连接 Wi-Fi 或以太网，并断开其他 VPN。"
        case .interrupted: return english ? "TUN disconnected. Check the background service." : "虚拟网卡连接已断开，请检查后台服务。"
        }
    }

    var errorDescription: String? { text(Locale.preferredLanguages.first?.hasPrefix("zh") == false) }
}

enum ProxyTunIdentity {
    static let app = "local.tango.macbglive"
    static let label = app + ".proxy-tun"
    static let plist = label + ".plist"

    static func requirement(_ identifier: String) throws -> String {
        var code: SecCode?, executable: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &executable) == errSecSuccess, let executable,
              SecCodeCopySigningInformation(executable, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let leaf = ((info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else {
            throw ProxyTunError.signature
        }
        let fingerprint = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        return "identifier \"\(identifier)\" and certificate leaf = H\"\(fingerprint)\""
    }

    static func isDevice(_ name: String) -> Bool {
        name.hasPrefix("utun") && (5...10).contains(name.utf8.count) && name.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) }
    }

    static func physicalInterface() -> String? {
        guard let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let name = state["PrimaryInterface"] as? String, name.hasPrefix("en"),
              (3...10).contains(name.utf8.count), name.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }),
              if_nametoindex(name) != 0 else { return nil }
        return name
    }

    static func hasIPv6(_ interface: String) -> Bool {
        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        return state?["PrimaryInterface"] as? String == interface
    }
}

/// Starting from two split default routes, omit excluded networks. No user
/// value is interpolated into a privileged command, even after XPC validation.
struct ProxyTunRoute: Equatable {
    let address: UInt32
    let prefix: Int

    private static func mask(_ prefix: Int) -> UInt32 { UInt32.max << (32 - prefix) }
    var cidr: String {
        let octets = [24,16,8,0].map { String((address >> $0) & 255) }
        return octets.joined(separator: ".") + "/\(prefix)"
    }

    static func plan(excluding input: String) throws -> [Self] {
        guard input.utf8.count <= 512 else { throw ProxyTunError.invalidExclusions }
        let fields = input.split { $0.isWhitespace || $0 == "," }
        guard fields.count <= 8 else { throw ProxyTunError.invalidExclusions }
        var routes = [Self(address: 0, prefix: 1), Self(address: 1 << 31, prefix: 1)]
        for field in fields {
            let parts = field.split(separator: "/", omittingEmptySubsequences: false)
            var ip = in_addr()
            guard parts.count == 2, !parts[0].utf8.contains(0), inet_pton(AF_INET, String(parts[0]), &ip) == 1,
                  let length = Int(parts[1]), (8...32).contains(length) else { throw ProxyTunError.invalidExclusions }
            let target = UInt32(bigEndian: ip.s_addr)
            guard target & mask(length) == target else { throw ProxyTunError.invalidExclusions }
            routes = routes.flatMap { network -> [Self] in
                guard (network.address ^ target) & mask(min(length, network.prefix)) == 0 else { return [network] }
                if length <= network.prefix { return [] }
                return ((network.prefix + 1)...length).map {
                    Self(address: (target & mask($0)) ^ (1 << (32 - $0)), prefix: $0)
                }
            }
            guard routes.count <= 96 else { throw ProxyTunError.invalidExclusions }
        }
        return routes
    }
}
