import AppKit
import Carbon.HIToolbox
import Foundation

public enum OverlayKind: String, Sendable, Equatable, Hashable {
    case search
    case globalSearch
    case sessionHistory
    case pullPane
    case movePane
    case documents
    case pickText
    case attentionQueue
    case dispatchGraph
    case agentLauncher
    case templateStart
    case templateForm
    /// The form, with the focus on the place instead of a text field.
    case templateFormPlace
    case renameAgent
    case renameWindow
    case killConfirm
    case hiddenManager
    case help
    case imageViewer
    case workerSteps
    case newSession
    case newWindow
    case themePicker
    case themePickerSearch
    case settings

    public var isTextInput: Bool {
        switch self {
        case .search, .globalSearch, .sessionHistory, .pullPane, .movePane, .documents, .pickText, .renameAgent, .renameWindow, .newSession, .newWindow, .themePickerSearch, .settings, .templateStart, .templateForm:
            true
        case .attentionQueue, .dispatchGraph, .agentLauncher, .killConfirm, .hiddenManager, .help, .imageViewer, .workerSteps, .themePicker, .templateFormPlace:
            false
        }
    }

    /// A field with a list below it, in which the arrow keys move.
    var isSearchList: Bool {
        [.search, .globalSearch, .sessionHistory, .pullPane, .movePane, .documents, .pickText].contains(self)
    }
}

public enum FocusZone: Sendable, Equatable {
    case sidebar
    case terminal
    case overlay(OverlayKind)
}

public enum FocusAction: Equatable, Sendable {
    // Global hotkeys (active in every focus zone)
    case focusSidebar
    case toggleSidebarTerminalFocus
    case focusTerminal
    case nextAgent
    case previousAgent
    case lastAgent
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
    case focusSplitLeft
    case focusSplitDown
    case focusSplitUp
    case focusSplitRight
    case closeSplitPane
    case toggleSplitZoom
    case pullPane
    case undockSplitPane
    case copyActivePaneID
    case enterCopyMode
    case pickText
    case toggleQuickTerminal
    case toggleVoice
    case pageUp
    case pageDown
    case toggleActivePersist
    case openSearchPalette
    case openGlobalSearch
    case openSessionHistory
    case openAttentionQueue
    case openDispatchGraph
    case openDocument
    case openSettings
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
    case sidebarMarkReadOrToggleCollapse
    case sidebarLeft
    case sidebarToggleCollapseAll
    case sidebarTogglePin
    case sidebarToggleChildren
    case sidebarTogglePersist
    case sidebarCopyPaneID
    case sidebarOpenDispatchGraph
    case sidebarForceRefresh
    case sidebarDirectSelect(Int) // 0-based (1 -> 0 .. 9 -> 8)
    case sidebarNextAttention
    case sidebarFilterAll
    case sidebarToggleBareShells
    case sidebarFilterTodo
    case sidebarFilterWorking
    case sidebarCycleHostFilter
    case sidebarToggleGrouping
    case sidebarOpenSearch
    case sidebarHideOrUnhide
    case sidebarUndoHide
    case sidebarTogglePeekHidden
    case sidebarOpenHiddenManager
    case sidebarRenameDisplayName
    case sidebarRenameWindow
    case sidebarNewWindow
    case sidebarNewSession
    case sidebarNewAgent
    case sidebarSendEscape
    case sidebarKillPane
    case sidebarToggleMute
    case sidebarToggleHelp
    case sidebarOpenThemePicker
    case sidebarShrinkWidth
    case sidebarWidenWidth
    case sidebarResetWidth
    case sidebarCollapseZen
    case sidebarQuit

