#if !IME_TESTS
#error("Use the isolated IME test harness")
#endif
import AppKit
import Carbon.HIToolbox
import InputMethodKit

/// IMK uses document-relative UTF-16 offsets for replacements and offsets
/// within the new marked string for its selection. No system events are sent.
private final class PairEditor: NSObject, IMKTextInput {
    private let missing = NSRange(location: NSNotFound, length: 0)
    private(set) var text = ""
    private var caret = NSRange()
    private var marked: NSRange?

    func load(_ left: String = "", _ right: String = "") {
        text = left + right
        caret = NSRange(location: left.utf16.count, length: 0)
        marked = nil
    }

    func expect(_ left: String, _ right: String = "") {
        precondition(marked == nil && text == left + right &&
                     caret == NSRange(location: left.utf16.count, length: 0),
                     "Expected \(left)|\(right), got \(text) at \(caret), marked \(markedRange())")
    }

    private func replace(_ value: Any?, range: NSRange) -> NSRange {
        let replacement = (value as? NSAttributedString)?.string ?? (value as! String)
        let target = range.location == NSNotFound ? (marked ?? caret) : range
        precondition(Range(target, in: text) != nil, "Invalid replacement \(target) in \(text)")
        text = (text as NSString).replacingCharacters(in: target, with: replacement)
        return NSRange(location: target.location, length: replacement.utf16.count)
    }

    func insertText(_ string: Any!, replacementRange: NSRange) {
        let inserted = replace(string, range: replacementRange)
        marked = nil
        caret = NSRange(location: NSMaxRange(inserted), length: 0)
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        let inserted = replace(string, range: replacementRange)
        precondition(NSMaxRange(selectionRange) <= inserted.length)
        marked = inserted.length == 0 ? nil : inserted
        caret = NSRange(location: inserted.location + selectionRange.location, length: selectionRange.length)
    }

    func selectedRange() -> NSRange { caret }
    func markedRange() -> NSRange { marked ?? missing }
    func length() -> Int { text.utf16.count }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        guard let slice = Range(range, in: text) else { actualRange?.pointee = missing; return nil }
        actualRange?.pointee = range
        return String(text[slice])
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard let string = string(from: range, actualRange: nil) else { return nil }
        return NSAttributedString(string: string)
    }
    func insertText(_ string: Any!) { insertText(string, replacementRange: missing) }
    func characterIndex(for point: NSPoint, tracking mode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { caret.location }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: NSRectPointer!) -> [AnyHashable: Any]! {
        lineRect?.pointee = NSRect(x: 160, y: 310, width: 1, height: 16)
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "test.tactora.pairs" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "PairEditor" }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

