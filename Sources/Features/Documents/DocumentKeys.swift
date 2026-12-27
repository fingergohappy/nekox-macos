import AppKit
import Carbon.HIToolbox

enum DocumentCommand: Equatable {
    /// Named as in viewer.js.
    case move(String)
    case find
    case findStep(Int)
    case endFind
    /// Back to the document, where n and N go on.
    case confirmFind
    case selectTab(Int)
    case cycleTab(Int)
    case closeTab
    case refresh
    case zoom(Int)
    case edit
    case save
    /// The document in the user's own Neovim.
    case nvim
}

/// The keys of the document window. Physical ones, as in the sidebar, so that they work with a Chinese input method.
struct DocumentKeys {
    enum Outcome: Equatable {
        case command(DocumentCommand)
        /// The first key of two.
        case waiting
        case ignored
    }

    private var first: (key: Int, time: TimeInterval)?

    /// `isEditing` is for the editor, which gets every key that is not for the window.
    mutating func read(_ key: KeyEventSnapshot, isTyping: Bool, isEditing: Bool = false, time: TimeInterval) -> Outcome {
        let mods = key.modifierFlags.intersection([.command, .shift, .option, .control])
        let code = Int(key.keyCode)
        let before = first.flatMap { time - $0.time < 1 ? $0.key : nil }
        first = nil
        if key.hasMarkedText { return .ignored }

        if mods.contains(.command) { return Self.withCommand(code, mods).map(Outcome.command) ?? .ignored }
        if mods == [.control], code == kVK_Tab { return .command(.cycleTab(1)) }
        if mods == [.control, .shift], code == kVK_Tab { return .command(.cycleTab(-1)) }
        if isEditing, !isTyping { return .ignored }
        if isTyping {
            switch (code, mods) {
            case (kVK_Escape, []): return .command(.endFind)
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): return .command(.confirmFind)
            default: return .ignored
            }
        }

        if let before {
            switch (before, code, mods) {
            case (kVK_ANSI_G, kVK_ANSI_G, []): return .command(.move("top"))
            case (kVK_ANSI_G, kVK_ANSI_T, []): return .command(.cycleTab(1))
            case (kVK_ANSI_G, kVK_ANSI_T, [.shift]): return .command(.cycleTab(-1))
            case (kVK_ANSI_RightBracket, kVK_ANSI_RightBracket, []): return .command(.move("nextHeading"))
            case (kVK_ANSI_LeftBracket, kVK_ANSI_LeftBracket, []): return .command(.move("previousHeading"))
            default: break
            }
        }
        if mods.isEmpty, [kVK_ANSI_G, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket].contains(code) {
            first = (code, time)
            return .waiting
        }
        return Self.plain(code, mods).map(Outcome.command) ?? .ignored
    }

    private static func plain(_ code: Int, _ mods: NSEvent.ModifierFlags) -> DocumentCommand? {
        switch (code, mods) {
        case (kVK_ANSI_J, []), (kVK_DownArrow, []), (kVK_ANSI_E, [.control]): .move("down")
        case (kVK_ANSI_K, []), (kVK_UpArrow, []), (kVK_ANSI_Y, [.control]): .move("up")
        case (kVK_ANSI_D, []), (kVK_ANSI_D, [.control]): .move("halfDown")
        case (kVK_ANSI_U, []), (kVK_ANSI_U, [.control]): .move("halfUp")
        case (kVK_ANSI_F, [.control]), (kVK_Space, []), (kVK_PageDown, []): .move("pageDown")
        case (kVK_ANSI_B, [.control]), (kVK_Space, [.shift]), (kVK_PageUp, []): .move("pageUp")
        case (kVK_ANSI_G, [.shift]), (kVK_End, []): .move("bottom")
        case (kVK_Home, []): .move("top")
        case (kVK_ANSI_Slash, []): .find
        case (kVK_ANSI_N, []): .findStep(1)
        case (kVK_ANSI_N, [.shift]): .findStep(-1)
        case (kVK_Escape, []): .endFind
        case (kVK_ANSI_R, []): .refresh
        case (kVK_ANSI_Q, []): .closeTab
        case (kVK_ANSI_E, []), (kVK_ANSI_I, []): .edit
        case (kVK_ANSI_E, [.shift]): .nvim
        default: nil
        }
    }

    private static func withCommand(_ code: Int, _ mods: NSEvent.ModifierFlags) -> DocumentCommand? {
        switch (code, mods) {
        case (kVK_ANSI_F, [.command]): return .find
        case (kVK_ANSI_G, [.command]): return .findStep(1)
        case (kVK_ANSI_G, [.command, .shift]): return .findStep(-1)
        case (kVK_ANSI_W, [.command]): return .closeTab
        case (kVK_ANSI_R, [.command]): return .refresh
        case (kVK_ANSI_S, [.command]): return .save
        case (kVK_ANSI_E, [.command]): return .nvim
        case (kVK_ANSI_LeftBracket, [.command, .shift]): return .cycleTab(-1)
        case (kVK_ANSI_RightBracket, [.command, .shift]): return .cycleTab(1)
        case (kVK_ANSI_Equal, [.command]), (kVK_ANSI_Equal, [.command, .shift]), (kVK_ANSI_KeypadPlus, [.command]): return .zoom(1)
        case (kVK_ANSI_Minus, [.command]), (kVK_ANSI_KeypadMinus, [.command]): return .zoom(-1)
        case (kVK_ANSI_0, [.command]): return .zoom(0)
        default:
            let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            return mods == [.command] ? digits.firstIndex(of: code).map(DocumentCommand.selectTab) : nil
        }
    }
}
