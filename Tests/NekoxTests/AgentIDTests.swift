import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// The ID of another agent, for the one in the terminal in front.
final class AgentIDTests: SplitTestCase {
    private let agent = "ffl:p-238287dac5984357", shell = "mini:p-00c1d2e3f4a5b6c7", old = "box:%14"

    private func item(_ key: String, _ provider: AgentProvider, _ backend: PaneBackendKind = .native) -> AgentItem {
        let parts = key.split(separator: ":").map(String.init)
        return AgentItem(
            key: key, pane: PaneInfo(hostID: parts[0], hostLabel: parts[0], paneID: parts[1], session: "work", backendKind: backend),
            provider: provider, state: .idle, displayName: parts[0]
        )
    }

    private func start(_ rig: Rig) {
        rig.main.appState.showBareShells = true
        rig.main.appState.snapshots = [item(agent, .claude), item(shell, .shell), item(old, .claude, .tmux)].map { item in
            HostSnapshot(host: HostConfig(id: item.pane.hostID, label: item.pane.hostID), online: true, items: [item])
        }
        NSPasteboard.general.clearContents()
    }

    /// Of the overlay that is open.
    private func model<T>(_: T.Type, _ rig: Rig) throws -> T {
        let overlay = try XCTUnwrap(Mirror(reflecting: rig.main).descendant("activeOverlay", "some"))
        return try XCTUnwrap(Mirror(reflecting: overlay).children.first?.value as? T)
    }

    private func search(_ host: String, _ rig: Rig) throws -> SearchPaletteModel {
        rig.main.openSearchPalette()
        XCTAssertEqual(rig.main.focusZone, .overlay(.search))
        let model = try model(SearchPaletteModel.self, rig)
        model.updateQuery(host)
        return model
    }

