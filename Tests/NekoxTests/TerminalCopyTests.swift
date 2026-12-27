import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// What is selected in a terminal is in the clipboard as soon as the mouse button goes up. `OwnPasteboard.m` stands in for the clipboard.
@MainActor
final class TerminalCopyTests: XCTestCase {
    /// The windows of the tests never have the keyboard, so this one says it has.
    private final class Window: NSWindow {
        var isInFront = true
        override var isKeyWindow: Bool { isInFront }
    }

    private final class ShellFactory: TabSurfaceSlotFactory {
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)

        func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle { shell("sleep 30", title: initialTitle) }
        func makeTmuxSlot(item _: AgentItem, deckID _: String) -> any TmuxSlotHandle { fatalError("not in these tests") }

        func shell(_ command: String, title: String = "sh") -> LocalTerminalSlot {
            let script = "printf 'hello wonderful world\\nsecond line\\n'; \(command)"
            return LocalTerminalSlot(controller: controller, launchConfig: .init(executable: "/bin/sh", arguments: ["-c", script]), initialTitle: title)
        }
    }

    private final class Transport: AxonTermTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var sentFrames: [AxonTermFrame] = []
        private var queue: [AxonTermFrame] = []
        private var waiter: CheckedContinuation<AxonTermFrame, Error>?

        var sent: [AxonTermFrame] { lock.withLock { sentFrames } }
        var input: String {
            String(decoding: sent.reduce(into: Data()) { if case let .input(bytes) = $1.payload { $0.append(bytes) } }, as: UTF8.self)
        }

        private func takeWaiter() -> CheckedContinuation<AxonTermFrame, Error>? {
            defer { waiter = nil }
            return waiter
        }

        func enqueue(_ frame: AxonTermFrame) {
            lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                if waiter == nil { queue.append(frame) }
                return takeWaiter()
            }?.resume(returning: frame)
        }

        func connect() async throws {}
        func send(_ frame: AxonTermFrame) async throws { lock.withLock { sentFrames.append(frame) } }
        func close() { lock.withLock { takeWaiter() }?.resume(throwing: AxonQuicError.streamClosed) }
        func receive() async throws -> AxonTermFrame {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { () -> AxonTermFrame? in
                    if queue.isEmpty { waiter = continuation }
                    return queue.isEmpty ? nil : queue.removeFirst()
                }.map { continuation.resume(returning: $0) }
            }
        }
    }

    private struct Pane {
        let slot: AxonTerminalSlot
        let transport: Transport
        let window: Window
        let stream: UInt32

        @MainActor func output(_ text: String) {
            transport.enqueue(AxonTermFrame(streamID: stream, payload: .output(Data(text.utf8))))
        }
    }

    private var copied: String? { NSPasteboard.general.string(forType: .string) }

    override func setUp() async throws {
        NSPasteboard.general.clearContents()
        XCTAssertNotEqual(NSPasteboard.general.name, .general)
        // The windows of the tests are not in front, so the click that would bring them there has to count.
        let yes: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
        class_addMethod(AppTerminalView.self, #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(yes), "c@:@")
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0 ..< 400 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out: \(what)")
    }

    private func show(_ view: NSView) -> Window {
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.close()
        }
        return window
    }

    /// Goes the way of a real event: through the monitors of the app and through the window.
    private func send(_ type: NSEvent.EventType, _ x: CGFloat, row: CGFloat, in view: NSView, clicks: Int = 1) throws {
        let window = try XCTUnwrap(view.window)
        NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: view.convert(NSPoint(x: x, y: view.bounds.height - 26.5 - row * 19), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        )), atStart: false)
        let event = NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: type), until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
        NSApp.sendEvent(try XCTUnwrap(event))
    }

    /// From the first column of the first row. Returns once the text had the time to arrive.
    private func drag(to end: (x: CGFloat, row: CGFloat) = (110, 0), in view: NSView) async throws {
        try send(.leftMouseDown, 17, row: 0, in: view)
        for part in stride(from: 0.2, through: 1, by: 0.2) {
            try await Task.sleep(for: .milliseconds(12))
            try send(.leftMouseDragged, 17 + (end.x - 17) * part, row: (end.row * part).rounded(), in: view)
        }
        XCTAssertNil(copied, "not before the button goes up")
        try send(.leftMouseUp, end.x, row: end.row, in: view)
        try await Task.sleep(for: .milliseconds(100))
    }

    private func makePane(_ screen: String) async throws -> Pane {
        let transport = Transport()
        let item = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(
                hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "main", windowIndex: 0, windowName: "win", paneIndex: 0,
                cwd: "/tmp", backendKind: .native, windowID: "w-1"
            ),
            provider: .shell, state: .idle, displayName: "p-1"
        )
        let slot = AxonTerminalSlot(
            target: item, controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"), transportFactory: { _ in transport }
        )
        let window = show(try XCTUnwrap(slot.nsView))
        addTeardownBlock { @MainActor in slot.terminate() }
        slot.setVisible(true)
        try slot.start()
        var stream: UInt32 = 0
        try await wait("subscribe") {
            stream = transport.sent.first { if case .subscribe = $0.payload { true } else { false } }?.streamID ?? 0
            return stream != 0
        }
        transport.enqueue(AxonTermFrame(streamID: stream, payload: .streamState(
            AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: true, leaseGen: 1)
        )))
        try await wait("lease") { slot.leaseMachine.canSendInteractive }
        try await Task.sleep(for: .milliseconds(200))
        // History, the other screen, then this one, like Axon sends it.
        let snapshot = "\u{1B}[?2026h\u{1B}[?1049l\u{1B}[?6l\u{1B}[r\u{1B}[?7h\u{1B}[?9;1000;1002;1003;1005;1006l\u{1B}[3J\u{1B}[m\u{1B}[H\u{1B}[J"
            + (0 ..< 40).map { "old line \($0)\r\n" }.joined() + String(repeating: "\n", count: slot.lastViewportSize.rows - 1)
            + "\u{1B}[?47h\u{1B}[m\u{1B}[H\u{1B}[J\u{1B}[?47l\u{1B}[m\u{1B}[H\u{1B}[J" + screen + "\u{1B}[?2026l"
        transport.enqueue(AxonTermFrame(streamID: stream, payload: .hydrateSnapshot(
            cursorX: 0, cursorY: 2, cols: UInt16(slot.lastViewportSize.columns), rows: UInt16(slot.lastViewportSize.rows), rawBytes: Data(snapshot.utf8)
        )))
        slot.focus(in: window)
        try await Task.sleep(for: .milliseconds(300))
        return Pane(slot: slot, transport: transport, window: window, stream: stream)
    }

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
        try await wait("word") { copied != nil }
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
        try await wait("clipboard") { copied == "hello" }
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
