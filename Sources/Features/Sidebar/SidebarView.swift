import AppKit
import Foundation
import Observation
import SwiftUI

final class NonHitTestingAnchorView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

private struct RowScrollIntoViewAnchor: NSViewRepresentable {
    let rowID: String
    let navModel: SidebarNavigationModel
    var isEnabled = true
    /// What the headers that stay at the top cover of the list.
    var coveredHeight: CGFloat = 0

    final class Coordinator {
        var lastScrolledRowID: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> NSView {
        let view = NonHitTestingAnchorView(frame: .zero)
        view.wantsLayer = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let targetID = rowID
        let above = max(20, coveredHeight + 4)
        guard context.coordinator.lastScrolledRowID != targetID else { return }
        let isClicked = navModel.takeClick(on: targetID)
        guard isEnabled || isClicked else { return }
        context.coordinator.lastScrolledRowID = targetID
        if isClicked { return }
        DispatchQueue.main.async { [weak nsView] in
            guard let nsView,
                  nsView.window != nil,
                  nsView.bounds.height > 0,
                  let scrollView = nsView.enclosingScrollView,
                  let documentView = scrollView.documentView,
                  documentView.bounds.height > 0
            else { return }
            let rectInDoc = documentView.convert(nsView.bounds, from: nsView)
            // In a low window what is above matters more: headers can cover the row there.
            let below = min(20, max(0, scrollView.documentVisibleRect.height - rectInDoc.height - above))
            let padded = CGRect(
                x: rectInDoc.minX, y: rectInDoc.minY - above, width: rectInDoc.width, height: rectInDoc.height + above + below
            ).intersection(documentView.bounds)
            guard !padded.isNull, !padded.isEmpty else { return }
            if !scrollView.documentVisibleRect.contains(padded) {
                documentView.scrollToVisible(padded)
            }
        }
    }
}

/// Draws its content again when the selection comes to this row or leaves it, and on no other move.
private struct SelectableRow<Content: View>: View {
    let selection: RowSelection
    @ViewBuilder let content: (_ isSelected: Bool, _ isSettled: Bool) -> Content

    var body: some View { content(selection.isSelected, selection.isSettled) }
}

/// The line between two rows, left out next to the selected one.
private struct RowDivider<Line: View>: View {
    let above: RowSelection
    let below: RowSelection
    let line: Line

