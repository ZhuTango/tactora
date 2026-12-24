import AppKit
import Carbon.HIToolbox

/// Restrict the compatibility path to a foreground Codex window with
/// Tactora selected. Other clients keep ordinary IMK delivery.
final class CodexShift: NSObject {
    static let shared = CodexShift()
    static let target = "com.openai.codex"
    weak var composition: IMEComposition?
    private var timer: Timer?
    private var fallback = ShiftStateFallback()
    private var gate = ShiftDeliveryGate()
    private var lastChange: UInt32?
    private var hint: CandidatePanel?

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification,
                      NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(refresh), name: event, object: nil)
        }
        for event in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(stop), name: event, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refresh),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately)
        refresh()
    }

    private var selected: Bool {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.target,
              let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return false }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String ==
            "local.tango.macbglive.inputmethod.Tactora.pinyin"
    }

    @objc private func stop() {
        timer?.invalidate()
        timer = nil
        fallback = ShiftStateFallback()
        lastChange = nil
        hint?.dismiss()
    }

    @objc private func refresh() {
        stop()
        guard selected else { return }
        let source = Timer(timeInterval: 0.016, repeats: true) { [weak self] _ in self?.sample() }
        source.tolerance = 0.003
        timer = source
        RunLoop.main.add(source, forMode: .common)
        sample()
    }

    private func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }

    /// A letter can reach IMK before the first timer tick after Shift-up.
    /// Reconcile that edge first so the first English letter is passed through.
    func beforeKeyDown(shifted: Bool) {
        if timer != nil { sample(delivery: shifted ? .shifted : .plain) }
    }

    private func sample(delivery: ShiftStateFallback.Delivery? = nil) {
        let changes = count(.flagsChanged)
        // A chord can reach IMK after the timer has sampled Shift-down.
        // Cancel that tap even when the modifier serial has not changed.
        guard lastChange != changes || delivery == .shifted else { return }
        lastChange = changes
        guard selected else { stop(); return }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let now = ProcessInfo.processInfo.systemUptime
        let changeAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged)
        let clicks = count(.leftMouseDown) &+ count(.rightMouseDown) &+ count(.otherMouseDown)
        guard !IsSecureEventInputEnabled(), NSEvent.pressedMouseButtons == 0 else {
            fallback = ShiftStateFallback()
            return
        }
        let keys = count(.keyDown)
        let keyAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        guard fallback.observe(flags, stamp: now - changeAge, changes: changes, keys: keys, clicks: clicks,
                               keyAfterChange: keyAge <= changeAge, delivery: delivery),
              gate.claim(changes, at: now) else { return }
        if let composition {
            composition.toggleLanguage()
        } else {
            // Codex may not create an IMK client until the first printable key.
            let english = IMEComposition.toggleUnfocusedCodexLanguage()
            let panel = hint ?? CandidatePanel()
            hint = panel
            panel.showLanguage(english: english, caret: .zero, clientLevel: 0, appearance: IMEPreferences.appearance)
        }
    }

    func claimNativeTap() -> Bool {
        guard timer != nil else { return true }
        return gate.claim(count(.flagsChanged), at: ProcessInfo.processInfo.systemUptime)
    }
}
