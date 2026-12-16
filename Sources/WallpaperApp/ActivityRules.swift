import Foundation

enum MonitorTile: String, CaseIterable, Codable, Identifiable {
    case cpu, memory, gpu, network, disk, battery, fans, bluetooth, agents, awake
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .gpu: return "square.3.layers.3d"
        case .network: return "network"
        case .disk: return "internaldrive"
        case .battery: return "battery.75"
        case .fans: return "fan"
        case .bluetooth: return "headphones"
        case .agents: return "sparkles"
        case .awake: return "moon.zzz"
        }
    }
    func title(_ en: Bool) -> String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return en ? "Memory" : "内存"
        case .gpu: return "GPU"
        case .network: return en ? "Network" : "网络"
        case .disk: return en ? "Disk" : "磁盘"
        case .battery: return en ? "Battery" : "电池"
        case .fans: return en ? "Thermals" : "温度与风扇"
        case .bluetooth: return en ? "Bluetooth" : "蓝牙设备"
        case .agents: return en ? "AI tools" : "AI 工具"
        case .awake: return en ? "Sleep blockers" : "阻止休眠"
        }
    }
}

enum MonitorRule: String, CaseIterable, Codable, Identifiable {
    case disk, cpu, appCPU, growth, pressure, heat, peripheral, sleep, idle, writes
    var id: String { rawValue }
    var standard: Int {
        switch self {
        case .disk: return 10
        case .cpu: return 90
        case .appCPU: return 100
        case .growth: return 1024
        case .pressure: return 2
        case .heat: return 90
        case .peripheral: return 20
        case .sleep: return 120
        case .idle: return 60
        case .writes: return 50
        }
    }
    var range: ClosedRange<Int> {
        switch self {
        case .disk, .peripheral: return 1...50
        case .cpu: return 10...100
        case .appCPU: return 25...800
        case .growth: return 128...16384
        case .pressure: return 2...4
        case .heat: return 60...105
        case .sleep, .idle: return 5...720
        case .writes: return 1...500
        }
    }
    var step: Int {
        switch self {
        case .growth: return 128
        case .appCPU: return 25
        case .pressure: return 2
        case .sleep, .idle: return 5
        default: return 1
        }
    }
    func title(_ en: Bool) -> String {
        switch self {
        case .disk: return en ? "Low free space" : "磁盘剩余空间不足"
        case .cpu: return en ? "High CPU for 3 min" : "整机 CPU 持续 3 分钟偏高"
        case .appCPU: return en ? "App CPU for 3 min (per core)" : "应用 CPU 持续 3 分钟偏高（单核）"
        case .growth: return en ? "App memory growth in 10 min" : "应用内存 10 分钟增量"
        case .pressure: return en ? "Memory pressure" : "内存压力"
        case .heat: return en ? "High CPU temperature" : "CPU 温度过高"
        case .peripheral: return en ? "Low accessory battery" : "蓝牙设备电量低"
        case .sleep: return en ? "Prolonged sleep prevention" : "持续阻止休眠"
        case .idle: return en ? "Possibly idle dev server" : "开发服务可能闲置"
        case .writes: return en ? "App writes in 24h" : "应用 24 小时累计写入"
        }
    }
    func threshold(_ value: Int, _ en: Bool) -> String {
        switch self {
        case .growth: return "\(value) MB"
        case .pressure: return value == 4 ? (en ? "Critical" : "严重") : (en ? "Warning" : "较高")
        case .heat: return "\(value) °C"
        case .sleep, .idle: return "\(value) " + (en ? "min" : "分钟")
        case .writes: return "\(value) GB"
        default: return "\(value)%"
        }
    }
}

struct MonitorPreferences: Codable, Equatable {
    var tiles = MonitorTile.allCases
    var hidden = Set<MonitorTile>()
    static let menuLimit = 3
    var bar: [MonitorTile] = [.cpu]

    mutating func setMenuTile(_ tile: MonitorTile, visible: Bool) {
        if visible {
            guard bar.count < Self.menuLimit, !bar.contains(tile) else { return }
            bar.append(tile)
        } else {
            bar.removeAll { $0 == tile }
        }
    }

    mutating func shiftMenuTile(_ tile: MonitorTile, by offset: Int) {
        guard let index = bar.firstIndex(of: tile), bar.indices.contains(index + offset) else { return }
        bar.swapAt(index, index + offset)
    }

    // The legacy twoLines flag only grouped multiple metrics, never a single reading.
    private var inlineReadings: Bool?
    var twoLines: Bool {
        get { inlineReadings != true }
        set { inlineReadings = !newValue }
    }
    var showMenu = true
    var codex = false
    var banners = false
    var mutedUntil = Date.distantPast
    var disabled = Set<MonitorRule>()
    var thresholds = [MonitorRule:Int]()
    func limit(_ key: MonitorRule) -> Int { thresholds[key] ?? key.standard }
    static let key = "monitor.preferences.v1"
    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
}

