import SwiftUI
import ServiceManagement

struct ProxyTunSettingsView: View {
    @ObservedObject var controller: ProxyTunController
    let port: Int
    let api: ProxyAPI?
    let english: Bool
    var toggle: ((Bool) -> Void)? = nil
    @Environment(\.scenePhase) private var phase
    @State private var confirmRemoval = false

    private func t(_ cn: String, _ en: String) -> String { english ? en : cn }

    private var serviceText: String {
        switch controller.status {
        case .enabled: return t("已授权", "Authorized")
        case .requiresApproval: return t("等待系统批准", "Approval required")
        case .notRegistered: return t("未安装", "Not installed")
        default: return t("服务不可用", "Unavailable")
        }
    }

    private var invalid: Bool {
        controller.options.autoRoute && (try? ProxyTunRoute.plan(excluding: controller.options.exclusions)) == nil
    }

    private var locked: Bool { controller.busy || controller.enabled }

    private var connection: some View {
        Section {
            Toggle(isOn: Binding(get: { controller.enabled }, set: { value in
                if let toggle { toggle(value) }
                else { Task { try? await controller.setEnabled(value, port: port, api: api) } }
            })) {
                HStack {
                    Label(controller.enabled ? t("已连接", "Connected") + " · " + controller.device : t("启用虚拟网卡", "Enable TUN"),
                          systemImage: "network")
                    if controller.busy { ProgressView().controlSize(.small) }
                }
            }
            .toggleStyle(.switch)
            .disabled(controller.busy || (!controller.enabled && invalid))
            if let problem = controller.problem {
                Label(problem.text(english), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } footer: {
            Text(t("可与系统代理独立使用。首次开启需批准后台服务。请先断开其他 VPN。", "Works independently of System Proxy. Approve the helper on first use and disconnect other VPNs."))
        }
    }

    private var helper: some View {
        Section {
            LabeledContent {
                Text(serviceText).foregroundStyle(.secondary)
                Button { controller.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help(t("刷新服务状态", "Refresh service status"))
            } label: {
                Label(t("网络辅助服务", "Network helper"), systemImage: "lock.shield")
            }
            HStack {
                if controller.status == .requiresApproval {
                    Button(t("打开登录项与扩展", "Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                } else if !controller.serviceReady {
                    Button(t("安装并授权", "Install & Authorize")) { Task { await controller.maintain(.install) } }
                }
                if controller.status == .enabled || controller.status == .requiresApproval {
                    Button(t("修复服务", "Repair Helper")) { Task { await controller.maintain(.repair) } }
                    Button(t("卸载服务", "Uninstall Helper"), role: .destructive) { confirmRemoval = true }
                }
            }.disabled(locked)
        } footer: {
            Text(t("仅负责创建虚拟网卡和管理临时路由、DNS。代理内核仍以普通用户运行。", "The helper manages only the virtual interface, temporary routes and DNS. The core stays unprivileged."))
        }
    }

    private var routing: some View {
        Section {
            Picker(t("网络栈", "Network stack"), selection: $controller.options.stack) {
                ForEach(ProxyTunOptions.Stack.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Toggle(t("自动路由", "Automatic routing"), isOn: $controller.options.autoRoute)
            Toggle(t("劫持 DNS（TCP 与 UDP 53）", "Intercept DNS (TCP & UDP port 53)"), isOn: $controller.options.hijackDNS)
            if controller.options.autoRoute {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(t("排除的 IPv4 网段", "Excluded IPv4 networks"))
                        Spacer()
                        Button(t("排除局域网", "Exclude LAN")) {
                            controller.options.exclusions = "10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16"
                        }.controlSize(.small)
                    }
                    TextField("192.168.0.0/16, 10.0.0.0/8", text: $controller.options.exclusions, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                    if invalid { Text(ProxyTunError.invalidExclusions.text(english)).foregroundStyle(.orange).font(.caption) }
                }
            }
        } header: {
            Text(t("路由与解析", "Routing & DNS"))
        } footer: {
            if controller.enabled {
                Text(t("先关闭虚拟网卡再修改。修改 DNS 配置时会重新连接。", "Turn TUN off to edit options. DNS changes reconnect the tunnel."))
            } else if !controller.options.autoRoute {
                Text(t("关闭自动路由后仅创建网卡，不接管系统流量或系统解析器。", "With automatic routing off, no system traffic or resolver is redirected."))
            } else {
                Text(t("使用当前配置的 DNS 服务器。更具体的本地路由优先，IPv6 接管已连接网络的全球单播地址。", "Uses your profile’s DNS servers. More specific local routes take precedence. IPv6 includes global unicast when available."))
            }
        }
        .disabled(locked)
    }

    var body: some View {
        Form {
            connection
            helper
            routing
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { controller.refresh() }
        .onChange(of: phase) { if $0 == .active { controller.refresh() } }
        .alert(t("卸载网络辅助服务？", "Uninstall network helper?"), isPresented: $confirmRemoval) {
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("卸载", "Uninstall"), role: .destructive) { Task { await controller.maintain(.remove) } }
        } message: {
            Text(t("系统代理和订阅不受影响。下次使用虚拟网卡需要重新授权。", "This keeps your profiles and System Proxy settings. TUN will require authorization again."))
        }
    }
}
