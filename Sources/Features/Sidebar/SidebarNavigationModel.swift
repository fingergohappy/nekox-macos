import AppKit
import Foundation
import Observation
import QuartzCore

public enum SidebarRow: Identifiable, Equatable, Sendable {
    /// The part of the list a row is in. A window can have a row in more than one.
    public enum Section: Sendable {
        case pinned
        /// What waits, is unread or works. These rows come and go, the ones in the list stay.
        case active
        case list
    }

    case pinnedItem(ProjectedItem)
    case activeItem(ProjectedItem)
    case host(HostGroup)
    case session(SessionGroup)
    case treeItem(ProjectedItem, hostID: String, sessionName: String)
    case statusItem(ProjectedItem)

    public var id: String {
        switch self {
        case let .pinnedItem(p):
            "pin:\(p.id)"
        case let .activeItem(p):
            "active:\(p.id)"
        case let .host(h):
            "host:\(h.id)"
        case let .session(s):
            "session:\(s.id)"
        case let .treeItem(p, _, _):
            "item:\(p.id)"
        case let .statusItem(p):
            "sitem:\(p.id)"
        }
    }

    public var section: Section {
        switch self {
        case .pinnedItem: .pinned
        case .activeItem: .active
        case .host, .session, .treeItem, .statusItem: .list
        }
    }

    public var projectedItem: ProjectedItem? {
        switch self {
        case let .pinnedItem(p),
             let .activeItem(p),
             let .treeItem(p, _, _),
             let .statusItem(p):
            p
        case .host, .session:
            nil
        }
    }

    /// The window behind this row.
    public var agentItem: AgentItem? {
        projectedItem?.item
    }
}

public enum SidebarNavigationCommand: Equatable, Sendable {
    case none
    case preview(AgentItem)
    case commitAndFocus(AgentItem)
    case openInBackground(AgentItem)
    case stateChanged
}

/// Whether one row is the selected one.
@MainActor
@Observable
public final class RowSelection {
    /// The row draws the highlight. On the way to it `SelectionDropView` does, and no row is drawn again.
    public fileprivate(set) var isSelected = false
    /// The cursor has come to rest here.
    public fileprivate(set) var isSettled = false
}

@MainActor
@Observable
public final class SidebarNavigationModel {
    public private(set) var rows: [SidebarRow] = []
    public private(set) var selectedRowID: String? {
        didSet {
            guard selectedRowID != oldValue else { return }
            if rowsAboveGap != nil { rowsAboveGap = nil }
            if !isMoving { clickedRowID = nil }
            shownRowID = nil
            rowToShow = nil
            let isOnItsWay = isMoving && highlightGoes(from: awaitedRowID ?? oldValue, to: selectedRowID)
            if !isOnItsWay { selectionDrop?.finish(fades: false) }
            awaitedRowID = isOnItsWay ? selectedRowID : nil
            if let oldValue, let old = selections[oldValue] {
                if old.isSelected { old.isSelected = false }
                if old.isSettled { old.isSettled = false }
            }
            if !isOnItsWay, let selectedRowID { selections[selectedRowID]?.isSelected = true }
            settleTask?.cancel()
            settleTask = nil
            hasRested = false
            onSelect?(selectedItem?.key)
            guard let id = selectedRowID else { return }
            settleTask = Task { [weak self] in
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled, let self else { return }
                self.hasRested = true
                if self.awaitedRowID != nil {
                    // It settles when the highlight is there.
                    let time = (self.selectionDrop?.motion?.arrival ?? 0) - CACurrentMediaTime()
                    if time > 0 { try? await Task.sleep(for: .seconds(time)) }
                    guard !Task.isCancelled else { return }
                    self.landSelection(arrived: true)
                }
                self.selections[id]?.isSettled = true
                self.settleTask = nil
            }
        }
    }
    /// Gets the agent of the selected row.
    @ObservationIgnored var onSelect: ((String?) -> Void)?
    /// Draws the highlight between two rows.
    @ObservationIgnored weak var selectionDrop: SelectionDropView?
    /// Where every row belongs in the list, as it was last drawn. A header that stays at the top is somewhere else.
    @ObservationIgnored private(set) var places: [String: CGRect] = [:]
    /// The titles above the first row of a section, and where they begin in the list.
    @ObservationIgnored private var sectionTitles: [UUID: (firstRow: String, top: CGFloat)] = [:]
    /// The list has scrolled to this one.
    @ObservationIgnored private var shownRowID: String?
    /// The list has to scroll to this one once it has a place.
    @ObservationIgnored private var rowToShow: String?
    /// How much of the list the headers at the top hide, by session.
    @ObservationIgnored var headerCover: [String: CGFloat] = [:] {
        didSet { selectionDrop?.updateClip() }
    }
    /// The cursor goes from one row to another. Otherwise the list changed, and there is no way to show.
    @ObservationIgnored private var isMoving = false
    @ObservationIgnored private var awaitedRowID: String?
    @ObservationIgnored private var hasRested = false
    /// Longer than the time between two moves while a key is held.
    private static let settleDelay: Duration = .milliseconds(120)
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// A view that reads `selectedRowID` is drawn again on every move. With these it is only the two rows that change.
    @ObservationIgnored private var selections: [String: RowSelection] = [:]
    /// The agent under the cursor left the list of the tab, and the cursor went on to another one that nobody chose.
    /// These rows were above it: the way to the next agent starts from there.
    private var rowsAboveGap: Set<String>?
    /// Whether the cursor went to its row by itself. Nobody has to look there then.
    public var wentOnByItself: Bool { rowsAboveGap != nil }
    /// The row that a click just selected.
    @ObservationIgnored private var clickedRowID: String?
    private var parentKeys: [String: String] = [:]

