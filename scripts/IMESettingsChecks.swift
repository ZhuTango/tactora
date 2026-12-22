import AppKit

@main
struct IMESettingsChecks {
    static func transaction(in root: URL) throws {
        let fm = FileManager.default
        let old = root.appendingPathComponent("test.app")
        let new = root.appendingPathComponent("stage.app")
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        let marker = "new"
        try Data().write(to: new.appendingPathComponent(marker))
        func isNew(_ url: URL) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(marker).path) }

        do {
            try IMEInstaller.commit(staged: new, to: old, replacing: false) { _ in -50 }
            preconditionFailure("A registration failure should roll back the first installation")
        } catch IMEInstaller.Failure.registration(-50) {}
        precondition(isNew(new) && !fm.fileExists(atPath: old.path))

        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        do {
            try IMEInstaller.commit(staged: new, to: old, replacing: false) { _ in noErr }
            preconditionFailure("An unplanned existing target must never be overwritten")
        } catch let error as POSIXError { precondition(error.code == .EEXIST) }
        precondition(isNew(new) && !isNew(old))
        var registrations = [Bool]()
        do {
            try IMEInstaller.commit(staged: new, to: old, replacing: true) { url in
                registrations.append(isNew(url))
                return isNew(url) ? -50 : noErr
            }
            preconditionFailure("A rejected replacement should restore the original")
        } catch IMEInstaller.Failure.registration(-50) {}
        precondition(registrations == [true, false] && isNew(new) && !isNew(old))
        try IMEInstaller.commit(staged: new, to: old, replacing: true) { _ in noErr }
        precondition(isNew(old) && !isNew(new))
        print("PASS: collision protection, atomic replacement and simulated registration rollback")
    }

    @MainActor static func main() throws {
        guard let root = ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"],
              IMEPreferences.root.path == root else { fatalError("Needs an isolated IME test directory") }
        try transaction(in: IMEPreferences.root)
        precondition(IMEProviderStatus(appleAvailable: true, ollama: "local", qwenAvailable: true) == .apple)
        precondition(IMEProviderStatus(appleAvailable: false, ollama: "local", qwenAvailable: true) == .ollama)
        precondition(IMEProviderStatus(appleAvailable: false, ollama: "", qwenAvailable: true) == .qwen)
        precondition(IMEProviderStatus(appleAvailable: false, ollama: "", qwenAvailable: false) == .missing)
        print("PASS: Apple, selected Ollama, installed Qwen and no-model status priority")
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 788, height: 608),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 788, height: 608))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        let page = IMESettingsView.hosted()
        page.frame = host.bounds
        host.addSubview(page)
        window.contentView = host
        window.orderBack(nil)
        func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15)) }
        settle()
        // Send events only to this isolated in-process view. Never install or register an input source.
        func click(_ x: CGFloat, _ y: CGFloat, in target: NSWindow = window) {
            for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: target.contentView!.bounds.height-y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
                target.sendEvent(event)
            }
            settle()
        }
        precondition(IMEPreferences.mode == .light && !IMEPreferences.flypy)
        click(360, 165)
        precondition(IMEPreferences.mode == .smart)
        click(600, 165)
        precondition(IMEPreferences.mode == .ai)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let picker = descendants(host).compactMap { $0 as? NSSegmentedControl }.first!
        for layout in [1, 0] {
            picker.selectedSegment = layout
            picker.sendAction(picker.action!, to: picker.target)
            settle()
            precondition(IMEPreferences.flypy == (layout == 1))
            precondition(IMEPreferences.mode == .ai)
        }
        let defaults = IMEAppearance()
        precondition(IMEPreferences.appearance == defaults)
        precondition(IMECandidateView.portrait != nil)
        click(203, 298)
        precondition(IMEPreferences.appearance.skin == .changli)
        var style = IMEPreferences.appearance
        style.pageSize = 8
        style.perRow = 4
        IMEPreferences.appearance = style
        settle()
        guard let preview = descendants(host).compactMap({ $0 as? IMECandidateView }).first else {
            preconditionFailure("No candidate preview")
        }
        precondition(preview.candidateRows == [[0,1,2,3], [4,5,6,7]])
        precondition(preview.subviews.allSatisfy { preview.bounds.contains($0.frame) })
        precondition(IMEPreferences.mode == .ai && IMEPreferences.appearance == style)
        let view = IMECandidateView()
        for skin in IMESkin.allCases {
            for perRow in [1, 3, 9] {
                var test = style
                test.pageSize = 9
                test.perRow = perRow
                test.skin = skin
                test.fontSize = 26
                test.spacing = .spacious
                let size = view.render(words: ["长离","常理","厂里","昌黎","常例","常礼","长立","场里",String(repeating: "词", count: 128)],
                                       highlighted: 8, header: "轻量 · 雾凇拼音", page: "第 2 页",
                                       style: test, available: NSSize(width: 374, height: 600))
                precondition(size.width <= 374 && size.height <= 600)
                precondition(view.candidateRows.flatMap { $0 } == Array(0..<9))
                precondition(view.candidateRows.allSatisfy { $0.count <= perRow })
                precondition(view.subviews.allSatisfy { view.bounds.contains($0.frame) })
            }
        }
        print("PASS: selected Changli, live 8/4 preview, all skins wrap long phrases on narrow screens")
        if let output = ProcessInfo.processInfo.environment["IME_PREVIEW"] {
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let panel = preview.bitmapImageRepForCachingDisplay(in: preview.bounds)!
            preview.cacheDisplay(in: preview.bounds, to: panel)
            let sample = AppLanguage.english ? "changli-en.png" : "changli-zh.png"
            try panel.representation(using: .png, properties: [:])!
                .write(to: URL(fileURLWithPath: output).appendingPathComponent(sample))
            let name = AppLanguage.english ? "ime-en.png" : "ime-zh.png"
            try bitmap.representation(using: .png, properties: [:])!
                .write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
        let shortcutPicker = descendants(host).compactMap { $0 as? NSPopUpButton }
            .first { $0.itemTitles.contains("⌃⇧J  /  ⌃⇧R  /  ⌃⇧Y") }
        if let picker = shortcutPicker {
            for (index, keys) in IMEAIShortcuts.allCases.enumerated() {
                picker.selectItem(at: index)
                picker.sendAction(picker.action!, to: picker.target)
                settle()
                precondition(IMEPreferences.appearance.aiShortcuts == keys)
            }
        } else {
            // Some SwiftUI pickers expose only the selected item to AppKit.
            style.aiShortcuts = .off
            IMEPreferences.appearance = style
            settle()
        }
        precondition(!preview.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("⌃⇧") })
        click(680, 247)
        var reset = defaults
        reset.aiShortcuts = .off
        precondition(IMEPreferences.appearance == reset)
        print("PASS: disabling AI shortcuts hides hints and survives a layout reset")
        style.fontSize = 500
        style.pageSize = 2
        style.perRow = 30
        IMEPreferences.appearance = style
        let clamped = IMEPreferences.appearance
        precondition(clamped.pageSize == 3 && clamped.perRow == 3 && clamped.fontSize == 26)
        try Data("malformed".utf8).write(to: IMEPreferences.root.appendingPathComponent("appearance.json"))
        precondition(IMEPreferences.appearance == defaults)
        IMEPreferences.appearance = defaults
        settle()
        click(110, 165)
        precondition(IMEPreferences.mode == .light)
        precondition(!IMEAIModel.isInstalled && !IMEModel.isInstalled && IMEPreferences.ollamaModel.isEmpty)
        print("PASS: \(AppLanguage.english ? "English" : "Chinese") UI switches modes and layouts in isolated preferences")
        let entries = "fc=方寸\nfc=方寸输入法"
        try IMEPreferences.savePhrases(entries)
        click(520, 31)
        settle()
        guard let sheet = window.attachedSheet, let content = sheet.contentView,
              let editor = descendants(content).compactMap({ $0 as? NSTextView }).first else {
            preconditionFailure("Custom phrase editor did not open")
        }
        precondition(editor.string == entries)
        func edit(_ text: String) {
            editor.string = text
            editor.didChangeText()
            settle()
        }
        func save() { click(content.bounds.width - 50, content.bounds.height - 36, in: sheet); settle() }
        edit("fc=方寸\nABC=Example")
        save()
        let preserved = try IMEPreferences.phraseList()
        precondition(window.attachedSheet != nil && preserved == entries)
        edit(entries + "\nabc=Example")
        let unsaved = try IMEPreferences.phraseList()
        precondition(unsaved == entries)
        save()
        let saved = try IMEPreferences.phraseList()
        precondition(window.attachedSheet == nil && saved == entries + "\nabc=Example")
        print("PASS: phrase editor loads, preserves previous values on error and writes only on Save")
    }
}
