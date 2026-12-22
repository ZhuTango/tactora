import AppKit
import Carbon.HIToolbox

// Opt-in test. Run only with an unlocked GUI session and the input source
// already enabled. All synthetic events go directly to our own NSTextView.
@main struct IMELiveChecks {
    private enum Failure: Error {
        case unavailable
        case failed(String)
    }
    private static let targetID = "local.tango.macbglive.inputmethod.Tactora.pinyin"

    private static func identifier(_ source: TISInputSource) -> String? {
        guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func currentID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return identifier(source)
    }

    @MainActor static func main() {
        do {
            try verify()
            print("IME live check passed. Marked text, Escape and Chinese insertion verified. Prior input source restored.")
        } catch Failure.unavailable {
            fputs("Tactora Pinyin is not enabled. No input source was changed.\n", stderr)
            exit(77)
        } catch {
            fputs("IME live check failed. \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor private static func verify() throws {
        let filters = [kTISPropertyInputSourceID as String: targetID as Any,
                       kTISPropertyInputSourceIsSelectCapable as String: true,
                       kTISPropertyInputSourceIsEnabled as String: true]
        guard let list = TISCreateInputSourceList(filters as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              let target = list.first else { throw Failure.unavailable }
        guard let previous = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let previousID = identifier(previous) else {
            throw Failure.failed("Cannot identify the original input source")
        }

        let originalApp = NSWorkspace.shared.frontmostApplication
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 110),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "方寸输入法 · 临时输入测试"
        window.center()
        let editor = NSTextView(frame: window.contentView!.bounds)
        editor.isRichText = false
        editor.textContainerInset = NSSize(width: 20, height: 20)
        editor.font = .systemFont(ofSize: 20)
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        window.contentView = editor

        // Forward only window/application lifecycle events while IMK connections
        // and marked text settle. Never post keystrokes to the event stream.
        func pump(_ duration: TimeInterval) {
            let end = Date().addingTimeInterval(duration)
            while Date() < end {
                if let event = app.nextEvent(matching: [.appKitDefined, .applicationDefined, .systemDefined],
                                             until: min(end, Date().addingTimeInterval(0.02)),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
                app.updateWindows()
            }
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(3)
            while !condition() && Date() < end { pump(0.02) }
            return condition()
        }
        func focused() -> Bool {
            app.isActive && window.isKeyWindow && window.firstResponder === editor
        }
        func send(_ text: String, _ key: Int, flags: NSEvent.ModifierFlags = []) throws {
            guard focused(), currentID() == targetID,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: text, charactersIgnoringModifiers: text,
                                               isARepeat: false, keyCode: UInt16(key)) else {
                throw Failure.failed("The test editor lost focus or input source")
            }
            editor.keyDown(with: event)
            pump(0.05)
        }

        var restored = false
        do {
            defer {
                editor.inputContext?.discardMarkedText()
                if currentID() != previousID { _ = TISSelectInputSource(previous) }
                restored = wait { currentID() == previousID }
                window.close()
                if app.isActive { _ = originalApp?.activate(options: []) }
                if !restored { fputs("The original input source could not be restored.\n", stderr) }
            }

            app.finishLaunching()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(editor)
            if #available(macOS 14, *) { app.activate() } else { app.activate(ignoringOtherApps: true) }
            guard wait(focused) else { throw Failure.failed("The test editor could not receive focus") }
            editor.inputContext?.activate()
            guard TISSelectInputSource(target) == noErr, wait({ currentID() == targetID }) else {
                throw Failure.failed("macOS did not select Tactora Pinyin")
            }
            pump(0.3)
            try send("n", kVK_ANSI_N)
            guard wait({ editor.hasMarkedText() }) else { throw Failure.failed("No marked text after n") }
            try send("\u{1b}", kVK_Escape)
            guard wait({ !editor.hasMarkedText() && editor.string.isEmpty }) else {
                throw Failure.failed("Escape did not discard marked text")
            }
            // 'ni' works in both full Pinyin and Xiaohe double Pinyin. The
            // first candidate may vary with the existing user dictionary.
            try send("n", kVK_ANSI_N)
            try send("i", kVK_ANSI_I)
            guard editor.hasMarkedText() else { throw Failure.failed("No marked text before selection") }
            // Opt-in for the 8-candidate, 4-per-row configuration with < > enabled.
            if CommandLine.arguments.contains("--rows") {
                for (key, code) in [(">", kVK_ANSI_Period), ("<", kVK_ANSI_Comma)] {
                    try send(key, code, flags: .shift)
                    guard editor.hasMarkedText() else { throw Failure.failed("Row navigation ended composition") }
                }
                try send("8", kVK_ANSI_8)
                guard wait({ !editor.hasMarkedText() && editor.string.range(of: #"^\p{Han}+$"#, options: .regularExpression) != nil })
                else { throw Failure.failed("Candidate 8 did not commit Chinese") }
                print("PASS: shifted punctuation preserved composition, number 8 inserted Chinese")
                editor.string = ""
                try send("n", kVK_ANSI_N)
                try send("i", kVK_ANSI_I)
                try send(">", kVK_ANSI_Period, flags: .shift)
            }
            try send(" ", kVK_Space)
            guard wait({ !editor.hasMarkedText() && editor.string.range(of: #"\p{Han}"#, options: .regularExpression) != nil }) else {
                throw Failure.failed("Space did not insert a Chinese candidate")
            }
        }
        guard restored else { throw Failure.failed("Input source restoration failed") }
    }
}
