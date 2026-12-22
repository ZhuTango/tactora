#if !IME_TESTS
#error("Build with IME_TESTS and an isolated TACTORA_IME_ROOT")
#endif
import AppKit
import InputMethodKit
import Carbon.HIToolbox

private final class TestInput: NSObject, IMKTextInput {
    var marked = ""
    var committed = ""
    func insertText(_ string: Any!, replacementRange: NSRange) {
        committed.append(string as! String)
        marked = ""
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marked = string as! String
    }
    func selectedRange() -> NSRange { NSRange() }
    func markedRange() -> NSRange { NSRange(location: 0, length: marked.utf16.count) }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { nil }
    func length() -> Int { committed.count }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { 0 }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect.pointee = NSRect(x: 160, y: 310, width: 1, height: 16)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "test.tactora.fakeinput" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "TactoraTestClient" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
    func insertText(_ string: Any!) { insertText(string, replacementRange: NSRange()) }
}

@main struct IMEFrontendChecks {
    @MainActor static func main() throws {
        precondition(ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"] != nil)
        _ = NSApplication.shared
        RimeSession.prepare {}
        precondition(RimeSession.isReady)
        let sender = TestInput()
        var session = IMEComposition(rewrite: { text, action, _ in
            try await Task.sleep(nanoseconds: 20_000_000)
            return "AI-\(action.rawValue)-\(text)"
        }, client: { sender })
        session.activate()

        func send(_ text: String, code: Int = 0, flags: NSEvent.ModifierFlags = [], consume: Bool = true) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                                        isARepeat: false, keyCode: UInt16(code))!
            let result = session.handle(event, client: sender)
            precondition(result == consume, "Unexpected event handling for \(code) \(text)")
        }
        func type(_ text: String) {
            for c in text { send(String(c)) }
        }
        func visiblePanel() -> CandidatePanel? {
            NSApp.windows.compactMap { $0 as? CandidatePanel }.first(where: { $0.isVisible })
        }
        func visibleCandidates() -> [NSButton] {
            visiblePanel()?.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
        }
        func wait(timeout: TimeInterval = 3, for predicate: () -> Bool) {
            let limit = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            precondition(predicate(), "Timed out waiting for UI")
        }
        func waitForMode(_ mode: IMEMode) {
            wait {
                let labels = visiblePanel()?.contentView?.subviews.compactMap { $0 as? NSTextField } ?? []
                return labels.contains { $0.stringValue == mode.menuTitle }
            }
        }
        func previewText() -> String? {
            let scroll = visiblePanel()?.contentView?.subviews.compactMap { $0 as? NSScrollView }.first
            return (scroll?.documentView as? NSTextField)?.stringValue
        }
        func waitForPreview() {
            wait { previewText() != nil }
        }
        func space() { send(" ", code: kVK_Space) }
        func escape() { send("\u{1b}", code: kVK_Escape) }
        func check(_ expected: String) {
            precondition(sender.committed == expected && sender.marked.isEmpty, "Unexpected commit \(sender.committed), marked \(sender.marked)")
            sender.committed = ""
        }
        send("a", flags: .command, consume: false)
        send("A", flags: .shift, consume: false)
        send("3", consume: false)
        send(" ", code: kVK_Space, consume: false)
        type("nihao")
        space()
        check("你好")
        type("nihao")
        send("\r", code: kVK_Return)
        check("nihao")
        type("ni")
        send("\u{7f}", code: kVK_Delete)
        precondition(!sender.marked.isEmpty)
        escape()
        check("")
        type("ni")
        let firstPage = visibleCandidates().map(\.toolTip)
        precondition(firstPage.count == 5 && firstPage[0] == "你")
        send("=")
        precondition(visibleCandidates().map(\.toolTip) != firstPage)
        send("-")
        precondition(visibleCandidates().map(\.toolTip) == firstPage)
        send("", code: kVK_DownArrow)
        space()
        check(firstPage[1]!)
        type("ni")
        // The previous selection can change subsequent rankings.
        let currentFirst = visibleCandidates()[0].toolTip!
        send("", code: kVK_DownArrow)
        send("", code: kVK_UpArrow)
        space()
        check(currentFirst)
        type("ni")
        let currentThird = visibleCandidates()[2].toolTip!
        send("3", code: kVK_ANSI_3)
        check(currentThird)
        type("nihao")
        visibleCandidates()[0].performClick(nil)
        check("你好")
        send(",")
        check("，")
        type("zhongguo")
        IMEPreferences.mode = .smart
        waitForMode(.smart)
        precondition(!sender.marked.isEmpty)
        space()
        check("中国")
        type("nihao")
        session.finish()
        check("你好")
        IMEPreferences.mode = .ai
        type("nihao")
        waitForMode(.ai)
        send("¡", code: kVK_ANSI_1, flags: .option)
        space()
        precondition(sender.committed.isEmpty)
        waitForPreview()
        precondition(sender.committed.isEmpty)
        space()
        check("AI-correct-你好")
        type("nihao")
        send("™", code: kVK_ANSI_2, flags: .option)
        waitForPreview()
        escape()
        space()
        check("你好")
        type("nihao")
        send("£", code: kVK_ANSI_3, flags: .option)
        session.finish()
        session.closeSession()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(visiblePanel() == nil)
        check("你好")
        // Optional integration path with the real dictionaries and local model.
        // Keep the text client inside this process and all data in the test root.
        let env = ProcessInfo.processInfo.environment
        if let model = env["IME_TEST_GGUF"] {
            try IMEAIModel.install(URL(fileURLWithPath: model))
            if let grammar = env["IME_TEST_GRAM"] { try IMEModel.install(URL(fileURLWithPath: grammar)) }
            session = IMEComposition(rewrite: { text, action, _ in
                precondition(text == "今天下午开会" && action == .translate)
                return try await IMEStandaloneAI.rewrite(text, action: action)
            }, client: { sender })
            session.activate()
            type("jintianxiawukaihui")
            waitForMode(.ai)
            precondition(visibleCandidates().first?.toolTip == "今天下午开会")
            send("£", code: kVK_ANSI_3, flags: .option)
            wait(timeout: 22) { previewText() != nil }
            let translation = previewText()!
            precondition(translation.range(of: "[a-zA-Z]", options: .regularExpression) != nil)
            precondition(sender.committed.isEmpty && !sender.marked.isEmpty)
            space()
            check(translation)
            session.closeSession()
            print("Local Qwen option-3 preview and insertion passed: \(translation)")
        }
        let safe = NSRect(x: -1200, y: 20, width: 1200, height: 800)
        for caret in [NSPoint(x: -1, y: 22), NSPoint(x: -1200, y: 800)] {
            let frame = CandidatePanel.position(size: NSSize(width: 400, height: 80),
                                                anchor: NSRect(origin: caret, size: NSSize(width: 1, height: 16)),
                                                safe: safe)
            precondition(safe.contains(frame))
        }
        print("IME frontend checks passed")
    }
}
