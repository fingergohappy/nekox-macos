import AppKit
import Foundation
import GhosttyTerminal
@testable import Nekox
import XCTest

@MainActor
private final class MockSurfaceSlot: TmuxSlotHandle {
    let id = UUID()
    let kind: TerminalBackendKind
    let deckID: String
    private(set) var target: AgentItem
    fileprivate(set) var title: String
    private(set) var workingDirectory: String?
    private(set) var isRunning = false
    private(set) var isLoading = false
    let nsView: NSView? = nil

    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onLoadingChange: ((Bool) -> Void)?
    var onHoverLinkChange: ((String?) -> Void)?

    private(set) var startCount = 0
    private(set) var terminateCount = 0
    private(set) var isVisible = false
    private(set) var switchedTargets: [String] = []

    init(kind: TerminalBackendKind, title: String, workingDirectory: String?, deckID: String = "", target: AgentItem) {
        self.kind = kind
        self.title = title
        self.workingDirectory = workingDirectory
        self.deckID = deckID
        self.target = target
    }

    func start() throws {
        startCount += 1
        isRunning = true
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
    }

    func fitToSize() {}
    func focus(in _: NSWindow?) {}
    func sendInput(_: Data) {}

    func terminate() {
        terminateCount += 1
        isRunning = false
        isVisible = false
    }

    func switchTarget(to item: AgentItem) async {
        switchedTargets.append(item.key)
        target = item
        title = item.displayName
    }

    func updateMetadata(from item: AgentItem) {
        target = item
        title = item.displayName
    }
}

@MainActor
private final class MockTabSurfaceSlotFactory: TabSurfaceSlotFactory {
    var createdLocalSlots: [MockSurfaceSlot] = []
    var createdTmuxSlots: [MockSurfaceSlot] = []

    private let placeholderItem = AgentItem(
        key: "local:%0",
        pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%0", session: "local"),
        provider: .shell,
        state: .idle,
        displayName: "zsh"
    )

    func makeLocalSlot(workingDirectory: String?, initialTitle: String) -> any SurfaceSlotHandle {
        let slot = MockSurfaceSlot(
            kind: .localNative,
            title: initialTitle,
            workingDirectory: workingDirectory,
            target: placeholderItem
        )
        createdLocalSlots.append(slot)
        return slot
    }

    func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
        let slot = MockSurfaceSlot(
            kind: .remoteTmux,
            title: item.displayName,
            workingDirectory: item.pane.cwd,
            deckID: deckID,
            target: item
        )
        createdTmuxSlots.append(slot)
        return slot
    }
}

@MainActor
final class TabSurfacePoolTests: XCTestCase {
    private func makeItem(hostID: String, paneID: String, session: String = "work", title: String? = nil) -> AgentItem {
        AgentItem(
            key: "\(hostID):\(paneID)",
            pane: PaneInfo(
                hostID: hostID,
                hostLabel: hostID,
                local: hostID == "local",
                ssh: hostID == "local" ? "" : hostID,
                paneID: paneID,
                session: session,
                windowIndex: 0,
                windowName: title ?? "win-\(paneID)"
            ),
            provider: .claude,
            state: .running,
            displayName: title ?? "item-\(paneID)"
        )
    }

    private func assertOnlyActiveTabVisible(in pool: TabSurfacePool, factory: MockTabSurfaceSlotFactory) {
        let activeIDs = Set(pool.activeSurfaceSlots().map(\.id))
        for slot in factory.createdLocalSlots {
            XCTAssertEqual(slot.isVisible, activeIDs.contains(slot.id), "Local slot visibility mismatch")
        }
        for slot in factory.createdTmuxSlots {
            XCTAssertEqual(slot.isVisible, activeIDs.contains(slot.id), "Tmux slot visibility mismatch")
        }
    }

    func testPreviewReusesSingleTabAndWarmPerHostSlot() async {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        let h1p1 = makeItem(hostID: "linux", paneID: "%1")
        let h1p2 = makeItem(hostID: "linux", paneID: "%2")
        let h2p1 = makeItem(hostID: "mini", paneID: "%10")

        pool.preview(item: h1p1)
        XCTAssertEqual(pool.tabs.filter { $0.kind == .preview }.count, 1)
        XCTAssertEqual(pool.previewSlotsByHost.count, 1)
        assertOnlyActiveTabVisible(in: pool, factory: factory)

        // Switching to another pane on the SAME host reuses the warm slot via switchTarget.
        pool.preview(item: h1p2)
        await Task.yield()
        XCTAssertEqual(pool.tabs.filter { $0.kind == .preview }.count, 1)
        XCTAssertEqual(pool.previewSlotsByHost.count, 1)
        let linuxSlot = try? XCTUnwrap(pool.previewSlotsByHost["linux"] as? MockSurfaceSlot)
        XCTAssertEqual(linuxSlot?.switchedTargets, ["linux:%2"])
        assertOnlyActiveTabVisible(in: pool, factory: factory)

        // Switching to another host creates a second warm slot, still only 1 preview tab!
        pool.preview(item: h2p1)
        XCTAssertEqual(pool.tabs.filter { $0.kind == .preview }.count, 1)
        XCTAssertEqual(pool.previewSlotsByHost.count, 2)
        XCTAssertEqual(pool.activeTab?.itemKey, "mini:%10")
        assertOnlyActiveTabVisible(in: pool, factory: factory)
    }

    func testCommitDeduplicatesAndPromotesPreview() {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        let itemA = makeItem(hostID: "linux", paneID: "%1")
        let itemB = makeItem(hostID: "linux", paneID: "%2")

        pool.preview(item: itemA)
        let committedA = pool.commit(item: itemA, activate: true)
        XCTAssertEqual(committedA.kind, .committedTmux)
        XCTAssertEqual(pool.tabs.filter { $0.kind == .preview }.count, 0)
        XCTAssertEqual(pool.tabs.count, 1)
        XCTAssertEqual(pool.activeTabID, committedA.id)

        // Committing the same item again must deduplicate.
        let committedAgain = pool.commit(item: itemA, activate: true)
        XCTAssertEqual(committedAgain.id, committedA.id)
        XCTAssertEqual(pool.tabs.count, 1)

        // Background commit keeps active tab on itemA.
        let committedB = pool.commit(item: itemB, activate: false)
        XCTAssertEqual(pool.tabs.count, 2)
        XCTAssertEqual(pool.activeTabID, committedA.id)
        XCTAssertNotEqual(committedB.id, committedA.id)
        assertOnlyActiveTabVisible(in: pool, factory: factory)
    }

    func testATitleIsNoChangeOfTheTabs() throws {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        let tab = pool.newLocalTab(), first = try XCTUnwrap(factory.createdLocalSlots.first)
        _ = try XCTUnwrap(pool.splitFocusedLocal(axis: .horizontal))
        let second = try XCTUnwrap(factory.createdLocalSlots.last)
        var changes = 0, titles: [String] = []
        pool.onChange = { changes += 1 }
        pool.onTitleChange = { titles.append(tab.title) }
        for (slot, title) in [(second, "make 1"), (second, "make 2"), (first, "behind it")] {
            slot.title = title
            slot.onTitleChange?(title)
        }
        XCTAssertEqual(titles, ["make 1", "make 2"], "the tab has the title of the pane with the focus")
        XCTAssertEqual(changes, 0)
    }

