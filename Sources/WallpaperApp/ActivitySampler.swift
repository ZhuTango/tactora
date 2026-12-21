import Foundation
import Darwin

extension UInt64 {
    mutating func addIfValid(_ measurement: UInt64) {
        let sum = addingReportingOverflow(measurement)
        if !sum.overflow { self = sum.partialValue }
    }
}

struct ActivityGroup: Identifiable {
    let id: String
    let name: String
    var pids = [Int32]()
    var memory: UInt64 = 0
    var cpu = 0.0
    var written: UInt64 = 0
    var io = 0.0
}

struct ListeningPort: Hashable {
    let pid: Int32
    let address: String
    var port: Int { Int(address.split(separator: ":").last ?? "") ?? 0 }

    static func parse(_ output: String) -> [Self] {
        var pid: Int32?
        var result = Set<Self>()
        for line in output.split(separator: "\n") {
            switch line.first {
            case "p": pid = Int32(line.dropFirst())
            case "n":
                if let pid { result.insert(Self(pid: pid, address: String(line.dropFirst()))) }
            default: break
            }
        }
        return result.sorted { ($0.port, $0.pid, $0.address) < ($1.port, $1.pid, $1.address) }
    }

    static func read() -> [Self]? {
        guard let output = HardwareProbe.run("/usr/sbin/lsof", ["-nP", "-a", "-u", String(getuid()), "-iTCP", "-sTCP:LISTEN", "-Fpn"]) else { return nil }
        return parse(String(decoding: output, as: UTF8.self))
    }
}

struct ActivitySample {
    var cpu: Double?
    var memory: Double?
    var down: Double?
    var up: Double?
    var free: Int64?
    var capacity: Int64?
    var pressure: Int32 = 0
    var swapPages: UInt64?
    var processNames = [Int32: String]()
    var listenerDirectories = [Int32: String]()
    var listenerApps = [Int32: Int32]()
    var births = [Int32: UInt64]()
    var groups = [ActivityGroup]()
    var hardware = ActivityHardware()
    var thermal = ActivityThermals()
    var developmentChecked = false
    var tasks = [DevelopmentTask]()
    var ports: [ListeningPort]?
}

