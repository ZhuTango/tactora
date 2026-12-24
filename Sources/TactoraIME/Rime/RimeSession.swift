import Foundation
import Carbon.HIToolbox

struct RimeSnapshot {
    var raw = ""
    var preedit = ""
    var candidates = [String]()
    var highlighted = 0
    var page = 0
    var isLastPage = true
    var commitPreview = ""
    var caret: Int?
}

/// Serialized by the IMK event loop. The packaged, precompiled dictionaries
/// remain read-only. Only this IME's own user dictionary lives outside the app.
final class RimeSession {
    private static var prepared = false
    private(set) static var isReady = false
    private let api = rime_get_api()!.pointee
    private var id: RimeSessionId = 0
    private var probe: RimeSessionId = 0
    private var pending: String?
    private(set) var schema = ""
    private(set) var error: String?
    var pageSize: Int
    private var options: IMEOptions
    private var requestedPrivate = false
    private var privateMode = false
    private var lexicon: InputLexicon
    private var editCaret: Int?
    // Keep Rime's spelling, page and highlight intact under the literal
    // preedit. Removing the last non-pinyin character can resume them without replay.
    private var identifier: String? { didSet { refreshIdentifiers() } }
    private var identifierWords = [String]()
    private var identifierIndex = 0
    var isIdentifier: Bool { identifier != nil }

    // Project native and added text onto one lazy list. Retaining the native
    // index preserves partial conversion when the candidate is only a prefix.
    private struct Text {
        let word: String
        let native: Int?
    }
    private var projected = false
    private var texts = [Text]()
    private var consumed = 0
    private var exhausted = false
    private var skip = Set<String>()
    private var transient = Set<String>()
    private var partial = false
    private var symbols = SymbolSuggestions()
    private var addedCommit: String?
    private var selection: (spelling: String, word: String, native: Int, corrected: Bool)?
    private var customCodes: Set<String>?
    private var customIdentifiers = [String]()

    private func loadPhrasesIfNeeded() {
        guard !privateMode, customCodes == nil else { return }
        customCodes = []
        guard let list = try? IMEPreferences.phraseList() else { return }
        for row in list.split(separator: "\n") {
            let fields = row.split(separator: "=", maxSplits: 1)
            if fields.count == 2 { customCodes?.insert(String(fields[0])) }
            if let word = fields.last, IMEIdentifier.key(String(word)) != nil {
                customIdentifiers.append(String(word))
            }
        }
    }

    // Rebuild on edits, not when drawing or moving through the candidates.
    // The original spelling always stays first and is the only blur result.
    private func refreshIdentifiers() {
        identifierIndex = 0
        guard let identifier else { identifierWords = []; return }
        identifierWords = [identifier]
        guard options.completion, !privateMode, !IsSecureEventInputEnabled() else { return }
        loadPhrasesIfNeeded()
        identifierWords += ChoiceHistory.shared.identifierCompletions(identifier, custom: customIdentifiers,
                                                                      limit: pageSize - 1)
    }

    private var raw: String {
        guard id != 0, let input = api.get_input(id) else { return "" }
        return String(cString: input)
    }

    private func spelling(_ input: String) -> String? {
        loadPhrasesIfNeeded()
        guard !partial, (1...32).contains(input.utf8.count),
              input.utf8.allSatisfy({ (97...122).contains($0) }),
              privateMode || customCodes?.contains(input) != true else { return nil }
        return (schema.contains("_flypy") ? "flypy:" : "pinyin:") + input
    }

    private func native(_ position: Int) -> Int? {
        if !projected { return position }
        guard texts.indices.contains(position) else { return nil }
        return texts[position].native
    }

    private func nativeWords(at start: Int, count: Int) -> [Text] {
        var it = RimeCandidateListIterator()
        guard count > 0, api.candidate_list_from_index(id, &it, Int32(start)) != 0 else { return [] }
        defer { api.candidate_list_end(&it) }
        var result = [Text]()
        while result.count < count, api.candidate_list_next(&it) != 0, let text = it.candidate.text {
            result.append(Text(word: String(cString: text), native: start + result.count))
        }
        return result
    }

    // Resolve and filter later pages lazily. A hidden or pinned word may have
    // come from page 20: filtering only the first page would reintroduce it.
    private func extend(to count: Int) {
        while !exhausted && texts.count < count {
            let batch = max(count - texts.count, pageSize)
            let words = nativeWords(at: consumed, count: batch)
            consumed += words.count
            exhausted = words.count < batch
            texts += words.filter { !skip.contains($0.word) }
        }
    }

