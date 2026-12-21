import SwiftUI
import Charts

@MainActor struct ProxyOverview: View {
    @ObservedObject var model: ProxyModel
    @State private var period = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { bounds in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    state
                    graph(compact: bounds.size.height < 535)
                    HStack(alignment: .top, spacing: 14) {
                        shortcut(page: .nodes, title: proxyText("当前节点", "Selected node"),
                                 value: model.effectiveNode ?? "—", detail: nodeDetail)
                        shortcut(page: .profiles, title: proxyText("当前配置", "Active profile"),
                                 value: model.library.current?.name ?? proxyText("添加订阅", "Add subscription"), detail: subscriptionDetail)
                    }
                    if model.system && !model.systemActive {
                        Button(proxyText("释放方寸之前的系统代理设置", "Release the previous system proxy")) { model.systemProxy(false) }
                            .disabled(model.busy)
                    }
                }.padding(1)
            }
        }
    }

    private var nodeDetail: String {
        guard let name = model.effectiveNode else { return proxyText("启动后选择代理组", "Start the core to choose a group") }
        let delay = model.delays[name].map { $0 > 0 ? "\($0) ms" : proxyText("不可用", "Unavailable") } ?? proxyText("尚未测速", "Not tested")
        return model.library.mode == "direct" ? proxyText("直连模式", "Direct mode") : [model.group?.name, delay].compactMap { $0 }.joined(separator: "  ·  ")
    }

    private var subscriptionDetail: String {
        guard let entry = model.library.current else { return proxyText("支持 HTTP、HTTPS 或本地配置", "HTTP, HTTPS or local YAML") }
        var lines: [String] = []
        if let left = entry.quota?.remaining {
            lines.append(proxyText("剩余 ", "Left ") + ProxyUsage.format(Double(left)))
        } else if let count = entry.nodeCount {
            lines.append("\(count)" + proxyText(" 个节点", " nodes"))
        }
        if let expire = entry.quota?.expire {
            lines.append(expire.formatted(date: .numeric, time: .omitted) + proxyText(" 到期", " expiry"))
        } else if entry.address != nil {
            lines.append(proxyText("更新于 ", "Updated ") + entry.updated.formatted(date: .numeric, time: .omitted))
        } else { lines.append(proxyText("本地配置", "Local")) }
        return lines.joined(separator: "  ·  ")
    }

    private func shortcut(page: ProxyPage, title: String, value: String, detail: String) -> some View {
        Button { model.page = page.rawValue } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label(title, systemImage: page.icon).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                Text(value).font(.system(size: 17, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(value)
                Text(detail).foregroundStyle(.secondary).font(.callout).lineLimit(1).help(detail)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(17).modifier(ProxySurface())
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var statusText: String {
        if model.stale { return proxyText("暂时无法连接内核", "Core unavailable") }
        if model.system && !model.systemActive { return proxyText("系统代理已被更改", "System proxy changed") }
        if model.tun.enabled && model.systemActive { return proxyText("系统代理与 TUN 已开启", "System proxy and TUN active") }
        if model.tun.enabled { return proxyText("虚拟网卡已开启", "TUN active") }
        if model.systemActive { return proxyText("系统代理已接管", "System proxy active") }
        if model.anotherProxy { return proxyText("正在使用其他系统代理", "Another system proxy is active") }
        return model.running ? proxyText("仅本地代理", "Local proxy only") : proxyText("代理已停止", "Proxy stopped")
    }

    private var state: some View {
        let active = (model.systemActive || model.tun.enabled) && !model.stale
        let color: Color = active ? .green : (model.system || model.anotherProxy || model.stale) ? .orange : .accentColor
        return HStack(spacing: 13) {
            Image(systemName: active ? "checkmark.shield.fill" : "network")
                .font(.system(size: 25, weight: .medium)).foregroundStyle(color)
                .frame(width: 46, height: 46).background(color.opacity(0.12), in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(statusText).font(.system(size: 16, weight: .semibold))
                if model.running {
                    HStack(spacing: 6) {
                        Text(verbatim: "HTTP / SOCKS5   127.0.0.1:\(model.port)").font(.system(size: 12, design: .monospaced))
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("127.0.0.1:\(model.port)", forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.plain).help(proxyText("复制代理地址", "Copy proxy address"))
                            .accessibilityLabel(proxyText("复制代理地址", "Copy proxy address"))
                    }.foregroundStyle(.secondary)
                } else {
                    Text(proxyText("启动内核后可选择接管方式", "Start the core to choose a routing mode")).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.running {
                Button { model.connectionQuery = ""; model.page = 3 } label: {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("\(model.connections.count)").font(.system(size: 20, weight: .medium, design: .rounded)).monospacedDigit()
                        Text(proxyText("活跃连接", "Active connections")).font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Divider().frame(height: 30).padding(.horizontal, 6)
            }
            Button(proxyText("网络诊断", "Diagnostics")) { model.page = 7 }
        }.padding(16).modifier(ProxySurface())
    }

    private func metric(_ title: String, _ value: String, _ subtitle: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 14, weight: .bold)).foregroundStyle(color)
                .frame(width: 30, height: 30).background(color.opacity(0.12), in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.secondary).font(.callout)
                Text(value).font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }
            Spacer(minLength: 0)
        }
    }

    private func graph(compact: Bool) -> some View {
        let history = period == 0 ? [] : model.usage.days(period == 1 ? 7 : 30)
        let live = period == 0
        let down = history.reduce(0.0) { $0 + Double($1.down) }
        let up = history.reduce(0.0) { $0 + Double($1.up) }
        let session = proxyText("本次 ", "Session ")
        return VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(proxyText("流量趋势", "Traffic")).font(.headline)
                Spacer()
                Picker(proxyText("统计范围", "Period"), selection: $period) {
                    Text(proxyText("实时", "Live")).tag(0)
                    Text(proxyText("7 天", "7 days")).tag(1)
                    Text(proxyText("30 天", "30 days")).tag(2)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 204)
            }
            HStack {
                metric(proxyText("下载", "Download"), live ? model.rates.down : ProxyUsage.format(down),
                       live ? session + ProxyUsage.format(Double(model.usage.sessionDown)) : "", "arrow.down", .blue)
                metric(proxyText("上传", "Upload"), live ? model.rates.up : ProxyUsage.format(up),
                       live ? session + ProxyUsage.format(Double(model.usage.sessionUp)) : "", "arrow.up", .teal)
            }
            Group {
                if live {
                    ProxySparkline(samples: model.usage.recent, large: true)
                        .overlay {
                            if !model.running || model.usage.recent.count < 2 || model.stale {
                                Text(model.stale ? proxyText("数据已暂停", "Updates paused") : model.running ?
                                     proxyText("等待流量采样…", "Waiting for samples…") : proxyText("内核未运行", "Core stopped"))
                                    .foregroundStyle(.secondary).padding(8).background(.regularMaterial, in: Capsule())
                            }
                        }
                } else {
                    Chart(history) { item in
                        BarMark(x: .value("Date", item.id, unit: .day), y: .value(proxyText("下载", "Down"), Double(item.down)))
                            .foregroundStyle(Color.blue)
                        BarMark(x: .value("Date", item.id, unit: .day), y: .value(proxyText("上传", "Up"), Double(item.up)))
                            .foregroundStyle(Color.teal)
                    }
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { mark in
                            AxisGridLine()
                            AxisValueLabel { if let amount = mark.as(Double.self) { Text(ProxyUsage.format(amount)) } }
                        }
                    }.overlay {
                        if down + up == 0 { Text(proxyText("此期间没有记录", "No recorded traffic")).foregroundStyle(.secondary) }
                    }
                }
            }.frame(height: compact ? 94 : 155)
                .transaction { if reduceMotion { $0.animation = nil } }
        }.padding(18).modifier(ProxySurface())
    }
}

