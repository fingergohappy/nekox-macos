import AppKit
@testable import Nekox
import SwiftUI
import XCTest

@MainActor
final class WorkerTests: XCTestCase {
    private func agent(_ key: String, parent: String? = nil, provider: AgentProvider = .claude) -> AgentItem {
        let parts = key.split(separator: ":").map(String.init)
        return AgentItem(
            key: key,
            pane: PaneInfo(hostID: parts[0], hostLabel: parts[0], paneID: parts[1], session: "work", windowIndex: 0, windowName: parts[1], paneIndex: 0, backendKind: .native),
            provider: provider, state: .idle, displayName: parts[1], parentPaneKey: parent
        )
    }

    private func makeState(_ items: [AgentItem], workers: [AxonWorker]) -> AppState {
        let hosts = ["mini", "ffl"].map { HostConfig(id: $0, label: $0, local: $0 == "mini") }
        let state = AppState(config: NekoxConfig(hosts: hosts), hiddenStore: HiddenStore())
        state.snapshots = hosts.map { host in
            HostSnapshot(host: host, online: true, error: "", items: items.filter { $0.pane.hostID == host.id })
        }
        state.applyAxonWorkers(workers)
        return state
    }

    func testTheVoiceDoesNotKnowWhatIsHidden() {
        let state = makeState([agent("mini:p-1"), agent("mini:p-2"), agent("ffl:p-3")], workers: [])
        let session = { (host: String, pane: String) in
            AxonOverview.Session(
                id: "s-\(pane)", title: pane, provider: "claude", machineId: host, paneId: pane, cwd: "/", status: "idle", preview: "",
                supportsSendNow: false, queue: []
            )
        }
        let overview = AxonOverview(
            machines: [.init(id: "mini", online: true), .init(id: "ffl", online: true)],
            sessions: [session("mini", "p-1"), session("mini", "p-2"), session("ffl", "p-3")],
            pendingApprovals: ["s-p-1", "s-p-2"].map { .init(permId: $0, sessionId: $0, command: "ls", summary: "", status: "pending") },
            pendingQuestions: [.init(sessionId: "s-p-2", questions: [])]
        )
        let workspace = AxonVoiceWorkspace(appState: state, select: { _ in })
        XCTAssertEqual(AxonVoiceWorkspace.visible(overview, in: state), overview)
        XCTAssertEqual(Set(workspace.names), ["p-1", "p-2", "p-3"])

        state.hiddenStore.togglePane("mini:p-2")
        state.hiddenStore.toggleHost("ffl")
        let seen = AxonVoiceWorkspace.visible(overview, in: state)
        XCTAssertEqual(seen.sessions.map(\.id), ["s-p-1"])
        XCTAssertEqual(seen.pendingApprovals.map(\.permId), ["s-p-1"])
        XCTAssertEqual(seen.pendingQuestions, [])
        XCTAssertEqual(seen.machines.map(\.id), ["mini"])
        XCTAssertEqual(workspace.names, ["p-1"])
    }

    func testDecodesTheAnswerOfAxon() throws {
        let json = #"{"workers":[{"workerKey":"mini:w-1","name":"","provider":"pi","cwd":"/tmp/ck-worker","channelId":"ffl/1","state":"idle_cold","queued":0,"parentPaneKey":"ffl:p-1","createdAt":"2026-12-25T20:07:43Z","updatedAt":"2026-12-25T20:07:43Z"}]}"#
        let reply = try JSONDecoder().decode(AxonWorkersResponse.self, from: Data(json.utf8))
        XCTAssertNil(reply.missing)
        let item = try XCTUnwrap(reply.workers.first).toAgentItem()
        XCTAssertTrue(item.isWorker)
        XCTAssertFalse(item.canPersist)
        XCTAssertEqual([item.pane.paneID, item.pane.hostID, item.displayName], ["w-1", "mini", "ck-worker"])
        XCTAssertEqual([item.provider], [.pi])
        XCTAssertEqual(item.state, .idle)
        let state = { (name: String, queued: Int) in AxonWorker(workerKey: "a:w-1", state: name, queued: queued).toAgentItem().state }
        XCTAssertEqual([state("starting", 0), state("idle_cold", 1), state("waiting_lead", 0), state("failed", 0)], [.running, .running, .idle, .idle])
        XCTAssertFalse(AxonWorker(workerKey: "a:w-1", state: "stopped").isListed)
        XCTAssertFalse(agent("a:p-1").isWorker)
    }

