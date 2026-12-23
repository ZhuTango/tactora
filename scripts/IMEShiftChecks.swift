import AppKit
import Carbon.HIToolbox

@main struct IMEShiftChecks {
    static func main() {
        var tap = ShiftStateFallback()
        func edge(_ time: Double, _ flags: CGEventFlags, _ sequence: UInt32,
                  keys: UInt32 = 0, mouse: UInt32 = 0, expected: Bool = false) {
            let accepted = tap.observe(flags, stamp: time, changes: sequence, keys: keys, clicks: mouse)
            precondition(accepted == expected, "unexpected modifier transition at \(time)")
        }
        edge(0, [], 0)
        edge(0.05, .maskShift, 1)
        edge(0.13, [], 2, expected:true)
        edge(0.15, [], 2)
        edge(0.18, .maskShift, 3)
        edge(0.24, [], 4, expected:true)
        edge(0.3, .maskShift, 5)
        edge(0.8, [], 6)
        edge(1, .maskShift, 7)
        edge(1.1, [], 8, keys:1)
        edge(1.2, .maskShift, 9, keys:1)
        edge(1.3, [], 10, keys:1,mouse:1)
        edge(1.4, .maskShift, 11)
        edge(1.5, [], 14) // Another modifier was pressed and released in between.
        edge(1.6, [.maskShift,.maskCommand], 15)
        edge(1.7, .maskShift, 16)
        edge(1.8, [], 17)
        edge(2, .maskShift, 18)
        tap = ShiftStateFallback()
        edge(2.1, [], 19)
        // Never arm if the first sample after activation already contains Shift.
        tap = ShiftStateFallback()
        edge(2.2, .maskShift, 20)
        edge(2.3, [], 21)
        edge(3, .maskShift, 22)
        edge(3.1, [], 23, expected:true)
        var gate = ShiftDeliveryGate()
        precondition(gate.claim(23, at:3.1))
        precondition(!gate.claim(23, at:3.14))
        precondition(gate.claim(25, at:3.21))
        precondition(!gate.claim(26, at:3.215))
        print("PASS: Shift without client modifier events, focus, chords, holds, mouse and duplicate delivery")
    }
}
