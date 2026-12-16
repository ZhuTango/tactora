import AppKit
@main struct Checks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("index-live-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "index.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let scope = root.appendingPathComponent("scope")
        try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
        let first = scope.appendingPathComponent("first.txt")
        try Data("test".utf8).write(to: first)
        let cache = root.appendingPathComponent("cache.json")
        // A sparse oversized cache must be discarded before decoding. The real root is still indexed.
        try Data().write(to: cache)
        let oversized = try FileHandle(forWritingTo: cache)
        try oversized.truncate(atOffset: 1_000_000_000)
        try oversized.close()
        let index = FileSearchIndex(defaults: defaults, cacheURL: cache, roots: [scope.path])
        func results(_ query: String) async -> [IndexedFile] {
            await withCheckedContinuation { continuation in index.search(query) { files, _ in continuation.resume(returning: files) } }
        }
        func wait(_ query: String, count: Int) async throws {
            for _ in 0..<120 {
                if await results(query).count == count && !index.state.scanning { return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            fatalError("Index timeout: \(query), expected \(count), state \(index.state)")
        }
        try await wait("first.txt", count: 1)
        precondition(index.state.watching)
        precondition(FileSearchIndex.covered("/docs/sub/file", by: ["/docs/sub"]))
        precondition(!FileSearchIndex.covered("/docs/sub-other/file", by: ["/docs/sub"]))
        func cacheDate() throws -> Date {
            try FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate] as! Date
        }
        let original = try cacheDate()
        index.rebuild()
        try await Task.sleep(nanoseconds: 500_000_000)
        let unchanged = try cacheDate()
        precondition(original == unchanged, "Unchanged index must not rewrite the cache")
        for _ in 0..<20 { index.requestRecovery() }
        for n in 0..<72 { try Data().write(to: scope.appendingPathComponent("batch-\(n).txt")) }
        try await wait("batch-", count: 72)
        try await Task.sleep(nanoseconds: 2_200_000_000)
        let afterStorm = try cacheDate()
        precondition(afterStorm == original, "Recovery burst must respect cooldown and incremental save delay")
        print("PASS: unchanged cache, recovery cooldown and 72-path incremental batch")
        let added = scope.appendingPathComponent("added.txt")
        try Data("new".utf8).write(to: added)
        try await wait("added.txt", count: 1)
        let renamed = scope.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: added, to: renamed)
        try await wait("renamed.txt", count: 1)
        let old = await results("added.txt"); precondition(old.isEmpty)
        try FileManager.default.removeItem(at: renamed)
        try await wait("renamed.txt", count: 0)
        precondition(FileManager.default.fileExists(atPath: cache.path))
        let excluded = scope.appendingPathComponent("project")
        let sibling = scope.appendingPathComponent("project-other")
        for dir in [excluded, sibling] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: dir.appendingPathComponent("manual.txt"))
        }
        try await wait("manual.txt", count: 2)
        index.setExclusions([excluded.path])
        try await wait("manual.txt", count: 1)
        try Data().write(to: excluded.appendingPathComponent("added-inside.txt"))
        try Data().write(to: scope.appendingPathComponent("sentinel.txt"))
        try await wait("sentinel.txt", count: 1)
        let hidden = await results("added-inside"); precondition(hidden.isEmpty)
        index.setExclusions([])
        try await wait("manual.txt", count: 2)
        try await wait("added-inside", count: 1)
        index.setRoots([])
        try await wait("first.txt", count: 0)
        for _ in 0..<30 {
            if !index.state.watching { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        precondition(!index.state.watching && index.state.roots.isEmpty)
        print("PASS: actual FSEvents add/rename/delete, cache storage and removing scopes stops watching")
    }
}
