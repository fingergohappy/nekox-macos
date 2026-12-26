import AppKit
import Foundation
@testable import Nekox
import XCTest

@MainActor
final class AppStateTests: XCTestCase {
    private func makeFixtureState() -> AppState {
        let localHost = HostConfig(id: "local", label: "mac", local: true)
        let remoteHost = HostConfig(id: "linux", label: "linux", ssh: "linux")
        let cfg = NekoxConfig(hosts: [localHost, remoteHost], showBareShells: true, followDebounceMs: 50)
        let state = AppState(config: cfg, hiddenStore: HiddenStore())

        let localItems = [
            AgentItem(
                key: "local:%1",
                pane: PaneInfo(hostID: "local", hostLabel: "mac", local: true, paneID: "%1", session: "app", windowIndex: 0, windowName: "claude", cwd: "/tmp/app"),
                provider: .claude,
                state: .waiting,
                displayName: "claude",
                dirName: "app",
                summary: "need approval"
            ),
            AgentItem(
                key: "local:%2",
                pane: PaneInfo(hostID: "local", hostLabel: "mac", local: true, paneID: "%2", session: "app", windowIndex: 1, windowName: "zsh", cwd: "/tmp/app"),
                provider: .shell,
                state: .idle,
                displayName: "zsh",
                dirName: "app"
            ),
        ]
        let remoteItems = [
            AgentItem(
                key: "linux:%10",
                pane: PaneInfo(hostID: "linux", hostLabel: "linux", ssh: "linux", paneID: "%10", session: "api", windowIndex: 0, windowName: "codex", cwd: "/tmp/api"),
                provider: .codex,
                state: .running,
                displayName: "codex",
                dirName: "api"
            ),
            AgentItem(
                key: "linux:%11",
                pane: PaneInfo(hostID: "linux", hostLabel: "linux", ssh: "linux", paneID: "%11", session: "api", windowIndex: 1, windowName: "done-agent", cwd: "/tmp/api"),
                provider: .agy,
                state: .done,
                unreadDone: true,
                displayName: "done-agent",
                dirName: "api"
            ),
        ]

        state.snapshots = [
            HostSnapshot(host: localHost, online: true, items: localItems),
            HostSnapshot(host: remoteHost, online: true, items: remoteItems),
        ]
        return state
    }

    func testProjectionHoistsPinnedAndUnread() throws {
        let state = makeFixtureState()
        try state.togglePinned(key: "linux:%10", persist: false)
        let proj = state.projection

        // Pinned mirrors at the top while staying in place inside WORKSPACES.
        XCTAssertEqual(proj.pinnedItems.map(\.id), ["linux:%10"])
        XCTAssertEqual(proj.unreadItems.map(\.id), ["local:%1", "linux:%11"])
        XCTAssertTrue(proj.hasWaitingUnread)
        XCTAssertEqual(proj.attentionCount, 2)
        // Workspaces stay complete and stable with in-place markers.
        XCTAssertEqual(proj.hostGroups[0].sessions[0].items.map(\.id), ["local:%1", "local:%2"])
        XCTAssertTrue(proj.hostGroups[0].sessions[0].items[0].isUnread)
        XCTAssertFalse(proj.hostGroups[0].sessions[0].items[1].isUnread)
        XCTAssertEqual(proj.hostGroups[1].sessions[0].items.map(\.id), ["linux:%10", "linux:%11"])
        XCTAssertTrue(proj.hostGroups[1].sessions[0].items[0].isPinned)
        XCTAssertTrue(proj.hostGroups[1].sessions[0].items[1].isUnread)
    }

