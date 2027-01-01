import AppKit
import Carbon.HIToolbox
import Foundation

public enum ShortcutCategory: String, CaseIterable, Identifiable, Sendable {
    case windowFocus
    case tabsSplits
    case app

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .windowFocus: "窗口与焦点"
        case .tabsSplits: "标签页与分屏"
        case .app: "应用"
        }
    }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .windowFocus: L10n.s("窗口与焦点", "Window & Focus")
        case .tabsSplits: L10n.s("标签页与分屏", "Tabs & Splits")
        case .app: L10n.s("应用", "App")
        }
    }
}

public enum ShortcutActionID: String, CaseIterable, Identifiable, Sendable, Codable {
    case focusSidebar = "focus_sidebar"
    case focusTerminal = "focus_terminal"
    case nextAgent = "next_agent"
    case previousAgent = "previous_agent"
    case lastAgent = "last_agent"
    case toggleZenMode = "toggle_zen"
    case openSearchPalette = "quick_jump"
    case openGlobalSearch = "global_search"
    case openSessionHistory = "session_history"
    case openAttentionQueue = "attention_queue"
    case openDispatchGraph = "dispatch_graph"
    case openDocument = "open_document"
    case shrinkSidebar = "shrink_sidebar"
    case widenSidebar = "widen_sidebar"
    case resetSidebarWidth = "reset_sidebar"
    case newLocalTab = "new_tab"
    case closeCurrentPaneOrTab = "close_pane_or_tab"
    case previousTab = "previous_tab"
    case nextTab = "next_tab"
    case splitHorizontal = "split_horizontal"
    case splitVertical = "split_vertical"
    case focusSplitLeft = "focus_split_left"
    case focusSplitDown = "focus_split_down"
    case focusSplitUp = "focus_split_up"
    case focusSplitRight = "focus_split_right"
    case closeSplitPane = "close_split_pane"
    case toggleSplitZoom = "toggle_split_zoom"
    case pullPane = "pull_pane"
    case undockSplitPane = "undock_split_pane"
    case pageUp = "page_up"
    case pageDown = "page_down"
    case copyMode = "copy_mode"
    case pickText = "pick_text"
    case copyPaneID = "copy_pane_id"
    case togglePersist = "toggle_persist"
    case toggleSleep = "toggle_sleep"
    case quickTerminal = "quick_terminal"
    case voice
    case openSettings = "open_settings"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .focusSidebar: "聚焦左侧边栏"
        case .focusTerminal: "聚焦终端"
        case .nextAgent: "侧边栏下一个"
        case .previousAgent: "侧边栏上一个"
        case .lastAgent: "上一个打开的 Agent"
        case .toggleZenMode: "切换侧边栏（禅模式）"
        case .openSearchPalette: "快速跳转"
        case .openGlobalSearch: "跨节点全局搜索"
        case .openSessionHistory: "历史会话与续聊"
        case .openAttentionQueue: "待办"
        case .openDispatchGraph: "派单关系"
        case .openDocument: "打开文档"
        case .shrinkSidebar: "收窄侧边栏"
        case .widenSidebar: "加宽侧边栏"
        case .resetSidebarWidth: "重置侧边栏宽度"
        case .newLocalTab: "新建终端标签页"
        case .closeCurrentPaneOrTab: "关闭标签页或本地分屏"
        case .previousTab: "上一个标签页"
        case .nextTab: "下一个标签页"
        case .splitHorizontal: "左右分屏"
        case .splitVertical: "上下分屏"
        case .focusSplitLeft: "焦点左移分屏"
        case .focusSplitDown: "焦点下移分屏"
        case .focusSplitUp: "焦点上移分屏"
        case .focusSplitRight: "焦点右移分屏"
        case .closeSplitPane: "关闭当前分屏"
        case .toggleSplitZoom: "缩放 / 还原分屏"
        case .pullPane: "拉入 Pane 并排"
        case .undockSplitPane: "移出分屏 Pane"
        case .pageUp: "终端向上翻页"
        case .pageDown: "终端向下翻页"
        case .copyMode: "复制模式"
        case .pickText: "挑选文字"
        case .copyPaneID: "复制当前 Pane ID"
        case .togglePersist: "切换 Agent 持久化"
        case .toggleSleep: "休眠 / 唤醒 Agent"
        case .quickTerminal: "临时终端，开在当前机器上（任何应用中可用）"
        case .voice: "语音，按住说话（任何应用中可用）"
        case .openSettings: "打开设置"
        }
    }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .focusSidebar: L10n.s("聚焦左侧边栏", "Focus Sidebar")
        case .focusTerminal: L10n.s("聚焦终端", "Focus Terminal")
        case .nextAgent: L10n.s("侧边栏下一个", "Next in Sidebar")
        case .previousAgent: L10n.s("侧边栏上一个", "Previous in Sidebar")
        case .lastAgent: L10n.s("上一个打开的 Agent", "Last Opened Agent")
        case .toggleZenMode: L10n.s("切换侧边栏（禅模式）", "Toggle Sidebar (Zen Mode)")
        case .openSearchPalette: L10n.s("快速跳转", "Quick Jump")
        case .openGlobalSearch: L10n.s("跨节点全局搜索", "Cluster Global Search")
        case .openSessionHistory: L10n.s("历史会话与续聊", "Session History & Resume")
        case .openAttentionQueue: L10n.s("待办", "To Do")
        case .openDispatchGraph: L10n.s("派单关系", "Dispatch Graph")
        case .openDocument: L10n.s("打开文档", "Open Document")
        case .shrinkSidebar: L10n.s("收窄侧边栏", "Narrow Sidebar")
        case .widenSidebar: L10n.s("加宽侧边栏", "Widen Sidebar")
        case .resetSidebarWidth: L10n.s("重置侧边栏宽度", "Reset Sidebar Width")
        case .newLocalTab: L10n.s("新建终端标签页", "New Terminal Tab")
        case .closeCurrentPaneOrTab: L10n.s("关闭标签页或本地分屏", "Close Tab or Local Split")
        case .previousTab: L10n.s("上一个标签页", "Previous Tab")
        case .nextTab: L10n.s("下一个标签页", "Next Tab")
        case .splitHorizontal: L10n.s("左右分屏", "Split Horizontally")
        case .splitVertical: L10n.s("上下分屏", "Split Vertically")
        case .focusSplitLeft: L10n.s("焦点左移分屏", "Focus Split Left")
        case .focusSplitDown: L10n.s("焦点下移分屏", "Focus Split Down")
        case .focusSplitUp: L10n.s("焦点上移分屏", "Focus Split Up")
        case .focusSplitRight: L10n.s("焦点右移分屏", "Focus Split Right")
        case .closeSplitPane: L10n.s("关闭当前分屏", "Close Split Pane")
        case .toggleSplitZoom: L10n.s("缩放 / 还原分屏", "Zoom / Unzoom Split Pane")
        case .pullPane: L10n.s("拉入 Pane 并排", "Pull Pane into Split")
        case .undockSplitPane: L10n.s("移出分屏 Pane", "Move Pane Out of Split")
        case .pageUp: L10n.s("终端向上翻页", "Page Up in Terminal")
        case .pageDown: L10n.s("终端向下翻页", "Page Down in Terminal")
        case .copyMode: L10n.s("复制模式", "Copy Mode")
        case .pickText: L10n.s("挑选文字", "Pick Text")
        case .copyPaneID: L10n.s("复制当前 Pane ID", "Copy Current Pane ID")
        case .togglePersist: L10n.s("切换 Agent 持久化", "Toggle Agent Persistence")
        case .toggleSleep: L10n.s("休眠 / 唤醒 Agent", "Put Agent to Sleep / Wake It")
        case .quickTerminal: L10n.s("临时终端，开在当前机器上（任何应用中可用）", "Quick Terminal on the current host (from any app)")
        case .voice: L10n.s("语音，按住说话（任何应用中可用）", "Voice, hold to talk (from any app)")
        case .openSettings: L10n.s("打开设置", "Open Settings")
        }
    }

    public var category: ShortcutCategory {
        switch self {
        case .focusSidebar, .focusTerminal, .nextAgent, .previousAgent, .lastAgent, .toggleZenMode, .openSearchPalette, .openGlobalSearch, .openSessionHistory, .openAttentionQueue, .openDispatchGraph, .openDocument,
             .shrinkSidebar, .widenSidebar, .resetSidebarWidth:
            .windowFocus
        case .newLocalTab, .closeCurrentPaneOrTab, .previousTab, .nextTab,
             .splitHorizontal, .splitVertical,
             .focusSplitLeft, .focusSplitDown, .focusSplitUp, .focusSplitRight,
             .closeSplitPane, .toggleSplitZoom, .pullPane, .undockSplitPane, .pageUp, .pageDown, .copyMode, .pickText, .copyPaneID, .togglePersist, .toggleSleep:
            .tabsSplits
        case .quickTerminal, .voice, .openSettings:
            .app
        }
    }

    public var defaultBinding: KeyShortcut {
        switch self {
        case .focusSidebar:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_E), command: true)
        case .focusTerminal:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_L), option: true)
        case .nextAgent:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_J), command: true)
        case .previousAgent:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_K), command: true)
        case .lastAgent:
            KeyShortcut(keyCode: UInt16(kVK_Tab), control: true)
        case .toggleZenMode:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_B), command: true)
        case .openSearchPalette:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_F), command: true)
        case .openGlobalSearch:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_F), command: true, shift: true)
        case .openSessionHistory:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_H), command: true, shift: true)
        case .openAttentionQueue:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_J), command: true, shift: true)
        case .openDispatchGraph:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_G), command: true)
        case .openDocument:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_O), command: true)
        case .shrinkSidebar:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_LeftBracket), option: true)
        case .widenSidebar:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_RightBracket), option: true)
        case .resetSidebarWidth:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_Equal), option: true)
        case .newLocalTab:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_T), command: true)
        case .closeCurrentPaneOrTab:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_W), command: true)
        case .previousTab:
            KeyShortcut(keyCode: UInt16(kVK_LeftArrow), command: true)
        case .nextTab:
            KeyShortcut(keyCode: UInt16(kVK_RightArrow), command: true)
        case .splitHorizontal:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_V), option: true, control: true)
        case .splitVertical:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_S), option: true, control: true)
        case .focusSplitLeft:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_H), option: true, control: true)
        case .focusSplitDown:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_J), option: true, control: true)
        case .focusSplitUp:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_K), option: true, control: true)
        case .focusSplitRight:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_L), option: true, control: true)
        case .closeSplitPane:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_Q), option: true, control: true)
        case .toggleSplitZoom:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_Z), option: true, control: true)
        case .pullPane:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_P), option: true, control: true)
        case .undockSplitPane:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_B), option: true, control: true)
        case .pageUp:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_U), command: true)
        case .pageDown:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_D), command: true)
        case .copyMode:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_Y), command: true, option: true)
        case .pickText:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_E), option: true, control: true)
        case .copyPaneID:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_Y), command: true)
        case .togglePersist:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_P), command: true, shift: true)
        case .toggleSleep:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_S), command: true, shift: true)
        case .quickTerminal:
            KeyShortcut(keyCode: UInt16(kVK_Space), option: true)
        case .voice:
            KeyShortcut(keyCode: UInt16(kVK_Space), option: true, shift: true)
        case .openSettings:
            KeyShortcut(keyCode: UInt16(kVK_ANSI_Comma), command: true)
        }
    }

    public var focusAction: FocusAction {
        switch self {
        case .focusSidebar: .focusSidebar
        case .focusTerminal: .focusTerminal
        case .nextAgent: .nextAgent
        case .previousAgent: .previousAgent
        case .lastAgent: .lastAgent
        case .toggleZenMode: .toggleZenMode
        case .openSearchPalette: .openSearchPalette
        case .openGlobalSearch: .openGlobalSearch
        case .openSessionHistory: .openSessionHistory
        case .openAttentionQueue: .openAttentionQueue
        case .openDispatchGraph: .openDispatchGraph
        case .openDocument: .openDocument
        case .shrinkSidebar: .shrinkSidebar
        case .widenSidebar: .widenSidebar
        case .resetSidebarWidth: .resetSidebarWidth
        case .newLocalTab: .newLocalTab
        case .closeCurrentPaneOrTab: .closeCurrentPaneOrTab
        case .previousTab: .previousTab
        case .nextTab: .nextTab
        case .splitHorizontal: .splitHorizontal
        case .splitVertical: .splitVertical
        case .focusSplitLeft: .focusSplitLeft
        case .focusSplitDown: .focusSplitDown
        case .focusSplitUp: .focusSplitUp
        case .focusSplitRight: .focusSplitRight
        case .closeSplitPane: .closeSplitPane
        case .toggleSplitZoom: .toggleSplitZoom
        case .pullPane: .pullPane
        case .undockSplitPane: .undockSplitPane
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case .copyMode: .enterCopyMode
        case .pickText: .pickText
        case .copyPaneID: .copyActivePaneID
        case .togglePersist: .toggleActivePersist
        case .toggleSleep: .toggleActiveSleep
        case .quickTerminal: .toggleQuickTerminal
        case .voice: .toggleVoice
        case .openSettings: .openSettings
        }
    }
}

