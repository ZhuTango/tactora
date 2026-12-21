import AppKit
import Foundation
import SwiftUI

@main
@MainActor
struct ProxyUIChecks {
    static func quickPanelDismissal() {
        func window() -> NSWindow {
            NSWindow(contentRect: NSRect(x: -50_000, y: -50_000, width: 40, height: 40),
                     styleMask: .borderless, backing: .buffered, defer: true)
        }
        let panel = window(), child = window(), icon = window(), menu = window(), other = window()
        panel.level = .floating
        menu.level = .popUpMenu
        panel.addChildWindow(child, ordered: .above)
        defer { panel.removeChildWindow(child) }
        precondition(child.parent === panel && [panel, child, icon, menu, other].allSatisfy { !$0.isVisible })
        func dismiss(_ target: NSWindow?) -> Bool {
            ProxyStatusController.shouldDismissClick(in: target, panelWindow: panel, buttonWindow: icon)
        }
        precondition(!dismiss(panel), "panel click")
        precondition(!dismiss(child), "child window click")
        precondition(!dismiss(icon), "status item click")
        precondition(!dismiss(menu), "popup menu click")
        precondition(dismiss(other), "unrelated app window click")
        precondition(dismiss(nil), "click outside app windows")
        precondition(ProxyStatusController.shouldDismissClick(in: nil, panelWindow: panel, buttonWindow: nil))
        print("PASS: quick panel dismissal for panel, child, status item, menu and outside clicks")
    }

    static func usageAndFilters(_ defaults: UserDefaults) {
        let now = Date()
        var usage = ProxyUsage(defaults: defaults)
        usage.record(upload: 100, download: 300, at: now, uptime: 1, save: true)
        usage.record(upload: 300, download: 700, at: now, uptime: 3, save: true)
        precondition(usage.recent.last?.up == 100 && usage.recent.last?.down == 200)
        usage.record(upload: 50, download: 150, at: now, uptime: 4, save: true)
        usage.record(upload: 250, download: 350, at: now, uptime: 25, save: false)
        usage.record(upload: 350, download: 550, at: now, uptime: 26, save: true)
        usage.stop()
        let latest = ProxyUsage(defaults: defaults).days(7, ending: now)
        precondition(latest.count == 7 && latest.last?.up == 450 && latest.last?.down == 1050)
        precondition(usage.recent.isEmpty && usage.sessionUp == 0)
        usage.clear()
        precondition(ProxyUsage(defaults: defaults).hours.isEmpty)
        let group = ProxyGroup(name: "测试组", selected: "B", nodes: ["B", "A", "C", "D", "A"], selectable: true)
        let delays = ["B": 130, "A": 90, "C": -1]
        var filter = ProxyNodeFilter(order: .delay)
        precondition(filter.visible(group, types: [:], delays: delays, favorites: []) == ["A", "B", "D", "C"])
        filter.available = true
        precondition(filter.visible(group, types: [:], delays: delays, favorites: ["B"]) == ["B", "A", "D"])
        filter.query = "socks"
        precondition(filter.visible(group, types: ["A": "SOCKS5"], delays: delays, favorites: []) == ["A"])
        filter.query = "测试"
        filter.starred = true
        precondition(filter.visible(group, types: [:], delays: delays, favorites: ["C", "B"]) == ["B"])
        print("PASS: counters, retention, reset, sorting, filters, pinning and deduplication")
    }

