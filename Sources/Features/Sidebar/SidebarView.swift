import AppKit
import Foundation
import Observation
import SwiftUI

private final class NonHitTestingAnchorView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

private struct RowScrollIntoViewAnchor: NSViewRepresentable {
    let rowID: String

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
        guard context.coordinator.lastScrolledRowID != targetID else { return }
        context.coordinator.lastScrolledRowID = targetID
        DispatchQueue.main.async { [weak nsView] in
            guard let nsView,
                  nsView.window != nil,
                  nsView.bounds.height > 0,
                  let scrollView = nsView.enclosingScrollView,
                  let documentView = scrollView.documentView,
                  documentView.bounds.height > 0
            else { return }
            let rectInDoc = documentView.convert(nsView.bounds, from: nsView)
            let padded = rectInDoc.insetBy(dx: 0, dy: -20).intersection(documentView.bounds)
            guard !padded.isNull, !padded.isEmpty else { return }
            if !scrollView.documentVisibleRect.contains(padded) {
                documentView.scrollToVisible(padded)
            }
        }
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
        sidebarWidth: CGFloat = 318
    ) {
        self.palette = palette
        self.focusZone = focusZone
        self.sidebarWidth = sidebarWidth
    }
}

public struct SidebarView: View {
    public let appState: AppState
    public let navModel: SidebarNavigationModel
    public let chromeState: SidebarChromeState

    public let onSelectRow: (String) -> Void
    public let onCommitItem: (AgentItem) -> Void
    public let onToggleHost: (String) -> Void
    public let onToggleSession: (String) -> Void
    public let onFocusSidebar: () -> Void
    public let onFilterChange: (SidebarFilter) -> Void
    public let onToggleBareShells: () -> Void
    public let onCycleHostFilter: () -> Void
    public let onTogglePeekHidden: () -> Void
    public let onToggleMute: () -> Void
    public let onOpenHelp: () -> Void
    public let onOpenSearch: () -> Void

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

    private var isThemePickerOpen: Bool {
        focusZone == .overlay(.themePicker) || focusZone == .overlay(.themePickerSearch)
    }

    public init(
        appState: AppState,
        navModel: SidebarNavigationModel,
        chromeState: SidebarChromeState,
        onSelectRow: @escaping (String) -> Void,
        onCommitItem: @escaping (AgentItem) -> Void,
        onToggleHost: @escaping (String) -> Void,
        onToggleSession: @escaping (String) -> Void,
        onFocusSidebar: @escaping () -> Void,
        onFilterChange: @escaping (SidebarFilter) -> Void,
        onToggleBareShells: @escaping () -> Void,
        onCycleHostFilter: @escaping () -> Void,
        onTogglePeekHidden: @escaping () -> Void = {},
        onToggleMute: @escaping () -> Void = {},
        onOpenHelp: @escaping () -> Void = {},
        onOpenSearch: @escaping () -> Void = {}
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
        self.onToggleBareShells = onToggleBareShells
        self.onCycleHostFilter = onCycleHostFilter
        self.onTogglePeekHidden = onTogglePeekHidden
        self.onToggleMute = onToggleMute
        self.onOpenHelp = onOpenHelp
        self.onOpenSearch = onOpenSearch
    }

    private var sidebarTintOverlay: Color {
        let c = palette.bgSidebar
        let chroma = Int(max(c.red, max(c.green, c.blue))) - Int(min(c.red, min(c.green, c.blue)))
        if chroma <= 14 {
            return .clear
        }
        return c.swiftUIColor.opacity(palette.isDark ? 0.24 : 0.16)
    }

