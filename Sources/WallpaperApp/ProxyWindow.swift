import AppKit
import SwiftUI

@MainActor
func proxyText(_ cn: String, _ en: String) -> String { AppLanguage.english ? en : cn }

enum ProxyPage: Int, CaseIterable {
    case overview = 5, nodes = 0, profiles = 1, rules = 2, traffic = 3, logs = 6
    case diagnostics = 7, dns = 8, tunnel = 9, settings = 4

    @MainActor var title: String {
        switch self {
        case .overview: return proxyText("概览", "Overview")
        case .nodes: return proxyText("代理节点", "Proxies")
        case .profiles: return proxyText("订阅管理", "Profiles")
        case .rules: return proxyText("分流规则", "Rules")
        case .traffic: return proxyText("网络连接", "Connections")
        case .logs: return proxyText("实时日志", "Live Logs")
        case .diagnostics: return proxyText("网络诊断", "Diagnostics")
        case .dns: return proxyText("DNS 设置", "DNS")
        case .tunnel: return proxyText("虚拟网卡", "TUN")
        case .settings: return proxyText("代理设置", "Settings")
        }
    }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .nodes: return "point.3.connected.trianglepath.dotted"
        case .profiles: return "square.stack.3d.up"
        case .rules: return "arrow.triangle.branch"
        case .traffic: return "arrow.left.arrow.right"
        case .logs: return "text.alignleft"
        case .diagnostics: return "waveform.path.ecg"
        case .dns: return "globe"
        case .tunnel: return "cable.connector"
        case .settings: return "gearshape"
        }
    }
}

// An accessory app has no standard Edit menu. Route editing shortcuts to the
// actual field editor, including the subscription and YAML sheets.
private final class ProxyPanelWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers {
            if key == "w" { performClose(nil); return true }
            if let text = firstResponder as? NSTextView, Self.edit(text, key) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    static func edit(_ text: NSTextView, _ key: String) -> Bool {
        switch key {
        case "a": text.selectAll(nil)
        case "v": text.paste(nil)
        case "c": text.copy(nil)
        case "x": text.cut(nil)
        case "z": text.undoManager?.undo()
        default: return false
        }
        return true
    }
}

@MainActor
final class ProxyWindow: NSWindowController, NSWindowDelegate {
    private let model: ProxyModel
    private var sheetKeys: Any?
    static let minimum = NSSize(width: 852, height: 598)
    init(model: ProxyModel) {
        self.model = model
        let size = NSSize(width: 1050, height: 710)
        let window = ProxyPanelWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = proxyText("方寸 · 网络代理", "Tactora · Network Proxy")
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: ProxyDashboard(model: model))
        host.sizingOptions = []
        if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
        window.contentViewController = host
        window.setContentSize(size)
        window.contentMinSize = Self.minimum
        window.center()
        if Bundle.main.bundleIdentifier == "local.tango.macbglive" { window.setFrameAutosaveName("TactoraNetworkProxy") }
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }
    func present() {
        // SwiftUI sheets use separate AppKit windows. Restrict the shortcut
        // handler to our attached sheet and its focused field editor.
        if sheetKeys == nil {
            sheetKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let parent = self?.window, let sheet = event.window, sheet.sheetParent === parent,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      let key = event.charactersIgnoringModifiers, let field = sheet.firstResponder as? NSTextView,
                      ProxyPanelWindow.edit(field, key) else { return event }
                return nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        model.visible(true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.visible(window?.occlusionState.contains(.visible) == true)
    }

    func windowWillClose(_ notification: Notification) {
        if let sheetKeys { NSEvent.removeMonitor(sheetKeys); self.sheetKeys = nil }
        model.visible(false)
    }
}

struct ProxySurface: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
    }
}

private struct ProxyMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let pane = NSVisualEffectView()
        pane.material = .sidebar
        pane.blendingMode = .behindWindow
        pane.state = .followsWindowActiveState
        return pane
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

