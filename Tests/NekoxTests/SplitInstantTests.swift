import AppKit
@testable import Nekox
import XCTest

/// Panes that a change does not concern, and new ones that can be typed into before they are there.
final class SplitInstantTests: SplitTestCase {
    private func start(_ plan: PretendAxon.Plan = .init()) async throws -> Rig {
        let rig = try Rig(plan: plan)
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        return rig
    }

    private func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func frame(_ slot: AxonTerminalSlot) -> NSRect? { slot.nsView.map { $0.convert($0.bounds, to: nil) } }

    /// p-1 on the left, and on the right first p-2 alone and then p-2 above p-3.
    func testWhatDoesNotChangeIsLeftAlone() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        rig.take(.split)
        try await waitUntilFinished(rig)
        func close(_ name: String) {
            let id = rig.slot(name).id
            pool.undockPane(paneID: id, in: tab.id)
            rig.stage.refreshUI()
        }
        let steps: [(String, still: String, () -> Void)] = [
            ("split", "p-1", { pool.dockPane(item: rig.item("p-3"), position: .bottom, in: tab.id) }),
            ("divider on the right", "p-1", { rig.drag(1, to: 0.3) }),
            ("focus", "p-1", { pool.focusDockedPane(paneID: rig.slot("p-2").id, in: tab.id); rig.stage.refreshUI() }),
            ("zoom", "p-1", { rig.main.toggleActiveSplitZoom() }),
            ("unzoom", "p-1", { rig.main.toggleActiveSplitZoom() }),
            ("close", "p-1", { close("p-3") }),
        ]
        for (step, name, act) in steps {
            let still = rig.slot(name), sizes = rig.pane(name).sizes, before = frame(still)
            let reveal = try await follow(rig, act)
            XCTAssertFalse(reveal.held.contains(still.id), step)
            XCTAssertEqual(frame(still), before, step)
            XCTAssertEqual(rig.pane(name).sizes, sizes, step)
            XCTAssertNil(still.nsView?.superview?.superview?.layer?.animationKeys(), step)
            try await waitUntilFinished(rig)
        }
        XCTAssertEqual(pool.activeTab?.dockedSlots.count, 2)
    }

    func testNoPictureIsStretchedOrMoved() async throws {
        let rig = try await start()
        rig.take(.split)
        let card = try XCTUnwrap(rig.held.first)
        guard card.picture.isHolding else { throw XCTSkip("nothing is drawn while the display is off") }
        let picture = try XCTUnwrap(card.picture.subviews.first), layer = try XCTUnwrap(picture.layer)
        XCTAssertEqual(layer.contentsGravity, .topLeft)
        XCTAssertGreaterThan(picture.frame.width, card.bounds.width, "still as wide as before")
        XCTAssertEqual(picture.frame.minX, 0)
        XCTAssertEqual(picture.frame.maxY, card.picture.bounds.height, accuracy: 1)
    }

    // MARK: - New panes

    private func window(_ rig: Rig, _ root: AxonSplitNode, focused: String = "p-1") -> [String: AxonWindowSummary] {
        ["host-p-1:w-p-1": AxonWindowSummary(
            hostId: "host-p-1", sessionId: "s", windowId: "w-p-1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(root: root, focusedPaneId: focused), activePaneId: focused
        )]
    }

    private func beside(_ a: String, _ b: String) -> AxonSplitNode { .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: a), second: .leaf(paneId: b)) }

    private func paneOf(_ new: NewAxonPane, _ rig: Rig) -> PretendAxon.Pane { rig.factory.panes.first { $0.key.hasPrefix("host-p-1:new-") && $0.key.hasSuffix(new.slot.deckID.dropFirst(3)) }!.value }

    func testANewPaneIsThereAtOnceAndGetsAllThatIsTyped() async throws {
        for isToldFirst in [true, false] {
            let rig = try await start(.init(delay: 20)), pool = rig.main.tabPool
            let begin = ContinuousClock.now
            let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
            rig.stage.focusActiveTerminal()
            XCTAssertLessThan(begin.duration(to: .now), .milliseconds(100))
            let view = try XCTUnwrap(new.slot.nsView)
            XCTAssertTrue(view.window === rig.main.window && view.bounds.width > 100 && !view.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(rig.main.window?.firstResponder === new.slot.terminalView)
            XCTAssertNil(pool.activeTab?.newAxonPanes.first?.paneID)

            for letter in "echo " { new.slot.sendInput(Data(String(letter).utf8)) }
            let told = window(rig, beside("p-1", "p-9"))
            // Axon tells of the new pane on two ways.
            if isToldFirst { pool.syncAxonWindowLayouts(told, allItemsByKey: [:]) }
            XCTAssertEqual(pool.activeTab?.paneCount, 2, "not one more for the same pane")
            try await sleep(40)
            new.slot.sendInput(Data("one".utf8))
            pool.finish(new, paneID: "p-9")
            pool.syncAxonWindowLayouts(told, allItemsByKey: [:])
            XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.paneIDs, ["p-1", "p-9"])
            XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.focusedPaneID, "p-9")
            XCTAssertTrue(pool.activeTab?.tmuxPaneSlots["p-9"] === new.slot, "the same terminal")
            XCTAssertEqual(new.slot.target.key, "host-p-1:p-9")
            XCTAssertEqual(pool.activeTab?.newAxonPanes.count, 0)

            let pane = paneOf(new, rig)
            try await wait("it is connected") { !new.slot.isLoading }
            XCTAssertEqual(pane.typed, "", "the shell does not read yet")
            new.slot.sendInput(Data(" two".utf8))
            pane.write("% \u{1B}[?20")
            pane.write("04h")
            try await wait("all of it") { pane.typed == "echo one two" }
            new.slot.sendInput(Data("\r".utf8))
            try await wait("and what follows") { pane.typed == "echo one two\r" }
        }
    }

    func testAnOldLayoutDoesNotTakeTheNewPaneAway() async throws {
        let rig = try await start(), pool = rig.main.tabPool
        let new = try XCTUnwrap(pool.beginAxonSplit(axis: .vertical))
        for _ in 0 ..< 2 {
            pool.syncAxonWindowLayouts(window(rig, .leaf(paneId: "p-1")), allItemsByKey: [:])
            XCTAssertEqual(pool.activeTab?.paneCount, 2)
            XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.focusedPaneID, new.id)
            pool.finish(new, paneID: "p-9")
        }
    }

    func testARefusedSplitLeavesWhatWasThere() async throws {
        let rig = try await start(), pool = rig.main.tabPool, old = rig.slot("p-1"), size = rig.size("p-1")
        let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
        new.slot.sendInput(Data("rm".utf8))
        try await sleep(50)
        pool.finish(new, paneID: nil)
        XCTAssertEqual(pool.activeTab?.paneCount, 1)
        XCTAssertTrue(pool.activeTab.flatMap { pool.activeSlot(for: $0) } === old)
        try await waitUntilFinished(rig)
        XCTAssertEqual(rig.size("p-1"), size)
        XCTAssertEqual(rig.pane("p-1").size, size)
        XCTAssertEqual(rig.pane("p-1").typed, "", "what was meant for the other pane does not go here")
        XCTAssertTrue(rig.main.window?.firstResponder === old.terminalView)
    }

    /// The second one splits a pane that Axon has not made yet.
    func testTwoSplitsAtOnce() async throws {
        let rig = try await start(), pool = rig.main.tabPool
        let first = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal)), second = try XCTUnwrap(pool.beginAxonSplit(axis: .vertical))
        XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.paneIDs, ["p-1", first.id, second.id])
        pool.finish(first, paneID: "p-8")
        pool.syncAxonWindowLayouts(window(rig, beside("p-1", "p-8")), allItemsByKey: [:])
        XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.paneIDs, ["p-1", "p-8", second.id])
        XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.focusedPaneID, second.id)
        pool.finish(second, paneID: "p-9")
        pool.syncAxonWindowLayouts(window(rig, .split(
            axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-1"),
            second: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneId: "p-8"), second: .leaf(paneId: "p-9"))
        )), allItemsByKey: [:])
        XCTAssertEqual(pool.activeTab?.tmuxSplitTree?.focusedPaneID, "p-9")
        XCTAssertTrue(pool.activeTab?.tmuxPaneSlots["p-8"] === first.slot && pool.activeTab?.tmuxPaneSlots["p-9"] === second.slot)
        try await waitUntilFinished(rig)
    }

    /// p-1 on the left, p-2 above p-3 on the right.
    func testClosingMovesTheFocusOnceAndWhatIsTypedGoesThere() async throws {
        let rig = try await start(.init(delay: 20)), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        func whole(_ focused: String) { pool.syncAxonWindowLayouts(window(rig, .split(
            axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-1"),
            second: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneId: "p-2"), second: .leaf(paneId: "p-3"))
        ), focused: focused), allItemsByKey: [:]) }
        whole("p-1")
        pool.focusTmuxPane(paneID: "p-3", in: tab.id)
        try await waitUntilFinished(rig)
        try await sleep(500)
        var focus: [String] = []
        func look() { if let now = tab.tmuxSplitTree?.focusedPaneID, focus.last != now { focus.append(now) } }
        look()
        XCTAssertTrue(pool.takeOut("p-3", of: tab, within: .seconds(5)))
        look()
        let next = try XCTUnwrap(tab.tmuxPaneSlots["p-2"] as? AxonTerminalSlot)
        XCTAssertTrue(rig.main.window?.firstResponder === next.terminalView, "at once")
        next.sendInput(Data("ls".utf8))
        // The host does not know of it yet.
        whole("p-1")
        look()
        XCTAssertEqual(tab.paneCount, 2)
        pool.finishTakingOut("p-3", of: tab, isClosed: true)
        pool.syncAxonWindowLayouts(window(rig, beside("p-1", "p-2")), allItemsByKey: [:])
        look()
        XCTAssertEqual(focus, ["p-3", "p-2"])
        XCTAssertTrue(tab.tmuxPaneSlots["p-2"] === next, "the same terminal")
        try await wait("what was typed") { rig.factory.panes["host-p-1:p-2"]?.typed == "ls" }
        XCTAssertEqual(rig.factory.panes["host-p-1:p-3"]?.typed, "")
        XCTAssertEqual(pool.heir(of: "host-p-1:p-3"), "host-p-1:p-2")
    }

    func testAPaneThatCouldNotBeClosedComesBackWithoutTheFocus() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        pool.syncAxonWindowLayouts(window(rig, beside("p-1", "p-2")), allItemsByKey: [:])
        pool.focusTmuxPane(paneID: "p-2", in: tab.id)
        pool.takeOut("p-2", of: tab, within: .seconds(5))
        XCTAssertEqual(tab.paneCount, 1)
        pool.syncAxonWindowLayouts(window(rig, beside("p-1", "p-2")), allItemsByKey: [:])
        XCTAssertEqual(tab.paneCount, 1)
        pool.finishTakingOut("p-2", of: tab, isClosed: false)
        pool.syncAxonWindowLayouts(window(rig, beside("p-1", "p-2")), allItemsByKey: [:])
        XCTAssertEqual(tab.paneCount, 2)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p-1")
        try await waitUntilFinished(rig)
    }

    func testANewPaneThatIsClosedBeforeItIsThere() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
        pool.takeOut(new.id, of: tab, within: .seconds(5))
        XCTAssertEqual(tab.paneCount, 1)
        pool.finish(new, paneID: "p-9")
        pool.syncAxonWindowLayouts(window(rig, beside("p-1", "p-9")), allItemsByKey: [:])
        XCTAssertEqual(tab.paneCount, 1, "it is closed as soon as it is there")
        XCTAssertEqual(new.slot.target.key, "host-p-1:p-9")
        try await waitUntilFinished(rig)
    }

    func testALocalShellGetsWhatIsTypedWhileItStarts() async throws {
        // Reads line by line, only after a while, and throws away what came before, as zsh does with its own settings.
        let rig = try Rig(command: "sleep 0.15; printf '\\033[?2004hready\\n'; while read -r line; do echo \"got $line.\"; done")
        addTeardownBlock { @MainActor in rig.end() }
        rig.take(.split)
        let tab = try XCTUnwrap(rig.main.tabPool.activeTab), slot = try XCTUnwrap(rig.main.tabPool.activeSlot(for: tab) as? LocalTerminalSlot)
        for letter in "abc" { slot.sendInput(Data(String(letter).utf8)) }
        try await sleep(40)
        slot.sendInput(Data("def\r".utf8))
        func shown() -> String { (slot.terminalView as? LinkTerminalView)?.output?.viewportText ?? "" }
        try await wait("the shell has it") { shown().contains("got abcdef.") }
        let text = shown()
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "ready")).lowerBound, try XCTUnwrap(text.range(of: "abc")).lowerBound, "not above the prompt: \(text)")
    }

    // MARK: - Until the shell reads

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ more: Data) { lock.withLock { data.append(more) } }
        @Sendable func take(_ more: Data, _ done: (Delivery) -> Void) {
            add(more)
            done(.sent)
        }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    private func type(_ text: String, _ ahead: TypeAhead, _ sent: Sent) {
        let data = Data(text.utf8)
        if !ahead.hold(data) { sent.add(data) }
    }

    func testAProgramThatDoesNotEditLines() async throws {
        let sent = Sent(), ahead = TypeAhead(send: sent.take)
        type("a", ahead, sent)
        ahead.paneIsOpen(true)
        ahead.saw(Data("$ ".utf8))
        type("b", ahead, sent)
        XCTAssertEqual(sent.text, "")
        try await sleep(900)
        type("c", ahead, sent)
        XCTAssertEqual(sent.text, "abc")
    }

    func testAProgramThatNeverStopsOrSaysNothing() async throws {
        let quiet = Sent(), a = TypeAhead(send: quiet.take)
        a.paneIsOpen(true)
        type("a", a, quiet)
        try await sleep(3300)
        XCTAssertEqual(quiet.text, "a")
        let busy = Sent(), b = TypeAhead(send: busy.take)
        b.paneIsOpen(true)
        type("b", b, busy)
        for _ in 0 ..< 36 {
            b.saw(Data("x".utf8))
            try await sleep(100)
        }
        XCTAssertEqual(busy.text, "b", "also while it writes without end")
    }

    /// Keeps what it is asked to send until the test tells what became of it.
    private final class Line: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [(text: String, done: @Sendable (Delivery) -> Void)] = []
        @Sendable func take(_ data: Data, _ done: @escaping @Sendable (Delivery) -> Void) { lock.withLock { all.append((String(decoding: data, as: UTF8.self), done)) } }
        var sent: [String] { lock.withLock { all.map(\.text) } }
        func tell(_ number: Int, _ delivery: Delivery) { lock.withLock { all[number].done }(delivery) }
    }

    private func hold(_ text: String, _ ahead: TypeAhead) -> Bool { ahead.hold(Data(text.utf8)) }

    /// The connection of the old terminal breaks. The new one has its own, which holds, so nothing has to wait for another one there.
    func testAConnectionThatBreaksIsNotThatOfTheNextTerminal() {
        enum Way: CaseIterable { case moved, movedBefore, taken }
        for way in Way.allCases {
            let old = Line(), new = Line(), first = TypeAhead(send: old.take)
            first.paneIsOpen(true)
            XCTAssertTrue(hold("a", first))
            first.saw(Data("\u{1B}[?2004h".utf8))
            XCTAssertEqual(old.sent, ["a"])
            var ahead = first
            if way == .movedBefore { old.tell(0, .unknown) }
            if way == .taken {
                ahead = TypeAhead(send: new.take)
                ahead.paneIsOpen(true)
                ahead.take(over: first)
            } else {
                first.move(ask: { $1(nil) }, doubt: { _ in }, send: new.take)
                first.paneIsOpen(true)
            }
            if way != .movedBefore { old.tell(0, .unknown) }
            // It either is over by now, or ends with this one.
            if hold("b", ahead) {
                XCTAssertEqual(new.sent, ["b"], "\(way)")
                new.tell(0, .sent)
            }
            XCTAssertFalse(hold("c", ahead), "\(way): it is over")
            XCTAssertFalse(ahead.hold(paste: "c"), "\(way): the terminal pastes by itself again")
        }
    }

    /// What is typed after the failure and before the terminal hears that the connection is gone would fail as well.
    func testNothingGoesToAConnectionThatBreaks() async throws {
        for breaks in [true, false] {
            let line = Line(), ahead = TypeAhead(send: line.take)
            ahead.paneIsOpen(true)
            XCTAssertTrue(hold("a", ahead))
            ahead.saw(Data("\u{1B}[?2004h".utf8))
            line.tell(0, .unknown)
            XCTAssertTrue(hold("b", ahead))
            XCTAssertEqual(line.sent, ["a"])
            if breaks {
                ahead.paneIsOpen(false)
                XCTAssertTrue(hold("c", ahead))
                XCTAssertEqual(line.sent, ["a"])
                ahead.paneIsOpen(true)
            } else {
                XCTAssertTrue(hold("c", ahead))
                // Nobody waits for ever for a connection that is there.
                try await sleep(2300)
            }
            XCTAssertEqual(line.sent, ["a", "bc"], breaks ? "it is back" : "it has not broken")
            line.tell(1, .sent)
            XCTAssertFalse(hold("d", ahead))
        }
    }

    /// The terminal is connected again before it is known what became of the keys.
    func testAFailureThatIsKnownLate() {
        let line = Line(), ahead = TypeAhead(send: line.take)
        ahead.paneIsOpen(true)
        XCTAssertTrue(hold("a", ahead))
        ahead.saw(Data("\u{1B}[?2004h".utf8))
        ahead.paneIsOpen(false)
        ahead.paneIsOpen(true)
        line.tell(0, .unknown)
        XCTAssertEqual(line.sent, ["a"])
        if hold("b", ahead) {
            XCTAssertEqual(line.sent, ["a", "b"])
            line.tell(1, .sent)
        }
        XCTAssertFalse(hold("c", ahead))
    }

    /// What became of the keys is told on another thread, and the terminal connects again before the next ones go. They go to the new
    /// connection then, and count for that one.
    func testAFailureOnTheConnectionAfterTheNext() async throws {
        let line = Line()
        let ahead = TypeAhead { data, done in
            if Thread.isMainThread { line.take(data, done) } else { DispatchQueue.main.async { line.take(data, done) } }
        }
        ahead.paneIsOpen(true)
        XCTAssertTrue(hold("a", ahead))
        ahead.saw(Data("\u{1B}[?2004h".utf8))
        XCTAssertTrue(hold("b", ahead))
        XCTAssertEqual(line.sent, ["a"])
        let isTold = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            line.tell(0, .sent)
            isTold.signal()
        }
        waitFor(isTold)
        ahead.paneIsOpen(false)
        ahead.paneIsOpen(true)
        try await sleep(100)
        XCTAssertEqual(line.sent, ["a", "b"])
        line.tell(1, .unknown)
        XCTAssertTrue(hold("c", ahead), "this connection breaks")
        XCTAssertEqual(line.sent, ["a", "b"])
    }

    /// The main thread does nothing else meanwhile.
    private func waitFor(_ semaphore: DispatchSemaphore) { semaphore.wait() }

    /// A program asks the terminal what it is, and waits for the answer.
    func testAnswersOfTheTerminalDoNotWait() {
        let sent = Sent(), ahead = TypeAhead(send: sent.take)
        ahead.paneIsOpen(true)
        type("a", ahead, sent)
        type("\u{1B}[?62;22c", ahead, sent)
        XCTAssertEqual(sent.text, "\u{1B}[?62;22c")
        ahead.saw(Data("\u{1B}[?2004h".utf8))
        XCTAssertEqual(sent.text, "\u{1B}[?62;22ca")
    }
}
