import Foundation
import Darwin

/// The app owns the write end of an otherwise empty pipe. Its last close
/// (including a crash) must stop this instance of the bundled core only.
@main
struct ProxyRunner {
    static func main() {
        let arguments = CommandLine.arguments
        let tun = arguments.count == 3 && ["--tun", "--tun-worker"].contains(arguments[2])
        guard (arguments.count == 2 || tun), arguments[1].hasPrefix("/"),
              let executable = Bundle.main.executableURL else { exit(64) }
        let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let profile = directory.appendingPathComponent("config.yaml")
        let core = executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("mihomo")
        guard let values = try? core.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              FileManager.default.isReadableFile(atPath: profile.path) else { exit(66) }

        let parameters = ["-d", directory.path, "-f", profile.path]
        if tun {
            // Foundation transfers the signed daemon's descriptor as a standard
            // handle. Remap to fd 3 in the worker *before* exec; logs never
            // share a descriptor with the actual user-space packet stream.
            var name = [CChar](repeating: 0, count: Int(IFNAMSIZ) + 1)
            var length = socklen_t(IFNAMSIZ)
            guard geteuid() != 0, getsockopt(STDERR_FILENO, SYSPROTO_CONTROL, 2, &name, &length) == 0,
                  String(cString: name).hasPrefix("utun") else { exit(77) }
            if arguments[2] == "--tun-worker" {
                guard dup2(STDERR_FILENO, 3) == 3, dup2(STDIN_FILENO, STDERR_FILENO) == STDERR_FILENO else { exit(69) }
                var argv = ([core.path] + parameters).map { strdup($0) } + [nil]
                execv(core.path, &argv)
                exit(69)
            }
        }
        let child = Process()
        child.executableURL = tun ? executable : core
        child.arguments = tun ? [directory.path, "--tun-worker"] : parameters
        child.environment = ["HOME": directory.path, "TMPDIR": directory.path, "PATH": tun ? "/var/empty" : "/usr/bin:/bin"]
        child.currentDirectoryURL = directory
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = tun ? FileHandle.standardOutput : FileHandle.nullDevice
        child.standardError = tun ? FileHandle.standardError : FileHandle.nullDevice

        let wake = DispatchSemaphore(value: 0)
        let reaped = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in
            reaped.signal()
            wake.signal()
        }
        do { try child.run() } catch { exit(69) }
        if tun { close(STDERR_FILENO) }

        // Install signal handlers only after spawning. The core needs SIGTERM
        // delivered normally so that it can flush caches on graceful shutdown.
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { wake.signal() }
            source.resume()
            return source
        }
        // Darwin's DispatchSourceRead may miss EOF on an empty named FIFO.
        // A blocking read wakes on the last writer, including an updater that
        // temporarily owns the pipe between the old and new app processes.
        DispatchQueue.global().async {
            var byte: UInt8 = 0
            while true {
                let count = read(STDIN_FILENO, &byte, 1)
                if count == 0 || (count < 0 && errno != EINTR) { break }
            }
            wake.signal()
        }
        withExtendedLifetime(signals) { wake.wait() }
        if !child.isRunning { exit(child.terminationStatus == 0 ? 0 : 1) }
        child.terminate()
        if reaped.wait(timeout: .now() + 2) == .timedOut, child.isRunning {
            kill(child.processIdentifier, SIGKILL)
            if reaped.wait(timeout: .now() + 1) == .timedOut { exit(70) }
        }
    }
}