public struct KeyShortcut: Hashable, Sendable, Codable, CustomStringConvertible {
    public let keyCode: UInt16
    public let command: Bool
    public let option: Bool
    public let control: Bool
    public let shift: Bool

    public init(
        keyCode: UInt16,
        command: Bool = false,
        option: Bool = false,
        control: Bool = false,
        shift: Bool = false
    ) {
        self.keyCode = keyCode
        self.command = command
        self.option = option
        self.control = control
        self.shift = shift
    }

    public var description: String { displayString }

    public var hasPrimaryModifier: Bool {
        command || option || control
    }

    public var isFunctionKey: Bool {
        Self.functionKeyIndex(for: keyCode) != nil
    }

    public var isValidGlobalBinding: Bool {
        guard !Self.modifierKeyCodes.contains(keyCode), keyCode != UInt16(kVK_Escape) else {
            return false
        }
        guard Self.keyInfo(for: keyCode) != nil else {
            return false
        }
        return hasPrimaryModifier || isFunctionKey
    }

    public var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if option { flags.insert(.option) }
        if control { flags.insert(.control) }
        if shift { flags.insert(.shift) }
        return flags
    }

    public var displayString: String {
        var out = ""
        if control { out += "⌃" }
        if option { out += "⌥" }
        if shift { out += "⇧" }
        if command { out += "⌘" }
        out += Self.keyInfo(for: keyCode)?.display ?? "Key(\(keyCode))"
        return out
    }

    public var configString: String {
        var parts: [String] = []
        if control { parts.append("ctrl") }
        if option { parts.append("opt") }
        if shift { parts.append("shift") }
        if command { parts.append("cmd") }
        parts.append(Self.keyInfo(for: keyCode)?.config ?? "key\(keyCode)")
        return parts.joined(separator: "+")
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        let tokens = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard !tokens.isEmpty else { return nil }

        var command = false
        var option = false
        var control = false
        var shift = false

        for mod in tokens.dropLast() {
            switch mod.trimmingCharacters(in: .whitespaces) {
            case "cmd", "command", "super", "meta":
                command = true
            case "opt", "option", "alt":
                option = true
            case "ctrl", "control":
                control = true
            case "shift":
                shift = true
            default:
                return nil
            }
        }

        let keyToken = tokens.last!.trimmingCharacters(in: .whitespaces)
        guard let code = Self.keyCode(forConfigToken: keyToken) else { return nil }

        let candidate = KeyShortcut(
            keyCode: code,
            command: command,
            option: option,
            control: control,
            shift: shift
        )
        guard candidate.isValidGlobalBinding else { return nil }
        self = candidate
    }

    public func matches(_ snapshot: KeyEventSnapshot) -> Bool {
        guard snapshot.keyCode == keyCode else { return false }
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        return snapshot.modifierFlags.intersection(relevant) == modifierFlags
    }

    public static func from(event: NSEvent) -> KeyShortcut? {
        let keyCode = event.keyCode
        guard !modifierKeyCodes.contains(keyCode), keyCode != UInt16(kVK_Escape) else {
            return nil
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let candidate = KeyShortcut(
            keyCode: keyCode,
            command: mods.contains(.command),
            option: mods.contains(.option),
            control: mods.contains(.control),
            shift: mods.contains(.shift)
        )
        return candidate.isValidGlobalBinding ? candidate : nil
    }

    public var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard let info = Self.keyInfo(for: keyCode), let key = info.menuKey else {
            return nil
        }
        return (key: key, modifiers: modifierFlags)
    }

    // MARK: - Keycode Table

    private struct KeyInfo {
        let code: UInt16
        let display: String
        let config: String
        let aliases: [String]
        let menuKey: String?
    }

    private static let modifierKeyCodes: Set<UInt16> = [
        UInt16(kVK_Command),
        UInt16(kVK_RightCommand),
        UInt16(kVK_Shift),
        UInt16(kVK_RightShift),
        UInt16(kVK_Option),
        UInt16(kVK_RightOption),
        UInt16(kVK_Control),
        UInt16(kVK_RightControl),
        UInt16(kVK_CapsLock),
        UInt16(kVK_Function),
    ]

    private static func fnMenuKey(_ index: Int) -> String {
        String(UnicodeScalar(NSF1FunctionKey + (index - 1))!)
    }

    private static let keyTable: [KeyInfo] = [
        // Letters
        KeyInfo(code: UInt16(kVK_ANSI_A), display: "A", config: "a", aliases: [], menuKey: "a"),
        KeyInfo(code: UInt16(kVK_ANSI_B), display: "B", config: "b", aliases: [], menuKey: "b"),
        KeyInfo(code: UInt16(kVK_ANSI_C), display: "C", config: "c", aliases: [], menuKey: "c"),
        KeyInfo(code: UInt16(kVK_ANSI_D), display: "D", config: "d", aliases: [], menuKey: "d"),
        KeyInfo(code: UInt16(kVK_ANSI_E), display: "E", config: "e", aliases: [], menuKey: "e"),
        KeyInfo(code: UInt16(kVK_ANSI_F), display: "F", config: "f", aliases: [], menuKey: "f"),
        KeyInfo(code: UInt16(kVK_ANSI_G), display: "G", config: "g", aliases: [], menuKey: "g"),
        KeyInfo(code: UInt16(kVK_ANSI_H), display: "H", config: "h", aliases: [], menuKey: "h"),
        KeyInfo(code: UInt16(kVK_ANSI_I), display: "I", config: "i", aliases: [], menuKey: "i"),
        KeyInfo(code: UInt16(kVK_ANSI_J), display: "J", config: "j", aliases: [], menuKey: "j"),
        KeyInfo(code: UInt16(kVK_ANSI_K), display: "K", config: "k", aliases: [], menuKey: "k"),
        KeyInfo(code: UInt16(kVK_ANSI_L), display: "L", config: "l", aliases: [], menuKey: "l"),
        KeyInfo(code: UInt16(kVK_ANSI_M), display: "M", config: "m", aliases: [], menuKey: "m"),
        KeyInfo(code: UInt16(kVK_ANSI_N), display: "N", config: "n", aliases: [], menuKey: "n"),
        KeyInfo(code: UInt16(kVK_ANSI_O), display: "O", config: "o", aliases: [], menuKey: "o"),
        KeyInfo(code: UInt16(kVK_ANSI_P), display: "P", config: "p", aliases: [], menuKey: "p"),
        KeyInfo(code: UInt16(kVK_ANSI_Q), display: "Q", config: "q", aliases: [], menuKey: "q"),
        KeyInfo(code: UInt16(kVK_ANSI_R), display: "R", config: "r", aliases: [], menuKey: "r"),
        KeyInfo(code: UInt16(kVK_ANSI_S), display: "S", config: "s", aliases: [], menuKey: "s"),
        KeyInfo(code: UInt16(kVK_ANSI_T), display: "T", config: "t", aliases: [], menuKey: "t"),
        KeyInfo(code: UInt16(kVK_ANSI_U), display: "U", config: "u", aliases: [], menuKey: "u"),
        KeyInfo(code: UInt16(kVK_ANSI_V), display: "V", config: "v", aliases: [], menuKey: "v"),
        KeyInfo(code: UInt16(kVK_ANSI_W), display: "W", config: "w", aliases: [], menuKey: "w"),
        KeyInfo(code: UInt16(kVK_ANSI_X), display: "X", config: "x", aliases: [], menuKey: "x"),
        KeyInfo(code: UInt16(kVK_ANSI_Y), display: "Y", config: "y", aliases: [], menuKey: "y"),
        KeyInfo(code: UInt16(kVK_ANSI_Z), display: "Z", config: "z", aliases: [], menuKey: "z"),
        // Digits
        KeyInfo(code: UInt16(kVK_ANSI_0), display: "0", config: "0", aliases: [], menuKey: "0"),
        KeyInfo(code: UInt16(kVK_ANSI_1), display: "1", config: "1", aliases: [], menuKey: "1"),
        KeyInfo(code: UInt16(kVK_ANSI_2), display: "2", config: "2", aliases: [], menuKey: "2"),
        KeyInfo(code: UInt16(kVK_ANSI_3), display: "3", config: "3", aliases: [], menuKey: "3"),
        KeyInfo(code: UInt16(kVK_ANSI_4), display: "4", config: "4", aliases: [], menuKey: "4"),
        KeyInfo(code: UInt16(kVK_ANSI_5), display: "5", config: "5", aliases: [], menuKey: "5"),
        KeyInfo(code: UInt16(kVK_ANSI_6), display: "6", config: "6", aliases: [], menuKey: "6"),
        KeyInfo(code: UInt16(kVK_ANSI_7), display: "7", config: "7", aliases: [], menuKey: "7"),
        KeyInfo(code: UInt16(kVK_ANSI_8), display: "8", config: "8", aliases: [], menuKey: "8"),
        KeyInfo(code: UInt16(kVK_ANSI_9), display: "9", config: "9", aliases: [], menuKey: "9"),
        // Punctuation
        KeyInfo(code: UInt16(kVK_ANSI_Comma), display: ",", config: "comma", aliases: [","], menuKey: ","),
        KeyInfo(code: UInt16(kVK_ANSI_Period), display: ".", config: "period", aliases: ["."], menuKey: "."),
        KeyInfo(code: UInt16(kVK_ANSI_Slash), display: "/", config: "slash", aliases: ["/"], menuKey: "/"),
        KeyInfo(code: UInt16(kVK_ANSI_Semicolon), display: ";", config: "semicolon", aliases: [";"], menuKey: ";"),
        KeyInfo(code: UInt16(kVK_ANSI_Quote), display: "'", config: "quote", aliases: ["'"], menuKey: "'"),
        KeyInfo(code: UInt16(kVK_ANSI_LeftBracket), display: "[", config: "[", aliases: ["leftbracket", "lbracket"], menuKey: "["),
        KeyInfo(code: UInt16(kVK_ANSI_RightBracket), display: "]", config: "]", aliases: ["rightbracket", "rbracket"], menuKey: "]"),
        KeyInfo(code: UInt16(kVK_ANSI_Backslash), display: "\\", config: "\\", aliases: ["backslash"], menuKey: "\\"),
        KeyInfo(code: UInt16(kVK_ANSI_Minus), display: "-", config: "-", aliases: ["minus"], menuKey: "-"),
        KeyInfo(code: UInt16(kVK_ANSI_Equal), display: "=", config: "=", aliases: ["equal", "equals"], menuKey: "="),
        KeyInfo(code: UInt16(kVK_ANSI_Grave), display: "`", config: "grave", aliases: ["`", "backtick"], menuKey: "`"),
        // Arrows
        KeyInfo(code: UInt16(kVK_LeftArrow), display: "←", config: "left", aliases: [], menuKey: String(UnicodeScalar(NSLeftArrowFunctionKey)!)),
        KeyInfo(code: UInt16(kVK_RightArrow), display: "→", config: "right", aliases: [], menuKey: String(UnicodeScalar(NSRightArrowFunctionKey)!)),
        KeyInfo(code: UInt16(kVK_UpArrow), display: "↑", config: "up", aliases: [], menuKey: String(UnicodeScalar(NSUpArrowFunctionKey)!)),
        KeyInfo(code: UInt16(kVK_DownArrow), display: "↓", config: "down", aliases: [], menuKey: String(UnicodeScalar(NSDownArrowFunctionKey)!)),
        // Special
        KeyInfo(code: UInt16(kVK_Space), display: "Space", config: "space", aliases: [], menuKey: " "),
        KeyInfo(code: UInt16(kVK_Return), display: "↩", config: "return", aliases: ["enter"], menuKey: "\r"),
        KeyInfo(code: UInt16(kVK_Tab), display: "⇥", config: "tab", aliases: [], menuKey: "\t"),
        KeyInfo(code: UInt16(kVK_Delete), display: "⌫", config: "backspace", aliases: ["delete"], menuKey: String(UnicodeScalar(NSBackspaceCharacter)!)),
        KeyInfo(code: UInt16(kVK_Escape), display: "Esc", config: "escape", aliases: ["esc"], menuKey: nil),
        // Function keys
        KeyInfo(code: UInt16(kVK_F1), display: "F1", config: "f1", aliases: [], menuKey: fnMenuKey(1)),
        KeyInfo(code: UInt16(kVK_F2), display: "F2", config: "f2", aliases: [], menuKey: fnMenuKey(2)),
        KeyInfo(code: UInt16(kVK_F3), display: "F3", config: "f3", aliases: [], menuKey: fnMenuKey(3)),
        KeyInfo(code: UInt16(kVK_F4), display: "F4", config: "f4", aliases: [], menuKey: fnMenuKey(4)),
        KeyInfo(code: UInt16(kVK_F5), display: "F5", config: "f5", aliases: [], menuKey: fnMenuKey(5)),
        KeyInfo(code: UInt16(kVK_F6), display: "F6", config: "f6", aliases: [], menuKey: fnMenuKey(6)),
        KeyInfo(code: UInt16(kVK_F7), display: "F7", config: "f7", aliases: [], menuKey: fnMenuKey(7)),
        KeyInfo(code: UInt16(kVK_F8), display: "F8", config: "f8", aliases: [], menuKey: fnMenuKey(8)),
        KeyInfo(code: UInt16(kVK_F9), display: "F9", config: "f9", aliases: [], menuKey: fnMenuKey(9)),
        KeyInfo(code: UInt16(kVK_F10), display: "F10", config: "f10", aliases: [], menuKey: fnMenuKey(10)),
        KeyInfo(code: UInt16(kVK_F11), display: "F11", config: "f11", aliases: [], menuKey: fnMenuKey(11)),
        KeyInfo(code: UInt16(kVK_F12), display: "F12", config: "f12", aliases: [], menuKey: fnMenuKey(12)),
    ]

    private static let keyInfoByCode: [UInt16: KeyInfo] = {
        Dictionary(uniqueKeysWithValues: keyTable.map { ($0.code, $0) })
    }()

    private static let keyCodeByToken: [String: UInt16] = {
        var map: [String: UInt16] = [:]
        for info in keyTable {
            map[info.config] = info.code
            for alias in info.aliases {
                map[alias] = info.code
            }
        }
        return map
    }()

    private static func keyInfo(for code: UInt16) -> KeyInfo? {
        keyInfoByCode[code]
    }

    static func keyCode(forConfigToken token: String) -> UInt16? {
        keyCodeByToken[token]
    }

    private static func functionKeyIndex(for code: UInt16) -> Int? {
        switch Int(code) {
        case kVK_F1: 1
        case kVK_F2: 2
        case kVK_F3: 3
        case kVK_F4: 4
        case kVK_F5: 5
        case kVK_F6: 6
        case kVK_F7: 7
        case kVK_F8: 8
        case kVK_F9: 9
        case kVK_F10: 10
        case kVK_F11: 11
        case kVK_F12: 12
        default: nil
        }
    }
}

