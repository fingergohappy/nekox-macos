import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// Splits, and what the user sees of the terminals meanwhile.
class SplitTestCase: TerminalMouseTestCase {
    class Factory: TabSurfaceSlotFactory {
        let shells = ShellFactory()
        var plan = PretendAxon.Plan()
        var command = "sleep 300"
        /// By the key of the pane.
        private(set) var panes: [String: PretendAxon.Pane] = [:]

        func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle { shells.shell(command, title: initialTitle) }
        func makeControlModePaneSlot(item _: AgentItem, deckID _: String) -> TmuxCCSlot? { nil }
        func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
            let pane = PretendAxon.Pane(plan)
            panes[item.key] = pane
            return AxonTerminalSlot(
                deckID: deckID, target: item, controller: shells.controller,
                endpoint: .unixSocket(path: "/tmp/unused-axon.sock"), initialViewport: plan.estimate.map { ($0[0], $0[1]) }, transportFactory: { _ in PretendAxon(pane) }
            )
        }
    }

    enum Step: String, CaseIterable { case split, zoom, unzoom, close }

    /// One window with a tab.
    @MainActor
    final class Rig {
        let main: MainWindowController
        let factory: Factory
        let isLocal: Bool

        var last = ""
        /// What else is not as it stays.
        var check: () -> [String] = { [] }

        init(plan: PretendAxon.Plan = .init(), command: String? = nil, factory: Factory = Factory(), item first: AgentItem? = nil) throws {
            self.factory = factory
            factory.plan = plan
            isLocal = command != nil
            if let command { factory.command = command }
            var config = NekoxConfig.defaults()
            config.hosts = []
            config.disableNotifications = true
            config.muteMobilePushWhenDesktopActive = false
            config.axonSocketPath = ""
            config.axonURL = ""
            main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil), slotFactoryOverride: factory)
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 700), display: true)
            window.orderFront(nil)
            if isLocal { main.openNewTab() } else { stage.commitTmuxItem(first ?? item("p-1")) }
            main.focusTerminal()
        }

        func end() {
            main.window?.orderOut(nil)
            main.shutdown()
        }

        var stage: StageViewController { main.stageViewController }

        /// Each on a host of its own, so that they are put side by side here and not by Axon.
        func item(_ id: String) -> AgentItem {
            AgentItem(
                key: "host-\(id):\(id)",
                pane: PaneInfo(hostID: "host-\(id)", hostLabel: id, paneID: id, session: "main", windowName: "win", cwd: "/tmp", backendKind: .native, windowID: "w-\(id)"),
                provider: .shell, state: .idle, displayName: id
            )
        }

        func take(_ step: Step) {
            switch step {
            case .split where isLocal: stage.splitFocused(axis: .horizontal)
            case .split: main.tabPool.dockPane(item: item("p-2"), position: .right, in: main.tabPool.activeTab!.id)
            case .zoom, .unzoom: main.toggleActiveSplitZoom()
            case .close where isLocal: stage.closeFocusedPaneOrTab()
            case .close:
                let tab = main.tabPool.activeTab!
                if let second = tab.dockedSlots.first(where: { ($0.value as? AxonTerminalSlot)?.target.key == item("p-2").key })?.key {
                    main.tabPool.undockPane(paneID: second, in: tab.id)
                    stage.refreshUI()
                }
            }
            main.focusTerminal()
        }

        private func curtains(in view: NSView) -> [NSView] {
            (String(describing: type(of: view)) == "ReflowCurtainView" ? [view] : []) + view.subviews.flatMap { curtains(in: $0) }
        }

        var curtains: [NSView] { curtains(in: stage.view).filter { !$0.isHiddenOrHasHiddenAncestor } }

        var slots: [AxonTerminalSlot] {
            main.tabPool.activeSurfaceSlots().compactMap { $0 as? AxonTerminalSlot }.filter { $0.nsView?.isHiddenOrHasHiddenAncestor == false && $0.nsView?.window != nil }
        }

        var isSplit: Bool { factory.panes["host-p-2:p-2"].map { _ in main.tabPool.activeTab?.dockedSlots.count == 2 } ?? false }
        func pane(_ name: String) -> PretendAxon.Pane { factory.panes["host-\(name):\(name)"]! }
        func each(_ body: (PretendAxon.Pane) -> Void) { factory.panes.values.forEach(body) }
        func slot(_ name: String) -> AxonTerminalSlot { main.tabPool.activeSurfaceSlots().compactMap { $0 as? AxonTerminalSlot }.first { $0.target.displayName == name }! }
        /// What the view has room for.
        func size(_ name: String) -> [Int] { let size = slot(name).lastViewportSize; return [size.columns, size.rows] }

        private var splitView: NSSplitView? {
            func find(in view: NSView) -> NSSplitView? { (view as? NSSplitView) ?? view.subviews.lazy.filter { !$0.isHidden }.compactMap { find(in: $0) }.first }
            return find(in: stage.view)
        }
        /// Where the divider is, from 0 to 1.
        var divider: Double { splitView.map { $0.arrangedSubviews[0].frame.width / $0.bounds.width } ?? 0 }
        func setDivider(to place: Double) {
            guard let splitView else { return }
            splitView.setPosition(splitView.bounds.width * place, ofDividerAt: 0)
        }
        /// The divider, let go at once.
        func drag(to place: Double) {
            stage.beginInteractiveStageReflow(debounceMs: 90, settleMs: 95)
            setDivider(to: place)
        }
        /// The user takes the edge of the window and lets go of it again, without a new size.
        func nudge() {
            stage.beginStageReflowTransition()
            stage.endStageReflowTransition()
        }

        /// What is not as it stays: a pane whose text is for another size than it has room for.
        var unfinished: [String] {
            slots.compactMap { slot in
                let size = slot.lastViewportSize, rows = (slot.visibleTextForTesting ?? "").split(separator: "\n", omittingEmptySubsequences: false)
                let rule = rows.first?.prefix { $0 == "=" }.count ?? 0
                let server = slot.serverViewportSize ?? (0, 0)
                guard server != size || rule != size.columns else { return nil }
                return "\(slot.target.displayName): room \(size.columns)x\(size.rows), server \(server.columns)x\(server.rows), rule \(rule)"
            } + check()
        }
    }

    struct Reveal {
        /// Milliseconds from the key to the first curtain that begins to fade, and to when half of the last one is gone.
        var start = -1, seen = -1
        var unfinished: [String] = []
        /// Curtains that came back after they had gone.
        var again = 0
    }

    /// Follows one step until nothing has been covered for a while.
    func follow(_ rig: Rig, _ act: () -> Void) async throws -> Reveal {
        let start = ContinuousClock.now
        func time() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }
        func opacity(_ view: NSView) -> Float { view.layer?.presentation()?.opacity ?? view.layer?.opacity ?? 0 }
        var reveal = Reveal(), wasCovered = false, end = 3000
        act()
        while time() < end {
            let up = rig.curtains
            if up.contains(where: { $0.layer?.animation(forKey: "nekox.reflow.curtain") != nil }), reveal.start < 0 {
                reveal.start = time()
                reveal.unfinished = rig.unfinished
            }
            let isCovered = up.contains { opacity($0) >= 0.5 }
            if isCovered, reveal.seen >= 0 {
                reveal.again += 1
                reveal.seen = -1
            }
            if !isCovered, wasCovered, reveal.seen < 0 {
                reveal.seen = time()
                end = reveal.seen + 250
            }
            wasCovered = isCovered
            try await Task.sleep(for: .milliseconds(4))
        }
        return reveal
    }

    func waitUntilFinished(_ rig: Rig) async throws {
        try await wait("all of it is painted") { rig.curtains.isEmpty && rig.unfinished.isEmpty && !rig.main.tabPool.activeSurfaceSlots().isEmpty }
    }
}