    func testActiveItemsAreCopiesAndTheWorkspacesKeepTheirRows() throws {
        let state = makeFixtureState()
        func active() -> [String] { state.projection.activeItems.map(\.id) }
        func workspaces() -> [[String]] { state.projection.hostGroups.flatMap(\.sessions).map { $0.items.map(\.id) } }
        let everything = [["local:%1", "local:%2"], ["linux:%10", "linux:%11"]]

        // Waiting, then unread, then working. The shell and what is idle are not in it.
        XCTAssertEqual(active(), ["local:%1", "linux:%11", "linux:%10"])
        XCTAssertEqual(state.projection.activeItems.map(\.isUnread), [true, true, false])
        XCTAssertEqual(workspaces(), everything)

        // A pinned one is above the workspaces already.
        try state.togglePinned(key: "linux:%10", persist: false)
        XCTAssertEqual(active(), ["local:%1", "linux:%11"])
        XCTAssertEqual(workspaces(), everything)
        try state.togglePinned(key: "linux:%10", persist: false)

        // Folding the workspaces doesn't matter, hiding does, also while hidden items are shown.
        try state.toggleSessionCollapsed(hostSession: "linux:api", persist: false)
        try state.toggleHostCollapsed(hostID: "local", persist: false)
        XCTAssertEqual(active(), ["local:%1", "linux:%11", "linux:%10"])
        try state.hidePane(key: "linux:%10", persist: false)
        try state.hidePane(key: "local:%1", persist: false)
        XCTAssertEqual(active(), ["linux:%11"])
        state.peekHidden = true
        XCTAssertEqual(active(), ["linux:%11"])
        XCTAssertEqual(state.activeTabItems.map(\.id), ["linux:%11"])
        XCTAssertEqual(workspaces(), everything)
        state.peekHidden = false
        try state.undoHide(persist: false)
        try state.undoHide(persist: false)

        // In a tab of their own they come without the workspaces, and pinned ones are among them.
        state.filter = .active
        state.groupingMode = .byStatus
        try state.togglePinned(key: "linux:%10", persist: false)
        XCTAssertEqual(active(), ["local:%1", "linux:%11", "linux:%10"])
        XCTAssertEqual(workspaces(), [])
        XCTAssertEqual(state.projection.visibleItems.map(\.id), active())
        XCTAssertTrue(state.projection.pinnedItems.isEmpty)
        try state.togglePinned(key: "linux:%10", persist: false)
        state.groupingMode = .byHost
        state.filter = .workspaces
        XCTAssertEqual(workspaces(), everything)

        // Lists that are filtered or grouped by status show the same agents anyway.
        for filter in SidebarFilter.allCases where ![.all, .active].contains(filter) {
            state.filter = filter
            XCTAssertEqual(active(), [], filter.rawValue)
            // The number on the tab is that of the rows it would show.
            XCTAssertEqual(state.activeTabItems.map(\.id), ["local:%1", "linux:%11", "linux:%10"], filter.rawValue)
        }
        state.filter = .all
        state.searchQuery = "approval"
        XCTAssertEqual(active(), [])
        state.searchQuery = ""
        state.groupingMode = .byStatus
        XCTAssertEqual(active(), [])
        state.groupingMode = .byHost
        state.hostFilter = "linux"
        XCTAssertEqual(active(), ["linux:%11", "linux:%10"])
        state.hostFilter = ""

        // Nothing is active, so there is no section.
        for s in state.snapshots.indices {
            for i in state.snapshots[s].items.indices {
                state.snapshots[s].items[i].state = .idle
                state.snapshots[s].items[i].unreadDone = false
            }
        }
        XCTAssertEqual(active(), [])
        XCTAssertEqual(workspaces(), everything)
    }

