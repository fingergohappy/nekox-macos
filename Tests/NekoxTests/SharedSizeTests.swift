import AppKit
@testable import Nekox
import XCTest

/// Two Macs show the same pane in windows of different sizes. It has the size of the one that somebody used last.
final class SharedSizeTests: SplitTestCase {
    private struct Mac {
        let slot: AxonTerminalSlot
        let window: Window
        @MainActor var size: [Int] { [slot.lastViewportSize.columns, slot.lastViewportSize.rows] }
        @MainActor var shown: [Int] { slot.serverViewportSize.map { [$0.columns, $0.rows] } ?? [] }
    }

    private func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func mac(_ pane: PretendAxon.Pane, width: CGFloat, height: CGFloat) async throws -> Mac {
        let item = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "main", windowName: "win", cwd: "/tmp", backendKind: .native, windowID: "w-1"),
            provider: .shell, state: .idle, displayName: "p-1"
        )
        let slot = AxonTerminalSlot(
            target: item, controller: ShellFactory().controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"), transportFactory: { _ in PretendAxon(pane) }
        )
        let window = show(try XCTUnwrap(slot.nsView))
        window.setContentSize(NSSize(width: width, height: height))
        addTeardownBlock { @MainActor in slot.terminate() }
        slot.setVisible(true)
        try slot.start()
        slot.focus(in: window)
        try await wait("a picture") { slot.serverViewportSize != nil && !slot.isLoading }
        return Mac(slot: slot, window: window)
    }

    /// Both have the focus, each in its own world.
    private func twoMacs(_ plan: PretendAxon.Plan) async throws -> (pane: PretendAxon.Pane, a: Mac, b: Mac) {
        var plan = plan
        plan.isShared = true
        let pane = PretendAxon.Pane(plan)
        let a = try await mac(pane, width: 640, height: 400), b = try await mac(pane, width: 480, height: 300)
        try await sleep(300)
        XCTAssertNotEqual(a.size, b.size)
        return (pane, a, b)
    }

    private func press(_ letter: String, _ code: UInt16, in mac: Mac) throws {
        mac.slot.terminalView.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: mac.window.windowNumber,
            context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code
        )))
    }

    // MARK: - Nobody does anything

    /// What the terminal answers by itself, to a program that asks after each new size.
    func testAnAnswerOfTheTerminalDoesNotTakeTheSize() async throws {
        let asked = [
            "focus": "\u{1B}[?1004h", "attributes": "\u{1B}[c", "more attributes": "\u{1B}[>c", "version": "\u{1B}[>0q", "status": "\u{1B}[5n", "cursor": "\u{1B}[6n",
            "text colour": "\u{1B}]10;?\u{07}", "background": "\u{1B}]11;?\u{07}", "palette": "\u{1B}]4;1;?\u{07}", "keyboard": "\u{1B}[?u",
            "light or dark": "\u{1B}[?996n", "its changes": "\u{1B}[?2031h", "size": "\u{1B}[18t", "size in pixels": "\u{1B}[14t", "changes of the size": "\u{1B}[?2048h",
            "mode": "\u{1B}[?2026$p", "setting": "\u{1B}P$qm\u{1B}\\", "terminfo": "\u{1B}P+q544e\u{1B}\\",
        ]
        for (name, says) in asked.sorted(by: { $0.key < $1.key }) {
            let (pane, a, b) = try await twoMacs(.init(says: says))
            try press("z", 6, in: a)
            try await sleep(500)
            var count = pane.sizes.count
            XCTAssertEqual(pane.size, a.size, "\(name): \(pane.sizes)")
            try await sleep(700)
            XCTAssertEqual(pane.sizes.count, count, "\(name): nobody did anything, but \(pane.sizes)")
            count = pane.sizes.count
            try press("k", 40, in: b)
            try await sleep(700)
            XCTAssertEqual(pane.size, b.size, "\(name): \(pane.sizes)")
            XCTAssertEqual(pane.sizes.count, count + 1, "\(name): once, but \(pane.sizes)")
            XCTAssertEqual(a.shown, b.size, name)
            XCTAssertEqual(pane.typed.filter { "zk".contains($0) }.suffix(1), "k", name)
            a.slot.terminate()
            b.slot.terminate()
        }
    }

    /// An agent at work changes its title all the time, and both windows hear of it.
    func testATitleDoesNotTakeTheSize() async throws {
        let a = try Rig(plan: .init(isShared: true)), pane = a.pane("p-1"), factory = Factory()
        addTeardownBlock { @MainActor in a.end() }
        try await waitUntilFinished(a)
        factory.shared = pane
        let b = try Rig(plan: .init(isShared: true), factory: factory)
        addTeardownBlock { @MainActor in b.end() }
        b.main.window?.setContentSize(NSSize(width: 800, height: 500))
        try await sleep(1200)
        XCTAssertNotEqual(a.size("p-1"), b.size("p-1"))
        let before = pane.sizes
        for number in 1 ... 10 {
            a.factory.hosts.write("\u{1B}]0;working \(number)\u{07}", in: "host-p-1:p-1")
            try await sleep(150)
        }
        XCTAssertEqual(a.slot("p-1").title, "working 10")
        XCTAssertEqual(b.slot("p-1").title, "working 10")
        XCTAssertEqual(pane.sizes, before, "sizes since the first title: \(pane.sizes.dropFirst(before.count))")
    }

    /// The same with a phone.
    func testATitleDoesNotTakeTheSizeFromAPhone() async throws {
        let rig = try Rig(plan: .init()), pane = rig.pane("p-1")
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        try await sleep(1200)
        pane.phoneTakes([50, 20])
        try await wait("the size of the phone") { rig.slot("p-1").serverViewportSize?.columns == 50 }
        for number in 1 ... 5 {
            pane.write("\u{1B}]0;working \(number)\u{07}")
            try await sleep(150)
        }
        XCTAssertEqual(pane.size, [50, 20], "\(pane.sizes)")
    }

    /// At another device.
    private func split(_ rig: Rig, at ratio: Double = 0.5) {
        rig.main.tabPool.syncAxonWindowLayouts(["host-p-1:w-p-1": AxonWindowSummary(
            hostId: "host-p-1", sessionId: "s", windowId: "w-p-1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(root: .split(axis: .horizontal, ratio: ratio, first: .leaf(paneId: "p-1"), second: .leaf(paneId: "p-2")), focusedPaneId: "p-1"),
            activePaneId: "p-1"
        )], allItemsByKey: [:])
    }

    /// Somebody splits the window at another device, and the room for the pane is smaller here too.
    func testANewLayoutFromElsewhereDoesNotTakeTheSize() async throws {
        let rig = try Rig(plan: .init()), pane = rig.pane("p-1")
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        try await sleep(1200)
        pane.phoneTakes([50, 20])
        try await wait("the size of the phone") { rig.slot("p-1").serverViewportSize?.columns == 50 }
        let room = rig.size("p-1")
        split(rig)
        try await wait("the split") { rig.size("p-1")[0] < room[0] }
        // The layout settles, and then the terminal has a moment. There is no new size to wait for.
        try await sleep(500)
        XCTAssertEqual(rig.held.count, 0)
        try await sleep(700)
        XCTAssertEqual(pane.size, [50, 20], "\(pane.sizes)")
        rig.nudge()
        try await sleep(500)
        XCTAssertEqual(pane.size, rig.size("p-1"), "the user moves something here")
    }

    /// Somebody splits the window at another device and moves the divider, and the new pane has a size already. On a slow connection its
    /// room here changes before the first picture.
    func testANewPaneFromElsewhereKeepsItsSize() async throws {
        for phone in [[50, 20], nil] {
            let rig = try Rig(plan: .init())
            addTeardownBlock { @MainActor in rig.end() }
            try await waitUntilFinished(rig)
            try await sleep(1200)
            rig.factory.plan.phone = phone
            rig.factory.plan.firstLate = 900
            split(rig)
            try await wait("the new pane") { rig.slots.contains { $0.target.key == "host-p-1:p-2" && $0.connectionState == .connected } }
            let pane = try XCTUnwrap(rig.factory.panes["host-p-1:p-2"]), slot = try XCTUnwrap(rig.slots.first { $0.target.key == "host-p-1:p-2" })
            let begun = slot.lastViewportSize
            split(rig, at: 0.7)
            try await wait("the divider") { slot.lastViewportSize != begun }
            XCTAssertNil(slot.serverViewportSize)
            try await sleep(1800)
            XCTAssertNotNil(slot.serverViewportSize)
            let room = [slot.lastViewportSize.columns, slot.lastViewportSize.rows]
            if let phone { XCTAssertEqual(pane.sizes, [phone]) } else { XCTAssertEqual(pane.size, room, "nobody else has it") }
            rig.end()
        }
    }

    /// There is another room for the pane while the connection is made again. Until its first picture nothing is known of the others.
    func testANewConnectionDoesNotTakeTheSize() async throws {
        let (pane, a, b) = try await twoMacs(.init())
        for isOfAnother in [true, false] {
            try press("z", 6, in: isOfAnother ? a : b)
            try await sleep(1200)
            let before = pane.sizes
            XCTAssertEqual(pane.size, isOfAnother ? a.size : b.size)
            pane.plan.firstLate = 400
            pane.disconnect()
            try await wait("the end of the old one") { b.slot.connectionState != .connected }
            try await wait("the new one") { b.slot.connectionState == .connected }
            XCTAssertNil(b.slot.serverViewportSize)
            b.window.setContentSize(isOfAnother ? NSSize(width: 520, height: 340) : NSSize(width: 440, height: 280))
            try await sleep(1200)
            XCTAssertNotNil(b.slot.serverViewportSize)
            XCTAssertNotEqual(b.size, before.last)
            if isOfAnother { XCTAssertEqual(pane.sizes, before) } else { XCTAssertEqual(pane.sizes, before + [b.size]) }
        }
    }

    // MARK: - The sizes from here

    /// The user moves the edge of the window to and fro, and the pictures for that come late.
    func testAnEarlierSizeFromHereIsNotThatOfAnother() async throws {
        typealias Size = [Int]
        let first = NSSize(width: 560, height: 360), second = NSSize(width: 480, height: 300), last = NSSize(width: 600, height: 380)
        func sent(_ pane: Pane) -> [Size] { pane.transport.sent.compactMap { if case let .resize(cols, rows) = $0.payload { [Int(cols), Int(rows)] } else { nil } } }
        func give(_ room: NSSize, in pane: Pane) async throws -> Size {
            pane.window.setContentSize(room)
            pane.slot.syncViewportNow()
            try await sleep(30)
            return [pane.slot.lastViewportSize.columns, pane.slot.lastViewportSize.rows]
        }
        func hear(_ payload: AxonTermPayload, in pane: Pane) async throws {
            pane.transport.enqueue(AxonTermFrame(streamID: pane.stream, payload: payload))
            try await sleep(30)
        }
        func picture(_ size: Size) -> AxonTermPayload { .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: UInt16(size[0]), rows: UInt16(size[1]), rawBytes: Data("$ ".utf8)) }
        let cases: [(String, Bool, @MainActor (Pane) async throws -> Void)] = [
            ("to and fro", true, { pane in
                let one = try await give(first, in: pane), other = try await give(second, in: pane)
                _ = try await give(first, in: pane)
                XCTAssertEqual(sent(pane).suffix(3), [one, other, one])
                try await hear(picture(one), in: pane)
                try await hear(picture(other), in: pane)
            }),
            ("a slow connection", true, { pane in
                let one = try await give(first, in: pane)
                try await self.sleep(650)
                _ = try await give(second, in: pane)
                try await hear(picture(one), in: pane)
            }),
            // As after more output than Axon keeps.
            ("a picture that comes twice", true, { pane in
                let one = try await give(first, in: pane)
                try await hear(picture(one), in: pane)
                _ = try await give(second, in: pane)
                try await hear(picture(one), in: pane)
            }),
            ("a size that is refused", true, { pane in
                let one = try await give(first, in: pane)
                _ = try await give(second, in: pane)
                try await hear(.error(AxonStreamError(code: "lease_required", message: "refused")), in: pane)
                try await hear(picture(one), in: pane)
                try await hear(.streamState(AxonStreamState(state: .connected, paneKey: nil, leaseGranted: true, leaseGen: 2)), in: pane)
            }),
            ("another device", false, { pane in
                let one = try await give(first, in: pane), other = try await give(second, in: pane)
                try await hear(picture(one), in: pane)
                try await hear(picture(other), in: pane)
                try await hear(picture([50, 12]), in: pane)
            }),
        ]
        for (name, isOurs, act) in cases {
            UserActivity.forget()
            let pane = try await makePane("$ ")
            try await act(pane)
            let count = sent(pane).count, size = try await give(last, in: pane)
            if isOurs { XCTAssertEqual(sent(pane).last, size, name) } else { XCTAssertEqual(sent(pane).count, count, name) }
            pane.slot.terminate()
        }
    }

    /// Somebody else has it, but the room here is just as large by now. Whoever writes here has it from then on.
    func testAKeyTakesASizeThatIsTheSame() async throws {
        let (pane, a, b) = try await twoMacs(.init())
        try press("z", 6, in: a)
        try await sleep(1200)
        let before = pane.sizes
        b.window.setContentSize(NSSize(width: 640, height: 400))
        try await sleep(500)
        XCTAssertEqual(b.size, a.size)
        try press("k", 40, in: b)
        try await sleep(1200)
        XCTAssertEqual(pane.sizes, before)
        // As large as it was here before the other one took it.
        b.window.setContentSize(NSSize(width: 480, height: 300))
        try await sleep(700)
        XCTAssertEqual(pane.sizes, before + [b.size])
    }

    /// The window of the other one is larger. The text here is as it is there, and what there is no room for is cut off above and on the right.
    func testASmallWindowShowsALargePaneAsItIs() async throws {
        let (pane, a, b) = try await twoMacs(.init()), own = b.size
        try press("z", 6, in: a)
        try await sleep(700)
        XCTAssertEqual(pane.size, a.size)
        XCTAssertEqual(b.size, own, "the room is still what it was")
        XCTAssertGreaterThan(a.size[0], b.size[0])
        XCTAssertEqual(b.slot.reportedGrid.map { [$0.columns, $0.rows] }, a.size)
        XCTAssertEqual(b.slot.visibleTextForTesting?.components(separatedBy: "\n").first, String(repeating: "=", count: a.size[0]))
        let view = b.slot.terminalView, room = try XCTUnwrap(view.superview)
        XCTAssertEqual(view.frame.minX, 0)
        XCTAssertEqual(view.frame.minY, 0, "the last rows are there")
        XCTAssertGreaterThan(view.frame.width, room.bounds.width)
        XCTAssertEqual(room.layer?.masksToBounds, true)
        try press("k", 40, in: b)
        try await sleep(700)
        XCTAssertEqual(view.frame, room.bounds)
        XCTAssertEqual(pane.size, b.size)
    }

    /// The prompt is in a row that there is no room for. The candidates of the input method are not shown over something else for that, and
    /// what cannot be seen gets no mouse.
    func testWhatIsCutOffIsNowhereElse() async throws {
        let (_, a, b) = try await twoMacs(.init()), view = b.slot.terminalView, room = try XCTUnwrap(view.superview)
        // There is something above it and beside it, as in the app.
        let around = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        b.window.contentView = around
        b.window.setContentSize(around.frame.size)
        room.frame = NSRect(x: 100, y: 50, width: 480, height: 300)
        around.addSubview(room)
        b.window.makeFirstResponder(view)
        try press("z", 6, in: a)
        try await sleep(700)
        func place() -> NSRect { view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil) }
        let seen = b.window.convertToScreen(room.convert(room.bounds, to: nil))
        XCTAssertGreaterThan(view.frame.height, room.bounds.height + 60)
        XCTAssertTrue(seen.contains(place()), "\(place()) in \(seen)")
        XCTAssertGreaterThan(place().height, 0)
        XCTAssertTrue(room.bounds.contains(view.convert(view.visibleRect, to: room)), "\(view.visibleRect)")
        try press("k", 40, in: b)
        try await sleep(700)
        XCTAssertTrue(seen.contains(place()))
        XCTAssertLessThan(place().maxY, seen.maxY - 30, "the third row")
    }

    // MARK: - Somebody does something

    func testWhatTheUserDoesTakesTheSizeOnce() async throws {
        let (pane, a, b) = try await twoMacs(.init())
        let view = try XCTUnwrap(b.slot.terminalView as? LinkTerminalView)
        func wheel(_ lines: Int32) throws {
            view.scrollWheel(with: try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:))))
        }
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: view.convert(point(60, 10, in: view), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: b.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        // The rows at the top have no room here while the pane has the size of the other one.
        let acts: [(String, @MainActor () throws -> Void)] = [
            ("key", { try self.press("k", 40, in: b) }),
            ("input method", { view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)); view.unmarkText() }),
            ("text", { view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }),
            ("paste", { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("x", forType: .string); view.paste(nil) }),
            ("wheel", { try wheel(3) }),
            ("click", { try self.send(.leftMouseDown, 60, row: 10, in: view); try self.send(.leftMouseUp, 60, row: 10, in: view) }),
            ("middle button", { view.otherMouseDown(with: try mouse(.otherMouseDown)); view.otherMouseUp(with: try mouse(.otherMouseUp)) }),
            ("page", { b.slot.scrollPage(up: true) }),
            ("window", {
                b.window.isInFront = false
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: b.window)
                b.window.isInFront = true
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: b.window)
            }),
            ("focus", { b.window.makeFirstResponder(nil); UserActivity.note(); b.slot.focus(in: b.window) }),
        ]
        for (name, act) in acts {
            try press("z", 6, in: a)
            try await sleep(700)
            XCTAssertEqual(pane.size, a.size, "before \(name)")
            XCTAssertEqual(b.shown, a.size, "before \(name)")
            let count = pane.sizes.count
            try act()
            try await sleep(700)
            XCTAssertEqual(pane.size, b.size, name)
            XCTAssertEqual(pane.sizes.count, count + 1, "\(name): \(pane.sizes.dropFirst(count))")
            XCTAssertEqual(a.shown, b.size, name)
        }
    }

    /// A double click on the title bar, or the green button.
    func testAZoomOfTheWindowTakesTheSize() async throws {
        let rig = try Rig(plan: .init()), pane = rig.pane("p-1")
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        try await sleep(1200)
        pane.phoneTakes([50, 20])
        try await wait("the size of the phone") { rig.slot("p-1").serverViewportSize?.columns == 50 }
        XCTAssertFalse(UserActivity.isRecent)
        let window = try XCTUnwrap(rig.main.window)
        XCTAssertTrue(rig.main.windowShouldZoom(window, toFrame: window.frame))
        try await sleep(800)
        XCTAssertEqual(pane.size, rig.size("p-1"))
    }

    /// Nor does the end of a movement, or a finger that only rests, or a focus that nobody gave.
    func testWhatIsNotOfTheUserTakesNothing() async throws {
        let (pane, a, b) = try await twoMacs(.init())
        try press("z", 6, in: a)
        try await sleep(1200)
        let before = pane.sizes, view = b.slot.terminalView
        let still = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        view.scrollWheel(with: still)
        let rest = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        rest.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
        view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: rest)))
        b.window.makeFirstResponder(nil)
        b.slot.focus(in: b.window)
        for _ in 0 ..< 5 { b.slot.focus(in: b.window); _ = view.becomeFirstResponder() }
        b.slot.sendInput(Data("\u{1B}[I".utf8))
        b.window.setContentSize(NSSize(width: 520, height: 340))
        try await sleep(700)
        XCTAssertEqual(pane.sizes, before)
        XCTAssertNotEqual(b.size, before.last)
    }

    /// Keys at full speed while the size goes from one to the other. All of them arrive, in their order.
    func testNoKeyIsLostWhileTheSizeChanges() async throws {
        let (pane, a, b) = try await twoMacs(.init())
        let letters: [(String, UInt16)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4)]
        var wanted = ""
        for round in 0 ..< 6 {
            for (letter, code) in letters {
                try press(letter, code, in: round % 2 == 0 ? a : b)
                wanted += letter
                try await sleep(8)
            }
            try await sleep(150)
            XCTAssertEqual(pane.size, round % 2 == 0 ? a.size : b.size)
        }
        try await sleep(200)
        XCTAssertEqual(pane.typed.filter { "asdfh".contains($0) }, wanted)
    }
}
