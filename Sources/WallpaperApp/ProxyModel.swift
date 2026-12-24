import AppKit
import Combine
import SwiftUI
import SystemConfiguration

@MainActor
final class ProxyModel: ObservableObject {
    let engine: ProxyEngine
    private(set) var api: ProxyAPI?
    let activity = ProxyActivity()
    let tun: ProxyTunController
    private let defaults: UserDefaults
    private var subscriptions = Set<AnyCancellable>()
    private var action: Task<Void, Never>?
    private var speedTest: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private var updateTimer: Timer?
    private var quitting = false
    private var updating = false
    private var updateResume: ProxyUpdateLease?
    private var lastSnapshot: Date = .distantPast
    private var windowVisible = false
    private var quickVisible = false
    private var sampling = false
    private var generation = 0
    private var initializeGroups = true
    @Published private(set) var library = ProxyLibrary()
    @Published private(set) var version = ""
    @Published private(set) var port = 0
    @Published private(set) var system = false
    @Published private(set) var systemActive = false
    @Published private(set) var anotherProxy = false
    @Published private(set) var snapshot: ProxySnapshot? {
        didSet { statusNode = snapshot.flatMap(Self.statusNode(in:)) }
    }
    private(set) var statusNode: String?
    @Published private(set) var connections: [ProxyConnection] = []
    @Published var connectionQuery = ""
    @Published private(set) var rates = (up: "—", down: "—")
    @Published private(set) var usage: ProxyUsage
    @Published private(set) var delays: [String: Int] = [:]
    @Published private(set) var testing = false
    @Published private(set) var testProgress = (done: 0, total: 0)
    @Published private(set) var testingNodes: Set<String> = []
    @Published private(set) var busy = false
    @Published private(set) var stale = false
    @Published var error: String?
    @Published var groupName = ""
    @Published var page: Int {
        didSet { if page != oldValue { defaults.set(page, forKey: "proxy.lastPage") } }
    }
    @Published var collectTotals: Bool {
        didSet { defaults.set(collectTotals, forKey: "proxy.collectTotals") }
    }
    @Published var tableLayout: Bool {
        didSet { defaults.set(tableLayout, forKey: "proxy.tableLayout") }
    }
    @Published var showStatus: Bool {
        didSet { defaults.set(showStatus, forKey: "proxy.status") }
    }
    @Published var showStatusNode: Bool {
        didSet { defaults.set(showStatusNode, forKey: "proxy.statusNode") }
    }
    @Published var showStatusRate: Bool {
        didSet { defaults.set(showStatusRate, forKey: "proxy.statusRate") }
    }
    @Published var restoreTun: Bool {
        didSet { defaults.set(restoreTun, forKey: "proxy.restoreTun") }
    }
    @Published var collapsed: Set<String> = [] {
        didSet { saveNames(collapsed, forKey: "collapsed") }
    }
    @Published var favorites: Set<String> = [] {
        didSet { saveNames(favorites, forKey: "favorites") }
    }

