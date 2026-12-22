import AppKit
import Darwin

/// Runs from the private staging directory, independently of either app bundle.
/// The old app exits only after the new watchdog writers have been opened.
@MainActor
@main
struct TactoraUpdater {
    static func main() {
        guard CommandLine.arguments.count == 2, let id = UUID(uuidString: CommandLine.arguments[1]),
              let parent = NSRunningApplication(processIdentifier: getppid()),
              parent.bundleIdentifier == "local.tango.macbglive", let installed = parent.bundleURL else { exit(64) }
        let tx = UpdateTransaction(installed: installed, id: id)
        guard Bundle.main.executableURL?.resolvingSymlinksInPath().path ==
                tx.stage.appendingPathComponent("TactoraUpdater").resolvingSymlinksInPath().path,
              let plan = try? tx.plan() else { exit(65) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            let installer = Installer(tx: tx, plan: plan)
            do { try await installer.run(parent) }
            catch { try? tx.signal("error", error.localizedDescription); exit(1) }
            exit(0)
        }
        app.run()
    }
}

@MainActor
private final class Installer {
    let tx: UpdateTransaction
    let plan: UpdatePlan
    let panel = UpdatePanel()
    var keepAlive: [FileHandle] = []
    private var swapped = false

    init(tx: UpdateTransaction, plan: UpdatePlan) {
        self.tx = tx
        self.plan = plan
    }

    private func t(_ zh: String, _ en: String) -> String { plan.english ? en : zh }
    private func problem(_ text: String) -> Error {
        NSError(domain: "Tactora.Upgrade", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }
    private func releaseWriters() {
        keepAlive.forEach { try? $0.close() }
        keepAlive.removeAll()
    }
    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !done() {
            if ProcessInfo.processInfo.systemUptime >= deadline { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }

    func run(_ parent: NSRunningApplication) async throws {
        let lock = try tx.acquire()
        defer { try? lock.close(); releaseWriters() }
        let info = try Data(contentsOf: tx.installed.appendingPathComponent("Contents/Info.plist"))
        guard let original = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let oldBuild = original["CFBundleVersion"] as? String else { throw CocoaError(.fileReadCorruptFile) }
        let oldPID = parent.processIdentifier
        guard oldPID > 1 else { throw CocoaError(.executableNotLoadable) }
        keepAlive = try plan.lease?.hold() ?? []
        try tx.signal("ready")
        guard await wait(20, until: { kill(oldPID, 0) != 0 && errno == ESRCH }) else {
            throw problem(t("旧版未退出，已取消升级。", "Tactora did not quit. Update cancelled."))
        }

        let title = t("正在升级方寸…", "Updating Tactora…")
        panel.show(title, t("正在等待风扇助手交还系统控制，最长约 75 秒。", "Waiting up to 75 seconds for the fan helper to return control to macOS."))
        do {
            try await waitForFan()
            panel.show(title, t("正在复核签名并切换到新版。", "Verifying signatures and installing the update."))
            let transaction = tx, target = plan
            try await Task.detached {
                try UpdatePackage.validate(installed: transaction.installed, candidate: transaction.candidate,
                                           version: target.version, build: target.build)
            }.value
            try swap()
            panel.show(title, t("正在启动新版并确认代理状态。", "Reopening Tactora and checking the proxy."))
            let launched = Date()
            let app = try await openAndConfirm(build: String(plan.build))
            releaseWriters()
            try? lock.close()
            archivePrevious()
            if fansEnabled {
                panel.show(title, t("正在确认风扇温控已恢复。", "Checking fan control."))
                guard await wait(45, until: { self.fanConfirmed(app, since: launched) }) else {
                    warn(t("新版已安装，请在「风扇温控」中检查接管状态和后台项目授权。", "Update installed. Check fan control and background service permissions."))
                    return
                }
            }
            let label = "\(plan.version) (\(plan.build))"
            panel.finish(t("已升级到方寸 \(label)", "Tactora \(label) installed"),
                         plan.lease == nil ? t("方寸已重新打开。", "Tactora has reopened.") :
                         t("方寸已重新打开，继续使用原来的代理连接。", "Tactora has reconnected to the running proxy core."))
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        } catch {
            let reason = error.localizedDescription
            do {
                try? FileManager.default.removeItem(at: tx.stage.appendingPathComponent("launch"))
                if swapped {
                    // A failed adoption exits cooperatively. Never replace files under
                    // a live or hung app or forcibly terminate an authenticated daemon.
                    guard await wait(10, until: { self.running == nil }) else {
                        throw problem(t("新版仍在运行，无法安全回退。", "The new app is still running. Rollback is unsafe."))
                    }
                    try await waitForFan()
                    try swap()
                }
                _ = try await openAndConfirm(build: oldBuild)
                releaseWriters()
                try? lock.close()
                try? FileManager.default.removeItem(at: tx.stage)
                warn(t("已重新打开原版方寸。", "The previous version has reopened.") + "\n" + reason)
            } catch {
                releaseWriters()
                try? lock.close()
                warn(reason + "\n" + error.localizedDescription + "\n" + tx.stage.path)
            }
        }
    }

    private var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "local.tango.macbglive")
            .first { $0.bundleURL?.standardizedFileURL == tx.installed.standardizedFileURL &&
                (kill($0.processIdentifier, 0) == 0 || errno != ESRCH) }
    }

