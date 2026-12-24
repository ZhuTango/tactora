import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
func imeText(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

private enum IMEDownload: CaseIterable {
    case wanxiang, qwen

    var file: any IMEOfflineModel.Type { self == .wanxiang ? IMEModel.self : IMEAIModel.self }
    var isInstalled: Bool { file.isInstalled }
    var supported: Bool { self == .wanxiang || IMEAIModel.isSupported }
}

enum IMEProviderStatus: Equatable {
    case apple, ollama, qwen, missing

    init(appleAvailable: Bool, ollama: String, qwenAvailable: Bool) {
        if appleAvailable { self = .apple }
        else if !ollama.isEmpty { self = .ollama }
        else if qwenAvailable { self = .qwen }
        else { self = .missing }
    }
}

/// Keep a user-initiated download alive if the settings window closes.
@MainActor
private final class IMESettingsStore: NSObject, ObservableObject {
    static let shared = IMESettingsStore()

    @Published var mode = IMEPreferences.mode
    @Published var appearance = IMEPreferences.appearance
    @Published var flypy = IMEPreferences.flypy
    @Published var fallback = IMEPreferences.ollamaModel
    @Published var models = [String]()
    @Published var installedBuild: String?
    @Published var enabled = false
    @Published var installing = false
    @Published var installedThisSession = false
    @Published var loadingModels = false
    @Published var installed = Set(IMEDownload.allCases.filter(\.isInstalled))
    @Published var downloads = [IMEDownload: Task<Void, Never>]()
    @Published var error: String?

    override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(preferencesChanged),
            name: IMEPreferences.changed, object: nil)
    }

    @objc private func preferencesChanged() {
        mode = IMEPreferences.mode
        appearance = IMEPreferences.appearance
        flypy = IMEPreferences.flypy
        fallback = IMEPreferences.ollamaModel
        installed = Set(IMEDownload.allCases.filter(\.isInstalled))
    }

    func saveAppearance(_ preferences: IMEAppearance) {
        IMEPreferences.appearance = preferences
        appearance = IMEPreferences.appearance
        if appearance != preferences.normalized {
            error = imeText("无法保存输入法设置，请检查磁盘空间和权限。", "Could not save preferences. Check disk space and permissions.")
        }
    }

    func refresh() {
        preferencesChanged()
        installedBuild = IMEInstaller.build(at: IMEInstaller.destination)
        enabled = installedBuild != nil && IMEInstaller.isEnabled
    }

    func install() {
        guard !installing else { return }
        installing = true
        Task {
            defer { installing = false; refresh() }
            do {
                try await IMEInstaller.install()
                installedThisSession = true
            } catch let issue as IMEInstaller.Failure { error = issue.message }
            catch { self.error = error.localizedDescription }
        }
    }

    func enable() {
        guard !installing else { return }
        installing = true
        Task {
            defer { installing = false; refresh() }
            do {
                if try await !IMEInstaller.enable() {
                    error = imeText("请在系统键盘设置中添加「方寸拼音」。", "Add “方寸拼音” in Keyboard Settings.")
                }
            } catch let issue as IMEInstaller.Failure { error = issue.message }
            catch { self.error = error.localizedDescription }
        }
    }

    func remove(_ model: IMEDownload) {
        guard downloads[model] == nil, model.isInstalled else { return }
        do { try model.file.remove() }
        catch { self.error = error.localizedDescription }
        preferencesChanged()
    }

    func download(_ model: IMEDownload) {
        guard downloads[model] == nil, !model.isInstalled, model.supported else { return }
        downloads[model] = Task {
            defer { downloads[model] = nil; preferencesChanged() }
            do { try await model.file.download() }
            catch {
                if !Task.isCancelled {
                    self.error = imeText("下载未完成。", "Download failed. ") + error.localizedDescription
                }
            }
        }
    }

    func discoverModels() {
        guard !loadingModels else { return }
        loadingModels = true
        Task {
            defer { loadingModels = false }
            do { models = try await BenchClient().models().map(\.name) }
            catch {
                models = []
                self.error = imeText("未找到本地模型。请确认 Ollama 已运行并已安装本地 GGUF 模型。",
                                     "No local models found. Check that Ollama is running with a local GGUF model installed.")
            }
        }
    }
}

@MainActor
struct IMESettingsView: View {
    static func hosted() -> NSView {
        let view = NSHostingView(rootView: IMESettingsView())
        view.sizingOptions = []
        return view
    }

    @ObservedObject private var store = IMESettingsStore.shared
    @State private var inputOptions = false
    @State private var sample = ""
    @State private var editingPhrases = false
    @State private var advanced = false

    private var activation: String {
        if store.installing { return imeText("正在校验并安装…", "Verifying and installing…") }
        if store.installedBuild == nil { return imeText("尚未安装", "Not installed") }
        if store.enabled { return imeText("已在系统启用", "Enabled in macOS") }
        return imeText("已安装，等待启用", "Installed, awaiting activation")
    }

