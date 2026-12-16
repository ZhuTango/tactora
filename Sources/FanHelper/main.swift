import AppKit
import OSLog
import ServiceManagement
import IOKit.pwr_mgt

final class FanService: NSObject, NSXPCListenerDelegate, FanHelperProtocol {
    private static let log = Logger(subsystem: "local.tango.macbglive", category: "FanService")
    let engine: FanEngine
    private let lease: FanLease
    private var connection: NSXPCConnection?
    private var owner: uid_t = 0
    private let queue = DispatchQueue(label: "local.tango.fan-control.hardware", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var powerPort: IONotificationPortRef?
    private var powerNotifier: io_object_t = 0
    private var powerConnection: io_connect_t = 0
    private static var consoleUser: uid_t? {
        var info = stat()
        guard stat("/dev/console", &info) == 0 else { return nil }
        return info.st_uid
    }
    private var lastUpdate: TimeInterval = 0
    // Only a cold launch needs time for launchd to deliver the first client.
    private let startedAt = FanService.now
    private var sessionEnded = false
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    // LaunchServices can block indefinitely in a launch daemon. Read the kernel
    // process names so this check never waits on a GUI session's XPC reply.
    static var competing: Bool { processIsRunning(named: "Macs Fan Control") }
    static func processIsRunning(named expectedName: String) -> Bool {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return true }
        let stride = MemoryLayout<kinfo_proc>.stride
        var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)
        size = entries.count * stride
        let status = entries.withUnsafeMutableBytes {
            sysctl(&mib, 4, $0.baseAddress, &size, nil, 0)
        }
        guard status == 0 else { return true }
        return entries.prefix(size / stride).contains { entry in
            var name = entry.kp_proc.p_comm
            return withUnsafeBytes(of: &name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == expectedName
            }
        }
    }
    private let configurationBlocker: () -> String?
    private let retire: () -> Void
    init(engine: FanEngine, retire: @escaping () -> Void = { exit(EXIT_SUCCESS) }, configurationBlocker: @escaping () -> String? = {
        if FanService.competing { return "检测到其他控速软件，已请求恢复系统自动控制。" }
        return nil
    }) {
        self.retire = retire
        self.configurationBlocker = configurationBlocker
        self.engine = engine
        self.lease = engine.lease
        super.init()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        self.timer = timer
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if Self.consoleUser != self.owner || Self.competing { self.engine.stop(reason: "会话变化或其他控速软件运行") }
            if Self.now - self.lastUpdate >= 2 {
                self.lastUpdate = Self.now
                self.engine.tick(now: Self.now, thermalState: ProcessInfo.processInfo.thermalState)
            }
            // Allow launchd delivery and signature validation to finish before retiring an idle helper.
            if self.sessionEnded || Self.now - self.startedAt >= FanEngine.helperIdleTimeout {
                self.retireIfSafe()
            }
        }
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1), leeway: .milliseconds(50))
        timer.resume()
        // The root daemon has no GUI workspace. Receive power events directly from IOKit.
        powerConnection = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &powerPort, {
            context, _, type, argument in
            guard let context else { return }
            let service = Unmanaged<FanService>.fromOpaque(context).takeUnretainedValue()
            // IOMessage.h implements these two constants as function-like C macros.
            let willSleep: UInt32 = 0xe0000280, canSleep: UInt32 = 0xe0000270
            if type == willSleep { service.engine.stop(reason: "系统即将睡眠") }
            if type == willSleep || type == canSleep {
                IOAllowPowerChange(service.powerConnection, Int(bitPattern: argument))
            }
        }, &powerNotifier)
        if let powerPort {
            IONotificationPortSetDispatchQueue(powerPort, queue)
        }
    }
    deinit {
        timer?.cancel()
        if powerNotifier != 0 { IODeregisterForSystemPower(&powerNotifier) }
        if powerConnection != 0 { IOServiceClose(powerConnection) }
        if let powerPort { IONotificationPortDestroy(powerPort) }
    }
    func configure(_ enabled: Bool, low: Double, high: Double, reply: @escaping (Bool, String) -> Void) {
        configure(enabled, fullSpeed: false, low: low, high: high, reply: reply)
    }
    func configureFullSpeed(low: Double, high: Double, reply: @escaping (Bool, String) -> Void) {
        configure(true, fullSpeed: true, low: low, high: high, reply: reply)
    }
    private func configure(_ enabled: Bool, fullSpeed: Bool, low: Double, high: Double, reply: @escaping (Bool, String) -> Void) {
        queue.async {
            if !enabled { self.engine.stop(reason: "温控已关闭"); reply(!self.engine.recoveryPending, self.engine.message); return }
            if let reason = self.configurationBlocker() {
                self.engine.stop(reason: reason)
                reply(false, self.engine.message)
                return
            }
            do { try self.engine.enable(curve: FanCurve(low: low, high: high), fullSpeed: fullSpeed, thermalState: ProcessInfo.processInfo.thermalState, now: Self.now); reply(true, self.engine.message) }
            catch { reply(false, error.localizedDescription + " · " + self.engine.message) }
        }
    }
    func heartbeat(reply: @escaping (Data?, String) -> Void) {
        // XPC delivery never waits for SMC reads, fan writes or the process scan.
        var (sample, status) = lease.ping(at: Self.now)
        if sample == nil { Self.log.notice("心跳未确认 \(status, privacy: .public)") }
        sample?.helperVersion = FanHelperIdentity.version
        reply(sample.flatMap { try? JSONEncoder().encode($0) }, status)
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection candidate: NSXPCConnection) -> Bool {
        queue.sync { accept(candidate) }
    }
    private func retireIfSafe() {
        guard connection == nil, !engine.active, !engine.recoveryPending else { return }
        retire()
    }
    private func accept(_ candidate: NSXPCConnection) -> Bool {
        guard let uid = Self.consoleUser, uid != 0, candidate.effectiveUserIdentifier == uid, connection == nil else { return false }
        owner = uid; connection = candidate; sessionEnded = false
        candidate.exportedInterface = NSXPCInterface(with: FanHelperProtocol.self)
        candidate.exportedObject = self
        candidate.invalidationHandler = { [weak self, weak candidate] in self?.queue.async { [weak self, weak candidate] in
            guard let self, let candidate, self.connection === candidate else { return }
            let pid = candidate.processIdentifier
            let exited = kill(pid, 0) != 0 && errno == ESRCH
            Self.log.notice("XPC disconnected pid=\(pid, privacy: .public) exited=\(exited, privacy: .public)")
            self.engine.stop(reason: exited ? "方寸主程序已退出" : "温控连接已断开")
            self.connection = nil; self.owner = 0; self.sessionEnded = true
            // Never carry a disconnected executable across a bundle replacement.
            // If restore failed, the timer keeps retrying it before retiring.
            self.retireIfSafe()
        } }
        candidate.interruptionHandler = candidate.invalidationHandler
        candidate.resume(); return true
    }
}
#if !FAN_SERVICE_TEST
@main struct FanHelperMain {
    static func main() throws {
        guard geteuid() == 0 else { throw FanControlError(message: "辅助程序必须通过系统服务启动。") }
        let directory = URL(fileURLWithPath: "/Library/Application Support/TactoraFanControl", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory, (attrs[.ownerAccountID] as? NSNumber)?.intValue == 0 else {
            throw FanControlError(message: "恢复记录目录权限不正确。")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let journal = directory.appendingPathComponent("owned.json")
        let owned: [Int]
        if FileManager.default.fileExists(atPath: journal.path) {
            owned = try JSONDecoder().decode([Int].self, from: Data(contentsOf: journal))
            guard owned.count <= 8, owned.allSatisfy({ (0...7).contains($0) }) else { throw FanControlError(message: "恢复记录无效。") }
        } else { owned = [] }
        let engine = FanEngine(hardware: try NativeFanHardware(), owned: owned) { ids in
            try JSONEncoder().encode(ids).write(to: journal, options: .atomic)
        }
        let delegate = FanService(engine: engine)
        let listener = NSXPCListener(machServiceName: FanHelperIdentity.label)
        listener.setConnectionCodeSigningRequirement(try FanHelperIdentity.requirement(identifier: "local.tango.macbglive"))
        listener.delegate = delegate; listener.resume()
        withExtendedLifetime((listener, delegate)) { dispatchMain() }
    }
}

#endif
