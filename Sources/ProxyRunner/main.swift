import Foundation
import Darwin

/// The app owns the write end of an otherwise empty pipe. Its last close
/// (including a crash) must stop this instance of the bundled core only.
@main
struct ProxyRunner {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 2, arguments[1].hasPrefix("/"),
              let executable = Bundle.main.executableURL else { exit(64) }
        let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let profile = directory.appendingPathComponent("config.yaml")
        let core = executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("mihomo")
        guard let values = try? core.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              FileManager.default.isReadableFile(atPath: profile.path) else { exit(66) }

        let child = Process()
        child.executableURL = core
        child.arguments = ["-d", directory.path, "-f", profile.path]
        child.environment = ["HOME": directory.path, "TMPDIR": directory.path, "PATH": "/usr/bin:/bin"]
        child.currentDirectoryURL = directory
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice

        let wake = DispatchSemaphore(value: 0)
        let reaped = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in
            reaped.signal()
            wake.signal()
        }
        do { try child.run() } catch { exit(69) }

        // Install signal handlers only after spawning. The core needs SIGTERM
        // delivered normally so that it can flush caches on graceful shutdown.
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { wake.signal() }
            source.resume()
            return source
        }
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .global())
        input.setEventHandler {
            var byte: UInt8 = 0
            let count = read(STDIN_FILENO, &byte, 1)
            if count == 0 || (count < 0 && errno != EINTR && errno != EAGAIN) { wake.signal() }
        }
        input.resume()
        withExtendedLifetime((signals, input)) { wake.wait() }
        input.cancel()
        if !child.isRunning { exit(child.terminationStatus == 0 ? 0 : 1) }
        child.terminate()
        if reaped.wait(timeout: .now() + 2) == .timedOut, child.isRunning {
            kill(child.processIdentifier, SIGKILL)
            if reaped.wait(timeout: .now() + 1) == .timedOut { exit(70) }
        }
    }
}