    public init() {}

    public func selection(of rowID: String) -> RowSelection {
        if let known = selections[rowID] { return known }
        let new = RowSelection()
        // Without the macro's accessor: the view that asks would be drawn again on every move.
        new.isSelected = rowID == _selectedRowID && awaitedRowID != rowID
        new.isSettled = new.isSelected && settleTask == nil
        selections[rowID] = new
        return new
    }

    public var selectedIndex: Int? {
        guard let selectedRowID else { return nil }
        return rows.firstIndex(where: { $0.id == selectedRowID })
    }

    public var selectedRow: SidebarRow? {
        guard let selectedIndex else { return nil }
        return rows[selectedIndex]
    }

    public var selectedItem: AgentItem? {
        selectedRow?.agentItem
    }

    private var selectableIndices: [Int] {
        Array(rows.indices)
    }

    public func sync(with projection: SidebarProjection) {
        sync(with: projection, isOtherTab: false)
    }

    private func sync(with projection: SidebarProjection, isOtherTab: Bool) {
        let previousRows = rows
        let previousIndex = selectedIndex
        let previousKey = selectedItem?.key
        let nextRows = Self.flatten(projection: projection)
        rows = nextRows
        parentKeys = projection.parentKeys
        if selections.count > 2 * nextRows.count + 50 {
            // Views of rows that are still there keep theirs. The last ones can come back before anything was drawn.
            let ids = Set((previousRows + nextRows).map(\.id))
            selections = selections.filter { ids.contains($0.key) }
            places = places.filter { ids.contains($0.key) }
        }

        // It would go on over rows that are somewhere else now.
        if !previousRows.lazy.map(\.id).elementsEqual(nextRows.lazy.map(\.id)) {
            landSelection()
            selectionDrop?.finish(fades: false)
        }

        if let currentID = selectedRowID,
           nextRows.contains(where: { $0.id == currentID })
        {
            return
        }
        guard !nextRows.isEmpty else {
            selectedRowID = nil
            return
        }
        // A tab with a list of its own. An agent leaves it once it is read or stops, and the next one takes its place.
        let isOwnList = nextRows[0].section == .active
        if isOwnList, !isOtherTab, let previousIndex, previousRows[previousIndex].section == .active {
            let above = rowsAboveGap ?? Set(previousRows[..<previousIndex].map(\.id))
            let ids = Set(nextRows.map(\.id))
            let next = previousRows[previousIndex...].first { ids.contains($0.id) }
                ?? previousRows[..<previousIndex].last { ids.contains($0.id) }
            selectedRowID = next?.id ?? nextRows[0].id
            rowsAboveGap = above
            return
        }
        // Folded or moved to another section: stay with it, or with what it is folded into.
        if let previousKey, let row = closest(to: previousKey, { row(forKey: $0) ?? foldedGroupRow(forKey: $0) }) {
            selectedRowID = row.id
            return
        }
        if let previousIndex, !isOtherTab {
            selectedRowID = nextRows[min(previousIndex, nextRows.count - 1)].id
        } else {
            selectedRowID = nextRows[0].id
            if isOwnList { rowsAboveGap = [] }
        }
    }

