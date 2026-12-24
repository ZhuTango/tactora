import Foundation

@main
enum ProxyGuard {
    static func main() throws {
        guard geteuid() == 0, CommandLine.arguments.count == 1 else { exit(77) }
        umask(0o077)
        let directory = URL(fileURLWithPath: "/var/db/local.tango.macbglive.proxy-system", isDirectory: true)
        var info = stat()
        guard (mkdir(directory.path, 0o700) == 0 || errno == EEXIST),
              lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == 0, info.st_mode & 0o077 == 0 else { exit(77) }
        let lease = try ProxyLease(directory: directory, backend: MacProxyPreferences())
        let session = ProxyRoutingSession(lease: lease)
        try? session.release()
        let daemon = RoutingDaemon(session: session)
        let listener = NSXPCListener(machServiceName: ProxyRouting.label)
        listener.setConnectionCodeSigningRequirement(try ProxyTunIdentity.requirement(ProxyTunIdentity.app))
        listener.delegate = daemon
        listener.resume()
        withExtendedLifetime((listener, daemon)) { dispatchMain() }
    }
}
