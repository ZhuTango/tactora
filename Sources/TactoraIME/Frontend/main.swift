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
withExtendedLifetime(server) { application.run() }