    private var setupNote: String {
        if store.enabled {
            return imeText("按 ⌃空格切换输入法。也可以在「应用切换」中为应用指定「方寸拼音」。",
                           "Press Control-Space to switch. Assign “方寸拼音” to individual apps in the Apps tab.")
        }
        return imeText("安装后打开系统设置 → 键盘 → 输入法 → 编辑，点「+」添加「方寸拼音」。若未出现，请注销后重新登录。",
                       "After installation, open Keyboard → Input Sources → Edit. Click + to add “方寸拼音”. If missing, log out and sign in again.")
    }

    private var appleAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), case .available = SystemLanguageModel.default.availability,
           SystemLanguageModel.default.supportsLocale(Locale(identifier: "zh-Hans")) { return true }
        #endif
        return false
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.09)))
    }

    private var setup: some View {
        group {
            HStack(spacing: 10) {
                Label(activation, systemImage: store.enabled ? "checkmark.circle.fill" : "keyboard")
                    .foregroundStyle(store.enabled ? Color.green : Color.primary)
                    .fontWeight(.semibold)
                if let build = store.installedBuild {
                    Text("Build \(build)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if store.installing { ProgressView().controlSize(.small) }
                let title = store.installedBuild == nil ? imeText("安装输入法", "Install Input Method")
                    : store.installedBuild == IMEInstaller.build(at: IMEInstaller.embedded)
                        ? imeText("重新安装", "Reinstall") : imeText("更新输入法", "Update Input Method")
                Button(title) { store.install() }
                    .accessibilityIdentifier("ime.install")
                    .disabled(store.installing)
                if store.installedBuild != nil && !store.enabled {
                    Button(imeText("启用输入法", "Enable")) { store.enable() }
                        .accessibilityIdentifier("ime.enable").disabled(store.installing)
                }
                Button(imeText("打开键盘设置…", "Keyboard Settings…")) {
                    if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!) {
                        store.error = imeText("请在系统设置中打开「键盘」。", "Open Keyboard in System Settings.")
                    }
                }.accessibilityIdentifier("ime.openKeyboard")
            }
            Text(setupNote).font(.callout).foregroundStyle(.secondary)
            if store.enabled && store.installedThisSession {
                Text(imeText("如仍在运行旧版，请注销后重新登录。", "Log out and sign in again if the old version is still active."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func modeButton(_ mode: IMEMode, _ symbol: String, _ label: String, _ detail: String) -> some View {
        let selected = mode == store.mode
        return Button {
            IMEPreferences.mode = mode
            store.mode = IMEPreferences.mode
            if store.mode != mode { store.error = imeText("无法保存模式，请检查磁盘空间和权限。", "Could not save mode. Check disk space and permissions.") }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(label, systemImage: symbol).fontWeight(.semibold)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.55))
                }
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .white.opacity(0.09)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ime.mode." + mode.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var model: some View {
        group {
            HStack {
                Label(imeText("万象离线语法模型", "Wanxiang offline language model"), systemImage: "text.book.closed")
                    .fontWeight(.semibold)
                Spacer()
                IMEDownloadControls(model: .wanxiang)
            }
            Text(imeText("智能和 AI 模式可用。模型用于整句选词，下载或移除后切换模式生效。未下载时仍可用万象词库。",
                         "Optional sentence ranking for Smart and AI. Switch modes to apply changes. The Wanxiang dictionary works without it."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var provider: IMEProviderStatus {
        IMEProviderStatus(appleAvailable: appleAvailable, ollama: store.fallback,
                          qwenAvailable: IMEAIModel.isSupported && store.installed.contains(.qwen))
    }

    private var providerLabel: String {
        switch provider {
        case .apple: return imeText("使用 Apple 设备端模型", "Using Apple on-device model")
        case .ollama: return imeText("已选择本机 Ollama", "Local Ollama selected")
        case .qwen: return imeText("使用离线 Qwen", "Using offline Qwen")
        case .missing: return imeText("未配置可用模型，仍可使用拼音", "No AI model set up. Pinyin is available.")
        }
    }

    private var ai: some View {
        group {
            HStack {
                Label(imeText("本地 AI", "On-device AI"), systemImage: "sparkles").fontWeight(.semibold)
                Spacer()
                Text(providerLabel).font(.callout)
                    .foregroundStyle(provider == .missing && store.mode == .ai ? Color.orange : Color.secondary)
            }
            HStack(spacing: 14) {
                Picker(imeText("AI 快捷键", "AI shortcuts"), selection: Binding(
                    get: { store.appearance.aiShortcuts },
                    set: { choice in
                        var preferences = store.appearance
                        preferences.aiShortcuts = choice
                        store.saveAppearance(preferences)
                    }
                )) {
                    ForEach(IMEAIShortcuts.allCases, id: \.self) { choice in
                        Text(choice == .off ? imeText("关闭", "Off") : choice.labels.joined(separator: "  /  ")).tag(choice)
                    }
                }
                .fixedSize().accessibilityIdentifier("ime.aiShortcuts")
                let keys = store.appearance.aiShortcuts
                if keys != .off {
                    Text(keys.hint(english: AppLanguage.english)).font(.callout).foregroundStyle(.secondary)
                }
            }
            Text(imeText("仅在 AI 模式组词时处理高亮候选。空格或回车确认，Esc 取消。⌃ 是 Control，⇧ 是 Shift，⌥ 是 Option。",
                         "Shortcuts apply only while composing in AI mode. Space or Return accepts, Esc cancels. ⌃ Control, ⇧ Shift, ⌥ Option."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("Qwen2.5 0.5B").fontWeight(.medium)
                Text(imeText("按需下载，轻量模型可能出错，请核对结果。", "Optional download. Check the small model’s output for mistakes."))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                IMEDownloadControls(model: .qwen)
            }
            HStack {
                Picker(imeText("Ollama 备用模型", "Ollama fallback"), selection: Binding(get: { store.fallback }, set: {
                    IMEPreferences.ollamaModel = $0
                    store.fallback = IMEPreferences.ollamaModel
                    if store.fallback != $0 { store.error = imeText("无法保存模型选择。", "Could not save the model selection.") }
                })) {
                    Text(imeText("不使用 Ollama", "Do not use Ollama")).tag("")
                    if !store.fallback.isEmpty && !store.models.contains(store.fallback) {
                        Text(store.fallback).tag(store.fallback)
                    }
                    ForEach(store.models, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("ime.fallback")
                .frame(maxWidth: 400, alignment: .leading)
                if store.loadingModels { ProgressView().controlSize(.small) }
                Button(imeText("查找本机模型", "Find local models")) { store.discoverModels() }
                    .disabled(store.loadingModels).accessibilityIdentifier("ime.discover")
            }
            Text(imeText("优先用 Apple 设备端模型。不可用时，使用选定的 Ollama 模型，未选择则用已下载的 Qwen。",
                         "Apple takes priority. If unavailable, the selected Ollama model is used, or Qwen if installed and no Ollama model is selected."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(imeText("方寸输入法", "Tactora Input")).font(.system(size: 20, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            if store.enabled {
                Label(imeText("已启用", "Enabled"), systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.green)
            }
            Spacer()
            if !inputOptions && (store.installedBuild == nil || store.installedBuild != IMEInstaller.build(at: IMEInstaller.embedded)) {
                Button(store.installedBuild == nil ? imeText("安装输入法", "Install") :
                        imeText("更新输入法", "Update")) { store.install() }
                    .disabled(store.installing).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("ime.quickInstall")
            } else if !inputOptions && !store.enabled {
                Button(imeText("启用输入法", "Enable")) { store.enable() }
                    .disabled(store.installing).accessibilityIdentifier("ime.quickEnable")
            }
            if store.installing { ProgressView().controlSize(.small) }
            Button(imeText("输入增强", "Enhance")) { advanced = true }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("ime.advanced")
                .sheet(isPresented: $advanced) { IMEAdvancedSettings() }
            Button(imeText("自定义短语…", "Phrases…")) { editingPhrases = true }
                .accessibilityIdentifier("ime.phrases")
                .sheet(isPresented: $editingPhrases) { IMEPhraseEditor() }
            Picker(imeText("设置", "Settings"), selection: $inputOptions) {
                Text(imeText("主题与排版", "Appearance")).tag(false)
                Text(imeText("输入与模型", "Input & AI")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 214)
            .accessibilityIdentifier("ime.section")
        }
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 13) {
            setup
            HStack {
                Label(imeText("本机处理", "On this Mac"), systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Picker(imeText("输入方案", "Layout"), selection: Binding(get: { store.flypy }, set: {
                    IMEPreferences.flypy = $0
                    store.flypy = IMEPreferences.flypy
                    if store.flypy != $0 { store.error = imeText("无法保存输入方案。", "Could not save the layout.") }
                })) {
                    Text(imeText("全拼", "Full Pinyin")).tag(false)
                    Text(imeText("小鹤双拼", "Flypy")).tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 264)
                .accessibilityIdentifier("ime.layout")
            }
            HStack(spacing: 12) {
                modeButton(.light, "leaf", imeText("轻量", "Light"), imeText("雾凇拼音 · 日常输入", "Rime Ice · everyday typing"))
                modeButton(.smart, "text.alignleft", imeText("智能", "Smart"), imeText("万象拼音 · 整句选词", "Wanxiang · full sentences"))
                modeButton(.ai, "sparkles", "AI", imeText("万象拼音 · 按需改写", "Wanxiang · rewrites on demand"))
            }
            model
            ai
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header.padding(.horizontal, 24).padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if inputOptions {
                        input
                    } else {
                        IMEAppearanceSettings(style: Binding(get: { store.appearance }, set: { store.saveAppearance($0) }))
                    }
                    Divider()
                    HStack {
                        let spelling = store.flypy ? "nihc" : "nihao"
                        TextField(imeText("切换到方寸拼音，试打 \(spelling)", "Switch to “方寸拼音” and try \(spelling)"), text: $sample)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.large)
                            .accessibilityIdentifier("ime.sample")
                        Button(imeText("清空", "Clear")) { sample = "" }
                            .disabled(sample.isEmpty)
                    }
                    Text(imeText("空格选词，回车输入原文，方向键选词，Page Up / Down 翻页，大写锁定输入英文。",
                                 "Space selects a candidate, Return inserts raw text, arrows select, Page Up and Page Down change pages. Caps Lock types English."))
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(.horizontal, 24).padding(.bottom, 20)
            }
            .id(inputOptions)
        }
        .onAppear { store.refresh() }
        .onDisappear { sample = "" }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in store.refresh() }
        .alert(imeText("输入法操作未完成", "Input method action failed"), isPresented: Binding(
            get: { store.error != nil }, set: { if !$0 { store.error = nil } }
        )) {
            Button(imeText("好", "OK"), role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

@MainActor
private struct IMEPhraseEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var loaded = false
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(imeText("自定义短语", "Custom Phrases")).font(.title2.bold())
            Text(imeText("每行一条，如 fc=方寸。编码用 1–32 个小写英文字母，短语最多 128 个字符，最多 1000 行。相同编码按行排序。",
                         "Use one entry per line, such as fc=方寸. Each code takes 1–32 lowercase letters (a–z), each phrase up to 128 characters. Use up to 1,000 lines. Matching phrases follow line order."))
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled().disabled(!loaded)
                .accessibilityLabel(imeText("短语列表", "Phrase list"))
                .accessibilityIdentifier("ime.phrases.editor")
                .frame(height: 220)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.35)))
            if let issue { Text(issue).foregroundStyle(.orange) }
            Text(imeText("也可单独写一行 test_feature，输入 test_ 后按 Tab 补全。仅在本机保存，请勿添加密码。",
                         "You can also add test_feature on its own line. Type test_ and press Tab to complete it. Stored locally. Do not add passwords."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(imeText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(imeText("保存", "Save")) { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent).disabled(!loaded)
            }
        }
        .padding(24).frame(width: 530)
        .onAppear {
            guard !loaded else { return }
            do { draft = try IMEPreferences.phraseList(); loaded = true }
            catch { issue = imeText("读取失败，请检查文件权限。", "Could not load phrases. Check file permissions.") }
        }
    }

    private func save() {
        do { try IMEPreferences.savePhrases(draft); dismiss() }
        catch IMEPhraseError.invalidLine(let line) {
            issue = imeText("第 \(line) 行有误，请检查编码和短语。", "Check the code and phrase on line \(line).")
        } catch IMEPhraseError.tooMany {
            issue = imeText("请将列表缩短至 1000 行以内。", "Use at most 1,000 lines.")
        } catch {
            issue = imeText("无法保存，请检查磁盘空间和权限。", "Could not save. Check disk space and permissions.")
        }
    }
}

@MainActor
private struct IMEDownloadControls: View {
    let model: IMEDownload
    @ObservedObject private var store = IMESettingsStore.shared
    @State private var confirmRemoval = false

    var body: some View {
        if let task = store.downloads[model] {
            ProgressView().controlSize(.small)
            Button(imeText("取消下载", "Cancel download")) { task.cancel() }
        } else if store.installed.contains(model) {
            Text(imeText("已安装", "Installed")).font(.caption).foregroundStyle(.green)
            Button(imeText("移除模型…", "Remove model…")) { confirmRemoval = true }
                .alert(model == .wanxiang ? imeText("移除万象语法模型？", "Remove Wanxiang language model?")
                       : imeText("移除离线 Qwen 模型？", "Remove offline Qwen model?"), isPresented: $confirmRemoval) {
                    Button(imeText("取消", "Cancel"), role: .cancel) {}
                    Button(imeText("移除", "Remove"), role: .destructive) { store.remove(model) }
                }
        } else if model.supported {
            let size = "\((model.file.length + 500_000) / 1_000_000) MB"
            Button(imeText("下载约 ", "Download ~") + size) { store.download(model) }
                .accessibilityIdentifier(model == .wanxiang ? "ime.download" : "ime.qwen.download")
        } else {
            Text(imeText("需 Apple 芯片和 macOS 13.3 以上", "Requires Apple silicon and macOS 13.3+"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