final class SplitSpeedTests: SplitTestCase {
    /// The slide takes 260 ms, and a busy computer a little more.
    private let soon = 250 ..< 520
    /// 600 ms.
    private let late = 560 ..< 850

    private func start(_ plan: PretendAxon.Plan) async throws -> Rig {
        let rig = try Rig(plan: plan)
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        return rig
    }

    func testPanesAreUncoveredOnceTheyHaveTheirSize() async throws {
        for (program, delay) in [(PretendAxon.Program.shell, 1.5), (.flood, 1.5), (.agent, 1.5), (.flood, 40), (.agent, 40)] {
            let rig = try await start(.init(program: program, delay: delay))
            for step in Step.allCases + [.split, .close] {
                let note = "\(program), \(delay) ms, \(step)"
                let reveal = try await follow(rig) { rig.take(step) }
                XCTAssertTrue(soon.contains(reveal.start), "\(note): \(reveal.start)")
                XCTAssertEqual(reveal.unfinished, [], note)
                XCTAssertEqual(reveal.again, 0, note)
                try await waitUntilFinished(rig)
            }
        }
    }

    /// The program paints after the server has sent the old text for the new size, and that is not shown.
    func testTheOldTextIsNotShownOnASlowConnection() async throws {
        let rig = try await start(.init(program: .shell, delay: 100))
        for step in Step.allCases {
            let reveal = try await follow(rig) { rig.take(step) }
            XCTAssertLessThan(reveal.start, 850, "\(step)")
            // A new pane has to connect first.
            if step != .split { XCTAssertEqual(reveal.unfinished, [], "\(step)") }
            try await waitUntilFinished(rig)
        }
    }