public struct ShortcutRegistry: Sendable, Equatable {
    public static let empty = ShortcutRegistry()

    public let overrides: [ShortcutActionID: KeyShortcut]
    private let overriddenFocusActions: [FocusAction]

    public init(overrides: [ShortcutActionID: KeyShortcut] = [:]) {
        var filtered: [ShortcutActionID: KeyShortcut] = [:]
        var actions: [FocusAction] = []
        for (actionID, shortcut) in overrides where shortcut.isValidGlobalBinding && shortcut != actionID.defaultBinding {
            filtered[actionID] = shortcut
            if !actions.contains(actionID.focusAction) {
                actions.append(actionID.focusAction)
            }
        }
        self.overrides = filtered
        self.overriddenFocusActions = actions
    }

    public init(configMap: [String: String]) {
        var parsed: [ShortcutActionID: KeyShortcut] = [:]
        for (rawKey, rawValue) in configMap {
            guard let actionID = ShortcutActionID(rawValue: rawKey.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let shortcut = KeyShortcut(parsing: rawValue)
            else {
                continue
            }
            parsed[actionID] = shortcut
        }
        self.init(overrides: parsed)
    }

    public func toConfigMap() -> [String: String] {
        var map: [String: String] = [:]
        for (actionID, shortcut) in overrides {
            map[actionID.rawValue] = shortcut.configString
        }
        return map
    }

    public func binding(for action: ShortcutActionID) -> KeyShortcut {
        overrides[action] ?? action.defaultBinding
    }

    public func isCustomized(_ action: ShortcutActionID) -> Bool {
        overrides[action] != nil
    }

    /// `isVoiceAvailable`: a shortcut that does not exist for the user takes no keys.
    public func conflictingAction(for shortcut: KeyShortcut, excluding: ShortcutActionID, isVoiceAvailable: Bool = true) -> ShortcutActionID? {
        for action in ShortcutActionID.allCases where action != excluding && (action != .voice || isVoiceAvailable) {
            if binding(for: action) == shortcut {
                return action
            }
        }
        return nil
    }

    /// Without voice its shortcut is free for another action.
    public func matchOverride(_ snapshot: KeyEventSnapshot, isVoiceAvailable: Bool = true) -> FocusAction? {
        for action in ShortcutActionID.allCases where action != .voice || isVoiceAvailable {
            if let custom = overrides[action], custom.matches(snapshot) {
                return action.focusAction
            }
        }
        return nil
    }

    public func isOverridden(_ focusAction: FocusAction) -> Bool {
        overriddenFocusActions.contains(focusAction)
    }
}