    func testMoveFocusedLocalPaneToNewTabKeepsItsShell() throws {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        let tab = pool.newLocalTab()
        XCTAssertNil(pool.moveFocusedLocalPaneToNewTab(), "A single pane already has its own tab")
        let split = try XCTUnwrap(pool.splitFocusedLocal(axis: .horizontal))
        let moved = try XCTUnwrap(pool.moveFocusedLocalPaneToNewTab())
        XCTAssertEqual(pool.tabs.map(\.id), [tab.id, moved.id])
        XCTAssertEqual(pool.activeTabID, moved.id)
        XCTAssertEqual(Array(moved.localSlots.keys), [split.id])
        XCTAssertEqual(tab.paneCount, 1)
        XCTAssertNil(tab.localSlots[split.id])
        XCTAssertTrue(factory.createdLocalSlots.allSatisfy { $0.terminateCount == 0 })
        assertOnlyActiveTabVisible(in: pool, factory: factory)

        // Its shell exit now closes the new tab, not the old one.
        split.onExit?(0)
        XCTAssertEqual(pool.tabs.map(\.id), [tab.id])
    }

    func testMovingThePrimaryPaneLeavesItsTabToTheOtherSplits() throws {
        func item(_ id: String, _ windowID: String) -> AgentItem {
            AgentItem(
                key: "h1:\(id)",
                pane: PaneInfo(hostID: "h1", hostLabel: "h1", paneID: id, session: "main", windowName: windowID, backendKind: .native, windowID: windowID),
                provider: .shell,
                state: .idle,
                displayName: id
            )
        }
        func window(_ id: String, _ ids: [String]) -> AxonWindowSummary {
            let root = ids.dropFirst().reduce(AxonSplitNode.leaf(paneId: ids[0])) {
                .split(axis: .horizontal, ratio: 0.5, first: $0, second: .leaf(paneId: $1))
            }
            return AxonWindowSummary(
                hostId: "h1", sessionId: "s", windowId: id, windowIndex: 0, windowName: id,
                splitTree: AxonSplitTree(root: root, focusedPaneId: ids[0]), activePaneId: ids[0]
            )
        }
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        for isPreview in [false, true] {
            pool.tabs.map(\.id).forEach { pool.closeTab(id: $0) }
            let old = isPreview ? pool.preview(item: item("a", "w1")) : pool.commit(item: item("a", "w1"))
            var items = Dictionary(uniqueKeysWithValues: ["a", "b", "c"].map { ("h1:\($0)", item($0, "w1")) })
            pool.syncAxonWindowLayouts(["h1:w1": window("w1", ["a", "b", "c"])], allItemsByKey: items)
            XCTAssertEqual(old.paneCount, 3)
            let primary = try XCTUnwrap(old.tmuxPaneSlots["a"] as? MockSurfaceSlot)

            items["h1:a"] = item("a", "w2")
            let windows = ["h1:w1": window("w1", ["b", "c"]), "h1:w2": window("w2", ["a"])]
            pool.syncAxonWindowLayouts(windows, allItemsByKey: items)
            XCTAssertEqual(Set(old.tmuxPaneSlots.keys), ["b", "c"])
            XCTAssertEqual(old.itemKey, "h1:b")
            XCTAssertEqual(primary.terminateCount, 1)
            XCTAssertEqual((pool.activeSlot(for: old) as? MockSurfaceSlot)?.isRunning, true)

            let moved = pool.commit(item: item("a", "w2"))
            XCTAssertNotEqual(moved.id, old.id)
            XCTAssertEqual(pool.activeTabID, moved.id)
            pool.syncAxonWindowLayouts(windows, allItemsByKey: items)
            XCTAssertEqual(moved.itemKey, "h1:a")
            XCTAssertEqual(moved.paneCount, 1)
            XCTAssertEqual(old.paneCount, 2)
        }
    }

    // MARK: - Where the focus goes when a pane closes

    /// The other half of the same split. Of several panes there that touch the closed one, the one used last.
    private static let closings: [(name: String, root: SplitNode<String>, heirs: [String: [String]])] = [
        ("2 x 2", row(column("a", "b"), column("c", "d")), ["a": ["b"], "b": ["a"], "c": ["d"], "d": ["c"]]),
        ("three columns", row(.leaf("a"), row(.leaf("b"), .leaf("c"))), ["a": ["b"], "b": ["c"], "c": ["b"]]),
        ("one left, two right", row(.leaf("a"), column("b", "c")), ["a": ["b", "c"], "b": ["c"], "c": ["b"]]),
        ("two left, one right", row(column("a", "b"), .leaf("c")), ["a": ["b"], "b": ["a"], "c": ["a", "b"]]),
    ]
    private static func row(_ a: SplitNode<String>, _ b: SplitNode<String>) -> SplitNode<String> { .split(axis: .horizontal, ratio: 0.5, first: a, second: b) }
    private static func column(_ a: String, _ b: String) -> SplitNode<String> { .split(axis: .vertical, ratio: 0.5, first: .leaf(a), second: .leaf(b)) }

    private struct Split {
        var focus: (String) -> Void, focused: () -> String?
        /// Each thing that happens on the way. The focus has to be right after every one of them.
        var close: (String) -> [() -> Void]
    }

    private func openLocal(_ root: SplitNode<String>, isZoomed: Bool) -> Split {
        let pool = TabSurfacePool(slotFactory: MockTabSurfaceSlotFactory()), tab = pool.newLocalTab()
        for _ in root.paneIDs.dropFirst() { pool.splitFocusedLocal(axis: .horizontal) }
        let ids = Dictionary(uniqueKeysWithValues: zip(root.paneIDs, tab.localSlots.keys))
        tab.splitTree = SplitTree(root: root.map { ids[$0] }!, focusedPaneID: ids["a"]!)
        return Split(focus: { pool.focusLocalPane(paneID: ids[$0]!, in: tab.id) }, focused: { ids.first { $0.value == tab.splitTree?.focusedPaneID }?.key }) { name in
            [{
                if isZoomed { tab.zoomedLocalPaneID = tab.splitTree?.focusedPaneID }
                // As when the shell ends.
                tab.localSlots[ids[name]!]?.onExit?(0)
            }]
        }
    }

    /// Panes of several hosts in one tab.
    private func openComposite(_ root: SplitNode<String>) -> Split {
        let pool = TabSurfacePool(slotFactory: MockTabSurfaceSlotFactory()), tab = pool.commit(item: makeItem(hostID: "h-a", paneID: "a"))
        for name in root.paneIDs where name != "a" { pool.dockPane(item: makeItem(hostID: "h-\(name)", paneID: name), position: .right, in: tab.id) }
        let ids = Dictionary(uniqueKeysWithValues: tab.dockedSlots.map { (($1 as! MockSurfaceSlot).target.pane.paneID, $0) })
        tab.dockedSplitTree = SplitTree(root: root.map { ids[$0] }!, focusedPaneID: ids["a"]!)
        return Split(focus: { pool.focusDockedPane(paneID: ids[$0]!, in: tab.id) }, focused: { ids.first { $0.value == tab.dockedSplitTree?.focusedPaneID }?.key }) { name in
            [{ pool.undockPane(paneID: ids[name]!, in: tab.id) }]
        }
    }

    private enum News: CaseIterable { case layoutOnly, exitFirst, agentsFirst }

