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
    case pending, preview(String), error(String)

    var hint: String {
        switch self {
        case .pending: return useEnglish ? "Processing locally   Esc to cancel" : "正在本地处理   Esc 取消"
        case .preview: return useEnglish ? "Space to insert   Esc to cancel" : "空格或回车上屏   Esc 返回"
        case let .error(description): return description
        }
    }
}

private final class CandidateButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class CandidateSurface: NSVisualEffectView {
    override var isFlipped: Bool { true }
}

// Keep the insertion point in the client app when a candidate is clicked.
final class CandidatePanel: NSPanel {
    private let surface = CandidateSurface()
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
        surface.material = .popover
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 11
        surface.layer?.masksToBounds = true
        contentView = surface
    }

    func dismiss() {
        orderOut(nil)
        // Reuse the window without retaining the previous text or AI preview.
        surface.subviews.forEach { $0.removeFromSuperview() }
    }

    @objc private func choose(_ sender: NSButton) { onSelect?(sender.tag) }

    func display(_ state: RimeSnapshot, mode: IMEMode, feedback: IMEFeedback?, caret: NSRect, clientLevel: Int) {
        let screens = NSScreen.screens
        let near = screens.first { $0.frame.contains(caret.origin) && caret != .zero }
        let mouse = NSEvent.mouseLocation
        guard let screen = near ?? screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let anchor = near != nil ? caret : NSRect(origin: mouse, size: .zero)
        let safe = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        level = .init(rawValue: max(NSWindow.Level.popUpMenu.rawValue, min(NSWindow.Level.screenSaver.rawValue, clientLevel + 1)))
        let size = layoutContent(state, mode: mode, feedback: feedback, available: safe.size)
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

    private func layoutContent(_ state: RimeSnapshot, mode: IMEMode, feedback: IMEFeedback?,
                               available: NSSize) -> NSSize {
        surface.subviews.forEach { $0.removeFromSuperview() }
        let margin: CGFloat = 7
        let limit = max(80, min(620, available.width) - 2 * margin)
        let header = NSTextField(labelWithString: mode.menuTitle)
        header.font = .systemFont(ofSize: 12, weight: .medium)
        header.textColor = .labelColor.withAlphaComponent(0.8)
        let index = NSTextField(labelWithString: useEnglish ? "Page \(state.page + 1)" : "第 \(state.page + 1) 页")
        index.alignment = .right
        index.textColor = .labelColor.withAlphaComponent(0.8)
        index.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        index.isHidden = (state.page == 0 && state.isLastPage)
        let footnote = feedback?.hint ?? (mode == .ai
            ? (useEnglish ? "⌥1 Correct     ⌥2 Polish     ⌥3 Translate" : "⌥1 纠错     ⌥2 润色     ⌥3 翻译") : "")
        let footer = NSTextField(wrappingLabelWithString: footnote)
        footer.font = .systemFont(ofSize: 12)
        footer.textColor = .labelColor.withAlphaComponent(0.8)
        if case .error = feedback { footer.textColor = .systemOrange }
        var width = min(limit, max(182, ceil(footer.intrinsicContentSize.width) + 14))
        var y: CGFloat = 28
        if case let .preview(text) = feedback {
            let preview = NSTextField(wrappingLabelWithString: text)
            preview.font = .systemFont(ofSize: 16)
            index.isHidden = true
            let singleLine = (text as NSString).size(withAttributes: [.font: preview.font!]).width
            width = max(width, min(limit, 450, ceil(singleLine) + 28))
            preview.preferredMaxLayoutWidth = width - 20
            let fullHeight = ceil(preview.intrinsicContentSize.height) + 6
            let height = min(fullHeight, max(42, available.height * 0.4))
            let scroll = NSScrollView(frame: NSRect(x: margin + 6, y: y, width: width - 12, height: height))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = fullHeight > height
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            preview.frame = NSRect(x: 0, y: 0, width: width - 12, height: fullHeight)
            scroll.documentView = preview
            surface.addSubview(scroll)
            preview.scrollToVisible(NSRect(x: 0, y: preview.isFlipped ? 0 : fullHeight - 1, width: 1, height: 1))
            y += height
        } else {
            var x: CGFloat = 0
            let candidates = state.candidates.isEmpty ? [state.raw] : state.candidates
            for (offset, word) in candidates.enumerated() {
                let highlighted = state.highlighted == offset
                let item = CandidateButton(title: "", target: self, action: #selector(choose(_:)))
                item.tag = offset
                item.isBordered = false
                item.bezelStyle = .regularSquare
                item.setButtonType(.momentaryChange)
                item.wantsLayer = true
                item.layer?.cornerRadius = 6
                item.layer?.backgroundColor = highlighted ? NSColor.controlAccentColor.cgColor : nil
                let color: NSColor = highlighted ? .alternateSelectedControlTextColor : .labelColor
                let title = NSMutableAttributedString(string: "\(offset + 1)  ", attributes: [
                    .foregroundColor: color.withAlphaComponent(0.77),
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                ])
                title.append(NSAttributedString(string: word, attributes: [
                    .foregroundColor: color, .font: NSFont.systemFont(ofSize: 17, weight: .medium)
                ]))
                let itemWidth = min(limit, ceil(title.size().width) + 20)
                if x > 0 && x + itemWidth > limit { x = 0; y += 34 }
                item.frame = NSRect(x: x + margin, y: y, width: itemWidth, height: 32)
                item.attributedTitle = title
                item.lineBreakMode = .byTruncatingTail
                item.toolTip = word
                item.setAccessibilityLabel(title.string)
                surface.addSubview(item)
                width = max(width, x + itemWidth)
                x += itemWidth + 2
            }
            y += 32
        }
        header.frame = NSRect(x: margin + 6, y: 7, width: width - 65, height: 17)
        index.frame = NSRect(x: margin + width - 58, y: 8, width: 53, height: 17)
        surface.addSubview(header)
        surface.addSubview(index)
        if !footnote.isEmpty {
            footer.preferredMaxLayoutWidth = width - 12
            let height = ceil(footer.intrinsicContentSize.height)
            footer.frame = NSRect(x: margin + 6, y: y + 5, width: width - 12, height: height)
            surface.addSubview(footer)
            y += height + 7
        }
        return NSSize(width: width + 2 * margin, height: y + margin)
    }
}