    func testIsListedBelowTheAgentThatStartedIt() {
        let workers = [
            AxonWorker(workerKey: "ffl:w-1", name: "review", parentPaneKey: "mini:p-1"),
            AxonWorker(workerKey: "ffl:w-2", name: "gone", parentPaneKey: "mini:p-9"),
            AxonWorker(workerKey: "ffl:w-3", name: "none"),
            AxonWorker(workerKey: "ffl:w-4", name: "shell", parentPaneKey: "mini:p-3"),
        ]
        let state = makeState([agent("mini:p-1"), agent("mini:p-2"), agent("mini:p-3", provider: .shell)], workers: workers)
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        let keys = { nav.rows.filter { $0.section == .list }.compactMap { $0.agentItem?.key } }
        XCTAssertEqual(keys(), ["mini:p-1", "ffl:w-1", "mini:p-2", "mini:p-3"])
        XCTAssertEqual(state.projection.childSummaries["mini:p-1"]?.runningCount, 1)
        // What notifies the user and opens terminals never sees it.
        XCTAssertFalse(state.snapshots.flatMap(\.items).contains(where: \.isWorker))

        nav.selectItem(key: "mini:p-1")
        XCTAssertEqual(nav.handleToggleCollapse(appState: state, persist: false), .stateChanged)
        XCTAssertEqual(keys(), ["mini:p-1", "mini:p-2", "mini:p-3"])
        nav.handleToggleCollapse(appState: state, persist: false)
        XCTAssertEqual(keys(), ["mini:p-1", "ffl:w-1", "mini:p-2", "mini:p-3"])

        // It is where its opener is, also when that one has no row.
        XCTAssertEqual(state.projection.allItems.first(where: \.isWorker)?.pane.session, "work")

        // The next agent is one with a terminal.
        XCTAssertEqual(nav.moveToAgent(forward: true), .preview(state.projection.allItems.first { $0.key == "mini:p-2" }!))
        state.applyAxonWorkers([])
        XCTAssertEqual(state.projection.allItems.count, 3)
    }

    func testOnlyOneWithoutAResultHasFailed() throws {
        let states = ["starting", "running", "idle_cold", "waiting_lead", "failed", "stopped", "promoted"]
        XCTAssertEqual(states.filter { AxonWorker(workerKey: "ffl:w-1", state: $0).toAgentItem().hasFailed }, ["failed"])
        // What Axon keeps of the error says nothing by itself.
        XCTAssertFalse(AxonWorker(workerKey: "ffl:w-1", state: "stopped", lastError: "interrupted").toAgentItem().hasFailed)
        // The next task is there already.
        XCTAssertFalse(AxonWorker(workerKey: "ffl:w-1", state: "failed", queued: 1).toAgentItem().hasFailed)
    }

    /// The mark goes when the agent works again. It has no tick beside it, although Axon counts the task as over.
    func testTheMarkOfAFailedOne() throws {
        let state = makeState([agent("mini:p-1")], workers: [])
        state.applyAxonUpdate(snapshots: state.snapshots, windows: [:])
        state.applyAxonDispatches([AxonDispatchEdge(
            dispatchId: "d", senderPaneKey: "mini:p-1", targetPaneKey: "ffl:w-1", headline: "review", status: "delivered", watchClosed: true,
            createdAt: Date().formatted(.iso8601), updatedAt: Date().formatted(.iso8601)
        )])
        for (name, hasMark) in [("running", false), ("failed", true), ("running", false), ("failed", true), ("waiting_lead", false)] {
            state.applyAxonWorkers([AxonWorker(workerKey: "ffl:w-1", state: name, parentPaneKey: "mini:p-1")])
            let row = try XCTUnwrap(state.projection.visibleItems.first { $0.item.key == "ffl:w-1" })
            XCTAssertEqual(row.item.hasFailed, hasMark, name)
            let view = AgentRowView(projected: row, palette: ThemePresets.crispLight, isSelected: false, isRaised: false, treeIndent: 1) { _ in }
            if name != "running" { XCTAssertNotNil(row.record?.finishedAt, name) }
            XCTAssertEqual(view.finishedAt != nil, name == "waiting_lead", name)
        }
    }

