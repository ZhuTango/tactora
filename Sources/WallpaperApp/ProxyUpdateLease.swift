import Foundation
import Darwin

/// Never serialize the controller secret, profile data or a path received from
/// another process. Only the two private FIFOs in this user's proxy directory
/// can be held by the updater. No process is ever signalled by a saved PID.
struct ProxyUpdateLease: Codable, Sendable, Equatable {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tactora/Proxy", isDirectory: true)
    }

    enum Role: String { case runner, guardProcess }

    struct Endpoint: Codable, Sendable, Equatable {
        let pid: pid_t
        let inode: ino_t

        func openWriter(_ role: Role, in directory: URL) throws -> FileHandle {
            guard pid > 1, kill(pid, 0) == 0 else { throw POSIXError(.ESRCH) }
            let (writer, actual) = try ProxyUpdateLease.writer(role, in: directory)
            guard actual == inode else { throw POSIXError(.ESTALE) }
            return writer
        }
    }

    let runner: Endpoint
    let guardProcess: Endpoint?
    // nil retains compatibility with legacy plans and upgrades with routing off.
    var routedByDaemon: Bool? = nil

    func hold() throws -> [FileHandle] { try hold(in: Self.directory) }

    func hold(in directory: URL) throws -> [FileHandle] {
        var handles = [try runner.openWriter(.runner, in: directory)]
        if let guardProcess { handles.append(try guardProcess.openWriter(.guardProcess, in: directory)) }
        return handles
    }

    fileprivate static func path(_ role: Role, in directory: URL) throws -> String {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw POSIXError(.EACCES) }
        return directory.appendingPathComponent(role.rawValue + ".fifo").path
    }

    fileprivate static func writer(_ role: Role, in directory: URL) throws -> (FileHandle, ino_t) {
        let fd = open(try path(role, in: directory), O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
              info.st_mode & 0o777 == 0o600, info.st_uid == geteuid() else { throw POSIXError(.EACCES) }
        return (handle, info.st_ino)
    }
}

/// The runner/guard still sees EOF on a crash. Only during an update does the
/// updater hold a second writer, between the two app processes' lifetimes.
final class ProxyWorker {
    let endpoint: ProxyUpdateLease.Endpoint
    private let child: Process?
    private let writer: FileHandle
    private var monitor: DispatchSourceProcess?
    private let path: String

    var isRunning: Bool { child?.isRunning ?? (kill(endpoint.pid, 0) == 0) }

    static func hasReader(_ role: ProxyUpdateLease.Role, in directory: URL) -> Bool {
        (try? ProxyUpdateLease.writer(role, in: directory)) != nil
    }

    init(starting process: Process, role: ProxyUpdateLease.Role, in directory: URL) throws {
        path = try ProxyUpdateLease.path(role, in: directory)
        if mkfifo(path, 0o600) != 0 {
            guard errno == EEXIST else { throw POSIXError(.EIO) }
            // After a crash there can be a stale FIFO. Never replace a live
            // reader, symlink, or unrelated file.
            do {
                _ = try ProxyUpdateLease.writer(role, in: directory)
                throw POSIXError(.EBUSY)
            } catch let error as POSIXError where error.code == .ENXIO {
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
                      unlink(path) == 0, mkfifo(path, 0o600) == 0 else { throw POSIXError(.EIO) }
            }
        }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        let (handle, inode) = try ProxyUpdateLease.writer(role, in: directory)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == inode, fcntl(fd, F_SETFL, 0) == 0 else {
            throw POSIXError(.EIO)
        }
        writer = handle
        process.standardInput = reader
        try process.run()
        child = process
        endpoint = .init(pid: process.processIdentifier, inode: inode)
    }

    init(resuming endpoint: ProxyUpdateLease.Endpoint, role: ProxyUpdateLease.Role, in directory: URL,
         onExit: (@Sendable () -> Void)? = nil) throws {
        path = try ProxyUpdateLease.path(role, in: directory)
        writer = try endpoint.openWriter(role, in: directory)
        self.endpoint = endpoint
        child = nil
        if let onExit {
            let source = DispatchSource.makeProcessSource(identifier: endpoint.pid, eventMask: .exit, queue: .global())
            source.setEventHandler(handler: onExit)
            monitor = source
            source.resume()
        }
    }

    deinit {
        monitor?.cancel()
        try? writer.close()
    }

    @discardableResult
    func stop() -> Int32? {
        monitor?.cancel()
        try? writer.close()
        if let child {
            child.waitUntilExit()
        } else {
            // We cannot waitpid a worker inherited from the previous app.
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        var info = stat()
        if !isRunning, lstat(path, &info) == 0, info.st_ino == endpoint.inode { unlink(path) }
        return child?.terminationReason == .exit ? child?.terminationStatus : nil
    }
}
