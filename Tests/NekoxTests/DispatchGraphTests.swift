import AppKit
import Carbon.HIToolbox
import Foundation
@testable import Nekox
import XCTest

private extension SidebarNavigationModel {
    var listedKeys: [String] { rows.compactMap(\.agentItem?.key) }
}

@MainActor
final class DispatchGraphTests: XCTestCase {
    private func makePane(
        key: String,
        hostID: String = "mac",
        paneID: String,
        name: String,
        provider: AgentProvider = .claude,
        state: AgentState = .idle,
        unreadDone: Bool = false,
        parentPaneKey: String? = nil,
        summary: String = ""
    ) -> AgentItem {
        AgentItem(
            key: key,
            pane: PaneInfo(
                hostID: hostID,
                hostLabel: hostID,
                local: hostID == "mac",
                paneID: paneID,
                session: "work",
                windowName: name,
                backendKind: .native
            ),
            provider: provider,
            state: state,
            unreadDone: unreadDone,
            displayName: name,
            summary: summary,
            parentPaneKey: parentPaneKey
        )
    }

    func testDecodeParentPaneKeyAndDispatchEdgesAndProjectorMerge() throws {
        let paneJSON = """
        {
          "key": "mac:p-child",
          "backend": "native",
          "paneId": "p-child",
          "session": "work",
          "windowId": "w-1",
          "provider": "codex",
          "state": "waiting",
          "unreadDone": false,
          "parentPaneKey": "mac:p-parent"
        }
        """
        let decodedPane = try JSONDecoder().decode(AxonPaneSummary.self, from: Data(paneJSON.utf8))
        XCTAssertEqual(decodedPane.parentPaneKey, "mac:p-parent")
        let item = decodedPane.toAgentItem(hostLabel: "mini")
        XCTAssertEqual(item.parentPaneKey, "mac:p-parent")
        XCTAssertTrue(item.isSpawnedChildAgent)

        let metaJSON = """
        {
          "paneKey": "mac:p-child",
          "displayName": "worker",
          "pinned": false,
          "persisted": false,
          "windowName": "worker",
          "session": "work",
          "parentPaneKey": "mac:p-root"
        }
        """
        let meta = try JSONDecoder().decode(AxonPaneMetaEvent.self, from: Data(metaJSON.utf8))
        XCTAssertEqual(meta.parentPaneKey, "mac:p-root")

        var projector = AxonTopologyProjector()
        projector.replace(with: AxonTopologyResponse(latestSeq: 1, panes: [decodedPane]))
        let env = AxonEventEnvelope(
            seq: 2,
            ts: "2026-12-24T17:18:00Z",
            type: "pane.meta",
            payload: AxonJSONValue(rawData: Data(metaJSON.utf8))
        )
        XCTAssertFalse(projector.apply(env))
        XCTAssertEqual(projector.panesByKey["mac:p-child"]?.parentPaneKey, "mac:p-root")

        let dispatchesJSON = """
        {
          "dispatches": [
            {
              "dispatchId": "d-1",
              "senderNodeId": "mac",
              "senderPaneKey": "mac:p-parent",
              "targetPaneKey": "linux:p-peer",
              "headline": "Fix API",
              "channelId": "c-1",
              "round": 1,
              "status": "delivered",
              "watchClosed": false,
              "createdAt": "2026-12-24T17:00:00Z",
              "updatedAt": "2026-12-24T17:01:00Z"
            },
            {
              "dispatchId": "reply-internal",
              "senderNodeId": "linux",
              "senderPaneKey": "linux:p-peer",
              "targetPaneKey": "mac:p-parent",
              "headline": "internal",
              "status": "delivered",
              "watchClosed": true
            }
          ]
        }
        """
        let resp = try JSONDecoder().decode(AxonDispatchesResponse.self, from: Data(dispatchesJSON.utf8))
        projector.replaceDispatches(resp.dispatches)
        XCTAssertEqual(projector.dispatchEdges.count, 1)
        XCTAssertEqual(projector.dispatchEdges[0].dispatchId, "d-1")
        XCTAssertTrue(projector.dispatchEdges[0].isActive)

        // Incremental WS dispatch.status update preserves metadata while setting watchClosed = true.
        let statusUpdateJSON = """
        {
          "dispatchId": "d-1",
          "status": "completed",
          "watchClosed": true,
          "updatedAt": "2026-12-24T17:05:00Z"
        }
        """
        let statusEnv = AxonEventEnvelope(
            seq: 3,
            ts: "2026-12-24T17:05:00Z",
            type: "dispatch.status",
            payload: AxonJSONValue(rawData: Data(statusUpdateJSON.utf8))
        )
        XCTAssertFalse(projector.apply(statusEnv))
        XCTAssertEqual(projector.dispatchEdges.count, 1)
        XCTAssertEqual(projector.dispatchEdges[0].headline, "Fix API")
        XCTAssertEqual(projector.dispatchEdges[0].senderPaneKey, "mac:p-parent")
        XCTAssertEqual(projector.dispatchEdges[0].status, "completed")
        XCTAssertTrue(projector.dispatchEdges[0].watchClosed)
        XCTAssertFalse(projector.dispatchEdges[0].isActive)

        // Internal reply WS event must be ignored.
        let replyEnv = AxonEventEnvelope(
            seq: 4,
            ts: "2026-12-24T17:06:00Z",
            type: "dispatch.status",
            payload: AxonJSONValue(rawData: Data(#"{"dispatchId":"reply-2","senderPaneKey":"a","targetPaneKey":"b"}"#.utf8))
        )
        XCTAssertFalse(projector.apply(replyEnv))
        XCTAssertEqual(projector.dispatchEdges.count, 1)
    }

    func testChildFoldingSuppressesRoutineUnreadButSurfacesWaiting() {
        let host = HostConfig(id: "mac", label: "mac", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore())

        let parent = makePane(key: "mac:p-1", paneID: "p-1", name: "lead", state: .running)
        let childDone = makePane(key: "mac:p-2", paneID: "p-2", name: "helper-done", state: .done, unreadDone: true, parentPaneKey: "mac:p-1")
        let childWaiting = makePane(key: "mac:p-3", paneID: "p-3", name: "helper-confirm", state: .waiting, parentPaneKey: "mac:p-2", summary: "Allow rm?")
        let peerWindow = makePane(key: "mac:p-4", paneID: "p-4", name: "peer-ios", state: .done, unreadDone: true, parentPaneKey: nil)

        state.snapshots = [HostSnapshot(host: host, online: true, items: [parent, childDone, childWaiting, peerWindow])]

        // Default: children folded under parent; peerWindow stays visible.
        state.filter = .all
        let allProj = state.projection
        XCTAssertEqual(Set(allProj.filteredItems.map(\.id)), Set(["mac:p-1", "mac:p-4"]))
        // Parent summary includes grandchild transitively.
        XCTAssertEqual(allProj.childSummaries["mac:p-1"]?.totalCount, 2)
        XCTAssertEqual(allProj.childSummaries["mac:p-1"]?.waitingCount, 1)
        XCTAssertEqual(allProj.childSummaries["mac:p-1"]?.doneCount, 1)

        // Unread tab suppresses child's routine done, keeps peerWindow.
        state.filter = .unread
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["mac:p-4"])

        // Confirm tab ALWAYS surfaces waiting child agent!
        state.filter = .waiting
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["mac:p-3"])

        // StatusBarSummary suppresses child's done but surfaces waiting child.
        state.filter = .all
        let bar = StatusBarController.makeSummary(
            from: state.projection,
            hiddenStore: state.hiddenStore,
            isMuted: false,
            hideChildAgents: true
        )
        XCTAssertEqual(bar.waitingItems.map(\.key), ["mac:p-3"])
        XCTAssertEqual(bar.unreadItems.map(\.key), ["mac:p-4"])
        XCTAssertEqual(bar.workingItems.map(\.key), ["mac:p-1"])

        // Toggling showChildAgents reveals all children.
        state.showChildAgents = true
        XCTAssertEqual(state.projection.filteredItems.count, 4)

        // NotificationEvaluator suppresses routine child unreadDone while still alerting on child waiting.
        var evaluator = NotificationEvaluator()
        evaluator.prime(items: [
            makePane(key: "mac:p-2", paneID: "p-2", name: "helper-done", state: .running, parentPaneKey: "mac:p-1"),
            makePane(key: "mac:p-3", paneID: "p-3", name: "helper-confirm", state: .running, parentPaneKey: "mac:p-1"),
        ])
        let events = evaluator.evaluate(
            items: [childDone, childWaiting],
            isMuted: false,
            activeKey: nil,
            isAppActive: false,
            hiddenKeys: [],
            suppressedUnreadKeys: Set(["mac:p-2", "mac:p-3"])
        )
        XCTAssertEqual(events.map(\.itemKey), ["mac:p-3"])
        XCTAssertEqual(events.first?.reason, .waiting)
    }

