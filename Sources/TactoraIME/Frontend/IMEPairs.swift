import AppKit
import InputMethodKit

final class IMEPairs {
    static let pairs: [String: String] = [
        "（": "）", "【": "】", "《": "》", "〈": "〉", "“": "”", "‘": "’",
        "「": "」", "『": "』", "〔": "〕", "〖": "〗", "［": "］", "｛": "｝",
        "〘": "〙", "〚": "〛", "〝": "〞", "﹁": "﹂", "﹃": "﹄", "﹙": "﹚",
        "﹛": "﹜", "﹝": "﹞", "«": "»", "‹": "›", "⟨": "⟩", "⟪": "⟫",
        "＜": "＞", "﹤": "﹥", "⟦": "⟧", "⟮": "⟯", "⌈": "⌉", "⌊": "⌋",
        "❨": "❩", "❪": "❫", "❬": "❭", "❮": "❯", "❰": "❱", "❲": "❳", "❴": "❵",
        "︵": "︶", "︷": "︸", "︹": "︺", "︻": "︼", "︽": "︾", "︿": "﹀", "﹇": "﹈",
        "(": ")", "[": "]", "{": "}", "<": ">", "\"": "\"", "'": "'"
    ]
    private static let closing = Set(pairs.values)
    private static let keys = ["[": "【", "]": "】", "(": "（", ")": "）", "{": "｛", "}": "｝",
                               "<": "《", ">": "》", "\"": "“", "'": "‘"]
    private static let selection = NSRange(location: NSNotFound, length: NSNotFound)

    static func symbol(for text: String) -> String? {
        if let symbol = keys[text] { return symbol }
        return pairs[text] != nil || closing.contains(text) ? text : nil
    }

    func commitEnglish(_ event: NSEvent, into input: IMKTextInput) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty,
              let text = event.characters, Self.keys[text] != nil else { return false }
        // Keep the literal ASCII mark, including Shift+comma and Shift+quote.
        return commit(text, typed: nil, marked: false, english: true, into: input)
    }

    /// Returns false for ordinary text and clients without document positions.
    /// All offsets in IMK are UTF-16 offsets, including the start of a preedit.
    func commit(_ text: String, typed: String?, marked: Bool, english: Bool = false, into input: IMKTextInput) -> Bool {
        guard let last = text.last else { return false }
        let mark = String(last)
        let fromKey = typed.flatMap(Self.symbol)
        let quote = typed == "\"" || typed == "'"
        guard Self.pairs[mark] != nil || Self.closing.contains(mark),
              text == mark || fromKey == mark || (quote && fromKey.flatMap({ Self.pairs[$0] }) == mark)
        else { return false }
        let symbol = quote ? (fromKey ?? mark) : mark
        let right = Self.pairs[symbol]
        let range = marked ? input.markedRange() : input.selectedRange()
        guard range.location >= 0, range.location < NSNotFound - text.utf16.count - 1,
              range.length >= 0, range.length < NSNotFound - range.location else { return false }

        // A closing key may also confirm pending pinyin. Inspect only the
        // matching mark immediately after that preedit, never a selection.
        if (marked || range.length == 0) && (right == nil || quote || right == symbol) {
            let match = right ?? symbol
            let next = NSRange(location: NSMaxRange(range), length: match.utf16.count)
            if Self.matches(match, at: next, in: input) {
                let prefix = String(text.dropLast())
                let target = NSRange(location: range.location + prefix.utf16.count, length: next.length)
                if marked { input.insertText(prefix, replacementRange: Self.selection) }
                if let app = bufferedClient(input) {
                    moveAfterKey(in: input, app: app, caret: target.location, check: match,
                                 at: target, place: match)
                } else {
                    Self.place(match, replacing: target, in: input)
                }
                return true
            }
        }
        guard let right else { return false }
        // An existing closing quote wins above. Otherwise leave the apostrophe
        // in words such as "don't" or "I'm" to the English text client.
        if english && symbol == "'" && range.length == 0 && range.location > 0 {
            let previous = NSRange(location: range.location - 1, length: 1)
            var actual = NSRange(location: NSNotFound, length: 0)
            if let value = input.string(from: previous, actualRange: &actual), actual == previous,
               let c = value.last, c.isASCII && (c.isLetter || c.isNumber) { return false }
        }
        let left = mark == symbol ? text : String(text.dropLast()) + symbol
        if let app = bufferedClient(input) {
            // Chromium coalesces commits from one keyDown, even if they target
            // different ranges. Commit in reading order and move after delivery.
            input.insertText(left + right, replacementRange: Self.selection)
            let pair = symbol + right
            let end = range.location + left.utf16.count + right.utf16.count
            moveAfterKey(in: input, app: app, caret: end, check: pair,
                         at: NSRange(location: end - pair.utf16.count, length: pair.utf16.count), place: symbol)
        } else {
            // IMK ignores an empty marked string. Commit the closer first and
            // finish the opener in front of it, leaving no active composition.
            input.insertText(right, replacementRange: Self.selection)
            Self.place(left, replacing: NSRange(location: range.location, length: 0), in: input)
        }
        return true
    }

    private var pending: UUID?
    func cancel() { pending = nil }

    private func bufferedClient(_ input: IMKTextInput) -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, id == input.bundleIdentifier() else { return nil }
        if ["com.openai.codex", "org.chromium.Chromium", "company.thebrowser.Browser",
            "com.brave.Browser", "com.vivaldi.Vivaldi"].contains(id) ||
            id.hasPrefix("com.google.Chrome") || id.hasPrefix("com.microsoft.edgemac") {
            return app
        }
        // Other Electron editors package their own copy of the Chromium runtime.
        guard let url = app.bundleURL else { return nil }
        let path = url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path
        return FileManager.default.fileExists(atPath: path) ? app : nil
    }

    private func moveAfterKey(in input: IMKTextInput, app: NSRunningApplication, caret: Int,
                              check: String, at range: NSRange, place text: String) {
        let ticket = UUID()
        pending = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
            guard let self, self.pending == ticket else { return }
            self.pending = nil
            guard app.isActive, !app.isTerminated,
                  input.selectedRange() == NSRange(location: caret, length: 0),
                  Self.matches(check, at: range, in: input) else { return }
            Self.place(text, replacing: NSRange(location: range.location, length: text.utf16.count), in: input)
        }
    }

    private static func matches(_ text: String, at range: NSRange, in input: IMKTextInput) -> Bool {
        var actual = NSRange(location: NSNotFound, length: 0)
        return input.string(from: range, actualRange: &actual) == text && actual == range
    }

    private static func place(_ text: String, replacing range: NSRange, in input: IMKTextInput) {
        input.setMarkedText(text, selectionRange: NSRange(location: text.utf16.count, length: 0),
                            replacementRange: range)
        input.insertText(text, replacementRange: selection)
    }
}
