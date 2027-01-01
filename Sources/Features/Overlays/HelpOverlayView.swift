import SwiftUI

public struct HelpOverlayView: View {
    struct Row {
        let keys: [String]
        let text: String
    }

    struct Section {
        let title: String
        let rows: [Row]
    }

    public let palette: NekoxThemePalette
    public let shortcuts: ShortcutRegistry
    public let showsVoice: Bool
    public let onDismiss: () -> Void

    public init(palette: NekoxThemePalette, shortcuts: ShortcutRegistry = .empty, showsVoice: Bool = false, onDismiss: @escaping () -> Void) {
        self.palette = palette
        self.shortcuts = shortcuts
        self.showsVoice = showsVoice
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let global = Self.globalSections(shortcuts: shortcuts, showsVoice: showsVoice) + [Self.copyModeSection]
        let others = Self.sidebarSections + [Self.overlaySection(shortcuts: shortcuts), Self.documentSection]
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        OverlayIconTile(systemName: "keyboard", palette: palette)
                        Text(L10n.s("快捷键", "Keyboard Shortcuts"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    OverlayDivider(palette: palette)
                    ScrollView(.vertical) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 24) {
                                column(global)
                                column(others)
                            }
                            .frame(minWidth: 620, idealWidth: 620, maxWidth: .infinity)
                            column(global + others)
                        }
                        .padding(18)
                    }
                    OverlayFooter(hints: [], palette: palette)
                }
            }
            .frame(maxWidth: 780, maxHeight: 700)
            .padding(24)
        }
    }

    private func column(_ sections: [Section]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    ForEach(section.rows, id: \.text) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            HStack(spacing: 3) {
                                ForEach(row.keys, id: \.self) { OverlayKeycap($0, palette: palette) }
                            }
                            .frame(width: 108, alignment: .leading)
                            Text(row.text)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textPrimary.swiftUIColor)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Keys

@MainActor
extension HelpOverlayView {
    /// Shown together, as one row.
    static let globalGroups: [(category: ShortcutCategory, actions: [ShortcutActionID])] = [
        (.windowFocus, [.nextAgent, .previousAgent]),
        (.windowFocus, [.lastAgent]),
        (.windowFocus, [.openSearchPalette]),
        (.windowFocus, [.openGlobalSearch]),
        (.windowFocus, [.openSessionHistory]),
        (.windowFocus, [.openAttentionQueue]),
        (.windowFocus, [.openDispatchGraph]),
        (.windowFocus, [.openDocument]),
        (.windowFocus, [.focusSidebar]),
        (.windowFocus, [.focusTerminal]),
        (.windowFocus, [.toggleZenMode]),
        (.windowFocus, [.shrinkSidebar, .widenSidebar, .resetSidebarWidth]),
        (.tabsSplits, [.newLocalTab]),
        (.tabsSplits, [.closeCurrentPaneOrTab]),
        (.tabsSplits, [.previousTab, .nextTab]),
        (.tabsSplits, [.splitHorizontal, .splitVertical]),
        (.tabsSplits, [.focusSplitLeft, .focusSplitDown, .focusSplitUp, .focusSplitRight]),
        (.tabsSplits, [.pullPane, .undockSplitPane]),
        (.tabsSplits, [.toggleSplitZoom, .closeSplitPane]),
        (.tabsSplits, [.pageUp, .pageDown]),
        (.tabsSplits, [.copyMode]),
        (.tabsSplits, [.pickText]),
        (.tabsSplits, [.copyPaneID]),
        (.tabsSplits, [.togglePersist]),
        (.tabsSplits, [.toggleSleep]),
        (.app, [.quickTerminal]),
        (.app, [.voice]),
        (.app, [.openSettings]),
    ]

    static func globalSections(shortcuts: ShortcutRegistry, showsVoice: Bool = false) -> [Section] {
        ShortcutCategory.allCases.map { category in
            var rows = globalGroups.filter { $0.category == category && (showsVoice || $0.actions != [.voice]) }.map { group in
                Row(keys: keys(of: group.actions, shortcuts: shortcuts), text: title(of: group.actions))
            }
            switch category {
            case .tabsSplits: rows.insert(Row(keys: ["⌘1–9"], text: L10n.s("第 1–9 个标签页", "Tab 1–9")), at: 3)
            case .app: rows.append(Row(keys: ["⌘Q"], text: L10n.s("退出", "Quit")))
            case .windowFocus: break
            }
            return Section(title: category.localizedTitle, rows: rows)
        }
    }

