import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO

private struct CardFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Keys are the cards occupying each slot before the gesture. No stored data changes until release.
struct CountdownInsertion {
    let vacancy: UUID?
    private(set) var shifted: [UUID: UUID] = [:]

    init(ids: [UUID], source: UUID?, destination: UUID?) {
        vacancy = source == nil ? nil : (destination ?? source)
        guard let source, let destination, source != destination,
              let from = ids.firstIndex(of: source), let to = ids.firstIndex(of: destination) else { return }
        let step = from < to ? 1 : -1
        for index in stride(from: from, to: to, by: step) {
            shifted[ids[index + step]] = ids[index]
        }
    }

    func offset(for id: UUID, frames: [UUID: CGRect]) -> CGSize {
        guard let slot = shifted[id], let start = frames[id], let end = frames[slot] else { return .zero }
        return CGSize(width: end.minX - start.minX, height: end.minY - start.minY)
    }

    static func slot(at point: CGPoint, frames: [UUID: CGRect], last: UUID, columns: Int) -> UUID? {
        // Divide the gutters at their midpoint; the unused tail of the final row means append.
        let half = CountdownLayout.gap / 2
        if let match = frames.first(where: { $0.value.insetBy(dx: -half, dy: -half).contains(point) }) {
            return match.key
        }
        guard let tail = frames[last], point.y >= tail.minY - half, point.y <= tail.maxY,
              point.x > tail.maxX, point.x <= CGFloat(columns) * (tail.width + CountdownLayout.gap) - CountdownLayout.gap else { return nil }
        return last
    }
}

enum CountdownLayout {
    static let gap: CGFloat = 12
    static let cardHeight: CGFloat = 136
    static let header: CGFloat = 28
    static let chrome: CGFloat = 40 + 16 + header
    static let rowLimit = 4

    static func height(count: Int, available: CGFloat) -> CGFloat {
        let rows = CGFloat(min(rowLimit, (count + 1) / 2))
        return min(available, max(464, chrome + rows * (cardHeight + gap) - gap))
    }
}

@MainActor private func tr(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

@MainActor private var countdownLocale: Locale { Locale(identifier: tr("zh_CN", "en_US")) }

struct CountdownNotice: View {
    let reminders: [CountdownReminder]
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label(tr("方寸 · 日期提醒", "Tactora · Reminders"), systemImage: "bell.fill")
                    .foregroundStyle(.secondary).font(.headline)
                Spacer()
                Button(tr("知道了", "Dismiss"), action: dismiss).controlSize(.small)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(reminders) { entry in
                        HStack {
                            Text(entry.name).font(.body.weight(.medium)).lineLimit(1).help(entry.name)
                            Spacer()
                            Text(entry.days == 0 ? tr("今天", "Today") :
                                 entry.days == 1 ? tr("明天", "Tomorrow") : tr("还有 5 天", "In 5 days"))
                                .foregroundStyle(Color.accentColor).bold().fixedSize()
                        }.frame(height: 30)
                    }
                }
            }.frame(height: CGFloat(min(5, reminders.count)) * 30)
        }.padding(16).frame(width: 336)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12)))
    }
}

@MainActor
final class CountdownTool: NSObject, ObservableObject, NSPopoverDelegate {
    let button = StatusSegment()
    private let popover = NSPopover()
    private let defaults: UserDefaults
    private static let key = "countdown.list.v1"
    @Published private(set) var today = Date()
    @Published private(set) var list: CountdownList
    private var observers: [Any] = []
    private var rotationTimer: Timer?
    private var menuIndex = 0
    private var menuEntries: [(NSAttributedString, String)] = []
    private var reminderTimer: Timer?
    private var reminderPanel: NSPanel?
    private var showing: [CountdownReminder] = []
    private let dismissedKey = "countdown.dismissed.v1"