    public var body: some View {
        let projection = appState.projection
        let waitCount = projection.allItems.filter { $0.state == .waiting && (appState.showBareShells || $0.provider.isAgent) }.count
        let runCount = projection.allItems.filter { $0.state == .running && (appState.showBareShells || $0.provider.isAgent) }.count
        let hiddenBadgeCount = max(projection.hiddenItemCount, appState.hiddenStore.count)

        VStack(spacing: 0) {
            header(attentionCount: projection.attentionCount, hiddenCount: hiddenBadgeCount)
            SidebarSearchTrigger(palette: palette, action: onOpenSearch)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            filterStrip(waitCount: waitCount, runCount: runCount)
            treeScrollView(projection: projection)
            footer(projection: projection, runCount: runCount)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(sidebarTintOverlay)
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: - Header (40pt)

    private func header(attentionCount: Int, hiddenCount: Int) -> some View {
        HStack(spacing: 0) {
            // Traffic-light safe area (when sidebar is visible, macOS traffic lights sit here).
            Color.clear
                .frame(width: 78, height: 40)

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
                    .help("通知已静音（按 M 恢复）")
                }

                if isThemePickerOpen {
                    Text("THEME")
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
                        Text(hiddenCount > 0 ? "PEEK · \(hiddenCount)" : "PEEK")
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
                } else if attentionCount > 0 {
                    Text("\(attentionCount)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.stateWaiting.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.12))
                        )
                        .fixedSize()
                }
            }
        }
        .padding(.trailing, 12)
        .frame(height: 40)
    }

    // MARK: - Segmented Filter Bar

    private func filterStrip(waitCount: Int, runCount: Int) -> some View {
        let isAllActive = appState.filter == .all && appState.showBareShells
        let isAgentActive = appState.filter == .all && !appState.showBareShells
        let isWaitingActive = appState.filter == .waiting
        let isRunningActive = appState.filter == .running

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 2) {
                segmentedFilterButton(label: "全部", active: isAllActive) {
                    if !appState.showBareShells {
                        onToggleBareShells()
                    }
                    onFilterChange(.all)
                }
                segmentedFilterButton(label: "Agent", active: isAgentActive) {
                    if appState.filter != .all {
                        onFilterChange(.all)
                    }
                    if appState.showBareShells {
                        onToggleBareShells()
                    }
                }
                segmentedFilterButton(
                    label: "等待",
                    count: waitCount > 0 ? waitCount : nil,
                    countColor: palette.stateWaiting.swiftUIColor,
                    active: isWaitingActive
                ) {
                    onFilterChange(.waiting)
                }
                segmentedFilterButton(
                    label: "运行",
                    count: runCount > 0 ? runCount : nil,
                    countColor: palette.stateRunning.swiftUIColor,
                    active: isRunningActive
                ) {
                    onFilterChange(.running)
                }
            }
            .padding(2.5)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(Color.primary.opacity(palette.isDark ? 0.095 : 0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(palette.isDark ? 0.08 : 0.05),
                        lineWidth: 0.5
                    )
            )

