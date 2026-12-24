import Foundation
import Security
import SystemConfiguration

enum ProxySystemError: Int32, LocalizedError {
    case unavailable = 30, conflict, authorization, busy, journal, apply, restore, helper, approval

    var errorDescription: String? {
        switch self {
        case .unavailable: return "当前网络服务不支持系统代理。请检查网络连接。"
        case .conflict: return "已有系统代理或自动代理。请先在 Clash Verge 等工具中关闭系统代理。"
        case .authorization: return "macOS 未允许更改网络设置。请使用有权限的账户并同意系统授权。"
        case .busy: return "网络设置正在使用中，请稍后重试。"
        case .journal: return "无法读写系统代理恢复记录。请检查方寸的数据目录。"
        case .apply: return "macOS 未能应用系统代理设置。"
        case .restore: return "系统代理尚未恢复。请重试关闭，或在系统设置的网络代理中检查本地代理。"
        case .approval: return Locale.preferredLanguages.first?.hasPrefix("zh") == false
            ? "Allow the system proxy service in Proxy Settings, then enable System Proxy."
            : "请在「代理设置」中允许系统代理后台服务，再开启系统代理。"
        case .helper: return "系统代理后台服务连接失败，请在「代理设置」中检查授权。"
        }
    }
}

// The legacy FIFO is accepted only when adopting a live pre-245 guard.
// New sessions are tied to the runner, whose FIFO is already held across upgrades.
final class ProxySystem {
    private let directory: URL
    private let recoveryBackend: () -> ProxyPreferences
    private var child: ProxyWorker?
    private(set) var routedRunner: pid_t?
    private let route: (Int, pid_t) throws -> Void

    init(directory: URL, recoveryBackend: @escaping () -> ProxyPreferences = MacProxyPreferences.init,
         route: @escaping (Int, pid_t) throws -> Void = ProxyRouting.request) {
        self.route = route
        self.directory = directory
        self.recoveryBackend = recoveryBackend
    }

    var updateEndpoint: ProxyUpdateLease.Endpoint? {
        guard let child, child.isRunning else { return nil }
        return child.endpoint
    }

    func resume(_ endpoint: ProxyUpdateLease.Endpoint?) throws {
        guard child == nil, (endpoint != nil) == isEnabled else { throw ProxySystemError.journal }
        if let endpoint {
            child = try ProxyWorker(resuming: endpoint, role: .guardProcess, in: directory)
        }
    }

    // Keep ownership even if the user changes Wi-Fi / Ethernet mid-session.
    var isEnabled: Bool {
        routedRunner != nil || child?.isRunning == true || FileManager.default.fileExists(atPath: ProxyLease.record(in: directory).path)
    }

    func enable(port: Int, runner: pid_t) throws {
        guard !isEnabled else { throw ProxySystemError.busy }
        do {
            try route(port, runner)
            routedRunner = runner
        } catch {
            // A lost acknowledgement must not leave an untracked route.
            if error as? ProxySystemError == .helper || error as? ProxySystemError == .restore {
                do { try route(0, runner) }
                catch ProxySystemError.restore { routedRunner = runner }
                catch { /* The daemon also releases on runner exit. */ }
            }
            throw error
        }
    }

    #if LEGACY_GUARD_TEST
    func enable(port: Int) throws {
        guard (1...65535).contains(port) else { throw ProxySystemError.unavailable }
        guard !isEnabled else { throw ProxySystemError.busy }
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { throw ProxySystemError.helper }
        let process = Process()
        process.executableURL = folder.appendingPathComponent("TactoraProxyGuard")
        process.arguments = [directory.path, String(port)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let worker: ProxyWorker
        do { worker = try ProxyWorker(starting: process, role: .guardProcess, in: directory) }
        catch { throw ProxySystemError.helper }
        let ready = try? output.fileHandleForReading.read(upToCount: 1)
        guard ready?.first == 1 else {
            worker.stop()
            throw ProxySystemError(rawValue: process.terminationStatus) ?? .helper
        }
        child = worker
    }

    #endif

    func disable() throws {
        if let runner = routedRunner {
            try route(0, runner)
            routedRunner = nil
        }
        if let process = child {
            let result = process.stop()
            guard !process.isRunning else { throw ProxySystemError.busy }
            child = nil
            // If restoration was explicitly denied, don't immediately prompt again.
            if let result, let error = ProxySystemError(rawValue: result) { throw error }
        }
        try recover()
    }

    func recover() throws {
        guard routedRunner == nil, child?.isRunning != true, isEnabled else { return }
        try ProxyLease(directory: directory, backend: recoveryBackend()).restore()
    }
}

// The backend provides an exclusive read-modify-write transaction. Keeping it
// separate lets the crash and rollback tests run without any network privileges.
protocol ProxyPreferences {
    func currentService() throws -> String
    func update(service: String, restoring: Bool, _ edit: (inout [String: Any]) throws -> Void) throws
}

final class MacProxyPreferences: ProxyPreferences {
    private var authorization: AuthorizationRef?
    deinit { if let authorization { AuthorizationFree(authorization, []) } }

