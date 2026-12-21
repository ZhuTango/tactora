import SwiftUI

struct ProxyNodeFilter: Equatable {
    enum Order: String { case original, delay, name }
    var query = ""
    var order = Order.original
    var starred = false
    var available = false

    func visible(_ group: ProxyGroup, types: [String: String], delays: [String: Int], favorites: Set<String>) -> [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entireGroup = term.isEmpty || group.name.localizedCaseInsensitiveContains(term)
        var seen = Set<String>()
        let names = group.nodes.filter { name in
            (!starred || favorites.contains(name)) && (!available || (delays[name] ?? 1) > 0)
            && (entireGroup || name.localizedCaseInsensitiveContains(term) || types[name]?.localizedCaseInsensitiveContains(term) == true)
            && seen.insert(name).inserted
        }
        if order == .original && favorites.isEmpty { return names }
        func rank(_ name: String) -> Int {
            guard let delay = delays[name] else { return Int.max - 1 }
            return delay > 0 ? delay : Int.max
        }
        return names.sorted { lhs, rhs in
            if favorites.contains(lhs) != favorites.contains(rhs) { return favorites.contains(lhs) }
            switch order {
            case .original: return false
            case .delay: return rank(lhs) < rank(rhs)
            case .name: return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
        }
    }
}

@MainActor struct ProxyDelayLabel: View {
    let delay: Int?
    var pending = false
    var body: some View {
        Group {
            if pending { Image(systemName: "ellipsis").accessibilityLabel(proxyText("测速中", "Testing")) }
            else if let delay {
                if delay > 0 {
                    Text("\(delay) ms").foregroundStyle(delay < 200 ? Color.primary : .orange)
                } else { Text(proxyText("超时", "Timeout")).foregroundStyle(.red) }
            } else { Text("—").foregroundStyle(.secondary) }
        }.font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit().fixedSize()
    }
}

@MainActor struct ProxyNodesPage: View {
    @ObservedObject var model: ProxyModel
    @State private var filter = ProxyNodeFilter()
    @State private var details: Detail?
    private struct Detail: Identifiable { let id: String; let group: String }
    private var types: [String: String] { model.snapshot?.nodeTypes ?? [:] }
    private var groups: [ProxyGroup] {
        guard let snapshot = model.snapshot else { return [] }
        var groups = snapshot.groups
        if snapshot.mode == "rule", let rule = snapshot.rules.last, rule.lowercased().hasPrefix("match → "),
           let index = groups.firstIndex(where: { $0.name == String(rule.dropFirst("match → ".count)) }), index != 0 {
            let primary = groups.remove(at: index)
            groups.insert(primary, at: 0)
        }
        return groups
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if !model.running || groups.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "network").font(.largeTitle).foregroundStyle(.secondary)
                    Text(model.running ? proxyText("没有可用的代理组", "No visible groups") :
                            proxyText("启动内核后可选择节点和测速", "Start the core to choose and test proxies"))
                    if !model.running { ProxyPowerButton(model: model) }
                    else { Button(ProxyPage.profiles.title) { model.page = 1 } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                toolbar
                if model.library.mode == "direct" {
                    Label(proxyText("直连模式下，节点选择暂不生效。", "Selections take effect when you leave Direct mode."), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if model.testing {
                    HStack {
                        ProgressView(value: Double(model.testProgress.done), total: Double(model.testProgress.total))
                        Text("\(model.testProgress.done) / \(model.testProgress.total)").font(.caption.monospacedDigit())
                        Button(proxyText("取消", "Cancel"), action: model.cancelTest)
                    }
                }
                results
            }
        }
        .sheet(item: $details) { detail in
            VStack(alignment: .leading, spacing: 16) {
                Text(detail.id).font(.title3.bold()).textSelection(.enabled)
                LabeledContent(proxyText("类型", "Type"), value: types[detail.id] ?? "—")
                LabeledContent(proxyText("代理组", "Group"), value: detail.group)
                LabeledContent(proxyText("延迟", "Latency")) { ProxyDelayLabel(delay: model.delays[detail.id], pending: model.testingNodes.contains(detail.id)) }
                LabeledContent(proxyText("全部分组", "Member of")) {
                    ScrollView { Text(groups.filter { $0.nodes.contains(detail.id) }.map(\.name).joined(separator: " · ")).textSelection(.enabled) }
                        .frame(maxHeight: 100)
                }
                HStack { Spacer(); Button(proxyText("完成", "Done")) { details = nil }.keyboardShortcut(.defaultAction) }
            }.padding(22).frame(width: 410)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(proxyText("搜索分组、节点或协议", "Group, proxy or type"), text: $filter.query).textFieldStyle(.plain)
                if !filter.query.isEmpty {
                    Button { filter.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(proxyText("清空", "Clear"))
                }
            }.padding(.horizontal, 9).frame(height: 29).modifier(ProxySurface())
            Picker(proxyText("排序", "Sort"), selection: $filter.order) {
                Text(proxyText("原序", "Original")).tag(ProxyNodeFilter.Order.original)
                Text(proxyText("延迟", "Latency")).tag(ProxyNodeFilter.Order.delay)
                Text(proxyText("名称", "Name")).tag(ProxyNodeFilter.Order.name)
            }.labelsHidden().fixedSize()
            Menu {
                Toggle(proxyText("只看收藏", "Favorites only"), isOn: $filter.starred)
                Toggle(proxyText("隐藏不可用", "Hide unavailable"), isOn: $filter.available)
                Divider()
                Button(proxyText("全部展开", "Expand all")) { model.collapsed = [] }
                Button(proxyText("全部折叠", "Collapse all")) { model.collapsed = Set(groups.map(\.name)) }
            } label: {
                Image(systemName: filter.starred || filter.available ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }.fixedSize().help(proxyText("筛选与折叠", "Filter and collapse"))
            Picker(proxyText("视图", "View"), selection: $model.tableLayout) {
                Image(systemName: "square.grid.2x2").tag(false).help(proxyText("卡片", "Cards"))
                Image(systemName: "list.bullet").tag(true).help(proxyText("表格", "Table"))
            }.labelsHidden().pickerStyle(.segmented).frame(width: 72)
            Button(action: model.testAll) {
                Label(proxyText("全部测速", "Test All"), systemImage: "bolt")
            }.disabled(model.busy || model.testing)
        }
    }

    private var results: some View {
        let searching = !filter.query.isEmpty || filter.starred
        let rows = groups.compactMap { group -> (group: ProxyGroup, names: [String])? in
            if !searching && !filter.available && model.collapsed.contains(group.name) {
                return (group, group.nodes)
            }
            let names = filter.visible(group, types: types, delays: model.delays, favorites: model.favorites)
            return names.isEmpty ? nil : (group, names)
        }
        return ScrollView {
            LazyVStack(spacing: 16) {
                if rows.isEmpty {
                    Text(proxyText("没有匹配的节点", "No matching proxies")).padding(.top, 48).foregroundStyle(.secondary)
                    Button(proxyText("重置筛选", "Reset Filters")) { filter = ProxyNodeFilter() }
                }
                ForEach(rows, id: \.group.name) { row in
                    let group = row.group
                    let expanded = searching || !model.collapsed.contains(group.name)
                    VStack(alignment: .leading, spacing: 10) {
                        header(group, count: row.names.count, expanded: expanded, searching: searching)
                        if expanded {
                            if model.tableLayout {
                                HStack {
                                    Text(proxyText("节点", "Proxy"))
                                    Spacer()
                                    Text(proxyText("协议", "Type")).frame(width: 118, alignment: .leading)
                                    Text(proxyText("延迟", "Latency")).frame(width: 78, alignment: .trailing)
                                    Color.clear.frame(width: 60, height: 1)
                                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
                            }
                            LazyVGrid(columns: [model.tableLayout ? GridItem(.flexible()) : GridItem(.adaptive(minimum: 190), spacing: 9)],
                                      spacing: model.tableLayout ? 3 : 9) {
                                ForEach(row.names, id: \.self) { name in node(name, in: group) }
                            }
                        } else { Divider() }
                    }
                }
            }.padding(1)
        }
    }

    private func header(_ group: ProxyGroup, count: Int, expanded: Bool, searching: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                if expanded { model.collapsed.insert(group.name) } else { model.collapsed.remove(group.name) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 12).opacity(searching ? 0 : 1)
                    Text(group.name).font(.headline).lineLimit(1).help(group.name)
                    Text(String(count)).font(.caption.monospacedDigit()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                    Text(group.type).font(.caption).foregroundStyle(.secondary)
                    if !group.selected.isEmpty {
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text(group.selected).foregroundStyle(Color.accentColor).lineLimit(1).help(group.selected)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(searching)
            Button { model.test(fastest: false, in: group) } label: { Image(systemName: "bolt") }
                .help(proxyText("本组测速", "Test group")).accessibilityLabel(proxyText("本组测速", "Test group"))
                .disabled(model.busy || model.testing)
            if group.selectable {
                Button(proxyText("选择最快", "Pick Fastest")) { model.test(fastest: true, in: group) }
                    .disabled(model.busy || model.testing)
            } else { Text(proxyText("自动选择", "Automatic")).foregroundStyle(.secondary).font(.caption) }
        }.frame(minHeight: 28)
    }

    private func node(_ name: String, in group: ProxyGroup) -> some View {
        let selected = name == group.selected
        let favorite = model.favorites.contains(name)
        let canTest = !ProxyModel.reserved.contains(name)
        let table = model.tableLayout
        let delay = ProxyDelayLabel(delay: model.delays[name], pending: model.testingNodes.contains(name))
        let type = Text(types[name] ?? "—").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        let info = Detail(id: name, group: group.name)
        let star = favorite ? proxyText("取消收藏", "Remove Favorite") : proxyText("收藏", "Favorite")
        let test = proxyText("测试延迟", "Test Latency")
        let shape = RoundedRectangle(cornerRadius: table ? 6 : 10, style: .continuous)
        return HStack(spacing: 4) {
            Button {
                if group.selectable { model.choose(name, in: group) } else { details = info }
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                        Text(name).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if table {
                            type.frame(width: 118, alignment: .leading)
                            delay.frame(width: 78, alignment: .trailing)
                        }
                    }
                    if !table { HStack { type; Spacer(minLength: 0); delay } }
                }.padding(.leading, 10).frame(height: table ? 34 : 62).contentShape(Rectangle())
            }.buttonStyle(.plain).help(name).disabled(model.busy)
                .accessibilityAddTraits(selected ? .isSelected : [])
            Group {
                if canTest {
                    Button { model.test(nodes: [name]) } label: { Image(systemName: "bolt").frame(width: 22, height: 26) }
                        .disabled(model.busy || model.testing).help(test).accessibilityLabel(test)
                } else if table { Color.clear.frame(width: 22, height: 1) }
                Button { model.toggleFavorite(name) } label: {
                    Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? Color.orange : .secondary)
                        .frame(width: 22, height: 26)
                }.help(star).accessibilityLabel(star)
            }.buttonStyle(.plain)
        }.padding(.trailing, 8)
        .background(selected ? Color.accentColor.opacity(0.1) : Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(table ? 0 : 0.09), lineWidth: selected ? 1.4 : 1))
        .contextMenu {
            Button(proxyText("节点详情…", "Details…")) { details = info }
            if group.selectable {
                Button(proxyText("切换到此节点", "Select")) { model.choose(name, in: group) }.disabled(selected || model.busy)
            }
            Button(star) { model.toggleFavorite(name) }
            if canTest { Button(test) { model.test(nodes: [name]) }.disabled(model.busy || model.testing) }
        }
    }
}
