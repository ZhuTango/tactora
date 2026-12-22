import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var controller: WallpaperController!
    private var statusItem: NSStatusItem!
    private let mainButton = StatusSegment()
    private let fanButton = StatusSegment()
    private let proxyButton = StatusSegment()
    private var segments: [StatusSegment] {
        [mainButton, calendarTool.statusButton, fanButton, activityWindow.statusButton, proxyButton]
    }

    private func layoutStatus() {
        guard let host = statusItem?.button else { return }
        let width = segments.reduce(CGFloat.zero) { $0 + $1.segmentWidth }
        if statusItem.length != width { statusItem.length = width }
        let visible = segments.filter { !$0.isHidden }
        var x: CGFloat = 0
        for segment in visible {
            segment.frame = NSRect(x: x, y: 0, width: segment.segmentWidth, height: 22)
            x += segment.segmentWidth
        }
        let image = NSImage(size: NSSize(width: width, height: 22))
        image.lockFocus()
        visible.forEach { $0.draw() }
        image.unlockFocus()
        image.isTemplate = true
        host.image = image
        host.setAccessibilityExpanded(visible.contains { $0.expanded })
        host.toolTip = visible.map(\.toolTip).joined(separator: "\n")
        host.setAccessibilityLabel(visible.map { String($0.toolTip.prefix { !$0.isNewline }) }.joined(separator: " · "))
    }

    @objc private func clickStatus() {
        guard let host = statusItem.button else { return }
        // macOS may synthesize a status-item action at the center of the
        // entire button. Resolve the pointer in screen coordinates instead.
        guard let window = host.window else { return }
        let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
        let x = NSEvent.mouseLocation.x - bounds.midX + statusItem.length / 2
        let segment = segments.first { !$0.isHidden && x < $0.frame.maxX } ?? mainButton
        if segment !== calendarTool.statusButton { calendarTool.closeCalendar() }
        if segment !== activityWindow.statusButton { activityWindow.closeQuickPanel() }
        if segment !== proxyButton { proxyStatus?.closePanel() }
        segment.click()
    }

    private func openMainMenu() {
        guard let host = statusItem.button else { return }
        mainButton.expanded = true
        defer { mainButton.expanded = false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: host.isFlipped ? host.bounds.height : 0), in: host)
    }

    private var fanStatusTitle: String?
    private let menu = ToolStatusMenu()
    private let backgroundMenu = NSMenu()
    private var clipboard: ClipboardStore!
    private var clipboardWindow: ClipboardWindow?
    private var clipboardSettings: ClipboardSettingsWindow?
    private let clipboardShortcut = GlobalClipboardShortcut()
    private var shortcutRegistered = false
    private var appSwitcher: AppSwitcher!
    private let windowManager = WindowManager()
    private let lidDisplaySleep = LidDisplaySleep()
    private let keepAwake = KeepAwake()
    private let onlineUpdate = OnlineUpdate()
    var upgrade: (transaction: UpdateTransaction, plan: UpdatePlan)?
    private let permissions = UpgradePermissions()
    private let keyboardManager = KeyboardManager()
    private let calendarTool = CalendarTool()
    private let activityWindow = ActivityWindow()
    private let proxy = ProxyModel()
    private var proxyWindow: ProxyWindow?
    private var proxyStatus: ProxyStatusController?
    @objc private func showProxy() {
        if proxyWindow == nil { proxyWindow = ProxyWindow(model: proxy) }
        proxyWindow?.present()
    }
    @objc private func showActivity() { activityWindow.present() }
    private let fanControl = FanControlManager()
    private var ocr: OCRManager!
    private let screenshots = ScreenshotManager()
    private var textWindow: TextProcessingWindow?
    private let textShortcut = TextToolsShortcut()
    private let monitorShortcut = QuickActionsShortcut(purpose: .activity)
    private let quickShortcut = QuickActionsShortcut()
    private let installedApps = InstalledAppIndex()
    private var quickWindow: QuickActionsWindow?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var selections: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]
    private var refreshTask: Task<Void, Never>?
    private var pendingOpenURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
               $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
           }) { NSApp.terminate(nil); return }
        controller = WallpaperController(automaticallyPauseWhenOccluded:
            UserDefaults.standard.object(forKey: "pauseWhenCovered") as? Bool ?? true, legacyDefaults: .standard)
        NSApp.applicationIconImage = ToolIcon.appImage(size: 256)
        keepAwake.onChange = { [weak self] in self?.updateMenu() }
        permissions.openKeyboard = { [weak self] in self?.showKeyboardSettings() }
        permissions.openFans = { [weak self] in self?.showFanSettings() }
        permissions.keyboardWanted = { [weak self] in
            ToolFeature.keyboard.isEnabled() && (UserDefaults.standard.object(forKey: KeyboardHelperBridge.registrationKey) != nil ||
                self?.keyboardManager.controller.profiles.contains(where: { $0.disableBuiltIn }) == true)
        }
        activityWindow.fanReading = { [weak self] in
            guard let fan = self?.fanControl, let snapshot = fan.snapshot,
                  let time = fan.history.last?.time, abs(time.timeIntervalSinceNow) < 6 else { return nil }
            return ActivityThermals(temperature: snapshot.maximumTemperature,
                                    rpm: snapshot.fans.sorted { $0.id < $1.id }.map { Int($0.actual.rounded()) },
                                    controlled: fan.active)
        }
        activityWindow.showProxy = { [weak self] in self?.showProxy() }
        activityWindow.showProxyTraffic = { [weak self] name in
            self?.proxy.connectionQuery = "app:" + name
            self?.proxy.page = ProxyPage.traffic.rawValue
            self?.showProxy()
        }
        activityWindow.showFans = { [weak self] in self?.showFanSettings() }
        activityWindow.showAwake = { [weak self] in self?.showClipboardSettings(); self?.clipboardSettings?.selectSection("awake") }
        activityWindow.configurePanel { [weak self] in self?.monitorShortcut.shortcut?.label }
        activityWindow.start()
        proxyStatus = ProxyStatusController(model: proxy, button: proxyButton) { [weak self] in self?.showProxy() }
        onlineUpdate.launchProxy(proxy, transaction: upgrade?.transaction, lease: upgrade?.plan.lease)
        fanControl.onTelemetryChange = { [weak self] in self?.updateFanMenuReading() }
        fanControl.onDisplayChange = { [weak self] in self?.updateMenu(); self?.updateFanMenuReading() }
        Task {
            async let keyboard: Void = self.startKeyboardAfterUpgrade()
            async let fans: Void = self.startFansAfterUpgrade()
            _ = await (keyboard, fans)
            self.permissions.finishedStartup()
        }
        updateFanMenuReading()
        calendarTool.onSettings = { [weak self] in self?.showClipboardSettings(); self?.clipboardSettings?.selectSection("calendar") }
        calendarTool.refresh()
        lidDisplaySleep.refresh()
        clipboard = ClipboardStore()
        clipboard.onChange = { [weak self] in self?.clipboardWindow?.refresh(); self?.clipboardSettings?.refresh(); self?.updateMenu() }
        clipboard.setSuspended(!ToolFeature.clipboard.isEnabled())
        clipboard.start()
        clipboardShortcut.action = { [weak self] in self?.showClipboard() }
        shortcutRegistered = ToolFeature.clipboard.isEnabled() && clipboardShortcut.register()
        appSwitcher = AppSwitcher(start: ToolFeature.apps.isEnabled())
        appSwitcher.conflicts = { [weak self] in self?.monitorShortcut.contains($0) == true || self?.quickShortcut.contains($0) == true || self?.screenshots.contains($0) == true }
        appSwitcher.setFeatureEnabled(ToolFeature.apps.isEnabled())
        if ToolFeature.apps.isEnabled() { installedApps.refreshIfNeeded() }
        ocr = OCRManager(store: clipboard)
        ocr.conflicts = { [weak self] value in
            let clipboard = ClipboardShortcut.saved()
            return self?.screenshots.contains(value) == true || self?.monitorShortcut.contains(value) == true || self?.quickShortcut.contains(value) == true || (clipboard.keyCode == value.keyCode && clipboard.modifiers == value.modifiers)
                || TextToolsShortcut.savedContains(value)
                || self?.appSwitcher.containsShortcut(value) == true || self?.windowManager.contains(value) == true
        }
        ocr.onCapture = { [weak self] in self?.clipboardWindow?.close() }
        ocr.onShowHistory = { [weak self] in self?.presentClipboard() }
        windowManager.conflicts = { [weak self] value in
            let clipboard = ClipboardShortcut.saved()
            return self?.screenshots.contains(value) == true || self?.monitorShortcut.contains(value) == true || self?.quickShortcut.contains(value) == true || (clipboard.keyCode == value.keyCode && clipboard.modifiers == value.modifiers)
                || OCRManager.savedContains(value) || TextToolsShortcut.savedContains(value)
                || self?.appSwitcher.bindings.values.contains(where: { $0.shortcut?.keyCode == value.keyCode && $0.shortcut?.modifiers == value.modifiers }) == true
        }
        windowManager.setEnabled(ToolFeature.windows.isEnabled())
        ocr.refreshEnabled()
        textShortcut.conflicts = { [weak self] value in
            let clipboard = ClipboardShortcut.saved()
            return self?.screenshots.contains(value) == true || self?.monitorShortcut.contains(value) == true || self?.quickShortcut.contains(value) == true || (clipboard.keyCode == value.keyCode && clipboard.modifiers == value.modifiers)
                || OCRManager.savedContains(value) || self?.windowManager.contains(value) == true
                || self?.appSwitcher.containsShortcut(value) == true
        }
        textShortcut.onOpen = { [weak self] in self?.showTextTools() }
        textShortcut.refreshEnabled()
        let sharedConflicts: (ClipboardShortcut) -> Bool = { [weak self] value in
            guard let self else { return true }
            let clipboard = ClipboardShortcut.saved()
            return (clipboard.keyCode == value.keyCode && clipboard.modifiers == value.modifiers)
                || self.appSwitcher.containsShortcut(value) || self.windowManager.contains(value)
                || OCRManager.savedContains(value) || TextToolsShortcut.savedContains(value) || self.screenshots.contains(value)
        }
        quickShortcut.conflicts = { [weak self] in sharedConflicts($0) || self?.monitorShortcut.contains($0) == true }
        monitorShortcut.conflicts = { [weak self] in sharedConflicts($0) || self?.quickShortcut.contains($0) == true }
        monitorShortcut.onOpen = { [weak self] in self?.showActivity() }
        monitorShortcut.onChange = { [weak self] in self?.updateMenu() }
        monitorShortcut.start()
        quickShortcut.onOpen = { [weak self] in self?.showQuickActions() }
        quickShortcut.onChange = { [weak self] in self?.updateMenu() }
        quickShortcut.start()
        screenshots.conflicts = { [weak self] value in
            guard let self else { return true }
            let clipboard = ClipboardShortcut.saved()
            return (clipboard.keyCode == value.keyCode && clipboard.modifiers == value.modifiers)
                || self.monitorShortcut.contains(value) || self.quickShortcut.contains(value) || OCRManager.savedContains(value)
                || TextToolsShortcut.savedContains(value) || self.appSwitcher.containsShortcut(value)
                || self.windowManager.contains(value)
        }
        screenshots.onCapture = { [weak self] in
            self?.clipboardWindow?.close()
        }
        screenshots.canCapture = { [weak self] in self?.ocr.busy != true }
        ocr.canCapture = { [weak self] in self?.screenshots.busy != true }
        screenshots.onOCR = { [weak self] data in self?.ocr.recognizeScreenshot(data) }
        screenshots.refreshEnabled()
        controller.setFeatureEnabled(ToolFeature.wallpaper.isEnabled())
        statusItem = NSStatusBar.system.statusItem(withLength: 28)
        statusItem.autosaveName = "TactoraGroupedTools"
        statusItem.button?.setAccessibilityLabel("方寸")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(clickStatus)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // The entire strip is one native button. Only highlight a segment
        // while its attached menu or popover is open.
        (statusItem.button?.cell as? NSButtonCell)?.highlightsBy = []
        statusItem.button?.imageScaling = .scaleNone
        mainButton.click = { [weak self] in self?.openMainMenu() }
        mainButton.image = ToolIcon.statusImage(awake: false)
        mainButton.segmentWidth = 28
        fanButton.click = { [weak self] in self?.showFanSettings() }
        menu.delegate = self
        for segment in segments {
            segment.host = statusItem.button
            segment.onChange = { [weak self] in self?.layoutStatus() }
        }
        layoutStatus()
        controller.policy.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        controller.onChange = { [weak self] in self?.updateMenu() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification) { $0.controller.policy.displayAsleep = true }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification) { $0.controller.policy.displayAsleep = false; $0.lidDisplaySleep.displaysDidWake(); $0.keepAwake.expireIfNeeded() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { $0.controller.policy.systemAsleep = true }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { $0.controller.policy.systemAsleep = false; $0.keepAwake.expireIfNeeded() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification) { $0.controller.policy.sessionInactive = true }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification) { $0.controller.policy.sessionInactive = false; $0.keepAwake.expireIfNeeded() }
        observe(.default, .NSProcessInfoPowerStateDidChange) {
            $0.controller.policy.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.refreshDisplays(); $0.lidDisplaySleep.displaysChanged() }
        refreshDisplays()
        if let url = pendingOpenURLs.last { openFile(url); pendingOpenURLs.removeAll() }
        if CommandLine.arguments.contains("--quick-actions") { showQuickActions() }
        if CommandLine.arguments.contains("--settings") { showSettings() }
        if CommandLine.arguments.contains("--calendar") { calendarTool.toggle() }
        if CommandLine.arguments.contains("--text-tools") { showTextTools() }
        if CommandLine.arguments.contains("--request-accessibility") {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            showWindowSettings()
        }
    }

    private func startKeyboardAfterUpgrade() async {
        await permissions.reconcile(label: KeyboardHelperIdentity.label, service: KeyboardHelperBridge.service, wanted: permissions.keyboardWanted())
        keyboardManager.start()
    }

    private func startFansAfterUpgrade() async {
        await permissions.reconcile(label: FanHelperIdentity.label, service: FanControlManager.service, wanted: fanControl.enabled)
        fanControl.start()
    }

    @objc private func showPermissions() { permissions.show() }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor (AppDelegate) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                action(self)
                self.clipboard?.setSuspended(!ToolFeature.clipboard.isEnabled() || self.controller.policy.displayAsleep || self.controller.policy.systemAsleep || self.controller.policy.sessionInactive)
                self.updateMenu()
            }
        }
        observers.append((center, token))
    }

    @objc private func retryWallpaperConfiguration() {
        controller.loadConfiguration(legacyDefaults: .standard)
        if let error = controller.configurationError { showError(error) }
        else { refreshDisplays() }
    }

    private func refreshDisplays() {
        refreshTask?.cancel()
        guard ToolFeature.wallpaper.isEnabled() else { return }
        refreshTask = Task { [weak self] in await self?.controller.refreshDisplays() }
        updateMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        keepAwake.expireIfNeeded()
        updateMenu()
        if menu === self.menu {
            fanControl.menuVisible = true
            fanControl.poll()
            if let item = menu.items.first(where: { $0.action == #selector(checkForUpdates(_:)) }) {
                onlineUpdate.configureMenuItem(item)
            }
        }
    }
    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu { fanControl.menuVisible = false }
    }
    private func updateFanMenuReading() {
        menu.items.first { $0.identifier?.rawValue == "fans.menu-speed" }?.title = fanControl.speedActionTitle
        menu.items.first { $0.identifier?.rawValue == "fans.menu-reading" }?.title = fanControl.menuTitle
        #if arch(arm64)
        if fanControl.showInMenuBar {
            let title = fanControl.statusBarTitle
            if fanStatusTitle != title {
                fanButton.image = ToolIcon.fanReadingsImage(title)
                fanStatusTitle = title
            }
            fanButton.toolTip = fanControl.statusBarDetails
            fanButton.segmentWidth = 40
        } else {
            fanButton.segmentWidth = 0
        }
        #endif
    }
    @objc private func toggleFanSpeed() { fanControl.toggleFullSpeed() }
    @objc private func showFanSettings() {
        showClipboardSettings(); clipboardSettings?.selectSection("fans")
    }

    private func updateMenu() {
        guard controller != nil, clipboard != nil else { return }
        let awake = ToolFeature.awake.isEnabled() && keepAwake.active
        mainButton.image = ToolIcon.statusImage(awake: awake)
        mainButton.toolTip = awake ? "方寸 · " + keepAwake.status : "方寸 · 防休眠未开启"
        mainButton.segmentWidth = awake ? 44 : 28
        backgroundMenu.removeAllItems()
        backgroundMenu.autoenablesItems = false
        add("桌面背景 · 每屏独立配置", to: backgroundMenu)
        add("配置自动保存，重启与重连后恢复", to: backgroundMenu)
        backgroundMenu.addItem(.separator())
        let connected = DisplayTarget.connected()
        for (index, display) in connected.enumerated() {
            addDisplay(id: display.id, title: "屏幕 \(index + 1) · \(display.name)", online: true)
        }
        if connected.isEmpty { add("未检测到可配置的屏幕", to: backgroundMenu) }
        backgroundMenu.addItem(.separator())
        let hasVideo = controller.configurations.values.contains { $0.kind == .video || $0.playlist != nil }
        let stop = add("停止全部视频与轮换", to: backgroundMenu, action: #selector(stopAll))
        stop.isEnabled = hasVideo || !selections.isEmpty
        add("休眠 / 低电量模式自动停播", to: backgroundMenu)
        let pause = add("桌面被遮挡时自动暂停", to: backgroundMenu, action: #selector(toggleAutomaticPause))
        pause.state = (UserDefaults.standard.object(forKey: "pauseWhenCovered") as? Bool ?? true) ? .on : .off
        let preferences = add("背景通用配置", to: backgroundMenu)
        preferences.isEnabled = true
        preferences.identifier = NSUserInterfaceItemIdentifier("wallpaperPreferences")
        let options = NSMenu()
        options.autoenablesItems = false
        preferences.submenu = options
        for quality in VideoQuality.allCases {
            let item = add(quality.title, to: options, action: #selector(changeGlobalQuality(_:)))
            item.representedObject = quality.rawValue
            item.state = (UserDefaults.standard.string(forKey: "wallpaperQuality") ?? "original") == quality.rawValue ? .on : .off
        }
        options.addItem(.separator())
        for mode in VideoLoopMode.allCases {
            let item = add(mode.title, to: options, action: #selector(changeGlobalLoop(_:)))
            item.representedObject = mode.rawValue
            item.state = (UserDefaults.standard.string(forKey: "wallpaperLoop") ?? "efficient") == mode.rawValue ? .on : .off
        }
        options.addItem(.separator())
        options.addItem(pause.copy() as! NSMenuItem)
        backgroundMenu.addItem(.separator())
        self.menu.removeAllItems()
        let quickEntry = add(AppLanguage.english ? "Quick Actions…" : "快捷操作…", to: self.menu, action: #selector(showQuickActions))
        if let shortcut = quickShortcut.shortcut { applyShortcut(shortcut, to: quickEntry) }
        self.menu.addItem(.separator())
        self.menu.autoenablesItems = false
        if let error = controller.configurationError {
            let retry = add(AppLanguage.english ? "Wallpaper configuration unavailable · Retry" : "壁纸配置未载入 · 重试",
                            to: self.menu, action: #selector(retryWallpaperConfiguration))
            retry.toolTip = error.localizedDescription
        }
        if ToolFeature.clipboard.isEnabled() {
            let item = add(shortcutRegistered ? AppLanguage.text("剪贴板列表…") : "剪贴板列表…（快捷键被占用）", to: self.menu, action: #selector(showClipboard))
            if shortcutRegistered { applyShortcut(ClipboardShortcut.saved(), to: item) }
        }
        if ToolFeature.screenshot.isEnabled() {
            let capture = add(AppLanguage.english ? "Screenshot…" : "截图…", to: self.menu, action: #selector(captureScreenshot(_:)))
            capture.tag = ScreenshotManager.Mode.area.rawValue
            if let shortcut = screenshots.shortcut { applyShortcut(shortcut, to: capture) }
            let item = add(AppLanguage.english ? "More Capture Modes" : "更多截图方式", to: self.menu)
            item.isEnabled = true
            let submenu = NSMenu()
            for mode in ScreenshotManager.Mode.allCases where mode != .area {
                let action = NSMenuItem(title: mode.title, action: #selector(captureScreenshot(_:)), keyEquivalent: "")
                action.target = self; action.tag = mode.rawValue
                submenu.addItem(action)
            }
            item.submenu = submenu
        }
        if ToolFeature.ocr.isEnabled() {
            let item = add(AppLanguage.english ? "Capture Text…" : "截图识字…", to: self.menu, action: #selector(captureText))
            if let shortcut = ocr.shortcut { applyShortcut(shortcut, to: item) }
        }
        if ToolFeature.text.isEnabled() {
            let item = add(AppLanguage.english ? "Text Tools…" : "文本快捷处理…", to: self.menu, action: #selector(showTextTools))
            if let shortcut = textShortcut.shortcut { applyShortcut(shortcut, to: item) }
        }
        self.menu.addItem(.separator())
        if ToolFeature.apps.isEnabled() {
            let item = add(AppLanguage.english ? "App Switcher…" : "应用切换…", to: self.menu, action: #selector(showAppSwitcherSettings))
            if appSwitcher.panelEnabled {
                // Option-hold has no key-down equivalent; this glyph is a display hint.
                item.keyEquivalent = "⌥"
                item.keyEquivalentModifierMask = []
            }
            item.toolTip = appSwitcher.panelEnabled
                ? (AppLanguage.english ? "Hold Option to show apps" : "长按 Option 显示应用列表")
                : (AppLanguage.english ? "Option-hold is disabled" : "长按 Option 显示应用列表已关闭")
        }
        if ToolFeature.keyboard.isEnabled() {
            add(AppLanguage.english ? "Keyboard…" : "键盘管理…", to: self.menu, action: #selector(showKeyboardSettings))
        }
        if ToolFeature.windows.isEnabled() {
            let item = add(AppLanguage.english ? "Window Management…" : "窗口管理…", to: self.menu, action: #selector(showWindowSettings))
            item.identifier = ToolStatusMenu.shortcutHintIdentifier
            if let shortcut = windowManager.shortcut(.maximize) { applyShortcut(shortcut, to: item) }
            item.toolTip = AppLanguage.english ? "Click to configure window actions; shortcut maximizes the current window" : "点击配置窗口操作；右侧快捷键用于最大化当前窗口"
        }

        self.menu.addItem(.separator())
        let proxyItem = add(proxy.menuTitle, to: self.menu, action: #selector(showProxy))
        proxyItem.toolTip = proxy.error ?? proxy.library.current?.name
        let activityItem = add(AppLanguage.english ? "System Monitor…" : "系统监控…", to: self.menu, action: #selector(showActivity))
        if monitorShortcut.status.isEmpty, let shortcut = monitorShortcut.shortcut { applyShortcut(shortcut, to: activityItem) }
        #if arch(arm64)
        if fanControl.showInMenu {
        let fanEntry = add(fanControl.menuTitle, to: self.menu, action: #selector(showFanSettings))
        let speedAction = add(fanControl.speedActionTitle, to: self.menu, action: #selector(toggleFanSpeed))
        speedAction.identifier = NSUserInterfaceItemIdentifier("fans.menu-speed")
        fanEntry.identifier = NSUserInterfaceItemIdentifier("fans.menu-reading")
        self.menu.addItem(.separator())
        fanEntry.toolTip = AppLanguage.english ? "CPU hottest core · actual fan speeds in fan order. Click for fan settings." : "CPU 核心最高温度 · 按风扇顺序显示实际转速，点击打开温控设置。"
        }
        #endif
        if ToolFeature.awake.isEnabled() {
            let entry = NSMenuItem(title: keepAwake.active ? (AppLanguage.english ? "Keep Awake · On" : "防休眠 · 已开启") : (AppLanguage.english ? "Keep Awake · Off" : "防休眠 · 未开启"), action: nil, keyEquivalent: "")
            entry.state = keepAwake.active ? .on : .off
            entry.image = ToolIcon.featureImage(symbol: "display.sun")
            let submenu = NSMenu(); submenu.autoenablesItems = false
            entry.submenu = submenu; self.menu.addItem(entry)
            add(keepAwake.status, to: submenu)
            if keepAwake.active {
                let summary = add(keepAwake.status, to: self.menu)
                summary.indentationLevel = 1
                add(AppLanguage.english ? "Stop Keep Awake" : "停止防休眠", to: self.menu, action: #selector(stopKeepAwake))
            }
            for minutes in keepAwake.durations + [0] {
                let item = NSMenuItem(title: KeepAwake.label(minutes), action: #selector(startKeepAwake(_:)), keyEquivalent: "")
                item.target = self; item.tag = minutes
                item.state = keepAwake.active && keepAwake.selectedMinutes == minutes ? .on : .off
                submenu.addItem(item)
            }
            submenu.addItem(.separator())
            if keepAwake.active { add(AppLanguage.english ? "Stop" : "停止防休眠", to: submenu, action: #selector(stopKeepAwake)) }
            add(AppLanguage.english ? "Custom durations…" : "自定义时长…", to: submenu, action: #selector(showKeepAwakeSettings))
        }
        if ToolFeature.awake.isEnabled() { self.menu.addItem(.separator()) }
        let quickActions: Set<Selector> = [#selector(chooseFiles(_:)), #selector(nextBackground(_:)),
            #selector(toggleRotation(_:)), #selector(stop(_:)), #selector(resume(_:)), #selector(clear(_:))]
        for display in backgroundMenu.items where ToolFeature.wallpaper.isEnabled() && display.submenu != nil && display.identifier == nil {
            guard let source = display.submenu else { continue }
            let parent = add(display.title.components(separatedBy: " · ").prefix(2).joined(separator: " · "), to: self.menu)
            parent.isEnabled = true
            let quick = NSMenu()
            quick.autoenablesItems = false
            parent.submenu = quick
            if let status = source.items.first {
                // Keep status visible without opening a submenu; retain the full filename in the tooltip.
                let summary = add(status.title, to: self.menu)
                summary.indentationLevel = 1
                summary.toolTip = status.title
                summary.title = status.title.count > 48 ? String(status.title.prefix(45)) + "…" : status.title
                quick.addItem(status.copy() as! NSMenuItem)
                quick.addItem(.separator())
            }
            for item in source.items {
                if item.submenu != nil || (item.action.map { quickActions.contains($0) } ?? false) {
                    quick.addItem(item.copy() as! NSMenuItem)
                }
            }
            quick.addItem(.separator())
            add("背景详细设置…", to: quick, action: #selector(showWallpaperSettings))
        }
        if ToolFeature.wallpaper.isEnabled() && connected.isEmpty { add("未检测到可配置的屏幕", to: self.menu) }
        self.menu.addItem(.separator())
        add(AppLanguage.english ? "Input Method Settings…" : "输入法设置…", to: self.menu, action: #selector(showInputMethodSettings))
        add("设置…", to: self.menu, action: #selector(showSettings), key: ",")
        add(AppLanguage.english ? "Check Permissions…" : "权限检查…", to: self.menu, action: #selector(showPermissions))
        add(AppLanguage.english ? "Check for Updates…" : "检查更新…", to: self.menu, action: #selector(checkForUpdates(_:)))
        add("关于方寸", to: self.menu, action: #selector(about))
        add("退出", to: self.menu, action: #selector(quit), key: "q")
        ToolStatusMenu.removeEmptySeparators(from: self.menu)
        clipboardSettings?.refreshBackground(backgroundMenu)
    }

    private func addDisplay(id: String, title: String, online: Bool) {
        let parent = add(title, to: backgroundMenu, id: id)
        parent.isEnabled = true
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        parent.submenu = submenu
        let config = controller.configurations[id]
        let description: String
        if controller.preparing.contains(id) { description = "正在生成低耗副本（首次需要片刻）…" }
        else if selections[id] != nil { description = "正在读取文件…" }
        else if let error = controller.errors[id] { description = "无法加载：\(error)" }
        else if let config {
            let state: String
            if !online { state = "已保存，等待连接" }
            else if config.kind == .photo { state = "照片" }
            else if config.stopped { state = "视频已停止" }
            else if controller.isDesktopHidden(id) { state = "桌面被遮挡，已暂停" }
            else if controller.isPlaying(id) { state = "视频播放中" }
            else if controller.policy.lowPowerMode { state = "低电量模式已停播" }
            else { state = "视频待恢复" }
            description = "\(state) · \(config.url.lastPathComponent)"
        } else { description = "使用系统当前背景" }
        add(description, to: submenu).toolTip = description
        submenu.addItem(.separator())
        if online {
            add("选择背景文件…（可多选图片和视频）", to: submenu, action: #selector(chooseFiles(_:)), id: id)
            if let config, let items = config.playlist, items.count > 1 {
                add("背景列表 · 第 \( (config.playlistIndex ?? 0) + 1)/\(items.count) 项", to: submenu)
                add("下一项", to: submenu, action: #selector(nextBackground(_:)), id: id)
                let toggle = add("自动轮换", to: submenu, action: #selector(toggleRotation(_:)), id: id)
                toggle.state = config.rotationEnabled != false ? .on : .off
                let parent = add("切换间隔 · \(Int(config.effectiveInterval)) 秒", to: submenu)
                parent.isEnabled = true
                let intervals = NSMenu()
                intervals.autoenablesItems = false
                parent.submenu = intervals
                for seconds in [30, 60, 300, 900, 1800, 3600] {
                    let label = seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分钟"
                    let item = add(label, to: intervals, action: #selector(changeInterval(_:)))
                    item.representedObject = ["id": id, "seconds": String(seconds)]
                    item.state = config.effectiveInterval == Double(seconds) ? .on : .off
                }
                add("自定义秒数…", to: intervals, action: #selector(customInterval(_:)), id: id)
            }
            if let config, config.kind == .video {
                submenu.addItem(.separator())
                for quality in VideoQuality.allCases {
                    let item = add(quality.title, to: submenu, action: #selector(changeQuality(_:)), id: id)
                    item.representedObject = ["id": id, "value": quality.rawValue]
                    item.state = config.effectiveQuality == quality ? .on : .off
                }
                submenu.addItem(.separator())
                for mode in VideoLoopMode.allCases {
                    let item = add(mode.title, to: submenu, action: #selector(changeLoopMode(_:)), id: id)
                    item.representedObject = ["id": id, "value": mode.rawValue]
                    item.state = config.effectiveLoopMode == mode ? .on : .off
                }
                submenu.addItem(.separator())
            }
            if config?.kind == .video || config?.playlist != nil || selections[id] != nil {
                let stopped = config?.stopped == true && selections[id] == nil
                add(stopped ? "恢复此屏背景" : "停止此屏视频与轮换", to: submenu,
                    action: stopped ? #selector(resume(_:)) : #selector(stop(_:)), id: id)
                if controller.errors[id] != nil {
                    add("重新加载此屏视频", to: submenu, action: #selector(resume(_:)), id: id)
                }
            }
        }
        if config != nil {
            submenu.addItem(.separator())
            add("清除此屏配置（保留系统壁纸）", to: submenu, action: #selector(clear(_:)), id: id)
        }
    }

    /// Use AppKit's shortcut column so hints align with Settings and Quit.
    private func applyShortcut(_ shortcut: ClipboardShortcut, to item: NSMenuItem) {
        let key = String(shortcut.label.drop(while: { "⌃⌥⇧⌘".contains($0) }))
        let special: [UInt32: String] = [
            49: " ", 123: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
            124: String(UnicodeScalar(NSRightArrowFunctionKey)!),
            125: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            126: String(UnicodeScalar(NSUpArrowFunctionKey)!)
        ]
        item.keyEquivalent = special[shortcut.keyCode] ?? key.lowercased()
        var flags: NSEvent.ModifierFlags = []
        for (carbon, flag): (Int, NSEvent.ModifierFlags) in [(cmdKey, .command), (shiftKey, .shift), (optionKey, .option), (controlKey, .control)] {
            if shortcut.modifiers & UInt32(carbon) != 0 { flags.insert(flag) }
        }
        item.keyEquivalentModifierMask = flags
    }

    @discardableResult
    private func add(_ title: String, to menu: NSMenu, action: Selector? = nil, id: String? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: AppLanguage.text(title), action: action, keyEquivalent: key)
        item.target = self
        item.representedObject = id
        item.isEnabled = action != nil
        menu.addItem(item)
        return item
    }


    @objc private func checkForUpdates(_ item: NSMenuItem) {
        onlineUpdate.check(proxy: proxy, ready: item.representedObject as? UpdateOffer)
    }

    @objc private func chooseFiles(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let panel = NSOpenPanel()
        panel.title = "选择背景文件"
        panel.message = "可同时选择图片和视频，自动识别类型。按列表顺序定时轮换；视频在间隔内循环，到时切换。"
        panel.allowedContentTypes = [.image, .movie]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "应用并保存"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        runOperation(for: id) { [controller] in try await controller!.selectFiles(urls, for: id) }
    }

    @objc private func nextBackground(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runOperation(for: id) { [controller] in try await controller!.advance(for: id) }
    }

    @objc private func toggleRotation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        do { try controller.setRotation(for: id, enabled: controller.configurations[id]?.rotationEnabled == false) }
        catch { showError(error) }
    }

    @objc private func changeInterval(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String], let id = info["id"],
              let seconds = Double(info["seconds"] ?? "") else { return }
        do { try controller.setRotation(for: id, interval: seconds) }
        catch { showError(error) }
    }

    @objc private func customInterval(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = AppLanguage.english ? "Rotation Interval" : "设置切换间隔"
        alert.informativeText = "输入 10 到 86400 秒。视频到时切换，不等待整段播完。"
        let field = NSTextField(string: String(Int(controller.configurations[id]?.effectiveInterval ?? 300)))
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try controller.setRotation(for: id, interval: Double(field.stringValue) ?? .nan) }
        catch { showError(error) }
    }

    private func select(_ url: URL, kind: DisplayConfiguration.Kind, id: String) {
        runOperation(for: id) { [controller] in try await controller!.select(url, kind: kind, for: id) }
    }

    private func runOperation(for id: String, operation: @escaping @MainActor () async throws -> Void) {
        guard ToolFeature.wallpaper.isEnabled() else { return }
        selections[id]?.cancel()
        let generation = UUID()
        generations[id] = generation
        selections[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if generations[id] == generation {
                    selections.removeValue(forKey: id)
                    generations.removeValue(forKey: id)
                    updateMenu()
                }
            }
            do { try Task.checkCancellation(); try await operation() }
            catch is CancellationError {}
            catch { if generations[id] == generation { showError(error) } }
        }
        updateMenu()
    }

    @objc private func stop(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runOperation(for: id) { [controller] in try await controller!.setStopped(true, for: id) }
    }

    @objc private func resume(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runOperation(for: id) { [controller] in try await controller!.setStopped(false, for: id) }
    }

    @objc private func clear(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runOperation(for: id) { [controller] in try await controller!.removeConfiguration(for: id) }
    }

    @objc private func changeGlobalQuality(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let value = VideoQuality(rawValue: raw) else { return }
        runOperation(for: "preferences") { [controller] in
            try await controller!.setGlobalOptions(quality: value)
        }
    }
    @objc private func changeGlobalLoop(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let value = VideoLoopMode(rawValue: raw) else { return }
        runOperation(for: "preferences") { [controller] in
            try await controller!.setGlobalOptions(loopMode: value)
        }
    }

    @objc private func changeQuality(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? [String: String], let id = selection["id"],
              let value = selection["value"], let quality = VideoQuality(rawValue: value) else { return }
        runOperation(for: id) { [controller] in try await controller!.setOptions(for: id, quality: quality) }
    }

    @objc private func changeLoopMode(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? [String: String], let id = selection["id"],
              let value = selection["value"], let mode = VideoLoopMode(rawValue: value) else { return }
        runOperation(for: id) { [controller] in try await controller!.setOptions(for: id, loopMode: mode) }
    }

    @objc private func stopAll() {
        for task in selections.values { task.cancel() }
        selections.removeAll()
        generations.removeAll()
        runOperation(for: "all") { [controller] in try await controller!.setStopped(true) }
    }

    @objc private func toggleAutomaticPause() {
        let enabled = !(UserDefaults.standard.object(forKey: "pauseWhenCovered") as? Bool ?? true)
        UserDefaults.standard.set(enabled, forKey: "pauseWhenCovered")
        controller.setAutomaticPause(enabled)
        updateMenu()
    }

    @objc private func about() {
        let alert = NSAlert()
        alert.icon = ToolIcon.appImage(size: 128)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        alert.messageText = AppLanguage.text("方寸") + " \(version) (\(build))"
        alert.informativeText = "剪贴板支持文字、图片与文件引用，搜索、复制与删除，保留 7 或 30 天。首次点击开启记录后工作。最多 1000 条历史，图片缓存最多 2560 MB，仅保存在本机。\n\n每块屏幕可多选图片和视频，自动识别类型并按间隔顺序轮换；列表和间隔自动保存。每块屏幕独立选择照片或视频，配置自动保存在本机。重启应用和屏幕重新连接后自动恢复，手动停止状态也会保存。\n\n照片由系统管理；同一视频共享播放器，不同视频分别播放。默认使用原画和低内存循环，可切换到低耗、均衡或无缝循环。原文件不会修改。\n\n桌面完全被遮挡时暂停，持续 20 秒后释放解码资源并保留静帧；重新可见时从暂停位置恢复，画面就绪后再替换静帧。低内存循环接缝可能短暂停顿。\n\n配置位置：\(DisplayConfigurationStore.applicationStore.url.path)\n\n不联网、不上传文件；可在通用设置中开启登录时启动。"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = AppLanguage.english ? "Could Not Apply or Save Wallpaper" : "无法应用或保存背景"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if controller == nil { pendingOpenURLs.append(url) }
        else { openFile(url) }
    }

    private func openFile(_ url: URL) {
        guard ToolFeature.wallpaper.isEnabled() else { return }
        let displays = DisplayTarget.connected()
        guard !displays.isEmpty else { return }
        var index = 0
        if displays.count > 1 {
            let alert = NSAlert()
            alert.messageText = "应用到哪块屏幕？"
            alert.informativeText = url.lastPathComponent
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
            picker.addItems(withTitles: displays.enumerated().map { "屏幕 \($0.offset + 1) · \($0.element.name)" })
            alert.accessoryView = picker
            alert.addButton(withTitle: "应用并保存")
            alert.addButton(withTitle: "取消")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            index = picker.indexOfSelectedItem
        }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        select(url, kind: type?.conforms(to: .movie) == true ? .video : .photo, id: displays[index].id)
    }

    @objc private func showClipboard() {
        guard ToolFeature.clipboard.isEnabled() else { return }
        if clipboardWindow?.window?.isVisible == true { clipboardWindow?.close(); return }
        presentClipboard()
    }

    private func presentClipboard(query: String? = nil) {
        guard ToolFeature.clipboard.isEnabled() else { return }
        if clipboardWindow == nil {
            let panel = ClipboardWindow(store: clipboard)
            panel.onProcessText = { [weak self] text in
                guard let self, ToolFeature.text.isEnabled() else { return }
                self.showTextTools()
                self.textWindow?.setInput(text)
            }
            panel.onRecognizeImage = { [weak self] url in self?.ocr.recognizeImage(at: url) }
            panel.onSettings = { [weak self] in self?.clipboardWindow?.close(); self?.showClipboardSettings() }
            panel.onClose = { [weak self, weak panel] in
                DispatchQueue.main.async {
                    guard let self, self.clipboardWindow === panel, panel?.window?.isVisible != true else { return }
                    self.clipboardWindow = nil
                }
            }
            clipboardWindow = panel
        }
        clipboardWindow?.present(query: query)
    }

    @objc private func showWallpaperSettings() {
        guard ToolFeature.wallpaper.isEnabled() else { return }
        showClipboardSettings()
        clipboardSettings?.selectSection("wallpaper")
    }

    @objc private func showAppSwitcherSettings() { guard ToolFeature.apps.isEnabled() else { return }; showClipboardSettings(); clipboardSettings?.selectSection("apps") }

    @objc private func showWindowSettings() { guard ToolFeature.windows.isEnabled() else { return }; showClipboardSettings(); clipboardSettings?.selectSection("windows") }

    @objc private func startKeepAwake(_ sender: NSMenuItem) {
        do { try keepAwake.start(minutes: sender.tag) } catch { showError(error) }
    }
    @objc private func stopKeepAwake() { keepAwake.stop() }
    @objc private func showKeepAwakeSettings() {
        guard ToolFeature.awake.isEnabled() else { return }
        showClipboardSettings(); clipboardSettings?.selectSection("awake")
    }

    @objc private func showQuickActions() {
        if quickWindow == nil {
            let panel = QuickActionsWindow(appIndex: installedApps)
            panel.commandProvider = { [weak self] in self?.quickActions() ?? [] }
            panel.appAlias = { [weak self] app in self?.appSwitcher.bindings[app.id]?.alias }
            panel.configuredApps = { [weak self] in self?.appSwitcher.configuredApps ?? [] }
            panel.onSettings = { [weak self] in self?.showClipboardSettings(); self?.clipboardSettings?.selectSection("quickActions") }
            panel.onExecute = { [weak self] action, context, completion in
                self?.executeQuickAction(action, context: context, completion: completion)
            }
            quickWindow = panel
        }
        quickWindow?.present()
    }

    private func quickActions() -> [QuickAction] {
        let english = AppLanguage.english
        func command(_ id: String, _ title: String, _ en: String, _ keywords: String, _ symbol: String, feature: ToolFeature? = nil) -> QuickAction {
            var detail = ""
            if let feature, !feature.isEnabled() { detail = english ? "Enable in General settings" : "功能已关闭 · 前往通用设置启用" }
            else if feature == .windows && !AXIsProcessTrusted() { detail = english ? "Accessibility permission required" : "需要辅助功能授权" }
            return QuickAction(id: id, title: english ? en : title, detail: detail, keywords: keywords + " " + en + " " + title, symbol: symbol, destination: .command(id))
        }
        let windowActions = WindowLayout.allCases.map { layout in
            command("window." + layout.rawValue, layout.title, layout.title, layout.rawValue + (layout == .maximize ? " 放大 zdh maximize" : ""), "macwindow", feature: .windows)
        }
        var actions = Array(windowActions.prefix(3))
        actions += [
            command("files.search", "搜索文件", "Search Files", "文件 文件夹 目录 find file folder", "doc.text.magnifyingglass"),
            command("screenshot.area", "区域截图", "Capture Area", "截图 screenshot capture", "camera.viewfinder", feature: .screenshot),
            command("screenshot.window", "窗口截图", "Capture Window", "截图 window screenshot", "macwindow", feature: .screenshot),
            command("screenshot.screen", "全屏截图", "Capture Screen", "截图 screen screenshot", "display", feature: .screenshot),
            command("ocr", "截图识字", "Capture Text", "OCR 截图 提取文字", "text.viewfinder", feature: .ocr),
            command("clipboard", "搜索剪贴板历史", "Clipboard History", "复制 粘贴 clipboard", "doc.on.clipboard", feature: .clipboard),
            command("text", "文本处理", "Text Tools", "JSON 时间戳 timestamp 格式化 对比", "text.alignleft", feature: .text),
            command("today", "今天的日期事项", "Today's Calendar", "日历 今天 日期 calendar today", "calendar", feature: .calendar),
            command("activity", "系统监控", "System Monitor", "Vitals CPU 内存 网络 磁盘 端口 进程 memory network disk port", "waveform.path.ecg"),
            command("activity.lag", "刚才卡了", "Recent slowdown", "卡顿 回看 卡了 卡慢 why slow lag", "waveform.path.ecg"),
            command("activity.tasks", "任务报告", "Watched tasks", "跟踪进程 任务 防休眠 watch", "eye"),
            command("activity.compare", "观察效果", "Before and after", "优化 性能 对比 compare", "timer"),
            command("activity.ask", "本机问诊", "Ask about this Mac", "AI 诊断 内存 卡顿 ai diagnostics", "sparkles"),
            command("activity.handoff", "交接与消耗", "Handoff and usage", "AI 项目 Codex token 用量", "list.bullet.rectangle"),
            command("activity.bench", "本地模型实测", "Local model benchmark", "Ollama 模型 benchmark", "gauge"),
            command("fans", "风扇温控设置", "Fan Settings", "风扇 温度 temperature fan", "fan"),
            command("awake.30", "防休眠 30 分钟", "Keep Awake 30 Minutes", "待机 唤醒 awake", "sun.max", feature: .awake),
            command("awake.stop", "停止防休眠", "Stop Keep Awake", "关闭 停止 awake", "moon", feature: .awake),
            command("apps", "应用切换设置", "App Switcher Settings", "应用 启动 application", "app", feature: .apps),
            command("settings", "方寸设置", "Tactora Settings", "设置 preferences", "gearshape")
        ]
        return actions + windowActions.dropFirst(3)
    }

    private func executeQuickAction(_ action: QuickAction, context: QuickActionContext, completion: @escaping (Result<Void, Error>) -> Void) {
        func fail(_ message: String) { completion(.failure(NSError(domain: "QuickActions", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))) }
        func settings(_ section: String) { showClipboardSettings(); clipboardSettings?.selectSection(section) }
        func available(_ feature: ToolFeature) -> Bool {
            if feature.isEnabled() { return true }
            settings("general"); completion(.success(())); return false
        }
        switch action.destination {
        case .application(let path):
            guard available(.apps) else { return }
            AppSwitcher.openApplication(at: URL(fileURLWithPath: path)) { error in
                if let error { completion(.failure(error)) } else { completion(.success(())) }
            }
            return
        case .website(let url):
            guard NSWorkspace.shared.open(url) else { fail("无法打开网址"); return }
        case .qrCode: fail("二维码面板不可用"); return
        case .clipboardSearch(let query):
            guard available(.clipboard) else { return }
            presentClipboard(query: query)
        case .calendarNote(let date):
            guard available(.calendar) else { return }
            guard calendarTool.notesEnabled else {
                completion(.success(())); settings("calendar"); return
            }
            completion(.success(())); calendarTool.showNote(on: date); return
        case .locateWindow(let path):
            guard available(.apps) else { return }
            guard AXIsProcessTrusted() else { fail("定位窗口需要辅助功能权限，请在系统设置中授权方寸"); return }
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path }) else {
                fail("应用尚未运行，可使用打开应用"); return
            }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.5)
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &raw) == .success,
                  let target = (raw as? [AXUIElement])?.first else { fail("此应用没有可定位的窗口"); return }
            _ = AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            app.unhide(); app.activate(options: [])
            guard AXUIElementPerformAction(target, kAXRaiseAction as CFString) == .success else { fail("应用未能置前该窗口"); return }
        case .file(let path):
            guard FileManager.default.fileExists(atPath: path) else { fail(AppLanguage.english ? "File moved or removed. Refresh the index." : "文件已移动或删除，请刷新索引。"); return }
            guard NSWorkspace.shared.open(URL(fileURLWithPath: path)) else { fail(AppLanguage.english ? "Unable to open file" : "无法打开文件，请检查权限"); return }
        case .calculation(let value):
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(value, forType: .string) else { fail("无法复制计算结果"); return }
            context.application?.activate(options: [])
        case .text(let content):
            guard available(.text) else { return }
            showTextTools(); textWindow?.setAutomaticInput(content)
        case .awake(let minutes):
            guard available(.awake) else { return }
            do { try keepAwake.start(minutes: minutes) } catch { completion(.failure(error)); return }
            context.application?.activate(options: [])
        case .command(let id):
            if id.hasPrefix("activity.port."), let port = QuickAction.portNumber(String(id.dropFirst("activity.port.".count))) {
                activityWindow.findPort(port)
            } else if id.hasPrefix("window."), let layout = WindowLayout(rawValue: String(id.dropFirst(7))) {
                guard available(.windows) else { return }
                guard AXIsProcessTrusted() else { settings("windows"); completion(.success(())); return }
                guard context.application?.isTerminated == false, let target = context.window else { fail("原应用没有可调整的窗口，或窗口已关闭。"); return }
                windowManager.perform(layout, on: target)
                guard windowManager.lastActionSucceeded else { fail(windowManager.status); return }
                context.application?.activate(options: [])
            } else {
                switch id {
                case "screenshot.area", "screenshot.window", "screenshot.screen":
                    guard available(.screenshot) else { return }
                    completion(.success(()))
                    context.application?.activate(options: [])
                    screenshots.capture(id == "screenshot.area" ? .area : id == "screenshot.window" ? .window : .screen)
                    return
                case "ocr": guard available(.ocr) else { return }; completion(.success(())); context.application?.activate(options: []); captureText(); return
                case "clipboard": guard available(.clipboard) else { return }; presentClipboard()
                case "text": guard available(.text) else { return }; showTextTools()
                case "today": guard available(.calendar) else { return }; calendarTool.showToday()
                case "activity": showActivity()
                case "activity.lag": activityWindow.showReview(.incident)
                case "activity.compare": activityWindow.showReview(.change)
                case "activity.tasks": activityWindow.showReview(.tasks)
                case "activity.ask": activityWindow.showReview(.question)
                case "activity.handoff": activityWindow.showProjects(1)
                case "activity.bench": activityWindow.showProjects(2)
                case "fans": showFanSettings()
                case "apps": guard available(.apps) else { return }; settings("apps")
                case "awake.30":
                    guard available(.awake) else { return }
                    do { try keepAwake.start(minutes: 30) } catch { completion(.failure(error)); return }
                    context.application?.activate(options: [])
                case "awake.stop": guard available(.awake) else { return }; keepAwake.stop(); context.application?.activate(options: [])
                case "settings": settings("general")
                default: fail("此操作已不可用。"); return
                }
            }
        }
        completion(.success(()))
    }

    @objc private func showTextTools() {
        guard ToolFeature.text.isEnabled() else { return }
        if textWindow == nil {
            let panel = TextProcessingWindow()
            panel.onClose = { [weak self] in self?.textWindow = nil }
            textWindow = panel
        }
        textWindow?.present()
    }

    @objc private func captureScreenshot(_ sender: NSMenuItem) {
        if let mode = ScreenshotManager.Mode(rawValue: sender.tag) { screenshots.capture(mode) }
    }
    @objc private func captureText() { ocr.capture() }
    @objc private func showKeyboardSettings() { showClipboardSettings(); clipboardSettings?.selectSection("keyboard") }
    @objc private func showInputMethodSettings() { showClipboardSettings(); clipboardSettings?.selectSection("inputMethod") }

    @objc private func showSettings() { showClipboardSettings(); clipboardSettings?.selectSection("general") }

    @objc private func showClipboardSettings() {
        if clipboardSettings == nil {
            let settings = ClipboardSettingsWindow(store: clipboard)
            settings.configureUnified(backgroundMenu: backgroundMenu, appSwitcher: appSwitcher, windowManager: windowManager, keepAwake: keepAwake, ocr: ocr, textShortcut: textShortcut, keyboard: keyboardManager, calendar: calendarTool, fans: fanControl, quickActionsView: QuickActionsSettingsView(manager: quickShortcut, monitor: monitorShortcut), screenshotView: ScreenshotSettingsView(manager: screenshots), inputMethodView: IMESettingsView.hosted())
            settings.onLidSleepChange = { [weak self] in self?.lidDisplaySleep.refresh() }
            settings.onFeatureChange = { [weak self] feature, enabled in self?.applyFeature(feature, enabled: enabled) }
            settings.onLanguageChange = { [weak self] in
                guard let self else { return }
                self.clipboardWindow?.close()
                self.clipboardSettings?.close()
                self.clipboardSettings = nil
                self.quickWindow?.close()
                self.quickWindow = nil
                self.proxyWindow?.close()
                self.proxyWindow = nil
                self.proxyStatus?.languageChanged()
                self.calendarTool.refresh()
                self.updateMenu()
                self.showSettings()
            }
            settings.onShortcutChange = { [weak self] value in
                guard let self, ToolFeature.clipboard.isEnabled(), !self.appSwitcher.containsShortcut(value), !self.windowManager.contains(value), !OCRManager.savedContains(value), !TextToolsShortcut.savedContains(value), !self.monitorShortcut.contains(value), !self.quickShortcut.contains(value), !self.screenshots.contains(value), self.clipboardShortcut.register(value) else { return false }
                value.save()
                self.shortcutRegistered = true
                self.updateMenu()
                return true
            }
            settings.onClose = { [weak self, weak settings] in
                DispatchQueue.main.async {
                    guard let self, self.clipboardSettings === settings, settings?.window?.isVisible != true else { return }
                    self.clipboardSettings = nil
                }
            }
            clipboardSettings = settings
        }
        clipboardSettings?.selectSection("clipboard")
        clipboardSettings?.present()
    }

    private func applyFeature(_ feature: ToolFeature, enabled: Bool) {
        switch feature {
        case .screenshot:
            screenshots.refreshEnabled()
        case .fans:
            fanControl.setEnabled(enabled)
        case .calendar:
            calendarTool.refresh()
        case .keyboard:
            keyboardManager.controller.setEnabled(enabled)
        case .clipboard:
            clipboardWindow?.close(); clipboardWindow = nil
            clipboard.setSuspended(!enabled || controller.policy.displayAsleep || controller.policy.systemAsleep || controller.policy.sessionInactive)
            if enabled { shortcutRegistered = clipboardShortcut.register() }
            else { clipboardShortcut.unregister(); shortcutRegistered = false }
        case .apps:
            appSwitcher.setFeatureEnabled(enabled)
            if enabled { installedApps.refreshIfNeeded() } else { installedApps.stop() }
        case .text:
            textShortcut.refreshEnabled()
            if !enabled { textWindow?.close(); textWindow = nil }
        case .ocr:
            ocr.refreshEnabled()
            clipboardWindow?.close(); clipboardWindow = nil
        case .awake:
            if !enabled { keepAwake.stop(); activityWindow.releaseTaskAssertions() }
        case .windows:
            windowManager.setEnabled(enabled)
        case .wallpaper:
            for task in selections.values { task.cancel() }
            selections.removeAll(); generations.removeAll(); refreshTask?.cancel()
            controller.setFeatureEnabled(enabled)
            if enabled { refreshDisplays() }
        }
        updateMenu()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if onlineUpdate.handingOff { return .terminateNow }
        if onlineUpdate.switching { return .terminateCancel }
        guard proxy.running || proxy.system || proxy.tun.enabled || proxy.busy else { return .terminateNow }
        Task {
            let ready = await proxy.shutdown()
            if !ready { showProxy() }
            sender.reply(toApplicationShouldTerminate: ready)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        proxyStatus?.stop()
        for task in selections.values { task.cancel() }
        refreshTask?.cancel()
        windowManager.setEnabled(false)
        keyboardManager.stop()
        calendarTool.stop()
        fanControl.stop()
        screenshots.stop()
        ocr?.stop()
        activityWindow.stopWatching()
        monitorShortcut.stop()
        quickShortcut.stop()
        quickWindow?.close()
        textShortcut.stop()
        textWindow?.close()
        lidDisplaySleep.stop()
        keepAwake.stop(notify: false)
        clipboard?.stop()
        clipboardWindow?.close()
        clipboardSettings?.close()
        controller?.shutdown()
        for (center, observer) in observers { center.removeObserver(observer) }
    }
}

@main
struct Main {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        if let active = UpdateTransaction.active(for: Bundle.main.bundleURL) {
            // A launch during the fan helper's shutdown must not start a second core.
            guard let expectedBuild = active.read("launch"),
                  expectedBuild == Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
                  let plan = try? active.plan() else { return }
            delegate.upgrade = (active, plan)
        }
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
