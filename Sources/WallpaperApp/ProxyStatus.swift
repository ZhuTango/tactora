import AppKit
import Combine
import SwiftUI

@MainActor
final class ProxyStatusController: NSObject, NSPopoverDelegate {
    private let model: ProxyModel
    private let openWindow: () -> Void
    private let panel = NSPopover()
    private let button: StatusSegment
    private var clickMonitors: [Any] = []
    private var changes: AnyCancellable?
    private var lastReading: ProxyMenuReading?

    init(model: ProxyModel, button: StatusSegment, openWindow: @escaping () -> Void) {
        self.model = model
        self.button = button
        self.openWindow = openWindow
        super.init()
        button.click = { [weak self] in self?.toggle() }
        panel.behavior = .transient
        panel.delegate = self
        panel.animates = false
        changes = model.objectWillChange
            .throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.update() }
        update()
    }

    func languageChanged() { closePanel(); update() }
    func stop() {
        changes?.cancel()
        changes = nil
        closePanel()
        button.click = {}
        button.segmentWidth = 0
    }

    private func update() {
        guard model.showStatus else {
            if !button.isHidden {
                closePanel()
                lastReading = nil
                button.segmentWidth = 0
            }
            return
        }
        let reading = ProxyMenuReading(
            running: model.running, stale: model.stale, system: model.systemActive,
            tunnel: model.tun.enabled, local: !model.connections.isEmpty,
            node: model.showStatusNode ? model.statusNode : nil,
            rates: model.showStatusRate ? model.rates : nil
        )
        let rates = reading.speed.map { _ in "↓" + model.rates.down + " ↑" + model.rates.up }
        let tip = [model.menuTitle, reading.node, rates].compactMap { $0 }.joined(separator: "  ")
        guard lastReading != reading || button.toolTip != tip else { return }
        button.toolTip = tip
        lastReading = reading
        reading.render(on: button)
    }

    private func toggle() {
        guard let host = button.host, !button.isHidden else { return }
        if panel.isShown { closePanel(); return }
        if model.library.current == nil {
            model.page = 1
            openWindow()
            return
        }
        let content = ProxyQuickPanel(model: model, dismiss: { [weak self] in
            self?.closePanel()
        }, openWindow: { [weak self] in
            self?.closePanel()
            self?.openWindow()
        })
        panel.contentViewController = NSHostingController(rootView: content)
        panel.show(relativeTo: button.frame, of: host, preferredEdge: .minY)
    }

    static func shouldDismissClick(in target: NSWindow?, panelWindow: NSWindow, buttonWindow: NSWindow?) -> Bool {
        guard let target else { return true }
        // The status button toggles the panel itself. Pickers use a separate menu window.
        if target === buttonWindow || target.level >= .popUpMenu { return false }
        var window: NSWindow? = target
        while let current = window {
            if current === panelWindow { return false }
            window = current.parent ?? current.sheetParent
        }
        return true
    }

    func popoverWillShow(_ notification: Notification) { button.expanded = true }

    func popoverDidShow(_ notification: Notification) {
        model.visible(true, quick: true)
        clearClickMonitors()
        // A menu bar app can stay inactive while its popover is visible. Local
        // events cover our own windows, global events cover Finder and other apps.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            if let self, let window = self.panel.contentViewController?.view.window,
               Self.shouldDismissClick(in: event.window, panelWindow: window, buttonWindow: self.button.host?.window) {
                self.closePanel()
            }
            return event
        }) { clickMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.closePanel()
        }) { clickMonitors.append(global) }
    }

    private func clearClickMonitors() {
        clickMonitors.forEach { NSEvent.removeMonitor($0) }
        clickMonitors.removeAll()
    }

    func closePanel() {
        guard panel.isShown else { return }
        clearClickMonitors()
        panel.close()
    }

    func popoverDidClose(_ notification: Notification) {
        button.expanded = false
        clearClickMonitors()
        model.visible(false, quick: true)
        panel.contentViewController = nil
    }
}