    func testExpandedParentListsChildrenBelowIt() throws {
        let mac = HostConfig(id: "mac", label: "mac", local: true)
        let linux = HostConfig(id: "linux", label: "linux")
        let state = AppState(config: NekoxConfig(hosts: [linux, mac], showBareShells: true), hiddenStore: HiddenStore())
        let nav = SidebarNavigationModel()
        state.snapshots = [
            HostSnapshot(host: linux, online: true, items: [
                makePane(key: "linux:p-1", hostID: "linux", paneID: "p-1", name: "lead", state: .running),
                makePane(key: "linux:p-9", hostID: "linux", paneID: "p-9", name: "other", state: .idle),
            ]),
            HostSnapshot(host: mac, online: true, items: [
                makePane(key: "mac:p-2", paneID: "p-2", name: "review", state: .running, parentPaneKey: "linux:p-1"),
                makePane(key: "mac:p-3", paneID: "p-3", name: "nested", state: .waiting, parentPaneKey: "mac:p-2"),
            ]),
        ]
        func rows() -> [String] {
            nav.sync(with: state.projection)
            return nav.listedKeys
        }
        func depths() -> [Int] { state.projection.hostGroups.flatMap(\.sessions).flatMap(\.items).map(\.depth) }
        XCTAssertEqual(rows(), ["linux:p-1", "mac:p-2", "mac:p-3", "linux:p-9"], "listed without a click")
        XCTAssertEqual(depths(), [0, 1, 2, 0])
        nav.handleToggleChildren(appState: state, key: "mac:p-2")
        nav.handleToggleChildren(appState: state, key: "linux:p-1")
        XCTAssertEqual(rows(), ["linux:p-1", "linux:p-9"])
        nav.selectItem(key: "linux:p-9")
        XCTAssertEqual(nav.handleToggleChildren(appState: state), .none, "no children, nothing to do")

        // The badge works without selecting the row first, and the child may run on another host.
        XCTAssertEqual(nav.handleToggleChildren(appState: state, key: "linux:p-1"), .stateChanged)
        XCTAssertEqual(rows(), ["linux:p-1", "mac:p-2", "linux:p-9"])
        XCTAssertEqual(depths(), [0, 1, 0])
        XCTAssertEqual(nav.selectedItem?.key, "linux:p-9")
        nav.selectItem(key: "mac:p-2")
        XCTAssertEqual(nav.handleToggleChildren(appState: state), .stateChanged)
        XCTAssertEqual(rows(), ["linux:p-1", "mac:p-2", "mac:p-3", "linux:p-9"])
        XCTAssertEqual(depths(), [0, 1, 2, 0])

        // Showing all children must not list any of them twice, in either grouping.
        state.showChildAgents = true
        XCTAssertEqual(rows(), ["linux:p-1", "mac:p-2", "mac:p-3", "linux:p-9"])
        XCTAssertEqual(state.projection.unreadItems.map(\.id), ["mac:p-3"], "a listed child still counts as waiting")
        state.groupingMode = .byStatus
        XCTAssertEqual(rows().sorted(), ["linux:p-1", "linux:p-9", "mac:p-2", "mac:p-3"])
        state.groupingMode = .byHost
        state.showChildAgents = false

        // A pinned parent and its pinned child must not both list the grandchild.
        func togglePins() {
            for key in ["linux:p-1", "mac:p-2"] {
                for s in state.snapshots.indices {
                    for i in state.snapshots[s].items.indices where state.snapshots[s].items[i].key == key {
                        if state.snapshots[s].items[i].isAxonBacked {
                            state.snapshots[s].items[i].pinned.toggle()
                        } else {
                            state.hiddenStore.togglePinned(key)
                        }
                    }
                }
            }
        }
        togglePins()
        XCTAssertEqual(state.projection.pinnedItems.map(\.id).sorted(), ["linux:p-1", "mac:p-2", "mac:p-3"])
        togglePins()

        // Folding from a child selects its parent.
        nav.selectItem(key: "mac:p-3")
        XCTAssertEqual(nav.handleToggleChildren(appState: state), .stateChanged)
        XCTAssertEqual(nav.selectedItem?.key, "mac:p-2")
        nav.handleToggleChildren(appState: state, key: "linux:p-1")
        XCTAssertEqual(nav.selectedItem?.key, "linux:p-1")
        XCTAssertEqual(rows(), ["linux:p-1", "linux:p-9"])
    }

    func testDispatchedChildrenStayListedUntilTheirWindowCloses() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = HostConfig(id: "mac", label: "mac", local: true)
        let linux = HostConfig(id: "linux", label: "linux")
        func makeState() -> AppState {
            AppState(
                config: NekoxConfig(hosts: [mac, linux], showBareShells: true),
                hiddenStore: HiddenStore(fileURL: folder.appendingPathComponent("hidden.json"))
            )
        }
        var state = makeState()
        let nav = SidebarNavigationModel()
        let lead = makePane(key: "mac:lead", paneID: "lead", name: "lead", state: .running)
        let shell = makePane(key: "mac:build", paneID: "build", name: "build", provider: .shell, parentPaneKey: "mac:lead")
        let opened = makePane(key: "linux:review", hostID: "linux", paneID: "review", name: "review", state: .running, parentPaneKey: "mac:lead")
        var peer = makePane(key: "mac:peer", paneID: "peer", name: "peer", state: .running, parentPaneKey: "mac:lead")
        func show(_ macItems: [AgentItem], _ linuxItems: [AgentItem], linuxOnline: Bool = true) {
            state.applyAxonUpdate(snapshots: [
                HostSnapshot(host: mac, online: true, items: macItems),
                HostSnapshot(host: linux, online: linuxOnline, items: linuxItems),
            ], windows: [:])
            nav.sync(with: state.projection)
        }
        func edge(_ id: String, _ from: String, _ to: String, done: Bool = false, ago: TimeInterval = 60) -> AxonDispatchEdge {
            let time = Date(timeIntervalSinceNow: -ago).ISO8601Format()
            return AxonDispatchEdge(
                dispatchId: id, senderPaneKey: from, targetPaneKey: to, headline: "task \(id)",
                status: "delivered", watchClosed: done, createdAt: time, updatedAt: time
            )
        }
        func rows() -> [String] {
            nav.sync(with: state.projection)
            return nav.listedKeys
        }