    private func swap() throws {
        guard running == nil, renamex_np(tx.installed.path, tx.candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw problem(t("无法在原位置替换方寸。", "Could not replace Tactora in place."))
        }
        swapped.toggle()
    }

    private func openAndConfirm(build: String) async throws -> NSRunningApplication {
        for name in ["accepted", "rejected"] { try? FileManager.default.removeItem(at: tx.stage.appendingPathComponent(name)) }
        try tx.signal("launch", build)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let app = try await NSWorkspace.shared.openApplication(at: tx.installed, configuration: config)
        let pid = String(app.processIdentifier)
        guard await wait(25, until: {
            app.isTerminated || self.tx.read("rejected") != nil || self.tx.read("accepted") == pid
        }), !app.isTerminated, tx.read("accepted") == pid else {
            throw problem(tx.read("rejected") ?? t("未收到方寸的启动确认。", "Tactora did not confirm startup."))
        }
        return app
    }

    private func archivePrevious() {
        // Keep one recovery copy outside Launch Services' normal .app scan.
        let files = FileManager.default
        let previous = tx.parent.appendingPathComponent(".tactora-previous", isDirectory: true)
        if files.fileExists(atPath: previous.path) {
            guard (try? previous.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  files.isExecutableFile(atPath: previous.appendingPathComponent("Contents/MacOS/Tactora").path)
            else { return }
            guard renamex_np(previous.path, tx.candidate.path, UInt32(RENAME_SWAP)) == 0 else { return }
        } else {
            do { try files.moveItem(at: tx.candidate, to: previous) } catch { return }
        }
        try? files.removeItem(at: tx.stage)
    }

    private func warn(_ message: String) {
        panel.hide()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("方寸升级", "Tactora Update")
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // Match the local installer: the old helper must release hardware before
    // the code signature at its registered path changes.
    private func waitForFan() async throws {
        let job = Process(), output = Pipe()
        job.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        job.arguments = ["print", "system/local.tango.macbglive.fan-helper"]
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        try job.run()
        let report = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        job.waitUntilExit()
        for line in report.split(separator: "\n") {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("pid = "), let pid = pid_t(field.dropFirst(6)), pid > 1 {
                guard await wait(75, until: { kill(pid, 0) != 0 && errno == ESRCH }) else {
                    throw problem(t("风扇助手尚未退出。", "The fan helper did not exit."))
                }
                break
            }
        }
    }

    private let appID = "local.tango.macbglive" as CFString
    private var fansEnabled: Bool {
        CFPreferencesCopyAppValue("toolEnabled.fans" as CFString, appID) as? Bool == true
    }
    private func fanConfirmed(_ app: NSRunningApplication, since start: Date) -> Bool {
        CFPreferencesAppSynchronize(appID)
        guard let data = CFPreferencesCopyAppValue("fans.confirmedSession" as CFString, appID) as? [String: Any],
              let date = data["date"] as? Date, date >= start,
              let pid = data["pid"] as? Int32 else { return false }
        return pid == app.processIdentifier && !app.isTerminated
    }
}
