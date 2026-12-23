import Foundation

@main
struct IMEQuickInputChecks {
    static func main() async throws {
        guard let root = ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"] else {
            fatalError("Require an isolated test directory")
        }
        let directory = URL(fileURLWithPath: root)
        let now = Date()
        let defaults = QuickInput.hostDefaults
        let suite = "ime.quick.tests.\(ProcessInfo.processInfo.processIdentifier)"
        defer { defaults.removePersistentDomain(forName: suite) }
        func resolve(_ text: String, privateMode: Bool = false) async -> QuickInputResult {
            await QuickInput.resolve(text, privateMode: privateMode)
        }
        func check(_ code: String, _ expected: String?, privateMode: Bool = false) async {
            let result = await resolve(code, privateMode: privateMode)
            precondition(result.items.first == expected, "\(code) → \(result.items) (\(result.hint))")
        }

        await check("v12+34*2", "80")
        await check("v(1+2)*3", "9")
        await check("v10^3", "1000")
        await check("v123*20%", "24.6")
        await check("v0.1+0.2", "0.3", privateMode: true)
        await check("v12/0", nil)
        await check("v(4+", nil)
        await check("v100cmtom", "1 m")
        await check("/32ctof", "89.6 °F")
        await check("/256mibtomb", "268.435456 MB")
        await check("v" + String(repeating: "(", count: 300), nil)
        await check("i0", "零元整")
        await check("i10", "壹拾元整")
        await check("i0.01", "零元壹分")
        await check("i123.45", "壹佰贰拾叁元肆角伍分")
        await check("i10001.02", "壹万零壹元零贰分")
        await check("i100000001", "壹亿零壹元整")
        await check("i00002.30", "贰元叁角整")
        await check("i-2.01", "负贰元零壹分")
        await check("i-0.00", "零元整")
        await check("i3.14159", "三点一四一五九")
        await check("i0..2", nil)
        let year = await resolve("i2026")
        precondition(year.items.contains("二〇二六"))
        for (key, expected) in [
            ("umumu","林"), ("umumumu","森"), ("ujinjinjin","鑫"), ("ujjj","鑫"),
            ("uriyue","明"), ("u'jin'jin'jin", "鑫"), ("/unvzi", "好"), ("ulonglonglong","龘"),
            ("uhspn","木"), ("u1234","木"), ("/unhzp","方"), ("u4153","方"), ("uszhh", "日")
        ] {
            await check(key, expected, privateMode: true)
        }
        await check("/u999", nil)
        await check("/help", "/date")
        let date = QuickInput.date("/date", now: now)
        let tomorrow = QuickInput.date("/tomorrow", now: now)
        precondition(date.items.count == 6 && date.items[0] != tomorrow.items[0])
        let time = await resolve("/time")
        precondition(time.items.count == 4 && time.items[0].contains(":"))

        let rates = CurrencyRates.Snapshot(date: "2026-01-01", base: "EUR", rates: ["USD": 1.2, "CNY": 8.4, "JPY": 180])
        func cache(age: Double) throws {
            let value = CurrencyRates.Cache(snapshot: rates, fetched: now.addingTimeInterval(-age))
            defaults.set(try JSONEncoder().encode(value), forKey: "quickActions.currencyRates.v1")
        }
        await check("/100usd", nil)
        try cache(age: 60)
        for key in ["100USD", "v100usd", "/100usd", "/100usdtocny", "/100usdcny"] {
            await check(key, "700.00 CNY")
        }
        await check("/usd", "7.00 CNY")
        await check("/100usdjpy", "15000 JPY")
        await check("/70cny", "10.00 USD")
        await check("/100usd", nil, privateMode: true)
        await check("/100zzz", nil)
        try cache(age: 86400)
        let stale = await resolve("/100usd")
        precondition(stale.hint.contains("离线缓存") && stale.items.first == "700.00 CNY")
        try cache(age: 86400 * 9)
        await check("/100usd", nil)

        let clip = directory.appendingPathComponent("clipboard.json")
        let stamp = now.timeIntervalSinceReferenceDate
        let snippet = "原文\n第二行"
        let entries: [[String: Any]] = [
            ["kind":"text", "text":"已过期", "date":stamp - 10 * 86400],
            ["kind":"image", "text":"图片", "date":stamp],
            ["kind":"text", "text":snippet, "date":stamp, "alias":"team"],
            ["kind":"text", "text":snippet, "date":stamp],
            ["kind":"text", "text":"固定", "pinned":true, "date":stamp - 10 * 86400]
        ]
        let clipData = try JSONSerialization.data(withJSONObject: [
            "version":1, "enabled":true, "retentionDays":7, "entries":entries
        ])
        try clipData.write(to: clip)
        let clips = await resolve("/clip")
        precondition(clips.items == [snippet, "固定"])
        await check("/clipteam", snippet)
        await check("/clipguding", "固定")
        await check("/clip", nil, privateMode: true)
        defaults.set(false, forKey: "toolEnabled.clipboard")
        await check("/clip", nil)
        let afterClip = try Data(contentsOf: clip)
        precondition(afterClip == clipData)

        let file = directory.appendingPathComponent("file-index-v1.json")
        let path = "/Fixture/销售合同.pdf"
        defaults.set(["/Fixture"], forKey: "fileSearch.roots.v1")
        defaults.set(["/Fixture/Private"], forKey: "fileSearch.exclusions.v1")
        let files = [path, "/Fixture/report.txt", "/Fixture/Private/合同.pdf", "/Other/合同.pdf", "/Fixture/../合同.pdf"]
        let rows: [[String: Any]] = files.map { ["path": $0, "directory": false, "modified": stamp] }
        let fileData = try JSONSerialization.data(withJSONObject: [
            "version":1, "roots":["/Fixture"], "exclusions":["/Fixture/Private"], "files":rows
        ])
        try fileData.write(to: file)
        await check("/filehetong", path)
        await check("/filexsht", path)
        await check("/file 合同", path)
        await check("/filereport", "/Fixture/report.txt")
        await check("/file", nil, privateMode: true)
        let paths = await resolve("/file")
        precondition(paths.items.count == 2)
        defaults.set(["/Other"], forKey: "fileSearch.roots.v1")
        await check("/file", nil)
        let afterFile = try Data(contentsOf: file)
        precondition(afterFile == fileData)
        let cancelled = Task {
            try? await Task.sleep(nanoseconds: 10_000_000)
            return await QuickInput.resolve("/file", privateMode: false)
        }
        cancelled.cancel()
        let result = await cancelled.value
        precondition(result.items.isEmpty && result.hint.isEmpty)
        print("PASS: quick input arithmetic, Chinese currency, unit conversions, date/time, stroke and component lookup, cached rates, private mode, file and clipboard scopes, cancellation")
    }
}
