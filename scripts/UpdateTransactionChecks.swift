import Foundation

@main
enum UpdateTransactionChecks {
    static func main() throws {
        if CommandLine.arguments.count == 3 {
            let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            guard let tx = UpdateTransaction.active(for: app) else { fatalError("missing updater") }
            precondition(tx.id.uuidString == CommandLine.arguments[2])
            let plan = try tx.plan()
            precondition(plan.version == "1.10.0" && plan.build == 201 && plan.lease == nil)
            precondition((try? tx.acquire()) == nil, "second upgrade must not replace the active upgrade")
            try tx.signal("accepted", String(getpid()))
            return
        }
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: temp) }
        let app = temp.appendingPathComponent("方寸.app", isDirectory: true)
        let tx = UpdateTransaction(installed: app, id: UUID())
        try files.createDirectory(at: tx.stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let plan = UpdatePlan(version: "1.10.0", build: 201, lease: nil, english: false)
        try JSONEncoder().encode(plan).write(to: tx.planFile, options: .atomic)
        precondition(UpdateTransaction.active(for: app) == nil)
        let lock = try tx.acquire()
        let other = Process()
        other.executableURL = Bundle.main.executableURL!
        other.arguments = [app.path, tx.id.uuidString]
        try other.run()
        other.waitUntilExit()
        precondition(other.terminationStatus == 0)
        precondition(tx.read("accepted") == String(other.processIdentifier))
        try lock.close()
        precondition(UpdateTransaction.active(for: app) == nil, "a stale marker must not block launch")
        print("PASS: cross-process upgrade lock, plan, PID acknowledgement and stale lock recovery")
    }
}
