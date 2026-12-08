import Foundation
import ServiceManagement
import CoreGraphics

/// One request at a time on a private queue, including its reply and deadline.
final class KeyboardLeaseHeartbeat: @unchecked Sendable {
    typealias Reply = (Bool, String) -> Void
    private let queue = DispatchQueue(label: "local.tango.keyboard-lease")
    private var timer: DispatchSourceTimer?
    private var started: DispatchTime?
    private var receivedReply = false

    func start(interval: DispatchTimeInterval = .seconds(4),
               send: @escaping (@escaping Reply) -> Void,
               update: @escaping Reply, timeout: @escaping () -> Void) {
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            self.timer = timer
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if let started = self.started {
                    // A first request can include launchd cold start and signing checks.
                    let deadline = started + .seconds(self.receivedReply ? 8 : 16)
                    if DispatchTime.now() >= deadline {
                        self.cancelOnQueue()
                        timeout()
                    }
                    return
                }
                self.started = .now()
                send { [weak self] active, message in
                    guard let self else { return }
                    self.queue.async {
                        guard self.timer != nil else { return }
                        self.started = nil
                        self.receivedReply = true
                        update(active, message)
                    }
                }
            }
            timer.schedule(deadline: .now(), repeating: interval)
            timer.resume()
        }
    }

    func cancel() { queue.async { self.cancelOnQueue() } }
    private func cancelOnQueue() { timer?.cancel(); timer = nil }
}

/// Two independent failed connections are required before touching an approved registration.
/// A real helper reply (including a refusal to block) proves the launch registration works.
struct KeyboardRegistrationRecovery {
    private var failures = 0
    private var attempted = false

    mutating func receivedReply() { failures = 0; attempted = false }
    mutating func endRequest() { failures = 0 }
    mutating func needsRepairAfterFailure(enabled: Bool) -> Bool {
        guard enabled, !attempted else { return false }
        failures += 1
        guard failures >= 2 else { return false }
        attempted = true
        return true
    }
}

/// Asynchronous XPC: neither device scanning nor UI actions block waiting for root.
@MainActor
final class KeyboardHelperBridge {
    private var registrationAttempted = false
    private var recovery = KeyboardRegistrationRecovery()
    private var repairing = false
    static let registrationKey = "keyboard.helperRegisteredBuild.v1"
    static var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown" }
    static func recordRegistration() { UserDefaults.standard.set(currentBuild, forKey: registrationKey) }
    private var connection: NSXPCConnection?
    private var requested: [String] = []
    private var generation = 0
    private var heartbeat: KeyboardLeaseHeartbeat?
    private var retryAfter = Date.distantPast
    private(set) var active = false
    private(set) var message = "等待辅助服务响应…"
    var onChange: (() -> Void)?
    static var service: SMAppService { .daemon(plistName: KeyboardHelperIdentity.plist) }
    static var available: Bool { service.status == .enabled }
    func configure(_ ids: [String]) {
        let ids = ids.sorted()
        if ids.isEmpty { disconnect(); recovery.endRequest(); return }
        guard !repairing else { return }
        // Reuse an enabled service across builds. Unregistering first can
        // remove a working approval even when the subsequent registration fails.
        let service = Self.service
        if service.status == .notRegistered, !registrationAttempted,
           UserDefaults.standard.object(forKey: Self.registrationKey) != nil {
            registrationAttempted = true
            do { try service.register(); Self.recordRegistration() }
            catch {
                disconnect()
                message = service.status == .requiresApproval ? "请在系统设置 → 通用 → 登录项中批准方寸辅助服务。" : "请在键盘管理中重新启用屏蔽辅助服务：" + error.localizedDescription
                return
            }
        }
        guard service.status == .enabled else {
            disconnect()
            message = service.status == .requiresApproval ? "请在系统设置 → 通用 → 登录项中批准方寸辅助服务。" : "屏蔽内置键盘需要启用方寸辅助服务。"
            return
        }
        if requested == ids, connection != nil { return }
        if connection != nil { disconnect() }
        guard Date() >= retryAfter else { return }
        requested = ids
        message = "等待辅助服务响应…"
        let current = generation
        do {
            let requirement = try KeyboardHelperIdentity.peerRequirement(identifier: KeyboardHelperIdentity.label)
            let candidate = NSXPCConnection(machServiceName: KeyboardHelperIdentity.label, options: .privileged)
            candidate.remoteObjectInterface = NSXPCInterface(with: KeyboardHelperProtocol.self)
            candidate.setCodeSigningRequirement(requirement)
            let fail: (String) -> Void = { [weak self] reason in
                DispatchQueue.main.async { self?.failed(reason, generation: current) }
            }
            candidate.invalidationHandler = { fail("辅助服务连接已断开，屏蔽已释放。") }
            candidate.interruptionHandler = { fail("辅助服务已中断，屏蔽已释放。") }
            connection = candidate
            candidate.resume()
            guard let proxy = candidate.remoteObjectProxyWithErrorHandler({ fail($0.localizedDescription) }) as? KeyboardHelperProtocol else {
                throw KeyboardControlError(message: "无法连接方寸辅助服务。")
            }
            let heartbeat = KeyboardLeaseHeartbeat()
            self.heartbeat = heartbeat
            heartbeat.start(send: { reply in
                // A busy main thread may delay the UI lock / switch-user notification.
                // Check the GUI session before each renewal, independently of that thread.
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                let onConsole = session?[kCGSessionOnConsoleKey as String] as? Bool == true
                let locked = session?["CGSSessionScreenIsLocked"] as? Bool == true
                proxy.setProtection(onConsole && !locked ? ids : [], reply: reply)
            }, update: { [weak self] active, message in
                DispatchQueue.main.async {
                    guard let self, self.generation == current else { return }
                    self.recovery.receivedReply()
                    guard self.active != active || self.message != message else { return }
                    self.active = active
                    self.message = message
                    self.onChange?()
                }
            }, timeout: {
                candidate.invalidate()
                fail("辅助服务响应超时，正在等待重新连接。")
            })
        } catch { failed(error.localizedDescription, generation: current) }
    }

    private func failed(_ reason: String, generation: Int) {
        guard self.generation == generation else { return }
        disconnect()
        retryAfter = Date().addingTimeInterval(5)
        message = reason
        if recovery.needsRepairAfterFailure(enabled: Self.available) {
            repairing = true
            message = "辅助服务连续连接失败，正在更新系统登记…"
            Task { @MainActor in
                defer { self.repairing = false; self.onChange?() }
                let service = Self.service
                guard service.status == .enabled else { return }
                do {
                    try await service.unregister()
                    for attempt in 1...3 {
                        do { try service.register(); break }
                        catch {
                            let failure = error as NSError
                            guard attempt < 3, failure.domain == "SMAppServiceErrorDomain", failure.code == 1 else { throw error }
                            try await Task.sleep(nanoseconds: 500_000_000)
                        }
                    }
                    Self.recordRegistration()
                    retryAfter = .distantPast
                } catch { message = "无法更新屏蔽辅助服务登记：" + error.localizedDescription }
            }
        }
        onChange?()
    }

    func disconnect() {
        guard connection != nil || !requested.isEmpty || active else { return }
        generation += 1
        heartbeat?.cancel()
        heartbeat = nil
        requested = []
        active = false
        let old = connection
        connection = nil
        old?.invalidate()
    }
}