    /// Highlights the row matching `itemKey` without triggering preview.
    /// Keeps the current row if it already targets `key` (so activating a `PINNED` row never jumps to the tree).
    @discardableResult
    public func selectItem(key: String) -> Bool {
        if selectedItem?.key == key {
            settleOnSelection()
            return false
        }
        let section = selectedRow?.section ?? .list
        let sectionMatch: SidebarRow? = section == .list
            ? nil
            : rows.first(where: { $0.section == section && $0.agentItem?.key == key })
        let match = sectionMatch
            ?? rows.first(where: { row in
                if case let .treeItem(p, _, _) = row {
                    return p.item.key == key
                }
                return false
            })
            ?? closest(to: key, row)
        guard let match, selectedRowID != match.id else { return false }
        selectedRowID = match.id
        return true
    }

    public static func flatten(projection: SidebarProjection) -> [SidebarRow] {
        var result: [SidebarRow] = []
        for p in projection.pinnedItems {
            result.append(.pinnedItem(p))
        }
        for p in projection.activeItems {
            result.append(.activeItem(p))
        }
        if !projection.statusGroups.isEmpty {
            for group in projection.statusGroups {
                for p in group.items {
                    result.append(.statusItem(p))
                }
            }
            return result
        }
        for host in projection.hostGroups {
            result.append(.host(host))
            guard !host.isCollapsed else { continue }
            for session in host.sessions {
                result.append(.session(session))
                guard !session.isCollapsed else { continue }
                for p in session.items {
                    result.append(.treeItem(p, hostID: host.id, sessionName: session.name))
                }
            }
        }
        return result
    }

    // MARK: - Cursor Movement

    /// The user is at the selected row now, so the next agent is the one next to it, not that one itself.
    public func settleOnSelection() {
        if rowsAboveGap != nil { rowsAboveGap = nil }
    }

    /// Whether the list has to stay where it is, as a click selected this row. Scrolling would take the row from under
    /// the pointer before a second click. Tells it only once: later the row can get out of sight like any other.
    func takeClick(on rowID: String) -> Bool {
        guard clickedRowID == rowID else { return false }
        clickedRowID = nil
        return true
    }

    private func move(to rowID: String, clicked: Bool = false) {
        isMoving = true
        clickedRowID = clicked ? rowID : nil
        selectedRowID = rowID
        isMoving = false
    }

    private func highlightGoes(from old: String?, to new: String?) -> Bool {
        guard let selectionDrop, let old, let new, let start = places[old], let goal = places[new] else { return false }
        guard selectionDrop.move(from: start, to: goal, scrollingAbove: clickedRowID == new ? nil : roomAbove(new)) else { return false }
        clickedRowID = nil
        shownRowID = new
        return true
    }

    /// What has to stay in sight above a row. Headers that stay at the top cover some of it.
    private func roomAbove(_ rowID: String) -> CGFloat {
        let room = rowID.hasPrefix("item:") ? StickyHeaderMetrics.coveredHeight + 4 : 20
        guard let top = places[rowID]?.minY else { return room }
        if rows.first?.id == rowID { return max(room, top) }
        guard let title = sectionTitles.values.first(where: { $0.firstRow == rowID }) else { return room }
        return max(room, top - title.top)
    }

    /// The title of a section was drawn there. Nil when it is gone.
    func placeTitle(_ id: UUID, above firstRow: String, at top: CGFloat?) {
        sectionTitles[id] = top.map { (firstRow, $0) }
    }

    /// The row was drawn there.
    func place(_ rowID: String, at rect: CGRect) {
        places[rowID] = rect
        // The list changed below the highlight.
        if awaitedRowID == rowID, selectionDrop?.follow(to: rect) != true { landSelection() }
        // The title above it can get its place after it.
        if rowToShow == rowID { DispatchQueue.main.async { [weak self] in self?.scroll(to: rowID) } }
    }

    /// The row draws the highlight now. The list goes to it unless it is there already.
    func show(_ rowID: String, scrolls: Bool, isNew: Bool = false) {
        guard rowID == _selectedRowID, isNew || shownRowID != rowID else { return }
        if takeClick(on: rowID) {
            shownRowID = rowID
        } else if scrolls {
            rowToShow = rowID
            // Rows that came with it have their places then.
            DispatchQueue.main.async { [weak self] in self?.scroll(to: rowID) }
        }
    }

    private func scroll(to rowID: String) {
        guard rowToShow == rowID, let rect = places[rowID], let selectionDrop else { return }
        rowToShow = nil
        shownRowID = rowID
        selectionDrop.scroll(to: rect, above: roomAbove(rowID))
    }