struct MonitorFinding: Identifiable {
    let rule: MonitorRule
    let detail: String
    var id: String { rule.id }
}

struct MonitorEvaluator {
    private var baseline = [(Date, [String:UInt64])]()
    private var lastDate: Date?
    private var appSince = [String:Date]()
    private var hotSince: Date?
    private var idleSince = [String:Date]()
    private var lastSent = [MonitorRule:Date]()
    private var lastBaseline = Date.distantPast

    mutating func evaluate(_ sample: ActivitySample, records: [ActivityRecord], prefs: MonitorPreferences, now: Date) -> [MonitorFinding] {
        if let lastDate, !(0...150).contains(now.timeIntervalSince(lastDate)) {
            baseline = []; appSince = [:]; hotSince = nil; idleSince = [:]; lastBaseline = .distantPast
        }
        lastDate = now
        var found = [MonitorFinding]()
        func add(_ key: MonitorRule, _ text: String) {
            if !prefs.disabled.contains(key) { found.append(MonitorFinding(rule:key, detail:text)) }
        }
        if let free = sample.free, let cap = sample.capacity, cap > 0 {
            let percent = Double(free) * 100 / Double(cap)
            if percent < Double(prefs.limit(.disk)) { add(.disk,String(format:"%.1f%% · %.1f GB",percent,Double(free)/1073741824)) }
        }
        if let cpu = sample.cpu, cpu * 100 >= Double(prefs.limit(.cpu)) {
            hotSince = hotSince ?? now
            if let hotSince, now.timeIntervalSince(hotSince) >= 180 {
                add(.cpu, String(format:"%.0f%% · ",cpu * 100) + (sample.groups.max { $0.cpu < $1.cpu }?.name ?? ""))
            }
        } else { hotSince = nil }
        var active = [String:Date]()
        for group in sample.groups where group.cpu >= Double(prefs.limit(.appCPU)) {
            active[group.id] = appSince[group.id] ?? now
            if let date = active[group.id], now.timeIntervalSince(date) >= 180, !found.contains(where: { $0.rule == .appCPU }) {
                add(.appCPU,group.name + String(format:" · %.1f%%",group.cpu))
            }
        }
        appSince = active
        if sample.pressure >= prefs.limit(.pressure) { add(.pressure, "macOS") }
        if let temp = sample.thermal.temperature, temp >= Double(prefs.limit(.heat)) {
            add(.heat,String(format:"%.1f °C",temp))
        } else if sample.thermal.state == .critical || sample.thermal.state == .serious { add(.heat, "macOS") }
        if let low = sample.hardware.devices.min(by: { $0.value < $1.value }), low.value <= prefs.limit(.peripheral) {
            add(.peripheral,low.key + " · \(low.value)%")
        }
        if let long = sample.hardware.awake.filter({ !["Tactora","caffeinate"].contains($0.key) }).max(by: { $0.value < $1.value }),
           long.value >= prefs.limit(.sleep)*60 { add(.sleep,long.key + " · \(long.value/60) min") }
        if let row = ActivityDiagnosis(sample:sample,records:records).writes.first, Double(row.bytes)/1073741824 >= Double(prefs.limit(.writes)) {
            add(.writes,row.name + String(format:" · %.1f GB",Double(row.bytes)/1073741824))
        }
        baseline.removeAll { now.timeIntervalSince($0.0) > 660 }
        if let old = baseline.first, now.timeIntervalSince(old.0) >= 600 {
            let changes = sample.groups.compactMap { group -> (String,UInt64)? in
                guard let start = old.1[group.id], group.memory > start else { return nil }
                return (group.name,(group.memory-start)/1048576)
            }
            if let max = changes.max(by: { $0.1 < $1.1 }), max.1 >= prefs.limit(.growth) { add(.growth,max.0 + " · +\(max.1) MB") }
        }
        if now.timeIntervalSince(lastBaseline) >= 60 {
            baseline.append((now,Dictionary(uniqueKeysWithValues:sample.groups.map { ($0.id,$0.memory) })))
            lastBaseline = now
        }
        if sample.developmentChecked {
            var idle = [String:Date]()
            for task in sample.tasks where !task.agent && !task.ports.isEmpty && task.cpu < 0.5 {
                let key = task.id + task.pids.sorted().map(String.init).joined(separator:",")
                idle[key] = idleSince[key] ?? now
                if let since = idle[key], now.timeIntervalSince(since) >= Double(prefs.limit(.idle)*60),
                   !found.contains(where: { $0.rule == .idle }) { add(.idle,task.name + " · :\(task.ports.min() ?? 0)") }
            }
            idleSince = idle
        }
        return found
    }

    mutating func nextBanner(_ findings: [MonitorFinding], prefs: MonitorPreferences, now: Date) -> MonitorFinding? {
        guard prefs.banners, prefs.mutedUntil <= now else { return nil }
        guard let first = findings.first(where: { now.timeIntervalSince(lastSent[$0.rule] ?? .distantPast) >= 3600 }) else { return nil }
        lastSent[first.rule] = now
        return first
    }
}
