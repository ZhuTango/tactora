import SwiftUI

@MainActor
struct ProxyDNSPage: View {
    @ObservedObject var model: ProxyModel
    @State private var settings = ProxyDNSSettings()
    @State private var domain = ""
    @State private var record = "A"
    @State private var output = ""
    @State private var checking = false
    @State private var failed = false

    private var saved: ProxyDNSSettings { model.library.current?.dns ?? ProxyDNSSettings() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Picker("", selection: $settings.advanced) {
                        Text(proxyText("智能默认", "Automatic")).tag(false)
                        Text(proxyText("高级设置", "Advanced")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 228)
                    Spacer()
                    Button(proxyText("还原", "Reset")) { settings = saved }.disabled(saved == settings)
                    Button(proxyText("应用", "Apply")) {
                        let changes = settings
                        model.run { try await model.engine.changeDNS(changes) }
                    }.buttonStyle(.borderedProminent).disabled(saved == settings || model.library.current == nil)
                }
                if model.library.current == nil {
                    Button(proxyText("请先导入配置", "Import a profile first")) { model.page = 1 }
                } else if settings.advanced {
                    advanced
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(proxyText("加密解析与自动回退", "Encrypted DNS with fallback"), systemImage: "lock.shield")
                            .font(.headline).foregroundStyle(Color.accentColor)
                        Text(proxyText("优先使用阿里和腾讯的加密 DNS。无结果或返回保留地址时，回退至 Cloudflare 和 Google。仅影响通过方寸的请求。",
                                       "Use encrypted AliDNS and DNSPod first. Fall back to Cloudflare and Google for missing or reserved addresses. Applies to requests through Tactora."))
                            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                    }.profileCard()
                }
                test
            }
        }.disabled(model.busy)
        .onAppear { settings = saved }
        .onChange(of: model.library.selected) { _ in settings = saved; output = "" }
        .onChange(of: saved) { settings = $0 }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle(proxyText("国内外分流", "Split China / global"), isOn: $settings.splitByRegion)
                Spacer()
                Toggle("IPv6", isOn: $settings.ipv6)
                Toggle("Fake IP", isOn: $settings.fakeIP)
            }.toggleStyle(.switch).controlSize(.small)
            HStack(alignment: .top, spacing: 12) {
                field(settings.splitByRegion ? proxyText("国内域名", "China") : proxyText("所有域名", "All domains"), $settings.domestic)
                if settings.splitByRegion { field(proxyText("其他域名", "Other domains"), $settings.overseas) }
            }
            Text(proxyText("每行一个地址，支持 IP、DoH (https://) 和 DoT (tls://)。启用分流会下载校验过的 GeoSite 数据，通过 cn 列表和 .cn 后缀识别国内域名。",
                           "One endpoint per line. Supports IP, DoH (https://) and DoT (tls://). Split routing downloads a verified GeoSite database and matches its cn list and .cn suffix."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if settings.fakeIP {
                field(proxyText("排除以下域名，返回真实地址", "Return real IPs for these domains"), $settings.excluded)
            }
        }.profileCard()
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            TextEditor(text: value).font(.system(.callout, design: .monospaced))
                .frame(height: 72).padding(5).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
        }
    }

    private var test: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(proxyText("解析测试", "DNS query"), systemImage: "magnifyingglass").font(.headline)
                Spacer()
                Button(proxyText("清空内核缓存", "Clear Core Cache")) { query(flush: true) }
                    .disabled(!model.running || checking)
            }
            HStack {
                TextField("example.org", text: $domain).textFieldStyle(.roundedBorder)
                Picker("", selection: $record) {
                    ForEach(["A", "AAAA", "CNAME", "MX", "TXT", "NS"], id: \.self) { Text($0) }
                }.frame(width: 90).labelsHidden()
                Button(proxyText("解析", "Query")) { query(flush: false) }
                    .disabled(!model.running || checking || domain.isEmpty)
                if checking { ProgressView().controlSize(.small) }
            }
            if !model.running {
                Text(proxyText("启动内核后可测试当前生效的设置。", "Start the core to test active settings.")).foregroundStyle(.secondary)
            } else if !output.isEmpty {
                Text(output).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .foregroundStyle(failed ? Color.orange : Color.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.profileCard()
    }

    private func query(flush: Bool) {
        guard let api = model.api else { return }
        checking = true
        output = ""
        failed = false
        Task {
            defer { checking = false }
            do {
                if flush {
                    try await api.flushDNS()
                    output = proxyText("缓存已清空。", "Cache cleared.")
                } else {
                    let answers = try await api.dnsQuery(domain.trimmingCharacters(in: .whitespacesAndNewlines), type: record)
                    output = answers.isEmpty ? proxyText("没有匹配记录。", "No matching records.") : answers.joined(separator: "\n")
                }
            } catch { failed = true; output = error.localizedDescription }
        }
    }
}
