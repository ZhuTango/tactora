import Foundation
import Darwin
import IOKit.pwr_mgt

/// A watch follows an instance, even if its executable changes via exec().
struct WatchProcess: Hashable {
    let pid: pid_t
    let started: UInt64

    struct Reading {
        let key: WatchProcess
        let parent: pid_t
        let memory: UInt64?
        let counters: [UInt64]
    }

    static func read(_ pid: pid_t) -> Reading? {
        guard pid > 1 else { return nil }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: bsd))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size,
              bsd.pbi_uid == getuid(), bsd.pbi_status != SZOMB else { return nil }
        var r = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &r) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
        }
        guard status == 0, r.ri_proc_start_abstime > 0 else { return nil }
        let key = Self(pid: pid, started: r.ri_proc_start_abstime)
        let bytes = Int64(bitPattern: r.ri_phys_footprint)
        return Reading(key: key, parent: Int32(bsd.pbi_ppid), memory: bytes < 0 ? nil : UInt64(bytes),
                       counters: [r.ri_user_time, r.ri_system_time, r.ri_diskio_bytesread, r.ri_diskio_byteswritten])
    }

    /// Failure to read an instance is not proof it exited.
    func missingReason() -> WatchReport.End {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: bsd))
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
            if bsd.pbi_status == SZOMB { return .exited }
            return .unavailable
        }
        return errno == ESRCH ? .exited : .unavailable
    }

    // Inspect only sockets belonging to observed instances at the boundaries. Avoid
    // launching lsof in the sampling loop or waiting for an external process on exit.
    func ports(socketBudget: inout Int) -> Set<Int>? {
        guard Self.read(pid)?.key == self else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let estimate = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard estimate > 0 else { return nil }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: min(4096, Int(estimate) / stride + 16))
        let limit = Int32(fds.count * stride)
        errno = 0
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, limit)
        guard bytes >= 0, bytes < limit, bytes > 0 || errno == 0 else { return nil }
        var ports = Set<Int>()
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            guard socketBudget > 0, !Task.isCancelled else { return nil }
            socketBudget -= 1
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout.size(ofValue: socket))
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size else {
                if errno == EBADF { continue } // This descriptor closed between the two calls.
                return nil
            }
            guard socket.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
            if port != 0 { ports.insert(Int(port)) }
        }
        return Self.read(pid)?.key == self ? ports : nil
    }
}

struct WatchSnapshot {
    var members = Set<WatchProcess>()
    var memory: UInt64?
    var pressure: Bool?
    var partial = false
    var end: WatchReport.End?
    var counters = [WatchProcess: [UInt64]]()

    static func sample(root: WatchProcess, known: Set<WatchProcess>) -> Self {
        guard let process = WatchProcess.read(root.pid) else { return Self(end: root.missingReason()) }
        guard process.key == root else { return Self(end: .replaced) }
        var snapshot = Self()
        var pending = [process]
        snapshot.members.insert(root)
        var pressure: Int32 = 0
        var size = MemoryLayout.size(ofValue: pressure)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0, pressure > 0 {
            snapshot.pressure = pressure >= 2
        }
        // Carry over any observed descendants since reparented to launchd.
        for key in known where key != root {
            if let current = WatchProcess.read(key.pid), current.key == key {
                snapshot.members.insert(key)
                pending.append(current)
            }
        }
        let maxProcesses = 128
        var children = [pid_t](repeating: 0, count: maxProcesses + 1)
        let capacity = Int32(children.count * MemoryLayout<pid_t>.stride)
        var total: UInt64 = 0, index = 0
        while index < pending.count && !Task.isCancelled {
            let item = pending[index]
            snapshot.counters[item.key] = item.counters
            index += 1
            if let bytes = item.memory, bytes <= UInt64.max - total { total += bytes }
            else { snapshot.partial = true }
            let count = Int(proc_listchildpids(item.key.pid, &children, capacity))
            if count < 0 || count > maxProcesses { snapshot.partial = true }
            guard count > 0, WatchProcess.read(item.key.pid)?.key == item.key else { continue }
            for child in children.prefix(count) {
                guard pending.count < maxProcesses else { snapshot.partial = true; break }
                guard let reading = WatchProcess.read(child), reading.parent == item.key.pid,
                      reading.key.started >= item.key.started, snapshot.members.insert(reading.key).inserted else { continue }
                pending.append(reading)
            }
        }
        if total > 0 { snapshot.memory = total }
        return snapshot
    }