    private let now: () -> Date

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.now = now
        self.defaults = defaults
        list = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(CountdownList.self, from: $0) } ?? CountdownList()
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        button.click = { [weak self] in self?.toggle() }
    }

    func change(_ edit: (inout CountdownList) -> Void) {
        var updated = list
        edit(&updated)
        guard let data = try? JSONEncoder().encode(updated) else { return }
        defaults.set(data, forKey: Self.key)
        list = updated
        if popover.isShown, popover.contentSize != panelSize {
            popover.contentViewController?.preferredContentSize = panelSize
            popover.contentSize = panelSize
        }
        update()
    }

    private func hideReminders() {
        reminderPanel?.orderOut(nil)
        reminderPanel = nil
        showing = []
    }

    private func checkReminders() {
        guard !observers.isEmpty else { return }
        reminderTimer?.invalidate()
        let calendar = Countdown.solar
        if let next = calendar.nextDate(after: Date(), matching: DateComponents(hour: 9, minute: 0), matchingPolicy: .nextTime) {
            let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.update() }
            }
            RunLoop.main.add(timer, forMode: .common)
            reminderTimer = timer
        }

        let dismissed = Set(defaults.stringArray(forKey: dismissedKey) ?? [])
        let due = CountdownReminder.due(list.items, at: today, excluding: dismissed)
        guard due != showing else { return }
        hideReminders()
        guard !due.isEmpty, let screen = NSScreen.main else { return }
        let content = CountdownNotice(reminders: due) { [weak self] in
            guard let self else { return }
            // Bound stored history, including when multiple events are added on the same day.
            let history = self.defaults.stringArray(forKey: self.dismissedKey) ?? []
            self.defaults.set(Array((history + due.map(\.id)).suffix(max(128, self.list.items.count * 3))),
                              forKey: self.dismissedKey)
            self.hideReminders()
        }
        let host = NSHostingView(rootView: content)
        let frame = screen.visibleFrame
        let size = host.fittingSize
        let rect = NSRect(x: frame.maxX - size.width - 14, y: frame.maxY - size.height - 12,
                          width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        reminderPanel = panel
        showing = due
        panel.orderFrontRegardless()
    }

    func stop() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        reminderTimer?.invalidate()
        reminderTimer = nil
        hideReminders()
        close()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        button.segmentWidth = 0
    }

    func refresh() {
        stop()
        guard ToolFeature.countdown.isEnabled(in: defaults) else { return }
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update() }
            })
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(update), name: NSWorkspace.didWakeNotification, object: nil)
        update()
    }

    @objc private func update() {
        guard ToolFeature.countdown.isEnabled(in: defaults) else { return }
        today = now()
        checkReminders()
        refreshMenu()
    }

    private func refreshMenu() {
        rotationTimer?.invalidate()
        rotationTimer = nil
        menuIndex = 0
        menuEntries = list.menuItems(at: today).compactMap { item in
            guard let target = item.target(from: today) else { return nil }
            let days = Countdown.days(to: target, from: today)
            let value = days == 0 ? tr("今天", "Today") : (days < 0 ? "+" : "−") + String(abs(days)) + tr("天", "d")
            let name = item.name.count > 6 ? String(item.name.prefix(6)) + "…" : item.name
            let title = NSAttributedString(string: name + " " + value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black
            ])
            return (title, item.displayName(at: target) + " · " + value)
        }
        guard !menuEntries.isEmpty else {
            button.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil)
            button.toolTip = tr("倒计时与纪念日", "Countdowns & anniversaries")
            button.segmentWidth = 28
            return
        }
        button.image = nil
        button.attributedTitle = menuEntries[0].0
        button.toolTip = menuEntries[0].1
        button.segmentWidth = ceil(menuEntries.map { $0.0.size().width }.max()!) + 12
        guard menuEntries.count > 1, let seconds = list.rotationSeconds, !observers.isEmpty else { return }
        rotationTimer = Timer.scheduledTimer(withTimeInterval: Double(max(5, seconds)), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rotate() }
        }
    }

    func rotate() {
        guard rotationTimer != nil, !popover.isShown, menuEntries.count > 1 else { return }
        menuIndex = (menuIndex + 1) % menuEntries.count

        button.attributedTitle = menuEntries[menuIndex].0
        button.toolTip = menuEntries[menuIndex].1
        button.onChange()
    }

    func choosePhoto() throws -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        popover.behavior = .applicationDefined
        defer { popover.behavior = .transient }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try Self.thumbnail(url)
    }

    static func thumbnail(_ url: URL) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 600]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.76])
        else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func settingsView() -> NSView { NSHostingView(rootView: CountdownBoard(tool: self)) }
    func close() { if popover.isShown { popover.close() } }
    private var panelSize: NSSize {
        let available = (button.host?.window?.screen?.visibleFrame.height ?? 800) - 40
        return NSSize(width: 544, height: CountdownLayout.height(count: list.items.count, available: available))
    }

    func toggle() {
        if popover.isShown { close(); return }
        guard let host = button.host, !button.isHidden else { return }
        if !Countdown.solar.isDate(today, inSameDayAs: now()) { update() }
        // Establish the final size before AppKit positions the popover below the menu bar.
        let size = panelSize
        let controller = NSHostingController(rootView: CountdownBoard(tool: self).frame(width: size.width))
        controller.sizingOptions = []
        controller.preferredContentSize = size
        popover.contentViewController = controller
        popover.contentSize = size
        popover.show(relativeTo: button.frame, of: host, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverWillShow(_ notification: Notification) { button.expanded = true }
    func popoverDidClose(_ notification: Notification) {
        button.expanded = false
        popover.contentViewController = nil
    }
}

@MainActor
struct CountdownBoard: View {
    @ObservedObject var tool: CountdownTool
    @State private var rotation = false
    @State private var editing: Countdown?
    @State private var selected: Date?
    @State private var frames: [UUID: CGRect] = [:]
    @GestureState private var drag: DragGesture.Value?
    private var cal: Calendar { Countdown.solar }

    init(tool: CountdownTool, selected: Date? = nil, editing: Countdown? = nil) {
        self.tool = tool
        _selected = State(initialValue: selected)
        _editing = State(initialValue: editing)
    }

    var body: some View {
        Group {
            if rotation {
                CountdownRotation(tool: tool) { rotation = false }
            } else if let editing {
                CountdownEditor(tool: tool, draft: editing) { self.editing = nil }
            } else {
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        Text(tr("倒计时与纪念日", "Countdowns")).font(.title2.bold())
                            .help(tr("右键快速排序", "Right-click to sort"))
                            .contextMenu {
                                Button(tr("最近的日期优先", "Nearest first")) { tool.change { $0.sort(by: .nearest, today: tool.today) } }
                                Button(tr("日期从早到晚", "Earliest first")) { tool.change { $0.sort(by: .date, today: tool.today) } }
                                Button(tr("按名称", "By name")) { tool.change { $0.sort(by: .name, today: tool.today) } }
                            }
                        Spacer()
                        Button { rotation = true } label: {
                            Label(tr("轮播", "Rotate"), systemImage: "repeat")
                                .foregroundStyle(tool.list.rotating ? Color.accentColor : .primary)
                        }.help(tr("菜单栏轮播", "Menu bar rotation"))
                        Picker("", selection: Binding(get: { selected != nil }, set: { selected = $0 ? tool.today : nil })) {
                            Text(tr("全部", "All")).tag(false)
                            Text(tr("月历", "Month")).tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 132)
                        Button { editing = Countdown(date: selected ?? tool.today) } label: {
                            Label(tr("添加", "Add"), systemImage: "plus")
                        }.buttonStyle(.borderedProminent)
                    }.frame(height: CountdownLayout.header)
                    if let selected { monthView(selected) }
                    else if tool.list.items.isEmpty {
                        Spacer()
                        Image(systemName: "hourglass").font(.system(size: 42)).foregroundStyle(.tint)
                        Text(tr("下一个值得期待的日子", "Your next special day")).font(.headline)
                        Text(tr("记下生日、节日或相伴的第一天", "Save a birthday, holiday or anniversary.")).foregroundStyle(.secondary)
                        Button(tr("添加日期", "Add a date")) { editing = Countdown(date: tool.today) }
                        Spacer()
                    } else {
                        GeometryReader { area in
                            let columns = area.size.width >= 680 ? 3 : 2
                            let rows = min(CountdownLayout.rowLimit, (tool.list.items.count + columns - 1) / columns)
                            let gap = CountdownLayout.gap
                            let height = min(CountdownLayout.cardHeight, floor((area.size.height + gap) / CGFloat(max(1, rows))) - gap)
                            let scroll = tool.list.items.count > columns * CountdownLayout.rowLimit
                            grid(columns: columns, height: height, scroll: scroll)
                        }
                    }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, countdownLocale)
    }

    private func card(_ item: Countdown, height: CGFloat) -> some View {
        let target = item.target(from: tool.today)
        let days = target.map { Countdown.days(to: $0, from: tool.today) }
        let pinned = tool.list.pinnedID == item.id
        let color: Color = item.customBackground ? .white : item.mode == .since ? .purple : item.lunar ? .orange : .blue
        return ZStack(alignment: .top) {
            Group {
                VStack(spacing: 6) {
                    Text(item.displayName(at: target)).font(.headline).lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 38)
                    if let days, let target {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if days != 0 { Text(days > 0 ? tr("还有", "In") : tr("已过", "Past")).font(.caption) }
                            Text(days == 0 ? tr("今天", "Today") : String(abs(days)))
                                .font(.system(size: 38, weight: .semibold, design: .rounded)).foregroundStyle(color)
                            if days != 0 { Text(tr("天", abs(days) == 1 ? "day" : "days")).font(.caption) }
                        }
                        Text(item.caption(target, today: tool.today))
                            .font(.caption).foregroundStyle(item.customBackground ? Color.white.opacity(0.9) : .secondary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    } else { Text(tr("暂无匹配日期", "No matching date")) }
                }.frame(maxWidth: .infinity).frame(height: height)
                .background { CardBackdrop(item: item, fallback: color) }
                .contentShape(Rectangle())
            }.onTapGesture { editing = item }
            .contextMenu {
                Button(tr("从这天创建里程碑", "New milestone from this date")) {
                    var goal = Countdown(date: item.startDate)
                    let days = item.nextThousand(from: tool.today)
                    goal.setMilestone(min(99999, days))
                    goal.name = item.name + tr("里程碑", " milestone")
                    goal.theme = "ocean"
                    goal.icon = "🏆"
                    editing = goal
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { editing = item }
            .help(tr("点击编辑，拖动排序", "Click to edit, drag to reorder"))
            HStack {
                Button {
                    if tool.list.rotating { rotation = true }
                    else { tool.change { $0.pinnedID = pinned ? nil : item.id } }
                } label: {
                    Image(systemName: tool.list.rotating && tool.list.rotationIDs?.contains(item.id) == true ? "repeat" : pinned ? "pin.fill" : "pin").frame(width: 24, height: 24).foregroundStyle(pinned ? color : .secondary)
                }.help(tool.list.rotating ? tr("管理轮播", "Manage rotation") : pinned ? tr("取消固定", "Unpin") : tr("固定到菜单栏", "Pin to menu bar"))
                Spacer()
                Button { selected = target ?? item.date } label: {
                    Image(systemName: "calendar").frame(width: 24, height: 24)
                }.help(tr("在月历中查看", "Show in month")).accessibilityLabel(tr("在月历中查看", "Show in month"))
            }.padding(12)
        }.buttonStyle(.plain)
        .foregroundStyle(item.customBackground ? Color.white : .primary)
        .accessibilityAction(named: Text(tr("前移", "Move earlier"))) { tool.change { $0.move(item.id, step: -1) } }
        .accessibilityAction(named: Text(tr("后移", "Move later"))) { tool.change { $0.move(item.id, step: 1) } }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func grid(columns: Int, height: CGFloat, scroll: Bool) -> some View {
        let items = tool.list.items
        let source = drag.flatMap { hit($0.startLocation) }
        let destination = drag.flatMap { insertion($0.location, columns: columns) }
        let layout = CountdownInsertion(ids: items.map(\.id), source: source, destination: destination)
        return ScrollView(.vertical, showsIndicators: scroll) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: CountdownLayout.gap), count: columns),
                      spacing: CountdownLayout.gap) {
                ForEach(items) { item in
                    let lifted = source == item.id
                    // Keep hit testing tied to the original slots while the cards move visually.
                    ZStack {
                        if layout.vacancy == item.id {
                            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                            shape.fill(Color.accentColor.opacity(0.09))
                                .overlay(shape.strokeBorder(Color.accentColor.opacity(0.85),
                                                            style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
                                .accessibilityHidden(true)
                        }
                        card(item, height: height)
                            .background(lifted ? Color(nsColor: .windowBackgroundColor) : .clear,
                                        in: RoundedRectangle(cornerRadius: 15))
                            .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: 9, y: 4)
                            .scaleEffect(lifted && !reduceMotion ? 0.83 : 1)
                            .opacity(lifted ? 0.92 : 1)
                            .offset(lifted ? drag?.translation ?? .zero : layout.offset(for: item.id, frames: frames))
                            .animation(!reduceMotion && !lifted && source != nil ? .easeOut(duration: 0.16) : nil,
                                       value: layout.vacancy)
                    }
                    .frame(height: height)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: CardFrames.self, value: [item.id: geometry.frame(in: .named("cards"))])
                    })
                    .zIndex(lifted ? 2 : layout.shifted[item.id] != nil ? 1 : 0)
                }
            }
            .coordinateSpace(name: "cards")
            .onPreferenceChange(CardFrames.self) { frames = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("cards"))
                .updating($drag) { value, state, _ in state = value }
                .onEnded { value in
                    guard let from = hit(value.startLocation),
                          let to = insertion(value.location, columns: columns), from != to else { return }
                    tool.change { $0.move(from, onto: to) }
                })
        }.scrollDisabled(!scroll)
    }

    private func hit(_ point: CGPoint) -> UUID? {
        frames.first { $0.value.contains(point) }?.key
    }

    private func insertion(_ point: CGPoint, columns: Int) -> UUID? {
        guard let last = tool.list.items.last else { return nil }
        return CountdownInsertion.slot(at: point, frames: frames, last: last.id, columns: columns)
    }

    private func monthView(_ date: Date) -> some View {
        let model = CalendarMonth(containing: date)
        let events = tool.list.items.filter { $0.matches(date) }
        return VStack(spacing: 6) {
            HStack {
                Text(date.formatted(.dateTime.year().month(.wide).locale(countdownLocale))).font(.headline)
                Spacer()
                Button { selected = model.moving(months: -1) } label: { Image(systemName: "chevron.left") }
                Button(tr("今天", "Today")) { selected = tool.today }
                Button { selected = model.moving(months: 1) } label: { Image(systemName: "chevron.right") }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 2) {
                ForEach(tr("一 二 三 四 五 六 日", "Mon Tue Wed Thu Fri Sat Sun").split(separator: " "), id: \.self) { Text(String($0)).foregroundStyle(.secondary) }
                ForEach(Array(model.days.dropFirst(7).dropLast(7)), id: \.self) { day in
                    let chosen = cal.isDate(day, inSameDayAs: date)
                    let marked = tool.list.items.contains { $0.matches(day) }
                    Button { selected = day } label: {
                        VStack(spacing: 0) {
                            Text(String(cal.component(.day, from: day))).bold()
                            Text(LunarDate(day).shortLabel).font(.system(size: 10))
                            Circle().fill(chosen ? Color.white : .orange).frame(width: 4, height: 4).opacity(marked ? 1 : 0)
                        }.frame(maxWidth: .infinity).frame(height: 37)
                        .foregroundStyle(chosen ? Color.white : model.contains(day) ? .primary : .secondary)
                        .background(chosen ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            HStack {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: countdownLocale)) + " · " + LunarDate(date).fullLabel).font(.callout)
                Spacer()
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(events) { item in Button(item.name) { editing = item } }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

@MainActor
private struct CountdownEditor: View {
    @ObservedObject var tool: CountdownTool
    @State var draft: Countdown
    let done: () -> Void
    @State private var pinned = false
    @State private var initialized = false
    @State private var confirming = false
    @State private var picking = false
    @State private var appearance = false
    @State private var amount = ""
    private var invalidAmount: Bool {
        draft.kind == .milestone && !(1...99999).contains(Int(amount) ?? 0)
    }
    @FocusState private var focused: Bool

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.body.weight(.medium)).frame(width: 74, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }.frame(height: draft.kind == .milestone ? 34 : 39)
    }

    private func preview(_ name: String) -> some View {
        let next = draft.target(from: tool.today)
        let day = next ?? draft.date
        let date = day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text(name.isEmpty ? (draft.icon ?? "") + tr("新的日子", "New event") : draft.displayName(at: next))
                    .font(.system(size: 19, weight: .semibold)).lineLimit(1)
                Text((draft.mode == .yearly ? tr("下次 ", "Next ") : "") + date + "  ·  " + LunarDate(day).fullLabel).font(.callout).lineLimit(1).minimumScaleFactor(0.85)
            }.frame(maxWidth: 230, alignment: .leading)
            Spacer(minLength: 0)
            if let next {
                let days = Countdown.days(to: next, from: tool.today)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if days != 0 { Text(days > 0 ? tr("还有", "In") : tr("已过", "Past")) }
                    Text(days == 0 ? tr("今天", "Today") : String(abs(days)))
                        .font(.system(size: days == 0 ? 25 : 35, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    if days != 0 { Text(tr("天", abs(days) == 1 ? "day" : "days")) }
                }.fixedSize()
            } else { Text(tr("暂无匹配日期", "No match")) }
        }
        .foregroundStyle(.white).padding(.horizontal, 20).frame(height: 80)
        .background {
            if draft.customBackground { CardBackdrop(item: draft, fallback: .blue) }
            else { CountdownLandscape(anniversary: draft.mode == .since) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let existing = tool.list.items.contains { $0.id == draft.id }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if picking {
            CountdownDatePicker(date: draft.startDate, lunar: draft.lunar, today: tool.today, cancel: { picking = false }) { date, lunar in
                draft.startDate = date
                draft.lunar = lunar
                picking = false
            }
        } else {
            form(existing: existing, name: name)
        }
    }

    private func form(existing: Bool, name: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(existing ? tr("编辑日期", "Edit date") : tr("添加日期", "Add date")).font(.title2.bold())
                Spacer()
                Picker("", selection: $appearance) {
                    Text(tr("日期", "Date")).tag(false)
                    Text(tr("外观", "Style")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 142)
            }
            preview(name)
            if appearance {
                CountdownAppearance(item: $draft, choose: tool.choosePhoto)
            } else {
                details
            }
            actions(existing: existing, name: name)
        }.frame(maxWidth: 580).onAppear {
            guard !initialized else { return }
            initialized = true
            pinned = tool.list.pinnedID == draft.id
            amount = String(draft.milestoneDays ?? 1000)
            focused = true
        }
    }

    private var details: some View {
        VStack(spacing: 0) {
            field(tr("名称", "Name")) {
                TextField(tr("名称", "Name"), text: $draft.name, prompt: Text(tr("例如：春节、结婚纪念日", "Birthday, anniversary…")))
                    .textFieldStyle(.roundedBorder).focused($focused)
            }
            Divider()
            field(tr("类型", "Type")) {
                Picker(tr("类型", "Type"), selection: Binding(get: { draft.kind }, set: { kind in
                    draft.kind = kind
                    if kind == .milestone { draft.setMilestone(Int(amount) ?? 1000) }
                })) {
                    Text(tr("倒计时", "Countdown")).tag(Countdown.Kind.once)
                    Text(tr("每年重复", "Yearly")).tag(Countdown.Kind.yearly)
                    Text(tr("纪念日", "Since")).tag(Countdown.Kind.since)
                    Text(tr("生日", "Birthday")).tag(Countdown.Kind.birthday)
                    Text(tr("里程碑", "Milestone")).tag(Countdown.Kind.milestone)
                }.labelsHidden().pickerStyle(.segmented).help(hint)
            }
            Divider()
            field(tr("历法", "Calendar")) {
                Picker(tr("历法", "Calendar"), selection: $draft.lunar) {
                    Text(tr("公历", "Gregorian")).tag(false)
                    Text(tr("农历", "Lunar")).tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
            Divider()
            if draft.kind == .milestone {
                field(tr("目标天数", "Days")) {
                    TextField("1–99999", text: Binding(get: { amount }, set: { text in
                        amount = String(text.filter { $0.isNumber }.prefix(5))
                        if let n = Int(amount) { draft.setMilestone(n) }
                    })).frame(width: 66).textFieldStyle(.roundedBorder)
                    ForEach([1000, 5000, 10000], id: \.self) { days in
                        Button(String(days)) { amount = String(days); draft.setMilestone(days) }.controlSize(.small)
                    }
                    Button(tr("下个整千", "Next 1k")) {
                        let days = draft.nextThousand(from: tool.today)
                        amount = String(days)
                        draft.setMilestone(days)
                    }.controlSize(.small).disabled(draft.nextThousand(from: tool.today) > 99999)
                }
                Divider()
            }
            field(draft.kind == .milestone ? tr("起始日", "Start") : draft.kind == .birthday ? tr("出生日期", "Born") : tr("日期", "Date")) {
                Button { focused = false; picking = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar").foregroundStyle(Color.accentColor)
                        Text(draft.startDate.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale)))
                        Text(LunarDate(draft.startDate).fullLabel).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }.padding(.horizontal, 10).frame(height: 32)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help(tr("选择日期", "Choose date"))
            }
            Divider()
            field(tr("提醒", "Remind")) {
                ForEach(Countdown.offsets, id: \.self) { days in
                    Toggle(days == 0 ? tr("当天", "On day") : days == 1 ? tr("提前 1 天", "1 day") : tr("提前 5 天", "5 days"),
                           isOn: Binding(get: { draft.enabledDays.contains(days) }, set: { on in
                               if on { draft.enabledDays.insert(days) } else { draft.enabledDays.remove(days) }
                           })).toggleStyle(.checkbox).fixedSize()
                }
                Text("09:00").foregroundStyle(.secondary).fixedSize()
            }.help(tr("方寸运行时按本地时间提醒，纪念日每年提醒", "Local time while Tactora runs. Anniversaries repeat yearly."))
            Divider()
            HStack {
                Label(tool.list.rotating ? tr("关闭轮播后固定", "Pin when rotation is off") : tr("固定到菜单栏", "Pin to menu bar"), systemImage: "pin")
                Spacer()
                if pinned, let previous = tool.list.pinned, previous.id != draft.id {
                    Text(tr("将替换「\(previous.name)」", "Replaces \(previous.name)")).lineLimit(1).foregroundStyle(.secondary)
                }
                Toggle(tr("固定到菜单栏", "Pin to menu bar"), isOn: $pinned).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.frame(height: draft.kind == .milestone ? 34 : 39)
        }
        .padding(.horizontal, 16)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
    }

    private func actions(existing: Bool, name: String) -> some View {
        HStack {
            if existing {
                Button(tr("删除", "Delete"), role: .destructive) { confirming = true }
                    .alert(tr("删除「\(draft.name)」？", "Delete “\(draft.name)”?"), isPresented: $confirming) {
                        Button(tr("取消", "Cancel"), role: .cancel) {}
                        Button(tr("删除", "Delete"), role: .destructive) {
                            tool.change { $0.remove(draft.id) }
                            done()
                        }
                    }
            }
            Spacer()
            Button(tr("取消", "Cancel"), action: done).keyboardShortcut(.cancelAction)
            Button(tr("保存", "Save")) {
                draft.name = name
                tool.change { $0.save(draft, pinned: pinned) }
                done()
            }.buttonStyle(.borderedProminent).disabled(name.isEmpty || invalidAmount).keyboardShortcut(.defaultAction)
        }
    }

    private var hint: String {
        if draft.kind == .milestone { return tr("从起始日算起，满指定天数的日期。", "Days elapsed from the start date.") }
        if draft.kind == .birthday { return tr("按所选历法每年计算生日年龄。", "Age on the next birthday in this calendar.") }
        switch draft.mode {
        case .once: return tr("到期后显示已过天数。", "Shows elapsed days after the date.")
        case .since: return tr("从所选日期累计天数，当天为第 0 天。", "Counts elapsed days from the original date, starting at zero.")
        case .yearly: return tr("从所选日期开始，每年按相同月日倒计时。没有对应日期或闰月的年份会跳过。", "Counts down to the same month and day each year. Missing dates and leap months are skipped.")
        }
    }

}

@MainActor
struct CountdownDatePicker: View {
    enum Page { case days, years, months }
    let original: Date
    let today: Date
    let cancel: () -> Void
    let choose: (Date, Bool) -> Void
    @State private var cursor: Date
    @State private var lunar: Bool
    @State private var page: Page
    @State private var hover: Date?
    @FocusState private var gridFocused: Bool
    private var cal: Calendar { lunar ? Countdown.chinese : Countdown.solar }

    init(date: Date, lunar: Bool, today: Date, page: Page = .days, cancel: @escaping () -> Void, choose: @escaping (Date, Bool) -> Void) {
        original = date
        self.today = today
        self.cancel = cancel
        self.choose = choose
        _cursor = State(initialValue: date)
        _lunar = State(initialValue: lunar)
        _page = State(initialValue: page)
    }

    private func monthName(_ day: Date) -> String {
        lunar ? LunarDate(day).monthName : day.formatted(.dateTime.month(.wide).locale(countdownLocale))
    }

    private func yearName(_ year: Int) -> String { String(year) + tr("年", "") }

    @Environment(\.colorScheme) private var scheme
    private var highlight: Color {
        scheme == .dark ? Color(red: 0.68, green: 0.82, blue: 1) : Color(red: 0.14, green: 0.31, blue: 0.65)
    }
    private var ink: Color { scheme == .dark ? Color(red: 0.06, green: 0.12, blue: 0.24) : .white }
    private var weekend: Color {
        scheme == .dark ? Color(red: 1, green: 0.73, blue: 0.61) : Color(red: 0.66, green: 0.23, blue: 0.12)
    }

    var body: some View {
        let model = CountdownMonth(cursor, lunar: lunar)
        let base = min(2081, 1900 + max(0, model.year - 1900) / 20 * 20)
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Button(action: cancel) {
                    Image(systemName: "chevron.left").font(.body.bold())
                        .frame(width: 30, height: 30).background(.primary.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(tr("返回", "Back")).help(tr("返回编辑", "Back to editor"))
                if page == .years {
                    Text(String(base) + " – " + String(base + 19)).font(.title3.bold())
                } else {
                    jump(yearName(model.year), to: .years)
                    jump(monthName(cursor), to: .months)
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    arrow(-1, model: model, base: base)
                    Button(tr("今天", "Today")) {
                        cursor = today
                        page = .days
                        gridFocused = true
                    }.buttonStyle(.plain).font(.body.weight(.medium)).padding(.horizontal, 5)
                    arrow(1, model: model, base: base)
                }.background(.primary.opacity(0.065), in: Capsule())
                HStack(spacing: 0) {
                    ForEach([false, true], id: \.self) { isLunar in
                        Button {
                            lunar = isLunar
                            page = .days
                            gridFocused = true
                        } label: {
                            Text(isLunar ? tr("农历", "Lunar") : tr("公历", "Solar"))
                                .font(.body.weight(.medium)).padding(.horizontal, 12).frame(height: 27)
                                .foregroundStyle(lunar == isLunar ? ink : .primary)
                                .background(lunar == isLunar ? highlight : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(lunar == isLunar ? .isSelected : [])
                    }
                }.padding(3).background(.primary.opacity(0.075), in: Capsule())
            }.frame(height: 36)
            Group {
                switch page {
                case .days: days(model)
                case .years:
                    choices(Array(base...min(2100, base + 19)), columns: 5) { year in
                        jumpCell(String(year), selected: year == model.year) {
                            cursor = model.months(year)[0]
                            page = .months
                        }
                    }
                case .months:
                    choices(model.months(model.year), columns: 4) { month in
                        jumpCell(monthName(month), selected: month == model.start) {
                            cursor = month
                            page = .days
                        }
                    }
                }
            }.frame(maxHeight: .infinity, alignment: .top)
            footer(page == .days ? (hover ?? cursor) : original)
        }.frame(maxWidth: 580, maxHeight: 424)
        .environment(\.locale, countdownLocale)
        .onChange(of: cursor) { _ in hover = nil }
        .onChange(of: page) { _ in hover = nil }
    }

    private func footer(_ date: Date) -> some View {
        let distance = Countdown.days(to: date, from: today)
        let amount = abs(distance)
        let relative = distance == 0 ? tr("今天", "Today") : distance == 1 ? tr("明天", "Tomorrow") : distance == -1 ? tr("昨天", "Yesterday") :
            (distance > 0 ? tr("还有 \(amount) 天", "In \(amount) days") : tr("已过 \(amount) 天", "\(amount) days ago"))
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(date.formatted(.dateTime.year().month(.wide).day().weekday(.wide).locale(countdownLocale)))
                    .font(.body.bold())
                Text(tr("农历 ", "Lunar ") + LunarDate(date).fullLabel).font(.callout)
            }
            Spacer()
            if page == .days {
                Text(relative).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
            } else {
                Button(tr("返回月历", "Show days")) { cursor = original; page = .days }
                    .buttonStyle(.plain)
            }
        }.foregroundStyle(.white).padding(.horizontal, 16).frame(height: 60)
        .background(CountdownLandscape(anniversary: false))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func label(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale)) + "  ·  " + LunarDate(date).fullLabel
    }

    private func jump(_ text: String, to target: Page) -> some View {
        Button { page = page == target ? .days : target } label: {
            HStack(spacing: 5) {
                Text(text).font(.title3.bold())
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(height: 30).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func arrow(_ step: Int, model: CountdownMonth, base: Int) -> some View {
        let next: Date
        let valid: Bool
        let title: String
        if page == .days {
            next = model.adjacent(step)
            valid = (1900...2100).contains(Countdown.solar.component(.year, from: cal.dateInterval(of: .year, for: next)!.start))
            title = step < 0 ? tr("上个月", "Previous month") : tr("下个月", "Next month")
        } else {
            let pageYear = base == 2081 && step < 0 ? 2080 : base + step * 20
            let year = page == .years ? pageYear : model.year + step
            valid = (1900...2100).contains(year)
            next = valid ? model.months(year)[0] : cursor
            title = page == .years ? (step < 0 ? tr("上一页", "Previous page") : tr("下一页", "Next page"))
                : (step < 0 ? tr("上一年", "Previous year") : tr("下一年", "Next year"))
        }
        return Button {
            cursor = page == .days ? cal.date(byAdding: .month, value: step, to: cursor)! : next
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right").font(.body.weight(.medium)).frame(width: 31, height: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!valid).accessibilityLabel(title).help(title)
    }

    private func choices<T: Hashable, Cell: View>(_ values: [T], columns: Int, @ViewBuilder cell: @escaping (T) -> Cell) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 8) {
            ForEach(values, id: \.self, content: cell)
        }.padding(.top, 8)
    }

    private func jumpCell(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.body.weight(.medium)).frame(maxWidth: .infinity).frame(height: 50)
                .foregroundStyle(selected ? ink : .primary)
                .background(selected ? highlight : .primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }

    private func days(_ model: CountdownMonth) -> some View {
        let weekdays = tr("一 二 三 四 五 六 日", "Mon Tue Wed Thu Fri Sat Sun").split(separator: " ")
        let rows = (model.days.lastIndex(where: model.contains) ?? 41) / 7 + 1
        let height = floor(282 / CGFloat(rows)) - 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(0..<7, id: \.self) { index in
                Text(String(weekdays[index])).font(.callout.weight(.semibold))
                    .foregroundStyle(index >= 5 ? weekend : .secondary)
                    .frame(maxWidth: .infinity).frame(height: 22)
            }
            ForEach(model.days.prefix(rows * 7), id: \.self) { day in
                let inside = model.contains(day)
                let valid = inside || (1900...2100).contains(Countdown.solar.component(.year, from: cal.dateInterval(of: .year, for: day)!.start))
                dayCell(day, inside: inside, height: height).disabled(!valid)
            }
        }
        .onAppear { gridFocused = true }
        .onMoveCommand { direction in
            let step: Int
            switch direction {
            case .up: step = -7
            case .down: step = 7
            case .left: step = -1
            case .right: step = 1
            default: return
            }
            if let next = cal.date(byAdding: .day, value: step, to: cursor),
               (1900...2100).contains(CountdownMonth(next, lunar: lunar).year) { cursor = next }
        }
    }

    private func dayCell(_ date: Date, inside: Bool, height: CGFloat) -> some View {
        let selected = cal.isDate(cursor, inSameDayAs: date)
        let isToday = cal.isDate(today, inSameDayAs: date)
        let isWeekend = [1, 7].contains(cal.component(.weekday, from: date))
        let solar = String(Countdown.solar.component(.day, from: date))
        let other = LunarDate(date)
        let secondary = lunar ? date.formatted(.dateTime.month(.defaultDigits).day().locale(countdownLocale)) : other.shortLabel
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let fill = selected ? highlight : hover == date ? highlight.opacity(0.2) :
            (inside ? Color.primary.opacity(isWeekend ? 0.07 : 0.035) : Color.clear)
        let cell = Button { choose(date, lunar) } label: {
            VStack(spacing: 1) {
                Text(lunar ? other.dayName : solar).font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? ink : inside && isWeekend ? weekend : .primary)
                Text(secondary).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selected ? ink : .primary.opacity(0.72))
            }.frame(maxWidth: .infinity).frame(height: height)
            .opacity(inside || hover == date ? 1 : 0.56)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(isToday && !selected ? highlight : .clear, lineWidth: 1.5))
            .overlay(alignment: .topTrailing) {
                if isToday { Circle().fill(selected ? ink : highlight).frame(width: 5, height: 5).padding(6) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .onHover { inside in
            if inside { hover = date } else if hover == date { hover = nil }
        }
        .accessibilityLabel((isToday ? tr("今天 ", "Today ") : "") + label(date))
        .accessibilityAddTraits(selected ? .isSelected : [])
        return Group {
            if selected {
                cell.focusable().focused($gridFocused).keyboardShortcut(.defaultAction)
                    .onAppear { gridFocused = true }
            } else { cell }
        }
    }
}

// A decorative horizon keeps text on the darker sky at both edges.
private struct CountdownLandscape: View {
    let anniversary: Bool
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let sky = anniversary
                ? [Color(red: 0.32, green: 0.16, blue: 0.31), Color(red: 0.59, green: 0.29, blue: 0.35)]
                : [Color(red: 0.10, green: 0.17, blue: 0.34), Color(red: 0.23, green: 0.34, blue: 0.59)]
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: sky), startPoint: .zero, endPoint: CGPoint(x: w * 0.5, y: h)))
            let sun = CGPoint(x: w * 0.59, y: h * 0.57)
            let gold = Color(red: 1, green: 0.83, blue: 0.62)
            context.fill(Path(ellipseIn: CGRect(x: sun.x - 85, y: sun.y - 85, width: 170, height: 170)),
                         with: .radialGradient(Gradient(colors: [gold.opacity(0.52), .clear]), center: sun, startRadius: 0, endRadius: 85))
            context.fill(Path(ellipseIn: CGRect(x: sun.x - 14, y: sun.y - 14, width: 28, height: 28)), with: .color(gold))
            for i in 1...23 {
                let radius: CGFloat = i % 4 == 0 ? 1.8 : 1
                context.fill(Path(ellipseIn: CGRect(x: CGFloat(i * 73 % 97) / 97 * w, y: CGFloat(i * 13 % 33) + 4, width: radius, height: radius)), with: .color(.white.opacity(0.52)))
            }
            for layer in 0...2 {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: h))
                for i in 0...80 {
                    let x = CGFloat(i) / 80
                    let wave = sin(x * 13 + CGFloat(layer) * 2) * 0.09 + cos(x * 36) * 0.035
                    ridge.addLine(to: CGPoint(x: x * w, y: h * (0.65 + CGFloat(layer) * 0.12 + wave)))
                }
                ridge.addLine(to: CGPoint(x: w, y: h))
                context.fill(ridge, with: .color(sky[0].opacity(0.44 + Double(layer) * 0.22)))
            }
        }.accessibilityHidden(true)
    }
}

