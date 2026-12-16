import AppKit

/// Capture a specific live instance, never a historical app name or a list of helper PIDs.
@MainActor
struct ActivityQuitTarget: Identifiable {
    let id: pid_t
    let name: String
    let url: URL
    let launched: Date
    private let instance: NSRunningApplication

    init?(_ app: NSRunningApplication, group: ActivityGroup) {
        guard app.activationPolicy == .regular, !app.isTerminated,
              app.processIdentifier > 1, app.processIdentifier != getpid(),
              group.pids.contains(app.processIdentifier),
              let url = app.bundleURL?.standardizedFileURL, url.path == group.id,
              url.pathExtension == "app", url != Bundle.main.bundleURL.standardizedFileURL,
              app.bundleIdentifier != "com.apple.finder",
              let launched = app.launchDate else { return nil }
        self.id = app.processIdentifier
        self.name = app.localizedName ?? group.name
        self.url = url
        self.launched = launched
        self.instance = app
    }

    static func targets(_ groups: [ActivityGroup]) -> [String: [Self]] {
        let byPath = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let live = NSWorkspace.shared.runningApplications.compactMap { app -> Self? in
            guard let path = app.bundleURL?.standardizedFileURL.path, let group = byPath[path] else { return nil }
            return Self(app, group: group)
        }
        return Dictionary(grouping: live, by: { $0.url.path })
    }

    enum Result { case exited, changed, refused, pending }

    func forceQuit() async -> Result {
        guard !instance.isTerminated, let live = NSRunningApplication(processIdentifier: id),
              live.isEqual(instance), live.launchDate == launched, live.activationPolicy == .regular,
              live.bundleURL?.standardizedFileURL == url else { return .changed }
        guard live.forceTerminate() else { return .refused }
        for _ in 0..<30 {
            if live.isTerminated { return .exited }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return live.isTerminated ? .exited : .pending
    }
}
