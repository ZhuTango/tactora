import SwiftUI

enum ActivityTab: Int, CaseIterable {
    case overview, apps, disk, development, ports, hardware, history, review
    func title(_ english: Bool) -> String {
        let labels = english ? ["Overview", "Apps", "Disk", "AI", "Network", "Devices", "Trends", "Review"] :
            ["总览", "应用", "磁盘", "AI 与项目", "网络", "设备", "趋势", "分析"]
        return labels[rawValue]
    }
}

@MainActor final class ActivityWindow: NSObject, NSWindowDelegate, NSPopoverDelegate {
    private var window: NSWindow?
    private var task: Task<Void, Never>?
    private let sampler = ActivitySampler()
    private let archive = ActivityArchive()
    private let model = ActivityModel()
    var fanReading: () -> ActivityThermals? = { nil }
    var showFans: () -> Void = {}
    var showAwake: () -> Void = {}
    var showProxy: () -> Void = {}
    var showProxyTraffic: (String) -> Void = { _ in }

    let statusButton = StatusSegment()
    private let popover = NSPopover()
    private var banner: NSPanel?
    private var bannerTask: Task<Void,Never>?
    private var evaluator = MonitorEvaluator()
    private var lastProjectScan = Date.distantPast

    func configurePanel(shortcut: @escaping () -> String?) {
        model.shortcut = shortcut
        model.watch.showPort = { [weak self] in self?.findPort($0) }
        model.watch.onChange = { [weak self] in self?.updateStatus() }
        model.openTab = { [weak self] tab in self?.open(tab) }
        model.navigate = { [weak self] tile in
            guard let self else { return }
            self.model.requestedSort = tile == .cpu ? 1 : 0
            self.model.networkMode = 0
            self.open(tile.tab)
        }
        model.openApp = { [weak self] name in self?.open(.apps, query:name) }
        model.settings = { [weak self] in
            self?.model.settingsPage = 0
            self?.open(.overview)
            self?.model.showSettings = true
        }
        model.preferenceChange = { [weak self] old in
            guard let self else { return }
            self.updateStatus()
            if !self.model.preferences.banners || self.model.preferences.mutedUntil > Date() { self.banner?.orderOut(nil) }
            let prefs = self.model.preferences
            if old.bar != prefs.bar || old.banners != prefs.banners || old.showMenu != prefs.showMenu || old.codex != prefs.codex {
                self.restart()
            }
        }
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        updateStatus()
    }

    private func open(_ tab: ActivityTab, query: String = "") {
        popover.performClose(nil)
        model.query = query
        model.tab = tab
        present()
    }

    func showReview(_ mode: ReviewMode) {
        if mode == .incident, model.recording { model.review.mark(Date()) }
        model.reviewMode = mode
        open(.review)
    }

    func showProjects(_ page: Int) {
        model.projectPage = page
        open(.development)
    }

    func findPort(_ port: Int) {
        model.networkMode = 1
        open(.ports, query: ":" + String(port))
    }

    func stopWatching() { model.watch.stopAll() }
    func releaseTaskAssertions() {
        for item in model.watch.active where item.awakeUntil != nil { model.watch.setAwake(item.id, enabled: false) }
    }

    private func updateStatus() {
        let prefs = model.preferences
        let button = statusButton
        guard prefs.showMenu else {
            popover.performClose(nil)
            button.segmentWidth = 0
            return
        }
        button.click = { [weak self] in self?.handleStatusClick() }
        let en = AppLanguage.english
        let values = prefs.bar.map { $0.compact(model.latest,en:en) }
        let title = en ? "System Monitor" : "系统监控"
        let label = ([title] + values).joined(separator:" · ")
        let hint = en ? "Click for overview · Right-click for quick panel" : "点击打开总览 · 右键打开快捷面板"
        button.toolTip = prefs.bar.contains(.cpu) ? label + "\n" + hint : label
        if model.watch.activeCount > 0 { button.toolTip += "\n" + model.watch.statusText }
        if values.isEmpty {
            button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription:title)
            button.segmentWidth = 28
        } else if prefs.twoLines {
            let image = ToolIcon.readingsImage(prefs.bar.map { $0.menuRows(model.latest, en: en) })
            button.image = image
            button.segmentWidth = image.size.width + 8
        } else {
            button.image = nil
            button.attributedTitle = NSAttributedString(string: values.joined(separator: "  "), attributes: [
                .foregroundColor: NSColor.black, .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            ])
            button.segmentWidth = prefs.bar == [.cpu] ? 66 : ceil(button.attributedTitle.size().width) + 12
        }
    }

    @objc private func handleStatusClick() {
        let event = NSApp.currentEvent
        if model.preferences.bar.contains(.cpu), event?.type != .rightMouseUp,
           event?.modifierFlags.contains(.control) != true {
            open(.overview)
        } else {
            togglePanel()
        }
    }

    func closeQuickPanel() { popover.performClose(nil) }

    private func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = statusButton.host else { return }
        let count = model.preferences.tiles.filter { !model.preferences.hidden.contains($0) }.count
        let maxHeight = (button.window?.screen?.visibleFrame.height ?? 760) - 50
        let height = min(maxHeight, Double(268 + 94 * ((count+1)/2)))
        let view = MonitorQuickPanel(model:model,english:AppLanguage.english).frame(width:448,height:height)
        popover.contentViewController = NSHostingController(rootView:view)
        popover.contentSize = NSSize(width:448,height:height)
        popover.show(relativeTo:statusButton.frame,of:button,preferredEdge:.minY)
        restart()
    }

    func popoverWillShow(_ notification: Notification) {
        statusButton.expanded = true
    }

    func popoverDidClose(_ notification: Notification) {
        statusButton.expanded = false
        popover.contentViewController = nil
        restart()
    }

    private func showBanner(_ issue: MonitorFinding) {
        bannerTask?.cancel()
        banner?.orderOut(nil)
        guard let frame = NSScreen.main?.visibleFrame else { return }
        let panel = NSPanel(contentRect:NSRect(x:frame.maxX-382,y:frame.maxY-84,width:366,height:68),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: Button { [weak self] in
            self?.banner?.orderOut(nil)
            self?.model.settingsPage = 0
            self?.open(.overview)
        } label: {
            VStack(alignment:.leading,spacing:4) {
                Label(issue.rule.title(AppLanguage.english),systemImage:"exclamationmark.triangle").font(.headline)
                Text(issue.detail).lineLimit(1)
            }.padding(12).frame(width:366,height:68,alignment:.leading).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
        }.buttonStyle(.plain))
        panel.orderFrontRegardless()
        banner = panel
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for:.seconds(7))
            if !Task.isCancelled { self?.banner?.orderOut(nil) }
        }
    }

    func start() {
        model.recording = UserDefaults.standard.object(forKey: "activity.recording") as? Bool ?? true
        model.changeRecording = { [weak self] enabled in
            guard let self else { return }
            self.model.recording = enabled
            UserDefaults.standard.set(enabled, forKey: "activity.recording")
            self.restart(clear: !enabled)
        }
        model.showAwake = { [weak self] in self?.showAwake() }
        model.showFans = { [weak self] in self?.showFans() }
        model.showProxy = { [weak self] in self?.showProxy() }
        model.showProxyTraffic = { [weak self] name in self?.showProxyTraffic(name) }
        restart()
    }

    private func restart(clear: Bool = false) {
        task?.cancel()
        let quick = popover.isShown
        let visible = window != nil || quick
        let liveBar = model.preferences.showMenu && !model.preferences.bar.isEmpty
        let active = visible || liveBar || model.preferences.banners
        let recording = model.recording
        if clear { model.review = ActivityReview(); model.records = []; model.older = []; evaluator = MonitorEvaluator() }
        task = Task { [sampler, archive, model, fanReading] in
            if clear {
                let ok = await archive.clear()
                model.saveFailed = !ok
                await sampler.reset()
            }
            guard !Task.isCancelled else { return }
            guard active || recording else {
                await sampler.reset()
                return
            }
            while !Task.isCancelled {
                let now = Date()
                let inProjects = window != nil && model.tab == .development
                let portList = window != nil && model.tab == .ports && model.networkMode == 1
                let needsProjects = window != nil && model.tab == .review && model.reviewMode == .question
                let scan = quick || inProjects || portList || needsProjects || (liveBar && model.preferences.bar.contains(.agents))
                    || now.timeIntervalSince(lastProjectScan) >= 60
                if scan { lastProjectScan = now }
                let sample = await sampler.sample(includePorts: portList,
                    development:scan, fan:fanReading(), ai:model.preferences.codex && inProjects && model.projectPage != 2,
                    networkEnabled:recording || (visible && model.tab == .ports))
                guard !Task.isCancelled else { return }
                if recording {
                    let result = await archive.record(sample)
                    guard !Task.isCancelled else { return }
                    let previous = await archive.previousHours()
                    guard !Task.isCancelled else { return }
                    model.older = previous
                    model.records = result.0
                    model.saveFailed = result.1
                }
                model.receive(sample, now: now)
                model.findings = evaluator.evaluate(sample,records:model.records,prefs:model.preferences,now:now)
                updateStatus()
                if let finding = evaluator.nextBanner(model.findings,prefs:model.preferences,now:now) { showBanner(finding) }
                try? await Task.sleep(for: .seconds(visible || model.review.watching ? 2 : (liveBar ? 5 : 60)))
            }
        }
    }

    func present() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            panel.title = AppLanguage.english ? "System Monitor" : "系统监控"
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: ActivityDashboard(model: model, english: AppLanguage.english))
            panel.setContentSize(NSSize(width: 860, height: 620))
            panel.center()
            window = panel
            restart()
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        model.showSettings = false
        model.query = ""
        model.tab = .overview
        restart()
    }
}