    /// The highlight is there, or it goes no further. From now on the row draws it.
    func landSelection(arrived: Bool = false) {
        guard let rowID = awaitedRowID else { return }
        awaitedRowID = nil
        // Anywhere else it would fade over what is there now.
        selectionDrop?.finish(fades: arrived && hasRested)
        guard let selection = selections[rowID] else { return }
        selection.isSelected = true
        if hasRested {
            selection.isSettled = true
            settleTask?.cancel()
            settleTask = nil
        }
    }

    @discardableResult
    public func selectRow(id: String, clicked: Bool = false) -> SidebarNavigationCommand {
        guard let row = rows.first(where: { $0.id == id }) else { return .none }
        if selectedRowID != row.id {
            move(to: row.id, clicked: clicked)
        }
        settleOnSelection()
        if let item = row.agentItem {
            return .preview(item)
        }
        return .stateChanged
    }

    @discardableResult
    public func moveDown() -> SidebarNavigationCommand {
        let valid = selectableIndices
        guard !valid.isEmpty else { return .none }
        let current = selectedIndex ?? -1
        guard let nextIdx = valid.first(where: { $0 > current }) else { return .none }
        return moveToIndex(nextIdx)
    }

    @discardableResult
    public func moveUp() -> SidebarNavigationCommand {
        let valid = selectableIndices
        guard !valid.isEmpty else { return .none }
        let current = selectedIndex ?? rows.count
        guard let prevIdx = valid.last(where: { $0 < current }) else { return .none }
        return moveToIndex(prevIdx)
    }

    /// Goes to the next or previous window, past hosts and sessions.
    /// A pinned window has a second row further down. That one is not a stop.
    @discardableResult
    public func moveToAgent(forward: Bool) -> SidebarNavigationCommand {
        var current = selectedIndex ?? (forward ? -1 : rows.count)
        var currentKey = selectedItem?.key
        if let rowsAboveGap {
            let below = rows.lastIndex { rowsAboveGap.contains($0.id) }.map { $0 + 1 } ?? 0
            current = forward ? below - 1 : below
            // The cursor went to that one by itself, but the user did not see it yet.
            currentKey = nil
        }
        var seen: Set<String> = []
        let candidates = rows.indices.filter { index in
            // The next agent is one to work with. A worker has no terminal.
            guard let item = rows[index].agentItem, !item.isWorker else { return false }
            guard seen.insert(item.key).inserted, item.key != currentKey else { return false }
            return forward ? index > current : index < current
        }
        guard let index = forward ? candidates.first : candidates.last else { return .none }
        settleOnSelection()
        if index == selectedIndex, let item = selectedItem { return .preview(item) }
        return moveToIndex(index)
    }

    /// Goes to the row next to the selected one in the list of the tab, which the agent `key` leaves now that it is read.
    @discardableResult
    public func moveOffReadItem(key: String) -> SidebarNavigationCommand {
        guard let index = selectedIndex, case let .activeItem(p) = rows[index], p.item.key == key, p.isUnread,
              let next = [index + 1, index - 1].first(where: { rows.indices.contains($0) && rows[$0].section == .active })
        else { return .none }
        return moveToIndex(next)
    }

    @discardableResult
    public func jumpTop() -> SidebarNavigationCommand {
        guard let first = selectableIndices.first else { return .none }
        return moveToIndex(first)
    }

    @discardableResult
    public func jumpBottom() -> SidebarNavigationCommand {
        guard let last = selectableIndices.last else { return .none }
        return moveToIndex(last)
    }

    // MARK: - Open / Commit / Expand / Collapse

    @discardableResult
    public func handleEnter(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let row = selectedRow else { return .none }
        switch row {
        case let .pinnedItem(p),
             let .activeItem(p),
             let .treeItem(p, _, _),
             let .statusItem(p):
            return .commitAndFocus(p.item)
        case let .host(host):
            _ = try? appState.toggleHostCollapsed(hostID: host.id, persist: persist)
            sync(with: appState.projection)
            selectedRowID = row.id
            return .stateChanged
        case let .session(session):
            _ = try? appState.toggleSessionCollapsed(hostSession: session.id, persist: persist)
            sync(with: appState.projection)
            selectedRowID = row.id
            return .stateChanged
        }
    }

