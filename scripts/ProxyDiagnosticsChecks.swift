import SwiftUI

// Isolated state only. No preferences, resident agents, or network configuration.
@MainActor enum AppLanguage { static var english = false }
@MainActor final class ProxyModel: ObservableObject {
    struct Tun { var enabled = false }
    let tun = Tun()
    let activity = ProxyActivity()
    var api: ProxyAPI?
    var snapshot: ProxySnapshot?
    var port = 0
    var busy = false
    var system = false
    var systemActive = false
    var anotherProxy = false
    var running: Bool { api != nil }
    var effectiveNode: String? { snapshot?.groups.first?.selected }
    @Published var connections: [ProxyConnection] = []
    @Published var connectionQuery = ""
    func reflectSystem() {}
    func run(_ work: @escaping @MainActor () async throws -> Void) { fatalError("unexpected action") }
    func disconnect(_ id: String) { fatalError("unexpected disconnect") }
}

@main
@MainActor
struct ProxyDiagnosticsChecks {
    static func check(_ value: Bool, _ message: String, line: UInt = #line) {
        precondition(value, message, line: line)
    }

    static func render<V: View>(_ view: V) {
        let host = NSHostingController(rootView: view)
        let limit = NSSize(width: 600, height: 450)
        let size = host.sizeThatFits(in: limit)
        host.view.frame = NSRect(origin: .zero, size: limit)
        host.view.layoutSubtreeIfNeeded()
        check(size.width <= limit.width && size.height <= limit.height, "page \(V.self) exceeds minimum size \(size)")
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let directory = URL(fileURLWithPath: args[3])
        let api = ProxyAPI(port: Int(args[1])!, secret: readLine()!)
        let port = Int(args[2])!
        let model = ProxyModel()
        model.port = port
        model.api = api
        let traffic = try await api.traffic()
        let rows = traffic.connections
        model.connections = rows
        model.snapshot = ProxySnapshot(mode: "rule", groups: [
            ProxyGroup(name: "PrivateGroup", selected: "SensitiveNode", nodes: ["SensitiveNode"], selectable: true)
        ], connections: rows, upload: 1, download: 2, rules: ["PRIVATE"], nodeTypes: ["SensitiveNode": "Direct"])
        let apps = ProxyTraffic.apps(rows)
        check(apps.count == 2 && apps.first?.id == "Browser", "process summary")
        check(apps.first?.upload == 30 && apps.first?.download == 40, "active traffic totals")
        check(ProxyTraffic.filter(rows, query: " sensitiveNode ", app: "Browser").count == 1, "route filter")
        check(ProxyTraffic.filter(rows, query: "private.invalid", app: nil).count == 2, "host filter")
        check(ProxyTraffic.filter(rows, query: "", app: "VPN").count == 1, "process filter")
        check(ProxyTraffic.filter(rows, query: "app:browser", app: nil).count == 2, "monitor application filter")
        check(ProxyTraffic.filter(rows, query: "app:private.invalid", app: nil).isEmpty, "app matched a host")
        var helper = rows[0]
        helper.process = "Browser Helper"
        helper.processPath = "/Applications/Browser.app/Contents/Helpers/Helper.app/Contents/MacOS/Browser Helper"
        check(ProxyTraffic.filter([helper], query: "app:Browser", app: nil).count == 1, "helper attribution")
        check(rows[0].start != nil && rows[0].route == "PrivateGroup → SensitiveNode", "route and start time")
        print("PASS: connection metadata, per-app traffic and filters")

        let status = await ProxyDiagnostics.local(api: api, port: port)
        check(status.controller && status.socks, "controller and SOCKS handshake")
        let result = try await ProxyDiagnostics.test(api: api, node: "SensitiveNode", url: "https://private.invalid/PRIVATE")
        check(result.dns && result.directMilliseconds == 20 && result.nodeMilliseconds == -1, "node failure isolation")
        let diagnostics = ProxyDiagnostics(pathAvailable: true, coreRunning: true, controllerReady: true, socksReady: true,
                                           systemEnabled: false, systemMatched: false, otherProxy: false, tunRunning: false,
                                           groupCount: 1, ruleCount: 1, connectionCount: rows.count, probe: result)
        let report = String(decoding: try diagnostics.report(), as: UTF8.self)
        for privatePart in ["PRIVATE", "SensitiveNode", "PrivateGroup", "Browser", "127.0.0.1", "private.invalid", "/Users/"] {
            check(!report.contains(privatePart), "diagnostics leaked identifying information")
        }
        print("PASS: local checks, mock DNS and node probes, aggregate-only diagnostic export")

        let activity = model.activity
        activity.update(api: api, connections: rows)
        for _ in 0..<100 {
            if activity.logs.last?.message.contains("final") == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        check(activity.logs.count == ProxyActivity.capacity, "memory bound")
        check(activity.logs.last?.matches(level: "error", query: "FINAL") == true, "log text and level filters")
        check(activity.logs.last?.matches(level: "debug", query: "FINAL") == false, "log level mismatch")
        check(!activity.logs.contains { $0.message.contains("PRIVATE") }, "log redaction")
        check(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty, "saved details before consent")
        check(!activity.saving, "default recording state")
        let output = directory.appendingPathComponent("session.jsonl")
        try activity.beginSaving(to: output)
        activity.update(api: api, connections: rows)
        activity.update(api: api, connections: rows)
        try await api.flushDNS() // Signals the mock to emit one post-consent log.
        for _ in 0..<100 {
            if activity.logs.last?.message.contains("record-marker") == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        activity.endSaving()
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n")
        check(lines.count == rows.count + 1, "connection deduplication and log capture")
        check(lines.last?.contains("record-marker") == true, "recording did not persist log")
        check(!lines.contains { $0.contains("PRIVATE") || $0.contains("final") }, "secret or pre-consent log leaked")
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        check(attributes[.posixPermissions] as? Int == 0o600, "record permissions")
        do {
            try activity.beginSaving(to: output)
            fatalError("overwrote an existing archive")
        } catch {}
        print("PASS: rolling log buffer, search, redaction, private opt-in recording and no overwrite")

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        for en in [false, true] {
            AppLanguage.english = en
            let theme: ColorScheme = en ? .dark : .light
            render(ProxyTrafficPage(model: model).environment(\.colorScheme, theme))
            render(ProxyLogsPage(model: model).environment(\.colorScheme, theme))
            render(ProxyDiagnosticsPage(model: model).environment(\.colorScheme, theme))
        }
        activity.clear()
        check(activity.logs.isEmpty, "clear logs")
        activity.shutdown()
        check(!activity.saving && !activity.reconnecting, "log shutdown")
        print("PASS: 600×450 SwiftUI layouts in Chinese/light and English/dark, cleanup")
    }
}