    func currentService() throws -> String {
        guard let active = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { throw ProxySystemError.unavailable }
        try ProxyLease.checkConflict(active)
        for protocolName in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/\(protocolName)" as CFString
            if let state = SCDynamicStoreCopyValue(nil, key) as? [String: Any],
               let id = state["PrimaryService"] as? String { return id }
        }
        throw ProxySystemError.unavailable
    }

    func update(service id: String, restoring: Bool, _ edit: (inout [String: Any]) throws -> Void) throws {
        let preferences: SCPreferences?
        if geteuid() == 0 {
            preferences = SCPreferencesCreate(nil, "Tactora" as CFString, nil)
        } else {
            // A pre-245 user-owned journal can only be recovered as that user.
            if authorization == nil {
                guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess else {
                    throw ProxySystemError.authorization
                }
            }
            preferences = SCPreferencesCreateWithAuthorization(nil, "Tactora" as CFString, nil, authorization)
        }
        guard let prefs = preferences,
              SCPreferencesLock(prefs, false) else {
            throw SCError() == kSCStatusPrefsBusy ? ProxySystemError.busy : ProxySystemError.authorization
        }
        defer { SCPreferencesUnlock(prefs) }
        guard let service = SCNetworkServiceCopy(prefs, id as CFString),
              let proxies = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else {
            throw ProxySystemError.unavailable
        }
        if !restoring {
            guard SCNetworkServiceGetEnabled(service), SCNetworkProtocolGetEnabled(proxies),
                  try currentService() == id else { throw ProxySystemError.unavailable }
        }
        let original = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any] ?? [:]
        var updated = original
        try edit(&updated)
        if !(original as NSDictionary).isEqual(to: updated) {
            guard SCNetworkProtocolSetConfiguration(proxies, updated as CFDictionary),
                  SCPreferencesCommitChanges(prefs) else { throw ProxySystemError.apply }
        }
        // Retry applying a committed restoration if a previous apply failed.
        guard SCPreferencesApplyChanges(prefs) else { throw ProxySystemError.apply }
    }
}

final class ProxyLease {
    private static let protocols = ["HTTP", "HTTPS", "SOCKS"]
    private let backend: ProxyPreferences
    private let file: URL
    private let lock: Int32
    private var active: Record?

    static func record(in directory: URL) -> URL {
        directory.appendingPathComponent("system-proxy.plist")
    }

