import Foundation
import Combine
import Darwin

extension ProxyLog {
    func matches(level: String, query: String) -> Bool {
        (level.isEmpty || level == self.level) && (query.isEmpty || message.localizedCaseInsensitiveContains(query))
    }
}

/// A single, explicitly started recording. Never opens existing files or follows
/// symbolic links. No file is created by log collection or traffic sampling.
private final class ProxyRecorder: @unchecked Sendable {
    enum Failure: Error { case create, size, write }
    private let file: FileHandle
    private let queue = DispatchQueue(label: "Tactora.ProxyRecorder", qos: .utility)
    private let pending = DispatchSemaphore(value: 8)
    private let failed: @Sendable (Failure) -> Void
    // Both properties below are confined to queue.
    private var bytes = 0
    private var closed = false

    init(url: URL, failed: @escaping @Sendable (Failure) -> Void) throws {
        guard url.isFileURL else { throw Failure.create }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.create }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        self.failed = failed
    }

    func write(logs: [ProxyLog] = [], connections: [ProxyConnection] = []) {
        guard !logs.isEmpty || !connections.isEmpty else { return }
        guard pending.wait(timeout: .now()) == .success else { failed(.write); return }
        queue.async { [self] in
            defer { pending.signal() }
            guard !closed else { return }
            let formatter = ISO8601DateFormatter()
            let now = formatter.string(from: Date())
            func line(_ record: [String: Any]) throws {
                var data = try JSONSerialization.data(withJSONObject: record)
                data.append(10)
                guard bytes + data.count <= 10 * 1024 * 1024 else { throw Failure.size }
                try file.write(contentsOf: data)
                bytes += data.count
            }
            do {
                for log in logs {
                    try line(["type": "log", "date": formatter.string(from: log.date),
                              "level": log.level, "message": log.message])
                }
                for row in connections {
                    try line(["type": "connection", "date": now, "id": row.id, "app": row.app, "network": row.network,
                              "host": row.host, "ip": row.destinationIP, "port": row.destinationPort, "route": row.chains,
                              "rule": row.rule, "upload": row.upload, "download": row.download])
                }
            } catch {
                try? file.close()
                closed = true
                failed((error as? Failure) ?? .write)
            }
        }
    }

    func finish() {
        queue.sync {
            guard !closed else { return }
            closed = true
            do { try file.close() } catch { failed(.write) }
        }
    }
}

@MainActor
final class ProxyActivity: ObservableObject {
    static let capacity = 500
    @Published private(set) var logs: [ProxyLog] = []
    @Published private(set) var reconnecting = false
    @Published private(set) var saving = false
    @Published private(set) var storageError = false
    private weak var api: ProxyAPI?
    private var stream: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var buffered: [ProxyLog] = []
    private var recorder: ProxyRecorder?
    private var recordingID = UUID()
    private var previous: [String: ProxyConnection] = [:]

    func update(api: ProxyAPI?, connections: [ProxyConnection]) {
        if self.api !== api {
            shutdown()
            self.api = api
            if let api {
                stream = Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            try await api.streamLogs { [weak self] log in
                                await self?.receive(log, from: api)
                            }
                        } catch {}
                        guard !Task.isCancelled, let self, self.api === api else { return }
                        self.reconnecting = true
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                }
            }
        }
        guard let recorder else { return }
        let changed = connections.filter { previous[$0.id] != $0 }
        previous = Dictionary(connections.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        recorder.write(connections: changed)
    }

    private func receive(_ event: ProxyLog, from api: ProxyAPI) {
        guard api === self.api, !Task.isCancelled else { return }
        if reconnecting { reconnecting = false }
        buffered.append(event)
        if buffered.count >= Self.capacity { flush(); return }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { self?.flush() }
        }
    }

    private func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard !buffered.isEmpty else { return }
        recorder?.write(logs: buffered)
        logs = Array((logs + buffered).suffix(Self.capacity))
        buffered.removeAll(keepingCapacity: true)
    }

    func clear() {
        flush()
        logs.removeAll()
    }

    /// The caller must first obtain a file from the user via NSSavePanel.
    func beginSaving(to url: URL) throws {
        guard api != nil, recorder == nil else { throw ProxyRecorder.Failure.create }
        flush() // Do not include any events that occurred before consent.
        let id = UUID()
        recorder = try ProxyRecorder(url: url) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.recordingID == id else { return }
                self.endSaving()
                self.storageError = true
            }
        }
        recordingID = id
        storageError = false
        saving = true
    }

    func endSaving() {
        flush()
        recorder?.finish()
        recorder = nil
        previous.removeAll()
        saving = false
    }

    func shutdown() {
        stream?.cancel()
        stream = nil
        endSaving()
        api = nil
        reconnecting = false
        logs.removeAll()
    }

    deinit { stream?.cancel(); flushTask?.cancel() }
}