    private func openAxon(_ root: SplitNode<String>, _ news: News) -> Split {
        func item(_ id: String) -> AgentItem {
            AgentItem(
                key: "h1:\(id)", pane: PaneInfo(hostID: "h1", hostLabel: "h1", paneID: id, session: "main", windowName: "w", backendKind: .native, windowID: "w1"),
                provider: .shell, state: .idle, displayName: id
            )
        }
        func node(_ root: SplitNode<String>) -> AxonSplitNode {
            switch root {
            case let .leaf(id): .leaf(paneId: id)
            case let .split(axis, ratio, a, b): .split(axis: axis == .horizontal ? .horizontal : .vertical, ratio: ratio, first: node(a), second: node(b))
            }
        }
        let pool = TabSurfacePool(slotFactory: MockTabSurfaceSlotFactory()), tab = pool.commit(item: item("a"))
        func tell(_ root: SplitNode<String>, focused: String) {
            pool.syncAxonWindowLayouts(["h1:w1": AxonWindowSummary(
                hostId: "h1", sessionId: "s", windowId: "w1", windowIndex: 0, windowName: "w",
                splitTree: AxonSplitTree(root: node(root), focusedPaneId: focused), activePaneId: focused
            )], allItemsByKey: Dictionary(uniqueKeysWithValues: root.paneIDs.map { ("h1:\($0)", item($0)) }))
        }
        tell(root, focused: "a")
        return Split(focus: { pool.focusTmuxPane(paneID: $0, in: tab.id) }, focused: { tab.tmuxSplitTree?.focusedPaneID }) { name in
            let rest = root.map { $0 == name ? nil : $0 }!
            // The focus of the server is somewhere else.
            let layout = { tell(rest, focused: rest.paneIDs.last!) }
            switch news {
            case .layoutOnly: return [layout]
            case .exitFirst: return [{ tab.tmuxPaneSlots[name]?.onExit?(0) }, { tell(root, focused: name) }, layout]
            case .agentsFirst:
                let host = HostConfig(id: "h1", label: "h1")
                // Both come in one go.
                return [{
                    pool.syncSnapshots([HostSnapshot(host: host, online: true, items: rest.paneIDs.map(item))], hiddenStore: HiddenStore(fileURL: nil))
                    layout()
                }]
            }
        }
    }

    private func checkClosings(_ backend: String, _ open: (SplitNode<String>) -> Split) {
        for (name, root, heirs) in Self.closings {
            for (closed, next) in heirs {
                for heir in next {
                    let split = open(root), note = "\(backend), \(name): closing \(closed)"
                    for pane in root.paneIDs where pane != closed && pane != heir { split.focus(pane) }
                    split.focus(heir)
                    split.focus(closed)
                    for (step, act) in split.close(closed).enumerated() {
                        act()
                        XCTAssertEqual(split.focused(), heir, "\(note), step \(step)")
                    }
                }
                // Another one has the focus.
                for other in root.paneIDs where other != closed {
                    let split = open(root)
                    split.focus(other)
                    split.close(closed).forEach { $0() }
                    XCTAssertEqual(split.focused(), other, "\(backend), \(name): closing \(closed) next to the focus")
                }
            }
        }
    }

    func testFocusAfterClosingALocalPane() {
        checkClosings("local") { openLocal($0, isZoomed: false) }
        checkClosings("local, zoomed") { openLocal($0, isZoomed: true) }
    }

    func testFocusAfterClosingAPaneOfSeveralHosts() { checkClosings("composite", openComposite) }

    func testFocusAfterClosingAnAxonPane() { for news in News.allCases { checkClosings("Axon \(news)") { openAxon($0, news) } } }

    func testCloseFallbackFocusAndLocalSplitClosing() {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        let local = pool.newLocalTab(activate: true)
        let secondPane = pool.splitFocusedLocal(axis: .horizontal)
        XCTAssertNotNil(secondPane)
        XCTAssertEqual(local.paneCount, 2)

        // First Cmd+W closes only the focused split pane, leaving the tab alive.
        pool.closeFocusedPaneOrTab()
        XCTAssertEqual(pool.tabs.count, 1)
        XCTAssertEqual(local.paneCount, 1)

        let t1 = pool.commit(item: makeItem(hostID: "linux", paneID: "%1"), activate: true)
        let t2 = pool.commit(item: makeItem(hostID: "linux", paneID: "%2"), activate: true)
        let t1Slot = t1.tmuxSlot as? MockSurfaceSlot

        // Closing active t2 focuses t1 cleanly.
        pool.closeTab(id: t2.id)
        XCTAssertEqual(pool.activeTabID, t1.id)
        assertOnlyActiveTabVisible(in: pool, factory: factory)

        // Closing t1 terminates its local viewer slot (detach) and falls back to local tab.
        pool.closeTab(id: t1.id)
        XCTAssertEqual(t1Slot?.terminateCount, 1)
        XCTAssertEqual(pool.activeTabID, local.id)
        assertOnlyActiveTabVisible(in: pool, factory: factory)
    }

    func testLRUEvictionCapsCommittedTmuxAt12WithoutEvictingActiveOrLocal() throws {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory, maxCommittedTmuxSurfaces: 12)

        let local1 = pool.newLocalTab(activate: true)
        let local2 = pool.newLocalTab(activate: true)

        var committedTabs: [ManagedTab] = []
        for i in 1...14 {
            let tab = pool.commit(item: makeItem(hostID: "linux", paneID: "%\(i)"), activate: true)
            committedTabs.append(tab)
            XCTAssertLessThanOrEqual(pool.liveCommittedTmuxSurfaceCount, 12)
        }

        XCTAssertEqual(pool.liveCommittedTmuxSurfaceCount, 12)
        XCTAssertEqual(committedTabs.count, 14)

        // Oldest two committed tabs (%1, %2) must be evicted (metadata preserved, slot terminated).
        XCTAssertNil(committedTabs[0].tmuxSlot)
        XCTAssertNil(committedTabs[1].tmuxSlot)
        XCTAssertEqual(committedTabs[0].itemKey, "linux:%1")
        XCTAssertEqual(committedTabs[1].itemKey, "linux:%2")

        // Active tab (%14) and both local native tabs MUST remain live.
        XCTAssertNotNil(committedTabs[13].tmuxSlot)
        XCTAssertEqual(pool.activeTabID, committedTabs[13].id)
        XCTAssertEqual(local1.localSlots.count, 1)
        XCTAssertEqual(local2.localSlots.count, 1)
        assertOnlyActiveTabVisible(in: pool, factory: factory)

