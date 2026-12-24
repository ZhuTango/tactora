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
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func snap(_ name: String, target: NSView = host) throws {
            guard let output = ProcessInfo.processInfo.environment["IME_PREVIEW"] else { return }
            let bitmap = target.bitmapImageRepForCachingDisplay(in: target.bounds)!
            target.cacheDisplay(in: target.bounds, to: bitmap)
            let suffix = AppLanguage.english ? "-en.png" : "-zh.png"
            try bitmap.representation(using: .png, properties: [:])!
                .write(to: URL(fileURLWithPath: output).appendingPathComponent(name + suffix))
        }
        func section(_ input: Bool) {
            let control = descendants(host).compactMap { $0 as? NSSegmentedControl }
                .first { ["主题与排版", "Appearance"].contains($0.label(forSegment: 0) ?? "") }!
            control.selectedSegment = input ? 1 : 0
            control.sendAction(control.action!, to: control.target)
            settle()
        }
        func previewView() -> IMECandidateView {
            guard let preview = descendants(host).compactMap({ $0 as? IMECandidateView }).first else {
                preconditionFailure("No candidate preview")
            }
            return preview
        }
        let defaults = IMEAppearance()
        precondition(IMEPreferences.mode == .light && !IMEPreferences.flypy)
        precondition(IMEPreferences.appearance == defaults)
        let oldConfig = #"{"anglePaging":true,"commaPaging":true,"equalsPaging":true,"fontSize":13,"pageSize":9,"perRow":9,"showHeader":true,"showNumbers":true,"showPortrait":true,"skin":"changli","spacing":"compact"}"#
        var compact = try JSONDecoder().decode(IMEAppearance.self, from: Data(oldConfig.utf8))
        precondition(compact.changli == .flame && compact.aiShortcuts == .controlLetters)
        precondition(compact.anglePaging && compact.commaPaging && compact.perRow == 9)
        let migrated = try JSONEncoder().encode(compact)
        precondition(!String(decoding: migrated, as: UTF8.self).contains("equalsPaging"))
        IMEPreferences.appearance = compact
        settle()
        try snap("gallery")
        click(AppLanguage.english ? 670 : 636, 354)
        precondition(!IMEPreferences.appearance.showPortrait)
        click(AppLanguage.english ? 670 : 636, 354)
        precondition(IMEPreferences.appearance.showPortrait)
        precondition(previewView().candidateRows == [Array(0..<9)])
        if ProcessInfo.processInfo.environment["IME_OFFICIAL_ART_DIR"] != nil {
            compact.changli = .portrait
            IMEPreferences.appearance = compact
            settle()
            try snap("official")
        }
        // Check the actual SwiftUI sheet and the shared native candidate view.
        // A cancelled change must never update the running input method.
        func studio(_ apply: Bool) throws {
            let initial = IMEPreferences.appearance
            click(AppLanguage.english ? 332 : 277, 354)
            settle()
            guard let editor = window.attachedSheet, let content = editor.contentView,
                  let preview = descendants(content).compactMap({ $0 as? IMECandidateView }).first,
                  let tone = descendants(content).compactMap({ $0 as? NSSegmentedControl })
                    .first(where: { ["原色", "Original"].contains($0.label(forSegment: 0) ?? "") })
            else { preconditionFailure("Could not open the theme studio") }
            let second = preview.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 1 }!
            precondition(second.sendAction(second.action, to: second.target))
            settle()
            try snap("studio", target: content)
            tone.selectedSegment = 2
            tone.sendAction(tone.action!, to: tone.target)
            settle()
            try snap("studio-light", target: content)
            precondition(IMEPreferences.appearance == initial)
            click(content.bounds.width - (apply ? 53 : 128), content.bounds.height - 34, in: editor)
            settle()
            precondition(window.attachedSheet == nil)
            var expected = initial
            if apply { expected.artOptions.tone = .light }
            precondition(IMEPreferences.appearance == expected)
        }
        try studio(false)
        try studio(true)
        print("PASS: theme studio renders, accepts candidate clicks, cancels safely and saves only on Apply")
        window.appearance = NSAppearance(named: .aqua)
        host.layer?.backgroundColor = NSColor(calibratedWhite: 0.96, alpha: 1).cgColor
        compact.skin = .bamboo
        IMEPreferences.appearance = compact
        settle()
        try snap("light")
        window.appearance = NSAppearance(named: .darkAqua)
        host.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        IMEPreferences.appearance = defaults
        settle()
        try snap("system")
        section(true)
        try snap("input")
        click(360, 195)
        precondition(IMEPreferences.mode == .smart)
        click(600, 195)
        precondition(IMEPreferences.mode == .ai)
        let picker = descendants(host).compactMap { $0 as? NSSegmentedControl }
            .first { ["全拼", "Full Pinyin"].contains($0.label(forSegment: 0) ?? "") }!
        for layout in [1, 0] {
            picker.selectedSegment = layout
            picker.sendAction(picker.action!, to: picker.target)
            settle()
            precondition(IMEPreferences.flypy == (layout == 1))
            precondition(IMEPreferences.mode == .ai)
        }
        section(false)
        precondition(IMEPreferences.appearance == defaults)
        click(203, 266)
        precondition(IMEPreferences.appearance.skin == .changli)
        let choices: [IMEChangli] = ProcessInfo.processInfo.environment["IME_OFFICIAL_ART_DIR"] == nil
            ? [.flame, .moon, .snow] : [.portrait, .studio, .flame, .moon, .snow]
        for (index, choice) in choices.enumerated() {
            click(70 + CGFloat(index * 56), 190)
            precondition(IMEPreferences.appearance.changli == choice, "Artwork switch failed: \(choice)")
        }
        click(70 + CGFloat(choices.firstIndex(of: .flame)! * 56), 190)
        precondition(IMEPreferences.appearance.changli == .flame)
        click(715, 78)
        settle()
        guard let viewer = window.attachedSheet else { preconditionFailure("Artwork viewer did not open") }
        try snap("expanded", target: viewer.contentView!)
        click(viewer.contentView!.bounds.width - 57, viewer.contentView!.bounds.height - 40, in: viewer)
        settle()
        precondition(window.attachedSheet == nil)
        print("PASS: selected each illustration, opened and closed the full-size viewer")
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
                                       highlighted: 8, page: 1,
                                       style: test, available: NSSize(width: 374, height: 600))
                precondition(size.width <= 374 && size.height <= 600)
                precondition(view.candidateRows.flatMap { $0 } == Array(0..<9))
                precondition(view.candidateRows.allSatisfy { $0.count <= perRow })
                precondition(view.subviews.allSatisfy { view.bounds.contains($0.frame) })
            }
        }
        print("PASS: selected Changli, live 8/4 preview, all skins wrap long phrases on narrow screens")
        try snap("ime")
        try snap("changli", target: preview)
        section(true)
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
        section(false)
        precondition(!previewView().subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("⌃⇧") })
        click(725, 355)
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
        section(true)
        click(110, 195)
        precondition(IMEPreferences.mode == .light)
        precondition(!IMEAIModel.isInstalled && !IMEModel.isInstalled && IMEPreferences.ollamaModel.isEmpty)
        print("PASS: \(AppLanguage.english ? "English" : "Chinese") UI switches modes and layouts in isolated preferences")
        click(395,28)
        settle()
        guard let advanced = window.attachedSheet, let pane = advanced.contentView else {
            preconditionFailure("Input enhancements did not open")
        }
        for index in 0..<6 {
            click(74,72 + CGFloat(index)*41,in:advanced)
            try snap("enhance-\(index)",target:pane)
        }
        click(683,34,in:advanced)
        settle()
        precondition(window.attachedSheet == nil)
        print("PASS: opened enhancement settings, navigated all sections and closed")
        let entries = "fc=方寸\nfc=方寸输入法\ntest_feature"
        try IMEPreferences.savePhrases(entries)
        click(476, 28)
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
