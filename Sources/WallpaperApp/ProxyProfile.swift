import Foundation
import Darwin
import ProxyYAML

/// Import only outbound settings. Never pass a downloaded file directly to the core,
/// even for -t. JSON is a YAML subset and prevents any scalar becoming a new key.
enum ProxyProfile {
    private typealias Map = [String: Any]

    private struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Only called after explicit import confirmation. Read the active profile's
    /// original YAML, never the merged runtime configuration or its scripts.
    static func vergeEntry(directory: URL) throws -> ProxyEntry {
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let failure = Invalid("无法读取 Clash Verge 当前配置，请确认已选择本地或远程 YAML 配置。")
        guard directory.isFileURL else { throw failure }
        let root = open(directory.path, directoryFlags)
        guard root >= 0 else { throw failure }
        defer { close(root) }

        func file(_ name: String, in parent: Int32) throws -> Data {
            // Open relative to an already-open directory. A link swap between
            // a separate path check and read must not escape the profile folder.
            guard !name.contains("/"), !name.contains("\\"),
                  ["yaml", "yml"].contains((name as NSString).pathExtension.lowercased()) else { throw failure }
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw failure }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, info.st_size <= ProxyFiles.limit,
                  let data = try? handle.read(upToCount: ProxyFiles.limit + 1),
                  data.count == info.st_size else { throw failure }
            return data
        }