        // Activating evicted %1 transparently hydrates it and evicts %3 (next LRU).
        pool.activateTab(id: committedTabs[0].id)
        XCTAssertNotNil(committedTabs[0].tmuxSlot)
        XCTAssertNil(committedTabs[2].tmuxSlot)
        XCTAssertEqual(pool.liveCommittedTmuxSurfaceCount, 12)
        XCTAssertEqual(pool.activeTabID, committedTabs[0].id)
        assertOnlyActiveTabVisible(in: pool, factory: factory)
    }

    func testMultiPaneWindowCountsAndRoutesAwayFromControlMode() {
        let host = HostConfig(id: "linux", label: "linux", ssh: "linux", controlMode: true)
        let raw = [
            DiscoveryScripts.markerPanes,
            "%1<|NX|>dev<|NX|>1<|NX|>lead<|NX|>0<|NX|>100<|NX|>/dev/pts/1<|NX|>claude<|NX|>/tmp/app<|NX|>claude",
            "%2<|NX|>dev<|NX|>1<|NX|>lead<|NX|>1<|NX|>101<|NX|>/dev/pts/2<|NX|>nvim<|NX|>/tmp/app<|NX|>nvim",
            "%3<|NX|>dev<|NX|>2<|NX|>solo<|NX|>0<|NX|>102<|NX|>/dev/pts/3<|NX|>claude<|NX|>/tmp/solo<|NX|>claude",
            DiscoveryScripts.markerPS,
        ].joined(separator: "\n")

        let (panes, _) = DiscoveryEngine.parseHostOutput(host: host, raw: raw)
        XCTAssertEqual(panes.count, 3)
        XCTAssertEqual(panes[0].windowPaneCount, 2)
        XCTAssertEqual(panes[1].windowPaneCount, 2)
        XCTAssertEqual(panes[2].windowPaneCount, 1)

        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let ccManager = TmuxCCSessionManager()
        let liveFactory = LiveTabSurfaceSlotFactory(
            controller: controller,
            ccSessionManager: ccManager,
            hostConfigProvider: { _ in host }
        )

        let splitItem = AgentItem(key: "linux:%1", pane: panes[0], provider: .claude, state: .idle, displayName: "lead")
        let soloItem = AgentItem(key: "linux:%3", pane: panes[2], provider: .claude, state: .idle, displayName: "solo")
        // Multi-pane windows now stay on tmux -C so Ghostty renders native splits side-by-side.
        XCTAssertTrue(liveFactory.prefersControlMode(for: splitItem))
        XCTAssertTrue(liveFactory.prefersControlMode(for: soloItem))
    }

    func testRebindHostTerminatesOldSlotsAndRehydratesActiveTab() {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        let item1 = makeItem(hostID: "linux", paneID: "%1")
        let item2 = makeItem(hostID: "linux", paneID: "%2")
        let other = makeItem(hostID: "mini", paneID: "%9")

        let tab1 = pool.commit(item: item1, activate: true)
        let tab2 = pool.commit(item: item2, activate: false)
        let otherTab = pool.commit(item: other, activate: false)

        let oldSlot1 = tab1.tmuxSlot as? MockSurfaceSlot
        let oldSlot2 = tab2.tmuxSlot as? MockSurfaceSlot
        let otherSlot = otherTab.tmuxSlot as? MockSurfaceSlot

        pool.rebindHost(hostID: "linux")

        XCTAssertEqual(oldSlot1?.terminateCount, 1)
        XCTAssertEqual(oldSlot2?.terminateCount, 1)
        XCTAssertEqual(otherSlot?.terminateCount, 0)
        XCTAssertNotNil(tab1.tmuxSlot)
        XCTAssertTrue(tab1.tmuxSlot !== oldSlot1)
        XCTAssertNil(tab2.tmuxSlot)
        XCTAssertTrue(otherTab.tmuxSlot === otherSlot)
        assertOnlyActiveTabVisible(in: pool, factory: factory)
    }

    func testPreviewSplitLifecycleReusesSiblingsClearsOnSwitchAndTearsDownCleanly() async throws {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        let p1 = makeItem(hostID: "linux", paneID: "%1", title: "lead")
        let p2 = makeItem(hostID: "linux", paneID: "%2", title: "lead")
        let p3 = makeItem(hostID: "linux", paneID: "%3", title: "solo")
        let p4 = makeItem(hostID: "linux", paneID: "%4", title: "pair")
        let p5 = makeItem(hostID: "linux", paneID: "%5", title: "other")

        let previewTab = pool.preview(item: p1)
        let warmSlot = try XCTUnwrap(pool.previewSlotsByHost["linux"] as? MockSurfaceSlot)

        let splitNode = SplitNode<String>.split(axis: .horizontal, ratio: 0.5, first: .leaf("%1"), second: .leaf("%2"))
        previewTab.tmuxWindowID = "@1"
        previewTab.tmuxSplitTree = SplitTree(root: splitNode, focusedPaneID: "%1")
        previewTab.tmuxLayout = TmuxParsedLayout(
            root: splitNode,
            paneRects: ["%1": TmuxLayoutRect(x: 0, y: 0, width: 60, height: 40), "%2": TmuxLayoutRect(x: 61, y: 0, width: 60, height: 40)],
            activePaneID: "%1",
            windowWidth: 121,
            windowHeight: 40
        )

        // Switching preview to sibling pane %2 keeps the split tree and focuses %2 without switching the warm slot target.
        let samePreview = pool.preview(item: p2)
        XCTAssertTrue(samePreview === previewTab)
        XCTAssertEqual(previewTab.tmuxSplitTree?.focusedPaneID, "%2")
        XCTAssertEqual(previewTab.tmuxWindowID, "@1")
        XCTAssertEqual(warmSlot.switchedTargets, [])

        // Switching preview to a pane in another window clears split state while reusing the warm host slot.
        let switchedPreview = pool.preview(item: p3)
        await Task.yield()
        XCTAssertTrue(switchedPreview === previewTab)
        XCTAssertNil(previewTab.tmuxSplitTree)
        XCTAssertNil(previewTab.tmuxWindowID)
        XCTAssertNil(previewTab.tmuxLayout)
        XCTAssertEqual(warmSlot.switchedTargets, ["linux:%3"])
        XCTAssertEqual(warmSlot.terminateCount, 0)

        // Re-attach a 2-pane split (%3 / %4) and commit sibling %4: removes duplicate preview tab without killing warm slot.
        let splitNode2 = SplitNode<String>.split(axis: .horizontal, ratio: 0.5, first: .leaf("%3"), second: .leaf("%4"))
        previewTab.tmuxWindowID = "@2"
        previewTab.tmuxSplitTree = SplitTree(root: splitNode2, focusedPaneID: "%3")
        let committed = pool.commit(item: p4, activate: true)
        XCTAssertEqual(pool.tabs.filter { $0.kind == .preview }.count, 0)
        XCTAssertEqual(pool.activeTabID, committed.id)
        XCTAssertEqual(warmSlot.terminateCount, 0)
        XCTAssertNotNil(pool.previewSlotsByHost["linux"])

        // Attaching split state to committed tab deduplicates sibling preview & commit requests.
        committed.tmuxWindowID = "@2"
        committed.tmuxSplitTree = SplitTree(root: splitNode2, focusedPaneID: "%4")
        let dedupedPreview = pool.preview(item: p3)
        XCTAssertTrue(dedupedPreview === committed)
        XCTAssertEqual(committed.tmuxSplitTree?.focusedPaneID, "%3")
        XCTAssertEqual(pool.tabs.filter { $0.kind == .preview }.count, 0)

        // Closing a split preview tab clears split state and terminates the warm host slot.
        let closingPreview = pool.preview(item: p5)
        let splitNode3 = SplitNode<String>.split(axis: .horizontal, ratio: 0.5, first: .leaf("%5"), second: .leaf("%6"))
        closingPreview.tmuxWindowID = "@3"
        closingPreview.tmuxSplitTree = SplitTree(root: splitNode3, focusedPaneID: "%5")
        pool.closeTab(id: closingPreview.id)
        XCTAssertNil(closingPreview.tmuxSplitTree)
        XCTAssertNil(pool.previewSlotsByHost["linux"])
        XCTAssertEqual(warmSlot.terminateCount, 1)
    }

    func testSyncSnapshotsClosesDeadTabOnlyOnOnlineHost() {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        let hiddenStore = HiddenStore()

        let itemA = makeItem(hostID: "linux", paneID: "%1")
        let itemB = makeItem(hostID: "mac", paneID: "%2")
        let tabA = pool.commit(item: itemA, activate: true)
        let tabB = pool.commit(item: itemB, activate: false)

        let linuxHost = HostConfig(id: "linux", label: "linux", local: false, ssh: "linux")
        let macHost = HostConfig(id: "mac", label: "mac", local: false, ssh: "mac")

        // When host "linux" is offline, tabA must stay open.
        let closedOffline = pool.syncSnapshots([
            HostSnapshot(host: linuxHost, online: false, items: []),
            HostSnapshot(host: macHost, online: true, items: [itemB]),
        ], hiddenStore: hiddenStore)
        XCTAssertFalse(closedOffline)
        XCTAssertTrue(pool.tabs.contains(where: { $0.id == tabA.id }))

        // When host "linux" is online and %1 vanished (e.g. kill-pane / exit), tabA closes cleanly.
        let closedOnline = pool.syncSnapshots([
            HostSnapshot(host: linuxHost, online: true, items: []),
            HostSnapshot(host: macHost, online: true, items: [itemB]),
        ], hiddenStore: hiddenStore)
        XCTAssertTrue(closedOnline)
        XCTAssertFalse(pool.tabs.contains(where: { $0.id == tabA.id }))
        XCTAssertEqual(pool.activeTabID, tabB.id)
    }

    func testMaxPreviewSlotsEvictsLRUAndCommitPromotesExactPreviewSlot() {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory, maxCommittedTmuxSurfaces: 3, maxPreviewSlots: 1)

        let linuxItem = makeItem(hostID: "linux", paneID: "%1")
        let macItem = makeItem(hostID: "mac", paneID: "%2")

        pool.preview(item: linuxItem)
        let linuxSlot = pool.previewSlotsByHost["linux"] as? MockSurfaceSlot
        XCTAssertEqual(pool.previewSlotsByHost.count, 1)

        // Previewing another host evicts the previous host's warm preview slot.
        pool.preview(item: macItem)
        XCTAssertEqual(pool.previewSlotsByHost.count, 1)
        XCTAssertNil(pool.previewSlotsByHost["linux"])
        XCTAssertEqual(linuxSlot?.terminateCount, 1)

        let macSlot = pool.previewSlotsByHost["mac"] as? MockSurfaceSlot
        let createdBefore = factory.createdTmuxSlots.count

        // Committing the exact previewed item promotes the warm slot directly (zero new slot).
        let committed = pool.commit(item: macItem, activate: true)
        XCTAssertEqual(factory.createdTmuxSlots.count, createdBefore)
        XCTAssertTrue(committed.tmuxSlot === macSlot)
        XCTAssertEqual(macSlot?.terminateCount, 0)
        XCTAssertNil(pool.previewSlotsByHost["mac"])
    }

    func testOpeningAPaneOfAMergedTab() throws {
        let pool = TabSurfacePool(slotFactory: MockTabSurfaceSlotFactory())
        let items = [("a", "%1"), ("b", "%2"), ("c", "%3")].map { makeItem(hostID: $0.0, paneID: $0.1, title: $0.0) }
        let tab = pool.commit(item: items[0])
        let second = try XCTUnwrap(pool.dockPane(item: items[1], position: .right, in: tab.id))
        func focused() -> String? { (tab.focusedDockedSlot as? MockSurfaceSlot)?.target.key }

        tab.zoomedDockedPaneID = second.id
        XCTAssertEqual(pool.visibleItemKeys, [items[1].key])
        pool.commit(item: items[0], activate: false)
        XCTAssertEqual(focused(), items[1].key)
        XCTAssertEqual(tab.zoomedDockedPaneID, second.id)
        XCTAssertEqual(pool.commit(item: items[0]).id, tab.id)
        XCTAssertEqual(focused(), items[0].key)
        XCTAssertNil(tab.zoomedDockedPaneID)
        XCTAssertEqual(pool.visibleItemKeys, [items[0].key, items[1].key])

        // Once taken out, the first pane is not in the tab any more.
        let first = try XCTUnwrap(tab.tmuxSlot)
        _ = try XCTUnwrap(pool.dockPane(item: items[2], position: .right, in: tab.id))
        XCTAssertTrue(pool.undockPane(paneID: first.id, in: tab.id))
        XCTAssertNotEqual(pool.preview(item: items[0]).id, tab.id)
        XCTAssertNotEqual(pool.commit(item: items[0]).id, tab.id)
        XCTAssertEqual(pool.dockedItemKeys(in: tab), [items[1].key, items[2].key])
    }

    func testClosingATabTakesItsPanesOutOfTheOpenedOnes() throws {
        let pool = TabSurfacePool(slotFactory: MockTabSurfaceSlotFactory())
        let items = (1 ... 5).map { makeItem(hostID: "h", paneID: "%\($0)") }
        func opened() -> [String] { pool.openedItemKeys.map { String($0.dropFirst(3)) } }
        for item in items[...2] + [items[0], items[0]] {
            pool.commit(item: item)
            pool.noteOpened(key: item.key)
        }
        XCTAssertEqual(opened(), ["1", "3", "2"])

        // The next preview takes over the tab of the one before, but nobody closed that one.
        for item in items[3...] {
            pool.preview(item: item)
            pool.noteOpened(key: item.key)
        }
        XCTAssertEqual(opened(), ["5", "4", "1", "3", "2"])
        pool.closeTab(id: try XCTUnwrap(pool.activeTabID))
        XCTAssertEqual(opened(), ["4", "1", "3", "2"])

        let tab = pool.commit(item: items[0])
        let docked = try XCTUnwrap(pool.dockPane(item: items[4], position: .right, in: tab.id))
        pool.noteOpened(key: items[4].key)
        XCTAssertTrue(pool.undockPane(paneID: docked.id, in: tab.id))
        XCTAssertEqual(opened(), ["4", "1", "3", "2"])
        pool.dockPane(item: items[4], position: .right, in: tab.id)
        pool.noteOpened(key: items[4].key)
        pool.closeTab(id: tab.id)
        XCTAssertEqual(opened(), ["4", "3", "2"])

        for number in 0 ..< 200 { pool.noteOpened(key: "h:%\(number)") }
        XCTAssertEqual(pool.openedItemKeys.count, 64)
        XCTAssertEqual(opened().first, "199")
    }

    func testWhatIsInViewFollowsThePreviewAtOnce() {
        let pool = TabSurfacePool(slotFactory: MockTabSurfaceSlotFactory())
        for pane in ["%1", "%2", "%1"] {
            let item = makeItem(hostID: "a", paneID: pane, title: pane)
            pool.preview(item: item)
            XCTAssertEqual(pool.visibleItemKeys, [item.key])
        }
    }

    func testDockAndUndockCrossHostPanesWithoutKillingPrimary() throws {
        let factory = MockTabSurfaceSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        let hostA = HostConfig(id: "linux", label: "linux", ssh: "linux")
        let hostB = HostConfig(id: "mini", label: "mini", ssh: "mini")
        let primaryItem = makeItem(hostID: "linux", paneID: "%1", title: "primary")
        let axonItem = AgentItem(
            key: "mini:p-9",
            pane: PaneInfo(hostID: "mini", hostLabel: "mini", paneID: "p-9", session: "agents", backendKind: .native),
            provider: .agy,
            state: .running,
            displayName: "axon-agent"
        )

        // Start from a preview tab; docking must promote it to committedTmux first.
        let previewTab = pool.preview(item: primaryItem)
        XCTAssertEqual(previewTab.kind, .preview)

        let pulledSlot = try XCTUnwrap(pool.dockPane(item: axonItem, position: .left, in: previewTab.id) as? MockSurfaceSlot)
        let activeTab = try XCTUnwrap(pool.activeTab)
        XCTAssertEqual(activeTab.kind, .committedTmux)
        XCTAssertTrue(activeTab.isDockedComposite)
        XCTAssertEqual(activeTab.paneCount, 2)
        XCTAssertEqual(pool.dockedItemKeys(in: activeTab), ["linux:%1", "mini:p-9"])

        // Docked left puts pulled pane first and focuses it.
        let tree = try XCTUnwrap(activeTab.dockedSplitTree)
        XCTAssertEqual(tree.paneIDs.first, pulledSlot.id)
        XCTAssertEqual(tree.focusedPaneID, pulledSlot.id)

        // Re-docking an already-docked item focuses instead of duplicating.
        let dup = pool.dockPane(item: axonItem, position: .right, in: activeTab.id)
        XCTAssertTrue(dup === pulledSlot)
        XCTAssertEqual(activeTab.paneCount, 2)

        // Committing an already-docked item (e.g. from a notification click) focuses it without duplicating tabs.
        let tabCountBeforeCommit = pool.tabs.count
        let committedDocked = pool.commit(item: axonItem, activate: true)
        XCTAssertEqual(committedDocked.id, activeTab.id)
        XCTAssertEqual(pool.tabs.count, tabCountBeforeCommit)
        XCTAssertEqual(activeTab.dockedSplitTree?.focusedPaneID, pulledSlot.id)

        // So does moving to one of its panes in the sidebar.
        for item in [primaryItem, axonItem] {
            XCTAssertEqual(pool.preview(item: item).id, activeTab.id)
            XCTAssertEqual((activeTab.focusedDockedSlot as? MockSurfaceSlot)?.target.key, item.key)
            XCTAssertEqual(pool.tabs.count, tabCountBeforeCommit)
        }

        // Undocking the pulled pane terminates ONLY its local viewer and collapses back to primary.
        let primarySlot = try XCTUnwrap(activeTab.tmuxSlot as? MockSurfaceSlot)
        XCTAssertTrue(pool.undockPane(paneID: pulledSlot.id, in: activeTab.id))
        XCTAssertEqual(pulledSlot.terminateCount, 1)
        XCTAssertEqual(primarySlot.terminateCount, 0)
        XCTAssertFalse(activeTab.isDockedComposite)
        XCTAssertEqual(activeTab.paneCount, 1)
        XCTAssertEqual(activeTab.itemKey, "linux:%1")

        // Dock again and verify undocking the ORIGINAL primary promotes the pulled pane cleanly.
        let pulledAgain = try XCTUnwrap(pool.dockPane(item: axonItem, position: .right, in: activeTab.id) as? MockSurfaceSlot)
        XCTAssertTrue(pool.undockPane(paneID: primarySlot.id, in: activeTab.id))
        XCTAssertEqual(primarySlot.terminateCount, 1)
        XCTAssertEqual(pulledAgain.terminateCount, 0)
        XCTAssertFalse(activeTab.isDockedComposite)
        XCTAssertTrue(activeTab.tmuxSlot === pulledAgain)
        XCTAssertEqual(activeTab.itemKey, "mini:p-9")

        // Dock primary back and verify syncSnapshots auto-undocks a vanished pane on an online host.
        let reDocked = try XCTUnwrap(pool.dockPane(item: primaryItem, position: .left, in: activeTab.id) as? MockSurfaceSlot)
        XCTAssertTrue(activeTab.isDockedComposite)
        let closedAny = pool.syncSnapshots([
            HostSnapshot(host: hostA, online: true, items: []), // primaryItem vanished
            HostSnapshot(host: hostB, online: true, items: [axonItem]),
        ], hiddenStore: HiddenStore())
        XCTAssertTrue(closedAny)
        XCTAssertEqual(reDocked.terminateCount, 1)
        XCTAssertFalse(activeTab.isDockedComposite)
        XCTAssertEqual(activeTab.itemKey, "mini:p-9")
    }

    /// tmux moves the focus to a new pane also while another one is zoomed.
    @MainActor
    func testTheIDIsThatOfThePaneOnTheScreen() {
        func slot(_ id: String) -> MockSurfaceSlot {
            MockSurfaceSlot(kind: .remoteTmux, title: id, workingDirectory: nil, target: makeItem(hostID: "linux", paneID: id))
        }
        let tab = ManagedTab(kind: .committedTmux, title: "tab", item: makeItem(hostID: "linux", paneID: "%1"))
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "%1")
        tab.tmuxSplitTree = SplitTree(rootPaneID: "%1").splittingFocused(axis: .horizontal, newPaneID: "%4")
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "%4", "also without a terminal, as in a tab that is put away")
        tab.tmuxPaneSlots = ["%1": slot("%1"), "%4": slot("%4")]
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "%4")
        tab.zoomedRemotePaneID = "%1"
        XCTAssertEqual(tab.activePaneIDInfo?.fullID, "%1")
        XCTAssertTrue(tab.slotInFront === tab.tmuxPaneSlots["%1"])

        tab.zoomedRemotePaneID = nil
        tab.tmuxPaneSlots = [:]
        tab.tmuxSplitTree = SplitTree(rootPaneID: " ")
        XCTAssertNil(tab.activePaneIDInfo?.fullID)
        tab.item = nil
        XCTAssertNil(tab.activePaneIDInfo?.fullID)
    }

    @MainActor
    func testPullPaneModelFiltersAndCyclesDirection() {
        let a = ProjectedItem(item: makeItem(hostID: "linux", paneID: "%1", title: "alpha-agent"))
        let b = ProjectedItem(item: makeItem(hostID: "mini", paneID: "%2", title: "beta-shell"))
        let model = PullPaneModel(items: [a, b])
        XCTAssertEqual(model.position, .right)
        for side in [DockSplitPosition.top, .bottom, .left, .right] {
            model.movePosition(by: 1)
            XCTAssertEqual(model.position, side)
        }

        model.updateQuery("beta")
        XCTAssertEqual(model.results.count, 1)
        XCTAssertEqual(model.selectedItem()?.key, "mini:%2")
    }

    func testDockPanePassesEstimatedHalfViewportToNewSlot() throws {
        var capturedInitialViewports: [(columns: Int, rows: Int)?] = []
        final class ViewportAwareFactory: TabSurfaceSlotFactory {
            weak var pool: TabSurfacePool?
            let onCreate: ((columns: Int, rows: Int)?) -> Void
            init(onCreate: @escaping ((columns: Int, rows: Int)?) -> Void) {
                self.onCreate = onCreate
            }
            func makeLocalSlot(workingDirectory: String?, initialTitle: String) -> any SurfaceSlotHandle {
                MockSurfaceSlot(
                    kind: .localNative,
                    title: initialTitle,
                    workingDirectory: workingDirectory,
                    target: AgentItem(key: "local:%0", pane: PaneInfo(hostID: "local", local: true, paneID: "%0"), provider: .shell, state: .idle, displayName: initialTitle)
                )
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                onCreate(pool?.lastKnownSinglePaneViewport)
                return MockSurfaceSlot(kind: .remoteTmux, title: item.displayName, workingDirectory: item.pane.cwd, deckID: deckID, target: item)
            }
        }

        let factory = ViewportAwareFactory { capturedInitialViewports.append($0) }
        let pool = TabSurfacePool(slotFactory: factory)
        factory.pool = pool

        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let primaryAxon = AgentItem(
            key: "mini:p-1",
            pane: PaneInfo(hostID: "mini", hostLabel: "mini", paneID: "p-1", session: "work", backendKind: .native),
            provider: .agy,
            state: .idle,
            displayName: "primary"
        )
        let realSlot = AxonTerminalSlot(
            deckID: "d1",
            target: primaryAxon,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused.sock"),
            initialViewport: (columns: 160, rows: 40)
        )
        defer { realSlot.terminate() }

        let tab = pool.commit(item: primaryAxon, activate: true)
        tab.tmuxSlot = realSlot
        XCTAssertEqual(pool.lastKnownSinglePaneViewport?.columns, 160)
        XCTAssertEqual(pool.lastKnownSinglePaneViewport?.rows, 40)

        let secondItem = makeItem(hostID: "linux", paneID: "%2", title: "right")
        _ = pool.dockPane(item: secondItem, position: .right, in: tab.id)
        XCTAssertEqual(capturedInitialViewports.last??.columns, 80)
        XCTAssertEqual(capturedInitialViewports.last??.rows, 40)

        let thirdItem = makeItem(hostID: "linux", paneID: "%3", title: "bottom")
        _ = pool.dockPane(item: thirdItem, position: .bottom, in: tab.id)
        XCTAssertNil(pool.lastKnownSinglePaneViewport)
    }

    func testStageContainerHitTestIgnoresDetachedAndHiddenContainers() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = root

        let visibleContainer = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        root.addSubview(visibleContainer)

        let hiddenAncestor = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        hiddenAncestor.isHidden = true
        let hiddenChild = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        hiddenAncestor.addSubview(hiddenChild)
        root.addSubview(hiddenAncestor)

        let detached = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))

        XCTAssertTrue(StageViewController.isContainerHitTestable(visibleContainer, in: window))
        XCTAssertFalse(StageViewController.isContainerHitTestable(hiddenChild, in: window))
        XCTAssertFalse(StageViewController.isContainerHitTestable(detached, in: window))
        XCTAssertFalse(StageViewController.isContainerHitTestable(visibleContainer, in: nil))
    }

    func testPreviewSwitchCancelsSupersededSwitchTask() async {
        @MainActor
        final class SlowSwitchSlot: TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind = .remoteTmux
            let deckID: String
            var target: AgentItem
            var title: String
            var workingDirectory: String?
            var isLoading = false
            var isRunning = true
            var nsView: NSView?
            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?
            var cancelledTargets: [String] = []
            var completedTargets: [String] = []
            init(target: AgentItem, deckID: String) {
                self.target = target
                self.title = target.displayName
                self.deckID = deckID
            }
            func start() throws {}
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { isRunning = false }
            func updateMetadata(from item: AgentItem) { target = item }
            func switchTarget(to item: AgentItem) async {
                if item.key.hasSuffix("%2") {
                    do {
                        try await Task.sleep(for: .milliseconds(200))
                    } catch {
                        cancelledTargets.append(item.key)
                        return
                    }
                }
                completedTargets.append(item.key)
                target = item
            }
        }

        @MainActor
        final class SlowFactory: TabSurfaceSlotFactory {
            var created: [SlowSwitchSlot] = []
            func makeLocalSlot(workingDirectory _: String?, initialTitle _: String) -> any SurfaceSlotHandle {
                fatalError("unused")
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                let s = SlowSwitchSlot(target: item, deckID: deckID)
                created.append(s)
                return s
            }
        }

        let factory = SlowFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        let p1 = makeItem(hostID: "h1", paneID: "%1")
        let p2 = makeItem(hostID: "h1", paneID: "%2")
        let p3 = makeItem(hostID: "h1", paneID: "%3")
        pool.preview(item: p1)
        pool.preview(item: p2)
        try? await Task.sleep(for: .milliseconds(20))
        pool.preview(item: p3)
        try? await Task.sleep(for: .milliseconds(250))

        let slot = try? XCTUnwrap(factory.created.first)
        XCTAssertEqual(slot?.cancelledTargets, ["h1:%2"])
        XCTAssertEqual(slot?.completedTargets, ["h1:%3"])
        XCTAssertEqual(slot?.target.key, "h1:%3")

        // Away and back before the switch starts: the terminal must stay with the pane that is shown.
        pool.preview(item: p1)
        pool.preview(item: p3)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(pool.activeTab?.itemKey, "h1:%3")
        XCTAssertEqual(slot?.completedTargets, ["h1:%3"])
        XCTAssertEqual(slot?.target.key, "h1:%3")
    }

    func testCompositeTabSplitsLocalSafelyAndCollapsesHomogeneousSurvivors() throws {
        @MainActor
        final class FakeSlot: SurfaceSlotHandle, TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind
            let deckID: String
            var target: AgentItem
            var title: String
            var workingDirectory: String? = "/tmp"
            var isLoading = false
            var isRunning = true
            let nsView: NSView? = nil
            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?
            init(kind: TerminalBackendKind, target: AgentItem, deckID: String, title: String) {
                self.kind = kind
                self.target = target
                self.deckID = deckID
                self.title = title
            }
            func start() throws {}
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { isRunning = false }
            func updateMetadata(from item: AgentItem) { target = item }
            func switchTarget(to item: AgentItem) async { target = item }
        }

        @MainActor
        final class CompositeFactory: TabSurfaceSlotFactory {
            var localCount = 0
            func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
                localCount += 1
                let dummy = AgentItem(
                    key: "local:s\(localCount)",
                    pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%\(localCount)", session: "local", windowName: initialTitle),
                    provider: .shell,
                    state: .idle,
                    displayName: "\(initialTitle)-\(localCount)"
                )
                return FakeSlot(kind: .localNative, target: dummy, deckID: "loc_\(localCount)", title: "\(initialTitle)-\(localCount)")
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                FakeSlot(kind: .remoteTmux, target: item, deckID: deckID, title: item.displayName)
            }
        }

        let factory = CompositeFactory()
        let pool = TabSurfacePool(slotFactory: factory)

        // 1. Local tab with 2 local panes + 1 docked remote pane.
        let tab = pool.newLocalTab()
        let local2 = try XCTUnwrap(pool.splitFocusedLocal(axis: .horizontal))
        let remoteA = AgentItem(
            key: "linux:%1",
            pane: PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "%1", session: "s", windowIndex: 0, windowName: "w", paneIndex: 0, cwd: "/tmp", windowID: "@1"),
            provider: .claude,
            state: .idle,
            displayName: "r1"
        )
        let dockedRemote = try XCTUnwrap(pool.dockPane(item: remoteA, position: .right, in: tab.id))
        XCTAssertTrue(tab.isDockedComposite)
        XCTAssertEqual(tab.paneCount, 3)

        // splitFocusedLocal must refuse while composite; splitFocusedLocalInDockedComposite returns nil on remote focus.
        XCTAssertNil(pool.splitFocusedLocal(axis: .vertical))
        XCTAssertNil(pool.splitFocusedLocalInDockedComposite(axis: .vertical))

        // Focus a local pane inside composite -> splitFocusedLocalInDockedComposite succeeds and adds to dockedSplitTree.
        pool.focusDockedPane(paneID: local2.id, in: tab.id)
        let local3 = try XCTUnwrap(pool.splitFocusedLocalInDockedComposite(axis: .vertical))
        XCTAssertEqual(tab.dockedSplitTree?.paneCount, 4)
        XCTAssertTrue(tab.localSlots[local3.id] != nil)

        // Removing the single remote pane collapses all 3 surviving local panes back to normal .localNative split.
        pool.undockPane(paneID: dockedRemote.id, in: tab.id)
        XCTAssertFalse(tab.isDockedComposite)
        XCTAssertEqual(tab.splitTree?.paneCount, 3)
        XCTAssertEqual(tab.paneCount, 3)

        // 2. Remote committed tab with same-window remote panes + 1 docked remote pane -> undocking collapses cleanly.
        let remoteB = AgentItem(
            key: "linux:%2",
            pane: PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "%2", session: "s", windowIndex: 0, windowName: "w", paneIndex: 1, cwd: "/tmp", windowID: "@1"),
            provider: .shell,
            state: .idle,
            displayName: "r2"
        )
        let remoteOther = AgentItem(
            key: "other:%9",
            pane: PaneInfo(hostID: "other", hostLabel: "other", paneID: "%9", session: "s", windowIndex: 0, windowName: "w", paneIndex: 0, cwd: "/tmp", windowID: "@9"),
            provider: .shell,
            state: .idle,
            displayName: "other"
        )
        let remoteTab = pool.commit(item: remoteA, activate: true)
        _ = try XCTUnwrap(pool.dockPane(item: remoteB, position: .right, in: remoteTab.id))
        let otherDocked = try XCTUnwrap(pool.dockPane(item: remoteOther, position: .bottom, in: remoteTab.id))
        XCTAssertTrue(remoteTab.isDockedComposite)
        XCTAssertEqual(remoteTab.paneCount, 3)

        pool.undockPane(paneID: otherDocked.id, in: remoteTab.id)
        XCTAssertFalse(remoteTab.isDockedComposite, "2 same-window remote survivors must collapse back to tmuxSplitTree")
        XCTAssertEqual(remoteTab.tmuxSplitTree?.paneCount, 2)
        XCTAssertEqual(Set(remoteTab.tmuxPaneSlots.keys), Set(["%1", "%2"]))

        // 3. Removing one of the 2 remaining remote panes collapses to a single-pane remote tab.
        let pane2ID = try XCTUnwrap(remoteTab.tmuxPaneSlots["%2"]?.id)
        _ = try XCTUnwrap(pool.dockPane(item: remoteOther, position: .bottom, in: remoteTab.id))
        XCTAssertTrue(remoteTab.isDockedComposite)
        let otherID2 = try XCTUnwrap(remoteTab.dockedSlots.first(where: { ($0.value as? any TmuxSlotHandle)?.target.key == remoteOther.key })?.key)
        pool.undockPane(paneID: otherID2, in: remoteTab.id)
        XCTAssertFalse(remoteTab.isDockedComposite)
        // Remove %1 while re-docked with remoteOther -> single surviving %2 becomes tab.tmuxSlot.
        let dockedOther3 = try XCTUnwrap(pool.dockPane(item: remoteOther, position: .bottom, in: remoteTab.id))
        let pane1UUID = try XCTUnwrap(remoteTab.dockedSlots.first(where: { ($0.value as? any TmuxSlotHandle)?.target.key == remoteA.key })?.key)
        pool.undockPane(paneID: pane1UUID, in: remoteTab.id)
        XCTAssertTrue(remoteTab.isDockedComposite, "heterogeneous remote hosts must stay composite")
        pool.undockPane(paneID: dockedOther3.id, in: remoteTab.id)
        XCTAssertFalse(remoteTab.isDockedComposite, "single surviving remote pane must collapse back to normal remote tab")
        XCTAssertNil(remoteTab.tmuxSplitTree)
        XCTAssertTrue(remoteTab.tmuxPaneSlots.isEmpty)
        XCTAssertEqual(remoteTab.tmuxSlot?.id, pane2ID)
        XCTAssertEqual(remoteTab.itemKey, remoteB.key)
    }

    // R10: reload/update shared helper updates live AxonTerminalSlot endpoint and rebinds hosts whose controlMode flipped.
    func testApplyReloadableConfigEffectsUpdatesAxonEndpointAndRebindsControlModeChangedHosts() {
        final class IdleAxonTransport: AxonTermTransport, @unchecked Sendable {
            func connect() async throws {}
            func send(_: AxonTermFrame) async throws {}
            func receive() async throws -> AxonTermFrame {
                try await Task.sleep(for: .seconds(10))
                throw AxonQuicError.streamClosed
            }
            func close() {}
        }

        let hostA = HostConfig(id: "box-a", label: "A", local: false, ssh: "a.example", controlMode: true)
        let hostB = HostConfig(id: "box-b", label: "B", local: false, ssh: "b.example", controlMode: true)
        var prevCfg = NekoxConfig(hosts: [hostA, hostB])
        prevCfg.axonSocketPath = "/tmp/old-r10.sock"
        let appState = AppState(config: prevCfg, hiddenStore: HiddenStore())
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let pool = TabSurfacePool(slotFactory: LiveTabSurfaceSlotFactory(controller: controller))
        defer { pool.terminateAll() }

        let axonItem = AgentItem(
            key: "box-b:p-1",
            pane: PaneInfo(hostID: "box-b", hostLabel: "B", paneID: "p-1", session: "s", windowName: "w", backendKind: .native, windowID: "w-1"),
            provider: .shell,
            state: .idle,
            displayName: "w"
        )
        let axonSlot = AxonTerminalSlot(
            target: axonItem,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/old-r10.sock"),
            transportFactory: { _ in IdleAxonTransport() }
        )
        let tab = pool.commit(item: axonItem, activate: true)
        tab.tmuxSlot = axonSlot

        var nextCfg = prevCfg
        nextCfg.axonSocketPath = "/tmp/new-r10.sock"
        nextCfg.hosts[0].controlMode = false

        let effects = MainWindowController.applyReloadableConfigEffects(
            previous: prevCfg,
            current: nextCfg,
            appState: appState,
            tabPool: pool
        )
        XCTAssertEqual(effects.reboundHostIDs, ["box-a"])
        XCTAssertEqual(effects.updatedAxonEndpoint, .unixSocket(path: "/tmp/new-r10.sock"))
        XCTAssertEqual(axonSlot.endpoint, .unixSocket(path: "/tmp/new-r10.sock"), "live AxonTerminalSlot must receive updated endpoint")
        XCTAssertEqual(appState.config.axonSocketPath, "/tmp/new-r10.sock")
    }

    func testTabBarContentComparisonDetectsEveryDisplayedChange() {
        let tabID = UUID()
        func bar(
            title: String = "a",
            palette: NekoxThemePalette = ThemePresets.crispLight,
            mode: ThemeAppearanceMode = .auto,
            badge: String? = nil,
            previewing: Bool = false,
            zone: FocusZone = .terminal,
            zen: Bool = false,
            attention: Int = 0,
            commandBadges: Bool = false,
            fullID: String? = nil,
            displayID: String? = nil,
            isAxon: Bool = false
        ) -> TabBarView {
            TabBarView(
                tabs: [TabBarItemModel(id: tabID, title: title, isActive: true)],
                palette: palette,
                appearanceMode: mode,
                themeBadgeText: badge,
                isThemePreviewing: previewing,
                focusZone: zone,
                isZenMode: zen,
                attentionCount: attention,
                showCommandBadges: commandBadges,
                activePaneFullID: fullID,
                activePaneDisplayID: displayID,
                activePaneIsAxon: isAxon,
                onSelectTab: { _ in },
                onCloseTab: { _ in },
                onNewTab: {},
                onCycleAppearance: {}
            )
        }

        XCTAssertTrue(bar().hasSameContent(as: bar()))
        let changed: [(String, TabBarView)] = [
            ("tabs", bar(title: "b")),
            ("palette", bar(palette: ThemePresets.crispDark)),
            ("appearanceMode", bar(mode: .crispDark)),
            ("themeBadgeText", bar(badge: "x")),
            ("isThemePreviewing", bar(previewing: true)),
            ("focusZone", bar(zone: .sidebar)),
            ("isZenMode", bar(zen: true)),
            ("attentionCount", bar(attention: 1)),
            ("showCommandBadges", bar(commandBadges: true)),
            ("activePaneFullID", bar(fullID: "x")),
            ("activePaneDisplayID", bar(displayID: "x")),
            ("activePaneIsAxon", bar(isAxon: true)),
        ]
        for (field, other) in changed {
            XCTAssertFalse(bar().hasSameContent(as: other), field)
        }
        var item = AgentItem(
            key: "h:p-1", pane: PaneInfo(hostID: "h", hostLabel: "h", local: true, paneID: "p-1", session: "s", windowName: "w", cwd: "/tmp", backendKind: .native),
            provider: .claude, state: .idle, displayName: "w"
        )
        var awake = bar(), asleep = bar()
        awake.sleepSwitch = SleepSwitch(item)
        item.sleep = AxonPaneSleep(state: .asleep, cols: 60, rows: 12)
        asleep.sleepSwitch = SleepSwitch(item)
        XCTAssertFalse(bar().hasSameContent(as: awake), "sleepSwitch")
        XCTAssertFalse(awake.hasSameContent(as: asleep), "sleepSwitch")
        var ending = bar(), rebound = bar()
        item.sleep = AxonPaneSleep(state: .ending, cols: 60, rows: 12)
        ending.sleepSwitch = SleepSwitch(item)
        XCTAssertFalse(ending.hasSameContent(as: asleep), "isReady")
        rebound.sleepShortcut = ShortcutActionID.togglePersist.defaultBinding
        XCTAssertFalse(bar().hasSameContent(as: rebound), "sleepShortcut")
    }
}
