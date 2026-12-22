import Foundation
import Darwin

@main
struct ProxyEngineChecks {
    static let files = FileManager.default

    static func vergeHTTP(binaries: URL, source: Data, updated: Data) async throws {
        let verge = binaries.appendingPathComponent("模拟 Verge")
        let profiles = verge.appendingPathComponent("profiles")
        let directory = binaries.appendingPathComponent("离线迁移")
        let library = directory.appendingPathComponent("profiles.plist")
        let address = "http://example.invalid/private_value"
        let index = """
        current: demo
        items:
          - uid: demo
            type: remote
            name: '\(address)'
            url: '\(address)'
            file: demo.yaml
        """
        try files.createDirectory(at: profiles, withIntermediateDirectories: true)
        try Data(index.utf8).write(to: verge.appendingPathComponent("profiles.yaml"))
        try source.write(to: profiles.appendingPathComponent("demo.yaml"))
        let fixture = Subscription(address: address, responses: [updated])
        let engine = ProxyEngine(directory: directory, binaries: binaries, download: { try await fixture.fetch($0) })
        try await engine.load()
        try await engine.importVerge(verge)
        let entry = await engine.library.current!
        check(entry.source == source && entry.address?.absoluteString == address,
              "HTTP subscription must import local data and retain its address")
        let stored = try ProxyLibrary.load(in: directory).current!
        check(stored.address == entry.address && !stored.name.contains("private_value"), "subscription metadata")
        check(try permissions(library) == 0o600, "private subscription library")
        try await engine.start(onExit: {})
        let api = await engine.state().api!
        let snapshot = try await api.snapshot()
        check(snapshot.groups.first { $0.name == "线路" }?.nodes.contains("测试节点") == true, "offline node missing")
        check(await fixture.responses.count == 1, "Verge import should use local data without downloading")
        try await engine.refresh(entry.id)
        check(await fixture.responses.isEmpty, "manual refresh did not download")
        let refreshed = try ProxyLibrary.load(in: directory).current!
        check(refreshed.id == entry.id && refreshed.address == entry.address && refreshed.source == updated,
              "Verge refresh lost subscription identity")
        check(try await api.snapshot().groups.first?.name == "试用", "Verge subscription hot reload")
        let runtime = try Data(contentsOf: directory.appendingPathComponent("config.yaml"))
        check(runtime.range(of: Data("private_value".utf8)) == nil, "HTTP token leaked into core config")
        try await engine.stop()
        print("PASS: Clash Verge HTTP subscription imported offline, retained privately and refreshed on demand")
    }

    actor Subscription {
        let address: String
        var responses: [Data?]

        init(address: String, responses: [Data?]) {
            self.address = address
            self.responses = responses
        }

        func fetch(_ url: URL) throws -> Data {
            precondition(url.absoluteString == address && !responses.isEmpty)
            guard let data = responses.removeFirst() else { throw URLError(.notConnectedToInternet) }
            return data
        }
    }