    /// `l` commits and focuses items, and never folds/toggles host or session nodes.
    @discardableResult
    public func handleCommitL() -> SidebarNavigationCommand {
        guard let item = selectedItem else { return .none }
        return .commitAndFocus(item)
    }

    /// `t` opens the selected item in a background committed tab, leaving focus in the sidebar.
    @discardableResult
    public func handleOpenBackground() -> SidebarNavigationCommand {
        guard let item = selectedItem else { return .none }
        return .openInBackground(item)
    }

    @discardableResult
    public func handleRightArrow(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let row = selectedRow else { return .none }
        switch row {
        case let .pinnedItem(p),
             let .activeItem(p),
             let .treeItem(p, _, _),
             let .statusItem(p):
            return .commitAndFocus(p.item)
        case let .host(host):
            if host.isCollapsed {
                appState.hiddenStore.setHostCollapsed(host.id, collapsed: false)
                if persist { try? appState.hiddenStore.save() }
                sync(with: appState.projection)
                selectedRowID = row.id
                return .stateChanged
            }
            if let firstSession = host.sessions.first {
                let targetID = "session:\(firstSession.id)"
                return selectRow(id: targetID)
            }
            return .none
        case let .session(session):
            if session.isCollapsed {
                appState.hiddenStore.setSessionCollapsed(session.id, collapsed: false)
                if persist { try? appState.hiddenStore.save() }
                sync(with: appState.projection)
                selectedRowID = row.id
                return .stateChanged
            }
            if let firstItem = session.items.first {
                return selectRow(id: "item:\(firstItem.id)")
            }
            return .none
        }
    }

    /// `c`: lists the selected agent's children below it, or folds them. On a child it folds its parent.
    @discardableResult
    public func handleToggleChildren(appState: AppState, key: String? = nil) -> SidebarNavigationCommand {
        let selected = selectedRow
        // Nothing is listed below the rows of a tab without the tree, so the change would be somewhere out of sight.
        if key == nil, selected?.section == .active { return .none }
        let row = key == nil ? selected?.projectedItem : nil
        guard var target = key ?? row?.item.key else { return .none }
        if !appState.toggleChildren(of: target) {
            guard let parent = row?.listedUnder, appState.toggleChildren(of: parent) else { return .none }
            target = parent
        }
        sync(with: appState.projection)
        // The selected child is gone, so go to the row it was under, not to that agent's row in another section.
        if let selected, !rows.contains(where: { $0.id == selected.id }) {
            let parent = rows.first { $0.section == selected.section && $0.agentItem?.key == target }
            if let parent { selectedRowID = parent.id } else { selectItem(key: target) }
        }
        return .stateChanged
    }

    /// `Space` / `z`: folds or lists the children of an agent, else its session; toggles host/session directly.
    @discardableResult
    public func handleToggleCollapse(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let row = selectedRow else { return .none }
        // An agent with children, or one of them, folds those first.
        if row.projectedItem != nil, handleToggleChildren(appState: appState) != .none { return .stateChanged }
        switch row {
        case .treeItem:
            return foldSessionOfSelection(appState: appState, persist: persist)
        case let .host(host):
            _ = try? appState.toggleHostCollapsed(hostID: host.id, persist: persist)
            sync(with: appState.projection)
            selectedRowID = row.id
            return .stateChanged
        case let .session(session):
            _ = try? appState.toggleSessionCollapsed(hostSession: session.id, persist: persist)
            sync(with: appState.projection)
            selectedRowID = row.id
            return .stateChanged
        case .pinnedItem, .activeItem, .statusItem:
            return .none
        }
    }

    private func foldSessionOfSelection(appState: AppState, persist: Bool) -> SidebarNavigationCommand {
        // The row knows its exact ID. An Axon and a tmux session can have the same name.
        let above = rows.prefix(selectedIndex ?? 0).last {
            if case .session = $0 { return true }
            return false
        }
        guard case let .session(session)? = above else { return .none }
        appState.hiddenStore.setSessionCollapsed(session.id, collapsed: true)
        if persist { try? appState.hiddenStore.save() }
        sync(with: appState.projection)
        selectedRowID = "session:\(session.id)"
        return .stateChanged
    }