        // A shell the lead opened is no child agent, and reporting back doesn't put the lead below its child.
        show([lead, shell, peer], [opened])
        XCTAssertEqual(state.projection.childSummaries["mac:lead"]?.totalCount, 2)
        nav.handleToggleChildren(appState: state, key: "mac:lead")
        state.applyAxonDispatches([
            edge("1", "mac:lead", "linux:review"),
            edge("2", "mac:lead", "mac:peer"),
            edge("3", "linux:review", "mac:lead", ago: 30),
            edge("4", "mac:peer", "mac:old", done: true, ago: 25 * 3600),
        ])
        XCTAssertEqual(state.projection.childSummaries["mac:lead"]?.totalCount, 2)
        XCTAssertNil(state.projection.childSummaries["linux:review"])
        XCTAssertNil(state.projection.childSummaries["mac:peer"], "too long ago")

        // Focusing a folded one selects the lead.
        nav.selectItem(key: "mac:peer")
        XCTAssertEqual(rows(), ["mac:lead"])
        XCTAssertEqual(nav.selectedItem?.key, "mac:lead", "the selection goes with the folded row")
        nav.selectItem(key: "mac:peer")
        XCTAssertEqual(nav.selectedItem?.key, "mac:lead")
        nav.handleToggleChildren(appState: state)
        XCTAssertEqual(rows().sorted(), ["linux:review", "mac:lead", "mac:peer"])
        XCTAssertEqual(rows().first, "mac:lead")
        nav.selectItem(key: "mac:peer")
        XCTAssertEqual(nav.selectedItem?.key, "mac:peer")
        nav.handleToggleChildren(appState: state)
        XCTAssertEqual(nav.selectedItem?.key, "mac:lead")

        // It is never lost: not in the attention lists, and not when the lead has no row.
        peer.state = .waiting
        show([lead, shell, peer], [opened])
        state.filter = .waiting
        XCTAssertEqual(rows(), ["mac:peer"])
        state.filter = .all
        show([shell, peer], [opened])
        XCTAssertTrue(rows().contains("mac:peer"))
        peer.state = .running
        show([lead, shell, peer], [opened])
        XCTAssertEqual(rows(), ["mac:lead"])

        // A later dispatch from another agent doesn't move a window away from the one that opened it.
        state.applyAxonDispatches([
            edge("1", "mac:lead", "linux:review"), edge("2", "mac:lead", "mac:peer"), edge("5", "mac:peer", "linux:review", ago: 20),
        ])
        XCTAssertEqual(state.projection.parentKeys, ["mac:peer": "mac:lead", "linux:review": "mac:lead"])

        // An offline host says nothing about its windows.
        show([lead, shell, peer], [], linuxOnline: false)
        XCTAssertNotNil(state.childHistory.records["linux:review"])

        // A finished one stays as long as its window. Closing it takes the row and the record away at once.
        nav.handleToggleChildren(appState: state, key: "mac:lead")
        state.applyAxonDispatches([edge("1", "mac:lead", "linux:review", done: true, ago: 5), edge("2", "mac:lead", "mac:peer", done: true)])
        show([lead, shell, peer], [opened])
        XCTAssertEqual(rows(), ["mac:lead", "mac:peer", "linux:review"])
        XCTAssertNotNil(state.childHistory.records["linux:review"]?.finishedAt)
        show([lead, shell, peer], [])
        XCTAssertEqual(rows(), ["mac:lead", "mac:peer"])
        state = makeState()
        show([lead, shell, peer], [])
        XCTAssertEqual(rows(), ["mac:lead", "mac:peer"])
        XCTAssertEqual(Set(state.childHistory.records.keys), ["mac:peer"])

        // An agent that quit leaves a shell in its window, which is no child agent.
        var quit = peer
        quit.provider = .shell
        show([lead, shell, quit], [])
        XCTAssertEqual(rows(), ["mac:lead"])
        XCTAssertTrue(state.childHistory.records.isEmpty)
        show([lead, shell, peer], [])
        state.applyAxonDispatches([edge("2", "mac:lead", "mac:peer", done: true)])
        XCTAssertEqual(rows(), ["mac:lead", "mac:peer"])