    var body: some View {
        if !above.isSelected, !below.isSelected { line }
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

    @Namespace private var primaryFilterNS
    @Namespace private var statusFilterNS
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

    /// While someone works in the terminal, the list stays where it is when a read agent leaves the active section.
    private var scrollsToSelection: Bool {
        isSidebarFocused || !navModel.fellOutOfActiveSection
    }

    private var isThemePickerOpen: Bool {
        focusZone == .overlay(.themePicker) || focusZone == .overlay(.themePickerSearch)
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

    @ViewBuilder
    private var sidebarBackdrop: some View {
        let base = palette.bgSidebar
        let term = palette.bgTerminal
        let elev = palette.bgElevated
        let accent = palette.borderFocusSidebar
        let warm = palette.stateWaiting
        let running = palette.stateRunning
        let topColor = palette.isDark
            ? base.blended(with: elev, ratio: 0.24)
            : base
        let midColor = palette.isDark
            ? base
            : base.blended(with: term, ratio: 0.22)
        let bottomColor = palette.isDark
            ? base.blended(with: term, ratio: 0.30)
            : base.blended(with: elev, ratio: 0.30)
        ZStack {
            LinearGradient(
                colors: [
                    topColor.swiftUIColor,
                    midColor.swiftUIColor,
                    bottomColor.swiftUIColor,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [
                    accent.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.10),
                    .clear,
                ],
                center: .topLeading,
                startRadius: 8,
                endRadius: 230
            )
            RadialGradient(
                colors: [
                    warm.swiftUIColor.opacity(palette.isDark ? 0.09 : 0.075),
                    .clear,
                ],
                center: UnitPoint(x: 0.92, y: 0.54),
                startRadius: 10,
                endRadius: 220
            )
            RadialGradient(
                colors: [
                    running.swiftUIColor.opacity(palette.isDark ? 0.10 : 0.08),
                    .clear,
                ],
                center: UnitPoint(x: 0.10, y: 0.88),
                startRadius: 12,
                endRadius: 230
            )
        }
    }

    public var body: some View {
        let projection = appState.projection
        let baseScoped = projection.allItems.filter {
            (appState.showBareShells || $0.provider.isAgent)
                && appState.backendFilter.matches($0)
                && (appState.hostFilter.isEmpty || appState.canonicalHostID(for: $0.pane.hostID) == appState.hostFilter)
                && (!appState.hiddenState(of: $0).hidden || appState.peekHidden)
        }
        let visibleScoped = baseScoped.filter {
            !$0.isChild(in: projection.parentKeys) || appState.showChildAgents || appState.peekHidden
        }
        let countedAgents = baseScoped.filter {
            !$0.isChild(in: projection.parentKeys) || $0.provider.isAgent || appState.showChildAgents || appState.peekHidden
        }
        let totalTabCount = countedAgents.count
        // Always include waiting spawned children so approvals are never missed.
        let waitingTabCount = baseScoped.filter(\.isWaitingForConfirmation).count
        // Exclude folded spawned children from Unread completions.
        let unreadTabCount = visibleScoped.filter { SidebarFilter.unread.matches($0) }.count
        let workingTabCount = countedAgents.filter { SidebarFilter.running.matches($0) }.count
        let idleTabCount = countedAgents.filter { SidebarFilter.idle.matches($0) }.count
        let hasWaitingFoldedChild = baseScoped.contains {
            $0.isChild(in: projection.parentKeys) && !appState.showChildAgents && $0.isWaitingForConfirmation
        }
        let backendScopedItems = projection.allItems.filter {
            (appState.showBareShells || $0.provider.isAgent)
                && (appState.hostFilter.isEmpty || appState.canonicalHostID(for: $0.pane.hostID) == appState.hostFilter)
                && (!appState.hiddenState(of: $0).hidden || appState.peekHidden)
        }
        let axonCount = backendScopedItems.filter(\.isAxonBacked).count
        let tmuxCount = backendScopedItems.count - axonCount
        let showBackendStrip = appState.config.isAxonConfigured || axonCount > 0 || appState.backendFilter != .all
        let showDispatchGraphButton = showBackendStrip || !appState.dispatchEdges.isEmpty || !projection.childSummaries.isEmpty
        let hiddenBadgeCount = max(projection.hiddenItemCount, appState.hiddenStore.count)
        let queueCount = projection.allItems.filter {
            $0.needsAttention
                && !appState.hiddenState(of: $0).hidden
                && (!$0.isChild(in: projection.parentKeys) || appState.showChildAgents || $0.isWaitingForConfirmation)
        }.count

        VStack(spacing: 0) {
            header(attentionCount: queueCount, hiddenCount: hiddenBadgeCount)
            HStack(spacing: 6) {
                SidebarSearchTrigger(palette: palette, action: onOpenSearch)
                if showDispatchGraphButton {
                    dispatchGraphButton(hasWaitingChild: hasWaitingFoldedChild)
                }
                if showBackendStrip {
                    backendFilterMenu(axonCount: axonCount, tmuxCount: tmuxCount)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            filterStrip(
                totalCount: totalTabCount,
                waitingCount: waitingTabCount,
                unreadCount: unreadTabCount,
                workingCount: workingTabCount,
                idleCount: idleTabCount
            )
            .padding(.bottom, 4)
            FixedTopLayout {
                fixedSections(projection: projection)
                VStack(alignment: .leading, spacing: 0) {
                    if hasFixedSections(projection) {
                        dividerLine
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                    }
                    if projection.statusGroups.isEmpty {
                        workspacesHeader(projection: projection)
                    }
                    treeScrollView(projection: projection)
                }
            }
            footer(projection: projection, runCount: projection.allItems.filter { SidebarFilter.running.matches($0) && (appState.showBareShells || $0.provider.isAgent) }.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(sidebarBackdrop)
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: - Header (42pt aligned with traffic lights & tab bar)

    private func header(attentionCount: Int, hiddenCount: Int) -> some View {
        ZStack {
            SidebarWindowDragArea()

            HStack(spacing: 0) {
                // Traffic-light safe area inside the full-bleed frosted sidebar.
                Color.clear
                    .frame(width: 78, height: 42)

                Text("Nekox")
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.90))
                    .fixedSize()

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if appState.notificationsMuted {
                        Button(action: onToggleMute) {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.textMuted.swiftUIColor)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.s("通知已静音（按 M 恢复）", "Notifications muted (press M to unmute)"))
                    }

                    if isThemePickerOpen {
                        Text(L10n.s("主题", "THEME"))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.45)
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11))
                            )
                            .fixedSize()
                    } else if appState.peekHidden {
                        Button(action: onTogglePeekHidden) {
                            Text(hiddenCount > 0 ? "\(L10n.s("偷看", "PEEK")) · \(hiddenCount)" : L10n.s("偷看", "PEEK"))
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .tracking(0.4)
                                .foregroundStyle(palette.stateWaiting.swiftUIColor)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.12))
                                )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                }
            }
            .padding(.trailing, 10)
        }
        .frame(height: 42)
    }

    // MARK: - 5-Tab Filter Strip + Search-Row Backend Menu

    private func backendFilterMenu(axonCount: Int, tmuxCount: Int) -> some View {
        let isBackendFiltered = appState.backendFilter != .all
        let backendLabel: String? = switch appState.backendFilter {
        case .all: nil
        case .axon: "AXON"
        case .tmux: "tmux"
        }

        return Menu {
            Button {
                onBackendFilterChange(.all)
            } label: {
                HStack {
                    Text(L10n.s("全部来源 (\(axonCount + tmuxCount))", "All Backends (\(axonCount + tmuxCount))"))
                    if appState.backendFilter == .all {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Button {
                onBackendFilterChange(.axon)
            } label: {
                HStack {
                    Text(L10n.s("仅 AXON (\(axonCount))", "AXON Only (\(axonCount))"))
                    if appState.backendFilter == .axon {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Button {
                onBackendFilterChange(.tmux)
            } label: {
                HStack {
                    Text(L10n.s("仅 tmux (\(tmuxCount))", "tmux Only (\(tmuxCount))"))
                    if appState.backendFilter == .tmux {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            backendMenuLabel(label: backendLabel, isFiltered: isBackendFiltered)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.s("筛选后端来源 (AXON / tmux)", "Filter backend (AXON / tmux)"))
    }

    private func dispatchGraphButton(hasWaitingChild: Bool) -> some View {
        Button {
            onOpenDispatchGraph(nil)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        hasWaitingChild
                            ? palette.stateDanger.swiftUIColor
                            : palette.textSecondary.swiftUIColor.opacity(0.85)
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        SidebarFrostedChromeBackground(
                            palette: palette,
                            cornerRadius: 8,
                            isHovered: false
                        )
                    )
                if hasWaitingChild {
                    Circle()
                        .fill(palette.stateDanger.swiftUIColor)
                        .frame(width: 6, height: 6)
                        .offset(x: -3, y: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .help(L10n.s("Agent 派单关系画板 (⌘G / d)", "Agent Dispatch Graph (⌘G / d)"))
    }

    private func filterStrip(
        totalCount: Int,
        waitingCount: Int,
        unreadCount: Int,
        workingCount: Int,
        idleCount: Int
    ) -> some View {
        let isShellActive = appState.filter == .shells
        let isAllKindActive = !isShellActive && appState.showBareShells
        let isAgentKindActive = !isShellActive && !appState.showBareShells
        let kindKey = isShellActive ? "shell" : (isAgentKindActive ? "agent" : "all")

        let isStatusAllActive = appState.filter == .all
        let isWaitingActive = appState.filter == .waiting
        let isUnreadActive = appState.filter == .unread || appState.filter == .attention
        let isWorkingActive = appState.filter == .running
        let isIdleActive = appState.filter == .idle

        return VStack(alignment: .leading, spacing: 6) {
            kindSegmentedControl(
                isAllActive: isAllKindActive,
                isAgentActive: isAgentKindActive,
                isShellActive: isShellActive,
                kindKey: kindKey
            )

            if !isShellActive {
                statusFilterRow(
                    totalCount: totalCount,
                    waitingCount: waitingCount,
                    unreadCount: unreadCount,
                    workingCount: workingCount,
                    idleCount: idleCount,
                    isAllActive: isStatusAllActive,
                    isWaitingActive: isWaitingActive,
                    isUnreadActive: isUnreadActive,
                    isWorkingActive: isWorkingActive,
                    isIdleActive: isIdleActive
                )
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            if !appState.hostFilter.isEmpty || appState.peekHidden || appState.showChildAgents {
                HStack(spacing: 5) {
                    if appState.peekHidden {
                        Button(action: onTogglePeekHidden) {
                            HStack(spacing: 4) {
                                Image(systemName: "eye")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(L10n.s("显示隐藏项", "Showing Hidden"))
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(palette.stateWaiting.swiftUIColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.11))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if appState.showChildAgents {
                        Button(action: onToggleShowChildAgents) {
                            HStack(spacing: 3.5) {
                                Text(L10n.s("↳ 展开子 Agent", "↳ Showing Children"))
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if !appState.hostFilter.isEmpty {
                        let matchedHost = appState.config.hosts.first(where: { $0.id == appState.hostFilter })
                        let hostLabel = matchedHost?.effectiveLabel ?? appState.hostFilter
                        let hostSymbol = matchedHost.map { HostIconStyle.resolve(for: $0).symbolName } ?? "pc"
                        Button(action: onCycleHostFilter) {
                            HStack(spacing: 4) {
                                Image(systemName: hostSymbol)
                                    .font(.system(size: 9.5, weight: .medium))
                                Text(hostLabel)
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.08 : 0.06))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: isShellActive)
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 2)
    }

    private func kindSegmentedControl(
        isAllActive: Bool,
        isAgentActive: Bool,
        isShellActive: Bool,
        kindKey: String
    ) -> some View {
        let trackShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 0) {
            kindSegmentButton(label: L10n.s("全部", "All"), active: isAllActive) {
                if !appState.showBareShells {
                    onToggleBareShells()
                }
                if appState.filter == .shells {
                    onFilterChange(.all)
                }
            }

            if !isAllActive && !isAgentActive {
                segmentDivider
            }

            kindSegmentButton(label: "Agent", active: isAgentActive) {
                if appState.showBareShells {
                    onToggleBareShells()
                }
                if appState.filter == .shells {
                    onFilterChange(.all)
                }
            }

            if !isAgentActive && !isShellActive {
                segmentDivider
            }

            kindSegmentButton(label: "Shell", active: isShellActive) {
                onFilterChange(.shells)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.12), value: kindKey)
        .padding(2)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(
            trackShape.fill(
                palette.isDark
                    ? Color.white.opacity(0.065)
                    : Color.black.opacity(0.048)
            )
        )
        .overlay(
            trackShape.strokeBorder(
                palette.isDark
                    ? Color.white.opacity(0.07)
                    : Color.black.opacity(0.04),
                lineWidth: 0.5
            )
        )
    }

    private var segmentDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(palette.isDark ? 0.14 : 0.11))
            .frame(width: 0.5, height: 10)
    }

    private func kindSegmentButton(
        label: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let thumbShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(
                    active
                        ? palette.textPrimary.swiftUIColor
                        : palette.textSecondary.swiftUIColor
                )
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .contentShape(thumbShape)
                .background {
                    if active {
                        thumbShape
                            .fill(
                                palette.isDark
                                    ? Color.white.opacity(0.14)
                                    : Color.white
                            )
                            .overlay(
                                thumbShape.strokeBorder(
                                    palette.isDark
                                        ? Color.white.opacity(0.12)
                                        : Color.black.opacity(0.05),
                                    lineWidth: 0.5
                                )
                            )
                            .shadow(
                                color: Color.black.opacity(palette.isDark ? 0.22 : 0.065),
                                radius: 2,
                                x: 0,
                                y: 0.75
                            )
                            .matchedGeometryEffect(id: "kindFilterThumb", in: primaryFilterNS)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func statusFilterRow(
        totalCount: Int,
        waitingCount: Int,
        unreadCount: Int,
        workingCount: Int,
        idleCount: Int,
        isAllActive: Bool,
        isWaitingActive: Bool,
        isUnreadActive: Bool,
        isWorkingActive: Bool,
        isIdleActive: Bool
    ) -> some View {
        let statusKey = isWaitingActive ? "waiting" : (isUnreadActive ? "unread" : (isWorkingActive ? "working" : (isIdleActive ? "idle" : "all")))
        let idleAccent = palette.ansiPalette[5]
            .ensuringContrast(against: palette.bgSidebar, minRatio: 3.0, preferLight: palette.isDark).swiftUIColor
        let tabs = { (showsLabel: Bool) in
            HStack(spacing: 0) {
                statusFilterTab(
                    label: L10n.s("全部", "All"),
                    key: "a",
                    symbol: "tray.full",
                    showsLabel: showsLabel,
                    active: isAllActive,
                    accent: palette.textPrimary.swiftUIColor,
                    count: totalCount,
                    emphasizeAccent: false
                ) {
                    onFilterChange(.all)
                }
                if isWaitingActive || waitingCount > 0 {
                    statusFilterTab(
                        label: L10n.s("待确认", "Confirm"),
                        key: "b",
                        symbol: "exclamationmark.circle",
                        showsLabel: showsLabel,
                        active: isWaitingActive,
                        accent: palette.stateDanger.swiftUIColor,
                        count: waitingCount,
                        emphasizeAccent: waitingCount > 0
                    ) {
                        onFilterChange(.waiting)
                    }
                }
                if isUnreadActive || unreadCount > 0 {
                    statusFilterTab(
                        label: L10n.s("未读", "Unread"),
                        key: "",
                        symbol: "checkmark.circle",
                        showsLabel: showsLabel,
                        active: isUnreadActive,
                        accent: palette.stateDone.swiftUIColor,
                        count: unreadCount,
                        emphasizeAccent: false
                    ) {
                        onFilterChange(.unread)
                    }
                }
                if isWorkingActive || workingCount > 0 {
                    statusFilterTab(
                        label: L10n.s("运行", "Working"),
                        key: "w",
                        symbol: "bolt",
                        showsLabel: showsLabel,
                        active: isWorkingActive,
                        accent: palette.stateRunning.swiftUIColor,
                        count: workingCount,
                        emphasizeAccent: false
                    ) {
                        onFilterChange(.running)
                    }
                }
                if isIdleActive || idleCount > 0 {
                    statusFilterTab(
                        label: L10n.s("空闲", "Idle"),
                        key: "i",
                        symbol: "moon",
                        showsLabel: showsLabel,
                        active: isIdleActive,
                        accent: idleAccent,
                        count: idleCount,
                        emphasizeAccent: false
                    ) {
                        onFilterChange(.idle)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        return VStack(spacing: 0) {
            // The name of the active one goes before the sidebar gets wider than its window.
            ViewThatFits(in: .horizontal) {
                tabs(true)
                tabs(false)
            }
            .padding(.bottom, 4)
            .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: statusKey)
            .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: [waitingCount, unreadCount, workingCount, idleCount].map { $0 > 0 })

            Rectangle()
                .fill(Color.primary.opacity(palette.isDark ? 0.11 : 0.08))
                .frame(height: 0.5)
        }
    }

    /// An icon and a number, there only while something has this status. Only the active one has room for its name, in the narrowest sidebar too.
    private func statusFilterTab(
        label: String,
        key: String,
        symbol: String,
        showsLabel: Bool,
        active: Bool,
        accent: Color,
        count: Int,
        emphasizeAccent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let isLit = active || count > 0
        return Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: active || emphasizeAccent ? "\(symbol).fill" : symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isLit ? accent : palette.textMuted.swiftUIColor.opacity(0.7))
                if active, showsLabel {
                    Text(label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(accent)
                }
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: active || emphasizeAccent ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(active || emphasizeAccent ? accent : palette.textSecondary.swiftUIColor)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: count)
                }
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, active ? 6 : 1)
            .frame(maxWidth: active ? nil : 52)
            .frame(height: 24)
            .contentShape(Rectangle())
            .background {
                if active {
                    shape.fill(accent.opacity(palette.isDark ? 0.20 : 0.12))
                        .matchedGeometryEffect(id: showsLabel ? "statusFilterName" : "statusFilterIcon", in: statusFilterNS)
                }
            }
        }
        .buttonStyle(.plain)
        .help(key.isEmpty ? label : "\(label) (\(key))")
        .accessibilityLabel(count > 0 ? "\(label) \(count)" : label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func backendMenuLabel(label: String?, isFiltered: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 3.5) {
            Image(systemName: appState.backendFilter == .axon ? "bolt.horizontal.fill" : "line.3.horizontal.decrease")
                .font(.system(size: 10.5, weight: isFiltered ? .semibold : .medium))
            if let label {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(
            isFiltered
                ? palette.borderFocusSidebar.swiftUIColor
                : palette.textSecondary.swiftUIColor.opacity(0.85)
        )
        .padding(.horizontal, isFiltered ? 7 : 0)
        .frame(minWidth: 28, minHeight: 28, maxHeight: 28)
        .background {
            if isFiltered {
                shape.fill(
                    palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.24 : 0.13)
                )
            } else {
                SidebarFrostedChromeBackground(
                    palette: palette,
                    cornerRadius: 8,
                    isHovered: false
                )
            }
        }
        .overlay {
            if isFiltered {
                shape.strokeBorder(
                    palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.52 : 0.34),
                    lineWidth: 0.75
                )
            }
        }
        .contentShape(shape)
    }

    // MARK: - Main Scroll Tree (Airy Native Source List on Liquid Glass)

    private func hasFixedSections(_ projection: SidebarProjection) -> Bool {
        !projection.pinnedItems.isEmpty || !projection.activeItems.isEmpty
    }

    /// What is pinned, waits, is unread or works. It stays while the workspaces scroll.
    private func fixedSections(projection: SidebarProjection) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 3) {
                if !projection.pinnedItems.isEmpty {
                    sectionHeader(
                        title: L10n.s("置顶", "PINNED"),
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
                    if !projection.activeItems.isEmpty { sectionDivider }
                }

                if !projection.activeItems.isEmpty {
                    let color = palette.stateRunning.swiftUIColor
                    sectionHeader(
                        title: L10n.s("工作中与未读", "ACTIVE"),
                        icon: "bolt.fill",
                        meta: "\(projection.activeItems.count)",
                        color: color.opacity(palette.isDark ? 0.92 : 0.86),
                        topPadding: projection.pinnedItems.isEmpty ? 6 : 4
                    )
                    rowCard(projection.activeItems, idPrefix: "active", tint: color)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, hasFixedSections(projection) ? 2 : 0)
            // The shadow of the last card.
            .padding(.bottom, hasFixedSections(projection) ? 12 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func workspacesHeader(projection: SidebarProjection) -> some View {
        let workspaceCount = projection.hostGroups.reduce(0) { $0 + $1.totalItemCount }
        return sectionHeader(
            title: L10n.s("工作区", "WORKSPACES"),
            icon: "square.grid.2x2",
            meta: workspaceCount > 0 ? "\(workspaceCount)" : nil,
            color: palette.textSecondary.swiftUIColor.opacity(0.92),
            topPadding: hasFixedSections(projection) ? 4 : 6
        )
        .padding(.horizontal, 8)
    }

    private func treeScrollView(projection: SidebarProjection) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 3) {
                if !projection.statusGroups.isEmpty {
                    ForEach(Array(projection.statusGroups.enumerated()), id: \.element.id) { index, group in
                        sectionHeader(
                            title: statusSectionTitle(group.state),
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
                                jumpLabel: isSidebarFocused ? navModel.jumpHints?.label(for: rowID) : nil,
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
                            .background {
                                if isSelected {
                                    RowScrollIntoViewAnchor(rowID: rowID, navModel: navModel, isEnabled: scrollsToSelection)
                                }
                            }
                            }
                            .id(rowID)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(projection.hostGroups) { host in
                            hostCard(host, in: projection)
                        }
                    }
                }

                if projection.allItems.isEmpty && projection.hostGroups.isEmpty {
                    Text(L10n.s("正在发现 tmux 会话…", "Discovering tmux sessions…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 18)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func hostCard(_ host: HostGroup, in projection: SidebarProjection) -> some View {
        let rowID = "host:\(host.id)"
        return VStack(alignment: .leading, spacing: 3) {
            StickyHeader(
                group: rowID,
                inset: StickyHeaderMetrics.hostInset,
                bleed: EdgeInsets(top: StickyHeaderMetrics.hostInset, leading: 5, bottom: 2, trailing: 5),
                isCollapsed: host.isCollapsed,
                isSelected: { navModel.selectedRowID == rowID },
                palette: palette
            ) {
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
                .frame(height: StickyHeaderMetrics.hostHeight)
            }
            .background { headerAnchor(rowID: rowID, coveredHeight: 0) }
            .id(rowID)
            // Above its sessions: their headers go below it when they are pushed out. One set further inside would win.
            .zIndex(1)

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
        .coordinateSpace(.named(rowID))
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
                inset: StickyHeaderMetrics.sessionInset,
                bleed: EdgeInsets(top: 3, leading: 5, bottom: 2, trailing: 5),
                isCollapsed: session.isCollapsed,
                isSelected: { navModel.selectedRowID == rowID },
                palette: palette
            ) {
                SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, isSettled in
                    SidebarSessionRow(
                        session: session,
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
                .frame(height: StickyHeaderMetrics.sessionHeight)
            }
            .background { headerAnchor(rowID: rowID, coveredHeight: StickyHeaderMetrics.sessionInset) }
            .id(rowID)
            .zIndex(1)

            if !session.isCollapsed && !session.items.isEmpty {
                rowBlocks(SidebarRowBlock.blocks(of: session.items), depth: 0, in: projection, isSidebarFocused: isSidebarFocused)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .coordinateSpace(.named(rowID))
    }

    /// Outside the part that sticks: the cursor keys go to where the header belongs.
    private func headerAnchor(rowID: String, coveredHeight: CGFloat) -> some View {
        SelectableRow(selection: navModel.selection(of: rowID)) { isSelected, _ in
            if isSelected {
                RowScrollIntoViewAnchor(rowID: rowID, navModel: navModel, isEnabled: scrollsToSelection, coveredHeight: coveredHeight)
            }
        }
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
            Label(L10n.s("查看派单关系图 (d)", "View Dispatch Graph (d)"), systemImage: "point.3.connected.trianglepath.dotted")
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

    /// The rows of a section above the workspaces, in a card of their own.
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
                    jumpLabel: isSidebarFocused ? navModel.jumpHints?.label(for: rowID) : nil,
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
                .background {
                    if isSelected {
                        RowScrollIntoViewAnchor(rowID: rowID, navModel: navModel, isEnabled: scrollsToSelection)
                    }
                }
                }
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
                    shape.fill(Color.primary.opacity(palette.isDark ? 0.06 : 0.035))
                        .overlay(shape.strokeBorder(Color.primary.opacity(palette.isDark ? 0.18 : 0.13), lineWidth: 0.8))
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
            jumpLabel: isSidebarFocused ? navModel.jumpHints?.label(for: rowID) : nil,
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
        .background {
            if isSelected {
                RowScrollIntoViewAnchor(rowID: rowID, navModel: navModel, isEnabled: scrollsToSelection, coveredHeight: StickyHeaderMetrics.coveredHeight)
            }
        }
        }
        .id(rowID)
    }

    private func rowDivider(between rowID: String, and nextID: String, leading: CGFloat) -> some View {
        RowDivider(
            above: navModel.selection(of: rowID), below: navModel.selection(of: nextID), line: insetRowDivider(leading: leading)
        )
    }

    private func insetRowDivider(leading: CGFloat) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.075))
            .frame(height: 0.5)
            .padding(.leading, leading)
            .padding(.trailing, 8)
    }

    private var sectionDivider: some View {
        dividerLine
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(Color.primary.opacity(palette.isDark ? 0.16 : 0.13))
            .frame(height: 1)
            .padding(.horizontal, 4)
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
                            .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.065))
                    )
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, topPadding)
        .padding(.bottom, 3)
    }

    private func statusSectionTitle(_ state: AgentState) -> String {
        switch state {
        case .waiting: "WAITING"
        case .running: "RUNNING"
        case .done: "UNREAD"
        case .idle: "IDLE"
        }
    }

    private func statusSectionColor(_ state: AgentState) -> Color {
        switch state {
        case .waiting: palette.stateDanger.swiftUIColor
        case .running: palette.stateRunning.swiftUIColor
        case .done: palette.stateDone.swiftUIColor
        case .idle: palette.textMuted.swiftUIColor
        }
    }

    // MARK: - Footer (28pt)

    private func footer(projection: SidebarProjection, runCount: Int) -> some View {
        let onlineHostCount = appState.snapshots.filter(\.online).count
        let statusText: String = {
            if appState.peekHidden {
                return "Peek Hidden · H"
            }
            if runCount > 0 {
                return "\(onlineHostCount) hosts · \(runCount) running"
            }
            return "\(onlineHostCount) hosts · \(projection.allItems.count) panes"
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(onlineHostCount > 0 ? palette.stateDone.swiftUIColor : palette.textMuted.swiftUIColor)
                .frame(width: 5.5, height: 5.5)

            Text(statusText)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .lineLimit(1)

            Spacer(minLength: 4)

            if appState.notificationsMuted {
                Button(action: onToggleMute) {
                    Image(systemName: "bell.slash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.s("已静音（按 M 恢复）", "Muted (press M to unmute)"))
            }

            Button(action: onOpenHelp) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.85))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.s("快捷键帮助 (?)", "Keyboard shortcuts (?)"))
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }
}

private struct SidebarSearchTrigger: View {
    let palette: NekoxThemePalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(isHovered ? 0.95 : 0.78))

                Text(L10n.s("搜索 Agent 或终端…", "Search agents or terminals…"))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(isHovered ? 0.92 : 0.76))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("⌘F")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.80))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.055))
                    )
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                SidebarFrostedChromeBackground(
                    palette: palette,
                    cornerRadius: 8,
                    isHovered: isHovered
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .help(L10n.s("快速跳转 (⌘F)", "Quick Jump (⌘F)"))
    }
}

private struct SidebarFrostedCardBackground: View {
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    var accentTint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color.white.opacity(0.08), Color.white.opacity(0.02)]
                            : [Color.white.opacity(0.28), Color.white.opacity(0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay {
                if let accentTint {
                    shape.fill(accentTint.opacity(palette.isDark ? 0.08 : 0.04))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color.white.opacity(0.26), Color.white.opacity(0.08), Color.black.opacity(0.30)]
                            : [
                                Color.white.opacity(0.92),
                                Color.white.opacity(0.38),
                                (accentTint ?? Color.black).opacity(accentTint != nil ? 0.22 : 0.08),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.26 : 0.045),
                radius: 2,
                x: 0,
                y: 1
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.20 : 0.065),
                radius: 9,
                x: 0,
                y: 3
            )
    }
}

private struct SidebarFrostedChromeBackground: View {
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    let isHovered: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: palette.isDark
                            ? [
                                Color.white.opacity(isHovered ? 0.13 : 0.09),
                                Color.white.opacity(isHovered ? 0.06 : 0.03),
                            ]
                            : [
                                Color.white.opacity(isHovered ? 0.54 : 0.42),
                                Color.white.opacity(isHovered ? 0.34 : 0.24),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color.white.opacity(0.22), Color.white.opacity(0.08)]
                            : [Color.white.opacity(0.88), Color.black.opacity(0.065)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.6
                )
            )
    }
}

private struct SidebarWindowDragArea: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        DraggableView()
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class DraggableView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2, let window {
                performSystemTitlebarDoubleClick(on: window)
                return
            }
            super.mouseUp(with: event)
        }

        private func performSystemTitlebarDoubleClick(on window: NSWindow) {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.performMiniaturize(nil)
            case "None":
                break
            default:
                window.performZoom(nil)
            }
        }
    }
}

