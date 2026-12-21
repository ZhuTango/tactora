import Foundation
import Darwin

struct ProxyRuleProbe {
    var host = ""
    var ip = ""
    var port = ""
    var process = ""

    struct Hit {
        let rule: String?
        let uncertain: Bool
    }

    func firstHit(in rules: [String]) -> Hit {
        let domain = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var uncertain = false
        for rule in rules {
            let fields = rule.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2 else { continue }
            let value = fields[1].lowercased()
            let matches: Bool
            switch fields[0] {
            case "MATCH": matches = true
            case "DOMAIN": matches = domain == value
            case "DOMAIN-SUFFIX": matches = domain == value || domain.hasSuffix("." + value)
            case "DOMAIN-KEYWORD": matches = domain.contains(value)
            case "PROCESS-NAME": matches = process.lowercased() == value
            case "IP-CIDR", "IP-CIDR6":
                if ip.isEmpty && !domain.isEmpty && fields.last != "no-resolve" { uncertain = true }
                matches = Self.inRange(ip: ip, network: value)
            case "DST-PORT":
                let limits = value.split(separator: "-").compactMap { Int($0) }
                matches = Int(port).map { number in
                    guard let first = limits.first, let last = limits.last else { return false }
                    return number >= first && number <= last
                } ?? false
            default: uncertain = true; continue
            }
            if matches { return Hit(rule: rule, uncertain: uncertain) }
        }
        return Hit(rule: nil, uncertain: uncertain)
    }

    private static func inRange(ip: String, network: String) -> Bool {
        let parts = network.split(separator: "/")
        guard parts.count == 2, let bits = Int(parts[1]) else { return false }
        let family = ip.contains(":") ? AF_INET6 : AF_INET
        let count = family == AF_INET ? 4 : 16
        var first = [UInt8](repeating: 0, count: count), second = first
        guard (0...(count * 8)).contains(bits), inet_pton(family, ip, &first) == 1,
              inet_pton(family, String(parts[0]), &second) == 1 else { return false }
        for index in 0..<bits {
            let mask: UInt8 = 128 >> (index % 8)
            if (first[index / 8] & mask) != (second[index / 8] & mask) { return false }
        }
        return true
    }
}
