import AppKit
import Carbon.HIToolbox
import Foundation

public enum M1ShortcutAction: Equatable, Sendable {
    case newLocalTab
    case closeCurrentPaneOrTab
    case previousTab
    case nextTab
    case selectTab(Int) // 0-based index (0 for Cmd+1 .. 8 for Cmd+9)
    case splitHorizontal // Cmd+D (side-by-side left | right)
    case splitVertical   // Cmd+Shift+D (stacked top / bottom)
    case quitApp         // Cmd+Q
}

public struct KeyEventSnapshot: Sendable, Equatable {
    public let keyCode: UInt16
    public let modifierFlags: NSEvent.ModifierFlags
    public let charactersIgnoringModifiers: String?

    public init(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil
    ) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
    }

    public init(event: NSEvent) {
        self.keyCode = event.keyCode
        self.modifierFlags = event.modifierFlags
        self.charactersIgnoringModifiers = event.charactersIgnoringModifiers
    }
}

@MainActor
public final class FocusRouter {
    public typealias ActionHandler = @MainActor (M1ShortcutAction) -> Void

    private nonisolated(unsafe) var eventMonitor: Any?
    private let onAction: ActionHandler

    public init(onAction: @escaping ActionHandler) {
        self.onAction = onAction
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func start() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let snapshot = KeyEventSnapshot(event: event)
            guard let action = Self.matchM1Shortcut(snapshot) else {
                // Pass through 100% untouched (F8, Ctrl+Option+HJKL, Ctrl+Option+V/S, Cmd+C/V, CSI-u, IME).
                return event
            }
            self.onAction(action)
            return nil
        }
    }

    public func stop() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    /// Pure shortcut matcher for M1. Strictly requires Command without Control/Option.
    public nonisolated static func matchM1Shortcut(_ snapshot: KeyEventSnapshot) -> M1ShortcutAction? {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let mods = snapshot.modifierFlags.intersection(relevant)

        guard mods.contains(.command),
              !mods.contains(.control),
              !mods.contains(.option)
        else {
            return nil
        }

        let hasShift = mods.contains(.shift)
        let keyCode = Int(snapshot.keyCode)
        let lowerChar = snapshot.charactersIgnoringModifiers?.lowercased()

        // Tab switching: Cmd+Shift+[ / Cmd+Shift+]
        if hasShift {
            if keyCode == kVK_ANSI_LeftBracket || snapshot.charactersIgnoringModifiers == "{" || lowerChar == "[" {
                return .previousTab
            }
            if keyCode == kVK_ANSI_RightBracket || snapshot.charactersIgnoringModifiers == "}" || lowerChar == "]" {
                return .nextTab
            }
            if keyCode == kVK_ANSI_D || lowerChar == "d" {
                return .splitVertical
            }
            return nil
        }

        // Unshifted Command shortcuts
        if keyCode == kVK_ANSI_T || lowerChar == "t" {
            return .newLocalTab
        }
        if keyCode == kVK_ANSI_W || lowerChar == "w" {
            return .closeCurrentPaneOrTab
        }
        if keyCode == kVK_ANSI_D || lowerChar == "d" {
            return .splitHorizontal
        }
        if keyCode == kVK_ANSI_Q || lowerChar == "q" {
            return .quitApp
        }

        // Cmd+1 .. Cmd+9
        switch keyCode {
        case kVK_ANSI_1: return .selectTab(0)
        case kVK_ANSI_2: return .selectTab(1)
        case kVK_ANSI_3: return .selectTab(2)
        case kVK_ANSI_4: return .selectTab(3)
        case kVK_ANSI_5: return .selectTab(4)
        case kVK_ANSI_6: return .selectTab(5)
        case kVK_ANSI_7: return .selectTab(6)
        case kVK_ANSI_8: return .selectTab(7)
        case kVK_ANSI_9: return .selectTab(8)
        default:
            break
        }

        if let char = lowerChar, char.count == 1, let ascii = char.utf8.first, ascii >= 49 && ascii <= 57 {
            return .selectTab(Int(ascii - 49))
        }

        return nil
    }
}
