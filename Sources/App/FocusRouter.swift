import AppKit
import Carbon.HIToolbox
import Foundation

public enum OverlayKind: String, Sendable, Equatable, Hashable {
    case search
    case renameAgent
    case renameWindow
    case killConfirm
    case hiddenManager
    case help
    case newSession
    case themePicker
}

public enum FocusZone: Sendable, Equatable {
    case sidebar
    case terminal
    case overlay(OverlayKind)
}

public enum FocusAction: Equatable, Sendable {
    // Global hotkeys (active in every focus zone)
    case focusSidebar
    case focusTerminal
    case toggleZenMode
    case shrinkSidebar
    case widenSidebar
    case resetSidebarWidth
    case newLocalTab
    case closeCurrentPaneOrTab
    case previousTab
    case nextTab
    case selectTab(Int) // 0-based (Cmd+1 -> 0 .. Cmd+9 -> 8)
    case splitHorizontal
    case splitVertical
    case quitApp

    // Sidebar-only actions (IME-immune: matched by physical keyCode / charactersIgnoringModifiers)
    case sidebarMoveDown
    case sidebarMoveUp
    case sidebarJumpTop
    case sidebarJumpBottom
    case sidebarOpenOrToggle
    case sidebarCommitAndFocus
    case sidebarOpenInBackground
    case sidebarRight
    case sidebarToggleCollapse
    case sidebarLeft
    case sidebarToggleCollapseAll
    case sidebarTogglePin
    case sidebarForceRefresh
    case sidebarDirectSelect(Int) // 0-based (1 -> 0 .. 9 -> 8)
    case sidebarNextAttention
    case sidebarFilterAll
    case sidebarToggleBareShells
    case sidebarFilterWaiting
    case sidebarFilterRunning
    case sidebarFilterIdle
    case sidebarCycleHostFilter
    case sidebarToggleGrouping
    case sidebarShrinkWidth
    case sidebarWidenWidth
    case sidebarResetWidth
    case sidebarCollapseZen
    case sidebarQuit
}

public struct KeyEventSnapshot: Sendable, Equatable {
    public let keyCode: UInt16
    public let modifierFlags: NSEvent.ModifierFlags
    public let charactersIgnoringModifiers: String?
    /// Stored for diagnostics/compatibility only; NEVER consulted when matching shortcuts.
    public let characters: String?

    public init(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil,
        characters: String? = nil
    ) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.characters = characters
    }

    public init(event: NSEvent) {
        self.keyCode = event.keyCode
        self.modifierFlags = event.modifierFlags
        self.charactersIgnoringModifiers = event.charactersIgnoringModifiers
        self.characters = event.characters
    }
}

@MainActor
public final class FocusRouter {
    public typealias ActionHandler = @MainActor (FocusAction) -> Void

    public var zone: FocusZone
    public weak var targetWindow: NSWindow?

    private nonisolated(unsafe) var eventMonitor: Any?
    private let onAction: ActionHandler