    init(engine: ProxyEngine? = nil, defaults: UserDefaults = .standard) {
        self.engine = engine ?? ProxyEngine(directory: ProxyUpdateLease.directory,
                                             binaries: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS"))
        self.defaults = defaults
        tun = ProxyTunController(defaults: defaults)
        usage = ProxyUsage(defaults: defaults)
        let last = defaults.object(forKey: "proxy.lastPage") as? Int ?? 5
        page = (0...9).contains(last) ? last : 5
        collectTotals = defaults.object(forKey: "proxy.collectTotals") as? Bool ?? true
        tableLayout = defaults.bool(forKey: "proxy.tableLayout")
        showStatus = defaults.object(forKey: "proxy.status") as? Bool ?? true
        showStatusRate = defaults.object(forKey: "proxy.statusRate") as? Bool ?? true
        showStatusNode = defaults.object(forKey: "proxy.statusNode") as? Bool ?? true
        restoreTun = defaults.bool(forKey: "proxy.restoreTun")
        tun.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
    }

    var running: Bool { api != nil }
    var group: ProxyGroup? {
        guard let snapshot else { return nil }
        if !groupName.isEmpty, let exact = snapshot.groups.first(where: { $0.name == groupName }) { return exact }
        if library.mode == "rule", let target = snapshot.matchTarget,
           let primary = snapshot.groups.first(where: { $0.name == target }) { return primary }
        return snapshot.groups.first
    }
    var effectiveNode: String? {
        if library.mode == "direct" { return running ? "DIRECT" : nil }
        guard let snapshot else { return nil }
        return Self.resolve(library.mode == "global" ? "GLOBAL" : group?.name ?? "", in: snapshot)
    }

    // Browsing a different group should not change the default route in the menu bar.
    static func statusNode(in snapshot: ProxySnapshot) -> String? {
        switch snapshot.mode {
        case "direct": return "DIRECT"
        case "global": return resolve("GLOBAL", in: snapshot)
        default:
            let target = snapshot.matchTarget ?? snapshot.groups.first { $0.name != "GLOBAL" }?.name
            return target.flatMap { resolve($0, in: snapshot) }
        }
    }

    private static func resolve(_ target: String, in snapshot: ProxySnapshot) -> String? {
        var name = target
        var seen = Set<String>()
        while let group = snapshot.groups.first(where: { $0.name == name }) {
            guard seen.insert(name).inserted else { return nil }
            name = group.selected
        }
        return name.isEmpty || name == "GLOBAL" ? nil : name
    }
    var menuTitle: String {
        let name = AppLanguage.english ? "Network Proxy" : "网络代理"
        if system && !systemActive { return name + (AppLanguage.english ? " · Check Settings…" : " · 待检查…") }
        if systemActive || tun.enabled { return name + (AppLanguage.english ? " · On…" : " · 已开启…") }
        if running { return name + " · \(port)…" }
        return name + "…"
    }

    func checkUpdateAvailability() throws {
        guard !tun.requiresContinuousSession else {
            throw ProxyProblem(AppLanguage.english
                ? "TUN cannot stay connected during an update. Try again when TUN is off."
                : "TUN 暂不支持持续连接升级。请在不使用 TUN 时重试。")
        }
        guard !busy, !quitting else {
            throw ProxyProblem(AppLanguage.english ? "The proxy is busy. Please try again." : "代理正在处理其他操作，请稍后重试。")
        }
    }

    func prepareForUpdate() async throws -> ProxyUpdateLease? {
        try checkUpdateAvailability()
        updating = true
        busy = true
        generation += 1
        cancelTest()
        usage.flush()
        do { return try await engine.updateLease() }
        catch { cancelUpdate(); throw error }
    }

    func cancelUpdate() {
        guard updating else { return }
        updating = false
        busy = false
    }

    func waitForUpdateResume() async throws {
        await action?.value
        guard let lease = updateResume else { return }
        guard running, try await engine.updateLease() == lease else {
            throw ProxyProblem(error ?? (AppLanguage.english ? "Could not reconnect to the proxy." : "无法接管正在运行的代理。"))
        }
        updateResume = nil
    }

    // Retry from normal polling, leaving the controls usable while Wi-Fi connects.
    private var systemRetry = ProxyStartupRetry()
    private var waitingForApproval = false

    func installRoutingService() {
        run { [self] in
            try ProxyRouting.register(explicit: true)
            if running && library.autoStart && library.autoSystem && !system {
                try await restoreSystemProxy()
            }
        }
    }

    private func restoreSystemProxy() async throws {
        do {
            try ProxyRouting.register()
            waitingForApproval = false
            try await engine.useSystem(true)
            systemRetry.connected()
        } catch {
            waitingForApproval = error as? ProxySystemError == .approval
            systemRetry.failed(error)
            throw error
        }
    }

    func launch(resuming lease: ProxyUpdateLease? = nil, fromUpdate: Bool = false) {
        updateResume = lease
        run { [self] in
            if let lease {
                try await engine.resume(lease, onExit: exitHandler())
                return
            }
            try await engine.load()
            // A manually stopped core stays off even when auto-start is configured.
            guard !fromUpdate else { return }
            let saved = await engine.library
            if saved.autoStart, saved.current != nil {
                try await launchEngine()
                var systemFailure: Error?
                if saved.autoSystem {
                    do { try await restoreSystemProxy() }
                    catch { systemFailure = error }
                }
                if restoreTun && tun.serviceReady {
                    let state = await engine.state()
                    try await tun.setEnabled(true, port: state.port, api: state.api)
                }
                if let systemFailure { throw systemFailure }
                if restoreTun && !tun.serviceReady { throw ProxyTunError.permission }
            }
        }
        Task { [weak self] in
            await self?.action?.value
            if !fromUpdate && lease == nil && self?.error == nil { self?.checkSubscriptions() }
            // Do not interrupt an upgrade to obtain approval. A live legacy
            // guard remains responsible for its own settings until released.
            if lease?.guardProcess != nil, Bundle.main.bundleIdentifier == ProxyTunIdentity.app {
                try? ProxyRouting.register()
            }
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSubscriptions() }
        }
    }

