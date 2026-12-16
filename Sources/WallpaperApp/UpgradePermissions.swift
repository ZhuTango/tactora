import AppKit
import IOKit.hid
import ServiceManagement

/// Reconcile only services the user has enabled, before their controllers open XPC connections.
@MainActor
final class UpgradePermissions: NSObject {
    private var panel: NSPanel?
    private var rows = NSStackView()
    private var errors: [String: String] = [:]
    var openKeyboard: (() -> Void)?
    var openFans: (() -> Void)?
    var keyboardWanted: () -> Bool = { false }
    private let defaults = UserDefaults.standard
    private var english: Bool { AppLanguage.english }
    private func title(_ zh: String, _ en: String) -> String { english ? en : zh }

    func reconcile(label: String, service: SMAppService, wanted: Bool) async {
        guard wanted else { return }
        do {
            if service.status == .requiresApproval { return }
            if service.status == .enabled {
                let stale = await Task.detached(priority: .utility) {
                    FanLaunchDiagnostic.registrationIsBroken(label: label)
                }.value
                guard stale else { return }
                try await service.unregister()
            }
            // smd can reject registration briefly after unregister completes.
            for delay in [0, 1, 2, 4, 8, 15, 30] {
                if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
                if service.status == .requiresApproval { return }
                if service.status == .enabled { break }
                do { try service.register(); break }
                catch {
                    let error = error as NSError
                    guard delay != 30, error.code == 1,
                          error.domain == "SMAppServiceErrorDomain" || error.domain == NSPOSIXErrorDomain else { throw error }
                }
            }
        } catch { errors[label] = error.localizedDescription }
    }

    func finishedStartup() {
        let build = KeyboardHelperBridge.currentBuild
        let previous = defaults.string(forKey: "upgradePermissions.checkedBuild")
        defaults.set(build, forKey: "upgradePermissions.checkedBuild")
        if previous != build && !missingActions().isEmpty { show() }
    }

    private struct Permission {
        let name: String
        let action: () -> Void
    }
    private func missingActions() -> [Permission] {
        var result: [Permission] = []
        func privacy(_ name: String, _ pane: String, request: @escaping () -> Void) {
            result.append(Permission(name: name) {
                request()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
                    NSWorkspace.shared.open(url)
                }
            })
        }
        if (ToolFeature.windows.isEnabled() || (ToolFeature.clipboard.isEnabled() && defaults.bool(forKey: "clipboardDirectPaste"))) && !AXIsProcessTrusted() {
            privacy(title("辅助功能 · 窗口操作与直接粘贴", "Accessibility · window actions and direct paste"), "Privacy_Accessibility") {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            }
        }
        if (ToolFeature.screenshot.isEnabled() || ToolFeature.ocr.isEnabled()) && !CGPreflightScreenCaptureAccess() {
            privacy(title("屏幕录制 · 截图与识字", "Screen recording · screenshots and OCR"), "Privacy_ScreenCapture") {
                _ = CGRequestScreenCaptureAccess()
            }
        }
        if ToolFeature.keyboard.isEnabled() && IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            privacy(title("输入监控 · 键盘管理", "Input Monitoring · keyboard management"), "Privacy_ListenEvent") {
                _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            }
        }
        func helper(_ name: String, _ label: String, _ service: SMAppService, _ open: (() -> Void)?) {
            guard service.status != .enabled else { return }
            let pending = service.status == .requiresApproval
            let reason = pending ? title("等待系统批准", "Approval required") : errors[label] ?? title("需要登记", "Registration required")
            result.append(Permission(name: name + " · " + reason) {
                if pending { SMAppService.openSystemSettingsLoginItems() } else { open?() }
            })
        }
        if keyboardWanted() { helper(title("键盘助手", "Keyboard helper"), KeyboardHelperIdentity.label, KeyboardHelperBridge.service, openKeyboard) }
        if ToolFeature.fans.isEnabled() { helper(title("风扇助手", "Fan helper"), FanHelperIdentity.label, FanControlManager.service, openFans) }
        if SMAppService.mainApp.status == .requiresApproval {
            result.append(Permission(name: title("开机启动 · 等待系统批准", "Launch at login · approval required")) { SMAppService.openSystemSettingsLoginItems() })
        }
        return result
    }

    @objc func show() {
        if panel == nil {
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 210), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            rows.orientation = .vertical
            rows.alignment = .leading
            rows.spacing = 10
            rows.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
            window.contentView = rows
            window.center()
            panel = window
        }
        refresh()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private var displayed: [Permission] = []
    @objc private func refresh() {
        panel?.title = title("方寸 · 权限检查", "Tactora · Permissions")
        for row in rows.arrangedSubviews { rows.removeArrangedSubview(row); row.removeFromSuperview() }
        displayed = missingActions()
        let summary = displayed.isEmpty ? title("已启用功能所需的权限均已就绪。", "Permissions for enabled features are ready.") : title("以下项目需要确认。完成系统授权后可重新检查。", "Review these items, then check again after granting access.")
        rows.addArrangedSubview(NSTextField(labelWithString: summary))
        for (index, permission) in displayed.enumerated() {
            let button = NSButton(title: permission.name, target: self, action: #selector(handle(_:)))
            button.tag = index
            rows.addArrangedSubview(button)
        }
        rows.addArrangedSubview(NSButton(title: title("重新检查", "Check again"), target: self, action: #selector(refresh)))
        panel?.setContentSize(NSSize(width: max(500, rows.fittingSize.width), height: rows.fittingSize.height))
    }
    @objc private func handle(_ sender: NSButton) {
        if displayed.indices.contains(sender.tag) { displayed[sender.tag].action() }
    }
}