    private func candidates(at start: Int, count: Int) -> [String] {
        let first = symbols.textIndex(start)
        let end = symbols.textIndex(start + count)
        if projected { extend(to: end) }
        let words = projected ? texts : nativeWords(at: first, count: end - first)
        var items = [String]()
        for position in start..<(start + count) {
            if let symbol = symbols.symbol(at: position) {
                items.append(symbol)
            } else {
                let index = symbols.textIndex(position) - (projected ? 0 : first)
                guard words.indices.contains(index) else { break }
                items.append(words[index].word)
            }
        }
        return items
    }

    private func move(to position: Int) -> Bool {
        guard position >= 0 else { return false }
        let start = position / pageSize * pageSize
        let count = candidates(at: start, count: pageSize).count
        guard count > 0 else { return false }
        let target = min(position, start + count - 1)
        if !symbols.slots.contains(target), let index = native(symbols.textIndex(target)) {
            guard api.highlight_candidate(id, index) != 0 else { return false }
            symbols.cursor = nil
        } else {
            symbols.cursor = target
        }
        return true
    }

    private func resetOrder() {
        projected = false
        symbols = SymbolSuggestions()
        texts.removeAll(keepingCapacity: true)
        skip.removeAll(keepingCapacity: true)
        transient.removeAll(keepingCapacity: true)
        consumed = 0
        exhausted = false
    }

    // Never mutate the composing session to inspect another spelling.
    // The auxiliary session has no personal dictionary or custom phrases.
    private func convert(_ code: String) -> String? {
        if probe == 0 {
            let session = api.create_session()
            guard session != 0 else { return nil }
            guard api.select_schema(session, schema + "_private") != 0 else {
                _ = api.destroy_session(session)
                return nil
            }
            api.set_option(session, "incognito_mode", 1)
            probe = session
        }
        defer { api.clear_composition(probe) }
        guard api.set_input(probe, code) != 0 else { return nil }
        var it = RimeCandidateListIterator()
        guard api.candidate_list_begin(probe, &it) != 0 else { return nil }
        defer { api.candidate_list_end(&it) }
        guard api.candidate_list_next(&it) != 0, let value = it.candidate.text else { return nil }
        let word = String(cString: value)
        return word.unicodeScalars.allSatisfy { (0x3400...0x9fff).contains($0.value) } ? word : nil
    }

    private func rank(_ input: String) {
        resetOrder()
        guard let key = spelling(input) else { return }
        let flypy = schema.contains("_flypy")
        let extra = lexicon.suggest(input, options: options, flypy: flypy, lookup: convert)
        transient = extra.transient
        let choices = privateMode ? [] : ChoiceHistory.shared.ranked(key)
        let rules = privateMode ? [:] : ChoiceHistory.shared.rules(key)
        defer {
            if input.utf8.count >= 2 {
                let first = candidates(at: 0, count: 2)
                symbols.populate(input: input, words: first, flypy: flypy,
                                 spelling: key, privateMode: privateMode)
            }
        }
        guard !choices.isEmpty || !rules.isEmpty || !extra.first.isEmpty || !extra.alternatives.isEmpty else {
            return
        }
        projected = true
        let limit = min(256, max(10, (choices.map(\.index).max() ?? 0) + 5))
        let words = nativeWords(at: 0, count: limit)
        consumed = words.count
        exhausted = consumed < limit
        let pinned = rules.filter { $0.value == "pin" }.keys.sorted()
        let leading = pinned + (choices.map(\.word) + extra.first).filter { rules[$0] == nil }
        var seen = Set<String>()
        func add(_ word: String) {
            guard !word.isEmpty, seen.insert(word).inserted else { return }
            texts.append(words.first { $0.word == word } ?? Text(word: word, native: nil))
        }
        leading.forEach(add)
        let normal = words.filter { rules[$0.word] == nil }
        if texts.isEmpty, let first = normal.first { add(first.word) }
        for word in extra.alternatives where rules[word] == nil { add(word) }
        for text in normal { add(text.word) }
        for text in words where rules[text.word] == "lower" { add(text.word) }
        let lowered = choices.map(\.word) + extra.first + extra.alternatives
        for word in lowered where rules[word] == "lower" { add(word) }
        skip = seen.union(rules.filter { $0.value == "hide" }.keys)
        extend(to: 1)
        if let first = texts.first {
            if let index = first.native { _ = api.highlight_candidate(id, index) }
            else { symbols.cursor = 0 }
        }
    }

