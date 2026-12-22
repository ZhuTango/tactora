// Both bundles are on the same volume. Swap them in a single filesystem operation.
import AppKit
import Darwin

let installed = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let staged = URL(fileURLWithPath: CommandLine.arguments[2])
let running = NSWorkspace.shared.runningApplications.filter {
    $0.bundleURL?.standardizedFileURL == installed && !$0.isTerminated
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
// A bundle swap invalidates XPC signature checks against a still-running
// daemon. Let it restore automatic control and exit under its own idle policy.
func fanHelperPID() -> pid_t? {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    task.arguments = ["print", "system/local.tango.macbglive.fan-helper"]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return nil }
    let report = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    for line in report.split(separator: "\n") {
        let field = line.trimmingCharacters(in: .whitespaces)
        if field.hasPrefix("pid = "), let pid = pid_t(field.dropFirst(6)), pid > 1 { return pid }
    }
    return nil
}
func reopenIfNeeded() {
    guard !running.isEmpty else { return }
    let opener = Process()
    opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    opener.arguments = [installed.path]
    do { try opener.run() } catch { fail("请手动打开方寸。") }
    opener.waitUntilExit()
    guard opener.terminationStatus == 0 else { fail("请手动打开方寸。") }
}
for app in running {
    guard app.terminate() else { fail("请退出方寸后重试。") }
}
let deadline = Date().addingTimeInterval(12)
// NSRunningApplication can keep reporting a stale pid in a command-line
// run loop after the GUI exits. Confirm that the process still exists.
while running.contains(where: { kill($0.processIdentifier, 0) == 0 || errno != ESRCH }) {
    guard Date() < deadline else { fail("方寸尚未退出，请退出后重试。") }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if let pid = fanHelperPID() {
    print("等待风扇助手交还系统控制并退出，旧版助手可能需要约一分钟。")
    let limit = ProcessInfo.processInfo.systemUptime + 75
    while kill(pid, 0) == 0 || errno == EPERM {
        guard ProcessInfo.processInfo.systemUptime < limit else {
            reopenIfNeeded()
            fail("风扇助手尚未退出，已保留原版方寸。")
        }
        Thread.sleep(forTimeInterval: 0.5)
    }
}
guard renamex_np(installed.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
    let reason = String(cString: strerror(errno))
    reopenIfNeeded()
    fail("替换失败：" + reason)
}
let launchTime = Date()
reopenIfNeeded()

// Require a fresh, authenticated heartbeat from this installation, even on
// same-build swaps. Leave the installed app running if macOS needs approval.
let appID = "local.tango.macbglive"
if !running.isEmpty, CFPreferencesCopyAppValue("toolEnabled.fans" as CFString, appID as CFString) as? Bool == true {
    let timeout = ProcessInfo.processInfo.systemUptime + 45
    var confirmed = false
    repeat {
        CFPreferencesAppSynchronize(appID as CFString)
        if let session = CFPreferencesCopyAppValue("fans.confirmedSession" as CFString, appID as CFString) as? [String: Any],
           let date = session["date"] as? Date, date >= launchTime,
           let pid = session["pid"] as? Int32,
           let app = NSRunningApplication(processIdentifier: pid),
           app.bundleURL?.standardizedFileURL == installed, !app.isTerminated {
            confirmed = true
            break
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    } while ProcessInfo.processInfo.systemUptime < timeout
    guard confirmed else {
        fail("新版已安装，但尚未确认温控接管。请查看方寸「风扇温控」的状态与辅助服务授权。")
    }
    print("已收到新版风扇助手的有效心跳，温控已接管。")
}
