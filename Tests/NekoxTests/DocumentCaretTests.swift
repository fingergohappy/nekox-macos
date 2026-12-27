import AppKit
@testable import Nekox
import XCTest

/// The current paragraph of the document window.
@MainActor
final class DocumentCaretTests: XCTestCase {
    private actor Files {
        private var texts: [String: String] = [:]

        func set(_ text: String, at path: String) { texts[path] = text }
        func load(_ location: DocumentLocation, _ known: String?) throws -> LoadedDocument {
            guard case let .file(_, path) = location, let text = texts[path] else { throw DocumentError.notFound }
            return LoadedDocument(location: location, version: text, text: text == known ? nil : text)
        }

        func save(_ location: DocumentLocation, _ text: String) -> String {
            if case let .file(_, path) = location { texts[path] = text }
            return text
        }
    }

    private struct Caret: Decodable, Equatable {
        var index, count: Int
        var tag, text: String
        var top, bottom, left: Double
        /// In the window, and with the bar right beside it.
        var isSeen, isMarked: Bool
    }

    private let files = Files()
    private var folder: URL!
    private var controller: DocumentWindowController!

    private static let all = """
    # Title

    A paragraph.

    - one
    - two
      - inner

    | a | b |
    |---|---|
    | 1 | 2 |

    ```swift
    let a = 1

    let b = 2
    ```

    > quoted

    ![picture](x.png)
    """
    private static let long = (0 ..< 120).map { "Paragraph \($0) with some text." }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox-caret-\(UUID().uuidString)", directoryHint: .isDirectory)
        controller = DocumentWindowController(
            theme: ThemeRegistry(), autosaveName: nil, refreshInterval: .seconds(3600),
            drafts: DocumentDrafts(folder: folder.appending(path: "Drafts")), notes: DocumentNotesStore(folder: folder.appending(path: "Notes")),
            source: { [files] in
                DocumentSource(load: { try await files.load($0, $1) }, list: { _, _ in [] }, save: { location, text, _ in await files.save(location, text) })
            }
        )
        controller.takesKeyboard = false
    }

    override func tearDown() async throws {
        controller.close()
        controller = nil
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func open(_ text: String, at path: String = "/w/a.md") async throws -> DocumentTab {
        await files.set(text, at: path)
        controller.open(.file(hostID: "h", path: path))
        controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        controller.window?.setContentSize(NSSize(width: 900, height: 700))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let tab = try XCTUnwrap(controller.model.selected)
        try await wait { tab.hasContent && tab.notes != nil }
        try await wait { try await js("return innerWidth === 900") as? Bool == true }
        return tab
    }

    private func wait(_ condition: () async throws -> Bool, line: UInt = #line) async throws {
        let end = Date.now + 15
        while try await !condition() {
            guard Date.now < end else { return XCTFail("timeout", line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @discardableResult
    private func js(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? { try await controller.page?.call(body, arguments) }
    private var y: Double { get async throws { try await js("return document.scrollingElement.scrollTop") as? Double ?? -1 } }

    private func caret() async throws -> Caret? {
        guard let text = try await js("const s = nekox.caret.state(); return s && JSON.stringify(s)") as? String else { return nil }
        return try JSONDecoder().decode(Caret.self, from: Data(text.utf8))
    }

    private func there(line: UInt = #line) async throws -> Caret {
        let now = try await caret()
        return try XCTUnwrap(now, line: line)
    }

    /// As with the key held down, so that nothing has to be waited for.
    private func move(_ names: String...) async throws {
        try await js("names.forEach((name) => nekox.caret.move(name, true))", ["names": names])
    }

    private func scroll(to y: Double) async throws {
        try await js("document.scrollingElement.scrollTop = y; dispatchEvent(new Event('scroll'))", ["y": y])
    }

    private func isAt(_ text: String, line: UInt = #line) async throws {
        let now = try await caret()
        XCTAssertEqual(now?.text, text, line: line)
        XCTAssertEqual(now?.isMarked, true, "the bar is beside it", line: line)
        XCTAssertEqual(now?.isSeen, true, line: line)
    }

    // MARK: 1

    func testEverythingCanBeCurrent() async throws {
        try await open(Self.all)
        var found: [String] = [], lefts: Set<Double> = []
        let count = try await there().count
        for index in 0 ..< count {
            let now = try await there()
            XCTAssertEqual(now.index, index)
            XCTAssertTrue(now.isMarked && now.isSeen, now.text)
            found.append(now.tag)
            lefts.insert(now.left)
            try await move("down")
        }
        XCTAssertEqual(found, ["H1", "P", "LI", "LI", "LI", "TR", "TR", "PRE", "P", "P"])
        XCTAssertEqual(lefts.count, 1, "the bar stays on one line")
        // The item ends where the list in it begins.
        try await move("top", "down", "down", "down")
        let item = try await there()
        XCTAssertTrue(item.text.hasPrefix("two"))
        let inner = try await js("return document.querySelector('li li').getBoundingClientRect().top") as? Double
        XCTAssertLessThanOrEqual(item.bottom, try XCTUnwrap(inner) + 1)
        // Both colours are those of the theme, and a click goes through it.
        let look = try await js("""
        await nekox.setTheme({ accent: '#010203' });
        const mark = document.getElementById('nekox-caret'), style = getComputedStyle(mark);
        return [getComputedStyle(mark, '::before').backgroundColor, style.pointerEvents, String(style.backgroundColor !== 'rgba(0, 0, 0, 0)')];
        """) as? [String]
        XCTAssertEqual(look, ["rgb(1, 2, 3)", "none", "true"])
        // Nothing of it is in the document.
        let isApart = try await js("return !document.querySelector('article #nekox-caret')") as? Bool
        XCTAssertEqual(isApart, true)
    }

    func testADocumentWithoutAParagraph() async throws {
        try await open("---\n")
        let now = try await caret()
        XCTAssertNil(now)
        try await move("down", "up", "halfDown", "bottom", "top", "nextHeading")
        let note = try await js("return nekox.notes.write()") as? String
        XCTAssertNil(note)
    }

    // MARK: 2

    /// Everything between the start and the end was in the window at some time, in both directions.
    func testNothingIsPassedUnseen() async throws {
        let code = "```\n" + (0 ..< 150).map { $0 % 7 == 0 ? "" : "line \($0)" }.joined(separator: "\n") + "\n```"
        let gap = "<img height=\"2000\" width=\"300\" src=\"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==\">"
        try await open((Self.long.prefix(20) + [code, gap] + Self.long.suffix(20)).joined(separator: "\n\n"))
        try await wait { try await js("return document.querySelector('img').getBoundingClientRect().height") as? Double == 2000 }
        let result = try await js("""
        const page = document.scrollingElement, found = [];
        for (const name of ['down', 'up']) {
          const stops = new Set([nekox.caret.state().index]);
          let edge = page.scrollTop + (name === 'down' ? innerHeight : 0), before = '';
          for (let i = 0; ; i++) {
            if (i === 400) return [`${name} does not end`];
            nekox.caret.move(name, true);
            const { index, count, isSeen, isMarked } = nekox.caret.state(), y = page.scrollTop;
            if (isSeen) stops.add(index);
            if (!isMarked) found.push(`${name} ${index} is not marked`);
            if (name === 'down' ? y > edge : y + innerHeight < edge) found.push(`${name} ${index} passes something`);
            edge = name === 'down' ? Math.max(edge, y + innerHeight) : Math.min(edge, y);
            if (before === `${index} ${y}`) {
              if (stops.size < count) found.push(`${name}: only ${stops.size} of ${count}`);
              if (index !== (name === 'down' ? count - 1 : 0)) found.push(`${name} ends at ${index}`);
              break;
            }
            before = `${index} ${y}`;
          }
        }
        return found;
        """) as? [String]
        XCTAssertEqual(result, [])
        let end = try await y
        XCTAssertEqual(end, 0)
    }

    func testQuickKeysGoOnFromWhereTheWindowIsGoing() async throws {
        try await open(Self.long.joined(separator: "\n\n"))
        try await js("for (let i = 0; i < 40; i++) nekox.caret.move('down', false)")
        let now = try await caret()
        XCTAssertEqual(now?.index, 40)
        // The next one, with the key held down, is there at once.
        try await move("down")
        try await isAt("Paragraph 41 with some text.")
        let isStill = try await js("return document.getElementById('nekox-caret').getAnimations().filter((a) => a.playState === 'running').length") as? Int
        XCTAssertEqual(isStill, 0)
    }

    // MARK: 3

    func testItComesAlongWithEveryMove() async throws {
        let text = (0 ..< 60).map { "## Part \($0)\n\nText of part \($0)." }.joined(separator: "\n\n")
        try await open(text + "\n\nneedle\n\n[link](#part-10)")
        try await move("bottom")
        try await isAt("link")
        try await move("top")
        try await isAt("Part 0")
        let first = try await there()
        try await move("halfDown")
        let half = try await there()
        XCTAssertTrue(half.isMarked && half.isSeen && half.index > 3)
        XCTAssertEqual(half.top, first.top, accuracy: 90, "at the same height in the window")
        try await move("halfUp")
        try await isAt("Part 0")
        try await move("pageDown")
        let page = try await there()
        XCTAssertTrue(page.isMarked && page.isSeen && page.index > half.index)

        try await move("top", "nextHeading", "nextHeading")
        let heading = try await caret()
        XCTAssertEqual(heading?.text, "Part 2")
        try await move("previousHeading")
        let previous = try await caret()
        XCTAssertEqual(previous?.text, "Part 1")

        try await js("nekox.search('needle')")
        try await isAt("needle")
        try await js("document.querySelector('a').click()")
        try await isAt("Part 10")
        try await js("document.querySelectorAll('p')[12].click()")
        try await wait { try await caret()?.isMarked == true }
        try await isAt("Text of part 12.")
    }

    func testFindingInWhatIsFolded() async throws {
        try await open("first\n\n<details><summary>more</summary>\n\nneedle\n\n</details>\n\nlast")
        try await move("down", "down")
        try await isAt("last")
        try await js("nekox.search('needle')")
        try await isAt("needle")
        try await js("document.querySelector('details').open = false")
        try await wait { try await caret()?.text == "more" }
    }

    func testScrollingTakesItAlongOnlyAtTheEdge() async throws {
        try await open(Self.long.joined(separator: "\n\n"))
        try await move("down", "down", "down", "down", "down")
        try await scroll(to: 100)
        try await isAt("Paragraph 5 with some text.")
        try await scroll(to: 2000)
        let below = try await there()
        XCTAssertTrue(below.isSeen && below.isMarked)
        XCTAssertLessThan(below.top, 60, "the first one in the window")
        try await scroll(to: 600)
        let above = try await there()
        XCTAssertTrue(above.isSeen && above.isMarked)
        XCTAssertGreaterThan(above.bottom, 500, "the last one in the window")
    }

    func testGoingToANote() async throws {
        let tab = try await open(Self.long.joined(separator: "\n\n"))
        try await move("bottom")
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        try await js("nekox.notes.type('x'); nekox.notes.press('Enter')")
        try await wait { tab.notes?.all.count == 1 && controller.model.writing == nil }
        controller.selectNote(nil)
        try await move("top")
        controller.perform(.findStep(1))
        try await wait { try await caret()?.text == "Paragraph 119 with some text." }
        try await isAt("Paragraph 119 with some text.")
    }

    // MARK: 4

    func testANoteIsOnTheCurrentParagraph() async throws {
        let tab = try await open(Self.all)
        for (index, line, quote) in [(1, 3, "A paragraph."), (3, 6, "two"), (6, 11, "1 2"), (7, 14, "let a = 1 let b = 2")] {
            try await move("top")
            for _ in 0 ..< index { try await move("down") }
            controller.perform(.note)
            try await wait { controller.model.writing != nil }
            XCTAssertEqual(controller.model.writing?.anchor?.quote.split(whereSeparator: \.isWhitespace).joined(separator: " "), quote)
            XCTAssertEqual(controller.model.writing?.line, line)
            // Given up the first time, written the second.
            try await js(index % 2 == 0 ? "nekox.notes.press('Escape')" : "nekox.notes.type('x'); nekox.notes.press('Enter')")
            try await wait { controller.model.writing == nil }
            let now = try await caret()
            XCTAssertEqual(now?.index, index)
        }
        XCTAssertEqual(tab.notes?.all.count, 3)

        // Selected text comes first.
        try await move("top")
        try await js("const text = document.querySelector('blockquote p').firstChild; getSelection().setBaseAndExtent(text, 0, text, 5)")
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        XCTAssertEqual(controller.model.writing?.anchor?.quote, "quote")
        try await js("nekox.notes.press('Escape')")
        try await wait { controller.model.writing == nil }
        try await isAt("Title")
    }

    /// The list of notes comes with the first one and makes the page narrower.
    func testTheFirstNoteLeavesItInPlace() async throws {
        let tab = try await open(Self.long.map { $0 + String(repeating: " and more of it", count: 12) }.joined(separator: "\n\n"))
        for _ in 0 ..< 60 { try await move("down") }
        let before = try await there()
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        try await js("nekox.notes.type('x'); nekox.notes.press('Enter')")
        try await wait { tab.notes?.all.count == 1 }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        try await wait { try await js("return innerWidth") as? Int == 900 - Int(DocumentNoteViews.listWidth) }
        try await wait { try await caret()?.isMarked == true }
        let after = try await there()
        XCTAssertEqual(after.index, before.index)
        XCTAssertTrue(after.isSeen)
    }

    // MARK: 5

    func testEditingBeginsAndEndsAtTheParagraph() async throws {
        let lines = (Self.all + "\n\n" + Self.long.joined(separator: "\n\n") + "\n\nA note[^1].\n\n[^1]: What it says.\n\nThe end.").components(separatedBy: "\n")
        let tab = try await open(lines.joined(separator: "\n"))
        /// The line of the cursor, or nil if it cannot be seen.
        func cursor() async throws -> String? {
            try await js("""
            const view = nekox.editor.view(), head = view.state.selection.main.head, top = view.coordsAtPos(head)?.top ?? -1;
            return top >= 0 && top < innerHeight - 10 ? view.state.doc.lineAt(head).text : null;
            """) as? String
        }
        let count = try await there().count
        for (index, line) in [(0, "# Title"), (4, "  - inner"), (6, "| 1 | 2 |"), (7, "let a = 1"), (8, "> quoted"), (9, "![picture](x.png)"), (70, Self.long[60]), (count - 1, "[^1]: What it says.")] {
            try await js("nekox.caret.move('top'); for (let i = 0; i < index; i++) while (nekox.caret.state().index === i) nekox.caret.move('down', true)", ["index": index])
            await controller.edit(tab)
            XCTAssertTrue(tab.isEditing)
            let now = try await cursor()
            XCTAssertEqual(now, line)
            let hidden = try await caret()
            XCTAssertNil(hidden, "none while it is edited")
            try await js("nekox.editor.ex('q')")
            try await wait { !tab.isEditing && tab.load == nil }
            let back = try await there()
            XCTAssertEqual(back.index, index, line)
            XCTAssertTrue(back.isSeen && back.isMarked, line)
        }

        // Somewhere else, on lines that are the start of nothing too.
        for (line, text) in [("```swift", "let a = 1\n\nlet b = 2"), ("|---|---|", "a\tb"), (Self.long[90], Self.long[90]), ("The end.", "The end.")] {
            await controller.edit(tab)
            let number = try XCTUnwrap(lines.firstIndex(of: line)) + 1
            try await js("const view = nekox.editor.view(); view.dispatch({ selection: { anchor: view.state.doc.line(number).from }, scrollIntoView: true })", ["number": number])
            try await js("nekox.editor.press('Z', 'Z')")
            try await wait { !tab.isEditing && tab.load == nil }
            try await isAt(text)
        }
    }

    // MARK: 6

    func testItStaysOnTheSameTextThroughChanges() async throws {
        var lines = Self.long
        let tab = try await open(lines.joined(separator: "\n\n"))
        func change(_ body: () -> Void) async throws {
            body()
            await files.set(lines.joined(separator: "\n\n"), at: "/w/a.md")
            await controller.refresh(tab)
        }
        for _ in 0 ..< 60 { try await move("down") }
        let top = try await there().top
        try await change { lines.insert(contentsOf: ["New one", "New two"], at: 0) }
        try await change { lines.insert("Right above it", at: 62) }
        try await isAt("Paragraph 60 with some text.")
        let now = try await there()
        XCTAssertEqual(now.top, top, accuracy: 1.5, "and in the same place of the window")
        try await change { lines[63] = "Paragraph 60 with some text, and more." }
        try await isAt("Paragraph 60 with some text, and more.")
        try await change { lines.remove(at: 63) }
        try await isAt("Paragraph 61 with some text.")

        // Another tab, where it has a place of its own.
        try await open("# B\n\nb", at: "/w/b.md")
        try await wait { try await caret()?.text == "B" }
        try await move("down")
        controller.perform(.cycleTab(-1))
        try await wait { try await caret()?.text == "Paragraph 61 with some text." }
        try await isAt("Paragraph 61 with some text.")
        controller.perform(.cycleTab(1))
        try await wait { try await caret()?.text == "b" }
    }

    func testALongListStaysInPlace() async throws {
        var items = (0 ..< 300).map { "- item \($0)" }
        let tab = try await open(items.joined(separator: "\n"))
        for _ in 0 ..< 150 { try await move("down") }
        let top = try await there().top
        items.insert(contentsOf: ["- new", "- newer"], at: 20)
        await files.set(items.joined(separator: "\n"), at: "/w/a.md")
        await controller.refresh(tab)
        try await isAt("item 150")
        let now = try await there()
        XCTAssertEqual(now.top, top, accuracy: 1.5)
    }

    func testNoneBesideTheEditor() async throws {
        let tab = try await open(Self.all)
        await controller.edit(tab)
        XCTAssertTrue(controller.model.isSplit)
        let isHidden = try await js("const mark = document.getElementById('nekox-caret'); return !mark || getComputedStyle(mark).display === 'none'") as? Bool
        XCTAssertEqual(isHidden, true)
    }

    // MARK: 7

    func testThousandsOfParagraphs() async throws {
        try await open((0 ..< 5000).map { $0 % 10 == 0 ? "- item \($0)\n- another \($0)" : "Paragraph \($0) with **some** text." }.joined(separator: "\n\n"))
        let result = try await js("""
        const times = [];
        for (let i = 0; i < 1500; i++) {
          const start = performance.now();
          nekox.caret.move(i % 50 === 49 ? 'halfDown' : 'down', true);
          times.push(performance.now() - start);
        }
        times.sort((a, b) => a - b);
        await new Promise((done) => setTimeout(done, 300));
        // What runs now would run forever.
        return [times[750], times[1485], document.getAnimations().length];
        """) as? [Double]
        let numbers = try XCTUnwrap(result)
        print("a step among 5000 paragraphs, median and 99 %:", numbers)
        XCTAssertLessThan(numbers[0], 8)
        XCTAssertLessThan(numbers[1], 30)
        XCTAssertEqual(numbers[2], 0)
    }
}