    func refreshCandidates() {
        if isIdentifier { refreshIdentifiers(); return }
        guard !raw.isEmpty, !partial else { return }
        _ = api.highlight_candidate(id, 0)
        rank(raw)
    }

    func ruleKey(_ index: Int) -> String? {
        guard !privateMode, !IsSecureEventInputEnabled() else { return nil }
        let state = snapshot
        guard state.candidates.indices.contains(index) else { return nil }
        if isIdentifier { return IMEIdentifier.key(state.candidates[index]) }
        guard !transient.contains(state.candidates[index]),
              let key = spelling(state.raw) else { return nil }
        return (symbols.slots.contains(state.page * pageSize + index) ? "symbols:" : "") + key
    }

    private func choose(_ state: RimeSnapshot, index: Int, space: Bool) -> Bool {
        selection = nil
        guard state.candidates.indices.contains(index) else { return false }
        let position = state.page * pageSize + index
        let word = state.candidates[index]
        let key = privateMode || transient.contains(word) ? nil : spelling(state.raw)
        let symbol = symbols.slots.contains(position)
        let underlying = symbol ? nil : native(symbols.textIndex(position))
        if let underlying {
            let accepted = space ? api.process_key(id, 0x20, 0) : api.select_candidate(id, underlying)
            guard accepted != 0 else { return false }
            resetOrder()
            partial = !raw.isEmpty
        } else {
            clear()
            addedCommit = word
        }
        editCaret = nil
        if !partial, let key {
            selection = ((symbol ? "symbols:" : "") + key, word, underlying ?? position,
                         position != (symbol ? 2 : 0))
        }
        return true
    }
    static func prepare(completion: @escaping () -> Void) {
        guard !prepared else { completion(); return }
        prepared = true
        var shared = Bundle.main.resourceURL!.appendingPathComponent("Rime")
        #if IME_TESTS
        if let path = ProcessInfo.processInfo.environment["TACTORA_IME_RESOURCES"] {
            shared = URL(fileURLWithPath: path)
        }
        #endif
        let user = IMEPreferences.dataDirectory
        do {
            try IMEPreferences.makeDirectory(user)
            guard FileManager.default.fileExists(atPath: shared.appendingPathComponent("build/default.yaml").path)
            else { throw CocoaError(.fileReadNoSuchFile) }
            // No deployment or model inference on startup. IMK can handle the
            // first key immediately after the server enters its run loop.
            SymbolSuggestions.load(from: shared)
            SpellingModel.load(from: shared)
            isReady = TRInitialize(shared.path, user.path) != 0
        } catch { isReady = false }
        if !isReady { NSLog("Unable to initialize the Tactora input engine") }
        completion()
    }

    init(pageSize: Int = IMEPreferences.appearance.pageSize) {
        self.pageSize = pageSize
        let config = IMEOptions.load()
        options = config
        lexicon = InputLexicon(packs: config.packs)
        privateMode = IsSecureEventInputEnabled()
        guard Self.isReady else { error = "输入引擎未就绪"; return }
        id = api.create_session()
        switchMode(IMEPreferences.mode)
    }

    deinit {
        if id != 0 { _ = api.destroy_session(id) }
        if probe != 0 { _ = api.destroy_session(probe) }
    }

    func configure(options: IMEOptions, privateMode: Bool) {
        if options.packs != self.options.packs { lexicon = InputLexicon(packs: options.packs) }
        let changed = self.options != options
        self.options = options
        requestedPrivate = privateMode
        customCodes = nil
        customIdentifiers.removeAll()
        let privacyChanged = updatePrivacy()
        if !privacyChanged && (changed || isIdentifier) { refreshCandidates() }
    }

    // Personal dictionaries are disabled in the schema itself, not just by
    // suppressing our own selection history. Discard stale highlighted text
    // and rebuild from the raw keys when privacy changes mid-composition.
    @discardableResult private func updatePrivacy() -> Bool {
        let enabled = requestedPrivate || IsSecureEventInputEnabled()
        guard privateMode != enabled, id != 0 else { return false }
        privateMode = enabled
        let current = partial ? "" : raw
        clear()
        pending = pending ?? schema
        applyPending()
        if !current.isEmpty, error == nil, api.set_input(id, current) != 0 { rank(current) }
        return true
    }

