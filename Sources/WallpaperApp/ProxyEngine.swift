import Foundation
import Darwin

/// The model submits one mutating operation at a time. All process, preference
/// and YAML work runs off the AppKit thread, including the authorization wait.
actor ProxyEngine {
    private let directory: URL
    private let binaries: URL
    private let system: ProxySystem
    private let download: (@Sendable (URL) async throws -> Data)?
    private var runner: ProxyWorker?
    private var secret = ""
    private var controller = 0
    private var port = 0
    private var api: ProxyAPI?
    var runtimeConfigURL: URL { config }
    private var config: URL { directory.appendingPathComponent("config.yaml") }
    private(set) var library = ProxyLibrary()
    private(set) var version = ""
    private var loaded = false

    init(directory: URL, binaries: URL,
         download: (@Sendable (URL) async throws -> Data)? = nil) {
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
        if runner == nil, ProxyWorker.hasReader(.runner, in: directory) {
            throw ProxyProblem("代理正在由其他方寸进程管理，请稍后再试。")
        }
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

    private func proxyPort(_ useProxy: Bool?) throws -> Int? {
        guard useProxy == true else { return nil }
        guard api != nil, isReady() else { throw ProxyProblem("此订阅需通过方寸更新，请先启动代理内核。") }
        return port
    }

    private func fetch(_ url: URL, viaProxy: Bool?) async throws -> ProxyDownload {
        let proxy = try proxyPort(viaProxy)
        if let download { return ProxyDownload(body: try await download(url)) }
        return try await ProxyFiles.fetch(url, proxy: proxy)
    }

    private func convertMRS(_ data: Data, behavior: String) async throws -> Data {
        let error = ProxyProblem("无法转换 MRS 规则集，请检查格式和大小。")
        guard ["domain", "ipcidr"].contains(behavior), data.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) else { throw error }
        try ProxyFiles.prepare(directory)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try ProxyFiles.prepare(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("source.mrs")
        let output = folder.appendingPathComponent("rules.txt")
        try ProxyFiles.write(data, to: input)
        let conversion = Process()
        conversion.executableURL = binaries.appendingPathComponent("mihomo")
        conversion.arguments = ["convert-ruleset", behavior, "mrs", input.path, output.path]
        conversion.environment = ["HOME": folder.path, "TMPDIR": folder.path, "GOMEMLIMIT": "128MiB"]
        conversion.currentDirectoryURL = folder
        conversion.standardInput = FileHandle.nullDevice
        conversion.standardOutput = FileHandle.nullDevice
        conversion.standardError = FileHandle.nullDevice
        try conversion.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        defer { if conversion.isRunning { conversion.terminate() } }
        while conversion.isRunning {
            let size = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard ProcessInfo.processInfo.systemUptime < deadline, (size ?? 0) <= ProxyFiles.limit else { throw error }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard conversion.terminationStatus == 0, let result = try? ProxyFiles.imported(output).source else { throw error }
        return result
    }

    private func prepared(_ entry: ProxyEntry, force: Bool = false) async throws -> ProxyEntry {
        var copy = entry
        var resources: [URL: Data] = [:]
        var size = 0
        for (url, conversion) in try ProxyProfile.providerRequests(for: copy) {
            try Task.checkCancellation()
            let data: Data
            if !force, let saved = copy.resources?[url] { data = saved }
            else {
                let raw: Data
                if let download { raw = try await download(url) }
                else { raw = try await ProxyFiles.provider(url, proxy: proxyPort(copy.viaProxy)) }
                data = conversion.isEmpty ? raw : try await convertMRS(raw, behavior: conversion)
            }
            size += data.count
            guard size <= 32 * 1024 * 1024 else { throw ProxyProblem("每份配置的提供器数据合计不能超过 32 MB。") }
            resources[url] = data
        }
        copy.resources = resources.isEmpty ? nil : resources
        return copy
    }

    private func add(_ entry: ProxyEntry) async throws {
        var next = library
        next.entries.append(try await prepared(entry))
        next.selected = entry.id
        try await apply(next)
    }

    func importAllVerge(_ directory: URL) async throws {
        var next = library
        let entries = try ProxyProfile.vergeEntries(directory: directory, all: true)
        for (index, imported) in entries.enumerated() {
            try Task.checkCancellation()
            if let match = next.entries.first(where: { entry in
                if let address = imported.address { return entry.address == address }
                return entry.address == nil && entry.name == imported.name && entry.source == imported.source
            }) {
                if index == 0 { next.selected = match.id }
                continue
            }
            var new = try await prepared(imported)
            if index == 0 { next.selected = new.id }
            else {
                let data = try await validated(new, mode: next.mode)
                new.nodeCount = Self.nodeCount(data)
            }
            next.entries.append(new)
        }
        // Commit only after every imported profile passed validation.
        try await apply(next)
    }

    func subscribe(_ input: String, name: String, viaProxy: Bool = false, updateHours: Int = 12) async throws {
        let url = try ProxyFiles.subscriptionURL(input)
        if let existing = library.entries.first(where: { $0.address == url }) {
            try await refresh(existing.id)
            if library.selected != existing.id { try await select(existing.id) }
            return
        }
        let result = try await fetch(url, viaProxy: viaProxy)
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var entry = ProxyEntry(source: result.body, name: title.isEmpty ? (url.host ?? "订阅") : title, address: url)
        entry.quota = result.quota
        entry.viaProxy = viaProxy
        entry.updateHours = updateHours
        try await add(entry)
    }

    func refresh(_ id: UUID) async throws {
        guard var entry = library.entries.first(where: { $0.id == id }), entry.updatable else { return }
        if let address = entry.address {
            let result = try await fetch(address, viaProxy: entry.viaProxy)
            entry.source = result.body
            entry.quota = result.quota
        }
        entry.updated = Date()
        try await replace(entry, refreshProviders: true)
    }

    func replace(_ edited: ProxyEntry, refreshProviders: Bool = false) async throws {
        guard let index = library.entries.firstIndex(where: { $0.id == edited.id }) else { throw ProxyProblem("找不到此配置。") }
        var next = library
        var entry = edited
        guard (0...720).contains(entry.updateHours ?? 12) else { throw ProxyProblem("更新周期应为 0 至 720 小时。") }
        if let address = entry.address { entry.address = try ProxyFiles.subscriptionURL(address.absoluteString) }
        if entry.address != next.entries[index].address {
            entry.quota = nil
            entry.vergeSnapshot = nil
        }
        entry.previous = try next.entries[index].checkpoint()
        next.entries[index] = try await prepared(entry, force: refreshProviders)
        try await apply(next, changed: entry.id)
    }

    func revert(_ id: UUID) async throws {
        guard let data = library.entries.first(where: { $0.id == id })?.previous,
              let entry = try? PropertyListDecoder().decode(ProxyEntry.self, from: data), entry.id == id else {
            throw ProxyProblem("没有可用的上一版配置。")
        }
        try await replace(entry)
    }

    func merge(_ id: UUID) async throws {
        guard let current = library.current, let other = library.entries.first(where: { $0.id == id }), current.id != id else {
            throw ProxyProblem("请选择另一份配置。")
        }
        try await add(ProxyProfile.merge([current, other]))
    }

    func changeDNS(_ settings: ProxyDNSSettings) async throws {
        guard var entry = library.current else { throw ProxyProblem("请先选择配置。") }
        entry.dns = settings
        try await replace(entry)
    }

    func reapply() async throws {
        guard api != nil else { return }
        try await apply(library)
    }

    func select(_ id: UUID) async throws {
        var next = library
        next.selected = id
        try await apply(next)
    }

    func changeRules(_ rules: [String]) async throws {
        guard var entry = library.current else { throw ProxyProblem("请先选择配置。") }
        entry.rules = rules
        try await replace(entry)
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
                                           secret: secret.isEmpty ? UUID().uuidString : secret, mode: mode, rules: profile.rules,
                                           overrideYAML: profile.overrideYAML, resources: profile.resources ?? [:],
                                           dns: profile.dns ?? .init(), interface: ProxyTunBinding.interfaceName)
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

    private static func nodeCount(_ data: Data) -> Int {
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 0 }
        let providers = config["proxy-providers"] as? [String: [String: Any]] ?? [:]
        let inline = (config["proxies"] as? [Any])?.count ?? 0
        return providers.values.reduce(inline) { $0 + (($1["payload"] as? [Any])?.count ?? 0) }
    }

    // Never replace the running configuration or persist a bad subscription.
    // Keep a rollback copy in memory until the controller AND disk agree.
    private func apply(_ next: ProxyLibrary, changed: UUID? = nil) async throws {
        guard let profile = next.entries.first(where: { $0.id == (changed ?? next.selected) }) else {
            throw ProxyProblem("请先导入配置。")
        }
        let data = try await validated(profile, mode: next.mode)
        var next = next
        if let index = next.entries.firstIndex(where: { $0.id == profile.id }) { next.entries[index].nodeCount = Self.nodeCount(data) }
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
        runner?.isRunning == true && Self.responds(on: port)
    }

    private static func responds(on port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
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

    private func runtime() throws -> (port: Int, controller: Int, secret: String) {
        let data = try Data(contentsOf: config)
        guard let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = settings["mixed-port"] as? Int, (1...65535).contains(port),
              let address = settings["external-controller"] as? String,
              let controller = Int(address.split(separator: ":").last ?? ""),
              (1...65535).contains(controller), address == "127.0.0.1:\(controller)",
              let secret = settings["secret"] as? String, !secret.isEmpty else {
            throw ProxyProblem("无法读取正在运行的代理配置。")
        }
        return (port, controller, secret)
    }

    func updateLease() async throws -> ProxyUpdateLease? {
        if runner == nil && !system.isEnabled { return nil }
        guard let runner, let api, (try runtime()) == (port, controller, secret),
              (try await api.version()) == version, isReady(),
              system.isEnabled == (system.updateEndpoint != nil || system.routedRunner == runner.endpoint.pid) else {
            throw ProxyProblem("代理暂时无法交接，请检查代理状态后重试。")
        }
        return ProxyUpdateLease(runner: runner.endpoint, guardProcess: system.updateEndpoint,
                                routedByDaemon: system.routedRunner == nil ? nil : true)
    }

    // Neither recover the guard's journal nor rewrite the running profile.
    // If validation fails the updater still owns both pipes for rollback.
    func resume(_ lease: ProxyUpdateLease, onExit: @escaping @Sendable () -> Void) async throws {
        let saved = try ProxyLibrary.load(in: directory)
        let runtime = try runtime()
        let worker = try ProxyWorker(resuming: lease.runner, role: .runner, in: directory, onExit: onExit)
        let client = ProxyAPI(port: runtime.controller, secret: runtime.secret)
        let name = try await client.version()
        guard runner == nil, saved.current != nil, worker.isRunning, Self.responds(on: runtime.port) else {
            throw ProxyProblem("无法接管正在运行的代理。")
        }
        if lease.routedByDaemon == true {
            guard lease.guardProcess == nil else { throw ProxySystemError.journal }
            try system.enable(port: runtime.port, runner: worker.endpoint.pid)
        } else {
            try system.resume(lease.guardProcess)
        }
        (port, controller, secret) = runtime
        library = saved
        runner = worker
        version = name
        api = client
        loaded = true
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
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in onExit() }
            runner = try ProxyWorker(starting: process, role: .runner, in: directory)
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
            guard let runner else { throw ProxySystemError.unavailable }
            try system.enable(port: port, runner: runner.endpoint.pid)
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
        runner?.stop()
        runner = nil
        api = nil
        version = ""
        port = 0
        controller = 0
        secret = ""
        if !ProxyWorker.hasReader(.runner, in: directory) { try? FileManager.default.removeItem(at: config) }
    }
}
