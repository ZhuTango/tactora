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
    @MainActor private static func checkShift() {
        let input = TestInput()
        let session = IMEComposition { input }
        session.activate()
        var time: TimeInterval = 1
        func event(_ code: Int, _ flags: NSEvent.ModifierFlags, _ text: String? = nil,
                   after interval: TimeInterval = 0.05, consumed: Bool = false) {
            time += interval
            let key = NSEvent.keyEvent(with: text == nil ? .flagsChanged : .keyDown, location: .zero,
                                       modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
                                       characters: text ?? "", charactersIgnoringModifiers: text ?? "",
                                       isARepeat: false, keyCode: UInt16(code))!
            precondition(session.handle(key, client: input) == consumed, "Wrong Shift handling for \(code) at \(time)")
        }
        func tap(_ code: Int) { event(code, .shift); event(code, []) }
        func compose() {
            for c in "nihao" { event(kVK_ANSI_N, [], String(c), consumed: true) }
            precondition(!input.marked.isEmpty && input.committed.isEmpty)
        }
        func visiblePanel() -> CandidatePanel? {
            NSApp.windows.compactMap { $0 as? CandidatePanel }.first(where: { $0.isVisible })
        }

        // The client receives ordinary English keystrokes unchanged, with
        // no marked text, punctuation conversion, candidate or AI shortcut.
        tap(kVK_Shift)
        precondition(visiblePanel()?.contentView?.accessibilityLabel() == "EN")
        precondition(visiblePanel()?.ignoresMouseEvents == true && visiblePanel()?.canBecomeKey == false)
        event(kVK_ANSI_N, [], "n")
        event(kVK_ANSI_Comma, [], ",")
        event(kVK_ANSI_Minus, [], "-")
        event(kVK_ANSI_Equal, [], "=")
        event(kVK_ANSI_Equal, .shift, "+")
        event(kVK_Space, [], " ")
        event(kVK_ANSI_1, [], "1")
        event(kVK_RightShift, .shift)
        event(kVK_ANSI_J, [.shift, .control], "J")
        event(kVK_RightShift, [])
        event(kVK_ANSI_A, [], "a")
        precondition(input.marked.isEmpty && input.committed.isEmpty)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(visiblePanel() == nil)
        session.closeSession()
        session.activate()
        event(kVK_ANSI_N, [], "n")
        tap(kVK_RightShift)
        precondition(visiblePanel()?.contentView?.accessibilityLabel() == "中")

        // Holding, overlapping shifts, shortcuts, shifted capitals and
        // losing focus between down and up must all leave Chinese active.
        event(kVK_Shift, .shift)
        event(kVK_Shift, [], after: 1)
        precondition(!IMEComposition.directEnglish)
        event(kVK_Shift, .shift)
        event(kVK_RightShift, .shift)
        event(kVK_Shift, .shift)
        event(kVK_RightShift, [])
        precondition(!IMEComposition.directEnglish)
        event(kVK_Shift, .shift)
        event(kVK_Command, [.command, .shift])
        event(kVK_Command, .shift)
        event(kVK_Shift, [])
        precondition(!IMEComposition.directEnglish)
        event(kVK_Shift, .shift)
        event(kVK_ANSI_A, .shift, "A")
        event(kVK_Shift, [])
        precondition(!IMEComposition.directEnglish)
        event(kVK_Shift, .shift)
        session.closeSession()
        session.activate()
        event(kVK_Shift, [])
        compose()
        event(kVK_Shift, .shift)
        event(kVK_ANSI_Period, .shift, ">", consumed: true)
        event(kVK_Shift, [])
        precondition(!input.marked.isEmpty && input.committed.isEmpty)
        tap(kVK_RightShift)
        precondition(input.marked.isEmpty && input.committed == "nihao")
        input.committed = ""
        event(kVK_ANSI_Comma, [], ",")
        tap(kVK_Shift)
        compose()
        // The previous toast's timer must not dismiss the next live menu.
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(visiblePanel()?.ignoresMouseEvents == false && visiblePanel()?.candidateRows.isEmpty == false)
        event(kVK_Space, [], " ", consumed: true)
        precondition(input.marked.isEmpty && input.committed == "你好")
        input.committed = ""
        compose()
        session.pointerDown(at: 1)
        precondition(!input.marked.isEmpty && input.committed.isEmpty)
        event(kVK_Shift, .shift)
        session.pointerDown(at: 50)
        event(kVK_Shift, [])
        precondition(input.marked.isEmpty && input.committed == "你好" && !IMEComposition.directEnglish)
        session.closeSession()
        print("PASS: Shift toggles English passthrough, preserves raw spelling and ignores chords, holds and lost focus")
    }

    private static func checkAIShortcuts() {
        var appearance = IMEAppearance()
        precondition(appearance.aiShortcuts == .controlLetters)
        let letters = [kVK_ANSI_J, kVK_ANSI_R, kVK_ANSI_Y]
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3]
        let actions: [IMEAIAction] = [.correct, .polish, .translate]
        let presets = [appearance.aiShortcuts, .optionLetters, .controlDigits]
        for style in presets + [.off] {
            appearance.aiShortcuts = style
            func key(_ code: Int, _ flags: NSEvent.ModifierFlags, composing: Bool = true,
                     ai: Bool = true) -> IMEKey {
                // A non-US layout can supply an unrelated character for a modified key.
                IMEKey.resolve(code: code, text: "§", flags: flags, composing: composing,
                               ai: ai, waiting: false, previewing: false, appearance: appearance)
            }
            for i in actions.indices {
                precondition(key(digits[i], .option) == .finishAndPass)
                precondition(key(digits[i], .option, composing: false) == .pass)
                for binding in presets {
                    let code = binding == .controlDigits ? digits[i] : letters[i]
                    let flags: NSEvent.ModifierFlags = binding == .optionLetters
                        ? [.option, .shift] : [.control, .shift]
                    let expected: IMEKey = style == binding ? .rewrite(actions[i]) : .finishAndPass
                    precondition(key(code, flags) == expected)
                    precondition(key(code, flags, composing: false) == .pass)
                    precondition(key(code, flags, ai: false) == .finishAndPass)
                    precondition(key(code, flags.union(.command)) == .finishAndPass)
                }
            }
        }
        print("PASS: AI shortcut presets, disabled state and passthrough of Option-1/2/3")
    }

    @MainActor static func main() throws {
        precondition(ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"] != nil)
        checkAIShortcuts()
        _ = NSApplication.shared
        RimeSession.prepare {}
        precondition(RimeSession.isReady)
        checkShift()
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
            let buttons = visiblePanel()?.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
            return buttons.sorted { $0.tag < $1.tag }
        }
        func wait(timeout: TimeInterval = 3, for predicate: () -> Bool) {
            let limit = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            precondition(predicate(), "Timed out waiting for UI")
        }
        func waitForMode(_ mode: IMEMode) {
            wait { visiblePanel()?.contentView?.accessibilityLabel() == mode.menuTitle }
            let labels = visiblePanel()?.contentView?.subviews.compactMap { $0 as? NSTextField } ?? []
            precondition(labels.isEmpty, "An idle first page should only show candidates")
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
        send("", code: kVK_PageDown)
        precondition(visibleCandidates().map(\.toolTip) != firstPage)
        send("", code: kVK_PageUp)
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

        // Exercise the actual panel and the marked client together. Rime learns
        // from each selection, so take the expected word from each fresh menu.
        func nextRow() { send(">", code: kVK_ANSI_Period, flags: .shift) }
        func previousRow() { send("<", code: kVK_ANSI_Comma, flags: .shift) }
        func acceptCandidate(_ index: Int) {
            let word = visibleCandidates()[index].toolTip!
            space()
            check(word)
        }
        type("ni")
        let single = visibleCandidates().map(\.toolTip)
        precondition(visiblePanel()?.candidateRows == [[0, 1, 2, 3, 4]])
        nextRow()
        precondition(visibleCandidates().map(\.toolTip) != single)
        previousRow()
        precondition(visibleCandidates().map(\.toolTip) == single)
        send("", code: kVK_RightArrow)
        var layout = IMEAppearance()
        layout.pageSize = 8
        layout.perRow = 3
        layout.commaPaging = true
        IMEPreferences.appearance = layout
        let grid = [[0, 1, 2], [3, 4, 5], [6, 7]]
        wait { visiblePanel()?.candidateRows == grid }
        let buttons = visibleCandidates()
        precondition(buttons.map(\.tag) == Array(0..<8))
        precondition(buttons.map(\.toolTip).prefix(5).elementsEqual(single))
        let actualRows = Dictionary(grouping: buttons, by: { $0.frame.minY })
        precondition(actualRows.keys.sorted().map { actualRows[$0]!.map(\.tag) } == grid)
        precondition(!sender.marked.isEmpty && sender.committed.isEmpty)
        nextRow()
        acceptCandidate(4) // Kept the same column after changing layout mid-composition.
        type("ni")
        send("", code: kVK_RightArrow)
        send("", code: kVK_RightArrow)
        send(">")
        nextRow()
        acceptCandidate(7) // The final row is one candidate shorter.
        type("ni")
        let pageOne = visibleCandidates().map(\.toolTip)
        send("", code: kVK_RightArrow)
        nextRow()
        nextRow()
        nextRow()
        let pageTwo = visibleCandidates().map(\.toolTip)
        precondition(pageOne != pageTwo && pageTwo.count >= 2)
        send(",", code: kVK_ANSI_Comma)
        precondition(visibleCandidates().map(\.toolTip) == pageOne)
        send(".", code: kVK_ANSI_Period)
        precondition(visibleCandidates().map(\.toolTip) == pageTwo)
        send("", code: kVK_PageUp)
        precondition(visibleCandidates().map(\.toolTip) == pageOne)
        send("", code: kVK_PageDown)
        precondition(visibleCandidates().map(\.toolTip) == pageTwo)
        acceptCandidate(1)
        type("ni")
        let backTo = visibleCandidates().map(\.toolTip)
        send("", code: kVK_PageDown)
        send(",", code: kVK_ANSI_Comma, flags: .shift) // Physical shortcut, unshifted text.
        precondition(visibleCandidates().map(\.toolTip) == backTo)
        acceptCandidate(6)
        type("ni")
        let eighth = visibleCandidates()[7].toolTip!
        send("8", code: kVK_ANSI_8)
        check(eighth)
        type("ni")
        let seventh = visibleCandidates()[6]
        let clickedWord = seventh.toolTip!
        seventh.performClick(nil)
        check(clickedWord)
        // Unmodified punctuation keeps working outside a composition.
        send(",", code: kVK_ANSI_Comma)
        check("，")
        nextRow()
        check("》")
        for (symbol, code, shifted) in [("-", kVK_ANSI_Minus, false),
                                       ("=", kVK_ANSI_Equal, false),
                                       ("+", kVK_ANSI_Equal, true), ("-", kVK_ANSI_KeypadMinus, false),
                                       ("+", kVK_ANSI_KeypadPlus, false)] {
            let flags: NSEvent.ModifierFlags = shifted ? .shift : []
            send(symbol, code: code, flags: flags, consume: false)
            check("")
            type("ni")
            send("", code: kVK_PageDown)
            let word = visibleCandidates()[0].toolTip!
            send(symbol, code: code, flags: flags, consume: false)
            check(word)
            precondition(visiblePanel() == nil)
        }
        print("PASS: minus, equals and plus pass to the client after confirming the current page's candidate")
        send("_", code: kVK_ANSI_Minus, flags: .shift, consume: false)
        check("")
        type("ni")
        send("", code: kVK_PageDown)
        send("", code: kVK_DownArrow)
        let page = visibleCandidates().map(\.toolTip)
        send("_", code: kVK_ANSI_Minus, flags: .shift)
        precondition(sender.marked == "ni_" && visibleCandidates().map(\.toolTip) == ["ni_"])
        send("\u{7f}", code: kVK_Delete)
        precondition(visibleCandidates().map(\.toolTip) == page)
        space()
        check(page[1]!)
        type("nihao")
        send("_", code: kVK_ANSI_Minus, flags: .shift)
        type("1231")
        precondition(sender.committed.isEmpty && sender.marked == "nihao_1231")
        precondition(visibleCandidates().map(\.toolTip) == ["nihao_1231"])
        visibleCandidates()[0].performClick(nil)
        check("nihao_1231")
        precondition(visiblePanel() == nil)
        type("foo_bar")
        session.finish()
        check("foo_bar")
        print("PASS: underscore preserves the raw candidate and marked range, page, highlight, click and blur")
        type("test_feature")
        space()
        check("test_feature")
        session.closeSession()
        session.activate()
        type("test_")
        precondition(visibleCandidates().map(\.toolTip) == ["test_", "test_feature"],
                     "Missing confirmed identifier for test_: \(visibleCandidates().map(\.toolTip))")
        send("\t", code: kVK_Tab)
        check("test_feature")
        type("test_")
        send("2", code: kVK_ANSI_2)
        precondition(sender.marked == "test_2" && sender.committed.isEmpty)
        escape()
        check("")
        print("PASS: confirmed identifier persists across sessions, Tab accepts and digits remain literal")
        do {
            let learning = ChoiceHistory.shared
            func candidates(_ prefix: String) -> [String] {
                type(prefix)
                precondition(sender.marked == prefix && sender.committed.isEmpty)
                return visibleCandidates().compactMap(\.toolTip)
            }
            type("test_case")
            send("\r", code: kVK_Return)
            check("test_case")
            type("testXother")
            space()
            check("testXother")
            type("test_cancelled")
            escape()
            precondition(candidates("test_") == ["test_", "test_feature", "test_case"])
            send("", code: kVK_DownArrow)
            send("", code: kVK_DownArrow)
            space()
            check("test_case")
            precondition(candidates("test_c") == ["test_c", "test_case"])
            visibleCandidates()[1].performClick(nil)
            check("test_case")
            precondition(candidates("test_")[1] == "test_case")
            send("", code: kVK_DownArrow)
            session.finish()
            check("test_") // Losing focus never accepts a longer suggestion.
            precondition(learning.undo())
            precondition(learning.forget("identifier:test_case", word: "test_case"))
            precondition(candidates("test_") == ["test_", "test_feature"])
            visiblePanel()?.onAction?(1, "hide")
            precondition(visibleCandidates().map(\.toolTip) == ["test_"])
            escape()
            precondition(learning.setRule("", spelling: "identifier:test_feature", word: "test_feature"))
            session.closeSession()
            let phrases = "test_manual\ntf=test_custom"
            try IMEPreferences.savePhrases(phrases)
            let loaded = try IMEPreferences.phraseList()
            precondition(loaded == phrases)
            session.activate()
            precondition(candidates("test_") == ["test_", "test_manual", "test_custom", "test_feature"])
            escape()
            session.togglePrivate()
            precondition(candidates("test_") == ["test_"])
            type("private")
            space()
            check("test_private")
            session.togglePrivate()
            session.closeSession()
            var config = IMEOptions.load()
            config.completion = false
            try config.save()
            session.activate()
            precondition(candidates("test_") == ["test_"])
            type("disabled")
            space()
            check("test_disabled")
            session.closeSession()
            config.completion = true
            try config.save()
            try IMEPreferences.savePhrases("")
            session.activate()
            precondition(candidates("test_") == ["test_", "test_feature"])
            escape()
            precondition(candidates("foo_") == ["foo_"]) // The earlier blur was not a confirmation.
            escape()
            precondition(IMEIdentifier.key("ghp_example") == nil && IMEIdentifier.key("test_") == nil)
            print("PASS: identifier ranking, click, blur, cancellation, custom phrases, hiding, undo, forget, privacy and opt-out")
        }
        for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
            type("haer")
            send(String(letter), flags: .shift)
            let identifier = "haer" + String(letter)
            precondition(sender.committed.isEmpty && sender.marked == identifier)
            precondition(visibleCandidates().map(\.toolTip) == [identifier])
            escape()
            check("")
        }
        type("nihao")
        let original = visibleCandidates().map(\.toolTip)
        send("I", code: kVK_ANSI_I, flags: .shift)
        send("\u{7f}", code: kVK_Delete)
        precondition(visibleCandidates().map(\.toolTip) == original)
        space()
        check("你好")
        print("PASS: all 26 uppercase suffixes keep the spelling, Esc cancels and Backspace restores pinyin")
        layout.anglePaging = false
        layout.commaPaging = false
        for character in "<>,.".utf8 {
            let key = IMEKey.resolve(code: 0, text: String(UnicodeScalar(character)), flags: [],
                                     composing: true, ai: false, waiting: false, previewing: false,
                                     appearance: layout)
            precondition(key == .send(Int(character)))
        }
        type("ni")
        IMEPreferences.appearance = IMEAppearance()
        wait { visiblePanel()?.candidateRows == [[0, 1, 2, 3, 4]] }
        escape()
        check("")
        print("PASS: adjustable grid, row and page navigation, punctuation, number keys and clicks")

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
        send("J", code: kVK_ANSI_J, flags: [.control, .shift])
        nextRow() // AI work and its preview must survive an accidental row command.
        space()
        precondition(sender.committed.isEmpty)
        waitForPreview()
        precondition(sender.committed.isEmpty)
        previousRow()
        let preview = previewText()
        precondition(preview != nil)
        IMEPreferences.appearance = layout
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(previewText() == preview && !sender.marked.isEmpty)
        space()
        check("AI-correct-你好")
        IMEPreferences.appearance = IMEAppearance()
        type("nihao")
        send("R", code: kVK_ANSI_R, flags: [.control, .shift])
        waitForPreview()
        escape()
        space()
        check("你好")
        type("nihao")
        send("Y", code: kVK_ANSI_Y, flags: [.control, .shift])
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
            send("Y", code: kVK_ANSI_Y, flags: [.control, .shift])
            wait(timeout: 22) { previewText() != nil }
            let translation = previewText()!
            precondition(translation.range(of: "[a-zA-Z]", options: .regularExpression) != nil)
            precondition(sender.committed.isEmpty && !sender.marked.isEmpty)
            space()
            check(translation)
            session.closeSession()
            print("Local Qwen Control-Shift-Y preview and insertion passed: \(translation)")
        }
        let safe = NSRect(x: -1200, y: 20, width: 1200, height: 800)
        for caret in [NSPoint(x: -1, y: 22), NSPoint(x: -1200, y: 800)] {
            let frame = CandidatePanel.position(size: NSSize(width: 400, height: 80),
                                                anchor: NSRect(origin: caret, size: NSSize(width: 1, height: 16)),
                                                safe: safe)
            precondition(safe.contains(frame))
        }

        // A strong full spelling can otherwise keep the second candidate
        // buried indefinitely, even when the user always picks it for "d".
        IMEPreferences.mode = .smart
        IMEPreferences.flypy = false
        do {
            let seed = RimeSession()
            for _ in 0..<32 {
                for byte in "deng".utf8 { precondition(seed.process(Int(byte))) }
                precondition(seed.process(0x20) && seed.takeCommit() == "等")
            }
        }
        session.activate()
        type("d")
        precondition(visibleCandidates().prefix(2).map(\.toolTip) == ["等", "的"])
        send("2", code: kVK_ANSI_2)
        check("的")
        type("d")
        precondition(visibleCandidates().first?.toolTip == "的", "Selecting #2 must promote it for d")
        visibleCandidates()[0].performClick(nil)
        check("的")
        session.closeSession()
        session.activate()
        type("d")
        let ranked = visibleCandidates().map(\.toolTip)
        precondition(ranked.first == "的", "Explicit abbreviation choices must outrank full-spelling history")
        precondition(ranked.filter { $0 == "的" }.count == 1)
        // Browsing a different page and cancelling must not teach a choice.
        send("", code: kVK_RightArrow)
        send("", code: kVK_PageDown)
        precondition(visibleCandidates().map(\.toolTip) != ranked)
        send("", code: kVK_PageUp)
        precondition(visibleCandidates().map(\.toolTip) == ranked)
        escape()
        check("")
        type("d")
        precondition(visibleCandidates().map(\.toolTip) == ranked)
        space()
        check("的")
        // Continuing to type must replace the abbreviation's ranking, and
        // editing back to the abbreviation must restore its own preference.
        type("deng")
        precondition(visibleCandidates().first?.toolTip == "等")
        for _ in 0..<3 { send("", code: kVK_Delete) }
        precondition(visibleCandidates().first?.toolTip == "的")
        send("\r", code: kVK_Return)
        check("d")
        for i in 0..<4 {
            type("d")
            if i == 1 {
                precondition(visibleCandidates().first?.toolTip == "的", "An occasional choice must not erase a habit")
            }
            visibleCandidates().first { $0.toolTip == "等" }!.performClick(nil)
            check("等")
        }
        type("d")
        precondition(visibleCandidates().first?.toolTip == "等", "New habits must overtake older choices")
        send("", code: kVK_DownArrow)
        acceptCandidate(1)
        session.closeSession()
        print("PASS: abbreviation learning, cross-session ranking, cancellation and changing preferences")

        session.activate()
        type("haha")
        let words = visibleCandidates().prefix(2).map { $0.toolTip! }
        precondition(words.first == "哈哈" && visibleCandidates()[2].toolTip == "😂")
        send("3", code: kVK_ANSI_3)
        check("😂")
        for _ in 0..<4 {
            type("haha")
            let candidates = visibleCandidates()
            precondition(candidates.prefix(2).map { $0.toolTip! } == words)
            candidates.dropFirst(2).first { $0.toolTip == "🤣" }!.performClick(nil)
            check("🤣")
        }
        session.closeSession()
        session.activate()
        type("haha")
        let learned = visibleCandidates().map { $0.toolTip! }
        precondition(learned.prefix(2).elementsEqual(words) && learned[2] == "🤣")
        send("", code: kVK_RightArrow)
        send("", code: kVK_RightArrow)
        escape()
        check("")
        type("haha")
        precondition(visibleCandidates().map { $0.toolTip! } == learned)
        send("", code: kVK_RightArrow)
        send("", code: kVK_RightArrow)
        space()
        check(learned[2])
        type("haha")
        send("", code: kVK_RightArrow)
        send("", code: kVK_RightArrow)
        send("!", code: kVK_ANSI_1, flags: .shift)
        check("🤣！")
        type("haha")
        space()
        check(words[0])
        // Even a frequent emoji must not displace a new text preference.
        type("haha")
        send("2", code: kVK_ANSI_2)
        check(words[1])
        type("haha")
        precondition(visibleCandidates().first?.toolTip == words[1])
        send("3", code: kVK_ANSI_3)
        check("🤣")
        type("haha")
        space()
        check(words[1])
        type("jiantou")
        send("3", code: kVK_ANSI_3)
        check("→")
        type("aixin")
        visibleCandidates().dropFirst(2).first { $0.toolTip == "❤️" }!.performClick(nil)
        check("❤️")
        session.closeSession()
        print("PASS: emoji and symbols, text priority across sessions, number keys, clicks and space")
        let history = ChoiceHistory.shared
        let sampleKey = "pinyin:fs"
        history.record("发送",spelling:sampleKey,nativeIndex:1,corrected:true)
        history.record("方式",spelling:sampleKey,nativeIndex:0,corrected:true)
        precondition(history.ranked(sampleKey).first?.word == "方式")
        precondition(history.undo() && !history.undo() && history.ranked(sampleKey).first?.word == "发送")
        precondition(history.setRule("pin",spelling:sampleKey,word:"发送"))
        let matches = try history.entries(matching:"fs")
        precondition(matches.contains { $0.word == "发送" && $0.action == "pin" })
        history.connect("出发", to:"北京")
        history.connect("出发", to:"北京")
        precondition(history.following("出发").first == "北京")
        try IMEPreferences.savePhrases("fc=方寸")
        let data = try history.backup()
        precondition(history.forget(sampleKey,word:"发送"))
        try IMEPreferences.savePhrases("")
        let beforeRestore = try history.restore(data)
        let restored = try IMEPreferences.phraseList()
        precondition(FileManager.default.fileExists(atPath:beforeRestore.path) && restored == "fc=方寸")
        precondition(history.ranked(sampleKey).first?.word == "发送" && history.rules(sampleKey)["发送"] == "pin")
        do { try history.restore(Data("{}".utf8)); preconditionFailure() } catch {}
        precondition(history.rules(sampleKey)["发送"] == "pin")
        print("PASS: rule search, undo, phrase and ranking backup, automatic snapshot and malformed input")

        IMEPreferences.mode = .smart
        var options = IMEOptions()
        try options.save()
        session = IMEComposition(rewrite: { text, action, _ in
            try await Task.sleep(nanoseconds: 20_000_000)
            return "AI-\(action.rawValue)-\(text)"
        }, client: { sender })
        session.activate()
        for (raw, target) in [("apiwendang","API文档"),("gaixiaapi","改下API"),
                             ("jintainxiawukaihui","今天下午开会"),("jtxwkh","今天下午开会"),
                             ("mingchaochangli","鸣潮长离"),("fangcunshurufa","方寸输入法")] {
            type(raw)
            precondition(visibleCandidates().first?.toolTip == target, raw)
            space()
            check(target)
        }
        type("niho")
        send("b", code:kVK_ANSI_B, flags:.control)
        type("a")
        space()
        check("你好")
        type("mingtian")
        space()
        check("明天")
        precondition(visibleCandidates().first?.toolTip == "上午")
        send("\t",code:kVK_Tab)
        check("上午")
        type("mingtian")
        space()
        check("明天")
        send("8",code:kVK_ANSI_8,consume:false)
        precondition(visiblePanel() == nil)
        type("ni")
        let promoted = visibleCandidates()[1].toolTip!
        visiblePanel()?.onAction?(1,"pin")
        precondition(visibleCandidates()[0].toolTip == promoted)
        visiblePanel()?.onAction?(0,"hide")
        precondition(!visibleCandidates().contains { $0.toolTip == promoted })
        escape()
        check("")
        precondition(history.setRule("", spelling:"pinyin:ni",word:promoted))
        type("https")
        send(":",flags:.shift,consume:false)
        check("https")
        for c in "//site.com" { send(String(c), consume:false) }
        send(" ",code:kVK_Space,consume:false)
        send("1",consume:false)
        send(".",consume:false)
        send("3",consume:false)
        send(" ",code:kVK_Space,consume:false)
        for (raw,target) in [("v12*3","36"),("i123.45","壹佰贰拾叁元肆角伍分"), ("umumu","林"),("/uhspn","木")] {
            type(raw)
            wait { visibleCandidates().first?.toolTip == target }
            space()
            check(target)
        }
        type("/help")
        wait { visibleCandidates().first?.toolTip == "/date  日期" }
        visibleCandidates()[0].performClick(nil)
        precondition(sender.marked == "/date" && sender.committed.isEmpty)
        escape()
        check("")
        type("/file")
        escape()
        type("nihao")
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.25))
        precondition(visibleCandidates().first?.toolTip == "你好")
        escape()
        print("PASS: actual key events and panel for spelling, caret, next word, rules, URLs, tools, cancelled search")

        let measured = history.totals(days:1)
        precondition(measured.characters > 0 && measured.commits > 0 && measured.minutes > 0)
        let before = try history.entries(limit:-1)
        session.togglePrivate()
        type("nihao")
        precondition(visiblePanel()?.onAction == nil)
        space()
        check("你好")
        type("/clip")
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.25))
        precondition(!visibleCandidates().contains { $0.toolTip != "/clip" })
        escape()
        let after = try history.entries(limit:-1)
        precondition(before == after && history.totals(days:1) == measured)
        session.togglePrivate()
        session.closeSession()
        let app = "test.tactora.fakeinput"
        options.applications[app] = .init(language:.english,isPrivate:true)
        try options.save()
        session.activate()
        precondition(session.privateMode && IMEComposition.directEnglish)
        send("a",consume:false)
        session.closeSession()
        options.applications[app] = .init(language:.chinese)
        options.liveTranslation = true
        try options.save()
        IMEPreferences.mode = .ai
        session.activate()
        precondition(!session.privateMode && !IMEComposition.directEnglish)
        type("nihao")
        waitForPreview()
        send("\t",code:kVK_Tab)
        check("AI-translate-你好")
        type("nihao")
        space()
        check("你好")
        for (code,action) in [(kVK_ANSI_K,"continueText"),(kVK_ANSI_U,"replyBrief"),
                              (kVK_ANSI_I,"replyFormal"),(kVK_ANSI_O,"replySoft")] {
            type("nihao")
            send("X",code:code,flags:[.control,.shift])
            waitForPreview()
            space()
            check("AI-" + action + "-你好")
        }
        session.closeSession()
        precondition(history.clearStats() && history.totals(days:1) == ChoiceHistory.Totals())
        print("PASS: app privacy, statistics isolation, live translation, Space passthrough, reply and continuation controls")
        print("IME frontend checks passed")
    }
}