    /// 3 to 1 is what a sign needs to be seen, also in the row of the cursor.
    func testTheMarkCanBeSeenInEveryTheme() {
        for theme in ThemePresets.allPresets {
            let color = theme.readable(theme.stateWaiting)
            for (name, row) in [("sidebar", theme.bgSidebar), ("cursor", theme.bgSelected)] {
                XCTAssertGreaterThanOrEqual(color.contrastRatio(against: row), 3, "\(theme.name), \(name)")
            }
        }
    }

    func testIsNoWorkOrNewsOfTheUser() {
        var busy = agent("mini:p-1")
        busy.state = .running
        var done = agent("mini:p-2")
        done.unreadDone = true
        let workers = [AxonWorker(workerKey: "ffl:w-1", state: "running", parentPaneKey: "mini:p-1")]
        let state = makeState([busy, done], workers: workers)
        for workerState in ["idle_cold", "waiting_lead", "running"] {
            state.applyAxonWorkers([AxonWorker(workerKey: "ffl:w-1", state: workerState, parentPaneKey: "mini:p-1")])
            XCTAssertEqual(state.tabItems.todo.map(\.item.key), ["mini:p-2"], workerState)
            XCTAssertEqual(state.tabItems.working.map(\.item.key), ["mini:p-1"], workerState)
        }
        XCTAssertEqual(state.projection.childSummaries["mini:p-1"]?.runningCount, 1)
        for children in [false, true] {
            let bar = StatusBarController.makeSummary(
                from: state.projection, hiddenStore: state.hiddenStore, isMuted: false, hideChildAgents: children
            )
            XCTAssertEqual(bar.workingItems.map(\.key), ["mini:p-1"])
            XCTAssertEqual(bar.unreadItems.map(\.key), ["mini:p-2"])
        }
        let lists: [(SidebarFilter, [String])] = [
            (.all, ["mini:p-1", "ffl:w-1", "mini:p-2"]), (.running, ["mini:p-1"]),
            (.todo, ["mini:p-2"]), (.working, ["mini:p-1"]), (.unread, ["mini:p-2"]), (.attention, ["mini:p-2"]), (.waiting, []),
        ]
        for (filter, keys) in lists {
            state.filter = filter
            XCTAssertEqual(state.projection.visibleItems.map(\.item.key), keys, filter.rawValue)
        }
    }

    /// What is listed, with `>` for every step below another row.
    private func list(_ nav: SidebarNavigationModel, _ state: AppState) -> [String] {
        nav.sync(with: state.projection)
        return nav.rows.compactMap(\.projectedItem).map { String(repeating: ">", count: $0.depth) + $0.item.key }
    }

