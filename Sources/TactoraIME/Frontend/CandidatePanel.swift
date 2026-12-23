import AppKit

private let useEnglish = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true

extension IMEMode {
    var menuTitle: String {
        switch self {
        case .light: return useEnglish ? "Light · Rime Ice" : "轻量 · 雾凇拼音"
        case .smart: return useEnglish ? "Smart · Wanxiang" : "智能 · 万象拼音"
        case .ai: return useEnglish ? "AI · Local assistant" : "AI · 本地助手"
        }
    }
}

enum IMEFeedback {
    case pending, preview(String), error(String), hint(String), suggestion(String)

    var hint: String {
        switch self {
        case .suggestion: return useEnglish ? "Tab to accept    Esc to dismiss" : "Tab 采用    Esc 收起"
        case .hint(let hint): return hint
        case .pending: return useEnglish ? "Processing locally   Esc to cancel" : "正在本地处理   Esc 取消"
        case .preview: return useEnglish ? "Space to insert   Esc to cancel" : "空格或回车上屏   Esc 返回"
        case let .error(description): return description
        }
    }
}

// Keep the insertion point in the client app when a candidate is clicked.
final class CandidatePanel: NSPanel {
    private let surface = IMECandidateView()
    private var languageTimer: Timer?
    var candidateRows: [[Int]] { surface.candidateRows }
    var onAction: ((Int, String) -> Void)? {
        didSet { surface.onAction = onAction }
    }
    var onSelect: ((Int) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        surface.onSelect = { [weak self] in self?.onSelect?($0) }
        contentView = surface
    }

    private func cancelLanguageHint() {
        languageTimer?.invalidate()
        languageTimer = nil
        ignoresMouseEvents = false
    }

    func dismiss() {
        cancelLanguageHint()
        orderOut(nil)
        // Reuse the window without retaining the previous text or AI preview.
        surface.clear()
    }

    // Reuse the same non-activating window. A new composition must cancel
    // the pending dismissal before it replaces the language indicator.
    func showLanguage(english: Bool, caret: NSRect, clientLevel: Int, appearance: IMEAppearance) {
        cancelLanguageHint()
        guard let (safe, anchor) = placement(caret, clientLevel) else { return }
        ignoresMouseEvents = true
        let label = english ? "EN" : "中"
        surface.setAccessibilityLabel(label)
        let size = surface.renderLanguage(label, style: appearance)
        present(size, anchor, safe)
        languageTimer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
    }

    func display(_ state: RimeSnapshot, mode: IMEMode, feedback: IMEFeedback?, caret: NSRect, clientLevel: Int,
                 appearance: IMEAppearance = .init()) {
        cancelLanguageHint()
        guard let (safe, anchor) = placement(caret, clientLevel) else { return }
        surface.setAccessibilityLabel(mode.menuTitle)
        let hint = feedback?.hint ?? ""
        var preview: String?
        var isError = false
        if case .preview(let text) = feedback { preview = text }
        if case .suggestion(let text) = feedback { preview = text }
        if case .error = feedback { isError = true }
        let size = surface.render(words: state.candidates.isEmpty ? [state.raw] : state.candidates,
                                  highlighted: state.highlighted, page: state.page,
                                  hint: hint, isError: isError, preview: preview, style: appearance, available: safe.size)
        present(size, anchor, safe)
    }

    private func placement(_ caret: NSRect, _ clientLevel: Int) -> (NSRect, NSRect)? {
        let screens = NSScreen.screens
        let near = screens.first { $0.frame.contains(caret.origin) && caret != .zero }
        let mouse = NSEvent.mouseLocation
        guard let screen = near ?? screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return nil }
        let anchor = near != nil ? caret : NSRect(origin: mouse, size: .zero)
        let safe = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        level = .init(rawValue: max(NSWindow.Level.popUpMenu.rawValue, min(NSWindow.Level.screenSaver.rawValue, clientLevel + 1)))
        return (safe, anchor)
    }

    private func present(_ size: NSSize, _ anchor: NSRect, _ safe: NSRect) {
        setFrame(Self.position(size: size, anchor: anchor, safe: safe), display: true)
        invalidateShadow()
        if !isVisible { orderFrontRegardless() }
    }

    static func position(size: NSSize, anchor: NSRect, safe: NSRect) -> NSRect {
        let below = anchor.minY - size.height - 5
        let above = anchor.maxY + 5
        let y = below >= safe.minY ? below : min(above, safe.maxY - size.height)
        let x = min(anchor.minX - 9, safe.maxX - size.width)
        return NSRect(x: max(safe.minX, x), y: max(safe.minY, y), width: size.width, height: size.height)
    }
}
