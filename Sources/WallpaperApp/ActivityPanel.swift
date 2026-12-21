import SwiftUI

func monitorBytes(_ value: Double) -> String {
    let units = ["B","KB","MB","GB","TB"]
    var n = value, i = 0
    while n >= 1024 && i < units.count - 1 { n /= 1024; i += 1 }
    return String(format: n >= 100 || i == 0 ? "%.0f " : "%.1f ", n) + units[i]
}

extension MonitorTile {
    var tab: ActivityTab {
        switch self {
        case .cpu, .memory: return .apps
        case .disk: return .disk
        case .agents: return .development
        case .network: return .ports
        case .fans: return .overview
        default: return .hardware
        }
    }
    var tint: Color {
        switch self {
        case .cpu, .bluetooth: return .blue
        case .memory, .battery: return .teal
        case .gpu, .agents: return .purple
        case .fans, .disk: return .orange
        case .awake, .network: return .indigo
        }
    }
    func value(_ s: ActivitySample, _ en: Bool) -> (String,String,Double?) {
        let h = s.hardware
        func pct(_ x: Double?) -> String { x.map { String(format: "%.0f%%", $0 * 100) } ?? "—" }
        switch self {
        case .cpu: return (pct(s.cpu),h.load.map { String(format: en ? "Load %.1f" : "负载 %.1f",$0) } ?? "",s.cpu)
        case .memory:
            return (s.memory.map { monitorBytes($0 * Double(ProcessInfo.processInfo.physicalMemory)) } ?? "—",pct(s.memory),s.memory)
        case .gpu: return (pct(h.gpu),"",h.gpu)
        case .network: return (s.down.map { "↓ " + monitorBytes($0)+"/s" } ?? "—",s.up.map { "↑ " + monitorBytes($0)+"/s" } ?? "—",s.down)
        case .disk:
            guard let free = s.free, let total = s.capacity, total > 0 else { return ("—","",nil) }
            let used = 1 - Double(free)/Double(total)
            return (monitorBytes(Double(free)), (en ? "Free · " : "可用 · ") + pct(used) + (en ? " used" : " 已用"),used)
        case .battery:
            guard let battery = h.battery else { return ("—","",nil) }
            let state = battery.charging ? (en ? "Charging" : "充电中") : battery.plugged ? (en ? "Plugged in" : "已接电源") : (en ? "On battery" : "电池供电")
            return ("\(battery.percent)%",state,Double(battery.percent)/100)
        case .fans:
            return (s.thermal.temperature.map { String(format:"%.1f °C",$0) } ?? "—",s.thermal.rpm.map(String.init).joined(separator:" / ")+" RPM",s.thermal.temperature.map { $0/100 })
        case .bluetooth:
            guard let device = h.devices.min(by: { $0.value < $1.value }) else { return ("—",en ? "No battery data" : "暂无电量数据",nil) }
            return ("\(device.value)%",device.key,Double(device.value)/100)
        case .agents:
            let agents = s.tasks.filter(\.agent)
            return (String(agents.count)+(en ? " processes" : " 个进程"),monitorBytes(agents.reduce(0.0) { $0 + Double($1.memory) }),nil)
        case .awake:
            return (String(h.awake.count)+(en ? " processes" : " 个进程"),h.awake.max { $0.value < $1.value }?.key ?? "—",nil)
        }
    }
    func menuRows(_ s: ActivitySample, en: Bool) -> (String, String) {
        let val = value(s,en)
        switch self {
        case .memory: return ("RAM", val.1)
        case .network: return (val.0.replacingOccurrences(of:" ",with:""), val.1.replacingOccurrences(of:" ",with:""))
        case .fans: return (val.0, s.thermal.rpm.first.map { "\($0) RPM" } ?? "—")
        case .agents: return ("AI", String(s.tasks.filter(\.agent).count))
        case .awake: return ("☾", String(s.hardware.awake.count))
        case .bluetooth: return ("BT", val.0)
        default: return (title(en), val.0)
        }
    }

    func compact(_ s: ActivitySample, en: Bool) -> String {
        let (top, bottom) = menuRows(s, en: en)
        switch self {
        case .network: return top + bottom
        case .fans: return bottom == "—" ? top : top + " · " + bottom
        default: return top + " " + bottom
        }
    }
}