@MainActor final class ActivityModel: ObservableObject {
    let watch = ActivityWatchStore()
    @Published var review = ActivityReview()
    @Published var reviewMode: ReviewMode = .incident
    @Published var projectPage = 0 { didSet { if projectPage == 2 { clearCodex() } } }
    @Published var query = ""
    @Published var requestedSort = 0
    @Published var networkMode = 0
    @Published var settingsPage = 0
    @Published var showSettings = false
    @Published var older = [ActivityRecord]()
    @Published var findings = [MonitorFinding]()
    @Published var preferences = MonitorPreferences.load() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(preferences),forKey:MonitorPreferences.key)
            if !preferences.codex { clearCodex() }
            preferenceChange(oldValue)
        }
    }
    var preferenceChange: (MonitorPreferences) -> Void = { _ in }
    var openTab: (ActivityTab) -> Void = { _ in }
    var navigate: (MonitorTile) -> Void = { _ in }
    var openApp: (String) -> Void = { _ in }
    var shortcut: () -> String? = { nil }
    var settings: () -> Void = {}
    private(set) var sampledAt: Date?
    @Published var history = [ActivitySample]()
    @Published var tab = ActivityTab.overview {
        didSet { if tab != .development { clearCodex() } }
    }
    private func clearCodex() {
        if let last = history.indices.last, !history[last].hardware.codex.isEmpty { history[last].hardware.codex = [] }
    }
    @Published var records = [ActivityRecord]()
    @Published var saveFailed = false
    @Published var recording = true
    var changeRecording: (Bool) -> Void = { _ in }
    var showFans: () -> Void = {}
    var showAwake: () -> Void = {}
    var showProxy: () -> Void = {}
    var showProxyTraffic: (String) -> Void = { _ in }
    var latest: ActivitySample { history.last ?? ActivitySample() }

    func openTraffic(for application: String) {
        let name = application.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { showProxy() }
        else { showProxyTraffic(name) }
    }

    func receive(_ input: ActivitySample, now: Date = Date()) {
        var sample = input
        if tab != .development || !preferences.codex || projectPage == 2 { sample.hardware.codex = [] }
        sampledAt = now
        if recording { review.receive(sample, now: now) }
        var next = history
        if !next.isEmpty {
            next[next.count - 1].groups = []
            next[next.count - 1].births = [:]
            next[next.count - 1].processNames = [:]
            next[next.count - 1].listenerApps = [:]
            next[next.count - 1].listenerDirectories = [:]
            next[next.count - 1].ports = nil
            next[next.count - 1].tasks = []
            next[next.count - 1].hardware.codex = []
            next[next.count - 1].hardware.flows = [:]
        }
        next.append(sample)
        history = Array(next.suffix(60))
    }
}

struct ActivityDashboard: View {
    @ObservedObject var model: ActivityModel
    let english: Bool
    private var query: String { get { model.query } nonmutating set { model.query = newValue } }
    private var sort: Int { get { model.requestedSort } nonmutating set { model.requestedSort = newValue } }
    private var current: ActivitySample { model.latest }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private func bytes(_ value: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var n = value, i = 0
        while n >= 1024 && i < units.count - 1 { n /= 1024; i += 1 }
        return String(format: n >= 100 || i == 0 ? "%.0f " : "%.1f ", n) + units[i]
    }
    private var pressure: String {
        switch current.pressure {
        case 1: return t("压力正常", "Normal pressure")
        case 2: return t("压力较高", "High pressure")
        case 4: return t("压力严重", "Critical pressure")
        default: return t("压力未知", "Unknown pressure")
        }
    }

