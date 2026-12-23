import AppKit
import InputMethodKit

let application = NSApplication.shared
guard let name = Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
      let identifier = Bundle.main.bundleIdentifier,
      let server = IMKServer(name: name, bundleIdentifier: identifier) else {
    exit(EXIT_FAILURE)
}

// Accept IMK connections immediately. Never block client event delivery on dictionary deployment.
RimeSession.prepare { }
CodexShift.shared.start()
// Warm ICU on a background queue, away from the first candidate confirmation.
DispatchQueue.global(qos: .utility).async {
    _ = "拼音".applyingTransform(.toLatin, reverse: false)
}
withExtendedLifetime(server) { application.run() }
