import AppKit

@MainActor
final class OnlineUpdate {
    private var operation: Task<Void, Never>?
    private var panel: UpdatePanel?
    private var installer: Process?
    private(set) var handingOff = false
    private(set) var switching = false
    private let installed = Bundle.main.bundleURL
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    private var build: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    private func t(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

    // Only look for a prepared local package when opening the menu. Never make
    // a network request from a menu delegate or during a telemetry refresh.
    func configureMenuItem(_ item: NSMenuItem) {
        guard let offer = try? UpdateOffer.local(newerThan: version, build: build),
              let number = offer.build else { return }
        let next = "\(offer.version) (\(number))"
        item.title = t("立即升级到 \(next)", "Update Now to \(next)")
        item.toolTip = t("校验本机安装包并自动重启方寸，保留代理连接。", "Verify the local update and restart Tactora while keeping the proxy connected.")
        item.representedObject = offer
    }

    func check(proxy: ProxyModel, ready: UpdateOffer? = nil) {
        guard operation == nil, !switching else { return }
        operation = Task { [self] in
            defer { operation = nil; panel?.hide(); panel = nil }
            let status = UpdatePanel()
            panel = status
            status.onCancel = { [weak self] in self?.operation?.cancel() }
            NSApp.activate(ignoringOtherApps: true)
            do {
                if let ready {
                    try proxy.checkUpdateAvailability()
                    try await install(ready, proxy: proxy, status: status)
                    return
                }
                guard let offer = try await findOffer(status) else { return }
                try Task.checkCancellation()
                status.hide()
                try proxy.checkUpdateAvailability()
                let alert = NSAlert()
                let next = offer.version + (offer.build.map { " (\($0))" } ?? "")
                alert.messageText = t("升级到方寸 \(next)", "Update Tactora to \(next)")
                let source = offer.archive.isFileURL
                    ? t("本机安装包已就绪。", "The local package is ready.")
                    : t("方寸将自动下载并校验安装包。", "Tactora will download and verify the package.")
                alert.informativeText = t("当前版本 \(version) (\(build))。", "Current version \(version) (\(build)). ") +
                    source + t("\n\n方寸会自动重启。正在运行的代理内核会继续处理连接。", "\n\nTactora will reopen automatically. The running proxy core will keep handling connections.")
                alert.addButton(withTitle: t("立即升级", "Update Now"))
                let later = alert.addButton(withTitle: t("稍后", "Later"))
                later.keyEquivalent = "\u{1b}"
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try await install(offer, proxy: proxy, status: status)
            } catch {
                if Task.isCancelled { return }
                status.hide()
                show(t("升级未完成", "Update not completed"), error.localizedDescription)
            }
        }
    }

    private func findOffer(_ status: UpdatePanel) async throws -> UpdateOffer? {
        // Developer builds can be installed offline without publishing a release.
        if let local = try UpdateOffer.local(newerThan: version, build: build) { return local }
        status.show(t("正在检查更新…", "Checking for updates…"),
                    t("正在连接 GitHub Releases。", "Connecting to GitHub Releases."), cancel: t("取消", "Cancel"))
        let release = try await OnlineRelease.latest()
        try Task.checkCancellation()
        status.hide()
        guard try release.isNewer(than: version) else {
            show(t("无需更新", "You’re up to date"),
                 t("当前版本 \(version) (\(build))，最新公开版本 \(release.version)。",
                   "Installed \(version) (\(build)). Latest public release \(release.version)."))
            return nil
        }
        guard let offer = try release.offer() else {
            show(t("没有适合本机的安装包", "No compatible package"),
                 t("版本 \(release.version) 暂未提供本机架构的安装包。", "Release \(release.version) does not include a package for this Mac."))
            return nil
        }
        return offer
    }

    private func install(_ offer: UpdateOffer, proxy: ProxyModel, status: UpdatePanel) async throws {
        let transaction = UpdateTransaction(installed: installed, id: UUID())
        try FileManager.default.createDirectory(at: transaction.stage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if !handingOff { try? FileManager.default.removeItem(at: transaction.stage) }
        }
        let archive: URL
        if offer.archive.isFileURL {
            archive = offer.archive
        } else {
            status.show(t("正在下载方寸 \(offer.version)…", "Downloading Tactora \(offer.version)…"),
                        t("下载期间可以继续使用方寸。", "You can keep using Tactora during the download."), cancel: t("取消", "Cancel"))
            let download = UpdateDownload { [weak status] amount, total in
                Task { @MainActor in status?.downloaded(amount, of: total) }
            }
            archive = try await download.fetch(offer.archive)
        }
        let targetBuild: Int
        do {
            defer { if !offer.archive.isFileURL { try? FileManager.default.removeItem(at: archive) } }
            try Task.checkCancellation()
            status.show(t("正在准备升级…", "Preparing update…"),
                        t("正在核对安装包、版本和签名。", "Checking the package, version and code signatures."), cancel: t("取消", "Cancel"))
            targetBuild = try await Task.detached(priority: .userInitiated) {
                let app = try UpdatePackage.prepare(archive: archive, sha256: offer.sha256, installed: transaction.installed,
                                                stage: transaction.stage, version: offer.version, build: offer.build)
                guard let number = Bundle(url: app)?.infoDictionary?["CFBundleVersion"] as? String,
                      let value = Int(number) else { throw CocoaError(.fileReadCorruptFile) }
                return value
            }.value
        }
        try Task.checkCancellation()
        status.show(t("正在准备重启…", "Preparing to restart…"),
                    t("正在确认代理连接可以交给升级助手。", "Checking that the installer can keep your proxy connected."))
        switching = true
        do {
            let lease = try await proxy.prepareForUpdate()
            let plan = UpdatePlan(version: offer.version, build: targetBuild, lease: lease, english: AppLanguage.english)
            try JSONEncoder().encode(plan).write(to: transaction.planFile, options: .atomic)
            let job = Process()
            let helper = transaction.stage.appendingPathComponent("TactoraUpdater")
            try FileManager.default.copyItem(at: installed.appendingPathComponent("Contents/MacOS/TactoraUpdater"), to: helper)
            job.executableURL = helper
            job.arguments = [transaction.id.uuidString]
            job.standardInput = FileHandle.nullDevice
            job.standardOutput = FileHandle.nullDevice
            job.standardError = FileHandle.nullDevice
            try job.run()
            installer = job
            let limit = ProcessInfo.processInfo.systemUptime + 30
            while job.isRunning, ProcessInfo.processInfo.systemUptime < limit {
                if transaction.read("ready") != nil {
                    handingOff = true
                    status.hide()
                    NSApp.terminate(nil)
                    return
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let message = transaction.read("error") ?? t("升级助手未就绪。方寸仍在运行，请稍后重试。", "Installer unavailable. Tactora is still running. Try again later.")
            throw NSError(domain: "Tactora.Upgrade", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        } catch {
            proxy.cancelUpdate()
            switching = false
            installer = nil
            throw error
        }
    }

    func launchProxy(_ proxy: ProxyModel, transaction: UpdateTransaction?, lease: ProxyUpdateLease?) {
        proxy.launch(resuming: lease, fromUpdate: transaction != nil)
        guard let transaction else { return }
        switching = true
        Task {
            do {
                try await proxy.waitForUpdateResume()
                try transaction.signal("accepted", String(getpid()))
                switching = false
            } catch {
                try? transaction.signal("rejected", error.localizedDescription)
                // The installer still owns the original pipes and will reopen the old app.
                handingOff = true
                NSApp.terminate(nil)
            }
        }
    }

    private func show(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
