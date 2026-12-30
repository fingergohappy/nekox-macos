import AppKit
import Carbon.HIToolbox
@testable import Nekox
import SwiftUI
import XCTest

@MainActor
final class SearchPreviewTests: XCTestCase {
    // MARK: - Finding the hit again

    private func screenHit(_ line: Int, _ snippet: String, match: String, before: [String] = [], after: [String] = []) -> AxonSearchHit {
        let start = snippet.utf8.count - (snippet.range(of: match).map { snippet[$0.lowerBound...].utf8.count } ?? 0)
        return AxonSearchHit(
            kind: .screen, hostId: "a", paneKey: "a:p-1", displayName: "build", lineNumber: line, snippet: snippet,
            matchStart: start, matchEnd: start + match.utf8.count, before: before, after: after
        )
    }

    private func excerpt(_ hit: AxonSearchHit, _ text: String) -> ScreenExcerpt? {
        guard case let .screen(excerpt)? = SearchPreview.make(for: hit, from: .screen(SearchPreview.lines(of: text))) else { return nil }
        return excerpt
    }

    func testTheLineOfTheHitIsTheTarget() throws {
        let found = try XCTUnwrap(excerpt(screenHit(3, "test 中文 mesh ok", match: "mesh"), "one\r\n\ntest 中文\tmesh ok\nfour\n\n  \n"))
        XCTAssertEqual(found.lines, ["one", "", "test 中文 mesh ok", "four"])
        XCTAssertEqual(found.targetNumber, 3)
        XCTAssertEqual(found.match, AxonSnippetParts(prefix: "test 中文 ", match: "mesh", suffix: " ok"))
    }

    func testAScreenThatMovedOnIsSearchedForTheNearestSameLine() {
        let hit = screenHit(6, "mesh ok", match: "mesh")
        XCTAssertEqual(excerpt(hit, "mesh ok\n2\n3\nmesh ok\n5\n6\n7\n8\n9\nmesh ok")?.targetNumber, 4)
        XCTAssertEqual(excerpt(hit, "1\n2\n3\n4\n5\n6\n7\nmesh ok")?.targetNumber, 8)
        XCTAssertEqual(excerpt(hit, "1\nmesh ok")?.targetNumber, 2, "the screen is shorter now")
        XCTAssertNil(excerpt(hit, "1\n2\n3\n4\n5\nmesh ok, almost"), "another line")
        XCTAssertNil(excerpt(hit, ""))
    }

    func testALongLineIsFoundByThePartInTheSnippet() throws {
        let line = String(repeating: "前", count: 300) + "mesh" + String(repeating: "x", count: 300)
        let snippet = String(repeating: "前", count: 118) + "mesh" + String(repeating: "x", count: 118)
        let found = try XCTUnwrap(excerpt(screenHit(2, snippet, match: "mesh"), "one\n\(line)\nthree"))
        XCTAssertEqual(found.targetNumber, 2)
        XCTAssertEqual(found.match?.match, "mesh")
        XCTAssertEqual(found.match?.prefix.count, 300)
    }

    func testWithoutTheLineTheHitSpeaksForItself() {
        let hit = screenHit(12, "mesh ok", match: "mesh", before: ["b"], after: ["a"])
        guard case let .screen(excerpt) = SearchPreview.fallback(for: hit) else { return XCTFail("not a screen") }
        XCTAssertEqual(excerpt.lines, ["b", "mesh ok", "a"])
        XCTAssertEqual(excerpt.firstNumber, 11)
        XCTAssertEqual(excerpt.targetNumber, 12)
    }

    func testMetadataShowsTheEndOfTheScreen() {
        let hit = AxonSearchHit(kind: .meta, hostId: "a", paneKey: "a:p-1", snippet: "cwd: /mesh", matchStart: 6, matchEnd: 10)
        XCTAssertEqual(excerpt(hit, "one\ntwo\n\n"), ScreenExcerpt(lines: ["one", "two"], firstNumber: 1))
    }

    // MARK: - Conversations

    private func items(_ json: String) throws -> [AxonChatItem] {
        try JSONDecoder().decode([AxonChatItem].self, from: Data(json.utf8))
    }

