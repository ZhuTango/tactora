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

    private func move(to position: Int) -> Bool {
        guard position >= 0 else { return false }
        // On a short last page the final native item may have moved to the
        // front. Clamp in display order before asking Rime to highlight it.
        var target = position
        if !order.isEmpty && position >= order.count {
            let start = position / pageSize * pageSize
            var it = RimeCandidateListIterator()
            guard api.candidate_list_from_index(id, &it, Int32(start)) != 0 else { return false }
            target = start - 1
            while target < position && api.candidate_list_next(&it) != 0 { target += 1 }
            api.candidate_list_end(&it)
            guard target >= start else { return false }
        }
        return api.highlight_candidate(id, native(target)) != 0
    }

    private func resetOrder() {
        order.removeAll(keepingCapacity: true)
        words.removeAll(keepingCapacity: true)
    }

    private func rank(_ input: String) {
        resetOrder()
        guard let key = spelling(input) else { return }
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
        let underlying = native(position)
        let key = spelling(state.raw)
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
        if !order.isEmpty && (key == 0xff52 || key == 0xff54) {
            let state = snapshot
            let target = state.page * pageSize + state.highlighted + (key == 0xff52 ? -1 : 1)
            return move(to: target)
        }
        if key == 0x20 {
            let state = snapshot
            if !state.candidates.isEmpty { return choose(state, index: state.highlighted, space: true) }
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
        _ = api.highlight_candidate(id, native(state.page * pageSize + indexOnPage))
    }

    func clear() {
        guard id != 0 else { return }
        selection = nil
        resetOrder()
        partial = false
        api.clear_composition(id)
        _ = takeCommit()
    }

    func takeCommit() -> String? {
        defer { selection = nil }
        var value = RimeCommit()
        guard id != 0, TRCommit(id, &value) != 0 else { return nil }
        defer { _ = api.free_commit(&value) }
        guard let text = value.text else { return nil }
        let committed = String(cString: text)
        if let choice = selection, choice.word == committed, !IsSecureEventInputEnabled(),
           committed.count <= 32, committed.unicodeScalars.allSatisfy({
               (0x3400...0x9fff).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value)
           }) {
            ChoiceHistory.shared.record(committed, spelling: choice.spelling,
                                        nativeIndex: choice.native, corrected: choice.corrected)
        }
        return committed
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
        let cursor = order.firstIndex(of: underlying) ?? underlying
        state.page = cursor / pageSize
        state.highlighted = cursor % pageSize
        if order.isEmpty, Int(menu.page_size) == pageSize, let items = menu.candidates {
            for i in 0..<Int(menu.num_candidates) {
                if let text = items[i].text { state.candidates.append(String(cString: text)) }
            }
            state.isLastPage = menu.is_last_page != 0
        } else {
            var iterator = RimeCandidateListIterator()
            guard api.candidate_list_from_index(id, &iterator, Int32(state.page * pageSize)) != 0 else { return state }
            defer { api.candidate_list_end(&iterator) }
            while api.candidate_list_next(&iterator) != 0 {
                if state.candidates.count == pageSize {
                    state.isLastPage = false
                    break
                }
                if let text = iterator.candidate.text { state.candidates.append(String(cString: text)) }
            }
        }
        for i in state.candidates.indices {
            let position = state.page * pageSize + i
            if order.indices.contains(position) { state.candidates[i] = words[order[position]] }
        }
        return state
    }
}
