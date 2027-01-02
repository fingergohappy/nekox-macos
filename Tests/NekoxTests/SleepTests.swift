import AppKit
import GhosttyTheme
import GhosttyTerminal
@testable import Nekox
import XCTest

/// Agents whose process is not there: how that looks, what wakes them, and that nothing gets lost meanwhile.
@MainActor
final class SleepTests: XCTestCase {
    /// What Axon says when it is asked for a pane that sleeps.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [String] = [], _takes: [Bool] = [], _isBoxHeld = false
        /// For which launch and conversation it was asked whether the input box takes text.
        var asked: [String] { lock.withLock { _asked } }
        /// The answers to that, one after the other. Then it is always yes.
        var takes: [Bool] { get { lock.withLock { _takes } } set { lock.withLock { _takes = newValue } } }
        var isBoxHeld: Bool { get { lock.withLock { _isBoxHeld } } set { lock.withLock { _isBoxHeld = newValue } } }
        private var _wakes = 0, _screens = 0, _isHeld = false, _answer: Result<AxonPaneSleep.State?, Error> = .success(.waking)
        private var _change: AxonEnvChange?, _accepted: [String?] = []
        /// Why it cannot wake up, and what the user has accepted with each try.
        var change: AxonEnvChange? { get { lock.withLock { _change } } set { lock.withLock { _change = newValue } } }
        var accepted: [String?] { lock.withLock { _accepted } }
        var wakes: Int { lock.withLock { _wakes } }
        var screens: Int { lock.withLock { _screens } }
        var isHeld: Bool { get { lock.withLock { _isHeld } } set { lock.withLock { _isHeld = newValue } } }
        var answer: Result<AxonPaneSleep.State?, Error> { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }

        var sleepers: AxonSleepers {
            AxonSleepers(wake: { _, _, change in
                self.lock.withLock {
                    self._wakes += 1
                    self._accepted.append(change?.code)
                }
                while self.isHeld { try await Task.sleep(for: .milliseconds(5)) }
                return try AxonWakeAnswer(sleep: self.answer.get(), change: self.change)
            }, screen: { _, _, _ in
                self.lock.withLock { self._screens += 1 }
                return "\u{1B}[32mlast words\u{1B}[0m\n> "
            }, takesText: { _, _, instance, conversation in
                self.lock.withLock { self._asked.append("\(instance) \(conversation)") }
                while self.isBoxHeld { try await Task.sleep(for: .milliseconds(5)) }
                return self.lock.withLock { self._takes.isEmpty ? true : self._takes.removeFirst() }
            })
        }
    }

    override func setUp() async throws {
        let watch = CatWatch.shared, before = (watch.sight, watch.idleSeconds)
        watch.sight = { _ in .init(isWindowVisible: true, isOcclusionVisible: true, isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false) }
        watch.idleSeconds = { 0 }
        addTeardownBlock { @MainActor in (watch.sight, watch.idleSeconds) = before }
    }

    /// Whether a cat moves that is looked at.
    private var moves: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && ScreenWatch.shared.isOn }

    private struct Rig {
        let slot: AxonTerminalSlot, pane: PretendAxon.Pane, asked: Asked, window: NSWindow, other: NSTextField
    }

    private let factory = TerminalMouseTestCase.ShellFactory()

    private func item(_ sleep: AxonPaneSleep.State?, _ pane: String = "p-1", title: String = "work") -> AgentItem {
        var item = AgentItem(
            key: "h:\(pane)",
            pane: PaneInfo(hostID: "h", hostLabel: "h", local: true, paneID: pane, session: "s", windowName: title, cwd: "/tmp", backendKind: .native),
            provider: .claude, state: .idle, displayName: title
        )
        item.sleep = sleep.map { AxonPaneSleep(state: $0, conversation: "talk", cols: 60, rows: 12) }
        return item
    }

    private func makeRig(_ sleep: AxonPaneSleep.State?, _ plan: PretendAxon.Plan = .init(), isVisible: Bool = true,
                         uploader: @escaping AxonAttachmentUploader = { _, _, _ in [] }, beforeStart: (AxonTerminalSlot) -> Void = { _ in }) throws -> Rig {
        let pane = PretendAxon.Pane(plan), asked = Asked()
        let slot = AxonTerminalSlot(
            target: item(sleep), controller: factory.controller, endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            uploader: uploader, sleepers: asked.sleepers, transportFactory: { _ in PretendAxon(pane) }
        )
        slot.palette = ThemePresets.allPresets[0]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = try XCTUnwrap(slot.nsView), content = try XCTUnwrap(window.contentView), other = NSTextField(string: "")
        view.frame = content.bounds
        content.addSubview(view)
        content.addSubview(other)
        window.orderFront(nil)
        window.makeFirstResponder(other)
        beforeStart(slot)
        try slot.start()
        slot.setVisible(isVisible)
        addTeardownBlock { @MainActor in
            slot.terminate()
            window.orderOut(nil)
        }
        return Rig(slot: slot, pane: pane, asked: asked, window: window, other: other)
    }

    private func wait(_ what: String, seconds: Double = 8, line: UInt = #line, _ isDone: () -> Bool) async throws {
        let end = Date.now + seconds
        while !isDone() {
            guard Date.now < end else { return XCTFail("timeout: " + what, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func pause(_ ms: Int = 150) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    private func type(_ text: String, _ rig: Rig) { rig.slot.sendInput(Data(text.utf8)) }
    /// As the window does it.
    private func putToSleep(_ rig: Rig) {
        rig.slot.goesToSleep()
        rig.slot.isInSight = false
    }

    private func wakesUp(_ rig: Rig) {
        rig.slot.updateMetadata(from: item(.waking))
        rig.slot.updateMetadata(from: item(nil))
    }

    override func tearDown() async throws { AxonTerminalSlot.forgetLeftoversForTesting() }

    // MARK: - Asleep

    func testASleeperShowsItsLastScreenAndIsLeftAlone() async throws {
        let rig = try makeRig(.asleep)
        try await wait("its last screen") { rig.slot.visibleTextForTesting?.contains("last words") == true }
        // News of something else, the window again, and the mouse that passes by.
        for title in ["one", "two"] { rig.slot.updateMetadata(from: item(.asleep, title: title)) }
        rig.slot.setVisible(false)
        rig.slot.setVisible(true)
        type("\u{1B}[<35;3;4M", rig)
        type("\u{1B}[O", rig)
        try await pause()
        XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        XCTAssertEqual(rig.slot.cover?.isMoving, moves)
        XCTAssertEqual(rig.pane.sizes, [], "whoever connects would wake it")
        XCTAssertEqual(rig.asked.wakes, 0)
        XCTAssertFalse(rig.slot.isLoading)
        XCTAssertEqual(rig.slot.connectionState, .disconnected)
    }

    func testOpeningItWakesItOnceAndTheOldScreenStaysUntilTheNewOneIsThere() async throws {
        let rig = try makeRig(.asleep, .init(program: .agent))
        try await wait("its last screen") { rig.slot.visibleTextForTesting?.contains("last words") == true }
        rig.asked.isHeld = true
        rig.slot.focus(in: rig.window)
        rig.slot.focus(in: rig.window)
        XCTAssertEqual(rig.slot.cover?.stage, .waking, "at once")
        XCTAssertEqual(rig.slot.cover?.isMoving, moves)
        try await pause(50)
        XCTAssertEqual(rig.pane.sizes, [])
        rig.asked.isHeld = false
        try await wait("a connection") { !rig.pane.sizes.isEmpty }
        rig.slot.updateMetadata(from: item(.waking))
        try await pause(300)
        XCTAssertEqual(rig.slot.visibleTextForTesting?.contains("last words"), true, "it only starts")
        XCTAssertNotNil(rig.slot.cover)
        rig.slot.updateMetadata(from: item(nil))
        try await wait("its new screen") { rig.slot.cover == nil }
        try await wait("and nothing of the old one") {
            rig.slot.visibleTextForTesting.map { $0.contains("for ") && !$0.contains("last words") } == true
        }
        XCTAssertEqual(rig.asked.wakes, 1)
        try await wait("the cat is gone") { rig.slot.nsView?.subviews.contains { $0 is SleepCover } == false }
        type("x", rig)
        try await wait("it is an ordinary terminal again") { rig.pane.typed == "x" }
    }

    func testAMessageWakesItWithoutTheUser() async throws {
        let rig = try makeRig(.asleep)
        rig.slot.updateMetadata(from: item(.waking))
        XCTAssertEqual(rig.slot.cover?.stage, .waking)
        try await wait("a connection") { !rig.pane.sizes.isEmpty }
        rig.slot.updateMetadata(from: item(nil))
        try await wait("its screen") { rig.slot.cover == nil }
        XCTAssertEqual(rig.asked.wakes, 0)

        // Nobody looks at this one, so it is not one that is used.
        let hidden = try makeRig(.asleep, isVisible: false)
        try await wait("its last screen") { hidden.slot.visibleTextForTesting?.contains("last words") == true }
        hidden.slot.updateMetadata(from: item(.waking))
        hidden.slot.updateMetadata(from: item(nil))
        try await wait("nothing of the old screen is left to be seen") { hidden.slot.visibleTextForTesting?.contains("last words") == false }
        XCTAssertTrue(hidden.slot.isLoading)
        XCTAssertEqual(hidden.pane.sizes, [])
        hidden.slot.setVisible(true)
        try await wait("its screen, now that it is looked at") { hidden.slot.visibleTextForTesting?.contains("for ") == true }
        XCTAssertNil(hidden.slot.cover)
        try await expectCursor(in: hidden)
    }

    /// The last screen has none. The terminal itself says whether it shows one.
    private func expectCursor(in rig: Rig, line: UInt = #line) async throws {
        try await wait("it runs", line: line) { rig.slot.leaseMachine.canSendInteractive }
        // As if the user were in it. No other terminal shows one.
        (rig.slot.terminalView as? LinkTerminalView)?.output?.showCursor(true)
        rig.pane.write("\u{1B}[?25$p")
        try await wait("a cursor", line: line) { rig.pane.typed.hasSuffix("\u{1B}[?25;1$y") }
    }

    func testOpeningItWakesItAlsoWhileItStillEndsAndIfTheKeyboardWasThere() async throws {
        let ending = try makeRig(.ending)
        ending.slot.focus(in: ending.window)
        XCTAssertEqual(ending.slot.cover?.stage, .waking)
        try await wait("it is asked for") { ending.asked.wakes == 1 }

        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        rig.slot.focus(in: rig.window)
        rig.pane.fallAsleep()
        rig.slot.updateMetadata(from: item(.asleep))
        try await wait("the cat") { rig.slot.cover?.stage == .asleep }
        // The stage does this with each new title.
        rig.slot.focus(in: rig.window)
        try await pause()
        XCTAssertEqual(rig.asked.wakes, 0)
        rig.slot.wakeForUser()
        try await wait("it is asked for") { rig.asked.wakes == 1 }
    }

    /// An answer that comes late is not that of the next try.
    func testOnlyTheLastTryCounts() async throws {
        struct Failure: Error {}
        let rig = try makeRig(.asleep)
        rig.asked.isHeld = true
        rig.slot.wakeForUser()
        try await wait("the first") { rig.asked.wakes == 1 }
        await rig.slot.switchTarget(to: item(.asleep, "p-2"))
        await rig.slot.switchTarget(to: item(.asleep))
        XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        rig.asked.answer = .failure(Failure())
        rig.asked.isHeld = false
        try await pause()
        XCTAssertEqual(rig.slot.cover?.stage, .asleep)
    }

    func testItFallsAsleepWhileItIsShown() async throws {
        let rig = try makeRig(nil)
        var hasEnded = false
        rig.slot.onExit = { _ in hasEnded = true }
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        let sizes = rig.pane.sizes
        rig.pane.fallAsleep()
        try await wait("the cat") { rig.slot.cover?.stage == .asleep }
        // The list is behind, and it does not make it one that is awake.
        rig.slot.updateMetadata(from: item(nil, title: "old news"))
        try await pause(600)
        XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        XCTAssertEqual(rig.pane.sizes, sizes, "nothing connects again by itself")
        rig.slot.updateMetadata(from: item(.asleep))
        try await wait("its last screen") { rig.slot.visibleTextForTesting?.contains("last words") == true }
        XCTAssertFalse(hasEnded, "the window stays")
        type("a", rig)
        try await wait("it is asked for") { rig.asked.wakes == 1 }
        wakesUp(rig)
        try await wait("it is up") { rig.slot.cover == nil && rig.pane.typed == "a" }
    }

    /// From a list of files or IDs. It is like a paste, and those wake it.
    func testWhatTheUserPicksWakesItAndArrives() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        rig.pane.fallAsleep()
        try await wait("the cat") { rig.slot.cover?.stage == .asleep }
        XCTAssertTrue(LinkTerminalView.insert("h:p-2", into: rig.slot))
        try await wait("it is asked for") { rig.asked.wakes == 1 }
        XCTAssertEqual(rig.slot.cover?.typed, "h:p-2")
        rig.slot.updateMetadata(from: item(.waking))
        rig.slot.updateMetadata(from: item(nil))
        try await wait("it is up") { rig.slot.cover == nil && rig.pane.typed.contains("h:p-2") }
        // Once its window is closed nobody gets it.
        rig.slot.terminate()
        XCTAssertFalse(LinkTerminalView.insert("h:p-3", into: rig.slot))
    }

    /// As when the arrow keys go down the list.
    func testPassingByInTheListWakesNobody() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        let sizes = rig.pane.sizes
        await rig.slot.switchTarget(to: item(.asleep, "p-2"))
        XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        try await wait("its last screen") { rig.slot.visibleTextForTesting?.contains("last words") == true }
        XCTAssertEqual(rig.pane.sizes, sizes)
        await rig.slot.switchTarget(to: item(nil, "p-3"))
        XCTAssertNil(rig.slot.cover)
        try await wait("the next one") { rig.slot.visibleTextForTesting.map { $0.contains("for ") && !$0.contains("last words") } == true }
        try await expectCursor(in: rig)
        XCTAssertEqual(rig.asked.wakes, 0)
    }

    // MARK: - What is typed meanwhile

    func testAllThatIsTypedMeanwhileArrivesInItsOrder() async throws {
        let rig = try makeRig(.asleep, .init(delay: 20))
        rig.asked.isHeld = true
        for key in ["a", "b"] { type(key, rig) }
        XCTAssertEqual(rig.slot.cover?.stage, .waking)
        XCTAssertEqual((rig.slot.terminalView as? LinkTerminalView)?.holdsPaste?("x\ny"), true)
        for key in ["\u{1B}[D", "\u{1B}[27;2;13~", "\r"] { type(key, rig) }
        XCTAssertEqual(rig.slot.cover?.typed, "abx↵y←↵⏎")
        rig.asked.isHeld = false
        try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
        type("c", rig)
        try await pause()
        XCTAssertEqual(rig.pane.typed, "", "its terminal is there, but not its input box")
        XCTAssertEqual(rig.asked.asked, [])
        rig.asked.isBoxHeld = true
        wakesUp(rig)
        try await wait("Axon is asked") { rig.asked.asked == ["i-1 talk"] }
        // The user does not stop for that.
        for key in ["d", "e"] { type(key, rig) }
        XCTAssertEqual(rig.slot.cover?.typed, "abx↵y←↵⏎cde")
        XCTAssertEqual(rig.pane.typed, "")
        rig.asked.isBoxHeld = false
        for key in ["f", "g", "h"] {
            try await pause(100)
            type(key, rig)
        }
        try await wait("it is up") { rig.slot.cover == nil }
        type("i", rig)
        let text = "ab\u{1B}[200~x\ny\u{1B}[201~\u{1B}[D\u{1B}[200~\n\u{1B}[201~"
        try await wait("nothing is lost or there twice") { rig.pane.typed == text + "\rcdefghi" }
        XCTAssertEqual(Array(rig.pane.parts.prefix(2)), [text, "\r"], "a Return within the text would be a part of it")
        XCTAssertEqual(rig.asked.asked, ["i-1 talk", "i-1 talk"], "the Return can have opened something")
        XCTAssertEqual(rig.asked.wakes, 1)
        XCTAssertNil(rig.slot.unsentBar)
    }

    /// Axon says that it is up at about the same time as it opens the stream.
    func testTheFirstScreenCanComeAfterTheNews() async throws {
        let rig = try makeRig(.asleep, .init(firstLate: 60, resuming: 300))
        type("ab", rig)
        try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
        wakesUp(rig)
        try await wait("it is up") { rig.slot.cover == nil }
        XCTAssertNil(rig.slot.unsentBar)
        try await wait("it arrives") { rig.pane.typed == "ab" }
    }

    /// Nothing waits at the moment when the cat goes, so one key that is held down does not keep it there.
    func testAKeyThatIsHeldDownDoesNotKeepTheCat() async throws {
        let rig = try makeRig(.asleep)
        type("a", rig)
        wakesUp(rig)
        let keys = Task { for _ in 0 ..< 60 {
            self.type("a", rig)
            try await Task.sleep(for: .milliseconds(30))
        } }
        try await wait("it is up", seconds: 1.5) { rig.slot.cover == nil }
        _ = try await keys.value
        try await wait("all of them") { rig.pane.typed == String(repeating: "a", count: 61) }
    }

    /// Whatever it is that is not certain, nothing is sent, and the user has it.
    func testWhatCannotBeConfirmedIsGivenBack() async throws {
        for why in ["another input box", "something is asked after the first line", "another agent", "another launch"] {
            let rig = try makeRig(.asleep)
            for key in ["rm it", "\r", "yes", "\r"] { type(key, rig) }
            try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
            rig.asked.isBoxHeld = true
            var awake = item(nil), sent = ""
            switch why {
            case "another input box": rig.asked.takes = [false]
            case "something is asked after the first line": (rig.asked.takes, sent) = ([true, false], "rm it\r")
            default: break
            }
            rig.slot.updateMetadata(from: awake)
            try await wait("Axon is asked") { rig.asked.asked.count == 1 }
            if why == "another agent" {
                awake.provider = .shell
                rig.slot.updateMetadata(from: awake)
            }
            if why == "another launch" {
                rig.pane.instance = "i-2"
                rig.pane.grant()
                try await pause(50)
            }
            rig.asked.isBoxHeld = false
            try await wait("the user has it: \(why)") { rig.slot.unsentBar != nil && rig.slot.cover == nil }
            XCTAssertEqual(rig.slot.unsentBar?.text, sent.isEmpty ? "rm it\nyes\n" : "yes\n", why)
            XCTAssertEqual(rig.pane.typed, sent, why)
            type("ls", rig)
            try await wait("an ordinary terminal: \(why)") { rig.pane.typed == sent + "ls" }
            rig.slot.unsentBar?.close()
            XCTAssertNil(rig.slot.unsentBar)
        }
    }

    /// A part of it can have arrived. None of it is sent again, with the next connection neither.
    func testWhatIsInDoubtIsNotSentAgain() async throws {
        let rig = try makeRig(.asleep)
        for key in ["one", "\r", "two"] { type(key, rig) }
        rig.pane.breaksAt = "\r"
        wakesUp(rig)
        try await wait("the user has it") { rig.slot.unsentBar != nil }
        XCTAssertEqual(rig.slot.unsentBar?.text, "\ntwo")
        XCTAssertEqual(rig.slot.unsentBar?.accessibilityLabel(), L10n.s("可能没有送到", "May not have arrived"))
        try await wait("another connection") { rig.slot.leaseMachine.canSendInteractive }
        try await pause(300)
        XCTAssertEqual(rig.pane.typed, "one")
    }

    /// Axon has it, but that is not yet the terminal. Until Axon tells that it is written, the user keeps it.
    func testWhatAxonDoesNotConfirmIsKept() async throws {
        for (fate, arrives) in [(PretendAxon.Fate.droppedKeys, ""), (.unconfirmedKeys, "abc"), (.jammedKeys, "")] {
            let rig = try makeRig(.asleep)
            type("abc", rig)
            try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
            rig.pane.nextFate = fate
            wakesUp(rig)
            try await wait("the user has it: \(fate)", seconds: 15) { rig.slot.unsentBar?.text == "abc" }
            XCTAssertEqual(rig.slot.unsentBar?.accessibilityLabel(), L10n.s("可能没有送到", "May not have arrived"))
            try await wait("an ordinary terminal") { rig.slot.cover == nil && rig.slot.leaseMachine.canSendInteractive }
            try await pause(300)
            XCTAssertEqual(rig.pane.typed, arrives, "nothing is sent again")
            rig.slot.unsentBar?.close()
        }
    }

    /// What was sent can be there. A key that comes later and is not sent takes nothing of that away.
    func testAKeyAfterwardsDoesNotHideWhatIsInDoubt() async throws {
        let rig = try makeRig(.asleep)
        type("a", rig)
        try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
        rig.pane.nextFate = .unconfirmedKeys
        wakesUp(rig)
        try await wait("it is there") { rig.pane.typed == "a" }
        for key in ["\u{7F}", "b"] { type(key, rig) }
        try await wait("the user has it", seconds: 15) { rig.slot.unsentBar?.text == "ab" }
        XCTAssertEqual(rig.slot.unsentBar?.accessibilityLabel(), L10n.s("可能没有送到", "May not have arrived"))
        XCTAssertEqual(rig.pane.typed, "a")
    }

    /// The user goes on to the next one while Axon is still asked for the first.
    func testAnAnswerForAnotherPaneTakesNothingAway() async throws {
        let rig = try makeRig(.asleep, .init(firstLate: 500))
        type("for a", rig)
        rig.asked.isBoxHeld = true
        try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
        wakesUp(rig)
        try await wait("Axon is asked") { rig.asked.asked.count == 1 }
        await rig.slot.switchTarget(to: item(.asleep, "p-2"))
        type("for b", rig)
        try await wait("its connection") { rig.slot.leaseMachine.canSendInteractive }
        for state in [AxonPaneSleep.State.waking, nil] { rig.slot.updateMetadata(from: item(state, "p-2")) }
        rig.asked.isBoxHeld = false
        try await pause()
        XCTAssertEqual(rig.slot.cover?.typed, "for b", "its first picture is not there yet")
        try await wait("it arrives") { rig.slot.cover == nil && rig.pane.typed == "for b" }
        XCTAssertNil(rig.slot.unsentBar)
        await rig.slot.switchTarget(to: item(nil))
        XCTAssertEqual(rig.slot.unsentBar?.text, "for a")
    }

    /// Axon has told which conversation it was only if the list has.
    func testNothingIsSentWithoutKnowingTheConversation() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        rig.pane.fallAsleep()
        try await wait("the cat") { rig.slot.cover != nil }
        rig.asked.answer = .success(nil)
        type("ab", rig)
        try await wait("the user has it") { rig.slot.unsentBar?.text == "ab" }
        XCTAssertEqual(rig.pane.typed, "")
        XCTAssertEqual(rig.asked.asked, [])
    }

    /// Too much is not taken, and then nothing else is: a Return would send only the beginning.
    func testTheBoxTakesOnlySoMuch() async throws {
        let rig = try makeRig(.asleep), view = rig.slot.terminalView as? LinkTerminalView
        rig.asked.isHeld = true
        type("ab", rig)
        XCTAssertEqual(rig.slot.cover?.isFull, false)
        XCTAssertEqual(view?.holdsPaste?(String(repeating: "x", count: SleepBox.limit)), true)
        XCTAssertEqual(rig.slot.cover?.isFull, true, "the user sees it")
        for key in ["c", "\r"] { type(key, rig) }
        XCTAssertEqual(rig.slot.cover?.typed, "ab")
        rig.asked.isHeld = false
        try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
        wakesUp(rig)
        try await wait("what was taken") { rig.slot.cover == nil && rig.pane.typed == "ab" }
        type("c", rig)
        try await wait("an ordinary terminal") { rig.pane.typed == "abc" }
        rig.slot.updateMetadata(from: item(.asleep))
        XCTAssertEqual(rig.slot.cover?.typed, "", "the next time begins with nothing")
        XCTAssertEqual(rig.slot.cover?.isFull, false)
    }

    /// The user wants it to sleep. The cat is there before Axon hears of it, and Axon does not take it for one that is looked at.
    func testTheCatComesFirstWhenTheUserPutsItToSleep() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        try await wait("Axon knows that it is seen") { rig.pane.shown.last == true }
        rig.slot.goesToSleep()
        XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        rig.slot.isInSight = false
        try await wait("Axon hears of it") { rig.pane.shown.last == false }
        // It is refused.
        rig.slot.isInSight = true
        rig.slot.staysAwake()
        try await wait("its terminal") { rig.slot.cover == nil }
        try await wait("Axon knows that it is seen again") { rig.pane.shown.last == true }
        type("a", rig)
        try await wait("as before") { rig.pane.typed == "a" }

        // The user types before Axon has answered. That wakes it, or keeps it awake.
        rig.slot.goesToSleep()
        rig.slot.updateMetadata(from: item(.ending))
        rig.asked.answer = .success(nil)
        type("b", rig)
        try await wait("it arrives") { rig.slot.cover == nil && rig.pane.typed == "ab" }
        XCTAssertEqual(rig.asked.wakes, 1)
        // Axon says no after that, which changes nothing.
        rig.slot.staysAwake()
        XCTAssertNil(rig.slot.cover)
    }

    func testAxonIsToldWhatIsOnAScreen() async throws {
        let rig = try makeRig(nil, isVisible: false)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        XCTAssertEqual(rig.pane.shown, [false])
        rig.slot.setVisible(true)
        rig.slot.setVisible(true)
        rig.slot.isInSight = false
        rig.slot.isInSight = true
        rig.slot.setVisible(false)
        rig.slot.isInSight = false
        try await wait("each change once") { rig.pane.shown == [false, true, false, true, false] }
    }

    func testShiftAndReturnBeginsANewLine() async throws {
        let rig = try makeRig(.asleep), view = rig.slot.terminalView
        rig.slot.focus(in: rig.window)
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: rig.window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code
            )))
        }
        try press(36, .shift)
        try press(76, .shift)
        try press(36)
        try await wait("they are shown") { rig.slot.cover?.typed == "↵↵⏎" }
        let line = "\u{1B}[200~\n\u{1B}[201~"
        wakesUp(rig)
        try await wait("Axon has them") { rig.pane.typed == line + line + "\r" }
    }

    private final class Uploads: @unchecked Sendable {
        private let lock = NSLock()
        private var _isHeld = true
        var isHeld: Bool { get { lock.withLock { _isHeld } } set { lock.withLock { _isHeld = newValue } } }

        func take(_: AxonEndpoint, _: String, _: [AxonAttachmentFile]) async throws -> [String] {
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            return ["/m/a.png"]
        }
    }

    private func withPicture(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard(name: .init("nekox-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data("png".utf8), forType: .png)
        try body(pasteboard)
    }

    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        @MainActor init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .copy }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to _: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options _: NSDraggingItemEnumerationOptions, for _: NSView?, classes _: [AnyClass],
            searchOptions _: [NSPasteboard.ReadingOptionKey: Any], using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
    }

    func testAPictureCanBeDroppedOnTheCat() async throws {
        let uploads = Uploads(), rig = try makeRig(.asleep, uploader: uploads.take), cover = try XCTUnwrap(rig.slot.cover)
        uploads.isHeld = false
        XCTAssertFalse(cover.registeredDraggedTypes.isEmpty)
        XCTAssertEqual(Set(cover.registeredDraggedTypes), Set(rig.slot.terminalView.registeredDraggedTypes))
        withPicture { XCTAssertTrue(cover.performDragOperation(Drag($0))) }
        try await wait("it is in the box") { rig.slot.cover?.typed == "/m/a.png" }
        wakesUp(rig)
        try await wait("its path") { rig.pane.typed == "\u{1B}[200~/m/a.png\u{1B}[201~" }
        XCTAssertEqual(rig.asked.wakes, 1)
    }

    /// As when the user goes to another tab and comes back. Another terminal never sends it.
    func testAnotherTerminalShowsWhatWasTypedInTheFirst() async throws {
        let first = try makeRig(.asleep)
        for key in ["h", "i"] { type(key, first) }
        await first.slot.switchTarget(to: item(.asleep, "p-2"))
        XCTAssertEqual(first.slot.cover?.typed, "")
        XCTAssertNil(first.slot.unsentBar, "it is not for this one")
        let second = try makeRig(.waking)
        XCTAssertEqual(second.slot.unsentBar?.text, "hi")
        second.slot.updateMetadata(from: item(nil))
        try await wait("it is up") { second.slot.cover == nil }
        XCTAssertEqual([first.pane.typed, second.pane.typed], ["", ""])
    }

    func testTheInputMethodGoesOnWhileItWakesUp() async throws {
        let rig = try makeRig(.asleep), view = rig.slot.terminalView
        rig.slot.focus(in: rig.window)
        XCTAssertTrue(rig.window.firstResponder === view)
        let none = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        XCTAssertEqual(rig.slot.cover?.composed, "ni")
        XCTAssertEqual(rig.slot.cover?.typed, "")
        let place = view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        XCTAssertTrue(rig.window.frame.contains(place), "\(place)")
        view.insertText("你", replacementRange: none)
        XCTAssertEqual(rig.slot.cover?.composed, "")
        try await wait("it is shown") { rig.slot.cover?.typed == "你" }

        view.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        wakesUp(rig)
        try await wait("it is up") { rig.slot.cover == nil }
        XCTAssertTrue(view.hasMarkedText(), "nobody has settled it yet")
        try await wait("what was settled") { rig.pane.typed == "你" }
        view.insertText("好", replacementRange: none)
        try await wait("the rest") { rig.pane.typed == "你好" }
    }

    func testWhatWasTypedIsGivenBackWhenItCannotWakeUp() async throws {
        struct Failure: Error {}
        let rig = try makeRig(.asleep)
        rig.asked.answer = .failure(Failure())
        for key in ["h", "i"] { type(key, rig) }
        try await wait("it cannot") { rig.slot.cover?.stage == .cannot }
        XCTAssertEqual(rig.slot.unsentBar?.text, "hi")
        type("\r", rig)
        try await pause()
        XCTAssertEqual(rig.asked.wakes, 1, "it is not tried again with every key")
        XCTAssertEqual(rig.slot.cover?.typed, "", "nothing is taken for it")
        rig.asked.answer = .success(.waking)
        rig.slot.cover?.onRetry?()
        XCTAssertEqual(rig.slot.cover?.stage, .waking)
        type("new", rig)
        try await wait("a connection") { rig.slot.leaseMachine.canSendInteractive }
        rig.slot.updateMetadata(from: item(nil))
        try await wait("only what came after that") { rig.slot.cover == nil && rig.pane.typed == "new" }
        XCTAssertEqual(rig.slot.unsentBar?.text, "hi")
        XCTAssertTrue(rig.window.firstResponder === rig.slot.terminalView)

        // Axon has seen it fail.
        let other = try makeRig(.waking)
        try await wait("a connection") { !other.pane.sizes.isEmpty }
        other.slot.updateMetadata(from: item(.failed))
        other.pane.fallAsleep()
        try await pause()
        XCTAssertEqual(other.slot.cover?.stage, .cannot)
        XCTAssertEqual(other.asked.wakes, 0)
    }

    func testWhatTheBoxShowsAndWhatTheUserGetsBack() {
        func shown(_ all: String...) -> [String] {
            var box = SleepBox()
            for one in all { XCTAssertTrue(box.type(Data(one.utf8))) }
            return [box.text, box.readable]
        }
        XCTAssertEqual(shown("你好", "\u{7F}", "a\r"), ["你a⏎", "你a\n"])
        XCTAssertEqual(shown("\r", "\u{7F}")[0], "⏎⌫", "that does not take the line back")
        XCTAssertEqual(shown("\u{1B}[A\u{1B}OB\u{1B}[1;5C", "\t", "\u{1B}", "\u{3}"), ["↑↓→⇥⎋⌃C", "\t"])
        XCTAssertEqual(shown("\u{1B}b")[0], "⌥b")
        // Nobody knows here what a key takes away behind the cursor, or after the line is sent. Too much is better than too little.
        XCTAssertEqual(shown("a", "\u{1B}[D", "\u{7F}")[1], "a")
        XCTAssertEqual(shown("ab", "\u{7F}", "\u{1B}OD")[1], "ab")
        XCTAssertEqual(shown("ab", "\u{1}", "\u{7F}")[1], "ab")
        XCTAssertEqual(shown("a\t", "\u{7F}", "\u{7F}")[1], "a\t")
        XCTAssertEqual(shown("ab\r", "\u{7F}", "\u{7F}", "cd\u{7F}")[1], "ab\nc")
    }

    // MARK: - How it looks

    func testTheMoonIsSeenInEveryTheme() {
        for palette in ThemePresets.allPresets + GhosttyThemeCatalog.allThemes.map({ NekoxThemePalette.fromGhosttyTheme($0) }) {
            XCTAssertGreaterThanOrEqual(palette.moon.contrastRatio(against: palette.bgSidebar), 2.9, palette.id)
        }
    }

    // MARK: - What Axon tells

    func testTheListFollowsTheSleep() throws {
        var projector = AxonTopologyProjector()
        let pane = try JSONDecoder().decode(AxonPaneSummary.self, from: Data(#"{"key":"h:p-1","paneId":"p-1","session":"s","windowId":"w","provider":"claude"}"#.utf8))
        projector.replace(with: AxonTopologyResponse(panes: [pane]))
        /// Whether the whole list has to be asked for again.
        func tell(_ json: String) -> Bool {
            projector.apply(AxonEventEnvelope(seq: projector.latestSeq + 1, ts: "2026-12-31T00:00:01Z", type: "pane.sleep", payload: AxonJSONValue(rawData: Data(json.utf8))))
        }
        XCTAssertFalse(tell(#"{"paneKey":"h:p-1","sleep":{"state":"failed","error":"no such file","conversation":"talk","cols":90,"rows":30,"since":1}}"#))
        XCTAssertEqual(projector.panesByKey["h:p-1"]?.sleep, AxonPaneSleep(state: .failed, error: "no such file", conversation: "talk", cols: 90, rows: 30))
        XCTAssertEqual(projector.panesByKey["h:p-1"]?.toAgentItem(hostLabel: "h").sleep?.state, .failed)
        XCTAssertFalse(tell(#"{"paneKey":"h:p-1","sleep":null}"#))
        XCTAssertNil(projector.panesByKey["h:p-1"]?.sleep)
        XCTAssertFalse(tell(#"{"paneKey":"h:p-9","sleep":null}"#))
    }

    func testAxonsReasonIsToldInTheWordsOfNekox() {
        for code in ["busy", "task", "child", "request", "queue", "dispatch", "shown", "draft", "changed", "no_agent", "conversation", "again", "options"] {
            let text = AxonControlClient.sleepRefusal(AxonTransportError.httpStatus(code: 409, body: #"{"error":"RAW","awake":"\#(code)"}"#))
            XCTAssertFalse(text.contains("RAW"), code)
        }
        func told(_ code: String) -> String { AxonControlClient.sleepRefusal(AxonTransportError.httpStatus(code: 409, body: #"{"awake":"\#(code)"}"#)) }
        XCTAssertNotEqual(told("options"), told("again"), "its conversation is all right")
        let child = AxonTransportError.httpStatus(code: 409, body: #"{"error":"RAW","awake":"child","program":"npm exec x"}"#)
        XCTAssertTrue(AxonControlClient.sleepRefusal(child).contains("npm exec x"))
        XCTAssertEqual(AxonControlClient.sleepRefusal(AxonTransportError.httpStatus(code: 404, body: #"{"error":"RAW"}"#)), "RAW")
        // An older Axon answers so, without a word.
        XCTAssertFalse(AxonControlClient.sleepRefusal(AxonTransportError.httpStatus(code: 404, body: "")).contains("404"))
    }

    // MARK: - Letting it sleep

    func testAHiddenTerminalStaysConnected() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        rig.slot.setVisible(false)
        try await pause(600)
        XCTAssertFalse(rig.slot.leaseMachine.isPaused)
        rig.slot.setVisible(true)
        type("a", rig)
        XCTAssertTrue(rig.slot.leaseMachine.canSendInteractive, "from the first key on")
        try await wait("Axon has it") { rig.pane.typed == "a" }
    }

    /// One that is not known to sleep is like every other terminal: what it may not send yet is not kept for later.
    func testNothingIsHeldForAnAgentThatIsAwake() async throws {
        let rig = try makeRig(nil, .init(resuming: 200))
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        let view = rig.slot.terminalView as? LinkTerminalView
        rig.slot.setVisible(false)
        await rig.slot.pauseStream()
        rig.slot.setVisible(true)
        XCTAssertFalse(rig.slot.takesInput)
        type("a", rig)
        XCTAssertFalse(view?.holdsPaste?("x\ny") ?? false)
        XCTAssertFalse(rig.slot.isHoldingInput)
        try await wait("it is back") { rig.slot.leaseMachine.canSendInteractive }
        type("b", rig)
        try await wait("what came then") { rig.pane.typed == "b" }
        XCTAssertNil(rig.slot.cover)
    }

    /// Axon says so before the list does.
    func testWhatIsTypedOnceAxonSaysThatItSleepsWakesIt() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        rig.pane.fallAsleep()
        try await wait("it is covered") { rig.slot.cover != nil }
        XCTAssertEqual(rig.asked.wakes, 0)
        type("ab", rig)
        XCTAssertEqual(rig.slot.cover?.typed, "ab")
        try await wait("it is asked for") { rig.asked.wakes == 1 }
        wakesUp(rig)
        try await wait("it arrives") { rig.pane.typed == "ab" }
        XCTAssertEqual(rig.asked.wakes, 1)
    }

    /// The button accepts just what stands above it.
    func testTheUserDecidesAboutAnotherEnvironment() async throws {
        let rig = try makeRig(.asleep)
        func retry() throws {
            let buttons = try XCTUnwrap(rig.slot.cover).subviews.compactMap { $0 as? NSButton }
            try XCTUnwrap(buttons.first { !$0.isHidden }).performClick(nil)
        }
        let first = AxonEnvChange(names: ["CODEX_HOME"], code: "one"), other = AxonEnvChange(names: ["CODEX_HOME", "HOME"], code: "two")
        rig.asked.answer = .success(.failed)
        rig.asked.change = first
        rig.slot.wakeForUser()
        try await wait("it cannot") { rig.slot.cover?.stage == .cannot }
        XCTAssertEqual(rig.slot.cover?.change, first)
        // Meanwhile it has become another one.
        rig.asked.change = other
        try retry()
        try await wait("that is shown") { rig.slot.cover?.stage == .cannot && rig.slot.cover?.change == other }
        XCTAssertEqual(rig.slot.cover?.subviews.contains { ($0 as? NSButton)?.toolTip == "CODEX_HOME\nHOME" }, true)
        rig.asked.change = nil
        rig.asked.answer = .success(.waking)
        try retry()
        XCTAssertNil(rig.slot.cover?.change)
        try await wait("a connection") { !rig.pane.sizes.isEmpty }
        XCTAssertEqual(rig.asked.accepted, [nil, "one", "two"])

        // For any other reason it is only tried again.
        let plain = try makeRig(.failed)
        try XCTUnwrap(plain.slot.cover?.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden }).performClick(nil)
        try await wait("another try") { plain.asked.wakes == 1 }
        XCTAssertEqual(plain.asked.accepted, [nil])
    }

    func testPutToSleepInFrontOfTheUserItStaysAsleepUntilAClickOrAKey() async throws {
        for isTyped in [true, false] {
            let rig = try makeRig(nil)
            try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
            rig.slot.focus(in: rig.window)
            putToSleep(rig)
            for state in [AxonPaneSleep.State.ending, .asleep] {
                rig.slot.updateMetadata(from: item(state))
                // The focus where it is, the focus back from a search, and the tab back in front.
                rig.slot.focus(in: rig.window)
                rig.window.makeFirstResponder(rig.other)
                rig.slot.focus(in: rig.window)
                rig.slot.setVisible(false)
                rig.slot.setVisible(true)
                try await pause()
                XCTAssertEqual(rig.asked.wakes, 0, "\(state)")
                XCTAssertNotNil(rig.slot.cover)
            }
            if isTyped { type("x", rig) } else { rig.slot.cover?.onMouseDown?() }
            try await wait("the user wants it back") { rig.asked.wakes == 1 }
            XCTAssertEqual(rig.slot.cover?.stage, .waking)
        }
    }

    func testNothingLooksAtItAgainWhileItIsPutToSleep() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        putToSleep(rig)
        try await wait("Axon hears of it") { rig.pane.shown.last == false }
        // Axon has not answered yet, and would not let it sleep if its terminal were seen now.
        for state in [nil, AxonPaneSleep.State.ending] {
            if let state { rig.slot.updateMetadata(from: item(state)) }
            rig.window.makeFirstResponder(rig.other)
            rig.slot.focus(in: rig.window)
            rig.slot.setVisible(false)
            rig.slot.setVisible(true)
            try await pause()
            XCTAssertEqual(rig.pane.shown.last, false, "\(String(describing: state))")
            XCTAssertEqual(rig.asked.wakes, 0)
            XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        }
    }

    /// The stream says so at once. That the list never does is then no reason to take the cat away, which would wake the agent.
    func testItStaysAsleepThoughTheListIsLate() async throws {
        for isListed in [true, false] {
            let rig = try makeRig(nil)
            try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
            putToSleep(rig)
            let sizes = rig.pane.sizes
            rig.pane.fallAsleep()
            try await pause()
            if isListed { rig.slot.updateMetadata(from: item(.asleep)) }
            rig.slot.isInSight = true
            rig.slot.staysAwake()
            rig.window.makeFirstResponder(rig.other)
            rig.slot.focus(in: rig.window)
            try await pause()
            XCTAssertEqual(rig.asked.wakes, 0)
            XCTAssertEqual(rig.pane.sizes, sizes, "nothing connects")
            XCTAssertEqual(rig.slot.cover?.stage, .asleep)
        }
    }

    func testAfterItWokeUpTheFocusWakesItAgain() async throws {
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        putToSleep(rig)
        rig.slot.updateMetadata(from: item(.asleep))
        rig.slot.updateMetadata(from: item(nil))
        try await wait("a message has woken it") { rig.slot.leaseMachine.canSendInteractive }
        rig.slot.updateMetadata(from: item(.asleep))
        rig.window.makeFirstResponder(rig.other)
        rig.slot.focus(in: rig.window)
        try await wait("this time it fell asleep by itself") { rig.asked.wakes == 1 }
    }

    func testWhatCanBeDoneWithItsSleep() {
        XCTAssertEqual(SleepSwitch(item(nil))?.wakes, false)
        for (state, isReady) in [(AxonPaneSleep.State.asleep, true), (.failed, true), (.ending, false), (.waking, false)] {
            XCTAssertEqual(SleepSwitch(item(state))?.wakes, true, "\(state)")
            XCTAssertEqual(SleepSwitch(item(state))?.isReady, isReady, "\(state)")
        }
        var shell = item(nil)
        shell.provider = .shell
        XCTAssertNil(SleepSwitch(shell), "no button there")
    }

    func testAskedTwiceItIsDoneOnce() async throws {
        let requests = SleepRequests()
        requests.patience = .milliseconds(400)
        var count = 0, isDone = false, isShown = false, missed = 0
        func ask(_ key: String = "a", changes: Bool = true) {
            requests.run(key, until: { isShown }) {
                count += 1
                while !isDone { try? await Task.sleep(for: .milliseconds(2)) }
                guard changes else { return nil }
                return { missed += 1 }
            }
        }
        ask()
        ask()
        try await wait("the first") { count == 1 }
        ask("b")
        try await wait("another agent does not wait") { count == 2 }
        isDone = true
        try await pause(50)
        ask()
        try await pause(50)
        XCTAssertEqual(count, 2, "the list does not show it yet")
        isShown = true
        try await pause(50)
        ask(changes: false)
        try await wait("now it can be asked again") { count == 3 }
        isShown = false
        try await pause(50)
        ask()
        try await wait("after a refusal at once") { count == 4 }
        XCTAssertEqual(missed, 0)
        try await wait("the list never shows it") { missed == 1 }
    }

    func testTheSettingIsThatOfAllMachines() async {
        final class Hosts { var after: [String: Int?] = ["a": nil, "b": 7200, "old": nil] }
        struct Failure: Error {}
        let hosts = Hosts()
        let setting = SleepSetting(hosts: { ["a", "old", "b"] }, read: {
            if $0 == "old" { throw Failure() }
            return hosts.after[$0] ?? nil
        }, write: {
            if $1 == "old" { throw Failure() }
            hosts.after[$1] = $0
        })
        XCTAssertFalse(setting.isKnown)
        await setting.load()
        XCTAssertTrue(setting.isKnown)
        XCTAssertEqual(setting.after, 7200)
        let missed = await setting.set(86400)
        XCTAssertEqual(missed, ["old"])
        XCTAssertEqual(hosts.after["a"], 86400)
        XCTAssertEqual(setting.after, 86400)
    }
}
