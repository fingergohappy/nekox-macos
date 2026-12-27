import AppKit
@testable import Nekox
import XCTest

@MainActor
final class PaneImagesTests: XCTestCase {
    private actor Server {
        var images: [String: [PaneImage]] = [:]
        var downloads = 0
        func download(_: PaneImage) async -> Data {
            downloads += 1
            try? await Task.sleep(for: .milliseconds(30))
            return Data([1])
        }
        func set(_ list: [PaneImage], for key: String) { images[key] = list }
        func list(_ key: String) throws -> [PaneImage] {
            guard let list = images[key] else { throw URLError(.cannotConnectToHost) }
            return list
        }
    }

    private func image(_ id: String, _ time: Double) -> PaneImage {
        PaneImage(id: id, name: "\(id).png", url: "/v1/media/\(id)", date: Date(timeIntervalSince1970: time))
    }

    private func makeModel(_ server: Server) -> PaneImagesModel {
        let model = PaneImagesModel(startedAt: Date(timeIntervalSince1970: 1000))
        model.connect(to: source(server))
        return model
    }

    private func source(_ server: Server) -> PaneImagesModel.Source {
        .init(
            images: { try await server.list($0) },
            paneKey: { $0 == "unknown" ? nil : "h1:" + $0 },
            data: { await server.download($0) }
        )
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

    func testNewPicturesOpenByThemselvesAndOldOnesDoNot() async {
        let server = Server()
        await server.set([image("old", 1), image("newer", 2)], for: "h1:a")
        await server.set([], for: "h1:b")
        let model = makeModel(server)
        model.focus(paneKey: "h1:a")
        await settle()
        XCTAssertEqual(model.images.map(\.id), ["newer", "old"])
        XCTAssertFalse(model.isOpen)

        model.handle(.sent(sessionID: "a", images: [image("live", 3)]))
        await settle()
        XCTAssertTrue(model.isOpen)
        XCTAssertEqual(model.selected?.id, "live")
        model.toggle()
        XCTAssertFalse(model.isOpen)

        // Elsewhere, so it waits until the user goes there.
        model.handle(.sent(sessionID: "b", images: [image("other", 4)]))
        await settle()
        XCTAssertEqual(model.paneKey, "h1:a")
        XCTAssertFalse(model.isOpen)
        model.focus(paneKey: "h1:b")
        XCTAssertTrue(model.isOpen)
        XCTAssertEqual(model.selected?.id, "other")
        model.focus(paneKey: "h1:a")
        XCTAssertFalse(model.isOpen)
        model.focus(paneKey: "h1:b")
        XCTAssertFalse(model.isOpen, "seen already")

        // The other half of a split is in view as well.
        model.visiblePaneKeys = { ["h1:a", "h1:b"] }
        model.handle(.sent(sessionID: "a", images: [image("half", 5)]))
        await settle()
        XCTAssertTrue(model.isOpen)
        XCTAssertEqual(model.selected?.id, "half")
        model.handle(.sent(sessionID: "unknown", images: [image("lost", 6)]))
        await settle()
        XCTAssertEqual(model.selected?.id, "half")
        model.focus(paneKey: nil)
        XCTAssertFalse(model.isOpen)
        XCTAssertNil(model.selected)
    }

    func testPicturesSentWhileOfflineOpenAfterReconnecting() async {
        let server = Server()
        let model = makeModel(server)
        model.focus(paneKey: "h1:a")
        await settle()
        // The first try failed. The next connection loads what is there, without opening it.
        await server.set([image("1", 1)], for: "h1:a")
        model.handle(.connected)
        await settle()
        XCTAssertEqual(model.images.map(\.id), ["1"])
        XCTAssertFalse(model.isOpen)
        await server.set([image("1", 1), image("2", 2000)], for: "h1:a")
        await server.set([image("3", 3), image("4", 2000)], for: "h1:b")
        model.handle(.connected)
        await settle()
        XCTAssertEqual(model.images.map(\.id), ["2", "1"])
        XCTAssertTrue(model.isOpen)
        // Also in a pane the user has not been to yet.
        model.focus(paneKey: "h1:b")
        await settle()
        XCTAssertEqual(model.selected?.id, "4")
        XCTAssertTrue(model.isOpen)
    }

    func testANewPictureDoesNotReplaceTheOneInFullSize() async {
        let server = Server()
        await server.set([image("1", 1), image("2", 2)], for: "h1:a")
        let model = makeModel(server)
        model.focus(paneKey: "h1:a")
        await settle()
        model.isViewing = true
        model.move(by: 1)
        model.move(by: 1)
        XCTAssertEqual(model.selected?.id, "1")
        model.handle(.sent(sessionID: "a", images: [image("3", 3)]))
        await settle()
        XCTAssertEqual(model.selected?.id, "1")
        XCTAssertEqual(model.images.count, 3)
        model.move(by: -5)
        XCTAssertEqual(model.selected?.id, "3")
        // The focus can move on underneath. The panel follows once the picture is closed.
        model.focus(paneKey: "h1:b")
        XCTAssertEqual(model.paneKey, "h1:a")
        model.isViewing = false
        model.focus(paneKey: "h1:b")
        XCTAssertEqual(model.paneKey, "h1:b")
    }

    func testOnlyPicturesTheAgentSentAreRead() {
        func event(_ origin: String, _ kind: String) -> Data {
            Data("""
            {"seq":1,"ts":"2026-12-25T15:12:28Z","type":"timeline.append","sessionId":"ffl:s","payload":{"notify":false,"item":{"id":"i","type":"assistant",
            "origin":"\(origin)","attachments":[{"id":"ffl:m","kind":"\(kind)","name":"a.png","url":"/v1/media/ffl:m","createdAt":"2026-12-25T15:12:28Z","size":5}]}}}
            """.utf8)
        }
        XCTAssertEqual(AxonTimelineItem.ofEvent(event("axon_send", "image"))?.sentImages ?? [], [
            PaneImage(id: "ffl:m", name: "a.png", url: "/v1/media/ffl:m", date: Date(timeIntervalSince1970: 1_798_211_548)),
        ])
        XCTAssertEqual(AxonTimelineItem.ofEvent(event("axon_send", "file"))?.sentImages ?? [], [])
        XCTAssertEqual(AxonTimelineItem.ofEvent(event("phone", "image"))?.sentImages ?? [], [])
        XCTAssertEqual(AxonTimelineItem.ofEvent(Data("{}".utf8))?.sentImages ?? [], [])
    }

    func testTheButtonReturnsToTheFocusedHalfOfASplit() async {
        let server = Server()
        await server.set([image("a", 1)], for: "h1:a")
        await server.set([image("b", 1)], for: "h1:b")
        let model = makeModel(server)
        var visible: Set<String> = ["h1:a", "h1:b"]
        model.visiblePaneKeys = { visible }
        model.focus(paneKey: "h1:b")
        await settle()
        model.handle(.sent(sessionID: "a", images: [image("new", 2)]))
        await settle()
        model.focus(paneKey: "h1:b")
        XCTAssertEqual(model.selected?.id, "new", "stays while it is open")
        model.toggle()
        XCTAssertEqual(model.selected?.id, "b")

        model.handle(.sent(sessionID: "a", images: [image("newer", 3)]))
        await settle()
        XCTAssertEqual(model.paneKey, "h1:a")
        visible = ["h1:b"]
        model.focus(paneKey: "h1:b")
        XCTAssertEqual(model.paneKey, "h1:b")
        XCTAssertFalse(model.isOpen)
    }

    func testAnotherServerStartsOver() async {
        let server = Server(), other = Server()
        await server.set([image("1", 1)], for: "h1:a")
        await other.set([image("2", 1)], for: "h1:a")
        let model = PaneImagesModel()
        // The window can be there before the connection.
        model.focus(paneKey: "h1:a")
        model.connect(to: source(server))
        await settle()
        XCTAssertEqual(model.images.map(\.id), ["1"])
        model.handle(.sent(sessionID: "a", images: [image("late", 9)]))
        model.connect(to: source(other))
        await settle()
        XCTAssertEqual(model.images.map(\.id), ["2"])
        XCTAssertFalse(model.isOpen)
        model.connect(to: nil)
        XCTAssertTrue(model.images.isEmpty)
    }

    func testViewsShareOneDownload() async throws {
        let server = Server()
        let model = makeModel(server)
        let picture = image("1", 1)
        let first = Task { try await model.data(of: picture) }
        let second = Task { try await model.data(of: picture) }
        _ = try await (first.value, second.value)
        let count = await server.downloads
        XCTAssertEqual(count, 1)
    }

    func testFileNamesAreSafe() {
        let names = ["a b.png": "a b.png", "../../x.png": "x.png", ".hidden": "hidden", "a/b:c\n.png": "abc.png", "..": "image.png", "": "image.png", "图.png": "图.png"]
        for (name, expected) in names {
            XCTAssertEqual(PaneImage(id: "", name: name, url: "", date: .now).fileName, expected, name)
        }
    }

    private func bitmap(_ width: Int, _ height: Int) throws -> NSImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return NSImage(cgImage: try XCTUnwrap(context.makeImage()), size: NSSize(width: width, height: height))
    }