    func checkSubscriptions() {
        guard !busy, !testing, library.autoUpdate else { return }
        let ids = library.entries.filter { $0.isDue() }.map(\.id)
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

    private var launchID = UUID()

    private func launchEngine() async throws {
        try await engine.start(onExit: exitHandler())
    }

    private func exitHandler() -> @Sendable () -> Void {
        let id = UUID()
        launchID = id
        return { [weak self] in
            Task { @MainActor in if self?.launchID == id { await self?.handleExit() } }
        }
    }

    private func handleExit() async {
        guard !quitting else { return }
        if running { tun.stop() }
        do { try await engine.restoreAfterCrash() }
        catch { self.error = error.localizedDescription }
        if let action { await action.value }
        guard !quitting else { return }
        do {
            if try await engine.reapIfNeeded() {
                cancelTest()
                await sync()
                error = AppLanguage.english ? "The proxy core quit unexpectedly. System proxy released." : "代理内核意外退出，已释放系统代理。"
            }
        } catch {
            self.error = error.localizedDescription
            await sync()
        }
    }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        run(confirming: nil, work)
    }

    private func run(confirming selection: (group: String, node: String)?,
                     _ work: @escaping @MainActor () async throws -> Void) {
        guard !quitting, !busy else { return }
        busy = true
        error = nil
        generation += 1
        cancelTest()
        action = Task { [self] in
            var succeeded = false
            do {
                try await work()
                succeeded = true
            }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
            await sync()
            // Reuse the post-operation snapshot. A successful PUT alone does
            // not prove that the requested selector now points at this node.
            if succeeded, let selection, !quitting, !Task.isCancelled, error == nil, let snapshot,
               snapshot.groups.first(where: { $0.name == selection.group })?.selected != selection.node {
                error = AppLanguage.english
                    ? "The core did not apply the selected node. The current selection has been refreshed."
                    : "代理内核未应用所选节点，已刷新当前选择。"
            }
            busy = false
            action = nil
        }
    }

    private func saveNames(_ names: Set<String>, forKey key: String) {
        if let id = library.selected {
            defaults.set(Array(names), forKey: "proxy.\(key).\(id.uuidString)")
        }
    }