    private func card(_ title: String, _ symbol: String, _ color: Color, _ value: String, _ caption: String,
                      _ series: [Double], fixed: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol).foregroundStyle(color).font(.headline)
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded))
            Text(caption).font(.caption).foregroundColor(.secondary)
            Canvas { context, size in
                let peak = fixed ? 1 : max(1, series.max() ?? 0)
                var line = Path()
                for (i, v) in series.enumerated() {
                    let point = CGPoint(x: size.width * Double(i) / Double(max(1, series.count - 1)),
                                        y: 2 + (size.height - 4) * (1 - v / peak))
                    if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                if series.count > 1 {
                    context.stroke(line, with: .color(color), lineWidth: 1.8)
                    line.addLine(to: CGPoint(x: size.width, y: size.height))
                    line.addLine(to: CGPoint(x: 0, y: size.height))
                    line.closeSubpath()
                    context.fill(line, with: .color(color.opacity(0.13)))
                }
            }.frame(height: 32)
        }.lineLimit(1).minimumScaleFactor(0.75).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
    }

    private var cards: some View {
        let h = model.history
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        return HStack(spacing: 12) {
            card("CPU", "cpu", .blue, current.cpu.map { String(format: "%.1f%%", $0 * 100) } ?? "—",
                 "\(ProcessInfo.processInfo.activeProcessorCount) " + t("核 · 整机占用", "cores · overall"), h.compactMap(\.cpu))
            card(t("内存", "Memory"), "memorychip", current.pressure > 1 ? .orange : .teal,
                 current.memory.map { bytes($0 * total) } ?? "—", pressure + " · " + bytes(total), h.compactMap(\.memory))
            card(t("网络", "Network"), "network", .indigo, current.down.map { "↓ " + bytes($0) + "/s" } ?? "—",
                 current.up.map { "↑ " + bytes($0) + "/s" } ?? "—", h.compactMap(\.down), fixed: false)
                .help(t("Wi-Fi 和以太网下载趋势", "Wi-Fi and Ethernet download trend"))
            card(t("可用空间", "Free space"), "internaldrive", .orange,
                 current.free.map { bytes(Double($0)) } ?? "—",
                 current.capacity.map { t("总计 ", "Total ") + bytes(Double($0)) } ?? "—",
                 h.compactMap { item in
                     guard let free = item.free, let capacity = item.capacity, capacity > 0 else { return nil }
                     return Double(free) / Double(capacity)
                 }).help(t("用户目录所在卷的直接可用空间，不含可清理缓存", "Free space on the home volume, excluding purgeable caches"))
        }
    }

    private func matches(_ value: String) -> Bool { query.isEmpty || value.localizedCaseInsensitiveContains(query) }
    private var groups: [ActivityGroup] {
        current.groups.filter { matches($0.name) || $0.pids.contains { matches(String($0)) } }.sorted {
            if sort == 1 && $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
            if sort == 2 && $0.io != $1.io { return $0.io > $1.io }
            return $0.memory == $1.memory ? $0.id < $1.id : $0.memory > $1.memory
        }
    }
    private func column(_ text: String, _ index: Int) -> some View {
        Button { sort = index } label: {
            Text(text + (sort == index ? " ↓" : "")).foregroundColor(sort == index ? .accentColor : .secondary)
        }.buttonStyle(.plain).frame(width: 112, alignment: .trailing)
    }
    @State private var target: ActivityQuitTarget?
    @State private var quitting: pid_t?
    @State private var quitStatus = ""

    @ViewBuilder private func action(_ targets: [ActivityQuitTarget]) -> some View {
        if let first = targets.first {
            if targets.contains(where: { $0.id == quitting }) {
                ProgressView().controlSize(.small)
            } else if targets.count == 1 {
                Button { target = first } label: {
                    QuitGlyph()
                }
                .buttonStyle(.plain)
                .help(t("强制退出 ", "Force quit ") + first.name + " · PID " + String(first.id))
                .accessibilityLabel(t("强制退出 ", "Force quit ") + first.name)
            } else {
                Menu {
                    ForEach(targets) { app in
                        Button("PID " + String(app.id)) { target = app }
                    }
                } label: { QuitGlyph() }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(t("选择要强制退出的实例", "Choose an instance to force quit"))
                .accessibilityLabel(t("选择要强制退出的实例 ", "Choose an instance to force quit ") + first.name)
            }
        }
    }

    private func confirmQuit(_ app: ActivityQuitTarget) {
        quitting = app.id
        quitStatus = ""
        Task { @MainActor in
            let message: String
            switch await app.forceQuit() {
            case .exited: message = t("已退出", "Quit")
            case .changed: message = t("应用已退出或重启，操作已取消", "App closed or restarted. Cancelled.")
            case .refused: message = t("系统拒绝了退出请求", "macOS refused the request.")
            case .pending: message = t("已发送请求，尚未确认退出", "Requested, awaiting exit.")
            }
            quitting = nil
            quitStatus = app.name + " · " + message
        }
    }

    private func watchButton(_ pids: [Int32], name: String) -> some View {
        let choices = pids.sorted().compactMap { pid in current.births[pid].map { (pid, $0) } }
        let title = t("跟踪进程", "Watch process")
        return Menu {
            if model.recording {
                Button(t("观察效果 · 60 秒", "Before & after · 60 s")) {
                    if !model.review.watching { model.review.observe(name, now: Date()) }
                    model.reviewMode = .change
                    model.tab = .review
                }.disabled(model.review.watching)
                Divider()
            }
            ForEach(choices, id: \.0) { pid, birth in
                let tool = current.processNames[pid] ?? name
                Button(title + " · " + tool + " · PID " + String(pid)) {
                    model.watch.start(pid: pid, name: tool == name ? name : name + " · " + tool, expectedStart: birth)
                    model.reviewMode = .tasks
                    model.tab = .review
                }
            }
        } label: { Image(systemName: "eye").font(.system(size: 15)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(title + t("或观察效果", " or compare")).accessibilityLabel(title + " " + name)
    }

    private var apps: some View {
        let rows = groups
        let targets = ActivityQuitTarget.targets(rows)
        return VStack(spacing: 0) {
            if !quitStatus.isEmpty {
                HStack {
                    Text(quitStatus).lineLimit(1)
                    Spacer()
                    Button { quitStatus = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }.padding(10).background(Color.accentColor.opacity(0.1))
            }
            HStack {
                Text(t("应用 / 进程", "App / Process"))
                Spacer()
                Text(t("进程数", "Processes"))
                column("CPU", 1)
                column(t("内存", "Memory"), 0)
                column(t("磁盘读写", "Disk I/O"), 2)
                Text(t("操作", "Action")).frame(width: 82)
            }.padding(10).padding(.trailing, NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
                .font(.callout).foregroundColor(.secondary)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if rows.isEmpty { empty }
                    ForEach(rows) { group in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: group.id)).resizable().frame(width: 21, height: 21)
                            Text(group.name).lineLimit(1)
                            Spacer()
                            Text(String(group.pids.count)).foregroundColor(.secondary)
                            Text(model.history.count < 2 ? "—" : String(format: "%.1f%%", group.cpu)).frame(width: 112, alignment: .trailing)
                            Text(bytes(Double(group.memory))).frame(width: 112, alignment: .trailing)
                            Text(model.history.count < 2 ? "—" : bytes(group.io) + "/s").frame(width: 112, alignment: .trailing)
                            watchButton(group.pids, name: group.name).frame(width: 26)
                            Color.clear.frame(width: 48, height: 44)
                                .overlay { action(targets[group.id] ?? []).disabled(quitting != nil) }
                        }.padding(.horizontal, 10).frame(height: 44).help(group.id + "\nPID " + group.pids.map(String.init).joined(separator: ", "))
                        Divider()
                    }
                }
            }
        }.alert(t("强制退出“", "Force quit “") + (target?.name ?? "") + t("”？", "”?"),
                isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { app in
            Button(t("取消", "Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(t("强制退出", "Force Quit"), role: .destructive) { confirmQuit(app) }
        } message: { app in
            Text(t("未保存的更改可能会丢失，正在执行的任务也会中断。", "Unsaved changes may be lost and running tasks interrupted.") + "\nPID " + String(app.id) + " · " + app.url.path)
        }
    }
    private var empty: some View {
        Text(model.history.isEmpty ? t("正在采样…", "Sampling…") : t("没有匹配项", "No matches")).foregroundColor(.secondary).padding()
    }
    private var ports: some View {
        let names = Dictionary(uniqueKeysWithValues: current.groups.flatMap { group in group.pids.map { ($0, group.name) } })
        let rows = (current.ports ?? []).filter { row in
            if query.hasPrefix(":"), let exact = Int(query.dropFirst()) { return row.port == exact }
            return matches(row.address) || matches(String(row.pid)) || matches(names[row.pid] ?? "")
        }
        return ScrollView {
            LazyVStack(spacing: 0) {
                if current.ports == nil {
                    Text(t("正在查询监听端口，若持续无结果请检查 lsof 权限", "Checking listeners. If unavailable, check lsof permissions.")).padding()
                } else if rows.isEmpty { empty }
                ForEach(rows, id: \.self) { row in
                    HStack {
                        Button("TCP " + String(row.port)) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(String(row.port), forType: .string)
                        }.buttonStyle(.link).frame(width: 86, alignment: .leading).help(t("复制端口","Copy port"))
                        Text(names[row.pid] ?? "—").lineLimit(1)
                        if let path = current.listenerDirectories[row.pid] {
                            Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) } label: {
                                Label((path as NSString).lastPathComponent, systemImage: "folder").lineLimit(1)
                            }.buttonStyle(.link).help(path)
                        }
                        Spacer()
                        Text(row.address).foregroundColor(.secondary)
                        Text("PID " + String(row.pid)).frame(width: 98, alignment: .trailing)
                        watchButton([row.pid], name: names[row.pid] ?? "TCP " + String(row.port))
                        if let app = current.listenerApps[row.pid], let birth = current.births[app] {
                            Button {
                                if WatchProcess.read(app)?.key.started == birth {
                                    NSRunningApplication(processIdentifier: app)?.activate(options: [])
                                }
                            } label: { Image(systemName:"macwindow.on.rectangle") }
                            .help(t("切到关联应用", "Activate owning app"))
                        }
                    }.padding(10).textSelection(.enabled)
                    Divider()
                }
            }
        }
    }

    @State private var days = 1
    @State private var plotMode = 0
    @State private var confirmClear = false
    @State private var selectedDate: Date?
    private var diagnosis: ActivityDiagnosis { ActivityDiagnosis(sample: current, records: model.records) }

    private func metric(_ icon: String, _ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.callout).foregroundColor(.secondary)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var issues: [(String, String, ActivityTab)] {
        model.findings.map { item in
            let destination: ActivityTab
            switch item.rule {
            case .disk, .writes: destination = .disk
            case .heat, .peripheral, .sleep: destination = .hardware
            case .idle: destination = .development
            default: destination = .apps
            }
            let detail = item.rule == .pressure ? pressure : item.detail
            return (item.rule == .growth || item.rule == .pressure ? "memorychip" : "exclamationmark.triangle",item.rule.title(english) + " · " + detail,destination)
        }
    }

    private var overview: some View {
        let fan = current.thermal
        let alerts = issues
        let top = current.groups.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(3)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    metric("thermometer.medium", t("CPU 最高温度", "Hottest core"), fan.temperature.map { String(format: "%.1f °C", $0) } ?? "—")
                    metric("bolt", t("系统功耗", "System load"), fan.watts.map { String(format: "%.1f W", $0) } ?? "—")
                    metric("fan", t("风扇转速", "Fans"), fan.rpm.isEmpty ? "—" : fan.rpm.map(String.init).joined(separator: " / ") + " RPM")
                    Button(action: model.showFans) {
                        Label(fan.controlled ? t("温控中 · 设置", "Active · Settings") : t("温控设置", "Fan settings"), systemImage: "slider.horizontal.3")
                    }
                }.padding(14).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                HStack {
                    Text(t("系统诊断", "Diagnostics")).font(.headline)
                    Spacer()
                    Button(t("刚才卡了", "Recent slowdown")) {
                        if model.recording { model.review.mark(Date()) }
                        model.reviewMode = .incident
                        model.tab = .review
                    }
                    Button(t("本机问诊", "Ask about this Mac")) { model.reviewMode = .question; model.tab = .review }
                    Button(t("设置提醒", "Alert settings")) { model.settingsPage = 1; model.showSettings = true }.buttonStyle(.link)
                        .font(.caption).foregroundColor(.secondary)
                }
                if alerts.isEmpty {
                    Label(model.history.isEmpty ? t("正在采样…", "Sampling…") : t("暂未触发提醒", "No active alerts"), systemImage: "checkmark.circle")
                        .foregroundColor(.green)
                }
                ForEach(alerts.indices, id: \.self) { i in
                    let item = alerts[i]
                    Button {
                        if item.2 == .apps { sort = item.0 == "memorychip" ? 0 : 1 }
                        model.tab = item.2
                    } label: {
                        HStack {
                            Label(item.1, systemImage: item.0)
                            Spacer()
                            Text(item.2.title(english))
                            Image(systemName: "chevron.right")
                        }.padding(10).foregroundColor(.orange).background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                }
                Divider()
                HStack {
                    Text(t("当前 CPU 占用", "Current CPU leaders")).font(.headline)
                    Spacer()
                    Button(t("全部应用", "All apps")) { sort = 1; model.tab = .apps }.buttonStyle(.link)
                }
                ForEach(top) { group in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: group.id)).resizable().frame(width: 20, height: 20)
                        Text(group.name).lineLimit(1).frame(width: 175, alignment: .leading)
                        ProgressView(value: min(1, group.cpu / Double(ProcessInfo.processInfo.activeProcessorCount) / 100))
                        Text(String(format: "%.1f%%", group.cpu)).frame(width: 85, alignment: .trailing)
                        Text(bytes(Double(group.memory))).foregroundColor(.secondary).frame(width: 96, alignment: .trailing)
                    }
                }
            }.padding(16)
        }
    }

    private var disk: some View {
        let writes = diagnosis.writes
        let rows = writes.filter { matches($0.name) }
        let total = writes.reduce(0.0) { $0 + Double($1.bytes) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                metric("internaldrive", t("直接可用空间", "Free space"), current.free.map { bytes(Double($0)) } ?? "—")
                metric("arrow.down.doc", t("记录期累计写入", "Observed writes"), model.recording ? bytes(total) : "—")
                metric("clock", t("最早记录", "First bucket"), model.records.first.map { historyTime($0.date, day: true) } ?? "—")
            }
            Text(t("最近 24 小时内可观测的进程写入，按同名应用合计。短时进程可能漏计，写入量不代表占用空间或 SSD 物理写入。",
                   "Observed writes by name over up to 24h. Short-lived processes may be missed. Totals differ from disk usage and physical SSD writes."))
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if !model.recording {
                Button(t("前往开启记录", "Enable recording in History")) { model.tab = .history }
            } else if writes.isEmpty { Text(t("等待写入数据…", "Waiting for writes…")) }
            else if rows.isEmpty { empty }
            ScrollView {
                LazyVStack(spacing: 13) {
                    ForEach(rows, id: \.name) { row in
                        HStack {
                            Text(row.name).frame(width: 200, alignment: .leading).lineLimit(1)
                            ProgressView(value: Double(row.bytes) / max(1, total)).tint(.orange)
                            Text(bytes(Double(row.bytes))).frame(width: 108, alignment: .trailing)
                        }
                    }
                }
            }
        }.padding(16)
    }

    private var projectTabs: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("",selection: $model.projectPage) {
                    Text(t("运行中", "Running")).tag(0)
                    Text(t("交接与消耗", "Handoff & usage")).tag(1)
                    Text(t("本地模型", "Local models")).tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Button(t("任务报告", "Watched tasks")) { model.reviewMode = .tasks; model.tab = .review }
            }.padding(.horizontal, 12).padding(.top, 10)
            Divider()
            switch model.projectPage {
            case 1:
                ScrollView {
                    codexDetails
                    ActivityHandoffView(en: english, enabled: model.preferences.codex, tasks: current.tasks, readings: current.hardware.codex)
                }
            case 2: ScrollView { ActivityBenchView(en: english).padding(12) }
            default: projects
            }
        }
    }

    private var projects: some View {
        let rows = current.tasks.filter { task in
            matches(task.name) || matches(task.directory ?? "") || task.folders.keys.contains(where: matches) || task.tools.contains(where: matches) ||
            task.ports.contains { matches(String($0)) } || task.pids.contains { matches(String($0)) }
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(t("按工具进程和工作目录识别，包含子进程。一个 AI 进程可能承载多个会话。",
                       "Detected by executable and working folder, including children. One AI process may serve multiple sessions."))
                    .font(.caption).foregroundColor(.secondary).padding(12)
                if model.query.isEmpty {
                    if current.pressure > 1 && current.tasks.filter(\.agent).count > 1 {
                        Label(t("多项 AI 进程正在运行，整机内存压力偏高。可核对各项目占用。", "Multiple AI processes are present while memory pressure is high. Check project usage."), systemImage: "memorychip")
                            .foregroundStyle(.orange).padding(.horizontal, 12)
                    }
                    ForEach(current.repeatedServices, id: \.self) { service in
                        Label(t("同目录有多个同名监听进程 · ", "Multiple listeners with the same name · ") + service, systemImage: "network")
                            .font(.caption).lineLimit(2).foregroundStyle(.orange).padding(.horizontal, 12)
                    }
                }
                if rows.isEmpty { empty }
                ForEach(rows) { task in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(task.name, systemImage: task.agent ? "sparkles" : "folder").font(.headline)
                            Text(task.agent ? "AI · PID " + String(task.id.dropFirst(6)) : task.tools.sorted().prefix(3).joined(separator: ", "))
                                .foregroundColor(.secondary).lineLimit(1)
                            Spacer()
                            watchButton(task.pids, name: task.name)
                            Text(String(task.pids.count) + t(" 个进程", " processes"))
                            Text(String(format: "CPU %.1f%%", task.cpu)).frame(width: 110, alignment: .trailing)
                            Text(bytes(Double(task.memory))).frame(width: 88, alignment: .trailing)
                        }
                        HStack {
                            if let path = task.directory, !task.agent {
                                Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) } label: {
                                    Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                                }.buttonStyle(.link).help(path)
                            } else if task.folders.isEmpty { Text(t("未识别项目目录", "Project folder unknown")).foregroundColor(.secondary) }
                            Spacer()
                            ForEach(task.ports.sorted().prefix(4), id: \.self) { port in
                                Button(":" + String(port)) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(String(port), forType: .string)
                                }.help(t("复制端口", "Copy port"))
                            }
                        }
                        ForEach(task.folders.keys.sorted(), id: \.self) { path in
                            if let stats = task.folders[path] {
                                HStack {
                                    Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) } label: {
                                        Label((path as NSString).lastPathComponent, systemImage: "folder")
                                            .lineLimit(1).truncationMode(.middle)
                                    }.buttonStyle(.link).help(path)
                                    Text(stats.ports.sorted().map { ":" + String($0) }.joined(separator: " ")).foregroundColor(.secondary)
                                    Spacer()
                                    Text(String(stats.count) + t(" 个进程", " processes"))
                                    Text(String(format: "%.1f%%", stats.cpu)).frame(width: 110, alignment: .trailing)
                                    Text(bytes(Double(stats.memory))).frame(width: 88, alignment: .trailing)
                                }.font(.callout).padding(.leading, 22)
                            }
                        }
                    }.padding(12).help("PID " + task.pids.sorted().map(String.init).joined(separator: ", "))
                    Divider()
                }
            }
        }
    }

    private func historyTime(_ date: Date, day: Bool = false) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return day ? String(format: "%02d/%02d  ", parts.month ?? 0, parts.day ?? 0) + time : time
    }

    private func legend(_ name: String, _ number: Double?, _ unit: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).foregroundColor(.secondary)
            Text(number.map { String(format: "%.1f", $0) + unit } ?? "—").fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func historyRow(_ item: ActivityRecord?) -> some View {
        HStack(spacing: 8) {
            Text(item.map { historyTime($0.date, day: true) } ?? t("时段起点", "Start")).frame(width: 110, alignment: .leading)
            Text(item.map { $0.leader ?? "—" } ?? t("CPU 峰值时占用最高", "CPU leader")).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.map { $0.cpu.map { String(format: "%.1f%%", $0 * 100) } ?? "—" } ?? "CPU").frame(width: 62, alignment: .trailing)
            Text(item.map { $0.memory.map { String(format: "%.1f%%", $0 * 100) } ?? "—" } ?? t("内存", "RAM")).frame(width: 62, alignment: .trailing)
            Text(item.map { $0.temperature.map { String(format: "%.1f°", $0) } ?? "—" } ?? t("温度 °C", "Temp °C")).frame(width: 66, alignment: .trailing)
            Text(item.map { $0.watts.map { String(format: "%.1f", $0) } ?? "—" } ?? t("功耗 W", "Power W")).frame(width: 64, alignment: .trailing)
            Text(item.map { $0.rpm.map(String.init) ?? "—" } ?? "RPM").frame(width: 54, alignment: .trailing)
            Text(item.map { bytes($0.writes.values.reduce(0.0) { $0 + Double($1) }) } ?? t("写入", "Writes")).frame(width: 84, alignment: .trailing)
        }.lineLimit(1).padding(.horizontal, 10).frame(height: 32)
    }

    private var timeline: some View {
        let records = days == 1 ? model.records : ActivityRecord.hourly(model.older + model.records).filter { $0.date.timeIntervalSinceNow > -Double(days*86400) }
        let selected = records.first { $0.date == selectedDate } ?? records.last
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text(t("历史趋势", "Trends")).font(.title3.bold())
                Picker("",selection:Binding(get:{days},set:{ days = $0; selectedDate = nil })) {
                    Text("24 h").tag(1)
                    Text(t("7 天","7 d")).tag(7)
                    Text(t("30 天","30 d")).tag(30)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Text(days == 1 ? t("5 分钟峰值","5 min peaks") : t("每小时峰值","Hourly peaks")).foregroundColor(.secondary)
                Spacer()
                Toggle(t("本机记录", "Local history"), isOn: Binding(get: { model.recording }, set: { enabled in
                    if enabled { model.changeRecording(true) } else { confirmClear = true }
                })).toggleStyle(.switch).controlSize(.small)
            }
            if !model.recording {
                Text(t("开启后仅在本机保存 24 小时应用摘要和 30 天整机趋势。", "Keeps app summaries for 24 hours and system trends for 30 days locally."))
            } else if let selected {
                HStack(spacing: 18) {
                    Picker("", selection: $plotMode) {
                        Text(t("CPU 与内存", "CPU/RAM")).tag(0)
                        Text(t("温度", "Temp")).tag(1)
                        Text(t("功耗", "Power")).tag(2)
                        Text("GPU").tag(3)
                        Text("Swap").tag(4)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Spacer()
                    if plotMode == 0 {
                        legend("CPU", selected.cpu.map { $0 * 100 }, "%", .blue)
                        legend(t("内存", "RAM"), selected.memory.map { $0 * 100 }, "%", .teal)
                    } else if plotMode == 1 {
                        legend(t("最高温度", "Temperature"), selected.temperature, " °C", .orange)
                    } else if plotMode == 3 {
                        legend("GPU",selected.gpu.map { $0*100 },"%",.purple)
                    } else if plotMode == 4 {
                        legend("Swap",selected.swap," GB",.orange)
                    } else {
                        legend(t("系统功耗", "Power"), selected.watts, " W", .orange)
                    }
                }
                ScrollViewReader { proxy in
                    ActivityPlot(records: records, selected: selected.date, mode: plotMode, hourly: days != 1) { date in
                        selectedDate = date == records.last?.date ? nil : date
                        proxy.scrollTo(date, anchor: .center)
                    }
                    HStack(spacing: 10) {
                        Text(historyTime(selected.date, day: true) + " – " + historyTime(selected.date.addingTimeInterval(days == 1 ? 300 : 3600))).fontWeight(.medium)
                        Divider().frame(height: 14)
                        Text(days == 1 ? t("CPU 峰值时占用最高", "CPU leader at peak") : t("整机小时摘要", "Hourly summary")).foregroundColor(.secondary)
                        if let name = selected.leader {
                            Button {
                                query = name
                                model.tab = .apps
                            } label: {
                                HStack(spacing: 4) {
                                    Text(name).lineLimit(1).truncationMode(.middle)
                                    Image(systemName: "arrow.up.right")
                                }
                            }.buttonStyle(.link).help(t("查看当前应用占用", "Find in live apps"))
                        } else { Text("—") }
                        Spacer()
                        if selectedDate != nil {
                            Button(t("回到最新", "Latest")) {
                                selectedDate = nil
                                if let date = records.last?.date { proxy.scrollTo(date, anchor: .top) }
                            }.buttonStyle(.link)
                        }
                    }.padding(.horizontal, 10).frame(height: 34).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    VStack(spacing: 0) {
                        historyRow(nil).font(.caption).foregroundColor(.secondary)
                        Divider()
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(records.reversed()) { item in
                                    Button { selectedDate = item.date == records.last?.date ? nil : item.date } label: {
                                        historyRow(item).contentShape(Rectangle())
                                            .background(Color.accentColor.opacity(item.id == selected.id ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6))
                                    }.buttonStyle(.plain).id(item.date)
                                }
                            }
                        }
                    }
                }
            } else {
                Text(t("等待首次采样…", "Waiting for the first sample…")).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(14).alert(t("关闭并清空历史记录？", "Turn off and delete history?"), isPresented: $confirmClear) {
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("关闭并清空", "Turn off and delete"), role: .destructive) { model.changeRecording(false) }
        } message: {
            Text(t("这会删除本机监控摘要和写入排行。菜单栏数值和横幅仍需采样。", "Deletes local summaries. Menu metrics and banners still require sampling."))
        }
    }

    @FocusState private var searching: Bool

    private var searchPrompt: String? {
        switch model.tab {
        case .apps: return t("应用名称或 PID", "App or PID")
        case .development: return model.projectPage == 0 ? t("项目、工具、端口或 PID", "Project or PID") : nil
        case .ports: return model.networkMode == 0 ? t("应用名称","App name") : t("端口、应用或 PID", "Port or PID")
        case .disk: return model.recording ? t("应用名称", "App name") : nil
        default: return nil
        }
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(ActivityTab.allCases, id: \.self) { tab in
                    Button {
                        guard model.tab != tab else { return }
                        searching = false
                        query = ""
                        model.tab = tab
                    } label: {
                        Text(tab.title(english)).lineLimit(1).padding(.horizontal, 9).frame(height: 25)
                            .background(model.tab == tab ? Color(nsColor: .controlBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(model.tab == tab ? .isSelected : [])
                }
            }.fixedSize().padding(3).background(Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityElement(children: .contain).accessibilityLabel(t("监控页面", "Monitor view"))
            Spacer(minLength: 14)
            Group {
                if let prompt = searchPrompt {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                        TextField(prompt, text: $model.query).textFieldStyle(.plain).focused($searching)
                            .accessibilityLabel(t("搜索", "Search ") + prompt)
                            .onExitCommand { query = ""; searching = false }
                        if !query.isEmpty {
                            Button { query = ""; searching = true } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain).accessibilityLabel(t("清空搜索", "Clear search"))
                        }
                    }.padding(.horizontal, 9).frame(height: 28)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(searching ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: searching ? 2 : 1))
                } else if model.tab == .history || model.tab == .disk {
                    Label(model.recording ? String(model.records.count) + t(" 个时段", model.records.count == 1 ? " interval" : " intervals") : t("记录已关闭", "History off"), systemImage: "clock")
                        .foregroundStyle(.secondary)
                } else if let date = model.sampledAt {
                    Label(t("更新于 ", "Updated ") + date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second().locale(Locale(identifier: "en_GB"))), systemImage: "waveform.path.ecg")
                        .foregroundStyle(.secondary)
                }
            }.lineLimit(1).frame(maxWidth: 222, alignment: .trailing)
            Button { model.settingsPage = 0; model.showSettings = true } label: {
                Image(systemName:"gearshape").font(.system(size:16)).frame(width:30,height:30)
            }.buttonStyle(.plain).padding(.leading,6).accessibilityLabel(t("监控设置","Monitor settings")).help(t("监控设置","Monitor settings"))
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
    }

    var body: some View {
        VStack(spacing: 12) {
            navigation
            if ![.history, .hardware, .review, .development].contains(model.tab) { cards }
            Group {
                switch model.tab {
                case .overview: overview
                case .apps: apps
                case .ports: networkPage
                case .hardware: hardwarePage
                case .disk: disk
                case .development: projectTabs
                case .review: ReviewPanel(model: model, en: english)
                case .history: timeline
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                WatchStatusButton(store: model.watch, en: english) {
                    model.reviewMode = .tasks
                    model.tab = .review
                }
                if model.saveFailed {
                    Text(t("历史存储操作失败，请检查目录权限", "History storage error. Check permissions.")).foregroundColor(.orange)
                } else if model.tab == .history {
                    Text(t("点击或拖动曲线查看时段 · 写入为时段累计", "Drag to inspect · Writes are per interval"))
                } else {
                    Text(model.tab == .ports && model.networkMode == 1 ? t("当前用户 · TCP 监听", "Current user · TCP listeners") : t("应用 CPU 每核 100% · 每 2 秒刷新", "App CPU per core · Every 2 seconds"))
                }
                Spacer()
                Text(model.recording ? t("应用明细 24 小时 · 整机趋势 30 天", "Apps 24h · System 30 days") : t("已关闭历史记录", "History off"))
            }.font(.caption).foregroundColor(.secondary)
        }.sheet(isPresented:$model.showSettings) { MonitorSettings(model:model,english:english) }.monospacedDigit().padding(18).frame(minWidth: 790, minHeight: 510)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ActivityPlot: View {
    let records: [ActivityRecord]
    let selected: Date
    let mode: Int
    let hourly: Bool
    let select: (Date) -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 62)
            let start = records.first?.date ?? selected
            let end = records.last?.date ?? selected
            let span = max(300, end.timeIntervalSince(start))
            Canvas { context, size in
                func x(_ date: Date) -> Double { 42 + width * date.timeIntervalSince(start) / span }
                let height = size.height - 32
                let series: [[KeyPath<ActivityRecord,Double?>]] = [[\.cpu,\.memory],[\.temperature],[\.watts],[\.gpu],[\.swap]]
                let keys = series[mode]
                let percent = mode == 0 || mode == 3
                let peak = percent ? 1 : max(10, ceil((records.compactMap { $0[keyPath: keys[0]] }.max() ?? 0) / 10) * 10)
                for fraction in [0.0, 0.5, 1.0] {
                    let y = 9 + height * fraction
                    let label = String(Int((percent ? 100 : peak) * (1 - fraction))) + (percent ? "%" : (mode == 1 ? "°" : (mode == 4 ? "G" : "W")))
                    context.draw(Text(label).font(.caption).foregroundColor(.secondary), at: CGPoint(x: 34, y: y), anchor: .trailing)
                    context.fill(Path(CGRect(x: 42, y: y, width: width, height: 1)), with: .color(.secondary.opacity(0.18)))
                }
                context.fill(Path(CGRect(x: x(selected) - 0.5, y: 5, width: 1, height: height + 8)), with: .color(.secondary))
                for key in keys {
                    let color: Color = mode == 0 ? (key == \ActivityRecord.cpu ? .blue : .teal) : (mode == 3 ? .purple : .orange)
                    var previous: (Date, CGPoint)?
                    for record in records {
                        guard let value = record[keyPath: key] else { previous = nil; continue }
                        let point = CGPoint(x: x(record.date), y: 9 + height * (1 - value / peak))
                        if let previous, record.date.timeIntervalSince(previous.0) <= (hourly ? 3600 : 300) {
                            var line = Path()
                            line.move(to: previous.1)
                            line.addLine(to: point)
                            context.stroke(line, with: .color(color), lineWidth: 2)
                        }
                        let r = record.date == selected ? 4.5 : 1.7
                        context.fill(Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)), with: .color(color))
                        previous = (record.date, point)
                    }
                }
                let ticks = min(5, max(1, Int(span / 300)))
                for i in 0...ticks {
                    let date = start.addingTimeInterval(round(span / 300 * Double(i) / Double(ticks)) * 300)
                    guard date <= end else { continue }
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                    let label = span > 86400 ? String(format:"%02d/%02d",Calendar.current.component(.month,from:date),Calendar.current.component(.day,from:date)) : String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
                    context.draw(Text(label).font(.caption).foregroundColor(.secondary), at: CGPoint(x: x(date), y: size.height), anchor: .bottom)
                }
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let date = start.addingTimeInterval(span * (event.location.x - 42) / width)
                if let item = records.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }) {
                    select(item.date)
                }
            })
        }.frame(minHeight: 96, idealHeight: 148, maxHeight: 190)
    }
}

