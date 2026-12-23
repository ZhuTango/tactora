import Foundation

struct QuickInputResult: Sendable {
    let items: [String]
    let hint: String
}

/// Invoked only for an explicit tool composition. These candidates bypass both
/// Rime and choice learning. Never query the pasteboard or read client text.
enum QuickInput {
    static let commands = [
        "/date", "/time", "v12*3", "i123.45", "/ujinjinjin", "/uhspn",
        "/clip", "/file", "/100usd", "/100cmtom", "/tomorrow", "/yesterday",
        "/reply", "/formal", "/soft", "/continue", "/translate", "/fix", "/polish"
    ]

    static func resolve(_ code: String, privateMode: Bool) async -> QuickInputResult {
        guard !Task.isCancelled, code.utf8.count <= 256 else { return empty }
        let raw = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "/", "/help": return QuickInputResult(items: commands, hint: "快捷工具 · 选择一项试用")
        case "/date", "/time", "/tomorrow", "/yesterday", "/today", "/rq", "/sj":
            return date(raw, now: Date())
        case "u", "/u": return message("拆字  jinjinjin → 鑫   ·   笔画  hspnz 横竖撇捺折")
        case "i", "/i": return message("金额大写 · 试试 i123.45")
        case "v", "/v": return message("计算 · 试试 v(12+3)*2 或 v100usd")
        default: break
        }
        if raw.hasPrefix("/clip") || raw.hasPrefix("/file") {
            guard !privateMode else { return message("隐私模式下不显示剪贴板或文件") }
            let query = String(raw.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("/clip") { return QuickInputHistory.clipboard(query) }
            return await QuickInputHistory.files(query)
        }
        let body = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        // /usd is a currency shortcut, while a plain u starts component lookup.
        if body.hasPrefix("u"), !raw.hasPrefix("/usd") {
            return QuickInputLookup.characters(String(body.dropFirst()))
        }
        if body.hasPrefix("i"), body.dropFirst().first.map({ $0.isNumber || "+-.".contains($0) }) == true {
            return ChineseNumber.result(String(body.dropFirst()))
        }
        let expression = body.first == "v" ? String(body.dropFirst()) : body
        if let calculation = QuickCalculator.evaluate(expression) {
            switch calculation {
            case .success(let answer):
                let formula = expression.hasSuffix("=") ? String(expression.dropLast()) : expression
                let items = [answer, formula + "=" + answer]
                return QuickInputResult(items: items, hint: "计算结果")
            case .failure(.divisionByZero): return message("除数不能为零")
            case .failure(.outOfRange): return message("计算结果超出范围")
            case .failure(.invalid): return message("请补全算式 · 支持括号、乘方和百分比")
            }
        }
        if let number = CurrencyQuery.suggestion(expression) {
            return ChineseNumber.result(number)
        }
        if let unit = QuickInputActions.unitResult(expression) {
            return QuickInputResult(items: [unit, expression + " = " + unit], hint: "单位换算")
        }
        if let query = currencyQuery(expression) {
            guard !privateMode else { return message("隐私模式下不查询汇率") }
            return await quote(query)
        }
        if raw.hasPrefix("/") {
            return message("输入 /help 查看快捷工具")
        }
        return message("试试 v12*3、i123.45 或 /help")
    }

    private static let empty = QuickInputResult(items: [], hint: "")

    static func message(_ hint: String) -> QuickInputResult {
        QuickInputResult(items: [], hint: hint)
    }

    // Test clients never share preferences, history, network or files with
    // the running menu bar app.
    static var hostDefaults: UserDefaults {
        #if IME_TESTS
        UserDefaults(suiteName: "ime.quick.tests.\(ProcessInfo.processInfo.processIdentifier)")!
        #else
        UserDefaults(suiteName: "local.tango.macbglive") ?? .standard
        #endif
    }

