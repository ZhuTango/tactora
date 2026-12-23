import AppKit
import Carbon.HIToolbox

// AppKit reports both edges of either Shift key as flagsChanged. Its
// aggregate shift flag stays set until the last physical Shift is up.
enum ShiftTap {
    case idle
    case pressed(UInt16, TimeInterval)
    case blocked

    mutating func observe(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard event.type == .flagsChanged,
              event.keyCode == kVK_Shift || event.keyCode == kVK_RightShift else {
            self = flags.contains(.shift) ? .blocked : .idle
            return false
        }
        if flags.contains(.shift) {
            if case .idle = self, flags == .shift {
                self = .pressed(event.keyCode, event.timestamp)
            } else {
                self = .blocked
            }
            return false
        }
        defer { self = .idle }
        guard flags.isEmpty, case let .pressed(key, start) = self, key == event.keyCode else { return false }
        return (0...0.4).contains(event.timestamp - start)
    }
}

// Some editors don't forward modifier-only events to InputMethodKit.
// Compare session counters at the two edges. This requires no global key
// event tap, text access or additional Accessibility permission.
struct ShiftStateFallback {
    private var previous: Bool?
    private var down: (time: Double, changes: UInt32, keys: UInt32, clicks: UInt32)?

    mutating func observe(_ flags: CGEventFlags, stamp: Double, changes: UInt32,
                          keys: UInt32, clicks: UInt32) -> Bool {
        let shift = flags.contains(.maskShift)
        defer { previous = shift }
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskAlphaShift, .maskSecondaryFn]
        if !flags.isDisjoint(with: modifiers) { down = nil; return false }
        guard let previous, previous != shift else { return false }
        if shift {
            down = (stamp, changes, keys, clicks)
            return false
        }
        defer { down = nil }
        guard let down, changes == down.changes &+ 1,
              keys == down.keys, clicks == down.clicks else { return false }
        return (0...0.4).contains(stamp - down.time)
    }
}

struct ShiftDeliveryGate {
    private var previous: (UInt32, Double)?

    mutating func claim(_ serial: UInt32, at now: Double) -> Bool {
        if let (last, time) = previous, last == serial || now - time < 0.035 { return false }
        previous = (serial, now)
        return true
    }
}
