import SwiftUI
import AppKit

private struct CardFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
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

@MainActor
final class CountdownTool: NSObject, ObservableObject, NSPopoverDelegate {
    let button = StatusSegment()
    private let popover = NSPopover()
    private let defaults: UserDefaults
    private static let key = "countdown.list.v1"
    @Published private(set) var today = Date()
    @Published private(set) var list: CountdownList
    private var observers: [Any] = []

    init(defaults: UserDefaults = .standard) {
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

    func stop() {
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
        today = Date()
        guard let item = list.pinned, let target = item.target(from: today) else {
            button.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil)
            button.toolTip = tr("倒计时与纪念日", "Countdowns & anniversaries")
            button.segmentWidth = 28
            return
        }
        let days = Countdown.days(to: target, from: today)
        let value = days == 0 ? tr("今天", "Today") : (days < 0 ? "+" : "−") + String(abs(days)) + tr("天", "d")
        let name = item.name.count > 6 ? String(item.name.prefix(6)) + "…" : item.name
        button.image = nil
        button.attributedTitle = NSAttributedString(string: name + " " + value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black
        ])
        button.toolTip = item.name + " · " + value
        button.segmentWidth = ceil(button.attributedTitle.size().width) + 12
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
        update()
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
    @State private var editing: Countdown?
    @State private var selected: Date?
    @State private var organizing = false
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
            if let editing {
                CountdownEditor(tool: tool, draft: editing) { self.editing = nil }
            } else if organizing {
                CountdownOrganizer(tool: tool, edit: { editing = $0 }, done: {
                    organizing = false
                    selected = nil
                })
            } else {
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        Text(tr("倒计时与纪念日", "Countdowns")).font(.title2.bold())
                        Spacer()
                        Picker("", selection: Binding(get: { selected != nil }, set: { selected = $0 ? tool.today : nil })) {
                            Text(tr("全部", "All")).tag(false)
                            Text(tr("月历", "Month")).tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 132)
                        if !tool.list.items.isEmpty {
                            Button { organizing = true } label: {
                                Label(tr("编辑排序", "Organize"), systemImage: "arrow.up.arrow.down")
                            }.help(tr("编辑与排序", "Edit & reorder"))
                        }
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
        let color: Color = item.mode == .since ? .purple : item.lunar ? .orange : .blue
        return ZStack(alignment: .top) {
            Group {
                VStack(spacing: 6) {
                    Text(item.name).font(.headline).lineLimit(1).padding(.horizontal, 32)
                    if let days, let target {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if days != 0 { Text(days > 0 ? tr("还有", "In") : tr("已过", "Past")).font(.caption) }
                            Text(days == 0 ? tr("今天", "Today") : String(abs(days)))
                                .font(.system(size: 38, weight: .semibold, design: .rounded)).foregroundStyle(color)
                            if days != 0 { Text(tr("天", abs(days) == 1 ? "day" : "days")).font(.caption) }
                        }
                        Text((item.lunar ? LunarDate(target).fullLabel + " · " : "") + target.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: countdownLocale)))
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text(tr("暂无匹配日期", "No matching date")) }
                }.frame(maxWidth: .infinity).frame(height: height)
                .background(LinearGradient(colors: [color.opacity(0.18), color.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15))
                .contentShape(Rectangle())
            }.onTapGesture { editing = item }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { editing = item }
            .help(tr("点击编辑，拖动排序", "Click to edit, drag to reorder"))
            HStack {
                Button { tool.change { $0.pinnedID = pinned ? nil : item.id } } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").frame(width: 24, height: 24).foregroundStyle(pinned ? color : .secondary)
                }.help(pinned ? tr("取消固定", "Unpin") : tr("固定到菜单栏", "Pin to menu bar"))
                Spacer()
                Button { selected = target ?? item.date } label: {
                    Image(systemName: "calendar").frame(width: 24, height: 24)
                }.help(tr("在月历中查看", "Show in month")).accessibilityLabel(tr("在月历中查看", "Show in month"))
            }.padding(12)
        }.buttonStyle(.plain)
    }

    private func grid(columns: Int, height: CGFloat, scroll: Bool) -> some View {
        let gap = CountdownLayout.gap
        let source = drag.flatMap { hit($0.startLocation) }
        let destination = drag.flatMap { hit($0.location) }
        return ScrollView(.vertical, showsIndicators: scroll) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: gap) {
                ForEach(tool.list.items) { item in
                    card(item, height: height)
                        .opacity(source == item.id ? 0.84 : 1)
                        .offset(source == item.id ? drag?.translation ?? .zero : .zero)
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: CardFrames.self, value: [item.id: geometry.frame(in: .named("cards"))])
                        })
                        .overlay {
                            if destination == item.id && source != item.id {
                                RoundedRectangle(cornerRadius: 15).strokeBorder(Color.accentColor, lineWidth: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .zIndex(source == item.id ? 1 : 0)
                }
            }
            .coordinateSpace(name: "cards")
            .onPreferenceChange(CardFrames.self) { frames = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("cards"))
                .updating($drag) { value, state, _ in state = value }
                .onEnded { value in
                    guard let from = hit(value.startLocation), let to = hit(value.location), from != to else { return }
                    tool.change { $0.move(from, onto: to) }
                })
        }.scrollDisabled(!scroll)
    }

    private func hit(_ point: CGPoint) -> UUID? {
        frames.first { $0.value.insetBy(dx: -5, dy: -5).contains(point) }?.key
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
struct CountdownOrganizer: View {
    @ObservedObject var tool: CountdownTool
    let edit: (Countdown) -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(tr("编辑与排序", "Edit & reorder")).font(.title2.bold())
                Spacer()
                Menu {
                    Button(tr("最近的日期优先", "Nearest first")) { sort(.nearest) }
                    Button(tr("日期从早到晚", "Earliest first")) { sort(.date) }
                    Button(tr("按名称", "By name")) { sort(.name) }
                } label: {
                    Label(tr("快速排序", "Sort by"), systemImage: "arrow.up.arrow.down")
                }.fixedSize()
                Button(tr("完成", "Done"), action: done).buttonStyle(.borderedProminent).keyboardShortcut(.cancelAction)
            }
            List {
                ForEach(tool.list.items) { item in
                    row(item).listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                }.onMove { offsets, target in
                    tool.change { $0.items.move(fromOffsets: offsets, toOffset: target) }
                }
            }.listStyle(.plain).scrollContentBackground(.hidden)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Image(systemName: "line.3.horizontal").accessibilityHidden(true)
                Text(tr("拖动行或使用箭头调整顺序，自动保存", "Drag rows or use arrows to reorder. Changes save automatically."))
                Spacer()
            }.font(.callout).foregroundStyle(.secondary)
        }
    }

    private func sort(_ order: CountdownList.Order) {
        tool.change { $0.sort(by: order, today: tool.today) }
    }

    private func row(_ item: Countdown) -> some View {
        let target = item.target(from: tool.today) ?? item.date
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.name).font(.headline).lineLimit(1)
                    if tool.list.pinnedID == item.id {
                        Image(systemName: "pin.fill").foregroundStyle(.tint).accessibilityLabel(tr("已固定", "Pinned"))
                    }
                }
                Text(target.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale))
                     + (item.lunar ? " · " + LunarDate(target).fullLabel : ""))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(tr("编辑", "Edit")) { edit(item) }.buttonStyle(.bordered)
            moveButton(item, step: -1)
            moveButton(item, step: 1)
        }.frame(height: 50).contentShape(Rectangle())
    }

    private func moveButton(_ item: Countdown, step: Int) -> some View {
        let up = step < 0
        let title = up ? tr("上移", "Move up") : tr("下移", "Move down")
        return Button { tool.change { $0.move(item.id, step: step) } } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down").frame(width: 25, height: 22)
        }.buttonStyle(.bordered)
        .disabled(item.id == (up ? tool.list.items.first?.id : tool.list.items.last?.id))
        .help(title).accessibilityLabel(title + " " + item.name)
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
    @FocusState private var focused: Bool

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.body.weight(.medium)).frame(width: 74, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }.frame(height: 46)
    }

    private func preview(_ name: String) -> some View {
        let next = draft.target(from: tool.today)
        let day = next ?? draft.date
        let date = day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text(name.isEmpty ? tr("新的日子", "New event") : name)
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
        .foregroundStyle(.white).padding(.horizontal, 20).frame(height: 92)
        .background(CountdownLandscape(anniversary: draft.mode == .since))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let existing = tool.list.items.contains { $0.id == draft.id }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if picking {
            CountdownDatePicker(date: draft.date, lunar: draft.lunar, today: tool.today, cancel: { picking = false }) { date, lunar in
                draft.date = date
                draft.lunar = lunar
                picking = false
            }
        } else {
            form(existing: existing, name: name)
        }
    }

    private func form(existing: Bool, name: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing ? tr("编辑日期", "Edit date") : tr("添加日期", "Add date")).font(.title2.bold())
            preview(name)
            VStack(spacing: 0) {
                field(tr("名称", "Name")) {
                    TextField(tr("名称", "Name"), text: $draft.name, prompt: Text(tr("例如：春节、结婚纪念日", "Birthday, anniversary…")))
                        .textFieldStyle(.roundedBorder).focused($focused)
                }
                Divider()
                field(tr("类型", "Type")) {
                    Picker(tr("类型", "Type"), selection: $draft.mode) {
                        Text(tr("倒计时", "Countdown")).tag(Countdown.Mode.once)
                        Text(tr("每年重复", "Yearly")).tag(Countdown.Mode.yearly)
                        Text(tr("纪念日", "Days since")).tag(Countdown.Mode.since)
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
                field(tr("日期", "Date")) {
                    Button { focused = false; picking = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar").foregroundStyle(Color.accentColor)
                            Text(draft.date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale)))
                            Text(LunarDate(draft.date).fullLabel).foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }.padding(.horizontal, 10).frame(height: 32)
                        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(tr("选择日期", "Choose date"))
                }
                Divider()
                HStack {
                    Label(tr("固定到菜单栏", "Pin to menu bar"), systemImage: "pin")
                    Spacer()
                    if pinned, let previous = tool.list.pinned, previous.id != draft.id {
                        Text(tr("将替换「\(previous.name)」", "Replaces \(previous.name)")).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Toggle(tr("固定到菜单栏", "Pin to menu bar"), isOn: $pinned).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }.frame(height: 46)
            }
            .padding(.horizontal, 16)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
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
                }.buttonStyle(.borderedProminent).disabled(name.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.frame(maxWidth: 580).onAppear {
            guard !initialized else { return }
            initialized = true
            pinned = tool.list.pinnedID == draft.id
            focused = true
        }
    }

    private var hint: String {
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
