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
        applyPreferences()
    }

    @objc private func preferencesChanged(_ notification: Notification) {
        guard active else { return }
        applyPreferences()
        if marked, let client = client(), let engine { present(engine.snapshot, to: client) }
    }

    private func applyPreferences() {
        let newMode = IMEPreferences.mode, newFlypy = IMEPreferences.flypy, newModel = IMEPreferences.ollamaModel
        if mode != newMode || flypy != newFlypy || model != newModel { cancelRequest() }
        mode = newMode
        flypy = newFlypy
        model = newModel
        appearance = IMEPreferences.appearance
        engine?.pageSize = appearance.pageSize
        engine?.switchMode(mode)
    }

    func hidePalettes() {
        shiftTap = .idle
        cancelRequest()
        hidePanel()
    }

    func closeSession() {
        shiftTap = .idle
        active = false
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
        defer { hidePanel() }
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
        guard marked else { return }
        if let index, let range = client()?.markedRange(), NSLocationInRange(index, range) { return }
        finish()
    }

    func toggleLanguage() {
        shiftTap = .idle
        let input = client()
        if marked, let engine {
            guard let input else { return }
            // A tap during conversion means "keep the spelling". Never
            // accept an AI preview, highlight or symbol as a side effect.
            let raw = engine.snapshot.raw
            cancelRequest()
            engine.clear()
            marked = false
            input.insertText(raw, replacementRange: selection)
        }
        Self.directEnglish.toggle()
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
        if !active { activate() }
        if shiftTap.observe(event) { toggleLanguage() }
        guard event.type == .keyDown, !Self.directEnglish, RimeSession.isReady else { return false }
        if engine == nil { engine = RimeSession(pageSize: appearance.pageSize) }
        guard let engine else { return false }
        let preview: String? = {
            if case let .preview(value) = feedback { return value }
            return nil
        }()
        let key = IMEKey.resolve(code: Int(event.keyCode), text: event.characters ?? "",
                                 flags: event.modifierFlags, composing: marked, ai: mode == .ai,
                                 waiting: request != nil, previewing: preview != nil, appearance: appearance)
        switch key {
        case .pass: return false
        case .finishAndPass: finish(); return false
        case .wait: return true
        case .escape:
            if feedback == nil { engine.clear() }
            cancelRequest()
        case .commitRaw, .acceptAI:
            let text = preview ?? engine.snapshot.raw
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
            let accepted = engine.process(code)
            if !accepted {
                if marked && (0xff52...0xff56).contains(code) { render(input); return true }
                if marked { finish() }
                return false
            }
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
            if items.indices.contains(index) { _ = engine.select(index) }
            render(input)
        }
    }

    private func render(_ input: IMKTextInput) {
        guard let engine else { return }
        if let text = engine.takeCommit(), !text.isEmpty {
            marked = false
            input.insertText(text, replacementRange: selection)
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
        input.setMarkedText(preedit, selectionRange: NSRange(location: preedit.utf16.count, length: 0),
                            replacementRange: selection)
        present(state, to: input)
    }

    private func present(_ snapshot: RimeSnapshot, to input: IMKTextInput) {
        var caret = NSRect.zero
        _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &caret)
        let panel = panel ?? CandidatePanel()
        self.panel = panel
        panel.onSelect = { [weak self] in self?.select($0) }
        panel.display(snapshot, mode: mode, feedback: feedback, caret: caret, clientLevel: Int(input.windowLevel()),
                      appearance: appearance)
    }

    private func cancelRequest() {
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
        guard !IsSecureEventInputEnabled() else {
            feedback = .error("安全输入期间无法使用 AI")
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
            guard !Task.isCancelled, let self, self.active, self.marked, self.mode == .ai,
                  let current = self.engine?.snapshot, current.raw == state.raw,
                  let client = self.client() else { return }
            self.request = nil
            self.feedback = result
            self.present(current, to: client)
        }
    }
}