    // Overlay actions
    case overlayDismiss
    case overlayConfirm
    case overlayJumpActive
    case overlayMoveUp
    case overlayMoveDown
    case overlayPreviewDown
    case overlayPreviewUp
    case overlayNextScope
    case overlayPreviousScope
    case overlayMoveLeft
    case overlayMoveRight
    case overlayThemeSearch
    case overlayThemeToggleSearch
    case overlayThemeSwitchScope
    case overlayToggleSessionBackend
    case overlayToggleProcesses
    case overlayCycleDirection
    case overlayDockDirection(DockSplitPosition)
    case overlaySearchNextAttention
    case overlayHiddenDelete
    case overlayHiddenAddRule(HiddenRuleKind)
    case overlayHiddenClearAll
    case overlaySelectIndex(Int)
    case overlayNewTemplate
    case overlayEditTemplate
    case overlayDeleteTemplate
    case overlayNextField
    case overlayPreviousField
    case overlayPickInsert
    case overlayPickCategory
    case overlayPickPreviousCategory
    case overlayPullSplit
    case overlayRefresh
    case overlayCopyImage
    case overlaySaveImage
    /// Larger above zero, smaller below, and back to the start with zero.
    case overlayZoomImage(Int)
}

public struct KeyEventSnapshot: Sendable, Equatable {
    public let keyCode: UInt16
    public let modifierFlags: NSEvent.ModifierFlags
    public let charactersIgnoringModifiers: String?
    /// Stored for diagnostics/compatibility only; NEVER consulted when matching shortcuts.
    public let characters: String?
    public let hasMarkedText: Bool

    public init(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: String? = nil,
        characters: String? = nil,
        hasMarkedText: Bool = false
    ) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.characters = characters
        self.hasMarkedText = hasMarkedText
    }

    @MainActor
    public init(event: NSEvent) {
        self.keyCode = event.keyCode
        self.modifierFlags = event.modifierFlags
        self.charactersIgnoringModifiers = event.charactersIgnoringModifiers
        self.characters = event.characters
        self.hasMarkedText = (event.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
    }
}

@MainActor
public final class FocusRouter {
    public typealias ActionHandler = @MainActor (FocusAction) -> Void

    public var zone: FocusZone
    public var shortcutRegistry: ShortcutRegistry
    public weak var targetWindow: NSWindow?
    /// Without a voice its key is one like any other.
    var isVoiceAvailable: () -> Bool = { false }
    public var terminalKeyInterceptor: (@MainActor (KeyEventSnapshot) -> Bool)?

    private nonisolated(unsafe) var eventMonitor: Any?
    private let onAction: ActionHandler

