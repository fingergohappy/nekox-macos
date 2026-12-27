import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// ⌘-click opens a link on this Mac, whoever has the mouse.
final class TerminalLinkTests: TerminalMouseTestCase {
    private static let mouse = ["", "\u{1B}[?1000h", "\u{1B}[?1002h", "\u{1B}[?1003h", "\u{1B}[?1002h\u{1B}[>1s"].map { $0 + "\u{1B}[?1006h" }
    private var opened: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        let open = NekoxURLOpener.open
        NekoxURLOpener.open = { [unowned self] in opened.append($0.absoluteString) }
        addTeardownBlock { @MainActor in NekoxURLOpener.open = open }
    }

    private func holdCommand(_ isHeld: Bool, in view: NSView) throws {
        view.flagsChanged(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: isHeld ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: try XCTUnwrap(view.window).windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0x37
        )))
    }

    private func click(_ x: CGFloat, row: CGFloat, in view: NSView, _ flags: NSEvent.ModifierFlags = .command) async throws {
        try send(.leftMouseDown, x, row: row, in: view, flags)
        try send(.leftMouseUp, x, row: row, in: view, flags)
        try await Task.sleep(for: .milliseconds(80))
    }

    private static let links = "\u{1B}]8;;https://example.com/osc8\u{1B}\\some words\u{1B}]8;;\u{1B}\\\r\nhttps://example.com/plain\r\nnothing here\r\n"

    func testALinkOpensHereAndTheProgramHearsNothing() async throws {
        for mode in Self.mouse {
            let pane = try await makePane(Self.links + mode)
            let view = pane.slot.terminalView
            var hovered: String?
            pane.slot.onHoverLinkChange = { hovered = $0 }
            for (row, link) in ["https://example.com/osc8", "https://example.com/plain"].enumerated() {
                opened = []
                try move(to: 40, row: CGFloat(row), in: view)
                XCTAssertNil(hovered, mode.debugDescription)
                try holdCommand(true, in: view)
                XCTAssertEqual(hovered, link, mode.debugDescription)
                try await click(44, row: CGFloat(row), in: view)
                XCTAssertEqual(opened, [link], mode.debugDescription)
                try holdCommand(false, in: view)
                XCTAssertNil(hovered, mode.debugDescription)
                // The mouse comes in with the key held.
                try move(to: 40, row: 2, in: view, .command)
                XCTAssertNil(hovered, mode.debugDescription)
                try move(to: 40, row: CGFloat(row), in: view, .command)
                XCTAssertEqual(hovered, link, mode.debugDescription)
                try move(to: 40, row: 2, in: view)
            }
            // Only moves, and only for a program that wants them all.
            XCTAssertFalse(pane.transport.input.contains("m"), pane.transport.input.debugDescription)
            // And without the Shift that Ghostty is told of.
            XCTAssertFalse(pane.transport.input.contains("[<39;"), pane.transport.input.debugDescription)
            if !mode.contains("1003") { XCTAssertEqual(pane.transport.input, "", mode.debugDescription) }
        }
    }

    /// The terminal did not have the keyboard, so it does not know that ⌘ is held.
    func testALinkUnderAMouseThatDoesNotMove() async throws {
        for mode in Self.mouse {
            opened = []
            let pane = try await makePane(Self.links + mode)
            pane.window.makeFirstResponder(nil)
            try move(to: 40, row: 1, in: pane.slot.terminalView)
            try await click(40, row: 1, in: pane.slot.terminalView)
            XCTAssertEqual(opened, ["https://example.com/plain"], mode.debugDescription)
        }
    }

    func testOtherClicksAreForTheProgram() async throws {
        let screen = Self.links + "\u{1B}]8;;file:///etc/hosts\u{1B}\\some file\u{1B}]8;;\u{1B}\\\r\n\u{1B}[?1002h\u{1B}[?1006h"
        for (row, flags) in [(2, NSEvent.ModifierFlags.command), (3, .command), (0, []), (1, [.command, .option])] {
            let pane = try await makePane(screen)
            try move(to: 40, row: CGFloat(row), in: pane.slot.terminalView, flags)
            try await click(40, row: CGFloat(row), in: pane.slot.terminalView, flags)
            let input = pane.transport.input
            XCTAssertEqual(input.filter { $0 == "M" }.count, 1, "row \(row) \(input.debugDescription)")
            XCTAssertEqual(input.filter { $0 == "m" }.count, 1, "row \(row) \(input.debugDescription)")
        }
        XCTAssertEqual(opened, [])
    }

    func testDocumentsOpenOnceAndNotInTheBrowser() async throws {
        for mode in Self.mouse {
            let pane = try await makePane("README.md\r\ndocs/notes.md\r\nhttps://example.com/README.md\r\n" + mode)
            var documents: [String] = []
            pane.slot.onOpenDocument = { documents.append($0) }
            opened = []
            // Only the release opens it, and only where the mouse went down.
            for row in 0 ..< 3 {
                try send(.leftMouseDown, 40, row: CGFloat(row), in: pane.slot.terminalView, .command)
                try send(.leftMouseDragged, 140, row: CGFloat(row), in: pane.slot.terminalView, .command)
                try send(.leftMouseUp, 140, row: CGFloat(row), in: pane.slot.terminalView, .command)
            }
            XCTAssertEqual(documents, [], mode.debugDescription)
            for row in 0 ..< 3 { try await click(40, row: CGFloat(row), in: pane.slot.terminalView) }
            XCTAssertFalse(pane.transport.input.contains("[<0;"), pane.transport.input.debugDescription)
            XCTAssertEqual(documents, ["README.md", "docs/notes.md"], mode.debugDescription)
            XCTAssertEqual(opened, ["https://example.com/README.md"], mode.debugDescription)
        }
    }

    func testADragOrASecondClickOpensNothingMore() async throws {
        for mode in Self.mouse {
            opened = []
            let pane = try await makePane(Self.links + mode)
            let view = pane.slot.terminalView
            // What was selected before stays out of it.
            try await drag(to: (110, 2), in: view, .shift)
            NSPasteboard.general.clearContents()
            try send(.leftMouseDown, 40, row: 1, in: view, .command)
            try send(.leftMouseDragged, 120, row: 1, in: view, .command)
            try send(.leftMouseUp, 120, row: 1, in: view, .command)
            XCTAssertEqual(opened, [], mode.debugDescription)
            for clicks in 1 ... 2 {
                try send(.leftMouseDown, 40, row: 1, in: view, clicks: clicks, .command)
                try send(.leftMouseUp, 40, row: 1, in: view, clicks: clicks, .command)
            }
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(opened, ["https://example.com/plain"], mode.debugDescription)
            XCTAssertNil(copied, mode.debugDescription)
            XCTAssertEqual(pane.transport.input.filter { $0 == "m" }.count, 0, mode.debugDescription)
        }
    }

    /// ⌘Tab with the button down, for one: the release goes elsewhere.
    func testAReleaseThatNeverComes() async throws {
        for mode in ["", "\u{1B}[?1002h\u{1B}[?1006h"] {
            let pane = try await makePane(Self.links + mode)
            let view = pane.slot.terminalView
            pane.snapshot(Self.links + mode, columns: 50)
            try await wait("other size") { pane.slot.serverViewportSize?.columns == 50 }
            try send(.leftMouseDown, 40, row: 2, in: view)
            try send(.leftMouseDragged, 80, row: 2, in: view)
            let before = pane.resizes
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: pane.window)
            // The program is not left with half a click, and the pane gets its size back.
            try await wait("size") { pane.resizes > before }
            try await wait("release") { pane.transport.input.filter { $0 == "m" }.count == (mode.isEmpty ? 0 : 1) }
            buttons = 0

            // Should the release come after all, it is not for anybody.
            opened = []
            let input = pane.transport.input
            try send(.leftMouseDown, 40, row: 1, in: view, .command)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: pane.window)
            try send(.leftMouseUp, 40, row: 1, in: view, .command)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(opened, [])
            XCTAssertEqual(pane.transport.input, input)

            // Nothing tells of it but the mouse, which moves without a button.
            try send(.leftMouseDown, 40, row: 2, in: view)
            buttons = 0
            try move(to: 60, row: 2, in: view)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(pane.transport.input.filter { $0 == "m" }.count, mode.isEmpty ? 0 : 2, pane.transport.input.debugDescription)
        }
    }

    func testLettingGoOfCommandFirstOpensNothing() async throws {
        for mode in Self.mouse {
            let pane = try await makePane(Self.links + mode)
            let view = pane.slot.terminalView
            try send(.leftMouseDown, 40, row: 1, in: view, .command)
            try holdCommand(false, in: view)
            try send(.leftMouseUp, 40, row: 1, in: view)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(opened, [], mode.debugDescription)
            XCTAssertFalse(pane.transport.input.contains("[<0;"), pane.transport.input.debugDescription)
        }
    }

    func testTheProgramDoesNotGetTheShiftThatFindsLinks() async throws {
        let pane = try await makePane(Self.links + "\u{1B}[?1002h\u{1B}[?1006h")
        let view = pane.slot.terminalView
        var hovered: String?
        pane.slot.onHoverLinkChange = { hovered = $0 }
        try move(to: 40, row: 1, in: view)
        try holdCommand(true, in: view)
        XCTAssertNotNil(hovered)
        let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        scroll.flags = .maskCommand
        // Without a window its place is the one on the screen.
        scroll.location = CGPoint(x: mouse.x, y: try XCTUnwrap(NSScreen.screens.first).frame.height - mouse.y)
        view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scroll)))
        try await wait("scroll") { pane.transport.input.contains("[<64;") || pane.transport.input.contains("[<68;") }
        XCTAssertFalse(pane.transport.input.contains("[<68;"), pane.transport.input.debugDescription)

        // ⌘ went up while the terminal did not have the keyboard, and the mouse stayed where it was.
        for type in [NSEvent.EventType.rightMouseDown, .leftMouseDown] {
            try move(to: 60, row: 2, in: view)
            try move(to: 40, row: 1, in: view, .command)
            XCTAssertNotNil(hovered)
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: mouse, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: pane.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            buttons = 1
            if type == .rightMouseDown { view.rightMouseDown(with: event) } else { view.mouseDown(with: event) }
            XCTAssertNil(hovered, "\(type.rawValue)")
            buttons = 0
        }
    }

    func testNoLinkBelowSomethingElse() async throws {
        let pane = try await makePane(Self.links + "\u{1B}[?1002h\u{1B}[?1006h")
        var hovered: String?
        pane.slot.onHoverLinkChange = { hovered = $0 }
        try move(to: 40, row: 1, in: pane.slot.terminalView)
        let card = NSView(frame: pane.window.contentView?.bounds ?? .zero)
        pane.window.contentView?.addSubview(card)
        try holdCommand(true, in: pane.slot.terminalView)
        XCTAssertNil(hovered)
        try holdCommand(false, in: pane.slot.terminalView)
        card.removeFromSuperview()
        try holdCommand(true, in: pane.slot.terminalView)
        XCTAssertNotNil(hovered)
    }

    func testTmuxPanesUseTheSameTerminal() {
        let item = AgentItem(
            key: "h:%1", pane: PaneInfo(hostID: "h", hostLabel: "h", paneID: "%1", session: "main", windowIndex: 0, windowName: "win", paneIndex: 0, cwd: "/tmp"),
            provider: .shell, state: .idle, displayName: "sh"
        )
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        for slot in [TmuxTerminalSlot(target: item, controller: controller), TmuxCCSlot(target: item, controller: controller, sessionManager: TmuxCCSessionManager())] as [any TmuxSlotHandle & TerminalLinkDelegate] {
            XCTAssertTrue(slot.terminalView is LinkTerminalView)
            XCTAssertNotNil(slot.linkAction(for: "https://example.com"))
            XCTAssertNil(slot.linkAction(for: "file:///etc/hosts"))
        }
    }

    func testAShellOnThisMac() async throws {
        let factory = ShellFactory()
        for mode in ["", "\\033[?1002h\\033[?1006h"] {
            opened = []
            let slot = factory.shell("printf '\(mode)https://example.com/shell\\n'; sleep 30")
            let window = show(slot.terminalView)
            try slot.start()
            slot.setVisible(true)
            slot.focus(in: window)
            try await Task.sleep(for: .milliseconds(600))
            try await click(40, row: 2, in: slot.terminalView)
            XCTAssertEqual(opened, ["https://example.com/shell"], mode)
            slot.terminate()
        }
    }
}