    static func subscriptions(scheme: String, binaries: URL, first: Data, updated: Data, invalid: Data) async throws {
        let address = "\(scheme)://test.invalid/sub?token=PRIVATE"
        let fixture = Subscription(address: address, responses: [first, updated, invalid, nil, first])
        let directory = binaries.appendingPathComponent("模拟订阅-\(scheme)")
        let library = directory.appendingPathComponent("profiles.plist")
        let engine = ProxyEngine(directory: directory, binaries: binaries, download: { try await fixture.fetch($0) })
        try await engine.load()
        try await engine.subscribe(" " + address + "\n", name: " 本地测试 ")
        let initial = await engine.library.current!
        check(initial.source == first && initial.name == "本地测试", "subscription import")
        check(initial.address?.absoluteString == address, "subscription address")
        try await engine.start(onExit: {})
        let api = await engine.state().api!
        try await engine.refresh(initial.id)
        let good = await engine.library.current!
        check(good.source == updated && good.id == initial.id, "subscription refresh")
        check(try await api.snapshot().groups.first?.name == "试用", "subscription hot reload")
        let saved = try Data(contentsOf: library)
        for failure in ["invalid profile", "network failure"] {
            await reject { try await engine.refresh(initial.id) }
            let kept = await engine.library.current!
            check(kept.source == updated && kept.updated == good.updated, failure + " changed library")
            check(try Data(contentsOf: library) == saved, failure + " changed disk")
            check(try await api.snapshot().groups.first?.name == "试用", failure + " changed core")
        }
        try await engine.subscribe(address, name: "重复添加")
        let final = try ProxyLibrary.load(in: directory)
        check(final.entries.count == 1 && final.selected == initial.id, "duplicate subscription")
        check(final.current?.source == first && final.current?.name == initial.name, "refresh on duplicate")
        check(try await api.snapshot().groups.first?.name == "线路", "duplicate subscription hot reload")
        check(await fixture.responses.isEmpty, "unexpected number of subscription requests")
        try await engine.stop()
        print("PASS: simulated \(scheme.uppercased()) subscription import, refresh, error recovery and deduplication")
    }

    static func check(_ condition: Bool, _ description: String, line: UInt = #line) {
        precondition(condition, description, line: line)
    }

    static func reject(_ operation: () async throws -> Void, line: UInt = #line) async {
        do {
            try await operation()
            fatalError("operation should have been rejected", line: line)
        } catch {
            check(!error.localizedDescription.contains("PRIVATE"), "private information in error", line: line)
        }
    }