    static func main() async throws {
        _ = NSApplication.shared
        quickPanelDismissal()
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let defaults = UserDefaults(suiteName: id)!
        try ProxyFiles.prepare(folder)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        func language(_ en: Bool) {
            UserDefaults.standard.setVolatileDomain(["appLanguage": en ? "en" : "zh"], forName: UserDefaults.argumentDomain)
            precondition(AppLanguage.english == en)
        }
        language(false)
        usageAndFilters(defaults)
        let binaries = URL(fileURLWithPath: CommandLine.arguments[1])
        let engine = ProxyEngine(directory: folder, binaries: binaries)
        let model = ProxyModel(engine: engine, defaults: defaults)
        let controller = ProxyWindow(model: model)
        let window = controller.window!
        window.appearance = NSAppearance(named: .aqua)
        func settle() async throws {
            for _ in 0..<500 where model.busy { try await Task.sleep(nanoseconds: 50_000_000) }
            precondition(!model.busy && model.error == nil, model.error ?? "busy")
            try await Task.sleep(nanoseconds: 120_000_000)
        }
        func render(_ name: String, in target: NSWindow? = nil) async throws {
            try await settle()
            let view = (target ?? window).contentView!
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            if target == nil {
                let host = window.contentViewController as! NSHostingController<ProxyDashboard>
                let fit = host.sizeThatFits(in: ProxyWindow.minimum)
                precondition(fit.width <= ProxyWindow.minimum.width + 1 && fit.height <= ProxyWindow.minimum.height + 1, "\(name): \(fit)")
                precondition(size.width >= ProxyWindow.minimum.width && size.height >= ProxyWindow.minimum.height)
            }
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            let data = image.representation(using: .png, properties: [:])!
            precondition(data.count > 6000, name)
            try data.write(to: URL(fileURLWithPath: ".build/proxy-\(name).png"))
        }

        model.launch()
        try await render("empty")
        precondition(!model.running && !model.system && model.page == 1)
        let url = folder.appendingPathComponent("本机测试.yaml")
        try Data("""
        proxies:
          - { name: 香港 01, type: socks5, server: 127.0.0.1, port: 1 }
          - { name: 东京 02, type: http, server: 127.0.0.1, port: 2 }
          - { name: 新加坡 03, type: socks5, server: 127.0.0.1, port: 3 }
          - { name: 法兰克福 04, type: http, server: 127.0.0.1, port: 4 }
          - { name: 洛杉矶 05, type: socks5, server: 127.0.0.1, port: 5 }
        proxy-groups:
          - { name: 默认代理, type: select, proxies: [香港 01, 东京 02, 新加坡 03, 法兰克福 04, 洛杉矶 05, DIRECT] }
          - { name: 媒体服务, type: select, proxies: [默认代理, 东京 02, 新加坡 03, DIRECT] }
        rules:
          - DOMAIN-SUFFIX,example.com,DIRECT
          - MATCH,默认代理
        """.utf8).write(to: url)
        model.importFile(url)
        try await render("profiles")
        precondition(!model.running && model.library.current != nil)
        model.start()
        try await settle()
        precondition(model.running && !model.system && !model.tun.enabled && model.page == 5)
        precondition(model.collapsed == ["媒体服务", "GLOBAL"])
        model.choose("东京 02")
        try await settle()
        precondition(model.group?.selected == "东京 02" && model.effectiveNode == "东京 02")
        model.toggleFavorite("东京 02")
        model.collapsed = ["GLOBAL"]
        await model.sample()
        try await render("overview")
        model.page = 0
        try await render("nodes")
        model.tableLayout = true
        try await render("table")
        model.tableLayout = false
        let quick = NSHostingController(rootView: ProxyQuickPanel(model: model, openWindow: {}))
        let panel = NSWindow(contentViewController: quick)
        panel.appearance = window.appearance
        panel.setContentSize(quick.sizeThatFits(in: NSSize(width: 354, height: 670)))
        precondition(quick.view.bounds.width <= 355 && quick.view.bounds.height <= 670)
        try await render("quick", in: panel)
        panel.close()
        model.setMode("global")
        try await settle()
        precondition(model.group?.name == "GLOBAL" && model.snapshot?.mode == "global")
        precondition(!model.collapsed.contains("GLOBAL"))
        model.collapsed = ["GLOBAL"]
        model.setMode("rule")
        try await settle()
        model.saveRules("DOMAIN,example.org,REJECT")
        try await settle()
        precondition(model.snapshot?.rules.first == "Domain example.org → REJECT")
        precondition(model.group?.selected == "东京 02", "Selection lost on reload")
        window.setContentSize(ProxyWindow.minimum)
        for english in [false, true] {
            language(english)
            window.appearance = NSAppearance(named: english ? .darkAqua : .aqua)
            let host = NSHostingController(rootView: ProxyDashboard(model: model))
            host.sizingOptions = []
            if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
            window.contentViewController = host
            window.setContentSize(ProxyWindow.minimum)
            for page in ProxyPage.allCases {
                model.page = page.rawValue
                try await render((english ? "dark" : "light") + "-\(model.page)")
                precondition(window.contentView?.bounds.size == ProxyWindow.minimum, "Window resized at page \(model.page)")
            }
        }
        model.page = 8
        model.stop()
        try await settle()
        precondition(!model.running && model.snapshot == nil)
        model.start()
        try await settle()
        precondition(model.effectiveNode == "东京 02", "Selection lost on restart")
        let done = await model.shutdown()
        precondition(done && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.yaml").path))
        controller.close()
        let restored = ProxyModel(engine: engine, defaults: defaults)
        restored.launch()
        for _ in 0..<100 where restored.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(!restored.running && restored.page == 8 && restored.favorites == ["东京 02"] && restored.collapsed == ["GLOBAL"])
        let closed = await restored.shutdown()
        precondition(closed)
        print("PASS: empty state, real core, selection, reload, modes, restart, profiles, ten pages, quick panel, light/Chinese + dark/English minimum size and cleanup")
    }
}
