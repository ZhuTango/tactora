import AppKit
import Carbon.HIToolbox

enum IMEKey: Equatable {
    case pass, finishAndPass, escape, commitRaw, acceptAI, wait
    case send(Int), select(Int), moveRow(forward: Bool), rewrite(IMEAIAction)

    // Option-key events may carry a symbol instead of a digit. Identify the physical
    // keys, and keep other shortcuts (including Option + arrows) available to the app.
    static func resolve(code: Int, text: String, flags: NSEvent.ModifierFlags, composing: Bool,
                        ai: Bool, waiting: Bool, previewing: Bool, appearance: IMEAppearance) -> Self {
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        if ai && composing && modifiers == .option {
            switch code {
            case kVK_ANSI_1: return .rewrite(.correct)
            case kVK_ANSI_2: return .rewrite(.polish)
            case kVK_ANSI_3: return .rewrite(.translate)
            default: break
            }
        }
        if !modifiers.isDisjoint(with: [.command, .control, .option]) || flags.contains(.capsLock) {
            return composing ? .finishAndPass : .pass
        }
        if composing {
            switch code {
            case kVK_Escape: return .escape
            case kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter:
                if waiting { return .wait }
                if previewing { return .acceptAI }
                return code == kVK_Space ? .send(0x20) : .commitRaw
            case kVK_Delete: return .send(0xff08)
            case kVK_UpArrow, kVK_LeftArrow: return .send(0xff52)
            case kVK_DownArrow, kVK_RightArrow: return .send(0xff54)
            case kVK_PageUp: return .send(0xff55)
            case kVK_PageDown: return .send(0xff56)
            default: break
            }
            if appearance.anglePaging {
                let previous = text == "<" || (modifiers == .shift && code == kVK_ANSI_Comma)
                let next = text == ">" || (modifiers == .shift && code == kVK_ANSI_Period)
                if previous || next { return waiting || previewing ? .wait : .moveRow(forward: next) }
            }
            if appearance.equalsPaging {
                if text == "-" { return .send(0xff55) }
                if text == "=" { return .send(0xff56) }
            }
            if appearance.commaPaging && modifiers.isEmpty {
                if text == "," { return .send(0xff55) }
                if text == "." { return .send(0xff56) }
            }
            if let index = Int(text), (1...9).contains(index) { return .select(index - 1) }
        }
        guard text.utf8.count == 1, let ascii = text.utf8.first, (33...126).contains(ascii) else {
            return composing ? .finishAndPass : .pass
        }
        if !composing {
            // Normal English capitals and numbers should not start a marked range.
            if (65...90).contains(ascii) || (48...57).contains(ascii) { return .pass }
        }
        return .send(Int(ascii))
    }
}
