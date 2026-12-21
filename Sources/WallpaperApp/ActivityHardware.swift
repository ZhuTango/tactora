import Foundation
import IOKit
import Darwin

struct ActivityBattery {
    var percent: Int
    var plugged: Bool
    var charging: Bool
    var cycles: Int?
    var health: Double?
    var minutes: Int?
    var watts: Double?
}

struct ActivityFlow {
    var received: UInt64 = 0
    var sent: UInt64 = 0
    var down = 0.0
    var up = 0.0
}

struct ActivityHardware {
    var latency: Double?
    static let coreCounts: (Int32,Int32)? = {
        var fast: Int32 = 0, efficient: Int32 = 0, length = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.physicalcpu",&fast,&length,nil,0) == 0,
              sysctlbyname("hw.perflevel1.physicalcpu",&efficient,&length,nil,0) == 0 else { return nil }
        return (fast,efficient)
    }()
    var gpu: Double?
    var swap: UInt64?
    var compressed: UInt64?
    var battery: ActivityBattery?
    var devices = [String: Int]()
    var awake = [String: Int]()
    var flows = [String: ActivityFlow]()
    var networkAvailable = false
    var uptime: Int = 0
    var load: Double?
    var codex = [CodexReading]()
    var cpuCores = [Double]()
}

struct CodexReading {
    var date: Date
    var project: String?
    var state: String
    var limitsDate: Date?
    var limits: [Limit]
    struct Limit {
        let minutes: Int
        let used: Double
        let reset: Date
    }

    var turns = [ActivityHandoffTurn]()

    // The quota, status and handoff use the same bounded read. Only derived
    // metadata survives this call, never a conversation, command or tool result.
    static func parse(_ data: Data, project: String?, now: Date, directory: String? = nil) -> Self? {
        var limits = [Limit]()
        var state = ""
        var date: Date?
        var limitsDate: Date?
        var parser = ActivityHandoffParser(directory: directory)
        let formatter = ISO8601DateFormatter(), seconds = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // Read complete lines in file order so that cumulative counters and
        // command results can be linked without guessing across a missing record.
        let lines = data.split(separator: 10)
        if lines.count > 1024 { parser = ActivityHandoffParser(directory: nil) }
        for line in lines.suffix(1024) {
            guard !Task.isCancelled else { return nil }
            guard (40..<65536).contains(line.count),
                  let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String:Any],
                  let kind = event["type"] as? String,
                  let payload = event["payload"] as? [String:Any],
                  let stamp = event["timestamp"] as? String,
                  let time = formatter.date(from: stamp) ?? seconds.date(from: stamp) else {
                parser.gap()
                continue
            }
            if (0..<86400).contains(now.timeIntervalSince(time)) {
                parser.receive(kind: kind, payload: payload, at: time)
            }
            guard kind == "event_msg", let type = payload["type"] as? String else { continue }
            date = time
            if ["task_complete","turn_aborted","task_started","agent_message","item_completed"].contains(type) {
                state = type
            }
            if let rates = payload["rate_limits"] as? [String:Any],
               (rates["limit_id"] as? String ?? "codex") == "codex" {
                var available = [Limit]()
                for key in ["primary","secondary"] {
                    guard let limit = rates[key] as? [String:Any], let minutes = limit["window_minutes"] as? Int, (1...525600).contains(minutes),
                          let used = limit["used_percent"] as? Double, (0...100).contains(used),
                          let reset = limit["resets_at"] as? Double, reset < 32503680000,
                          reset > now.timeIntervalSince1970 else { continue }
                    available.append(Limit(minutes: minutes, used: used, reset: Date(timeIntervalSince1970: reset)))
                }
                if !available.isEmpty { limits = available; limitsDate = time }
            }
        }
        guard let date else { return nil }
        return Self(date: date, project: project, state: state, limitsDate: limitsDate, limits: limits, turns: parser.turns)
    }

    static func recent(now: Date, root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")) -> [Self] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy/MM/dd"
        var files = [(URL, Date)]()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        for offset in 0...2 {
            guard let day = Calendar.current.date(byAdding: .day, value: -offset, to: now) else { continue }
            let folder = root.appendingPathComponent(format.string(from: day))
            guard folder.resolvingSymlinksInPath().path == folder.path,
                  let urls = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else { continue }
            for case let url as URL in urls.prefix(4096) {
                guard !Task.isCancelled else { return [] }
                guard url.pathExtension == "jsonl", url.lastPathComponent.hasPrefix("rollout-"),
                      let info = try? url.resourceValues(forKeys: keys),
                      info.isRegularFile == true, info.isSymbolicLink == false, let modified = info.contentModificationDate,
                      (-60..<86400).contains(now.timeIntervalSince(modified)) else { continue }
                files.append((url, modified))
            }
        }
        var seen = Set<UUID>()
        return files.sorted { $0.1 > $1.1 }.prefix(6).compactMap { url, _ in
            guard !Task.isCancelled else { return nil }
            // Also refuse a symlink swapped in between enumeration and open.
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var stat = Darwin.stat()
            guard fstat(fd, &stat) == 0, (stat.st_mode & S_IFMT) == S_IFREG, stat.st_uid == getuid(), stat.st_nlink == 1 else { return nil }
            var directory: String?
            if let head = try? handle.read(upToCount: 65536), let line = head.split(separator: 10).first,
               let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String:Any],
               json["type"] as? String == "session_meta", let meta = json["payload"] as? [String:Any] {
                if let raw = meta["id"] as? String, let id = UUID(uuidString: raw), !seen.insert(id).inserted { return nil }
                directory = ActivityHandoffParser.path(meta["cwd"])
            }
            guard let size = try? handle.seekToEnd() else { return nil }
            let offset = size > 524288 ? size - 524288 : 0
            guard (try? handle.seek(toOffset: offset)) != nil, var data = try? handle.read(upToCount: 524288) else { return nil }
            if offset > 0 {
                guard let boundary = data.firstIndex(of: 10) else { return nil }
                data.removeSubrange(...boundary)
            }
            return parse(data, project: directory.map { ($0 as NSString).lastPathComponent }, now: now,
                         directory: offset == 0 ? directory : nil)
        }
    }
}