            if !appState.hostFilter.isEmpty || appState.peekHidden {
                HStack(spacing: 5) {
                    if appState.peekHidden {
                        Button(action: onTogglePeekHidden) {
                            HStack(spacing: 4) {
                                Image(systemName: "eye")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("显示隐藏项")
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
                    if !appState.hostFilter.isEmpty {
                        let hostLabel = appState.config.hosts.first(where: { $0.id == appState.hostFilter })?.effectiveLabel
                            ?? appState.hostFilter
                        Button(action: onCycleHostFilter) {
                            HStack(spacing: 4) {
                                Image(systemName: "server.rack")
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
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private func segmentedFilterButton(
        label: String,
        count: Int? = nil,
        countColor: Color? = nil,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Text(label)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                if let count, let countColor {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(countColor)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(
                Group {
                    if active {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(
                                palette.isDark
                                    ? Color.white.opacity(0.14)
                                    : Color.white.opacity(0.96)
                            )
                            .shadow(
                                color: palette.isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.085),
                                radius: 2.5,
                                x: 0,
                                y: 1
                            )
                    } else {
                        Color.clear
                    }
                }
            )
            .overlay(
                Group {
                    if active {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: palette.isDark
                                        ? [Color.white.opacity(0.20), Color.black.opacity(0.22)]
                                        : [Color.white.opacity(0.95), Color.black.opacity(0.08)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.5
                            )
                    }
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Scroll Tree

    private func treeScrollView(projection: SidebarProjection) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                if !projection.pinnedItems.isEmpty {
                    sectionHeader(
                        title: "PINNED",
                        icon: "pin.fill",
                        meta: "\(projection.pinnedItems.count)",
                        color: palette.textMuted.swiftUIColor.opacity(0.82),
                        topPadding: 4
                    )
                    groupedCard {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(projection.pinnedItems) { projected in
                                let rowID = "pin:\(projected.id)"
                                let isSelected = navModel.selectedRowID == rowID
                                AgentRowView(
                                    projected: projected,
                                    palette: palette,
                                    isSelected: isSelected,
                                    isSidebarFocused: isSidebarFocused,
                                    sidebarWidth: sidebarWidth,
                                    includeHost: true,
                                    indented: false,
                                    showSubtitle: true,
                                    onSelect: { onSelectRow(rowID) },
                                    onCommit: { onCommitItem(projected.item) }
                                )
                                .background {
                                    if isSelected {
                                        RowScrollIntoViewAnchor(rowID: rowID)
                                    }
                                }
                                .id(rowID)
                            }
                        }
                        .padding(4)
                    }
                }

                if !projection.statusGroups.isEmpty {
                    ForEach(Array(projection.statusGroups.enumerated()), id: \.element.id) { index, group in
                        sectionHeader(
                            title: statusSectionTitle(group.state),
                            meta: "\(group.items.count)",
                            color: statusSectionColor(group.state),
                            topPadding: index == 0 && projection.pinnedItems.isEmpty ? 4 : 12
                        )
                        groupedCard(accentTint: statusSectionColor(group.state)) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(group.items) { projected in
                                    let rowID = "sitem:\(projected.id)"
                                    let isSelected = navModel.selectedRowID == rowID
                                    AgentRowView(
                                        projected: projected,
                                        palette: palette,
                                        isSelected: isSelected,
                                        isSidebarFocused: isSidebarFocused,
                                        sidebarWidth: sidebarWidth,
                                        includeHost: true,
                                        indented: false,
                                        showSubtitle: true,
                                        onSelect: { onSelectRow(rowID) },
                                        onCommit: { onCommitItem(projected.item) }
                                    )
                                    .background {
                                        if isSelected {
                                            RowScrollIntoViewAnchor(rowID: rowID)
                                        }
                                    }
                                    .id(rowID)
                                }
                            }
                            .padding(4)
                        }
                    }
                } else {
                    if !projection.unreadItems.isEmpty {
                        sectionHeader(
                            title: "UNREAD",
                            icon: "bell.badge.fill",
                            meta: "\(projection.unreadItems.count)",
                            color: palette.stateWaiting.swiftUIColor.opacity(0.92),
                            topPadding: projection.pinnedItems.isEmpty ? 4 : 12
                        )
                        groupedCard(accentTint: palette.stateWaiting.swiftUIColor) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(projection.unreadItems) { projected in
                                    let rowID = "unread:\(projected.id)"
                                    let isSelected = navModel.selectedRowID == rowID
                                    AgentRowView(
                                        projected: projected,
                                        palette: palette,
                                        isSelected: isSelected,
                                        isSidebarFocused: isSidebarFocused,
                                        sidebarWidth: sidebarWidth,
                                        includeHost: true,
                                        indented: false,
                                        showSubtitle: true,
                                        onSelect: { onSelectRow(rowID) },
                                        onCommit: { onCommitItem(projected.item) }
                                    )
                                    .background {
                                        if isSelected {
                                            RowScrollIntoViewAnchor(rowID: rowID)
                                        }
                                    }
                                    .id(rowID)
                                }
                            }
                            .padding(4)
                        }
                    }

                    sectionHeader(
                        title: "WORKSPACES",
                        color: palette.textMuted.swiftUIColor.opacity(0.82),
                        topPadding: projection.pinnedItems.isEmpty && projection.unreadItems.isEmpty ? 4 : 12
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(projection.hostGroups) { host in
                            let hostRowID = "host:\(host.id)"
                            let isHostSelected = navModel.selectedRowID == hostRowID
                            groupedCard {
                                VStack(alignment: .leading, spacing: 0) {
                                    hostRow(host, isSelected: isHostSelected)
                                        .background {
                                            if isHostSelected {
                                                RowScrollIntoViewAnchor(rowID: hostRowID)
                                            }
                                        }
                                        .id(hostRowID)

                                    if !host.isCollapsed && !host.sessions.isEmpty {
                                        Rectangle()
                                            .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.42 : 0.55))
                                            .frame(height: 0.5)
                                            .padding(.horizontal, 8)

                                        VStack(alignment: .leading, spacing: 3) {
                                            ForEach(host.sessions) { session in
                                                let sessRowID = "session:\(session.id)"
                                                let isSessSelected = navModel.selectedRowID == sessRowID
                                                VStack(alignment: .leading, spacing: 1.5) {
                                                    sessionRow(session, isSelected: isSessSelected)
                                                        .background {
                                                            if isSessSelected {
                                                                RowScrollIntoViewAnchor(rowID: sessRowID)
                                                            }
                                                        }
                                                        .id(sessRowID)

                                                    if !session.isCollapsed && !session.items.isEmpty {
                                                        VStack(alignment: .leading, spacing: 1.5) {
                                                            ForEach(session.items) { projected in
                                                                let itemRowID = "item:\(projected.id)"
                                                                let isItemSelected = navModel.selectedRowID == itemRowID
                                                                AgentRowView(
                                                                    projected: projected,
                                                                    palette: palette,
                                                                    isSelected: isItemSelected,
                                                                    isSidebarFocused: isSidebarFocused,
                                                                    sidebarWidth: sidebarWidth,
                                                                    includeHost: false,
                                                                    indented: true,
                                                                    showSubtitle: false,
                                                                    onSelect: { onSelectRow(itemRowID) },
                                                                    onCommit: { onCommitItem(projected.item) }
                                                                )
                                                                .background {
                                                                    if isItemSelected {
                                                                        RowScrollIntoViewAnchor(rowID: itemRowID)
                                                                    }
                                                                }
                                                                .id(itemRowID)
                                                            }
                                                        }
                                                        .overlay(alignment: .leading) {
                                                            Rectangle()
                                                                .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.45 : 0.52))
                                                                .frame(width: 1)
                                                                .padding(.leading, 15)
                                                                .padding(.vertical, 3)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 4)
                                    }
                                }
                            }
                        }
                    }
                }

                if projection.allItems.isEmpty && projection.hostGroups.isEmpty {
                    Text("正在发现 tmux 会话…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 18)
                }
            }
            .padding(.horizontal, 9)
            .padding(.top, 2)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupedCard<Content: View>(
        accentTint: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(shape)
            .background(
                shape
                    .fill(palette.isDark ? Color.white.opacity(0.048) : Color.white.opacity(0.62))
                    .overlay {
                        if let accentTint {
                            shape.fill(accentTint.opacity(palette.isDark ? 0.05 : 0.04))
                        }
                    }
                    .shadow(
                        color: Color.black.opacity(palette.isDark ? 0.22 : 0.045),
                        radius: palette.isDark ? 5 : 4,
                        x: 0,
                        y: palette.isDark ? 2 : 1.5
                    )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        stops: palette.isDark
                            ? [
                                .init(color: Color.white.opacity(0.13), location: 0.0),
                                .init(color: Color.white.opacity(0.05), location: 0.5),
                                .init(color: Color.black.opacity(0.28), location: 1.0),
                            ]
                            : [
                                .init(color: Color.white.opacity(0.92), location: 0.0),
                                .init(color: Color.black.opacity(0.05), location: 0.55),
                                .init(color: Color.black.opacity(0.09), location: 1.0),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
            )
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
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(color)
            }
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(color)
            Spacer()
            if let meta, !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.75))
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, topPadding)
        .padding(.bottom, 4.5)
    }

    private func hostRow(_ host: HostGroup, isSelected: Bool) -> some View {
        let hostTag: String = {
            if host.host.local { return "local" }
            if host.host.effectiveTransport == NekoxConfig.transportMosh { return "mosh" }
            return "ssh"
        }()

        return HStack(spacing: 7) {
            Image(systemName: host.host.local ? "laptopcomputer" : "server.rack")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(0.90))
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(Color.primary.opacity(palette.isDark ? 0.08 : 0.055))
                )

            Circle()
                .fill(
                    host.online
                        ? palette.stateDone.swiftUIColor
                        : palette.textMuted.swiftUIColor.opacity(0.45)
                )
                .frame(width: 5.5, height: 5.5)

            Text(host.host.effectiveLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)

            Text(hostTag)
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.68))
                .fixedSize()

            Spacer(minLength: 4)

            if host.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else if host.totalItemCount > 0 {
                Text("\(host.totalItemCount)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(0.84))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.06))
                    )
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
                .frame(width: 10, height: 10)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .background {
            if isSelected {
                nodeRowBackground(isSelected: true)
            } else if !host.isCollapsed {
                Color.primary.opacity(palette.isDark ? 0.032 : 0.022)
            } else {
                Color.clear
            }
        }
        .overlay(nodeRowBorder(isSelected: isSelected, isHidden: host.isHidden))
        .contentShape(Rectangle())
        .onTapGesture {
            onToggleHost(host.id)
        }
    }

    private func sessionRow(_ session: SessionGroup, isSelected: Bool) -> some View {
        HStack(spacing: 5.5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.65))
                .rotationEffect(.degrees(session.isCollapsed ? 0 : 90))
                .frame(width: 9, height: 9)

            Image(systemName: "folder")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.75))

            Text(session.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if session.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else {
                Text("\(session.items.count)")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.70))
                    .fixedSize()
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .frame(minHeight: 24)
        .background(nodeRowBackground(isSelected: isSelected))
        .overlay(nodeRowBorder(isSelected: isSelected, isHidden: session.isHidden))
        .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        .onTapGesture {
            onToggleSession(session.id)
        }
    }

    @ViewBuilder
    private func nodeRowBackground(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isSidebarFocused
                        ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.10)
                        : palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.06 : 0.05)
                )
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func nodeRowBorder(isSelected: Bool, isHidden: Bool = false) -> some View {
        if isHidden {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.stateWaiting.swiftUIColor.opacity(0.55)
                        : palette.borderSubtle.swiftUIColor,
                    style: StrokeStyle(lineWidth: 1, dash: [3.5, 2.5])
                )
        } else if isSelected && isSidebarFocused {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.28 : 0.20),
                    lineWidth: 0.5
                )
        } else {
            EmptyView()
        }
    }

    private func statusSectionTitle(_ state: AgentState) -> String {
        switch state {
        case .waiting: "WAITING"
        case .running: "RUNNING"
        case .done: "DONE"
        case .idle: "IDLE"
        }
    }

    private func statusSectionColor(_ state: AgentState) -> Color {
        switch state {
        case .waiting: palette.stateWaiting.swiftUIColor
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
                .help("已静音（按 M 恢复）")
            }

            Button(action: onOpenHelp) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.85))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("快捷键帮助 (?)")
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor.opacity(0.45))
                .frame(height: 0.5)
        }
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

                Text("搜索 Agent 或终端…")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(isHovered ? 0.92 : 0.76))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("⌘K")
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
                shape.fill(
                    Color.primary.opacity(
                        palette.isDark
                            ? (isHovered ? 0.115 : 0.085)
                            : (isHovered ? 0.068 : 0.048)
                    )
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color.black.opacity(0.28), Color.white.opacity(0.08)]
                            : [Color.black.opacity(0.09), Color.white.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help("快速跳转 (⌘K)")
    }
}
