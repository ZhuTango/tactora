import Foundation
import SQLite3

/// Extra ranking for the exact keys the user typed. Rime learns the resolved
/// syllables, which need not affect an abbreviation such as "d".
final class ChoiceHistory {
    static let shared = ChoiceHistory()
    private var db: OpaquePointer?

    struct Choice {
        let word: String
        let index: Int
    }

    private init() {
        try? IMEPreferences.makeDirectory(IMEPreferences.root)
        let file = IMEPreferences.root.appendingPathComponent("CandidateChoices.sqlite3")
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              sqlite3_exec(db, """
                  PRAGMA busy_timeout=80;
                  PRAGMA journal_mode=WAL;
                  CREATE TABLE IF NOT EXISTS rules (
                      spelling TEXT NOT NULL, word TEXT NOT NULL, action TEXT NOT NULL,
                      PRIMARY KEY(spelling,word)
                  ) WITHOUT ROWID;
                  CREATE TABLE IF NOT EXISTS links (
                      prior TEXT NOT NULL, word TEXT NOT NULL, weight INTEGER NOT NULL,
                      PRIMARY KEY(prior, word)
                  ) WITHOUT ROWID;
                  CREATE TABLE IF NOT EXISTS totals (
                      day TEXT PRIMARY KEY, characters INTEGER NOT NULL, commits INTEGER NOT NULL,
                      firsts INTEGER NOT NULL, minutes INTEGER NOT NULL, saved INTEGER NOT NULL
                  );
                  CREATE TABLE IF NOT EXISTS lastChoice (spelling TEXT NOT NULL);
                  CREATE TABLE IF NOT EXISTS beforeChoice (
                      spelling TEXT NOT NULL, word TEXT NOT NULL, score REAL NOT NULL, position INTEGER NOT NULL
                  );
                  PRAGMA synchronous=NORMAL;
                  CREATE TABLE IF NOT EXISTS choices (
                      spelling TEXT NOT NULL, word TEXT NOT NULL,
                      score REAL NOT NULL, position INTEGER NOT NULL,
                      PRIMARY KEY(spelling, word)
                  ) WITHOUT ROWID;
                  """, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            return
        }
    }

    deinit { sqlite3_close(db) }

    private func statement(_ sql: String, _ args: [String], row: ((OpaquePointer) -> Void)? = nil) -> Bool {
        var stmt: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, copy) == SQLITE_OK else { return false }
        }
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            row?(stmt)
            result = sqlite3_step(stmt)
        }
        return result == SQLITE_DONE
    }

    func ranked(_ spelling: String) -> [Choice] {
        var choices = [Choice]()
        _ = statement("""
            SELECT word, position FROM choices WHERE spelling = ?
            ORDER BY score DESC, word LIMIT 8
            """, [spelling]) { stmt in
            guard let word = sqlite3_column_text(stmt, 0) else { return }
            choices.append(Choice(word: String(cString: word), index: Int(sqlite3_column_int(stmt, 1))))
        }
        return choices
    }

    // Age only this spelling. An explicit correction carries more weight than
    // accepting the current default, so a string of space presses can't lock it in.
    func record(_ word: String, spelling: String, nativeIndex: Int, corrected: Bool) {
        guard statement("BEGIN IMMEDIATE", []) else { return }
        guard clearUndo(),
              statement("INSERT INTO lastChoice VALUES (?)", [spelling]),
              statement("INSERT INTO beforeChoice SELECT * FROM choices WHERE spelling=?", [spelling]),
              statement("UPDATE choices SET score = score * 0.75 WHERE spelling = ?", [spelling]),
              statement("""
                INSERT INTO choices(spelling, word, score, position) VALUES (?, ?, ?, ?)
                ON CONFLICT(spelling, word) DO UPDATE SET
                    score = score + excluded.score, position = excluded.position
                """, [spelling, word, corrected ? "2" : "1", String(nativeIndex)]),
              statement("DELETE FROM choices WHERE spelling = ? AND score < 0.1", [spelling]),
              statement("COMMIT", []) else {
            _ = statement("ROLLBACK", [])
            return
        }
    }
}