    func testAnAgentThatPausesStaysActiveForAMoment() async throws {
        let host = HostConfig(id: "mac", label: "mac")
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore())
        state.pauseDelay = .milliseconds(300)
        func set(_ a: AgentState?, provider: AgentProvider = .claude) {
            let items = [("a", a, provider), ("b", .running, .claude)].compactMap { id, agentState, provider in
                agentState.map {
                    AgentItem(
                        key: "mac:\(id)",
                        pane: PaneInfo(hostID: "mac", hostLabel: "mac", paneID: id, session: "work", backendKind: .native),
                        provider: provider, state: $0, displayName: id
                    )
                }
            }
            state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: true, items: items)], windows: [:])
        }
        func active() -> [String] { state.projection.activeItems.map(\.id) }
        func updateAfterPause() async {
            let update = expectation(description: "update")
            state.onSnapshotsUpdated = { _ in update.fulfill() }
            await fulfillment(of: [update], timeout: 5)
            state.onSnapshotsUpdated = nil
        }

        // Nothing moves while it looks idle between two steps.
        for agentState in [AgentState.running, .idle, .running, .idle] {
            set(agentState)
            XCTAssertEqual(active(), ["mac:a", "mac:b"])
            XCTAssertEqual(state.activeTabItems.count, 2)
        }
        set(.idle)
        XCTAssertEqual(active(), ["mac:a", "mac:b"], "it pauses no longer with every update")
        await updateAfterPause()
        XCTAssertEqual(active(), ["mac:b"])
        set(.idle)
        XCTAssertEqual(active(), ["mac:b"], "it did not work since")

        // Done is listed as done, once. Read in its terminal it can go on working, read in the sidebar it is gone.
        for (readInSidebar, left) in [(false, ["mac:a", "mac:b"]), (true, ["mac:b"])] {
            set(.running)
            set(.done)
            XCTAssertEqual(state.projection.activeItems.map(\.isUnread), [true, false])
            if readInSidebar { state.endPause(of: "mac:a") }
            await state.markRead(key: "mac:a")
            XCTAssertEqual(active(), left)
        }

        // The agent quit or its pane is closed: it is forgotten at once, also when another one starts in the same pane.
        var updates = 0
        for gone in [{ set(.idle, provider: .shell) }, { set(nil) }, { state.stopPollingLoop() }] {
            set(.running)
            set(.idle)
            XCTAssertEqual(active(), ["mac:a", "mac:b"])
            gone()
            XCTAssertEqual(active(), ["mac:b"])
            set(.idle)
            XCTAssertEqual(active(), ["mac:b"])
            state.onSnapshotsUpdated = { _ in updates += 1 }
            try await Task.sleep(for: .milliseconds(500))
            state.onSnapshotsUpdated = nil
        }
        XCTAssertEqual(updates, 0, "nothing is left to update")
    }

    func testActiveItemsKeepTheOrderOfTheWorkspaces() {
        let hosts = [HostConfig(id: "b", label: "b"), HostConfig(id: "a", label: "a")]
        let state = AppState(config: NekoxConfig(hosts: hosts, showBareShells: true), hiddenStore: HiddenStore())
        // Neither the names nor the order in which a host reports its windows count.
        func show(_ states: [String: AgentState], reversed: Bool = false) {
            state.snapshots = hosts.map { host in
                let items = (0 ..< 4).map { index in
                    let key = "\(host.id):\(index)"
                    return AgentItem(
                        key: key,
                        pane: PaneInfo(hostID: host.id, hostLabel: host.label, paneID: "\(index)", session: index < 2 ? "x" : "y", windowIndex: index),
                        provider: .claude,
                        state: states[key] ?? .running,
                        displayName: "\(9 - index)"
                    )
                }
                return HostSnapshot(host: host, online: true, items: reversed ? items.reversed() : items)
            }
        }
        func active() -> [String] { state.projection.activeItems.map(\.id) }
        for reversed in [false, true] {
            show([:], reversed: reversed)
            XCTAssertEqual(active(), ["b:0", "b:1", "b:2", "b:3", "a:0", "a:1", "a:2", "a:3"])
            show(["b:3": .waiting, "a:0": .waiting, "b:1": .done, "a:2": .done, "b:2": .idle], reversed: reversed)
            XCTAssertEqual(active(), ["b:3", "a:0", "b:1", "a:2", "b:0", "a:1", "a:3"])
        }
    }

    func testShowBareShellsAndStatusFilterAndSearch() {
        let state = makeFixtureState()

        state.showBareShells = false
        XCTAssertFalse(state.projection.filteredItems.contains { $0.id == "local:%2" })

        state.showBareShells = true
        state.filter = .waiting
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%1"])

        state.filter = .idle
        // Stable workspace order: local:%2 precedes linux:%11.
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%2", "linux:%11"])

        state.filter = .all
        state.searchQuery = "approval"
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%1"])

        state.searchQuery = ""
        state.hostFilter = "linux"
        XCTAssertEqual(state.projection.hostGroups.map(\.id), ["linux"])
    }

    func testPeekHiddenAutoExpandsCollapsedGroupWithHiddenItems() throws {
        let state = makeFixtureState()
        try state.toggleSessionCollapsed(hostSession: "local:app", persist: false)
        try state.hidePane(key: "local:%2", persist: false)

        // When peekHidden is false, hidden item is excluded and collapsed stays collapsed.
        let hiddenProj = state.projection
        XCTAssertFalse(hiddenProj.filteredItems.contains { $0.id == "local:%2" })

        // Turning peekHidden on automatically expands the collapsed session containing the hidden pane.
        state.peekHidden = true
        let peekProj = state.projection
        let localGroup = try XCTUnwrap(peekProj.hostGroups.first { $0.id == "local" })
        let appSession = try XCTUnwrap(localGroup.sessions.first { $0.name == "app" })
        XCTAssertFalse(appSession.isCollapsed)
        let hiddenItem = try XCTUnwrap(appSession.items.first { $0.id == "local:%2" })
        XCTAssertEqual(hiddenItem.hiddenReason, .pane)
    }

    func testGroupingByStatusOrdersByPriority() {
        let state = makeFixtureState()
        state.groupingMode = .byStatus
        let proj = state.projection
        XCTAssertEqual(proj.statusGroups.map(\.state), [.waiting, .done, .running, .idle])
    }

    func testDebouncedPreviewReplacesEarlierSelection() async throws {
        let state = makeFixtureState()
        var received: [String] = []
        state.onPreviewDebounced = { item in
            received.append(item.key)
        }

        let item1 = state.snapshots[0].items[0]
        let item2 = state.snapshots[1].items[0]
        state.schedulePreview(for: item1, debounceOverrideMs: 60)
        try await Task.sleep(for: .milliseconds(15))
        state.schedulePreview(for: item2, debounceOverrideMs: 60)
        try await Task.sleep(for: .milliseconds(140))

        XCTAssertEqual(received, [item2.key])
        XCTAssertEqual(state.previewTargetKey, item2.key)
    }

    func testResolvedDisplayNameUsesAxonSourceOfTruthAndIgnoresLegacyHiddenStoreAndSiliGo() {
        let host = HostConfig(id: "alpha", label: "alpha", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host]), hiddenStore: HiddenStore())

        let axonNamed = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "work", windowName: "old-win", backendKind: .native),
            provider: .claude,
            state: .idle,
            displayName: "axon-name"
        )
        let axonUnnamed = AgentItem(
            key: "alpha:p-2",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-2", session: "work", windowName: "win-fallback", backendKind: .native),
            provider: .shell,
            state: .idle,
            displayName: ""
        )
        let tmuxItem = AgentItem(
            key: "alpha:%1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%1", session: "work", windowName: "tmux-win", backendKind: .tmux),
            provider: .codex,
            state: .idle,
            displayName: "tmux-default"
        )

        state.hiddenStore.setCustomName("stale-local-axon", for: axonNamed.key)
        state.hiddenStore.setCustomName("stale-local-unnamed", for: axonUnnamed.key)
        state.hiddenStore.setCustomName("custom-tmux", for: tmuxItem.key)

        state.updateSiliGoMatches([
            axonNamed.key: SiliGoMatchedSession(sessionID: "s1", shortTitle: "siligo-axon", attached: true),
            axonUnnamed.key: SiliGoMatchedSession(sessionID: "s2", shortTitle: "siligo-unnamed", attached: true),
            tmuxItem.key: SiliGoMatchedSession(sessionID: "s3", shortTitle: "siligo-tmux", attached: true),
        ])

        XCTAssertEqual(state.resolvedDisplayName(for: axonNamed), "axon-name")
        XCTAssertEqual(state.resolvedDisplayName(for: axonUnnamed), "win-fallback")
        XCTAssertEqual(state.resolvedDisplayName(for: tmuxItem), "custom-tmux")

        state.hiddenStore.setCustomName(nil, for: tmuxItem.key)
        XCTAssertEqual(state.resolvedDisplayName(for: tmuxItem), "siligo-tmux")
    }

    func testAxonPinnedProjectionAndToggleCallsPatchAndRollsBackOnError() async throws {
        final class CallRecorder: @unchecked Sendable {
            var calls: [(String, Bool)] = []
            var shouldThrow = false
        }

        let host = HostConfig(id: "alpha", label: "alpha", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host]), hiddenStore: HiddenStore())
        let recorder = CallRecorder()
        state.axonPinPatchHandler = { key, pinned in
            recorder.calls.append((key, pinned))
            if recorder.shouldThrow {
                throw AxonTransportError.httpStatus(code: 500, body: "boom")
            }
        }

        let pinnedItem = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "work", windowName: "w1", backendKind: .native),
            provider: .claude,
            state: .idle,
            displayName: "one",
            pinned: true
        )
        let unpinnedItem = AgentItem(
            key: "alpha:p-2",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-2", session: "work", windowName: "w2", backendKind: .native),
            provider: .codex,
            state: .idle,
            displayName: "two",
            pinned: false
        )
        // Legacy local pin must not pin an Axon-backed item.
        state.hiddenStore.togglePinned(unpinnedItem.key)
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: true, items: [pinnedItem, unpinnedItem])], windows: [:])

        XCTAssertEqual(state.projection.pinnedItems.map(\.id), ["alpha:p-1"])

        // Toggle p-2 -> pinned optimistically without mutating hiddenStore.
        let becamePinned = try state.togglePinned(key: "alpha:p-2", persist: false)
        XCTAssertTrue(becamePinned)
        XCTAssertEqual(state.projection.pinnedItems.map(\.id), ["alpha:p-1", "alpha:p-2"])
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(recorder.calls.count, 1)
        XCTAssertEqual(recorder.calls[0].0, "alpha:p-2")
        XCTAssertTrue(recorder.calls[0].1)

        // Toggle p-1 with failing PATCH -> rolls back to pinned.
        recorder.shouldThrow = true
        let becameUnpinned = try state.togglePinned(key: "alpha:p-1", persist: false)
        XCTAssertFalse(becameUnpinned)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(recorder.calls.count, 2)
        XCTAssertEqual(recorder.calls[1].0, "alpha:p-1")
        XCTAssertFalse(recorder.calls[1].1)
        XCTAssertEqual(state.projection.pinnedItems.map(\.id), ["alpha:p-1", "alpha:p-2"])
        XCTAssertFalse(state.hiddenStore.isPinned("alpha:p-1"))
    }

    func testSidebarFilterShellsAttentionAndWorking() {
        let state = makeFixtureState()

        // .shells must show only bare shells even when showBareShells == false.
        state.showBareShells = false
        state.filter = .shells
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%2"])

        // .waiting returns only confirmation-needed items.
        state.filter = .waiting
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%1"])

        // .unread returns only completed unread items (excludes waiting, running, and idle).
        state.filter = .unread
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["linux:%11"])

        // .attention returns waiting + done/unreadDone (excludes running and idle).
        state.showBareShells = true
        state.filter = .attention
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%1", "linux:%11"])

        // Verify split classification helpers on AgentItem.
        let waitingItem = state.snapshots[0].items[0]
        let unreadDoneItem = state.snapshots[1].items[1]
        let idleWithUnread = AgentItem(
            key: "local:%99",
            pane: PaneInfo(hostID: "local", hostLabel: "mac", local: true, paneID: "%99", session: "app", windowName: "idle-unread"),
            provider: .claude,
            state: .idle,
            unreadDone: true
        )
        XCTAssertTrue(waitingItem.isWaitingForConfirmation)
        XCTAssertFalse(waitingItem.isUnreadCompletion)
        XCTAssertFalse(unreadDoneItem.isWaitingForConfirmation)
        XCTAssertTrue(unreadDoneItem.isUnreadCompletion)
        XCTAssertFalse(idleWithUnread.isWaitingForConfirmation)
        XCTAssertTrue(idleWithUnread.isUnreadCompletion)

        // .running returns only running items.
        state.filter = .running
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["linux:%10"])
    }

    func testLocalTmuxAndAxonAliasMergeIntoSingleHostCard() {
        let localHost = HostConfig(id: "local", label: "mac-box", local: true)
        let axonHost = HostConfig(id: "mac-box", label: "mac-box", local: false)
        let state = AppState(config: NekoxConfig(hosts: [localHost], showBareShells: true), hiddenStore: HiddenStore())

        let axonItem = AgentItem(
            key: "mac-box:p-1",
            pane: PaneInfo(hostID: "mac-box", hostLabel: "mac-box", paneID: "p-1", session: "work", windowIndex: 0, windowName: "agent", backendKind: .native),
            provider: .claude,
            state: .idle,
            displayName: "agent"
        )
        let tmuxItem = AgentItem(
            key: "local:%1",
            pane: PaneInfo(hostID: "local", hostLabel: "mac-box", local: true, paneID: "%1", session: "work", windowIndex: 0, windowName: "shell", backendKind: .tmux),
            provider: .shell,
            state: .idle,
            displayName: "shell"
        )

        // Axon arrives first before the first tmux poll: must still project under canonical "local" host card.
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: axonHost, online: true, items: [axonItem])], windows: [:])
        let earlyProj = state.projection
        XCTAssertEqual(earlyProj.hostGroups.count, 1)
        XCTAssertEqual(earlyProj.hostGroups[0].id, "local")
        XCTAssertTrue(earlyProj.hostGroups[0].online)
        XCTAssertEqual(earlyProj.hostGroups[0].sessions[0].items[0].item.key, "mac-box:p-1")
        XCTAssertEqual(earlyProj.hostGroups[0].sessions[0].items[0].item.pane.hostID, "mac-box")

        // Once tmux arrives for "local", both backends merge into the single host card as distinct sessions.
        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: localHost, online: true, items: [tmuxItem])])
        let mergedProj = state.projection
        XCTAssertEqual(mergedProj.hostGroups.count, 1)
        XCTAssertEqual(mergedProj.hostGroups[0].id, "local")
        XCTAssertEqual(mergedProj.hostGroups[0].sessions.count, 2)
        XCTAssertEqual(mergedProj.hostGroups[0].sessions.filter(\.isAxon).count, 1)
        XCTAssertEqual(mergedProj.hostGroups[0].sessions.filter { !$0.isAxon }.count, 1)

        // Filtering by canonical host ID "local" must retain both items.
        state.hostFilter = "local"
        XCTAssertEqual(Set(state.projection.filteredItems.map(\.id)), Set(["mac-box:p-1", "local:%1"]))
    }

    func testStatusBarSummaryCollectsPendingAndWorkingAndRespectsHiddenRules() throws {
        let state = makeFixtureState()
        // Switching sidebar filter to .shells must NOT hide pending/working agents from the menu bar summary.
        state.filter = .shells
        state.notificationsMuted = true

        let summary = StatusBarController.makeSummary(
            from: state.projection,
            hiddenStore: state.hiddenStore,
            isMuted: state.notificationsMuted
        )
        XCTAssertEqual(summary.waitingItems.map(\.key), ["local:%1"])
        XCTAssertEqual(summary.unreadItems.map(\.key), ["linux:%11"])
        XCTAssertEqual(summary.pendingItems.map(\.key), ["local:%1", "linux:%11"])
        XCTAssertEqual(summary.workingItems.map(\.key), ["linux:%10"])
        XCTAssertEqual(summary.badgeText, "1")
        XCTAssertTrue(summary.isMuted)
        XCTAssertTrue(summary.tooltip.contains("1 Confirm"))
        XCTAssertTrue(summary.tooltip.contains("1 Unread"))
        XCTAssertTrue(summary.tooltip.contains("1 Working"))
        XCTAssertTrue(summary.tooltip.contains("Muted"))

        // Hiding linux:%10 and local:%1 must exclude them from the menu bar counts.
        try state.hidePane(key: "local:%1", persist: false)
        try state.hidePane(key: "linux:%10", persist: false)
        let filtered = StatusBarController.makeSummary(
            from: state.projection,
            hiddenStore: state.hiddenStore,
            isMuted: false
        )
        XCTAssertTrue(filtered.waitingItems.isEmpty)
        XCTAssertEqual(filtered.unreadItems.map(\.key), ["linux:%11"])
        XCTAssertEqual(filtered.pendingItems.map(\.key), ["linux:%11"])
        XCTAssertTrue(filtered.workingItems.isEmpty)
        XCTAssertEqual(filtered.badgeText, "1")
        XCTAssertTrue(filtered.tooltip.contains("1 Unread"))
        XCTAssertFalse(filtered.tooltip.contains("Confirm"))
        XCTAssertFalse(filtered.isMuted)
    }

    func testRunningItemWithStaleUnreadDoneCountsAsWorkingNotPending() {
        let host = HostConfig(id: "local", label: "mac", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore())
        let runningWithStaleUnread = AgentItem(
            key: "local:%9",
            pane: PaneInfo(hostID: "local", hostLabel: "mac", local: true, paneID: "%9", session: "work", windowName: "claude"),
            provider: .claude,
            state: .running,
            unreadDone: true,
            displayName: "claude"
        )
        XCTAssertFalse(runningWithStaleUnread.isWaitingForConfirmation)
        XCTAssertFalse(runningWithStaleUnread.isUnreadCompletion)
        XCTAssertFalse(runningWithStaleUnread.needsAttention)
        state.snapshots = [HostSnapshot(host: host, online: true, items: [runningWithStaleUnread])]

        let summary = StatusBarController.makeSummary(
            from: state.projection,
            hiddenStore: state.hiddenStore,
            isMuted: false
        )
        XCTAssertTrue(summary.waitingItems.isEmpty)
        XCTAssertTrue(summary.unreadItems.isEmpty)
        XCTAssertTrue(summary.pendingItems.isEmpty)
        XCTAssertEqual(summary.workingItems.map(\.key), ["local:%9"])

        state.filter = .waiting
        XCTAssertTrue(state.projection.filteredItems.isEmpty)
        state.filter = .unread
        XCTAssertTrue(state.projection.filteredItems.isEmpty)
        state.filter = .attention
        XCTAssertTrue(state.projection.filteredItems.isEmpty)
        state.filter = .running
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["local:%9"])
    }

    func testResolveLocalAxonHostIDAndMarkReadKeepsNextCursorInUnreadFilter() async {
        let localHost = HostConfig(id: "local", label: "mac-box", local: true)
        let axonHost = HostConfig(id: "mac-box", label: "mac-box", local: false)
        let state = AppState(config: NekoxConfig(hosts: [localHost], showBareShells: true), hiddenStore: HiddenStore())
        let item1 = AgentItem(
            key: "mac-box:p-1",
            pane: PaneInfo(hostID: "mac-box", hostLabel: "mac-box", paneID: "p-1", session: "default", windowName: "a", backendKind: .native),
            provider: .claude,
            state: .done,
            unreadDone: true,
            displayName: "a"
        )
        let item2 = AgentItem(
            key: "mac-box:p-2",
            pane: PaneInfo(hostID: "mac-box", hostLabel: "mac-box", paneID: "p-2", session: "default", windowName: "b", backendKind: .native),
            provider: .codex,
            state: .done,
            unreadDone: true,
            displayName: "b"
        )
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: axonHost, online: true, items: [item1, item2])], windows: [:])
        XCTAssertEqual(state.resolveLocalAxonHostID(), "mac-box")

        state.filter = .unread
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        _ = nav.selectItem(key: "mac-box:p-1", appState: state)
        XCTAssertEqual(nav.selectedItem?.key, "mac-box:p-1")

        await state.markRead(key: "mac-box:p-1")
        nav.sync(with: state.projection)
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["mac-box:p-2"])
        XCTAssertEqual(nav.selectedItem?.key, "mac-box:p-2")
    }

    func testMarkWaitingReadDismissesAxonWaitingUntilStateOrSummaryChanges() async {
        let localHost = HostConfig(id: "local", label: "mac-box", local: true, ssh: "")
        let axonHost = HostConfig(id: "mac-box", label: "mac-box", local: false, ssh: "")
        let state = AppState(config: NekoxConfig(hosts: [localHost]))

        func makeWaiting(summary: String, state agentState: AgentState = .waiting, doneRev: UInt64 = 2) -> AgentItem {
            AgentItem(
                key: "mac-box:p-7",
                pane: PaneInfo(
                    hostID: "mac-box",
                    hostLabel: "mac-box",
                    paneID: "p-7",
                    session: "default",
                    windowName: "confirm",
                    backendKind: .native,
                    doneRev: doneRev
                ),
                provider: .claude,
                state: agentState,
                unreadDone: false,
                displayName: "confirm",
                summary: summary
            )
        }

        state.filter = .waiting
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [makeWaiting(summary: "Delete files? [y/n]")])],
            windows: [:]
        )
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["mac-box:p-7"])

        await state.markRead(key: "mac-box:p-7")
        XCTAssertTrue(state.projection.filteredItems.isEmpty)
        XCTAssertTrue(state.projection.unreadItems.isEmpty)

        // Identical snapshot remains dismissed.
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [makeWaiting(summary: "Delete files? [y/n]")])],
            windows: [:]
        )
        XCTAssertTrue(state.projection.filteredItems.isEmpty)

        // New waiting prompt summary re-surfaces immediately.
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [makeWaiting(summary: "Run deploy? [y/n]")])],
            windows: [:]
        )
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["mac-box:p-7"])

        // Dismiss again, then transition through running -> waiting with the same summary -> re-surfaces.
        await state.markRead(key: "mac-box:p-7")
        XCTAssertTrue(state.projection.filteredItems.isEmpty)
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [makeWaiting(summary: "Run deploy? [y/n]", state: .running)])],
            windows: [:]
        )
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [makeWaiting(summary: "Run deploy? [y/n]", state: .waiting)])],
            windows: [:]
        )
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["mac-box:p-7"])
    }

    func testMarkWaitingReadDismissesTmuxWaitingUntilNewHookTimestamp() async {
        let host = HostConfig(id: "linux", label: "linux", local: false, ssh: "linux")
        let engine = DiscoveryEngine()

        func rawOutput(hookTS: Int64) -> String {
            let sep = DiscoveryScripts.paneFieldSep
            let row = ["%9", "work", "0", "claude", "0", "123", "/dev/pts/1", "claude", "/tmp", "claude", "waiting", "\(hookTS)", "Confirm?"].joined(separator: sep)
            return "\(DiscoveryScripts.markerPanes)\n\(row)\n\(DiscoveryScripts.markerPS)\n"
        }

        let initial = await engine.buildItems(host: host, raw: rawOutput(hookTS: 1000))
        XCTAssertEqual(initial.first?.state, .waiting)

        await engine.markRead(key: "linux:%9")

        let sameTS = await engine.buildItems(host: host, raw: rawOutput(hookTS: 1000))
        XCTAssertEqual(sameTS.first?.state, .idle)

        let newerTS = await engine.buildItems(host: host, raw: rawOutput(hookTS: 1005))
        XCTAssertEqual(newerTS.first?.state, .waiting)
    }

    func testWrappedTmuxPaneDeduplicatedToAxonOnly() {
        let localHost = HostConfig(id: "local", label: "mac-box", local: true, ssh: "")
        let sep = DiscoveryScripts.paneFieldSep

        let row14 = ["%4", "ios", "0", "agy", "0", "100", "/dev/ttys001", "axon", "/tmp", "agy", "idle", "10", "", "mac-box:p-99"].joined(separator: sep)
        let row13 = ["%5", "work", "0", "zsh", "0", "101", "/dev/ttys002", "zsh", "/tmp", "zsh", "idle", "11", ""].joined(separator: sep)
        let parsed = DiscoveryEngine.parseHostOutput(
            host: localHost,
            raw: "\(DiscoveryScripts.markerPanes)\n\(row14)\n\(row13)\n\(DiscoveryScripts.markerPS)\n"
        )
        XCTAssertEqual(parsed.panes.count, 2)
        XCTAssertEqual(parsed.panes[0].wrappedAxonKey, "mac-box:p-99")
        XCTAssertEqual(parsed.panes[1].wrappedAxonKey, "")

        let state = AppState(config: NekoxConfig(hosts: [localHost]))
        let axonHost = HostConfig(id: "mac-box", label: "mac-box", local: false, ssh: "")

        let wrappedTmux = AgentItem(
            key: "local:%4",
            pane: PaneInfo(hostID: "local", hostLabel: "mac-box", local: true, paneID: "%4", session: "ios", windowName: "agy", wrappedAxonKey: "mac-box:p-99"),
            provider: .agy,
            state: .idle,
            displayName: "agy-tmux"
        )
        let plainTmux = AgentItem(
            key: "local:%5",
            pane: PaneInfo(hostID: "local", hostLabel: "mac-box", local: true, paneID: "%5", session: "work", windowName: "zsh"),
            provider: .shell,
            state: .idle,
            displayName: "zsh"
        )
        let samePaneIDTmux = AgentItem(
            key: "local:%6",
            pane: PaneInfo(hostID: "local", hostLabel: "mac-box", local: true, paneID: "%6", session: "work", windowName: "dup"),
            provider: .claude,
            state: .idle,
            displayName: "dup-tmux"
        )
        let axonWrapped = AgentItem(
            key: "mac-box:p-99",
            pane: PaneInfo(hostID: "mac-box", hostLabel: "mac-box", paneID: "p-99", session: "ios", windowName: "agy", backendKind: .native),
            provider: .agy,
            state: .idle,
            displayName: "agy-axon"
        )
        let axonSamePaneID = AgentItem(
            key: "mac-box:%6",
            pane: PaneInfo(hostID: "mac-box", hostLabel: "mac-box", paneID: "%6", session: "work", windowName: "dup", backendKind: .tmux),
            provider: .claude,
            state: .idle,
            displayName: "dup-axon"
        )

        // When Axon counterparts are live, keep only Axon entries + unwrapped tmux panes.
        state.applyTmuxSnapshotsForTesting([
            HostSnapshot(host: localHost, online: true, items: [wrappedTmux, plainTmux, samePaneIDTmux]),
        ])
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [axonWrapped, axonSamePaneID])],
            windows: [:]
        )
        XCTAssertEqual(Set(state.projection.allItems.map(\.key)), Set(["mac-box:p-99", "mac-box:%6", "local:%5"]))

        // When wrapped Axon pane disappears, the tmux pane falls back and becomes visible again.
        state.applyAxonUpdate(
            snapshots: [HostSnapshot(host: axonHost, online: true, items: [])],
            windows: [:]
        )
        XCTAssertEqual(Set(state.projection.allItems.map(\.key)), Set(["local:%4", "local:%5", "local:%6"]))
    }

    func testProjectionDoesNotCrashOnUnnormalizedDuplicateHostIDs() {
        let dupConfig = NekoxConfig(hosts: [
            HostConfig(id: "dup", label: "First"),
            HostConfig(id: "dup", label: "Second"),
        ])
        let state = AppState(config: dupConfig, hiddenStore: HiddenStore())
        // Force duplicate IDs after init to verify projection dictionary safety.
        state.config.hosts = [
            HostConfig(id: "dup", label: "First"),
            HostConfig(id: "dup", label: "Second"),
        ]
        _ = state.projection
        XCTAssertEqual(state.projection.allItems.count, 0)
    }

    func testRefreshNowCoalescesConcurrentCallersAndRunsFollowUpCycle() async {
        final class CountingDiscoveryRunner: ScriptRunning, @unchecked Sendable {
            private let lock = NSLock()
            var callCount = 0
            func runScript(host _: HostConfig, controlDir _: String, script _: String, timeout _: TimeInterval) async throws -> ShellRunResult {
                let n = lock.withLock { () -> Int in
                    callCount += 1
                    return callCount
                }
                if n == 1 {
                    try? await Task.sleep(for: .milliseconds(120))
                }
                return ShellRunResult(stdout: "", stderr: "", exitCode: 0)
            }
            func count() -> Int { lock.withLock { callCount } }
        }

        let runner = CountingDiscoveryRunner()
        let engine = DiscoveryEngine(runner: runner)
        let host = HostConfig(id: "local", label: "mac", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host]), hiddenStore: HiddenStore(), discoveryEngine: engine)

        async let first: Void = state.refreshNow()
        try? await Task.sleep(for: .milliseconds(25))
        async let second: Void = state.refreshNow()
        _ = await (first, second)

        XCTAssertGreaterThanOrEqual(runner.count(), 2, "concurrent refreshNow caller must receive a fresh poll started after its arrival")
    }

    func testTestHostUsesProhibitedActivationPolicyUnderXCTest() {
        XCTAssertEqual(
            NekoxAppDelegate.activationPolicy(for: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]),
            .prohibited
        )
        XCTAssertEqual(NekoxAppDelegate.activationPolicy(for: [:]), .regular)
        XCTAssertEqual(NSApp.activationPolicy(), .prohibited)
    }
}
