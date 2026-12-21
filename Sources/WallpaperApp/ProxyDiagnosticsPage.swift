import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ProxyDiagnosticsPage: View {
    @ObservedObject var model: ProxyModel
    @State private var checks: ProxyDiagnostics?
    @State private var checking = false
    @State private var testing = false
    @State private var target = ""
    @State private var node = ""
    @State private var task: Task<Void, Never>?
    @State private var error = ""

    private func t(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

    private var nodes: [String] {
        let groups = Set(model.snapshot?.groups.map(\.name) ?? [])
        let reserved: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE", "GLOBAL"]
        return (model.snapshot?.nodeTypes.keys.filter { !groups.contains($0) && !reserved.contains($0) } ?? [])
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { refresh() } label: { Label(t("重新检查", "Recheck"), systemImage: "arrow.clockwise") }
                    .disabled(checking || testing)
                if checking { ProgressView().controlSize(.small) }
                if let checks { Text(checks.time, style: .time).foregroundStyle(.secondary) }
                Spacer()
                Button { export() } label: { Label(t("导出脱敏报告…", "Export safe report…"), systemImage: "square.and.arrow.up") }
                    .disabled(checks == nil || checking || testing)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let checks {
                        localCard(checks)
                        testCard(checks)
                    }
                    if !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Text(t("报告仅含检查时间、连接与规则数量、状态和测试结果。不会导出订阅、应用、访问地址、节点名或日志。",
                           "The report contains time, counts, status and test results. It omits subscriptions, apps, addresses, node names and logs."))
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { refresh() }
        .onChange(of: model.api.map(ObjectIdentifier.init)) { _ in refresh() }
        .onChange(of: model.snapshot?.groups.map(\.name)) { _ in
            if !nodes.contains(node) { refresh() }
        }
        .onDisappear { task?.cancel() }
    }

    private func localCard(_ value: ProxyDiagnostics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("本机检查", "Local checks")).font(.headline)
            status(t("网络路径", "Network path"), value.pathAvailable, t("已连接", "Available"),
                   t("请检查 Wi-Fi 或网线", "Check Wi-Fi or Ethernet"))
            status(t("代理内核", "Core"), value.coreRunning ? value.controllerReady : nil,
                   t("控制接口正常", "Controller available"), t("请重启代理内核", "Restart the core"),
                   idle: t("未启动", "Stopped"))
            status(t("代理端口", "Mixed port"), value.coreRunning ? value.socksReady : nil,
                   t("SOCKS5 握手成功", "SOCKS5 handshake passed"),
                   t("端口无响应，请检查端口冲突", "No response. Check for a port conflict."))
            status(t("系统代理", "System proxy"), value.systemEnabled || value.otherProxy ? value.systemMatched : nil,
                   t("指向方寸", "Using Tactora"), value.otherProxy ?
                   t("检测到其他代理，请检查是否冲突", "Another proxy is active. Check for conflicts.") :
                   t("设置未生效，请重新开启", "Settings did not apply. Enable again."),
                   idle: t("已关闭", "Off"))
            status("TUN", value.tunRunning ? true : nil, t("已开启", "On"), "", idle: t("已关闭", "Off"))
        }.padding(14).diagnosticCard()
    }

    private func status(_ name: String, _ pass: Bool?, _ success: String, _ failure: String, idle: String = "—") -> some View {
        HStack(spacing: 10) {
            Image(systemName: pass == nil ? "minus.circle" : (pass == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"))
                .foregroundStyle(pass == nil ? Color.secondary : (pass == true ? .green : .orange))
                .frame(width: 16)
            Text(name).fontWeight(.medium).frame(width: 112, alignment: .leading)
            Text(pass == nil ? idle : (pass == true ? success : failure)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private func testCard(_ value: ProxyDiagnostics) -> some View {
        let names = nodes
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t("连通性测试", "Connectivity test")).font(.headline)
                Spacer()
                if testing { ProgressView().controlSize(.small) }
                Button(t("开始测试", "Run test")) { test() }.buttonStyle(.borderedProminent)
                    .disabled(testing || checking || !value.controllerReady || model.busy)
            }
            HStack {
                Picker(t("节点", "Node"), selection: $node) {
                    Text(t("仅直连", "Direct only")).tag("")
                    ForEach(names, id: \.self) { Text(verbatim: $0).tag($0) }
                }.frame(maxWidth: 210).disabled(testing || names.isEmpty)
                TextField(ProxyAPI.defaultTestURL, text: $target)
                    .textFieldStyle(.roundedBorder).disabled(testing)
            }
            .onChange(of: node) { _ in checks?.probe = nil }
            .onChange(of: target) { _ in checks?.probe = nil }
            Text(t("点击测试后，内核会查询目标域名，并分别通过直连和选中节点访问该网址。不会切换节点。",
                   "The core will query DNS, then reach the URL directly and through your chosen node. The active route stays unchanged."))
                .font(.caption).foregroundStyle(.secondary)
            if let result = value.probe {
                Divider()
                status("DNS", result.dns, t("已获得 IPv4 地址", "IPv4 address found"),
                       t("无 A 记录，检查 DNS 或目标域名", "No A record. Check DNS and hostname."))
                latency(t("直连", "Direct"), result.directMilliseconds)
                if let delay = result.nodeMilliseconds { latency(t("所选节点", "Chosen node"), delay) }
                if let delay = result.nodeMilliseconds, delay < 1, result.directMilliseconds > 0 {
                    Text(t("直连正常。可更换节点，或检查订阅是否过期。",
                           "Direct access works. Try another node or check subscription expiry.")).foregroundStyle(.orange)
                }
            }
        }.padding(14).diagnosticCard()
    }

    private func latency(_ name: String, _ delay: Int) -> some View {
        status(name, delay > 0, "\(delay) ms", t("未连通或超时", "Failed or timed out"))
    }

    private func refresh() {
        task?.cancel()
        testing = false
        checking = true
        error = ""
        let api = model.api
        let available = nodes
        node = model.effectiveNode.flatMap { available.contains($0) ? $0 : nil } ?? available.first ?? ""
        task = Task {
            async let path = ProxyDiagnostics.networkAvailable()
            let status = await ProxyDiagnostics.local(api: api, port: model.port)
            let network = await path
            guard !Task.isCancelled, api === model.api else { return }
            model.reflectSystem()
            checks = ProxyDiagnostics(pathAvailable: network, coreRunning: model.running, controllerReady: status.controller,
                                      socksReady: status.socks, systemEnabled: model.system, systemMatched: model.systemActive,
                                      otherProxy: model.anotherProxy, tunRunning: model.tun.enabled,
                                      groupCount: model.snapshot?.groups.count ?? 0, ruleCount: model.snapshot?.rules.count ?? 0,
                                      connectionCount: model.connections.count)
            checking = false
        }
    }

    private func test() {
        guard let api = model.api else { return }
        testing = true
        error = ""
        checks?.probe = nil
        task = Task {
            do {
                let result = try await ProxyDiagnostics.test(api: api, node: node.isEmpty ? nil : node, url: target)
                guard !Task.isCancelled, api === model.api else { return }
                checks?.probe = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = t("请检查测速地址，使用有效的 HTTP 或 HTTPS 链接。", "Check the test address. Use a valid HTTP or HTTPS URL.")
            }
            testing = false
        }
    }

    private func export() {
        guard let checks else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Tactora-diagnostics.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try checks.report().write(to: url, options: .atomic) }
        catch { self.error = t("无法写入报告，请检查文件权限。", "Unable to write the report. Check file permissions.") }
    }
}

private extension View {
    func diagnosticCard() -> some View {
        self.background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.09)))
    }
}
