import AppKit
import SwiftUI

@MainActor
final class ProxyModel: ObservableObject {
    private let engine: ProxyEngine
    private var api: ProxyAPI?
    private var action: Task<Void, Never>?
    private var speedTest: Task<Void, Never>?
    private var updateTimer: Timer?
    private var quitting = false
    private var lastTraffic: (time: TimeInterval, up: Int64, down: Int64)?
    @Published private(set) var library = ProxyLibrary()
    @Published private(set) var version = ""
    @Published private(set) var port = 0
    @Published private(set) var system = false
    @Published private(set) var snapshot: ProxySnapshot?
    @Published private(set) var connections: [ProxyConnection] = []
    @Published private(set) var rates = (up: "—", down: "—")
    @Published private(set) var delays: [String: Int] = [:]
    @Published private(set) var testing = false
    @Published private(set) var busy = false
    @Published var error: String?
    @Published var groupName = ""
    @Published var page = 0

    init(engine: ProxyEngine? = nil) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tactora/Proxy", isDirectory: true)
        self.engine = engine ?? ProxyEngine(directory: folder, binaries: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS"))
    }

    var running: Bool { api != nil }
    var group: ProxyGroup? { snapshot?.groups.first { $0.name == groupName } ?? snapshot?.groups.first }
    var menuTitle: String {
        let name = AppLanguage.english ? "Network Proxy" : "网络代理"
        if system && !running { return name + (AppLanguage.english ? " · Check Settings…" : " · 待恢复…") }
        if system { return name + (AppLanguage.english ? " · On…" : " · 已开启…") }
        if running { return name + " · \(port)…" }
        return name + "…"
    }

    func launch() {
        run { [self] in
            try await engine.load()
            let saved = await engine.library
            if saved.autoStart, saved.current != nil {
                try await launchEngine()
                if saved.autoSystem { try await engine.useSystem(true) }
            }
        }
        Task { [weak self] in
            await self?.action?.value
            if self?.error == nil { self?.checkSubscriptions() }
        }
        // No background requests until automatic subscription checks are explicitly enabled.
        updateTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSubscriptions() }
        }
    }

    func checkSubscriptions() {
        guard !busy, !testing, library.autoUpdate else { return }
        let ids = library.entries.filter { $0.address != nil && Date().timeIntervalSince($0.updated) >= 43200 }.map(\.id)
        guard !ids.isEmpty else { return }
        run { [self] in
            var failure: Error?
            for id in ids {
                try Task.checkCancellation()
                do { try await engine.refresh(id) } catch { failure = error }
            }
            if let failure { throw failure }
        }
    }

    private func launchEngine() async throws {
        try await engine.start { [weak self] in
            Task { @MainActor in await self?.handleExit() }
        }
    }

    private func handleExit() async {
        guard !quitting else { return }
        do { try await engine.restoreAfterCrash() }
        catch { self.error = error.localizedDescription }
        if let action { await action.value }
        guard !quitting else { return }
        do {
            if try await engine.reapIfNeeded() {
                cancelTest()
                await sync()
                error = "代理内核意外退出，已释放系统代理。"
            }
        } catch {
            self.error = error.localizedDescription
            await sync()
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !quitting, !busy else { return }
        busy = true
        error = nil
        cancelTest()
        action = Task { [self] in
            do { try await work() }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
            await sync()
            busy = false
            action = nil
        }
    }

    private func sync() async {
        let state = await engine.state()
        if state.library.selected != library.selected || state.api !== api ||
           state.library.current?.updated != library.current?.updated {
            groupName = ""
            delays = [:]
            lastTraffic = nil
            rates = ("—", "—")
        }
        library = state.library
        version = state.version
        port = state.port
        system = state.system
        api = state.api
        if let api {
            do {
                let value = try await api.snapshot()
                snapshot = value
                connections = value.connections
                groupName = group?.name ?? ""
            } catch {
                snapshot = nil
                if self.error == nil { self.error = error.localizedDescription }
            }
        } else {
            connections = []
            snapshot = nil
        }
        if library.current == nil { page = 1 }
    }

    func start() { run { [self] in try await launchEngine(); page = 0 } }
    func stop() { run { [self] in try await engine.stop() } }
    func systemProxy(_ enabled: Bool) { run { [self] in try await engine.useSystem(enabled) } }
    func setMode(_ mode: String) {
        run { [self] in try await engine.mode(mode); groupName = "" }
    }
    func choose(_ name: String) {
        guard let group, group.selectable, let api else { return }
        run { try await api.select(group: group.name, node: name) }
    }
    func disconnect(_ id: String) {
        guard let api else { return }
        run { try await api.closeConnection(id: id) }
    }
    func options(start: Bool? = nil, system: Bool? = nil, update: Bool? = nil) {
        run { [self] in
            try await engine.options(start: start ?? library.autoStart, system: system ?? library.autoSystem,
                                     update: update ?? library.autoUpdate)
        }
    }
    var vergeDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("io.github.clash-verge-rev.clash-verge-rev", isDirectory: true)
    }
    func importVerge() { run { [self] in try await engine.importVerge(vergeDirectory) } }
    func importFile(_ url: URL) { run { [self] in try await engine.importFile(url) } }
    func subscribe(_ input: String, name: String) {
        run { [self] in try await engine.subscribe(input, name: name) }
    }
    func select(_ id: UUID) { run { [self] in try await engine.select(id) } }
    func remove(_ id: UUID) { run { [self] in try await engine.remove(id) } }
    func update(_ id: UUID) {
        run { [self] in try await engine.refresh(id); delays = [:] }
    }
    func saveRules(_ text: String) {
        let rules = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        run { [self] in try await engine.changeRules(rules) }
    }

    func test(fastest: Bool) {
        guard let api, let group, !busy, !testing else { return }
        let groups = Set(snapshot?.groups.map(\.name) ?? [])
        let reserved: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS"]
        let nodes = group.nodes.filter { !reserved.contains($0) && (!fastest || !groups.contains($0)) }
        guard !nodes.isEmpty else {
            error = "此组没有可直接测速的代理节点，请选择包含具体节点的分组。"
            return
        }
        error = nil
        testing = true
        speedTest = Task { [self] in
            do {
                let result = try await api.delays(nodes: nodes)
                try Task.checkCancellation()
                delays.merge(result) { _, new in new }
                guard let best = result.filter({ $0.value > 0 }).min(by: { $0.value < $1.value }) else {
                    throw ProxyProblem("没有可用的测速结果，已保留原节点。")
                }
                testing = false
                speedTest = nil
                if fastest, group.name == self.group?.name { choose(best.key) }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                testing = false
                speedTest = nil
            }
        }
    }

    func cancelTest() {
        speedTest?.cancel()
        speedTest = nil
        testing = false
    }

    // Active only while the proxy window is visible. Discard samples taken across restarts.
    func sample() async {
        guard let api, !busy else { return }
        guard let data = try? await api.traffic(), api === self.api, !busy else { return }
        connections = data.connections
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastTraffic, now > last.time {
            func rate(_ bytes: Int64) -> String {
                ByteCountFormatter.string(fromByteCount: Int64(Double(max(bytes, 0)) / (now - last.time)), countStyle: .file) + "/s"
            }
            rates = (rate(data.upload - last.up), rate(data.download - last.down))
        }
        lastTraffic = (now, data.upload, data.download)
    }

    func shutdown() async -> Bool {
        quitting = true
        cancelTest()
        action?.cancel()
        await action?.value
        do {
            try await engine.stop()
            updateTimer?.invalidate()
            return true
        } catch {
            self.error = error.localizedDescription
            quitting = false
            return false
        }
    }
}
