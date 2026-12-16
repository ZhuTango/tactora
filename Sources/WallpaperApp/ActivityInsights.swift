import Foundation
import IOKit

struct ActivityThermals {
    var temperature: Double?
    var rpm = [Int]()
    var controlled = false
    var watts: Double?
    var state = ProcessInfo.processInfo.thermalState

    static func systemWatts() -> Double? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        guard let data = IORegistryEntryCreateCFProperty(battery, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
              let mw = data["SystemLoad"] as? NSNumber, (1...500_000).contains(mw.intValue) else { return nil }
        return mw.doubleValue / 1000
    }
}

struct DevelopmentTask: Identifiable {
    let id: String
    let name: String
    let directory: String?
    let agent: Bool
    var pids = [Int32]()
    var memory: UInt64 = 0
    var cpu = 0.0
    var ports = Set<Int>()
    var tools = Set<String>()
    struct Folder {
        var count = 0
        var cpu = 0.0
        var memory: UInt64 = 0
        var ports = Set<Int>()
    }
    var folders = [String: Folder]()

    struct Entry {
        let pid: Int32
        let parent: Int32
        let tool: String
        let memory: UInt64
        let cpu: Double
    }

    static func directory(_ pid: Int32) -> String? {
        var v = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: v))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size else { return nil }
        let path = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.hasPrefix("/") && path != "/" && path != NSHomeDirectory() ? path : nil
    }

    static func collect(_ entries: [Int32: Entry], ports: [ListeningPort],
                        cwd: (Int32) -> String? = directory) -> [Self] {
        let agents: Set<String> = ["codex", "claude", "gemini", "aider", "opencode", "cursor-agent"]
        let runtimes: Set<String> = ["node", "bun", "deno", "python", "python3", "java", "ruby", "go", "swift", "xcodebuild", "cargo", "php", "uvicorn"]
        let listeners = Dictionary(grouping: ports, by: \.pid)
        let home = NSHomeDirectory()
        func projectFolder(_ pid: Int32) -> String? {
            guard let path = cwd(pid), !path.hasPrefix(home + "/Library/"),
                  !path.hasPrefix(home + "/."), !path.hasPrefix("/Applications/"),
                  !path.hasPrefix("/System/"), !path.hasPrefix("/private/var/"),
                  !path.contains(".app/Contents/") else { return nil }
            return path
        }
        var roots = [Int32: String]()
        var folders = [Int32: String]()
        var tasks = [String: Self]()
        for entry in entries.values {
            let tool = entry.tool.lowercased()
            let agent = agents.contains(tool)
            guard agent || runtimes.contains(tool) || tool.hasPrefix("python3.") else { continue }
            let folder = projectFolder(entry.pid)
            folders[entry.pid] = folder
            guard agent || folder != nil else { continue }
            let id = agent ? "agent-\(entry.pid)" : folder!
            roots[entry.pid] = id
            tasks[id] = Self(id: id, name: agent ? entry.tool : (id as NSString).lastPathComponent,
                             directory: folder, agent: agent)
        }
        for entry in entries.values where folders[entry.pid] == nil {
            if let root = roots[entry.parent], tasks[root]?.agent == true {
                folders[entry.pid] = projectFolder(entry.pid)
            }
        }
        for entry in entries.values {
            var cursor: Entry? = entry
            var owner: String?
            var directory: String?
            var visited = Set<Int32>()
            while let e = cursor, visited.insert(e.pid).inserted {
                if directory == nil { directory = folders[e.pid] }
                if let root = roots[e.pid] {
                    if owner == nil { owner = root }
                    if tasks[root]?.agent == true { owner = root; break }
                }
                cursor = entries[e.parent]
            }
            guard let owner, var task = tasks[owner] else { continue }
            if task.agent {
                if let path = directory {
                    task.folders[path, default: Folder()].count += 1
                    task.folders[path, default: Folder()].cpu += entry.cpu
                    task.folders[path, default: Folder()].memory.addIfValid(entry.memory)
                    for port in listeners[entry.pid] ?? [] { task.folders[path, default: Folder()].ports.insert(port.port) }
                }
            }
            task.pids.append(entry.pid)
            task.cpu += entry.cpu
            task.memory.addIfValid(entry.memory)
            task.tools.insert(entry.tool)
            for port in listeners[entry.pid] ?? [] { task.ports.insert(port.port) }
            tasks[owner] = task
        }
        return tasks.values.filter { !$0.pids.isEmpty }.sorted {
            if $0.agent != $1.agent { return $0.agent }
            return $0.id < $1.id
        }
    }
}

// Store only aggregate measurements and display names. No PID, paths or command lines.
struct ActivityRecord: Codable, Identifiable {
    let date: Date
    var id: Date { date }
    var cpu: Double?
    var memory: Double?
    var temperature: Double?
    var watts: Double?
    var rpm: Int?
    var gpu: Double?
    var swap: Double?
    var traffic: [String:[UInt64]]?
    var leader: String?
    var writes: [String: UInt64] = [:]
    var pressure: Int32 = 0
    var free: Int64?

