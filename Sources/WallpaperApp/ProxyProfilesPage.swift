import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension View {
    func profileCard() -> some View {
        self.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ProxySurface())
    }
}

@MainActor
struct ProxyProfilesPage: View {
    @ObservedObject var model: ProxyModel
    @State private var add = false
    @State private var migrate = false
    @State private var editing: ProxyEntry?
    @State private var editTab = 0
    @State private var deleting: ProxyEntry?
    @State private var filter = ""
    private var canMigrate: Bool {
        FileManager.default.fileExists(atPath: model.vergeDirectory.appendingPathComponent("profiles.yaml").path)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button { add = true } label: { Label(proxyText("添加订阅", "Subscribe"), systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                Menu {
                    Button(proxyText("导入 YAML 文件…", "Import YAML File…")) { openFile() }
                    Button(proxyText("从 Clash Verge 迁移…", "Migrate from Clash Verge…")) { migrate = true }
                        .disabled(!canMigrate)
                } label: { Label(proxyText("导入", "Import"), systemImage: "square.and.arrow.down") }
                .fixedSize()
                Spacer()
                Toggle(proxyText("自动更新", "Auto-update"), isOn: Binding(get: { model.library.autoUpdate },
                    set: { model.options(update: $0) })).toggleStyle(.switch).controlSize(.small)
                Button { updateAll() } label: { Image(systemName: "arrow.clockwise") }
                    .help(proxyText("更新所有订阅和远程提供器", "Refresh all subscriptions and providers"))
                    .disabled(!model.library.entries.contains { $0.updatable })
            }
            if model.library.entries.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 34, weight: .light)).foregroundStyle(Color.accentColor)
                    Text(proxyText("添加第一份配置", "Add your first profile")).font(.title3.bold())
                    Text(proxyText("粘贴订阅地址，或从本机导入 Clash / Mihomo YAML。", "Paste a subscription URL or import a local Clash / Mihomo YAML file."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        Button(proxyText("选择 YAML…", "Choose YAML…")) { openFile() }
                        if canMigrate {
                            Button(proxyText("迁移 Clash Verge…", "Migrate Clash Verge…")) { migrate = true }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if model.library.entries.count > 4 {
                    TextField(proxyText("按配置名称搜索", "Filter profiles"), text: $filter).textFieldStyle(.roundedBorder)
                }
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(model.library.entries.filter { filter.isEmpty || model.library.entries.count <= 4 || $0.name.localizedCaseInsensitiveContains(filter) }) { entry in
                            card(entry)
                        }
                    }
                }
            }
        }
        .disabled(model.busy)
        .sheet(isPresented: $add) { ProxyProfileEditor(model: model, entry: nil, tab: 0) }
        .sheet(item: $editing) { ProxyProfileEditor(model: model, entry: $0, tab: editTab) }
        .alert(proxyText("从 Clash Verge 迁移", "Migrate from Clash Verge"), isPresented: $migrate) {
            Button(proxyText("仅当前配置", "Active Profile")) { model.importVerge() }
            Button(proxyText("全部配置", "All Profiles")) {
                model.run { try await model.engine.importAllVerge(model.vergeDirectory) }
            }
            Button(proxyText("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(proxyText("复制本地 YAML 与订阅地址，跳过脚本和覆写。远程提供器会通过 HTTPS 下载。HTTP 订阅更新会明文传输地址。验证后将切换到原选中项，Clash Verge 保持不变。",
                             "Copies local YAML and subscription URLs. Scripts and overrides are skipped. Remote providers download over HTTPS. HTTP updates expose the URL in transit. Switches to the selected profile after validation. Clash Verge stays unchanged."))
        }
        .alert(proxyText("删除这份配置？", "Delete this profile?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button(proxyText("删除", "Delete"), role: .destructive) { model.remove(item.id) }
            Button(proxyText("取消", "Cancel"), role: .cancel) {}
        } message: { item in Text(item.name) }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yaml, .json]
        panel.message = proxyText("导入后会验证配置，并下载其中引用的 HTTPS 节点和规则集。", "Imports and validates your profile and downloads linked HTTPS providers.")
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let file = panel.url { model.importFile(file) }
    }

    private func updateAll() {
        let entries = model.library.entries.filter(\.updatable)
        model.run {
            var failed = 0
            for item in entries {
                try Task.checkCancellation()
                do { try await model.engine.refresh(item.id) }
                catch { failed += 1 }
            }
            if failed > 0 {
                throw ProxyProblem(proxyText("\(failed) 份配置未更新，保留其上一版。", "\(failed) updates failed. Their previous profiles were kept."))
            }
        }
    }

    private func card(_ entry: ProxyEntry) -> some View {
        let active = entry.id == model.library.selected
        let enabled = model.library.autoUpdate && (entry.updateHours ?? 12) > 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(active ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 8) {
                        Text(entry.address == nil ? proxyText("本地", "Local") : proxyText("订阅", "Subscription"))
                        if let count = entry.nodeCount { Text(proxyText("\(count) 个节点", "\(count) nodes")) }
                        Text(entry.updated.formatted(date: .abbreviated, time: .shortened))
                        if entry.updatable && enabled { Text(proxyText("每 \(entry.updateHours ?? 12) 小时", "Every \(entry.updateHours ?? 12)h")) }
                    }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if !active { Button(proxyText("使用", "Use")) { model.select(entry.id) } }
                if entry.updatable {
                    Button { model.update(entry.id) } label: { Image(systemName: "arrow.clockwise") }
                        .help(proxyText("更新", "Refresh"))
                }
                Menu {
                    Button(proxyText("编辑配置…", "Edit Profile…")) { editTab = 0; editing = entry }
                    Button(proxyText("编辑原始 YAML…", "Edit Original YAML…")) { editTab = 1; editing = entry }
                    Button(proxyText("持久覆写…", "Persistent Overrides…")) { editTab = 2; editing = entry }
                    if !active {
                        Button(proxyText("与当前节点合并为新配置", "Merge Nodes with Active Profile")) {
                            model.run { try await model.engine.merge(entry.id) }
                        }
                    }
                    if entry.previous != nil {
                        Button(proxyText("恢复上一版", "Restore Previous Version")) {
                            model.run { try await model.engine.revert(entry.id) }
                        }
                    }
                    Divider()
                    Button(proxyText("删除…", "Delete…"), role: .destructive) { deleting = entry }
                        .disabled(active && model.running)
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            if let quota = entry.quota {
                HStack(spacing: 10) {
                    if let total = quota.total, let remaining = quota.remaining {
                        ProgressView(value: min(1, Double(quota.used) / Double(total))).frame(maxWidth: 130)
                        Text(proxyText("剩余 ", "Remaining ") + bytes(remaining) + " / " + bytes(total))
                    } else {
                        Text(proxyText("已用 ", "Used ") + bytes(quota.used))
                    }
                    Spacer()
                    if let expire = quota.expire {
                        Text(proxyText("到期 ", "Expires ") + expire.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(expire <= Date() ? Color.orange : Color.secondary)
                    }
                }.font(.caption).monospacedDigit()
            }
            if entry.vergeSnapshot == true {
                Text(proxyText("未找到可用的更新地址，已保存离线副本。", "Offline copy saved. No usable refresh URL was found.")).font(.caption).foregroundStyle(.secondary)
            }
        }.profileCard()
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .binary) }
}

