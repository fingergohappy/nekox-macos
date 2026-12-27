import AppKit
import Foundation
import Observation
import SwiftUI

final class NonHitTestingAnchorView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// Tells where a row is, and that it has to be in sight once it draws the highlight.
private struct RowPlace: ViewModifier {
    nonisolated static let list = "sidebar list"

    private struct Shown: Equatable {
        let isSelected: Bool
        let scrolls: Bool
    }

    let rowID: String
    let navModel: SidebarNavigationModel
    let scrolls: Bool

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.list)) } action: { [navModel, rowID] in
                navModel.place(rowID, at: $0)
            }
            .onChange(of: Shown(isSelected: navModel.selection(of: rowID).isSelected, scrolls: scrolls), initial: true) { old, new in
                // The same twice: the row was just made.
                if new.isSelected { navModel.show(rowID, scrolls: new.scrolls, isNew: old == new) }
            }
    }
}

/// Draws its content again when the selection comes to this row or leaves it, and on no other move.
private struct SelectableRow<Content: View>: View {
    let selection: RowSelection
    @ViewBuilder let content: (_ isSelected: Bool, _ isSettled: Bool) -> Content

    var body: some View {
        content(selection.isSelected, selection.isSettled)
    }
}

/// The line between two rows, not to be seen next to the selected one. It keeps its room, so that no row moves.
private struct RowDivider<Line: View>: View {
    let above: RowSelection
    let below: RowSelection
    let line: Line

    var body: some View {
        line.opacity(above.isSelected || below.isSelected ? 0 : 1)
    }
}

@MainActor
@Observable
public final class SidebarChromeState {
    public var palette: NekoxThemePalette
    public var focusZone: FocusZone
    public var sidebarWidth: CGFloat

    public init(
        palette: NekoxThemePalette,
        focusZone: FocusZone = .sidebar,
        sidebarWidth: CGFloat = 264
    ) {
        self.palette = palette
        self.focusZone = focusZone
        self.sidebarWidth = sidebarWidth
    }
}

public struct SidebarContextActions {
    public var onOpenItemInBackground: (AgentItem) -> Void
    public var onMarkItemRead: (AgentItem) -> Void
    public var onTogglePinItem: (AgentItem) -> Void
    public var onTogglePersistItem: (AgentItem) -> Void
    public var onRenameItem: (AgentItem) -> Void
    public var onCopyItemID: (AgentItem) -> Void
    public var onToggleHideItem: (AgentItem) -> Void
    public var onKillItem: (AgentItem) -> Void
    public var onOpenDispatchGraph: (AgentItem) -> Void
    public var onRenameSession: (SessionGroup) -> Void
    public var onCopySessionID: (SessionGroup) -> Void

    public init(
        onOpenItemInBackground: @escaping (AgentItem) -> Void = { _ in },
        onMarkItemRead: @escaping (AgentItem) -> Void = { _ in },
        onTogglePinItem: @escaping (AgentItem) -> Void = { _ in },
        onTogglePersistItem: @escaping (AgentItem) -> Void = { _ in },
        onRenameItem: @escaping (AgentItem) -> Void = { _ in },
        onCopyItemID: @escaping (AgentItem) -> Void = { _ in },
        onToggleHideItem: @escaping (AgentItem) -> Void = { _ in },
        onKillItem: @escaping (AgentItem) -> Void = { _ in },
        onOpenDispatchGraph: @escaping (AgentItem) -> Void = { _ in },
        onRenameSession: @escaping (SessionGroup) -> Void = { _ in },
        onCopySessionID: @escaping (SessionGroup) -> Void = { _ in }
    ) {
        self.onOpenItemInBackground = onOpenItemInBackground
        self.onMarkItemRead = onMarkItemRead
        self.onTogglePinItem = onTogglePinItem
        self.onTogglePersistItem = onTogglePersistItem
        self.onRenameItem = onRenameItem
        self.onCopyItemID = onCopyItemID
        self.onToggleHideItem = onToggleHideItem
        self.onKillItem = onKillItem
        self.onOpenDispatchGraph = onOpenDispatchGraph
        self.onRenameSession = onRenameSession
        self.onCopySessionID = onCopySessionID
    }
}