struct MonitorQuickPanel: View {
    @ObservedObject var model: ActivityModel
    let english: Bool
    private var s: ActivitySample { model.latest }
    private func t(_ zh:String,_ en:String) -> String { english ? en : zh }

    private func tile(_ key: MonitorTile) -> some View {
        let val = key.value(s,english)
        return Button { model.navigate(key) } label: {
            VStack(alignment:.leading,spacing:5) {
                Label(key.title(english),systemImage:key.symbol).foregroundColor(key.tint).font(.headline)
                HStack(alignment:.firstTextBaseline) {
                    Text(val.0).font(.system(size:19,weight:.semibold,design:.rounded))
                    Spacer(minLength:2)
                    Text(val.1).font(.caption).foregroundColor(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.72)
                if [.cpu,.memory,.gpu,.network,.fans].contains(key) {
                    let series = model.history.compactMap { key.value($0,english).2 }
                    Canvas { ctx,size in
                        let peak = key == .network ? max(1,series.max() ?? 1) : 1
                        var line = Path()
                        for (i,v) in series.enumerated() {
                            let point = CGPoint(x: size.width * Double(i)/Double(max(1,series.count-1)),y: 1 + (size.height-2)*(1-min(v/peak,1)))
                            if i == 0 { line.move(to:point) } else { line.addLine(to:point) }
                        }
                        ctx.stroke(line,with:.color(key.tint),lineWidth:1.6)
                    }.frame(height:16)
                } else if let value = val.2 {
                    GeometryReader { geo in
                        Capsule().fill(key.tint.opacity(0.16)).overlay(alignment:.leading) {
                            Capsule().fill(key.tint).frame(width:geo.size.width * min(1,max(0,value)))
                        }.frame(height:5).frame(height:16)
                    }.frame(height:16)
                } else { Spacer(minLength:0) }
            }.padding(10).frame(maxWidth:.infinity, minHeight:86,maxHeight:86,alignment:.topLeading)
                .background(key.tint.opacity(0.09),in:RoundedRectangle(cornerRadius:11))
        }.buttonStyle(.plain).help(key.title(english) + " · " + val.0 + " " + val.1)
    }

    var body: some View {
        VStack(spacing:10) {
            HStack {
                Label(t("系统监控","System Monitor"),systemImage:"waveform.path.ecg").font(.headline)
                Spacer()
                Text(t("已运行 ","Up ") + "\(s.hardware.uptime/3600)h \(s.hardware.uptime%3600/60)m").foregroundColor(.secondary)
                Button(action:model.settings) { Image(systemName:"gearshape").frame(width:24,height:24) }
                    .buttonStyle(.plain).help(t("监控设置","Monitor settings")).accessibilityLabel(t("监控设置","Monitor settings"))
            }
            WatchStatusButton(store: model.watch, en: english) {
                model.reviewMode = .tasks
                model.openTab(.review)
            }
            if let first = model.findings.first {
                Button { model.openTab(.overview) } label: {
                    HStack {
                        Label(first.rule.title(english) + " · " + first.detail,systemImage:"exclamationmark.triangle.fill").lineLimit(1)
                        Spacer()
                        Image(systemName:"chevron.right")
                    }.padding(9).foregroundColor(.orange).background(.orange.opacity(0.1),in:RoundedRectangle(cornerRadius:8))
                }.buttonStyle(.plain)
            }
            ScrollView {
                LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:8) {
                    ForEach(model.preferences.tiles.filter { !model.preferences.hidden.contains($0) }) { tile($0) }
                }
                VStack(spacing:8) {
                    HStack { Text(t("当前 CPU 占用","Top CPU")).font(.headline); Spacer() }
                    ForEach(s.groups.sorted { $0.cpu > $1.cpu }.prefix(3)) { group in
                        Button { model.openApp(group.name) } label: {
                            HStack {
                                Image(nsImage:NSWorkspace.shared.icon(forFile:group.id)).resizable().frame(width:18,height:18)
                                Text(group.name).lineLimit(1)
                                Spacer()
                                Text(monitorBytes(Double(group.memory))).foregroundColor(.secondary)
                                Text(String(format:"%.1f%%",group.cpu)).frame(width:72,alignment:.trailing)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(10)
            }
            Divider()
            Button { model.openTab(.overview) } label: {
                HStack {
                    Label(t("打开详细监控","Open details"),systemImage:"macwindow")
                    Spacer()
                    Text(model.shortcut() ?? "").foregroundColor(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(14).frame(width:448).monospacedDigit().background(Color(nsColor:.windowBackgroundColor))
    }
}

struct MonitorSettings: View {
    @ObservedObject var model: ActivityModel
    let english: Bool
    @Environment(\.dismiss) private var dismiss
    private var section: Int { model.settingsPage }
    private func t(_ zh:String,_ en:String) -> String { english ? en : zh }
    private var prefs: MonitorPreferences { model.preferences }

    private func enabled<T: Hashable>(_ key:T,_ path:WritableKeyPath<MonitorPreferences,Set<T>>) -> Binding<Bool> {
        Binding(get:{ !prefs[keyPath:path].contains(key) },set:{ on in
            if on { model.preferences[keyPath:path].remove(key) }
            else { model.preferences[keyPath:path].insert(key) }
        })
    }

    @ViewBuilder private var preview: some View {
        let sample = model.latest
        let values = prefs.bar.map { $0.compact(sample, en: english) }
        HStack {
            Text(t("实时预览", "Live preview")).foregroundStyle(.secondary)
            Spacer()
            if !prefs.showMenu {
                Text(t("入口已隐藏", "Hidden")).foregroundStyle(.secondary)
            } else if prefs.bar.isEmpty {
                Image(systemName: "waveform.path.ecg").accessibilityLabel(t("仅图标", "Icon only"))
            } else if prefs.twoLines {
                Image(nsImage: ToolIcon.readingsImage(prefs.bar.map { $0.menuRows(sample, en: english) }))
                    .renderingMode(.template).accessibilityLabel(values.joined(separator: " · "))
            } else {
                Text(values.joined(separator: "  ")).font(.system(size: 11, weight: .medium))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
        }.padding(.horizontal, 12).frame(height: 44)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }

    private func shiftButton(_ tile: MonitorTile, _ offset: Int) -> some View {
        let left = offset < 0
        let hint = (left ? t("左移", "Move left · ") : t("右移", "Move right · ")) + tile.title(english)
        return Button {
            model.preferences.shiftMenuTile(tile, by: offset)
        } label: {
            Image(systemName: left ? "chevron.left" : "chevron.right").frame(width: 22, height: 24).contentShape(Rectangle())
        }.buttonStyle(.borderless).disabled(tile == (left ? prefs.bar.first : prefs.bar.last))
            .accessibilityLabel(hint).help(hint)
    }

    private var menuLayout: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle(t("显示菜单栏监控入口", "Show menu bar monitor"), isOn: $model.preferences.showMenu)
                Spacer()
                Picker(t("排列", "Layout"), selection: $model.preferences.twoLines) {
                    Text(t("双行", "Two lines")).tag(true)
                    Text(t("单行", "One line")).tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 156)
            }
            preview
            HStack {
                Text(t("显示指标", "Metrics")).font(.headline)
                Text("\(prefs.bar.count) / \(MonitorPreferences.menuLimit)").foregroundStyle(.secondary)
                Spacer()
                Button(t("仅图标", "Icon only")) { model.preferences.bar = [] }.disabled(prefs.bar.isEmpty)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                ForEach(MonitorTile.allCases) { tile in
                    let selected = prefs.bar.contains(tile)
                    Toggle(isOn: Binding(get: { prefs.bar.contains(tile) }, set: { model.preferences.setMenuTile(tile, visible: $0) })) {
                        Label(tile.title(english), systemImage: tile.symbol)
                    }.disabled(!selected && prefs.bar.count >= MonitorPreferences.menuLimit)
                }
            }
            Text(prefs.bar.count >= MonitorPreferences.menuLimit
                 ? t("已选满 3 项。取消一项后可更换。", "All 3 slots are full. Deselect one to replace it.")
                 : t("最多选择 3 项，全部取消时只显示图标。", "Pick up to 3 metrics. Clear all to show only the icon."))
                .font(.callout).foregroundStyle(.secondary)
            if prefs.bar.count > 1 {
                Divider()
                Text(t("显示顺序", "Display order")).font(.headline)
                HStack {
                    ForEach(prefs.bar) { tile in
                        HStack(spacing: 0) {
                            shiftButton(tile, -1)
                            Text(tile.title(english)).lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
                            shiftButton(tile, 1)
                        }.padding(3).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            Spacer(minLength: 0)
            Button(t("恢复菜单栏默认设置", "Reset menu bar")) {
                var next = prefs
                let defaults = MonitorPreferences()
                next.bar = defaults.bar
                next.twoLines = defaults.twoLines
                next.showMenu = defaults.showMenu
                model.preferences = next
            }
        }
    }

    private var cards: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(t("拖动调整快捷面板的卡片顺序。","Drag to reorder cards in the quick panel.")).foregroundStyle(.secondary)
            List {
                ForEach(prefs.tiles) { tile in
                    HStack {
                        Image(systemName:"line.3.horizontal").foregroundColor(.secondary)
                        Label(tile.title(english),systemImage:tile.symbol)
                        Spacer()
                        Toggle(t("卡片","Card"),isOn:enabled(tile,\.hidden))
                    }.frame(height:26)
                }.onMove { offsets,index in model.preferences.tiles.move(fromOffsets: offsets,toOffset:index) }
            }.listStyle(.inset)
            Button(t("恢复默认卡片","Reset cards")) {
                model.preferences.tiles = MonitorTile.allCases
                model.preferences.hidden = []
            }
        }
    }

    private var rules: some View {
        VStack(alignment:.leading,spacing:7) {
            Toggle(t("显示短暂提醒横幅（同类每小时最多一次）","Show brief banners (once per category per hour)"),isOn:$model.preferences.banners)
            HStack {
                Text(t("免打扰","Mute banners"))
                ForEach([1,4,8],id:\.self) { hour in
                    Button("\(hour) h") { model.preferences.mutedUntil = Date().addingTimeInterval(Double(hour)*3600) }
                }
                if prefs.mutedUntil > Date() {
                    Button(t("取消至 ","Unmute · ") + prefs.mutedUntil.formatted(date:.omitted,time:.shortened)) { model.preferences.mutedUntil = .distantPast }
                }
            }
            Divider()
            ForEach(MonitorRule.allCases) { rule in
                HStack {
                    Toggle(rule.title(english),isOn:enabled(rule,\.disabled))
                    Spacer()
                    Stepper(rule.threshold(prefs.limit(rule),english),value:Binding(get:{ prefs.limit(rule) },set:{model.preferences.thresholds[rule] = $0}),in:rule.range,step:rule.step)
                }.frame(height:25)
            }
            Text(t("提醒只提供线索。开发服务持续低 CPU 并监听端口时提示，可能仍有客户端连接。","Idle checks use low CPU and listening ports. Clients may still be connected.")).foregroundColor(.secondary).font(.caption)
            Button(t("恢复默认阈值","Reset thresholds")) { model.preferences.thresholds = [:] }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(t("监控设置","Monitor settings")).font(.title2.bold())
                Spacer()
                Button(t("完成","Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Picker("",selection:$model.settingsPage) {
                Text(t("菜单栏","Menu bar")).tag(0)
                Text(t("快捷卡片","Cards")).tag(3)
                Text(t("诊断与提醒","Alerts")).tag(1)
                Text(t("数据与隐私","Privacy")).tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            if section == 0 { menuLayout }
            if section == 3 { cards }
            if section == 1 { rules }
            if section == 2 {
                Toggle(t("读取本机 Codex 活动、交接与用量","Read local Codex activity, handoff and usage"),isOn:$model.preferences.codex)
                Text(t("仅在 AI 页面读取近期日志片段，解析会话、项目目录、用量、工具结果与重试。仅在内存中匹配，不上传或保存对话。额度以最近一次有效记录为准。","The AI tab reads recent local log slices for turns, folders, usage, tool results and retries. In-memory matching only. No chats saved or uploaded. Limits reflect the latest available record."))
                Divider()
                Text(t("历史记录可在「趋势」页关闭并清空。保存 24 小时应用摘要和最多 30 天匿名整机小时数据。启用菜单栏数值或提醒横幅会在关窗后继续采样。","Turn off and clear history in Trends. App summaries last 24h, system-only hourly totals up to 30 days. Menu metrics and banners require background sampling."))
            }
            Spacer(minLength:0)
        }.padding(20).frame(width:510,height:540).background(Color(nsColor:.windowBackgroundColor))
    }
}