    static func permissions(_ file: URL) throws -> Int {
        let attributes = try files.attributesOfItem(atPath: file.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // Only the exact temporary binaries descended from this test may be signaled.
    static func child(of parent: pid_t, executable: URL) -> pid_t {
        var pids = [pid_t](repeating: 0, count: 16)
        let count = pids.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
        check(count > 0, "no children")
        for pid in pids.prefix(Int(count)) where pid > 1 {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, 4096) > 0 else { continue }
            if String(cString: path) == executable.resolvingSymlinksInPath().path { return pid }
        }
        fatalError("temporary executable not found")
    }

    // Use the app's actual mixed port. Avoid HTTP clients that may bypass a proxy for localhost.
    static func roundTrip(port: Int, destination: Int, duringConnection: () async throws -> Void = {}) async throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        check(fd >= 0, "socket")
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { raw in
            raw.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        check(connected, "mixed port offline")
        func write(_ string: String) {
            let bytes = Array(string.utf8)
            check(send(fd, bytes, bytes.count, 0) == bytes.count, "send")
        }
        func read() -> String {
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = recv(fd, &bytes, bytes.count, 0)
            check(count > 0, "receive")
            return String(decoding: bytes.prefix(count), as: UTF8.self)
        }
        let host = "127.0.0.1:\(destination)"
        write("CONNECT \(host) HTTP/1.1\r\nHost: \(host)\r\n\r\n")
        var header = read()
        while !header.contains("\r\n\r\n") && header.utf8.count < 4096 { header += read() }
        check(header.hasPrefix("HTTP/1.1 200"), "HTTP CONNECT")
        try await duringConnection()
        write("PING")
        var reply = read()
        while reply.utf8.count < 4 { reply += read() }
        check(reply == "PONG", "incorrect echo")
    }

    static func advanced(binaries: URL, first: URL, second: URL) async throws {
        let directory = binaries.appendingPathComponent("advanced")
        let file = binaries.appendingPathComponent("providers.yaml")
        let mrs = binaries.appendingPathComponent("domains.mrs")
        let text = binaries.appendingPathComponent("domains.txt")
        try Data("+.example.org\n".utf8).write(to: text)
        let process = Process()
        process.executableURL = binaries.appendingPathComponent("mihomo")
        process.arguments = ["convert-ruleset", "domain", "text", text.path, mrs.path]
        try process.run()
        process.waitUntilExit()
        check(process.terminationStatus == 0, "MRS test fixture")
        let source = """
        proxy-providers:
          sample:
            type: http
            url: https://providers.example.org/items?token=PRIVATE
            path: /tmp/PRIVATE
            override: {interface-name: danger}
        proxy-groups:
          - {name: Routes, type: select, use: [sample], proxies: [DIRECT]}
        rule-providers:
          custom: {type: http, behavior: domain, url: 'https://providers.example.org/rules?token=PRIVATE'}
          compact: {type: http, behavior: domain, format: mrs, url: 'https://providers.example.org/compact?token=PRIVATE'}
          addresses: {type: http, behavior: ipcidr, format: text, url: 'https://providers.example.org/address?token=PRIVATE'}
        rules:
          - RULE-SET,custom,Routes
          - RULE-SET,compact,DIRECT
          - RULE-SET,addresses,REJECT,no-resolve
          - MATCH,Routes
        """
        try Data(source.utf8).write(to: file)
        let engine = ProxyEngine(directory: directory, binaries: binaries, download: { url in
            switch url.path {
            case "/items": return Data("proxies: [{name: Remote, type: socks5, server: 127.0.0.1, port: 9, interface-name: danger}]".utf8)
            case "/rules": return Data("payload: ['+.example.net']".utf8)
            case "/compact": return try Data(contentsOf: mrs)
            case "/address": return Data("# fixture\n192.0.2.0/24\n".utf8)
            default: fatalError("unexpected request")
            }
        })
        try await engine.load()
        try await engine.importFile(file)
        var entry = await engine.library.current!
        check(entry.resources?.count == 4 && entry.nodeCount == 1 && entry.updatable, "provider snapshot")
        try await engine.start(onExit: {})
        let runtime = await engine.runtimeConfigURL
        let api = await engine.state().api!
        check(try await api.snapshot().groups.first { $0.name == "Routes" }?.nodes.contains("Remote") == true, "provider members missing")
        let actual = try String(contentsOf: runtime, encoding: .utf8)
        check(!actual.contains("PRIVATE") && !actual.contains("danger") && !actual.contains("providers.example.org"), "provider privacy")
        let patch = "prepend-rules:\n  - DOMAIN,example.edu,DIRECT"
        entry.overrideYAML = Data(patch.utf8)
        entry.updateHours = 6
        try await engine.replace(entry)
        check(try await api.snapshot().rules.first?.contains("example.edu") == true, "override")
        var broken = await engine.library.current!
        broken.overrideYAML = Data("tun: {enable: true}".utf8)
        let rejected = broken
        await reject { try await engine.replace(rejected) }
        check(try await api.snapshot().rules.first?.contains("example.edu") == true, "bad override replaced working rules")
        try await engine.revert(entry.id)
        check(try await api.snapshot().rules.first?.contains("example.edu") == false, "profile revert")
        var dns = ProxyDNSSettings()
        dns.advanced = true
        dns.fakeIP = true
        dns.splitByRegion = false
        dns.domestic = "tls://1.1.1.1"
        dns.excluded = "+.test"
        try await engine.changeDNS(dns)
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: runtime)) as! [String: Any]
        let settings = config["dns"] as! [String: Any]
        check(settings["enhanced-mode"] as? String == "fake-ip" && settings["fake-ip-filter"] as? [String] == ["+.test"], "fake IP DNS")
        dns.domestic = "file:///tmp/PRIVATE"
        let invalid = dns
        await reject { try await engine.changeDNS(invalid) }
        try await engine.stop()
        let offline = ProxyEngine(directory: directory, binaries: binaries, download: { _ in fatalError("expected cached providers") })
        try await offline.load()
        try await offline.start(onExit: {})
        try await offline.stop()
        try await offline.importFile(first)
        try await offline.merge(entry.id)
        check(await offline.library.current?.nodeCount == 2, "merged node count")
        let verge = binaries.appendingPathComponent("multiple")
        let profiles = verge.appendingPathComponent("profiles")
        try files.createDirectory(at: profiles, withIntermediateDirectories: true)
        try Data(contentsOf: first).write(to: profiles.appendingPathComponent("first.yaml"))
        try Data(contentsOf: second).write(to: profiles.appendingPathComponent("second.yaml"))
        let list = """
        current: two
        items:
          - {uid: one, type: local, name: A, file: first.yaml}
          - {uid: Merge, type: merge, name: ignored, file: ignored.yaml}
          - {uid: two, type: remote, name: B, file: second.yaml, url: 'https://example.invalid/up', extra: {total: 20, download: 3}}
        """
        try Data(list.utf8).write(to: verge.appendingPathComponent("profiles.yaml"))
        try await offline.importAllVerge(verge)
        try await offline.importAllVerge(verge)
        let batch = await offline.library
        check(batch.entries.count == 5 && batch.current?.name == "B" && batch.current?.quota?.remaining == 17, "Verge multi-import and duplication")
        print("PASS: remote YAML, text and MRS providers, cached restart, DNS, override, rollback, node merge and batch migration")
    }

    static func handoff(binaries: URL, directory: URL, destination: Int) async throws {
        let app = Process(), input = Pipe(), output = Pipe()
        app.executableURL = Bundle.main.executableURL!
        app.arguments = ["--previous-app"]
        app.standardInput = input
        app.standardOutput = output
        try app.run()
        defer { try? input.fileHandleForWriting.close() }
        let data = try output.fileHandleForReading.read(upToCount: 2048)!
        let lease = try JSONDecoder().decode(ProxyUpdateLease.self, from: data)
        check(lease.runner.pid == child(of: app.processIdentifier, executable: binaries.appendingPathComponent("TactoraProxyRunner")), "runner identity")
        let core = child(of: lease.runner.pid, executable: binaries.appendingPathComponent("mihomo"))
        let config = directory.appendingPathComponent("config.yaml")
        let original = try Data(contentsOf: config)
        let settings = try JSONSerialization.jsonObject(with: original) as! [String: Any]
        let port = settings["mixed-port"] as! Int
        check(data.range(of: Data((settings["secret"] as! String).utf8)) == nil, "handoff leaked secret")
        let keepAlive = try lease.hold(in: directory)
        let next = ProxyEngine(directory: directory, binaries: binaries)
        let exited = AsyncStream.makeStream(of: Bool.self)
        try await roundTrip(port: port, destination: destination) {
            try input.fileHandleForWriting.close()
            app.waitUntilExit()
            check(app.terminationStatus == 0, "previous app failed")
            let wrong = ProxyUpdateLease(runner: .init(pid: lease.runner.pid, inode: 0), guardProcess: nil)
            await reject { try await next.resume(wrong, onExit: {}) }
            await reject { try await next.load() }
            check(try Data(contentsOf: config) == original, "failed handoff erased running profile")
            try await next.resume(lease) { exited.continuation.yield(true) }
            for handle in keepAlive { try handle.close() }
            check(try await next.updateLease() == lease, "handoff replaced live worker")
            let state = await next.state()
            check(state.port == port && !state.system, "handoff changed proxy settings")
            check(try await state.api!.snapshot().groups.first?.selected == "DIRECT", "handoff changed node")
        }
        check(kill(core, SIGKILL) == 0, "simulate inherited core crash")
        var events = exited.stream.makeAsyncIterator()
        check(await events.next() == true, "inherited runner crash not observed")
        exited.continuation.finish()
        check(try await next.reapIfNeeded(), "inherited worker not cleaned up")
        check(!files.fileExists(atPath: config.path), "inherited runtime leaked")
        print("PASS: TCP CONNECT survives previous process exit, failed adoption, successful adoption and keeper exit; crash cleanup verified")
    }

    static func main() async throws {
        let binaries = Bundle.main.executableURL!.deletingLastPathComponent()
        check(binaries.lastPathComponent.hasPrefix("proxy-engine."), "requires a private test directory")
        let directory = binaries.appendingPathComponent("临时 资料")
        let library = directory.appendingPathComponent("profiles.plist")
        let config = directory.appendingPathComponent("config.yaml")
        let checkFile = directory.appendingPathComponent("validate.yaml")
        let first = binaries.appendingPathComponent("线路一.yaml")
        let second = binaries.appendingPathComponent("线路二.yaml")
        let invalid = binaries.appendingPathComponent("invalid.yaml")
        let transfer = binaries.appendingPathComponent("update-test")
        if CommandLine.arguments[1] == "--previous-app" {
            let old = ProxyEngine(directory: transfer, binaries: binaries)
            try await old.load()
            try await old.importFile(first)
            try await old.start(onExit: {})
            try await old.state().api!.select(group: "线路", node: "DIRECT")
            let lease = try await old.updateLease()!
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(lease))
            try FileHandle.standardOutput.close()
            _ = FileHandle.standardInput.readDataToEndOfFile()
            withExtendedLifetime(old) { _exit(0) }
        }
        let profile = """
        allow-lan: true
        external-controller: 0.0.0.0:9999
        secret: PRIVATE
        proxies:
          - {name: 测试节点, type: socks5, server: 127.0.0.1, port: 1}
        proxy-groups:
          - {name: 线路, type: select, proxies: [测试节点, DIRECT, REJECT]}
        rules:
          - MATCH,线路
        """
        try Data(profile.utf8).write(to: first)
        try Data(profile.replacingOccurrences(of: "线路", with: "试用").utf8).write(to: second)
        try Data(profile.replacingOccurrences(of: "DIRECT", with: "PRIVATE_missing").utf8).write(to: invalid)

        let engine = ProxyEngine(directory: directory, binaries: binaries, download: { _ in
            fatalError("invalid subscription must not reach downloader")
        })
        try await engine.load()
        await reject { try await engine.start(onExit: {}) }
        await reject { try await engine.subscribe("ftp://test.invalid/PRIVATE", name: "") }
        await reject { try await engine.subscribe("http://test.invalid/#PRIVATE", name: "") }
        await reject { try await engine.subscribe("https://PRIVATE@test.invalid/", name: "") }
        try await engine.options(start: false, system: true, update: true)
        try await engine.importFile(first)
        let stored = try ProxyLibrary.load(in: directory)
        let primary = stored.current!.id
        check(stored.entries.count == 1 && stored.current?.name == "线路一", "import")
        check(!stored.autoStart && !stored.autoSystem && stored.autoUpdate, "preference persistence")
        check(try permissions(directory) == 0o700, "private storage")
        check(try permissions(library) == 0o600, "private profile library")
        check(!files.fileExists(atPath: config.path) && !files.fileExists(atPath: checkFile.path), "staging file leak")
        print("PASS: isolated import, URL checks, preferences and private file modes")

        try await engine.start(onExit: {})
        let active = await engine.state()
        let api = active.api!
        check(!active.version.isEmpty && active.port > 0 && active.port != 17890 && !active.system, "port fallback")
        check(try permissions(config) == 0o600, "private runtime profile")
        let current = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as! [String: Any]
        let secret = current["secret"] as! String
        check(secret != "PRIVATE" && !secret.isEmpty && current["allow-lan"] as? Bool == false, "listener ownership")
        check((current["external-controller"] as? String)?.hasPrefix("127.0.0.1:") == true, "controller address")
        try await api.select(group: "线路", node: "DIRECT")
        check(try await api.snapshot().groups.first?.selected == "DIRECT", "node selection")
        try await roundTrip(port: active.port, destination: Int(CommandLine.arguments[1])!)
        check(try await api.traffic().upload >= 4, "forwarded traffic")
        try await engine.mode("global")
        check(try await api.snapshot().mode == "global", "mode switch")
        await reject { try await engine.mode("unknown") }
        try await engine.mode("rule")
        print("PASS: port fallback, loopback forwarding, node and mode changes")

        try await engine.importFile(second)
        let secondary = await engine.library.current!.id
        check(try await api.snapshot().groups.first?.name == "试用", "new active profile")
        await reject { try await engine.remove(secondary) }
        try await engine.select(primary)
        let rule = "DOMAIN,blocked.invalid,REJECT"
        try await engine.changeRules([rule])
        let rules = ["Domain blocked.invalid → REJECT", "Match → 线路"]
        check(try await api.snapshot().rules == rules, "custom rules")
        let original = try Data(contentsOf: config)
        let plist = try Data(contentsOf: library)
        await reject { try await engine.importFile(invalid) }
        await reject { try await engine.changeRules(["BAD,PRIVATE,DIRECT"]) }
        check(try Data(contentsOf: config) == original, "failed import replaced working profile")
        check(try Data(contentsOf: library) == plist, "failed import replaced library")
        check(try await api.snapshot().rules == rules, "failed import changed live routes")
        check(!files.fileExists(atPath: checkFile.path), "validator staging file")
        print("PASS: hot profile switch and rule changes, rejected invalid updates without data loss")

        // Fail persistence *after* controller reload and require full runtime rollback.
        try await engine.mode("direct")
        let backup = directory.appendingPathComponent("saved.plist")
        try files.moveItem(at: library, to: backup)
        try files.createDirectory(at: library, withIntermediateDirectories: false)
        try Data().write(to: library.appendingPathComponent("sentinel"))
        await reject { try await engine.changeRules(["DOMAIN,rollback.invalid,DIRECT"]) }
        try files.removeItem(at: library)
        try files.moveItem(at: backup, to: library)
        let restored = try await api.snapshot()
        check(restored.rules == rules, "live route rollback")
        check(restored.mode == "direct", "live mode rollback")
        try await engine.remove(secondary)
        try await engine.stop()
        let stopped = await engine.state()
        check(stopped.api == nil && stopped.port == 0 && !stopped.system, "shutdown state")
        check(!files.fileExists(atPath: config.path), "runtime profile not deleted")
        await reject { _ = try await api.version() }
        print("PASS: disk error rollback and clean shutdown")

        let restarted = ProxyEngine(directory: directory, binaries: binaries)
        try await restarted.load()
        let persisted = await restarted.library
        check(persisted.entries.count == 1 && persisted.current?.rules == [rule] && persisted.selected == primary, "saved rules")
        check(persisted.mode == "direct", "saved mode")
        let exited = AsyncStream.makeStream(of: Bool.self)
        try await restarted.start { exited.continuation.yield(true) }
        let snapshot = try await restarted.state().api!.snapshot()
        check(snapshot.mode == "direct" && snapshot.rules == rules, "restored runtime state")
        check(snapshot.groups.first { $0.name == "线路" }?.selected == "DIRECT", "saved node")
        let next = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as! [String: Any]
        check(next["secret"] as? String != secret, "controller secret not rotated")
        let runner = child(of: getpid(), executable: binaries.appendingPathComponent("TactoraProxyRunner"))
        let core = child(of: runner, executable: binaries.appendingPathComponent("mihomo"))
        check(kill(core, SIGKILL) == 0, "simulate test core crash")
        var notifications = exited.stream.makeAsyncIterator()
        check(await notifications.next() == true, "exit notification")
        exited.continuation.finish()
        check(try await restarted.reapIfNeeded(), "unexpected exit was not handled")
        check(await restarted.state().api == nil && !files.fileExists(atPath: config.path), "post-crash cleanup")
        try await restarted.remove(primary)
        check(try ProxyLibrary.load(in: directory).entries.isEmpty, "profile removal")
        print("PASS: restart, persisted rules and node, controller secret rotation, core crash cleanup and deletion")
        for scheme in ["http", "https"] {
            try await subscriptions(scheme: scheme, binaries: binaries, first: Data(contentsOf: first),
                                    updated: Data(contentsOf: second), invalid: Data(contentsOf: invalid))
        }
        try await vergeHTTP(binaries: binaries, source: Data(contentsOf: first), updated: Data(contentsOf: second))
        try await advanced(binaries: binaries, first: first, second: second)
        try await handoff(binaries: binaries, directory: transfer, destination: Int(CommandLine.arguments[1])!)
    }
}