public struct SidebarView: View {
    public let appState: AppState
    public let navModel: SidebarNavigationModel
    public let chromeState: SidebarChromeState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let onSelectRow: (String) -> Void
    /// Gets the row as well: an agent can have more than one.
    public let onCommitItem: (AgentItem, String) -> Void
    public let onToggleHost: (String) -> Void
    public let onToggleSession: (String) -> Void
    public let onFocusSidebar: () -> Void
    public let onFilterChange: (SidebarFilter) -> Void
    public let onBackendFilterChange: (BackendFilter) -> Void
    public let onToggleBareShells: () -> Void
    public let onCycleHostFilter: () -> Void
    public let onTogglePeekHidden: () -> Void
    public let onToggleMute: () -> Void
    public let onOpenHelp: () -> Void
    public let onOpenSearch: () -> Void
    public let onNewSessionForHost: (HostConfig) -> Void
    public let onNewWindowForSession: (SessionGroup) -> Void
    public let onOpenAttentionQueue: () -> Void
    public let onToggleShowChildAgents: () -> Void
    public let onToggleChildren: (String) -> Void
    public let onOpenDispatchGraph: (String?) -> Void
    public let contextActions: SidebarContextActions

    private var palette: NekoxThemePalette {
        chromeState.palette
    }

    private var focusZone: FocusZone {
        chromeState.focusZone
    }

    private var sidebarWidth: CGFloat {
        chromeState.sidebarWidth
    }

    private var isSidebarFocused: Bool {
        focusZone == .sidebar
    }

    /// While someone works in the terminal, the list stays where it is when a read agent leaves it.
    private var scrollsToSelection: Bool {
        isSidebarFocused || !navModel.wentOnByItself
    }

    public init(
        appState: AppState,
        navModel: SidebarNavigationModel,
        chromeState: SidebarChromeState,
        onSelectRow: @escaping (String) -> Void,
        onCommitItem: @escaping (AgentItem, String) -> Void,
        onToggleHost: @escaping (String) -> Void,
        onToggleSession: @escaping (String) -> Void,
        onFocusSidebar: @escaping () -> Void,
        onFilterChange: @escaping (SidebarFilter) -> Void,
        onBackendFilterChange: @escaping (BackendFilter) -> Void = { _ in },
        onToggleBareShells: @escaping () -> Void,
        onCycleHostFilter: @escaping () -> Void,
        onTogglePeekHidden: @escaping () -> Void = {},
        onToggleMute: @escaping () -> Void = {},
        onOpenHelp: @escaping () -> Void = {},
        onOpenSearch: @escaping () -> Void = {},
        onNewSessionForHost: @escaping (HostConfig) -> Void = { _ in },
        onNewWindowForSession: @escaping (SessionGroup) -> Void = { _ in },
        onOpenAttentionQueue: @escaping () -> Void = {},
        onToggleShowChildAgents: @escaping () -> Void = {},
        onToggleChildren: @escaping (String) -> Void = { _ in },
        onOpenDispatchGraph: @escaping (String?) -> Void = { _ in },
        contextActions: SidebarContextActions = SidebarContextActions()
    ) {
        self.appState = appState
        self.navModel = navModel
        self.chromeState = chromeState
        self.onSelectRow = onSelectRow
        self.onCommitItem = onCommitItem
        self.onToggleHost = onToggleHost
        self.onToggleSession = onToggleSession
        self.onFocusSidebar = onFocusSidebar
        self.onFilterChange = onFilterChange
        self.onBackendFilterChange = onBackendFilterChange
        self.onToggleBareShells = onToggleBareShells
        self.onCycleHostFilter = onCycleHostFilter
        self.onTogglePeekHidden = onTogglePeekHidden
        self.onToggleMute = onToggleMute
        self.onOpenHelp = onOpenHelp
        self.onOpenSearch = onOpenSearch
        self.onNewSessionForHost = onNewSessionForHost
        self.onNewWindowForSession = onNewWindowForSession
        self.onOpenAttentionQueue = onOpenAttentionQueue
        self.onToggleShowChildAgents = onToggleShowChildAgents
        self.onToggleChildren = onToggleChildren
        self.onOpenDispatchGraph = onOpenDispatchGraph
        self.contextActions = contextActions
    }

