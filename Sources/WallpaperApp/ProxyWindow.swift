import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ProxyWindow: NSWindowController, NSWindowDelegate {
    private let model: ProxyModel
    private var sampling: Task<Void, Never>?

    init(model: ProxyModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 570),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: ProxyDashboard(model: model))
        window.title = AppLanguage.english ? "Tactora · Network Proxy" : "方寸 · 网络代理"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 740, height: 570))
        window.contentMinSize = NSSize(width: 670, height: 510)
        window.center()
        super.init(window: window)
        window.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        sampling?.cancel()
        sampling = Task { [weak self] in
            while !Task.isCancelled {
                if self?.window?.occlusionState.contains(.visible) == true { await self?.model.sample() }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        sampling?.cancel()
        sampling = nil
    }
}

@MainActor
struct ProxyDashboard: View {
    @ObservedObject var model: ProxyModel
    @State private var showSubscribe = false
    @State private var showMigration = false
    @State private var canMigrate = false
    @State private var address = ""
    @State private var name = ""
    @State private var deleting: ProxyEntry?
    @State private var ruleText = ""
    @State private var editingRules = false
    @State private var query = ""

    private func t(_ cn: String, _ en: String) -> String { AppLanguage.english ? en : cn }

    var body: some View {
        VStack(spacing: 16) {
            header
            if let error = model.error {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.padding(10).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            Picker("", selection: $model.page) {
                Text(t("节点", "Nodes")).tag(0)
                Text(t("配置与订阅", "Profiles")).tag(1)
                Text(t("分流规则", "Rules")).tag(2)
                Text(t("连接", "Connections") + (model.running ? "  \(model.connections.count)" : "")).tag(3)
                Text(t("设置", "Settings")).tag(4)
            }.labelsHidden().pickerStyle(.segmented).onChange(of: model.page) { _ in query = "" }
            Group {
                switch model.page {
                case 1: profiles
                case 2: rules
                case 3: connections
                case 4: preferences
                default: nodes
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(20)
        .frame(minWidth: 670, minHeight: 510)
        .disabled(model.busy)
        .onAppear { canMigrate = FileManager.default.fileExists(atPath: model.vergeDirectory.appendingPathComponent("profiles.yaml").path) }
        .sheet(isPresented: $showSubscribe) { subscriptionSheet }
        .sheet(isPresented: $editingRules) { ruleSheet }
        .alert(t("导入 Clash Verge 当前配置？", "Import the active Clash Verge profile?"), isPresented: $showMigration) {
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("导入并使用", "Import and Use")) { model.importVerge() }
        } message: {
            Text(t("方寸会保存当前配置和有效的 HTTP 或 HTTPS 订阅地址。HTTP 更新会明文传输订阅凭据。不会修改 Clash Verge 或导入脚本与覆写。内核运行时立即切换。",
                   "Tactora saves the active profile and its HTTP or HTTPS subscription URL. HTTP updates send credentials in clear text. Scripts and overrides are skipped. Clash Verge stays unchanged. A running core switches immediately."))
        }
        .alert(t("删除此配置？", "Delete this profile?"), isPresented: Binding(get: { deleting != nil },
               set: { if !$0 { deleting = nil } }), presenting: deleting) { entry in
            Button(t("删除", "Delete"), role: .destructive) { model.remove(entry.id) }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: { entry in Text(entry.name) }
    }

    private var header: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "network")
                    .font(.system(size: 24, weight: .medium)).foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.library.current?.name ?? t("尚未配置代理", "No profile selected"))
                        .font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Circle().fill(model.running ? Color.green : Color.secondary).frame(width: 7, height: 7)
                        Text(model.running ? "Mihomo \(model.version)  ·  127.0.0.1:\(model.port)" :
                             t("内核未运行", "Core stopped")).textSelection(.enabled)
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                if model.running {
                    Button(t("停止内核", "Stop Core")) { model.stop() }
                } else {
                    Button(t("启动内核", "Start Core")) { model.start() }
                        .buttonStyle(.borderedProminent).disabled(model.library.current == nil)
                }
                Toggle(t("系统代理", "System Proxy"), isOn: Binding(get: { model.system }, set: { model.systemProxy($0) }))
                    .toggleStyle(.switch).disabled(!model.running && !model.system)
            }
            if model.running {
                Divider()
                HStack {
                    Picker("", selection: Binding(get: { model.library.mode }, set: { model.setMode($0) })) {
                        Text(t("规则", "Rule")).tag("rule")
                        Text(t("全局", "Global")).tag("global")
                        Text(t("直连", "Direct")).tag("direct")
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 225)
                    Spacer()
                    Label(model.rates.up, systemImage: "arrow.up").foregroundStyle(.secondary)
                    Label(model.rates.down, systemImage: "arrow.down").foregroundStyle(Color.accentColor)
                }.monospacedDigit()
            }
        }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    private func empty(_ symbol: String, _ title: String, _ description: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(description).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            if model.library.current == nil && model.page != 1 {
                Button(t("前往导入", "Import a profile")) { model.page = 1 }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var stopped: some View {
        empty("power", t("内核未运行", "Core stopped"),
              t("导入配置后启动内核，即可查看节点、规则和连接。", "Import a profile and start the core to see nodes, rules and connections."))
    }

    private var nodes: some View {
        VStack(spacing: 12) {
            if let group = model.group {
                HStack {
                    Picker(t("代理组", "Group"), selection: $model.groupName) {
                        ForEach(model.snapshot?.groups ?? [], id: \.name) { item in Text(item.name).tag(item.name) }
                    }.frame(maxWidth: 320).disabled(model.testing)
                    Spacer()
                    if model.testing {
                        ProgressView().controlSize(.small)
                        Button(t("取消测速", "Cancel Test")) { model.cancelTest() }
                    } else {
                        Button(t("整组测速", "Test Group")) { model.test(fastest: false) }
                        Button(t("选择最快", "Pick Fastest")) { model.test(fastest: true) }.disabled(!group.selectable)
                    }
                }
                HStack {
                    TextField(t("搜索节点", "Search nodes"), text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    Spacer()
                    Text((group.selectable ? t("当前", "Current") : t("自动", "Automatic")) + " · " + group.selected)
                        .lineLimit(1).foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 10)], spacing: 10) {
                        ForEach(group.nodes.filter { matches($0) }, id: \.self) { node in
                            Button { model.choose(node) } label: {
                                HStack {
                                    let selected = group.selected == node
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                    Text(node).lineLimit(1)
                                    Spacer()
                                    if let delay = model.delays[node] {
                                        Text(delay < 0 ? t("超时", "Timeout") : "\(delay) ms")
                                            .font(.caption.monospacedDigit()).foregroundStyle(delay < 0 ? Color.orange : Color.secondary)
                                    }
                                }.padding(12).background(.background, in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!group.selectable || model.testing).help(node)
                        }
                    }
                }
            } else { stopped }
        }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { importProfile() } label: { Label(t("导入 YAML", "Import YAML"), systemImage: "folder") }
                Button { showSubscribe = true } label: { Label(t("添加订阅", "Add Subscription"), systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                if canMigrate {
                    Button(t("从 Clash Verge 导入…", "Import from Clash Verge…")) { showMigration = true }
                }
                Spacer()
                if model.running { Text(t("验证后立即生效", "Applies immediately")).foregroundStyle(.secondary) }
            }
            if model.library.entries.isEmpty {
                empty("doc.badge.plus", t("导入第一份代理配置", "Import your first profile"),
                      t("选择含内联节点的 Clash / Mihomo 文件，或添加 HTTP 或 HTTPS 订阅。导入后，点击上方「启动内核」。",
                        "Choose a Clash or Mihomo file with inline nodes, or add an HTTP or HTTPS subscription. Then click Start Core."))
            } else {
                List(model.library.entries) { entry in
                    HStack(spacing: 12) {
                        let selected = entry.id == model.library.selected
                        Image(systemName: entry.address == nil ? "doc" : "link").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.name).lineLimit(1)
                            Text(profileType(entry) +
                                 " · " + entry.updated.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected { Label(t("当前", "Active"), systemImage: "checkmark").foregroundStyle(Color.accentColor) }
                        else { Button(t("使用", "Use")) { model.select(entry.id) } }
                        if entry.address != nil { Button(t("更新", "Update")) { model.update(entry.id) } }
                        Button { deleting = entry } label: { Image(systemName: "trash") }
                            .help(t("删除本地副本", "Remove local copy")).disabled(selected && model.running)
                    }.padding(.vertical, 6)
                }.buttonStyle(.borderless)
            }
            Text(t("仅导入信任的配置。地址和节点保存在本机，地理规则首次使用时从 GitHub 下载数据。",
                   "Use trusted profiles only. URLs and nodes stay on this Mac. Geo rules fetch databases from GitHub on first use."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func profileType(_ entry: ProxyEntry) -> String {
        if entry.vergeSnapshot == true { return t("本地副本 · 不自动更新", "Local copy · No automatic updates") }
        guard let scheme = entry.address?.scheme else { return t("本地文件", "Local file") }
        return scheme.uppercased() + t(" 订阅", " subscription")
    }

    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yaml, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { model.importFile(url) }
    }

    private var subscriptionSheet: some View {
        let cleartext = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
        return VStack(alignment: .leading, spacing: 14) {
            Text(t("添加订阅", "Add Subscription")).font(.headline)
            TextField(t("名称（可选）", "Name (optional)"), text: $name)
            HStack {
                SecureField(t("HTTP 或 HTTPS 订阅地址", "HTTP or HTTPS subscription URL"), text: $address)
                Button(t("粘贴", "Paste")) { address = NSPasteboard.general.string(forType: .string) ?? "" }
            }
            if cleartext {
                Text(t("HTTP 会明文传输订阅凭据，请仅在可信网络中使用。",
                       "HTTP sends subscription credentials in clear text. Use only on a trusted network."))
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(t("使用包含内联节点的 Clash YAML 订阅直链。链接将保存在本机，以便更新。", "Use a direct Clash YAML URL with inline nodes. It will be saved on this Mac for updates."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { address = ""; name = ""; showSubscribe = false }.keyboardShortcut(.cancelAction)
                Button(t("导入并使用", "Import and Use")) {
                    model.subscribe(address, name: name)
                    address = ""; name = ""; showSubscribe = false
                }.keyboardShortcut(.defaultAction).disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 440)
    }

    private func matches(_ value: String) -> Bool {
        query.isEmpty || value.localizedCaseInsensitiveContains(query)
    }

    private var rules: some View {
        VStack(spacing: 12) {
            HStack {
                TextField(t("搜索规则", "Search rules"), text: $query).textFieldStyle(.roundedBorder)
                Button(t("编辑优先规则…", "Edit Priority Rules…")) {
                    ruleText = model.library.current?.rules.joined(separator: "\n") ?? ""
                    editingRules = true
                }.disabled(model.library.current == nil)
            }
            if let snapshot = model.snapshot {
                List(Array(snapshot.rules.filter { matches($0) }.enumerated()), id: \.offset) { rule in
                    Text(rule.element).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            } else { stopped }
        }
    }

    private var ruleSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("优先规则", "Priority Rules")).font(.headline)
            Text(t("每行一条，排在当前配置的原有规则之前。留空可恢复原规则。",
                   "One rule per line, evaluated before the current profile’s rules. Clear to reset."))
            Text("DOMAIN-SUFFIX,example.org,DIRECT\nPROCESS-NAME,Example,REJECT")
                .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            TextEditor(text: $ruleText).font(.system(.body, design: .monospaced)).frame(height: 200)
            HStack {
                Spacer()
                Button(t("取消", "Cancel")) { editingRules = false }.keyboardShortcut(.cancelAction)
                Button(t("验证并应用", "Validate and Apply")) { editingRules = false; model.saveRules(ruleText) }
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 520)
    }

    private var connections: some View {
        VStack {
            if !model.running { stopped }
            else if model.connections.isEmpty {
                empty("point.3.connected.trianglepath.dotted", t("暂无连接", "No connections"),
                      t("仅显示经过方寸的连接。", "Only traffic routed through Tactora appears here."))
            } else {
                TextField(t("搜索应用或地址", "Search by app or host"), text: $query).textFieldStyle(.roundedBorder)
                List(model.connections.filter { matches($0.title) }, id: \.id) { row in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(row.title).lineLimit(1).textSelection(.enabled)
                            Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button(t("断开", "Close")) { model.disconnect(row.id) }.buttonStyle(.borderless)
                    }.padding(.vertical, 4)
                }
            }
        }
    }

    private var preferences: some View {
        Form {
            Section {
                Toggle(t("方寸启动时运行内核", "Start core with Tactora"),
                       isOn: Binding(get: { model.library.autoStart }, set: { model.options(start: $0) }))
                Toggle(t("同时开启系统代理", "Also enable the system proxy"),
                       isOn: Binding(get: { model.library.autoSystem }, set: { model.options(system: $0) }))
                    .disabled(!model.library.autoStart)
                Toggle(t("每 12 小时自动更新订阅", "Update subscriptions every 12 hours"),
                       isOn: Binding(get: { model.library.autoUpdate }, set: { model.options(update: $0) }))
            } footer: {
                Text(t("如需开机运行，请同时在「设置 → 通用」开启登录时启动方寸。", "To start at login, enable Launch at login in General settings."))
            }
            Section {
                Text(t("系统代理作用于当前网络服务。请先关闭其他代理客户端的系统代理和 TUN。切换网络服务后，请重新开关系统代理。",
                       "Applies to the current network service. Turn off other system proxies and TUN clients first. Toggle again after changing services."))
                Text(t("测速通过节点访问 www.gstatic.com。配置仅监听本机，不接管虚拟网卡。",
                       "Latency tests contact www.gstatic.com through the node. Loopback only. TUN is unavailable."))
                Button(t("查看内核与开源许可", "View Open Source Licenses")) {
                    if let folder = Bundle.main.resourceURL?.appendingPathComponent("Proxy") { NSWorkspace.shared.open(folder) }
                }
            }
        }.formStyle(.grouped)
    }
}
