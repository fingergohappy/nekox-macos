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
        private var _seen: [String] = [], _refuses = false
        /// When the texts were typed that the user has seen.
        var seen: [String] { lock.withLock { _seen } }
        var refuses: Bool { get { lock.withLock { _refuses } } set { lock.withLock { _refuses = newValue } } }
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
            }, seen: { _, _, unsent in
                if self.refuses { throw URLError(.notConnectedToInternet) }
                self.lock.withLock { self._seen.append(unsent.at) }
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
        rig.slot.updateMetadata(from: item(.waking))
        rig.slot.updateMetadata(from: item(nil))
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
        try await wait("Axon has them") { rig.pane.typed == line + line + "\r" }
    }

    private final class Uploads: @unchecked Sendable {
        private let lock = NSLock()
        private var _isHeld = true, _fails = false
        var isHeld: Bool { get { lock.withLock { _isHeld } } set { lock.withLock { _isHeld = newValue } } }
        var fails: Bool { get { lock.withLock { _fails } } set { lock.withLock { _fails = newValue } } }

        func take(_: AxonEndpoint, _: String, _: [AxonAttachmentFile]) async throws -> [String] {
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            if fails { throw AxonTransportError.httpStatus(code: 500, body: "") }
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

    func testWhatIsTypedAfterAFileWaitsForIt() async throws {
        let file = "\u{1B}[200~/m/a.png\u{1B}[201~"
        for (fails, all) in [(false, "a" + file + "b\u{3}c\r"), (true, "ab\u{3}c\r")] {
            let uploads = Uploads(), rig = try makeRig(.asleep, uploader: uploads.take)
            uploads.fails = fails
            rig.slot.onUploadError = { _ in }
            type("a", rig)
            withPicture { XCTAssertTrue(rig.slot.uploadFiles(from: $0, isDrop: false)) }
            for key in ["b", "\u{3}", "c", "\r"] { type(key, rig) }
            rig.slot.updateMetadata(from: item(.waking))
            try await wait("what comes before it") { rig.pane.typed == "a" }
            rig.slot.updateMetadata(from: item(nil))
            try await wait("it is up") { rig.slot.cover == nil }
            try await pause()
            XCTAssertEqual(rig.pane.typed, "a", "the line would go without its file")
            uploads.isHeld = false
            try await wait("the rest") { rig.pane.typed == all }
            try await wait("nothing is left behind") { !rig.slot.isHoldingInput }
            type("c", rig)
            try await wait("and what follows") { rig.pane.typed == all + "c" }
        }
    }

    func testAFileDoesNotComeAloneWhenTheRestIsInDoubt() async {
        final class Fate: @unchecked Sendable { var next = Delivery.unknown, sent = Data() }
        let fate = Fate(), ahead = TypeAhead.agent("h:p-1", .claude)
        ahead.move(ask: { $1(true) }, doubt: { _ in }, send: { data, done in
            fate.sent.append(data)
            done(fate.next)
        })
        _ = ahead.hold(Data("a".utf8))
        let number = ahead.expectFiles()
        _ = ahead.hold(Data("b\r".utf8))
        ahead.paneIsOpen(true)
        XCTAssertEqual(fate.sent, Data("a".utf8))
        fate.next = .sent
        ahead.paneIsOpen(false)
        ahead.paneIsOpen(true)
        ahead.filesCame("/m/a.png", for: number ?? 0)
        XCTAssertEqual(fate.sent, Data("a".utf8), "its line is gone")
        XCTAssertFalse(ahead.isHolding)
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
        try await wait("its path") { rig.pane.typed == "\u{1B}[200~/m/a.png\u{1B}[201~" }
        XCTAssertEqual(rig.asked.wakes, 1)
    }

    /// As when the user goes to another tab and comes back.
    func testAnotherTerminalShowsWhatWasTypedInTheFirst() async throws {
        struct Failure: Error {}
        let first = try makeRig(.asleep)
        first.asked.answer = .failure(Failure())
        for key in ["h", "i"] { type(key, first) }
        try await wait("it cannot") { first.slot.cover?.stage == .cannot }
        let second = try makeRig(.failed, beforeStart: { slot in
            guard let input = first.slot.giveUnsentInput() else { return XCTFail("nothing was typed") }
            slot.takeUnsentInput(input)
            slot.showTyped(as: first.slot)
        })
        XCTAssertEqual(second.slot.cover?.typed, "hi")
        second.slot.cover?.onRetry?()
        try await wait("all of it, once") { second.pane.typed == "hi" }
        XCTAssertEqual(first.pane.typed, "")
        // The next pane that it shows has nothing of that.
        await second.slot.switchTarget(to: item(.asleep, "p-2"))
        XCTAssertEqual(second.slot.cover?.typed, "")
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

    /// Axon does not know whether it has arrived, so the user has to.
    func testWhatMayNotHaveArrivedIsShownUntilItIsSeen() async throws {
        let rig = try makeRig(.waking)
        func tell(_ text: String?, at: String = "t1", _ sleep: AxonPaneSleep.State? = nil) {
            var item = self.item(sleep)
            item.unsent = text.map { AxonUnsentText(text: $0, at: at) }
            rig.slot.updateMetadata(from: item)
        }
        XCTAssertNil(rig.slot.unsentBar)
        tell("first\nsecond\n", .waking)
        let bar = try XCTUnwrap(rig.slot.unsentBar)
        bar.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(bar.fittingSize.height, 40)
        XCTAssertEqual(bar.text, "first\nsecond\n")
        // It is above the cat, and stays when that is gone.
        let views = try XCTUnwrap(bar.superview).subviews
        XCTAssertGreaterThan(try XCTUnwrap(views.firstIndex(of: bar)), try XCTUnwrap(views.firstIndex { $0 is SleepCover }))
        tell("first\nsecond\nthird", at: "t2")
        XCTAssertIdentical(rig.slot.unsentBar, bar)
        XCTAssertEqual(bar.text, "first\nsecond\nthird")
        // Axon is not there. It must not look as if that was settled.
        rig.asked.refuses = true
        bar.close()
        XCTAssertNil(rig.slot.unsentBar)
        try await wait("it is there again") { rig.slot.unsentBar != nil }
        rig.asked.refuses = false
        rig.slot.unsentBar?.close()
        try await wait("Axon hears of it") { rig.asked.seen == ["t2"] }
        // The list is a moment late.
        tell("first\nsecond\nthird", at: "t2")
        XCTAssertNil(rig.slot.unsentBar)
        tell("more", at: "t3")
        XCTAssertEqual(rig.slot.unsentBar?.text, "more")
        tell(nil)
        XCTAssertNil(rig.slot.unsentBar)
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
        XCTAssertFalse(tell(#"{"paneKey":"h:p-1","sleep":null,"unsent":{"text":"abc\n","at":"2026-12-31T00:00:01.5Z"}}"#))
        XCTAssertNil(projector.panesByKey["h:p-1"]?.sleep)
        XCTAssertEqual(projector.panesByKey["h:p-1"]?.toAgentItem(hostLabel: "h").unsent, AxonUnsentText(text: "abc\n", at: "2026-12-31T00:00:01.5Z"))
        XCTAssertFalse(tell(#"{"paneKey":"h:p-1","sleep":null,"unsent":null}"#))
        XCTAssertNil(projector.panesByKey["h:p-1"]?.unsent)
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

    /// The terminal is back in front, but may not send for a moment. Whether agents sleep by themselves does not matter for that.
    func testWhatIsTypedBeforeTheTerminalIsBackArrives() async throws {
        let rig = try makeRig(nil, .init(resuming: 200))
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        type("a", rig)
        rig.slot.setVisible(false)
        await rig.slot.pauseStream()
        rig.slot.setVisible(true)
        for key in ["b", "c"] { type(key, rig) }
        XCTAssertEqual((rig.slot.terminalView as? LinkTerminalView)?.holdsPaste?("x\ny"), true)
        type("\r", rig)
        XCTAssertFalse(rig.slot.leaseMachine.canSendInteractive)
        try await wait("it is back") { rig.slot.leaseMachine.canSendInteractive }
        type("d", rig)
        let all = "abc\u{1B}[200~x\ny\u{1B}[201~\rd"
        try await wait("all of it") { rig.pane.typed.count >= all.count }
        XCTAssertEqual(rig.pane.typed, all)
        XCTAssertNil(rig.slot.cover)
        XCTAssertFalse(rig.slot.isHoldingInput)
    }

    /// Axon refuses to let it sleep, and the user types all the time.
    func testWhatIsTypedWhileAxonRefusesArrives() async throws {
        let rig = try makeRig(nil, .init(delay: 20, resuming: 50))
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        type("a", rig)
        let steps = Task { await rig.slot.stepBack() }
        try await wait("it steps back") { rig.slot.leaseMachine.isPaused }
        type("b", rig)
        await steps.value
        type("c", rig)
        rig.slot.comeBack()
        type("d", rig)
        try await wait("all of it") { rig.pane.typed.count >= 4 }
        XCTAssertEqual(rig.pane.typed, "abcd")
    }

    /// The terminal comes back only after the agent has gone to sleep.
    func testWhatIsTypedBeforeItIsKnownToSleepWakesIt() async throws {
        let rig = try makeRig(nil, .init(resuming: 60_000))
        try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
        rig.slot.setVisible(false)
        await rig.slot.pauseStream()
        rig.slot.setVisible(true)
        type("ab", rig)
        rig.pane.fallAsleep()
        try await wait("it is woken") { rig.asked.wakes == 1 }
        XCTAssertEqual(rig.slot.cover?.typed, "ab")
        try await wait("Axon has it") { rig.pane.typed == "ab" }
    }

    /// The agent has ended while nobody looked. Its shell is the same launch, and would run what was typed for the agent.
    func testAShellDoesNotGetWhatWasTypedForItsAgent() async throws {
        for (provider, isKnownBefore) in [(AgentProvider.shell, true), (.shell, false), (.codex, true)] {
            let rig = try makeRig(nil, .init(launch: "one", resuming: 200))
            try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
            rig.slot.setVisible(false)
            await rig.slot.pauseStream()
            var next = item(nil)
            next.provider = provider
            if isKnownBefore { rig.slot.updateMetadata(from: next) }
            rig.slot.setVisible(true)
            type("rm -r x", rig)
            type("\r", rig)
            if !isKnownBefore { rig.slot.updateMetadata(from: next) }
            try await wait("it is back") { rig.slot.leaseMachine.canSendInteractive }
            try await wait("the user sees it") { rig.slot.unsentBar != nil }
            XCTAssertEqual(rig.slot.unsentBar?.text, "rm -r x\n")
            try await pause(400)
            XCTAssertEqual(rig.pane.typed, "")
            // From here on it is an ordinary terminal.
            type("ls", rig)
            try await wait("what is typed for it") { rig.pane.typed == "ls" }
            XCTAssertNotNil(rig.slot.unsentBar)
            rig.slot.unsentBar?.close()
            XCTAssertNil(rig.slot.unsentBar)
            XCTAssertEqual(rig.asked.seen, [], "Axon knows nothing of it")
        }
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

    func testTheUserHearsWhenAnotherProgramIsThereOrNoneComesBack() async throws {
        for isOther in [true, false] {
            let rig = try makeRig(nil, .init(launch: "one", resuming: isOther ? 100 : 60_000))
            var lost = 0
            rig.slot.onUnsentInput = { lost += $0 }
            try await wait("it runs") { rig.slot.leaseMachine.canSendInteractive }
            rig.slot.setVisible(false)
            await rig.slot.pauseStream()
            if isOther { rig.pane.plan.launch = "two" }
            rig.slot.setVisible(true)
            type("rm x\r", rig)
            if isOther { try await wait("it is back") { rig.slot.leaseMachine.canSendInteractive } } else { rig.slot.terminate() }
            try await pause()
            XCTAssertEqual(lost, isOther ? 0 : 4)
            XCTAssertEqual(rig.slot.unsentBar?.text, isOther ? "rm x\n" : nil)
            rig.slot.unsentBar?.close()
            XCTAssertEqual(rig.pane.typed, "")
        }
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