    func testItIsPutIntoTheTerminalInFront() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(700))
        let tab = try XCTUnwrap(rig.main.tabPool.activeTab), slot = try XCTUnwrap(rig.main.tabPool.activeSlot(for: tab) as? LocalTerminalSlot)
        func text() -> String { LinkTerminalView.of(slot)?.surface?.readScreenText() ?? "" }
        var all = ""
        for (host, id) in [("ffl", agent), ("mini", shell), ("box", "%14")] {
            XCTAssertEqual(try search(host, rig).selectedItem()?.fullPaneID, id)
            rig.main.handleFocusAction(.overlayPickInsert)
            // Side by side, with nothing between them.
            all += id
            try await wait(id) { text().contains(all) }
            XCTAssertEqual(rig.main.focusZone, .terminal)
            try await wait("focus") { rig.main.window?.firstResponder === slot.terminalView }
            XCTAssertEqual(rig.main.tabPool.tabs.map(\.id), [tab.id])
        }
        try await Task.sleep(for: .milliseconds(200))
        // cat would say it again after a Return.
        XCTAssertEqual(text().components(separatedBy: all).count, 2)
        XCTAssertNil(copied)
    }

    func testItIsCopied() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        for (host, id) in [("ffl", agent), ("mini", shell), ("box", "%14")] {
            _ = try search(host, rig)
            rig.main.handleFocusAction(.copyActivePaneID)
            XCTAssertEqual(copied, id)
            XCTAssertEqual(rig.main.focusZone, .terminal)
        }
        XCTAssertEqual(rig.main.tabPool.tabs.count, 1)
    }

    func testWithoutASelectionNothingHappens() async throws {
        let rig = try Rig()
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(try search("nothing like it", rig).selectedItem())
        for action in [FocusAction.overlayPickInsert, .copyActivePaneID] {
            rig.main.handleFocusAction(action)
            XCTAssertEqual(rig.main.focusZone, .overlay(.search))
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(copied)
        XCTAssertEqual(rig.pane("p-1").typed, "")
    }

    func testWithoutATerminalItCanOnlyBeCopied() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        rig.stage.closeFocusedPaneOrTab()
        try await wait("closed") { rig.main.tabPool.tabs.isEmpty }
        _ = try search("ffl", rig)
        rig.main.handleFocusAction(.overlayPickInsert)
        XCTAssertEqual(rig.main.focusZone, .overlay(.search))
        rig.main.handleFocusAction(.copyActivePaneID)
        XCTAssertEqual(copied, agent)
        XCTAssertEqual(rig.main.focusZone, .sidebar)
    }

    func testASplitStaysAsItIs() async throws {
        let rig = try Rig()
        defer { rig.end() }
        start(rig)
        rig.take(.split)
        try await wait("split") { rig.isSplit && rig.slots.count == 2 }
        try await Task.sleep(for: .milliseconds(500))
        rig.setDivider(to: 0.4)
        let (focus, divider) = (rig.main.tabPool.focusedItemKey, rig.divider)
        // Also what is copied from the pane itself.
        rig.main.handleFocusAction(.copyActivePaneID)
        XCTAssertEqual(copied, "host-p-2:p-2")
        XCTAssertEqual(rig.main.tabPool.activeTab?.activePaneIDInfo?.id, "p-2", "the screen has the short one")
        _ = try search("ffl", rig)
        rig.main.handleFocusAction(.overlayPickInsert)
        try await wait("typed") { !rig.pane("p-2").typed.isEmpty }
        XCTAssertEqual(rig.pane("p-2").typed, agent)
        XCTAssertEqual(rig.pane("p-1").typed, "")
        XCTAssertEqual(rig.main.tabPool.focusedItemKey, focus)
        XCTAssertEqual(rig.divider, divider)
        XCTAssertEqual(rig.main.focusZone, .terminal)
    }

    func testTheGlobalSearch() async throws {
        let rig = try Rig()
        defer { rig.end() }
        start(rig)
        // Until the pane takes keys.
        try await Task.sleep(for: .milliseconds(700))
        func open(_ hit: AxonSearchHit) throws {
            rig.main.openGlobalSearch()
            let model = try model(GlobalSearchModel.self, rig)
            model.hits = [hit]
            model.selectedIndex = 0
        }
        // Without a pane there is no ID.
        for hit in [AxonSearchHit(kind: .timeline, hostId: "ffl", sessionId: "s", active: false), AxonSearchHit(kind: .screen, hostId: "ffl", paneKey: "ffl:p-gone")] {
            try open(hit)
            for action in [FocusAction.overlayPickInsert, .copyActivePaneID] {
                rig.main.handleFocusAction(action)
                XCTAssertEqual(rig.main.focusZone, .overlay(.globalSearch))
            }
            rig.main.dismissOverlay()
        }
        XCTAssertNil(copied)
        try open(AxonSearchHit(kind: .screen, hostId: "ffl", paneKey: agent))
        rig.main.handleFocusAction(.copyActivePaneID)
        XCTAssertEqual(copied, agent)
        XCTAssertEqual(rig.main.focusZone, .terminal)
        try open(AxonSearchHit(kind: .screen, hostId: "ffl", paneKey: agent))
        rig.main.handleFocusAction(.overlayPickInsert)
        try await wait("typed") { !rig.pane("p-1").typed.isEmpty }
        XCTAssertEqual(rig.pane("p-1").typed, agent)
        XCTAssertEqual(rig.main.focusZone, .terminal)
    }

    /// It is still in the window while it fades out, and its field would take the focus with it.
    func testAnOverlayThatClosesDoesNotTakeTheFocus() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(500))
        let tab = try XCTUnwrap(rig.main.tabPool.activeTab), slot = try XCTUnwrap(rig.main.tabPool.activeSlot(for: tab) as? LocalTerminalSlot)
        for turn in 0 ..< 12 {
            rig.main.openSearchPalette()
            // As soon as the field is there, or not even then.
            for _ in 0 ..< turn % 4 { await Task.yield() }
            rig.main.dismissOverlay()
            try await Task.sleep(for: .milliseconds(260))
            XCTAssertTrue(rig.main.window?.firstResponder === slot.terminalView, "\(turn): \(String(describing: rig.main.window?.firstResponder))")
        }
    }

    // MARK: The pane in front

    func testAPaneThatAxonHasNotMadeHasNoID() async throws {
        let rig = try Rig()
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(500))
        let pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "host-p-1:p-1")
        func nothing(_ what: String) {
            XCTAssertNil(tab.activePaneIDInfo?.fullID, what)
            rig.main.handleFocusAction(.copyActivePaneID)
            XCTAssertNil(copied, what)
        }
        let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
        nothing("beside the other one")
        // The other one closes before that.
        XCTAssertTrue(pool.takeOut("p-1", of: tab))
        XCTAssertNil(tab.tmuxSplitTree)
        nothing("alone")
        // Another one comes beside it.
        XCTAssertNotNil(pool.dockPane(item: rig.item("p-2"), position: .right, in: tab.id))
        XCTAssertTrue(tab.isDockedComposite)
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "host-p-2:p-2")
        pool.focusDockedPane(paneID: new.slot.id, in: tab.id)
        nothing("side by side")
        pool.finish(new, paneID: "p-9")
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "host-p-1:p-9")
    }

    func testItIsThatOfThePaneOnTheScreen() async throws {
        let rig = try Rig(), pool = rig.main.tabPool
        defer { rig.end() }
        rig.take(.split)
        try await wait("split") { rig.isSplit && rig.slots.count == 2 }
        let tab = try XCTUnwrap(pool.activeTab)
        rig.take(.zoom)
        XCTAssertNotNil(tab.zoomedDockedPaneID)
        XCTAssertEqual(tab.activePaneIDInfo?.id, "p-2")
        // tmux moves the focus to a new pane also behind a zoomed one.
        tab.dockedSplitTree = tab.dockedSplitTree.map { SplitTree(root: $0.root, focusedPaneID: rig.slot("p-1").id) }
        XCTAssertTrue(pool.activeSlot(for: tab) === rig.slot("p-2"))
        XCTAssertEqual(tab.activePaneIDInfo?.id, "p-2")
    }
}