    /// `←`: on tree item folds parent session; on expanded session folds it;
    /// on collapsed session jumps to parent host; on expanded host folds it.
    @discardableResult
    public func handleLeftArrow(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let row = selectedRow else { return .none }
        switch row {
        case .treeItem:
            return foldSessionOfSelection(appState: appState, persist: persist)
        case let .session(session):
            if !session.isCollapsed {
                appState.hiddenStore.setSessionCollapsed(session.id, collapsed: true)
                if persist { try? appState.hiddenStore.save() }
                sync(with: appState.projection)
                selectedRowID = row.id
                return .stateChanged
            }
            let hostRowID = "host:\(session.hostID)"
            if rows.contains(where: { $0.id == hostRowID }) {
                selectedRowID = hostRowID
                return .stateChanged
            }
            return .none
        case let .host(host):
            if !host.isCollapsed {
                appState.hiddenStore.setHostCollapsed(host.id, collapsed: true)
                if persist { try? appState.hiddenStore.save() }
                sync(with: appState.projection)
                selectedRowID = row.id
                return .stateChanged
            }
            return .none
        case .pinnedItem, .activeItem, .statusItem:
            return .none
        }
    }

    @discardableResult
    public func handleToggleCollapseAll(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        if appState.hiddenStore.hasAnyCollapsed {
            appState.hiddenStore.expandAll()
        } else {
            let allHostSessions = appState.projection.hostGroups.flatMap { host in
                host.sessions.map(\.id)
            }
            appState.hiddenStore.collapseAllSessions(allHostSessions)
        }
        if persist { try? appState.hiddenStore.save() }
        sync(with: appState.projection)
        return .stateChanged
    }

    // MARK: - Quick Jump & Mutations

    /// `Tab`: opens the next `waiting` or `unread` item across pinned, active, and collapsed groups, and goes to its terminal.
    @discardableResult
    public func handleJumpNextAttention(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        let projection = appState.projection
        var candidates: [(rowID: String, item: AgentItem, expandHostID: String?, expandSessionID: String?)] = []
        var seenKeys = Set<String>()

        for p in projection.pinnedItems where p.item.state == .waiting || p.item.unreadDone || p.item.state == .done {
            if seenKeys.insert(p.item.key).inserted {
                candidates.append(("pin:\(p.id)", p.item, nil, nil))
            }
        }
        for p in projection.todoItems where seenKeys.insert(p.item.key).inserted {
            candidates.append(("active:\(p.id)", p.item, nil, nil))
        }
        let firstListed = candidates.count
        if !projection.statusGroups.isEmpty {
            for group in projection.statusGroups {
                for p in group.items where p.item.state == .waiting || p.item.unreadDone || p.item.state == .done {
                    if seenKeys.insert(p.item.key).inserted {
                        candidates.append(("sitem:\(p.id)", p.item, nil, nil))
                    }
                }
            }
        } else {
            for host in projection.hostGroups {
                for session in host.sessions {
                    for p in session.items where p.item.state == .waiting || p.item.unreadDone || p.item.state == .done {
                        if seenKeys.insert(p.item.key).inserted {
                            candidates.append((
                                "item:\(p.id)",
                                p.item,
                                host.isCollapsed ? host.id : nil,
                                session.isCollapsed ? session.id : nil
                            ))
                        }
                    }
                }
            }
        }

        // Who waits comes first, wherever it is in the tree.
        let listed = candidates[firstListed...]
        candidates.replaceSubrange(firstListed..., with: listed.filter { $0.item.state == .waiting } + listed.filter { $0.item.state != .waiting })

        // Folded below the agent they work for.
        let foldedKeys = Set(projection.unreadItems.map(\.item.key)).subtracting(seenKeys)
        for p in projection.unreadItems where foldedKeys.contains(p.item.key) {
            candidates.append(("item:\(p.id)", p.item, nil, nil))
        }

        guard !candidates.isEmpty else { return .none }

        let targetIdx: Int
        if let currentID = selectedRowID,
           let existingIdx = candidates.firstIndex(where: { $0.rowID == currentID })
        {
            targetIdx = (existingIdx + 1) % candidates.count
        } else if let currentKey = selectedItem?.key,
                  let existingIdx = candidates.firstIndex(where: { $0.item.key == currentKey })
        {
            targetIdx = (existingIdx + 1) % candidates.count
        } else if let existingIdx = candidates.firstIndex(where: { $0.item.key == appState.selectedKey }) {
            // The tab doesn't list the last one it went to.
            targetIdx = (existingIdx + 1) % candidates.count
        } else {
            targetIdx = 0
        }

        let target = candidates[targetIdx]
        if foldedKeys.contains(target.item.key) {
            selectItem(key: target.item.key, appState: appState, persist: persist)
            return .commitAndFocus(target.item)
        }
        var expanded = false
        if let hostID = target.expandHostID {
            appState.hiddenStore.setHostCollapsed(hostID, collapsed: false)
            expanded = true
        }
        if let sessionID = target.expandSessionID {
            appState.hiddenStore.setSessionCollapsed(sessionID, collapsed: false)
            expanded = true
        }
        if expanded {
            if persist { try? appState.hiddenStore.save() }
            sync(with: appState.projection)
        }
        if rows.contains(where: { $0.id == target.rowID }) { selectedRowID = target.rowID }
        return .commitAndFocus(target.item)
    }