    func testAnAnswerThatIsLateOrLost() async throws {
        for isLost in [true, false] {
            let rig = try await start(.init(program: .flood))
            _ = try await follow(rig) { rig.take(.split) }
            try await waitUntilFinished(rig)
            for pane in rig.factory.panes.values { if isLost { pane.plan.isMute = true } else { pane.plan.late = 1200 } }
            for step in [Step.zoom, .unzoom] {
                let reveal = try await follow(rig) { rig.take(step) }
                // The text for the size from before the zoom is still there, so there is nothing to wait for on the way back.
                XCTAssertTrue(step == .zoom ? late.contains(reveal.start) : reveal.start < late.upperBound, "\(step), lost: \(isLost): \(reveal.start)")
                XCTAssertEqual(reveal.again, 0)
            }
            guard !isLost else { continue }
            // It is painted where the user sees it by now.
            try await waitUntilFinished(rig)
        }
    }

    func testASlowHostDoesNotKeepTheOthersCovered() async throws {
        let rig = try await start(.init(program: .agent))
        // The window still finds its size when it opens, and until the end of that all of them wait together.
        try await Task.sleep(for: .milliseconds(500))
        rig.factory.plan.late = 1200
        rig.factory.plan.isMute = true
        let start = ContinuousClock.now
        rig.take(.split)
        XCTAssertEqual(rig.curtains.count, 2)
        try await wait("the first pane is uncovered") { rig.curtains.count == 1 }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(800))
        let first = try XCTUnwrap(rig.slots.first { $0.target.displayName == "p-1" })
        XCTAssertTrue(first.isDrawn)
        try await wait("and then the other") { rig.curtains.isEmpty }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(1200))
    }

    func testOneAfterTheOtherWithoutWaiting() async throws {
        for (program, delay) in [(PretendAxon.Program.flood, 1.5), (.agent, 40)] {
            let rig = try await start(.init(program: program, delay: delay))
            for pause in [20, 90, 200, 290] {
                for step in [Step.split, .zoom, .unzoom, .zoom, .unzoom] {
                    rig.take(step)
                    try await Task.sleep(for: .milliseconds(pause))
                }
                let reveal = try await follow(rig) { rig.take(.close) }
                XCTAssertTrue(soon.contains(reveal.start), "\(program), \(pause) ms: \(reveal.start)")
                XCTAssertEqual(reveal.unfinished, [], "\(program), \(pause) ms")
                XCTAssertEqual(reveal.again, 0, "\(program), \(pause) ms")
                try await waitUntilFinished(rig)
            }
        }
    }

    func testLocalTerminals() async throws {
        let rig = try Rig(command: "while :; do echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; sleep 0.01; done")
        addTeardownBlock { @MainActor in rig.end() }
        try await Task.sleep(for: .milliseconds(800))
        for step in Step.allCases {
            let reveal = try await follow(rig) { rig.take(step) }
            XCTAssertTrue(soon.contains(reveal.start), "\(step): \(reveal.start)")
            XCTAssertEqual(reveal.again, 0)
            for slot in rig.main.tabPool.activeSurfaceSlots().compactMap({ $0 as? LocalTerminalSlot }) where slot.terminalView.window != nil { XCTAssertTrue(slot.isDrawn) }
        }
    }
}
