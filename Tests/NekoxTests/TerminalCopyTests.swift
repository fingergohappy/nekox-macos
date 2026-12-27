import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// What is selected in a terminal is in the clipboard as soon as the mouse button goes up.
final class TerminalCopyTests: TerminalMouseTestCase {
    func testAShellCopiesWhatIsSelected() async throws {
        let factory = ShellFactory()
        // The second one writes all the time, on the row below.
        for command in ["sleep 30", "while :; do printf '\\rtick'; sleep 0.02; done"] {
            NSPasteboard.general.clearContents()
            let slot = factory.shell(command)
            let window = show(slot.terminalView)
            try slot.start()
            slot.setVisible(true)
            slot.focus(in: window)
            try await Task.sleep(for: .milliseconds(600))
            try await drag(in: slot.terminalView)
            XCTAssertEqual(copied?.hasPrefix("hello wond"), true, "\(copied ?? "nothing") with \(command)")
            NSPasteboard.general.clearContents()
            try await drag(to: (60, 1), in: slot.terminalView)
            XCTAssertEqual(copied?.hasPrefix("hello wonderful world\nsecon"), true, "\(copied ?? "nothing") with \(command)")
            slot.terminate()
        }
    }

    func testAShellInAxonCopiesWhatIsSelected() async throws {
        let pane = try await makePane("hello wonderful world\r\n$ \u{1B}[?2004h")
        try await drag(in: pane.slot.terminalView)
        XCTAssertEqual(copied?.hasPrefix("hello wond"), true, copied ?? "nothing")
        XCTAssertEqual(pane.transport.input, "")
    }

    /// The click also takes the size of the pane back from another device, and a snapshot with other text follows.
    func testThePaneGetsItsSizeBackAfterTheSelection() async throws {
        let pane = try await makePane("hello wonderful world\r\n")
        let view = pane.slot.terminalView
        pane.snapshot("hello wonderful world\r\n", columns: 50)
        try await wait("other size") { pane.slot.serverViewportSize?.columns == 50 }
        try await Task.sleep(for: .milliseconds(200))
        pane.window.makeFirstResponder(nil)
        var resizes: Int { pane.transport.sent.count { if case .resize = $0.payload { true } else { false } } }
        let before = resizes
        try send(.leftMouseDown, 17, row: 0, in: view)
        for x in stride(from: CGFloat(30), through: 110, by: 20) { try send(.leftMouseDragged, x, row: 0, in: view) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(resizes, before)
        try send(.leftMouseUp, 110, row: 0, in: view)
        try await wait("size") { resizes > before }
        XCTAssertEqual(copied?.hasPrefix("hello wond"), true, copied ?? "nothing")
    }

    func testColoursWideCharactersAndLinksAreCopiedAsText() async throws {
        let pane = try await makePane(
            "\u{1B}[1;32m➜\u{1B}[0m ~ \u{1B}[34m中文目录\u{1B}[0m 🎉 \u{1B}]8;;https://example.com\u{1B}\\link\u{1B}]8;;\u{1B}\\\r\nword1 word2\r\n第三行 end\r\n"
        )
        try await drag(to: (200, 2), in: pane.slot.terminalView)
        XCTAssertEqual(copied, "➜ ~ 中文目录 🎉 link\nword1 word2\n第三行 end")
        NSPasteboard.general.clearContents()
        // A word by double click.
        for clicks in 1 ... 2 {
            try send(.leftMouseDown, 24, row: 1, in: pane.slot.terminalView, clicks: clicks)
            try send(.leftMouseUp, 24, row: 1, in: pane.slot.terminalView, clicks: clicks)
        }
        try await wait("word") { self.copied != nil }
        XCTAssertEqual(copied, "word1")
    }

    func testTheMainWindowAndTheQuickTerminalCopyWhatIsSelected() async throws {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil), slotFactoryOverride: ShellFactory())
        defer { main.shutdown() }
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 700), display: true)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        main.openNewTab()
        try await Task.sleep(for: .milliseconds(900))
        let slot = try XCTUnwrap(main.tabPool.activeTab.flatMap { main.tabPool.activeSlot(for: $0) } as? LocalTerminalSlot)
        // The click also brings the focus from the sidebar to the terminal.
        main.focusSidebar()
        try await Task.sleep(for: .milliseconds(100))
        try await drag(in: slot.terminalView)
        XCTAssertEqual(copied?.hasPrefix("hello wond"), true, copied ?? "nothing")

        NSPasteboard.general.clearContents()
        let factory = ShellFactory()
        let quick = QuickTerminalController(theme: ThemeRegistry(), shortcuts: .empty) { _ in factory.shell("sleep 30") }
        quick.panel.takesKeyboard = false
        quick.place = { (NSRect(x: 0, y: 0, width: 1000, height: 800), NSRect(x: 0, y: 60, width: 1000, height: 715)) }
        defer { quick.shutdown() }
        quick.show()
        try await Task.sleep(for: .milliseconds(900))
        try await drag(in: try XCTUnwrap(quick.slot as? LocalTerminalSlot).terminalView)
        XCTAssertEqual(copied?.hasPrefix("hello wond"), true, copied ?? "nothing")
    }

    func testAnAgentThatTakesTheMouseGetsAllOfTheDragAndCopiesItself() async throws {
        let pane = try await makePane("hello wonderful world\r\n\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h")
        try await drag(in: pane.slot.terminalView)
        XCTAssertNil(copied, "the agent does it")
        let input = pane.transport.input
        XCTAssertTrue(input.hasPrefix("\u{1B}[<0;1;1M"), input.debugDescription)
        XCTAssertTrue(input.contains("\u{1B}[<32;"), input.debugDescription)
        XCTAssertTrue(input.hasSuffix(";1m"), input.debugDescription)
        pane.output("\u{1B}]52;c;aGVsbG8=\u{07}")
        try await wait("clipboard") { self.copied == "hello" }
    }

    func testOnlyThePaneTheUserIsInSetsTheClipboard() async throws {
        let pane = try await makePane("hello\r\n")
        func write(_ text: String) async throws -> String? {
            NSPasteboard.general.clearContents()
            pane.output("\u{1B}]52;c;\(Data(text.utf8).base64EncodedString())\u{07}")
            try await Task.sleep(for: .milliseconds(200))
            return copied
        }
        var text = try await write("one")
        XCTAssertEqual(text, "one")
        // The user is in another app or window.
        pane.window.isInFront = false
        text = try await write("two")
        XCTAssertNil(text)
        // In the sidebar or in another pane.
        pane.window.isInFront = true
        pane.window.makeFirstResponder(nil)
        text = try await write("three")
        XCTAssertNil(text)
        pane.slot.focus(in: pane.window)
        text = try await write("four")
        XCTAssertEqual(text, "four")
        // No program reads it, not even there.
        pane.output("\u{1B}]52;c;?\u{07}\u{1B}[c")
        try await wait("answer") { pane.transport.input.contains("\u{1B}[?") }
        XCTAssertFalse(pane.transport.input.contains(Data("four".utf8).base64EncodedString()))
    }
}
