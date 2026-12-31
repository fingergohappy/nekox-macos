import SwiftUI

/// What the rows can do.
struct SidebarRowActions {
    let onSelectRow: (String) -> Void
    /// Gets the row as well: an agent can have more than one.
    let onCommitItem: (AgentItem, String) -> Void
    let onToggleHost: (String) -> Void
    let onToggleSession: (String) -> Void
    let onNewSessionForHost: (HostConfig) -> Void
    let onNewWindowForSession: (SessionGroup) -> Void
    let onToggleChildren: (String) -> Void
    let context: SidebarContextActions
}

/// The row of an agent or a shell, wherever the list has it.
struct SidebarItemRow: View {
    let rowID: String
    let projected: ProjectedItem
    /// Nil outside of the tree. A row has no host and session above it there, so it tells more.
    let treeIndent: Int?
    let isExpanded: Bool
    let navModel: SidebarNavigationModel
    let chromeState: SidebarChromeState
    let actions: SidebarRowActions

    init(
        rowID: String, projected: ProjectedItem, treeIndent: Int? = nil, foldedParents: Set<String>,
        navModel: SidebarNavigationModel, chromeState: SidebarChromeState, actions: SidebarRowActions
    ) {
        self.rowID = rowID
        self.projected = projected
        self.treeIndent = treeIndent
        isExpanded = !foldedParents.contains(projected.item.key)
        self.navModel = navModel
        self.chromeState = chromeState
        self.actions = actions
    }

    var body: some View {
        SelectableRow(selection: navModel.selection(of: rowID), chromeState: chromeState) { isSelected, isRaised in
            AgentRowView(
                projected: projected,
                palette: chromeState.palette,
                isSelected: isSelected,
                isRaised: isRaised,
                treeIndent: treeIndent,
                isExpanded: isExpanded,
                onToggleChildren: { actions.onToggleChildren(projected.item.key) },
                onClick: { click(count: $0) }
            )
            .contextMenu {
                SidebarItemMenu(projected: projected, rowID: rowID, actions: actions)
            }
        }
        .modifier(RowPlace(rowID: rowID, navModel: navModel, chromeState: chromeState))
        .id(rowID)
    }

    /// The first click shows the agent, the second one goes to its terminal.
    private func click(count: Int) {
        // Only where the first click went. The list can have moved in between.
        if count > 1, navModel.selectedRowID == rowID {
            actions.onCommitItem(projected.item, rowID)
        } else {
            actions.onSelectRow(rowID)
        }
    }
}

private struct SidebarItemMenu: View {
    let projected: ProjectedItem
    let rowID: String
    let actions: SidebarRowActions

