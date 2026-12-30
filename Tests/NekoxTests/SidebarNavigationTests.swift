import AppKit
import Foundation
import SwiftUI
@testable import Nekox
import XCTest

@MainActor
final class SidebarNavigationTests: XCTestCase {
    private func makeFixtureState() -> AppState {
        let localHost = HostConfig(id: "local", label: "mini", local: true)
        let remoteHost = HostConfig(id: "linux", label: "linux", ssh: "linux")
        let cfg = NekoxConfig(hosts: [localHost, remoteHost], showBareShells: true, followDebounceMs: 50)
        let state = AppState(config: cfg, hiddenStore: HiddenStore())

        let localItems = [
            AgentItem(
                key: "local:%1",
                pane: PaneInfo(
                    hostID: "local", hostLabel: "mini", local: true,
                    paneID: "%1", session: "api", windowIndex: 0, windowName: "claude",
                    paneIndex: 0, fgCommand: "claude", cwd: "/tmp/api"
                ),
                provider: .claude,
                state: .waiting,
                displayName: "鉴权链路",
                dirName: "api",
                summary: "等待确认"
            ),
            AgentItem(
                key: "local:%2",
                pane: PaneInfo(
                    hostID: "local", hostLabel: "mini", local: true,
                    paneID: "%2", session: "api", windowIndex: 1, windowName: "nvim",
                    paneIndex: 0, fgCommand: "nvim", cwd: "/tmp/api"
                ),
                provider: .shell,
                state: .idle,
                displayName: "nvim · server.go",
                dirName: "api"
            ),
        ]

        let remoteItems = [
            AgentItem(
                key: "linux:%10",
                pane: PaneInfo(
                    hostID: "linux", hostLabel: "linux", ssh: "linux",
                    paneID: "%10", session: "work", windowIndex: 2, windowName: "codex",
                    paneIndex: 1, fgCommand: "codex", cwd: "/tmp/work"
                ),
                provider: .codex,
                state: .running,
                displayName: "支付重构",
                dirName: "work"
            ),
            AgentItem(
                key: "linux:%11",
                pane: PaneInfo(
                    hostID: "linux", hostLabel: "linux", ssh: "linux",
                    paneID: "%11", session: "work", windowIndex: 3, windowName: "zsh",
                    paneIndex: 0, fgCommand: "zsh", cwd: "/tmp/work"
                ),
                provider: .shell,
                state: .idle,
                displayName: "zsh · logs",
                dirName: "work"
            ),
        ]

        state.snapshots = [
            HostSnapshot(host: localHost, online: true, items: localItems),
            HostSnapshot(host: remoteHost, online: true, items: remoteItems),
        ]
        return state
    }

    func testNextAgentStopsOnceAtAPinnedWindow() throws {
        let state = makeFixtureState()
        try state.togglePinned(key: "linux:%10", persist: false)
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        let order = ["linux:%10", "local:%1", "local:%2", "linux:%11"]
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")
        for key in order.dropFirst() {
            nav.moveToAgent(forward: true)
            XCTAssertEqual(nav.selectedItem?.key, key)
        }
        XCTAssertEqual(nav.moveToAgent(forward: true), .none)
        for key in order.reversed().dropFirst() {
            nav.moveToAgent(forward: false)
            XCTAssertEqual(nav.selectedItem?.key, key)
        }
        // From the second row, every press still goes to another window.
        _ = nav.selectRow(id: "item:linux:%10")
        nav.moveToAgent(forward: true)
        XCTAssertEqual(nav.selectedItem?.key, "linux:%11")
        _ = nav.selectRow(id: "item:linux:%10")
        nav.moveToAgent(forward: false)
        XCTAssertEqual(nav.selectedItem?.key, "local:%2")
    }

    func testTheCursorStaysWithTheAgentFromTabToTab() {
        let state = makeFixtureState()
        let tree = ["host:local", "session:local:api", "item:local:%1", "item:local:%2", "host:linux", "session:linux:work", "item:linux:%10", "item:linux:%11"]
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.rows.map(\.id), tree)