    /// `1..9`: directly selects the Nth visible item row (0-based index) and commits/focuses it.
    @discardableResult
    public func handleDirectSelect(index: Int) -> SidebarNavigationCommand {
        guard index >= 0 else { return .none }
        let itemRows = rows.filter { $0.agentItem != nil }
        guard index < itemRows.count else { return .none }
        let target = itemRows[index]
        selectedRowID = target.id
        guard let item = target.agentItem else { return .none }
        return .commitAndFocus(item)
    }

    @discardableResult
    public func handleTogglePin(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let item = selectedItem, !item.isWorker else { return .none }
        let key = item.key
        _ = try? appState.togglePinned(key: key, persist: persist)
        sync(with: appState.projection)
        if let pinnedRow = rows.first(where: {
            if case let .pinnedItem(p) = $0 { return p.item.key == key }
            return false
        }) {
            selectedRowID = pinnedRow.id
        } else if let anyRow = closest(to: key, row) {
            selectedRowID = anyRow.id
        }
        return .stateChanged
    }

    // MARK: - Hide / Undo / Peek Hidden

    @discardableResult
    public func handleHideOrUnhide(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let row = selectedRow else { return .none }
        if appState.peekHidden {
            switch row {
            case let .pinnedItem(p),
                 let .activeItem(p),
                 let .treeItem(p, _, _),
                 let .statusItem(p):
                guard let rule = appState.hiddenStore.matchingRule(for: p.item) else {
                    return .none
                }
                _ = try? appState.removeHiddenRule(rule, persist: persist)
            case let .session(session):
                if appState.hiddenStore.isSessionHidden(session.hostSessionKey) {
                    _ = try? appState.removeHiddenRule(HiddenRule(kind: .session, value: session.hostSessionKey), persist: persist)
                } else if appState.hiddenStore.isHostHidden(session.hostID) {
                    _ = try? appState.removeHiddenRule(HiddenRule(kind: .host, value: session.hostID), persist: persist)
                } else {
                    return .none
                }
            case let .host(host):
                guard appState.hiddenStore.isHostHidden(host.id) else {
                    return .none
                }
                _ = try? appState.removeHiddenRule(HiddenRule(kind: .host, value: host.id), persist: persist)
            }
            sync(with: appState.projection)
            return .stateChanged
        } else {
            switch row {
            case let .pinnedItem(p),
                 let .activeItem(p),
                 let .treeItem(p, _, _),
                 let .statusItem(p):
                _ = try? appState.hidePane(key: p.item.key, persist: persist)
            case let .session(session):
                _ = try? appState.hideSession(hostSession: session.hostSessionKey, persist: persist)
            case let .host(host):
                _ = try? appState.hideHost(hostID: host.id, persist: persist)
            }
            sync(with: appState.projection)
            return .stateChanged
        }
    }

    @discardableResult
    public func handleUndoHide(appState: AppState, persist: Bool = true) -> SidebarNavigationCommand {
        guard let restored = try? appState.undoHide(persist: persist) else {
            return .none
        }
        sync(with: appState.projection)
        switch restored.kind {
        case .pane:
            if let match = closest(to: restored.value, row) {
                selectedRowID = match.id
            }
        case .session:
            if let match = rows.first(where: { $0.id == "session:\(restored.value)" }) {
                selectedRowID = match.id
            }
        case .host:
            if let match = rows.first(where: { $0.id == "host:\(restored.value)" }) {
                selectedRowID = match.id
            }
        case .provider:
            break
        }
        return .stateChanged
    }

    @discardableResult
    public func handleTogglePeekHidden(appState: AppState) -> SidebarNavigationCommand {
        appState.peekHidden.toggle()
        sync(with: appState.projection)
        if appState.peekHidden {
            if let firstHiddenItem = rows.first(where: { $0.projectedItem?.isHidden == true }),
               let item = firstHiddenItem.agentItem
            {
                selectedRowID = firstHiddenItem.id
                return .preview(item)
            }
            if let firstHiddenGroup = rows.first(where: { row in
                switch row {
                case let .session(s): return s.isHidden
                case let .host(h): return h.isHidden
                default: return false
                }
            }) {
                selectedRowID = firstHiddenGroup.id
                return .stateChanged
            }
        }
        return .stateChanged
    }

