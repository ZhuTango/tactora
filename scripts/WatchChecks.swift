import SwiftUI
import Darwin
import IOKit.pwr_mgt

@main struct WatchChecks {
    static func launch(_ mode: String, _ path: String) throws -> Process {
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        worker.arguments = [mode, path]
        try worker.run()
        return worker
    }

    static func listener(_ path: String) throws {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        precondition(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout.size(ofValue: address))
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                precondition(bind(fd, $0, len) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &len) == 0)
            }
        }
        let port = UInt16(bigEndian: address.sin_port)
        let me = WatchProcess.read(getpid())!.key
        var budget = 0
        precondition(me.ports(socketBudget: &budget) == nil)
        budget = 1024
        precondition(me.ports(socketBudget: &budget) == [Int(port)])
        try "\(getpid()) \(port)".write(toFile: path, atomically: true, encoding: .utf8)
        for _ in 0..<120 {
            if !FileManager.default.fileExists(atPath: path) { break }
            usleep(100_000)
        }
    }

    static func assertionCount(_ name: String = "Tactora — Task Watch") -> Int {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
              let all = ref?.takeRetainedValue() as? [Int32: [[String: Any]]] else { return -1 }
        let names = (all[getpid()] ?? []).compactMap { $0[kIOPMAssertionNameKey] as? String }
        return names.filter { $0 == name }.count
    }

    @MainActor static func main() async throws {
        switch CommandLine.arguments.dropFirst().first {
        case "--listen":
            try listener(CommandLine.arguments[2])
            return
        case "--root":
            usleep(700_000)
            let child = try launch("--listen", CommandLine.arguments[2])
            usleep(2_400_000)
            withExtendedLifetime(child) {}
            return
        case "--sleep":
            sleep(2)
            return
        default: break
        }

        let key = WatchProcess(pid: getpid(), started: 10)
        precondition(WatchSnapshot.sample(root: key, known: []).end == .replaced)
        precondition(WatchSnapshot.listeners([key], baseline: true) == nil)
        precondition(WatchSnapshot.listeners([key]) == [:])
        precondition(WatchSnapshot.residual([4: [101, 102], 5: [103]], baseline: [101, 103]) == [4: [102]])
        precondition(WatchSnapshot.residual(nil, baseline: []) == nil)
        precondition(WatchSnapshot.residual([5: [42]], baseline: nil) == nil)
        var summary = WatchReport(root: key, name: "Example")
        summary.observe(.init(memory: 9000, pressure: true), at: 0)
        summary.observe(.init(memory: 4000, pressure: false), at: 2)
        summary.observe(.init(memory: nil, pressure: true), at: 22)
        summary.observe(.init(memory: 5000, pressure: nil), at: 24)
        precondition(summary.peak == 9000 && summary.pressured == 2 && summary.pressureCoverage == 2)
        precondition(summary.elapsed == 24 && summary.samples == 4)
        var still = WatchReport(root: key, name: "Quiet")
        for tick in 0...300 { still.observe(.init(counters: [key: [1,2,3,4]]), at: Double(2 * tick)) }
        precondition(still.quietSeconds == 600)
        still.observe(.init(counters: [key: [1,2,3,5]]), at: 602)
        precondition(still.quietSeconds == 0)
        still.observe(.init(counters: [key: [1,2,3,5]]), at: 700)
        precondition(still.quietSeconds == 0)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = ActivityWatchStore()
        defer { store.stopAll() }
        var manual: IOPMAssertionID = 0
        let properties: [String: Any] = [
            kIOPMAssertionTypeKey: kIOPMAssertionTypeNoIdleSleep,
            kIOPMAssertionLevelKey: kIOPMAssertionLevelOn,
            kIOPMAssertionNameKey: "Watch test separate session",
            kIOPMAssertionTimeoutKey: 20,
            kIOPMAssertionTimeoutActionKey: kIOPMAssertionTimeoutActionRelease
        ]
        precondition(IOPMAssertionCreateWithProperties(properties as CFDictionary, &manual) == kIOReturnSuccess)
        defer { IOPMAssertionRelease(manual) }
        let current = WatchProcess.read(getpid())!.key
        let elapsed = ContinuousClock().measure {
            for _ in 0..<200 {
                let sample = WatchSnapshot.sample(root: current, known: [])
                precondition(sample.end == nil && sample.memory != nil)
            }
        }
        print("200 single-process snapshots:", elapsed)
        store.start(pid: getpid(), name: "Tactora")
        precondition(store.activeCount == 0)
        _ = NSApplication.shared
        let parallel = try (0..<5).map { _ in try launch("--sleep", "") }
        for process in parallel { store.start(pid: process.processIdentifier, name: "Parallel") }
        precondition(store.activeCount == 4 && store.notice != nil)
        for item in store.active { store.setAwake(item.id, enabled: true) }
        precondition(assertionCount() == 4)
        store.stop(store.active[0].id)
        precondition(assertionCount() == 3 && store.activeCount == 3)
        store.stopAll()
        precondition(assertionCount() == 0 && store.reports.count == 4)
        store.clear()
        let worker = try launch("--root", tmp.path)
        let pid = worker.processIdentifier
        let start = WatchProcess.read(pid)!.key.started
        store.start(pid: pid, name: "Changed", expectedStart: start + 1)
        precondition(store.activeCount == 0)
        for _ in 0..<14 {
            store.start(pid: pid, name: "Cancelled", expectedStart: start)
            precondition(store.activeCount == 1)
            store.stopAll()
        }
        precondition(store.reports.count == 12 && store.reports.allSatisfy { $0.end == .stopped })
        store.clear()
        precondition(store.reports.isEmpty)
        store.start(pid: pid, name: "Current", expectedStart: start)
        store.start(pid: pid, name: "Duplicate")
        precondition(store.notice != nil && store.activeCount == 1 && !store.statusText.isEmpty)
        let id = store.active[0].id
        store.setAwake(id, enabled: true)
        precondition(store.active[0].awakeUntil != nil && assertionCount() == 1)
        store.setAwake(id, enabled: false)
        precondition(store.active[0].awakeUntil == nil && assertionCount() == 0)
        store.setAwake(id, enabled: true)
        precondition(assertionCount() == 1)
        for _ in 0..<65 {
            if store.activeCount == 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!worker.isRunning && store.activeCount == 0 && store.statusText.isEmpty)
        precondition(store.reports.count == 1 && assertionCount() == 0)
        let report = store.reports[0]
        let fields = try String(contentsOf: tmp, encoding: .utf8).split(separator: " ")
        let child = Int32(fields[0])!
        let port = Int(fields[1])!
        precondition(report.end == .exited && report.peak != nil && report.samples >= 2)
        precondition(report.residual == [child: [port]])
        precondition(report.awakeUntil == nil && report.elapsed >= 3)
        store.start(pid: child, name: "Running")
        precondition(store.activeCount == 1)
        store.setAwake(store.active[0].id, enabled: true)
        precondition(assertionCount() == 1)
        for en in [false, true] {
            let view = NSHostingView(rootView: ActivityWatchView(store: store, en: en).frame(width: 640))
            let size = view.fittingSize
            precondition(size.width <= 640 && size.height > 100)
        }
        store.stopAll()
        try await Task.sleep(for: .milliseconds(150))
        precondition(assertionCount() == 0 && store.activeCount == 0)
        precondition(assertionCount("Watch test separate session") == 1)
        precondition(store.reports.count == 2 && store.reports[0].end == .stopped)
        precondition(WatchProcess.read(child) != nil)
        print("Watch checks passed: PID reuse, pressure gaps, port reconciliation, 14 rapid restarts, bounded reports, UI, task-only IOPM assertions, manual stop and live child after root exit.")
    }
}
