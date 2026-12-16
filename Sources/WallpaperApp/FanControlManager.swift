import AppKit
import ServiceManagement
import OSLog

@MainActor
func registerFanHelperIfNeeded(status: SMAppService.Status, register: () throws -> Void) throws {
    if status != .enabled && status != .requiresApproval { try register() }
}

/// SMAppService can report enabled while launchd cannot resolve the installed BundleProgram.
enum FanLaunchDiagnostic {
    static func needsRegistrationRepair(_ report: String) -> Bool {
        // launchd reports the parent app build, not the signed helper version.
        let lines = report.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.contains("spawn type = background (5)") ||
            (lines.contains("job state = spawn failed") && lines.contains("last exit code = 78: EX_CONFIG"))
    }

    static func registrationIsBroken(label: String = FanHelperIdentity.label) -> Bool {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "system/" + label]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && needsRegistrationRepair(String(decoding: data, as: UTF8.self))
    }
}

/// Bounded retry frequency, without a terminal retry count. No hardware writes here.
struct FanConnectionRecovery {
    static let configurationTimeout: TimeInterval = 30
    private var failedHandshakes = 0
    private var delay: TimeInterval = 0
    private var nextAttempt = Date.distantPast
    func canAttempt(at now: Date) -> Bool { now >= nextAttempt }
    mutating func reset() { failedHandshakes = 0; delay = 0; nextAttempt = .distantPast }
    mutating func scheduleRetry(after now: Date) {
        delay = delay == 0 ? 2 : min(10, delay * 2)
        deferRetry(after: now)
    }
    // An invalidated connection resets the daemon's idle clock. Repeatedly
    // contacting an old signed process can otherwise keep it alive forever.
    @discardableResult
    mutating func failedHandshake(at now: Date) -> Bool {
        failedHandshakes += 1
        guard failedHandshakes >= 3 else { deferRetry(after: now); return false }
        failedHandshakes = 0
        nextAttempt = now.addingTimeInterval(FanEngine.helperIdleTimeout + 5)
        return true
    }
    mutating func deferRetry(after now: Date) {
        nextAttempt = now.addingTimeInterval(max(2, delay))
    }
}

/// A blocked UI must not starve the hardware lease. Only one heartbeat may be outstanding.
final class FanHeartbeat {
    private let queue = DispatchQueue(label: "local.tango.fan-heartbeat", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    // Only the heartbeat queue reads or writes the outstanding request timestamp.
    private var pendingSince: DispatchTime?

    init(send: @escaping (@escaping () -> Void) -> Void, timedOut: @escaping () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = DispatchTime.now()
            if let pendingSince = self.pendingSince {
                if now >= pendingSince + (FanEngine.leaseDuration - 2) {
                    self.timer.cancel()
                    timedOut()
                }
                return
            }
            self.pendingSince = now
            send { [weak self] in
                self?.queue.async { [weak self] in
                    guard self?.pendingSince == now else { return }
                    self?.pendingSince = nil
                }
            }
        }
        timer.schedule(deadline: .now(), repeating: .seconds(2))
        timer.resume()
    }
    deinit { timer.cancel() }
}