    mutating func merge(_ sample: ActivitySample) {
        if let value = sample.hardware.gpu { gpu = max(gpu ?? 0, value) }
        if let value = sample.hardware.swap { swap = max(swap ?? 0, Double(value) / 1073741824) }
        if !sample.hardware.flows.isEmpty {
            if traffic == nil { traffic = [:] }
            for (name, flow) in sample.hardware.flows {
                var pair = traffic?[name] ?? [0,0]
                guard pair.count == 2 else { continue }
                pair[0].addIfValid(flow.received)
                pair[1].addIfValid(flow.sent)
                traffic?[name] = pair
            }
        }
        if let value = sample.cpu, value > (cpu ?? -1) {
            cpu = value
            if let top = sample.groups.max(by: { $0.cpu < $1.cpu }), top.cpu > 0 { leader = top.name }
        }
        if let value = sample.memory { memory = max(memory ?? 0, value) }
        if let value = sample.thermal.temperature { temperature = max(temperature ?? 0, value) }
        if let value = sample.thermal.watts { watts = max(watts ?? 0, value) }
        if let value = sample.thermal.rpm.max() { rpm = max(rpm ?? 0, value) }
        pressure = max(pressure, sample.pressure)
        if let value = sample.free { free = min(free ?? value, value) }
        for group in sample.groups where group.written > 0 {
            writes[group.name, default: 0].addIfValid(group.written)
        }
    }
}

extension ActivityRecord {
    // Long-term summaries do not include app names or per-app counters.
    static func hourly(_ input: [Self]) -> [Self] {
        var bins = [Date:Self]()
        for record in input {
            let hour = Date(timeIntervalSince1970: floor(record.date.timeIntervalSince1970 / 3600) * 3600)
            var row = bins[hour] ?? Self(date: hour)
            for key in [\Self.cpu, \.memory, \.temperature, \.watts, \.gpu, \.swap] {
                if let value = record[keyPath: key] { row[keyPath: key] = max(value, row[keyPath:key] ?? 0) }
            }
            if let rpm = record.rpm { row.rpm = max(row.rpm ?? 0, rpm) }
            if let free = record.free { row.free = min(row.free ?? free, free) }
            for value in record.writes.values { row.writes["total",default:0].addIfValid(value) }
            bins[hour] = row
        }
        return bins.values.sorted { $0.date < $1.date }
    }
}

actor ActivityArchive {
    private var older = [ActivityRecord]()
    private var summaries: URL { directory.appendingPathComponent("hourly.json") }
    func previousHours() -> [ActivityRecord] { older }

    private func compact(_ expired: [ActivityRecord], now: Date) throws {
        let valid = older.filter { now.timeIntervalSince($0.date) < 30*86400 && $0.date <= now }
        guard valid.count != older.count || !expired.isEmpty else { return }
        let next = ActivityRecord.hourly(valid + expired.filter { now.timeIntervalSince($0.date) < 30*86400 })
        try JSONEncoder().encode(next).write(to: summaries, options: .atomic)
        older = next
    }
    private let directory: URL
    private var records = [ActivityRecord]()
    private var loaded = false
    private var saved = Date.distantPast
    private var dirty = false
    private var failed = false

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Tactora/Activity", isDirectory: true)) { self.directory = directory }

    private func url(_ date: Date) -> URL {
        directory.appendingPathComponent(String(Int(date.timeIntervalSince1970)) + ".json")
    }

    private func load(_ now: Date) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        older = (try? JSONDecoder().decode([ActivityRecord].self, from: Data(contentsOf: summaries))) ?? []
        var expired = [ActivityRecord]()
        var items = [ActivityRecord]()
        for file in files where file.pathExtension == "json" {
            guard let time = Int(file.deletingPathExtension().lastPathComponent) else { continue }
            let date = Date(timeIntervalSince1970: Double(time))
            guard date <= now,
                  let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(ActivityRecord.self, from: data), record.date == date else {
                try FileManager.default.removeItem(at: file)
                continue
            }
            if now.timeIntervalSince(date) >= 86400 { expired.append(record) }
            else { items.append(record) }
        }
        try compact(expired, now: now)
        for item in expired { try FileManager.default.removeItem(at: url(item.date)) }
        records = items.sorted { $0.date < $1.date }
        loaded = true
    }

    private func save() throws {
        guard dirty, let record = records.last else { return }
        try JSONEncoder().encode(record).write(to: url(record.date), options: .atomic)
        dirty = false
    }

    func clear() -> Bool {
        older.removeAll()
        records.removeAll()
        loaded = false
        dirty = false
        saved = .distantPast
        do {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
            failed = false
        } catch { failed = true }
        return !failed
    }

    func record(_ sample: ActivitySample, now: Date = Date()) -> ([ActivityRecord], Bool) {
        do {
            if !loaded { try load(now) }
            let start = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 300) * 300)
            if records.last?.date != start {
                try save()
                try compact(records.filter { now.timeIntervalSince($0.date) >= 86400 }, now: now)
                while let first = records.first, now.timeIntervalSince(first.date) >= 86400 {
                    let file = url(first.date)
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                    records.removeFirst()
                }
                if let last = records.last, last.date > start { try load(now) }
                if records.last?.date != start { records.append(ActivityRecord(date: start)) }
                saved = .distantPast
            }
            records[records.count - 1].merge(sample)
            dirty = true
            if now.timeIntervalSince(saved) >= 60 {
                try save()
                saved = now
                failed = false
            }
        } catch { failed = true }
        return (records, failed)
    }
}

struct ActivityDiagnosis {
    let sample: ActivitySample
    let records: [ActivityRecord]

    var writes: [(name: String, bytes: UInt64)] {
        var values = [String: UInt64]()
        for record in records {
            for (name, count) in record.writes { values[name, default: 0].addIfValid(count) }
        }
        return values.map { ($0.key, $0.value) }.sorted {
            $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes
        }
    }

    var lowSpace: Bool {
        guard let free = sample.free, let capacity = sample.capacity, capacity > 0 else { return false }
        return free < 10 * 1_073_741_824 || Double(free) / Double(capacity) < 0.1
    }

    var hot: Bool {
        sample.thermal.state == .serious || sample.thermal.state == .critical || (sample.thermal.temperature ?? 0) >= 90
    }
}
