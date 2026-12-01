import AppKit

final class IdleFanHardware: FanHardware {
    func sample(requiredKeys: [String]?) throws -> FanSnapshot { fatalError("Idle helper must not sample hardware") }
    func set(_ fan: FanReading, rpm: Double) throws { fatalError("Idle helper must not control hardware") }
    func restore(_ ids: [Int]) throws { fatalError("No owned fans") }
}

final class ThermalTestHardware: FanHardware {
    var mode = 0
    var writes = 0
    func sample(requiredKeys: [String]?) throws -> FanSnapshot {
        let fan = FanReading(id: 0, minimum: 1500, maximum: 5500, actual: 3000, target: 3000, mode: mode, modeKey: "F0Md")
        return FanSnapshot(chip: "fixture", temperatures: ["cpu": 60], fans: [fan])
    }
    func set(_ fan: FanReading, rpm: Double) throws { writes += 1; mode = 1 }
    func restore(_ ids: [Int]) throws { mode = 0 }
}

@main struct FanServiceChecks {
    @MainActor static func main() async throws {
        // Use an inert process with a fixture-only name, invisible to installed fan controllers.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = dir.appendingPathComponent("TactoraTestFan")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: fixture)
        let process = Process()
        process.executableURL = fixture; process.arguments = ["10"]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        precondition(FanService.processIsRunning(named: fixture.lastPathComponent), "Detect the competing controller without LaunchServices")
        process.terminate(); process.waitUntilExit()

        let service = FanService(engine: FanEngine(hardware: IdleFanHardware(), saveOwned: { _ in }))
        let hardware = ThermalTestHardware()
        let engine = FanEngine(hardware: hardware, saveOwned: { _ in })
        try engine.enable(curve: FanCurve(), now: FanService.now)
        let before = hardware.writes
        let underPressure = FanService(engine: engine, configurationBlocker: { "系统热压力升高" })
        let (ok, status): (Bool, String) = await withCheckedContinuation { continuation in
            underPressure.configureFullSpeed(low: 50, high: 80) { continuation.resume(returning: ($0, $1)) }
        }
        precondition(!ok && status.contains("已恢复系统自动控制"))
        precondition(!engine.active && hardware.mode == 0 && hardware.writes == before)
        // Signature validation and launchd delivery can outlive the first timer tick.
        withExtendedLifetime(service) {
            RunLoop.main.run(until: Date().addingTimeInterval(2.2))
            print("Delayed first connection survives helper startup")
        }
    }
}