    private static func title(of actions: [ShortcutActionID]) -> String {
        switch actions[0] {
        case .nextAgent: L10n.s("侧边栏下一个 / 上一个", "Next / Previous in Sidebar")
        case .shrinkSidebar: L10n.s("侧边栏收窄 / 加宽 / 重置", "Narrow / Widen / Reset Sidebar")
        case .previousTab: L10n.s("上一个 / 下一个标签页", "Previous / Next Tab")
        case .splitHorizontal: L10n.s("左右 / 上下分屏", "Split Horizontally / Vertically")
        case .focusSplitLeft: L10n.s("焦点移到左 / 下 / 上 / 右边的分屏", "Focus Split Left / Down / Up / Right")
        case .pullPane: L10n.s("拉入 Pane / 移出 Pane", "Pull Pane In / Move Pane Out")
        case .toggleSplitZoom: L10n.s("缩放分屏 / 关闭分屏", "Zoom Split / Close Split")
        case .pageUp: L10n.s("终端向上 / 向下翻页", "Page Up / Down in Terminal")
        default: actions[0].localizedTitle
        }
    }

    /// The keys that work besides the ones in the settings, as long as the user has not changed those.
    private static func alternatives(of action: ShortcutActionID) -> [String] {
        switch action {
        case .focusSidebar: ["⌥H", "⌃⇧H"]
        case .focusTerminal: ["⌃⇧L"]
        case .toggleZenMode: ["⌥\\"]
        case .copyMode: ["⌃⌥Y"]
        case .previousTab: ["⇧⌘[/]"]
        default: []
        }
    }

    /// `⌃⌥H/J/K/L` for keys that only differ in the letter.
    private static func keys(of actions: [ShortcutActionID], shortcuts: ShortcutRegistry) -> [String] {
        let all = actions.map { shortcuts.binding(for: $0).displayString }
        let modifiers = String(all[0].prefix { "⌃⌥⇧⌘".contains($0) })
        let isShared = all.allSatisfy { $0.prefix { "⌃⌥⇧⌘".contains($0) } == modifiers }
        let own = isShared ? [modifiers + all.map { $0.dropFirst(modifiers.count) }.joined(separator: "/")] : all
        return own + (actions.contains(where: shortcuts.isCustomized) ? [] : alternatives(of: actions[0]))
    }

    static var sidebarSections: [Section] {
        [
            Section(title: L10n.s("侧边栏：浏览", "Sidebar: Browse"), rows: [
                Row(keys: ["j", "k", "↓", "↑"], text: L10n.s("下一个 / 上一个", "Next / Previous")),
                Row(keys: ["g", "G"], text: L10n.s("第一个 / 最后一个", "First / Last")),
                Row(keys: ["1–9"], text: L10n.s("第 1–9 个", "Item 1–9")),
                Row(keys: ["Tab"], text: L10n.s("进入下一个待办", "Open the Next To Do")),
                Row(keys: ["↵", "l", "→"], text: L10n.s("打开，进入终端", "Open, and Go to the Terminal")),
                Row(keys: ["t"], text: L10n.s("在后台打开", "Open in Background")),
                Row(keys: ["Space"], text: L10n.s("标为已读，分组则折叠", "Mark as Read, or Fold a Group")),
                Row(keys: ["z", "h", "←"], text: L10n.s("折叠", "Fold")),
                Row(keys: ["Z"], text: L10n.s("全部折叠 / 展开", "Fold / Unfold All")),
                Row(keys: ["c"], text: L10n.s("显示子 Agent", "Show Child Agents")),
                Row(keys: ["a", "b", "w"], text: L10n.s("全部 / 待办 / 工作中", "All / To Do / Working")),
                Row(keys: ["s"], text: L10n.s("显示普通终端", "Show Plain Shells")),
                Row(keys: ["f"], text: L10n.s("切换主机", "Next Host")),
                Row(keys: ["o"], text: L10n.s("按主机 / 按状态", "By Host / By Status")),
                Row(keys: ["/"], text: L10n.s("快速跳转", "Quick Jump")),
                Row(keys: ["[", "]", "="], text: L10n.s("收窄 / 加宽 / 重置宽度", "Narrow / Widen / Reset Width")),
                Row(keys: ["\\"], text: L10n.s("收起侧边栏", "Collapse Sidebar")),
            ]),
            Section(title: L10n.s("侧边栏：管理", "Sidebar: Manage"), rows: [
                Row(keys: ["n", "N"], text: L10n.s("新建 Window / Session", "New Window / Session")),
                Row(keys: ["A"], text: L10n.s("用模板或 Agent 新开窗口", "New Window from a Template or Agent")),
                Row(keys: ["r", "R"], text: L10n.s("重命名 Agent / Window", "Rename Agent / Window")),
                Row(keys: ["p", "P"], text: L10n.s("置顶 / 持久化", "Pin / Persist")),
                Row(keys: ["y"], text: L10n.s("复制 Pane ID", "Copy Pane ID")),
                Row(keys: ["d"], text: L10n.s("派单关系", "Dispatch Graph")),
                Row(keys: ["x"], text: L10n.s("向终端发送 Esc", "Send Esc to the Terminal")),
                Row(keys: ["K"], text: L10n.s("关闭 Pane", "Close Pane")),
                Row(keys: ["X", "u"], text: L10n.s("隐藏 / 撤销", "Hide / Undo")),
                Row(keys: ["H", "v"], text: L10n.s("显示隐藏项 / 隐藏规则", "Show Hidden / Hidden Rules")),
                Row(keys: ["M"], text: L10n.s("静音通知", "Mute Notifications")),
                Row(keys: ["⌃R"], text: L10n.s("刷新", "Refresh")),
                Row(keys: ["T"], text: L10n.s("切换主题", "Change Theme")),
                Row(keys: ["?"], text: L10n.s("快捷键", "Keyboard Shortcuts")),
                Row(keys: ["q"], text: L10n.s("退出", "Quit")),
            ]),
        ]
    }