@MainActor final class FanControlManager {
    private static let log = Logger(subsystem: "local.tango.macbglive", category: "FanConnection")
    private var attemptedRegistrationRepair = false
    private var registrationUpdating = false
    private var configuring = false
    private var recovery = FanConnectionRecovery()
    private var configureTimeout: Task<Void, Never>?
    private var sleeping = false
    private let defaults: UserDefaults
    private let competing: () -> Bool
    private let serviceEnabled: () -> Bool
    private let now: () -> Date
    // App Nap can coalesce a background menu app's timers past the hardware lease.
    // Keep only the control session responsive and continue to allow idle system sleep.
    private var controlActivity: NSObjectProtocol?
    private func beginControlActivity() {
        if controlActivity == nil {
            controlActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                    reason: "Maintain the fan-control safety lease")
        }
    }
    private func endControlActivity() {
        if let controlActivity { ProcessInfo.processInfo.endActivity(controlActivity) }
        controlActivity = nil
    }
    private var connection: NSXPCConnection?
    private var timer: Timer?
    private var heartbeat: FanHeartbeat?
    private var reportedConnection: Int?
    private var wantsFullSpeed = false
    var fullSpeed: Bool { active && wantsFullSpeed }
    var speedActionTitle: String {
        if fullSpeed { return AppLanguage.english ? "Resume fan curve" : "恢复温度曲线" }
        if wantsFullSpeed { return AppLanguage.english ? "Cancel full-speed request" : "取消全速请求" }
        return AppLanguage.english ? "Full speed" : "风扇全速"
    }
    func toggleFullSpeed() {
        if !wantsFullSpeed && competing() {
            message = "Macs Fan Control 正在运行，请先恢复自动模式并退出它。"; changed(); return
        }
        wantsFullSpeed.toggle()
        confirmedAt = nil
        setEnabled(true)
    }
    private var generation = 0
    private var observers: [NSObjectProtocol] = []
    private var requested = false
    private var preserveControlStatus = false
    private let readSnapshot: () throws -> FanSnapshot
    private let readQueue = DispatchQueue(label: "local.tango.fan-read", qos: .utility)
    private(set) var history: [FanHistorySample] = []
    private var warning = FanWarningState()
    private var warningPanel: NSPanel?
    var warningsEnabled: Bool { defaults.object(forKey: "fans.warnPersistent") as? Bool ?? enabled }
    func setWarnings(_ value: Bool) {
        defaults.set(value, forKey: "fans.warnPersistent")
        warning = FanWarningState()
        if !value { warningPanel?.orderOut(nil) }
        changed()
    }
    private func checkWarning(at time: Date) {
        guard warningsEnabled, !sleeping else { warning = FanWarningState(); return }
        let issue: String?
        let fresh = history.last.flatMap { (0...8).contains(time.timeIntervalSince($0.time)) ? $0 : nil }
        if let fresh, fresh.temperature >= 90 {
            issue = AppLanguage.english ? "CPU core temperature at or above 90°C" : "CPU 核心温度持续达到或超过 90°C"
        } else if enabled && fresh?.speeds.isEmpty != false {
            issue = AppLanguage.english ? "Temperature or fan readings unavailable" : "持续无法读取核心温度或风扇转速"
        } else { issue = nil }
        if issue == nil { warningPanel?.orderOut(nil) }
        guard let reason = warning.evaluate(issue, at: time) else { return }
        let panel = warningPanel ?? NSPanel(contentRect: NSRect(x: 0, y: 0, width: 350, height: 56), styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = AppLanguage.english ? "Tactora · Fan warning" : "方寸 · 温控异常提醒"
        panel.isReleasedWhenClosed = false; panel.isFloatingPanel = true; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let label = NSTextField(wrappingLabelWithString: reason + (AppLanguage.english ? " (30 seconds)" : "（30 秒）"))
        label.frame = NSRect(x: 14, y: 8, width: 322, height: 38)
        panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
        panel.contentView?.addSubview(label)
        if let frame = NSScreen.main?.visibleFrame { panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - panel.frame.width - 16, y: frame.maxY - 12)) }
        warningPanel = panel; panel.orderFrontRegardless()
    }
    private var reading = false
    private(set) var snapshot: FanSnapshot?
    private(set) var message = "系统自动控制"
    private var confirmedAt: TimeInterval?
    var active: Bool {
        guard let confirmedAt else { return false }
        return ProcessInfo.processInfo.systemUptime - confirmedAt < FanEngine.leaseDuration
    }
    var onChange: (() -> Void)?
    var onTelemetryChange: (() -> Void)?
    var onDisplayChange: (() -> Void)?
    var showInMenu: Bool { defaults.object(forKey: "fans.showInMenu") as? Bool ?? true }
    var showInMenuBar: Bool { defaults.bool(forKey: "fans.showInMenuBar") }
    func setDisplay(menu: Bool, menuBar: Bool) {
        defaults.set(menu, forKey: "fans.showInMenu")
        defaults.set(menuBar, forKey: "fans.showInMenuBar")
        onDisplayChange?(); changed(); poll()
    }
    var menuVisible = false
    var menuTitle: String {
        guard let snapshot, let temperature = snapshot.maximumTemperature else {
            return AppLanguage.english ? "CPU —°C · Fans — RPM" : "CPU —°C · 风扇 — RPM"
        }
        let speeds = snapshot.fans.sorted { $0.id < $1.id }.map { String(Int($0.actual.rounded())) }.joined(separator: " / ")
        return (enabled && !active ? (AppLanguage.english ? "Paused · " : "温控暂停 · ") : "") + String(format: "CPU %.1f°C · ", temperature) + (AppLanguage.english ? "Fans " : "风扇 ") + speeds + " RPM"
    }
    var statusBarTitle: String {
        guard let snapshot, let temperature = snapshot.maximumTemperature,
              let fan = snapshot.fans.min(by: { $0.id < $1.id }) else { return "—° —" }
        return "\(Int(temperature.rounded()))° \(Int(fan.actual.rounded()))"
    }
    var statusBarDetails: String {
        menuTitle + "\n" + message + "\n" + (AppLanguage.english
            ? "Menu bar shows Fan 1 · Click for settings"
            : "菜单栏显示风扇 1 转速 · 点击打开设置")
    }
    var shouldMonitor: (() -> Bool)?
    var enabled: Bool { ToolFeature.fans.isEnabled(in: defaults) }
    var curve: FanCurve {
        let low = defaults.object(forKey: "fans.low") as? Double ?? 50
        let high = defaults.object(forKey: "fans.high") as? Double ?? FanCurve().high
        let value = FanCurve(low: low, high: high)
        return value.valid ? value : FanCurve()
    }
    static var service: SMAppService { .daemon(plistName: FanHelperIdentity.plist) }
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init, competing: @escaping () -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.crystalidea.macsfancontrol").isEmpty
    }, readSnapshot: @escaping () throws -> FanSnapshot = { try FanSMC().snapshot() }, serviceEnabled: @escaping () -> Bool = {
        SMAppService.daemon(plistName: FanHelperIdentity.plist).status == .enabled
    }) { self.readSnapshot = readSnapshot; self.defaults = defaults; self.now = now; self.competing = competing; self.serviceEnabled = serviceEnabled }
    func start() {
        guard timer == nil else { return }
        timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated {
            self?.prepareForSleep()
        } })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated {
            self?.sleeping = false; self?.recovery.reset()
            if self?.enabled == true { self?.connectAndConfigure() }
        } })
        if enabled {
            setEnabled(true)
            Task { @MainActor [weak self] in
                let needsRepair = await Task.detached(priority: .utility) {
                    FanLaunchDiagnostic.registrationIsBroken()
                }.value
                guard let self, needsRepair, self.enabled, !self.sleeping, !self.competing(),
                      self.serviceEnabled(), !self.attemptedRegistrationRepair else { return }
                self.authorize(repairBrokenRegistration: true)
            }
        }
    }
    private func prepareForSleep() {
        guard !sleeping else { return }
        sleeping = true
        endControlActivity()
        warning = FanWarningState()
        guard enabled, connection != nil else { disconnect(); return }
        // Stop hardware control but keep the authenticated connection warm through dark wakes.
        // The helper also independently releases ownership on sleep and lease expiry.
        generation += 1
        configureTimeout?.cancel(); configureTimeout = nil
        configuring = false; heartbeat = nil; confirmedAt = nil
        let token = generation
        proxy()?.configure(false, low: curve.low, high: curve.high) { [weak self] ok, _ in
            Task { @MainActor in
                guard let self, token == self.generation, !ok else { return }
                self.disconnect()
            }
        }
        changed()
    }
    func setEnabled(_ value: Bool) {
        generation += 1; configuring = false; heartbeat = nil
        recovery.reset()
        confirmedAt = nil
        if !value { endControlActivity(); wantsFullSpeed = false; warning = FanWarningState(); warningPanel?.orderOut(nil) }
        requested = value
        preserveControlStatus = true
        ToolFeature.fans.setEnabled(value, in: defaults)
        if value { connectAndConfigure() }
        else {
            generation += 1; heartbeat = nil
            guard let proxy = proxy() else { confirmedAt = nil; message = "已关闭；辅助服务失联时会在 \(Int(FanEngine.leaseDuration)) 秒租约超时后尝试恢复系统控制。"; changed(); return }
            let token = generation
            proxy.configure(false, low: curve.low, high: curve.high) { [weak self] ok, status in Task { @MainActor in
                guard let self, token == self.generation else { return }
                self.confirmedAt = nil; self.message = status; self.changed()
                if ok { self.disconnect(); self.preserveControlStatus = false }
            } }
        }
        changed()
    }
    func saveCurve(_ value: FanCurve) -> Bool {
        guard value.valid else { message = "温度需在 40–95°C 之间，且至少相差 10°C。"; changed(); return false }
        defaults.set(value.low, forKey: "fans.low"); defaults.set(value.high, forKey: "fans.high")
        if enabled || requested { connectAndConfigure() }
        changed(); return true
    }
    func authorize(repairBrokenRegistration: Bool = false) {
        guard !registrationUpdating else { return }
        preserveControlStatus = true
        registrationUpdating = true
        let resume = enabled || requested
        disconnect(); requested = resume
        message = "正在更新风扇辅助服务…"; changed()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let service = Self.service
                if repairBrokenRegistration && service.status == .enabled {
                    try await service.unregister()
                    // Registration removal may take a moment to propagate through smd.
                    for attempt in 0..<3 {
                        do { try service.register(); break }
                        catch {
                            let nsError = error as NSError
                            guard attempt < 2, nsError.domain == "SMAppServiceErrorDomain", nsError.code == 1 else { throw error }
                            try await Task.sleep(nanoseconds: 500_000_000)
                        }
                    }
                } else {
                    try registerFanHelperIfNeeded(status: service.status) { try service.register() }
                }
                self.registrationUpdating = false
                self.message = service.status == .requiresApproval ? "请在系统设置 → 通用 → 登录项中允许方寸风扇辅助服务。" : "辅助服务已注册。"
                if self.requested { self.connectAndConfigure() }
            } catch {
                self.registrationUpdating = false
                self.message = "辅助服务更新失败：" + error.localizedDescription
            }
            self.changed()
        }
    }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
    private func connectAndConfigure() {
        guard requested || enabled else { return }
        guard !registrationUpdating, !configuring, !sleeping else { return }
        recovery.scheduleRetry(after: now())
        guard !competing() else {
            if connection != nil { disconnect() }
            message = "Macs Fan Control 正在运行，请先恢复自动模式并退出它。"; changed(); return
        }
        guard serviceEnabled() else {
            if connection != nil { disconnect() }
            message = Self.service.status == .requiresApproval ? "等待系统批准风扇辅助服务。" : "请先点击“授权辅助服务”，再开启温控。"
            changed(); return
        }
        beginControlActivity()
        do {
            if connection == nil {
                let candidate = NSXPCConnection(machServiceName: FanHelperIdentity.label, options: .privileged)
                candidate.remoteObjectInterface = NSXPCInterface(with: FanHelperProtocol.self)
                candidate.setCodeSigningRequirement(try FanHelperIdentity.requirement(identifier: FanHelperIdentity.label))
                candidate.invalidationHandler = { [weak self, weak candidate] in Task { @MainActor in
                    guard let self, let candidate, self.connection === candidate else { return }
                    self.connectionFailed("辅助服务连接中断，正在等待自动恢复。")
                } }
                candidate.interruptionHandler = candidate.invalidationHandler
                connection = candidate; candidate.resume()
            }
            configureTimeout?.cancel()
            generation += 1; heartbeat = nil
            configuring = true; confirmedAt = nil
            message = "正在连接风扇辅助服务…"; changed()
            let token = generation
            configureTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(FanConnectionRecovery.configurationTimeout * 1_000_000_000)) }
                catch { return }
                guard let self, token == self.generation, self.configuring else { return }
                Self.log.notice("配置请求超时，重新建立温控连接")
                let broken = await Task.detached(priority: .utility) {
                    FanLaunchDiagnostic.registrationIsBroken()
                }.value
                guard token == self.generation, self.configuring else { return }
                if broken && !self.attemptedRegistrationRepair {
                    self.attemptedRegistrationRepair = true
                    Self.log.notice("launchd 无法启动已登记的风扇服务，重新登记当前安装包")
                    self.authorize(repairBrokenRegistration: true)
                    return
                }
                self.disconnect()
                self.message = broken ? "macOS 无法启动已登记的辅助服务。请重新授权并检查系统登录项。" : "辅助服务响应超时，等待自动重连。"
                self.changed()
            }
            guard let remote = proxy() else { disconnect(); return }
            let configured: (Bool, String) -> Void = { [weak self] ok, status in
                let acknowledgedAt = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    guard let self, token == self.generation else { return }
                    self.configureTimeout?.cancel(); self.configureTimeout = nil
                    self.configuring = false; self.confirmedAt = ok ? acknowledgedAt : nil
                    if ok { self.recovery.reset() } else { self.heartbeat = nil; self.endControlActivity() }
                    self.recovery.deferRetry(after: self.now())
                    self.message = status; self.changed()
                    if ok { self.startHeartbeat(remote: remote, token: token) }
                }
            }
            if wantsFullSpeed { remote.configureFullSpeed(low: curve.low, high: curve.high, reply: configured) }
            else { remote.configure(true, low: curve.low, high: curve.high, reply: configured) }
        } catch { disconnect(); message = error.localizedDescription; changed() }
    }
    private func startHeartbeat(remote: FanHelperProtocol, token: Int) {
        heartbeat = FanHeartbeat(send: { [weak self] done in
            let sentAt = ProcessInfo.processInfo.systemUptime
            remote.heartbeat { data, status in
                let elapsed = ProcessInfo.processInfo.systemUptime - sentAt
                done()
                if elapsed >= 0.5 { Self.log.notice("心跳往返 \(elapsed, privacy: .public)s") }
                Task { @MainActor in
                    guard let self, self.generation == token, !self.configuring else { return }
                    // UI delivery may lag several successful background renewals.
                    // Ignore queued stale samples without tearing down the healthy timer.
                    guard ProcessInfo.processInfo.systemUptime - sentAt < FanEngine.hardwareTimeout,
                          sentAt >= (self.confirmedAt ?? 0) else { return }
                    if let data, let value = try? JSONDecoder().decode(FanSnapshot.self, from: data) {
                        self.snapshot = value
                        self.confirmedAt = value.active ? sentAt : nil
                        if self.confirmedAt != nil { self.record(value, at: self.now()) }
                        // Only a verified helper reply can confirm an upgrade. A
                        // read-only SMC sample or a saved preference cannot.
                        if self.confirmedAt != nil, !value.fans.isEmpty, self.reportedConnection != token {
                            let version = value.helperVersion ?? "legacy"
                            Self.log.notice("温控接管 helper=\(version, privacy: .public)")
                            if version != FanHelperIdentity.version {
                                Self.log.error("风扇助手版本不匹配，预期 \(FanHelperIdentity.version, privacy: .public)")
                            }
                            self.reportedConnection = token
                            self.defaults.set(["pid": Int(getpid()), "date": Date(), "helperVersion": version] as [String: Any],
                                              forKey: "fans.confirmedSession")
                        }
                    } else { self.confirmedAt = nil }
                    if self.confirmedAt == nil { self.heartbeat = nil }
                    self.message = status; self.changed()
                }
            }
        }, timedOut: { [weak self] in Task { @MainActor in
            guard let self, self.generation == token else { return }
            Self.log.notice("心跳回复超时，重新建立温控连接")
            self.disconnect(); self.message = "辅助服务心跳超时，正在重新连接。"; self.changed()
        } })
    }
    private func connectionFailed(_ reason: String) {
        let duringHandshake = configuring
        disconnect()
        if duringHandshake && recovery.failedHandshake(at: now()) {
            Self.log.notice("温控连接连续失败，等待辅助服务空闲退出后重试")
            message = AppLanguage.english ? "Waiting for the fan helper to exit before retrying in about a minute." : "温控连接连续失败，等待辅助服务退出，约一分钟后自动重试。"
        } else {
            message = reason
        }
        changed()
    }
    private func proxy() -> FanHelperProtocol? {
        let token = generation
        return connection?.remoteObjectProxyWithErrorHandler { [weak self] error in Task { @MainActor in
            guard let self, token == self.generation else { return }
            self.connectionFailed("辅助服务无响应：" + error.localizedDescription)
        } } as? FanHelperProtocol
    }
    private func record(_ value: FanSnapshot, at time: Date) {
        guard !sleeping, let sample = FanHistorySample(time: time, snapshot: value) else { return }
        if let last = history.last, time.timeIntervalSince(last.time) < 1 { history.removeLast() }
        history.append(sample)
    }
    func poll() {
        guard !sleeping else { return }
        let time = now()
        history.removeAll { time.timeIntervalSince($0.time) > 900 || $0.time > time }
        checkWarning(at: time)
        if enabled, !active, heartbeat == nil, !configuring, !registrationUpdating, !sleeping,
           recovery.canAttempt(at: now()) {
            connectAndConfigure()
        }
        // A confirmed session already delivers the helper's hardware readback.
        guard !active || heartbeat == nil else { return }
        guard (enabled || warningsEnabled || showInMenuBar || menuVisible || shouldMonitor?() == true), !reading else { return }
        reading = true
        readQueue.async { [weak self, readSnapshot] in
            let result = Result { try readSnapshot() }
            Task { @MainActor in
                guard let self else { return }; self.reading = false
                guard !self.sleeping, !self.active else { return }
                switch result {
                case .success(var value):
                    value.active = false; self.snapshot = value
                    self.record(value, at: self.now())
                    if !self.enabled && self.connection == nil && !self.preserveControlStatus { self.message = value.fans.contains { $0.mode == 1 } ? "其他程序或遗留设置正在手动控速" : "系统自动控制" }
                case .failure(let error): if !self.active { if !self.preserveControlStatus { self.message = error.localizedDescription }; self.snapshot = nil }
                }
                self.changed()
            }
        }
    }
    func stop() { timer?.invalidate(); timer = nil; disconnect(); for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }; observers = [] }
    private func disconnect() {
        endControlActivity()
        configureTimeout?.cancel(); configureTimeout = nil
        generation += 1
        let old = connection; connection = nil; old?.invalidate()
        heartbeat = nil; configuring = false; confirmedAt = nil
        recovery.deferRetry(after: now())
    }
    private func changed() { onChange?(); onTelemetryChange?() }
}
