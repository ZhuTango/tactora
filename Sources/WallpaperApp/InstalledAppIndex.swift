import Foundation
import CoreServices

/// Keeps Quick Actions ready even when the panel is closed.
@MainActor
final class InstalledAppIndex {
    private let roots: [String]
    private var stream: FSEventStreamRef?
    private var scan: Task<Void, Never>?
    private var scanAgain = false
    private var lastScan = Date.distantPast
    private(set) var apps: [SwitcherApp] = []
    var onChange: (() -> Void)?

    init(roots: [String] = AppSwitcher.applicationRoots) {
        self.roots = roots
    }

    func refreshIfNeeded() {
        guard scan == nil else { return }
        // Recheck on presentation if monitoring failed or events may have been missed.
        if stream != nil, Date().timeIntervalSince(lastScan) < 60 { return }
        if stream == nil { startWatching() }
        rescan()
    }

    func stop() {
        if let stream { Self.releaseStream(stream); self.stream = nil }
        scan?.cancel()
        scan = nil
        scanAgain = false
        lastScan = .distantPast
        apps = []
    }

    private func rescan() {
        // A bundle can finish copying after its directory was already enumerated.
        guard scan == nil else { scanAgain = true; return }
        let roots = self.roots
        scan = Task { [weak self] in
            let discovered = await Task.detached(priority: .utility) { AppSwitcher.discover(in: roots) }.value
            guard let self, !Task.isCancelled else { return }
            self.scan = nil
            self.lastScan = Date()
            if self.apps != discovered {
                self.apps = discovered
                self.onChange?()
            }
            if self.scanAgain {
                self.scanAgain = false
                self.rescan()
            }
        }
    }

    // FSEvents retains the callback context, never the index that owns the stream.
    private final class Target {
        weak var index: InstalledAppIndex?
    }

    // FSEvents supplies directory paths. Ignore runtime writes such as Contents/Logs.
    nonisolated static func affectsInventory(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let bundle = parts.lastIndex(where: { $0.lowercased().hasSuffix(".app") }) else { return true }
        let inside = parts.dropFirst(bundle + 1)
        return inside.isEmpty || inside == ["Contents"] || inside == ["Contents", "Resources"]
            || inside == ["Wrapper"] || inside.last?.hasSuffix(".lproj") == true
    }

    private func startWatching() {
        guard !roots.isEmpty else { return }
        let target = Target()
        target.index = self
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(target).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<Target>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                if let info { Unmanaged<Target>.fromOpaque(info).release() }
            }, copyDescription: nil)
        let paths = roots.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        // Directory events also cover nested installs and late writes to Contents/Resources.
        let stream = withExtendedLifetime(target) {
            FSEventStreamCreate(nil, { stream, info, count, paths, flags, _ in
                guard let info else { return }
                let directories = unsafeBitCast(paths, to: NSArray.self) as! [String]
                let recovery = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
                guard (0..<count).contains(where: {
                    flags[$0] & recovery != 0 || InstalledAppIndex.affectsInventory(directories[$0])
                }) else { return }
                let target = Unmanaged<Target>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated {
                    guard let index = target.index, index.stream == stream else { return }
                    index.rescan()
                }
            }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
               0.2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes))
        }
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
    }

    private nonisolated static func releaseStream(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit {
        scan?.cancel()
        if let stream { Self.releaseStream(stream) }
    }
}