private enum HostIconStyle {
    case macMini
    case macStudio
    case laptop
    case desktop
    case linuxServer
    case remoteServer

    static func resolve(for host: HostConfig) -> HostIconStyle {
        let haystack = "\(host.id) \(host.label) \(host.siligoMachineID)".lowercased()
        if haystack.contains("macmini") || haystack.contains("mini") {
            return .macMini
        }
        if haystack.contains("studio") {
            return .macStudio
        }
        if haystack.contains("mbp") || haystack.contains("mba") || haystack.contains("macbook") || haystack.contains("laptop") {
            return .laptop
        }
        if haystack.contains("imac") || haystack.contains("desktop") {
            return .desktop
        }
        if haystack.contains("fedora") || haystack.contains("ubuntu") || haystack.contains("debian")
            || haystack.contains("linux") || haystack.contains("arch") || haystack.contains("nixos")
        {
            return .linuxServer
        }
        return host.local ? .laptop : .remoteServer
    }

    var symbolName: String {
        switch self {
        case .macMini: "macmini.fill"
        case .macStudio: "macstudio.fill"
        case .laptop: "laptopcomputer"
        case .desktop: "desktopcomputer"
        case .linuxServer: "cpu.fill"
        case .remoteServer: "pc"
        }
    }

    func tintColor(palette: NekoxThemePalette) -> Color {
        switch self {
        case .macMini:
            palette.borderFocusSidebar.swiftUIColor
        case .macStudio:
            Color(red: 0.36, green: 0.39, blue: 0.88)
        case .laptop:
            Color(red: 0.08, green: 0.56, blue: 0.62)
        case .desktop:
            Color(red: 0.20, green: 0.45, blue: 0.85)
        case .linuxServer:
            Color(red: 0.48, green: 0.35, blue: 0.86)
        case .remoteServer:
            Color(red: 0.16, green: 0.58, blue: 0.48)
        }
    }
}

