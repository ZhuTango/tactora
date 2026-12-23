import Foundation
import CoreText

/// Each table has one row per key. Mapping it lazily keeps the 230,000+
/// component and stroke combinations out of normal pinyin's working set.
enum QuickInputLookup {
    private static let radicals = table("radicals")
    private static let strokes = table("strokes")
    private static let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 17, nil)

    private static func table(_ name: String) -> Data {
        var root = Bundle.main.resourceURL?.appendingPathComponent("Rime")
        #if IME_TESTS
        root = ProcessInfo.processInfo.environment["TACTORA_IME_RESOURCES"].map { URL(fileURLWithPath: $0) }
        #endif
        guard let url = root?.appendingPathComponent("build/" + name + ".tsv") else { return Data() }
        return (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
    }

    private static func lookup(_ key: String, in table: Data) -> String {
        guard let match = table.range(of: Data(("\n" + key + "\t").utf8)),
              let end = table[match.upperBound...].firstIndex(of: 10) else { return "" }
        return String(decoding: table[match.upperBound..<end], as: UTF8.self)
    }

    private static func renderable(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first, scalar.properties.isIdeographic,
              scalar.properties.generalCategory != .unassigned else { return false }
        if (0x4e00...0x9fff).contains(scalar.value) { return true }
        let codes = Array(text.utf16)
        let selected = CTFontCreateForString(font, text as CFString, CFRange(location: 0, length: codes.count))
        guard CTFontCopyPostScriptName(selected) as String != "LastResort" else { return false }
        var glyphs = [CGGlyph](repeating: 0, count: codes.count)
        return CTFontGetGlyphsForCharacters(selected, codes, &glyphs, codes.count) && glyphs.first != 0
    }

    static func characters(_ raw: String) -> QuickInputResult {
        let mapping: [Character: Character] = ["1":"h", "2":"s", "3":"p", "4":"n", "5":"z", "d":"n"]
        let input = raw.filter { $0 != "'" && !$0.isWhitespace }
        guard !input.isEmpty, input.utf8.count <= 80, input.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return QuickInput.message("拆字用部件拼音 · 笔画用 hspnz 或 12345")
        }
        let stroke = input.allSatisfy { "hspnzd12345".contains($0) }
        let code = stroke ? String(input.map { mapping[$0] ?? $0 }) : ""
        let byStroke = stroke ? lookup(code, in: strokes) : ""
        let byComponent = input.contains(where: \.isNumber) ? "" : lookup(input, in: radicals)
        let preferred = ["mumu":"林", "renmu":"休", "longlonglong":"龘", "tututu":"垚"]
        var possible = byStroke + byComponent
        if let first = preferred[input], possible.contains(first) { possible = first + possible }
        var seen = Set<Character>()
        var items = [String]()
        for character in possible {
            if Task.isCancelled { return QuickInput.message("") }
            if seen.insert(character).inserted, renderable(String(character)) { items.append(String(character)) }
            if items.count == 36 { break }
        }
        guard !items.isEmpty else {
            return QuickInput.message(stroke ? "笔画 · 横竖撇捺折对应 hspnz 或 12345" : "拆字 · 继续输入部件拼音，如 jinjinjin")
        }
        let readings = items.prefix(3).compactMap { item -> String? in
            guard let reading = item.applyingTransform(.mandarinToLatin, reverse: false), reading != item else { return nil }
            return item + " " + reading
        }
        let mode = byStroke.isEmpty ? "拆字" : "笔画"
        return QuickInputResult(items: items, hint: ([mode] + readings).joined(separator: " · "))
    }
}