extension ChoiceHistory {
    // Keep one entry per full spelling; never persist the keys typed on the way.
    func recordIdentifier(_ word: String) {
        guard let key = IMEIdentifier.key(word) else { return }
        record(word, spelling: key, nativeIndex: 0, corrected: false)
    }

    func identifierCompletions(_ prefix: String, custom: [String], limit: Int) -> [String] {
        guard limit > 0, (1..<64).contains(prefix.utf8.count),
              prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return [] }
        let folded = prefix.lowercased()
        let start = "identifier:" + folded
        // Binary index bounds: "{" follows "z", and "_" must match literally.
        // The open lower bound excludes the original spelling.
        let bounds = [start, start + "{"]
        var actions = [String: String]()
        _ = statement("SELECT word,action FROM rules WHERE spelling > ? AND spelling < ?", bounds) {
            actions[String(cString: sqlite3_column_text($0, 0))] = String(cString: sqlite3_column_text($0, 1))
        }
        var result = [String]()
        var seen = Set<String>()
        func add(_ word: String, action: String? = nil) {
            guard result.count < limit, actions[word] == action, let key = IMEIdentifier.key(word),
                  key != start, key.hasPrefix(start), seen.insert(key).inserted else { return }
            result.append(word)
        }
        let ruled = actions.keys.sorted()
        for word in ruled { add(word, action: "pin") }
        for word in custom where word.utf8.count > prefix.utf8.count && word.lowercased().hasPrefix(folded) {
            add(word)
        }
        if result.count < limit {
            // Group before limiting so case variants do not crowd out other words.
            // SQLite returns the word from the row contributing MAX(score).
            _ = statement("""
                SELECT word, MAX(score) FROM choices WHERE spelling > ? AND spelling < ?
                GROUP BY spelling ORDER BY MAX(score) DESC, length(word), word LIMIT ?
                """, bounds + [String(limit + actions.count)]) {
                add(String(cString: sqlite3_column_text($0, 0)))
            }
        }
        for word in ruled { add(word, action: "lower") }
        return result
    }
}

extension ChoiceHistory {
    private func clearUndo() -> Bool {
        statement("DELETE FROM lastChoice", []) && statement("DELETE FROM beforeChoice", [])
    }

    private func transaction(_ work: () -> Bool) -> Bool {
        guard statement("BEGIN IMMEDIATE", []) else { return false }
        if work(), statement("COMMIT", []) { return true }
        _ = statement("ROLLBACK", [])
        return false
    }

    @discardableResult func undo() -> Bool {
        transaction {
            var valid = false
            return statement("SELECT spelling FROM lastChoice", []) { _ in valid = true } && valid &&
                statement("DELETE FROM choices WHERE spelling IN (SELECT spelling FROM lastChoice)", []) &&
                statement("INSERT INTO choices SELECT * FROM beforeChoice", []) && clearUndo()
        }
    }

    func rules(_ spelling: String) -> [String: String] {
        var result = [String: String]()
        _ = statement("SELECT word,action FROM rules WHERE spelling=?", [spelling]) {
            result[String(cString: sqlite3_column_text($0, 0))] = String(cString: sqlite3_column_text($0, 1))
        }
        return result
    }

    @discardableResult func setRule(_ action: String, spelling: String, word: String) -> Bool {
        guard ["pin", "lower", "hide", ""].contains(action), !word.isEmpty else { return false }
        return transaction {
            if action.isEmpty { return statement("DELETE FROM rules WHERE spelling=? AND word=?", [spelling, word]) }
            if action == "pin", !statement("DELETE FROM rules WHERE spelling=? AND action='pin'", [spelling]) { return false }
            return statement("INSERT OR REPLACE INTO rules VALUES (?,?,?)", [spelling, word, action])
        }
    }

    @discardableResult func forget(_ spelling: String, word: String) -> Bool {
        transaction {
            clearUndo() &&
            statement("DELETE FROM rules WHERE spelling=? AND word=?", [spelling, word]) &&
            statement("DELETE FROM choices WHERE spelling=? AND word=?", [spelling, word]) &&
            statement("DELETE FROM links WHERE prior=? OR word=?", [word,word])
        }
    }