    public var body: some View {
        let projection = appState.projection
        let shownItems = projection.allItems.filter {
            (appState.showBareShells || $0.provider.isAgent)
                && (appState.hostFilter.isEmpty || appState.canonicalHostID(for: $0.pane.hostID) == appState.hostFilter)
                && (!appState.hiddenState(of: $0).hidden || appState.peekHidden)
        }
        let backendItems = shownItems.filter(appState.backendFilter.matches)
        let countedAgents = backendItems.count {
            !$0.isChild(in: projection.parentKeys) || $0.provider.isAgent || appState.showChildAgents || appState.peekHidden
        }
        let tabItems = appState.tabItems
        let hasWaitingFoldedChild = backendItems.contains {
            $0.isChild(in: projection.parentKeys) && !appState.showChildAgents && $0.isWaitingForConfirmation
        }
        let axonCount = shownItems.count(where: \.isAxonBacked)
        let showBackendStrip = appState.config.isAxonConfigured || axonCount > 0 || appState.backendFilter != .all
        let showDispatchGraphButton = showBackendStrip || !appState.dispatchEdges.isEmpty || !projection.childSummaries.isEmpty

        VStack(spacing: 0) {
            SidebarHeader(chromeState: chromeState, isMuted: appState.notificationsMuted, onToggleMute: onToggleMute)
            HStack(spacing: 6) {
                SidebarSearchTrigger(palette: palette, action: onOpenSearch)
                if showDispatchGraphButton {
                    SidebarDispatchGraphButton(palette: palette, hasWaitingChild: hasWaitingFoldedChild, onOpen: onOpenDispatchGraph)
                }
                SidebarFilterMenu(
                    palette: palette,
                    filter: appState.filter,
                    backendFilter: appState.backendFilter,
                    showsBareShells: appState.showBareShells,
                    backendCounts: showBackendStrip ? .init(axon: axonCount, tmux: shownItems.count - axonCount) : nil,
                    onFilterChange: onFilterChange,
                    onBackendFilterChange: onBackendFilterChange,
                    onToggleBareShells: onToggleBareShells
                )
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 6) {
                SidebarTabBar(
                    palette: palette,
                    filter: appState.filter,
                    totalCount: countedAgents,
                    todoCount: tabItems.todo.count,
                    workingCount: tabItems.working.count,
                    isWaiting: tabItems.todo.contains { $0.item.isWaitingForConfirmation },
                    onFilterChange: onFilterChange
                )
                if !appState.hostFilter.isEmpty || appState.peekHidden || appState.showChildAgents {
                    filterChips(hiddenCount: max(projection.hiddenItemCount, appState.hiddenStore.count))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 6)
            treeScrollView(projection: projection)
            SidebarFooter(
                palette: palette,
                onlineHostCount: appState.snapshots.count(where: \.online),
                paneCount: projection.allItems.count,
                runCount: projection.allItems.count { SidebarFilter.running.matches($0) && (appState.showBareShells || $0.provider.isAgent) },
                onOpenHelp: onOpenHelp
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SidebarBackdrop(palette: palette))
        .ignoresSafeArea(.container, edges: .top)
    }

    private func filterChips(hiddenCount: Int) -> some View {
        HStack(spacing: 5) {
            if appState.peekHidden {
                SidebarFilterChip(
                    icon: "eye",
                    iconWeight: .semibold,
                    title: L10n.s("显示隐藏项", "Showing Hidden") + (hiddenCount > 0 ? " · \(hiddenCount)" : ""),
                    color: palette.readable(palette.stateWaiting).swiftUIColor,
                    fill: palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.11),
                    action: onTogglePeekHidden
                )
            }
            if appState.showChildAgents {
                SidebarFilterChip(
                    icon: nil,
                    title: L10n.s("↳ 显示子 Agent", "↳ Showing Child Agents"),
                    color: palette.borderFocusSidebar.swiftUIColor,
                    fill: palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11),
                    action: onToggleShowChildAgents
                )
            }
            if !appState.hostFilter.isEmpty {
                let host = appState.config.hosts.first { $0.id == appState.hostFilter }
                SidebarFilterChip(
                    icon: host.map { HostIconStyle.resolve(for: $0).symbolName } ?? "pc",
                    title: host?.effectiveLabel ?? appState.hostFilter,
                    color: palette.textSecondary.swiftUIColor,
                    fill: palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.08 : 0.06),
                    action: onCycleHostFilter
                )
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Main Scroll Tree (Airy Native Source List on Liquid Glass)

    /// What is pinned, or the list of a tab that has no tree.
    @ViewBuilder
    private func topSections(projection: SidebarProjection) -> some View {
        if !projection.pinnedItems.isEmpty {
            sectionHeader(
                title: L10n.s("置顶", "Pinned"),
                icon: "pin.fill",
                meta: "\(projection.pinnedItems.count(where: { $0.depth == 0 }))",
                color: palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.92 : 0.86),
                topPadding: 6
            )
            rowCard(
                projection.pinnedItems,
                idPrefix: "pin",
                tint: palette.borderFocusSidebar.swiftUIColor,
                childSummaries: projection.childSummaries
            )
        }

        if appState.filter == .todo {
            ForEach(Self.todoGroups(projection.activeItems), id: \.state) { group in
                let color = statusSectionColor(group.state)
                sectionHeader(title: group.state.title, meta: "\(group.items.count)", color: color, topPadding: 6)
                rowCard(group.items, idPrefix: "active", tint: palette.color(of: group.state).swiftUIColor)
            }
        } else if !projection.activeItems.isEmpty {
            rowCard(projection.activeItems, idPrefix: "active", tint: palette.stateRunning.swiftUIColor)
        }

        if projection.activeItems.isEmpty, !projection.allItems.isEmpty {
            switch appState.filter {
            case .todo: OverlayEmptyText(L10n.s("没有待办", "Nothing to Do"), palette: palette)
            case .working: OverlayEmptyText(L10n.s("没有工作中的 Agent", "No Agents Working"), palette: palette)
            default: EmptyView()
            }
        }
    }

    /// The rows are in this order already.
    static func todoGroups(_ items: [ProjectedItem]) -> [(state: AgentState, items: [ProjectedItem])] {
        [AgentState.waiting, .done].compactMap { state in
            let rows = items.filter { $0.item.isWaitingForConfirmation == (state == .waiting) }
            return rows.isEmpty ? nil : (state, rows)
        }
    }

    private func treeScrollView(projection: SidebarProjection) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 3) {
                topSections(projection: projection)
                if !projection.statusGroups.isEmpty {
                    ForEach(Array(projection.statusGroups.enumerated()), id: \.element.id) { index, group in
                        sectionHeader(
                            title: group.state.title,
                            meta: "\(group.items.count)",
                            color: statusSectionColor(group.state),
                            topPadding: index == 0 && projection.pinnedItems.isEmpty ? 6 : 12
                        )
                        ForEach(group.items) { projected in
                            let rowID = "sitem:\(projected.id)"
                            SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, isSettled in AgentRowView(
                                projected: projected,
                                palette: palette,
                                isSelected: isSelected,
                                isSettled: isSettled,
                                isSidebarFocused: isSidebarFocused,
                                sidebarWidth: sidebarWidth,
                                includeHost: true,
                                indented: false,
                                showSubtitle: true,
                                childSummary: projection.childSummaries[projected.item.key],
                                isExpanded: !appState.foldedParentKeys.contains(projected.item.key),
                                onToggleChildren: { onToggleChildren(projected.item.key) },
                                onClick: { clickRow(projected.item, rowID: rowID, count: $0) }
                            )
                            .contextMenu {
                                itemContextMenu(for: projected, rowID: rowID)
                            }
                            }
                            .modifier(place(of: rowID))
                            .id(rowID)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(projection.hostGroups) { host in
                            hostCard(host, in: projection)
                        }
                    }
                    .padding(.top, projection.pinnedItems.isEmpty ? 0 : 7)
                }

                if projection.allItems.isEmpty && projection.hostGroups.isEmpty {
                    OverlayEmptyText(L10n.s("正在读取…", "Loading…"), palette: palette)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .coordinateSpace(.named(RowPlace.list))
            // Elsewhere the row draws it.
            .onChange(of: isSidebarFocused) { _, isFocused in if !isFocused { navModel.landSelection() } }
            .overlay {
                SelectionDrop(navModel: navModel, palette: palette) { [chromeState] in
                    chromeState.focusZone == .sidebar && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                }
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func hostCard(_ host: HostGroup, in projection: SidebarProjection) -> some View {
        let rowID = "host:\(host.id)"
        return VStack(alignment: .leading, spacing: 3) {
            SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, isSettled in
                SidebarHostRow(
                    host: host,
                    palette: palette,
                    sidebarWidth: sidebarWidth,
                    isSelected: isSelected,
                    isSettled: isSettled,
                    isSidebarFocused: isSidebarFocused,
                    onSelect: { onSelectRow(rowID) },
                    onToggle: { onToggleHost(host.id) },
                    onNewSession: { onNewSessionForHost(host.host) }
                )
            }
            .modifier(place(of: rowID))
            .id(rowID)

            if !host.isCollapsed && !host.sessions.isEmpty {
                Rectangle()
                    .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.35 : 0.45))
                    .frame(height: 0.5)
                    .padding(.horizontal, 4)

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(host.sessions.enumerated()), id: \.element.id) { index, session in
                        sessionGroup(session, in: projection)
                            .padding(.top, index == 0 ? 1 : 5)
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: host.sessions.map(\.isCollapsed))
            }
        }
        .padding(6)
        .background(
            SidebarFrostedCardBackground(
                palette: palette,
                cornerRadius: 12
            )
        )
    }

    private func sessionGroup(_ session: SessionGroup, in projection: SidebarProjection) -> some View {
        let rowID = "session:\(session.id)"
        return VStack(alignment: .leading, spacing: 2) {
            StickyHeader(
                group: rowID,
                bleed: EdgeInsets(top: 0, leading: 5, bottom: 2, trailing: 5),
                isCollapsed: session.isCollapsed,
                isSelected: { navModel.selectedRowID == rowID },
                onCover: { navModel.headerCover[rowID] = $0 > 0 ? $0 : nil },
                palette: palette
            ) { isStuck in
                SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, isSettled in
                    SidebarSessionRow(
                        session: session,
                        showsHost: isStuck,
                        palette: palette,
                        isSelected: isSelected,
                        isSettled: isSettled,
                        isSidebarFocused: isSidebarFocused,
                        onSelect: { onSelectRow(rowID) },
                        onToggle: { onToggleSession(session.id) },
                        onNewWindow: { onNewWindowForSession(session) }
                    )
                    .contextMenu {
                        sessionContextMenu(for: session)
                    }
                }
                .frame(height: StickyHeaderMetrics.height)
            }
            .modifier(place(of: rowID))
            .id(rowID)
            .zIndex(1)

            if !session.isCollapsed && !session.items.isEmpty {
                rowBlocks(SidebarRowBlock.blocks(of: session.items), depth: 0, in: projection, isSidebarFocused: isSidebarFocused)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .coordinateSpace(.named(rowID))
    }

    /// Outside the part of a header that sticks: the cursor keys go to where it belongs.
    private func place(of rowID: String) -> RowPlace {
        RowPlace(rowID: rowID, navModel: navModel, scrolls: scrollsToSelection)
    }

    @ViewBuilder
    private func itemContextMenu(for projected: ProjectedItem, rowID: String) -> some View {
        let item = projected.item
        let shortID = AgentRowView.displayPaneID(for: item.pane.paneID)
        Button {
            onCommitItem(item, rowID)
        } label: {
            if item.isWorker {
                Label(L10n.s("查看步骤", "Show Steps"), systemImage: "list.bullet")
            } else {
                Label(L10n.s("打开终端", "Open Terminal"), systemImage: "terminal")
            }
        }
        if !item.isWorker {
            Button {
                contextActions.onOpenItemInBackground(item)
            } label: {
                Label(L10n.s("在后台标签页打开", "Open in Background Tab"), systemImage: "plus.rectangle.on.rectangle")
            }
        }
        if item.needsAttention || item.unreadDone {
            Button {
                contextActions.onMarkItemRead(item)
            } label: {
                Label(L10n.s("标为已读 (Space)", "Mark as Read (Space)"), systemImage: "checkmark.circle")
            }
        }
        Button {
            contextActions.onOpenDispatchGraph(item)
        } label: {
            Label(L10n.s("派单关系 (d)", "Dispatch Graph (d)"), systemImage: "point.3.connected.trianglepath.dotted")
        }

        Divider()

        if !item.isWorker {
            Button {
                contextActions.onTogglePinItem(item)
            } label: {
                Label(
                    projected.isPinned ? L10n.s("取消置顶", "Unpin") : L10n.s("置顶", "Pin"),
                    systemImage: projected.isPinned ? "pin.slash" : "pin"
                )
            }
        }
        if item.canPersist {
            Button {
                contextActions.onTogglePersistItem(item)
            } label: {
                Label(
                    item.persisted
                        ? L10n.s("取消持久化", "Disable Persistence")
                        : L10n.s("持久化（重启自动恢复）", "Persist Across Reboot"),
                    systemImage: item.persisted ? "bookmark.slash" : "bookmark.fill"
                )
            }
        }
        if !item.isWorker {
            Button {
                contextActions.onRenameItem(item)
            } label: {
                Label(L10n.s("重命名…", "Rename…"), systemImage: "pencil")
            }
        }
        Button {
            contextActions.onCopyItemID(item)
        } label: {
            Label(
                shortID.isEmpty
                    ? L10n.s("复制 ID", "Copy ID")
                    : L10n.s("复制 Pane ID (\(shortID))", "Copy Pane ID (\(shortID))"),
                systemImage: "doc.on.doc"
            )
        }

        Divider()

        Button {
            contextActions.onToggleHideItem(item)
        } label: {
            Label(
                projected.isHidden ? L10n.s("取消隐藏", "Unhide") : L10n.s("隐藏", "Hide"),
                systemImage: projected.isHidden ? "eye" : "eye.slash"
            )
        }
        Button(role: .destructive) {
            contextActions.onKillItem(item)
        } label: {
            Label(L10n.s("结束进程…", "Kill Process…"), systemImage: "trash")
        }
    }

    @ViewBuilder
    private func sessionContextMenu(for session: SessionGroup) -> some View {
        Button {
            onNewWindowForSession(session)
        } label: {
            Label(L10n.s("新建 Agent / 窗口…", "New Agent / Window…"), systemImage: "plus.square")
        }
        Button {
            contextActions.onRenameSession(session)
        } label: {
            Label(L10n.s("重命名 Session…", "Rename Session…"), systemImage: "pencil")
        }
        Button {
            contextActions.onCopySessionID(session)
        } label: {
            Label(L10n.s("复制 Session ID", "Copy Session ID"), systemImage: "doc.on.doc")
        }

        Divider()

        Button {
            onToggleSession(session.id)
        } label: {
            Label(
                session.isCollapsed ? L10n.s("展开", "Expand") : L10n.s("折叠", "Collapse"),
                systemImage: session.isCollapsed ? "chevron.down" : "chevron.right"
            )
        }
    }

    /// The first click shows the agent, the second one goes to its terminal.
    private func clickRow(_ item: AgentItem, rowID: String, count: Int) {
        // Only where the first click went. The list can have moved in between.
        if count > 1, navModel.selectedRowID == rowID {
            onCommitItem(item, rowID)
        } else {
            onSelectRow(rowID)
        }
    }

    /// The rows of a section that is not part of the tree, in a card of their own.
    private func rowCard(
        _ items: [ProjectedItem],
        idPrefix: String,
        tint: Color,
        childSummaries: [String: ChildAgentSummary] = [:]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, projected in
                let rowID = "\(idPrefix):\(projected.id)"
                SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, isSettled in AgentRowView(
                    projected: projected,
                    palette: palette,
                    isSelected: isSelected,
                    isSettled: isSettled,
                    isSidebarFocused: isSidebarFocused,
                    sidebarWidth: sidebarWidth,
                    includeHost: true,
                    indented: false,
                    showSubtitle: true,
                    childSummary: childSummaries[projected.item.key],
                    isExpanded: !appState.foldedParentKeys.contains(projected.item.key),
                    onToggleChildren: { onToggleChildren(projected.item.key) },
                    onClick: { clickRow(projected.item, rowID: rowID, count: $0) }
                )
                .contextMenu {
                    itemContextMenu(for: projected, rowID: rowID)
                }
                }
                .modifier(place(of: rowID))
                .id(rowID)

                if idx + 1 < items.count {
                    rowDivider(between: rowID, and: "\(idPrefix):\(items[idx + 1].id)", leading: 38)
                }
            }
        }
        .padding(4)
        .background(
            SidebarFrostedCardBackground(
                palette: palette,
                cornerRadius: 12,
                accentTint: tint
            )
        )
    }

    /// `depth` is the one of the box around the rows. It is already indented.
    private func rowBlocks(_ blocks: [SidebarRowBlock], depth: Int, in projection: SidebarProjection, isSidebarFocused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                if block.isSplit {
                    splitBox(block, depth: depth, in: projection, isSidebarFocused: isSidebarFocused)
                        .padding(.top, index > 0 ? 3 : 0)
                        .padding(.bottom, index + 1 < blocks.count ? 3 : 0)
                } else {
                    treeRow(block.rows[0], indent: block.rows[0].indentLevel - depth, in: projection, isSidebarFocused: isSidebarFocused)
                    if index + 1 < blocks.count, !blocks[index + 1].isSplit {
                        rowDivider(between: "item:\(block.rows[0].id)", and: "item:\(blocks[index + 1].rows[0].id)", leading: 40)
                    }
                }
            }
        }
    }

    /// The panes of a split window in a common box. A box can hold others, so its type has to be erased.
    private func splitBox(_ block: SidebarRowBlock, depth: Int, in projection: SidebarProjection, isSidebarFocused: Bool) -> AnyView {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let gutter: CGFloat = 18
        let ownDepth = block.rows[0].indentLevel
        return AnyView(
            rowBlocks(block.parts, depth: ownDepth, in: projection, isSidebarFocused: isSidebarFocused)
                .padding(.leading, gutter)
                .background {
                    shape.fill(palette.veil(dark: 0.06, light: 0.035))
                        .overlay(shape.strokeBorder(palette.veil(dark: 0.18, light: 0.13), lineWidth: 0.8))
                        .overlay(alignment: .leading) {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                                .frame(width: gutter + 6)
                                .accessibilityLabel(L10n.s("同一窗口的分屏", "Split panes of one window"))
                        }
                }
                .padding(.leading, CGFloat(ownDepth - depth) * 16)
        )
    }

    private func treeRow(_ projected: ProjectedItem, indent: Int, in projection: SidebarProjection, isSidebarFocused: Bool) -> some View {
        let rowID = "item:\(projected.id)"
        return SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, isSettled in AgentRowView(
            projected: projected,
            palette: palette,
            isSelected: isSelected,
            isSettled: isSettled,
            isSidebarFocused: isSidebarFocused,
            sidebarWidth: sidebarWidth,
            // A child can run on another host than its parent.
            includeHost: projected.depth > 0,
            indented: true,
            indentLevel: indent,
            showSubtitle: false,
            childSummary: projection.childSummaries[projected.item.key],
            isExpanded: !appState.foldedParentKeys.contains(projected.item.key),
            onToggleChildren: { onToggleChildren(projected.item.key) },
            onClick: { clickRow(projected.item, rowID: rowID, count: $0) }
        )
        .contextMenu {
            itemContextMenu(for: projected, rowID: rowID)
        }
        }
        .modifier(place(of: rowID))
        .id(rowID)
    }

    private func rowDivider(between rowID: String, and nextID: String, leading: CGFloat) -> some View {
        RowDivider(
            above: navModel.selection(of: rowID), below: navModel.selection(of: nextID), line: insetRowDivider(leading: leading)
        )
    }

    private func insetRowDivider(leading: CGFloat) -> some View {
        Rectangle()
            .fill(palette.veil(dark: 0.10, light: 0.075))
            .frame(height: 0.5)
            .padding(.leading, leading)
            .padding(.trailing, 8)
    }

    private func sectionHeader(
        title: String,
        icon: String? = nil,
        meta: String? = nil,
        color: Color,
        topPadding: CGFloat = 10
    ) -> some View {
        HStack(spacing: 4.5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
            }
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.45)
                .foregroundStyle(color)
            Spacer()
            if let meta, !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color.opacity(0.92))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.veil(dark: 0.10, light: 0.065))
                    )
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, topPadding)
        .padding(.bottom, 3)
    }

    private func statusSectionColor(_ state: AgentState) -> Color {
        (state == .idle ? palette.textSecondary : palette.readable(palette.color(of: state))).swiftUIColor
    }
}
