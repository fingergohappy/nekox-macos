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
    /// Every kind of block, with some that are easily taken for others.
    private static let kinds = #"""
    ---
    title: long
    dup: true
    dup: true
    dup: true
    ---

    # Title A &amp; B

    First paragraph
    second line of first
    third **bold** line

    <div><p>P &amp; Q</p></div>

    <div>
      <p>中文段落</p>
      <p>R &lt; S</p>
      <p>是</p><p>否</p>
    </div>

    Setext heading
    ==============

    - tight one
    - tight two
      - deep one
      - deep two
        continued
    - tight three

    1. loose one

       with a second paragraph

       ```js

       const nested = 1;
       ```

    2. loose two

       > quoted in a list

    - [ ] to do
    - [x] done

    | 名称 | 说明 |
    |---|---|
    | r1 | same |
    | r2 | same |

    | only | head |
    |---|---|

    ```js


    const a = 1;
    }
    }

    }
    const b = 2;
    ```

        indented code
        more of it

    ~~~
    tilde
    ~~~

    ```mermaid
    flowchart LR
    A --> B
    ```

    ```math
    y = 1
    ```

    $$
    x^2
    $$

    $$x^3 + y$$

    \[
    z^4
    \]

    > [!NOTE]
    > alert body

    > [!WARNING] 
    >
    > alert body apart

    > quote one
    >
    > > quote two
    > >
    > > - quoted item

    ![picture](x.png)

    ![one](a.png) ![two](b.png)

    <img src="bare.png" alt="bare">

    <details><summary>open me</summary>
    Direct text inside
    </details>

    <details open>
    <summary>Opened</summary>

    in details one

    - in details item

    in details two

    </details>

    <details open><summary>direct</summary>Direct text shown</details>

    <table>
    <tr><td>h1</td><td>h2</td></tr>
    <tr>
      <td>h3</td>
      <td><p>h4</p><p>h5</p></td>
    </tr>
    </table>

    <ul>
    <li>html item one</li>
    <li>html item two
      <ul><li>html deep</li></ul>
    </li>
    </ul>

    <!-- a comment <p>not there</p>
    over lines -->

    <dl><dt>term</dt><dd>meaning</dd></dl>

    <div title="<b>x</b>" align="center">centered <b>bold</b> text<br>and more</div>

    <pre>
    raw pre
      text
    </pre>

    <div>before<p>mid</p>after</div>

    Text with a note[^b] and another[^a] and [a link](https://example.com/x).

    [^a]: Footnote a.

    是

    是

    Between the notes `code` &copy; end

    [^b]: Footnote b.

        second paragraph of b

    ***

    Hard  
    break \*escaped\* text

    Last <span>inline</span> paragraph
    """#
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

    /// What the user does last counts, not a scroll that is still on its way.
    func testSomethingElseEndsAScroll() async throws {
        try await open((0 ..< 200).map { $0 % 50 == 0 ? "## Heading \($0)" : "Paragraph \($0) with some text." }.joined(separator: "\n\n"))
        // Off to a heading far below, and under way.
        let start = """
        const page = document.scrollingElement, sleep = (time) => new Promise((done) => setTimeout(done, time));
        page.scrollTo({ top: 0, behavior: 'instant' });
        nekox.caret.move('top');
        await sleep(50);
        nekox.caret.move('nextHeading', false);
        for (let i = 0; i < 500 && page.scrollTop < 40; i++) await sleep(4);
        if (page.scrollTop < 40 || nekox.caret.state().isSeen) throw new Error(`not under way: ${page.scrollTop}`);
        """
        let clicked = try await js(start + """
        const seen = [...document.querySelectorAll('p')].find((p) => p.getBoundingClientRect().top > 100), wanted = seen.innerText;
        const { left, top } = seen.getBoundingClientRect(), at = { bubbles: true, clientX: left + 5, clientY: top + 5, detail: 1 };
        for (const name of ['mousedown', 'mouseup', 'click']) seen.dispatchEvent(new MouseEvent(name, at));
        await sleep(1200);
        return [nekox.caret.state().text === wanted, nekox.caret.state().isSeen];
        """) as? [Bool]
        XCTAssertEqual(clicked, [true, true])
        let found = try await js(start + """
        const wanted = [...document.querySelectorAll('p')].find((p) => p.getBoundingClientRect().top > 100).innerText;
        nekox.search(wanted);
        await sleep(1200);
        const { text, isSeen } = nekox.caret.state();
        nekox.search('');
        return [text === wanted, isSeen];
        """) as? [Bool]
        XCTAssertEqual(found, [true, true])
        // As with the scroll bar, which says nothing but where the page is.
        for y in [4000, 200] {
            let dragged = try await js(start + """
            for (let i = 0; i < 10; i++) {
              page.scrollTo({ top: y, behavior: 'instant' });
              dispatchEvent(new Event('scroll'));
              await sleep(20);
            }
            await sleep(700);
            return nekox.caret.state().isSeen;
            """, ["y": y]) as? Bool
            XCTAssertEqual(dragged, true, "\(y)")
        }
    }

    /// One key right after another, before the page has said that it moved.
    func testAScrollThatFollowsAnotherOne() async throws {
        try await open((0 ..< 200).map { $0 % 20 == 0 ? "## Heading \($0)" : "Paragraph \($0) with some text." }.joined(separator: "\n\n"))
        let start = """
        const page = document.scrollingElement, sleep = (time) => new Promise((done) => setTimeout(done, time));
        const { caret } = nekox;
        caret.move('top');
        await sleep(100);
        """
        // To the start at once and on from there: that is still under way for what comes next.
        let found = try await js(start + """
        page.scrollTo({ top: 500, behavior: 'instant' });
        await sleep(100);
        caret.move('top');
        caret.move('nextHeading', false);
        for (let i = 0; i < 500 && page.scrollTop < 20; i++) await sleep(4);
        const wanted = [...document.querySelectorAll('p')].find((p) => p.getBoundingClientRect().top > 100).innerText;
        nekox.search(wanted);
        await sleep(1200);
        const { text } = caret.state();
        nekox.search('');
        return [text, wanted];
        """) as? [String]
        XCTAssertEqual(found?.first, found?.last)
        // Back again while it is on its way down.
        for time in [40, 80, 120, 200] {
            let back = try await js(start + """
            caret.move('nextHeading', true);
            await sleep(100);
            caret.move('nextHeading', false);
            await sleep(time);
            caret.move('previousHeading', false);
            await sleep(1200);
            return [caret.state().text, `${caret.state().isSeen}`];
            """, ["time": time]) as? [String]
            XCTAssertEqual(back, ["Heading 20", "true"], "after \(time) ms")
        }
    }

    func testTextRightInADetailsElement() async throws {
        try await open("<img src=\"banner.png\">\n\nfirst\n\n<details><summary>more</summary>\nright in it\n</details>")
        let banner = try await there()
        XCTAssertLessThan(banner.bottom - banner.top, 60, "not the margin of the page")
        try await move("down", "down")
        try await isAt("more")
        try await move("down")
        try await isAt("more")
        try await js("document.querySelector('details').open = true")
        try await wait { try await caret()?.count == 4 }
        try await move("down")
        let text = try await there()
        XCTAssertEqual(text.tag, "DETAILS")
        XCTAssertTrue(text.isMarked && text.isSeen)
        XCTAssertLessThan(text.bottom - text.top, 60)
    }

    func testTextWithoutAnElement() async throws {
        try await open("<script></script>hello")
        try await move("down", "up", "bottom", "down")
        let now = try await there()
        XCTAssertTrue(now.isMarked && now.isSeen)
    }

    func testAClickBesideAnItemInAList() async throws {
        try await open("- parent\n  - child 1\n  - child 2\n  - child 3\n\nend")
        try await js("""
        const list = document.querySelector('li ul'), { top, left } = list.children[2].getBoundingClientRect();
        list.dispatchEvent(new MouseEvent('click', { bubbles: true, detail: 1, clientX: left - 10, clientY: top + 8 }));
        """)
        try await wait { try await caret()?.isMarked == true }
        try await isAt("child 3")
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

    /// The field makes room for itself below one paragraph after the other, and the page stays as high as it was.
    func testTheBarGoesAlongWithTheField() async throws {
        try await open("# Title\n\none\n\ntwo\n\n- parent\n  - child 1\n  - child 2\n\nend")
        try await move("down")
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        for (key, text) in [("ArrowDown", "two"), ("ArrowDown", "parent"), ("ArrowDown", "child 1"), ("ArrowDown", "child 2"), ("ArrowDown", "end"), ("ArrowDown", "end"), ("ArrowUp", "child 2")] {
            try await Task.sleep(for: .milliseconds(60))
            try await js("nekox.notes.press(key)", ["key": key])
            try await Task.sleep(for: .milliseconds(60))
            let now = try await there()
            XCTAssertTrue(now.text.hasPrefix(text), "\(now.text) for \(text)")
            XCTAssertTrue(now.isMarked, text)
            let gap = try await js("return document.getElementById('nekox-note').getBoundingClientRect().top") as? Double
            XCTAssertEqual(try XCTUnwrap(gap), now.bottom + 8, accuracy: 9, text)
        }
        try await js("nekox.notes.press('Escape')")
        try await wait { controller.model.writing == nil }
        try await isAt("child 2")
    }

    func testANoteOnAFoldedDiagramUnfoldsIt() async throws {
        let tab = try await open("text\n\n<details open><summary>show</summary>\n\n```mermaid\nflowchart LR\nA --> B\n```\n\n</details>")
        try await wait { try await js("return !!document.querySelector('.diagram svg')") as? Bool == true }
        try await move("down", "down")
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        XCTAssertEqual(controller.model.writing?.anchor?.quote, "flowchart LR\nA --> B")
        try await js("nekox.notes.type('x'); nekox.notes.press('Enter')")
        try await wait { tab.notes?.all.count == 1 && controller.model.writing == nil }
        try await js("document.querySelector('details').open = false")
        try await wait { try await caret()?.text == "show" }
        controller.selectNote(tab.notes?.all.first?.id)
        try await wait { try await js("return document.querySelector('details').open") as? Bool == true }
        try await wait { try await caret()?.index == 2 }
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

    /// Into the editor and straight out again, from each paragraph.
    func testEveryParagraphIsWhereTheUserComesBack() async throws {
        let again = Self.kinds.replacing(/^---[^#]*/, with: "").replacingOccurrences(of: "[^a]", with: "[^c]").replacingOccurrences(of: "[^b]", with: "[^d]")
        let lines = ([Self.kinds] + Self.long.prefix(40) + [again]).joined(separator: "\n\n").components(separatedBy: "\n")
        let tab = try await open(lines.joined(separator: "\n"))
        // It loads the editor.
        await controller.edit(tab)
        try await js("nekox.editor.ex('q')")
        try await wait { !tab.isEditing && tab.load == nil }
        let found = try await js("""
        const { caret, editor } = nekox, page = document.scrollingElement, problems = [], begins = [];
        const { count } = caret.state();
        caret.move('top');
        for (let index = 0; index < count; index++) {
          for (let i = 0; caret.state().index < index && i < 500; i++) caret.move('down', true);
          const before = caret.state();
          if (before.index !== index) return { problems: [`${index} cannot be reached`], begins };
          editor.open(id);
          const view = editor.view(), { head } = view.state.selection.main, top = view.coordsAtPos(head)?.top ?? -1;
          const line = view.state.doc.lineAt(head).number;
          if (top < 0 || top > innerHeight - 10) problems.push(`line ${line} is not in the window`);
          editor.leave(id);
          const after = caret.state();
          if (after?.index !== index || !after.isSeen || !after.isMarked) problems.push(`${index} "${before.text}" on line ${line}: back at ${after?.index}`);
          begins.push(line);
        }
        return { problems, begins };
        """, ["id": tab.id]) as? [String: Any]
        XCTAssertEqual(found?["problems"] as? [String], [])
        let begins = try XCTUnwrap(found?["begins"] as? [Int])
        XCTAssertGreaterThan(begins.count, 150)
        // And the line is the right one.
        for text in ["First paragraph", "  <p>中文段落</p>", "  <p>R &lt; S</p>", "<div><p>P &amp; Q</p></div>", "  - deep two", "   const nested = 1;", "| r2 | same |", "const a = 1;", "    indented code", "flowchart LR", "y = 1", "x^2", "$$x^3 + y$$", "z^4", "> [!NOTE]", "> alert body", "> > - quoted item", "<summary>Opened</summary>", "in details two", "<li>html item one</li>", "raw pre", "Last <span>inline</span> paragraph"] {
            let own = lines.indices.filter { lines[$0] == text }.map { $0 + 1 }
            XCTAssertEqual(own.count, 2, text)
            XCTAssertTrue(own.allSatisfy(begins.contains), "\(text): \(own)")
        }
    }

    func testTheLinesOfHTMLAndFormulas() async throws {
        let blocks: [(String, [String])] = [
            ("text", ["P:0"]),
            (#"<p id="x"data-nekox-from="1"data-nekox-line="1">no space</p>"#, ["P:0"]),
            (#"<p data-nekox-line="0" data-nekox-from="0">with one</p>"#, ["P:0"]),
            ("<div title='a > b'class=\"c\">\n<p id='y'data-nekox-from=0>inside</p>\n</div>", ["DIV:0", "P:1"]),
            ("\\[\nx^2\n\\]", ["SECTION:0"]),
            ("\\[x^3\\]", ["SECTION:0"]),
            ("\\[\nx^4\n\\] (1)", ["SECTION:0"]),
            ("- item\n\n  \\[\n  x^5\n  \\]", ["UL:0", "LI:0", "P:0", "SECTION:2"]),
            ("$$\nx^6\n$$ (2)", ["SECTION:0"]),
            ("end", ["P:0"]),
        ]
        try await open(blocks.map(\.0).joined(separator: "\n\n"))
        let found = try await js("return nekox.inside.current.blocks.map((block) => block.marks.map(({ element, line }) => `${element.tagName}:${line - block.line}`))") as? [[String]]
        XCTAssertEqual(found, blocks.map(\.1))
        var line = 0
        let begins = blocks.map { text, _ in
            defer { line += text.components(separatedBy: "\n").count + 1 }
            return line
        }
        let starts = try await js("return nekox.inside.current.blocks.map((block) => block.line)") as? [Int]
        XCTAssertEqual(starts, begins)
        let left = try await js("return [...document.querySelectorAll('*')].flatMap((e) => e.getAttributeNames()).filter((name) => name.startsWith('data-nekox')).length") as? Int
        XCTAssertEqual(left, 0)
    }

    func testTheCursorOnALineThatIsNotShown() async throws {
        let text = "---\ndup: 1\ndup: 1\ndup: 1\n---\n\nBefore\n\n```js\n\n\nconst a = 1;\n```\n\nsecond\nline\n\n<div>\n<p>A &amp; B</p>\n</div>\n\nafter"
        let tab = try await open(text)
        await controller.edit(tab)
        try await js("nekox.editor.ex('q')")
        try await wait { !tab.isEditing && tab.load == nil }
        for (line, wanted) in [(1, 0), (4, 0), (7, 1), (9, 2), (10, 2), (12, 2), (13, 2), (15, 3), (16, 3), (19, 4), (20, 4), (22, 5)] {
            let index = try await js("""
            nekox.caret.move(line > 10 ? 'top' : 'bottom');
            nekox.editor.open(id);
            const view = nekox.editor.view();
            view.dispatch({ selection: { anchor: view.state.doc.line(line).from }, scrollIntoView: true });
            nekox.editor.leave(id);
            return nekox.caret.state().index;
            """, ["id": tab.id, "line": line]) as? Int
            XCTAssertEqual(index, wanted, "line \(line)")
        }
        let starts = try await js("return nekox.inside.current.blocks.map((block) => block.line)") as? [Int]
        XCTAssertEqual(starts, [0, 6, 8, 14, 17, 21])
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

    /// The file changes while another tab is in front.
    func testItStaysInPlaceBehindAnotherTab() async throws {
        let tab = try await open(Self.long.joined(separator: "\n\n"))
        for (index, text) in [(60, "Paragraph 60 with some text."), (0, "Paragraph 0 with some text.")] {
            try await js("nekox.caret.move('top'); for (let i = 0; i < 500 && nekox.caret.state().text !== text; i++) nekox.caret.move('down', true)", ["text": text])
            try await isAt(text)
            let top = try await there().top
            try await open("# B", at: "/w/b.md")
            try await wait { try await caret()?.text == "B" }
            let more = (0 ..< 40).map { "New \(index) \($0)" } + Self.long
            await files.set(more.joined(separator: "\n\n"), at: "/w/a.md")
            await controller.refresh(tab)
            controller.select(tab)
            try await wait { try await caret()?.text == text }
            // What comes of the scrolling comes later.
            try await Task.sleep(for: .milliseconds(150))
            try await isAt(text)
            let now = try await there().top
            XCTAssertEqual(now, top, accuracy: 1.5)
        }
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