    private func chatHit(_ item: String, _ snippet: String, match: String) -> AxonSearchHit {
        var hit = screenHit(0, snippet, match: match)
        hit.kind = .timeline
        hit.sessionId = "a:s"
        hit.itemId = item
        return hit
    }

    private func chat(_ hit: AxonSearchHit, _ items: [AxonChatItem]) -> ChatExcerpt? {
        guard case let .chat(excerpt)? = SearchPreview.make(for: hit, from: .chat(items)) else { return nil }
        return excerpt
    }

    func testAMessageIsShownWithThoseAroundIt() throws {
        let talk = (0 ..< 40).map { #"{"id":"m\#($0)","type":"\#($0 % 2 == 0 ? "user" : "assistant")","ts":"","\#($0 % 2 == 0 ? "text" : "markdown")":"message \#($0)"}"# }
        let found = try XCTUnwrap(chat(chatHit("m20", "message 20", match: "20"), items("[\(talk.joined(separator: ","))]")))
        XCTAssertEqual(found.rows.map(\.id), Array(14 ... 26))
        XCTAssertEqual(found.rows.filter(\.isHit).map(\.id), [20])
        XCTAssertEqual(found.rows[6].kind, .user)
        XCTAssertEqual(found.rows[7].kind, .assistant)
        XCTAssertEqual(found.rows[6].line, AxonSnippetParts(prefix: "message ", match: "20", suffix: ""))
    }

    func testStepsBetweenMessagesTakeOneLine() throws {
        let steps = (0 ..< 30).map { #"{"id":"s\#($0)","type":"steps","ts":"","items":[{"kind":"tool","label":"Bash \#($0)","detail":"out","status":"ok"}]}"# }
        let all = try items("""
        [{"id":"u","type":"user","ts":"","text":"go"},\(steps.joined(separator: ",")),{"id":"a","type":"assistant","ts":"","markdown":"done"}]
        """)
        let message = try XCTUnwrap(chat(chatHit("a", "done", match: "done"), all))
        XCTAssertEqual(message.rows.map(\.kind), [.user, .folded(30), .assistant])

        let step = try XCTUnwrap(chat(chatHit("s10", "out", match: "out"), all))
        XCTAssertEqual(step.rows.map(\.kind), [.user, .folded(10), .step("Bash 10"), .folded(19), .assistant])
        XCTAssertEqual(step.rows[2].line.match, "out")
    }

    func testOnlyTheLineWithTheMatchIsTheTarget() throws {
        let text = "first\\nsecond\\r\\nthe mesh fails\\nlast"
        let all = try items(#"[{"id":"a","type":"assistant","ts":"","markdown":"\#(text)"}]"#)
        let row = try XCTUnwrap(chat(chatHit("a", "first second  the mesh fails last", match: "mesh"), all)?.rows.first)
        XCTAssertEqual(row.lead, "first\nsecond")
        XCTAssertEqual(row.line, AxonSnippetParts(prefix: "the ", match: "mesh", suffix: " fails"))
        XCTAssertEqual(row.trail, "last")
    }

    func testAMissingItemIsNotFoundAndATitleShowsTheEnd() throws {
        let all = try items(#"[{"id":"u","type":"user","ts":"","text":"hello"}]"#)
        XCTAssertNil(chat(chatHit("gone", "hello", match: "hello"), all))
        let title = try XCTUnwrap(chat(chatHit("", "mesh", match: "mesh"), all))
        XCTAssertEqual(title.rows.map(\.line.prefix), ["hello"])
        XCTAssertFalse(title.hasTarget)
    }

    func testAnySortOfItemCanBeRead() throws {
        let all = try items("""
        [{"id":"1","type":"approval","ts":"","approval":{"id":"x","summary":"Run?","command":"make mesh"}},
         {"id":"2","type":"question","ts":"","question":{"questions":[{"question":"Which mesh?"}]}},
         {"id":"3","type":"user","ts":"","attachments":[{"id":"f","kind":"image","name":"shot.png"}]},
         {"id":"4","type":"new","ts":""}]
        """)
        XCTAssertEqual(all.map(\.isMessage), [false, false, true, false])
        XCTAssertEqual(all[2].message, "shot.png")
        XCTAssertEqual(chat(chatHit("1", "make mesh", match: "mesh"), all)?.rows.first?.kind, .step("Run?"))
        XCTAssertEqual(chat(chatHit("2", "Which mesh?", match: "mesh"), all)?.rows.last { $0.isHit }?.line.match, "mesh")
    }

    func testTheRowOfAResultStartsNearTheMatch() {
        let parts = AxonSnippetParts(prefix: "  " + String(repeating: "x", count: 80), match: "mesh", suffix: " ok")
        XCTAssertEqual(parts.startingNearMatch().prefix, "…" + String(repeating: "x", count: 20))
        XCTAssertEqual(AxonSnippetParts(prefix: "  in ", match: "mesh", suffix: "").startingNearMatch().prefix, "in ")
    }

    // MARK: - Loading

    private actor Server {
        private(set) var asked: [String] = []
        private(set) var cancelled: [String] = []
        private var waiting: [String: CheckedContinuation<String, any Error>] = [:]
        private var held: Set<String> = []

        func hold(_ key: String) { held.insert(key) }
        func release(_ key: String, _ text: String) {
            held.remove(key)
            waiting.removeValue(forKey: key)?.resume(returning: text)
        }

        func screen(_ key: String) async throws -> String {
            asked.append(key)
            guard held.contains(key) else { return "screen of \(key)\nmesh" }
            // Like the socket: it goes on after the task was cancelled.
            let text = try await withCheckedThrowingContinuation { waiting[key] = $0 }
            if Task.isCancelled { cancelled.append(key) }
            return text
        }
    }

    private let server = Server()

    private func makeModel(patience: Duration = .seconds(60)) -> SearchPreviewModel {
        SearchPreviewModel(
            loader: SearchPreviewLoader(screen: { [server] in try await server.screen($0) }, chat: { _ in throw CancellationError() }),
            debounce: .milliseconds(20), patience: patience
        )
    }

    private func hit(_ pane: String, line: Int = 2) -> AxonSearchHit {
        var hit = screenHit(line, "mesh", match: "mesh")
        hit.paneKey = pane
        return hit
    }

    private func firstLine(_ model: SearchPreviewModel) -> String? {
        guard case let .screen(excerpt)? = model.content?.preview else { return nil }
        return excerpt.lines.first
    }

    private func wait(_ condition: () async throws -> Bool, line: UInt = #line) async throws {
        let end = Date.now + 10
        while try await !condition() {
            guard Date.now < end else { return XCTFail("timeout", line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testOnlyTheHitThatStaysSelectedIsLoaded() async throws {
        let model = makeModel()
        for pane in ["1", "2", "3"] { model.select(hit(pane)) }
        try await wait { firstLine(model) == "screen of 3" }
        let asked = await server.asked
        XCTAssertEqual(asked, ["3"])
    }

    func testALateAnswerDoesNotReplaceTheNewSelection() async throws {
        let model = makeModel()
        await server.hold("slow")
        model.select(hit("slow"))
        try await wait { await server.asked == ["slow"] }
        model.select(hit("fast"))
        try await wait { firstLine(model) == "screen of fast" }
        await server.release("slow", "late\nmesh")
        try await wait { await server.cancelled == ["slow"] }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(firstLine(model), "screen of fast")

        // What came too late isn't kept either.
        model.select(hit("slow"))
        try await wait { firstLine(model) == "screen of slow" }
    }

    func testAPaneIsLoadedOnceUntilTheNextSearch() async throws {
        let model = makeModel()
        model.select(hit("1"))
        try await wait { firstLine(model) == "screen of 1" }
        model.select(hit("2"))
        try await wait { firstLine(model) == "screen of 2" }
        model.select(hit("1", line: 1))
        try await wait { model.content?.hit.lineNumber == 1 }
        var asked = await server.asked
        XCTAssertEqual(asked, ["1", "2"])

        model.reset()
        XCTAssertNotNil(model.content, "stays until there is something new")
        model.select(hit("1", line: 1))
        try await wait { await server.asked.count == 3 }
        asked = await server.asked
        XCTAssertEqual(asked, ["1", "2", "1"])
    }

    func testTwoHitsOfAPaneShareTheRequest() async throws {
        let model = makeModel()
        await server.hold("1")
        model.select(hit("1"))
        try await wait { await server.asked == ["1"] }
        model.select(hit("1", line: 1))
        await server.release("1", "x\nmesh")
        try await wait { model.content?.hit.lineNumber == 1 }
        let asked = await server.asked
        XCTAssertEqual(asked, ["1"])
    }

    func testASlowAnswerLeavesTheOldPreviewForAWhileAndThenTheHitItself() async throws {
        let model = makeModel(patience: .milliseconds(150))
        model.select(hit("1"))
        try await wait { firstLine(model) == "screen of 1" }
        await server.hold("2")
        model.select(hit("2"))
        XCTAssertEqual(firstLine(model), "screen of 1")
        try await wait { model.isSlow }
        XCTAssertEqual(model.content?.hit.paneKey, "2")
        XCTAssertEqual(firstLine(model), "mesh")
        await server.release("2", "now\nmesh")
        try await wait { firstLine(model) == "now" }
        XCTAssertFalse(model.isSlow)
    }

    func testAFailureShowsTheHitItself() async throws {
        let model = makeModel()
        model.select(chatHit("x", "hello mesh", match: "mesh"))
        try await wait { model.content != nil }
        XCTAssertEqual(model.content?.preview, .fallback(for: chatHit("x", "hello mesh", match: "mesh")))
    }

    func testNothingIsLoadedWithoutTheColumn() async throws {
        let model = makeModel()
        model.setVisible(false)
        model.select(hit("1"))
        try await Task.sleep(for: .milliseconds(80))
        var asked = await server.asked
        XCTAssertEqual(asked, [])
        model.setVisible(true)
        try await wait { firstLine(model) == "screen of 1" }
        asked = await server.asked
        XCTAssertEqual(asked, ["1"])
    }

    func testANewSearchLoadsThePreviewAgain() async throws {
        let first = hit("1")
        let model = GlobalSearchModel(
            debounceNanoseconds: 0,
            previewLoader: SearchPreviewLoader(screen: { [server] in try await server.screen($0) }, chat: { _ in [] })
        ) { query in
            AxonSearchResponse(query: query.q, hits: query.q == "none" ? [] : [first])
        }
        model.updateQuery("mesh")
        try await wait { firstLine(model.preview) == "screen of 1" }
        model.updateQuery("mes")
        try await wait { await server.asked == ["1", "1"] }
        model.updateQuery("none")
        try await wait { model.preview.content == nil }
    }

    // MARK: - Keys and scrolling

    func testControlDAndUScrollThePreview() {
        func route(_ key: Int, _ characters: String, marked: Bool = false, in kind: OverlayKind = .globalSearch) -> FocusAction? {
            let event = KeyEventSnapshot(
                keyCode: UInt16(key), modifierFlags: [.control], charactersIgnoringModifiers: characters, hasMarkedText: marked
            )
            return FocusRouter.route(event, zone: .overlay(kind))
        }
        XCTAssertEqual(route(kVK_ANSI_D, "d"), .overlayPreviewDown)
        XCTAssertEqual(route(kVK_ANSI_U, "u"), .overlayPreviewUp)
        XCTAssertEqual(route(kVK_ANSI_D, "ㄎ"), .overlayPreviewDown)
        XCTAssertNil(route(kVK_ANSI_D, "d", marked: true))
        XCTAssertNil(route(kVK_ANSI_U, "u", marked: true))
        XCTAssertNil(route(kVK_ANSI_D, "d", in: .search))
        XCTAssertNil(route(kVK_ANSI_U, "u", in: .sessionHistory))
    }

    func testTabGoesThroughTheScopes() {
        func route(_ modifiers: NSEvent.ModifierFlags = [], marked: Bool = false, in kind: OverlayKind = .globalSearch) -> FocusAction? {
            let event = KeyEventSnapshot(
                keyCode: UInt16(kVK_Tab), modifierFlags: modifiers, charactersIgnoringModifiers: modifiers == .shift ? "\u{19}" : "\t", hasMarkedText: marked
            )
            return FocusRouter.route(event, zone: .overlay(kind))
        }
        XCTAssertEqual(route(), .overlayNextScope)
        XCTAssertEqual(route(.shift), .overlayPreviousScope)
        // An input method that is picking characters keeps the key.
        XCTAssertNil(route(marked: true))
        XCTAssertNil(route(.shift, marked: true))
        XCTAssertNil(route(.option))
        XCTAssertNil(route(in: .sessionHistory))
        XCTAssertEqual(route(in: .search), .overlaySearchNextAttention)

        let model = GlobalSearchModel()
        var seen: [AxonSearchScope] = []
        for offset in [1, 1, 1, 1, -1, -1] { model.moveScope(by: offset); seen.append(model.scope) }
        XCTAssertEqual(seen, [.screen, .timeline, .meta, .all, .meta, .timeline])
    }

    func testOnlyTheLastOfSeveralTabsSearches() async throws {
        actor Asked { var scopes: [AxonSearchScope] = []; func add(_ scope: AxonSearchScope) { scopes.append(scope) } }
        let asked = Asked(), hits = ["1", "2", "3"].map { hit($0) }
        let model = GlobalSearchModel(
            debounceNanoseconds: 60_000_000,
            previewLoader: SearchPreviewLoader(screen: { [server] in try await server.screen($0) }, chat: { _ in [] })
        ) { query in
            await asked.add(query.scope)
            return AxonSearchResponse(query: query.q, hits: query.scope == .timeline ? hits.reversed() : hits)
        }
        model.updateQuery("mesh")
        try await wait { firstLine(model.preview) == "screen of 1" }
        model.moveDown()
        try await wait { firstLine(model.preview) == "screen of 2" }

        model.moveScope(by: 1)
        model.moveScope(by: 1)
        try await wait { firstLine(model.preview) == "screen of 3" }
        XCTAssertEqual(model.selectedIndex, 0)
        XCTAssertEqual(model.query, "mesh")
        let scopes = await asked.scopes
        XCTAssertEqual(scopes, [.all, .timeline])
    }

    func testTabLeavesTheFieldAsItIs() async throws {
        let rig = try SplitTestCase.Rig()
        defer { rig.end() }
        rig.main.openGlobalSearch()
        let overlay = try XCTUnwrap(Mirror(reflecting: rig.main).descendant("activeOverlay", "some"))
        let model = try XCTUnwrap(Mirror(reflecting: overlay).children.first?.value as? GlobalSearchModel)
        let window = try XCTUnwrap(rig.main.window)
        try await wait { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("mesh 网格", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        for (action, scope) in [(FocusAction.overlayNextScope, AxonSearchScope.screen), (.overlayPreviousScope, .all), (.overlayPreviousScope, .meta)] {
            rig.main.handleFocusAction(action)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(model.scope, scope)
            XCTAssertEqual(model.query, "mesh 网格")
            XCTAssertTrue(window.firstResponder === editor)
            XCTAssertEqual(editor.string, "mesh 网格")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0))
        }
    }

    func testTheMatchIsInTheMiddleAndTheKeysMoveByHalfThePage() async throws {
        var lines = (1 ... 2000).map { "line \($0)" }
        lines[1199] = "mesh"
        let text = lines.joined(separator: "\n")
        let found = hit("1", line: 1200)
        let model = GlobalSearchModel(
            debounceNanoseconds: 0, previewLoader: SearchPreviewLoader(screen: { _ in text }, chat: { _ in [] })
        ) { _ in AxonSearchResponse(hits: [found]) }
        let view = GlobalSearchOverlayView(
            model: model, palette: ThemeRegistry().activePalette, onSelectHit: { _ in }, onDismiss: {}
        )
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }

        model.updateQuery("mesh")
        let scroller = model.preview.scroller
        try await wait { scroller.scrollView != nil }
        try await Task.sleep(for: .milliseconds(400))
        let clip = try XCTUnwrap(scroller.scrollView?.contentView)
        let lineHeight = (clip.documentRect.height - 16) / 2000
        XCTAssertEqual(clip.bounds.midY, 8 + 1199.5 * lineHeight, accuracy: 2 * lineHeight)

        let start = clip.bounds.minY
        scroller.moveHalfPage(1)
        XCTAssertEqual(clip.bounds.minY, start + clip.bounds.height / 2, accuracy: 1)
        scroller.moveHalfPage(-1)
        XCTAssertEqual(clip.bounds.minY, start, accuracy: 1)
        for _ in 0 ..< 400 { scroller.moveHalfPage(-1) }
        XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
    }
}