    func testTheNumberOfARowIsWhatIsBelowIt() throws {
        var items = [
            agent("mini:p-1"), agent("mini:p-2", parent: "mini:p-1"), agent("mini:p-3", parent: "mini:p-2"),
            agent("mini:p-4", parent: "mini:p-3"), agent("ffl:p-5", parent: "mini:p-1"), agent("ffl:p-6"), agent("mini:p-7", parent: "ffl:p-6"),
            agent("ffl:p-8", provider: .shell), agent("mini:p-9", parent: "ffl:p-8"),
        ]
        for index in [0, 1, 3, 4] { items[index].state = .running }
        let workers = [
            AxonWorker(workerKey: "ffl:w-1", state: "running", parentPaneKey: "mini:p-1"),
            AxonWorker(workerKey: "ffl:w-2", state: "idle_cold", parentPaneKey: "mini:p-1"),
            AxonWorker(workerKey: "ffl:w-3", state: "failed", parentPaneKey: "mini:p-2"),
        ]
        let state = makeState(items, workers: workers)
        let nav = SidebarNavigationModel()
        /// The number of each row that can be folded. Whatever is folded, it has to be right.
        func numbers(_ place: String) -> [String: Int] {
            nav.sync(with: state.projection)
            var result: [String: Int] = [:]
            for row in nav.rows {
                guard let shown = row.projectedItem, state.projection.childSummaries[shown.item.key] != nil else { continue }
                result[row.id] = shown.childCount
                let wasFolded = state.foldedParentKeys.contains(shown.item.key)
                for _ in 0 ..< 2 {
                    nav.handleToggleChildren(appState: state, key: shown.item.key)
                    let rows = nav.rows
                    let index = rows.firstIndex { $0.id == row.id }!
                    let below = rows[(index + 1)...].prefix { $0.section == row.section && ($0.projectedItem?.depth ?? 0) > shown.depth }.count
                    XCTAssertEqual(rows[index].projectedItem?.childCount, shown.childCount, "\(place): \(row.id) has the same number folded and not")
                    XCTAssertEqual(below, state.foldedParentKeys.contains(shown.item.key) ? 0 : shown.childCount, "\(place): \(row.id)")
                }
                XCTAssertEqual(state.foldedParentKeys.contains(shown.item.key), wasFolded)
            }
            return result
        }
        XCTAssertEqual(numbers("all"), ["item:mini:p-1": 6, "item:mini:p-2": 3, "item:mini:p-3": 1, "item:ffl:p-6": 1])
        nav.handleToggleChildren(appState: state, key: "mini:p-3")
        XCTAssertEqual(numbers("one below it is folded"), ["item:mini:p-1": 5, "item:mini:p-2": 2, "item:mini:p-3": 1, "item:ffl:p-6": 1])
        nav.handleToggleChildren(appState: state, key: "mini:p-3")

        // A list by state has the same rows below an agent.
        state.groupingMode = .byStatus
        XCTAssertEqual(numbers("by state"), ["sitem:mini:p-1": 6, "sitem:mini:p-2": 3, "sitem:mini:p-3": 1, "sitem:ffl:p-6": 1])
        state.groupingMode = .byHost
        // Only the ones that match are listed, so only they count.
        state.filter = .running
        XCTAssertEqual(numbers("running"), ["item:mini:p-1": 2])
        // These tabs list nothing below a row, so it has no number either.
        for tab in [SidebarFilter.todo, .working] {
            state.filter = tab
            XCTAssertEqual(numbers(tab.rawValue).filter { $0.value > 0 }, [:])
            XCTAssertEqual(Set(nav.rows.map(\.projectedItem?.childCount)), tab == .todo ? [] : [0])
        }
        state.filter = .all
        XCTAssertEqual(numbers("back again")["item:mini:p-1"], 6)

        // A pinned child is not below its parent up there, only in the tree.
        for key in ["mini:p-1", "mini:p-2"] { try state.togglePinned(key: key, persist: false) }
        let pinned = numbers("pinned")
        XCTAssertEqual([pinned["pin:mini:p-1"], pinned["pin:mini:p-2"], pinned["item:mini:p-1"], pinned["item:mini:p-2"]], [2, 3, 6, 3])
    }

    func testAPinnedOneFarBelowIsStillInTheTree() throws {
        // Its host is above the one of the agent that all of them work for.
        let state = makeState([
            agent("ffl:p-1"), agent("ffl:p-2", parent: "ffl:p-1"), agent("mini:p-3", parent: "ffl:p-2"), agent("mini:p-4", parent: "mini:p-3"),
        ], workers: [])
        try state.togglePinned(key: "mini:p-3", persist: false)
        let nav = SidebarNavigationModel()
        XCTAssertEqual(list(nav, state), ["mini:p-3", ">mini:p-4", "ffl:p-1", ">ffl:p-2", ">>mini:p-3", ">>>mini:p-4"])
        XCTAssertEqual(nav.rows.compactMap(\.projectedItem?.childCount), [1, 0, 3, 2, 1, 0])
    }

    func testOneWithAGapAboveItKeepsWhatIsBelow() throws {
        let state = makeState([
            agent("ffl:p-1"), agent("ffl:p-2", parent: "ffl:p-1"), agent("ffl:p-3", parent: "ffl:p-2"),
            agent("ffl:p-4", parent: "ffl:p-3"), agent("mini:p-5", parent: "ffl:p-4"),
        ], workers: [])
        state.hiddenStore.togglePane("ffl:p-2")
        try state.togglePinned(key: "mini:p-5", persist: false)
        let nav = SidebarNavigationModel()
        XCTAssertEqual(list(nav, state), ["mini:p-5", "ffl:p-1", "ffl:p-3", ">ffl:p-4", ">>mini:p-5"])
        XCTAssertEqual(nav.rows.compactMap(\.projectedItem?.childCount), [0, 0, 2, 1, 0])
    }

