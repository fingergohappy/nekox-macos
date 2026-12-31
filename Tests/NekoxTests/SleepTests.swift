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
        private var _wakes = 0, _screens = 0, _isHeld = false, _answer: Result<AxonPaneSleep.State?, Error> = .success(.waking)
        var wakes: Int { lock.withLock { _wakes } }
        var screens: Int { lock.withLock { _screens } }
        var isHeld: Bool { get { lock.withLock { _isHeld } } set { lock.withLock { _isHeld = newValue } } }
        var answer: Result<AxonPaneSleep.State?, Error> { get { lock.withLock { _answer } } set { lock.withLock { _answer = newValue } } }

        var sleepers: AxonSleepers {
            AxonSleepers(wake: { _, _ in
                self.lock.withLock { self._wakes += 1 }
                while self.isHeld { try await Task.sleep(for: .milliseconds(5)) }
                return try self.answer.get()
            }, screen: { _, _, _ in
                self.lock.withLock { self._screens += 1 }
                return "\u{1B}[32mlast words\u{1B}[0m\n> "
            })
        }
    }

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
        item.sleep = sleep.map { AxonPaneSleep(state: $0, cols: 60, rows: 12) }
        return item
    }

    private func makeRig(_ sleep: AxonPaneSleep.State?, _ plan: PretendAxon.Plan = .init(), isVisible: Bool = true) throws -> Rig {
        let pane = PretendAxon.Pane(plan), asked = Asked()
        let slot = AxonTerminalSlot(
            target: item(sleep), controller: factory.controller, endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            sleepers: asked.sleepers, transportFactory: { _ in PretendAxon(pane) }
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
        XCTAssertEqual(rig.slot.cover?.isMoving, false, "it costs nothing")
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
        XCTAssertEqual(rig.slot.cover?.isMoving, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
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
        try await pause()
        hidden.slot.updateMetadata(from: item(.waking))
        hidden.slot.updateMetadata(from: item(nil))
        try await pause()
        XCTAssertEqual(hidden.pane.sizes, [])
        hidden.slot.setVisible(true)
        try await wait("its screen, now that it is looked at") { hidden.slot.visibleTextForTesting?.contains("for ") == true }
        XCTAssertNil(hidden.slot.cover)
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
        rig.slot.updateMetadata(from: item(.waking))
        rig.slot.updateMetadata(from: item(nil))
        try await wait("it is up") { rig.slot.cover == nil && rig.pane.typed == "a" }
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
        XCTAssertEqual(rig.asked.wakes, 0)
    }

    // MARK: - What is typed meanwhile

    func testAllThatIsTypedMeanwhileArrivesInItsOrder() async throws {
        let rig = try makeRig(.asleep, .init(delay: 20))
        rig.asked.isHeld = true
        for key in ["a", "b"] { type(key, rig) }
        XCTAssertEqual(rig.asked.wakes + (rig.slot.cover?.stage == .waking ? 1 : 0) > 0, true)
        XCTAssertEqual((rig.slot.terminalView as? LinkTerminalView)?.holdsPaste?("x\ny"), true)
        for key in ["\u{1B}[D", "\u{1B}[27;2;13~", "\r"] { type(key, rig) }
        XCTAssertEqual(rig.slot.cover?.typed, "abx↵y←↵⏎")
        try await pause()
        XCTAssertEqual(rig.pane.typed, "", "nobody could read it")
        rig.asked.isHeld = false
        let paste = "\u{1B}[200~x\ny\u{1B}[201~", all = "ab" + paste + "\u{1B}[D" + "\u{1B}[200~\n\u{1B}[201~" + "\r"
        try await wait("Axon has it") { rig.pane.typed == all }
        type("c", rig)
        try await wait("and what follows") { rig.pane.typed == all + "c" }
        rig.slot.updateMetadata(from: item(.waking))
        rig.slot.updateMetadata(from: item(nil))
        // While the new screen is fetched, the terminal may not send for a moment.
        for key in ["d", "e", "\r"] {
            type(key, rig)
            try await pause(10)
        }
        try await wait("it is up") { rig.slot.cover == nil }
        type("f", rig)
        try await wait("nothing is lost or there twice") { rig.pane.typed == all + "cde\rf" }
        XCTAssertEqual(rig.asked.wakes, 1)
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
        try await wait("Axon has it") { rig.pane.typed == "你" }

        view.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        rig.slot.updateMetadata(from: item(.waking))
        rig.slot.updateMetadata(from: item(nil))
        try await wait("it is up") { rig.slot.cover == nil }
        XCTAssertTrue(view.hasMarkedText(), "nobody has settled it yet")
        XCTAssertEqual(rig.pane.typed, "你")
        view.insertText("好", replacementRange: none)
        try await wait("the rest") { rig.pane.typed == "你好" }
    }

    func testWhatWasTypedStaysWhenItCannotWakeUp() async throws {
        struct Failure: Error {}
        let rig = try makeRig(.asleep)
        rig.asked.answer = .failure(Failure())
        for key in ["h", "i"] { type(key, rig) }
        try await wait("it cannot") { rig.slot.cover?.stage == .cannot }
        type("\r", rig)
        try await pause()
        XCTAssertEqual(rig.asked.wakes, 1, "it is not tried again with every key")
        XCTAssertEqual(rig.slot.cover?.typed, "hi⏎")
        XCTAssertEqual(rig.pane.typed, "")
        rig.asked.answer = .success(.waking)
        rig.slot.cover?.onRetry?()
        XCTAssertEqual(rig.slot.cover?.stage, .waking)
        try await wait("all of it, once") { rig.pane.typed == "hi\r" }
        rig.slot.updateMetadata(from: item(nil))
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

    func testTheUserHearsOfWhatGoesWithTheWindow() async throws {
        struct Failure: Error {}
        let rig = try makeRig(.asleep)
        var lost = 0
        rig.slot.onUnsentInput = { lost = $0 }
        rig.asked.answer = .failure(Failure())
        type("abc", rig)
        try await wait("it cannot") { rig.slot.cover?.stage == .cannot }
        rig.slot.terminate()
        XCTAssertEqual(lost, 3)
    }

    func testHeldText() {
        func shown(_ all: String...) -> String {
            var held = HeldText()
            for one in all { held.type(Data(one.utf8)) }
            return held.text
        }
        XCTAssertEqual(shown("你好", "\u{7F}", "a\r"), "你a⏎")
        XCTAssertEqual(shown("\r", "\u{7F}"), "⏎⌫", "that does not take the line back")
        XCTAssertEqual(shown("\u{1B}[A\u{1B}OB\u{1B}[1;5C", "\t", "\u{1B}", "\u{3}"), "↑↓→⇥⎋⌃C")
        XCTAssertEqual(shown("\u{1B}b"), "⌥b")
    }

    // MARK: - How it looks

    func testNothingMovesWhereTheUserWantsThat() {
        let cover = SleepCover(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        cover.paint(ThemePresets.allPresets[0])
        for reduces in [true, false] {
            cover.reducesMotion = { reduces }
            for (stage, moves) in [(SleepCover.Stage.asleep, false), (.waking, !reduces), (.cannot, false)] {
                cover.show(stage)
                XCTAssertEqual(cover.isMoving, moves, "\(stage) \(reduces)")
            }
        }
    }

    func testThePicturesAreThere() throws {
        for pose in ["sleep", "peek", "stretch", "cannot"] {
            for tone in ["light", "dark"] { XCTAssertGreaterThan(try XCTUnwrap(SleepCover.picture("\(pose)-\(tone)"), "\(pose)-\(tone)").width, 400) }
        }
    }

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
        XCTAssertFalse(tell(#"{"paneKey":"h:p-1","sleep":{"state":"failed","error":"no such file","cols":90,"rows":30,"since":1}}"#))
        XCTAssertEqual(projector.panesByKey["h:p-1"]?.sleep, AxonPaneSleep(state: .failed, error: "no such file", cols: 90, rows: 30))
        XCTAssertEqual(projector.panesByKey["h:p-1"]?.toAgentItem(hostLabel: "h").sleep?.state, .failed)
        XCTAssertFalse(tell(#"{"paneKey":"h:p-1","sleep":null}"#))
        XCTAssertNil(projector.panesByKey["h:p-1"]?.sleep)
        XCTAssertFalse(tell(#"{"paneKey":"h:p-9","sleep":null}"#))
    }

    func testAxonsReasonIsToldInTheWordsOfNekox() {
        for code in ["busy", "task", "child", "request", "queue", "dispatch", "shown", "draft", "changed", "no_agent", "conversation", "again"] {
            let text = AxonControlClient.sleepRefusal(AxonTransportError.httpStatus(code: 409, body: #"{"error":"RAW","awake":"\#(code)"}"#))
            XCTAssertFalse(text.contains("RAW"), code)
        }
        XCTAssertEqual(AxonControlClient.sleepRefusal(AxonTransportError.httpStatus(code: 404, body: #"{"error":"RAW"}"#)), "RAW")
    }

    // MARK: - Letting it sleep

    func testATerminalThatNobodyLooksAtStepsBack() async throws {
        let limit = AxonTerminalSlot.hiddenLimit
        defer { AxonTerminalSlot.hiddenLimit = limit }
        AxonTerminalSlot.hiddenLimit = .milliseconds(200)
        let rig = try makeRig(nil)
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        try await pause(400)
        XCTAssertFalse(rig.slot.leaseMachine.isPaused, "it is looked at")
        rig.slot.setVisible(false)
        XCTAssertFalse(rig.slot.leaseMachine.isPaused)
        try await wait("it steps back") { rig.slot.leaseMachine.isPaused }
        rig.slot.setVisible(true)
        try await wait("it is back") { rig.slot.leaseMachine.canSendInteractive }

        await rig.slot.stepBack()
        XCTAssertTrue(rig.slot.leaseMachine.isPaused)
        rig.slot.comeBack()
        try await wait("Axon did not let it sleep") { rig.slot.leaseMachine.canSendInteractive }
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
