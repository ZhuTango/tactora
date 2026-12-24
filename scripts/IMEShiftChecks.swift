import AppKit
import Carbon.HIToolbox

@main struct IMEShiftChecks {
    static func main() {
        var tap = ShiftStateFallback()
        func edge(_ time: Double, _ flags: CGEventFlags, _ sequence: UInt32,
                  keys: UInt32 = 0, mouse: UInt32 = 0, keyAfterChange: Bool = false,
                  delivery: ShiftStateFallback.Delivery? = nil, expected: Bool = false) {
            let accepted = tap.observe(flags, stamp: time, changes: sequence, keys: keys, clicks: mouse,
                                       keyAfterChange: keyAfterChange, delivery: delivery)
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

        // Shift and minus both arrived before the first 16 ms timer sample.
        // Even a client that never delivers the chord must not toggle.
        edge(4, .maskShift, 24, keys:1, keyAfterChange:true)
        edge(4.1, [], 25, keys:1)
        edge(4.2, .maskShift, 26, keys:1)
        edge(4.3, [], 27, keys:1, expected:true)

        // IMK reports the chord on the first down sample, on an unchanged
        // modifier serial, or only after the physical release.
        edge(5, .maskShift, 28, keys:2, delivery:.shifted)
        edge(5.1, [], 29, keys:2)
        edge(5.2, .maskShift, 30, keys:3)
        edge(5.2, .maskShift, 30, keys:3, delivery:.shifted)
        edge(5.3, [], 31, keys:3)
        edge(5.4, .maskShift, 32, keys:4)
        edge(5.5, [], 33, keys:4, delivery:.shifted)
        edge(5.5, [], 33, keys:4, delivery:.shifted)
        edge(5.6, .maskShift, 34, keys:4)
        edge(5.7, [], 35, keys:4, expected:true)

        // A plain letter delivered immediately after a real tap belongs to
        // the new language. An earlier key during the hold is still counted.
        edge(6, .maskShift, 36, keys:4)
        edge(6.1, [], 37, keys:5, keyAfterChange:true, delivery:.plain, expected:true)
        edge(6.2, .maskShift, 38, keys:5)
        edge(6.3, [], 39, keys:7, keyAfterChange:true, delivery:.plain)
        edge(6.4, .maskShift, 40, keys:7)
        edge(6.5, [], 41, keys:8, keyAfterChange:true, delivery:.shifted)
        edge(6.6, .maskShift, 42, keys:8)
        edge(6.7, [], 43, keys:8, expected:true)

        var native = ShiftTap.idle
        func send(_ time: Double, _ code: Int, _ flags: NSEvent.ModifierFlags, _ text: String? = nil,
                  expected: Bool = false) {
            let event = NSEvent.keyEvent(with: text == nil ? .flagsChanged : .keyDown,
                                         location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0,
                                         context: nil, characters: text ?? "", charactersIgnoringModifiers: "-",
                                         isARepeat: false, keyCode: UInt16(code))!
            precondition(native.observe(event) == expected, "unexpected native tap at \(time)")
        }
        send(7, kVK_Shift, .shift)
        send(7.03, kVK_ANSI_Minus, .shift, "_")
        send(7.07, kVK_Shift, [])
        send(7.2, kVK_ANSI_Minus, .shift, "_") // no flagsChanged from this client
        send(7.3, kVK_RightShift, .shift)
        send(7.4, kVK_RightShift, [], expected:true)

        var gate = ShiftDeliveryGate()
        precondition(gate.claim(23, at:3.1))
        precondition(!gate.claim(23, at:3.14))
        precondition(gate.claim(25, at:3.21))
        precondition(!gate.claim(26, at:3.215))
        print("PASS: Shift taps, early and late chords, immediate letters, focus, holds, mouse and duplicate delivery")
    }
}