    private func sync() async {
        let state = await engine.state()
        let changed = state.library.selected != library.selected
        let newProcess = state.api !== api
        if changed || newProcess || state.library.current?.updated != library.current?.updated {
            groupName = ""
            delays = [:]
        }
        if newProcess {
            if state.api == nil { systemRetry = ProxyStartupRetry(); tun.stop() }
            polling?.cancel()
            polling = nil
            usage.stop()
            rates = ("—", "—")
        }
        if !newProcess, tun.enabled, state.library.current?.dns != library.current?.dns {
            do { try await tun.reloadProfile() }
            catch { self.error = error.localizedDescription }
        }
        library = state.library
        if changed, let id = library.selected {
            initializeGroups = defaults.object(forKey: "proxy.collapsed.\(id.uuidString)") == nil
            favorites = Set(defaults.stringArray(forKey: "proxy.favorites.\(id.uuidString)") ?? [])
            collapsed = Set(defaults.stringArray(forKey: "proxy.collapsed.\(id.uuidString)") ?? [])
        }
        version = state.version
        port = state.port
        system = state.system
        api = state.api
        reflectSystem()
        if let api {
            do {
                apply(try await api.snapshot())
            } catch {
                snapshot = nil
                stale = true
                if self.error == nil { self.error = error.localizedDescription }
            }
            if polling == nil {
                polling = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let seconds = self?.sampleInterval else { return }
                        do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
                        await self?.sample()
                    }
                }
            }
        } else {
            stale = false
            connections = []
            snapshot = nil
            activity.update(api: nil, connections: [])
        }
        if library.current == nil && (changed || generation == 1) { page = 1 }
    }

    private func apply(_ value: ProxySnapshot) {
        snapshot = value
        groupName = group?.name ?? ""
        if initializeGroups, !value.groups.isEmpty {
            collapsed = Set(value.groups.map(\.name)).subtracting([groupName])
            initializeGroups = false
        }
        delays.merge(value.nodeDelays) { existing, _ in existing }
        lastSnapshot = Date()
        acceptTraffic(value.upload, value.download, value.connections)
    }

    private func acceptTraffic(_ up: Int64, _ down: Int64, _ list: [ProxyConnection]) {
        connections = list
        activity.update(api: api, connections: list)
        usage.record(upload: up, download: down, save: collectTotals)
        if let sample = usage.recent.last {
            rates = (ProxyUsage.format(sample.up, speed: true), ProxyUsage.format(sample.down, speed: true))
        } else { rates = ("—", "—") }
        stale = false
    }

    func reflectSystem() {
        let current = SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:]
        let active = ["HTTP", "HTTPS", "SOCKS"].filter { current[$0 + "Enable"] as? Int == 1 }
        let match = running && system && active.count == 3 && active.allSatisfy {
            current[$0 + "Proxy"] as? String == "127.0.0.1" && current[$0 + "Port"] as? Int == port
        }
        if systemActive != match { systemActive = match }
        let conflict = !match && (!active.isEmpty || current["ProxyAutoConfigEnable"] as? Int == 1 ||
                                  current["ProxyAutoDiscoveryEnable"] as? Int == 1)
        if anotherProxy != conflict { anotherProxy = conflict }
    }

    func toggleFavorite(_ name: String) {
        if favorites.contains(name) { favorites.remove(name) } else { favorites.insert(name) }
    }

    func clearHistory() { usage.clear() }
    func start() { run { [self] in try await launchEngine(); if page == 1 { page = 5 } } }
    func stop() {
        run { [self] in
            systemRetry = ProxyStartupRetry()
            waitingForApproval = false
            tun.stop()
            try await engine.stop()
            // Explicit stop is different from releasing ownership during logout.
            if library.autoStart {
                restoreTun = false
                try await engine.options(start: true, system: false, update: library.autoUpdate)
            }
        }
    }
    func systemProxy(_ enabled: Bool) {
        run { [self] in
            if enabled && !running { try await launchEngine() }
            systemRetry = ProxyStartupRetry()
            waitingForApproval = false
            if enabled { try ProxyRouting.register(explicit: true) }
            try await engine.useSystem(enabled)
            if library.autoStart { try await engine.options(start: true, system: enabled, update: library.autoUpdate) }
        }
    }
    func setTun(_ enabled: Bool) {
        run { [self] in
            if enabled && !running { try await launchEngine() }
            let state = await engine.state()
            try await tun.setEnabled(enabled, port: state.port, api: state.api)
            if library.autoStart { restoreTun = enabled }
        }
    }
    func setMode(_ mode: String) {
        run { [self] in
            try await engine.mode(mode)
            groupName = ""
            if mode == "global" { collapsed.remove("GLOBAL") }
        }
    }
    func choose(_ name: String, in target: ProxyGroup? = nil, preserveGroup: Bool = false) {
        guard !quitting, !busy, let target = target ?? group,
              target.selectable, target.nodes.contains(name), let api else { return }
        if !preserveGroup { groupName = target.name }
        run(confirming: (target.name, name)) { try await api.select(group: target.name, node: name) }
    }
    func disconnect(_ id: String) {
        guard let api else { return }
        run { try await api.closeConnection(id: id) }
    }
    func options(start: Bool? = nil, system: Bool? = nil, update: Bool? = nil) {
        run { [self] in
            let restoreSystem = system ?? (start == true ? self.system : library.autoSystem)
            try await engine.options(start: start ?? library.autoStart, system: restoreSystem, update: update ?? library.autoUpdate)
            if start == false || !restoreSystem {
                systemRetry = ProxyStartupRetry()
                waitingForApproval = false
            }
            if start == true { restoreTun = tun.enabled }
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
    func remove(_ id: UUID) {
        run { [self] in
            try await engine.remove(id)
            for key in ["favorites", "collapsed"] { defaults.removeObject(forKey: "proxy.\(key).\(id.uuidString)") }
        }
    }
    func update(_ id: UUID) {
        run { [self] in try await engine.refresh(id); delays = [:] }
    }
    func saveRules(_ text: String) {
        let rules = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        run { [self] in try await engine.changeRules(rules) }
    }

    static let reserved: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS"]
    func test(fastest: Bool, in target: ProxyGroup? = nil) {
        guard let group = target ?? group else { return }
        let groups = Set(snapshot?.groups.map(\.name) ?? [])
        test(nodes: group.nodes.filter { !fastest || !groups.contains($0) }, selectBest: fastest ? group : nil)
    }

    func testAll() {
        let groups = Set(snapshot?.groups.map(\.name) ?? [])
        test(nodes: (snapshot?.groups ?? []).flatMap(\.nodes).filter { !groups.contains($0) })
    }

    func test(nodes: [String], selectBest: ProxyGroup? = nil) {
        guard let api, !busy, !testing else { return }
        var seen = Set<String>()
        let ordered = nodes.filter { !Self.reserved.contains($0) && seen.insert($0).inserted }
        guard !ordered.isEmpty else {
            error = AppLanguage.english ? "This group contains no individual proxies." : "此组没有可直接测速的代理节点，请选择包含具体节点的分组。"
            return
        }
        error = nil
        testing = true
        testProgress = (0, ordered.count)
        testingNodes = Set(ordered)
        speedTest = Task { [self] in
            do {
                var result: [String: Int] = [:]
                for offset in stride(from: 0, to: ordered.count, by: 4) {
                    let part = Array(ordered[offset..<min(offset + 4, ordered.count)])
                    let samples = try await api.delays(nodes: part)
                    try Task.checkCancellation()
                    result.merge(samples) { _, new in new }
                    delays.merge(samples) { _, new in new }
                    testingNodes.subtract(part)
                    testProgress = (result.count, ordered.count)
                }
                guard let best = result.filter({ $0.value > 0 }).min(by: { $0.value < $1.value }) else {
                    throw ProxyProblem(AppLanguage.english ? "No responsive nodes. Selection unchanged." : "没有可用的测速结果，已保留原节点。")
                }
                cancelTest()
                if let selectBest { choose(best.key, in: selectBest) }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                cancelTest()
            }
        }
    }

    func cancelTest() {
        speedTest?.cancel()
        speedTest = nil
        testingNodes = []
        testing = false
    }

    private var sampleInterval: UInt64 { windowVisible || quickVisible || (showStatus && showStatusRate) ? 1 : 5 }
    func visible(_ visible: Bool, quick: Bool = false) {
        if quick { quickVisible = visible } else { windowVisible = visible }
        if visible {
            reflectSystem()
            Task { await sample() }
        } else if !quick { usage.flush() }
    }

    func sample() async {
        guard let api, !busy, !sampling, !quitting else { return }
        reflectSystem()
        if system, library.autoStart, library.autoSystem,
           systemRetry.needsRepair(active: systemActive, conflict: anotherProxy) {
            run { [self] in
                try await engine.useSystem(false)
                try Task.checkCancellation()
                try await restoreSystemProxy()
                systemRetry = ProxyStartupRetry()
            }
            return
        }
        if systemRetry.ready || (waitingForApproval && ProxyRouting.ready), library.autoStart, library.autoSystem, !system {
            run { [self] in try await restoreSystemProxy() }
            return
        }
        let current = generation
        sampling = true
        defer { sampling = false }
        do {
            let needsNodes = windowVisible || quickVisible || (showStatus && showStatusNode)
            if needsNodes && (snapshot == nil || lastSnapshot.timeIntervalSinceNow < -30) {
                let value = try await api.snapshot()
                guard current == generation, !Task.isCancelled else { return }
                apply(value)
            } else {
                let data = try await api.traffic()
                guard current == generation, !Task.isCancelled else { return }
                acceptTraffic(data.upload, data.download, data.connections)
            }
        } catch {
            if current == generation && !Task.isCancelled { stale = true; rates = ("—", "—") }
        }
    }

    func shutdown() async -> Bool {
        quitting = true
        cancelTest()
        action?.cancel()
        await action?.value
        tun.stop()
        usage.flush()
        do {
            try await engine.stop()
            polling?.cancel()
            activity.shutdown()
            updateTimer?.invalidate()
            return true
        } catch {
            self.error = error.localizedDescription
            quitting = false
            return false
        }
    }
}
