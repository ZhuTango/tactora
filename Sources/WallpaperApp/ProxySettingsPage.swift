import SwiftUI
import ServiceManagement

@MainActor struct ProxySettingsPage: View {
    @ObservedObject var model: ProxyModel
    @State private var clear = false
    @State private var routingStatus = ProxyRouting.service.status

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                section(proxyText("启动与恢复", "Startup and recovery"), icon: "power") {
                    HStack {
                        Text(proxyText("系统代理后台服务", "System proxy service"))
                        Spacer()
                        if routingStatus == .enabled {
                            Label(proxyText("已允许", "Allowed"), systemImage: "checkmark.circle")
                        } else if routingStatus == .requiresApproval {
                            Button(proxyText("前往系统设置允许", "Allow in System Settings")) {
                                SMAppService.openSystemSettingsLoginItems()
                            }
                        } else {
                            Button(proxyText("安装并授权", "Install and Allow")) { model.installRoutingService() }
                        }
                    }
                    .onAppear { routingStatus = ProxyRouting.service.status }
                    .onChange(of: model.busy) { busy in if !busy { routingStatus = ProxyRouting.service.status } }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        routingStatus = ProxyRouting.service.status
                    }
                    Toggle(proxyText("方寸启动时运行内核", "Start core with Tactora"),
                           isOn: Binding(get: { model.library.autoStart }, set: { model.options(start: $0) }))
                    HStack(spacing: 20) {
                        Toggle(proxyText("恢复系统代理", "Restore System Proxy"),
                               isOn: Binding(get: { model.library.autoSystem }, set: { model.options(system: $0) }))
                        Toggle(proxyText("恢复虚拟网卡", "Restore TUN"), isOn: $model.restoreTun)
                    }.disabled(!model.library.autoStart)
                    Text(proxyText("开启自动启动后，记住两项开关的最后选择。TUN 需先授权后台服务。关闭窗口不停止代理，退出方寸会释放接管。",
                                   "Auto-start remembers both switches. TUN requires an approved service. Closing this window keeps the core running. Quitting Tactora releases routing."))
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Toggle(proxyText("按每份配置的周期自动更新", "Update profiles on their individual schedules"),
                           isOn: Binding(get: { model.library.autoUpdate }, set: { model.options(update: $0) }))
                }.disabled(model.busy || model.library.current == nil)
                section(proxyText("菜单栏", "Menu bar"), icon: "menubar.rectangle") {
                    Toggle(proxyText("在方寸菜单栏最右侧显示代理入口", "Show proxy at the right end of Tactora’s menu bar controls"),
                           isOn: $model.showStatus)
                    HStack(spacing: 20) {
                        Toggle(proxyText("第一行显示节点", "Current node on top"), isOn: $model.showStatusNode)
                        Toggle(proxyText("第二行显示下载和上传速度", "Download and upload rates below"), isOn: $model.showStatusRate)
                    }.disabled(!model.showStatus)
                    Text(proxyText("系统代理或 TUN 接管网络，或有应用连接本地代理时，显示勾选的信息。未连接时只显示地球图标。",
                                   "The selected details appear when System Proxy or TUN is active, or an app uses the local proxy. Otherwise, only the globe appears."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                section(proxyText("流量与隐私", "Traffic and privacy"), icon: "lock.shield") {
                    HStack {
                        Toggle(proxyText("在本机保留最近 31 天的流量汇总", "Keep hourly traffic totals locally for 31 days"), isOn: $model.collectTotals)
                        Spacer()
                        Button(proxyText("清空历史…", "Clear History…")) { clear = true }.disabled(model.usage.hours.isEmpty)
                    }
                    Text(proxyText("汇总仅含时间和流量。连接与日志默认只在内存中处理，详细记录可在实时日志页单独开启。",
                                   "Totals contain only time and bytes. Connections and logs stay in memory unless you start recording in Live Logs."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                section(proxyText("内核与许可", "Core and licenses"), icon: "cpu") {
                    HStack {
                        Text("Mihomo  " + model.version).font(.body.monospacedDigit())
                        Spacer()
                        Button(proxyText("查看开源许可", "Open Licenses")) {
                            if let url = Bundle.main.resourceURL?.appendingPathComponent("Proxy") { NSWorkspace.shared.open(url) }
                        }
                    }
                    Text(proxyText("仅监听本机。节点测速通过各节点访问 www.gstatic.com。", "Listens on loopback only. Latency tests contact www.gstatic.com through each proxy."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(1)
        }
        .alert(proxyText("清空代理流量历史？", "Clear proxy traffic history?"), isPresented: $clear) {
            Button(proxyText("取消", "Cancel"), role: .cancel) {}
            Button(proxyText("清空", "Clear"), role: .destructive, action: model.clearHistory)
        } message: {
            Text(proxyText("保留本次运行的实时统计。已清空的历史无法恢复。", "Live session counters will be kept. This cannot be undone."))
        }
    }

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }.toggleStyle(.switch).controlSize(.small).frame(maxWidth: .infinity, alignment: .leading).padding(16).modifier(ProxySurface())
    }
}