    static func date(_ command: String, now: Date) -> QuickInputResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let offset = command == "/tomorrow" ? 1 : command == "/yesterday" ? -1 : 0
        let day = calendar.date(byAdding: .day, value: offset, to: now) ?? now
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let time = command == "/time" || command == "/sj"
        let formats = time ? ["HH:mm", "HH:mm:ss", "H点mm分", "yyyy-MM-dd HH:mm:ss"]
                           : ["yyyy-MM-dd", "yyyy年M月d日", "M月d日 EEEE", "yyyy/MM/dd", "yyyyMMdd", "EEEE"]
        let items = formats.map { pattern -> String in
            formatter.dateFormat = pattern
            return formatter.string(from: day)
        }
        let name = offset > 0 ? "明天" : offset < 0 ? "昨天" : "今天"
        return QuickInputResult(items: items, hint: time ? "本地时间" : name)
    }

    static func currencyQuery(_ text: String) -> CurrencyQuery? {
        guard text.utf8.count <= 96, text.utf8.last.map({ (97...122).contains($0) }) == true else { return nil }
        let source = text.first?.isLetter == true ? "1" + text : text
        if let query = CurrencyQuery.parse(source) { return query }
        let target = source.hasSuffix("cny") || source.hasSuffix("rmb") ? "USD" : "CNY"
        return CurrencyQuery.parse(source + target)
    }

    @MainActor
    private static func quote(_ query: CurrencyQuery) async -> QuickInputResult {
        guard !Task.isCancelled else { return empty }
        // The shared client only fetches a public EUR rates snapshot. Neither
        // the amount, the currencies nor the typed text are sent in a request.
        #if IME_TESTS
        let rates = CurrencyRates(defaults: hostDefaults, fetch: { throw URLError(.notConnectedToInternet) })
        #else
        let rates = CurrencyRates(defaults: hostDefaults)
        #endif
        do {
            let quote = try await rates.quote(query)
            guard !Task.isCancelled else { return empty }
            let result = quote.value + " " + query.to
            let source = CurrencyRates.format(query.amount) + " " + query.from
            let label = query.from + " → " + query.to
            let date = quote.date.isEmpty ? "" : " · " + quote.date
            return QuickInputResult(items: [result, quote.value, source + " = " + result],
                                    hint: label + date + (quote.cached ? " · 离线缓存" : ""))
        } catch CurrencyRates.Failure.unsupported {
            return message("暂不支持此币种 · 试试 /100usd 或 /100usdjpy")
        } catch {
            return Task.isCancelled ? empty : message("无法获取汇率 · 请检查网络后重试")
        }
    }
}

/// Work with decimal digits instead of binary floating point. A long account
/// number must not be rounded, nor a third fractional digit silently dropped.
private enum ChineseNumber {
    private static let digits = Array("零一二三四五六七八九")
    private static let financial = Array("零壹贰叁肆伍陆柒捌玖")
    private static let groups = ["", "万", "亿", "万亿"]

    static func result(_ input: String) -> QuickInputResult {
        let unsigned = input.hasPrefix("-") || input.hasPrefix("+") ? String(input.dropFirst()) : input
        let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), unsigned.contains(where: \.isNumber),
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return QuickInput.message("请输入数字和小数点 · 试试 i123.45")
        }
        let original = parts[0].compactMap(\.wholeNumberValue)
        let integer = Array(original.drop(while: { $0 == 0 }))
        let fraction = parts.count == 2 ? parts[1].compactMap(\.wholeNumberValue) : []
        guard original.count <= 16, fraction.count <= 16 else { return QuickInput.message("整数和小数各支持最多 16 位") }
        let negative = input.hasPrefix("-") && (!integer.isEmpty || fraction.contains(where: { $0 != 0 }))
        let sign = negative ? "负" : ""
        func spell(_ values: [Int], upper: Bool) -> String {
            String(values.map { (upper ? financial : digits)[$0] })
        }
        let decimal = fraction.isEmpty ? "" : "点" + spell(fraction, upper: false)
        let ordinary = sign + render(integer, upper: false) + decimal
        let capital = sign + render(integer, upper: true)
        let uppercase = capital + (fraction.isEmpty ? "" : "点" + spell(fraction, upper: true))
        let serial = sign + (original.isEmpty ? "零" : spell(original, upper: false).replacingOccurrences(of: "零", with: "〇")) + decimal
        var items = [ordinary, uppercase, serial]
        if fraction.count <= 2 {
            let jiao = fraction.first ?? 0
            let fen = fraction.count == 2 ? fraction[1] : 0
            var amount = capital + "元"
            if jiao != 0 { amount += String(financial[jiao]) + "角" }
            if fen != 0 {
                if jiao == 0 && !integer.isEmpty { amount += "零" }
                amount += String(financial[fen]) + "分"
            } else {
                amount += "整"
            }
            items.insert(amount, at: 0)
            items.append("人民币" + amount)
        }
        var seen = Set<String>()
        return QuickInputResult(items: items.filter { seen.insert($0).inserted },
                                hint: fraction.count > 2 ? "中文数字 · 金额最多两位小数" : "金额大写 · 中文数字")
    }

    private static func render(_ values: [Int], upper: Bool) -> String {
        guard !values.isEmpty else { return "零" }
        let numerals = upper ? financial : digits
        let units = upper ? ["", "拾", "佰", "仟"] : ["", "十", "百", "千"]
        var text = ""
        var zero = false
        for group in stride(from: (values.count - 1) / 4, through: 0, by: -1) {
            let end = values.count - group * 4
            let segment = values[max(0, end - 4)..<end]
            if !segment.contains(where: { $0 != 0 }) {
                zero = true
                continue
            }
            for (index, digit) in segment.enumerated() {
                if digit == 0 { zero = true; continue }
                if zero && !text.isEmpty { text += "零" }
                zero = false
                let place = segment.count - index - 1
                if upper || !text.isEmpty || place != 1 || digit != 1 { text.append(numerals[digit]) }
                text += units[place]
            }
            text += groups[group]
            // No intervening zero when a full four-digit group follows.
            zero = false
        }
        return text
    }
}