    func testWhoWaitsBelowARowAndHasNoOtherOne() throws {
        var items = [
            agent("mini:p-1"), agent("mini:p-2", parent: "mini:p-1"), agent("mini:p-3", parent: "mini:p-2"), agent("mini:p-4", parent: "mini:p-2"),
        ]
        items[2].state = .waiting
        items[3].state = .waiting
        let state = makeState(items, workers: [])
        let nav = SidebarNavigationModel()
        func numbers(_ id: String) -> [Int?] {
            nav.sync(with: state.projection)
            let row = nav.rows.first { $0.id == id }?.projectedItem
            return [row?.childCount, row?.waitingBelow]
        }
        state.toggleChildren(of: "mini:p-2")
        state.toggleChildren(of: "mini:p-1")
        XCTAssertEqual(numbers("item:mini:p-1"), [1, 2], "one row, and two that wait further down")
        // The pinned ones that wait have rows of their own up there.
        for key in ["mini:p-1", "mini:p-3"] { try state.togglePinned(key: key, persist: false) }
        XCTAssertEqual(numbers("pin:mini:p-1"), [1, 1])
        XCTAssertEqual(numbers("item:mini:p-1"), [1, 2])
        try state.togglePinned(key: "mini:p-4", persist: false)
        XCTAssertEqual(numbers("pin:mini:p-1"), [1, 0])
    }

    func testAnAgentIsUnfoldedAgainOnceAllBelowItAreFinished() async throws {
        let items = [agent("mini:p-1"), agent("mini:p-2", parent: "ffl:w-2")]
        let state = makeState([], workers: [])
        state.releaseDelay = .milliseconds(20)
        func update(_ items: [AgentItem], _ first: String, _ second: String) {
            let hosts = state.snapshots.map(\.host)
            state.applyAxonWorkers([
                AxonWorker(workerKey: "ffl:w-1", state: first, parentPaneKey: "mini:p-1"),
                AxonWorker(workerKey: "ffl:w-2", state: second, parentPaneKey: "mini:p-1"),
            ])
            state.applyAxonUpdate(snapshots: hosts.map { host in
                HostSnapshot(host: host, online: true, error: "", items: items.filter { $0.pane.hostID == host.id })
            }, windows: [:])
        }
        update(items, "running", "running")
        XCTAssertTrue(state.toggleChildren(of: "mini:p-1"))
        update(items, "idle_cold", "running")
        XCTAssertEqual(state.foldedParentKeys, ["mini:p-1"], "there is one more")
        update(items, "idle_cold", "idle_cold")
        XCTAssertEqual(state.foldedParentKeys, ["mini:p-1"], "what the finished one opened is still there")
        update([items[0]], "idle_cold", "idle_cold")
        XCTAssertEqual(state.foldedParentKeys, [])
        update([items[0]], "running", "idle_cold")
        XCTAssertEqual(list(SidebarNavigationModel(), state), ["mini:p-1", ">ffl:w-1"])

        // One that stays for the cursor is still there. It goes when the cursor does.
        state.cursorKey = "ffl:w-1"
        update([items[0]], "idle_cold", "idle_cold")
        XCTAssertTrue(state.toggleChildren(of: "mini:p-1"))
        update([items[0]], "idle_cold", "idle_cold")
        XCTAssertEqual(state.foldedParentKeys, ["mini:p-1"])
        state.cursorKey = "mini:p-1"
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(state.foldedParentKeys, [])
    }

