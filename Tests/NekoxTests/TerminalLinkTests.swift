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

    private func move(to x: CGFloat, row: CGFloat, in view: NSView, _ flags: NSEvent.ModifierFlags = []) throws {
        view.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved, location: view.convert(point(x, row, in: view), to: nil), modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: try XCTUnwrap(view.window).windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0
        )))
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
            for row in 0 ..< 3 { try await click(40, row: CGFloat(row), in: pane.slot.terminalView) }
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