private struct SidebarHostRow: View {
    let host: HostGroup
    let palette: NekoxThemePalette
    let sidebarWidth: CGFloat
    let isSelected: Bool
    let isSettled: Bool
    let isSidebarFocused: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onNewSession: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isRaisedGlass: Bool {
        isSelected && isSettled && isSidebarFocused && !host.isHidden
    }

    var body: some View {
        let hostTag: String = {
            if host.host.local { return "local" }
            if host.host.effectiveTransport == NekoxConfig.transportMosh { return "mosh" }
            return "ssh"
        }()
        let iconStyle = HostIconStyle.resolve(for: host.host)
        let iconTint = iconStyle.tintColor(palette: palette)
        let iconBadgeShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let raised = isRaisedGlass

        HStack(spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                iconBadgeShape
                    .fill(
                        LinearGradient(
                            colors: [
                                iconTint.opacity(palette.isDark ? 0.24 : 0.14),
                                iconTint.opacity(palette.isDark ? 0.12 : 0.06),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        iconBadgeShape
                            .strokeBorder(
                                iconTint.opacity(palette.isDark ? 0.38 : 0.24),
                                lineWidth: 0.6
                            )
                    )
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: iconStyle.symbolName)
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.isDark ? iconTint.opacity(0.95) : iconTint)
                    }

                Circle()
                    .fill(
                        host.online
                            ? palette.stateDone.swiftUIColor
                            : palette.textMuted.swiftUIColor.opacity(0.50)
                    )
                    .frame(width: 6, height: 6)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                palette.isDark ? Color(white: 0.14) : Color.white,
                                lineWidth: 1.0
                            )
                    )
                    .offset(x: 1.5, y: 1.5)
            }
            .frame(width: 23, height: 23)

            Text(host.host.effectiveLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)

            if sidebarWidth >= 245 {
                Text(hostTag)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.68))
                    .fixedSize()
            }

            Spacer(minLength: 4)

            Button(action: onNewSession) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.07))
                    )
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .help(L10n.s("新建 Session (n / ⇧N)", "New Session (n / ⇧N)"))

            if host.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else if host.totalItemCount > 0 {
                Text("\(host.totalItemCount)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.84))
                    .fixedSize()
            } else if host.seen && !host.online {
                Text("offline")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(palette.stateDanger.swiftUIColor.opacity(0.80))
                    .fixedSize()
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.70))
                .rotationEffect(.degrees(host.isCollapsed ? 0 : 90))
                .animation(.snappy(duration: 0.20), value: host.isCollapsed)
                .frame(width: 10, height: 10)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(minHeight: 28)
        .modifier(
            LiquidGlassSelectionModifier(
                isRaisedGlass: raised,
                isSelected: isSelected,
                isHidden: host.isHidden,
                isHovered: isHovered,
                palette: palette,
                cornerRadius: 9,
                reduceMotion: reduceMotion
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        // Only where the cursor stops. It leaves a row at once.
        .animation(reduceMotion || !raised ? nil : .easeOut(duration: 0.16), value: raised)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onSelect()
            onToggle()
        }
    }
}

