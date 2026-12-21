import Foundation

@main
enum ProxyGuard {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, let port = Int(args[2]), isatty(STDIN_FILENO) == 0 else {
            exit(ProxySystemError.helper.rawValue)
        }
        exit(ProxyLease.runGuard(directory: URL(fileURLWithPath: args[1]), port: port,
                                 backend: MacProxyPreferences()))
    }
}