    init(directory: URL, backend: ProxyPreferences) throws {
        self.backend = backend
        file = Self.record(in: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw ProxySystemError.journal }
        let fd = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ProxySystemError.journal }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ProxySystemError.busy
        }
        lock = fd
    }

    deinit { close(lock) }

    // Save only fields we actually change. No PAC scripts, credentials or
    // unrelated settings enter the journal. Enabled endpoints are never taken.
    private struct Endpoint: Codable {
        let hasEnableFlag: Bool
        let host: String?
        let port: Int?
    }

    private struct Record: Codable {
        let service: String
        let port: Int
        let endpoints: [String: Endpoint]
    }

    static func checkConflict(_ config: [String: Any]) throws {
        for name in protocols + ["ProxyAutoConfig", "ProxyAutoDiscovery"] {
            if let value = config[name + "Enable"], (value as? NSNumber)?.intValue != 0 {
                throw ProxySystemError.conflict
            }
        }
    }

    func enable(port: Int) throws {
        guard (1...65535).contains(port) else { throw ProxySystemError.unavailable }
        guard active == nil, !FileManager.default.fileExists(atPath: file.path) else { throw ProxySystemError.busy }
        let service = try backend.currentService()
        do {
            try backend.update(service: service, restoring: false) { config in
                try Self.checkConflict(config)
                var saved: [String: Endpoint] = [:]
                for name in Self.protocols {
                    let host = config[name + "Proxy"], oldPort = config[name + "Port"]
                    guard (host == nil || host is String), (oldPort == nil || oldPort is Int) else {
                        throw ProxySystemError.unavailable
                    }
                    saved[name] = Endpoint(hasEnableFlag: config[name + "Enable"] != nil,
                                           host: host as? String, port: oldPort as? Int)
                    config[name + "Enable"] = 1
                    config[name + "Proxy"] = "127.0.0.1"
                    config[name + "Port"] = port
                }
                // Persist before committing so recovery also covers a torn start.
                let record = Record(service: service, port: port, endpoints: saved)
                do { try PropertyListEncoder().encode(record).write(to: file, options: .atomic) }
                catch { throw ProxySystemError.journal }
                active = record
            }
        } catch {
            try restore()
            throw error
        }
    }

    func restore() throws {
        let record: Record
        if let active {
            record = active
        } else {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            guard let data = try? Data(contentsOf: file),
                  let saved = try? PropertyListDecoder().decode(Record.self, from: data),
                  Set(saved.endpoints.keys) == Set(Self.protocols),
                  (1...65535).contains(saved.port) else { throw ProxySystemError.journal }
            record = saved
        }
        do {
            try backend.update(service: record.service, restoring: true) { config in
                for (name, old) in record.endpoints {
                    // A different app or the user may have taken over just one protocol.
                    guard (config[name + "Enable"] as? NSNumber)?.intValue == 1,
                          config[name + "Proxy"] as? String == "127.0.0.1",
                          config[name + "Port"] as? Int == record.port else { continue }
                    config[name + "Enable"] = old.hasEnableFlag ? 0 : nil
                    config[name + "Proxy"] = old.host
                    config[name + "Port"] = old.port
                }
            }
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            active = nil
        } catch { throw ProxySystemError.restore }
    }

    #if LEGACY_GUARD_TEST
    static func runGuard(directory: URL, port: Int, backend: ProxyPreferences) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        // The record may contain a previous proxy host. Keep it owner-only.
        umask(0o077)
        do {
            let lease = try ProxyLease(directory: directory, backend: backend)
            try lease.enable(port: port)
            var byte: UInt8 = 1
            if write(STDOUT_FILENO, &byte, 1) == 1 {
                while read(STDIN_FILENO, &byte, 1) < 0 && errno == EINTR {}
            }
            try lease.restore()
            return 0
        } catch {
            return ((error as? ProxySystemError) ?? .helper).rawValue
        }
    }
    #endif
}

struct ProxyStartupRetry {
    private var next: ContinuousClock.Instant?
    private var verification: ContinuousClock.Instant?
    private var delay = 1

    mutating func connected(now: ContinuousClock.Instant = .now) {
        next = nil
        verification = now.advanced(by: .seconds(12))
    }

    // Network services can be reconfigured immediately after login. Check once,
    // never fight subsequent user changes or replace another client's settings.
    mutating func needsRepair(active: Bool, conflict: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard let verification, now >= verification else { return false }
        self.verification = nil
        return now < verification.advanced(by: .seconds(30)) && !active && !conflict
    }

    var ready: Bool { next.map { $0 <= .now } ?? false }
    var pending: Bool { next != nil }

    mutating func failed(_ error: Error, now: ContinuousClock.Instant = .now) {
        switch error as? ProxySystemError {
        case .unavailable, .busy:
            next = now.advanced(by: .seconds(delay))
            delay = min(30, delay * 2)
        default:
            // Never repeat authorization requests or override a competing proxy.
            next = nil
        }
    }
}