@MainActor
private struct ProxyProfileEditor: View {
    @ObservedObject var model: ProxyModel
    let entry: ProxyEntry?
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Int
    @State private var name: String
    @State private var address: String
    @State private var reveal = false
    @State private var hours: Int
    @State private var via: Bool
    @State private var source: String
    @State private var patch: String
    @State private var failure: String?

    init(model: ProxyModel, entry: ProxyEntry?, tab: Int) {
        self.model = model
        self.entry = entry
        _tab = State(initialValue: tab)
        _name = State(initialValue: entry?.name ?? "")
        _address = State(initialValue: entry?.address?.absoluteString ?? "")
        _hours = State(initialValue: entry?.updateHours ?? 12)
        _via = State(initialValue: entry?.viaProxy ?? false)
        _source = State(initialValue: String(decoding: entry?.source ?? Data(), as: UTF8.self))
        _patch = State(initialValue: String(decoding: entry?.overrideYAML ?? Data(), as: UTF8.self))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(entry == nil ? proxyText("添加订阅", "Add Subscription") : proxyText("编辑配置", "Edit Profile")).font(.title3.bold())
            if entry != nil {
                Picker("", selection: $tab) {
                    Text(proxyText("基本信息", "Details")).tag(0)
                    Text(proxyText("原始 YAML", "Source YAML")).tag(1)
                    Text(proxyText("持久覆写", "Overrides")).tag(2)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if tab == 0 {
                TextField(proxyText("名称（选填）", "Name (optional)"), text: $name)
                HStack {
                    if reveal { TextField("http://  /  https://", text: $address) }
                    else { SecureField("http://  /  https://", text: $address) }
                    Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                }
                if address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") {
                    Text(proxyText("HTTP 会明文传输订阅凭据。", "HTTP sends credentials in plain text.")).foregroundStyle(.orange)
                }
                HStack {
                    Stepper(hours == 0 ? proxyText("仅手动更新", "Manual updates") : proxyText("每 \(hours) 小时", "Every \(hours)h"),
                            value: $hours, in: 0...720)
                    Spacer()
                    Toggle(proxyText("通过方寸代理更新", "Use Tactora proxy"), isOn: $via)
                }
                if !model.library.autoUpdate && hours > 0 {
                    Text(proxyText("自动更新总开关已关闭。", "Automatic updates are disabled for all profiles.")).foregroundStyle(.secondary)
                }
                Text(proxyText("远程节点和规则集将经 HTTPS 下载。每份配置只保留一版可回退副本。", "Remote providers download over HTTPS. One previous version is retained."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text(tab == 1 ? proxyText("包含私密凭据。更新订阅会替换原始内容。", "Contains private credentials. A refresh replaces the original YAML.") :
                     proxyText("每次更新后重新应用。支持 rules、proxies、proxy-groups 和提供器。用 prepend-rules 或 append-proxies 追加列表。", "Applied after each update. Supports rules, proxies, groups and providers. Use prepend-rules or append-proxies to extend a list."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextEditor(text: tab == 1 ? $source : $patch).font(.system(.body, design: .monospaced))
                    .frame(minHeight: 280).border(Color.secondary.opacity(0.25))
                if tab == 2 && patch.isEmpty {
                    Button(proxyText("插入示例", "Insert Example")) { patch = "prepend-rules:\n  - DOMAIN-SUFFIX,example.org,DIRECT\n" }
                }
            }
            if let failure { Text(failure).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(proxyText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(proxyText("验证并保存", "Validate and Save")) { save() }
                    .keyboardShortcut(.defaultAction).disabled(entry == nil && address.isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 540)
            .disabled(model.busy).interactiveDismissDisabled(model.busy)
    }

    private func save() {
        failure = nil
        model.run {
            do {
                if var edited = entry {
                    guard let latest = model.library.entries.first(where: { $0.id == edited.id }),
                          latest.updated == edited.updated else { throw ProxyProblem(proxyText("配置已更新，请重新打开编辑器。", "Profile changed. Reopen the editor.")) }
                    if !name.isEmpty { edited.name = name }
                    edited.address = address.isEmpty ? nil : try ProxyFiles.subscriptionURL(address)
                    edited.updateHours = hours
                    edited.viaProxy = via
                    if source != String(decoding: edited.source, as: UTF8.self) { edited.source = Data(source.utf8) }
                    edited.overrideYAML = patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Data(patch.utf8)
                    try await model.engine.replace(edited)
                } else {
                    try await model.engine.subscribe(address, name: name, viaProxy: via, updateHours: hours)
                }
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}