@MainActor private extension Countdown {
    var customBackground: Bool { photo != nil || theme != nil }

    func displayName(at target: Date?) -> String {
        let prefix = icon.map { $0 + " " } ?? ""
        if let target, let age = age(at: target), age > 0 {
            return prefix + name + tr(" · 满 \(age) 岁", " · Turns \(age)")
        }
        return prefix + name
    }

    func caption(_ target: Date, today: Date) -> String {
        let dateText = target.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: countdownLocale))
        if let days = milestoneDays { return tr("满 \(days) 天", "Day \(days)") + " · " + dateText }
        if mode == .since, target <= today {
            let n = nextThousand(from: today)
            let left = n - Countdown.days(to: today, from: target)
            return left == 0 ? tr("今天满 \(n) 天", "Day \(n) today") :
                tr("距 \(n) 天还有 \(left) 天", "\(left)d until day \(n)")
        }
        return (lunar ? LunarDate(target).fullLabel + " · " : "") + dateText
    }
}

private enum CardPalette: String, CaseIterable {
    case ocean, dusk, peach, jade, iris, slate
    var colors: [Color] {
        let values: [Int]
        switch self {
        case .ocean: values = [0x14628B, 0x26346D]
        case .dusk: values = [0xAD4065, 0x552C62]
        case .peach: values = [0xB4542B, 0x77303B]
        case .jade: values = [0x167464, 0x173949]
        case .iris: values = [0x7452BE, 0x373274]
        case .slate: values = [0x526175, 0x202632]
        }
        return values.map { Color(red: Double($0 >> 16)/255, green: Double(($0 >> 8) & 255)/255, blue: Double($0 & 255)/255) }
    }
    @MainActor var title: String {
        switch self {
        case .ocean: return tr("海蓝", "Ocean")
        case .dusk: return tr("晚霞", "Dusk")
        case .peach: return tr("琥珀", "Amber")
        case .jade: return tr("松绿", "Jade")
        case .iris: return tr("鸢尾", "Iris")
        case .slate: return tr("岩灰", "Slate")
        }
    }
}

