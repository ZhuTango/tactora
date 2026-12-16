import Foundation
import OSLog

struct FanControlError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
struct FanCurve: Codable, Equatable {
    var low: Double = 50
    var high: Double = 80
    var valid: Bool { low.isFinite && high.isFinite && low >= 40 && high <= 95 && high - low >= 10 }
    func rpm(temperature: Double, minimum: Double, maximum: Double) -> Double {
        minimum + (maximum - minimum) * min(1, max(0, (temperature - low) / (high - low)))
    }
}
struct FanTemperatureFilter {
    private var held: Double?
    private var coolingSince: TimeInterval?
    mutating func update(_ temperature: Double, now: TimeInterval) -> Double {
        guard let current = held else { held = temperature; return temperature }
        if temperature >= current { held = temperature; coolingSince = nil }
        else if current - temperature >= 3 {
            if coolingSince == nil { coolingSince = now }
            if now - coolingSince! >= 10 { held = temperature; coolingSince = nil }
        } else { coolingSince = nil }
        return held!
    }
}
struct FanReading: Codable {
    var id: Int
    var minimum: Double
    var maximum: Double
    var actual: Double
    var target: Double
    var mode: Int
    var modeKey: String
}
struct FanSnapshot: Codable {
    var chip: String
    var temperatures: [String: Double]
    var fans: [FanReading]
    var helperVersion: String?
    var active: Bool = false
    var message: String = "系统自动控制"
    var maximumTemperature: Double? { temperatures.values.max() }
}

// CPU sensor identities cross-checked against Stats' public sensor catalog.
// Only known CPU keys are used; unknown chips never inherit a prior generation's map.
enum FanSensorMap {
    static func keys(chip: String) -> [String] {
        let generation = chip.split(separator: " ").first { $0.first == "M" }.map(String.init)
        switch generation {
        case "M1": return ["Tp09","Tp0T","Tp01","Tp05","Tp0D","Tp0H","Tp0L","Tp0P","Tp0X","Tp0b"]
        case "M2": return ["Tp1h","Tp1t","Tp1p","Tp1l","Tp01","Tp05","Tp09","Tp0D","Tp0X","Tp0b","Tp0f","Tp0j"]
        case "M3": return ["Te05","Te0L","Te0P","Te0S","Tf04","Tf09","Tf0A","Tf0B","Tf0D","Tf0E","Tf44","Tf49","Tf4A","Tf4B","Tf4D","Tf4E"]
        case "M4": return ["Te05","Te0S","Te09","Te0H","Tp01","Tp05","Tp09","Tp0D","Tp0V","Tp0Y","Tp0b","Tp0e"]
        case "M5": return ["Tp00","Tp04","Tp08","Tp0C","Tp0G","Tp0K","Tp0O","Tp0R","Tp0U","Tp0X","Tp0a","Tp0d","Tp0g","Tp0j","Tp0m","Tp0p","Tp0u","Tp0y"]
        default: return []
        }
    }
}

protocol FanHardware: AnyObject {
    func sample(requiredKeys: [String]?) throws -> FanSnapshot
    func set(_ fan: FanReading, rpm: Double) throws
    func restore(_ ids: [Int]) throws
}
/// Only the authenticated client may renew. No hardware operations, IPC or
/// encoding happen under this lock. An expired session cannot be revived.
final class FanLease: @unchecked Sendable {
    private let lock = NSLock()
    private var received: TimeInterval?
    private var cached: FanSnapshot?
    private var sampledAt: TimeInterval = 0
    private var status = "系统自动控制"

    func start(at time: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        received = time
        cached = nil; status = "正在确认温控状态"
    }
    func close(_ reason: String) {
        lock.lock(); defer { lock.unlock() }
        received = nil; cached = nil; status = reason
    }
    var failureReason: String {
        lock.lock(); defer { lock.unlock() }
        return status
    }
    func valid(at time: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let received else { return false }
        // A concurrent ping can be newer than the tick that took this timestamp.
        if time - received >= FanEngine.leaseDuration {
            self.received = nil
            status = "温控连接超时，等待恢复系统控制"
            return false
        }
        return true
    }
    func publish(_ value: FanSnapshot, at time: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let received, time - received < FanEngine.leaseDuration else { return false }
        cached = value; sampledAt = time; status = value.message
        return true
    }
    func ping(at time: TimeInterval) -> (FanSnapshot?, String) {
        lock.lock(); defer { lock.unlock() }
        guard let last = received else { return (nil, status) }
        if time - last >= FanEngine.leaseDuration {
            received = nil; status = "温控连接超时，等待恢复系统控制"
        } else if cached != nil && time - sampledAt >= FanEngine.hardwareTimeout {
            received = nil; status = "硬件读写超时，等待恢复系统控制"
        } else {
            received = max(last, time)
            return (cached, status)
        }
        return (nil, status)
    }
}

