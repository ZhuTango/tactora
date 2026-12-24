import AppKit
import Carbon.HIToolbox
import InputMethodKit

@objc(TactoraInputController)
final class TactoraInputController: IMKInputController {
    private lazy var composition = IMEComposition { [weak self] in self?.client() }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        composition.activate()
    }

    override func deactivateServer(_ sender: Any!) {
        composition.finish()
        composition.closeSession()
        super.deactivateServer(sender)
    }

    override func inputControllerWillClose() {
        composition.closeSession()
        super.inputControllerWillClose()
    }

    override func hidePalettes() { composition.hidePalettes() }
    override func commitComposition(_ sender: Any!) { composition.finish() }

    override func recognizedEvents(_ sender: Any!) -> Int {
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        return Int(mask.rawValue)
    }

    // IMK only commits outside clicks automatically for its default,
    // keyDown-only mask. Let the client continue to process the click.
    override func mouseDown(onCharacterIndex index: Int, coordinate point: NSPoint, withModifier flags: Int,
                            continueTracking keepTracking: UnsafeMutablePointer<ObjCBool>!, client sender: Any!) -> Bool {
        keepTracking?.pointee = false
        composition.pointerDown(at: index)
        return false
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let input = client() else { return false }
        return composition.handle(event, client: input)
    }

    override func menu() -> NSMenu! {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        let language = menu.addItem(withTitle: english ? "Direct English Input  (Shift)" : "英文直通（Shift）",
                                    action: #selector(toggleLanguage(_:)), keyEquivalent: "")
        language.state = IMEComposition.directEnglish ? .on : .off
        let privacy = menu.addItem(withTitle: english ? "Private input" : "隐私输入",
                                   action: #selector(togglePrivate(_:)), keyEquivalent: "")
        privacy.state = composition.privateMode ? .on : .off
        privacy.isEnabled = !composition.requiresPrivacy
        let undo = menu.addItem(withTitle: english ? "Undo last ranking change" : "撤销上次选词学习",
                                action: #selector(undoLearning(_:)), keyEquivalent: "")
        undo.isEnabled = !composition.privateMode
        menu.addItem(.separator())
        let selected = IMEPreferences.mode
        for (key, selector) in [(IMEMode.light, #selector(light(_:))),
                                (.smart, #selector(smart(_:))), (.ai, #selector(ai(_:)))] {
            let item = menu.addItem(withTitle: key.menuTitle, action: selector, keyEquivalent: "")
            item.state = key == selected ? .on : .off
        }
        if let error = composition.error {
            menu.addItem(.separator())
            menu.addItem(withTitle: error, action: nil, keyEquivalent: "").isEnabled = false
        }
        return menu
    }

    // IMK forwards menu commands a dictionary rather than the original menu item.
    @objc private func toggleLanguage(_ sender: Any?) { composition.toggleLanguage() }
    @objc private func togglePrivate(_ sender: Any?) { composition.togglePrivate() }
    @objc private func undoLearning(_ sender: Any?) { composition.undoLearning() }
    @objc private func light(_ sender: Any?) { IMEPreferences.mode = .light }
    @objc private func smart(_ sender: Any?) { IMEPreferences.mode = .smart }
    @objc private func ai(_ sender: Any?) { IMEPreferences.mode = .ai }
}

// IMK owns one controller per client. Keep all composition and AI state local to
// that controller, including the active panel and any pending request.
final class IMEComposition: NSObject {
    // Keep the language across client changes, but never share a half tap
    // or a composition between clients.
    private(set) static var directEnglish = false
    private var shiftTap = ShiftTap.idle
    typealias Rewrite = (String, IMEAIAction, String) async throws -> String
    private let client: () -> IMKTextInput?
    private let rewriteText: Rewrite
    var error: String? { engine?.error }

    init(rewrite: @escaping Rewrite = IMELocalAI.rewrite, client: @escaping () -> IMKTextInput?) {
        self.rewriteText = rewrite
        self.client = client
    }

    private var engine: RimeSession?
    private var panel: CandidatePanel?
    private static var temporaryPrivacy = false
    private static var languages = [String: Bool]()
    private static var indicator: NSStatusItem?
    private var app = ""
    private var options = IMEOptions()
    private var rule = IMEOptions.AppRule()
    private var wasPrivate = false
    var requiresPrivacy: Bool { rule.isPrivate || IsSecureEventInputEnabled() }
    var privateMode: Bool { Self.temporaryPrivacy || requiresPrivacy }
    private var extra = IMEExtraCandidates()
    private var auxiliary: Task<Void, Never>?
    private var prior: (word: String, time: TimeInterval)?
    private var punctuation = IMEPunctuation()
    private let pairs = IMEPairs()
    private var mode = IMEMode.light
    private var appearance = IMEAppearance()
    private var flypy = false
    private var model = ""
    private var active = false
    private var marked = false
    private var feedback: IMEFeedback?
    private var request: Task<Void, Never>?
    private let selection = NSRange(location: NSNotFound, length: NSNotFound)

    func activate() {
        shiftTap = .idle
        if !active {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(preferencesChanged(_:)), name: IMEPreferences.changed,
                object: nil, suspensionBehavior: .deliverImmediately)
            active = true
        }
        app = client()?.bundleIdentifier() ?? ""
        if app == CodexShift.target { CodexShift.shared.composition = self }
        applyPreferences(activating: true)
    }

    @objc private func preferencesChanged(_ notification: Notification) {
        guard active else { return }
        applyPreferences()
        if let client = client() {
            if extra.visible { showExtra(client) }
            else if marked, let engine { present(engine.snapshot, to: client) }
        }
    }

    private func applyPreferences(activating: Bool = false) {
        let newOptions = IMEOptions.load()
        let newRule = newOptions.applications[app] ?? IMEOptions.AppRule()
        let resetLanguage = activating || rule.language != newRule.language || options.rememberApps != newOptions.rememberApps
        if options != newOptions {
            cancelRequest()
            if extra.visible { discardExtra() }
            prior = nil
        }
        options = newOptions
        rule = newRule
        if resetLanguage && !marked {
            switch rule.language {
            case .chinese: Self.directEnglish = false
            case .english: Self.directEnglish = true
            case .remember:
                if options.rememberApps && !app.isEmpty {
                    Self.directEnglish = Self.languages[app] ?? false
                }
            }
        }
        synchronizePrivacy()
        updateIndicator()
        let newMode = IMEPreferences.mode, newFlypy = IMEPreferences.flypy, newModel = IMEPreferences.ollamaModel
        if mode != newMode || flypy != newFlypy || model != newModel {
            cancelRequest()
            if extra.visible { discardExtra() }
        }
        mode = newMode
        flypy = newFlypy
        model = newModel
        appearance = IMEPreferences.appearance
        engine?.pageSize = appearance.pageSize
        engine?.switchMode(mode)
        engine?.configure(options: options, privateMode: privateMode)
    }

    private func updateIndicator() {
        if options.status {
            if Self.indicator == nil { Self.indicator = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
            Self.indicator?.button?.title = (privateMode ? "◈ " : "") + (Self.directEnglish ? "EN" : "中")
            Self.indicator?.button?.toolTip = privateMode ? "方寸 · 隐私输入" : "方寸 · Shift"
        } else if let indicator = Self.indicator {
            NSStatusBar.system.removeStatusItem(indicator)
            Self.indicator = nil
        }
    }

    func undoLearning() {
        guard !privateMode, ChoiceHistory.shared.undo() else { NSSound.beep(); return }
        IMEPreferences.notify()
        if marked, !extra.visible, let input = client() { engine?.refreshCandidates(); render(input) }
    }

    func togglePrivate() {
        guard !requiresPrivacy else { return }
        Self.temporaryPrivacy.toggle()
        synchronizePrivacy()
        IMEPreferences.notify()
    }

    private func synchronizePrivacy() {
        guard wasPrivate != privateMode else { return }
        wasPrivate = privateMode
        cancelRequest()
        resetContext()
        if marked { client()?.setMarkedText("", selectionRange: NSRange(), replacementRange: selection) }
        marked = false
        engine?.clear()
        engine = nil
        hidePanel()
        updateIndicator()
    }

    private func resetContext() {
        pairs.cancel()
        prior = nil
        punctuation = IMEPunctuation()
        auxiliary?.cancel()
        auxiliary = nil
        extra = IMEExtraCandidates()
    }

    func hidePalettes() {
        shiftTap = .idle
        cancelRequest()
        hidePanel()
    }

    func closeSession() {
        shiftTap = .idle
        active = false
        if CodexShift.shared.composition === self { CodexShift.shared.composition = nil }
        resetContext()
        if let indicator = Self.indicator {
            NSStatusBar.system.removeStatusItem(indicator)
            Self.indicator = nil
        }
        DistributedNotificationCenter.default().removeObserver(self, name: IMEPreferences.changed, object: nil)
        cancelRequest()
        hidePanel()
        panel = nil
        engine = nil
        marked = false
    }

    private func hidePanel() {
        panel?.dismiss()
    }

    func finish() {
        shiftTap = .idle
        cancelRequest()
        defer { hidePanel(); resetContext() }
        if let raw = extra.command {
            marked = false
            // Never commit a clipboard item, path or AI suggestion on blur.
            client()?.insertText(raw, replacementRange: selection)
            return
        }
        guard marked, let engine else { return }
        let snapshot = engine.snapshot
        // Preserve partial conversions when the client ends a composition. An AI
        // preview must never be inserted as a side effect of changing focus.
        let text = snapshot.commitPreview.isEmpty ? snapshot.raw : snapshot.commitPreview
        engine.clear()
        marked = false
        client()?.insertText(text, replacementRange: selection)
    }

    func pointerDown(at index: Int? = nil) {
        shiftTap = .idle
        guard marked else { resetContext(); hidePanel(); return }
        if let index, let range = client()?.markedRange(), NSLocationInRange(index, range) { return }
        finish()
    }

    static func toggleUnfocusedCodexLanguage() -> Bool {
        let options = IMEOptions.load()
        let id = CodexShift.target
        let rule = options.applications[id] ?? IMEOptions.AppRule()
        if options.rememberApps && !rule.isPrivate && !temporaryPrivacy {
            directEnglish = !(languages[id] ?? (rule.language == .english))
            languages[id] = directEnglish
        } else {
            directEnglish.toggle()
        }
        return directEnglish
    }

    func toggleLanguage() {
        shiftTap = .idle
        let input = client()
        if marked, let engine {
            guard let input else { return }
            // A tap during conversion means "keep the spelling". Never
            // accept an AI preview, highlight or symbol as a side effect.
            let raw = extra.command ?? engine.snapshot.raw
            cancelRequest()
            engine.clear()
            marked = false
            input.insertText(raw, replacementRange: selection)
        }
        resetContext()
        Self.directEnglish.toggle()
        if options.rememberApps && !app.isEmpty && !privateMode { Self.languages[app] = Self.directEnglish }
        updateIndicator()
        guard let input else { return }
        var caret = NSRect.zero
        _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &caret)
        let panel = panel ?? CandidatePanel()
        self.panel = panel
        panel.showLanguage(english: Self.directEnglish, caret: caret, clientLevel: Int(input.windowLevel()),
                           appearance: appearance)
    }

    func handle(_ event: NSEvent, client input: IMKTextInput) -> Bool {
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            pointerDown()
            return false
        }
        guard event.type == .keyDown || event.type == .flagsChanged else { return false }
        if event.type == .keyDown { pairs.cancel() }
        if !active { activate() }
        synchronizePrivacy()
        if app == CodexShift.target && event.type == .keyDown {
            CodexShift.shared.beforeKeyDown(shifted: event.modifierFlags.contains(.shift))
        }
        if shiftTap.observe(event), CodexShift.shared.claimNativeTap() {
            toggleLanguage()
        }
        guard event.type == .keyDown else { return false }
        if Self.directEnglish {
            return options.autoPair && pairs.commitEnglish(event, into: input)
        }
        guard RimeSession.isReady else { return false }
        if engine == nil {
            engine = RimeSession(pageSize: appearance.pageSize)
            engine?.configure(options: options, privateMode: privateMode)
        }
        guard let engine else { return false }
        if let handled = handleExtra(event, input: input, engine: engine) { return handled }
        let preview: String? = {
            if case let .preview(value) = feedback { return value }
            return nil
        }()
        let key = IMEKey.resolve(code: Int(event.keyCode), text: event.characters ?? "",
                                 flags: event.modifierFlags, composing: marked, ai: mode == .ai && !engine.isIdentifier,
                                 waiting: request != nil, previewing: preview != nil, appearance: appearance,
                                 identifier: engine.isIdentifier)
        switch key {
        case .pass: return false
        case .finishAndPass: finish(); return false
        case .wait: return true
        case .escape:
            if feedback != nil {
                cancelRequest()
                present(engine.snapshot, to: input)
                return true
            }
            prior = nil
            engine.clear()
            cancelRequest()
        case .commitRaw, .acceptAI:
            let text = preview ?? engine.snapshot.raw
            if preview == nil { punctuation.acceptRaw(text) }
            prior = nil
            cancelRequest()
            engine.clear()
            marked = false
            input.insertText(text, replacementRange: selection)
            hidePanel()
            return true
        case .select(let index):
            select(index)
            return true
        case .moveRow(let forward):
            cancelRequest()
            moveRow(forward: forward, engine: engine, input: input)
        case .rewrite(let action):
            if !event.isARepeat { rewrite(action, client: input) }
            return true
        case .send(let code):
            cancelRequest()
            let before = code == 0x20 ? engine.snapshot : nil
            let accepted = engine.process(code)
            if !accepted {
                if marked && (0xff52...0xff56).contains(code) { render(input); return true }
                if marked { finish() }
                return false
            }
            render(input, selected: before, typed: event.characters)
            return true
        }
        render(input)
        return true
    }

    private func moveRow(forward: Bool, engine: RimeSession, input: IMKTextInput) {
        let rows = panel?.candidateRows ?? []
        let cursor = engine.snapshot.highlighted
        guard let row = rows.firstIndex(where: { $0.contains(cursor) }),
              let column = rows[row].firstIndex(of: cursor) else { return }
        let next = row + (forward ? 1 : -1)
        let target: [Int]?
        if rows.indices.contains(next) {
            target = rows[next]
        } else {
            guard engine.process(forward ? 0xff56 : 0xff55) else { return }
            // Each page wraps independently when a candidate is wide. Use
            // the destination's actual layout rather than an assumed stride.
            present(engine.snapshot, to: input)
            target = forward ? panel?.candidateRows.first : panel?.candidateRows.last
        }
        if let target, !target.isEmpty {
            engine.highlight(target[min(column, target.count - 1)])
        }
    }

    private func select(_ index: Int) {
        guard active, marked, let engine, let input = client() else { return }
        cancelRequest()
        let items = engine.snapshot.candidates
        if items.isEmpty && index == 0 {
            finish()
        } else {
            var state = engine.snapshot
            if items.indices.contains(index) { state.highlighted = index; _ = engine.select(index) }
            render(input, selected: state)
        }
    }

    private func render(_ input: IMKTextInput, selected: RimeSnapshot? = nil, typed: String? = nil) {
        guard let engine else { return }
        if let text = engine.takeCommit(), !text.isEmpty {
            let replacingMarked = marked
            marked = false
            // A punctuation key can commit both the current conversion and a
            // mark. A symbol chosen from the list must be a single mark.
            if !options.autoPair || !pairs.commit(text, typed: typed, marked: replacingMarked, into: input) {
                input.insertText(text, replacementRange: selection)
            }
            if let selected, engine.snapshot.raw.isEmpty {
                didCommit(text, state: selected, input: input)
                if extra.visible { return }
            } else { prior = nil }
        }
        let state = engine.snapshot
        guard !state.raw.isEmpty else {
            if marked {
                marked = false
                input.setMarkedText("", selectionRange: NSRange(), replacementRange: selection)
            }
            hidePanel()
            return
        }
        let preedit = state.preedit.isEmpty ? state.raw : state.preedit
        marked = true
        input.setMarkedText(preedit, selectionRange: NSRange(location: min(preedit.utf16.count, max(0,state.caret ?? preedit.utf16.count)), length: 0),
                            replacementRange: selection)
        present(state, to: input)
        if feedback == nil && !engine.isIdentifier { scheduleSuggestion(state) }
    }

    private func present(_ snapshot: RimeSnapshot, to input: IMKTextInput) {
        var caret = NSRect.zero
        _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &caret)
        let panel = panel ?? CandidatePanel()
        self.panel = panel
        panel.onSelect = { [weak self] index in
            guard let self else { return }
            if self.extra.visible { self.acceptExtra(index) } else { self.select(index) }
        }
        panel.onAction = nil
        if !extra.visible && !privateMode && (engine?.isIdentifier != true || options.completion) {
            panel.onAction = { [weak self] index, action in self?.manage(index, action) }
        }
        var style = appearance
        var message = feedback
        if engine?.isIdentifier == true {
            // Digits remain literal even when multiple completions are shown.
            style.showNumbers = false
            if message == nil && snapshot.candidates.count > 1 && !style.minimal {
                message = .hint(Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
                    ? "Tab to complete    ↑↓ to select" : "Tab 补全    ↑↓ 选择")
            }
        }
        panel.display(snapshot, mode: mode, feedback: message, caret: caret, clientLevel: Int(input.windowLevel()),
                      appearance: style)
    }

    private func cancelRequest() {
        auxiliary?.cancel()
        auxiliary = nil
        request?.cancel()
        request = nil
        feedback = nil
    }

    private func rewrite(_ action: IMEAIAction, client input: IMKTextInput) {
        guard active, marked, mode == .ai, let engine else { return }
        let state = engine.snapshot
        guard state.candidates.indices.contains(state.highlighted) else { return }
        let source = state.commitPreview.isEmpty ? state.candidates[state.highlighted] : state.commitPreview
        cancelRequest()
        guard !privateMode else {
            feedback = .error("隐私输入期间无法使用 AI")
            present(state, to: input)
            return
        }
        feedback = .pending
        present(state, to: input)
        let model = self.model
        // No surrounding text, clipboard access or implicit requests on ordinary keys.
        let rewrite = rewriteText
        request = Task { @MainActor [weak self] in
            guard !Task.isCancelled, self?.active == true else { return }
            let result: IMEFeedback
            do {
                let text = try await rewrite(source, action, model)
                result = .preview(text)
            } catch {
                result = .error(error.localizedDescription)
            }
            guard !Task.isCancelled, let self, self.active, !self.privateMode, self.marked, self.mode == .ai,
                  let current = self.engine?.snapshot, current.raw == state.raw,
                  let client = self.client() else { return }
            self.request = nil
            self.feedback = result
            self.present(current, to: client)
        }
    }
}

private extension IMEComposition {
    func manage(_ index: Int, _ action: String) {
        guard active, !privateMode, marked, !extra.visible, let input = client(), let engine else { return }
        let state = engine.snapshot
        guard state.candidates.indices.contains(index) else { return }
        let word = state.candidates[index]
        cancelRequest()
        switch action {
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(word, forType: .string)
        case "lookup":
            guard let escaped = word.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                  let url = URL(string: "dict://" + escaped) else { return }
            NSWorkspace.shared.open(url)
            return
        case "phrase":
            do {
                let old = try IMEPreferences.phraseList()
                let line = engine.isIdentifier ? word : state.raw + "=" + word
                try IMEPreferences.savePhrases(line + "\n" + old)
                feedback = .hint("已存入自定义短语")
            } catch { feedback = .error("无法添加，请检查拼音编码与短语数量") }
        case "pin", "lower", "hide":
            guard let key = engine.ruleKey(index),
                  ChoiceHistory.shared.setRule(action, spelling: key, word: word) else {
                feedback = .error("该候选暂时无法调整")
                present(state, to: input)
                return
            }
            engine.refreshCandidates()
        default: return
        }
        present(engine.snapshot, to: input)
    }

    func didCommit(_ word: String, state: RimeSnapshot, input: IMKTextInput) {
        punctuation = IMEPunctuation()
        guard !privateMode, !state.candidates.isEmpty else { prior = nil; return }
        if options.statistics {
            let strokes = word.applyingTransform(.toLatin, reverse: false)?
                .filter { $0.isLetter }.count ?? word.count
            ChoiceHistory.shared.count(characters: word.count, first: state.page == 0 && state.highlighted == 0,
                                       saved: max(0,strokes - state.raw.count))
        }
        guard options.predictive, ChoiceHistory.linkable(word) else { prior = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        if let prior, now - prior.time < 8 { ChoiceHistory.shared.connect(prior.word, to: word) }
        prior = (word,now)
        let next = ChoiceHistory.shared.following(word)
        guard !next.isEmpty else { return }
        extra = IMEExtraCandidates(items: next, hint: "联想    Tab 采用    Esc 收起")
        showExtra(input)
        auxiliary = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, self.extra.command == nil else { return }
            self.discardExtra()
        }
    }

    func showExtra(_ input: IMKTextInput) {
        feedback = .hint(extra.hint)
        present(extra.snapshot(pageSize: appearance.pageSize), to: input)
    }

    func discardExtra() {
        cancelRequest()
        if extra.command != nil {
            marked = false
            client()?.setMarkedText("", selectionRange: NSRange(), replacementRange: selection)
        }
        extra = IMEExtraCandidates()
        hidePanel()
    }

    func acceptExtra(_ index: Int) {
        guard active, let input = client(), extra.visible, privateMode == wasPrivate else { return }
        let absolute = extra.index / appearance.pageSize * appearance.pageSize + index
        guard extra.items.indices.contains(absolute) else { return }
        let item = extra.items[absolute]
        if extra.command == "/help" || extra.command == "/" {
            startCommand(item, input: input)
            return
        }
        let following = extra.command == nil
        cancelRequest()
        extra = IMEExtraCandidates()
        marked = false
        hidePanel()
        input.insertText(item, replacementRange: selection)
        if following { didCommit(item, state: RimeSnapshot(candidates: [item]), input: input) }
    }

    func startCommand(_ command: String, input: IMKTextInput, amount: String? = nil) {
        cancelRequest()
        prior = nil
        punctuation = IMEPunctuation()
        engine?.clear()
        extra = IMEExtraCandidates(command: command, hint: "正在查找…")
        marked = true
        input.setMarkedText(command, selectionRange: NSRange(location: command.utf16.count, length: 0), replacementRange: selection)
        let key = String(command.prefix { !$0.isWhitespace })
        if IMEExtraCandidates.prompts[key] != nil {
            extra.hint = mode == .ai && !privateMode ? "空格后输入原文，按 Tab 生成" : "请在非隐私输入下启用 AI 模式"
            if command.last == " " && command.count == key.count + 1 { extra.hint = "输入原文    Tab 生成    Esc 取消" }
            showExtra(input)
            return
        }
        let privacy = privateMode
        showExtra(input)
        auxiliary = Task { @MainActor [weak self] in
            if command.hasPrefix("/clip") || command.hasPrefix("/file") {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled, self?.privateMode == privacy else { return }
            let result = await QuickInput.resolve((amount ?? "") + command, privateMode: privacy)
            guard !Task.isCancelled, let self, self.active, self.extra.command == command,
                  self.privateMode == privacy, let client = self.client() else { return }
            self.extra.items = amount == nil ? result.items : result.items.prefix(2).map { " " + command.uppercased() + " ≈ " + $0 }
            self.extra.hint = result.hint
            self.auxiliary = nil
            if self.extra.queuedAcceptance && !result.items.isEmpty {
                self.acceptExtra(0)
            } else {
                self.extra.queuedAcceptance = false
                self.showExtra(client)
            }
        }
    }

    func generate(_ source: String, action: IMEAIAction, input: IMKTextInput) {
        guard !privateMode, mode == .ai, !source.isEmpty else { return }
        cancelRequest()
        extra.items = []
        extra.hint = "本地处理    Esc 取消"
        showExtra(input)
        let rewrite = rewriteText, model = model, command = extra.command
        auxiliary = Task { @MainActor [weak self] in
            guard !Task.isCancelled, self?.privateMode == false else { return }
            let result: QuickInputResult
            do {
                let text = try await rewrite(source, action, model)
                result = QuickInputResult(items: [text], hint: "空格采用    Esc 取消")
            } catch { result = QuickInputResult(items: [], hint: error.localizedDescription) }
            guard !Task.isCancelled, let self, self.active, self.mode == .ai, !self.privateMode,
                  command == self.extra.command, let client = self.client() else { return }
            self.extra.items = result.items
            self.extra.hint = result.hint
            self.auxiliary = nil
            self.showExtra(client)
        }
    }

    func scheduleSuggestion(_ state: RimeSnapshot) {
        guard mode == .ai, !privateMode, options.liveTranslation || options.continuation,
              state.candidates.indices.contains(state.highlighted) else { return }
        let source = state.commitPreview.isEmpty ? state.candidates[state.highlighted] : state.commitPreview
        guard source.count >= 2, source.count <= 64 else { return }
        let rewrite = rewriteText, model = model
        let action: IMEAIAction = options.liveTranslation ? .translate : .continueText
        auxiliary?.cancel()
        auxiliary = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, self?.privateMode == false else { return }
            let result: IMEFeedback
            do { result = .suggestion(try await rewrite(source, action, model)) }
            catch { result = .error(error.localizedDescription) }
            guard !Task.isCancelled, let self, self.active, self.marked, !self.privateMode,
                  self.mode == .ai, self.engine?.snapshot.raw == state.raw, let input = self.client() else { return }
            self.feedback = result
            self.present(state, to: input)
        }
    }
}

private extension IMEComposition {
    /// nil resumes ordinary Rime handling. A passive suggestion never consumes
    /// printable keys, whitespace, digits, or normal focus navigation.
    func handleExtra(_ event: NSEvent, input: IMKTextInput, engine: RimeSession) -> Bool? {
        let code = Int(event.keyCode), text = event.characters ?? ""
        let mods = event.modifierFlags.intersection([.command,.control,.option,.shift,.capsLock])
        if extra.visible {
            if code == kVK_Escape && mods.isEmpty { discardExtra(); prior = nil; return true }
            if extra.command != nil { return commandKey(code, text, mods, input) }
            if code == kVK_Tab && mods.isEmpty { acceptExtra(extra.index % appearance.pageSize); return true }
            if mods.isEmpty && [kVK_UpArrow,kVK_DownArrow].contains(code) {
                moveExtra(code == kVK_UpArrow ? -1 : 1, input)
                return true
            }
            discardExtra()
        }
        if !marked && code == kVK_Escape { prior = nil }
        if marked && mods.isEmpty && code == kVK_ForwardDelete {
            cancelRequest()
            _ = engine.moveCaret(0)
            _ = engine.process(0xffff)
            render(input)
            return true
        }
        if marked && mods == [.control] && [kVK_ANSI_B, kVK_ANSI_F].contains(code) {
            cancelRequest()
            _ = engine.moveCaret(code == kVK_ANSI_B ? -1 : 1)
            render(input)
            return true
        }
        if engine.isIdentifier {
            if mods.isEmpty && code == kVK_Tab {
                let state = engine.snapshot
                guard state.candidates.count > 1 else { return nil }
                select(max(1, state.highlighted))
                return true
            }
            if mods.isEmpty && (code == kVK_LeftArrow || code == kVK_RightArrow) {
                _ = engine.moveCaret(code == kVK_LeftArrow ? -1 : 1)
                render(input)
                return true
            }
            return nil
        }
        if marked && mods.isEmpty && code == kVK_Tab, case .suggestion(let value) = feedback {
            cancelRequest()
            engine.clear()
            marked = false
            hidePanel()
            input.insertText(value, replacementRange: selection)
            return true
        }
        if marked && mode == .ai && !privateMode && mods == [.control,.shift] && appearance.aiShortcuts != .off {
            let commands: [Int: IMEAIAction] = [kVK_ANSI_K: .continueText, kVK_ANSI_U: .replyBrief,
                                              kVK_ANSI_I: .replyFormal, kVK_ANSI_O: .replySoft]
            if let action = commands[code] {
                if !event.isARepeat { rewrite(action, client: input) }
                return true
            }
        }
        guard mods.isSubset(of: [.shift]) else { punctuation = IMEPunctuation(); prior = nil; return nil }
        let raw = marked && text.utf8.first.map({ !(97...122).contains($0) || !punctuation.digits.isEmpty }) == true
            ? engine.snapshot.raw : ""
        if options.punctuation && (!marked || !raw.isEmpty) &&
            punctuation.direct(text, raw: raw, enabled: true) {
            if marked {
                cancelRequest()
                engine.clear()
                marked = false
                input.insertText(raw, replacementRange: selection)
                hidePanel()
            }
            prior = nil
            return false
        }
        if !marked && (text.count != 1 || text.first?.isLetter != true) { prior = nil }
        if options.autoPair, let symbol = IMEPairs.symbol(for: text),
           !marked || text.utf8.count > 1 || text == "{" || text == "}" {
            if marked { finish() }
            if !pairs.commit(symbol, typed: text, marked: false, into: input) {
                input.insertText(symbol, replacementRange: selection)
            }
            return true
        }
        guard options.quickTools, mods.isEmpty || (raw == "v" && text == "(") else { return nil }
        if !marked && (text == "/" || (text == "u" && !flypy && punctuation.digits.isEmpty)) {
            startCommand(text, input: input)
            return true
        }
        guard marked else { return nil }
        if (["i","v"].contains(raw) && text.first?.isNumber == true) || (raw == "v" && text == "(") {
            startCommand(raw + text, input: input)
            return true
        }
        // Keep already-typed digits in their original client range. Only the
        // uncommitted currency letters are replaced, never adjacent user text.
        let unit = raw + text
        if !privateMode, !punctuation.digits.isEmpty, punctuation.digits.allSatisfy(\.isNumber),
           ["usd","eur","cny","jpy","hkd","gbp","aud"].contains(unit) {
            let n = punctuation.digits
            let range = input.markedRange()
            if range.location != NSNotFound, range.location >= n.utf16.count,
               input.string(from: NSRange(location: range.location-n.utf16.count, length: n.utf16.count), actualRange: nil) == n {
                startCommand(unit, input: input, amount: n)
                return true
            }
        }
        return nil
    }

    func moveExtra(_ offset: Int, _ input: IMKTextInput) {
        guard !extra.items.isEmpty else { return }
        extra.index = min(extra.items.count - 1, max(0, extra.index + offset))
        showExtra(input)
    }

    func commandKey(_ code: Int, _ text: String, _ mods: NSEvent.ModifierFlags, _ input: IMKTextInput) -> Bool {
        guard var raw = extra.command else { return false }
        guard mods.isSubset(of: [.shift]) else { finish(); return false }
        let prompt = IMEExtraCandidates.prompts[String(raw.prefix { !$0.isWhitespace })]
        switch code {
        case kVK_Delete:
            raw.removeLast()
            if raw.isEmpty { discardExtra() } else { startCommand(raw, input: input) }
        case kVK_UpArrow, kVK_LeftArrow: moveExtra(-1,input)
        case kVK_DownArrow, kVK_RightArrow: moveExtra(1,input)
        case kVK_PageUp: moveExtra(-appearance.pageSize,input)
        case kVK_PageDown: moveExtra(appearance.pageSize,input)
        case kVK_Return, kVK_ANSI_KeypadEnter: finish()
        case kVK_Tab where prompt != nil && extra.items.isEmpty:
            if let action = prompt, let source = raw.split(separator: " ",maxSplits: 1).dropFirst().first {
                generate(String(source), action: action, input: input)
            }
        case kVK_Space where raw == "/file" || raw == "/clip":
            if extra.items.isEmpty { startCommand(raw + " ", input: input) }
            else { acceptExtra(extra.index % appearance.pageSize) }
        case kVK_Space where prompt != nil && extra.items.isEmpty:
            if raw.count < 160 { startCommand(raw + " ", input: input) }
        case kVK_Space, kVK_Tab:
            if raw == "/" && code == kVK_Space { finish() }
            else if !extra.items.isEmpty { acceptExtra(extra.index % appearance.pageSize) }
            else if auxiliary != nil {
                // Never auto-insert unseen text from history or a local file.
                extra.queuedAcceptance = !raw.hasPrefix("/clip") && !raw.hasPrefix("/file")
            }
            else if code == kVK_Space { finish() }
        default:
            if ["/help", "/date", "/time", "/tomorrow","/yesterday"].contains(raw), !extra.items.isEmpty,
               let digit = Int(text), digit > 0 && digit <= appearance.pageSize,
               raw.dropFirst().first?.isNumber != true {
                acceptExtra(digit - 1)
            } else if raw.count < 160 && text.count == 1 && text.first?.isNewline == false && text.first?.isASCII == true {
                let next = raw + text
                if ["update","user","unity","url","ui","ux","usb","upload","unit"].contains(next), let engine {
                    discardExtra()
                    for b in next.utf8 { _ = engine.process(Int(b)) }
                    render(input)
                } else { startCommand(next, input: input) }
            } else { finish(); return false }
        }
        return true
    }
}
