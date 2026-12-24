import Foundation

/// Only one transient source can own the panel at a time. Items contain the
/// original payload, never a truncated presentation of a path or clipboard entry.
struct IMEExtraCandidates {
    var command: String?
    var items = [String]()
    var index = 0
    var hint = ""
    var queuedAcceptance = false
    var visible: Bool { command != nil || !items.isEmpty }

    func snapshot(pageSize: Int) -> RimeSnapshot {
        var state = RimeSnapshot()
        state.raw = command ?? ""
        state.highlighted = index % pageSize
        state.page = index / pageSize
        state.candidates = items.dropFirst(state.page * pageSize).prefix(pageSize).map { item in
            if (command == "/" || command == "/help"), let label = Self.commandNames[item] {
                return item + "  " + label
            }
            let excerpt = item.utf8.count > 384 ? String(item.prefix(80)) + "…" + item.suffix(80) : item
            let line = excerpt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if line.count <= 48 { return line }
            return String(line.prefix(22)) + "…" + String(line.suffix(24))
        }
        state.isLastPage = items.count <= (state.page + 1) * pageSize
        return state
    }

    private static let commandNames = [
        "/date":"日期", "/time":"时间", "v12*3":"计算", "i123.45":"金额大写",
        "/ujinjinjin":"拆字", "/uhspn":"笔画", "/clip":"剪贴板", "/file":"文件",
        "/100usd":"汇率", "/100cmtom":"单位", "/tomorrow":"明天", "/yesterday":"昨天",
        "/reply":"简短回复", "/formal":"正式回复", "/soft":"委婉回复", "/continue":"续写",
        "/translate":"翻译", "/fix":"纠错", "/polish":"润色"
    ]

    static let prompts: [String: IMEAIAction] = [
        "/reply": .replyBrief, "/formal": .replyFormal, "/soft": .replySoft, "/continue": .continueText,
        "/translate": .translate, "/fix": .correct, "/polish": .polish
    ]
}

/// Track only the token this input source is currently receiving. Never read
/// surrounding documents. Reset on navigation, whitespace or changes of focus.
struct IMEPunctuation {
    var afterRaw = false
    var asciiToken = false
    var digits = ""
    var lastTime: TimeInterval = 0
    mutating func acceptRaw(_ raw: String) {
        afterRaw = !raw.isEmpty && raw.utf8.allSatisfy { $0 < 128 }
        lastTime = ProcessInfo.processInfo.systemUptime
    }
    mutating func direct(_ text: String, raw: String, enabled: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTime > 5 { self = Self() }
        lastTime = now
        guard text.utf8.count == 1, let c = text.utf8.first, (33...126).contains(c) else {
            self = Self()
            return false
        }
        if afterRaw {
            asciiToken = ".@_:/-".contains(text)
            afterRaw = false
        }
        if asciiToken && enabled { return true }
        if raw.isEmpty && (48...57).contains(c) {
            digits = String((digits + text).suffix(12))
            return false
        }
        if enabled && raw.isEmpty && !digits.isEmpty && [".",":","/","-"].contains(text) {
            digits += text
            return true
        }
        if raw.isEmpty && (65...90).contains(c) { asciiToken = enabled; return false }
        if raw.isEmpty && !["u","e","c","j","h","g","a"].contains(text) { digits = "" }
        guard enabled && !raw.isEmpty else { return false }
        let url = (text == ":" && ["http","https","ftp"].contains(raw)) ||
            (text == "." && ["www","git","api","docs","mail","localhost","github","gitlab"].contains(raw))
        // Leave underscores in pending pinyin to the editable identifier
        // handler. Only explicit raw input or an existing ASCII token passes through.
        if url || text == "@" || text == "`" {
            asciiToken = true
            return true
        }
        return false
    }
}
