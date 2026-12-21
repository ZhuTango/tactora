import AppKit

/// A listening core alone doesn't mean that any app is using the proxy.
struct ProxyMenuReading: Equatable {
    let node: String?
    let speed: String?

    init(running: Bool, stale: Bool, system: Bool, tunnel: Bool, local: Bool,
         node: String?, rates: (up: String, down: String)?) {
        let connected = running && !stale && (system || tunnel || local)
        self.node = connected ? node : nil
        speed = connected ? rates.map { "↓" + Self.compact($0.down) + " ↑" + Self.compact($0.up) } : nil
    }

    private static func compact(_ rate: String) -> String {
        let value = rate.replacingOccurrences(of: " ", with: "")
        guard value.hasSuffix("B/s") else { return value }
        let amount = value.dropLast(3)
        return String(amount) + (amount.last?.isLetter == true ? "" : "B")
    }

    // Fixed width keeps the other controls in place when the unit or digits change.
    private static let width: CGFloat = 94

    @MainActor func render(on button: StatusSegment) {
        guard node != nil || speed != nil else {
            button.image = NSImage(systemSymbolName: "network", accessibilityDescription: nil)
            button.segmentWidth = 28
            return
        }
        let label = node.map { Self.shortName($0) }
        if let label, let speed {
            button.image = ToolIcon.readingsImage([(label, speed)], fixedWidth: Self.width)
        } else {
            button.image = nil
            button.attributedTitle = NSAttributedString(string: label ?? speed ?? "", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.black
            ])
        }
        button.segmentWidth = Self.width + 8
    }

    // Keep both the region and the node number. The host's tooltip has the full name.
    @MainActor private static func shortName(_ name: String) -> String {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        // Color flags are solid blocks in a template image. Use the region code instead.
        let plain = name.map { character -> String in
            let scalars = character.unicodeScalars
            if scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) {
                return String(scalars.compactMap { Unicode.Scalar($0.value - 0x1F1E6 + 65).map(Character.init) })
            }
            return String(character)
        }.joined()
        let text = plain.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        func fits(_ string: String) -> Bool {
            (string as NSString).size(withAttributes: [.font: font]).width <= width
        }
        if fits(text) { return text }
        for n in stride(from: min(text.count - 1, 18), through: 1, by: -1) {
            let tail = n / 3
            let candidate = String(text.prefix(n - tail)) + "…" + text.suffix(tail)
            if fits(candidate) { return candidate }
        }
        return "…"
    }
}