        // A day later the finished task is gone. The window goes back to whoever opened it.
        let tomorrow = Date(timeIntervalSinceNow: 25 * 3600)
        var history = state.childHistory
        XCTAssertTrue(history.update(items: [lead, shell, peer], openers: [:], edges: [], isOnline: { _ in true }, now: tomorrow))
        XCTAssertTrue(history.records.isEmpty)
        history = state.childHistory
        XCTAssertTrue(history.update(
            items: [lead, shell, peer], openers: ["mac:peer": "mac:build"], edges: [], isOnline: { _ in true }, now: tomorrow
        ))
        XCTAssertEqual(history.records.mapValues(\.parent), ["mac:peer": "mac:build"])
        peer.displayName = "new title"
        XCTAssertFalse(history.update(
            items: [lead, shell, peer], openers: ["mac:peer": "mac:build"], edges: [], isOnline: { _ in true }, now: tomorrow
        ), "nothing changed")
    }

    func testAFoldedWindowIsNeverOutOfReach() throws {
        let local = HostConfig(id: "local", label: "mini", local: true)
        let linux = HostConfig(id: "linux", label: "linux")
        let state = AppState(config: NekoxConfig(hosts: [local, linux], showBareShells: true), hiddenStore: HiddenStore())
        let nav = SidebarNavigationModel()
        let lead = makePane(key: "mini:lead", hostID: "mini", paneID: "lead", name: "lead", state: .running)
        var peer = makePane(key: "linux:peer", hostID: "linux", paneID: "peer", name: "peer", state: .running, parentPaneKey: "mini:lead")
        var opened = makePane(key: "linux:opened", hostID: "linux", paneID: "opened", name: "opened", state: .running, parentPaneKey: "mini:lead")
        let shell = makePane(key: "linux:build", hostID: "linux", paneID: "build", name: "build", provider: .shell, parentPaneKey: "mini:lead")
        func show(_ leads: [AgentItem]) {
            state.applyAxonUpdate(snapshots: [
                HostSnapshot(host: HostConfig(id: "mini", label: "mini"), online: true, items: leads),
                HostSnapshot(host: linux, online: true, items: [peer, opened, shell]),
            ], windows: [:])
        }
        func rows() -> Set<String> {
            nav.sync(with: state.projection)
            return Set(nav.listedKeys)
        }
        // The rows built while the snapshots change already know who works for whom.
        state.onSnapshotsUpdated = { _ in nav.sync(with: state.projection) }
        show([lead])
        XCTAssertEqual(nav.listedKeys, [lead.key, peer.key, opened.key])
        nav.handleToggleChildren(appState: state, key: lead.key)
        XCTAssertEqual(rows(), [lead.key])

        // Tab goes to a folded window that waits, and unfolds it.
        peer.state = .waiting
        show([lead])
        state.hiddenStore.setSessionCollapsed("local:axon:work", collapsed: true)
        XCTAssertEqual(rows(), [])
        guard case let .commitAndFocus(item) = nav.handleJumpNextAttention(appState: state, persist: false) else { return XCTFail("nothing to jump to") }
        XCTAssertEqual(item.key, peer.key)
        XCTAssertEqual(nav.selectedRowID, "item:\(peer.key)")
        XCTAssertEqual(rows(), [lead.key, peer.key, opened.key])
        nav.handleToggleChildren(appState: state, key: lead.key)
        state.hiddenStore.setSessionCollapsed("local:axon:work", collapsed: true)
        state.groupingMode = .byStatus
        XCTAssertEqual(rows(), [lead.key])
        guard case .commitAndFocus = nav.handleJumpNextAttention(appState: state, persist: false) else { return XCTFail("nothing to jump to") }
        XCTAssertEqual(nav.selectedRowID, "sitem:\(peer.key)")
        state.groupingMode = .byHost
        nav.handleToggleChildren(appState: state, key: lead.key)
        // A jump from a search or a notification unfolds it as well: once it is read, only that row is left.
        XCTAssertEqual(rows(), [])
        nav.selectItem(key: peer.key, appState: state)
        XCTAssertEqual(rows(), [lead.key, peer.key, opened.key])
        XCTAssertEqual(nav.selectedItem?.key, peer.key)
        nav.handleToggleChildren(appState: state, key: lead.key)

        // A waiting child an agent opened is in both lists of what needs attention.
        opened.state = .waiting
        show([lead])
        for filter in [SidebarFilter.waiting, .attention] {
            state.filter = filter
            XCTAssertEqual(rows(), [peer.key, opened.key], "\(filter)")
        }
        state.filter = .all
        XCTAssertEqual(rows(), [lead.key])

        // Without the lead's row there is nothing to unfold them from. The shell it opened stays out.
        state.hiddenStore.addRule(.host, value: "local")
        XCTAssertEqual(rows(), [peer.key, opened.key])
        state.hiddenStore.setSessionCollapsed("linux:axon:work", collapsed: true)
        XCTAssertEqual(rows(), [])
        nav.selectItem(key: peer.key, appState: state)
        XCTAssertEqual(nav.selectedItem?.key, peer.key, "a jump opens the session it is in")
        state.hiddenStore.removeRule(.host, value: "local")
        show([])
        XCTAssertEqual(rows(), [peer.key, opened.key])
    }

    func testEveryAgentHasARowOrOneToUnfoldItFrom() throws {
        let mac = HostConfig(id: "mac", label: "mac", local: true)
        let state = AppState(config: NekoxConfig(hosts: [mac], showBareShells: true), hiddenStore: HiddenStore())
        let nav = SidebarNavigationModel()
        func show(_ items: [AgentItem]) { state.snapshots = [HostSnapshot(host: mac, online: true, items: items)] }
        func rows() -> [String] {
            nav.sync(with: state.projection)
            return nav.listedKeys.sorted()
        }
        func pane(_ id: String, _ agentState: AgentState = .running, parent: String? = nil) -> AgentItem {
            makePane(key: "mac:\(id)", paneID: id, name: id, state: agentState, parentPaneKey: parent.map { "mac:\($0)" })
        }

        // The lead waits for its child: the list of running agents has only the child.
        show([pane("a", .idle), pane("b", parent: "a"), pane("c", parent: "b")])
        XCTAssertEqual(rows(), ["mac:a", "mac:b", "mac:c"])
        nav.handleToggleChildren(appState: state, key: "mac:b")
        nav.handleToggleChildren(appState: state, key: "mac:a")
        XCTAssertEqual(rows(), ["mac:a"])
        state.filter = .running
        XCTAssertEqual(rows(), ["mac:b"])
        XCTAssertEqual(nav.handleToggleChildren(appState: state, key: "mac:b"), .stateChanged)
        XCTAssertEqual(rows(), ["mac:b", "mac:c"])
        nav.handleToggleChildren(appState: state, key: "mac:b")
        state.filter = .all

        // A list of running agents has no others in it, and none is lost because of that.
        show([pane("a"), pane("b", .idle, parent: "a"), pane("c", parent: "b"), pane("d", parent: "c"), pane("e", .idle, parent: "c")])
        nav.handleToggleChildren(appState: state, key: "mac:a")
        state.filter = .running
        XCTAssertEqual(rows(), ["mac:a", "mac:c", "mac:d"])
        XCTAssertNil(state.projection.childSummaries["mac:a"])
        state.filter = .all
        nav.handleToggleChildren(appState: state, key: "mac:a")

        // Hiding the one in the middle leaves nothing to unfold the last one from.
        show([pane("a"), pane("b", parent: "a"), pane("c", parent: "b")])
        XCTAssertEqual(rows(), ["mac:a"])
        state.hiddenStore.addRule(.pane, value: "mac:b")
        XCTAssertEqual(rows(), ["mac:a", "mac:c"])
        XCTAssertNil(state.projection.childSummaries["mac:a"], "no badge that unfolds nothing")
        state.filter = .running
        XCTAssertEqual(rows(), ["mac:a", "mac:c"])
        state.filter = .all
        state.hiddenStore.removeRule(.pane, value: "mac:b")

        // Two that name each other, whichever is unfolded.
        show([pane("a", parent: "b"), pane("b", parent: "a"), pane("c", parent: "b")])
        XCTAssertEqual(rows(), ["mac:a"])
        nav.handleToggleChildren(appState: state, key: "mac:b")
        XCTAssertEqual(rows(), ["mac:a"])
        nav.handleToggleChildren(appState: state, key: "mac:a")
        XCTAssertEqual(rows(), ["mac:a", "mac:b", "mac:c"])
    }

    // Two windows the user opened stay on their own when one gives the other a task.
    func testADispatchDoesNotMakeAChild() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        // Written by the version that took it for one.
        try Data("""
        {"expanded": ["mac:a"], "records": [{"parent": "mac:a", "child": "mac:b", "title": "b", "headline": "handover", "provider": "claude",
        "hostID": "mac", "hostLabel": "mac", "session": "work"}]}
        """.utf8).write(to: file)
        var history = ChildHistory(fileURL: file)
        XCTAssertEqual(history.records.count, 1)
        let a = makePane(key: "mac:a", paneID: "a", name: "a", state: .running)
        let b = makePane(key: "mac:b", paneID: "b", name: "b", state: .running)
        let c = makePane(key: "mac:c", paneID: "c", name: "c", state: .running, parentPaneKey: "mac:b")
        let time = Date().ISO8601Format()
        let edges = [AxonDispatchEdge(dispatchId: "1", senderPaneKey: "mac:a", targetPaneKey: "mac:b", status: "delivered", createdAt: time, updatedAt: time)]
        XCTAssertTrue(history.update(items: [a, b, c], openers: ["mac:c": "mac:b"], edges: edges, isOnline: { _ in true }))
        XCTAssertEqual(history.records.mapValues(\.parent), ["mac:c": "mac:b"])

        let host = HostConfig(id: "mac", label: "mac", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore())
        let nav = SidebarNavigationModel()
        state.applyAxonDispatches(edges)
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: true, items: [a, b, c])], windows: [:])
        func rows() -> [String] {
            nav.sync(with: state.projection)
            return nav.listedKeys
        }
        XCTAssertEqual(rows(), ["mac:a", "mac:b", "mac:c"])
        XCTAssertNil(state.projection.childSummaries["mac:a"])

        // `z` folds the children, from the parent or from a child, before it folds the session.
        nav.selectRow(id: "item:mac:c")
        XCTAssertEqual(nav.handleToggleCollapse(appState: state, persist: false), .stateChanged)
        XCTAssertEqual(rows(), ["mac:a", "mac:b"])
        XCTAssertEqual(nav.selectedItem?.key, "mac:b")
        nav.handleToggleCollapse(appState: state, persist: false)
        XCTAssertEqual(rows(), ["mac:a", "mac:b", "mac:c"])
        nav.selectItem(key: "mac:a")
        nav.handleToggleCollapse(appState: state, persist: false)
        XCTAssertEqual(rows(), [])
        XCTAssertEqual(nav.selectedRowID, "session:mac:axon:work")
        nav.handleToggleCollapse(appState: state, persist: false)
        XCTAssertEqual(rows(), ["mac:a", "mac:b", "mac:c"])
        nav.selectItem(key: "mac:c")
        XCTAssertEqual(nav.handleLeftArrow(appState: state, persist: false), .stateChanged)
        XCTAssertEqual(rows(), [])
    }

    private func agent(
        _ key: String, _ state: AgentState = .running, parent: String? = nil, provider: AgentProvider = .claude, pinned: Bool = false
    ) -> AgentItem {
        let host = String(key.prefix { $0 != ":" }), id = String(key.dropFirst(host.count + 1))
        var item = AgentItem(
            key: key,
            pane: PaneInfo(hostID: host, hostLabel: host, paneID: id, session: "work", windowName: id, backendKind: .native),
            provider: provider, state: state, displayName: id, parentPaneKey: parent
        )
        item.pinned = pinned
        return item
    }

    private func sidebar(_ items: [AgentItem], hosts: [HostConfig] = [HostConfig(id: "mac", label: "mac")]) -> (AppState, SidebarNavigationModel) {
        let state = AppState(config: NekoxConfig(hosts: hosts, showBareShells: true), hiddenStore: HiddenStore())
        let snapshots = Dictionary(grouping: items, by: \.pane.hostID).sorted { $0.key < $1.key }.map {
            HostSnapshot(host: HostConfig(id: $0.key, label: $0.key), online: true, items: $0.value)
        }
        state.applyAxonUpdate(snapshots: snapshots, windows: [:])
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        return (state, nav)
    }

    private func tree(_ state: AppState) -> [String] {
        state.projection.hostGroups.flatMap(\.sessions).flatMap(\.items).map { String(repeating: ">", count: $0.depth) + $0.id }
    }

    // Lists that show every match keep the children where they are, and say so by having nothing to fold.
    func testNothingFoldsInListsThatShowEveryMatch() {
        let (state, nav) = sidebar([agent("mac:a", .waiting), agent("mac:b", .waiting, parent: "mac:a")])
        XCTAssertTrue(state.toggleChildren(of: "mac:a"))
        XCTAssertEqual(tree(state), ["mac:a"])
        XCTAssertTrue(state.projection.hasWaitingUnread, "the folded one waits as well")
        XCTAssertEqual(state.projection.unreadItems.map(\.id).sorted(), ["mac:a", "mac:b"])
        let changes: [(String, (Bool) -> Void)] = [
            ("waiting", { state.filter = $0 ? .waiting : .all }),
            ("children", { state.showChildAgents = $0 }),
            ("hidden", { state.peekHidden = $0 }),
        ]
        for (name, change) in changes {
            change(true)
            XCTAssertEqual(tree(state), ["mac:a", ">mac:b"], name)
            XCTAssertTrue(state.projection.childSummaries.isEmpty, name)
            XCTAssertFalse(state.toggleChildren(of: "mac:a"), name)
            change(false)
        }
        state.searchQuery = "work"
        XCTAssertFalse(state.toggleChildren(of: "mac:a"))
        state.searchQuery = ""
        XCTAssertEqual(tree(state), ["mac:a"], "still folded where it was")

        // Folded in one list, and without children in another: `z` folds the session there.
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "mac", label: "mac"), online: true, items: [
            agent("mac:a"), agent("mac:b", .idle, parent: "mac:a"),
        ])], windows: [:])
        state.filter = .running
        nav.sync(with: state.projection)
        nav.selectItem(key: "mac:a")
        nav.handleToggleCollapse(appState: state, persist: false)
        XCTAssertEqual(nav.selectedRowID, "session:mac:axon:work")
        XCTAssertEqual(state.foldedParentKeys, ["mac:a"])
    }

    func testChildrenFollowTheHostFilterAndHiddenHosts() {
        let hosts = [HostConfig(id: "linux", label: "linux"), HostConfig(id: "local", label: "mini", local: true)]
        let (state, _) = sidebar([agent("linux:lead"), agent("mini:worker", parent: "linux:lead"), agent("mini:own", .waiting)], hosts: hosts)
        XCTAssertEqual(state.canonicalHostID(for: "mini"), "local")
        XCTAssertEqual(tree(state), ["linux:lead", ">mini:worker", "mini:own"])
        XCTAssertEqual(state.projection.hostGroups.map(\.totalItemCount), [2, 1])
        XCTAssertEqual(state.projection.hostGroups.map(\.runCount), [2, 0])
        state.hostFilter = "linux"
        XCTAssertEqual(tree(state), ["linux:lead"])
        state.hostFilter = "local"
        XCTAssertEqual(tree(state), ["mini:own", "mini:worker"])
        state.hostFilter = ""
        state.hiddenStore.addRule(.host, value: "local")
        XCTAssertEqual(tree(state), ["linux:lead"])
        XCTAssertTrue(state.projection.unreadItems.isEmpty)
        state.peekHidden = true
        XCTAssertEqual(tree(state), ["linux:lead", ">mini:worker", "mini:own"])

        // One that closed is gone from every list.
        let (later, _) = sidebar([agent("linux:lead"), agent("mini:worker", parent: "linux:lead"), agent("mini:own")], hosts: hosts)
        later.applyAxonUpdate(snapshots: [
            HostSnapshot(host: hosts[0], online: true, items: [agent("linux:lead")]),
            HostSnapshot(host: HostConfig(id: "mini", label: "mini"), online: true, items: [agent("mini:own")]),
        ], windows: [:])
        XCTAssertEqual(tree(later), ["linux:lead", "mini:own"])
        later.hostFilter = "linux"
        XCTAssertEqual(tree(later), ["linux:lead"])
        XCTAssertTrue(later.projection.childSummaries.isEmpty)
    }

    func testPanesOfASplitWindowAreDrawnTogether() {
        func pane(_ key: String, _ window: String, parent: String? = nil) -> AgentItem {
            var item = agent(key, parent: parent)
            item.pane.windowID = window
            return item
        }
        func blocks(_ items: [AgentItem]) -> [[String]] {
            let (state, _) = sidebar(items, hosts: [HostConfig(id: "mac", label: "mac"), HostConfig(id: "mini", label: "mini")])
            return state.projection.hostGroups.flatMap(\.sessions).flatMap { SidebarRowBlock.blocks(of: $0.items) }.map { block in
                XCTAssertEqual(block.isSplit, block.rows.count > 1)
                return block.rows.map { String($0.id.suffix(1)) }
            }
        }
        // What the first pane opened stays below it, inside of the box.
        XCTAssertEqual(blocks([pane("mac:a", "1"), pane("mac:b", "1"), pane("mac:c", "2"), pane("mini:x", "9", parent: "mac:a")]), [["a", "x", "b"], ["c"]])
        // A child in the window of its parent is a pane of it. One in a window of its own is not.
        XCTAssertEqual(blocks([pane("mac:a", "1"), pane("mac:b", "1", parent: "mac:a")]), [["a", "b"]])
        XCTAssertEqual(blocks([pane("mac:a", "1"), pane("mac:b", "2", parent: "mac:a"), pane("mac:c", "2", parent: "mac:a")]), [["a"], ["b", "c"]])
        // What the last pane opened is in the box as well, and a split among it has a box of its own.
        let nested = [
            pane("mac:a", "1"), pane("mac:b", "1"), pane("mini:x", "9", parent: "mac:b"), pane("mini:y", "9", parent: "mac:b"),
            pane("mini:z", "8", parent: "mac:b"),
        ]
        XCTAssertEqual(blocks(nested), [["a", "b", "x", "y", "z"]])
        let (state, _) = sidebar(nested, hosts: [HostConfig(id: "mac", label: "mac"), HostConfig(id: "mini", label: "mini")])
        let parts = state.projection.hostGroups.flatMap(\.sessions).flatMap { SidebarRowBlock.blocks(of: $0.items) }.flatMap(\.parts)
        XCTAssertEqual(parts.map { $0.rows.map { String($0.id.suffix(1)) } }, [["a"], ["b"], ["x", "y"], ["z"]])
        XCTAssertEqual(parts.map(\.isSplit), [false, false, true, false])
        // Only one pane is listed, so there is nothing to put into a box.
        var tmux = agent("mac:a")
        tmux.pane.windowPaneCount = 2
        tmux.pane.backendKind = .tmux
        XCTAssertNotNil(tmux.pane.windowKey)
        XCTAssertEqual(blocks([tmux]), [["a"]])
        // The same window ID on another host, or none at all, is no split.
        XCTAssertEqual(blocks([pane("mac:a", "1"), pane("mini:b", "1")]), [["a"], ["b"]])
        XCTAssertEqual(blocks([pane("mac:a", ""), pane("mac:b", "")]), [["a"], ["b"]])
    }

    func testAShellIsNoParent() {
        let (state, _) = sidebar([
            agent("mac:s", .idle, provider: .shell), agent("mac:a", parent: "mac:s"),
            agent("mac:t", .idle, parent: "mac:a", provider: .shell), agent("mac:u", parent: "mac:t"), agent("mac:v", parent: "mac:gone"),
        ])
        XCTAssertEqual(state.projection.parentKeys, ["mac:u": "mac:a", "mac:v": "mac:gone"])
        XCTAssertEqual(tree(state), ["mac:a", ">mac:u", "mac:s", "mac:v"])

        // So the user hears of it when it is done, unlike of a child.
        let (done, _) = sidebar([
            agent("mac:s", .idle, provider: .shell), agent("mac:a", .done, parent: "mac:s"), agent("mac:b", .done, parent: "mac:a"),
        ])
        XCTAssertEqual(done.projection.unreadItems.map(\.id), ["mac:a"])
        let summary = StatusBarController.makeSummary(from: done.projection, hiddenStore: HiddenStore(), isMuted: false)
        XCTAssertEqual(summary.unreadItems.map(\.key), ["mac:a"])
        done.filter = .unread
        XCTAssertEqual(tree(done), ["mac:a"])
    }

    func testAPinnedChildIsInThePinnedSectionToo() {
        let (state, nav) = sidebar([agent("mac:a"), agent("mac:b", parent: "mac:a", pinned: true)])
        XCTAssertEqual(state.projection.pinnedItems.map(\.id), ["mac:b"])
        XCTAssertEqual(tree(state), ["mac:a", ">mac:b"])
        state.toggleChildren(of: "mac:a")
        XCTAssertEqual(state.projection.pinnedItems.map(\.id), ["mac:b"])
        XCTAssertEqual(tree(state), ["mac:a"])
        state.toggleChildren(of: "mac:a")

        // Folding from a row in the tree stays in the tree when the parent is pinned.
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "mac", label: "mac"), online: true, items: [
            agent("mac:a", pinned: true), agent("mac:b", parent: "mac:a"),
        ])], windows: [:])
        nav.sync(with: state.projection)
        nav.selectRow(id: "item:mac:b")
        nav.handleToggleChildren(appState: state)
        XCTAssertEqual(nav.selectedRowID, "item:mac:a")
        nav.handleToggleChildren(appState: state)
        nav.selectRow(id: "pin:mac:b")
        nav.handleToggleChildren(appState: state)
        XCTAssertEqual(nav.selectedRowID, "pin:mac:a")
    }

    func testWhatAnAgentOpenedIsNotToDo() {
        func todo(_ state: AppState) -> [String] { state.tabItems.todo.map(\.id) }
        let hosts = [HostConfig(id: "mac", label: "mac"), HostConfig(id: "linux", label: "linux")]
        let lead = agent("mac:a", .idle)
        let others = [
            agent("mac:b", .done, parent: "mac:a"), agent("mac:c", .waiting, parent: "mac:b", pinned: true), agent("linux:d", .waiting, parent: "mac:a"),
            // The user's own: opened from a shell, and by an agent that is gone.
            agent("mac:s", .idle, provider: .shell), agent("mac:e", .waiting, parent: "mac:s"),
            agent("mac:f", .done, parent: "mac:gone"), agent("mac:g", .waiting, parent: "mac:gone"),
        ]
        let (state, _) = sidebar([lead] + others, hosts: hosts)
        XCTAssertEqual(todo(state), ["mac:e", "mac:g", "mac:f"])
        // They are still below the agent that opened them, and its row tells that they wait.
        XCTAssertEqual(tree(state).prefix(4), ["mac:a", ">linux:d", ">mac:b", ">>mac:c"])
        XCTAssertEqual(state.projection.childSummaries["mac:a"]?.waitingCount, 2)
        // However the tree lists them.
        state.toggleChildren(of: "mac:a")
        XCTAssertEqual(todo(state), ["mac:e", "mac:g", "mac:f"])
        state.showChildAgents = true
        XCTAssertEqual(todo(state), ["mac:e", "mac:g", "mac:f"])
        state.showChildAgents = false
        state.hostFilter = "linux"
        XCTAssertEqual(tree(state), ["linux:d"])
        XCTAssertEqual(todo(state), [])
        state.hostFilter = ""

        // The agent that opened them closes, so they are the user's now.
        state.applyAxonUpdate(snapshots: hosts.map { host in
            HostSnapshot(host: host, online: true, items: others.filter { $0.pane.hostID == host.id })
        }, windows: [:])
        XCTAssertEqual(todo(state), ["mac:e", "mac:g", "linux:d", "mac:b", "mac:f"])
    }

    func testChildrenThatWork() {
        let (state, nav) = sidebar([
            agent("mac:a"), agent("mac:b", parent: "mac:a"), agent("mac:c", parent: "mac:b"), agent("mac:d", .done, parent: "mac:a"), agent("mac:e"),
        ])
        func working() -> [String] { state.tabItems.working.map { String(repeating: ">", count: $0.depth) + $0.id } }
        XCTAssertEqual(working(), ["mac:a", "mac:b", "mac:c", "mac:e"])
        nav.applyFilter(.working, appState: state)

        // The keys that fold do nothing here: it would happen in the tree, out of sight.
        for id in ["active:mac:a", "active:mac:b"] {
            nav.selectRow(id: id)
            XCTAssertEqual(nav.handleToggleChildren(appState: state), .none)
            XCTAssertEqual(nav.handleToggleCollapse(appState: state, persist: false), .none)
            XCTAssertEqual(nav.selectedRowID, id)
        }
        // Folded in the tree they are not listed here either, and the cursor goes to the one that opened them.
        nav.handleToggleChildren(appState: state, key: "mac:a")
        XCTAssertEqual(working(), ["mac:a", "mac:e"])
        XCTAssertEqual(nav.selectedRowID, "active:mac:a")
        nav.handleToggleChildren(appState: state, key: "mac:a")
        // One that stops leaves its place to the next one, not to its parent.
        nav.selectRow(id: "active:mac:c")
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "mac", label: "mac"), online: true, items: [
            agent("mac:a"), agent("mac:b", parent: "mac:a"), agent("mac:c", .idle, parent: "mac:b"), agent("mac:e"),
        ])], windows: [:])
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.selectedRowID, "active:mac:c", "it only pauses")
        state.endPause(of: "mac:c")
        nav.sync(with: state.projection)
        XCTAssertEqual(nav.selectedRowID, "active:mac:e")
        nav.applyFilter(.all, appState: state)
        XCTAssertEqual(nav.selectedRowID, "item:mac:e")
    }

    func testChildHistoryKeepsParentsAndDropsOldTasks() {
        let a = makePane(key: "mac:a", paneID: "a", name: "a", state: .running)
        let b = makePane(key: "linux:b", hostID: "linux", paneID: "b", name: "b", state: .running)
        let worker = makePane(key: "mac:w", paneID: "w", name: "w", state: .idle)
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        func edge(_ from: String, _ minutes: Double, done: Bool = false) -> AxonDispatchEdge {
            let time = start.addingTimeInterval(minutes * 60).ISO8601Format()
            return AxonDispatchEdge(
                dispatchId: from, senderPaneKey: from, targetPaneKey: "mac:w", headline: "task", status: "delivered",
                watchClosed: done, createdAt: time, updatedAt: time
            )
        }
        var history = ChildHistory()
        func update(_ items: [AgentItem], _ edges: [AxonDispatchEdge], opener: String? = nil, offline: String = "-", hours: Double = 1) -> Bool {
            history.update(
                items: items, openers: opener.map { ["mac:w": $0] } ?? [:], edges: edges,
                isOnline: { !$0.hasPrefix(offline) }, now: start.addingTimeInterval(hours * 3600)
            )
        }

        // Only the agent that opened it has it, also while that one's host is offline.
        let edges = [edge("linux:b", 1), edge("mac:a", 2)]
        XCTAssertTrue(update([a, b, worker], edges, opener: "linux:b"))
        XCTAssertEqual(history.records["mac:w"]?.parent, "linux:b")
        XCTAssertEqual(history.records["mac:w"]?.dispatchedAt, start.addingTimeInterval(60))
        XCTAssertFalse(update([a, worker], edges, opener: "linux:b", offline: "linux"))
        XCTAssertTrue(update([a, b, worker], edges))
        XCTAssertTrue(history.records.isEmpty, "the user opened it")

        // Axon keeps a finished dispatch while the window is open. After a day the mark goes, and stays away.
        history = ChildHistory()
        let done = [edge("mac:a", 1, done: true)]
        XCTAssertTrue(update([a, worker], done, opener: "mac:a"))
        XCTAssertNotNil(history.records["mac:w"]?.finishedAt)
        XCTAssertTrue(update([a, worker], done, opener: "mac:a", hours: 25))
        XCTAssertEqual(history.records["mac:w"]?.parent, "mac:a")
        XCTAssertNil(history.records["mac:w"]?.finishedAt)
        XCTAssertFalse(update([a, worker], done, opener: "mac:a", hours: 26))

        // A time that can't be read must not count as new each time.
        var broken = done[0]
        broken.createdAt = ""
        broken.updatedAt = ""
        history = ChildHistory()
        XCTAssertTrue(update([a, worker], [broken], opener: "mac:a"))
        XCTAssertNil(history.records["mac:w"]?.finishedAt)
        XCTAssertFalse(update([a, worker], [broken], opener: "mac:a"))
    }

    func testExpandedParentsInACycleStayListed() {
        let host = HostConfig(id: "mac", label: "mac", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore())
        state.snapshots = [HostSnapshot(host: host, online: true, items: [
            makePane(key: "mac:a", paneID: "a", name: "a", state: .running, parentPaneKey: "mac:b"),
            makePane(key: "mac:b", paneID: "b", name: "b", state: .running, parentPaneKey: "mac:a"),
        ])]
        state.showChildAgents = true
        XCTAssertEqual(state.projection.hostGroups.flatMap(\.sessions).flatMap(\.items).map(\.id), ["mac:a", "mac:b"])
    }

    func testChildSummaryCycleSafety() {
        let a = makePane(key: "mac:a", paneID: "a", name: "a", state: .running, parentPaneKey: "mac:b")
        let b = makePane(key: "mac:b", paneID: "b", name: "b", state: .waiting, parentPaneKey: "mac:a")
        let summaries = AppState.buildChildSummaries(from: [a, b])
        XCTAssertEqual(summaries["mac:a"]?.totalCount, 1)
        XCTAssertEqual(summaries["mac:b"]?.totalCount, 1)
    }

    private func makeEdge(_ from: String, _ to: String, _ headline: String, at time: String = "2026-12-26T10:00:00Z") -> AxonDispatchEdge {
        AxonDispatchEdge(
            dispatchId: "\(from)>\(to)@\(time)", senderPaneKey: from, targetPaneKey: to, headline: headline, status: "delivered",
            createdAt: time, updatedAt: time
        )
    }

    func testGraphIsATreeOfWhoOpenedWhom() throws {
        let items = [
            makePane(key: "mac:lead", paneID: "lead", name: "lead", state: .running),
            makePane(key: "mac:a", paneID: "a", name: "a", state: .running, parentPaneKey: "mac:lead"),
            makePane(key: "mac:a1", paneID: "a1", name: "a1", parentPaneKey: "mac:a"),
            makePane(key: "mac:a2", paneID: "a2", name: "a2", parentPaneKey: "mac:a"),
            makePane(key: "mac:b", paneID: "b", name: "b", parentPaneKey: "mac:lead"),
            makePane(key: "mac:peer", paneID: "peer", name: "peer"),
            makePane(key: "mac:boss", paneID: "boss", name: "boss"),
            makePane(key: "mac:q", paneID: "q", name: "q", state: .waiting, parentPaneKey: "mac:boss", summary: "Go on?"),
        ]
        let edges = [
            makeEdge("mac:lead", "mac:a", "old", at: "2026-12-26T09:00:00Z"),
            makeEdge("mac:lead", "mac:a", "Refactor parser"),
            // Neither an answer nor a message to a window of the user draws anything.
            makeEdge("mac:a", "mac:lead", "Reply"),
            makeEdge("mac:lead", "mac:peer", "Sync"),
            makeEdge("mac:boss", "mac:q", "Look into it"),
        ]
        let graph = DispatchGraphLayout.build(items: items, dispatches: edges)
        // The tree with the question comes first, and an agent on its own is not in the graph.
        XCTAssertEqual(graph.nodes.map(\.id), ["mac:boss", "mac:q", "mac:lead", "mac:a", "mac:a1", "mac:a2", "mac:b"])
        XCTAssertEqual(graph.nodes.map(\.column), [0, 1, 0, 1, 2, 2, 1])
        let node = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
        XCTAssertEqual(node["mac:q"]?.detail, "Go on?")
        XCTAssertEqual(node["mac:a"]?.detail, "Refactor parser")
        XCTAssertEqual(node["mac:lead"]?.detail, "")
        XCTAssertEqual(node["mac:lead"]?.frame.minY, node["mac:a1"]?.frame.minY)
        XCTAssertGreaterThan(try XCTUnwrap(node["mac:b"]?.frame.minY), try XCTUnwrap(node["mac:a2"]?.frame.maxY))
        for (index, one) in graph.nodes.enumerated() {
            XCTAssertTrue(CGRect(origin: .zero, size: graph.canvasSize).contains(one.frame))
            XCTAssertFalse(graph.nodes.dropFirst(index + 1).contains { $0.frame.intersects(one.frame) })
        }

        let scoped = DispatchGraphLayout.build(items: items, dispatches: edges, focusKey: "mac:a1")
        XCTAssertEqual(scoped.nodes.map(\.id), ["mac:lead", "mac:a", "mac:a1", "mac:a2", "mac:b"])
        XCTAssertEqual(DispatchGraphLayout.build(items: items, dispatches: edges, focusKey: "mac:peer").nodes.map(\.id), ["mac:peer"])
    }

    func testClosedAgentsAreCountedAndShownOnRequest() {
        let items = [
            makePane(key: "mac:lead", paneID: "lead", name: "lead"),
            makePane(key: "mac:a", paneID: "a", name: "a", parentPaneKey: "mac:lead"),
            makePane(key: "mac:solo", paneID: "solo", name: "solo"),
        ]
        let edges = [
            makeEdge("mac:lead", "mac:gone", "Fix the build"),
            makeEdge("mac:gone", "mac:deeper", "Review it"),
            makeEdge("mac:solo", "mac:other", "Try it"),
            // Nobody in the graph sent this one, and nothing is known about that host.
            makeEdge("mac:unknown", "mac:lost", "Lost"),
            makeEdge("mac:lead", "off:p-1", "Elsewhere"),
        ]
        let graph = DispatchGraphLayout.build(items: items, dispatches: edges)
        XCTAssertEqual(graph.nodes.map(\.id), ["mac:lead", "mac:a"])
        XCTAssertEqual(graph.closedCount, 3)

        let all = DispatchGraphLayout.build(items: items, dispatches: edges, showsClosed: true)
        XCTAssertEqual(all.nodes.map(\.id), ["mac:lead", "mac:a", "mac:gone", "mac:deeper", "mac:solo", "mac:other"])
        XCTAssertEqual(all.nodes.first { $0.id == "mac:gone" }?.title, "Fix the build")
        XCTAssertEqual(all.nodes.filter(\.isLive).count, 3)
        XCTAssertEqual(DispatchGraphLayout.build(items: items, dispatches: edges, focusKey: "mac:solo").closedCount, 1)
    }

    func testAClosedAgentStaysWhereOneItOpenedIsStillThere() {
        let items = [
            makePane(key: "mac:lead", paneID: "lead", name: "lead"),
            makePane(key: "mac:a", paneID: "a", name: "a", parentPaneKey: "mac:gone"),
            makePane(key: "mac:other", paneID: "other", name: "other"),
        ]
        let edges = [
            makeEdge("mac:lead", "mac:gone", "Fix the build", at: "2026-12-26T09:00:00Z"),
            makeEdge("mac:gone", "mac:a", "Review it"),
            // A later message from somewhere else does not move it.
            makeEdge("mac:other", "mac:gone", "By the way"),
            makeEdge("mac:lead", "mac:done", "Clean up"),
        ]
        let graph = DispatchGraphLayout.build(items: items, dispatches: edges)
        XCTAssertEqual(graph.nodes.map(\.id), ["mac:lead", "mac:gone", "mac:a"])
        XCTAssertEqual(graph.nodes.map(\.title), ["lead", "Fix the build", "a"])
        XCTAssertEqual(graph.nodes.last?.detail, "Review it")
        XCTAssertEqual(graph.closedCount, 2)
    }

    func testAgentsThatOpenedEachOtherAreShownOnce() {
        let items = [
            makePane(key: "mac:a", paneID: "a", name: "a", parentPaneKey: "mac:b"),
            makePane(key: "mac:b", paneID: "b", name: "b", parentPaneKey: "mac:a"),
        ]
        XCTAssertEqual(DispatchGraphLayout.build(items: items, dispatches: []).nodes.map(\.id), ["mac:a", "mac:b"])
    }

    func testMovingInTheGraph() {
        let items = [
            makePane(key: "mac:lead", paneID: "lead", name: "lead"),
            makePane(key: "mac:a", paneID: "a", name: "a", parentPaneKey: "mac:lead"),
            makePane(key: "mac:a1", paneID: "a1", name: "a1", parentPaneKey: "mac:a"),
            makePane(key: "mac:b", paneID: "b", name: "b", parentPaneKey: "mac:lead"),
            makePane(key: "mac:sh", paneID: "sh", name: "sh", provider: .shell),
        ]
        let model = DispatchGraphModel(allItems: items, focusKey: "mac:a", scopeToFocus: true)
        XCTAssertEqual(model.selectedNodeKey, "mac:a")
        func move(_ dx: Int, _ dy: Int) -> String? {
            model.moveSelection(dx: dx, dy: dy)
            return model.selectedNodeKey
        }
        XCTAssertEqual(move(1, 0), "mac:a1")
        XCTAssertEqual(move(1, 0), "mac:a1")
        // Its column ends here, and the graph does not.
        XCTAssertEqual(move(0, 1), "mac:b")
        XCTAssertEqual(move(0, 1), "mac:b")
        XCTAssertEqual(move(0, -1), "mac:a")
        XCTAssertEqual(move(-1, 0), "mac:lead")
        XCTAssertEqual(move(-1, 0), "mac:lead")

        // The selected one is closed.
        model.selectedNodeKey = "mac:b"
        model.update(items: Array(items.prefix(3)), dispatches: [])
        XCTAssertEqual(model.selectedNodeKey, "mac:a")
        // So is the one the user came from.
        model.update(items: [items[0], items[3]], dispatches: [])
        XCTAssertNil(model.focusKey)
        XCTAssertEqual(model.snapshot.nodes.map(\.id), ["mac:lead", "mac:b"])
        XCTAssertNil(DispatchGraphModel(allItems: items, focusKey: "mac:sh", scopeToFocus: true).focusKey)
    }

    func testFocusRouterBindingsForDispatchGraph() {
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_G), modifierFlags: [.command], charactersIgnoringModifiers: "g"), zone: .terminal),
            .openDispatchGraph
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_D), modifierFlags: [], charactersIgnoringModifiers: "d"), zone: .sidebar),
            .sidebarOpenDispatchGraph
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_H), modifierFlags: [], charactersIgnoringModifiers: "h"), zone: .overlay(.dispatchGraph)),
            .overlayMoveLeft
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_L), modifierFlags: [], charactersIgnoringModifiers: "l"), zone: .overlay(.dispatchGraph)),
            .overlayMoveRight
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_V), modifierFlags: [], charactersIgnoringModifiers: "v"), zone: .overlay(.dispatchGraph)),
            .overlayPullSplit
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [], charactersIgnoringModifiers: "r"), zone: .overlay(.dispatchGraph)),
            .overlayRefresh
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_Escape), modifierFlags: [], charactersIgnoringModifiers: nil), zone: .overlay(.dispatchGraph)),
            .overlayDismiss
        )
    }
}
