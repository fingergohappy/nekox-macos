import AppKit
@testable import Nekox
import Observation
import os
import XCTest

/// Nothing is made or drawn again while everything is as it was.
@MainActor
final class SteadyListTests: XCTestCase {
    private let hosts = [HostConfig(id: "mac", label: "mac", local: true), HostConfig(id: "far", label: "far")]

    private func item(_ key: String, _ state: AgentState = .idle, provider: AgentProvider = .claude, session: String = "work", parent: String? = nil) -> AgentItem {
        let parts = key.split(separator: ":").map(String.init)
        return AgentItem(
            key: key, pane: PaneInfo(hostID: parts[0], hostLabel: parts[0], paneID: parts[1], session: session, backendKind: .native, doneRev: 1),
            provider: provider, state: state, displayName: parts[1], parentPaneKey: parent
        )
    }

    private func list(_ items: [AgentItem], offline: Set<String> = []) -> [HostSnapshot] {
        hosts.map { host in HostSnapshot(host: host, online: !offline.contains(host.id), items: items.filter { $0.pane.hostID == host.id }) }
    }

    private func makeState() -> AppState {
        let state = AppState(config: NekoxConfig(hosts: hosts, showBareShells: true), hiddenStore: HiddenStore(fileURL: nil))
        state.pauseDelay = .milliseconds(200)
        return state
    }

    // MARK: Snapshots

    func testTheSameSnapshotsAreToldOnce() async {
        let state = makeState()
        var updates = 0
        state.onSnapshotsUpdated = { _ in updates += 1 }
        let first = list([item("mac:p-1", .running), item("far:p-1")])
        state.applyAxonUpdate(snapshots: first, windows: [:])
        XCTAssertEqual(updates, 1)
        let seen = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = (state.snapshots, state.axonSnapshots, state.tmuxSnapshots, state.childHistory, state.agentTimes) } onChange: { seen.withLock { $0 += 1 } }
        for _ in 0 ..< 5 {
            // As every round of polling makes them anew.
            state.applyAxonUpdate(snapshots: list([item("mac:p-1", .running), item("far:p-1")]), windows: [:])
            state.applyTmuxSnapshotsForTesting([])
        }
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(seen.withLock { $0 }, 0, "nothing is drawn again")

