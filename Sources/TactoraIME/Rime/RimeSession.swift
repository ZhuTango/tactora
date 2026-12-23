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
}

/// Serialized by the IMK event loop. The packaged, precompiled dictionaries
/// remain read-only. Only this IME's own user dictionary lives outside the app.
final class RimeSession {
    private static var prepared = false
    private(set) static var isReady = false
    private let api = rime_get_api()!.pointee
    private var id: RimeSessionId = 0
    private var pending: String?
    private(set) var schema = ""
    private(set) var error: String?
    var pageSize: Int

    // The permutation covers only the affected prefix. The actual highlighted
    // slot stays in Rime so space, commit preview, and partial conversion agree.
    private var order = [Int]()
    private var words = [String]()
    private var partial = false
    private var symbols = SymbolSuggestions()
    private var symbolCommit: (spelling: String, word: String, position: Int, suffix: String)?
    private var selection: (spelling: String, word: String, native: Int, corrected: Bool)?
    private lazy var customCodes: Set<String> = {
        let list = (try? IMEPreferences.phraseList()) ?? ""
        return Set(list.split(separator: "\n").map { String($0.prefix { $0 != "=" }) })
    }()

    private var raw: String {
        guard id != 0, let input = api.get_input(id) else { return "" }
        return String(cString: input)
    }

    private func spelling(_ input: String) -> String? {
        guard !partial, (1...32).contains(input.utf8.count),
              input.utf8.allSatisfy({ (97...122).contains($0) }),
              !customCodes.contains(input), !IsSecureEventInputEnabled() else { return nil }
        return (schema.contains("_flypy") ? "flypy:" : "pinyin:") + input
    }

    private func native(_ position: Int) -> Int {
        order.indices.contains(position) ? order[position] : position
    }

