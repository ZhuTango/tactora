import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ProxyRulesPage: View {
    @ObservedObject var model: ProxyModel
    @State private var editing: ProxyRuleDraft?
    @State private var source = ProxyProfile.Inspection()
    @State private var tab = 0
    @State private var text = ""
    @State private var query = ""
    @State private var probe = ProxyRuleProbe()
    @State private var hit: ProxyRuleProbe.Hit?
    @State private var showText = false
    @State private var textProfile: UUID?

    private var rules: [String] { model.library.current?.rules ?? [] }

    var body: some View {
        VStack(spacing: 12) {
            if let entry = model.library.current {
                HStack {
                    Picker("", selection: $tab) {
                        Text(proxyText("优先规则", "Priority")).tag(0)
                        Text(proxyText("配置规则", "Profile")).tag(1)
                        Text(proxyText("命中预览", "Preview")).tag(2)
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 335)
                    Spacer()
                    if tab == 0 {
                        Button("YAML") {
                            textProfile = entry.id
                            text = ProxyProfile.priorityYAML(rules)
                            showText = true
                        }
                        Button { editing = ProxyRuleDraft(profile: entry.id) } label: {
                            Label(proxyText("新规则", "New Rule"), systemImage: "plus")
                        }.buttonStyle(.borderedProminent)
                    }
                }
                Group {
                    if tab == 0 { priority }
                    else if tab == 1 { inherited }
                    else { preview }
                }
                .task(id: entry.id) { await inspect(entry) }
                .onChange(of: entry.updated) { _ in Task { await inspect(entry) } }
                .onChange(of: entry.overrideYAML) { _ in Task { await inspect(entry) } }
                .onChange(of: rules) { _ in hit = nil }
            } else {
                Button(proxyText("请先导入配置", "Import a profile first")) { model.page = 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.disabled(model.busy)
        .sheet(item: $editing) { draft in
            ProxyRuleEditor(model: model, draft: draft, groups: source.groups, ruleProviders: source.ruleProviders)
        }
        .sheet(isPresented: $showText) {
            VStack(alignment: .leading, spacing: 12) {
                Text(proxyText("编辑优先规则", "Edit Priority Rules")).font(.headline)
                Text(proxyText("可粘贴 rules 列表，或每行一条规则。留空可清除优先规则。",
                               "Paste a YAML rules list or one rule per line. Clear the text to remove all priority rules."))
                    .font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $text).font(.system(.body, design: .monospaced)).border(Color.secondary.opacity(0.2))
                if let error = model.error { Text(error).foregroundStyle(.orange) }
                HStack {
                    Spacer()
                    Button(proxyText("取消", "Cancel")) { showText = false }.keyboardShortcut(.cancelAction)
                    Button(proxyText("验证并应用", "Validate and Apply")) {
                        model.run {
                            guard textProfile == model.library.selected else {
                                throw ProxyProblem(proxyText("已切换配置，请重新打开编辑器。", "Profile changed. Reopen the editor."))
                            }
                            try await model.engine.changeRules(ProxyProfile.priorityRules(text))
                            showText = false
                        }
                    }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 525, height: 375).disabled(model.busy)
        }
    }

    private func inspect(_ entry: ProxyEntry) async {
        let result = await Task.detached(priority: .utility) { try? ProxyProfile.inspect(entry) }.value
        guard !Task.isCancelled, model.library.selected == entry.id else { return }
        source = result ?? ProxyProfile.Inspection()
        hit = nil
    }

    private var priority: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(proxyText("从上到下匹配，优先于订阅。拖动可排序，修改后自动验证并生效。",
                           "Checked before the profile, top to bottom. Drag to reorder. Changes are validated and applied."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if rules.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch").font(.title).foregroundStyle(Color.accentColor)
                    Text(proxyText("尚未添加优先规则", "No priority rules yet")).font(.headline)
                    Text(proxyText("当前使用配置中的 \(source.rules.count) 条规则。", "Using \(source.rules.count) profile rules."))
                        .foregroundStyle(.secondary)
                    Button(proxyText("浏览配置规则", "Browse Profile Rules")) { tab = 1 }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(rules.enumerated()), id: \.offset) { index, line in
                        HStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                            Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(line).lineLimit(1).truncationMode(.middle).help(line)
                            Spacer()
                            Button { if let id = model.library.selected { editing = ProxyRuleDraft(profile: id, line: line, index: index) } } label: { Image(systemName: "pencil") }
                            Button {
                                var updated = rules
                                updated.remove(at: index)
                                model.run { try await model.engine.changeRules(updated) }
                            } label: { Image(systemName: "trash") }
                        }.buttonStyle(.borderless).padding(.vertical, 5)
                    }.onMove { indices, destination in
                        var updated = rules
                        updated.move(fromOffsets: indices, toOffset: destination)
                        model.run { try await model.engine.changeRules(updated) }
                    }
                }.scrollContentBackground(.hidden).listStyle(.plain)
            }
        }.profileCard()
    }

    private var inherited: some View {
        let rows = query.isEmpty ? source.rules : source.rules.filter { $0.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(proxyText("搜索域名、应用或目标", "Filter domain, app or policy"), text: $query)
                    .textFieldStyle(.roundedBorder)
                Text("\(rows.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, line in
                        HStack {
                            Text("\(index + 1)").foregroundStyle(.secondary).font(.caption.monospacedDigit()).frame(width: 45, alignment: .trailing)
                            Text(line).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(line)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.profileCard()
    }

    private var preview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(proxyText("模拟连接", "Simulate a connection")).font(.headline)
                HStack {
                    TextField(proxyText("域名", "Domain"), text: $probe.host)
                    TextField(proxyText("目标 IP", "Destination IP"), text: $probe.ip)
                }
                HStack {
                    TextField(proxyText("进程名称", "Process name"), text: $probe.process)
                    TextField(proxyText("目标端口", "Destination port"), text: $probe.port)
                    Button(proxyText("预览", "Preview")) { hit = probe.firstHit(in: rules + source.rules) }
                        .buttonStyle(.borderedProminent)
                }
                Text(proxyText("仅在本地按规则模式匹配填写的字段，不解析域名。地理位置、外部规则集等按实际连接判定。",
                               "Local rule-mode preview for the supplied fields only. No DNS lookup. Geographic and provider rules require a real connection."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let hit {
                    Divider()
                    Text(hit.rule ?? proxyText("没有匹配项", "No local match")).font(.headline).textSelection(.enabled)
                    if hit.uncertain {
                        Text(proxyText("前面存在无法离线判断的规则，实际结果可能不同。", "Earlier rules could not be evaluated offline. The live route may differ."))
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.textFieldStyle(.roundedBorder).profileCard()
        }
    }
}

private struct ProxyRuleDraft: Identifiable {
    let id = UUID()
    let profile: UUID
    var index: Int?
    var original: String?
    var kind = "DOMAIN-SUFFIX"
    var value = ""
    var policy = "DIRECT"
    var noResolve = false

    init(profile: UUID) { self.profile = profile }
    init(profile: UUID, line: String, index: Int) {
        self.profile = profile
        original = line
        self.index = index
        let parts = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return }
        kind = parts[0]
        if parts.count >= 3 { value = parts[1]; policy = parts[2] } else { policy = parts[1] }
        noResolve = parts.last == "no-resolve"
    }
    var line: String {
        let parts = kind == "MATCH" ? [kind, policy] : [kind, value, policy]
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ",") + (noResolve ? ",no-resolve" : "")
    }
}

@MainActor
private struct ProxyRuleEditor: View {
    @ObservedObject var model: ProxyModel
    @State var draft: ProxyRuleDraft
    let groups: [String]
    let ruleProviders: [String]
    @Environment(\.dismiss) private var dismiss
    private var kinds: [(String,String)] { [
        ("DOMAIN-SUFFIX",proxyText("域名后缀", "Domain suffix")), ("DOMAIN",proxyText("完整域名", "Domain")),
        ("DOMAIN-KEYWORD",proxyText("域名关键词", "Domain keyword")), ("PROCESS-NAME",proxyText("应用进程", "Application")),
        ("IP-CIDR","IPv4 / CIDR"), ("IP-CIDR6","IPv6 / CIDR"), ("DST-PORT",proxyText("目标端口", "Destination port")),
        ("GEOIP","GEOIP"), ("GEOSITE","GEOSITE"), ("RULE-SET", proxyText("规则集", "Rule set")), ("MATCH",proxyText("全部流量", "All traffic"))
    ] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(proxyText("优先规则", "Priority Rule")).font(.title3.bold())
            Picker(proxyText("匹配方式", "Match by"), selection: $draft.kind) {
                ForEach(kinds, id: \.0) { item in Text(item.1).tag(item.0) }
                if !kinds.contains(where: { $0.0 == draft.kind }) { Text(draft.kind).tag(draft.kind) }
            }.onChange(of: draft.kind) { _ in draft.value = ""; draft.noResolve = false }
            if draft.kind != "MATCH" {
                HStack {
                    TextField(draft.kind, text: $draft.value)
                    if draft.kind == "RULE-SET" && !ruleProviders.isEmpty {
                        Menu(proxyText("选择规则集", "Choose Rule Set")) {
                            ForEach(ruleProviders, id: \.self) { item in Button(item) { draft.value = item } }
                        }.fixedSize()
                    }
                    if draft.kind == "PROCESS-NAME" {
                        Menu(proxyText("选择应用", "Choose App")) {
                            Button(proxyText("从磁盘选择…", "Choose from Disk…")) { chooseApplication() }
                            Divider()
                            ForEach(apps, id: \.self) { app in Button(app) { draft.value = app } }
                        }.fixedSize()
                    }
                }
            }
            if draft.kind == "RULE-SET" && ruleProviders.isEmpty {
                Text(proxyText("请先在当前配置的 YAML 或持久覆写中添加 rule-providers。",
                               "Add rule-providers in this profile’s YAML or persistent overrides first."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if ["GEOIP", "IP-CIDR", "IP-CIDR6", "RULE-SET"].contains(draft.kind) {
                Toggle(proxyText("不触发 DNS 解析", "Do not resolve DNS"), isOn: $draft.noResolve)
            }
            HStack {
                TextField(proxyText("目标组或策略", "Target policy"), text: $draft.policy)
                Menu(proxyText("选择目标", "Choose Policy")) {
                    ForEach(["DIRECT", "REJECT"] + groups, id: \.self) { group in
                        Button(group) { draft.policy = group }
                    }
                }.fixedSize()
            }
            Text(draft.line).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            if let error = model.error { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(proxyText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(proxyText("验证并应用", "Validate and Apply")) {
                    model.run {
                        let changed = ProxyProblem(proxyText("配置或规则已变化，请重新打开编辑器。", "Profile or rule changed. Reopen the editor."))
                        guard model.library.selected == draft.profile else { throw changed }
                        var lines = model.library.current?.rules ?? []
                        if let index = draft.index {
                            guard lines.indices.contains(index), lines[index] == draft.original else { throw changed }
                            lines[index] = draft.line
                        } else { lines.append(draft.line) }
                        try await model.engine.changeRules(lines)
                        dismiss()
                    }
                }.keyboardShortcut(.defaultAction).disabled(draft.policy.isEmpty || (draft.kind != "MATCH" && draft.value.isEmpty))
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 485).disabled(model.busy)
    }

    private var apps: [String] {
        Array(Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { $0.executableURL?.lastPathComponent })).sorted()
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let executable = Bundle(url: url)?.executableURL {
            draft.value = executable.lastPathComponent
        }
    }
}