struct HardwareProbe {
    private var previous = [Int32: (String, UInt64, UInt64)]()
    private var lastNet: TimeInterval?
    private var cached = ActivityHardware()
    private var lastDevices = Date.distantPast
    private var lastAssertions = Date.distantPast
    private var lastAI = Date.distantPast
    private var cores = [(UInt64, UInt64)]()

    private static func property(_ service: String, _ key: String) -> Any? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func battery() -> ActivityBattery? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        func number(_ key: String) -> NSNumber? {
            IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        }
        guard let percent = number("CurrentCapacity")?.intValue else { return nil }
        let data = property("AppleSmartBattery","BatteryData") as? [String:Any]
        var value = ActivityBattery(percent: percent, plugged: number("ExternalConnected")?.boolValue == true,
                                    charging: number("IsCharging")?.boolValue == true, cycles: number("CycleCount")?.intValue)
        if let design = data?["DesignCapacity"] as? Double, design > 0, let nominal = data?["NominalChargeCapacity"] as? Double {
            value.health = nominal * 100 / design
        }
        if let minutes = number("TimeRemaining")?.intValue, (1...1440).contains(minutes) { value.minutes = minutes }
        if let voltage = number("Voltage")?.doubleValue, let ma = number("Amperage")?.int64Value {
            let power = voltage * Double(ma) / 1e6
            if abs(power) < 500 { value.watts = power }
        }
        return value
    }

    static func run(_ binary: String, _ args: [String]) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    static func accessories(_ data: Data) -> [String:Int] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
              let groups = root["SPBluetoothDataType"] as? [[String:Any]] else { return [:] }
        var output = [String:Int]()
        for group in groups {
            for device in group["device_connected"] as? [[String:[String:Any]]] ?? [] {
                for (name, fields) in device {
                    for (key, raw) in fields where key.hasPrefix("device_batteryLevel") {
                        let text = String(describing: raw).filter(\.isNumber)
                        guard let level = Int(text), (0...100).contains(level) else { continue }
                        let suffix = String(key.dropFirst("device_batteryLevel".count))
                        output[name + (suffix == "Main" || suffix.isEmpty ? "" : " · " + suffix)] = level
                    }
                }
            }
        }
        return output
    }

    static func blockers(_ text: String) -> [String:Int] {
        var result = [String:Int]()
        for line in text.split(separator: "\n") {
            guard line.contains("pid "), let left = line.firstIndex(of: "("), let right = line.firstIndex(of: ")"), left < right,
                  let end = line.firstIndex(of: "]") else { continue }
            let name = String(line[line.index(after: left)..<right])
            let fields = line[line.index(after: end)...].split(separator: " ")
            guard fields.count >= 2, name != "powerd",
                  ["NoIdleSleepAssertion","PreventUserIdleSystemSleep","NoDisplaySleepAssertion","PreventUserIdleDisplaySleep","PreventSystemSleep"].contains(String(fields[1])) else { continue }
            let parts = fields[0].split(separator: ":").compactMap { Int($0) }
            guard parts.count == 3 else { continue }
            result[name] = max(result[name] ?? 0, parts[0]*3600 + parts[1]*60 + parts[2])
        }
        return result
    }

    mutating func network(_ text: String, groups: [ActivityGroup], now: TimeInterval) -> [String:ActivityFlow] {
        let names = Dictionary(uniqueKeysWithValues: groups.flatMap { group in group.pids.map { ($0,group.name) } })
        let elapsed = now - (lastNet ?? now)
        var output = [String:ActivityFlow]()
        var next = [Int32:(String,UInt64,UInt64)]()
        var latencies = [Double]()
        for line in text.split(separator: "\n") {
            if line.hasPrefix("tcp") || line.hasPrefix("udp") {
                if line.hasPrefix("tcp"), !line.contains("127.0.0.1"), !line.contains("::1:"),
                   let last = line.split(separator:",").last, last.hasSuffix(" ms"),
                   let ms = Double(last.dropLast(3)), ms > 0 { latencies.append(ms) }
                continue
            }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let token = fields[0].split(separator: ".").last,
                  let pid = Int32(token), let name = names[pid], let input = UInt64(fields[1]), let upload = UInt64(fields[2]) else { continue }
            next[pid] = (name,input,upload)
            guard let old = previous[pid], old.0 == name, elapsed > 0 else { continue }
            let rx = ActivitySampler.delta(input, old.1), tx = ActivitySampler.delta(upload, old.2)
            if rx == 0 && tx == 0 { continue }
            output[name,default: ActivityFlow()].received.addIfValid(rx)
            output[name,default: ActivityFlow()].sent.addIfValid(tx)
            output[name,default: ActivityFlow()].down += Double(rx)/elapsed
            output[name,default: ActivityFlow()].up += Double(tx)/elapsed
        }
        cached.latency = latencies.isEmpty ? nil : latencies.sorted()[latencies.count/2]
        lastNet = now
        previous = next
        return output
    }

    mutating func cpuUsage() -> [Double] {
        var count: natural_t = 0, size: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(size) * 4) }
        var next = [(UInt64,UInt64)](), result = [Double]()
        for i in 0..<Int(count) {
            let offset = i*4
            let busy = UInt64(UInt32(bitPattern: info[offset])) + UInt64(UInt32(bitPattern: info[offset+1])) + UInt64(UInt32(bitPattern: info[offset+3]))
            let total = busy + UInt64(UInt32(bitPattern: info[offset+2]))
            next.append((busy,total))
            if cores.indices.contains(i), total > cores[i].1, busy >= cores[i].0 {
                result.append(min(1,Double(busy-cores[i].0)/Double(total-cores[i].1)))
            } else { result.append(0) }
        }
        defer { cores = next }
        return cores.isEmpty ? [] : result
    }

    mutating func read(groups: [ActivityGroup], compressed: UInt64?, ai: Bool, networkEnabled: Bool) -> ActivityHardware {
        let now = Date()
        let stats = Self.property("IOAccelerator","PerformanceStatistics") as? [String:Any]
        cached.gpu = (stats?["Device Utilization %"] as? NSNumber).map { min(1,max(0,$0.doubleValue/100)) }
        cached.battery = Self.battery()
        cached.compressed = compressed
        cached.cpuCores = cpuUsage()
        var swap = xsw_usage(), length = MemoryLayout<xsw_usage>.size
        cached.swap = sysctlbyname("vm.swapusage", &swap, &length, nil, 0) == 0 ? swap.xsu_used : nil
        var boot = timeval()
        length = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0 { cached.uptime = Int(now.timeIntervalSince1970) - boot.tv_sec }
        var load = 0.0
        if getloadavg(&load, 1) == 1 { cached.load = load }
        if now.timeIntervalSince(lastDevices) > 120 {
            lastDevices = now
            cached.devices = Self.run("/usr/sbin/system_profiler",["SPBluetoothDataType","-json"]).map(Self.accessories) ?? [:]
        }
        if now.timeIntervalSince(lastAssertions) > 15 {
            lastAssertions = now
            cached.awake = Self.run("/usr/bin/pmset",["-g","assertions"]).map { Self.blockers(String(decoding:$0,as:UTF8.self)) } ?? [:]
        }
        if !ai { cached.codex = []; lastAI = .distantPast }
        else if now.timeIntervalSince(lastAI) > 30 {
            cached.codex = CodexReading.recent(now: now)
            lastAI = now
        }
        cached.flows = [:]
        cached.networkAvailable = false
        if networkEnabled, let data = Self.run("/usr/bin/nettop",["-L","1","-n","-x","-J","bytes_in,bytes_out,rtt_avg"]) {
            let text = String(decoding: data, as: UTF8.self)
            let flows = network(text, groups: groups, now: ProcessInfo.processInfo.systemUptime)
            cached.flows = flows
            cached.networkAvailable = text.contains("bytes_in")
        }
        return cached
    }
}
