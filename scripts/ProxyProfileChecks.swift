import Foundation

@main
struct ProxyProfileChecks {
    typealias Map = [String: Any]

    static func render(_ input: String, rules: [String] = []) throws -> Data {
        try ProxyProfile.render(source: Data(input.utf8), port: 29771, controller: 29772,
                                secret: "profile-test", mode: "rule", rules: rules)
    }

    static func rejected(_ input: String, rules: [String] = []) {
        do {
            _ = try render(input, rules: rules)
            fatalError("unexpectedly accepted invalid configuration")
        } catch {
            precondition(!error.localizedDescription.contains("private_value"))
        }
    }

    static func checkVergeImport(_ sample: Data) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("profiles", isDirectory: true)
        let index = root.appendingPathComponent("profiles.yaml")
        let yaml = folder.appendingPathComponent("demo.yaml")
        let link = "https://example.invalid/profile?token=private_value"
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        try sample.write(to: yaml)
        try sample.write(to: root.appendingPathComponent("outside.yaml"))

        func manifest(type: String = "remote", name: String = "示例", file: String = "demo.yaml",
                      url: String = link, extra: String = "") throws {
            let body = """
            current: active
            items:
              - {uid: Merge, type: merge, file: merge.yaml}
              - {uid: script, type: script, file: script.js}
              - {uid: other, type: local, file: missing.yaml}
              - uid: active
                type: \(type)
                name: \(name)
                file: '\(file)'
                url: '\(url)'
                option: {script: script}
            \(extra)
            """
            try Data(body.utf8).write(to: index)
        }
        func expectFailure() {
            do {
                _ = try ProxyProfile.vergeEntry(directory: root)
                fatalError("accepted an unsafe Verge import")
            } catch {
                precondition(!error.localizedDescription.contains("private_value"))
            }
        }
        try manifest()
        let remote = try ProxyProfile.vergeEntry(directory: root)
        precondition(remote.name == "示例" && remote.address?.absoluteString == link)
        precondition(remote.source == sample && remote.rules.isEmpty && remote.vergeSnapshot == nil)
        try manifest(type: "local", name: "null")
        let local = try ProxyProfile.vergeEntry(directory: root)
        precondition(local.address == nil && local.name == "Clash Verge" && local.source == sample && local.vergeSnapshot == nil)
        try manifest(name: "'\(link)'")
        let hidden = try ProxyProfile.vergeEntry(directory: root)
        precondition(hidden.name == "Clash Verge")
        let http = "http://example.invalid/private_value"
        try manifest(url: http)
        let plain = try ProxyProfile.vergeEntry(directory: root)
        precondition(plain.address?.absoluteString == http && plain.source == sample && plain.vergeSnapshot == nil)
        for invalid in ["", "null", "file:///private_value",
                        "https://private_value@example.invalid/"] {
            try manifest(url: invalid)
            let snapshot = try ProxyProfile.vergeEntry(directory: root)
            precondition(snapshot.address == nil && snapshot.source == sample && snapshot.vergeSnapshot == true)
        }
        try manifest(type: "script")
        expectFailure()
        try manifest(extra: "  - {uid: active, type: local, file: demo.yaml}")
        expectFailure()
        try manifest(file: "../outside.yaml")
        expectFailure()
        try manager.createSymbolicLink(at: folder.appendingPathComponent("link.yml"), withDestinationURL: yaml)
        try manifest(file: "link.yml")
        expectFailure()
        try manifest()
        try Data(count: ProxyFiles.limit + 1).write(to: yaml)
        expectFailure()
        try sample.write(to: yaml)
        let moved = root.appendingPathComponent("moved")
        try manager.moveItem(at: folder, to: moved)
        try manager.createSymbolicLink(at: folder, withDestinationURL: moved)
        expectFailure()
        print("PASS: active Verge profile only, HTTP, HTTPS or offline snapshot, private errors, duplicate and unsafe paths rejected")
    }

    static func main() async throws {
        let inline = """
        proxies:
          - {name: '🇯🇵 测试', type: socks5, server: 127.0.0.1, port: '9999', username: true, password: 012345, udp: true}
          - name: 007
            type: vmess
            server: example.org
            port: 443
            uuid: e289bb92-1c06-44d7-8c91-cdad8e2bceef
            alterId: 0
            cipher: auto
            tls: true
            network: ws
            certificate: file:///private_value
            private-key: /tmp/private_value
            ws-opts:
              path: /gateway
              headers: {Host: example.org}
              private-key: /tmp/private_value
        """
        let minimal = try render(inline)
        try checkVergeImport(Data(inline.utf8))
        let config = try JSONSerialization.jsonObject(with: minimal) as! Map
        let nodes = config["proxies"] as! [Map]
        precondition(nodes[0]["username"] as? String == "true" && nodes[0]["password"] as? String == "012345")
        precondition(nodes[0]["port"] as? Int == 9999 && nodes[0]["udp"] as? Bool == true)
        precondition(nodes[1]["name"] as? String == "007")
        precondition((nodes[1]["ws-opts"] as? Map)?["path"] as? String == "/gateway")
        precondition(config["rules"] as? [String] == ["MATCH,节点选择"])
        precondition((config["proxy-groups"] as! [Map])[0]["proxies"] as? [String] == ["🇯🇵 测试", "007"])
        let profile = inline + """

        allow-lan: true
        bind-address: '*'
        port: 1234
        mixed-port: 2345
        tun: {enable: true}
        external-controller: '0.0.0.0:9900'
        external-controller-unix: /tmp/private_value
        secret: private_value
        external-ui: private_value
        listeners: [{name: private_value}]
        dns: {enable: true, listen: '0.0.0.0:53'}
        geox-url: {geoip: 'https://private_value'}
        proxy-groups:
          - {name: '自动选择', type: url-test, proxies: ['🇯🇵 测试', '007'], url: 'https://private_value', interval: 1}
          - {name: '代理', type: select, proxies: [自动选择, '007', DIRECT]}
        rules:
          - DOMAIN-SUFFIX,example.org,代理
          - MATCH,DIRECT
        """
        let output = try render(profile, rules: ["DOMAIN,example.org,REJECT"])
        let result = try JSONSerialization.jsonObject(with: output) as! Map
        precondition(!String(decoding: output, as: UTF8.self).contains("private_value"))
        precondition(result["allow-lan"] as? Bool == false && result["bind-address"] as? String == "127.0.0.1")
        precondition(result["mixed-port"] as? Int == 29771 && result["port"] == nil)
        precondition(result["external-controller"] as? String == "127.0.0.1:29772")
        precondition(result["secret"] as? String == "profile-test")
        precondition((result["tun"] as! Map)["enable"] as? Bool == false)
        precondition((result["profile"] as! Map)["store-selected"] as? Bool == true)
        precondition((result["geox-url"] as! Map)["geosite"] as? String == "about:blank")
        precondition(result["rules"] as? [String] == ["DOMAIN,example.org,REJECT", "DOMAIN-SUFFIX,example.org,代理", "MATCH,DIRECT"])
        let geo = try render(profile, rules: ["GEOIP,CN,DIRECT,no-resolve", "GEOSITE,cn,DIRECT"])
        print("PASS: scalar types, node groups, rules, local ownership of listeners and file paths")
        for invalid in [
            "", "proxies: []", "private_value: [", "proxies: !!seq []", "proxies: &a [*a]",
            "proxies: [ { type: 'private_value' } ]", inline + "\nproxies: []",
            inline + "\n---\nprivate_value: 1", inline + "\nproxy-providers: { private_value: {} }",
            inline + "\nrule-providers: { private_value: {} }", inline + "\na: &a [*a]",
            inline + "\na: !!str private_value", inline + "\na: " + String(repeating: "[", count: 200),
            inline + "\nrules: [123]", inline + "\n# " + String(repeating: "a", count: 8 * 1024 * 1024)
        ] { rejected(invalid) }
        for badRule in ["", "MATCH", "MATCH,private_value", "RULE-SET,private_value,DIRECT",
                        "GEOSITE,../private_value,DIRECT", "IP-ASN,123,DIRECT", "SCRIPT,private_value,DIRECT"] {
            rejected(inline, rules: [badRule])
        }
        print("PASS: rejected malformed, excessive, ambiguous and externally sourced configurations")
        if CommandLine.arguments.count > 1 {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("test.yaml")
            var profiles = [minimal, output]
            let country = URL(fileURLWithPath: ".build/mihomo/country.mmdb")
            let sites = URL(fileURLWithPath: ".build/mihomo/geosite.dat")
            if ProcessInfo.processInfo.environment["PROXY_TEST_GEO"] == "1" {
                try await ProxyFiles.ensureGeo(for: geo, directory: directory)
                try await ProxyFiles.ensureGeo(for: geo, directory: directory)
                profiles.append(geo)
                print("PASS: pinned GEOIP and GEOSITE downloads and cache validation")
            } else if FileManager.default.fileExists(atPath: country.path), FileManager.default.fileExists(atPath: sites.path) {
                try FileManager.default.copyItem(at: country, to: directory.appendingPathComponent("Country.mmdb"))
                try FileManager.default.copyItem(at: sites, to: directory.appendingPathComponent("GeoSite.dat"))
                profiles.append(geo)
            }
            for data in profiles {
                try data.write(to: file)
                let core = Process()
                core.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
                core.arguments = ["-d", directory.path, "-f", file.path, "-t"]
                core.environment = ["HOME": directory.path]
                try core.run()
                core.waitUntilExit()
                precondition(core.terminationStatus == 0)
            }
            print("PASS: isolated Mihomo -t with \(profiles.count) synthetic profiles")
        }
    }
}