struct ProxySparkline: View {
    let samples: [ProxyUsage.Sample]
    var large = false

    var body: some View {
        let ceiling = max(1000, samples.map { max($0.up, $0.down) }.max() ?? 0) * 1.1
        let end = samples.last?.date ?? Date()
        VStack(spacing: 5) {
            Canvas { context, size in
                let width = size.width, height = size.height
                for index in 0...4 {
                    let y = height * CGFloat(index) / 4
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: width, y: y))
                    context.stroke(line, with: .color(.secondary.opacity(0.17)), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                }
                guard samples.count > 1 else { return }
                for isUp in [false, true] {
                    let color: Color = isUp ? .teal : .blue
                    var path = Path()
                    var first: CGFloat = 0
                    for (index, sample) in samples.enumerated() {
                        let x = max(0, width * (1 - end.timeIntervalSince(sample.date) / 60))
                        let y = height - max(1, height * (isUp ? sample.up : sample.down) / ceiling)
                        let point = CGPoint(x: x, y: y)
                        if index == 0 { first = x; path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: isUp ? [5, 2] : []))
                    path.addLine(to: CGPoint(x: width, y: height))
                    path.addLine(to: CGPoint(x: first, y: height))
                    path.closeSubpath()
                    context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.24), color.opacity(0.025)]),
                                                             startPoint: .zero, endPoint: CGPoint(x: 0, y: height)))
                }
            }
            if large {
                HStack {
                    Text("−60 s")
                    Spacer()
                    Text(proxyText("峰值 ", "Peak ") + ProxyUsage.format(ceiling / 1.1, speed: true))
                        .opacity(ceiling > 1100 ? 1 : 0)
                    Spacer()
                    Text(proxyText("现在", "Now"))
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(proxyText("过去一分钟上下行流量", "Upload and download over the last minute"))
    }
}
