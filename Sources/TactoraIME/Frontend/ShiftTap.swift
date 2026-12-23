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
