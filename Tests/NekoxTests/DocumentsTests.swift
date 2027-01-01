import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

@MainActor
final class DocumentsTests: XCTestCase {
    // MARK: Paths

    func testThePathInALink() {
        let cases: [(String, String?)] = [
            ("docs/plan.md", "docs/plan.md"),
            ("/a/b/README.MD", "/a/b/README.MD"),
            ("~/notes/x.markdown", "~/notes/x.markdown"),
            ("./a.md:12:3", "./a.md"),
            ("docs/a.md:12", "docs/a.md"),
            ("README.md:12", "README.md"),
            ("docs/a.md is ready", "docs/a.md"),
            ("docs/a.md。", "docs/a.md"),
            ("docs/设计 文档.md", "docs/设计 文档.md"),
            ("docs/a.md.bak/b.md", "docs/a.md"),
            ("docs/x.mdx", nil),
            ("docs/a.md-old", nil),
            ("docs/.md", nil),
            ("src/main.rs", nil),
            ("https://example.com/a.md", nil),
            ("ftp://example.com/a.md", nil),
            ("javascript:a.md", nil),
            ("file:///tmp/a%20b.md", "/tmp/a b.md"),
            ("file://host/tmp/a.md", "/tmp/a.md"),
        ]
        for (link, path) in cases { XCTAssertEqual(DocumentPath.markdown(inLink: link), path, link) }
    }

    func testANameUnderTheMouse() {
        func path(_ text: String, columns: Int, row: Int = 0, _ column: Int) -> String? {
            DocumentPath.markdown(in: CopyScreenParser.rows(ansi: text, columns: columns), row: row, column: column)
        }
        let line = "see README.md, and (NOTES.md:4) or main.rs"
        XCTAssertEqual(path(line, columns: 80, 4), "README.md")
        XCTAssertEqual(path(line, columns: 80, 12), "README.md")
        XCTAssertNil(path(line, columns: 80, 1))
        XCTAssertNil(path(line, columns: 80, 13))
        XCTAssertEqual(path(line, columns: 80, 21), "NOTES.md")
        XCTAssertNil(path(line, columns: 80, 38))
        XCTAssertNil(path(line, columns: 80, 70))
        XCTAssertNil(path(line, columns: 80, row: 3, 4))
        XCTAssertNil(path("README.md", columns: 80, -1))
        XCTAssertNil(path("s3://bucket/a.md 见https://x.org/b.md", columns: 80, 8))
        XCTAssertNil(path("s3://bucket/a.md 见https://x.org/b.md", columns: 80, 30))
        // Double-width characters take two columns, and a long name goes on in the next row.
        XCTAssertEqual(path("写好了 设计.md", columns: 80, 8), "设计.md")
        XCTAssertEqual(path("0123456789\nabcdef.md x", columns: 10, row: 1, 2), "0123456789abcdef.md")
        XCTAssertEqual(path("0123456789\nabcdef.md x", columns: 10, row: 0, 2), "0123456789abcdef.md")
    }

    func testResolvingAPath() {
        XCTAssertEqual(DocumentPath.resolve("a.md", in: "/w/p"), "/w/p/a.md")
        XCTAssertEqual(DocumentPath.resolve("./x/../a.md", in: "/w/p/"), "/w/p/a.md")
        XCTAssertEqual(DocumentPath.resolve("../../../../a.md", in: "/w/p"), "/a.md")
        XCTAssertEqual(DocumentPath.resolve("/a.md", in: ""), "/a.md")
        XCTAssertEqual(DocumentPath.resolve("~/a.md", in: "/w"), "~/a.md")
        XCTAssertNil(DocumentPath.resolve("a.md", in: ""))
        XCTAssertEqual(DocumentPath.candidates(for: "见docs/a.md", in: "/w"), ["/w/见docs/a.md", "/w/docs/a.md"])
        XCTAssertEqual(DocumentPath.candidates(for: "docs/a.md", in: "/w"), ["/w/docs/a.md"])
    }