    static func listeners(_ processes: Set<WatchProcess>, baseline: Bool = false) -> [pid_t: Set<Int>]? {
        var all = [pid_t: Set<Int>]()
        var socketBudget = 1024
        for process in processes {
            guard !Task.isCancelled else { return nil }
            if WatchProcess.read(process.pid)?.key != process {
                if baseline { return nil }
                continue
            }
            guard let ports = process.ports(socketBudget: &socketBudget) else { return nil }
            if !ports.isEmpty { all[process.pid] = ports }
        }
        return all
    }

    static func residual(_ live: [pid_t: Set<Int>]?, baseline: Set<Int>?) -> [pid_t: Set<Int>]? {
        guard let live, let baseline else { return nil }
        return live.mapValues { $0.subtracting(baseline) }.filter { !$0.value.isEmpty }
    }
}

struct WatchReport: Identifiable {
    enum End { case exited, replaced, unavailable, stopped }
    let id = UUID()
    let root: WatchProcess
    let name: String
    let began = Date()
    var elapsed = 0.0
    var peak: UInt64?
    var samples = 0
    var pressured = 0.0
    var pressureCoverage = 0.0
    var partial = false
    var lastPressure: Bool?
    var quietSeconds: Double = 0
    private(set) var previousCounters = [WatchProcess: [UInt64]]()
    var awakeUntil: Date?
    var end: End?
    var residual: [pid_t: Set<Int>]?

    mutating func discardCounters() { previousCounters.removeAll() }

    mutating func observe(_ reading: WatchSnapshot, at seconds: Double) {
        let delta = max(0, seconds - elapsed)
        elapsed = seconds
        if let end = reading.end {
            previousCounters.removeAll()
            self.end = end
            awakeUntil = nil
            return
        }
        if !reading.partial, !reading.counters.isEmpty, delta <= 4, previousCounters == reading.counters {
            quietSeconds += delta
        } else { quietSeconds = 0 }
        previousCounters = reading.partial ? [:] : reading.counters
        if delta <= 4, let lastPressure, reading.pressure != nil {
            pressureCoverage += delta
            if lastPressure { pressured += delta }
        }
        samples += 1
        partial = partial || reading.partial
        if let bytes = reading.memory { peak = max(peak ?? 0, bytes) }
        lastPressure = reading.pressure
    }
}

private final class WatchAssertion {
    let id: IOPMAssertionID
    let deadline: Date
    let limit: ContinuousClock.Instant

    init?() {
        let seconds = 7200.0
        let properties: [String: Any] = [
            kIOPMAssertionTypeKey: kIOPMAssertionTypeNoIdleSleep,
            kIOPMAssertionLevelKey: kIOPMAssertionLevelOn,
            kIOPMAssertionNameKey: "Tactora — Task Watch",
            kIOPMAssertionTimeoutKey: seconds,
            kIOPMAssertionTimeoutActionKey: kIOPMAssertionTimeoutActionRelease
        ]
        var id: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithProperties(properties as CFDictionary, &id) == kIOReturnSuccess else { return nil }
        self.id = id
        deadline = Date().addingTimeInterval(seconds)
        limit = .now.advanced(by: .seconds(seconds))
    }

    deinit { IOPMAssertionRelease(id) }
}