    func testAFinishedOneHasNoRow() {
        let nav = SidebarNavigationModel()
        let state = makeState([agent("mini:p-1"), agent("mini:p-2")], workers: [])
        func show(_ workerState: String, queued: Int = 0) -> [String] {
            state.applyAxonWorkers([
                AxonWorker(workerKey: "ffl:w-1", state: workerState, queued: queued, parentPaneKey: "mini:p-1"),
                AxonWorker(workerKey: "ffl:w-2", state: "running", parentPaneKey: "mini:p-1"),
            ])
            return list(nav, state)
        }
        func number() -> Int? { nav.rows.first { $0.agentItem?.key == "mini:p-1" }?.projectedItem?.childCount }
        let with = ["mini:p-1", ">ffl:w-1", ">ffl:w-2", "mini:p-2"], without = ["mini:p-1", ">ffl:w-2", "mini:p-2"]
        for name in ["starting", "running", "waiting_lead", "failed"] {
            XCTAssertEqual(show(name), with, name)
            XCTAssertEqual(number(), 2, name)
            XCTAssertEqual(show("idle_cold"), without)
            XCTAssertEqual(number(), 1)
        }
        XCTAssertEqual(show("idle_cold", queued: 1), with, "the next task is there already")

        // The last one takes the number and the arrow with it.
        state.applyAxonWorkers([AxonWorker(workerKey: "ffl:w-1", state: "idle_cold", parentPaneKey: "mini:p-1")])
        XCTAssertEqual(list(nav, state), ["mini:p-1", "mini:p-2"])
        XCTAssertEqual(number(), 0)
        XCTAssertNil(state.projection.childSummaries["mini:p-1"])
        // Not even when everything hidden is shown, as nobody hid it. But who looks for it finds it.
        state.peekHidden = true
        XCTAssertEqual(list(nav, state), ["mini:p-1", "mini:p-2"])
        state.peekHidden = false
        state.searchQuery = "p-1"
        XCTAssertEqual(state.projection.finishedWorkerKeys, [])
        state.searchQuery = ""

        // The graph has it, and opens it from the row of the agent it worked for.
        let graph = DispatchGraphModel(allItems: state.projection.allItems)
        XCTAssertTrue(graph.snapshot.nodes.contains { $0.id == "ffl:w-1" })
        nav.handleToggleChildren(appState: state, key: "mini:p-1")
        nav.selectItem(key: "mini:p-2")
        XCTAssertEqual(nav.selectItem(key: "ffl:w-1", appState: state)?.key, "ffl:w-1")
        XCTAssertEqual(nav.selectedItem?.key, "mini:p-1")
    }

    func testWhatAFinishedOneOpenedStaysBelowTheLead() {
        let state = makeState([agent("mini:p-1"), agent("mini:p-2", parent: "ffl:w-1")], workers: [
            AxonWorker(workerKey: "ffl:w-1", state: "running", parentPaneKey: "mini:p-1"),
        ])
        let nav = SidebarNavigationModel()
        XCTAssertEqual(list(nav, state), ["mini:p-1", ">ffl:w-1", ">>mini:p-2"])
        state.applyAxonWorkers([AxonWorker(workerKey: "ffl:w-1", state: "idle_cold", parentPaneKey: "mini:p-1")])
        XCTAssertEqual(list(nav, state), ["mini:p-1", ">mini:p-2"])
    }