    func switchMode(_ mode: IMEMode) {
        var name = mode == .light ? "ice" : "smart"
        if IMEPreferences.flypy { name += "_flypy" }
        if mode != .light && IMEModel.isInstalled { name += "_model" }
        pending = schema == name && error == nil ? nil : name
        applyPending()
    }

    // Keep conversions, paging and partially selected text intact until the
    // current marked range is committed or cancelled.
    private func applyPending() {
        guard let name = pending else { return }
        guard id != 0 else { error = "无法建立输入会话"; return }
        if let raw = api.get_input(id), raw.pointee != 0 { return }
        guard api.select_schema(id, name + (privateMode ? "_private" : "")) != 0 else {
            error = "输入方案不可用"
            return
        }
        api.set_option(id, "ascii_mode", 0)
        api.set_option(id, "incognito_mode", privateMode ? 1 : 0)
        pending = nil
        if probe != 0, schema != name {
            _ = api.destroy_session(probe)
            probe = 0
        }
        resetOrder()
        partial = false
        schema = name
        error = nil
    }

    /// Keeping a separate raw-key caret lets Rime rank the entire sentence,
    /// including the suffix to the right of the insertion point.
    func moveCaret(_ delta: Int) -> Bool {
        let input = identifier ?? raw
        guard !partial, !input.isEmpty, input.utf8.allSatisfy({ $0 < 128 }) else { return false }
        let n = input.utf8.count
        editCaret = min(n, max(0, (editCaret ?? n) + delta))
        return true
    }

    private func edit(_ key: Int) -> Bool {
        let spelling = raw
        guard !partial, !spelling.isEmpty else { return false }
        var bytes = Array((identifier ?? spelling).utf8)
        var caret = min(editCaret ?? bytes.count, bytes.count)
        switch key {
        case 0xff08:
            guard caret > 0 else { return true }
            caret -= 1
            bytes.remove(at: caret)
        case 0xffff:
            guard caret < bytes.count else { return true }
            bytes.remove(at: caret)
        case 0x5f, 65...90, 97...122, 0x27,
             48...57 where isIdentifier:
            bytes.insert(UInt8(key), at: caret)
            caret += 1
        default: return false
        }
        if bytes.isEmpty { clear(); return true }
        let input = String(decoding: bytes, as: UTF8.self)
        if !bytes.allSatisfy({ (97...122).contains($0) || $0 == 0x27 }) {
            identifier = input
            editCaret = caret
            return true
        }
        if isIdentifier && input == spelling {
            identifier = nil
            editCaret = caret == bytes.count ? nil : caret
            return true
        }
        guard api.set_input(id, input) != 0 else { return false }
        identifier = nil
        editCaret = caret
        rank(input)
        return true
    }

    func process(_ key: Int) -> Bool {
        updatePrivacy()
        applyPending()
        guard id != 0, error == nil, let value = Int32(exactly: key) else { return false }
        // Rime can commit the conversion while declining a capital, or
        // turn "_" into a dash. Keep the original spelling editable instead.
        if isIdentifier {
            switch key {
            case 0x20: return select(identifierIndex)
            case 0xff52, 0xff54:
                highlight(identifierIndex + (key == 0xff52 ? -1 : 1))
                return true
            default: return edit(key)
            }
        }
        if key == 0x5f || (65...90).contains(key) { return edit(key) }
        if editCaret != nil && edit(key) { return true }
        if key == 0xff55 || key == 0xff56 {
            let state = snapshot
            let forward = key == 0xff56
            guard !state.candidates.isEmpty, forward ? !state.isLastPage : state.page > 0 else { return false }
            let page = state.page + (forward ? 1 : -1)
            return move(to: page * pageSize + state.highlighted)
        }
        if (projected || !symbols.items.isEmpty) && (key == 0xff52 || key == 0xff54) {
            let state = snapshot
            let target = state.page * pageSize + state.highlighted + (key == 0xff52 ? -1 : 1)
            return move(to: target)
        }
        if key == 0x20 {
            let state = snapshot
            if !state.candidates.isEmpty { return choose(state, index: state.highlighted, space: true) }
            if projected { return false }
        }
        // Virtual text has no Rime cursor. Confirm it first, then let the same
        // schema produce the punctuation. Apostrophe splits syllables.
        if symbols.cursor != nil, (33...126).contains(key), key != 0x27,
           !(65...90).contains(key), !(97...122).contains(key), !(48...57).contains(key) {
            let state = snapshot
            guard choose(state, index: state.highlighted, space: false) else { return false }
            let handled = api.process_key(id, value, 0) != 0
            let suffix = handled ? (takeNativeCommit() ?? "") : String(UnicodeScalar(key)!)
            addedCommit?.append(suffix)
            return true
        }
        let previous = raw
        guard api.process_key(id, value, 0) != 0 else { return false }
        let current = raw
        if current.isEmpty {
            resetOrder()
            partial = false
            editCaret = nil
        } else if current != previous {
            rank(current)
        }
        return true
    }

