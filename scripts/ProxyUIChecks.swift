import AppKit
import Foundation
import SwiftUI

@main
@MainActor
struct ProxyUIChecks {
    static func quickPanelDismissal() {
        precondition(ProxyQuickPanel.height(for: 1084) == 460)
        precondition(ProxyQuickPanel.height(for: 422) == 390)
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

    static func statusReadings() {
        let segment = StatusSegment()
        func reading(running: Bool = true, stale: Bool = false, system: Bool = false,
                     tunnel: Bool = false, local: Bool = false) -> ProxyMenuReading {
            ProxyMenuReading(running: running, stale: stale, system: system, tunnel: tunnel, local: local,
                             node: "香港 01", rates: ("202 KB/s", "2.1 MB/s"))
        }
        for idle in [reading(), reading(running: false, system: true), reading(stale: true, local: true)] {
            idle.render(on: segment)
            precondition(idle.node == nil && idle.speed == nil && segment.image != nil && segment.segmentWidth == 28)
        }
        for active in [reading(system: true), reading(tunnel: true), reading(local: true)] {
            active.render(on: segment)
            precondition(active.node == "香港 01" && active.speed == "↓2.1M ↑202K")
            precondition(segment.image?.size.height == 22 && segment.image?.isTemplate == true)
        }
        let width = segment.segmentWidth
        let wide = ProxyMenuReading(running: true, stale: false, system: true, tunnel: false, local: false,
                                    node: "🇸🇬 新加坡 03", rates: ("1000 MB/s", "1000 MB/s"))
        wide.render(on: segment)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        precondition((wide.speed! as NSString).size(withAttributes: [.font: font]).width <= segment.image!.size.width)
        precondition(segment.segmentWidth == width)
        let long = "🇸🇬 新加坡 " + String(repeating: "测试", count: 25) + " 003"
        ProxyMenuReading(running: true, stale: false, system: true, tunnel: false, local: false,
                         node: long, rates: nil).render(on: segment)
        let label = segment.attributedTitle
        precondition(segment.segmentWidth == width && segment.image == nil && label.size().width < width)
        precondition(label.string.hasPrefix("SG") && label.string.contains("…") && label.string.hasSuffix("003"))
        print("PASS: menu globe, system, TUN, local, rate direction, stable width and long names")
    }

    static func statusRoutes() {
        func group(_ name: String, _ selection: String) -> ProxyGroup {
            ProxyGroup(name: name, selected: selection, nodes: [selection], selectable: true)
        }
        func route(_ groups: [ProxyGroup], mode: String = "rule") -> String? {
            ProxyModel.statusNode(in: ProxySnapshot(mode: mode, groups: groups, connections: [],
                upload: 0, download: 0, rules: [], matchTarget: "默认代理"))
        }
        let groups = [group("其他", "香港 01"), group("默认代理", "自动选择"), group("自动选择", "东京 02"),
                      group("GLOBAL", "其他")]
        precondition(route(groups) == "东京 02", "MATCH must resolve nested groups independently of sort order")
        precondition(route(groups, mode: "global") == "香港 01", "GLOBAL must resolve its own subgroup")
        precondition(route([group("默认代理", "循环"), group("循环", "默认代理")]) == nil, "cyclic group selection")
        precondition(route([group("默认代理", "")]) == nil, "empty group selection")
        let child = ProxyGroup(name: "手动", selected: "A", nodes: ["A", "B"], selectable: true)
        let parent = ProxyGroup(name: "默认", selected: child.name, nodes: [child.name, "DIRECT"], selectable: true)
        let mixed = ProxyGroup(name: "媒体", selected: child.name, nodes: [child.name, "C"], selectable: true)
        let automatic = ProxyGroup(name: "自动", selected: "A", nodes: ["A", "B"], selectable: false)
        func quick(_ group: ProxyGroup, _ others: [ProxyGroup]) -> ProxyQuickRoute {
            ProxyQuickRoute(group, groups: [group] + others)
        }
        let nested = quick(group("其它", parent.name), [parent, child])
        precondition(nested.parents.map(\.name) == ["其它", "默认"] && nested.target.name == child.name)
        precondition(quick(mixed, [child]).target.name == mixed.name, "mixed group must keep its local choices")
        precondition(quick(group("手动", automatic.name), [automatic]).target.selectable, "must allow leaving Auto")
        precondition(quick(automatic, []).target.selectable == false, "auto groups are read-only")
        precondition(quick(group("A", "B"), [group("B", "A")]).parents.count == 1, "quick selection cycle")
        print("PASS: menu bar routing through nested groups, empty selections and cycles")
    }

    static func inactiveSwitches(english: Bool) async throws {
        let on = ProxySwitchState(requested: true, active: true)
        let off = ProxySwitchState(requested: false, active: false)
        let mismatch = ProxySwitchState(requested: true, active: false)
        precondition(on == .on && on.isOn && off == .off && !off.isOn)
        precondition(ProxySwitchState(requested: false, active: true) == .off)
        precondition(mismatch == .mismatch && mismatch.isOn, "a mismatched request must still be releasable")
        precondition([on.label, off.label, mismatch.label] == (english ? ["On", "Off", "Check"] : ["已开启", "已关闭", "待检查"]))

        func switches(_ system: ProxySwitchState) -> some View {
            HStack(spacing: 0) {
                ProxySwitchControl(title: english ? "System Proxy" : "系统代理", state: system) { _ in
                    preconditionFailure("snapshot must not toggle system proxy")
                }
                Spacer(minLength: 8)
                ProxySwitchControl(title: "TUN", state: off) { _ in
                    preconditionFailure("snapshot must not toggle TUN")
                }
            }
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.controlActiveState, .inactive)
        }

        let size = NSSize(width: 322, height: 56)
        let host = NSHostingController(rootView: switches(on))
        host.sizingOptions = []
        let panel = NSWindow(contentViewController: host)
        defer { panel.close() }
        panel.appearance = NSAppearance(named: english ? .darkAqua : .aqua)
        panel.setContentSize(size)
        let checkHost = NSHostingController(rootView: switches(mismatch))
        for candidate in [host, checkHost] {
            let fit = candidate.sizeThatFits(in: size)
            precondition(fit.width <= size.width && fit.height <= size.height, "switch row overflow: \(fit)")
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        let view = host.view
        view.layoutSubtreeIfNeeded()
        precondition(!panel.isVisible && !panel.isKeyWindow && view.bounds.size == size)
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        let theme = english ? "dark" : "light"
        let data = image.representation(using: .png, properties: [:])!
        try data.write(to: URL(fileURLWithPath: ".build/proxy-switch-\(theme).png"))

        // Compare filled area in square points so Retina and 1× runs use the same threshold.
        var systemGreen = 0, tunGreen = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.alphaComponent > 0.6, color.greenComponent > 0.35,
                      color.greenComponent - color.redComponent > 0.12,
                      color.greenComponent - color.blueComponent > 0.06 else { continue }
                if x < image.pixelsWide * 3 / 5 { systemGreen += 1 } else { tunGreen += 1 }
            }
        }
        let pixelArea = size.width * size.height / CGFloat(image.pixelsWide * image.pixelsHigh)
        // A green text label alone must not hide a regression to a gray track.
        precondition(CGFloat(systemGreen) * pixelArea >= 200 && CGFloat(tunGreen) * pixelArea < 5,
                     "inactive \(theme) switch green pixels: system \(systemGreen), TUN \(tunGreen)")
        print("PASS: inactive \(theme) proxy switch, 322 pt layout, mismatch and green pixels \(systemGreen)/\(tunGreen)")
    }

    static func main() async throws {
        _ = NSApplication.shared
        quickPanelDismissal()
        statusReadings()
        statusRoutes()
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
        precondition(model.showStatusNode && model.showStatusRate, "new installations should show both node and rate")
        precondition(model.statusNode == nil)
        let segment = StatusSegment()
        let menuController = ProxyStatusController(model: model, button: segment, openWindow: {})
        precondition(!segment.isHidden && segment.image != nil)
        defer { menuController.stop() }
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
        func renderQuick(_ name: String, maxHeight: CGFloat = 460) async throws {
            let quick = NSHostingController(rootView: ProxyQuickPanel(model: model, maxHeight: maxHeight, openWindow: {}))
            quick.sizingOptions = []
            let panel = NSWindow(contentViewController: quick)
            defer { panel.close() }
            panel.appearance = window.appearance
            // Offer extra space so the panel has to enforce its own height limit.
            let fit = quick.sizeThatFits(in: NSSize(width: 354, height: 1_200))
            precondition(abs(fit.width - 354) < 1 && fit.height > 0 && fit.height <= maxHeight, "\(name) proposed \(fit)")
            precondition(model.running ? fit.height == maxHeight : fit.height < maxHeight, "unexpected panel height for \(name)")
            panel.setContentSize(fit)
            try await render(name, in: panel)
            let actual = quick.view.bounds.size
            precondition(abs(actual.width - 354) < 1 && actual.height <= maxHeight, "\(name) rendered \(actual)")
        }

        model.launch()
        try await render("empty")
        precondition(!model.running && !model.system && model.page == 1)
        model.showStatus = false
        for _ in 0..<40 where !segment.isHidden { try await Task.sleep(nanoseconds: 25_000_000) }
        precondition(segment.isHidden)
        model.showStatus = true
        for _ in 0..<40 where segment.isHidden { try await Task.sleep(nanoseconds: 25_000_000) }
        precondition(segment.segmentWidth == 28)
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
        try await renderQuick("quick-stopped")
        let idle = try await model.prepareForUpdate()
        model.start()
        precondition(idle == nil && model.busy && !model.running)
        model.cancelUpdate()
        model.start()
        try await settle()
        precondition(model.running && !model.system && !model.tun.enabled && model.page == 5)
        precondition(model.collapsed == ["媒体服务", "GLOBAL"])
        model.choose("东京 02")
        try await settle()
        precondition(model.group?.selected == "东京 02" && model.effectiveNode == "东京 02")
        precondition(model.statusNode == "东京 02")
        let lease = try await model.prepareForUpdate()
        model.stop()
        precondition(lease != nil && model.busy && model.running)
        model.cancelUpdate()
        precondition(!model.busy && model.running && model.statusNode == "东京 02")
        print("PASS: update freezes both idle and active proxy controls and cancellation keeps the selected node")
        model.groupName = "媒体服务"
        model.choose("新加坡 03")
        try await settle()
        precondition(model.group?.name == "媒体服务" && model.effectiveNode == "新加坡 03")
        precondition(model.statusNode == "东京 02", "browsing a different group changed the MATCH node")
        model.choose("默认代理", preserveGroup: true)
        try await settle()
        precondition(model.group?.selected == "默认代理" && model.effectiveNode == "东京 02")
        guard let api = model.api else { fatalError("missing temporary Mihomo controller") }
        func switchChild(_ node: String) async throws {
            guard let child = model.snapshot?.groups.first(where: { $0.name == "默认代理" }) else {
                fatalError("missing child group")
            }
            model.choose(node, in: child, preserveGroup: true)
            try await settle()
            precondition(model.groupName == "媒体服务" && model.group?.selected == "默认代理", "child selection replaced its parent")
            precondition(model.effectiveNode == node && model.statusNode == node, "nested selection did not refresh")
            let live = try await api.snapshot()
            precondition(live.groups.first { $0.name == "默认代理" }?.selected == node)
            precondition(live.groups.first { $0.name == "媒体服务" }?.selected == "默认代理")
        }
        // This leaf exists only in the child, not in the displayed parent.
        try await switchChild("法兰克福 04")
        try await renderQuick("quick-nested")
        try await switchChild("法兰克福 04")
        try await switchChild("东京 02")
        model.choose("新加坡 03", preserveGroup: true)
        try await settle()
        precondition(model.groupName == "媒体服务" && model.group?.selected == "新加坡 03")
        precondition(model.effectiveNode == "新加坡 03" && model.statusNode == "东京 02")
        model.groupName = "默认代理"
        model.toggleFavorite("东京 02")
        model.collapsed = ["GLOBAL"]
        await model.sample()
        try await render("overview")
        model.page = 0
        try await render("nodes")
        model.tableLayout = true
        try await render("table")
        model.tableLayout = false
        try await renderQuick("quick")
        model.setMode("global")
        try await settle()
        precondition(model.group?.name == "GLOBAL" && model.snapshot?.mode == "global")
        precondition(!model.collapsed.contains("GLOBAL"))
        model.choose("香港 01")
        try await settle()
        precondition(model.group?.selected == "香港 01" && model.statusNode == "香港 01", "global node selection")
        model.setMode("direct")
        try await settle()
        precondition(model.snapshot?.mode == "direct" && model.statusNode == "DIRECT")
        model.collapsed = ["GLOBAL"]
        model.setMode("rule")
        try await settle()
        precondition(model.statusNode == "东京 02", "returning to rules should restore the MATCH node")
        model.saveRules("DOMAIN,example.org,REJECT")
        try await settle()
        precondition(model.snapshot?.rules.first == "Domain example.org → REJECT")
        precondition(model.group?.selected == "东京 02", "Selection lost on reload")
        window.setContentSize(ProxyWindow.minimum)
        for english in [false, true] {
            language(english)
            try await inactiveSwitches(english: english)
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
        precondition(!model.running && model.snapshot == nil && model.statusNode == nil)
        model.start()
        try await settle()
        precondition(model.effectiveNode == "东京 02" && model.statusNode == "东京 02", "Selection lost on restart")
        guard let original = model.library.selected else { fatalError("missing original profile") }
        let longURL = folder.appendingPathComponent("长列表测试.yaml")
        let names = (1...48).map { "本地测试节点 " + String($0) }
        let nodes = names.map { "  - {name: '\($0)', type: socks5, server: 127.0.0.1, port: 1}" }
        let profile = """
        proxies:
        \(nodes.joined(separator: "\n"))
        proxy-groups:
          - {name: 长列表, type: select, proxies: [\(names.joined(separator: ", "))]}
          - {name: 其他流量, type: select, proxies: [长列表, DIRECT]}
        rules:
          - MATCH,长列表
        """
        try Data(profile.utf8).write(to: longURL)
        model.importFile(longURL)
        try await settle()
        guard let temporary = model.library.selected, temporary != original else { fatalError("missing long profile") }
        precondition(model.group?.name == "长列表" && model.group?.nodes.count == names.count)
        try await renderQuick("quick-long")
        try await renderQuick("quick-compact", maxHeight: 390)
        language(false)
        model.groupName = "其他流量"
        guard let parent = model.group, let snapshot = model.snapshot else { fatalError("missing nested selectors") }
        let route = ProxyQuickRoute(parent, groups: snapshot.groups)
        precondition(route.target.name == "长列表" && route.parents.map(\.name) == [parent.name])
        model.choose(names[35], in: route.target, preserveGroup: true)
        try await settle()
        precondition(model.groupName == parent.name && model.effectiveNode == names[35])
        try await renderQuick("quick-routes")
        model.select(original)
        try await settle()
        model.remove(temporary)
        try await settle()
        precondition(model.library.selected == original && model.library.entries.count == 1)
        precondition(model.groupName == "默认代理" && model.effectiveNode == "东京 02" && model.statusNode == "东京 02")
        print("PASS: nested and direct selections, repeated choice, live group state and 354 pt quick panel at 460/390 pt limits")
        model.showStatusNode = false
        let done = await model.shutdown()
        precondition(done && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.yaml").path))
        controller.close()
        let restored = ProxyModel(engine: engine, defaults: defaults)
        precondition(!restored.showStatusNode && restored.showStatusRate, "rate-only preference lost")
        restored.launch()
        for _ in 0..<100 where restored.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(!restored.running && restored.page == 8 && restored.favorites == ["东京 02"] && restored.collapsed == ["GLOBAL"])
        restored.showStatusNode = true
        restored.showStatusRate = false
        let closed = await restored.shutdown()
        precondition(closed)
        let nodeOnly = ProxyModel(engine: engine, defaults: defaults)
        precondition(nodeOnly.showStatusNode && !nodeOnly.showStatusRate, "node-only preference lost")
        try await engine.options(start: true, system: false, update: false)
        nodeOnly.launch(resuming: nil, fromUpdate: true)
        try await nodeOnly.waitForUpdateResume()
        precondition(!nodeOnly.running && nodeOnly.library.autoStart)
        nodeOnly.options(system: true)
        for _ in 0..<100 where nodeOnly.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        nodeOnly.restoreTun = true
        _ = await nodeOnly.shutdown()
        let saved = await engine.library
        precondition(saved.autoSystem && defaults.bool(forKey: "proxy.restoreTun"))
        let stopped = ProxyModel(engine: engine, defaults: defaults)
        stopped.launch(fromUpdate: true)
        try await stopped.waitForUpdateResume()
        stopped.start()
        for _ in 0..<100 where stopped.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(stopped.running)
        stopped.stop()
        for _ in 0..<100 where stopped.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(!stopped.running && !stopped.library.autoSystem && !stopped.restoreTun)
        _ = await stopped.shutdown()
        let restarted = ProxyModel(engine: engine, defaults: defaults)
        restarted.launch()
        for _ in 0..<100 where restarted.busy { try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(restarted.running && !restarted.system && !restarted.tun.enabled && restarted.error == nil)
        _ = await restarted.shutdown()
        print("PASS: shutdown retains routing choices, explicit stop leaves both routes off on restart")
        print("PASS: upgrade preserves a manually stopped core without changing auto-start")
        print("PASS: independent menu bar preferences, MATCH node, global and direct routing, stop and restart")
        print("PASS: empty state, real core, selection, reload, modes, restart, profiles, ten pages, quick panel, light/Chinese + dark/English minimum size and cleanup")
    }
}