    static func linkable(_ word: String) -> Bool {
        (1...6).contains(word.count) && word.unicodeScalars.allSatisfy { (0x3400...0x9fff).contains($0.value) }
    }

    func connect(_ prior: String, to word: String) {
        guard Self.linkable(prior), Self.linkable(word), prior != word else { return }
        _ = statement("""
            INSERT INTO links VALUES (?,?,1) ON CONFLICT(prior,word) DO UPDATE SET weight=weight+1
            """, [prior, word])
    }

    func following(_ word: String) -> [String] {
        guard Self.linkable(word) else { return [] }
        var result = [String]()
        _ = statement("SELECT word FROM links WHERE prior=? AND weight>=2 ORDER BY weight DESC,word LIMIT 4", [word]) {
            result.append(String(cString: sqlite3_column_text($0,0)))
        }
        let common = ["明天":["上午","下午","见"], "今天":["下午","晚上","上午"], "下午":["开会","三点","好"],
                      "收到":["谢谢","我来处理"], "谢谢":["你","大家"], "请问":["一下","可以"],
                      "方寸":["输入法","更新"], "发布":["版本","上线"], "鸣潮":["长离","更新"], "下周":["一","开会"]]
        for item in common[word] ?? [] where !result.contains(item) { result.append(item) }
        return Array(result.prefix(4))
    }

    struct Entry: Codable, Identifiable, Equatable {
        let spelling: String
        let word: String
        let score: Double?
        let position: Int?
        let action: String
        var id: String { spelling + "\t" + word }
    }

    private static let entrySQL = """
        SELECT spelling,word,score,position,coalesce(action,'') FROM choices LEFT JOIN rules USING(spelling,word)
        UNION ALL SELECT spelling,word,NULL,NULL,action FROM rules WHERE NOT EXISTS
        (SELECT 1 FROM choices WHERE choices.spelling=rules.spelling AND choices.word=rules.word)
        """

    func entries(matching query: String = "", limit: Int = 200) throws -> [Entry] {
        var list = [Entry]()
        let sql = """
            SELECT * FROM (\(Self.entrySQL)) WHERE instr(word,?) OR instr(spelling,?)
            ORDER BY 5 DESC,3 DESC,1,2 LIMIT ?
            """
        guard statement(sql, [query, query.lowercased(), String(limit)], row: { s in
            let learned = sqlite3_column_type(s, 2) != SQLITE_NULL
            list.append(Entry(spelling: String(cString: sqlite3_column_text(s, 0)),
                              word: String(cString: sqlite3_column_text(s, 1)),
                              score: learned ? sqlite3_column_double(s, 2) : nil,
                              position: learned ? Int(sqlite3_column_int(s,3)) : nil,
                              action: String(cString: sqlite3_column_text(s, 4))))
        }) else { throw CocoaError(.fileReadUnknown) }
        return list
    }

    struct Totals: Equatable {
        var characters = 0, commits = 0, firsts = 0, minutes = 0, saved = 0
        var rate: Int { commits == 0 ? 0 : Int((100 * Double(firsts) / Double(commits)).rounded()) }
        var speed: Int { characters / max(minutes, 1) }
    }

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static var lastMinute: Int?

    func count(characters: Int, first: Bool, saved: Int, time: Date = Date()) {
        guard characters > 0 else { return }
        let minute = Int(time.timeIntervalSince1970 / 60)
        if statement("""
            INSERT INTO totals VALUES (?,?,1,?,?,?) ON CONFLICT(day) DO UPDATE SET
            characters=characters+excluded.characters, commits=commits+1, firsts=firsts+excluded.firsts,
            minutes=minutes+excluded.minutes, saved=saved+excluded.saved
            """, [Self.dateFormat.string(from: time), String(characters), first ? "1" : "0",
                  Self.lastMinute == minute ? "0" : "1", String(max(0,saved))]) { Self.lastMinute = minute }
    }

