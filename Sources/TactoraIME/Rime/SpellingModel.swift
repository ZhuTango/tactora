import Foundation

/// Public dictionary side tables. All scores describe pinyin syllables, never
/// user text. The decoder considers one mistyped syllable per composition.
final class SpellingModel {
    static private(set) var shared: SpellingModel?

    private struct Tables: Decodable {
        let codes: [String]
        let short: [String: String]
        let english: [String: String]
        let mixed: [String: String]
    }

    private struct Edit {
        let syllable: Int
        let cost: Int
    }

    private let tables: Tables
    private let weights: [UInt8]
    private var exact = [UInt64: Int]()
    private var variants = [UInt64: [Edit]]()
    private var prefixes = [String: [String]]()

    static func load(from shared: URL) {
        let root = shared.appendingPathComponent("build")
        guard let data = try? Data(contentsOf: root.appendingPathComponent("spelling.json")),
              let tables = try? JSONDecoder().decode(Tables.self, from: data),
              let bytes = try? Data(contentsOf: root.appendingPathComponent("syllables.bin")),
              !tables.codes.isEmpty, bytes.count == tables.codes.count * tables.codes.count else { return }
        Self.shared = SpellingModel(tables, Array(bytes))
    }

    // Five bits per letter. Even a six-letter syllable plus an extra keystroke
    // fits in a register. No String slicing in the decoder's inner loop.
    private static func key<T: Sequence>(_ letters: T) -> UInt64 where T.Element == UInt8 {
        letters.reduce(0) { ($0 << 5) | UInt64($1 & 31) }
    }

    private init(_ data: Tables, _ weights: [UInt8]) {
        self.tables = data
        self.weights = weights
        for (id, syllable) in data.codes.enumerated() {
            let bytes = Array(syllable.utf8)
            exact[Self.key(bytes)] = id
            guard bytes.count >= 3 else { continue }
            for i in bytes.indices {
                var edited = bytes
                edited.remove(at: i)
                variants[Self.key(edited), default: []].append(Edit(syllable: id, cost: 5))
                if i > 0, bytes[i - 1] != bytes[i] {
                    edited = bytes
                    edited.swapAt(i - 1, i)
                    variants[Self.key(edited), default: []].append(Edit(syllable: id, cost: 1))
                }
            }
        }
        for code in data.english.keys where code.utf8.count >= 4 {
            prefixes[String(code.prefix(3)), default: []].append(code)
        }
    }

    func english(_ code: String) -> String? { tables.english[code] }
    func mixed(_ code: String) -> String? { tables.mixed[code] }
    func abbreviation(_ code: String) -> String? { tables.short[code] }

    func completions(_ code: String) -> [String] {
        guard code.utf8.count >= 3, let keys = prefixes[String(code.prefix(3))] else { return [] }
        return keys.filter { $0 != code && $0.hasPrefix(code) }
            .sorted { ($0.utf8.count, $0) < ($1.utf8.count, $1) }
            .prefix(2).compactMap { tables.english[$0] }
    }

    private struct Path {
        var ids = [Int]()
        var score = 0
        var penalty = 0
        var lastEdited = false
        var editPair = 0
    }

    private func append(_ id: Int, penalty: Int, to path: Path, best: inout Path?) {
        let pair = path.ids.last.map { Int(weights[$0 * tables.codes.count + id]) } ?? 0
        let score = path.score + pair - 13 - penalty
        if let old = best, old.score >= score { return }
        let adjacent = penalty > 0 || path.lastEdited
        best = Path(ids: path.ids + [id], score: score, penalty: path.penalty + penalty,
                    lastEdited: penalty > 0, editPair: adjacent ? max(pair, path.editPair) : path.editPair)
    }