    func select(_ indexOnPage: Int) -> Bool {
        if updatePrivacy() { return false }
        if isIdentifier {
            guard identifierWords.indices.contains(indexOnPage) else { return false }
            let word = identifierWords[indexOnPage]
            clear()
            addedCommit = word
            if options.completion && !privateMode && !IsSecureEventInputEnabled() {
                ChoiceHistory.shared.recordIdentifier(word)
            }
            return true
        }
        return choose(snapshot, index: indexOnPage, space: false)
    }

    func highlight(_ indexOnPage: Int) {
        if isIdentifier {
            if identifierWords.indices.contains(indexOnPage) { identifierIndex = indexOnPage }
            return
        }
        let state = snapshot
        guard state.candidates.indices.contains(indexOnPage) else { return }
        _ = move(to: state.page * pageSize + indexOnPage)
    }

    func clear() {
        identifier = nil
        guard id != 0 else { return }
        selection = nil
        resetOrder()
        partial = false
        editCaret = nil
        addedCommit = nil
        api.clear_composition(id)
        _ = takeNativeCommit()
    }

    func takeCommit() -> String? {
        defer { selection = nil; addedCommit = nil }
        guard let committed = addedCommit ?? takeNativeCommit() else { return nil }
        if let choice = selection, !privateMode, !IsSecureEventInputEnabled(),
           choice.word == committed || addedCommit != nil,
           choice.word.count <= 32, choice.spelling.hasPrefix("symbols:") ||
           choice.word.unicodeScalars.allSatisfy({
               (0x3400...0x9fff).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value)
           }) {
            ChoiceHistory.shared.record(choice.word, spelling: choice.spelling,
                                        nativeIndex: choice.native, corrected: choice.corrected)
        }
        return committed
    }

    private func takeNativeCommit() -> String? {
        var value = RimeCommit()
        guard id != 0, TRCommit(id, &value) != 0 else { return nil }
        defer { _ = api.free_commit(&value) }
        guard let text = value.text else { return nil }
        return String(cString: text)
    }

    var snapshot: RimeSnapshot {
        if let identifier {
            return RimeSnapshot(raw: identifier, preedit: identifier, candidates: identifierWords,
                                highlighted: identifierIndex, commitPreview: identifier, caret: editCaret)
        }
        var context = RimeContext()
        guard id != 0, error == nil, TRContext(id, &context) != 0 else { return RimeSnapshot() }
        defer { _ = api.free_context(&context) }
        let menu = context.menu
        var state = RimeSnapshot()
        state.raw = raw
        if let preedit = context.composition.preedit { state.preedit = String(cString: preedit) }
        if let caret = editCaret {
            state.preedit = state.raw
            state.caret = min(caret, state.preedit.utf16.count)
        }
        if let preview = context.commit_text_preview { state.commitPreview = String(cString: preview) }
        guard menu.num_candidates > 0 || !texts.isEmpty else { return state }
        let underlying = Int(menu.page_no) * Int(menu.page_size) + Int(menu.highlighted_candidate_index)
        let textIndex = projected ? texts.firstIndex { $0.native == underlying } ?? 0 : underlying
        let cursor = symbols.cursor ?? symbols.displayIndex(textIndex)
        state.page = cursor / pageSize
        state.highlighted = cursor % pageSize
        if !projected, symbols.items.isEmpty, Int(menu.page_size) == pageSize, let items = menu.candidates {
            for i in 0..<Int(menu.num_candidates) {
                if let text = items[i].text { state.candidates.append(String(cString: text)) }
            }
            state.isLastPage = menu.is_last_page != 0
        } else {
            let display = candidates(at: state.page * pageSize, count: pageSize + 1)
            state.candidates = Array(display.prefix(pageSize))
            state.isLastPage = display.count <= pageSize
        }
        if symbols.cursor != nil, state.candidates.indices.contains(state.highlighted) {
            state.commitPreview = state.candidates[state.highlighted]
        }
        return state
    }
}
