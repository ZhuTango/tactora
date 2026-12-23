import Foundation
import Darwin

/// Explicit, read-only queries against the menu bar app's atomic snapshots.
/// Initializing ClipboardStore or FileSearchIndex here would start a second
/// writer and could purge entries, start a watcher or request disk access.
enum QuickInputHistory {
    private struct History: Decodable {
        struct Entry: Decodable {
            let kind: String
            let text: String
            let date: Date
            let pinned: Bool?
            let alias: String?
            let group: String?
        }
        let version: Int
        let enabled: Bool
        let retentionDays: Int
        let entries: [Entry]
    }

    static func location(_ directory: FileManager.SearchPathDirectory, _ file: String) -> URL? {
        #if IME_TESTS
        return ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(file)
        }
        #else
        return FileManager.default.urls(for: directory, in: .userDomainMask).first?
            .appendingPathComponent("local.tango.macbglive").appendingPathComponent(file)
        #endif
    }

    static func clipboard(_ query: String) -> QuickInputResult {
        guard !Task.isCancelled else { return QuickInput.message("") }
        guard QuickInput.hostDefaults.object(forKey: "toolEnabled.clipboard") as? Bool != false,
              let url = location(.applicationSupportDirectory, "clipboard.json"),
              let data = try? BoundedFileReader.read(url, maximumBytes: 16 * 1024 * 1024),
              let history = try? JSONDecoder().decode(History.self, from: data),
              history.version == 1, history.enabled else {
            return QuickInput.message("请先在方寸开启剪贴板历史")
        }
        let cutoff = Date().addingTimeInterval(-86400 * (history.retentionDays == 30 ? 30 : 7))
        var items = [String]()
        var seen = Set<String>()
        for entry in history.entries.prefix(1000) {
            guard !Task.isCancelled else { return QuickInput.message("") }
            guard entry.kind == "text", entry.date > cutoff || entry.pinned == true,
                  entry.text.utf8.count <= 64 * 1024,
                  !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if !query.isEmpty {
                let fields = [entry.alias, entry.group, entry.text].compactMap { $0 }
                guard fields.contains(where: { $0.localizedCaseInsensitiveContains(query) ||
                    phonetics(String($0.prefix(128))).contains(query)
                }) else { continue }
            }
            if seen.insert(entry.text).inserted { items.append(entry.text) }
            if items.count == 12 { break }
        }
        return QuickInputResult(items: items, hint: items.isEmpty ? "剪贴板 · 没有匹配的文字" : "剪贴板 · 选择后插入完整原文")
    }

    // transliterate names only, never the indexed files' contents
    private static func phonetics(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: { $0.properties.isIdeographic }),
              let latin = name.applyingTransform(.mandarinToLatin, reverse: false) else { return "" }
        let parts = FileSearchQuery.fold(latin).split { !$0.isLetter && !$0.isNumber }
        return parts.joined() + "\n" + String(parts.compactMap(\.first))
    }

    static func files(_ query: String) async -> QuickInputResult {
        guard let url = location(.cachesDirectory, "file-index-v1.json") else {
            return QuickInput.message("请先在方寸启用文件搜索")
        }
        return await cache.search(query, url: url)
    }

    private static let cache = FileCache()

    /// The menu bar index can contain 200,000 names. Decode it once per
    /// generation off the input event loop and evict it after a short pause.
    private actor FileCache {
        private struct Saved: Decodable {
            let version: Int
            let files: [IndexedFile]
            let roots: [String]
            let exclusions: [String]?
        }
        private struct Row {
            let file: IndexedFile
            let name: String
            let pinyin: String

            // Both sides are already lowercased. Use literal UTF-8 matching
            // here instead of locale-aware scans over up to 200,000 names.
            func rank(for term: UnsafePointer<CChar>) -> Int? {
                if term.pointee == 0 { return 0 }
                if let hit = name.withCString({ start -> Int? in
                    guard let match = strstr(start, term) else { return nil }
                    if match != start { return 2 }
                    return strcmp(start, term) == 0 ? 0 : 1
                }) { return hit }
                return !pinyin.isEmpty && pinyin.withCString { strstr($0, term) != nil } ? 3 : nil
            }
        }
        private var lastModified: Date?
        private var roots = [String]()
        private var exclusions = [String]()
        private var rows = [Row]()
        private var remaining = [IndexedFile]()
        private var cleanup: Task<Void, Never>?

        private func expireSoon() {
            cleanup?.cancel()
            cleanup = Task {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled else { return }
                rows.removeAll()
                remaining.removeAll()
                lastModified = nil
            }
        }

        private func load(_ url: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let modified = attributes[.modificationDate] as? Date else { throw CocoaError(.fileReadUnknown) }
            guard modified != lastModified else { return }
            rows.removeAll()
            remaining.removeAll()
            lastModified = nil
            let data = try BoundedFileReader.read(url, maximumBytes: 99_999_999)
            try Task.checkCancellation()
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            guard saved.version == 1, saved.files.count <= FileSearchScanner.capacity else {
                throw CocoaError(.fileReadCorruptFile)
            }
            roots = saved.roots
            exclusions = saved.exclusions ?? []
            remaining = saved.files
            lastModified = modified
        }

        // An incoming letter may cancel a query while a large snapshot is
        // being indexed. Resume that work rather than decoding it repeatedly.
        private func indexNames() throws {
            guard !remaining.isEmpty else { return }
            rows.reserveCapacity(rows.count + remaining.count)
            var keys = [String: String]()
            while !remaining.isEmpty {
                if remaining.count.isMultiple(of: 128) { try Task.checkCancellation() }
                let file = remaining.removeLast()
                guard let slash = file.path.lastIndex(of: "/") else { continue }
                let name = file.path[file.path.index(after: slash)...].lowercased()
                var pinyin = ""
                if name.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
                    pinyin = keys[name] ?? QuickInputHistory.phonetics(name)
                    keys[name] = pinyin
                }
                rows.append(Row(file: file, name: name, pinyin: pinyin))
            }
            remaining.removeAll()
        }

        func search(_ query: String, url: URL) -> QuickInputResult {
            guard !Task.isCancelled else { return QuickInput.message("") }
            defer { expireSoon() }
            do { try load(url) } catch is CancellationError {
                return QuickInput.message("")
            } catch {
                return QuickInput.message("文件索引暂不可用 · 请先打开方寸的文件搜索")
            }
            let defaults = QuickInput.hostDefaults
            let home = FileManager.default.homeDirectoryForCurrentUser
            let paths = defaults.stringArray(forKey: "fileSearch.roots.v1") ??
                ["Desktop", "Downloads", "Documents"].map { home.appendingPathComponent($0).path }
            let excluded = defaults.stringArray(forKey: "fileSearch.exclusions.v1") ?? []
            // A changed scope can leave an old snapshot on disk while the app
            // reindexes. Never offer paths from a previous configuration.
            guard Set(paths) == Set(roots), Set(excluded) == Set(exclusions) else {
                rows.removeAll()
                remaining.removeAll()
                lastModified = nil
                return QuickInput.message("文件搜索范围已更改 · 请等待方寸刷新索引")
            }
            guard !query.utf8.contains(0) else { return QuickInput.message("文件 · 没有匹配的名称") }
            do { try indexNames() } catch { return QuickInput.message("") }
            return query.withCString { matching($0) }
        }

        private func matching(_ term: UnsafePointer<CChar>) -> QuickInputResult {
            var matches = [(rank: Int, file: IndexedFile)]()
            for (index, item) in rows.enumerated() {
                if index.isMultiple(of: 256), Task.isCancelled { return QuickInput.message("") }
                guard let rank = item.rank(for: term) else { continue }
                if let worst = matches.last, matches.count == 12,
                   rank > worst.rank || (rank == worst.rank && item.file.modified <= worst.file.modified) { continue }
                let path = item.file.path
                guard path.hasPrefix("/"), !path.contains("/../"), !path.contains("/./"),
                      roots.contains(where: { FileSearchScanner.contains(path, in: $0) }),
                      !exclusions.contains(where: { FileSearchScanner.contains(path, in: $0) }) else { continue }
                let position = matches.firstIndex {
                    rank < $0.rank || (rank == $0.rank && item.file.modified > $0.file.modified)
                } ?? matches.count
                matches.insert((rank, item.file), at: position)
                if matches.count > 12 { matches.removeLast() }
            }
            let hint = matches.isEmpty ? "文件 · 没有匹配的名称" : "文件 · 输入名称或拼音，选择后插入路径"
            return QuickInputResult(items: matches.map { $0.file.path }, hint: hint)
        }
    }
}