actor ActivitySampler {
    private var hardware = HardwareProbe()
    private var compressed: UInt64?
    private var previous = [Int32: rusage_info_v2]()
    private var timestamp: TimeInterval?
    private var ticks: (busy: UInt64, total: UInt64)?
    private var traffic = [String: (UInt64, UInt64)]()

    func reset() {
        hardware = HardwareProbe()
        previous.removeAll()
        timestamp = nil
        ticks = nil
        traffic.removeAll()
    }

    func sample(includePorts: Bool, development: Bool = false, fan: ActivityThermals? = nil, ai: Bool = false, networkEnabled: Bool = true) -> ActivitySample {
        var result = ActivitySample()
        let now = ProcessInfo.processInfo.systemUptime
        let interval = now - (timestamp ?? now)
        timestamp = now
        result.cpu = cpuLoad()
        result.memory = usedMemory(swapPages: &result.swapPages)
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &result.pressure, &size, nil, 0)
        let disk = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        result.free = disk?.volumeAvailableCapacity.map(Int64.init)
        result.capacity = disk?.volumeTotalCapacity.map(Int64.init)
        if let counters = network() {
            if interval > 0 && !traffic.isEmpty {
                var down = 0.0, up = 0.0
                for (name, pair) in counters {
                    guard let old = traffic[name] else { continue }
                    down += Double(UInt32(truncatingIfNeeded: pair.0 &- old.0)) / interval
                    up += Double(UInt32(truncatingIfNeeded: pair.1 &- old.1)) / interval
                }
                result.down = down
                result.up = up
            }
            traffic = counters
        } else { traffic.removeAll() }
        if let fan {
            result.thermal = fan
        } else if let snapshot = try? FanSMC().snapshot() {
            result.thermal.temperature = snapshot.maximumTemperature
            result.thermal.rpm = snapshot.fans.sorted { $0.id < $1.id }.map { Int($0.actual.rounded()) }
        }
        result.thermal.watts = ActivityThermals.systemWatts()
        if includePorts || development { result.ports = ListeningPort.read() }
        var entries = [Int32: DevelopmentTask.Entry]()
        result.groups = applications(interval, development: development, entries: &entries)
        result.births = previous.mapValues(\.ri_proc_start_abstime)
        if development { result.developmentChecked = true; result.tasks = DevelopmentTask.collect(entries, ports: result.ports ?? []) }
        if development { result.processNames = entries.mapValues(\.tool) }
        if development, let ports = result.ports {
            let appPIDs = Set(result.groups.filter { $0.id.hasSuffix(".app") }.flatMap(\.pids))
            let owners = Dictionary(result.tasks.flatMap { task in task.pids.map { ($0, task) } }, uniquingKeysWith: { first, _ in first })
            for port in ports {
                if let owner = owners[port.pid] {
                    if owner.agent {
                        let matches = owner.folders.filter { $0.value.ports.contains(port.port) }
                        if matches.count == 1 { result.listenerDirectories[port.pid] = matches.first?.key }
                    } else { result.listenerDirectories[port.pid] = owner.directory }
                }
                guard includePorts else { continue }
                var candidate = port.pid
                var visited = Set<Int32>()
                while let node = entries[candidate], visited.insert(candidate).inserted {
                    if appPIDs.contains(candidate) { result.listenerApps[port.pid] = candidate }
                    candidate = node.parent
                }
            }
        }
        result.hardware = hardware.read(groups: result.groups, compressed: compressed, ai: ai, networkEnabled: networkEnabled)
        return result
    }

    private func cpuLoad() -> Double? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) {
            host_statistics(host, HOST_CPU_LOAD_INFO, UnsafeMutableRawPointer($0).assumingMemoryBound(to: integer_t.self), &count)
        }
        guard status == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        let total = busy + UInt64(t.2)
        defer { ticks = (busy, total) }
        guard let ticks, total > ticks.total, busy >= ticks.busy else { return nil }
        return min(1, Double(busy - ticks.busy) / Double(total - ticks.total))
    }

    private func usedMemory(swapPages: inout UInt64?) -> Double? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
        let status = withUnsafeMutablePointer(to: &vm) {
            host_statistics64(host, HOST_VM_INFO64, UnsafeMutableRawPointer($0).assumingMemoryBound(to: integer_t.self), &count)
        }
        guard status == KERN_SUCCESS else { return nil }
        let total = vm.swapins.addingReportingOverflow(vm.swapouts)
        if !total.overflow { swapPages = total.partialValue }
        compressed = UInt64(vm.compressor_page_count) * UInt64(vm_kernel_page_size)
        let pages = Double(vm.internal_page_count) - Double(vm.purgeable_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)
        return max(0, min(1, pages * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory)))
    }

    private func network() -> [String: (UInt64, UInt64)]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var values = [String: (UInt64, UInt64)]()
        var next = head
        while let current = next {
            let entry = current.pointee
            next = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en"), entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
            values[name] = (UInt64(data.ifi_ibytes), UInt64(data.ifi_obytes))
        }
        return values
    }

    static func groupPath(_ path: String) -> String {
        guard let range = path.range(of: ".app/") else { return path }
        return String(path[..<range.upperBound].dropLast())
    }

    // A task exiting during proc_pid_rusage may return a negative page count
    // encoded as UInt64 (e.g. 0xfffffffffffff000). Never add it to a group.
    static func footprint(_ value: UInt64) -> UInt64 {
        Int64(bitPattern: value) >= 0 ? value : 0
    }

    static func delta(_ latest: UInt64, _ baseline: UInt64) -> UInt64 {
        guard latest >= baseline, latest <= UInt64(Int64.max) else { return 0 }
        return latest - baseline
    }

    private func applications(_ interval: Double, development: Bool, entries: inout [Int32: DevelopmentTask.Entry]) -> [ActivityGroup] {
        var pids = [Int32](repeating: 0, count: max(256, Int(proc_listallpids(nil, 0)) + 128))
        let length = Int32(pids.count * 4)
        let count = proc_listallpids(&pids, length)
        var current = [Int32: rusage_info_v2]()
        var groups = [String: ActivityGroup]()
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let seconds = Double(timebase.numer) / Double(timebase.denom) / 1e9
        var buffer = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
            var r = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &r) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
            }
            guard status == 0, current[pid] == nil, proc_pidpath(pid, &buffer, 4096) > 0 else { continue }
            current[pid] = r
            let path = String(cString: buffer)
            let key = Self.groupPath(path)
            var cpu = 0.0
            let name = (key as NSString).lastPathComponent
            var group = groups[key] ?? ActivityGroup(id: key, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
            group.pids.append(pid)
            let memory = Self.footprint(r.ri_phys_footprint)
            group.memory.addIfValid(memory)
            if let old = previous[pid], old.ri_proc_start_abstime == r.ri_proc_start_abstime, interval > 0 {
                let elapsed = Double(Self.delta(r.ri_user_time, old.ri_user_time))
                    + Double(Self.delta(r.ri_system_time, old.ri_system_time))
                cpu = elapsed * seconds / interval * 100
                group.cpu += cpu
                let written = Self.delta(r.ri_diskio_byteswritten, old.ri_diskio_byteswritten)
                let read = Self.delta(r.ri_diskio_bytesread, old.ri_diskio_bytesread)
                group.written.addIfValid(written)
                group.io += (Double(read) + Double(written)) / interval
            }
            if development {
                var bsd = proc_bsdinfo()
                let size = Int32(MemoryLayout.size(ofValue: bsd))
                if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, bsd.pbi_uid == getuid() {
                    entries[pid] = .init(pid: pid, parent: Int32(bsd.pbi_ppid), tool: (path as NSString).lastPathComponent,
                                         memory: memory, cpu: cpu)
                }
            }
            groups[key] = group
        }
        previous = current
        return Array(groups.values)
    }
}

extension ActivitySample {
    var repeatedServices: [String] {
        struct Service: Hashable { var path: String; var name: String }
        var listeners: [Service: [Int32: Set<Int>]] = [:]
        for port in ports ?? [] {
            guard let path = listenerDirectories[port.pid], let name = processNames[port.pid], port.port > 0 else { continue }
            listeners[Service(path: path, name: name), default: [:]][port.pid, default: []].insert(port.port)
        }
        let descriptions = listeners.compactMap { service, byPID -> String? in
            let numbers = Set(byPID.values.joined())
            guard byPID.count > 1, numbers.count > 1 else { return nil }
            return (service.path as NSString).lastPathComponent + " · " + service.name + " · " +
                numbers.sorted().prefix(6).map { ":" + String($0) }.joined(separator: " ")
        }
        return Array(Set(descriptions).sorted().prefix(4))
    }
}