    public init(
        initialZone: FocusZone = .sidebar,
        targetWindow: NSWindow? = nil,
        shortcutRegistry: ShortcutRegistry = .empty,
        onAction: @escaping ActionHandler
    ) {
        self.zone = initialZone
        self.targetWindow = targetWindow
        self.shortcutRegistry = shortcutRegistry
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
            if let action = Self.route(snapshot, zone: self.zone, shortcuts: self.shortcutRegistry, isVoiceAvailable: self.isVoiceAvailable()) {
                self.onAction(action)
                return nil
            }
            if self.zone == .terminal, self.terminalKeyInterceptor?(snapshot) == true {
                return nil
            }
            switch self.zone {
            case .sidebar:
                // Suppress AppKit beep on unbound plain keys while letting Cmd+M/Cmd+H work.
                let relevant = snapshot.modifierFlags.intersection([.command, .control, .option])
                if !relevant.contains(.command) {
                    return nil
                }
            case let .overlay(kind) where !kind.isTextInput:
                let relevant = snapshot.modifierFlags.intersection([.command, .control, .option])
                if !relevant.contains(.command) {
                    return nil
                }
            default:
                break
            }
            // In `.terminal` and text-input overlays, return event 100% untouched.
            return event
        }
    }

    public func stop() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    /// Pure multi-zone key router:
    /// 1. Global hotkeys always win regardless of focus zone.
    /// 2. `.overlay(kind)` delegates to text-input-safe or IME-immune overlay routing.
    /// 3. `.terminal` passes all non-global keys straight through.
    /// 4. `.sidebar` matches single keys via physical `keyCode` (IME-immune).
    public nonisolated static func route(
        _ snapshot: KeyEventSnapshot,
        zone: FocusZone,
        shortcuts: ShortcutRegistry = .empty,
        isVoiceAvailable: Bool = true
    ) -> FocusAction? {
        if zone == .overlay(.pullPane) {
            let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
            let mods = snapshot.modifierFlags.intersection(relevant)
            if mods == [.command] {
                switch Int(snapshot.keyCode) {
                case kVK_LeftArrow: return snapshot.hasMarkedText ? nil : .overlayDockDirection(.left)
                case kVK_RightArrow: return snapshot.hasMarkedText ? nil : .overlayDockDirection(.right)
                case kVK_UpArrow: return snapshot.hasMarkedText ? nil : .overlayDockDirection(.top)
                case kVK_DownArrow: return snapshot.hasMarkedText ? nil : .overlayDockDirection(.bottom)
                default: break
                }
            }
        }
        if case let .overlay(kind) = zone {
            if kind.isTextInput && kind != .pullPane {
                let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
                let mods = snapshot.modifierFlags.intersection(relevant)
                if mods == [.command],
                   Int(snapshot.keyCode) == kVK_LeftArrow || Int(snapshot.keyCode) == kVK_RightArrow
                {
                    return nil
                }
            }
            if let global = matchGlobalShortcut(snapshot, shortcuts: shortcuts, isVoiceAvailable: isVoiceAvailable) {
                if global == .closeCurrentPaneOrTab {
                    return .overlayDismiss
                }
                if global == .copyActivePaneID, kind.isTextInput {
                    // The user can have given it a key that the overlay has for itself.
                    if let own = matchOverlayAction(snapshot, kind: kind) { return own }
                    // Here it copies what is selected, and that changes as soon as the input method is done.
                    if snapshot.hasMarkedText { return nil }
                }
                return global
            }
            return matchOverlayAction(snapshot, kind: kind)
        }
        if let global = matchGlobalShortcut(snapshot, shortcuts: shortcuts, isVoiceAvailable: isVoiceAvailable) {
            return global
        }
        switch zone {
        case .overlay:
            return nil
        case .terminal:
            return nil
        case .sidebar:
            return matchSidebarAction(snapshot)
        }
    }

    /// The key that copies the ID of what is selected in the overlay. Nil if it does something else there.
    nonisolated static func copyIDKey(in kind: OverlayKind, shortcuts: ShortcutRegistry) -> String? {
        let key = shortcuts.binding(for: .copyPaneID)
        let pressed = KeyEventSnapshot(keyCode: key.keyCode, modifierFlags: key.modifierFlags)
        return route(pressed, zone: .overlay(kind), shortcuts: shortcuts) == .copyActivePaneID ? key.displayString : nil
    }

    public nonisolated static func matchGlobalShortcut(
        _ snapshot: KeyEventSnapshot,
        shortcuts: ShortcutRegistry = .empty,
        isVoiceAvailable: Bool = true
    ) -> FocusAction? {
        if let overridden = shortcuts.matchOverride(snapshot, isVoiceAvailable: isVoiceAvailable) {
            return overridden
        }
        guard let defaultAction = matchDefaultGlobalShortcut(snapshot), defaultAction != .toggleVoice || isVoiceAvailable else {
            return nil
        }
        return shortcuts.isOverridden(defaultAction) ? nil : defaultAction
    }

    private nonisolated static func matchDefaultGlobalShortcut(_ snapshot: KeyEventSnapshot) -> FocusAction? {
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
            // Usually the system-wide hot key takes this first.
            if keyCode == kVK_Space { return .toggleQuickTerminal }
            return nil
        }

        if mods == [.option, .shift], keyCode == kVK_Space { return .toggleVoice }

        // Ctrl+Option+<key> (tmux/vim-aligned split controls)
        if mods == [.control, .option] {
            if keyCode == kVK_ANSI_V || lowerChar == "v" { return .splitHorizontal }
            if keyCode == kVK_ANSI_S || lowerChar == "s" { return .splitVertical }
            if keyCode == kVK_ANSI_H || lowerChar == "h" { return .focusSplitLeft }
            if keyCode == kVK_ANSI_J || lowerChar == "j" { return .focusSplitDown }
            if keyCode == kVK_ANSI_K || lowerChar == "k" { return .focusSplitUp }
            if keyCode == kVK_ANSI_L || lowerChar == "l" { return .focusSplitRight }
            if keyCode == kVK_ANSI_Q || lowerChar == "q" { return .closeSplitPane }
            if keyCode == kVK_ANSI_Z || lowerChar == "z" { return .toggleSplitZoom }
            if keyCode == kVK_ANSI_P || lowerChar == "p" { return .pullPane }
            if keyCode == kVK_ANSI_B || lowerChar == "b" { return .undockSplitPane }
            // The keys many tmux setups use for copy mode.
            if keyCode == kVK_ANSI_Y || keyCode == kVK_ANSI_LeftBracket { return .enterCopyMode }
            if keyCode == kVK_ANSI_E || lowerChar == "e" { return .pickText }
            return nil
        }

        if mods == [.control] {
            return keyCode == kVK_Tab ? .lastAgent : nil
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
            if keyCode == kVK_ANSI_F || lowerChar == "f" {
                return .openGlobalSearch
            }
            if keyCode == kVK_ANSI_H || lowerChar == "h" {
                return .openSessionHistory
            }
            if keyCode == kVK_ANSI_J || lowerChar == "j" {
                return .openAttentionQueue
            }
            if keyCode == kVK_ANSI_P || lowerChar == "p" {
                return .toggleActivePersist
            }
            return nil
        }

        if mods == [.command, .option] {
            return keyCode == kVK_ANSI_Y ? .enterCopyMode : nil
        }

        // Cmd+<key>
        if mods == [.command] {
            if keyCode == kVK_LeftArrow { return .previousTab }
            if keyCode == kVK_RightArrow { return .nextTab }
            if keyCode == kVK_ANSI_E || lowerChar == "e" { return .focusSidebar }
            if keyCode == kVK_ANSI_B || lowerChar == "b" { return .toggleZenMode }
            if keyCode == kVK_ANSI_T || lowerChar == "t" { return .newLocalTab }
            if keyCode == kVK_ANSI_O || lowerChar == "o" { return .openDocument }
            if keyCode == kVK_ANSI_W || lowerChar == "w" { return .closeCurrentPaneOrTab }
            if keyCode == kVK_ANSI_F || lowerChar == "f" { return .openSearchPalette }
            if keyCode == kVK_ANSI_K || lowerChar == "k" { return .previousAgent }
            if keyCode == kVK_ANSI_U || lowerChar == "u" { return .pageUp }
            if keyCode == kVK_ANSI_D || lowerChar == "d" { return .pageDown }
            if keyCode == kVK_ANSI_J || lowerChar == "j" { return .nextAgent }
            if keyCode == kVK_ANSI_G || lowerChar == "g" { return .openDispatchGraph }
            if keyCode == kVK_ANSI_Y || lowerChar == "y" { return .copyActivePaneID }
            if keyCode == kVK_ANSI_Comma || lowerChar == "," { return .openSettings }
            if keyCode == kVK_ANSI_Q || lowerChar == "q" { return .quitApp }
            if let digitIndex = digitIndex(keyCode: keyCode, lowerChar: lowerChar) {
                return .selectTab(digitIndex)
            }
            return nil
        }

        return nil
    }

    public nonisolated static func matchOverlayAction(_ snapshot: KeyEventSnapshot, kind: OverlayKind) -> FocusAction? {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let mods = snapshot.modifierFlags.intersection(relevant)
        let keyCode = Int(snapshot.keyCode)
        let lowerChar = snapshot.charactersIgnoringModifiers?.lowercased()

        if kind.isTextInput {
            // Never steal keys while Chinese/Japanese/Korean IME has active marked text.
            if snapshot.hasMarkedText {
                return nil
            }
            if kind == .templateStart || kind == .templateForm, let action = fieldAction(keyCode: keyCode, mods: mods) {
                return action
            }
            if mods.isEmpty {
                switch keyCode {
                case kVK_Escape:
                    return .overlayDismiss
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    return kind == .settings ? nil : .overlayConfirm
                case kVK_UpArrow where kind.isSearchList:
                    return .overlayMoveUp
                case kVK_DownArrow where kind.isSearchList:
                    return .overlayMoveDown
                case kVK_Tab where kind == .search:
                    return .overlaySearchNextAttention
                case kVK_Tab where kind == .globalSearch:
                    return .overlayNextScope
                case kVK_Tab where kind == .pickText:
                    return .overlayPickCategory
                case kVK_Tab where kind == .pullPane:
                    return .overlayCycleDirection
                case kVK_Tab where kind == .themePickerSearch:
                    return .overlayThemeToggleSearch
                case kVK_Tab where kind == .newSession:
                    return .overlayToggleSessionBackend
                case kVK_UpArrow where kind == .themePickerSearch:
                    return .overlayMoveUp
                case kVK_DownArrow where kind == .themePickerSearch:
                    return .overlayMoveDown
                default:
                    if kind == .search && lowerChar == "\t" {
                        return .overlaySearchNextAttention
                    }
                    if kind == .pullPane && lowerChar == "\t" {
                        return .overlayCycleDirection
                    }
                    if kind == .themePickerSearch && lowerChar == "\t" {
                        return .overlayThemeToggleSearch
                    }
                    if kind == .newSession && lowerChar == "\t" {
                        return .overlayToggleSessionBackend
                    }
                    return nil
                }
            }
            if (kind.isSearchList || kind == .themePickerSearch) && mods == [.control] {
                if keyCode == kVK_ANSI_J || lowerChar == "j" { return .overlayMoveDown }
                if keyCode == kVK_ANSI_K || lowerChar == "k" { return .overlayMoveUp }
            }
            if kind == .pickText {
                if mods == [.control], keyCode == kVK_ANSI_F || lowerChar == "f" { return .overlayPickCategory }
                if mods == [.shift], keyCode == kVK_Tab { return .overlayPickPreviousCategory }
            }
            if [.pickText, .search, .globalSearch].contains(kind), mods == [.command], keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                return .overlayPickInsert
            }
            if kind == .globalSearch, mods == [.shift], keyCode == kVK_Tab { return .overlayPreviousScope }
            if kind == .globalSearch && mods == [.control] {
                if keyCode == kVK_ANSI_D { return .overlayPreviewDown }
                if keyCode == kVK_ANSI_U { return .overlayPreviewUp }
            }
            if kind == .sessionHistory && mods == [.command] {
                if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                    return .overlayJumpActive
                }
            }
            return nil
        }

        // Non-text overlays use IME-immune physical keyCode routing.
        switch kind {
        case .attentionQueue, .agentLauncher:
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_ANSI_J, kVK_DownArrow:
                return .overlayMoveDown
            case kVK_ANSI_K, kVK_UpArrow:
                return .overlayMoveUp
            case kVK_Return, kVK_ANSI_KeypadEnter:
                return .overlayConfirm
            case kVK_Escape:
                return .overlayDismiss
            default:
                if let idx = digitIndex(keyCode: keyCode, lowerChar: lowerChar) {
                    return .overlaySelectIndex(idx)
                }
                if lowerChar == "j" { return .overlayMoveDown }
                if lowerChar == "k" { return .overlayMoveUp }
                guard kind == .agentLauncher else { return nil }
                if keyCode == kVK_ANSI_N || lowerChar == "n" { return .overlayNewTemplate }
                if keyCode == kVK_ANSI_E || lowerChar == "e" { return .overlayEditTemplate }
                if keyCode == kVK_ANSI_D || lowerChar == "d" { return .overlayDeleteTemplate }
                return nil
            }

        case .templateFormPlace:
            if let action = fieldAction(keyCode: keyCode, mods: mods) { return action }
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_LeftArrow, kVK_ANSI_H: return .overlayMoveLeft
            case kVK_RightArrow, kVK_ANSI_L: return .overlayMoveRight
            case kVK_Return, kVK_ANSI_KeypadEnter: return .overlayConfirm
            case kVK_Escape: return .overlayDismiss
            default: return nil
            }

        case .killConfirm:
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_ANSI_Y, kVK_Return, kVK_ANSI_KeypadEnter:
                return .overlayConfirm
            case kVK_Escape, kVK_ANSI_N:
                return .overlayDismiss
            case kVK_Space:
                return .overlayToggleProcesses
            default:
                if lowerChar == "y" { return .overlayConfirm }
                if lowerChar == "n" { return .overlayDismiss }
                return nil
            }

        case .hiddenManager:
            if mods == [.shift] {
                if keyCode == kVK_ANSI_C || lowerChar == "c" {
                    return .overlayHiddenClearAll
                }
                return nil
            }
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_ANSI_J, kVK_DownArrow:
                return .overlayMoveDown
            case kVK_ANSI_K, kVK_UpArrow:
                return .overlayMoveUp
            case kVK_ANSI_D, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete:
                return .overlayHiddenDelete
            case kVK_ANSI_1:
                return .overlayHiddenAddRule(.pane)
            case kVK_ANSI_2:
                return .overlayHiddenAddRule(.session)
            case kVK_ANSI_3:
                return .overlayHiddenAddRule(.host)
            case kVK_ANSI_4:
                return .overlayHiddenAddRule(.provider)
            case kVK_Escape:
                return .overlayDismiss
            default:
                switch lowerChar {
                case "j": return .overlayMoveDown
                case "k": return .overlayMoveUp
                case "d": return .overlayHiddenDelete
                case "1": return .overlayHiddenAddRule(.pane)
                case "2": return .overlayHiddenAddRule(.session)
                case "3": return .overlayHiddenAddRule(.host)
                case "4": return .overlayHiddenAddRule(.provider)
                default: return nil
                }
            }

        case .imageViewer:
            if mods.subtracting([.command, .shift]).isEmpty {
                switch keyCode {
                case kVK_ANSI_Equal, kVK_ANSI_KeypadPlus: return .overlayZoomImage(1)
                case kVK_ANSI_Minus, kVK_ANSI_KeypadMinus: return .overlayZoomImage(-1)
                case kVK_ANSI_0, kVK_ANSI_Keypad0: return .overlayZoomImage(0)
                default: break
                }
            }
            if mods == [.command] {
                if keyCode == kVK_ANSI_C || lowerChar == "c" { return .overlayCopyImage }
                if keyCode == kVK_ANSI_S || lowerChar == "s" { return .overlaySaveImage }
                return nil
            }
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_LeftArrow, kVK_ANSI_H: return .overlayMoveLeft
            case kVK_RightArrow, kVK_ANSI_L: return .overlayMoveRight
            case kVK_UpArrow, kVK_ANSI_K: return .overlayMoveUp
            case kVK_DownArrow, kVK_ANSI_J: return .overlayMoveDown
            case kVK_Escape, kVK_Space, kVK_ANSI_Q: return .overlayDismiss
            default: return nil
            }

        case .workerSteps:
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_DownArrow, kVK_ANSI_J: return .overlayMoveDown
            case kVK_UpArrow, kVK_ANSI_K: return .overlayMoveUp
            case kVK_Escape, kVK_ANSI_Q, kVK_ANSI_H, kVK_LeftArrow: return .overlayDismiss
            default: return nil
            }

        case .help:
            if mods == [.shift] {
                if keyCode == kVK_ANSI_Slash || lowerChar == "?" || lowerChar == "/" {
                    return .overlayDismiss
                }
                return nil
            }
            guard mods.isEmpty else { return nil }
            if keyCode == kVK_Escape || keyCode == kVK_ANSI_Q || lowerChar == "q" || lowerChar == "?" {
                return .overlayDismiss
            }
            return nil

        case .themePicker:
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_ANSI_H, kVK_LeftArrow:
                return .overlayMoveLeft
            case kVK_ANSI_L, kVK_RightArrow:
                return .overlayMoveRight
            case kVK_ANSI_J, kVK_DownArrow:
                return .overlayMoveDown
            case kVK_ANSI_K, kVK_UpArrow:
                return .overlayMoveUp
            case kVK_ANSI_Slash:
                return .overlayThemeSearch
            case kVK_ANSI_S:
                return .overlayThemeSwitchScope
            case kVK_Return, kVK_ANSI_KeypadEnter:
                return .overlayConfirm
            case kVK_Escape:
                return .overlayDismiss
            default:
                switch lowerChar {
                case "h": return .overlayMoveLeft
                case "l": return .overlayMoveRight
                case "j": return .overlayMoveDown
                case "k": return .overlayMoveUp
                case "/": return .overlayThemeSearch
                case "s": return .overlayThemeSwitchScope
                default: return nil
                }
            }

        case .dispatchGraph:
            guard mods.isEmpty else { return nil }
            switch keyCode {
            case kVK_ANSI_H, kVK_LeftArrow: return .overlayMoveLeft
            case kVK_ANSI_L, kVK_RightArrow: return .overlayMoveRight
            case kVK_ANSI_J, kVK_DownArrow: return .overlayMoveDown
            case kVK_ANSI_K, kVK_UpArrow: return .overlayMoveUp
            case kVK_Return, kVK_ANSI_KeypadEnter: return .overlayConfirm
            case kVK_ANSI_V: return .overlayPullSplit
            case kVK_ANSI_R: return .overlayRefresh
            case kVK_Escape, kVK_ANSI_Q: return .overlayDismiss
            default:
                switch lowerChar {
                case "h": return .overlayMoveLeft
                case "l": return .overlayMoveRight
                case "j": return .overlayMoveDown
                case "k": return .overlayMoveUp
                case "v": return .overlayPullSplit
                case "r": return .overlayRefresh
                case "q": return .overlayDismiss
                default: return nil
                }
            }

        case .search, .globalSearch, .sessionHistory, .pullPane, .movePane, .documents, .pickText, .renameAgent, .renameWindow, .newSession, .newWindow, .themePickerSearch, .settings, .templateStart, .templateForm:
            return nil
        }
    }

    /// Tab and the vertical arrows go through the fields of a form.
    private nonisolated static func fieldAction(keyCode: Int, mods: NSEvent.ModifierFlags) -> FocusAction? {
        switch keyCode {
        case kVK_Tab where mods.isEmpty: .overlayNextField
        case kVK_Tab where mods == [.shift]: .overlayPreviousField
        case kVK_DownArrow where mods.isEmpty: .overlayNextField
        case kVK_UpArrow where mods.isEmpty: .overlayPreviousField
        default: nil
        }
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

        // Shifted single keys (`G`, `Z`, `H`, `R`, `N`, `K`, `M`, `T`, `?`)
        if mods == [.shift] {
            if keyCode == kVK_ANSI_G || lowerChar == "g" { return .sidebarJumpBottom }
            if keyCode == kVK_ANSI_Z || lowerChar == "z" { return .sidebarToggleCollapseAll }
            if keyCode == kVK_ANSI_H || lowerChar == "h" { return .sidebarTogglePeekHidden }
            if keyCode == kVK_ANSI_R || lowerChar == "r" { return .sidebarRenameWindow }
            if keyCode == kVK_ANSI_N || lowerChar == "n" { return .sidebarNewSession }
            if keyCode == kVK_ANSI_A || lowerChar == "a" { return .sidebarNewAgent }
            if keyCode == kVK_ANSI_K || lowerChar == "k" { return .sidebarKillPane }
            if keyCode == kVK_ANSI_X || lowerChar == "x" { return .sidebarHideOrUnhide }
            if keyCode == kVK_ANSI_M || lowerChar == "m" { return .sidebarToggleMute }
            if keyCode == kVK_ANSI_P || lowerChar == "p" { return .sidebarTogglePersist }
            if keyCode == kVK_ANSI_D || lowerChar == "d" { return .sidebarOpenDispatchGraph }
            if keyCode == kVK_ANSI_T || lowerChar == "t" { return .sidebarOpenThemePicker }
            if keyCode == kVK_ANSI_Slash || lowerChar == "?" || lowerChar == "/" { return .sidebarToggleHelp }
            if keyCode == kVK_ANSI_Comma || lowerChar == "<" { return .sidebarShrinkWidth }
            if keyCode == kVK_ANSI_Period || lowerChar == ">" { return .sidebarWidenWidth }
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
        case kVK_Space: return .sidebarMarkReadOrToggleCollapse
        case kVK_ANSI_Z: return .sidebarToggleCollapse
        case kVK_LeftArrow: return .sidebarLeft
        case kVK_ANSI_P: return .sidebarTogglePin
        case kVK_ANSI_C: return .sidebarToggleChildren
        case kVK_ANSI_Y: return .sidebarCopyPaneID
        case kVK_ANSI_D: return .sidebarOpenDispatchGraph
        case kVK_Tab: return .sidebarNextAttention
        case kVK_ANSI_A: return .sidebarFilterAll
        case kVK_ANSI_S: return .sidebarToggleBareShells
        case kVK_ANSI_B: return .sidebarFilterTodo
        case kVK_ANSI_W: return .sidebarFilterWorking
        case kVK_ANSI_F: return .sidebarCycleHostFilter
        case kVK_ANSI_O: return .sidebarToggleGrouping
        case kVK_ANSI_Slash: return .sidebarOpenSearch
        case kVK_ANSI_H: return .sidebarLeft
        case kVK_ANSI_U: return .sidebarUndoHide
        case kVK_ANSI_V: return .sidebarOpenHiddenManager
        case kVK_ANSI_R: return .sidebarRenameDisplayName
        case kVK_ANSI_N: return .sidebarNewWindow
        case kVK_ANSI_X: return .sidebarSendEscape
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
            case " ": return .sidebarMarkReadOrToggleCollapse
            case "z": return .sidebarToggleCollapse
            case "p": return .sidebarTogglePin
            case "c": return .sidebarToggleChildren
            case "y": return .sidebarCopyPaneID
            case "d": return .sidebarOpenDispatchGraph
            case "\t": return .sidebarNextAttention
            case "a": return .sidebarFilterAll
            case "s": return .sidebarToggleBareShells
            case "b": return .sidebarFilterTodo
            case "w": return .sidebarFilterWorking
            case "f": return .sidebarCycleHostFilter
            case "o": return .sidebarToggleGrouping
            case "/": return .sidebarOpenSearch
            case "h": return .sidebarLeft
            case "u": return .sidebarUndoHide
            case "v": return .sidebarOpenHiddenManager
            case "r": return .sidebarRenameDisplayName
            case "n": return .sidebarNewWindow
            case "x": return .sidebarSendEscape
            case "?": return .sidebarToggleHelp
            case "[", "<": return .sidebarShrinkWidth
            case "]", ">": return .sidebarWidenWidth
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
