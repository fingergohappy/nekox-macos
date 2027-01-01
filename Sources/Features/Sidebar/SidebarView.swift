import Observation
import SwiftUI

@MainActor
@Observable
public final class SidebarChromeState {
    public var palette: NekoxThemePalette
    public var focusZone: FocusZone
    public var sidebarWidth: CGFloat

    /// Nil until Nekox looks for updates.
    var updates: Updates?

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
    var onSleepItem: (AgentItem) -> Void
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
        onSleepItem: @escaping (AgentItem) -> Void = { _ in },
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
        self.onSleepItem = onSleepItem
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
    let onOpenUpdates: () -> Void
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
        onOpenUpdates: @escaping () -> Void = {},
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
        self.onOpenUpdates = onOpenUpdates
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
            !projection.finishedWorkerKeys.contains($0.key)
                && (appState.showBareShells || $0.provider.isAgent)
                && (appState.hostFilter.isEmpty || appState.canonicalHostID(for: $0.pane.hostID) == appState.hostFilter)
                && (!appState.hiddenState(of: $0).hidden || appState.peekHidden)
        }
        let backendItems = shownItems.filter(appState.backendFilter.matches)
        let countedAgents = backendItems.count {
            !$0.isChild(in: projection.parentKeys) || $0.provider.isAgent || appState.showChildAgents || appState.peekHidden
        }
        let tabItems = appState.tabItems
        // One that the user hid is no news when it is off.
        let hosts = appState.snapshots.filter { !appState.hiddenStore.isHostHidden(appState.canonicalHostID(for: $0.host.id)) }
        let hasWaitingFoldedChild = backendItems.contains {
            $0.isChild(in: projection.parentKeys) && !appState.showChildAgents && $0.isWaitingForConfirmation
        }
        let axonCount = shownItems.count(where: \.isAxonBacked)
        let showBackendStrip = (appState.config.isAxonConfigured && appState.missingAxon == nil) || axonCount > 0 || appState.backendFilter != .all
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
            SidebarList(
                projection: projection,
                filter: appState.filter,
                foldedParents: appState.foldedParentKeys,
                navModel: navModel,
                chromeState: chromeState,
                actions: SidebarRowActions(
                    onSelectRow: onSelectRow,
                    onCommitItem: onCommitItem,
                    onToggleHost: onToggleHost,
                    onToggleSession: onToggleSession,
                    onNewSessionForHost: onNewSessionForHost,
                    onNewWindowForSession: onNewWindowForSession,
                    onToggleChildren: onToggleChildren,
                    context: contextActions
                )
            )
            SidebarFooter(
                palette: palette,
                hostCount: hosts.count,
                offlineHosts: hosts.filter { !$0.online }.map(\.host.effectiveLabel),
                // The same as in the tab above.
                workingCount: tabItems.working.count,
                updates: chromeState.updates,
                onOpenUpdates: onOpenUpdates,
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
}