    static var copyModeSection: Section {
        Section(title: L10n.s("复制模式", "Copy Mode"), rows: [
            Row(keys: ["h/j/k/l"], text: L10n.s("移动", "Move")),
            Row(keys: ["w", "b", "e"], text: L10n.s("按词移动", "Move by Word")),
            Row(keys: ["0", "^", "$"], text: L10n.s("行首 / 第一个字 / 行尾", "Line Start / First Character / End")),
            Row(keys: ["g", "G"], text: L10n.s("顶部 / 底部", "Top / Bottom")),
            Row(keys: ["⌃D/U"], text: L10n.s("向下 / 向上半页", "Half a Page Down / Up")),
            Row(keys: ["⌃F/B"], text: L10n.s("向下 / 向上一页", "Page Down / Up")),
            Row(keys: ["v", "V", "⌃V"], text: L10n.s("按字 / 按行 / 按块选择", "Select Characters / Lines / Block")),
            Row(keys: ["o"], text: L10n.s("移到选区另一端", "Go to the Other End")),
            Row(keys: ["/", "?"], text: L10n.s("向下 / 向上搜索", "Search Down / Up")),
            Row(keys: ["n", "N"], text: L10n.s("下一个 / 上一个匹配", "Next / Previous Match")),
            Row(keys: ["y", "q"], text: L10n.s("复制 / 退出", "Copy / Exit")),
        ])
    }

    static var documentSection: Section {
        Section(title: "Markdown", rows: [
            Row(keys: ["⌘↵"], text: L10n.s("打开文档：用内置窗口打开", "Open Document: Open in Nekox")),
            Row(keys: ["o"], text: L10n.s("文档窗口：用命令打开", "Document Window: Open with the Command")),
        ])
    }

    /// Only what is not at the bottom of the overlay itself.
    static func overlaySection(shortcuts: ShortcutRegistry) -> Section {
        // One of them can have the key for something else.
        let copies = [(OverlayKind.search, L10n.s("快速跳转", "Quick Jump")), (.globalSearch, L10n.s("全局搜索", "Global Search"))]
            .compactMap { kind, name in FocusRouter.copyIDKey(in: kind, shortcuts: shortcuts).map { (key: $0, name: name) } }
        let places = copies.map(\.name).joined(separator: L10n.s("、", ", "))
        return Section(title: L10n.s("浮层", "Overlays"), rows: [
            Row(keys: ["⌃J", "⌃K"], text: L10n.s("搜索列表里下一个 / 上一个", "Next / Previous in a Search List")),
            Row(keys: ["⌘↵"], text: L10n.s("快速跳转、全局搜索：把 ID 填进终端", "Quick Jump, Global Search: Insert the ID into the Terminal")),
            copies.first.map { Row(keys: [$0.key], text: L10n.s("\(places)：复制 ID", "\(places): Copy the ID")) },
            Row(keys: ["Tab", "⇧Tab"], text: L10n.s("搜索列表：下一个 / 上一个分类", "Search List: Next / Previous Category")),
            Row(keys: ["y", "n", "Space"], text: L10n.s("关闭 Pane：确认 / 取消 / 看进程", "Close Pane: Confirm / Cancel / Processes")),
            Row(keys: ["←", "→"], text: L10n.s("图片：上一张 / 下一张", "Picture: Previous / Next")),
            Row(keys: ["+", "−", "0"], text: L10n.s("图片：放大 / 缩小 / 还原", "Picture: Zoom In / Out / Reset")),
            Row(keys: ["⌘C", "⌘S"], text: L10n.s("图片：复制 / 保存", "Picture: Copy / Save")),
        ].compactMap { $0 })
    }
}
