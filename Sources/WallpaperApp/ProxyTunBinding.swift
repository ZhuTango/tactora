import Foundation

/// Pin the primary core's egress on every profile reload while TUN is active.
enum ProxyTunBinding {
    private static let lock = NSLock()
    private static var current: String?
    static var interfaceName: String? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