    func testAPictureCanBeMadeLarger() throws {
        let window = NSWindow(contentRect: NSRect(x: -30000, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scale = window.backingScaleFactor
        func pixels(_ width: CGFloat, _ height: CGFloat) throws -> NSImage { try bitmap(Int(width * scale), Int(height * scale)) }
        let view = ImageZoomView(try pixels(1600, 1000))
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(view)
        XCTAssertEqual(view.magnification, 0.5, accuracy: 0.001, "all of it")
        XCTAssertEqual(view.documentVisibleRect.midY, 500, accuracy: 1, "in the middle")
        XCTAssertFalse(view.automaticallyAdjustsContentInsets, "a title bar above it would push the picture down")
        XCTAssertFalse(view.scroll(1), "there is nothing more to see")

        func click(_ x: CGFloat, _ y: CGFloat, movedBy distance: CGFloat = 0) throws {
            let target = try XCTUnwrap(view.hitTest(NSPoint(x: x, y: y)))
            func event(_ type: NSEvent.EventType, _ offset: CGFloat) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x + offset, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            target.mouseDown(with: try event(.leftMouseDown, 0))
            if distance > 0 { target.mouseDragged(with: try event(.leftMouseDragged, distance)) }
            target.mouseUp(with: try event(.leftMouseUp, distance))
        }
        var closed = 0
        view.onClickBeside = { closed += 1 }
        try click(200, 300)
        XCTAssertEqual(view.magnification, 1, accuracy: 0.001, "its real size")
        XCTAssertLessThan(view.documentVisibleRect.midX, 700, "where the click was")
        XCTAssertTrue(view.scroll(1))
        try click(200, 300, movedBy: 40)
        XCTAssertEqual(view.magnification, 1, accuracy: 0.001, "that moved it")
        try click(200, 300, movedBy: 2)
        XCTAssertEqual(view.magnification, 0.5, accuracy: 0.001, "that was a click")
        XCTAssertEqual(closed, 0)
        try click(400, 10)
        XCTAssertEqual(closed, 1, "beside the picture")

        view.zoom(1)
        XCTAssertEqual(view.magnification, 0.625, accuracy: 0.001)
        view.setFrameSize(NSSize(width: 700, height: 600))
        XCTAssertEqual(view.magnification, 0.625, accuracy: 0.001, "the window changes, not what the user chose")
        // Now it fits in a size that is larger than the chosen one, which is no choice any more.
        view.setFrameSize(NSSize(width: 1200, height: 900))
        XCTAssertEqual(view.magnification, 0.75, accuracy: 0.001)
        view.setFrameSize(NSSize(width: 700, height: 600))
        XCTAssertEqual(view.magnification, 700 / 1600, accuracy: 0.001)
        view.zoom(1)
        view.magnification = view.startMagnification
        NotificationCenter.default.post(name: NSScrollView.didEndLiveMagnifyNotification, object: view)
        try click(200, 300)
        XCTAssertEqual(view.magnification, 1, accuracy: 0.001, "a pinch that sprang back leaves it as it was")
        view.zoom(0)
        XCTAssertEqual(view.magnification, 700 / 1600, accuracy: 0.001)
        for _ in 0 ..< 30 { view.zoom(1) }
        XCTAssertEqual(view.magnification, 4, accuracy: 0.001)

        // A long page would be a thin line. It starts at the top, as wide as fits.
        view.show(try pixels(1400, 9000))
        XCTAssertEqual(view.magnification, 0.5, accuracy: 0.001)
        XCTAssertEqual(view.documentVisibleRect.minY, 0, accuracy: 1)
        XCTAssertTrue(view.scroll(1))
        XCTAssertEqual(view.documentVisibleRect.minY, 960, accuracy: 2)
        for _ in 0 ..< 30 { view.zoom(-1) }
        XCTAssertEqual(view.magnification, 600 / 9000, accuracy: 0.001, "and still fits as a whole")
        view.show(try pixels(100, 50))
        XCTAssertEqual(view.magnification, 2, accuracy: 0.001, "a small one does not fill the stage")
    }

    func testAHugePictureIsScaledDown() throws {
        let data = NSMutableData()
        let image = try XCTUnwrap(bitmap(12000, 5000).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let decoded = try XCTUnwrap(PaneImagesModel.decode(data as Data, maxPixels: 16384))
        XCTAssertLessThanOrEqual(decoded.width * decoded.height, 40_100_000)
        XCTAssertGreaterThan(decoded.width, 9000)
    }

    func testViewerKeys() {
        func action(_ code: Int, _ mods: NSEvent.ModifierFlags = [], _ char: String = "") -> FocusAction? {
            FocusRouter.route(
                KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods, charactersIgnoringModifiers: char), zone: .overlay(.imageViewer)
            )
        }
        XCTAssertEqual(action(123), .overlayMoveLeft)
        XCTAssertEqual(action(124), .overlayMoveRight)
        XCTAssertEqual([action(126), action(125)], [.overlayMoveUp, .overlayMoveDown])
        XCTAssertEqual([action(24), action(24, .shift, "+"), action(24, .command, "="), action(27), action(29)], [1, 1, 1, -1, 0].map { .overlayZoomImage($0) })
        XCTAssertEqual(action(8, [.command], "c"), .overlayCopyImage)
        XCTAssertEqual(action(1, [.command], "s"), .overlaySaveImage)
        XCTAssertEqual(action(53), .overlayDismiss)
        XCTAssertEqual(action(49), .overlayDismiss)
        XCTAssertNil(action(1, [], "s"))
    }
}
