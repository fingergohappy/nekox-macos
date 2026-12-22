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
    public let onOpenSettings: () -> Void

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
        onOpenSettings: @escaping () -> Void = {}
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
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        let projection = appState.projection
        let waitCount = projection.allItems.filter { $0.state == .waiting && (appState.showBareShells || $0.provider.isAgent) }.count
        let runCount = projection.allItems.filter { $0.state == .running && (appState.showBareShells || $0.provider.isAgent) }.count
        let hiddenBadgeCount = max(projection.hiddenItemCount, appState.hiddenStore.count)

        VStack(spacing: 0) {
            header(attentionCount: projection.attentionCount, hiddenCount: hiddenBadgeCount)
            filterStrip(waitCount: waitCount, runCount: runCount)
            treeScrollView(projection: projection)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bgSidebar.swiftUIColor)
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor)
                .frame(width: 1)
        }
        .opacity(focusZone == .terminal ? 0.88 : 1.0)
    }

    // MARK: - Header (38pt)

    private func header(attentionCount: Int, hiddenCount: Int) -> some View {
        HStack(spacing: 0) {
            // Traffic-light safe area (when sidebar is visible, macOS traffic lights sit here).
            Color.clear
                .frame(width: 78, height: 38)

            HStack(spacing: 6) {
                Text("Nekox")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .fixedSize()

                if isThemePickerOpen {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(palette.borderFocusSidebar.swiftUIColor)
                            .frame(width: 5, height: 5)
                        Text("THEME")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.5)
                    }
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.38 : 0.28),
                                lineWidth: 1
                            )
                    )
                    .fixedSize()
                } else if appState.peekHidden {
                    Button(action: onTogglePeekHidden) {
                        Text("PEEK HIDDEN")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .tracking(0.45)
                            .foregroundStyle(palette.stateWaiting.swiftUIColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.12))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(
                                        palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.45 : 0.35),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                } else if isSidebarFocused {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(palette.borderFocusSidebar.swiftUIColor)
                            .frame(width: 5, height: 5)
                        Text("SIDEBAR")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.5)
                    }
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.38 : 0.28),
                                lineWidth: 1
                            )
                    )
                    .fixedSize()
                } else {
                    Button(action: onFocusSidebar) {
                        Text("⌥H 聚焦")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(palette.bgElevated.swiftUIColor)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                if appState.notificationsMuted {
                    Button(action: onToggleMute) {
                        Image(systemName: "bell.slash.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                            .padding(4)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(palette.bgElevated.swiftUIColor)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("通知已静音（按 M 恢复）")
                }

                if isThemePickerOpen {
                    Text("\(ThemePresets.allPresets.count) 预设")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                        )
                        .fixedSize()
                } else if appState.peekHidden {
                    Text("\(hiddenCount) 隐藏")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                        )
                        .fixedSize()
                } else if attentionCount > 0 {
                    Text("\(attentionCount) 待办")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                        )
                        .fixedSize()
                }
            }
        }
        .padding(.trailing, 10)
        .frame(height: 38)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor)
                .frame(height: 1)
        }
    }

    // MARK: - Filter Strip

    private func filterStrip(waitCount: Int, runCount: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                filterChip(label: "全部", key: "a", active: appState.filter == .all) {
                    onFilterChange(.all)
                }
                filterChip(label: "Agent", key: "s", active: !appState.showBareShells) {
                    onToggleBareShells()
                }
                filterChip(
                    label: "等待",
                    count: waitCount > 0 ? waitCount : nil,
                    countColor: palette.stateWaiting.swiftUIColor,
                    key: "b",
                    active: appState.filter == .waiting
                ) {
                    onFilterChange(.waiting)
                }
                filterChip(
                    label: "运行",
                    count: runCount > 0 ? runCount : nil,
                    countColor: palette.stateRunning.swiftUIColor,
                    key: "w",
                    active: appState.filter == .running
                ) {
                    onFilterChange(.running)
                }
                if appState.peekHidden {
                    Button(action: onTogglePeekHidden) {
                        HStack(spacing: 3.5) {
                            Text("H 偷看")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.stateWaiting.swiftUIColor)
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.stateWaiting.swiftUIColor.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
                if !appState.hostFilter.isEmpty {
                    let hostLabel = appState.config.hosts.first(where: { $0.id == appState.hostFilter })?.effectiveLabel
                        ?? appState.hostFilter
                    filterChip(label: hostLabel, key: "f", active: true) {
                        onCycleHostFilter()
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor.opacity(0.6))
                .frame(height: 1)
        }
    }

    private func filterChip(
        label: String,
        count: Int? = nil,
        countColor: Color? = nil,
        key: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                if let count, let countColor {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(countColor)
                }
                Text(key)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? palette.bgElevated.swiftUIColor : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    // MARK: - Main Scroll Tree

    private func treeScrollView(projection: SidebarProjection) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 2) {
                if !projection.pinnedItems.isEmpty {
                    sectionHeader(
                        title: "★ PINNED",
                        meta: "p 置顶",
                        color: palette.isDark
                            ? Color(.sRGB, red: 0.984, green: 0.749, blue: 0.141, opacity: 1)
                            : Color(.sRGB, red: 0.851, green: 0.467, blue: 0.024, opacity: 1)
                    )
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
                    dividerLine
                }

                if !projection.statusGroups.isEmpty {
                    ForEach(projection.statusGroups) { group in
                        sectionHeader(
                            title: statusSectionTitle(group.state),
                            meta: "\(group.items.count)",
                            color: statusSectionColor(group.state)
                        )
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
                } else {
                    if !projection.unreadItems.isEmpty {
                        sectionHeader(
                            title: "◆ UNREAD",
                            meta: "Tab 跳转",
                            color: palette.stateWaiting.swiftUIColor
                        )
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
                        dividerLine
                    }

                    sectionHeader(
                        title: appState.showBareShells ? "HOSTS · ALL TERMINALS" : "HOSTS · AGENTS ONLY",
                        meta: appState.peekHidden
                            ? "已展开隐藏组"
                            : (appState.showBareShells ? "s 切Agent" : "s 含终端"),
                        color: palette.textMuted.swiftUIColor
                    )

                    ForEach(projection.hostGroups) { host in
                        let hostRowID = "host:\(host.id)"
                        let isHostSelected = navModel.selectedRowID == hostRowID
                        hostRow(host, isSelected: isHostSelected)
                            .background {
                                if isHostSelected {
                                    RowScrollIntoViewAnchor(rowID: hostRowID)
                                }
                            }
                            .id(hostRowID)

                        if !host.isCollapsed {
                            ForEach(host.sessions) { session in
                                let sessRowID = "session:\(session.id)"
                                let isSessSelected = navModel.selectedRowID == sessRowID
                                sessionRow(session, isSelected: isSessSelected)
                                    .background {
                                        if isSessSelected {
                                            RowScrollIntoViewAnchor(rowID: sessRowID)
                                        }
                                    }
                                    .id(sessRowID)

                                if !session.isCollapsed {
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
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sectionHeader(title: String, meta: String, color: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(color)
            Spacer()
            Text(meta)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 3)
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(palette.borderSubtle.swiftUIColor)
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
    }

    private func hostRow(_ host: HostGroup, isSelected: Bool) -> some View {
        let hostTag: String = {
            if host.host.local { return "local" }
            if host.host.effectiveTransport == NekoxConfig.transportMosh { return "mosh" }
            return "ssh"
        }()

        return HStack(spacing: 6) {
            Text(host.isCollapsed ? "▸" : "▾")
                .font(.system(size: 9.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .frame(width: 10)

            Circle()
                .fill(host.online ? palette.stateDone.swiftUIColor : palette.textMuted.swiftUIColor)
                .frame(width: 6.5, height: 6.5)

            Text(host.host.effectiveLabel)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)

            Text(hostTag)
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .fixedSize()

            Spacer(minLength: 4)

            if host.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else if host.totalItemCount > 0 {
                Text("\(host.totalItemCount)")
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .fixedSize()
            } else if host.seen && !host.online {
                Text("offline")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.stateDanger.swiftUIColor.opacity(0.85))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 25)
        .background(nodeRowBackground(isSelected: isSelected))
        .overlay(nodeRowBorder(isSelected: isSelected, isHidden: host.isHidden))
        .overlay(alignment: .leading) {
            nodeSelectionBar(isSelected: isSelected)
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture {
            onToggleHost(host.id)
        }
    }

    private func sessionRow(_ session: SessionGroup, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            Text(session.isCollapsed ? "▸" : "▾")
                .font(.system(size: 9.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .frame(width: 10)

            Text(session.name)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if session.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else {
                Text("\(session.items.count)")
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .fixedSize()
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .frame(minHeight: 24)
        .background(nodeRowBackground(isSelected: isSelected))
        .overlay(nodeRowBorder(isSelected: isSelected, isHidden: session.isHidden))
        .overlay(alignment: .leading) {
            nodeSelectionBar(isSelected: isSelected)
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture {
            onToggleSession(session.id)
        }
    }

    @ViewBuilder
    private func nodeRowBackground(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSidebarFocused
                        ? palette.bgSelected.swiftUIColor
                        : palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.055 : 0.05)
                )
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func nodeRowBorder(isSelected: Bool, isHidden: Bool = false) -> some View {
        if isHidden {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.stateWaiting.swiftUIColor.opacity(0.6)
                        : palette.borderSubtle.swiftUIColor,
                    style: StrokeStyle(lineWidth: 1, dash: [3.5, 2.5])
                )
        } else if isSelected {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isSidebarFocused
                        ? palette.borderFocusSidebar.swiftUIColor.opacity(0.28)
                        : palette.borderSubtle.swiftUIColor,
                    lineWidth: 1
                )
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private func nodeSelectionBar(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(
                    isSidebarFocused
                        ? palette.borderFocusSidebar.swiftUIColor
                        : palette.textMuted.swiftUIColor
                )
                .frame(width: isSidebarFocused ? 3 : 2.5)
                .padding(.vertical, 4)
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

    // MARK: - Footer (36pt)

    private var footer: some View {
        HStack(spacing: 6) {
            if isThemePickerOpen {
                keyHint("T", "换主题")
                keyHint("j/k", "预览")
                keyHint("↵", "应用")
                Spacer(minLength: 4)
                keyHint("Esc", "还原")
            } else if appState.peekHidden {
                keyHint("h", "取消隐藏")
                keyHint("H", "退出偷看")
                keyHint("v", "规则")
            } else if isSidebarFocused {
                keyHint("j/k", "移")
                keyHint("↵", "固Tab")
                keyHint("/", "搜")
                Button(action: onOpenHelp) {
                    keyHint("?", "帮助")
                }
                .buttonStyle(.plain)
            } else {
                keyHint("⌥H", "回列表")
                keyHint("⌘T", "新终端")
                Spacer(minLength: 4)
                keyHint("⌘B", "禅模式")
            }
            Spacer(minLength: 0)
            if appState.notificationsMuted {
                Button(action: onToggleMute) {
                    Image(systemName: "bell.slash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
                .buttonStyle(.plain)
                .help("已静音 (M 恢复)")
            }
            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            .buttonStyle(.plain)
            .help("设置 (⌘,)")
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(palette.bgHeader.swiftUIColor)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor)
                .frame(height: 1)
        }
    }

    private func keyHint(_ cap: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(cap)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.isDark ? Color(white: 0.145) : Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                )
            Text(label)
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
        .fixedSize()
    }
}