private struct QuitGlyph: View {
    @State private var hovering = false

    var body: some View {
        Image(systemName: "xmark.octagon")
            .font(.system(size: 16, weight: .medium))
            .foregroundColor(hovering ? .red : .secondary)
            .frame(width: 30, height: 30)
            .background(Color.red.opacity(hovering ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension ActivityDashboard {
    private var hardwarePage: some View {
        let h = current.hardware
        return ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    metric("square.3.layers.3d","GPU",h.gpu.map { String(format:"%.1f%%",$0*100) } ?? "—")
                    metric("memorychip",t("压缩内存","Compressed"),h.compressed.map { bytes(Double($0)) } ?? "—")
                    metric("arrow.left.arrow.right","Swap",h.swap.map { bytes(Double($0)) } ?? "—")
                    metric("clock",t("开机时长","Uptime"),"\(h.uptime/3600) h \(h.uptime%3600/60) min")
                }
                Divider()
                HStack {
                    Text(t("处理器核心","CPU cores")).font(.headline)
                    if let counts = ActivityHardware.coreCounts { Text("\(counts.0)P + \(counts.1)E").foregroundColor(.secondary) }
                    Spacer()
                    Text(t("1 分钟负载 ","1 min load ") + (h.load.map { String(format:"%.2f",$0) } ?? "—"))
                    Text(current.thermal.temperature.map { String(format:"%.1f °C",$0) } ?? "—")
                    Button(t("温控设置","Fan settings"),action:model.showFans)
                }
                LazyVGrid(columns:[GridItem(.adaptive(minimum:58))],spacing:8) {
                    ForEach(h.cpuCores.indices,id:\.self) { i in
                        VStack {
                            Text("CPU \(i+1)").foregroundColor(.secondary)
                            ProgressView(value:h.cpuCores[i]).tint(.blue)
                            Text(String(format:"%.0f%%",h.cpuCores[i]*100))
                        }.font(.caption).padding(6).background(Color.blue.opacity(0.08),in:RoundedRectangle(cornerRadius:7))
                    }
                }
                Divider()
                if let b = h.battery {
                    HStack {
                        metric("battery.75",t("电量","Charge"),"\(b.percent)%")
                        metric("heart",t("估算健康度","Est. health"),b.health.map { String(format:"%.1f%%",$0) } ?? "—")
                        metric("repeat",t("循环次数","Cycles"),b.cycles.map(String.init) ?? "—")
                        metric("bolt",t("电池功率","Battery"),b.watts.map { String(format:"%+.1f W",$0) } ?? "—")
                        metric("clock",MonitorTile.battery.value(current,english).1,b.minutes.map { "\($0) min" } ?? (b.percent == 100 ? t("已充满","Full") : "—"))
                    }
                } else { Text(t("无电池数据","No battery data")) }
                Divider()
                HStack(alignment:.top,spacing:22) {
                    VStack(alignment:.leading,spacing:10) {
                        Label(t("蓝牙设备电量","Bluetooth batteries"),systemImage:"headphones").font(.headline)
                        if h.devices.isEmpty { Text(t("暂无设备上报电量","No battery reports")).foregroundColor(.secondary) }
                        ForEach(h.devices.keys.sorted(),id:\.self) { name in
                            HStack { Text(name).lineLimit(1); Spacer(); Text(String(h.devices[name] ?? 0)+"%") }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.leading,spacing:10) {
                        HStack {
                            Label(t("阻止休眠","Sleep blockers"),systemImage:"moon.zzz").font(.headline)
                            Spacer()
                            Button(t("防休眠设置","Keep Awake"), action:model.showAwake)
                        }
                        if h.awake.isEmpty { Text(t("未发现阻止休眠的进程","No blockers detected")).foregroundColor(.secondary) }
                        ForEach(h.awake.keys.sorted(),id:\.self) { name in
                            HStack {
                                Button(name) { query = name; model.tab = .apps }.buttonStyle(.link)
                                Spacer()
                                Text(String((h.awake[name] ?? 0)/60)+" min")
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }.padding(18)
        }
    }

    private var networkPage: some View {
        VStack(spacing:6) {
            HStack {
                Picker("",selection:Binding(get:{ model.networkMode },set:{ query = ""; model.networkMode = $0 })) {
                    Text(t("应用流量","App traffic")).tag(0)
                    Text(t("监听端口","Ports")).tag(1)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button(t("网络代理…", "Proxy…"), action: model.showProxy).fixedSize()
                Spacer()
                if model.networkMode == 0 {
                    if let ms = current.hardware.latency {
                        Text(String(format:"TCP %.1f ms",ms)).help(t("现有 TCP 连接平均往返时间的中位数","Median RTT across existing TCP connections"))
                    }
                    Text(t("按应用名合计 · 24 小时内采样增量","Grouped by name · Observed deltas over 24h")).font(.caption).foregroundColor(.secondary)
                }
            }.padding(.horizontal,12).padding(.top,10)
            if model.networkMode == 1 { ports } else { trafficTable }
        }
    }

    private var trafficTable: some View {
        var flows = current.hardware.flows
        if model.recording {
            for key in Array(flows.keys) { flows[key]?.received = 0; flows[key]?.sent = 0 }
            for row in model.records {
                for (name,pair) in row.traffic ?? [:] where pair.count == 2 {
                    flows[name,default:ActivityFlow()].received.addIfValid(pair[0])
                    flows[name,default:ActivityFlow()].sent.addIfValid(pair[1])
                }
            }
        }
        let names = flows.keys.filter(matches).sorted { a,b in
            let lhs = flows[a]!, rhs = flows[b]!
            if lhs.down+lhs.up == rhs.down+rhs.up { return lhs.received > rhs.received }
            return lhs.down+lhs.up > rhs.down+rhs.up
        }
        return VStack {
            HStack {
                Text(t("应用","App")); Spacer()
                Text(t("下载","Download")).frame(width:122,alignment:.trailing)
                Text(t("上传","Upload")).frame(width:122,alignment:.trailing)
                Text(t("累计接收","Received")).frame(width:112,alignment:.trailing)
                Text(t("累计发送","Sent")).frame(width:112,alignment:.trailing)
            }.font(.callout).foregroundColor(.secondary).padding(.horizontal,14)
            Divider()
            ScrollView {
                LazyVStack {
                    if !current.hardware.networkAvailable { Text(t("暂时无法读取应用流量","Traffic unavailable")) }
                    if names.isEmpty { empty }
                    ForEach(names,id:\.self) { name in
                        if let flow = flows[name] {
                            HStack {
                                Button { model.openTraffic(for: name) } label: {
                                    HStack(spacing: 4) {
                                        Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                                        Image(systemName: "arrow.up.right").font(.caption2)
                                    }
                                }
                                .buttonStyle(.link)
                                .help(t("在网络代理中查看 \(name) 的当前连接", "View active proxy connections for \(name)"))
                                .accessibilityLabel(t("查看 \(name) 的代理连接", "Show proxy connections for \(name)"))
                                Spacer()
                                Text(bytes(flow.down)+"/s").foregroundColor(.blue).frame(width:122,alignment:.trailing)
                                Text(bytes(flow.up)+"/s").frame(width:122,alignment:.trailing)
                                Text(model.recording ? bytes(Double(flow.received)) : "—").frame(width:112,alignment:.trailing)
                                Text(model.recording ? bytes(Double(flow.sent)) : "—").frame(width:112,alignment:.trailing)
                            }.padding(.horizontal,14).frame(height:30)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var codexDetails: some View {
        let logs = current.hardware.codex
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Label(t("Codex 近期活动","Recent Codex activity"),systemImage:"sparkles").font(.headline)
                Spacer()
                Button(model.preferences.codex ? t("数据设置","Privacy") : t("设置会话和额度读取","Configure session data")) {
                    model.settingsPage = 2
                    model.showSettings = true
                }
            }
            if model.preferences.codex {
                if logs.isEmpty { Text(t("暂无可用的近期事件","No recent events available")).foregroundColor(.secondary) }
                if let log = logs.first(where: { !$0.limits.isEmpty }) {
                    ForEach(log.limits,id:\.minutes) { limit in
                        HStack {
                            Text("\(limit.minutes/60) h").frame(width:55,alignment:.leading)
                            ProgressView(value:min(100,max(0,limit.used)),total:100)
                            Text(t("剩余 ","Left ") + String(format:"%.0f%%",max(0,100-limit.used)))
                            Text(t("重置 ","Resets ") + historyTime(limit.reset,day:true))
                        }
                    }
                    Text(t("额度记录于 ","Limits recorded ") + historyTime(log.limitsDate ?? log.date,day:true)).font(.caption).foregroundColor(.secondary)
                } else { Text(t("未找到有效的额度记录","No current quota snapshot")) }
                ForEach(logs.indices,id:\.self) { i in
                    HStack {
                        Text(logs[i].project ?? "Codex").lineLimit(1)
                        Spacer()
                        Text(logs[i].state == "task_complete" ? t("本轮完成","Turn complete") :
                             logs[i].state == "turn_aborted" ? t("已中止","Aborted") : t("最近活动","Activity"))
                        Text(historyTime(logs[i].date,day:true)).foregroundColor(.secondary)
                    }
                }
            }
        }.padding(12).background(Color.purple.opacity(0.06))
    }
}

struct WatchStatusButton: View {
    @ObservedObject var store: ActivityWatchStore
    let en: Bool
    let action: () -> Void
    var body: some View {
        if store.activeCount > 0 {
            Button(action: action) { Label(store.statusText, systemImage: "eye") }.buttonStyle(.link)
        } else if !store.reports.isEmpty {
            Button(en ? "Task reports" : "查看任务报告", action: action).buttonStyle(.link)
        }
    }
}
