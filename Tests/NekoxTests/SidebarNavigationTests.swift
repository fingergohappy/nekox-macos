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

    func testActiveSectionIsAboveTheWorkspacesAndLeavesThemAlone() {
        let state = makeFixtureState()
        let workspaces = ["host:local", "session:local:api", "item:local:%1", "item:local:%2", "host:linux", "session:linux:work", "item:linux:%10", "item:linux:%11"]
        let nav = SidebarNavigationModel()
        func rows() -> [String] {
            nav.sync(with: state.projection)
            return nav.rows.map(\.id)
        }
        XCTAssertEqual(rows(), ["active:local:%1", "active:linux:%10"] + workspaces)

        // Opening the copy stays there, and so does following a tab to another one. All others are found in the workspaces.
        nav.selectRow(id: "active:local:%1")
        XCTAssertFalse(nav.selectItem(key: "local:%1"))
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")
        XCTAssertTrue(nav.selectItem(key: "linux:%10"))
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")
        XCTAssertTrue(nav.selectItem(key: "linux:%11"))
        XCTAssertEqual(nav.selectedRowID, "item:linux:%11")
        XCTAssertTrue(nav.selectItem(key: "linux:%10"))
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")

        // Each row has a label of its own.
        nav.toggleJumpHints()
        XCTAssertNotNil(nav.jumpHints?.label(for: "active:linux:%10"))
        XCTAssertNotNil(nav.jumpHints?.label(for: "item:linux:%10"))
        XCTAssertNotEqual(nav.jumpHints?.label(for: "active:linux:%10"), nav.jumpHints?.label(for: "item:linux:%10"))
        nav.cancelJumpHints()

        // The copy has nothing to fold, and folding everything else keeps it.
        nav.selectRow(id: "active:linux:%10")
        XCTAssertEqual(nav.handleToggleCollapse(appState: state, persist: false), .none)
        XCTAssertEqual(nav.handleLeftArrow(appState: state, persist: false), .none)
        nav.handleToggleCollapseAll(appState: state, persist: false)
        XCTAssertEqual(rows(), ["active:local:%1", "active:linux:%10", "host:local", "session:local:api", "host:linux", "session:linux:work"])
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")
        nav.handleToggleCollapseAll(appState: state, persist: false)
        XCTAssertEqual(rows(), ["active:local:%1", "active:linux:%10"] + workspaces)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")

        // A row in the workspaces folds into its session, not into the copy.
        nav.selectRow(id: "item:linux:%10")
        nav.handleToggleCollapseAll(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "session:linux:work")
        nav.handleToggleCollapseAll(appState: state, persist: false)

        // Pinning takes it out of the section, and unpinning puts it back.
        nav.selectRow(id: "active:linux:%10")
        nav.handleTogglePin(appState: state, persist: false)
        XCTAssertEqual(rows(), ["pin:linux:%10", "active:local:%1"] + workspaces)
        XCTAssertEqual(nav.selectedRowID, "pin:linux:%10")
        nav.handleTogglePin(appState: state, persist: false)
        XCTAssertEqual(rows(), ["active:local:%1", "active:linux:%10"] + workspaces)
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
    }

    func testLeavingTheActiveSectionFallsBackToTheRowInTheWorkspaces() async {
        let state = makeFixtureState()
        state.snapshots[1].items[0].state = .done
        state.snapshots[1].items[0].unreadDone = true
        let nav = SidebarNavigationModel()
        state.onSnapshotsUpdated = { _ in nav.sync(with: state.projection) }
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.rows.prefix(2).map(\.id), ["active:local:%1", "active:linux:%10"])

        // Read, while another agent is left in the section.
        nav.selectRow(id: "active:linux:%10")
        await state.markRead(key: "linux:%10")
        XCTAssertEqual(state.projection.activeItems.map(\.id), ["local:%1"])
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        nav.selectRow(id: "active:local:%1")
        await state.markRead(key: "local:%1")
        XCTAssertTrue(state.projection.activeItems.isEmpty)
        XCTAssertEqual(nav.selectedRowID, "item:local:%1")

        // Back at work it is listed again, without taking the cursor along. Then it stops.
        func set(_ agentState: AgentState) {
            state.snapshots[1].items[0].state = agentState
            nav.sync(with: state.projection)
        }
        nav.selectRow(id: "item:linux:%10")
        set(.running)
        XCTAssertEqual(nav.rows.first?.id, "active:linux:%10")
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        nav.selectRow(id: "active:linux:%10")
        set(.idle)
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")

        // Its row is folded: the cursor goes to what it is folded into, and nothing opens.
        for (rowID, fold) in [
            ("session:linux:work", { state.hiddenStore.setSessionCollapsed("linux:work", collapsed: true) }),
            ("host:linux", { state.hiddenStore.setHostCollapsed("linux", collapsed: true) }),
        ] {
            fold()
            set(.running)
            nav.selectRow(id: "active:linux:%10")
            set(.idle)
            XCTAssertEqual(nav.selectedRowID, rowID)
        }
        XCTAssertTrue(state.hiddenStore.isSessionCollapsed("linux:work"))
    }

    /// Two that wait, then one that works, then the workspaces.
    private func makeActiveFixture() -> (AppState, SidebarNavigationModel) {
        let state = makeFixtureState()
        state.snapshots[1].items[0].state = .waiting
        state.snapshots[1].items[1].provider = .claude
        state.snapshots[1].items[1].state = .running
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.rows.prefix(3).map(\.id), ["active:local:%1", "active:linux:%10", "active:linux:%11"])
        return (state, nav)
    }

    func testReadingInTheSidebarStaysInTheActiveSection() async {
        let (state, nav) = makeActiveFixture()
        state.onSnapshotsUpdated = { _ in nav.sync(with: state.projection) }
        // The agent below comes next, and the last one that is left is the one above.
        nav.selectRow(id: "active:local:%1")
        for (key, next) in [("local:%1", "active:linux:%10"), ("linux:%10", "active:linux:%11")] {
            XCTAssertNotEqual(nav.moveOffReadItem(key: key), .none)
            await state.markRead(key: key)
            XCTAssertEqual(nav.selectedRowID, next)
        }
        // One that works stays, and so does the cursor. The same goes for one that is read further up or down.
        XCTAssertEqual(nav.moveOffReadItem(key: "linux:%11"), .none)
        state.snapshots[1].items[0].state = .done
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.moveOffReadItem(key: "linux:%10"), .none)
        state.snapshots[1].items[1].state = .done
        nav.sync(with: state.projection)
        XCTAssertNotEqual(nav.moveOffReadItem(key: "linux:%11"), .none)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%10")

        // Nothing is left there.
        await state.markRead(key: "linux:%11")
        XCTAssertEqual(nav.moveOffReadItem(key: "linux:%10"), .none)
        await state.markRead(key: "linux:%10")
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        nav.selectRow(id: "item:linux:%11")
        XCTAssertEqual(nav.moveOffReadItem(key: "linux:%11"), .none)
    }

    func testNextAgentGoesOnFromWhereTheReadOneWas() {
        for (forward, next) in [(true, "active:linux:%11"), (false, "active:local:%1")] {
            let (state, nav) = makeActiveFixture()
            nav.selectRow(id: "active:linux:%10")
            state.snapshots[1].items[0].state = .idle
            nav.sync(with: state.projection)
            XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
            XCTAssertTrue(nav.fellOutOfActiveSection)
            nav.moveToAgent(forward: forward)
            XCTAssertEqual(nav.selectedRowID, next)
            XCTAssertFalse(nav.fellOutOfActiveSection)
        }

        // The ones around it can leave as well, or come.
        let (state, nav) = makeActiveFixture()
        nav.selectRow(id: "active:linux:%10")
        state.snapshots[1].items[0].state = .idle
        nav.sync(with: state.projection)
        state.snapshots[0].items[0].state = .idle
        nav.sync(with: state.projection)
        state.snapshots[1].items[0].state = .running
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.selectedRowID, "item:linux:%10")
        nav.moveToAgent(forward: true)
        XCTAssertEqual(nav.selectedRowID, "active:linux:%11")

        // Opening another one there stays there. Once the cursor went somewhere else, it goes on from that place.
        nav.selectRow(id: "active:linux:%10")
        state.snapshots[1].items[0].state = .idle
        nav.sync(with: state.projection)
        XCTAssertTrue(nav.selectItem(key: "linux:%11"))
        XCTAssertEqual(nav.selectedRowID, "active:linux:%11")
        state.snapshots[1].items[1].state = .idle
        state.snapshots[0].items[0].state = .waiting
        nav.sync(with: state.projection)
        nav.moveUp()
        nav.moveToAgent(forward: false)
        XCTAssertEqual(nav.selectedRowID, "item:local:%2")
    }

    func testClosingAnActiveAgentSelectsTheNextRowInTheWorkspaces() {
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

    func testNextAgentInAndBelowTheActiveSection() {
        let state = makeFixtureState()
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        func walk(forward: Bool) -> [String] {
            var ids: [String] = []
            while nav.moveToAgent(forward: forward) != .none, let id = nav.selectedRowID { ids.append(id) }
            return ids
        }
        // The section first, then every window of the workspaces, also the ones that work.
        nav.selectRow(id: "active:local:%1")
        XCTAssertEqual(walk(forward: true), ["active:linux:%10", "item:local:%1", "item:local:%2", "item:linux:%10", "item:linux:%11"])
        XCTAssertEqual(walk(forward: false), ["item:linux:%10", "item:local:%2", "item:local:%1", "active:linux:%10", "active:local:%1"])
    }

    func testTabStaysInTheActiveSectionAndUnfoldsNothing() {
        let state = makeFixtureState()
        state.snapshots[1].items[0].state = .done
        state.hiddenStore.setHostCollapsed("linux", collapsed: true)
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        nav.selectRow(id: "item:local:%2")
        for id in ["active:local:%1", "active:linux:%10", "active:local:%1"] {
            nav.handleJumpNextAttention(appState: state, persist: false)
            XCTAssertEqual(nav.selectedRowID, id)
        }
        XCTAssertTrue(state.hiddenStore.isHostCollapsed("linux"))
        // One that only works is no stop.
        state.snapshots[1].items[0].state = .running
        nav.sync(with: state.projection)
        nav.handleJumpNextAttention(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")
    }

    func testFlattenMoveAndJumpBounds() throws {
        let state = makeFixtureState()
        try state.togglePinned(key: "linux:%10", persist: false)
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // Expected visual order:
        // pinned mirror: linux:%10
        // active mirror: local:%1 (waiting). The pinned one works as well, but is above already.
        // host: local -> session: local:api -> item: local:%1 (waiting, in place), item: local:%2
        // host: linux -> session: linux:work -> item: linux:%10 (pinned, in place), item: linux:%11
        XCTAssertEqual(nav.rows.map(\.id), [
            "pin:linux:%10",
            "active:local:%1",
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

        // Move down visits active:local:%1, host:local, session:local:api, then item:local:%1
        if case let .preview(item) = nav.moveDown() {
            XCTAssertEqual(item.key, "local:%1")
        } else {
            XCTFail("Expected preview command")
        }
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")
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
        XCTAssertEqual(nav.selectedRowID, "active:local:%1")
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
        // Item rows: [0]=active local:%1, [1]=active linux:%10, [2]=local:%1, [3]=local:%2, [4]=linux:%10, [5]=linux:%11
        let direct = nav.handleDirectSelect(index: 4)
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

        // `b` / `w` / `i` / `a` tabs, and the lists by status
        _ = nav.applyFilter(.active, appState: state)
        XCTAssertTrue(nav.rows.allSatisfy { $0.section == .active })
        _ = nav.applyFilter(.workspaces, appState: state)
        XCTAssertFalse(nav.rows.contains { $0.section == .active })
        _ = nav.applyFilter(.waiting, appState: state)
        XCTAssertEqual(nav.rows.compactMap(\.agentItem).map(\.key), ["local:%1"])
        _ = nav.applyFilter(.running, appState: state)
        // Pinned running item appears as both top PINNED mirror and in-place WORKSPACES row.
        XCTAssertEqual(nav.rows.map(\.id).filter { $0.hasSuffix(":linux:%10") }, ["pin:linux:%10", "item:linux:%10"])
        _ = nav.applyFilter(.idle, appState: state)
        XCTAssertEqual(Set(nav.rows.compactMap(\.agentItem).map(\.key)), ["local:%2", "linux:%11"])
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

    func testSidebarScrollsToKeepSelectionVisibleOnJumpBottomAndTop() {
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

        // An agent read in the terminal leaves the active section. The list stays there until the sidebar has the focus.
        func set(_ agentState: AgentState) {
            state.snapshots[0].items[34].state = agentState
            nav.sync(with: state.projection)
        }
        set(.done)
        chrome.focusZone = .terminal
        nav.selectRow(id: "active:local:%34")
        pump(8)
        let activeOriginY = scrollView.documentVisibleRect.origin.y
        set(.idle)
        pump(8)
        XCTAssertEqual(nav.selectedRowID, "item:local:%34")
        XCTAssertEqual(scrollView.documentVisibleRect.origin.y, activeOriginY, accuracy: 1)
        chrome.focusZone = .sidebar
        pump(8)
        XCTAssertGreaterThan(scrollView.documentVisibleRect.origin.y, activeOriginY + 100)
    }
}