        var reader = Reader()
        let index = try reader.parse(file("profiles.yaml", in: root))
        guard let current = index["current"] as? String, !current.isEmpty, current != "null", current != "~",
              let items = index["items"] as? [Map] else { throw failure }
        let selected = items.filter { $0["uid"] as? String == current }
        guard selected.count == 1, let item = selected.first,
              let type = item["type"] as? String, ["remote", "local"].contains(type),
              let filename = item["file"] as? String else { throw failure }
        let folder = openat(root, "profiles", directoryFlags)
        guard folder >= 0 else { throw failure }
        defer { close(folder) }
        let source = try file(filename, in: folder)
        // The file is already local. Keep a refresh URL only for supported web subscriptions.
        let address = type == "remote" ? (try? ProxyFiles.subscriptionURL(item["url"] as? String ?? "")) : nil
        let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let usable = !name.isEmpty && name != "null" && name != "~" && !name.contains("://") && !name.contains("?")
        var entry = ProxyEntry(source: source, name: usable ? name : "Clash Verge", address: address)
        if type == "remote", address == nil { entry.vergeSnapshot = true }
        return entry
    }

    static func render(source: Data, port: Int, controller: Int, secret: String, mode: String, rules: [String]) throws -> Data {
        guard (1...65535).contains(port), (1...65535).contains(controller), port != controller,
              !secret.isEmpty, ["rule", "global", "direct"].contains(mode) else {
            throw Invalid("方寸代理端口、控制密钥或模式无效。")
        }
        var reader = Reader()
        let input = try reader.parse(source)
        for key in ["proxy-providers", "rule-providers", "sub-rules"] where input[key] != nil {
            guard let entries = input[key] as? Map, entries.isEmpty else {
                throw Invalid("暂不支持外部节点或规则集。请导出包含内联节点和规则的 Clash 配置。")
            }
        }
        guard let proxies = input["proxies"] as? [Map], !proxies.isEmpty else {
            throw Invalid("缺少内联节点。请使用包含 proxies 的 Clash 或 Mihomo YAML 配置。")
        }
        let nodes = try proxies.map(proxy)
        let names = nodes.compactMap { $0["name"] as? String }
        var groups: [Map] = []
        if let raw = input["proxy-groups"] {
            guard let list = raw as? [Map] else { throw Invalid("代理分组格式不正确。") }
            groups = try list.map(group)
        }
        if groups.isEmpty {
            let occupied = Set(names)
            var name = "节点选择"
            var index = 1
            while occupied.contains(name) {
                index += 1
                name = "节点选择 \(index)"
            }
            groups = [["name": name, "type": "select", "proxies": names]]
        }
        let groupNames = groups.compactMap { $0["name"] as? String }
        let all = names + groupNames
        guard Set(all).count == all.count else { throw Invalid("节点或分组名称重复。") }
        let policies = Set(all + ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL"])
        let original = input["rules"] ?? [String]()
        guard let listed = original as? [String] else { throw Invalid("规则必须是字符串列表。") }
        var routing = try (rules + listed).map { try rule($0, policies: policies) }
        if listed.isEmpty && !routing.contains(where: { $0.hasPrefix("MATCH,") }) {
            routing.append("MATCH," + groupNames[0])
        }
        let config: Map = [
            "mixed-port": port, "allow-lan": false, "bind-address": "127.0.0.1",
            "external-controller": "127.0.0.1:\(controller)", "secret": secret,
            "tun": ["enable": false], "mode": mode, "profile": ["store-selected": true],
            // Only ProxyFiles may download pinned, checksum-verified databases.
            // Mihomo otherwise attempts its own download even in validation mode.
            "geox-url": ["geoip": "about:blank", "mmdb": "about:blank", "asn": "about:blank", "geosite": "about:blank"],
            "geo-auto-update": false, "log-level": "warning",
            "proxies": nodes, "proxy-groups": groups, "rules": routing
        ]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func name(_ item: Map) throws -> String {
        guard let name = item["name"] as? String, !name.isEmpty, name.utf8.count <= 1024,
              !name.contains(","), !name.utf8.contains(where: { $0 < 32 || $0 == 127 }) else {
            throw Invalid("节点或分组名称不能为空，也不能包含英文逗号或控制字符。")
        }
        return name
    }

    private static func group(_ item: Map) throws -> Map {
        guard let type = item["type"] as? String, ["select", "url-test", "fallback", "load-balance"].contains(type),
              let members = item["proxies"] as? [String], !members.isEmpty, item["use"] == nil else {
            throw Invalid("分组需列出内联节点，类型支持 select、url-test、fallback 和 load-balance。")
        }
        var result: Map = ["name": try name(item), "type": type, "proxies": members]
        if type != "select" {
            // Do not let an import turn health checks into arbitrary HTTP requests.
            result["url"] = "https://www.gstatic.com/generate_204"
            result["interval"] = 300
            result["lazy"] = true
        }
        return result
    }

    private static let ruleTypes: Set<String> = [
        "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "DOMAIN-REGEX", "DOMAIN-WILDCARD",
        "GEOIP", "GEOSITE", "SRC-GEOIP", "IP-CIDR", "IP-CIDR6", "IP-SUFFIX",
        "SRC-IP-CIDR", "SRC-IP-SUFFIX", "SRC-PORT", "DST-PORT",
        "PROCESS-NAME", "PROCESS-NAME-REGEX", "PROCESS-NAME-WILDCARD", "NETWORK", "DSCP"
    ]

    private static let geoName = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_@!.")

    private static func rule(_ text: String, policies: Set<String>) throws -> String {
        guard text.utf8.count <= 8192 else { throw Invalid("分流规则过长。") }
        let parts = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let match = parts[0] == "MATCH"
        guard !parts.contains(""), !text.utf8.contains(where: { $0 < 32 || $0 == 127 }),
              match ? parts.count == 2 : ruleTypes.contains(parts[0]) &&
                  (parts.count == 3 || (parts.count == 4 && parts[3] == "no-resolve")),
              policies.contains(parts[match ? 1 : 2]) else {
            throw Invalid("存在不支持的分流规则或目标，请检查规则类型、字段和分组名称。")
        }
        if ["GEOIP", "GEOSITE", "SRC-GEOIP"].contains(parts[0]),
           parts[1].rangeOfCharacter(from: geoName.inverted) != nil {
            throw Invalid("地理规则仅支持内置数据集的分组名称。")
        }
        return parts.joined(separator: ",")
    }

    // Scalars stay strings through parsing, including numeric passwords, UUIDs
    // and names. Convert only explicitly typed protocol fields.
    private static let proxyTypes: Set<String> = [
        "socks5", "http", "ss", "ssr", "vmess", "vless", "trojan", "snell",
        "hysteria", "hysteria2", "tuic", "anytls"
    ]
    private static let strings: Set<String> = [
        "username", "password", "uuid", "cipher", "flow", "network", "servername", "sni",
        "client-fingerprint", "fingerprint", "packet-encoding", "encryption", "ip-version",
        "obfs", "obfs-param", "protocol", "protocol-param", "psk", "auth", "auth-str", "ports",
        "obfs-password", "up", "down", "token", "congestion-controller", "udp-relay-mode"
    ]
    private static let booleans: Set<String> = [
        "udp", "tls", "skip-cert-verify", "tfo", "mptcp", "xudp", "packet-addr",
        "disable-sni", "reduce-rtt", "fast-open", "global-padding", "authenticated-length"
    ]
    private static let nestedKeys: [String: Set<String>] = [
        "ws-opts": ["path", "early-data-header-name", "max-early-data", "headers"],
        "grpc-opts": ["grpc-service-name"], "h2-opts": ["host", "path"],
        "http-opts": ["method", "path", "headers"], "reality-opts": ["public-key", "short-id"],
        "plugin-opts": ["mode", "host", "path", "headers", "tls", "skip-cert-verify", "mux", "password"],
        "obfs-opts": ["mode", "host"]
    ]

    private static func flag(_ value: String) throws -> Bool {
        switch value.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: throw Invalid("节点开关值无效。")
        }
    }

    private static func proxy(_ item: Map) throws -> Map {
        guard let type = item["type"] as? String, proxyTypes.contains(type),
              let host = item["server"] as? String, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, !host.contains("/"),
              let rawPort = item["port"] as? String, let port = Int(rawPort), (1...65535).contains(port) else {
            throw Invalid("节点类型不支持，或服务器地址、端口无效。")
        }
        var result: Map = ["name": try name(item), "type": type, "server": host, "port": port]
        for (key, value) in item {
            if strings.contains(key) || booleans.contains(key) {
                guard let raw = value as? String else { throw Invalid("节点参数格式不正确。") }
                if booleans.contains(key) {
                    result[key] = try flag(raw)
                } else {
                    result[key] = raw
                }
            } else if ["alterId", "alter-id", "version", "hop-interval"].contains(key) {
                guard let raw = value as? String, let number = Int(raw) else { throw Invalid("节点数字参数无效。") }
                result[key] = number
            } else if key == "alpn" {
                result[key] = value as? [String]
            } else if key == "plugin" {
                guard let plugin = value as? String, ["obfs", "v2ray-plugin", "shadow-tls"].contains(plugin) else {
                    throw Invalid("不支持此节点插件。")
                }
                result[key] = plugin
            } else if let allowed = nestedKeys[key], let options = value as? Map {
                var safe: Map = [:]
                for (setting, field) in options where allowed.contains(setting) {
                    if setting == "headers", let headers = field as? Map {
                        safe[setting] = headers.filter { $0.value is String || $0.value is [String] }
                    } else if ["tls", "skip-cert-verify", "mux"].contains(setting), let raw = field as? String {
                        safe[setting] = try flag(raw)
                    } else if setting == "max-early-data", let raw = field as? String {
                        safe[setting] = Int(raw)
                    } else if field is String || field is [String] {
                        safe[setting] = field
                    }
                }
                result[key] = safe
            }
        }
        return result
    }

    // Read one bounded tree. An event parser lets us reject aliases and tags
    // before constructing objects, and detect duplicate keys before overwrites.
    private struct Reader {
        private var parser = yaml_parser_t()
        private var remaining = 200_000
        private enum Token { case scalar(String), map, endMap, list, endList, start, document, endDocument, end }

        mutating func parse(_ source: Data) throws -> Map {
            guard !source.isEmpty, source.count <= 8 * 1024 * 1024 else {
                throw Invalid("配置为空或超过 8 MB。")
            }
            guard yaml_parser_initialize(&parser) != 0 else { throw Invalid("无法初始化 YAML 解析器。") }
            defer { yaml_parser_delete(&parser) }
            return try source.withUnsafeBytes { buffer in
                yaml_parser_set_input_string(&parser, buffer.bindMemory(to: UInt8.self).baseAddress!, buffer.count)
                guard case .start = try next(), case .document = try next(),
                      let result = try read(next(), depth: 0) as? Map,
                      case .endDocument = try next(), case .end = try next() else {
                    throw Invalid("请导入单个 YAML 配置文档。")
                }
                return result
            }
        }

        private mutating func next() throws -> Token {
            remaining -= 1
            guard remaining >= 0 else { throw Invalid("配置项过多。") }
            var event = yaml_event_t()
            guard yaml_parser_parse(&parser, &event) != 0 else {
                throw Invalid("YAML 格式错误，请检查第 \(parser.problem_mark.line + 1) 行。")
            }
            defer { yaml_event_delete(&event) }
            switch event.type {
            case YAML_STREAM_START_EVENT: return .start
            case YAML_STREAM_END_EVENT: return .end
            case YAML_DOCUMENT_START_EVENT: return .document
            case YAML_DOCUMENT_END_EVENT: return .endDocument
            case YAML_MAPPING_START_EVENT where event.data.mapping_start.tag == nil: return .map
            case YAML_MAPPING_END_EVENT: return .endMap
            case YAML_SEQUENCE_START_EVENT where event.data.sequence_start.tag == nil: return .list
            case YAML_SEQUENCE_END_EVENT: return .endList
            case YAML_SCALAR_EVENT where event.data.scalar.tag == nil:
                let scalar = event.data.scalar
                let bytes = UnsafeBufferPointer(start: scalar.value, count: scalar.length)
                guard !bytes.contains(0) else { throw Invalid("配置含空字符。") }
                return .scalar(String(decoding: bytes, as: UTF8.self))
            default: throw Invalid("不支持 YAML 别名或自定义标签，请先展开配置。")
            }
        }

        private mutating func read(_ token: Token, depth: Int) throws -> Any {
            guard depth <= 24 else { throw Invalid("配置嵌套过深。") }
            switch token {
            case .scalar(let string): return string
            case .list:
                var list: [Any] = []
                while true {
                    let element = try next()
                    if case .endList = element { return list }
                    list.append(try read(element, depth: depth + 1))
                }
            case .map:
                var map: Map = [:]
                while true {
                    let token = try next()
                    if case .endMap = token { return map }
                    guard case .scalar(let key) = token, key != "<<", map[key] == nil else {
                        throw Invalid("YAML 键重复或格式无效。")
                    }
                    map[key] = try read(next(), depth: depth + 1)
                }
            default: throw Invalid("YAML 结构无效。")
            }
        }
    }
}