    func totals(days: Int) -> Totals {
        var result = Totals()
        let start = Calendar.current.date(byAdding: .day, value: 1 - max(1, days), to: Date()) ?? Date()
        _ = statement("""
            SELECT sum(characters),sum(commits),sum(firsts),sum(minutes),sum(saved) FROM totals WHERE day>=?
            """, [Self.dateFormat.string(from: start)]) { s in
            let n = { (i: Int32) in Int(sqlite3_column_int64(s,i)) }
            result = Totals(characters: n(0), commits: n(1), firsts: n(2), minutes: n(3), saved: n(4))
        }
        return result
    }

    @discardableResult func clearStats() -> Bool {
        Self.lastMinute = nil
        return statement("DELETE FROM totals", [])
    }
    @discardableResult func clearLinks() -> Bool { statement("DELETE FROM links", []) }
}

extension ChoiceHistory {
    // Portable, versioned backup. Never copy the live LevelDB or SQLite WAL.
    private struct Backup: Codable {
        struct Link: Codable { let prior: String, word: String, weight: Int }
        let version: Int
        let phrases: String
        let entries: [Entry]
        let links: [Link]
    }

    func backup() throws -> Data {
        var links = [Backup.Link]()
        guard statement("BEGIN", []) else { throw CocoaError(.fileReadUnknown) }
        defer { _ = statement("ROLLBACK", []) }
        guard statement("SELECT * FROM links", [], row: { s in
            links.append(.init(prior: String(cString: sqlite3_column_text(s, 0)),
                               word: String(cString: sqlite3_column_text(s, 1)),
                               weight: Int(sqlite3_column_int(s, 2))))
        }) else { throw CocoaError(.fileReadUnknown) }
        return try JSONEncoder().encode(Backup(version: 1, phrases: IMEPreferences.phraseList(),
                                                entries: entries(limit: -1), links: links))
    }

    @discardableResult func restore(_ data: Data) throws -> URL {
        guard data.count <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let archive = try JSONDecoder().decode(Backup.self, from: data)
        let pattern = try NSRegularExpression(pattern: #"^(symbols:)?(pinyin|flypy):[a-z]{1,32}$"#)
        guard archive.version == 1, archive.entries.allSatisfy({ e in
            (pattern.firstMatch(in: e.spelling, range: NSRange(location: 0, length: e.spelling.utf16.count)) != nil ||
                IMEIdentifier.key(e.word) == e.spelling) &&
            (1...128).contains(e.word.count) && e.word.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil &&
            ["", "pin", "lower", "hide"].contains(e.action) && (e.position == nil) == (e.score == nil) &&
            (0...1000000).contains(e.position ?? 0) && (0...1000).contains(e.score ?? 0)
        }), archive.links.allSatisfy({ Self.linkable($0.prior) && Self.linkable($0.word) && $0.weight > 0 })
        else { throw CocoaError(.fileReadCorruptFile) }
        let original = try backup()
        let snapshot = IMEPreferences.root.appendingPathComponent("BeforeRestore-\(UUID().uuidString).json")
        try original.write(to: snapshot, options: .atomic)
        let old = try IMEPreferences.phraseList()
        var phrasesUpdated = false
        guard transaction({
            guard clearUndo(), clearLinks(), statement("DELETE FROM choices", []), statement("DELETE FROM rules", []) else { return false }
            for entry in archive.entries {
                let key = [entry.spelling,entry.word]
                if let score = entry.score, let position = entry.position,
                   !statement("INSERT INTO choices VALUES (?,?,?,?)", key + [String(score),String(position)]) { return false }
                if !entry.action.isEmpty,
                   !statement("INSERT INTO rules VALUES (?,?,?)", key + [entry.action]) { return false }
            }
            for link in archive.links {
                if !statement("INSERT INTO links VALUES (?,?,?)", [link.prior,link.word,String(link.weight)]) { return false }
            }
            do { try IMEPreferences.savePhrases(archive.phrases); phrasesUpdated = true; return true }
            catch { return false }
        }) else {
            if phrasesUpdated { try IMEPreferences.savePhrases(old) }
            throw CocoaError(.fileWriteUnknown)
        }
        IMEPreferences.notify()
        return snapshot
    }
}
