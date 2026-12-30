import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// Terminals to use a mouse in. `OwnPasteboard.m` stands in for the clipboard.
@MainActor
class TerminalMouseTestCase: XCTestCase {
    /// The windows of the tests never have the keyboard, so this one says it has.
    final class Window: NSWindow {
        var isInFront = true
        override var isKeyWindow: Bool { isInFront }
    }

    final class ShellFactory: TabSurfaceSlotFactory {
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)

        func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle { shell("sleep 30", title: initialTitle) }
        func makeTmuxSlot(item _: AgentItem, deckID _: String) -> any TmuxSlotHandle { fatalError("not in these tests") }

        func shell(_ command: String, title: String = "sh") -> LocalTerminalSlot {
            let script = "printf 'hello wonderful world\\nsecond line\\n'; \(command)"
            return LocalTerminalSlot(controller: controller, launchConfig: .init(executable: "/bin/sh", arguments: ["-c", script]), initialTitle: title, isNewShell: true)
        }
    }

    final class Transport: AxonTermTransport, @unchecked Sendable {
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

    struct Pane {
        let slot: AxonTerminalSlot
        let transport: Transport
        let window: Window
        let stream: UInt32

        /// History, the other screen, then this one, like Axon sends it. Without a size it is the one of the window.
        @MainActor func snapshot(_ screen: String, columns: Int? = nil) {
            let size = slot.lastViewportSize
            let bytes = "\u{1B}[?2026h\u{1B}[?1049l\u{1B}[?6l\u{1B}[r\u{1B}[?7h\u{1B}[?9;1000;1002;1003;1005;1006l\u{1B}[3J\u{1B}[m\u{1B}[H\u{1B}[J"
                + (0 ..< 40).map { "old line \($0)\r\n" }.joined() + String(repeating: "\n", count: size.rows - 1)
                + "\u{1B}[?47h\u{1B}[m\u{1B}[H\u{1B}[J\u{1B}[?47l\u{1B}[m\u{1B}[H\u{1B}[J" + screen + "\u{1B}[?2026l"
            transport.enqueue(AxonTermFrame(streamID: stream, payload: .hydrateSnapshot(
                cursorX: 0, cursorY: 2, cols: UInt16(columns ?? size.columns), rows: UInt16(size.rows), rawBytes: Data(bytes.utf8)
            )))
        }

        var resizes: Int { transport.sent.count { if case .resize = $0.payload { true } else { false } } }

        @MainActor func output(_ text: String) {
            transport.enqueue(AxonTermFrame(streamID: stream, payload: .output(Data(text.utf8))))
        }
    }

    /// Instead of the real mouse, which somebody may be using.
    var buttons = 0
    var mouse = NSPoint.zero

    var copied: String? { NSPasteboard.general.string(forType: .string) }

    override func setUp() async throws {
        NSPasteboard.general.clearContents()
        XCTAssertNotEqual(NSPasteboard.general.name, .general)
        let (pressed, location) = (LinkTerminalView.pressedMouseButtons, LinkTerminalView.mouseLocation)
        LinkTerminalView.pressedMouseButtons = { [unowned self] in buttons }
        LinkTerminalView.mouseLocation = { [unowned self] _ in mouse }
        addTeardownBlock { @MainActor in
            LinkTerminalView.pressedMouseButtons = pressed
            LinkTerminalView.mouseLocation = location
        }
        // The windows of the tests are not in front, so the click that would bring them there has to count.
        let yes: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
        class_addMethod(AppTerminalView.self, #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(yes), "c@:@")
    }

    /// What the terminal shows, as it is in the window. Nil as long as it has drawn nothing.
    func picture(of view: NSView) -> CGImage? {
        func surface(in layer: CALayer) -> IOSurface? {
            if let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() { return (contents as! IOSurface) }
            return layer.sublayers?.lazy.compactMap(surface).first
        }
        guard let surface = view.layer.flatMap(surface) else { return nil }
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let bytes = Data(bytes: surface.baseAddress, count: surface.bytesPerRow * surface.height)
        return CGDataProvider(data: bytes as CFData).flatMap {
            CGImage(
                width: surface.width, height: surface.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: surface.bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        }
    }

    func pixels(of view: NSView) -> Data? { picture(of: view)?.dataProvider?.data as Data? }

    func wait(_ what: String, until done: @escaping () -> Bool) async throws {
        for _ in 0 ..< 400 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out: \(what)")
    }

    func show(_ view: NSView, isInFront: Bool = true) -> Window {
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isInFront = isInFront
        window.contentView = view
        window.orderFront(nil)
        addTeardownBlock { @MainActor in
            window.contentView = nil
            window.close()
        }
        return window
    }

    /// The middle of a row of 19 points. The room left over in the window goes to both sides of the rows.
    func point(_ x: CGFloat, _ row: CGFloat, in view: NSView) -> NSPoint { NSPoint(x: x, y: view.bounds.height - 26.5 - row * 19) }

    /// Goes the way of a real event: through the monitors of the app and through the window.
    func send(_ type: NSEvent.EventType, _ x: CGFloat, row: CGFloat, in view: NSView, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) throws {
        let window = try XCTUnwrap(view.window)
        mouse = view.convert(point(x, row, in: view), to: nil)
        buttons = type == .leftMouseUp ? 0 : 1
        NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: mouse, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        )), atStart: false)
        let event = NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: type), until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
        NSApp.sendEvent(try XCTUnwrap(event))
    }

    func move(to x: CGFloat, row: CGFloat, in view: NSView, _ flags: NSEvent.ModifierFlags = []) throws {
        mouse = view.convert(point(x, row, in: view), to: nil)
        view.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved, location: mouse, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: try XCTUnwrap(view.window).windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        )))
    }

    /// From the first column of the first row. Returns once the text had the time to arrive.
    func drag(to end: (x: CGFloat, row: CGFloat) = (110, 0), in view: NSView, _ flags: NSEvent.ModifierFlags = []) async throws {
        try send(.leftMouseDown, 17, row: 0, in: view, flags)
        for part in stride(from: 0.2, through: 1, by: 0.2) {
            try await Task.sleep(for: .milliseconds(12))
            try send(.leftMouseDragged, 17 + (end.x - 17) * part, row: (end.row * part).rounded(), in: view, flags)
        }
        XCTAssertNil(copied, "not before the button goes up")
        try send(.leftMouseUp, end.x, row: end.row, in: view, flags)
        try await Task.sleep(for: .milliseconds(100))
    }

    func makePane(_ screen: String) async throws -> Pane {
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
        let pane = Pane(slot: slot, transport: transport, window: window, stream: stream)
        pane.snapshot(screen)
        slot.focus(in: window)
        try await Task.sleep(for: .milliseconds(300))
        return pane
    }
}
