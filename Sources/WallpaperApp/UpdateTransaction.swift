import AppKit

/// The running app, installer and replacement app rendezvous in a private
/// directory next to the installation. No subscription data enters the plan.
struct UpdatePlan: Codable {
    let version: String
    let build: Int
    let lease: ProxyUpdateLease?
    let english: Bool
}

struct UpdateTransaction {
    let installed: URL
    let id: UUID
    var parent: URL { installed.deletingLastPathComponent() }
    var stage: URL { parent.appendingPathComponent(".tactora-update-" + id.uuidString, isDirectory: true) }
    var candidate: URL { stage.appendingPathComponent("方寸.app", isDirectory: true) }
    var planFile: URL { stage.appendingPathComponent("plan.json") }
    var lockFile: URL { parent.appendingPathComponent(".tactora-upgrade.lock") }

    func plan() throws -> UpdatePlan {
        try JSONDecoder().decode(UpdatePlan.self, from: Data(contentsOf: planFile))
    }

    func signal(_ name: String, _ value: String = "1") throws {
        try Data(value.utf8).write(to: stage.appendingPathComponent(name), options: .atomic)
    }

    func read(_ name: String) -> String? {
        try? String(contentsOf: stage.appendingPathComponent(name), encoding: .utf8)
    }

    // The lock dies with the helper, so a crash cannot block the next launch.
    func acquire() throws -> FileHandle {
        let fd = open(lockFile.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(id.uuidString.utf8))
        return handle
    }

    static func active(for app: URL) -> Self? {
        let lock = Self(installed: app, id: UUID()).lockFile
        let fd = open(lock.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) != 0, errno == EWOULDBLOCK,
              let value = try? String(contentsOf: lock, encoding: .utf8),
              let id = UUID(uuidString: value) else { return nil }
        return Self(installed: app, id: id)
    }
}

@MainActor
final class UpdatePanel: NSObject {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 402, height: 102),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let cancelButton = NSButton()
    var onCancel: (() -> Void)?

    override init() {
        super.init()
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        message.frame = NSRect(x: 22, y: 38, width: 358, height: 43)
        progress.controlSize = .small
        progress.frame = NSRect(x: 22, y: 22, width: 358, height: 12)
        cancelButton.bezelStyle = .rounded
        cancelButton.frame = NSRect(x: 304, y: 10, width: 82, height: 32)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        for view in [message, progress, cancelButton] as [NSView] { panel.contentView?.addSubview(view) }
        panel.center()
    }

    @objc private func cancel() {
        cancelButton.isEnabled = false
        onCancel?()
    }

    func show(_ title: String, _ detail: String, cancel: String? = nil) {
        panel.title = title
        message.stringValue = detail
        cancelButton.title = cancel ?? ""
        cancelButton.isHidden = cancel == nil
        cancelButton.isEnabled = true
        progress.frame.size.width = cancel == nil ? 358 : 276
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        panel.orderFrontRegardless()
    }

    func downloaded(_ amount: Int64, of total: Int64) {
        guard total > 0 else { return }
        progress.isIndeterminate = false
        progress.maxValue = Double(total)
        progress.doubleValue = Double(amount)
    }

    func finish(_ title: String, _ detail: String) {
        show(title, detail)
        downloaded(1, of: 1)
    }

    func hide() { panel.orderOut(nil) }
}