        // Every kind of change counts.
        var changed = item("mac:p-1", .running)
        changed.summary = "reads"
        state.applyAxonUpdate(snapshots: list([changed, item("far:p-1")]), windows: [:])
        XCTAssertEqual(updates, 2)
        state.applyAxonUpdate(snapshots: list([changed, item("far:p-1")], offline: ["far"]), windows: [:])
        XCTAssertEqual(updates, 3)
        let window = AxonWindowSummary(
            hostId: "mac", sessionId: "s", windowId: "w", windowIndex: 0, windowName: "w",
            splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"), activePaneId: "p-1"
        )
        state.applyAxonUpdate(snapshots: list([changed, item("far:p-1")], offline: ["far"]), windows: ["mac:w": window])
        XCTAssertEqual(updates, 4, "a layout is not in the snapshots")
        // Whoever asks gets an answer.
        await state.refreshNow()
        XCTAssertEqual(updates, 5)
    }

    // MARK: The lists of the sidebar

    /// After everything that can change them, the kept lists are the ones that would be made now.
    func testTheListsAreMadeOncePerChange() async throws {
        let state = makeState()
        func check(_ what: String, atMost: Int = 2, _ change: () async throws -> Void) async rethrows {
            _ = (state.projection, state.tabItems)
            let before = state.listsCount
            try await change()
            for _ in 0 ..< 10 { _ = (state.projection, state.tabItems) }
            XCTAssertLessThanOrEqual(state.listsCount - before, atMost, what)
            XCTAssertEqual(state.projection, state.freshProjection, what)
            XCTAssertEqual(state.tabItems.todo, state.freshTabItems.todo, what)
            XCTAssertEqual(state.tabItems.working, state.freshTabItems.working, what)
        }
        var waiting = item("far:p-1", .waiting)
        waiting.summary = "may I?"
        let all = [item("mac:p-1", .running), item("mac:p-2", .done, parent: "mac:p-1"), waiting, item("far:p-2", provider: .shell, session: "b")]
        await check("agents", atMost: 1) { state.applyAxonUpdate(snapshots: list(all), windows: [:]) }
        XCTAssertEqual(state.projection.allItems.count, 4)
        await check("nothing", atMost: 0) { state.applyAxonUpdate(snapshots: list(all), windows: [:]) }
        await check("another tab", atMost: 1) { state.filter = .todo }
        XCTAssertEqual(state.projection.visibleItems, state.tabItems.todo)
        await check("the third one", atMost: 1) { state.filter = .working }
        await check("a list by state") { (state.filter, state.groupingMode) = (.all, .byStatus) }
        await check("the tree", atMost: 1) { state.groupingMode = .byHost }
        await check("a search") { state.searchQuery = "p-1" }
        await check("more of it", atMost: 1) { state.searchQuery = "p-2" }
        await check("no search", atMost: 1) { state.searchQuery = "" }
        await check("a host") { state.hostFilter = "far" }
        await check("all hosts") { state.hostFilter = "" }
        await check("no shells") { state.showBareShells = false }
        await check("all of Axon") { state.backendFilter = .axon }
        await check("everything") { (state.backendFilter, state.showBareShells) = (.all, true) }
        await check("children") { state.showChildAgents.toggle() }
        await check("folded children") { state.showChildAgents.toggle() }
        await check("one that is unfolded") { state.toggleChildren(of: "mac:p-1") }
        await check("a hidden one") { state.hiddenStore.addRule(.pane, value: "mac:p-1") }
        await check("hidden ones") { state.peekHidden = true }
        await check("without them") { state.peekHidden = false }
        await check("a closed host") { _ = try? state.toggleHostCollapsed(hostID: "far", persist: false) }
        await check("a worker") { state.applyAxonWorkers([AxonWorker(workerKey: "mac:w-1", name: "review", parentPaneKey: "mac:p-1")]) }
        XCTAssertTrue(state.projection.allItems.contains { $0.key == "mac:w-1" })
        await check("one that is read") { await state.markRead(key: "mac:p-2") }
        state.groupingMode = .byStatus
        await check("one that is opened") { _ = state.noteOpened("far:p-1", inPassing: false) }
        await check("the next one") { _ = state.noteOpened("mac:p-2", inPassing: false) }
        state.groupingMode = .byHost
        let tmux = AgentItem(key: "far:%1", pane: PaneInfo(hostID: "far", hostLabel: "far", paneID: "%1", session: "t"), provider: .claude, state: .idle, displayName: "old")
        await check("tmux") { state.applyTmuxSnapshotsForTesting([HostSnapshot(host: self.hosts[1], online: true, items: [tmux])]) }
        await check("a name from the phone") { state.updateSiliGoMatches(["far:%1": SiliGoMatchedSession(sessionID: "x", shortTitle: "phone", attached: true)]) }
        XCTAssertTrue(state.projection.allItems.contains { $0.displayName == "phone" })
        await check("the settings") { state.config.hosts.swapAt(0, 1) }
        await check("a pause") { state.applyAxonUpdate(snapshots: list([item("mac:p-1")]), windows: [:]) }
        XCTAssertEqual(state.tabItems.working.count, state.freshTabItems.working.count)
        try? await Task.sleep(for: .milliseconds(400))
        await check("the end of the pause", atMost: 1) {}
        XCTAssertEqual(state.tabItems.working, [])
    }

    /// A view that got lists which were there already is told of the next change too.
    func testWhoeverReadsKeptListsHearsOfAChange() {
        let state = makeState()
        state.applyAxonUpdate(snapshots: list([item("mac:p-1", .running)]), windows: [:])
        _ = (state.projection, state.tabItems)
        for round in 1 ... 3 {
            let told = OSAllocatedUnfairLock(initialState: [false, false])
            withObservationTracking { _ = state.projection } onChange: { told.withLock { $0[0] = true } }
            withObservationTracking { _ = state.tabItems } onChange: { told.withLock { $0[1] = true } }
            XCTAssertEqual(told.withLock { $0 }, [false, false])
            state.applyAxonUpdate(snapshots: list([item("mac:p-1", round.isMultiple(of: 2) ? .running : .waiting)]), windows: [:])
            XCTAssertEqual(told.withLock { $0 }, [true, true], "round \(round)")
        }
    }

    // MARK: The cursor

    func testTheCursorWalksPastTitles() throws {
        let state = makeState()
        let items = (0 ..< 300).map { item("mac:p-\(1000 + $0)", session: "s-\(100 + $0 / 3)") }
        state.applyAxonUpdate(snapshots: list(items), windows: [:])
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        nav.jumpTop()
        var targets: [String?] = []
        nav.onSelect = { targets.append($0) }
        var rows = [nav.selectedRowID]
        while true {
            let command = nav.moveDown()
            if command == .none { break }
            rows.append(nav.selectedRowID)
            let row = try XCTUnwrap(nav.selectedRow)
            XCTAssertEqual(command, row.agentItem.map { .preview($0) } ?? .selected)
        }
        XCTAssertEqual(rows, nav.rows.map(\.id))
        XCTAssertEqual(targets, nav.rows.dropFirst().map { $0.agentItem?.key }, "each step tells of its own row")
        XCTAssertEqual(nav.selectedIndex, nav.rows.count - 1)
        for row in nav.rows.dropLast().reversed() {
            XCTAssertNotEqual(nav.moveUp(), .none)
            XCTAssertEqual(nav.selectedRowID, row.id)
        }
        XCTAssertEqual(nav.moveUp(), .none)

        // The rows below the first ones move up.
        nav.selectRow(id: "item:mac:p-1201")
        state.applyAxonUpdate(snapshots: list(Array(items.dropFirst(30))), windows: [:])
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.selectedItem?.key, "mac:p-1201")
        XCTAssertEqual(nav.selectedIndex, nav.rows.firstIndex { $0.id == "item:mac:p-1201" })
        nav.moveDown()
        XCTAssertEqual(nav.selectedItem?.key, "mac:p-1202")

        let isTold = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = nav.rows } onChange: { isTold.withLock { $0 = true } }
        nav.sync(with: state.projection)
        XCTAssertFalse(isTold.withLock { $0 }, "the same rows")
    }

    // MARK: Colours

    func testAPaletteIsMadeOnce() {
        let registry = ThemeRegistry(themeName: "auto:solarized", systemIsDark: false)
        func check(_ made: Int, _ what: String) {
            for _ in 0 ..< 20 { _ = registry.activePalette }
            XCTAssertEqual(registry.palettesMade, made, what)
            XCTAssertEqual(
                registry.activePalette,
                ThemeRegistry.palette(for: registry.selection, systemIsDark: registry.systemIsDark).applyingOverrides(registry.customOverrides), what
            )
        }
        check(1, "light")
        registry.updateSystemIsDark(true)
        check(2, "dark")
        registry.setTheme(named: "Gruvbox Dark")
        check(3, "another theme")
        registry.setCustomOverrides(["bg.sidebar": "#112233"])
        check(4, "own colours")
        registry.setTheme(named: "auto:solarized")
        registry.setCustomOverrides([:])
        check(4, "back again")
        let isTold = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = registry.activePalette } onChange: { isTold.withLock { $0 = true } }
        registry.updateSystemIsDark(false)
        XCTAssertTrue(isTold.withLock { $0 }, "a kept one is still drawn again when it changes")
    }

    // MARK: Titles

    func testATitleOnlyChangesTheBarOfTheTabs() {
        var config = NekoxConfig(hosts: [])
        (config.disableNotifications, config.muteMobilePushWhenDesktopActive, config.axonSocketPath, config.axonURL) = (true, false, "", "")
        let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { controller.shutdown() }
        _ = controller.window?.contentViewController?.view
        var rendered = 0
        controller.stageViewController.onTabInFront = { rendered += 1 }
        controller.tabPool.onChange?()
        XCTAssertEqual(rendered, 1)
        for _ in 0 ..< 10 { controller.tabPool.onTitleChange?() }
        XCTAssertEqual(rendered, 1, "the terminals stay as they are")
    }

    // MARK: The menu bar

    func testTheNumberInTheMenuBar() throws {
        func entries(_ count: Int, _ text: String = "") -> [StatusBarAgentEntry] {
            (0 ..< count).map { StatusBarAgentEntry(key: "\($0)", displayName: "a", hostLabel: "h", state: .idle, summary: text) }
        }
        typealias Badge = StatusBarController.Badge
        XCTAssertNil(Badge(StatusBarSummary()))
        let working = try XCTUnwrap(Badge(StatusBarSummary(workingItems: entries(2))))
        XCTAssertEqual(working, Badge(StatusBarSummary(workingItems: entries(2, "another text"))), "nothing to set again")
        XCTAssertNotEqual(working, Badge(StatusBarSummary(workingItems: entries(3))))
        let waiting = try XCTUnwrap(Badge(StatusBarSummary(waitingItems: entries(2), unreadItems: entries(5), workingItems: entries(7))))
        XCTAssertNotEqual(working, waiting, "the same number in another colour")
        XCTAssertNotEqual(Badge(StatusBarSummary(unreadItems: entries(2))), waiting)
        XCTAssertEqual([working, waiting].map(\.title.string), [" ● 2", " ● 2"])
        XCTAssertEqual(waiting.title.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor, .systemRed)
        XCTAssertEqual(working.title.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor, .systemBlue)
        XCTAssertEqual(working.title.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor, .secondaryLabelColor)
        XCTAssertEqual(waiting.title.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor, .labelColor)
    }
}