@MainActor struct ProxyQuickPanel: View {
    @ObservedObject var model: ProxyModel
    var dismiss: () -> Void = {}
    let openWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(systemName: "network").foregroundStyle(Color.accentColor)
                Text(proxyText("网络代理", "Network Proxy")).font(.headline)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                ProxyPowerButton(model: model)
            }
            if let error = model.error {
                Button { openWindow() } label: {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).lineLimit(2).foregroundStyle(.orange)
                }.buttonStyle(.plain).help(error)
            }
            if let current = model.library.current {
                Picker(proxyText("配置", "Profile"), selection: Binding(get: { current.id }, set: { model.select($0) })) {
                    ForEach(model.library.entries) { entry in Text(entry.name).tag(entry.id) }
                }.disabled(model.busy)
            }
            ProxyModePicker(model: model)
            HStack {
                ProxyToggle(model: model, tunnel: false)
                Spacer()
                ProxyToggle(model: model, tunnel: true)
            }
            if model.running {
                Divider()
                HStack {
                    Label(model.rates.down, systemImage: "arrow.down").foregroundStyle(.blue)
                    Spacer()
                    Label(model.rates.up, systemImage: "arrow.up").foregroundStyle(.teal)
                }.font(.system(size: 15, weight: .medium, design: .rounded).monospacedDigit())
                ProxySparkline(samples: model.usage.recent).frame(height: 48)
                if let group = model.group, let snapshot = model.snapshot {
                    choices(group, snapshot)
                }
            }
            Divider()
            HStack {
                Button(ProxyPage.traffic.title + " (\(model.connections.count))") {
                    model.connectionQuery = ""; model.page = 3; openWindow()
                }
                Spacer()
                Button { openWindow() } label: {
                    Label(proxyText("打开管理窗口", "Open Dashboard"), systemImage: "arrow.up.right.square")
                }
            }.buttonStyle(.link)
        }.padding(16).frame(width: 354)
        .background {
            // Only the exposed background dismisses. Buttons, pickers and scrolling take precedence.
            Color(nsColor: .windowBackgroundColor)
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
        }
    }

    private func choices(_ group: ProxyGroup, _ snapshot: ProxySnapshot) -> some View {
        let names = ProxyNodeFilter().visible(group, types: snapshot.nodeTypes, delays: model.delays, favorites: model.favorites)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker(proxyText("代理组", "Group"), selection: $model.groupName) {
                    ForEach(snapshot.groups, id: \.name) { Text($0.name).tag($0.name) }
                }.labelsHidden().frame(maxWidth: .infinity)
                if model.testing {
                    Button("\(model.testProgress.done)/\(model.testProgress.total)  " + proxyText("取消", "Cancel"), action: model.cancelTest)
                } else {
                    Button(proxyText("测速", "Test")) { model.test(fastest: false, in: group) }.disabled(model.busy)
                }
            }
            HStack(spacing: 9) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                Text(group.selected).font(.headline).lineLimit(1).truncationMode(.middle).help(group.selected)
                Spacer()
                ProxyDelayLabel(delay: model.delays[group.selected], pending: model.testingNodes.contains(group.selected))
            }
            if !group.selectable {
                Text(proxyText("此组由内核自动选择节点", "The core selects this group automatically.")).font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(names, id: \.self) { name in
                        HStack(spacing: 8) {
                            Button { model.choose(name, in: group) } label: {
                                HStack {
                                    Text(name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    ProxyDelayLabel(delay: model.delays[name], pending: model.testingNodes.contains(name))
                                }.frame(height: 28).contentShape(Rectangle())
                            }.disabled(model.busy || !group.selectable).help(name)
                            Button { model.toggleFavorite(name) } label: {
                                Image(systemName: model.favorites.contains(name) ? "star.fill" : "star")
                                    .foregroundStyle(model.favorites.contains(name) ? Color.orange : .secondary)
                            }.accessibilityLabel(proxyText("切换收藏", "Toggle favorite"))
                        }.buttonStyle(.plain).padding(.horizontal, 8)
                        .background(group.selected == name ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }.frame(height: CGFloat(min(5, names.count)) * 30)
        }
    }
}
