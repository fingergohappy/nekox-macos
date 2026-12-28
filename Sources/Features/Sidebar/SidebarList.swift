import AppKit
import SwiftUI

/// Everything below the tabs. It scrolls together.
struct SidebarList: View {
    let projection: SidebarProjection
    let filter: SidebarFilter
    let foldedParents: Set<String>
    let navModel: SidebarNavigationModel
    let chromeState: SidebarChromeState
    let actions: SidebarRowActions

    var body: some View {
        let palette = chromeState.palette
        let children = SidebarChildren(summaries: projection.childSummaries, folded: foldedParents)
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 3) {
                topSections(children: children)
                if !projection.statusGroups.isEmpty {
                    ForEach(Array(projection.statusGroups.enumerated()), id: \.element.id) { index, group in
                        SidebarSectionHeader(
                            title: group.state.title,
                            meta: "\(group.items.count)",
                            color: sectionColor(group.state),
                            topPadding: index == 0 && projection.pinnedItems.isEmpty ? 6 : 12,
                            palette: palette,
                            firstRow: "sitem:\(group.items[0].id)",
                            navModel: navModel
                        )
                        ForEach(group.items) { projected in
                            SidebarItemRow(
                                rowID: "sitem:\(projected.id)", projected: projected,
                                children: children, navModel: navModel, chromeState: chromeState, actions: actions
                            )
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(projection.hostGroups) { host in
                            SidebarHostCard(host: host, children: children, navModel: navModel, chromeState: chromeState, actions: actions)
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
            .onChange(of: chromeState.focusZone == .sidebar) { _, isFocused in if !isFocused { navModel.landSelection() } }
            .overlay {
                SelectionDrop(navModel: navModel, palette: palette) { [chromeState] in
                    chromeState.focusZone == .sidebar && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                }
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What is pinned, or the list of a tab that has no tree.
    @ViewBuilder
    private func topSections(children: SidebarChildren) -> some View {
        let palette = chromeState.palette
        if !projection.pinnedItems.isEmpty {
            SidebarSectionHeader(
                title: L10n.s("置顶", "Pinned"),
                icon: "pin.fill",
                meta: "\(projection.pinnedItems.count(where: { $0.depth == 0 }))",
                color: palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.92 : 0.86),
                topPadding: 6,
                palette: palette,
                firstRow: "pin:\(projection.pinnedItems[0].id)",
                navModel: navModel
            )
            rowCard(
                projection.pinnedItems,
                idPrefix: "pin",
                tint: palette.borderFocusSidebar.swiftUIColor,
                children: children
            )
        }

        if filter == .todo {
            ForEach(Self.todoGroups(projection.activeItems), id: \.state) { group in
                SidebarSectionHeader(
                    title: group.state.title, meta: "\(group.items.count)", color: sectionColor(group.state), topPadding: 6, palette: palette,
                    firstRow: "active:\(group.items[0].id)", navModel: navModel
                )
                rowCard(group.items, idPrefix: "active", tint: palette.color(of: group.state).swiftUIColor)
            }
        } else if !projection.activeItems.isEmpty {
            rowCard(projection.activeItems, idPrefix: "active", tint: palette.stateRunning.swiftUIColor)
        }

        if projection.activeItems.isEmpty, !projection.allItems.isEmpty {
            switch filter {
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

    /// The rows of a section that is not part of the tree, in a card of their own.
    private func rowCard(
        _ items: [ProjectedItem],
        idPrefix: String,
        tint: Color,
        children: SidebarChildren = SidebarChildren()
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, projected in
                let rowID = "\(idPrefix):\(projected.id)"
                SidebarItemRow(
                    rowID: rowID, projected: projected, children: children, navModel: navModel, chromeState: chromeState, actions: actions
                )

                if idx + 1 < items.count {
                    SidebarRowDivider(
                        above: navModel.selection(of: rowID), below: navModel.selection(of: "\(idPrefix):\(items[idx + 1].id)"),
                        leading: 38, palette: chromeState.palette
                    )
                }
            }
        }
        .padding(4)
        .background(
            SidebarFrostedCardBackground(
                palette: chromeState.palette,
                cornerRadius: 12,
                accentTint: tint
            )
        )
    }

    private func sectionColor(_ state: AgentState) -> Color {
        let palette = chromeState.palette
        return (state == .idle ? palette.textSecondary : palette.readable(palette.color(of: state))).swiftUIColor
    }
}

private struct SidebarSectionHeader: View {
    let title: String
    var icon: String?
    let meta: String
    let color: Color
    let topPadding: CGFloat
    let palette: NekoxThemePalette
    let firstRow: String
    let navModel: SidebarNavigationModel

    private struct Place: Equatable {
        let firstRow: String
        let top: CGFloat
    }

    @State private var id = UUID()

    var body: some View {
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
            if !meta.isEmpty {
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
        // The list has to show it together with the row below it.
        .onGeometryChange(for: Place.self) { [firstRow] in
            Place(firstRow: firstRow, top: $0.frame(in: .named(RowPlace.list)).minY)
        } action: { [navModel, id] in
            navModel.placeTitle(id, above: $0.firstRow, at: $0.top)
        }
        .onDisappear { navModel.placeTitle(id, above: firstRow, at: nil) }
    }
}
