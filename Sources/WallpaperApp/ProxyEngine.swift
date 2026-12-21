import Foundation
import Darwin

/// The model submits one mutating operation at a time. All process, preference
/// and YAML work runs off the AppKit thread, including the authorization wait.
actor ProxyEngine {
    private let directory: URL
    private let binaries: URL
    private let system: ProxySystem
    private let download: @Sendable (URL) async throws -> Data
    private var runner: Process?
    private var input: FileHandle?
    private var secret = ""
    private var controller = 0
    private var port = 0
    private var api: ProxyAPI?
    private var config: URL { directory.appendingPathComponent("config.yaml") }
    private(set) var library = ProxyLibrary()
    private(set) var version = ""
    private var loaded = false

    init(directory: URL, binaries: URL,
         download: @escaping @Sendable (URL) async throws -> Data = { try await ProxyFiles.download($0) }) {
        self.download = download
        self.directory = directory
        self.binaries = binaries
        system = ProxySystem(directory: directory)
    }

    struct State: Sendable {
        let library: ProxyLibrary
        let version: String
        let port: Int
        let system: Bool
        let api: ProxyAPI?
    }

    func state() -> State {
        State(library: library, version: version, port: port, system: system.isEnabled, api: api)
    }

    func load() throws {
        try system.recover()
        library = try ProxyLibrary.load(in: directory)
        loaded = true
        if runner == nil {
            try? FileManager.default.removeItem(at: config)
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("validate.yaml"))
        }
    }

    private func save(_ proposed: ProxyLibrary) throws {
        guard loaded else { throw ProxyProblem("请先恢复原有代理配置。") }
        try ProxyFiles.prepare(directory)
        try proposed.save(in: directory)
        library = proposed
    }

    func options(start: Bool, system: Bool, update: Bool) throws {
        var next = library
        next.autoStart = start
        next.autoSystem = start && system
        next.autoUpdate = update
        try save(next)
    }

    func importFile(_ url: URL) async throws {
        try await add(ProxyFiles.imported(url))
    }

    func importVerge(_ directory: URL) async throws {
        try await add(ProxyProfile.vergeEntry(directory: directory))
    }

    private func add(_ entry: ProxyEntry) async throws {
        var next = library
        next.entries.append(entry)
        next.selected = entry.id
        try await apply(next)
    }

    func subscribe(_ input: String, name: String) async throws {
        let url = try ProxyFiles.subscriptionURL(input)
        if let existing = library.entries.first(where: { $0.address == url }) {
            try await refresh(existing.id)
            if library.selected != existing.id { try await select(existing.id) }
            return
        }
        let data = try await download(url)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try await add(ProxyEntry(source: data, name: title.isEmpty ? (url.host ?? "订阅") : title, address: url))
    }

    func refresh(_ id: UUID) async throws {
        guard let index = library.entries.firstIndex(where: { $0.id == id }),
              let address = library.entries[index].address else { return }
        let data = try await download(address)
        var next = library
        next.entries[index].source = data
        next.entries[index].updated = Date()
        try await apply(next, changed: id)
    }

    func select(_ id: UUID) async throws {
        var next = library
        next.selected = id
        try await apply(next)
    }

    func changeRules(_ rules: [String]) async throws {
        guard let index = library.entries.firstIndex(where: { $0.id == library.selected }) else { return }
        var next = library
        next.entries[index].rules = rules
        try await apply(next)
    }

    func remove(_ id: UUID) async throws {
        var next = library
        next.entries.removeAll { $0.id == id }
        if next.selected == id {
            guard runner == nil else { throw ProxyProblem("请先停止内核或切换到其他配置。") }
            next.selected = next.entries.first?.id
            if next.selected == nil { next = ProxyLibrary() }
        }
        try save(next)
    }

    func mode(_ mode: String) async throws {
        guard let api else { throw ProxyProblem("请先启动内核。") }
        try await api.setMode(mode)
        var next = library
        next.mode = mode
        do { try save(next) }
        catch { try? await api.setMode(library.mode); throw error }
    }

    private func validated(_ profile: ProxyEntry, mode: String) async throws -> Data {
        try ProxyFiles.prepare(directory)
        let data = try ProxyProfile.render(source: profile.source, port: port == 0 ? 17890 : port,
                                           controller: controller == 0 ? 19090 : controller,
                                           secret: secret.isEmpty ? UUID().uuidString : secret, mode: mode, rules: profile.rules)
        try await ProxyFiles.ensureGeo(for: data, directory: directory)
        try Task.checkCancellation()
        let check = directory.appendingPathComponent("validate.yaml")
        defer { try? FileManager.default.removeItem(at: check) }
        try ProxyFiles.write(data, to: check)
        let validator = Process()
        validator.executableURL = binaries.appendingPathComponent("mihomo")
        validator.arguments = ["-t", "-d", directory.path, "-f", check.path]
        validator.currentDirectoryURL = directory
        validator.environment = ["HOME": directory.path, "TMPDIR": directory.path, "PATH": "/usr/bin:/bin"]
        validator.standardOutput = FileHandle.nullDevice
        validator.standardError = FileHandle.nullDevice
        validator.standardInput = FileHandle.nullDevice
        try validator.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        do {
            while validator.isRunning {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw ProxyProblem("验证代理配置超时。") }
                try await Task.sleep(nanoseconds: 40_000_000)
            }
        } catch {
            if validator.isRunning { validator.terminate() }
            throw error
        }
        guard validator.terminationStatus == 0 else { throw ProxyProblem("Mihomo 校验失败。请检查节点参数、代理组和规则。") }
        return data
    }

    // Never replace the running configuration or persist a bad subscription.
    // Keep a rollback copy in memory until the controller AND disk agree.
    private func apply(_ next: ProxyLibrary, changed: UUID? = nil) async throws {
        guard let profile = next.entries.first(where: { $0.id == (changed ?? next.selected) }) else {
            throw ProxyProblem("请先导入配置。")
        }
        let data = try await validated(profile, mode: next.mode)
        try Task.checkCancellation()
        guard let api, profile.id == next.selected else { try save(next); return }
        let old = try Data(contentsOf: config)
        try ProxyFiles.write(data, to: config)
        do {
            try await api.reload(path: config.path)
            _ = try await api.snapshot()
            try save(next)
        } catch {
            do {
                try ProxyFiles.write(old, to: config)
                let path = config.path
                let previousMode = library.mode
                try await Task.detached {
                    try await api.reload(path: path)
                    try await api.setMode(previousMode)
                }.value
            } catch {
                try stop()
                throw ProxyProblem("恢复配置失败，已停止代理。请检查原配置后重试。")
            }
            throw error
        }
    }

    private static func socketAddress(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private static func availablePort(prefer: Int = 0) throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ProxyProblem("无法分配代理端口。") }
        defer { close(descriptor) }
        var address = socketAddress(prefer)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let success = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(descriptor, address, length) == 0 && getsockname(descriptor, address, &length) == 0
            }
        }
        if !success && prefer != 0 { return try availablePort() }
        guard success else { throw ProxyProblem("没有可用的本地端口。") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func isReady() -> Bool {
        guard runner?.isRunning == true, port != 0 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 0, tv_usec: 300000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = Self.socketAddress(port)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard connected else { return false }
        var flag: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout<Int32>.size))
        let greeting: [UInt8] = [5, 1, 0]
        var reply = [UInt8](repeating: 0, count: 2)
        return send(fd, greeting, 3, 0) == 3 && recv(fd, &reply, 2, MSG_WAITALL) == 2 && reply == [5, 0]
    }

    func start(onExit: @escaping @Sendable () -> Void) async throws {
        guard runner == nil, let current = library.current else { throw ProxyProblem("请先导入代理配置。") }
        try system.recover()
        port = try Self.availablePort(prefer: 17890)
        repeat { controller = try Self.availablePort() } while port == controller
        secret = UUID().uuidString + UUID().uuidString
        do {
            let data = try await validated(current, mode: library.mode)
            try Task.checkCancellation()
            try ProxyFiles.write(data, to: config)
            let process = Process()
            process.executableURL = binaries.appendingPathComponent("TactoraProxyRunner")
            process.arguments = [directory.path]
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in onExit() }
            try process.run()
            runner = process
            input = pipe.fileHandleForWriting
            let client = ProxyAPI(port: controller, secret: secret)
            for _ in 0..<80 {
                try Task.checkCancellation()
                guard process.isRunning else { break }
                if let name = try? await client.version(), isReady() {
                    version = name
                    api = client
                    return
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw ProxyProblem("内核未能启动，请检查配置和本地端口。")
        } catch {
            closeRunner()
            throw error
        }
    }

    func useSystem(_ enabled: Bool) async throws {
        if enabled {
            guard let api, isReady() else { throw ProxyProblem("代理端口尚未就绪。") }
            _ = try await api.version()
            try system.enable(port: port)
            if !isReady() {
                try system.disable()
                throw ProxyProblem("代理内核已退出，系统代理已恢复。")
            }
        } else { try system.disable() }
    }

    // Release the system proxy promptly even if a subscription download is in flight.
    func restoreAfterCrash() throws {
        if let runner, !runner.isRunning { try system.disable() }
    }

    func reapIfNeeded() throws -> Bool {
        guard let runner, !runner.isRunning else { return false }
        try stop()
        return true
    }

    func stop() throws {
        try system.disable()
        closeRunner()
    }

    private func closeRunner() {
        try? input?.close()
        input = nil
        runner?.waitUntilExit()
        runner = nil
        api = nil
        version = ""
        port = 0
        controller = 0
        secret = ""
        try? FileManager.default.removeItem(at: config)
    }
}