@MainActor
struct ProxyDashboard: View {
    @ObservedObject var model: ProxyModel
    @Environment(\.accessibilityReduceTransparency) private var solid
    private var current: ProxyPage { ProxyPage(rawValue: model.page) ?? .overview }
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 196)
                .background { if solid { Color(nsColor: .windowBackgroundColor) } else { ProxyMaterial() } }
            Divider()
            VStack(spacing: 0) {
                titleBar.padding(.horizontal, 21).frame(height: 78)
                Divider()
                if let error = model.error {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).lineLimit(3).help(error).textSelection(.enabled).font(.callout)
                        Spacer(minLength: 0)
                        Button { model.error = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(proxyText("关闭提示", "Dismiss"))
                    }.padding(10).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                        .padding(.horizontal, 20).padding(.top, 10)
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(20)
            }.background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder private var detail: some View {
        switch current {
        case .overview: ProxyOverview(model: model)
        case .nodes: ProxyNodesPage(model: model)
        case .profiles: ProxyProfilesPage(model: model)
        case .rules: ProxyRulesPage(model: model)
        case .traffic: ProxyTrafficPage(model: model)
        case .logs: ProxyLogsPage(model: model)
        case .diagnostics: ProxyDiagnosticsPage(model: model)
        case .dns: ProxyDNSPage(model: model)
        case .tunnel: ProxyTunSettingsView(controller: model.tun, port: model.port, api: model.api, english: AppLanguage.english, toggle: model.setTun)
        case .settings: ProxySettingsPage(model: model)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "network").font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white).frame(width: 35, height: 35)
                    .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(proxyText("网络代理", "Network Proxy")).font(.system(size: 15, weight: .semibold))
                    Text("Tactora").foregroundStyle(.secondary).font(.system(size: 11, weight: .medium))
                }
            }.padding(.horizontal, 17).padding(.top, 40).padding(.bottom, 19)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(ProxyPage.allCases.enumerated()), id: \.element.rawValue) { index, item in
                        if item == .diagnostics { Divider().padding(.vertical, 8).padding(.horizontal, 7) }
                        navigation(item).keyboardShortcut(KeyEquivalent(Character(String((index + 1) % 10))), modifiers: .command)
                    }
                }.padding(.horizontal, 10).padding(.bottom, 4)
            }
            Spacer(minLength: 4)
            Divider().padding(.horizontal, 14)
            HStack(spacing: 9) {
                Circle().fill(!model.running ? Color.secondary : model.stale ? .orange : .green).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.running ? (model.stale ? proxyText("连接中断", "Unavailable") : proxyText("内核运行中", "Core running")) :
                            proxyText("内核已停止", "Core stopped")).font(.system(size: 12, weight: .medium))
                    Text(model.version.isEmpty ? "Mihomo" : "Mihomo " + model.version)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82)
                        .help("Mihomo " + model.version)
                }
                Spacer()
                ProxyPowerButton(model: model, compact: true).buttonStyle(.borderless)
            }.padding(16)
        }
    }

    private func navigation(_ item: ProxyPage) -> some View {
        let selected = item == current
        return Button {
            if item == .traffic { model.connectionQuery = "" }
            model.page = item.rawValue
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon).font(.system(size: 14, weight: .medium)).frame(width: 22)
                    .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                Text(item.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 1)
                if item == .traffic && model.running {
                    Text(String(model.connections.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).frame(height: 35)
            .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var titleBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(current.title).font(.system(size: 21, weight: .semibold))
                Text(model.library.current?.name ?? proxyText("尚未选择配置", "No active profile"))
                    .lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if model.busy { ProgressView().controlSize(.small) }
            if model.running {
                ProxyModePicker(model: model).frame(width: 188)
                Divider().frame(height: 20).padding(.horizontal, 2)
                ProxyToggle(model: model, tunnel: false)
                ProxyToggle(model: model, tunnel: true)
            } else if model.library.current != nil {
                ProxyPowerButton(model: model)
            }
        }
    }
}