    var body: some View {
        let item = projected.item
        let shortID = AgentRowView.displayPaneID(for: item.pane.paneID)
        Button {
            actions.onCommitItem(item, rowID)
        } label: {
            if item.isWorker {
                Label(L10n.s("查看步骤", "Show Steps"), systemImage: "list.bullet")
            } else {
                Label(L10n.s("打开终端", "Open Terminal"), systemImage: "terminal")
            }
        }
        if !item.isWorker {
            Button {
                actions.context.onOpenItemInBackground(item)
            } label: {
                Label(L10n.s("在后台标签页打开", "Open in Background Tab"), systemImage: "plus.rectangle.on.rectangle")
            }
        }
        if item.needsAttention || item.unreadDone {
            Button {
                actions.context.onMarkItemRead(item)
            } label: {
                Label(L10n.s("标为已读 (Space)", "Mark as Read (Space)"), systemImage: "checkmark.circle")
            }
        }
        Button {
            actions.context.onOpenDispatchGraph(item)
        } label: {
            Label(L10n.s("派单关系 (d)", "Dispatch Graph (d)"), systemImage: "point.3.connected.trianglepath.dotted")
        }

        Divider()

        if !item.isWorker {
            Button {
                actions.context.onTogglePinItem(item)
            } label: {
                Label(
                    projected.isPinned ? L10n.s("取消置顶", "Unpin") : L10n.s("置顶", "Pin"),
                    systemImage: projected.isPinned ? "pin.slash" : "pin"
                )
            }
        }
        if item.canPersist {
            Button {
                actions.context.onTogglePersistItem(item)
            } label: {
                Label(
                    item.persisted
                        ? L10n.s("取消持久化", "Disable Persistence")
                        : L10n.s("持久化（重启自动恢复）", "Persist Across Reboot"),
                    systemImage: item.persisted ? "bookmark.slash" : "bookmark.fill"
                )
            }
        }
        if item.canSleep, item.sleep.map({ [.asleep, .failed].contains($0.state) }) ?? true {
            Button {
                actions.context.onSleepItem(item)
            } label: {
                if item.sleep == nil {
                    Label(L10n.s("休眠", "Sleep"), systemImage: "moon")
                } else {
                    Label(L10n.s("唤醒", "Wake Up"), systemImage: "sun.max")
                }
            }
        }
        if !item.isWorker {
            Button {
                actions.context.onRenameItem(item)
            } label: {
                Label(L10n.s("重命名…", "Rename…"), systemImage: "pencil")
            }
        }
        Button {
            actions.context.onCopyItemID(item)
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
            actions.context.onToggleHideItem(item)
        } label: {
            Label(
                projected.isHidden ? L10n.s("取消隐藏", "Unhide") : L10n.s("隐藏", "Hide"),
                systemImage: projected.isHidden ? "eye" : "eye.slash"
            )
        }
        Button(role: .destructive) {
            actions.context.onKillItem(item)
        } label: {
            Label(L10n.s("结束进程…", "Kill Process…"), systemImage: "trash")
        }
    }
}

/// Tells where a row is, and that it has to be in sight once it draws the highlight.
struct RowPlace: ViewModifier {
    nonisolated static let list = "sidebar list"

    private struct Shown: Equatable {
        let isSelected: Bool
        let scrolls: Bool
    }

    let rowID: String
    let navModel: SidebarNavigationModel
    let chromeState: SidebarChromeState

    private var shown: Shown {
        guard navModel.selection(of: rowID).isSelected else { return Shown(isSelected: false, scrolls: false) }
        // While someone works in the terminal, the list stays where it is when a read agent leaves it.
        return Shown(isSelected: true, scrolls: chromeState.focusZone == .sidebar || !navModel.wentOnByItself)
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.list)) } action: { [navModel, rowID] in
                navModel.place(rowID, at: $0)
            }
            .onChange(of: shown, initial: true) { old, new in
                // The same twice: the row was just made.
                if new.isSelected { navModel.show(rowID, scrolls: new.scrolls, isNew: old == new) }
            }
    }
}

/// Draws its content again when the selection comes to this row or leaves it, and on no other move.
struct SelectableRow<Content: View>: View {
    let selection: RowSelection
    let chromeState: SidebarChromeState
    /// The row is raised once the cursor rests there, while the sidebar has the keys.
    @ViewBuilder let content: (_ isSelected: Bool, _ isRaised: Bool) -> Content

    var body: some View {
        let isSelected = selection.isSelected
        content(isSelected, isSelected && selection.isSettled && chromeState.focusZone == .sidebar)
    }
}

/// The line between two rows, not to be seen next to the selected one. It keeps its room, so that no row moves.
struct SidebarRowDivider: View {
    let above: RowSelection
    let below: RowSelection
    let leading: CGFloat
    let palette: NekoxThemePalette

    var body: some View {
        Rectangle()
            .fill(palette.veil(dark: 0.10, light: 0.075))
            .frame(height: 0.5)
            .padding(.leading, leading)
            .padding(.trailing, 8)
            .opacity(above.isSelected || below.isSelected ? 0 : 1)
    }
}