@main struct IMEPairChecks {
    @MainActor static func main() throws {
        precondition(ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"]?.isEmpty == false)
        NSApplication.shared.setActivationPolicy(.prohibited)
        var layout = IMEAppearance()
        layout.anglePaging = true
        IMEPreferences.appearance = layout
        RimeSession.prepare {}
        precondition(RimeSession.isReady)
        let editor = PairEditor()
        let session = IMEComposition { editor }
        session.activate()
        defer { session.closeSession() }
        var time: TimeInterval = 1
        func key(_ text: String?, _ code: Int = 0, _ flags: NSEvent.ModifierFlags = [], consumed: Bool = true) {
            time += 0.05
            let e = NSEvent.keyEvent(with: text == nil ? .flagsChanged : .keyDown, location: .zero,
                                     modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
                                     characters: text ?? "", charactersIgnoringModifiers: text ?? "",
                                     isARepeat: false, keyCode: UInt16(code))!
            precondition(session.handle(e, client: editor) == consumed, "Unexpected handling for \(text ?? "Shift")")
        }
        func shift() {
            key(nil, kVK_Shift, .shift, consumed: false)
            key(nil, kVK_Shift, [], consumed: false)
        }
        func type(_ spelling: String) { for c in spelling { key(String(c)) } }
        func checkMixedCase() {
            editor.load("你好", "🍑")
            type("haer")
            key(nil, kVK_Shift, .shift, consumed: false)
            key("I", kVK_ANSI_I, .shift)
            key(nil, kVK_Shift, [], consumed: false)
            precondition(!IMEComposition.directEnglish && editor.text == "你好haerI🍑" &&
                         editor.markedRange() == NSRange(location: 2, length: 5) &&
                         editor.selectedRange() == NSRange(location: 7, length: 0))
            key(" ", kVK_Space)
            editor.expect("你好haerI", "🍑")
            type("nihao")
            key(" ", kVK_Space)
            editor.expect("你好haerI你好", "🍑")

            editor.load()
            type("hear")
            key("I", kVK_ANSI_I, .shift) // The client can omit modifier-only events.
            type("Demo_23")
            precondition(editor.text == "hearIDemo_23" && editor.markedRange().length == 12)
            key("\r", kVK_Return)
            editor.expect("hearIDemo_23")
        }
        checkMixedCase()
        print("PASS: Shift+I keeps haerI editable, accepts additional letters and digits, and resumes Chinese")
        func underscore(composing: Bool = true) {
            key(nil, kVK_Shift, .shift, consumed: false)
            key("_", kVK_ANSI_Minus, .shift, consumed: composing)
            if !composing { editor.insertText("_") }
            key(nil, kVK_Shift, [], consumed: false)
            precondition(!IMEComposition.directEnglish)
        }
        func checkIdentifier() {
            editor.load("你好", "🍑")
            type("nihao")
            underscore()
            var literal = "nihao_"
            for c in "1231" {
                precondition(editor.markedRange() == NSRange(location: 2, length: literal.utf16.count))
                key(String(c))
                literal.append(c)
            }
            precondition(editor.text == "你好nihao_1231🍑" &&
                         editor.markedRange() == NSRange(location: 2, length: 10) &&
                         editor.selectedRange() == NSRange(location: 12, length: 0))
            key(" ", kVK_Space)
            editor.expect("你好nihao_1231", "🍑")
            type("nihao")
            precondition(editor.markedRange().location == 12)
            key(" ", kVK_Space)
            editor.expect("你好nihao_1231你好", "🍑")
        }
        checkIdentifier()
        editor.load("你好")
        type("nihao")
        underscore()
        underscore()
        type("Ab09")
        precondition(editor.text == "你好nihao__Ab09")
        key("\u{1b}", kVK_Escape)
        editor.expect("你好")
        type("foo")
        underscore()
        type("bar")
        key("\r", kVK_Return)
        editor.expect("你好foo_bar")
        editor.load()
        type("nihao_12")
        key("", kVK_LeftArrow)
        key("0", kVK_ANSI_0)
        precondition(editor.text == "nihao_102" && editor.selectedRange().location == 8)
        key("", kVK_ForwardDelete)
        key("", kVK_Delete)
        key("", kVK_Delete)
        precondition(editor.text == "nihao_" && editor.markedRange() == NSRange(location: 0, length: 6))
        key("", kVK_Delete)
        key(" ", kVK_Space)
        editor.expect("你好")
        editor.load()
        type("ni_hao")
        for _ in 0..<3 { key("", kVK_LeftArrow) }
        key("", kVK_Delete)
        key(" ", kVK_Space)
        editor.expect("你好")
        editor.load()
        type("nihao")
        key(" ", kVK_Space)
        underscore(composing: false)
        editor.expect("你好_")
        type("shijie")
        precondition(editor.markedRange().location == 3)
        key(" ", kVK_Space)
        editor.expect("你好_世界")
        editor.load()
        type("foo")
        key("\r", kVK_Return)
        underscore(composing: false)
        for c in "bar" {
            key(String(c), consumed: false)
            editor.insertText(String(c))
        }
        key(" ", kVK_Space, consumed: false)
        editor.expect("foo_bar")
        print("PASS: underscore keeps an editable ASCII identifier, digits, Esc, Return and next Chinese phrase")

        let keyboardPairs = [
            ("[", "]", "【", "】", kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, false),
            ("(", ")", "（", "）", kVK_ANSI_9, kVK_ANSI_0, true),
            ("{", "}", "｛", "｝", kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, true),
            ("<", ">", "《", "》", kVK_ANSI_Comma, kVK_ANSI_Period, true),
            ("\"", "\"", "“", "”", kVK_ANSI_Quote, kVK_ANSI_Quote, true),
            ("'", "'", "‘", "’", kVK_ANSI_Quote, kVK_ANSI_Quote, false)
        ]
        for (left, right, open, close, leftCode, rightCode, shifted) in keyboardPairs {
            editor.load("甲🍑", "🧭乙")
            key(left, leftCode, shifted ? .shift : [])
            editor.expect("甲🍑" + open, close + "🧭乙")
            key(right, rightCode, shifted ? .shift : [])
            editor.expect("甲🍑" + open + close, "🧭乙")
        }
        for pair in ["【】", "「」", "『』", "〈〉", "〔〕", "〖〗", "［］"] {
            editor.load()
            key(String(pair.first!))
            editor.expect(String(pair.first!), String(pair.last!))
            key(String(pair.last!))
            editor.expect(pair)
        }
        // Candidate insertion uses literal symbols, including ASCII pairs.
        let literal = IMEPairs()
        for (left, right) in IMEPairs.pairs {
            editor.load("🍑", "乙")
            precondition(literal.commit(left, typed: nil, marked: false, into: editor))
            editor.expect("🍑" + left, right + "乙")
            precondition(literal.commit(right, typed: nil, marked: false, into: editor))
            editor.expect("🍑" + left + right, "乙")
        }
        editor.load()
        key("[", kVK_ANSI_LeftBracket)
        type("nihao")
        key("]", kVK_ANSI_RightBracket)
        editor.expect("【你好】")
        editor.load()
        key("[", kVK_ANSI_LeftBracket)
        key("(", kVK_ANSI_9, .shift)
        editor.expect("【（", "）】")
        type("nihao")
        key(" ", kVK_Space)
        editor.expect("【（你好", "）】")
        key(")", kVK_ANSI_0, .shift)
        key("]", kVK_ANSI_RightBracket)
        editor.expect("【（你好）】")
        key("]", kVK_ANSI_RightBracket)
        editor.expect("【（你好）】】")
        editor.load()
        type("nihao")
        key("[", kVK_ANSI_LeftBracket)
        editor.expect("你好【", "】")
        key("]", kVK_ANSI_RightBracket)
        editor.expect("你好【】")
        editor.load()
        type("xi")
        key("'", kVK_ANSI_Quote)
        type("an")
        precondition(editor.markedRange().location == 0 && !editor.text.contains("‘"))
        key(">", kVK_ANSI_Period, .shift)
        key("<", kVK_ANSI_Comma, .shift)
        precondition(editor.markedRange().location == 0 && !editor.text.contains("《"))
        key("\u{1b}", kVK_Escape)
        editor.expect("")
        shift()
        precondition(IMEComposition.directEnglish)
        func englishKey(_ text: String, _ code: Int, shifted: Bool, consumed: Bool = true) {
            if shifted { key(nil, kVK_Shift, .shift, consumed: false) }
            key(text, code, shifted ? .shift : [], consumed: consumed)
            if shifted { key(nil, kVK_Shift, [], consumed: false) }
            precondition(IMEComposition.directEnglish)
        }
        for (left, right, _, _, leftCode, rightCode, shifted) in keyboardPairs {
            editor.load()
            englishKey(left, leftCode, shifted: shifted)
            editor.expect(left, right)
            key("n", kVK_ANSI_N, consumed: false)
            editor.insertText("n")
            englishKey(right, rightCode, shifted: shifted)
            editor.expect(left + "n" + right)
        }
        englishKey("_", kVK_ANSI_Minus, shifted: true, consumed: false)
        for prefix in ["don", "I", "James", "2026"] {
            editor.load(prefix)
            key("'", kVK_ANSI_Quote, consumed: false)
            editor.expect(prefix)
        }
        editor.load("🍑", "乙")
        key("'", kVK_ANSI_Quote)
        editor.expect("🍑'", "'乙")
        editor.load()
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, .function] {
            key("'", kVK_ANSI_Quote, flags, consumed: false)
        }
        key(">", kVK_ANSI_Period, .shift, consumed: false)
        key(",", kVK_ANSI_Comma, consumed: false)
        editor.expect("")
        shift()
        precondition(!IMEComposition.directEnglish)
        key("[", kVK_ANSI_LeftBracket, .command, consumed: false)
        key("[", kVK_ANSI_LeftBracket, .option, consumed: false)
        editor.expect("")
        type("https")
        key(":", kVK_ANSI_Semicolon, .shift, consumed: false)
        for c in "//host/a_b/[a]" { key(String(c), consumed: false) }
        key(" ", kVK_Space, consumed: false)
        editor.expect("https")
        session.closeSession()
        var options = IMEOptions.load()
        precondition(options.autoPair)
        options.autoPair = false
        options.punctuation = false
        try options.save()
        session.activate()
        checkMixedCase()
        checkIdentifier()
        editor.load()
        key("[", kVK_ANSI_LeftBracket)
        editor.expect("【")
        shift()
        editor.load()
        for (left, _, _, _, code, _, shifted) in keyboardPairs {
            englishKey(left, code, shifted: shifted, consumed: false)
        }
        editor.expect("")
        print("PASS: paired punctuation, nested pinyin, UTF-16 caret, closer skip, 6 English pairs, contractions, shortcuts, URL, apostrophe, paging and opt-out")
    }
}
