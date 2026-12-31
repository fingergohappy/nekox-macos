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
}