@MainActor
final class ActivityWatchStore: ObservableObject {
    @Published private(set) var active = [WatchReport]()
    @Published private(set) var reports = [WatchReport]()
    @Published private(set) var notice: String?
    private var workers = [UUID: Task<Void, Never>]()
    private var assertions = [UUID: WatchAssertion]()
    var onChange: (() -> Void)?
    var showPort: ((Int) -> Void)?
    var activeCount: Int { active.count }
    var statusText: String {
        guard let oldest = active.first else { return "" }
        let label = AppLanguage.english ? "Watching \(active.count)" : "跟踪 \(active.count) 项"
        return "\(label) · \(Int(oldest.elapsed) / 60):\(String(format: "%02d", Int(oldest.elapsed) % 60))"
    }

    deinit { for worker in workers.values { worker.cancel() } }

    func start(pid: Int32, name: String, expectedStart: UInt64? = nil) {
        let en = AppLanguage.english
        guard pid != getpid(), let key = WatchProcess.read(pid)?.key,
              expectedStart == nil || expectedStart == key.started else {
            notice = en ? "Process changed or unavailable. Refresh and retry." : "进程已变更或无法读取，请刷新后重试。"
            return
        }
        guard !active.contains(where: { $0.root == key }) else {
            notice = en ? "Already watching this process." : "已在跟踪此进程。"
            return
        }
        guard active.count < 4 else {
            notice = en ? "Watch up to four processes at a time." : "最多同时跟踪 4 个进程。"
            return
        }
        notice = nil
        let report = WatchReport(root: key, name: name)
        let id = report.id
        active.append(report)
        workers[id] = Task.detached(priority: .utility) { [weak self] in
            let clock = ContinuousClock()
            let began = clock.now
            var known = Set<WatchProcess>()
            var baseline: Set<Int>?
            while !Task.isCancelled {
                let reading = WatchSnapshot.sample(root: key, known: known)
                let duration = (clock.now - began).components
                let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                if reading.end != nil {
                    let live = WatchSnapshot.listeners(known.subtracting([key]))
                    let residual = WatchSnapshot.residual(live, baseline: baseline)
                    await self?.update(id, reading, seconds: seconds, residual: residual)
                    return
                }
                if known.isEmpty, !reading.partial {
                    baseline = WatchSnapshot.listeners(reading.members, baseline: true).map { Set($0.values.joined()) }
                }
                known = reading.members
                await self?.update(id, reading, seconds: seconds)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        onChange?()
    }

    private func update(_ id: UUID, _ reading: WatchSnapshot, seconds: Double, residual: [pid_t: Set<Int>]? = nil) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        var report = active[index]
        report.observe(reading, at: seconds)
        if reading.end != nil {
            report.residual = residual
            finish(report)
        } else {
            if let lease = assertions[id], lease.deadline <= Date() || lease.limit <= .now || !ToolFeature.awake.isEnabled() {
                assertions[id] = nil
                report.awakeUntil = nil
            }
            active[index] = report
            onChange?()
        }
    }

    func setAwake(_ id: UUID, enabled: Bool) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        notice = nil
        if enabled {
            let key = active[index].root
            guard ToolFeature.awake.isEnabled(), WatchProcess.read(key.pid)?.key == key,
                  let lease = WatchAssertion() else {
                notice = AppLanguage.english ? "Check the process and Keep Awake settings." : "无法防休眠，请检查进程和防休眠设置。"
                return
            }
            assertions[id] = lease
        } else {
            assertions[id] = nil
        }
        active[index].awakeUntil = assertions[id]?.deadline
        onChange?()
    }

    private func finish(_ report: WatchReport) {
        var report = report
        report.discardCounters()
        let id = report.id
        assertions[id] = nil
        workers.removeValue(forKey: id)?.cancel()
        active.removeAll { $0.id == id }
        reports.insert(report, at: 0)
        if reports.count > 12 { reports.removeLast() }
        notice = nil
        onChange?()
    }

    func stop(_ id: UUID) {
        guard var report = active.first(where: { $0.id == id }) else { return }
        report.end = .stopped
        report.awakeUntil = nil
        finish(report)
    }

    func stopAll() {
        for item in active { stop(item.id) }
    }

    func clear() {
        reports.removeAll()
        notice = nil
    }
}