private struct SidebarSessionRow: View {
    let session: SessionGroup
    let palette: NekoxThemePalette
    let isSelected: Bool
    let isSettled: Bool
    let isSidebarFocused: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onNewWindow: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isRaisedGlass: Bool {
        isSelected && isSettled && isSidebarFocused && !session.isHidden
    }

    var body: some View {
        let raised = isRaisedGlass

        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.65))
                .rotationEffect(.degrees(session.isCollapsed ? 0 : 90))
                .animation(.snappy(duration: 0.20), value: session.isCollapsed)
                .frame(width: 9, height: 9)

            Text(session.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    isSelected
                        ? palette.textPrimary.swiftUIColor
                        : palette.textSecondary.swiftUIColor.opacity(0.92)
                )
                .lineLimit(1)
                .truncationMode(.tail)

            if session.isAxon {
                HStack(spacing: 2.5) {
                    Image(systemName: "bolt.horizontal.fill")
                        .font(.system(size: 7.5, weight: .bold))
                    Text("AXON")
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    Capsule(style: .continuous)
                        .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12))
                )
                .fixedSize()
            }

            Spacer(minLength: 4)

            Button(action: onNewWindow) {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 17, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.07))
                    )
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .help(L10n.s("新建 Agent / Window (⇧A)", "New Agent / Window (⇧A)"))

            if session.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else {
                Text("\(session.items.count)")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.68))
                    .fixedSize()
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .frame(minHeight: 24)
        .modifier(
            LiquidGlassSelectionModifier(
                isRaisedGlass: raised,
                isSelected: isSelected,
                isHidden: session.isHidden,
                isHovered: isHovered,
                palette: palette,
                cornerRadius: 9,
                reduceMotion: reduceMotion
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        // Only where the cursor stops. It leaves a row at once.
        .animation(reduceMotion || !raised ? nil : .easeOut(duration: 0.16), value: raised)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onSelect()
            onToggle()
        }
    }
}
