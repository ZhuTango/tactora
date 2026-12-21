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
        panel.behavior = .semitransient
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
        if panel.isShown, let controller = panel.contentViewController as? NSHostingController<ProxyQuickPanel> {
            sizePanel(controller)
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
        guard let host = button.host, let bar = host.window, !button.isHidden else { return }
        if panel.isShown { closePanel(); return }
        if model.library.current == nil {
            model.page = 1
            openWindow()
            return
        }
        let height = ProxyQuickPanel.height(for: bar.screen?.visibleFrame.height)
        let content = ProxyQuickPanel(model: model, maxHeight: height, dismiss: { [weak self] in
            self?.closePanel()
        }, openWindow: { [weak self] in
            self?.closePanel()
            self?.openWindow()
        })
        // Let the popover own the size, as in Calendar. SwiftUI must not resize
        // the window from its bottom edge when a longer node list arrives.
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = []
        panel.contentViewController = controller
        sizePanel(controller)
        // Segment coordinates refer to the 22 pt image. Anchor to the entire
        // menu bar height, including the extra inset on a notched display.
        let surface = bar.contentView ?? host
        var anchor = surface.bounds
        anchor.origin.x = host.convert(button.frame, to: surface).minX
        anchor.size.width = button.frame.width
        panel.show(relativeTo: anchor, of: surface, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    private func sizePanel(_ controller: NSHostingController<ProxyQuickPanel>) {
        let limit = NSSize(width: ProxyQuickPanel.width, height: controller.rootView.maxHeight)
        let size = model.running ? limit : controller.sizeThatFits(in: limit)
        if panel.contentSize != size { panel.contentSize = size }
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

// A group made entirely of routes can delegate its node list to the active
// selector. Keep mixed groups local so a per-site choice stays per-site.
@MainActor struct ProxyQuickRoute {
    let parents: [ProxyGroup]
    let target: ProxyGroup

    init(_ group: ProxyGroup, groups: [ProxyGroup]) {
        let byName = Dictionary(groups.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = [group.name]
        var path: [ProxyGroup] = []
        var current = group
        while current.selectable,
              let child = byName[current.selected], child.selectable,
              child.nodes.contains(where: { !ProxyModel.reserved.contains($0) }),
              current.nodes.allSatisfy({ byName[$0] != nil || ProxyModel.reserved.contains($0) }),
              seen.insert(child.name).inserted {
            path.append(current)
            current = child
        }
        parents = path
        target = current
    }
}

@MainActor struct ProxyQuickPanel: View {
    static let width: CGFloat = 354
    static func height(for available: CGFloat?) -> CGFloat {
        // Leave room for the native popover arrow and border.
        guard let available, available > 32 else { return 460 }
        return min(460, available - 32)
    }
    @ObservedObject var model: ProxyModel
    var maxHeight: CGFloat = 460
    var dismiss: () -> Void = {}
    let openWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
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
                if maxHeight >= 420 && model.error == nil {
                    HStack {
                        Label(model.rates.down, systemImage: "arrow.down").foregroundStyle(.blue)
                        ProxySparkline(samples: model.usage.recent).frame(height: 26)
                        Label(model.rates.up, systemImage: "arrow.up").foregroundStyle(.teal)
                    }.font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                }
                if let group = model.group, let snapshot = model.snapshot {
                    choices(group, snapshot)
                } else {
                    Spacer(minLength: 0)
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
        }.padding(16).frame(width: Self.width, height: model.running ? maxHeight : nil, alignment: .top)
        .background {
            // Only the exposed background dismisses. Buttons, pickers and scrolling take precedence.
            Color(nsColor: .windowBackgroundColor)
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
        }
    }

    private func choices(_ group: ProxyGroup, _ snapshot: ProxySnapshot) -> some View {
        let route = ProxyQuickRoute(group, groups: snapshot.groups)
        let target = route.target
        let names = ProxyNodeFilter().visible(target, types: snapshot.nodeTypes, delays: model.delays, favorites: model.favorites)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker(proxyText("分组", "Group"), selection: $model.groupName) {
                    ForEach(snapshot.groups, id: \.name) { Text($0.name).tag($0.name) }
                }.disabled(model.busy)
                Spacer(minLength: 0)
                if model.testing {
                    Button("\(model.testProgress.done)/\(model.testProgress.total)  " + proxyText("取消", "Cancel"), action: model.cancelTest)
                } else {
                    Button(proxyText("测速", "Test")) { model.test(fastest: false, in: target) }
                        .disabled(model.busy || names.allSatisfy(ProxyModel.reserved.contains))
                }
            }
            if !route.parents.isEmpty {
                HStack {
                    Text(proxyText("线路", "Route"))
                    Menu {
                        ForEach(route.parents, id: \.name) { parent in
                            Picker(parent.name, selection: selection(in: parent)) {
                                ForEach(parent.nodes, id: \.self) { Text($0).tag($0) }
                            }.pickerStyle(.inline)
                        }
                    } label: {
                        Text(target.name).lineLimit(1).truncationMode(.middle)
                    }.disabled(model.busy)
                    .help(proxyText("切换节点会影响所有使用此线路的分组", "Changing nodes affects every group using this route."))
                }
            }
            if target.selectable {
                Picker(proxyText("切换节点", "Switch node"), selection: selection(in: target)) {
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }.disabled(model.busy || names.isEmpty)
            } else {
                Text(proxyText("此组自动选节点。请在「分组」中选择手动组。", "Automatic selection. Pick a manual group to switch nodes."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if snapshot.mode == "direct" {
                Text(proxyText("切到规则或全局模式后，节点选择才会生效。", "Leave Direct mode to use the selected node."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(names, id: \.self) { name in
                            nodeRow(name, in: target).id(name)
                        }
                    }
                }
                // Open at the pinned favorites. Reveal a new selection even when
                // it was picked from the menu outside the visible rows.
                .onChange(of: target.selected) { name in
                    if target.selectable { list.scrollTo(name) }
                }
            }.id(target.name).frame(maxHeight: .infinity)
        }
    }

    private func selection(in group: ProxyGroup) -> Binding<String> {
        Binding(get: { group.selected }, set: { model.choose($0, in: group, preserveGroup: true) })
    }

    private func nodeRow(_ name: String, in group: ProxyGroup) -> some View {
        let selected = group.selected == name
        return HStack(spacing: 0) {
            Button { model.choose(name, in: group, preserveGroup: true) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").font(.caption.bold())
                        .foregroundStyle(Color.accentColor).opacity(selected ? 1 : 0).accessibilityHidden(true)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    ProxyDelayLabel(delay: model.delays[name], pending: model.testingNodes.contains(name))
                }.padding(.leading, 8).padding(.trailing, 4)
                    .frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
            }.disabled(model.busy || !group.selectable).help(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            Button { model.toggleFavorite(name) } label: {
                Image(systemName: model.favorites.contains(name) ? "star.fill" : "star")
                    .foregroundStyle(model.favorites.contains(name) ? Color.orange : .secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }.accessibilityLabel(proxyText("切换收藏", "Toggle favorite") + " " + name)
        }.buttonStyle(.plain)
        .background(selected ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
