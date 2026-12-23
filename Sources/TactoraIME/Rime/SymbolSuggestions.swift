import Foundation

/// A separate list of shortcuts inside the text candidate stream. Symbols
/// never enter the Rime user dictionary or the text preference namespace.
struct SymbolSuggestions {
    private static let first = 2
    private static let maximum = 3
    private static var emoji: [String: [String]] = [:]

    static func load(from shared: URL) {
        let file = shared.appendingPathComponent("build/emoji.txt")
        guard let table = try? String(contentsOf: file, encoding: .utf8) else { return }
        for line in table.split(separator: "\n") {
            let pair = line.split(separator: "\t", maxSplits: 1)
            guard pair.count == 2, pair[0].count > 1 else { continue }
            // OpenCC rows start with the original text followed by alternatives.
            let fields = pair[1].split(separator: " ")
            guard fields.first == pair[0] else { continue }
            emoji[String(pair[0])] = fields.dropFirst().map(String.init)
        }
    }

    private(set) var items: [String] = []
    var cursor: Int?
    var slots: Range<Int> { Self.first..<(Self.first + items.count) }

    func symbol(at position: Int) -> String? {
        slots.contains(position) ? items[position - Self.first] : nil
    }

    // Number of native text items strictly before a given display position.
    func textIndex(_ position: Int) -> Int {
        position - min(items.count, max(0, position - Self.first))
    }

    func displayIndex(_ textIndex: Int) -> Int {
        textIndex < Self.first ? textIndex : textIndex + items.count
    }

    mutating func populate(input: String, words: [String], flypy: Bool, spelling: String,
                           privateMode: Bool = false) {
        guard words.count >= Self.first else { return }
        let curated = SymbolLexicon.suggestions(input: input, words: words, flypy: flypy)
        let options = curated.isEmpty ? Self.emoji[words[0]] ?? [] : curated
        guard !options.isEmpty else { return }
        let key = "symbols:" + spelling
        let rules = privateMode ? [:] : ChoiceHistory.shared.rules(key)
        let preferred = privateMode ? [] : ChoiceHistory.shared.ranked(key)
            .map(\.word).filter(options.contains)
        let pinned = options.filter { rules[$0] == "pin" }
        let normal = (preferred + options).filter { rules[$0] == nil }
        let lowered = options.filter { rules[$0] == "lower" }
        var seen = Set(words)
        for value in pinned + normal + lowered where value.count == 1 && seen.insert(value).inserted {
            // The mapping may include emoji from a newer Unicode version
            // than the OS. Avoid offering unassigned characters as boxes.
            guard value.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .unassigned }) else { continue }
            items.append(value)
            if items.count == Self.maximum { break }
        }
    }
}
