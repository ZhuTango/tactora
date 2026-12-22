import Foundation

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

    init() {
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
        schema = name
        error = nil
    }

    func process(_ key: Int) -> Bool {
        applyPending()
        guard id != 0, error == nil, let value = Int32(exactly: key) else { return false }
        return api.process_key(id, value, 0) != 0
    }

    func select(_ indexOnPage: Int) -> Bool {
        guard id != 0, indexOnPage >= 0, indexOnPage < 5 else { return false }
        return api.select_candidate_on_current_page(id, indexOnPage) != 0
    }

    func clear() {
        guard id != 0 else { return }
        api.clear_composition(id)
        _ = takeCommit()
    }

    func takeCommit() -> String? {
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
        if let items = menu.candidates {
            for i in 0..<Int(menu.num_candidates) {
                if let text = items[i].text { state.candidates.append(String(cString: text)) }
            }
        }
        state.page = Int(menu.page_no)
        state.highlighted = Int(menu.highlighted_candidate_index)
        state.isLastPage = menu.is_last_page != 0
        return state
    }
}