        nav.selectRow(id: "item:linux:%10")
        nav.applyFilter(.working, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), ["active:linux:%10"])
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")
        XCTAssertFalse(nav.wentOnByItself)
        // There is nothing to fold, and pinning changes nothing here.
        XCTAssertEqual(nav.handleToggleCollapse(appState: state, persist: false), .none)
        XCTAssertEqual(nav.handleLeftArrow(appState: state, persist: false), .none)
        for _ in 0..<2 {
            nav.handleTogglePin(appState: state, persist: false)
            XCTAssertEqual(nav.rows.map(\.id), ["active:linux:%10"])
            XCTAssertEqual(nav.selectedRowID, "active:linux:%10")
        }
        nav.applyFilter(.all, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), tree)
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")

        // Not listed there: it starts at the top, and the next agent is the one it is on.
        nav.applyFilter(.todo, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), ["active:local:%1"])
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")
        XCTAssertTrue(nav.wentOnByItself)
        XCTAssertEqual(nav.moveToAgent(forward: true), .preview(state.snapshots[0].items[0]))
        XCTAssertEqual(nav.moveToAgent(forward: true), .none)

        // One that works and is unread is on both.
        state.snapshots[1].items[0].unreadDone = true
        nav.sync(with: state.projection)
        nav.selectRow(id: "active:linux:%10")
        for filter in [SidebarFilter.working, .todo, .all] {
            nav.applyFilter(filter, appState: state)
            XCTAssertEqual(nav.selectedItem?.key, "linux:%10", filter.rawValue)
        }
    }

    /// Two that wait, then one that is done.
    private func makeToDoFixture() -> (AppState, SidebarNavigationModel) {
        let state = makeFixtureState()
        state.snapshots[1].items[0].state = .waiting
        state.snapshots[1].items[1].provider = .claude
        state.snapshots[1].items[1].state = .done
        let nav = SidebarNavigationModel()
        nav.applyFilter(.todo, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), ["active:local:%1", "active:linux:%10", "active:linux:%11"])
        return (state, nav)
    }

    func testReadingOneAfterTheOtherOnTheToDoTab() async {
        let (state, nav) = makeToDoFixture()
        state.onSnapshotsUpdated = { _ in nav.sync(with: state.projection) }
        // It works by now, and still has to be read.
        state.snapshots[1].items[1].state = .running
        state.snapshots[1].items[1].unreadDone = true
        nav.sync(with: state.projection)
        nav.selectRow(id: "active:local:%1")
        for (key, next) in [("local:%1", "active:linux:%10"), ("linux:%10", "active:linux:%11")] {
            XCTAssertNotEqual(nav.moveOffReadItem(key: key), .none)
            await state.markRead(key: key)
            XCTAssertEqual(nav.selectedRowID, next)
            XCTAssertFalse(nav.wentOnByItself)
        }
        // Nothing is left there.
        XCTAssertEqual(nav.moveOffReadItem(key: "linux:%11"), .none)
        await state.markRead(key: "linux:%11")
        XCTAssertTrue(nav.rows.isEmpty)
        XCTAssertNil(nav.selectedRowID)

        // Below the last one is none, so it goes to the one above. One that is read further up doesn't move it.
        state.snapshots[0].items[0].state = .done
        state.snapshots[1].items[0].state = .done
        nav.sync(with: state.projection)
        nav.selectRow(id: "active:linux:%10")
        XCTAssertEqual(nav.moveOffReadItem(key: "local:%1"), .none)
        XCTAssertNotEqual(nav.moveOffReadItem(key: "linux:%10"), .none)
        await state.markRead(key: "linux:%10")
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")

        // One that works stays on its tab, read or not, and so does the cursor.
        nav.applyFilter(.working, appState: state)
        state.snapshots[1].items[1].unreadDone = true
        state.snapshots[1].items[0].state = .running
        nav.sync(with: state.projection)
        nav.selectRow(id: "active:linux:%11")
        XCTAssertEqual(nav.moveOffReadItem(key: "linux:%11"), .none)
        await state.markRead(key: "linux:%11")
        XCTAssertEqual(nav.selectedRowID, "active:linux:%11")
        state.snapshots[1].items[1].state = .idle
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")
    }

    func testNextAgentGoesOnFromWhereTheReadOneWas() {
        func leave(_ host: Int, _ item: Int, _ state: AppState, _ nav: SidebarNavigationModel) {
            state.snapshots[host].items[item].state = .idle
            nav.sync(with: state.projection)
        }
        for (forward, next) in [(true, "active:linux:%11"), (false, "active:local:%1")] {
            let (state, nav) = makeToDoFixture()
            nav.selectRow(id: "active:linux:%10")
            leave(1, 0, state, nav)
            XCTAssertEqual(nav.selectedRowID, "active:linux:%11")
            XCTAssertTrue(nav.wentOnByItself)
            XCTAssertNotEqual(nav.moveToAgent(forward: forward), .none)
            XCTAssertEqual(nav.selectedRowID, next)
            XCTAssertFalse(nav.wentOnByItself)
        }

        // The ones around it can leave as well.
        var (state, nav) = makeToDoFixture()
        nav.selectRow(id: "active:linux:%10")
        leave(1, 0, state, nav)
        leave(1, 1, state, nav)
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")
        XCTAssertEqual(nav.moveToAgent(forward: true), .none)
        XCTAssertEqual(nav.moveToAgent(forward: false), .preview(state.snapshots[0].items[0]))

        // Once the user is at the one it went to, the next one is the one after it.
        (state, nav) = makeToDoFixture()
        nav.selectRow(id: "active:local:%1")
        leave(0, 0, state, nav)
        XCTAssertFalse(nav.selectItem(key: "linux:%10"))
        XCTAssertFalse(nav.wentOnByItself)
        nav.moveToAgent(forward: true)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%11")

        // Nothing was left, and then something comes.
        leave(1, 0, state, nav)
        leave(1, 1, state, nav)
        XCTAssertNil(nav.selectedRowID)
        state.snapshots[1].items[0].state = .waiting
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.moveToAgent(forward: true), .preview(state.snapshots[1].items[0]))
    }

    func testClosingAnAgentSelectsTheNextRow() {
        let state = makeFixtureState()
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        nav.selectRow(id: "item:linux:%10")
        state.snapshots[1].items.removeFirst()
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.selectedRowID, "item:linux:%11")
        nav.selectRow(id: "item:local:%1")
        nav.handleHideOrUnhide(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "item:local:%2")
    }

    func testTabGoesThroughWhatIsToDoFromEveryTab() {
        let state = makeFixtureState()
        state.snapshots[0].items[0].state = .done
        state.snapshots[1].items[0].state = .waiting
        state.snapshots[1].items[1].provider = .claude
        state.snapshots[1].items[1].state = .running
        state.hiddenStore.setHostCollapsed("linux", collapsed: true)
        let nav = SidebarNavigationModel()
        nav.applyFilter(.todo, appState: state)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")
        for id in ["active:local:%1", "active:linux:%10", "active:local:%1"] {
            nav.handleJumpNextAttention(appState: state, persist: false)
            XCTAssertEqual(nav.selectedRowID, id)
        }
        XCTAssertTrue(state.hiddenStore.isHostCollapsed("linux"))

        // Where they have no row, the cursor stays.
        nav.applyFilter(.working, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), ["active:linux:%11"])
        for key in ["linux:%10", "local:%1", "linux:%10"] {
            guard case let .commitAndFocus(item) = nav.handleJumpNextAttention(appState: state, persist: false) else { return XCTFail(key) }
            XCTAssertEqual(item.key, key)
            state.selectedKey = key
            XCTAssertEqual(nav.selectedRowID, "active:linux:%11")
        }

        // In the tree it unfolds them, and who waits comes first as well.
        nav.applyFilter(.all, appState: state)
        nav.selectRow(id: "item:local:%2")
        state.selectedKey = ""
        nav.handleJumpNextAttention(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        XCTAssertFalse(state.hiddenStore.isHostCollapsed("linux"))
        nav.handleJumpNextAttention(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "item:local:%1")
    }

    /// Goes on with Tab and reads what it finds, unless it waits for an answer.
    private func tab(_ times: Int, _ state: AppState, _ nav: SidebarNavigationModel, reads: Bool = true) -> [String?] {
        (0 ..< times).map { _ in
            guard case let .commitAndFocus(item) = nav.handleJumpNextAttention(appState: state, persist: false) else { return nil }
            state.selectedKey = item.key
            for (host, snapshot) in state.snapshots.enumerated() {
                for index in snapshot.items.indices where reads && snapshot.items[index].key == item.key && item.state == .done {
                    state.snapshots[host].items[index].state = .idle
                }
            }
            nav.sync(with: state.projection)
            return nav.selectedRowID
        }
    }

    private func makeTabState(done: [String], waiting: [String] = [], pinned: [String] = []) throws -> (AppState, SidebarNavigationModel) {
        let hosts = [HostConfig(id: "local", label: "mini", local: true), HostConfig(id: "linux", label: "linux", ssh: "linux")]
        let state = AppState(config: NekoxConfig(hosts: hosts), hiddenStore: HiddenStore())
        state.snapshots = hosts.map { host in
            HostSnapshot(host: host, online: true, error: "", items: (1 ... 4).map { index in
                let key = "\(host.id):%\(index)"
                return AgentItem(
                    key: key,
                    pane: PaneInfo(hostID: host.id, hostLabel: host.label, local: host.local, paneID: "%\(index)", session: "work", windowIndex: index, windowName: "win", paneIndex: 0, fgCommand: "claude"),
                    provider: .claude, state: waiting.contains(key) ? .waiting : done.contains(key) ? .done : .idle, displayName: key
                )
            })
        }
        for key in pinned { _ = try state.togglePinned(key: key, persist: false) }
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        return (state, nav)
    }

    func testTabStaysInTheSectionOfTheCursor() throws {
        var (state, nav) = try makeTabState(done: ["local:%3", "linux:%2"], pinned: ["linux:%2", "local:%1"])
        nav.selectRow(id: "item:linux:%1")
        XCTAssertEqual(tab(3, state, nav), ["item:linux:%2", "item:local:%3", nil])

        // From the pinned section it goes on there, and then down the list. Nobody is visited twice.
        (state, nav) = try makeTabState(done: ["local:%3", "linux:%2", "linux:%4"], pinned: ["linux:%2", "local:%1"])
        nav.selectRow(id: "pin:local:%1")
        XCTAssertEqual(tab(4, state, nav), ["pin:linux:%2", "item:local:%3", "item:linux:%4", nil])
    }

    func testTabGoesDownFromTheCursorAndStartsAgainAtTheTop() throws {
        let news = ["local:%1", "local:%2", "local:%4", "linux:%1", "linux:%3"]
        var (state, nav) = try makeTabState(done: news, pinned: ["linux:%3"])
        nav.selectRow(id: "item:local:%3")
        let way = ["item:local:%4", "item:linux:%1", "item:linux:%3", "item:local:%1", "item:local:%2"]
        XCTAssertEqual(tab(6, state, nav), way + [nil])

        // The same when nothing is read on the way, from a session, and through what is folded.
        (state, nav) = try makeTabState(done: news)
        XCTAssertEqual(tab(6, state, nav, reads: false), ["item:local:%1", "item:local:%2", "item:local:%4", "item:linux:%1", "item:linux:%3", "item:local:%1"])
        state.hiddenStore.setHostCollapsed("linux", collapsed: true)
        state.hiddenStore.setSessionCollapsed("local:work", collapsed: true)
        nav.sync(with: state.projection)
        nav.selectRow(id: "session:local:work")
        XCTAssertEqual(tab(5, state, nav), ["item:local:%1", "item:local:%2", "item:local:%4", "item:linux:%1", "item:linux:%3"])
        XCTAssertFalse(state.hiddenStore.hasAnyCollapsed)

        // Without a cursor it starts at the agent that is open.
        (state, nav) = try makeTabState(done: news)
        state.selectedKey = "local:%4"
        nav = SidebarNavigationModel()
        XCTAssertEqual(nav.handleJumpNextAttention(appState: state, persist: false), .commitAndFocus(state.snapshots[1].items[0]))

        // By state, one that is read goes down to the others. The next one is at the top then.
        (state, nav) = try makeTabState(done: news)
        state.groupingMode = .byStatus
        nav.sync(with: state.projection)
        let listed = state.projection.statusGroups[0].items.map { "sitem:\($0.id)" }
        nav.selectRow(id: nav.rows.last!.id)
        XCTAssertEqual(tab(6, state, nav), listed + [nil])
    }

    func testTabGoesToWhoWaitsFirst() throws {
        let (state, nav) = try makeTabState(done: ["local:%2", "linux:%1", "linux:%4"], waiting: ["local:%1", "linux:%3"], pinned: ["linux:%4"])
        nav.selectRow(id: "item:local:%3")
        // Those who still wait come up again after the others, not after every one of them.
        XCTAssertEqual(tab(7, state, nav), [
            "item:linux:%3", "item:local:%1", "item:local:%2", "item:linux:%1", "item:linux:%4", "item:local:%1", "item:linux:%3",
        ])
        // Another question of the same agent is new, and comes before what is done.
        state.snapshots[1].items[0].state = .done
        state.snapshots[0].items[0].summary = "Another question?"
        nav.sync(with: state.projection)
        XCTAssertEqual(tab(2, state, nav), ["item:local:%1", "item:linux:%1"])
    }

    func testTabForgetsItsRoundOnceTheCursorWasElsewhere() throws {
        let (state, nav) = try makeTabState(done: ["local:%2", "local:%3", "linux:%1"], waiting: ["local:%1"])
        nav.selectRow(id: "item:local:%4")
        XCTAssertEqual(tab(2, state, nav, reads: false), ["item:local:%1", "item:local:%2"])
        // Following the terminal that it opened is no move of the user.
        nav.selectItem(key: "local:%2")
        XCTAssertEqual(tab(1, state, nav, reads: false), ["item:local:%3"])
        nav.moveDown()
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "item:local:%3")
        XCTAssertEqual(tab(1, state, nav, reads: false), ["item:local:%1"], "who waits comes first again")
        // One under the cursor that nobody opened has its turn before those who still wait come up again.
        nav.selectRow(id: "item:local:%2")
        XCTAssertEqual(tab(5, state, nav), ["item:local:%1", "item:local:%2", "item:local:%3", "item:linux:%1", "item:local:%1"])
    }

    func testTabGoesThroughTheListOfATabWhileReadOnesLeaveIt() throws {
        let (state, nav) = try makeTabState(done: ["local:%2", "local:%3", "linux:%1"], waiting: ["linux:%2"])
        func keys(_ times: Int) -> [String] { (0 ..< times).map { _ in _ = tab(1, state, nav); return state.selectedKey } }
        nav.applyFilter(.todo, appState: state)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%2")
        let done = nav.rows.compactMap(\.agentItem?.key).filter { $0 != "linux:%2" }
        XCTAssertEqual(keys(5), done + ["linux:%2", "linux:%2"])
    }

    func testTabStartsFromTheRowTheUserDidSomethingWith() throws {
        let actions: [(String, (SidebarNavigationModel, AppState) -> SidebarNavigationCommand)] = [
            ("]", { nav, _ in nav.moveToAgent(forward: true) }), ("t", { nav, _ in nav.handleOpenBackground() }),
            ("l", { nav, _ in nav.handleCommitL() }), ("enter", { nav, state in nav.handleEnter(appState: state, persist: false) }),
            ("right", { nav, state in nav.handleRightArrow(appState: state, persist: false) }), ("2", { nav, _ in nav.handleDirectSelect(index: 1) }),
        ]
        for (name, act) in actions {
            let (state, nav) = try makeTabState(done: ["local:%2", "local:%3", "linux:%1"], waiting: ["linux:%2"])
            nav.applyFilter(.todo, appState: state)
            let done = nav.rows.compactMap(\.agentItem?.key).filter { $0 != "linux:%2" }
            _ = tab(1, state, nav)
            XCTAssertEqual(state.selectedKey, done[0], name)
            XCTAssertEqual(nav.selectedRowID, "active:\(done[1])", "the cursor went on by itself")
            _ = act(nav, state)
            XCTAssertEqual(nav.selectedRowID, "active:\(done[1])", name)
            _ = tab(1, state, nav)
            XCTAssertEqual(state.selectedKey, "linux:%2", "\(name): who waits comes first again")
        }
    }

    func testTabStartsAgainAtTheTopAfterTheLastOfAList() throws {
        let (state, nav) = try makeTabState(done: ["local:%2", "local:%3", "linux:%1"])
        nav.applyFilter(.todo, appState: state)
        let keys = nav.rows.compactMap(\.agentItem?.key)
        nav.selectRow(id: "active:\(keys[1])")
        _ = tab(1, state, nav)
        XCTAssertEqual(state.selectedKey, keys[2])
        _ = tab(1, state, nav)
        XCTAssertEqual(state.selectedKey, keys[0], "not the one above it, where the cursor went")
    }

    func testTabGoesToAFoldedOneThatWaitsFirstAndInTheList() throws {
        for (filter, isCollapsed) in [(SidebarFilter.all, false), (.all, true), (.working, false), (.todo, false)] {
            let (state, nav) = try makeTabState(done: ["local:%1", "local:%4"], pinned: ["local:%2"])
            // Works for the pinned one, whose children are folded.
            state.snapshots[0].items[2].parentPaneKey = "local:%2"
            state.snapshots[0].items[2].state = .waiting
            state.toggleChildren(of: "local:%2")
            nav.sync(with: state.projection)
            XCTAssertFalse(nav.rows.contains { $0.agentItem?.key == "local:%3" })
            nav.selectRow(id: "item:local:%1")
            state.hiddenStore.setSessionCollapsed("local:work", collapsed: isCollapsed)
            state.hiddenStore.setHostCollapsed("local", collapsed: isCollapsed)
            nav.applyFilter(filter, appState: state)
            if isCollapsed { nav.selectRow(id: "host:local") }
            let row = tab(1, state, nav)
            XCTAssertEqual(state.selectedKey, "local:%3", "\(filter)")
            guard filter == .all else { continue }
            XCTAssertEqual(row, ["item:local:%3"], "the pinned one has it too, but the cursor was in the list")
            XCTAssertTrue(nav.rows.contains { $0.id == "pin:local:%3" })
            XCTAssertFalse(state.hiddenStore.hasAnyCollapsed)

            // The other way round, it stays up there.
            state.toggleChildren(of: "local:%2")
            nav.sync(with: state.projection)
            nav.selectRow(id: "pin:local:%2")
            XCTAssertEqual(tab(1, state, nav), ["pin:local:%3"])
        }
    }

    func testFlattenMoveAndJumpBounds() throws {
        let state = makeFixtureState()
        try state.togglePinned(key: "linux:%10", persist: false)
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // Expected visual order:
        // pinned mirror: linux:%10
        // host: local -> session: local:api -> item: local:%1 (waiting, in place), item: local:%2
        // host: linux -> session: linux:work -> item: linux:%10 (pinned, in place), item: linux:%11
        XCTAssertEqual(nav.rows.map(\.id), [
            "pin:linux:%10",
            "host:local",
            "session:local:api",
            "item:local:%1",
            "item:local:%2",
            "host:linux",
            "session:linux:work",
            "item:linux:%10",
            "item:linux:%11",
        ])
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")

        // Move down visits host:local, session:local:api, then item:local:%1
        let cmd1 = nav.moveDown()
        XCTAssertEqual(nav.selectedRowID, "host:local")
        XCTAssertEqual(cmd1, .stateChanged)

        XCTAssertEqual(nav.moveDown(), .stateChanged)
        XCTAssertEqual(nav.selectedRowID, "session:local:api")

        let cmd2 = nav.moveDown()
        XCTAssertEqual(nav.selectedRowID, "item:local:%1")
        if case let .preview(item) = cmd2 {
            XCTAssertEqual(item.key, "local:%1")
        } else {
            XCTFail("Expected preview command, got \(cmd2)")
        }

        let cmd3 = nav.moveDown()
        XCTAssertEqual(nav.selectedRowID, "item:local:%2")
        if case let .preview(item) = cmd3 {
            XCTAssertEqual(item.key, "local:%2")
        } else {
            XCTFail("Expected preview command, got \(cmd3)")
        }

        // Move down visits host:linux, session:linux:work, item:linux:%10, then item:linux:%11
        XCTAssertEqual(nav.moveDown(), .stateChanged)
        XCTAssertEqual(nav.selectedRowID, "host:linux")
        XCTAssertEqual(nav.moveDown(), .stateChanged)
        XCTAssertEqual(nav.selectedRowID, "session:linux:work")
        let cmd3b = nav.moveDown()
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        if case let .preview(item) = cmd3b {
            XCTAssertEqual(item.key, "linux:%10")
        } else {
            XCTFail("Expected preview command, got \(cmd3b)")
        }

        let cmd4 = nav.moveDown()
        XCTAssertEqual(nav.selectedRowID, "item:linux:%11")
        if case let .preview(item) = cmd4 {
            XCTAssertEqual(item.key, "linux:%11")
        } else {
            XCTFail("Expected preview command, got \(cmd4)")
        }

        // Clamps at bottom item
        XCTAssertEqual(nav.moveDown(), .none)

        // Move up traverses session/host headers in reverse
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "session:linux:work")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "host:linux")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "item:local:%2")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "item:local:%1")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "session:local:api")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "host:local")
        nav.moveUp()
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")
        XCTAssertEqual(nav.moveUp(), .none)

        // Jump bottom & top
        _ = nav.jumpBottom()
        XCTAssertEqual(nav.selectedRowID, "item:linux:%11")
        _ = nav.jumpTop()
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")

        // selectItem highlights matching item without emitting preview
        XCTAssertTrue(nav.selectItem(key: "local:%2"))
        XCTAssertEqual(nav.selectedRowID, "item:local:%2")
        XCTAssertFalse(nav.selectItem(key: "local:%2"))

        // Preserves PINNED selection when activating a pinned item (never jumps down to WORKSPACES).
        _ = nav.selectRow(id: "pin:linux:%10")
        XCTAssertFalse(nav.selectItem(key: "linux:%10"))
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")
    }

    func testEnterLAndTBehaviorOnNodesAndItems() {
        let state = makeFixtureState()
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // On host node: Enter folds, `l` MUST NOT fold, `t` is no-op
        _ = nav.selectRow(id: "host:local")
        XCTAssertEqual(nav.handleCommitL(), .none)
        XCTAssertFalse(state.hiddenStore.isHostCollapsed("local"))
        XCTAssertEqual(nav.handleOpenBackground(), .none)

        _ = nav.handleEnter(appState: state, persist: false)
        XCTAssertTrue(state.hiddenStore.isHostCollapsed("local"))
        // Items inside collapsed host are skipped in flat rows
        XCTAssertFalse(nav.rows.contains(where: { $0.id == "item:local:%2" }))

        // Expand host again via Enter
        _ = nav.handleEnter(appState: state, persist: false)
        XCTAssertFalse(state.hiddenStore.isHostCollapsed("local"))

        // On item row: `l` and Enter commit, `t` opens in background
        _ = nav.selectRow(id: "item:local:%2")
        if case let .openInBackground(item) = nav.handleOpenBackground() {
            XCTAssertEqual(item.key, "local:%2")
        } else {
            XCTFail("Expected openInBackground")
        }
        if case let .commitAndFocus(item) = nav.handleCommitL() {
            XCTAssertEqual(item.key, "local:%2")
        } else {
            XCTFail("Expected commitAndFocus from l")
        }
        if case let .commitAndFocus(item) = nav.handleEnter(appState: state, persist: false) {
            XCTAssertEqual(item.key, "local:%2")
        } else {
            XCTFail("Expected commitAndFocus from Enter")
        }
    }

    func testCollapseLeftRightAndToggleAll() {
        let state = makeFixtureState()
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // `←` on tree item folds parent session and moves cursor to session
        _ = nav.selectRow(id: "item:local:%2")
        _ = nav.handleLeftArrow(appState: state, persist: false)
        XCTAssertTrue(state.hiddenStore.isSessionCollapsed("local:api"))
        XCTAssertEqual(nav.selectedRowID, "session:local:api")

        // `←` on already-collapsed session jumps cursor to parent host
        _ = nav.handleLeftArrow(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "host:local")

        // `→` on expanded host steps into first session; `→` on collapsed session expands it
        _ = nav.handleRightArrow(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "session:local:api")
        _ = nav.handleRightArrow(appState: state, persist: false)
        XCTAssertFalse(state.hiddenStore.isSessionCollapsed("local:api"))

        // `Space`/`z` on item folds parent session
        _ = nav.selectRow(id: "item:local:%2")
        _ = nav.handleToggleCollapse(appState: state, persist: false)
        XCTAssertTrue(state.hiddenStore.isSessionCollapsed("local:api"))

        // `Z` expands all when anything is collapsed
        _ = nav.handleToggleCollapseAll(appState: state, persist: false)
        XCTAssertFalse(state.hiddenStore.hasAnyCollapsed)

        // `Z` collapses all sessions when nothing is collapsed
        _ = nav.handleToggleCollapseAll(appState: state, persist: false)
        XCTAssertTrue(state.hiddenStore.isSessionCollapsed("local:api"))
        XCTAssertTrue(state.hiddenStore.isSessionCollapsed("linux:work"))
    }

    func testTabJumpsToAttentionAndAutoExpandsCollapsedParents() throws {
        let state = makeFixtureState()
        // Mark linux:%10 as waiting and fold linux host + session
        state.snapshots[1].items[0].state = .waiting
        try state.togglePinned(key: "linux:%10", persist: false)
        state.hiddenStore.setHostCollapsed("linux", collapsed: true)
        state.hiddenStore.setSessionCollapsed("linux:work", collapsed: true)

        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // Start on a non-attention item
        _ = nav.selectRow(id: "item:local:%2")
        let firstJump = nav.handleJumpNextAttention(appState: state, persist: false)
        if case let .commitAndFocus(item) = firstJump {
            XCTAssertEqual(item.key, "linux:%10")
        } else {
            XCTFail("Expected jump to pinned waiting item")
        }

        // Next Tab cycles to waiting item local:%1 in place (skipping duplicate item:linux:%10)
        let secondJump = nav.handleJumpNextAttention(appState: state, persist: false)
        if case let .commitAndFocus(item) = secondJump {
            XCTAssertEqual(item.key, "local:%1")
        } else {
            XCTFail("Expected jump to waiting item local:%1")
        }

        // Test auto-expanding a collapsed host/session containing a done/waiting item (e.g. hidden-peek or status transition)
        state.snapshots[1].items[1].state = .waiting
        try state.hidePane(key: "linux:%11", persist: false)
        state.peekHidden = true
        // Manually force collapse flags in a fresh scenario where host is hidden-collapsed is bypassed; verify via handleTogglePin unpinning
        state.peekHidden = false
        try state.undoHide(persist: false)
        state.snapshots[1].items[1].state = .idle
        // Ensure a non-pinned unread waiting item exists and is collapsed in status=byHost:
        // Unpin linux:%10 is unnecessary; verify Tab handles an unhoisted waiting item with collapsed parent.
        let unpinnedState = makeFixtureState()
        unpinnedState.snapshots[1].items[1].state = .waiting
        unpinnedState.hiddenStore.setHostCollapsed("linux", collapsed: true)
        unpinnedState.hiddenStore.setSessionCollapsed("linux:work", collapsed: true)
        let nav2 = SidebarNavigationModel()
        nav2.sync(with: unpinnedState.projection)
        let jumpCmd = nav2.handleJumpNextAttention(appState: unpinnedState, persist: false)
        XCTAssertNotEqual(jumpCmd, .none)
    }

    func testDirectSelectPinFiltersAndGrouping() {
        let state = makeFixtureState()
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // 1..9 selects visible item rows in order (skipping host/session rows)
        // Item rows: [0]=local:%1, [1]=local:%2, [2]=linux:%10, [3]=linux:%11
        let direct = nav.handleDirectSelect(index: 2)
        if case let .commitAndFocus(item) = direct {
            XCTAssertEqual(item.key, "linux:%10")
        } else {
            XCTFail("Expected direct select to commit linux:%10")
        }

        // `p` pins selected item and moves cursor to pinned row
        _ = nav.handleTogglePin(appState: state, persist: false)
        XCTAssertTrue(state.hiddenStore.isPinned("linux:%10"))
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")

        // `s` toggles bare shells
        _ = nav.toggleBareShells(appState: state)
        XCTAssertFalse(state.showBareShells)
        XCTAssertFalse(nav.rows.contains(where: { $0.agentItem?.key == "local:%2" }))
        _ = nav.toggleBareShells(appState: state)
        XCTAssertTrue(state.showBareShells)

        // `b` / `w` / `a` tabs, and the lists by status
        _ = nav.applyFilter(.todo, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), ["active:local:%1"])
        _ = nav.applyFilter(.working, appState: state)
        XCTAssertEqual(nav.rows.map(\.id), ["active:linux:%10"])
        _ = nav.applyFilter(.waiting, appState: state)
        XCTAssertEqual(nav.rows.compactMap(\.agentItem).map(\.key), ["local:%1"])
        _ = nav.applyFilter(.running, appState: state)
        // Pinned running item appears as both top PINNED mirror and in-place WORKSPACES row.
        XCTAssertEqual(nav.rows.map(\.id).filter { $0.hasSuffix(":linux:%10") }, ["pin:linux:%10", "item:linux:%10"])
        _ = nav.applyFilter(.all, appState: state)

        // `f` host filter cycle
        _ = nav.cycleHostFilter(appState: state)
        XCTAssertEqual(state.hostFilter, "local")
        _ = nav.cycleHostFilter(appState: state)
        XCTAssertEqual(state.hostFilter, "linux")
        _ = nav.cycleHostFilter(appState: state)
        XCTAssertEqual(state.hostFilter, "")

        // `o` grouping mode toggle
        _ = nav.toggleGrouping(appState: state)
        XCTAssertEqual(state.groupingMode, .byStatus)
        XCTAssertTrue(nav.rows.contains {
            if case .statusItem = $0 { return true }
            return false
        })
    }

    func testRightTagWidthAdaptationAndIconResolution() {
        let state = makeFixtureState()
        let codexItem = state.snapshots[1].items[0] // linux work:2.1 %10
        let nvimItem = state.snapshots[0].items[1]  // mini api:1.0 %2
        let zshItem = state.snapshots[1].items[1]   // linux work:3.0 %11

        XCTAssertEqual(AgentRowView.rightTag(for: codexItem, sidebarWidth: 240, includeHost: true), "linux·%10")
        XCTAssertEqual(AgentRowView.rightTag(for: codexItem, sidebarWidth: 240, includeHost: false), "%10")

        XCTAssertEqual(AgentRowView.rightTag(for: codexItem, sidebarWidth: 290, includeHost: true), "linux·2.1 %10")
        XCTAssertEqual(AgentRowView.rightTag(for: codexItem, sidebarWidth: 290, includeHost: false), "2.1 %10")

        XCTAssertEqual(AgentRowView.rightTag(for: codexItem, sidebarWidth: 340, includeHost: true), "linux·work:2.1 %10")
        XCTAssertEqual(AgentRowView.rightTag(for: codexItem, sidebarWidth: 340, includeHost: false), "2.1 %10")

        XCTAssertEqual(SidebarIconKind.resolve(for: codexItem), .codex)
        XCTAssertEqual(SidebarIconKind.resolve(for: nvimItem), .editor)
        XCTAssertEqual(SidebarIconKind.resolve(for: zshItem), .shell)

        let agyItem = AgentItem(
            key: "local:%99",
            pane: PaneInfo(hostID: "local", hostLabel: "mini", paneID: "%99", session: "dev", windowIndex: 0, windowName: "agy", paneIndex: 0, fgCommand: "agy"),
            provider: .agy,
            state: .idle,
            displayName: "agy"
        )
        XCTAssertEqual(SidebarIconKind.resolve(for: agyItem), .agy)
        for kind in [SidebarIconKind.agy, .claude, .codex, .pi] {
            XCTAssertNotNil(kind.bundledAssetName)
            XCTAssertNotNil(ProviderIconAssets.image(for: kind), "Expected bundled icon for \(kind.rawValue)")
        }
        XCTAssertNil(SidebarIconKind.opencode.bundledAssetName)
        XCTAssertNil(SidebarIconKind.editor.bundledAssetName)
        XCTAssertNil(SidebarIconKind.shell.bundledAssetName)
    }

    func testSidebarScrollsToKeepSelectionVisibleOnJumpBottomAndTop() throws {
        let host = HostConfig(id: "local", label: "mini", local: true)
        let cfg = NekoxConfig(hosts: [host], showBareShells: true, followDebounceMs: 50)
        let state = AppState(config: cfg, hiddenStore: HiddenStore())
        let items = (0..<35).map { idx in
            AgentItem(
                key: "local:%\(idx)",
                pane: PaneInfo(
                    hostID: "local", hostLabel: "mini", local: true,
                    paneID: "%\(idx)", session: "work", windowIndex: idx, windowName: "win-\(idx)",
                    paneIndex: 0, fgCommand: "claude", cwd: "/tmp/p\(idx)"
                ),
                provider: .claude,
                state: .idle,
                displayName: "Agent \(idx)"
            )
        }
        state.snapshots = [HostSnapshot(host: host, online: true, error: "", items: items)]

        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        let chrome = SidebarChromeState(palette: ThemePresets.crispLight, focusZone: .sidebar, sidebarWidth: 300)
        let sidebar = SidebarView(
            appState: state,
            navModel: nav,
            chromeState: chrome,
            onSelectRow: { _ in },
            onCommitItem: { _, _ in },
            onToggleHost: { _ in },
            onToggleSession: { _ in },
            onFocusSidebar: {},
            onFilterChange: { _ in },
            onToggleBareShells: {},
            onCycleHostFilter: {}
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 280),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let hostView = NSHostingView(rootView: sidebar)
        hostView.sizingOptions = []
        hostView.safeAreaRegions = []
        hostView.frame = NSRect(x: 0, y: 0, width: 300, height: 280)
        window.contentView = hostView
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.close()
        }

        func pump(_ ticks: Int = 5) {
            for _ in 0..<ticks {
                hostView.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        func findVerticalScrollView(in root: NSView) -> NSScrollView? {
            if let sv = root as? NSScrollView,
               let doc = sv.documentView,
               doc.bounds.height > sv.documentVisibleRect.height + 10
            {
                return sv
            }
            for sub in root.subviews {
                if let found = findVerticalScrollView(in: sub) {
                    return found
                }
            }
            return nil
        }

        pump(8)
        guard let scrollView = findVerticalScrollView(in: hostView) else {
            return XCTFail("Expected a vertically scrollable NSScrollView inside SidebarView")
        }
        let initialOriginY = scrollView.documentVisibleRect.origin.y

        _ = nav.jumpBottom()
        pump(8)
        let bottomOriginY = scrollView.documentVisibleRect.origin.y
        XCTAssertGreaterThan(bottomOriginY, initialOriginY + 100, "Expected sidebar to scroll down on jumpBottom()")

        _ = nav.jumpTop()
        pump(8)
        let topOriginY = scrollView.documentVisibleRect.origin.y
        XCTAssertLessThan(topOriginY, bottomOriginY - 100, "Expected sidebar to scroll back up on jumpTop()")

        // An agent read in the terminal leaves the to-do list. The list stays there until the sidebar has the focus.
        for index in state.snapshots[0].items.indices {
            state.snapshots[0].items[index].provider = .claude
            state.snapshots[0].items[index].state = .done
        }
        chrome.focusZone = .terminal
        nav.applyFilter(.todo, appState: state)
        nav.jumpBottom()
        pump(8)
        XCTAssertGreaterThan(scrollView.documentVisibleRect.origin.y, 100)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let last = try XCTUnwrap(nav.selectedRowID)
        state.snapshots[0].items[state.snapshots[0].items.count - 1].state = .idle
        nav.sync(with: state.projection)
        pump(8)
        XCTAssertNotEqual(nav.selectedRowID, last)
        XCTAssertEqual(scrollView.documentVisibleRect.origin.y, 0, accuracy: 1)
        chrome.focusZone = .sidebar
        pump(8)
        XCTAssertGreaterThan(scrollView.documentVisibleRect.origin.y, 100)
    }
}
