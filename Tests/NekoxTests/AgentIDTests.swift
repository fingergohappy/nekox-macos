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
            rig.main.handleFocusAction(.overlayAlternative)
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
        for action in [FocusAction.overlayAlternative, .copyActivePaneID] {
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
        rig.main.handleFocusAction(.overlayAlternative)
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
        rig.main.handleFocusAction(.overlayAlternative)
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
            for action in [FocusAction.overlayAlternative, .copyActivePaneID] {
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
        rig.main.handleFocusAction(.overlayAlternative)
        try await wait("typed") { !rig.pane("p-1").typed.isEmpty }
        XCTAssertEqual(rig.pane("p-1").typed, agent)
        XCTAssertEqual(rig.main.focusZone, .terminal)
    }

    // MARK: Where the user goes on

    /// Also when they came from the sidebar.
    func testTheUserGoesOnTypingWhereItWentTo() async throws {
        let rig = try Rig()
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(700))
        rig.main.focusSidebar()
        _ = try search("ffl", rig)
        rig.main.handleFocusAction(.overlayAlternative)
        XCTAssertEqual(rig.main.focusZone, .terminal)
        try await wait("focus") { rig.main.window?.firstResponder === rig.slot("p-1").terminalView }
        try await wait("typed") { rig.pane("p-1").typed == self.agent }

        // The sidebar shows another one, without going there. That is the one that the user sees.
        _ = rig.stage.previewTmuxItem(rig.item("p-3"))
        rig.main.focusSidebar()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(rig.main.tabPool.activeTab?.kind, .preview)
        _ = try search("mini", rig)
        rig.main.handleFocusAction(.overlayAlternative)
        XCTAssertEqual(rig.main.focusZone, .terminal)
        try await wait("focus there") { rig.main.window?.firstResponder === rig.slot("p-3").terminalView }
        try await wait("typed there") { rig.pane("p-3").typed == self.shell }
        XCTAssertEqual(rig.pane("p-1").typed, agent)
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

    /// Before the field of the first one has the focus, or while that one fades out. Whoever types means the overlay that is there now.
    func testTheFieldOfTheOverlayThatIsThereHasTheFocus() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(500))
        for turn in 0 ..< 24 {
            rig.main.openSearchPalette()
            for _ in 0 ..< turn % 4 { await Task.yield() }
            if turn % 8 > 3 { rig.main.dismissOverlay() }
            if turn % 3 == 2 {
                // It has no field.
                rig.main.openDispatchGraph()
                try await Task.sleep(for: .milliseconds(260))
                XCTAssertFalse(rig.main.window?.firstResponder is NSTextView, "\(turn)")
            } else {
                rig.main.openGlobalSearch()
                let model = try model(GlobalSearchModel.self, rig)
                try await Task.sleep(for: .milliseconds(260))
                let editor = rig.main.window?.firstResponder as? NSTextView
                XCTAssertEqual(editor?.isFieldEditor, true, "\(turn): \(String(describing: rig.main.window?.firstResponder))")
                editor?.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                XCTAssertEqual(model.query, "x", "\(turn)")
            }
            rig.main.dismissOverlay()
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// While the last one of the same kind still fades out.
    func testAnOverlayThatIsOpenedAgainHasTheFocus() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(500))
        let tab = try XCTUnwrap(rig.main.tabPool.activeTab), slot = try XCTUnwrap(rig.main.tabPool.activeSlot(for: tab) as? LocalTerminalSlot)
        for (turn, wait) in [0, 20, 60, 100, 0, 20, 60, 100].enumerated() {
            let isGlobal = turn > 3
            func open() { if isGlobal { rig.main.openGlobalSearch() } else { rig.main.openSearchPalette() } }
            open()
            try await Task.sleep(for: .milliseconds(250))
            rig.main.dismissOverlay()
            try await Task.sleep(for: .milliseconds(wait))
            open()
            try await Task.sleep(for: .milliseconds(250))
            let editor = rig.main.window?.firstResponder as? NSTextView
            XCTAssertEqual(editor?.isFieldEditor, true, "\(turn): \(String(describing: rig.main.window?.firstResponder))")
            editor?.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(isGlobal ? try model(GlobalSearchModel.self, rig).query : try model(SearchPaletteModel.self, rig).query, "x", "\(turn)")
            rig.main.dismissOverlay()
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertTrue(rig.main.window?.firstResponder === slot.terminalView, "\(turn)")
        }
    }

    func testWithoutATerminalTheUserHearsWhy() throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        rig.main.tabPool.tabs.forEach { rig.main.tabPool.closeTab(id: $0.id) }
        XCTAssertNil(rig.main.tabPool.activeTab)
        let model = try search("ffl", rig)
        rig.main.handleFocusAction(.overlayAlternative)
        XCTAssertEqual(rig.main.focusZone, .overlay(.search))
        XCTAssertNotNil(model.noticeMessage)
    }

    func testNothingIsLostInATerminalThatTakesNoInput() async throws {
        // Somebody else has the keyboard of the pane.
        var plan = PretendAxon.Plan()
        plan.isReadOnly = true
        let rig = try Rig(plan: plan)
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(rig.slot("p-1").takesInput)
        let search = try search("ffl", rig)
        rig.main.handleFocusAction(.overlayAlternative)
        XCTAssertEqual(rig.main.focusZone, .overlay(.search))
        XCTAssertNotNil(search.noticeMessage)
        rig.main.handleFocusAction(.overlayMoveDown)
        XCTAssertNil(search.noticeMessage)
        rig.main.dismissOverlay()

        rig.main.openGlobalSearch()
        let global = try model(GlobalSearchModel.self, rig)
        global.hits = [AxonSearchHit(kind: .screen, hostId: "ffl", paneKey: agent)]
        rig.main.handleFocusAction(.overlayAlternative)
        XCTAssertEqual(rig.main.focusZone, .overlay(.globalSearch))
        XCTAssertNotNil(global.noticeMessage)
        // It can still be copied.
        rig.main.handleFocusAction(.copyActivePaneID)
        XCTAssertEqual(copied, agent)
        XCTAssertEqual(rig.pane("p-1").typed, "")
    }

    // MARK: Never that of another agent

    private static let keys: [FocusAction] = [.overlayConfirm, .overlayAlternative, .copyActivePaneID]

    func testAnAgentThatHasGoneIsNotReplaced() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(500))
        let model = try search("", rig), all = rig.main.appState.snapshots
        XCTAssertEqual(model.results.map(\.projected.item.key), [agent, shell, old])
        func update(_ snapshots: [HostSnapshot]) {
            rig.main.appState.snapshots = snapshots
            rig.main.appState.onSnapshotsUpdated?(snapshots)
        }
        for (steps, next, before) in [(1, old, agent), (2, agent, shell), (0, shell, old)] {
            for (action, target) in [(FocusAction.overlayMoveDown, next), (.overlayMoveUp, before)] {
                model.select(0)
                for _ in 0 ..< steps { rig.main.handleFocusAction(.overlayMoveDown) }
                let selected = try XCTUnwrap(model.selectedItem()?.key)
                update(all.filter { !$0.items.contains { $0.key == selected } })
                XCTAssertEqual(model.results.count, 2)
                for key in Self.keys {
                    rig.main.handleFocusAction(key)
                    XCTAssertEqual(rig.main.focusZone, .overlay(.search), "\(steps) \(key)")
                    XCTAssertNotNil(model.noticeMessage)
                }
                XCTAssertNil(model.selection.row)
                XCTAssertNil(copied)
                // An input method has given up, or the field has lost the focus.
                model.updateQuery(model.query)
                XCTAssertNil(model.selectedItem())
                XCTAssertNotNil(model.noticeMessage)
                // It is back.
                update(all)
                XCTAssertEqual(model.selectedItem()?.key, selected)
                XCTAssertNil(model.noticeMessage)
                update(all.filter { !$0.items.contains { $0.key == selected } })
                rig.main.handleFocusAction(action)
                XCTAssertEqual(model.selectedItem()?.key, target, "\(steps) \(action)")
                update(all)
            }
        }
        update(all.filter { !$0.items.contains { $0.key == old } })
        model.select(0)
        rig.main.handleFocusAction(.copyActivePaneID)
        XCTAssertEqual(copied, agent)
        XCTAssertEqual(rig.main.tabPool.tabs.count, 1)
    }

    func testTypingSelectsTheBestMatch() {
        let items = [("a:1", "the beta"), ("a:2", "beta")].map { key, name in
            ProjectedItem(item: AgentItem(key: key, pane: PaneInfo(hostID: "a", hostLabel: "a", paneID: key, session: "s"), provider: .claude, state: .idle, displayName: name), hiddenReason: nil)
        }
        let model = SearchPaletteModel(items: items, includeHidden: false, showBareShells: true)
        XCTAssertEqual(model.selectedItem()?.key, "a:1")
        model.updateQuery("beta")
        XCTAssertEqual(model.results.map(\.projected.item.key), ["a:2", "a:1"])
        XCTAssertEqual(model.selectedItem()?.key, "a:2")
    }

    private actor Answers {
        private var waiting: [String: CheckedContinuation<[AxonSearchHit], Error>] = [:]
        func hits(for query: String) async throws -> [AxonSearchHit] { try await withCheckedThrowingContinuation { waiting[query] = $0 } }
        /// False as long as nobody has asked.
        func answer(_ query: String, _ result: Result<[AxonSearchHit], Error>) -> Bool {
            waiting.removeValue(forKey: query)?.resume(with: result) != nil
        }
    }

    func testTheHitsOfTheLastSearchAreNoAnswer() async throws {
        let answers = Answers()
        let model = GlobalSearchModel(debounceNanoseconds: 20_000_000) { query in AxonSearchResponse(query: query.q, hits: try await answers.hits(for: query.q)) }
        func hits(_ names: String...) -> [AxonSearchHit] { names.map { AxonSearchHit(kind: .screen, hostId: "ffl", paneKey: "ffl:p-\($0)") } }
        func answer(_ query: String, _ result: Result<[AxonSearchHit], Error>) async throws {
            for _ in 0 ..< 200 {
                if await answers.answer(query, result) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try await wait(query) { !model.isSearching }
        }
        model.updateQuery("foo")
        XCTAssertNil(model.hitForKey())
        try await answer("foo", .success(hits("a", "b", "c")))
        model.moveDown()
        XCTAssertEqual(model.hitForKey()?.paneKey, "ffl:p-b")
        XCTAssertNil(model.noticeMessage)

        for change in [{ model.updateQuery("bar") }, { model.moveScope(by: 1) }] {
            change()
            XCTAssertNil(model.hitForKey())
            XCTAssertNotNil(model.noticeMessage, "the user hears why")
            model.moveDown()
            XCTAssertNil(model.noticeMessage)
            XCTAssertNil(model.hitForKey())
            // What was pressed too early is not done later.
            try await answer("bar", .success(hits("d", "e", "f")))
            XCTAssertNil(model.noticeMessage)
            XCTAssertEqual(model.hitForKey()?.paneKey, "ffl:p-e", "the arrow key counts in the new list")
        }

        model.updateQuery("baz")
        try await answer("baz", .failure(CocoaError(.fileNoSuchFile)))
        XCTAssertNotNil(model.errorMessage)
        // Those are still the hits of the search before. None is selected until the user does it.
        XCTAssertNil(model.hitForKey())
        model.moveDown()
        XCTAssertEqual(model.hitForKey()?.paneKey, "ffl:p-d")
        for query in [String(repeating: "x", count: 257), "a\u{7}b"] {
            model.updateQuery(query)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertFalse(model.isSearching)
            XCTAssertNil(model.hitForKey())
            model.moveUp()
            XCTAssertEqual(model.hitForKey()?.paneKey, "ffl:p-f")
        }
        model.updateQuery("")
        XCTAssertNil(model.hitForKey())
    }

    func testNoKeyUsesAnOldHit() async throws {
        let rig = try Rig(command: "cat")
        defer { rig.end() }
        start(rig)
        try await Task.sleep(for: .milliseconds(500))
        rig.main.openGlobalSearch()
        let model = try model(GlobalSearchModel.self, rig)
        // Without Axon there is no answer to this.
        model.updateQuery("foo")
        model.hits = [AxonSearchHit(kind: .screen, hostId: "ffl", paneKey: agent)]
        for key in Self.keys {
            rig.main.handleFocusAction(key)
            XCTAssertEqual(rig.main.focusZone, .overlay(.globalSearch), "\(key)")
        }
        XCTAssertNil(copied)
        XCTAssertEqual(rig.main.tabPool.tabs.count, 1)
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
