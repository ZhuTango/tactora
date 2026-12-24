import Foundation

enum IMEMode: String, CaseIterable {
    case light, smart, ai
}

/// The input method may run without the menu-bar app. Replace each preference
/// independently so a change on one side never overwrites a different field.
enum IMEPreferences {
    #if IME_TESTS
    static let changed = Notification.Name("local.tango.macbglive.ime.tests.\(ProcessInfo.processInfo.processIdentifier)")
    #else
    static let changed = Notification.Name("local.tango.macbglive.inputmethod.changed")
    #endif
    static let root: URL = {
        #if IME_TESTS
        if let path = ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tactora/InputMethod", isDirectory: true)
    }()
    static let dataDirectory = root.appendingPathComponent("Rime", isDirectory: true)

    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private static func read(_ key: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(key), encoding: .utf8)) ?? ""
    }

    private static func write(_ key: String, _ value: String) {
        guard read(key) != value else { return }
        do {
            try makeDirectory(root)
            try value.write(to: root.appendingPathComponent(key), atomically: true, encoding: .utf8)
        } catch {
            NSLog("Unable to save input method preference %@", key)
        }
        notify()
    }

    static func notify() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil,
                                                                      deliverImmediately: true)
    }

    static var mode: IMEMode {
        get { IMEMode(rawValue: read("mode")) ?? .light }
        set { write("mode", newValue.rawValue) }
    }
    static var flypy: Bool {
        get { read("layout") == "flypy" }
        set { write("layout", newValue ? "flypy" : "pinyin") }
    }
    static var ollamaModel: String {
        get { read("ollama") }
        set { write("ollama", newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}

enum IMEIdentifier {
    private static let sensitivePrefixes = [
        "sk_", "pk_", "rk_", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_",
        "glpat_", "xoxb_", "xoxp_", "api_key_", "apikey_", "password_", "secret_", "token_",
        "access_token_", "refresh_token_", "private_key_", "secret_key_", "bearer_"
    ]

    static func key(_ word: String) -> String? {
        guard (4...64).contains(word.utf8.count), word.first?.isLetter == true, word.last != "_",
              word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              word.lazy.filter(\.isLetter).prefix(3).count == 3,
              word.contains("_") || (word.contains(where: \.isLowercase) && word.dropFirst().contains(where: \.isUppercase))
        else { return nil }
        let folded = word.lowercased()
        guard !sensitivePrefixes.contains(where: folded.hasPrefix) else { return nil }
        // Avoid remembering opaque token-like runs even outside secure fields.
        for part in word.split(separator: "_") where part.count >= 16 && Set(part).count >= 6 {
            if part.allSatisfy(\.isHexDigit) || part.filter(\.isNumber).count >= 4 ||
                (part.contains(where: \.isLowercase) && part.filter(\.isUppercase).count >= 6) { return nil }
        }
        return "identifier:" + folded
    }
}

enum IMEPhraseError: Error, Equatable {
    case invalidLine(Int), tooMany
}

extension IMEPreferences {
    static let phrases = dataDirectory.appendingPathComponent("custom_phrase.txt")
    // Rime should ignore literal completions, which have no pinyin shortcut.
    private static let identifierRow = "# identifier\t"

    static func phraseList() throws -> String {
        guard FileManager.default.fileExists(atPath: phrases.path) else { return "" }
        let table = try String(contentsOf: phrases, encoding: .utf8)
        return table.split(whereSeparator: \.isNewline).compactMap { row -> String? in
            if row.hasPrefix(identifierRow) { return String(row.dropFirst(identifierRow.count)) }
            guard row.first != "#" else { return nil }
            let fields = row.split(separator: "\t")
            return fields.count >= 2 ? "\(fields[1])=\(fields[0])" : nil
        }.joined(separator: "\n")
    }

    static func savePhrases(_ text: String) throws {
        var rows = ["# Rime table", "# coding: utf-8", "#@/db_name\tcustom_phrase.txt", "#@/db_type\ttabledb"]
        var entries = Set<String>()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if IMEIdentifier.key(line) != nil {
                guard entries.insert(line).inserted else { continue }
                guard entries.count <= 1000 else { throw IMEPhraseError.tooMany }
                rows.append(identifierRow + line)
                continue
            }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, (1...32).contains(parts[0].utf8.count),
                  parts[0].utf8.allSatisfy({ (97...122).contains($0) }),
                  (1...128).contains(parts[1].count), !parts[1].hasPrefix("#"),
                  parts[1].rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            else { throw IMEPhraseError.invalidLine(index + 1) }
            let key = parts[1] + "\t" + parts[0]
            guard entries.insert(key).inserted else { continue }
            guard entries.count <= 1000 else { throw IMEPhraseError.tooMany }
            rows.append(key + "\t" + String(1001 - entries.count))
        }
        try makeDirectory(dataDirectory)
        try (rows.joined(separator: "\n") + "\n").write(to: phrases, atomically: true, encoding: .utf8)
        notify()
    }
}

enum IMESkin: String, CaseIterable, Codable {
    case system, changli, bamboo, ocean, sakura, twilight
}

enum IMEChangli: String, CaseIterable {
    case portrait, studio, ink, flame, moon, snow
}

enum IMETone: String, Codable { case original, automatic, light, dark }

struct IMEColorPair: Codable, Equatable {
    var background: Int?
    var highlight: Int?
}

/// Store editor overrides separately for each skin. A photo is a local,
/// generated identifier, never a user path that the input source opens.
struct IMEArtOptions: Codable, Equatable {
    var tone = IMETone.original
    var day = IMEColorPair()
    var night = IMEColorPair()
    var photo: UUID?
    var sampledColor: Int?
    var zoom = 100
    var horizontal = 0
    var vertical = 0
    var width = 100
    var opacity = 100

    var normalized: Self {
        var result = self
        result.zoom = min(240, max(65, zoom))
        result.horizontal = min(100, max(-100, horizontal))
        result.vertical = min(100, max(-100, vertical))
        result.width = min(150, max(60, width))
        result.opacity = min(100, max(0, opacity))
        return result
    }
}

enum IMESpacing: String, CaseIterable, Codable {
    case compact, regular, spacious
}

enum IMEAIShortcuts: String, Codable, CaseIterable {
    case controlLetters, optionLetters, controlDigits, off

    var labels: [String] {
        switch self {
        case .controlLetters: return ["⌃⇧J", "⌃⇧R", "⌃⇧Y"]
        case .optionLetters: return ["⌥⇧J", "⌥⇧R", "⌥⇧Y"]
        case .controlDigits: return ["⌃⇧1", "⌃⇧2", "⌃⇧3"]
        case .off: return []
        }
    }

    func hint(english: Bool) -> String {
        let names = english ? ["Correct", "Polish", "Translate"] : ["纠错", "润色", "英译"]
        return zip(labels, names).map { "\($0) \($1)" }.joined(separator: "     ")
    }
}

struct IMEAppearance: Codable, Equatable {
    // Optional keys preserve layouts saved by previous versions.
    private var quiet: Bool?
    private var staticSelection: Bool?
    private var artworkOptions: [String: IMEArtOptions]?
    var minimal: Bool {
        get { quiet ?? false }
        set { quiet = newValue ? true : nil }
    }
    var motion: Bool {
        get { staticSelection != true }
        set { staticSelection = newValue ? nil : true }
    }
    var artOptions: IMEArtOptions {
        get { artworkOptions?[skin.rawValue]?.normalized ?? IMEArtOptions() }
        set {
            var options = artworkOptions ?? [:]
            let normalized = newValue.normalized
            options[skin.rawValue] = normalized == IMEArtOptions() ? nil : normalized
            artworkOptions = options.isEmpty ? nil : options
        }
    }

    // Decode preferences written before AI shortcut selection was introduced.
    private var shortcutSelection: IMEAIShortcuts?
    var aiShortcuts: IMEAIShortcuts {
        get { shortcutSelection ?? .controlLetters }
        set { shortcutSelection = newValue == .controlLetters ? nil : newValue }
    }

    // Older builds have no artwork choice. Unknown choices must not reset
    // pagination, font size or keyboard shortcuts when switching versions.
    private var changliSelection: String?
    var changli: IMEChangli {
        get { changliSelection.flatMap(IMEChangli.init(rawValue:)) ?? .flame }
        set { changliSelection = newValue == .flame ? nil : newValue.rawValue }
    }

    var skin = IMESkin.system
    var pageSize = 5
    var perRow = 5
    var fontSize = 17
    var spacing = IMESpacing.regular
    var showNumbers = true
    // Preserve the stored key. Only show the compact page marker after page one.
    var showHeader = true
    var showPortrait = true
    var anglePaging = true
    var commaPaging = false

    var normalized: Self {
        var style = self
        style.pageSize = min(9, max(3, pageSize))
        style.perRow = min(style.pageSize, max(1, perRow))
        style.fontSize = min(26, max(13, fontSize))
        return style
    }
}

extension IMEPreferences {
    // Save the page geometry and its keyboard mapping atomically. The input
    // method reads this once when activated and again on a change notification.
    static var appearance: IMEAppearance {
        get {
            let data = Data(read("appearance.json").utf8)
            return (try? JSONDecoder().decode(IMEAppearance.self, from: data))?.normalized ?? IMEAppearance()
        }
        set {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let data = try? encoder.encode(newValue.normalized) {
                write("appearance.json", String(decoding: data, as: UTF8.self))
            }
        }
    }
}