private struct CardBackdrop: View {
    let item: Countdown
    let fallback: Color
    var body: some View {
        GeometryReader { proxy in
            if let data = item.photo, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                    .overlay(.black.opacity(0.49))
            } else {
                let palette = item.theme.flatMap(CardPalette.init(rawValue:))
                LinearGradient(colors: palette?.colors ?? [fallback.opacity(0.18), fallback.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 15))
    }
}

struct CountdownRotation: View {
    @ObservedObject var tool: CountdownTool
    let close: () -> Void
    @State private var selection: Set<UUID> = []
    @State private var interval = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("菜单栏轮播", "Menu bar rotation")).font(.title2.bold())
            Picker(tr("切换间隔", "Interval"), selection: $interval) {
                Text(tr("关闭", "Off")).tag(0)
                ForEach([5, 15, 30, 60], id: \.self) { n in Text(tr("\(n) 秒", "\(n)s")).tag(n) }
            }.pickerStyle(.segmented)
            Text(tr("至少选两项，从最近的日期开始轮播。关闭后恢复原来的固定项。", "Choose two or more dates. Nearest first. Turn off to restore the pin."))
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(tool.list.items) { item in
                        let target = item.target(from: tool.today)
                        HStack {
                            Toggle(item.displayName(at: target), isOn: Binding(get: { selection.contains(item.id) }, set: { on in
                                if on { selection.insert(item.id) } else { selection.remove(item.id) }
                            })).toggleStyle(.checkbox).lineLimit(1)
                            Spacer()
                            if let target {
                                Text(target.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: countdownLocale))).foregroundStyle(.secondary)
                            }
                        }.frame(height: 40)
                        Divider()
                    }
                }.padding(.horizontal, 14)
            }.background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Text(tr("已选 \(selection.count) 项", "\(selection.count) selected")).foregroundStyle(.secondary)
                Spacer()
                Button(tr("取消", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(tr("保存", "Save")) {
                    tool.change { $0.rotationIDs = selection; $0.rotationSeconds = interval == 0 ? nil : interval }
                    close()
                }.disabled(interval != 0 && selection.count < 2).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.onAppear {
            selection = tool.list.rotationIDs ?? Set(tool.list.items.map(\.id))
            interval = tool.list.rotationSeconds ?? 0
        }
    }
}

