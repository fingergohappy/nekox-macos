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
        XCTAssertEqual(AxonTimelineItem.imagesOfEvent(event("axon_send", "image")), [
            PaneImage(id: "ffl:m", name: "a.png", url: "/v1/media/ffl:m", date: Date(timeIntervalSince1970: 1_798_211_548)),
        ])
        XCTAssertEqual(AxonTimelineItem.imagesOfEvent(event("axon_send", "file")), [])
        XCTAssertEqual(AxonTimelineItem.imagesOfEvent(event("phone", "image")), [])
        XCTAssertEqual(AxonTimelineItem.imagesOfEvent(Data("{}".utf8)), [])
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

    func testViewerKeys() {
        func action(_ code: Int, _ mods: NSEvent.ModifierFlags = [], _ char: String = "") -> FocusAction? {
            FocusRouter.route(
                KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods, charactersIgnoringModifiers: char), zone: .overlay(.imageViewer)
            )
        }
        XCTAssertEqual(action(123), .overlayMoveLeft)
        XCTAssertEqual(action(124), .overlayMoveRight)
        XCTAssertEqual(action(8, [.command], "c"), .overlayCopyImage)
        XCTAssertEqual(action(1, [.command], "s"), .overlaySaveImage)
        XCTAssertEqual(action(53), .overlayDismiss)
        XCTAssertEqual(action(49), .overlayDismiss)
        XCTAssertNil(action(1, [], "s"))
    }
}