    private func decode(_ bytes: [UInt8], repair: Bool) -> Path? {
        let n = bytes.count
        var clean = [Path?](repeating: nil, count: n + 1)
        var edited = clean
        clean[0] = Path()
        for start in 0..<n where clean[start] != nil || edited[start] != nil {
            var key: UInt64 = 0
            for end in start..<min(start + (repair ? 7 : 6), n) {
                key = (key << 5) | UInt64(bytes[end] & 31)
                if let id = exact[key] {
                    if let path = clean[start] { append(id, penalty: 0, to: path, best: &clean[end + 1]) }
                    if let path = edited[start] { append(id, penalty: 0, to: path, best: &edited[end + 1]) }
                }
                guard repair, let path = clean[start], end > start else { continue }
                if let edits = variants[key] {
                    for edit in edits {
                        append(edit.syllable, penalty: edit.cost, to: path, best: &edited[end + 1])
                    }
                }
                // Remove one extra letter from the typed segment. Repeated
                // keys are likelier than arbitrary omissions.
                guard end - start >= 2 else { continue }
                for i in start...end {
                    let shift = (end - i) * 5
                    let shorter = ((key >> (shift + 5)) << shift) | (key & ((1 << shift) - 1))
                    guard let id = exact[shorter] else { continue }
                    let repeatKey = i > start && bytes[i - 1] == bytes[i]
                    append(id, penalty: repeatKey ? 2 : 6, to: path, best: &edited[end + 1])
                }
            }
        }
        return repair ? edited[n] : clean[n]
    }

    func syllables(_ code: String) -> [String]? {
        decode(Array(code.utf8), repair: false)?.ids.map { tables.codes[$0] }
    }

    func correction(_ code: String, valid: [String]?) -> (code: String, confident: Bool)? {
        if valid != nil {
            // Some repeats are also legal splits, e.g. ni-ha-ao. Only
            // shorten them if a strong adjacent pair replaces the split.
            guard zip(code.utf8, code.utf8.dropFirst()).contains(where: { $0 == $1 }) else { return nil }
        }
        guard code.utf8.count >= 5, let path = decode(Array(code.utf8), repair: true),
              path.ids.count >= 2, path.editPair >= 4 else { return nil }
        if let valid, !(path.penalty == 2 && path.editPair >= 8 && path.ids.count < valid.count) {
            return nil
        }
        let repaired = path.ids.map { tables.codes[$0] }.joined()
        // A trailing initial is usually the start of the next syllable.
        // Never silently drop it in a mixed full/abbreviated spelling.
        if code.dropLast() == repaired && path.penalty == 6 { return nil }
        return (repaired, path.editPair >= 7 && (path.penalty < 6 || code.utf8.count >= 7))
    }

    // Respect initial/final boundaries: en-eng must never rewrite a substring
    // in the middle of an unrelated syllable. Rank alternatives by context.
    func fuzzy(_ syllables: [String], groups: Set<String>) -> [String] {
        var matches: [(String, Int)] = []
        let pairs = groups.sorted().map { $0.split(separator: "-").map(String.init) }
        for (index, original) in syllables.enumerated() {
            for pair in pairs where pair.count == 2 {
                for (from, to) in [(pair[1], pair[0]), (pair[0], pair[1])] {
                    let alternative: String
                    if from.first == "a" || from.first == "i" || from.first == "e" {
                        guard original.hasSuffix(from) else { continue }
                        alternative = String(original.dropLast(from.count)) + to
                    } else {
                        guard original.hasPrefix(from) else { continue }
                        alternative = to + original.dropFirst(from.count)
                    }
                    guard let id = exact[Self.key(alternative.utf8)] else { continue }
                    var copy = syllables
                    copy[index] = alternative
                    var score = 0
                    if index > 0, let previous = exact[Self.key(copy[index - 1].utf8)] {
                        score += Int(weights[previous * tables.codes.count + id])
                    }
                    if index + 1 < copy.count, let next = exact[Self.key(copy[index + 1].utf8)] {
                        score += Int(weights[id * tables.codes.count + next])
                    }
                    matches.append((copy.joined(), score))
                }
            }
        }
        return matches.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.prefix(2).map(\.0)
    }
}