@MainActor struct ProxyPowerButton: View {
    @ObservedObject var model: ProxyModel
    var compact = false
    var body: some View {
        let label = model.running ? proxyText("停止内核", "Stop Core") : proxyText("启动内核", "Start Core")
        let noProfile = model.library.current == nil
        Button {
            if noProfile { model.page = 1 }
            else if model.running { model.stop() }
            else { model.start() }
        } label: {
            if compact { Image(systemName: "power").font(.system(size: 14, weight: .medium)).frame(width: 18,height: 20) }
            else { Label(noProfile ? proxyText("添加配置", "Add Profile") : label, systemImage: noProfile ? "plus" : "power") }
        }.help(noProfile ? proxyText("请先导入配置", "Import a profile first") : label)
            .accessibilityLabel(noProfile ? proxyText("添加配置", "Add Profile") : label)
            .disabled(model.busy)
    }
}

@MainActor struct ProxyModePicker: View {
    @ObservedObject var model: ProxyModel
    var body: some View {
        Picker(proxyText("代理模式", "Proxy mode"), selection: Binding(get: { model.library.mode }, set: { model.setMode($0) })) {
            Text(proxyText("规则", "Rule")).tag("rule")
            Text(proxyText("全局", "Global")).tag("global")
            Text(proxyText("直连", "Direct")).tag("direct")
        }.labelsHidden().pickerStyle(.segmented).disabled(!model.running || model.busy)
    }
}

enum ProxySwitchState: Equatable {
    case off, on, mismatch

    init(requested: Bool, active: Bool) {
        self = requested ? (active ? .on : .mismatch) : .off
    }

    // A changed system proxy still has a recovery record. Allow the user to release it.
    var isOn: Bool { self != .off }

    @MainActor var label: String {
        switch self {
        case .on: return proxyText("已开启", "On")
        case .off: return proxyText("已关闭", "Off")
        case .mismatch: return proxyText("待检查", "Check")
        }
    }
}

/// Inactive menu bar popovers can draw both positions of NSSwitch in gray.
/// Paint the track independently of key-window state and keep native switch semantics.
@MainActor struct ProxySwitchControl: View {
    let title: String
    let state: ProxySwitchState
    let action: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color {
        switch state {
        case .on: return scheme == .dark ? .green : Color(red: 0.03, green: 0.47, blue: 0.23)
        case .off: return .secondary
        case .mismatch: return scheme == .dark ? .orange : Color(red: 0.65, green: 0.32, blue: 0.02)
        }
    }

    var body: some View {
        Button {
            action(!state.isOn)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                Text(state.label).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
                Capsule()
                    .fill(state == .off ? Color.primary.opacity(0.23) : tint)
                    .frame(width: 38, height: 21)
                    .overlay(alignment: state.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 17, height: 17)
                            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5).padding(2)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: state)
            }
            .fixedSize().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(title, isOn: Binding(get: { state.isOn }, set: { action($0) }))
                .toggleStyle(.switch).accessibilityValue(Text(state.label))
        }
    }
}

@MainActor struct ProxyToggle: View {
    @ObservedObject var model: ProxyModel
    let tunnel: Bool
    var body: some View {
        let title = tunnel ? "TUN" : proxyText("系统代理", "System Proxy")
        let state = tunnel ? (model.tun.enabled ? ProxySwitchState.on : .off) :
            ProxySwitchState(requested: model.system, active: model.systemActive)
        ProxySwitchControl(title: title, state: state) { enabled in
            if tunnel { model.setTun(enabled) } else { model.systemProxy(enabled) }
        }
        .disabled(model.busy || (!model.running && !model.system && model.library.current == nil))
        .help(state == .mismatch ? proxyText("系统代理设置已改变，点击可释放原设置。", "System proxy settings changed. Click to release the previous settings.") :
              tunnel ? proxyText("通过虚拟网卡接管流量", "Route traffic through TUN") :
              proxyText("使用当前网络服务的 HTTP、HTTPS 和 SOCKS 代理", "Use HTTP, HTTPS and SOCKS on the active service"))
    }
}
