import SwiftUI

@MainActor
struct ProxyTrafficPage: View {
    @ObservedObject var model: ProxyModel
    @State private var byApp = false
    @State private var app: String?
    @State private var selectedID: String?
    @State private var batch: Batch?

    private struct Batch: Identifiable {
        let id = UUID()
        let api: ProxyAPI
        let identifiers: Set<String>
    }

    private func t(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }
    private func bytes(_ value: Int64) -> String { value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    private func appTitle(_ value: String) -> String { value.isEmpty ? t("未知进程", "Unknown process") : value }

    var body: some View {
        let rows = ProxyTraffic.filter(model.connections, query: model.connectionQuery, app: app)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("", selection: $byApp) {
                    Text(t("连接", "Connections")).tag(false)
                    Text(t("应用", "Apps")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                TextField(t("搜索应用、域名、IP、节点或规则", "Search apps, hosts, IPs, nodes or rules"),
                          text: $model.connectionQuery)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: model.connectionQuery) { _ in app = nil }
                if !model.connectionQuery.isEmpty {
                    Button { model.connectionQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).help(t("清空搜索", "Clear search"))
                }
                ProxyRecordingButton(activity: model.activity, running: model.running)
            }
            HStack(spacing: 12) {
                if let app {
                    Button { self.app = nil } label: {
                        Label(appTitle(app), systemImage: "xmark.circle.fill").lineLimit(1)
                    }.buttonStyle(.borderless).help(t("移除应用筛选", "Remove app filter"))
                }
                Text(t("当前连接 \(rows.count)", "\(rows.count) active")).fontWeight(.semibold)
                counters(up: rows.reduce(0) { $0 + $1.upload }, down: rows.reduce(0) { $0 + $1.download })
                Spacer()
                closeButton(rows)
            }.lineLimit(1)
            if rows.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "network").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text(!model.running ? t("启动内核后可查看连接", "Start the core to inspect connections") :
                         (model.connections.isEmpty ? t("当前没有连接", "No active connections") :
                                                    t("没有匹配的连接", "No matching connections")))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if byApp {
                            ForEach(ProxyTraffic.apps(rows)) { item in
                                HStack(spacing: 12) {
                                    Button {
                                        app = item.id
                                        byApp = false
                                    } label: {
                                        HStack {
                                            Image(systemName: "app").foregroundStyle(.blue)
                                            Text(appTitle(item.id)).fontWeight(.medium).lineLimit(1)
                                            Text("\(item.connections.count)").font(.caption).foregroundStyle(.secondary)
                                            Spacer()
                                            counters(up: item.upload, down: item.download)
                                            Image(systemName: "chevron.right").font(.caption)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(t("查看此应用的连接", "Filter to this app"))
                                    closeButton(item.connections)
                                }.padding(12)
                                Divider()
                            }
                        } else {
                            ForEach(rows) { row in
                                connection(row)
                                Divider()
                            }
                        }
                    }
                }
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.09)))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Text(t("统计仅包含当前连接。点开连接可查看进程路径、代理链和命中规则。",
                   "Totals cover live connections. Expand a row to inspect its process, route and rule."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert(item: $batch) { batch in
            let count = batch.identifiers.count
            return Alert(title: Text(t("断开这 \(count) 条连接？", "Close these \(count) connections?")),
                         message: Text(t("可能中断正在进行的请求。新连接不受影响。",
                                         "This may interrupt requests. New connections will stay open.")),
                         primaryButton: .destructive(Text(t("断开", "Disconnect"))) {
                guard batch.api === model.api else { return }
                let ids = model.connections.map(\.id).filter(batch.identifiers.contains)
                model.run { try await batch.api.closeConnections(ids: ids) }
            }, secondaryButton: .cancel(Text(t("取消", "Cancel"))))
        }
    }

    private func closeButton(_ rows: [ProxyConnection]) -> some View {
        Button {
            guard let api = model.api else { return }
            batch = Batch(api: api, identifiers: Set(rows.map(\.id)))
        } label: { Text(t("断开 \(rows.count) 条", "Close \(rows.count)")) }
        .controlSize(.small).disabled(model.busy || rows.isEmpty || !model.running)
    }

    private func counters(up: Int64, down: Int64) -> some View {
        HStack(spacing: 10) {
            Label(bytes(up), systemImage: "arrow.up").foregroundStyle(.secondary)
            Label(bytes(down), systemImage: "arrow.down").foregroundStyle(.blue)
        }.font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
    }

    @ViewBuilder
    private func connection(_ row: ProxyConnection) -> some View {
        let open = selectedID == row.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { selectedID = open ? nil : row.id } label: {
                    HStack(spacing: 10) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption).foregroundStyle(.secondary).frame(width: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Text(verbatim: row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        counters(up: row.upload, down: row.download)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { model.disconnect(row.id) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).disabled(model.busy).help(t("断开连接", "Close connection"))
            }
            if open {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    field(t("应用", "Process"), appTitle(row.app))
                    field(t("路径", "Path"), row.processPath)
                    field(t("目标", "Host"), row.host)
                    field(t("目标 IP", "Destination IP"), endpoint(row.destinationIP, row.destinationPort))
                    field(t("来源", "Source"), endpoint(row.sourceIP, row.sourcePort))
                    field(t("入站", "Inbound"), row.inbound)
                    field(t("代理链", "Route"), row.route)
                    field(t("规则", "Rule"), [row.rule, row.rulePayload].filter { !$0.isEmpty }.joined(separator: " · "))
                    if let start = row.start {
                        field(t("开始时间", "Started"), start.formatted(date: .numeric, time: .standard))
                    }
                }.font(.callout).textSelection(.enabled).padding(.leading, 20)
            }
        }.padding(12)
    }

    private func endpoint(_ ip: String, _ port: String) -> String {
        guard !ip.isEmpty, !port.isEmpty else { return ip }
        return ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }

    @ViewBuilder
    private func field(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