    /// Selects an item by key (auto-expanding any collapsed host/session and the agents it works for if needed).
    @discardableResult
    public func selectItem(key: String, appState: AppState, persist: Bool = false) -> AgentItem? {
        let projection = appState.projection
        guard let found = projection.allItems.first(where: { $0.key == key }) else {
            return nil
        }
        // A finished worker has no row, so it is the agent it worked for that gets the cursor.
        if projection.finishedWorkerKeys.contains(key) {
            if let parent = projection.parentKeys[key] { selectItem(key: parent, appState: appState, persist: persist) }
            return found
        }
        sync(with: projection)
        // Its row is in the session of the top agent it works for.
        var home = found
        if row(forKey: key) == nil, appState.expandParents(of: key, persist: persist) {
            sync(with: appState.projection)
        }
        var seen: Set<String> = [key]
        while let up = parentKeys[home.key], seen.insert(up).inserted,
              let parent = appState.projection.allItems.first(where: { $0.key == up })
        {
            home = parent
        }
        // Its own session comes second: it is there when none of those agents has a row.
        for item in [home, found] where row(forKey: key) == nil {
            let hostID = appState.canonicalHostID(for: item.pane.hostID)
            let sessionID = item.isAxonBacked
                ? "\(hostID):axon:\(item.pane.session)"
                : "\(hostID):\(item.pane.session)"
            guard appState.hiddenStore.isHostCollapsed(hostID) || appState.hiddenStore.isSessionCollapsed(sessionID) else { continue }
            appState.hiddenStore.setHostCollapsed(hostID, collapsed: false)
            appState.hiddenStore.setSessionCollapsed(sessionID, collapsed: false)
            if persist { try? appState.hiddenStore.save() }
            sync(with: appState.projection)
        }
        if selectedItem?.key != key, let row = closest(to: key, row) {
            selectedRowID = row.id
        }
        return found
    }

    // MARK: - Filters & Grouping

    @discardableResult
    public func applyFilter(_ filter: SidebarFilter, appState: AppState) -> SidebarNavigationCommand {
        let isOtherTab = appState.filter != filter
        appState.filter = filter
        sync(with: appState.projection, isOtherTab: isOtherTab)
        return .stateChanged
    }

    @discardableResult
    public func toggleBareShells(appState: AppState) -> SidebarNavigationCommand {
        appState.showBareShells.toggle()
        sync(with: appState.projection)
        return .stateChanged
    }

    @discardableResult
    public func cycleHostFilter(appState: AppState) -> SidebarNavigationCommand {
        appState.cycleHostFilter()
        sync(with: appState.projection)
        return .stateChanged
    }

    @discardableResult
    public func toggleGrouping(appState: AppState) -> SidebarNavigationCommand {
        appState.groupingMode = (appState.groupingMode == .byHost) ? .byStatus : .byHost
        sync(with: appState.projection)
        return .stateChanged
    }

    // MARK: - Private

    private func row(forKey key: String) -> SidebarRow? {
        rows.first { $0.agentItem?.key == key }
    }

    /// The collapsed session or host the window is in.
    private func foldedGroupRow(forKey key: String) -> SidebarRow? {
        rows.first { row in
            switch row {
            case let .host(host): host.isCollapsed && host.sessions.contains { $0.items.contains { $0.id == key } }
            case let .session(session): session.isCollapsed && session.items.contains { $0.id == key }
            default: false
            }
        }
    }

    /// What `find` has for the window, or else for the closest agent it works for.
    private func closest(to key: String, _ find: (String) -> SidebarRow?) -> SidebarRow? {
        var current = key
        var seen: Set<String> = []
        while seen.insert(current).inserted {
            if let row = find(current) { return row }
            guard let up = parentKeys[current] else { return nil }
            current = up
        }
        return nil
    }

    private func moveToIndex(_ index: Int) -> SidebarNavigationCommand {
        guard index >= 0, index < rows.count else { return .none }
        let target = rows[index]
        guard target.id != selectedRowID else { return .none }
        move(to: target.id)
        if let item = target.agentItem {
            return .preview(item)
        }
        return .stateChanged
    }
}