    func testOneThatFinishesUnderTheCursorStaysUntilItLeaves() async throws {
        var config = NekoxConfig(hosts: [HostConfig(id: "mini", label: "mini", local: true)])
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { main.shutdown() }
        let state = main.appState, nav = main.sidebarNav
        state.releaseDelay = .milliseconds(150)
        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: config.hosts[0], online: true, error: "", items: [agent("mini:p-1"), agent("mini:p-2")])])
        func show(_ first: String, _ second: String = "running") {
            state.applyAxonWorkers([("mini:w-1", first), ("mini:w-2", second)].map {
                AxonWorker(workerKey: $0.0, state: $0.1, parentPaneKey: "mini:p-1")
            })
        }
        func listed() -> [String] { nav.rows.compactMap(\.agentItem?.key) }
        func number() -> Int? { nav.rows.first { $0.agentItem?.key == "mini:p-1" }?.projectedItem?.childCount }
        let all = ["mini:p-1", "mini:w-1", "mini:w-2", "mini:p-2"], rest = ["mini:p-1", "mini:w-2", "mini:p-2"]
        main.focusSidebar()
        show("running")
        main.selectClickedRow("item:mini:w-1")
        show("idle_cold")
        XCTAssertEqual(nav.selectedRowID, "item:mini:w-1")
        XCTAssertEqual(listed(), all)
        XCTAssertEqual(number(), 2, "it counts while it is there")

        // The row below it stays under the pointer for a second click.
        main.selectClickedRow("item:mini:w-2")
        XCTAssertEqual(listed(), all)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(listed(), rest)
        XCTAssertEqual(number(), 1)
        XCTAssertEqual(nav.selectedRowID, "item:mini:w-2")

        // Works again, and finishes while the cursor is elsewhere.
        show("running")
        XCTAssertEqual(listed(), all)
        XCTAssertEqual(nav.selectedRowID, "item:mini:w-2")
        show("idle_cold")
        XCTAssertEqual(listed(), rest)

        // Whoever comes back in time still finds it.
        show("idle_cold", "idle_cold")
        nav.moveDown()
        nav.moveUp()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(listed(), rest)
        XCTAssertEqual(nav.selectedRowID, "item:mini:w-2")
        nav.moveUp()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(listed(), ["mini:p-1", "mini:p-2"])
        XCTAssertEqual(nav.selectedRowID, "item:mini:p-1")
        XCTAssertEqual(number(), 0)
    }

    func testShowsTheStepsAndFollowsTheLastOne() async {
        let text = "agy · running · /tmp\nchannel ffl/1\n\n12:00 ▶ go\n12:01 ✓ read\n\n"
        XCTAssertEqual(WorkerStepsModel.steps(in: text), ["12:00 ▶ go", "12:01 ✓ read"])
        let model = WorkerStepsModel(item: agent("ffl:w-1")) { throw CancellationError() }
        model.stop()
        model.show(text)
        XCTAssertEqual(model.position, 1)
        model.show("h\n\na\nb\nc")
        XCTAssertEqual(model.position, 2)
        model.move(by: -3)
        model.show("h\n\na\nb\nc\nd")
        XCTAssertEqual(model.position, 0)
    }

    func testDoesNotFollowWhileTheMouseIsElsewhere() {
        let model = WorkerStepsModel(item: agent("ffl:w-1")) { throw CancellationError() }
        model.stop()
        model.show("h\n\na\nb")
        model.showsEnd = false
        model.show("h\n\na\nb\nc")
        XCTAssertEqual(model.position, 1)
        model.reachedEnd()
        model.show("h\n\na\nb\nc\nd")
        XCTAssertEqual(model.position, 3)
        // The lines about the agent are not among the last thousand.
        let long = (Array(repeating: "x", count: 500) + [""] + Array(repeating: "y", count: 500)).joined(separator: "\n")
        XCTAssertEqual(WorkerStepsModel.steps(in: long).count, 1001)
    }

    func testOnlyTheTwoRowsOfAMoveChange() async throws {
        let state = makeState([agent("mini:p-1"), agent("mini:p-2"), agent("mini:p-3")], workers: [])
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        let rows = nav.rows.filter { $0.agentItem != nil }.map(\.id)
        let marks = rows.map { nav.selection(of: $0) }
        nav.selectRow(id: rows[0])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(marks.map(\.isSelected), [true, false, false])
        XCTAssertEqual(marks.map(\.isSettled), [true, false, false])
        nonisolated(unsafe) var isDrawnAgain = false
        withObservationTracking { _ = nav.selection(of: "a new row") } onChange: { isDrawnAgain = true }
        nonisolated(unsafe) var isThirdTouched = false
        withObservationTracking { _ = (marks[2].isSelected, marks[2].isSettled) } onChange: { isThirdTouched = true }
        nav.moveDown()
        XCTAssertEqual(marks.map(\.isSelected), [false, true, false])
        XCTAssertEqual(marks.map(\.isSettled), [false, false, false], "a row on the way has no glass")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(marks.map(\.isSettled), [false, true, false])
        XCTAssertFalse(isThirdTouched)
        XCTAssertFalse(isDrawnAgain)
    }

    func testKeysOfTheSteps() {
        func action(_ code: Int, _ mods: NSEvent.ModifierFlags = []) -> FocusAction? {
            FocusRouter.route(
                KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods, charactersIgnoringModifiers: ""), zone: .overlay(.workerSteps)
            )
        }
        XCTAssertEqual([action(38), action(125)], [.overlayMoveDown, .overlayMoveDown])
        XCTAssertEqual([action(40), action(126)], [.overlayMoveUp, .overlayMoveUp])
        XCTAssertEqual([action(53), action(12), action(4), action(123)], Array(repeating: .overlayDismiss, count: 4))
        XCTAssertNil(action(38, [.shift]))
    }
}
