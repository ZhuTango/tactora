import AppKit

final class IdleFanHardware: FanHardware {
    func sample(requiredKeys: [String]?) throws -> FanSnapshot { fatalError("Idle helper must not sample hardware") }
    func set(_ fan: FanReading, rpm: Double) throws { fatalError("Idle helper must not control hardware") }
    func restore(_ ids: [Int]) throws { fatalError("No owned fans") }
}

@main struct FanServiceChecks {
    @MainActor static func main() throws {
        // Use an inert executable with the competitor's real process name.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = dir.appendingPathComponent("Macs Fan Control")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: fixture)
        let process = Process()
        process.executableURL = fixture; process.arguments = ["10"]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        precondition(FanService.competing, "Detect the competing controller without LaunchServices")
        process.terminate(); process.waitUntilExit()

        let service = FanService(engine: FanEngine(hardware: IdleFanHardware(), saveOwned: { _ in }))
        // Signature validation and launchd delivery can outlive the first timer tick.
        withExtendedLifetime(service) {
            RunLoop.main.run(until: Date().addingTimeInterval(2.2))
            print("Delayed first connection survives helper startup")
        }
    }
}
