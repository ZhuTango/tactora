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
        let file = IMEPreferences.root.appendingPathComponent("CandidateChoices.sqlite3")
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              sqlite3_exec(db, """
                  PRAGMA journal_mode=WAL;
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
        guard statement("UPDATE choices SET score = score * 0.75 WHERE spelling = ?", [spelling]),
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
