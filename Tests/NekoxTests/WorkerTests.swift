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