    // Consume the underlying text stream only at text slots. A page can
    // start or end inside the symbol group, including on a short last page.
    private func candidates(at start: Int, count: Int) -> [String] {
        var items = [String]()
        var it = RimeCandidateListIterator()
        let valid = api.candidate_list_from_index(id, &it, Int32(symbols.textIndex(start))) != 0
        defer { if valid { api.candidate_list_end(&it) } }
        for position in start..<(start + count) {
            if let symbol = symbols.symbol(at: position) {
                items.append(symbol)
            } else {
                guard valid, api.candidate_list_next(&it) != 0, let text = it.candidate.text else { break }
                let index = symbols.textIndex(position)
                items.append(order.indices.contains(index) ? words[native(index)] : String(cString: text))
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
        if symbols.slots.contains(target) {
            symbols.cursor = target
            return true
        }
        guard api.highlight_candidate(id, native(symbols.textIndex(target))) != 0 else { return false }
        symbols.cursor = nil
        return true
    }

    private func resetOrder() {
        symbols = SymbolSuggestions()
        order.removeAll(keepingCapacity: true)
        words.removeAll(keepingCapacity: true)
    }

    private func rank(_ input: String) {
        resetOrder()
        guard let key = spelling(input) else { return }
        defer {
            if input.utf8.count >= 2 {
                let first = order.count >= 2 ? [words[order[0]], words[order[1]]] : candidates(at: 0, count: 2)
                symbols.populate(input: input, words: first, flypy: schema.contains("_flypy"), spelling: key)
            }
        }
        let choices = ChoiceHistory.shared.ranked(key)
        guard !choices.isEmpty else { return }
        // Only promote current candidates. Never synthesize an insertion from
        // history; a dictionary change can remove a previously selected word.
        let limit = min(256, max(24, (choices.map(\.index).max() ?? 0) + 12))
        var found = [String: Int]()
        var iterator = RimeCandidateListIterator()
        guard api.candidate_list_begin(id, &iterator) != 0 else { return }
        while words.count < limit && api.candidate_list_next(&iterator) != 0 {
            guard let text = iterator.candidate.text else { break }
            let word = String(cString: text)
            if choices.contains(where: { $0.word == word }) { found[word] = words.count }
            words.append(word)
            if found.count == choices.count { break }
        }
        api.candidate_list_end(&iterator)
        order = choices.compactMap { found[$0.word] }
        let promoted = Set(order)
        order += words.indices.filter { !promoted.contains($0) }
        guard !order.elementsEqual(words.indices),
              api.highlight_candidate(id, order[0]) != 0 else {
            resetOrder()
            return
        }
    }

    private func choose(_ state: RimeSnapshot, index: Int, space: Bool) -> Bool {
        selection = nil
        guard state.candidates.indices.contains(index) else { return false }
        let position = state.page * pageSize + index
        let key = spelling(state.raw)
        if let symbol = symbols.symbol(at: position) {
            guard let key else { return false }
            clear()
            symbolCommit = ("symbols:" + key, symbol, position, "")
            return true
        }
        let underlying = native(symbols.textIndex(position))
        let accepted = space ? api.process_key(id, 0x20, 0) : api.select_candidate(id, underlying)
        guard accepted != 0 else { return false }
        resetOrder()
        partial = !raw.isEmpty
        if !partial, let key {
            selection = (key, state.candidates[index], underlying, position != 0)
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
            isReady = TRInitialize(shared.path, user.path) != 0
        } catch { isReady = false }
        if !isReady { NSLog("Unable to initialize the Tactora input engine") }
        completion()
    }

    init(pageSize: Int = IMEPreferences.appearance.pageSize) {
        self.pageSize = pageSize
        guard Self.isReady else { error = "输入引擎未就绪"; return }
        id = api.create_session()
        switchMode(IMEPreferences.mode)
    }

    deinit {
        if id != 0 { _ = api.destroy_session(id) }
    }

    func switchMode(_ mode: IMEMode) {
        var name = mode == .light ? "ice" : "smart"
        if IMEPreferences.flypy { name += "_flypy" }
        if mode != .light && IMEModel.isInstalled { name += "_model" }
        pending = schema == name ? nil : name
        applyPending()
    }

    // Keep conversions, paging and partially selected text intact until the
    // current marked range is committed or cancelled.
    private func applyPending() {
        guard let name = pending else { return }
        guard id != 0 else { error = "无法建立输入会话"; return }
        if let raw = api.get_input(id), raw.pointee != 0 { return }
        guard api.select_schema(id, name) != 0 else { error = "输入方案不可用"; return }
        api.set_option(id, "ascii_mode", 0)
        pending = nil
        resetOrder()
        partial = false
        schema = name
        error = nil
    }

    func process(_ key: Int) -> Bool {
        applyPending()
        guard id != 0, error == nil, let value = Int32(exactly: key) else { return false }
        if key == 0xff55 || key == 0xff56 {
            let state = snapshot
            let forward = key == 0xff56
            guard !state.candidates.isEmpty, forward ? !state.isLastPage : state.page > 0 else { return false }
            // Keep the same slot on the adjacent page.
            let page = state.page + (forward ? 1 : -1)
            return move(to: page * pageSize + state.highlighted)
        }
        if (!order.isEmpty || !symbols.items.isEmpty) && (key == 0xff52 || key == 0xff54) {
            let state = snapshot
            let target = state.page * pageSize + state.highlighted + (key == 0xff52 ? -1 : 1)
            return move(to: target)
        }
        if key == 0x20 {
            let state = snapshot
            if !state.candidates.isEmpty { return choose(state, index: state.highlighted, space: true) }
        }
        // Punctuation normally commits Rime's highlighted text. A virtual
        // symbol has no Rime cursor, so confirm it first and let the same
        // schema produce just the punctuation. Apostrophe splits syllables.
        if symbols.cursor != nil, (33...126).contains(key), key != 0x27,
           !(65...90).contains(key), !(97...122).contains(key), !(48...57).contains(key) {
            let state = snapshot
            guard choose(state, index: state.highlighted, space: false) else { return false }
            let handled = api.process_key(id, value, 0) != 0
            let suffix = handled ? (takeNativeCommit() ?? "") : String(UnicodeScalar(key)!)
            symbolCommit?.suffix = suffix
            return true
        }
        let previous = raw
        guard api.process_key(id, value, 0) != 0 else { return false }
        let current = raw
        if current.isEmpty {
            resetOrder()
            partial = false
        } else if current != previous {
            rank(current)
        }
        return true
    }

    func select(_ indexOnPage: Int) -> Bool {
        choose(snapshot, index: indexOnPage, space: false)
    }

    func highlight(_ indexOnPage: Int) {
        let state = snapshot
        guard state.candidates.indices.contains(indexOnPage) else { return }
        _ = move(to: state.page * pageSize + indexOnPage)
    }

    func clear() {
        guard id != 0 else { return }
        selection = nil
        resetOrder()
        partial = false
        symbolCommit = nil
        api.clear_composition(id)
        _ = takeCommit()
    }

    func takeCommit() -> String? {
        defer { selection = nil }
        if let chosen = symbolCommit {
            symbolCommit = nil
            if !IsSecureEventInputEnabled() {
                ChoiceHistory.shared.record(chosen.word, spelling: chosen.spelling,
                                            nativeIndex: chosen.position, corrected: chosen.position != 2)
            }
            return chosen.word + chosen.suffix
        }
        guard let committed = takeNativeCommit() else { return nil }
        if let choice = selection, choice.word == committed, !IsSecureEventInputEnabled(),
           committed.count <= 32, committed.unicodeScalars.allSatisfy({
               (0x3400...0x9fff).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value)
           }) {
            ChoiceHistory.shared.record(committed, spelling: choice.spelling,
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
        var context = RimeContext()
        guard id != 0, TRContext(id, &context) != 0 else { return RimeSnapshot() }
        defer { _ = api.free_context(&context) }
        let menu = context.menu
        var state = RimeSnapshot()
        if let input = api.get_input(id) { state.raw = String(cString: input) }
        if let preedit = context.composition.preedit { state.preedit = String(cString: preedit) }
        if let preview = context.commit_text_preview { state.commitPreview = String(cString: preview) }
        guard menu.num_candidates > 0 else { return state }
        // The bundled schemas are immutable. Project the actual Rime cursor
        // onto the user's page grid, including when resizing mid-composition.
        let underlying = Int(menu.page_no) * Int(menu.page_size) + Int(menu.highlighted_candidate_index)
        let textIndex = order.firstIndex(of: underlying) ?? underlying
        let cursor = symbols.cursor ?? symbols.displayIndex(textIndex)
        if let symbol = symbols.symbol(at: cursor) { state.commitPreview = symbol }
        state.page = cursor / pageSize
        state.highlighted = cursor % pageSize
        if order.isEmpty, symbols.items.isEmpty, Int(menu.page_size) == pageSize, let items = menu.candidates {
            for i in 0..<Int(menu.num_candidates) {
                if let text = items[i].text { state.candidates.append(String(cString: text)) }
            }
            state.isLastPage = menu.is_last_page != 0
        } else {
            let display = candidates(at: state.page * pageSize, count: pageSize + 1)
            state.candidates = Array(display.prefix(pageSize))
            state.isLastPage = display.count <= pageSize
        }
        return state
    }
}