    public init(
        initialZone: FocusZone = .sidebar,
        targetWindow: NSWindow? = nil,
        onAction: @escaping ActionHandler
    ) {
        self.zone = initialZone
        self.targetWindow = targetWindow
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
            if let targetWindow = self.targetWindow, event.window !== targetWindow {
                return event
            }
            let snapshot = KeyEventSnapshot(event: event)
            if let action = Self.route(snapshot, zone: self.zone) {
                self.onAction(action)
                return nil
            }
            if case .sidebar = self.zone {
                // Suppress AppKit beep on unbound plain keys while letting Cmd+M/Cmd+H work.
                let relevant = snapshot.modifierFlags.intersection([.command, .control, .option])
                if !relevant.contains(.command) {
                    return nil
                }
            }
            // In `.terminal` (and `.overlay`), return event 100% untouched.
            return event
        }
    }

    public func stop() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    /// Pure dual-zone key router:
    /// 1. Global hotkeys always win regardless of focus zone.
    /// 2. `.terminal` and `.overlay` pass all non-global keys straight through.
    /// 3. `.sidebar` matches single keys via physical `keyCode` (IME-immune).
    public nonisolated static func route(_ snapshot: KeyEventSnapshot, zone: FocusZone) -> FocusAction? {
        if let global = matchGlobalShortcut(snapshot) {
            return global
        }
        guard case .sidebar = zone else {
            return nil
        }
        return matchSidebarAction(snapshot)
    }

    public nonisolated static func matchGlobalShortcut(_ snapshot: KeyEventSnapshot) -> FocusAction? {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let mods = snapshot.modifierFlags.intersection(relevant)
        let keyCode = Int(snapshot.keyCode)
        let lowerChar = snapshot.charactersIgnoringModifiers?.lowercased()

        // Option+<key> (no Cmd, Ctrl, Shift)
        if mods == [.option] {
            if keyCode == kVK_ANSI_H || lowerChar == "h" { return .focusSidebar }
            if keyCode == kVK_ANSI_L || lowerChar == "l" { return .focusTerminal }
            if keyCode == kVK_ANSI_Backslash || lowerChar == "\\" { return .toggleZenMode }
            if keyCode == kVK_ANSI_LeftBracket || lowerChar == "[" { return .shrinkSidebar }
            if keyCode == kVK_ANSI_RightBracket || lowerChar == "]" { return .widenSidebar }
            if keyCode == kVK_ANSI_Equal || lowerChar == "=" { return .resetSidebarWidth }
            return nil
        }

        // Ctrl+Shift+<key> (no Cmd, Option)
        if mods == [.control, .shift] {
            if keyCode == kVK_ANSI_H || lowerChar == "h" { return .focusSidebar }
            if keyCode == kVK_ANSI_L || lowerChar == "l" { return .focusTerminal }
            return nil
        }

        // Cmd+Shift+<key>
        if mods == [.command, .shift] {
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

        // Cmd+<key>
        if mods == [.command] {
            if keyCode == kVK_ANSI_B || lowerChar == "b" { return .toggleZenMode }
            if keyCode == kVK_ANSI_T || lowerChar == "t" { return .newLocalTab }
            if keyCode == kVK_ANSI_W || lowerChar == "w" { return .closeCurrentPaneOrTab }
            if keyCode == kVK_ANSI_D || lowerChar == "d" { return .splitHorizontal }
            if keyCode == kVK_ANSI_Q || lowerChar == "q" { return .quitApp }
            if let digitIndex = digitIndex(keyCode: keyCode, lowerChar: lowerChar) {
                return .selectTab(digitIndex)
            }
            return nil
        }

        return nil
    }

    public nonisolated static func matchSidebarAction(_ snapshot: KeyEventSnapshot) -> FocusAction? {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let mods = snapshot.modifierFlags.intersection(relevant)
        let keyCode = Int(snapshot.keyCode)
        let lowerChar = snapshot.charactersIgnoringModifiers?.lowercased()

        // Ctrl+R: force refresh
        if mods == [.control] {
            if keyCode == kVK_ANSI_R || lowerChar == "r" {
                return .sidebarForceRefresh
            }
            return nil
        }

        // Shifted single keys (`G` and `Z`)
        if mods == [.shift] {
            if keyCode == kVK_ANSI_G || lowerChar == "g" {
                return .sidebarJumpBottom
            }
            if keyCode == kVK_ANSI_Z || lowerChar == "z" {
                return .sidebarToggleCollapseAll
            }
            return nil
        }

        // Unmodified single keys (match physical keyCode first so Chinese IME cannot break navigation)
        guard mods.isEmpty else {
            return nil
        }

        switch keyCode {
        case kVK_ANSI_J, kVK_DownArrow: return .sidebarMoveDown
        case kVK_ANSI_K, kVK_UpArrow: return .sidebarMoveUp
        case kVK_ANSI_G: return .sidebarJumpTop
        case kVK_Return, kVK_ANSI_KeypadEnter: return .sidebarOpenOrToggle
        case kVK_ANSI_L: return .sidebarCommitAndFocus
        case kVK_ANSI_T: return .sidebarOpenInBackground
        case kVK_RightArrow: return .sidebarRight
        case kVK_Space, kVK_ANSI_Z: return .sidebarToggleCollapse
        case kVK_LeftArrow: return .sidebarLeft
        case kVK_ANSI_P: return .sidebarTogglePin
        case kVK_Tab: return .sidebarNextAttention
        case kVK_ANSI_A: return .sidebarFilterAll
        case kVK_ANSI_S: return .sidebarToggleBareShells
        case kVK_ANSI_B: return .sidebarFilterWaiting
        case kVK_ANSI_W: return .sidebarFilterRunning
        case kVK_ANSI_I: return .sidebarFilterIdle
        case kVK_ANSI_F: return .sidebarCycleHostFilter
        case kVK_ANSI_O: return .sidebarToggleGrouping
        case kVK_ANSI_LeftBracket: return .sidebarShrinkWidth
        case kVK_ANSI_RightBracket: return .sidebarWidenWidth
        case kVK_ANSI_Equal: return .sidebarResetWidth
        case kVK_ANSI_Backslash: return .sidebarCollapseZen
        case kVK_ANSI_Q: return .sidebarQuit
        default:
            if let digitIndex = digitIndex(keyCode: keyCode, lowerChar: nil) {
                return .sidebarDirectSelect(digitIndex)
            }
        }

        // Fallback to charactersIgnoringModifiers when keyCode is synthetic/unknown.
        if let lowerChar {
            switch lowerChar {
            case "j": return .sidebarMoveDown
            case "k": return .sidebarMoveUp
            case "g": return .sidebarJumpTop
            case "l": return .sidebarCommitAndFocus
            case "t": return .sidebarOpenInBackground
            case "z", " ": return .sidebarToggleCollapse
            case "p": return .sidebarTogglePin
            case "\t": return .sidebarNextAttention
            case "a": return .sidebarFilterAll
            case "s": return .sidebarToggleBareShells
            case "b": return .sidebarFilterWaiting
            case "w": return .sidebarFilterRunning
            case "i": return .sidebarFilterIdle
            case "f": return .sidebarCycleHostFilter
            case "o": return .sidebarToggleGrouping
            case "[": return .sidebarShrinkWidth
            case "]": return .sidebarWidenWidth
            case "=": return .sidebarResetWidth
            case "\\": return .sidebarCollapseZen
            case "q": return .sidebarQuit
            default:
                if let digitIndex = digitIndex(keyCode: -1, lowerChar: lowerChar) {
                    return .sidebarDirectSelect(digitIndex)
                }
            }
        }

        return nil
    }

    private nonisolated static func digitIndex(keyCode: Int, lowerChar: String?) -> Int? {
        switch keyCode {
        case kVK_ANSI_1: return 0
        case kVK_ANSI_2: return 1
        case kVK_ANSI_3: return 2
        case kVK_ANSI_4: return 3
        case kVK_ANSI_5: return 4
        case kVK_ANSI_6: return 5
        case kVK_ANSI_7: return 6
        case kVK_ANSI_8: return 7
        case kVK_ANSI_9: return 8
        default: break
        }
        if let char = lowerChar, char.count == 1, let ascii = char.utf8.first, ascii >= 49 && ascii <= 57 {
            return Int(ascii - 49)
        }
        return nil
    }
}
