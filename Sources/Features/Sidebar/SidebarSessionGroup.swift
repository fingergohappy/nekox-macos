import SwiftUI

/// A session with its rows. Its header stays in sight while they scroll.
struct SidebarSessionGroup: View {
    let session: SessionGroup
    let foldedParents: Set<String>
    let navModel: SidebarNavigationModel
    let chromeState: SidebarChromeState
    let actions: SidebarRowActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rowID = "session:\(session.id)"
        VStack(alignment: .leading, spacing: 2) {
            StickyHeader(
                group: rowID,
                bleed: EdgeInsets(top: 0, leading: 5, bottom: 2, trailing: 5),
                isCollapsed: session.isCollapsed,
                isSelected: { navModel.selectedRowID == rowID },
                onCover: { navModel.headerCover[rowID] = $0 > 0 ? $0 : nil },
                palette: chromeState.palette
            ) { isStuck in
                SelectableRow(selection: navModel.selection(of: rowID), chromeState: chromeState) { isSelected, isRaised in
                    SidebarSessionRow(
                        session: session,
                        showsHost: isStuck,
                        palette: chromeState.palette,
                        isSelected: isSelected,
                        isRaised: isRaised,
                        onClick: {
                            actions.onSelectRow(rowID)
                            actions.onToggleSession(session.id)
                        },
                        onNewWindow: { actions.onNewWindowForSession(session) }
                    )
                    .contextMenu {
                        SidebarSessionMenu(session: session, actions: actions)
                    }
                }
                .frame(height: StickyHeaderMetrics.height)
            }
            // Outside the part of the header that sticks: the cursor keys go to where it belongs.
            .modifier(RowPlace(rowID: rowID, navModel: navModel, chromeState: chromeState))
            .id(rowID)
            .zIndex(1)

            if !session.isCollapsed && !session.items.isEmpty {
                SidebarRowBlocks(
                    blocks: SidebarRowBlock.blocks(of: session.items), depth: 0,
                    foldedParents: foldedParents, navModel: navModel, chromeState: chromeState, actions: actions
                )
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .coordinateSpace(.named(rowID))
    }
}

private struct SidebarSessionMenu: View {
    let session: SessionGroup
    let actions: SidebarRowActions

    var body: some View {
        Button {
            actions.onNewWindowForSession(session)
        } label: {
            Label(L10n.s("新建 Agent / 窗口…", "New Agent / Window…"), systemImage: "plus.square")
        }
        Button {
            actions.context.onRenameSession(session)
        } label: {
            Label(L10n.s("重命名 Session…", "Rename Session…"), systemImage: "pencil")
        }
        Button {
            actions.context.onCopySessionID(session)
        } label: {
            Label(L10n.s("复制 Session ID", "Copy Session ID"), systemImage: "doc.on.doc")
        }

        Divider()

        Button {
            actions.onToggleSession(session.id)
        } label: {
            Label(
                session.isCollapsed ? L10n.s("展开", "Expand") : L10n.s("折叠", "Collapse"),
                systemImage: session.isCollapsed ? "chevron.down" : "chevron.right"
            )
        }
    }
}

/// The rows of a session. A box around the panes of a split window has its own.
private struct SidebarRowBlocks: View {
    let blocks: [SidebarRowBlock]
    /// The one of the box around the rows. It is already indented.
    let depth: Int
    let foldedParents: Set<String>
    let navModel: SidebarNavigationModel
    let chromeState: SidebarChromeState
    let actions: SidebarRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                if block.isSplit {
                    splitBox(block)
                        .padding(.top, index > 0 ? 3 : 0)
                        .padding(.bottom, index + 1 < blocks.count ? 3 : 0)
                } else {
                    let row = block.rows[0]
                    let rowID = "item:\(row.id)"
                    SidebarItemRow(
                        rowID: rowID, projected: row, treeIndent: row.indentLevel - depth,
                        foldedParents: foldedParents, navModel: navModel, chromeState: chromeState, actions: actions
                    )
                    if index + 1 < blocks.count, !blocks[index + 1].isSplit {
                        SidebarRowDivider(
                            above: navModel.selection(of: rowID), below: navModel.selection(of: "item:\(blocks[index + 1].rows[0].id)"),
                            leading: 40, palette: chromeState.palette
                        )
                    }
                }
            }
        }
    }

    /// The panes of a split window in a common box.
    private func splitBox(_ block: SidebarRowBlock) -> some View {
        let palette = chromeState.palette
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let gutter: CGFloat = 18
        let ownDepth = block.rows[0].indentLevel
        return SidebarRowBlocks(
            blocks: block.parts, depth: ownDepth, foldedParents: foldedParents, navModel: navModel, chromeState: chromeState, actions: actions
        )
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
    }
}

private struct SidebarSessionRow: View {
    let session: SessionGroup
    /// The row of the host is out of sight.
    let showsHost: Bool
    let palette: NekoxThemePalette
    let isSelected: Bool
    let isRaised: Bool
    let onClick: () -> Void
    let onNewWindow: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.65))
                .rotationEffect(.degrees(session.isCollapsed ? 0 : 90))
                .animation(.snappy(duration: 0.20), value: session.isCollapsed)
                .frame(width: 9, height: 9)

            if showsHost {
                Text("\(session.hostLabel) ›")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .fixedSize()
            }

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

            SidebarAddButton(palette: palette, size: 17, isShown: isHovered || isSelected, action: onNewWindow)
                .help(L10n.s("新建 Agent / Window (⇧A)", "New Agent / Window (⇧A)"))

            if session.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else {
                Text("\(session.items.count)")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .frame(minHeight: 24)
        .modifier(SidebarGroupSurface(
            isRaised: isRaised, isSelected: isSelected, isHidden: session.isHidden, palette: palette, isHovered: $isHovered, onClick: onClick
        ))
    }
}