private struct CountdownAppearance: View {
    @Binding var item: Countdown
    let choose: () throws -> Data?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("渐变背景", "Gradient")).font(.headline)
            HStack(spacing: 12) {
                Button(tr("默认", "Default")) { item.theme = nil; item.photo = nil }
                ForEach(CardPalette.allCases, id: \.rawValue) { palette in
                    Button { item.theme = palette.rawValue; item.photo = nil } label: {
                        RoundedRectangle(cornerRadius: 10).fill(LinearGradient(colors: palette.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 46, height: 34)
                            .overlay { if item.theme == palette.rawValue && item.photo == nil { Image(systemName: "checkmark").bold().foregroundStyle(.white) } }
                    }.buttonStyle(.plain).help(palette.title).accessibilityLabel(palette.title)
                }
            }
            HStack {
                Button { do { if let data = try choose() { item.photo = data } } catch { failed = true } } label: {
                    Label(tr("选择照片", "Choose photo"), systemImage: "photo")
                }.alert(tr("无法读取图片", "Could not load photo"), isPresented: $failed) {}
                if item.photo != nil { Button(tr("移除照片", "Remove photo")) { item.photo = nil } }
                Text(tr("仅在本机保留缩略图", "Only a thumbnail is stored locally")).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text(tr("图标", "Icon")).font(.headline)
                TextField(tr("表情", "Emoji"), text: Binding(get: { item.icon ?? "" }, set: { value in
                    item.icon = value.first.map(String.init)
                })).frame(width: 60)
                Button(tr("清除", "Clear")) { item.icon = nil }
            }
            HStack {
                ForEach(["🎂","❤️","🏆","🌙","🎉","✈️","🌸","⭐️","🏡","🎓"], id: \.self) { icon in
                    Button(icon) { item.icon = icon }.buttonStyle(.plain).font(.title2)
                        .frame(width: 32, height: 30).background(.primary.opacity(item.icon == icon ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
}
