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
        XCTAssertEqual(proj.statusGroups.map(\.state), [.waiting, .running, .done, .idle])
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
}