    func testWhereALinkInADocumentLeads() {
        let document = DocumentLocation.file(hostID: "h", path: "/w/docs/a.md")
        func target(_ link: String) -> DocumentPath.Target { DocumentPath.target(of: link, in: document) }
        XCTAssertEqual(target("b.md"), .document(.file(hostID: "h", path: "/w/docs/b.md"), anchor: nil))
        XCTAssertEqual(target("../%E8%AE%BE%E8%AE%A1.md#%E4%B8%80"), .document(.file(hostID: "h", path: "/w/设计.md"), anchor: "一"))
        XCTAssertEqual(target("https://example.com/b.md"), .web("https://example.com/b.md"))
        XCTAssertEqual(target("mailto:a@example.com"), .web("mailto:a@example.com"))
        for link in ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:", "//host/a.md", "b.txt", "run.command", "nekox-doc://app/a.md", ""] {
            XCTAssertEqual(target(link), .nothing, link)
        }
        XCTAssertEqual(DocumentPath.target(of: "b.md", in: .copy(url: "/v1/media/x", name: "a.md")), .nothing)
    }

    // MARK: What agents send

    func testTheDocumentsOfAnEvent() {
        func documents(origin: String = "axon_send", kind: String = "file", name: String = "a.md", source: String = "") -> [SentDocument] {
            AxonTimelineItem.ofEvent(Data("""
            {"payload":{"item":{"id":"i","origin":"\(origin)","attachments":[
            {"id":"h:m","kind":"\(kind)","name":"\(name)","url":"/v1/media/h:m","createdAt":"2026-12-25T15:12:28Z","size":5\(source)}]}}}
            """.utf8))?.sentDocuments ?? []
        }
        let date = Date(timeIntervalSince1970: 1_798_211_548)
        XCTAssertEqual(documents(), [SentDocument(id: "h:m", name: "a.md", url: "/v1/media/h:m", date: date)])
        XCTAssertEqual(documents()[0].location, .copy(url: "/v1/media/h:m", name: "a.md"))
        let withSource = documents(source: #","source":{"hostId":"h","path":"/w/a.md"}"#)
        XCTAssertEqual(withSource.first?.location, .file(hostID: "h", path: "/w/a.md"))
        XCTAssertEqual(documents(origin: "phone"), [])
        XCTAssertEqual(documents(kind: "image"), [])
        XCTAssertEqual(documents(name: "a.txt"), [])
        for name in ["RFC:design.md", "report.md.bak.md"] { XCTAssertEqual(documents(name: name).map(\.name), [name]) }
    }

    func testTheDocumentsOfAPane() {
        func document(_ id: String, _ time: Double, path: String? = nil) -> SentDocument {
            SentDocument(
                id: id, name: "a.md", url: "/v1/media/\(id)", date: Date(timeIntervalSince1970: time),
                source: path.map { .file(hostID: "h", path: $0) }
            )
        }
        let model = PaneDocumentsModel(startedAt: Date(timeIntervalSince1970: 100))
        var changes = 0
        model.onChange = { changes += 1 }
        model.add([document("1", 1, path: "/a.md")], to: "p")
        XCTAssertFalse(model.hasNew(in: "p"), "from before the start")
        model.add([document("2", 200, path: "/b.md")], to: "p")
        XCTAssertTrue(model.hasNew(in: "p"))
        XCTAssertFalse(model.hasNew(in: "q"))
        model.markSeen("p")
        XCTAssertFalse(model.hasNew(in: "p"))
        // The same file again is one entry, with the new date in front, and news again.
        model.add([document("3", 300, path: "/a.md")], to: "p")
        XCTAssertEqual(model.documents(in: "p").map(\.id), ["3", "2"])
        XCTAssertTrue(model.hasNew(in: "p"))
        XCTAssertEqual(changes, 4)
        model.add([document("3", 300, path: "/a.md")], to: "p")
        XCTAssertEqual(changes, 4)
        XCTAssertEqual(model.documents(in: nil), [])
    }

    func testErrorsOfTheServer() {
        func error(_ status: Int, _ body: String) -> DocumentError? {
            AxonControlClient.documentError(AxonTransportError.httpStatus(code: status, body: body)) as? DocumentError
        }
        XCTAssertEqual(error(404, #"{"error":{"code":"document_not_found","message":"x"}}"#), .notFound)
        XCTAssertEqual(error(413, #"{"error":{"code":"payload_too_large","message":"x"}}"#), .tooLarge)
        XCTAssertEqual(error(503, #"{"error":{"code":"machine_offline","message":"x"}}"#), .offline)
        XCTAssertEqual(error(400, #"{"error":{"code":"bad_request","message":"x"}}"#), .refused)
        XCTAssertEqual(error(404, ""), .unsupported)
        XCTAssertEqual(error(405, ""), .unsupported)
        XCTAssertEqual(error(409, #"{"error":{"code":"conflict","message":"x","details":{"version":"abc"}}}"#), .conflict("abc"))
        XCTAssertEqual(error(409, #"{"error":{"code":"conflict","message":"x","details":{"version":""}}}"#), .notFound)
        XCTAssertEqual(error(403, #"{"error":{"code":"document_not_writable","message":"x"}}"#), .readOnly)
        XCTAssertEqual(error(507, #"{"error":{"code":"disk_full","message":"x"}}"#), .diskFull)
        XCTAssertEqual(error(404, #"{"error":{"code":"editor_not_found","message":"x"}}"#), .noEditor)
        XCTAssertEqual(error(500, #"{"error":{"code":"internal","message":"broken"}}"#), .other("broken"))
    }

    // MARK: Picker

    func testThePicker() async {
        let sent = SentDocument(
            id: "1", name: "plan.md", url: "/v1/media/1", date: .distantPast, source: .file(hostID: "h", path: "/w/docs/plan.md")
        )
        let model = DocumentPickerModel(paneKey: "h:p", hostID: "h", directory: "/w", sent: [sent])
        XCTAssertEqual(model.results.map(\.name), ["plan.md"])
        await model.load(from: DocumentSource(load: { _, _ in throw DocumentError.notFound }, list: { host, directory in
            XCTAssertEqual([host, directory], ["h", "/w"])
            return ["docs/plan.md", "README.md", "plan/other.md"].map { ListedDocument(path: $0, date: .now) }
        }))
        XCTAssertEqual(model.results.map(\.name), ["plan.md", "README.md", "other.md"], "the sent one is not there twice")
        XCTAssertEqual(model.results.map(\.folder), ["docs", "", "plan"])
        model.move(by: -1)
        XCTAssertEqual(model.selected?.location, .file(hostID: "h", path: "/w/plan/other.md"))
        model.updateQuery("PLAN")
        XCTAssertEqual(model.results.map(\.name), ["plan.md", "other.md"])
        model.updateQuery("plan oth")
        XCTAssertEqual(model.results.map(\.name), ["other.md"])
        model.updateQuery("nothing")
        XCTAssertNil(model.selected)
        model.move(by: 1)

        let failing = DocumentPickerModel(paneKey: "h:p", hostID: "h", directory: "/w", sent: [])
        await failing.load(from: DocumentSource(load: { _, _ in throw DocumentError.notFound }, list: { _, _ in throw DocumentError.unsupported }))
        XCTAssertEqual(failing.problem, .unsupported)
    }

    // MARK: Keys

    private func read(_ keys: inout DocumentKeys, _ code: Int, _ mods: NSEvent.ModifierFlags = [], typing: Bool = false, marked: Bool = false, at time: TimeInterval = 0) -> DocumentKeys.Outcome {
        // The characters of a Chinese input method do not matter.
        keys.read(KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods, characters: "中", hasMarkedText: marked), isTyping: typing, time: time)
    }

    func testTheKeysOfTheWindow() {
        var keys = DocumentKeys()
        let single: [(Int, NSEvent.ModifierFlags, DocumentCommand)] = [
            (kVK_ANSI_J, [], .move("down")), (kVK_ANSI_K, [], .move("up")),
            (kVK_DownArrow, [], .move("down")), (kVK_UpArrow, [], .move("up")),
            (kVK_ANSI_E, [.control], .move("lineDown")), (kVK_ANSI_Y, [.control], .move("lineUp")),
            (kVK_ANSI_D, [.control], .move("halfDown")), (kVK_ANSI_U, [.control], .move("halfUp")),
            (kVK_ANSI_G, [.shift], .move("bottom")), (kVK_ANSI_Slash, [], .find), (kVK_ANSI_F, [.command], .find),
            (kVK_ANSI_N, [], .findStep(1)), (kVK_ANSI_N, [.shift], .findStep(-1)),
            (kVK_ANSI_W, [.command], .closeTab), (kVK_ANSI_3, [.command], .selectTab(2)),
            (kVK_ANSI_RightBracket, [.command, .shift], .cycleTab(1)), (kVK_ANSI_0, [.command], .zoom(0)),
            (kVK_ANSI_O, [], .command),
        ]
        for (code, mods, command) in single { XCTAssertEqual(read(&keys, code, mods), .command(command)) }

        XCTAssertEqual(read(&keys, kVK_ANSI_G), .waiting)
        XCTAssertEqual(read(&keys, kVK_ANSI_G), .command(.move("top")))
        XCTAssertEqual(read(&keys, kVK_ANSI_G), .waiting)
        XCTAssertEqual(read(&keys, kVK_ANSI_T, [.shift]), .command(.cycleTab(-1)))
        XCTAssertEqual(read(&keys, kVK_ANSI_RightBracket), .waiting)
        XCTAssertEqual(read(&keys, kVK_ANSI_RightBracket), .command(.move("nextHeading")))
        XCTAssertEqual(read(&keys, kVK_ANSI_G, at: 1), .waiting)
        XCTAssertEqual(read(&keys, kVK_ANSI_G, at: 5), .waiting, "too late for the pair")
        XCTAssertEqual(read(&keys, kVK_ANSI_J, at: 5.1), .command(.move("down")))

        // Copying and what belongs to the main menu goes on.
        XCTAssertEqual(read(&keys, kVK_ANSI_C, [.command]), .ignored)
        XCTAssertEqual(read(&keys, kVK_ANSI_O, [.command]), .ignored)
        XCTAssertEqual(read(&keys, kVK_ANSI_X), .ignored)
    }

    func testTheEditorGetsTheKeysOfVim() {
        var keys = DocumentKeys()
        XCTAssertEqual(read(&keys, kVK_ANSI_E), .command(.edit))
        XCTAssertEqual(read(&keys, kVK_ANSI_I), .command(.edit))
        XCTAssertEqual(read(&keys, kVK_ANSI_E, [.shift]), .command(.nvim))
        func edit(_ code: Int, _ mods: NSEvent.ModifierFlags = []) -> DocumentKeys.Outcome {
            keys.read(KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods), isTyping: false, isEditing: true, time: 0)
        }
        for code in [kVK_ANSI_E, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_J, kVK_ANSI_G, kVK_ANSI_Q, kVK_ANSI_Slash, kVK_Escape, kVK_Return, kVK_Space] {
            XCTAssertEqual(edit(code), .ignored)
        }
        for code in [kVK_ANSI_D, kVK_ANSI_F, kVK_ANSI_R, kVK_ANSI_E] { XCTAssertEqual(edit(code, [.control]), .ignored) }
        XCTAssertEqual(edit(kVK_ANSI_S, [.command]), .command(.save))
        XCTAssertEqual(edit(kVK_ANSI_E, [.command]), .command(.nvim))
        XCTAssertEqual(edit(kVK_ANSI_F, [.command]), .command(.find))
        XCTAssertEqual(edit(kVK_ANSI_W, [.command]), .command(.closeTab))
        XCTAssertEqual(edit(kVK_ANSI_Z, [.command]), .ignored)

        // The same key both ways, also in a field of the window or a note. Only the word in the field needs its input method.
        XCTAssertEqual(edit(kVK_ANSI_Slash, [.command]), .command(.toggleEditing))
        for typing in [false, true] { XCTAssertEqual(read(&keys, kVK_ANSI_Slash, [.command], typing: typing), .command(.toggleEditing)) }
        XCTAssertEqual(read(&keys, kVK_ANSI_Slash, [.command], marked: true), .command(.toggleEditing))
        XCTAssertEqual(read(&keys, kVK_ANSI_Slash, [.command], typing: true, marked: true), .ignored)
        XCTAssertEqual(read(&keys, kVK_ANSI_S, [.command], marked: true), .ignored)
        XCTAssertEqual(keys.read(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_Slash), modifierFlags: [.command]), isTyping: false, isWriting: true, time: 0), .command(.toggleEditing))
    }

    func testDrafts() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nekox-drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let drafts = DocumentDrafts(folder: folder)
        let a = DocumentLocation.file(hostID: "a", path: "/w/x.md"), b = DocumentLocation.file(hostID: "b", path: "/w/x.md")
        for index in 0 ... 20 { drafts.keep(.init(version: "1", text: "\(index)"), of: a) }
        drafts.keep(.init(version: "2", text: "other"), of: b)
        XCTAssertEqual(drafts.draft(of: a), .init(version: "1", text: "20"))
        drafts.keep(.init(version: "1", text: "late"), of: a)
        drafts.remove(a)
        XCTAssertNil(drafts.draft(of: a))
        XCTAssertEqual(DocumentDrafts(folder: folder).draft(of: b)?.text, "other")
        drafts.keep(.init(version: "1", text: "x"), of: .copy(url: "/v1/media/1", name: "x.md"))
        drafts.finish()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testKeysWhileTyping() {
        var keys = DocumentKeys()
        for code in [kVK_ANSI_J, kVK_ANSI_G, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_Slash, kVK_Space, kVK_ANSI_Q] {
            XCTAssertEqual(read(&keys, code, typing: true), .ignored)
        }
        XCTAssertEqual(read(&keys, kVK_Return, typing: true), .command(.confirmFind))
        XCTAssertEqual(read(&keys, kVK_Escape, typing: true), .command(.endFind))
        XCTAssertEqual(read(&keys, kVK_ANSI_G, [.command], typing: true), .command(.findStep(1)))
        // The input method needs both to end a word.
        XCTAssertEqual(read(&keys, kVK_Return, typing: true, marked: true), .ignored)
        XCTAssertEqual(read(&keys, kVK_Escape, typing: true, marked: true), .ignored)
    }

    func testTheShortcutOfTheMainWindow() {
        let key = KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_O), modifierFlags: [.command], charactersIgnoringModifiers: "o")
        for zone in [FocusZone.terminal, .sidebar] { XCTAssertEqual(FocusRouter.route(key, zone: zone), .openDocument) }
        for code in [kVK_ANSI_J, kVK_ANSI_K] {
            let key = KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: [.control])
            XCTAssertEqual(FocusRouter.route(key, zone: .overlay(.documents)), code == kVK_ANSI_J ? .overlayMoveDown : .overlayMoveUp)
        }
        XCTAssertEqual(FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_Return), modifierFlags: []), zone: .overlay(.documents)), .overlayConfirm)
        XCTAssertNil(FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_J), modifierFlags: []), zone: .overlay(.documents)))
    }
}