/// All mutable engine state stays on the hardware queue except the locked lease.
final class FanEngine {
    static let leaseDuration: TimeInterval = 12
    static let hardwareTimeout: TimeInterval = 6
    static let helperIdleTimeout: TimeInterval = 60
    private let hardware: FanHardware
    private let saveOwned: ([Int]) throws -> Void
    private var owned: [Int]
    private var keys: [String] = []
    private var curve = FanCurve()
    private var fullSpeed = false
    private var filter = FanTemperatureFilter()
    let lease = FanLease()
    private static let log = Logger(subsystem: "local.tango.macbglive", category: "FanHardware")
    private let clock: () -> TimeInterval
    private func measured<T>(_ operation: String, _ action: () throws -> T) rethrows -> T {
        let start = clock()
        defer {
            let elapsed = clock() - start
            if elapsed >= 0.5 {
                Self.log.notice("慢操作 \(operation, privacy: .public) \(elapsed, privacy: .public)s")
            }
        }
        return try action()
    }
    private var commandedRPM: [Int: Double] = [:]
    private var responseSince: [Int: TimeInterval] = [:]
    private(set) var active = false
    private(set) var message = "系统自动控制"
    private(set) var snapshot: FanSnapshot?
    var recoveryPending: Bool { !active && !owned.isEmpty }
    init(hardware: FanHardware, owned: [Int] = [], clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, saveOwned: @escaping ([Int]) throws -> Void) {
        self.clock = clock; self.hardware = hardware; self.owned = owned; self.saveOwned = saveOwned
        if !owned.isEmpty { stop(reason: "恢复上次中断的温控会话") }
    }
    func enable(curve: FanCurve, fullSpeed: Bool = false, thermalState: ProcessInfo.ThermalState = .nominal, now: TimeInterval) throws {
        guard thermalState == .nominal || thermalState == .fair else {
            stop(reason: "系统热压力严重，已请求恢复系统自动控制。")
            throw FanControlError(message: message)
        }
        guard curve.valid else { throw FanControlError(message: "温度需在 40–95°C 之间，且至少相差 10°C。") }
        guard !recoveryPending else { throw FanControlError(message: "仍在恢复系统控制，请稍后再试。") }
        self.fullSpeed = fullSpeed
        if active {
            guard checkLease(at: now) else { throw FanControlError(message: message) }
            self.curve = curve; lease.start(at: now)
            do { try apply(now: now, thermalState: thermalState) } catch { stop(reason: error.localizedDescription); throw error }
            return
        }
        let started = clock()
        let initial = try measured("initial") { try hardware.sample(requiredKeys: nil) }
        guard clock() - started < Self.hardwareTimeout else { throw FanControlError(message: "首次读取硬件超时") }
        guard initial.fans.allSatisfy({ $0.mode == 0 || $0.mode == 3 }) else {
            throw FanControlError(message: "风扇已处于手动模式，请先在其他控速软件中恢复自动模式并退出。")
        }
        let ids = initial.fans.map(\.id)
        try saveOwned(ids) // Journal before the first hardware mutation.
        owned = ids; keys = initial.temperatures.keys.sorted(); self.curve = curve
        filter = FanTemperatureFilter(); commandedRPM = [:]; responseSince = [:]; lease.start(at: now); active = true
        let elapsed = clock() - started
        do {
            guard elapsed < Self.hardwareTimeout else { throw FanControlError(message: "温控初始化超时") }
            try apply(now: now + elapsed, thermalState: thermalState)
        }
        catch { stop(reason: error.localizedDescription); throw error }
    }
    private func checkLease(at now: TimeInterval) -> Bool {
        guard lease.valid(at: now) else {
            stop(reason: lease.failureReason)
            return false
        }
        return true
    }
    func tick(now: TimeInterval, thermalState: ProcessInfo.ThermalState) {
        if recoveryPending { stop(reason: message); return }
        guard active else { return }
        guard checkLease(at: now) else { return }
        guard thermalState == .nominal || thermalState == .fair else { stop(reason: "系统热压力严重，已请求恢复系统自动控制。"); return }
        do { try apply(now: now, thermalState: thermalState) } catch { stop(reason: error.localizedDescription) }
    }
    private func apply(now: TimeInterval, thermalState: ProcessInfo.ThermalState) throws {
        let started = clock()
        func checkDeadline() throws {
            let elapsed = clock() - started
            guard elapsed < Self.hardwareTimeout else { throw FanControlError(message: "硬件读写超时") }
            guard lease.valid(at: now + elapsed) else { throw FanControlError(message: "温控连接已失效") }
        }
        let value = try measured("read") { try hardware.sample(requiredKeys: keys) }
        try checkDeadline()
        guard Set(value.temperatures.keys) == Set(keys), !keys.isEmpty,
              value.temperatures.values.allSatisfy({ $0.isFinite && (1...125).contains($0) }),
              value.fans.map(\.id) == owned,
              let maximum = value.maximumTemperature else { throw FanControlError(message: "传感器覆盖或风扇状态发生变化。") }
        let temperature = filter.update(maximum, now: now)
        for fan in value.fans {
            guard fan.minimum > 0, fan.maximum > fan.minimum, fan.maximum <= 20000 else { throw FanControlError(message: "无效风扇转速范围。") }
            let target = (fullSpeed || thermalState == .fair) ? fan.maximum : curve.rpm(temperature: temperature, minimum: fan.minimum, maximum: fan.maximum).rounded()
            // This sample can only describe the response to a previously accepted command.
            if let previous = commandedRPM[fan.id],
               abs(fan.actual - previous) <= max(300, previous * 0.2) {
                responseSince[fan.id] = nil
            }
            if abs(fan.actual - target) <= max(300, target * 0.2) {
                responseSince[fan.id] = nil
            } else if let since = responseSince[fan.id], now - since >= 20 {
                throw FanControlError(message: "风扇 \(fan.id + 1) 未在 20 秒内响应，实际 \(Int(fan.actual)) RPM，上次目标 \(Int(commandedRPM[fan.id] ?? target)) RPM。")
            } else if responseSince[fan.id] == nil {
                responseSince[fan.id] = now
            }
            try checkDeadline()
            try measured("write") { try hardware.set(fan, rpm: target) }
            commandedRPM[fan.id] = target
        }
        try checkDeadline()
        snapshot = try measured("readback") { try hardware.sample(requiredKeys: keys) }
        try checkDeadline()
        snapshot?.active = true
        if thermalState == .fair {
            message = "系统轻度热压力，已下发各风扇最高转速"
        } else {
            message = fullSpeed ? "已下发各风扇最高转速" : "正在按 CPU 核心最高温度调速"
        }
        snapshot?.message = message
        guard let snapshot, lease.publish(snapshot, at: now) else { throw FanControlError(message: "温控连接已失效") }
    }
    func stop(reason: String) {
        if active { Logger(subsystem: "local.tango.macbglive", category: "FanControl").notice("控速回退：\(reason, privacy: .public)") }
        lease.close(reason)
        active = false; snapshot?.active = false
        guard !owned.isEmpty else { message = reason; return }
        do {
            try measured("restore") { try hardware.restore(owned) }
            try saveOwned([])
            owned = []; message = reason + " · 已恢复系统自动控制"
        } catch { message = "恢复系统控制失败，正在重试：" + error.localizedDescription }
        snapshot?.message = message
        lease.close(message)
    }
}

struct FanHistorySample {
    let time: Date
    let temperature: Double
    let speeds: [Int: Double]
    init?(time: Date, snapshot: FanSnapshot) {
        guard let temperature = snapshot.maximumTemperature, temperature.isFinite, (1...125).contains(temperature) else { return nil }
        self.time = time
        self.temperature = temperature
        speeds = snapshot.fans.reduce(into: [:]) { speeds, fan in
            if fan.actual.isFinite && (0...20000).contains(fan.actual) { speeds[fan.id] = fan.actual }
        }
    }
}

struct FanWarningState {
    private var since: Date?
    private var reason: String?
    private var lastTick: Date?
    private var sent = false
    mutating func evaluate(_ issue: String?, at time: Date) -> String? {
        if let lastTick, !(0...8).contains(time.timeIntervalSince(lastTick)) { self = FanWarningState() }
        lastTick = time
        if issue != reason {
            since = time
            reason = issue
            sent = false
        }
        guard let issue, let since, !sent, time.timeIntervalSince(since) >= 30 else { return nil }
        sent = true
        return issue
    }
}
