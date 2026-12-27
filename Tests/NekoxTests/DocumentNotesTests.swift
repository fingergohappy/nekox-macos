import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

/// Notes in the window with a real web view, off screen. Nothing is sent to an agent: a list takes the messages.
@MainActor
final class DocumentNotesTests: XCTestCase {
    private actor Files {
        var texts: [String: String] = [:]
        private var problem: DocumentError?
        private var isHeld = false
        func set(_ text: String, at path: String) { texts[path] = text }
        func fail(_ problem: DocumentError?) { self.problem = problem }
        func hold(_ isHeld: Bool) { self.isHeld = isHeld }
        /// Like Axon, which gives the path without "~".
        func load(_ location: DocumentLocation, _ known: String?) async throws -> LoadedDocument {
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            if let problem { throw problem }
            guard case let .file(host, asked) = location else { throw DocumentError.notFound }
            let path = asked.hasPrefix("~/") ? "/w/" + asked.dropFirst(2) : asked
            guard let text = texts[path] else { throw DocumentError.notFound }
            let version = String(text.hashValue)
            return LoadedDocument(location: .file(hostID: host, path: path), version: version, text: version == known ? nil : text)
        }
        func save(_ location: DocumentLocation, _ text: String) -> String {
            if case let .file(_, path) = location { texts[path] = text }
            return String(text.hashValue)
        }
    }

    private struct Sent: Equatable { var session, text, id: String }

    private let files = Files()
    private var folder: URL!
    private var controller: DocumentWindowController!
    private var sent: [Sent] = []
    /// What the next attempts come to.
    private var answers: [DocumentNotesError?] = []
    private var asked = 0
    private let claude = DocumentAgent(id: "h:p-1", name: "axon-rename", hostID: "h", icon: .claude)
    private let codex = DocumentAgent(id: "h:p-2", name: "review", hostID: "h", icon: .codex)
    private var senders: Set<String> = ["h:p-1"]
    private var known: Set<String> = ["h:p-1", "h:p-2"]
    private var askedFor: [Set<String>] = []
    /// Runs while a message is on its way.
    private var whileSending: (() -> Void)?
    private var notesFolder: URL { folder.appending(path: "Notes") }
    private var plan: DocumentLocation { .file(hostID: "h", path: "/w/plan.md") }

    private static let before = """
    # 手机重连变慢的处理方案

    首次断开后重连要 8 到 12 秒，主要耗在依次尝试三个地址上。每个地址要等 4 秒超时才换下一个。

    ## 做法

    - 同时尝试所有地址，先连上的那个留下，其余取消。
    - 记住上次成功的地址，下次先连它。
    - 断开后立即重试一次，失败再按 1、2、4 秒退避。

    ## 影响范围

    只改手机端的连接部分，电脑端不动。旧版本的手机不受影响。

    ```swift
    let winner = try await race(candidates)
    ```

    预计改 3 个文件，加 4 个测试。
    """

    private static let after = """
    # 手机重连变慢的处理方案

    首次断开后重连要 8 到 12 秒（20 次实测，中位数 9.4 秒），主要耗在依次尝试三个地址上。

    ## 做法

    - 同时尝试所有地址，先连上的那个留下。其余的在握手完成前就取消，不会收到消息。
    - 记住上次成功的地址，下次先连它。

    ## 影响范围

    只改手机端的连接部分，电脑端不动。1.0.4 之前的手机不受影响。

    ```swift
    let winner = try await race(candidates)
    ```

    预计改 3 个文件，加 4 个测试。
    """

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox-notes-\(UUID().uuidString)", directoryHint: .isDirectory)
        makeController()
    }

    override func tearDown() async throws {
        controller.close()
        controller = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeController() {
        controller = DocumentWindowController(
            theme: ThemeRegistry(), autosaveName: nil, refreshInterval: .seconds(3600),
            drafts: DocumentDrafts(folder: folder.appending(path: "Drafts")), notes: DocumentNotesStore(folder: folder.appending(path: "Notes")),
            source: { [files] in
                DocumentSource(load: { try await files.load($0, $1) }, list: { _, _ in [] }, save: { location, text, _ in await files.save(location, text) })
            }
        )
        controller.takesKeyboard = false
        controller.askForAgent = { [weak self] _ in self?.asked += 1 }
        var agents = DocumentAgents()
        agents.all = { [claude, codex] in [claude, codex] }
        agents.senders = { [weak self] _ in self?.senders ?? [] }
        agents.asked = { [weak self] in self?.known ?? [] }
        agents.ask = { [weak self] in self?.askedFor.append($0) }
        agents.session = { key throws(DocumentNotesError) in "session-of-\(key)" }
        agents.send = { [weak self] session, text, id throws(DocumentNotesError) in
            guard let self else { throw .noAgent }
            sent.append(Sent(session: session, text: text, id: id))
            await Task.yield()
            whileSending?()
            if !answers.isEmpty, let error = answers.removeFirst() { throw error }
            return true
        }
        controller.agents = agents
    }

    private func open(_ text: String? = nil, at path: String = "/w/plan.md") async throws -> DocumentTab {
        if let text { await files.set(text, at: path) }
        controller.open(.file(hostID: "h", path: path))
        controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let tab = try XCTUnwrap(controller.model.selected)
        try await wait { tab.hasContent && tab.notes != nil }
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
    private func ranges(_ group: String) async throws -> [String] { try await js("return nekox.notes.ranges(group)", ["group": group]) as? [String] ?? [] }

    private func select(_ text: String) async throws {
        try await js("""
        const walker = document.createTreeWalker(document.querySelector('article'), NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const at = walker.currentNode.data.indexOf(text);
          if (at >= 0) return getSelection().setBaseAndExtent(walker.currentNode, at, walker.currentNode, at + text.length);
        }
        throw new Error('not there');
        """, ["text": text])
    }

    private func write(_ words: String, on quote: String?, in tab: DocumentTab) async throws {
        if let quote { try await select(quote) }
        let count = tab.notes?.all.count ?? 0
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        try await js("nekox.notes.type(text); nekox.notes.press('Enter')", ["text": words])
        try await wait { tab.notes?.all.count == count + 1 && controller.model.writing == nil }
    }

    private func change(_ text: String, in tab: DocumentTab) async throws {
        await files.set(text, at: "/w/plan.md")
        await controller.refresh(tab)
        // What the page has found comes as a message.
        try await js("return 0")
        try await Task.sleep(for: .milliseconds(50))
    }

    private func send(_ tab: DocumentTab) async throws {
        controller.perform(.sendNotes)
        try await wait { tab.notes?.isSending == false }
        await controller.place(tab)
    }

    private func writeFour(in tab: DocumentTab) async throws {
        try await write("写清楚从哪个版本开始", on: "旧版本的手机不受影响", in: tab)
        try await write("这个耗时是实测的吗？贴一下数据", on: "主要耗在依次尝试三个地址上", in: tab)
        try await write("在地铁里会不会一直重试，很耗电", on: "断开后立即重试一次", in: tab)
        try await write("两个几乎同时连上怎么办？会不会收到两份消息", on: "先连上的那个留下", in: tab)
    }

    // MARK: Writing

    func testWritingNotes() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        let before = try await js("return document.querySelector('article').outerHTML") as? String
        try await writeFour(in: tab)
        XCTAssertEqual(notes.open.map(\.anchor.quote), ["主要耗在依次尝试三个地址上", "先连上的那个留下", "断开后立即重试一次", "旧版本的手机不受影响"], "as in the document")
        XCTAssertEqual(notes.open.map(\.line), [3, 7, 9, 13])
        XCTAssertEqual(notes.current?.anchor.quote, "先连上的那个留下")
        let marked = try await [ranges("open").count, ranges("current").count]
        XCTAssertEqual(marked, [3, 1])
        XCTAssertTrue(sent.isEmpty)
        // The document has its room back, and nothing was put in it.
        let after = try await js("return document.querySelector('article').outerHTML.replaceAll(' style=\"\"', '')") as? String
        XCTAssertEqual(before, after)

        // Esc, and one without words, leave nothing.
        for key in ["Escape", "Enter"] {
            controller.perform(.note)
            try await wait { controller.model.writing != nil }
            try await js("nekox.notes.press(key)", ["key": key])
            try await wait { controller.model.writing == nil }
        }
        XCTAssertEqual(notes.all.count, 4)

        controller.perform(.editNote)
        try await wait { controller.model.writing != nil }
        let text = try await js("return nekox.notes.writing().text") as? String
        XCTAssertEqual(text, "两个几乎同时连上怎么办？会不会收到两份消息")
        try await js("nekox.notes.type('换个说法'); nekox.notes.press('Enter')")
        try await wait { notes.current?.text == "换个说法" }
        controller.perform(.deleteNote)
        XCTAssertEqual(notes.all.count, 3)
        XCTAssertEqual(notes.current?.anchor.quote, "断开后立即重试一次", "the next one")
    }

    func testAParagraphWithoutASelection() async throws {
        let tab = try await open(Self.before)
        try await js("document.querySelectorAll('li')[1].click()")
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        XCTAssertEqual(controller.model.writing?.anchor?.quote, "记住上次成功的地址，下次先连它。")
        // The field is below it, and the next paragraph is below the field.
        let order = try await js("""
        const box = (e) => e.getBoundingClientRect();
        const [, second, third] = document.querySelectorAll('li'), field = box(document.getElementById('nekox-note'));
        return box(second).bottom <= field.top && field.bottom <= box(third).top;
        """) as? Bool
        XCTAssertEqual(order, true)
        try await js("nekox.notes.press('ArrowDown')")
        try await wait { controller.model.writing?.anchor?.quote == "断开后立即重试一次，失败再按 1、2、4 秒退避。" }
        // Another tab: what is written so far stays.
        try await js("nekox.notes.type('半句')")
        try await wait { controller.model.writing?.text == "半句" }
        _ = try await open("# B", at: "/w/b.md")
        XCTAssertEqual(tab.notes?.all.map(\.text), ["半句"])
        let isGone = try await js("return !document.getElementById('nekox-note') && nekox.notes.writing() === null") as? Bool
        XCTAssertEqual(isGone, true)
    }

    func testAHalfWrittenNoteSurvivesTheEndOfTheAppAndOfTheWebProcess() async throws {
        let tab = try await open(Self.before)
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        try await js("nekox.notes.type('半句')")
        try await wait { controller.model.writing?.text == "半句" }
        controller.finishNotes()
        XCTAssertEqual(try stored().notes.map(\.text), ["半句"])

        controller.perform(.editNote)
        try await wait { controller.model.writing != nil }
        try await js("nekox.notes.type('整句')")
        try await wait { controller.model.writing?.text == "整句" }
        let page = try XCTUnwrap(controller.page)
        page.webViewWebContentProcessDidTerminate(page.webView)
        XCTAssertNil(controller.model.writing)
        XCTAssertNil(controller.heldKeys)
        XCTAssertEqual(tab.notes?.all.map(\.text), ["整句"])
        // The new page has the notes too.
        try await wait { controller.page !== page && tab.notesPage === controller.page }
        try await wait { try await ranges("current").count == 1 }
    }

    func testTheKeys() {
        var keys = DocumentKeys()
        func read(_ code: Int, _ mods: NSEvent.ModifierFlags = [], editing: Bool = false, writing: Bool = false, note: Bool = false) -> DocumentKeys.Outcome {
            keys.read(KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods, characters: "中"), isTyping: false, isEditing: editing, isWriting: writing, hasNote: note, time: 0)
        }
        XCTAssertEqual(read(kVK_ANSI_C), .command(.note))
        XCTAssertEqual(read(kVK_ANSI_E), .command(.edit))
        XCTAssertEqual(read(kVK_ANSI_X), .ignored)
        XCTAssertEqual(read(kVK_ANSI_E, note: true), .command(.editNote))
        XCTAssertEqual(read(kVK_ANSI_X, note: true), .command(.deleteNote))
        XCTAssertEqual(read(kVK_ANSI_I, note: true), .command(.edit))
        XCTAssertEqual(read(kVK_Return, [.command]), .command(.sendNotes))
        XCTAssertEqual(read(kVK_ANSI_C, [.command]), .ignored, "copies")
        for code in [kVK_ANSI_C, kVK_ANSI_N, kVK_ANSI_X, kVK_ANSI_E, kVK_ANSI_B, kVK_ANSI_A, kVK_Return, kVK_Escape] {
            XCTAssertEqual(read(code, writing: true, note: true), .ignored)
            XCTAssertEqual(read(code, editing: true, note: true), .ignored)
        }
        for mods in [[.command], [.control]] as [NSEvent.ModifierFlags] { XCTAssertEqual(read(kVK_Return, mods, writing: true), .command(.keepNote)) }
        XCTAssertEqual(read(kVK_Return, [.command], editing: true), .ignored)
        XCTAssertEqual(read(kVK_ANSI_Z, [.command]), .command(.restoreNote))
        XCTAssertEqual(read(kVK_ANSI_Z, [.command], writing: true), .ignored)
        XCTAssertEqual(read(kVK_ANSI_Z, [.command], editing: true), .ignored)
        // In the find field they are not for the notes.
        for code in [kVK_Return, kVK_ANSI_Z] {
            let snapshot = KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: [.command])
            XCTAssertEqual(keys.read(snapshot, isTyping: true, time: 0), .ignored)
        }
    }

    func testGoingThroughThem() async throws {
        let filler = (0 ..< 60).map { "第 \($0) 段，内容。" }.joined(separator: "\n\n")
        let tab = try await open(Self.before + "\n\n" + filler)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "第 5 段", in: tab)
        try await write("二", on: "第 50 段", in: tab)
        controller.perform(.endFind)
        XCTAssertNil(notes.currentID)
        try await js("document.scrollingElement.scrollTop = 0")
        controller.perform(.findStep(1))
        try await wait { notes.current?.text == "一" }
        controller.perform(.findStep(1))
        try await wait { notes.current?.text == "二" }
        try await wait { try await js("return document.scrollingElement.scrollTop") as? Double ?? 0 > 500 }
        controller.perform(.findStep(1))
        XCTAssertEqual(notes.current?.text, "一", "around the end")

        // With a search, n and N are for that.
        controller.perform(.find)
        controller.find("内容")
        try await wait { controller.model.match.count == 60 }
        controller.perform(.confirmFind)
        let index = controller.model.match.index
        controller.perform(.findStep(1))
        try await wait { controller.model.match.index == index + 1 }
        XCTAssertEqual(notes.current?.text, "一")
        controller.perform(.endFind)
        XCTAssertNotNil(notes.currentID, "the first Esc ends the search")
    }

    func testTheLinesOfTheSource() async throws {
        let tab = try await open("""
        ---
        title: x
        ---

        # A *title*

        first line
        second **bold** line
        third line

        1. one

           inner paragraph
        2. two
           - deep

        | a | b |
        |---|---|
        | r1 | x |
        | r2 | y |

        ```js
        const one = 1;
        const zwei = 2;
        ```

        <details><summary>s</summary>

        folded text

        </details>

        $$x^2 + y$$

        ```mermaid
        flowchart LR
        A --> B
        ```
        """)
        for (quote, line) in [("title", 2), ("A ", 5), ("second", 8), ("third line", 9), ("inner paragraph", 13), ("deep", 15), ("r2", 20), ("zwei", 24), ("folded text", 29)] {
            try await write("?", on: quote, in: tab)
            XCTAssertEqual(tab.notes?.current?.line, line, quote)
        }
        // What is drawn is quoted with its source.
        try await wait { try await js("return document.querySelectorAll('.diagram svg, .math-block .katex').length") as? Int == 2 }
        try await js("getSelection().removeAllRanges(); document.querySelector('.mermaid-source').dispatchEvent(new MouseEvent('click', { bubbles: true }))")
        try await write("?", on: nil, in: tab)
        XCTAssertEqual(tab.notes?.current?.anchor.quote, "flowchart LR\nA --> B")
        XCTAssertEqual(tab.notes?.current?.line, 36)
    }

    // MARK: After a change

    func testWhatTheAgentHasDone() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await writeFour(in: tab)
        try await send(tab)
        XCTAssertEqual(notes.sendCount, 0)
        XCTAssertEqual(notes.open.map(\.phase), [.sent, .sent, .sent, .sent])
        try await change(Self.after, in: tab)
        XCTAssertEqual(notes.open.map(\.text), ["在地铁里会不会一直重试，很耗电"])
        XCTAssertEqual(notes.open.first?.isLost, true)
        XCTAssertEqual(notes.done.map(\.text), ["这个耗时是实测的吗？贴一下数据", "两个几乎同时连上怎么办？会不会收到两份消息", "写清楚从哪个版本开始"])
        controller.selectNote(nil)
        try await wait { try await ranges("done").count == 3 }
        let green = try await ranges("done")
        XCTAssertEqual(green, ["20 次实测，中位数 9.4 秒", "其余的在握手完成前就取消，不会收到消息", "1.0.4 之前"])

        // The old text again: not done after all.
        try await change(Self.before, in: tab)
        XCTAssertEqual(notes.open.count, 4)
        XCTAssertTrue(notes.open.allSatisfy { $0.phase == .sent && !$0.isLost })

        // Only the place has changed.
        try await change("新的开头。\n\n" + Self.before.replacingOccurrences(of: "每个地址要等", with: "每个地址\n要等"), in: tab)
        XCTAssertEqual(notes.open.map(\.line), [5, 10, 12, 16])
        XCTAssertTrue(notes.done.isEmpty)
    }

    func testANoteThatIsNotSentIsNeverDone() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await writeFour(in: tab)
        for text in [Self.after, "# 别的\n\n完全不同的内容。", "", Self.after, Self.before] {
            try await change(text, in: tab)
            XCTAssertTrue(notes.done.isEmpty)
            XCTAssertTrue(notes.all.allSatisfy { $0.phase == .draft })
        }
        XCTAssertTrue(notes.all.allSatisfy { !$0.isLost }, "all are found again")
        try await change(Self.after, in: tab)
        XCTAssertEqual(notes.open.filter(\.isLost).map(\.anchor.quote), ["断开后立即重试一次", "旧版本的手机不受影响"])
    }

    func testTheUsersOwnEditingIsNoAnswer() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("?", on: "先连上的那个留下", in: tab)
        try await send(tab)
        await controller.edit(tab)
        XCTAssertTrue(tab.isEditing)
        try await js("nekox.editor.press('g', 'g'); nekox.editor.view().dispatch({ changes: { from: 0, to: nekox.editor.view().state.doc.length, insert: '# x' } })")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(notes.open.map(\.phase), [.sent])
        await controller.leave(tab, discarding: true)
        try await js("return 0")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(notes.open.map(\.isLost), [false])
        XCTAssertEqual(notes.open.map(\.phase), [.sent])
    }

    // MARK: Sending

    func testTheMessage() async throws {
        let tab = try await open(Self.before)
        try await write("贴一下数据\n最好有中位数", on: "主要耗在依次尝试三个地址上", in: tab)
        try await write("怎么办？", on: "先连上的那个留下", in: tab)
        try await send(tab)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.session, "session-of-h:p-1")
        let text = try XCTUnwrap(sent.first?.text)
        XCTAssertTrue(text.contains("h:/w/plan.md"))
        XCTAssertTrue(text.contains("\n> 主要耗在依次尝试三个地址上\n\n贴一下数据\n最好有中位数\n"))
        XCTAssertTrue(text.contains("1. ") && text.contains("2. ") && text.contains("3") && text.contains("7"))
        XCTAssertFalse(text.hasPrefix("/") || text.hasPrefix("!"), "Axon would take it for a command")

        var note = try XCTUnwrap(tab.notes?.all.first)
        note.text = "a\u{1B}[201~b\u{7}"
        note.isLost = true
        let odd = DocumentNotes.message(for: [note], in: .copy(url: "/v1/media/1", name: "plan.md"))
        XCTAssertTrue(odd.contains("plan.md") && odd.hasSuffix("a[201~b"))
    }

    func testAMessageGoesOutOnce() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        // Again and again, before there is an answer.
        for _ in 0 ..< 5 { controller.sendNotes() }
        try await wait { !notes.isSending }
        controller.sendNotes()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(sent.count, 1)

        // The answer is lost. The same message goes out again, also with another note since.
        answers = [.unclear("timeout"), .unclear("timeout"), nil]
        try await write("二", on: "记住上次成功的地址", in: tab)
        try await send(tab)
        XCTAssertEqual(notes.problem, .unclear("timeout"))
        XCTAssertEqual(notes.sendCount, 1)
        let id = try XCTUnwrap(notes.all.first { $0.text == "二" }?.id)
        XCTAssertFalse(notes.remove(id), "not while nobody knows")
        try await write("三", on: "预计改 3 个文件", in: tab)
        try await send(tab)
        try await send(tab)
        XCTAssertNil(notes.problem)
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(Set(sent[1...].map(\.id)).count, 1)
        XCTAssertEqual(Set(sent[1...].map(\.text)).count, 1)
        XCTAssertNotEqual(sent[0].id, sent[1].id)
        XCTAssertFalse(sent[3].text.contains("三"))
        XCTAssertEqual(notes.drafts.map(\.text), ["三"])
        try await send(tab)
        XCTAssertEqual(sent.count, 5)
        XCTAssertTrue(sent[4].text.contains("三") && !sent[4].text.contains("二"))
    }

    func testANoToTheSecondAttemptSaysNothingAboutTheFirst() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        answers = [.unclear("timeout"), .refused("session not found")]
        try await send(tab)
        try await send(tab)
        XCTAssertEqual(notes.problem, .unclear("session not found"))
        XCTAssertNotNil(notes.batch)
        XCTAssertTrue(notes.drafts.isEmpty)
        // The user gives up on it.
        controller.dropBatch()
        XCTAssertEqual(notes.drafts.map(\.text), ["一"])
        XCTAssertNil(notes.problem)
        try await send(tab)
        XCTAssertEqual(Set(sent.map(\.id)).count, 2)
        XCTAssertEqual(sent.count, 3)
    }

    func testAChangeWhileNobodyKnowsWhetherItArrived() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        answers = [.unclear("timeout"), nil]
        try await send(tab)
        try await change(Self.after, in: tab)
        XCTAssertEqual(notes.open.map(\.phase), [.pending])
        try await send(tab)
        XCTAssertEqual(notes.done.map(\.text), ["一"], "it had arrived, and this was the answer to it")
    }

    func testAfterARestart() async throws {
        var tab = try await open(Self.before)
        try await write("一", on: "先连上的那个留下", in: tab)
        try await write("二", on: "旧版本的手机不受影响", in: tab)
        controller.close()
        makeController()
        tab = try await open()
        XCTAssertEqual(tab.notes?.open.map(\.text), ["一", "二"])
        try await wait { try await ranges("open").count == 2 }

        // The app ends in the middle of it.
        answers = [.unclear("gone")]
        try await send(tab)
        controller.close()
        makeController()
        await files.set(Self.after, at: "/w/plan.md")
        tab = try await open()
        let notes = try XCTUnwrap(tab.notes)
        XCTAssertNotNil(notes.problem)
        XCTAssertEqual(notes.sendCount, 2)
        XCTAssertEqual(notes.open.map(\.phase), [.pending, .pending])
        try await send(tab)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0], sent[1])
        XCTAssertEqual(notes.done.count, 2)

        // Only the user can read the file.
        var names: [String] = []
        // Another one is there while it is written.
        try await wait {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Notes").path)
            return names.count == 1
        }
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "Notes/\(names[0])").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let text = await files.texts["/w/plan.md"]
        XCTAssertEqual(text, Self.after)
    }

    func testARefusedMessage() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        answers = [.refused("agent waiting or unavailable"), nil]
        try await send(tab)
        XCTAssertEqual(notes.problem, .refused("agent waiting or unavailable"))
        XCTAssertNil(notes.batch)
        XCTAssertEqual(notes.drafts.map(\.text), ["一"])
        controller.choose(codex)
        try await send(tab)
        XCTAssertEqual(sent.map(\.session), ["session-of-h:p-1", "session-of-h:p-2"])
        XCTAssertNil(notes.problem)

        // Nothing goes out that could not be kept.
        try await write("二", on: "记住上次成功的地址", in: tab)
        DocumentNotesStore(folder: folder).finish()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.appending(path: "Notes").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.appending(path: "Notes").path) }
        try await send(tab)
        XCTAssertEqual(notes.problem, .notStored)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(notes.drafts.map(\.text), ["二"])
    }

    func testTheAgentIsNotGuessed() async throws {
        senders = []
        let tab = try await open(Self.before)
        try await write("一", on: "先连上的那个留下", in: tab)
        for unclear in [[], ["h:p-1", "h:p-2"], ["h:closed"]] as [Set<String>] {
            senders = unclear
            XCTAssertNil(controller.model.agent(for: tab))
            controller.perform(.sendNotes)
        }
        XCTAssertEqual(asked, 3)
        XCTAssertTrue(sent.isEmpty)
        controller.choose(codex)
        XCTAssertEqual(controller.model.agent(for: tab), codex)
        XCTAssertTrue(sent.isEmpty, "to choose is not to send")
        senders = ["h:p-1"]
        XCTAssertEqual(controller.model.agent(for: tab), codex, "the user knows better")
    }

    func testWhoHasSentADocument() {
        let model = PaneDocumentsModel(), file = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        model.add([SentDocument(id: "1", name: "a.md", url: "/v1/media/1", date: .now, source: file)], to: "h:p-1")
        model.add([SentDocument(id: "2", name: "a.md", url: "/v1/media/2", date: .now)], to: "h:p-2")
        XCTAssertEqual(model.senders(of: file), ["h:p-1"])
        XCTAssertEqual(model.senders(of: .copy(url: "/v1/media/2", name: "a.md")), ["h:p-2"])
        XCTAssertEqual(model.senders(of: .file(hostID: "h", path: "/w/b.md")), [])
    }

    // MARK: The disk

    private func stored(_ location: DocumentLocation? = nil) throws -> DocumentNotesStore.Content {
        try DocumentNotesStore(folder: notesFolder).content(of: location ?? plan)
    }

    private func allowWriting(_ isAllowed: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: isAllowed ? 0o700 : 0o500], ofItemAtPath: notesFolder.path)
    }

    func testNotesThatCouldNotBeStored() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        try await wait { try stored().notes.count == 1 }
        allowWriting(false)
        defer { allowWriting(true) }
        try await write("二", on: "记住上次成功的地址", in: tab)
        try await wait { notes.problem == .notStored }
        XCTAssertEqual(try stored().notes.count, 1)
        // With the next change.
        allowWriting(true)
        try await write("三", on: "预计改 3 个文件", in: tab)
        try await wait { notes.problem == nil }
        XCTAssertEqual(try stored().notes.map(\.text), ["一", "二", "三"])

        // It arrived, but the disk does not know that yet.
        whileSending = { [weak self] in self?.allowWriting(false) }
        try await send(tab)
        whileSending = nil
        try await wait { notes.problem == .notStored }
        XCTAssertNil(notes.batch)
        XCTAssertNotNil(try stored().batch)
        // Not even a closed tab loses it.
        controller.closeSelectedTab()
        allowWriting(true)
        controller.finishNotes()
        XCTAssertNil(try stored().batch)
        XCTAssertEqual(try stored().notes.map(\.phase), [.sent, .sent, .sent])
    }

    func testNotesThatCannotBeReadAreNotReplaced() async throws {
        var content = DocumentNotesStore.Content()
        content.notes = [DocumentNote(text: "以前的", anchor: .init(quote: "做法", units: ["做法"], offset: 0, length: 2, before: "", after: "", place: 0))]
        try DocumentNotesStore(folder: notesFolder).keepNow(content, of: plan)
        let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: notesFolder.path).first)
        let file = notesFolder.appending(path: name)
        let data = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        XCTAssertEqual(notes.problem, .notStored)
        // It can be seen without a note.
        try await wait { controller.noteViews?.footerHeight.constant == DocumentNoteViews.footerHeight }
        try await write("新的", on: "先连上的那个留下", in: tab)
        try await send(tab)
        XCTAssertTrue(sent.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertEqual(try Data(contentsOf: file), data)
        await controller.refresh(tab)
        try await wait { notes.problem == nil }
        XCTAssertEqual(Set(notes.all.map(\.text)), ["以前的", "新的"])
        // The file is written a moment later.
        try await wait { Set(try stored().notes.map(\.text)) == ["以前的", "新的"] }
    }

    func testOneFileWithTwoNames() async throws {
        // From when the other name had notes of its own, with a message under way for each.
        let alias = DocumentLocation.file(hostID: "h", path: "~/plan.md")
        func content(_ text: String, _ quote: String) -> DocumentNotesStore.Content {
            var content = DocumentNotesStore.Content()
            content.notes = [DocumentNote(id: text, text: text, phase: .pending, anchor: .init(quote: quote, units: [quote], offset: 0, length: quote.count, before: "", after: "", place: 0))]
            content.batch = DocumentNotesBatch(id: "m-\(text)", paneKey: "h:p-1", sessionID: "s", notes: [text], text: text)
            return content
        }
        let store = DocumentNotesStore(folder: notesFolder)
        try store.keepNow(content("别名", "做法"), of: alias)
        try store.keepNow(content("本名", "影响范围"), of: plan)

        let first = try await open(Self.before)
        XCTAssertEqual(first.notes?.all.map(\.text), ["本名"])
        let second = try await open(at: "~/plan.md")
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.location, alias, "the other tab has the name")
        let notes = try XCTUnwrap(second.notes)
        XCTAssertTrue(first.notes === notes)
        XCTAssertEqual(notes.all.map(\.text), ["本名", "别名"])
        XCTAssertEqual(try stored(alias), .init())
        XCTAssertEqual(try stored().notes.count, 2)
        // Neither message is forgotten, and each keeps its ID.
        try await send(second)
        try await send(second)
        XCTAssertEqual(sent.map(\.id), ["m-本名", "m-别名"])
        XCTAssertNil(notes.batch)

        try await write("三", on: "先连上的那个留下", in: second)
        controller.select(first)
        try await wait { try await ranges("current") == ["先连上的那个留下"] }
        controller.close(first)
        await controller.refresh(second)
        try await wait { second.location == plan }
        XCTAssertTrue(second.notes === notes)
        controller.finishNotes()
        XCTAssertEqual(try stored().notes.map(\.text), ["本名", "别名", "三"])
    }

    private var alias: DocumentLocation { .file(hostID: "h", path: "~/plan.md") }

    private func file(of location: DocumentLocation, with content: DocumentNotesStore.Content) throws -> URL {
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: notesFolder.path)) ?? [])
        try DocumentNotesStore(folder: notesFolder).keepNow(content, of: location)
        let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: notesFolder.path).first { !before.contains($0) })
        return notesFolder.appending(path: name)
    }

    private func underWay(_ text: String, on quote: String) -> DocumentNotesStore.Content {
        var content = DocumentNotesStore.Content()
        content.notes = [DocumentNote(id: text, text: text, phase: .pending, anchor: .init(quote: quote, units: [quote], offset: 0, length: quote.count, before: "", after: "", place: 0))]
        content.batch = DocumentNotesBatch(id: "m-\(text)", paneKey: "h:p-1", sessionID: "s", notes: [text], text: text)
        return content
    }

    func testAnotherNameThatCannotBeReadYet() async throws {
        let file = try file(of: alias, with: underWay("别名", on: "做法"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        await files.set(Self.before, at: "/w/plan.md")
        let tab = try await open(at: "~/plan.md")
        XCTAssertEqual(tab.notes?.isEmpty, true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // The first load can still be at its end.
        try await wait { await self.controller.refresh(tab) }
        XCTAssertEqual(tab.notes?.all.map(\.text), ["别名"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testWhatIsDoneDoesNotComeBackFromAnotherName() async throws {
        var content = underWay("在途", on: "做法")
        content.notes.append(DocumentNote(id: "要删", text: "要删", anchor: .init(quote: "影响范围", units: ["影响范围"], offset: 0, length: 4, before: "", after: "", place: 9)))
        // Once the disk takes nothing, and once it takes the notes but does not let go of the old file.
        for isLocked in [false, true] {
            let file = try file(of: alias, with: content)
            if isLocked { try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path) } else { allowWriting(false) }
            defer {
                allowWriting(true)
                try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
            }
            await files.set(Self.before, at: "/w/plan.md")
            var tab = try await open(at: "~/plan.md")
            XCTAssertEqual(tab.notes?.all.count, 2)
            allowWriting(true)
            tab.notes?.remove("要删")
            try await send(tab)
            XCTAssertEqual(sent.last?.id, "m-在途")
            XCTAssertNil(tab.notes?.batch)
            try await wait { await self.controller.refresh(tab) }
            controller.close()
            makeController()
            tab = try await open(at: "~/plan.md")
            XCTAssertEqual(tab.notes?.all.map(\.text), ["在途"], "locked: \(isLocked)")
            XCTAssertEqual(tab.notes?.open.map(\.phase), [.sent])
            XCTAssertNil(tab.notes?.batch)
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
            try await wait { await self.controller.refresh(tab) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            tab.notes?.remove("在途")
            controller.close()
            makeController()
        }
    }

    func testAMessageThatTurnsUpWhileAnotherIsSent() async throws {
        let file = try file(of: plan, with: underWay("旧的", on: "做法"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("新的", on: "先连上的那个留下", in: tab)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try await send(tab)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(notes.batch?.id, "m-旧的")
        XCTAssertEqual(notes.drafts.map(\.text), ["新的"])
        guard case .unclear = notes.problem else { return XCTFail("\(String(describing: notes.problem))") }
        try await send(tab)
        XCTAssertEqual(sent.map(\.id), ["m-旧的"])
        try await send(tab)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last?.text.contains("新的"), true)
        XCTAssertEqual(Set(notes.all.map(\.phase)), [.sent])
    }

    // MARK: The field

    func testALateMessageOfAnotherField() async throws {
        let first = try await open(Self.before)
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        let old = try XCTUnwrap(controller.model.writing)
        let second = try await open("# B\n\ntext", at: "/w/b.md")
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        let writing = try XCTUnwrap(controller.model.writing)
        XCTAssertNotEqual(writing.id, old.id)
        XCTAssertEqual(writing.tab, second.id)
        controller.take(.stopped(old.id), in: first)
        var late = old
        late.text = "late"
        controller.take(.writing(late), in: first)
        XCTAssertEqual(controller.model.writing, writing)
        // These words are in no other place any more.
        controller.take(.written(late), in: first)
        XCTAssertEqual(controller.model.writing, writing)
        XCTAssertEqual(first.notes?.all.map(\.text), ["late"])
        XCTAssertEqual(second.notes?.isEmpty, true)
        controller.take(.written(late), in: first)
        XCTAssertEqual(first.notes?.all.count, 1)
    }

    func testLeavingTheFieldKeepsAllOfTheNote() async throws {
        let tab = try await open(Self.before)
        for (count, command) in [DocumentCommand.find, .findStep(1), .nvim, .keepNote].enumerated() {
            try await select("先连上的那个留下")
            controller.perform(.note)
            try await wait { controller.model.writing != nil }
            // The window does not wait for the page, but the page has the last word.
            try await js("nekox.notes.type(text)", ["text": "第 \(count) 条"])
            try await wait { controller.model.writing?.text.isEmpty == false }
            controller.model.writing?.text = count == 1 ? "" : "第"
            controller.perform(command)
            XCTAssertNil(controller.model.writing, "\(command)")
            try await wait { tab.notes?.all.map(\.text) == (0 ... count).map { "第 \($0) 条" } }
            controller.clearFind()
            controller.focusPage()
        }
        let isGone = try await js("return !document.getElementById('nekox-note')") as? Bool
        XCTAssertEqual(isGone, true)
    }

    private func key(_ code: Int, _ characters: String, _ mods: NSEvent.ModifierFlags = [], at time: TimeInterval) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods, timestamp: time, windowNumber: controller.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)
        ))
    }

    func testEditingTheDocumentKeepsTheNote() async throws {
        let tab = try await open(Self.before)
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
        let window = try XCTUnwrap(controller.window)
        try window.sendEvent(key(kVK_ANSI_B, "b", at: 1))
        try await wait { controller.model.writing?.text == "b" }
        let view = try XCTUnwrap(controller.page?.webView as? any NSTextInputClient)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try window.sendEvent(key(kVK_ANSI_Slash, "/", [.command], at: 2))
        XCTAssertNil(controller.model.writing)
        try await wait { tab.isEditing }
        try await wait { tab.notes?.all.map(\.text) == ["bni"] }
        try window.sendEvent(key(kVK_ANSI_Slash, "/", [.command], at: 3))
        try await wait { !tab.isEditing }
        XCTAssertEqual(tab.notes?.all.map(\.text), ["bni"])
    }

    func testWhatIsTypedBeforeTheFieldIsThere() async throws {
        let tab = try await open(Self.before)
        let window = try XCTUnwrap(controller.window)
        controller.perform(.note)
        XCTAssertNotNil(controller.heldKeys)
        try window.sendEvent(key(kVK_ANSI_B, "b", at: 1))
        try window.sendEvent(key(kVK_ANSI_X, "x", at: 2))
        try await wait { controller.model.writing?.text == "bx" }
        XCTAssertTrue(controller.model.showsNotes, "b is no command here")
        try await js("nekox.notes.press('Escape')")
        try await wait { controller.model.writing == nil }

        // A command among them, also as the last one.
        controller.perform(.note)
        try window.sendEvent(key(kVK_ANSI_B, "b", at: 3))
        try window.sendEvent(key(kVK_ANSI_F, "f", [.command], at: 4))
        try await wait { controller.model.isFinding }
        try await wait { tab.notes?.all.map(\.text) == ["b"] }
        controller.clearFind()
        controller.focusPage()

        // Nothing to write about.
        _ = try await open("", at: "/w/empty.md")
        controller.perform(.note)
        try window.sendEvent(key(kVK_ANSI_B, "b", at: 5))
        try await wait { controller.heldKeys == nil }
        XCTAssertTrue(controller.model.showsNotes)
        XCTAssertNil(controller.model.writing)
    }

    func testTheKeysOfTheField() async throws {
        let tab = try await open(Self.before)
        func start() async throws {
            controller.perform(.note)
            try await wait { controller.model.writing != nil }
        }
        try await start()
        try await js("nekox.notes.type('一'); nekox.notes.press('Enter', { altKey: true })")
        try await wait { controller.model.writing?.text == "一\n" }
        try await js("nekox.notes.type('一\\n二'); nekox.notes.press('Enter', { ctrlKey: true })")
        try await wait { tab.notes?.all.map(\.text) == ["一\n二"] }

        // The input method has these keys, and the one that ends the word as well.
        try await start()
        try await js("""
        nekox.notes.compose('compositionstart');
        nekox.notes.type('ni');
        nekox.notes.press('Enter'); nekox.notes.press('Escape');
        nekox.notes.compose('compositionend');
        nekox.notes.type('你');
        nekox.notes.press('Enter');
        """)
        try await wait { controller.model.writing?.text == "你" }
        try await js("nekox.notes.press('Enter')")
        try await wait { tab.notes?.all.map(\.text) == ["一\n二", "你"] }

        // Its paragraph goes away meanwhile.
        try await js("document.querySelectorAll('li')[2].click()")
        try await start()
        XCTAssertEqual(controller.model.writing?.anchor?.quote.hasPrefix("断开后立即重试一次"), true)
        try await change(Self.after, in: tab)
        try await js("nekox.notes.press('ArrowDown'); nekox.notes.press('ArrowUp')")
        try await js("nekox.notes.type('还在'); nekox.notes.press('Enter')")
        try await wait { tab.notes?.all.count == 3 }
        XCTAssertEqual(tab.notes?.all.last?.text, "还在")
    }

    func testDeletingAndBringingBack() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await writeFour(in: tab)
        let all = notes.open
        controller.selectNote(all[1].id)
        // The one in the field, from its card.
        controller.perform(.editNote)
        try await wait { controller.model.writing != nil }
        controller.deleteNote()
        XCTAssertNil(controller.model.writing)
        try await wait { try await js("return nekox.notes.writing() === null") as? Bool == true }
        controller.selectNote(all[3].id)
        controller.perform(.deleteNote)
        XCTAssertEqual(notes.all.count, 2)
        controller.perform(.restoreNote)
        XCTAssertEqual(notes.currentID, all[3].id, "the last one first")
        controller.perform(.restoreNote)
        controller.perform(.restoreNote)
        XCTAssertEqual(notes.open.map(\.id), all.map(\.id))
        try await wait { try await ranges("current") == ["先连上的那个留下"] }
    }

    func testWithoutTheListNoNoteIsCurrent() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        XCTAssertNotNil(notes.currentID)
        controller.perform(.toggleNotes)
        XCTAssertNil(notes.currentID, "e edits the document again")
        controller.perform(.findStep(1))
        try await wait { notes.current?.text == "一" }
        try await wait { try await ranges("current") == ["先连上的那个留下"] }
        controller.perform(.editNote)
        try await wait { controller.model.writing?.note == notes.currentID }
        try await js("nekox.notes.press('Escape')")
        try await wait { controller.model.writing == nil }
        // It comes back, and then the window is too narrow for it.
        controller.perform(.toggleNotes)
        XCTAssertNotNil(notes.currentID)
        controller.window?.setContentSize(NSSize(width: 500, height: 700))
        try await wait { notes.currentID == nil }
        controller.selectNote(notes.all.first?.id)
        controller.perform(.toggleNotes)
        XCTAssertNil(notes.currentID)
    }

    // MARK: The latest file

    func testNothingGoesOutWithoutTheLatestFile() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        await files.fail(.offline)
        try await send(tab)
        XCTAssertEqual(notes.problem, .notLatest(DocumentError.offline.message))
        await files.fail(nil)
        // One that does not come to an end.
        controller.loadTimeout = 0.1
        tab.load = UUID()
        try await send(tab)
        guard case .notLatest = notes.problem else { return XCTFail("\(String(describing: notes.problem))") }
        tab.load = nil
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(notes.drafts.count, 1)
        try await send(tab)
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(notes.problem)
    }

    func testAnotherTabWhileItIsSent() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        XCTAssertEqual(notes.current?.line, 7)
        _ = try await open("# B", at: "/w/b.md")
        controller.select(tab)
        try await wait { tab.load == nil }
        await files.set("新的开头。\n\n" + Self.before.replacingOccurrences(of: "其余取消", with: "其余都取消"), at: "/w/plan.md")
        await files.hold(true)
        controller.perform(.sendNotes)
        try await wait { tab.load != nil }
        // The agent stays the one it goes to.
        controller.choose(codex)
        XCTAssertNil(notes.chosenPane)
        controller.perform(.chooseAgent)
        XCTAssertEqual(asked, 0)
        controller.perform(.cycleTab(1))
        XCTAssertNotEqual(controller.model.selectedID, tab.id)
        await files.hold(false)
        try await wait { !notes.isSending }
        XCTAssertNil(notes.problem)
        XCTAssertEqual(sent.map(\.session), ["session-of-h:p-1"])
        XCTAssertEqual(sent.first?.text.contains("9"), true, "\(sent)")
        XCTAssertEqual(notes.all.first?.line, 9)
        // What had changed before is no answer.
        XCTAssertEqual(notes.open.map(\.phase), [.sent])
        controller.select(tab)
        try await wait { try await js("return document.querySelector('article').innerText.startsWith('新的开头')") as? Bool == true }
        XCTAssertEqual(notes.open.map(\.phase), [.sent])
    }

    func testEditingOneDocumentIsNothingToAnother() async throws {
        let tab = try await open(Self.before)
        let notes = try XCTUnwrap(tab.notes)
        try await write("一", on: "先连上的那个留下", in: tab)
        try await send(tab)
        let other = try await open("# B\n\ntext", at: "/w/b.md")
        await controller.edit(other)
        XCTAssertTrue(other.isEditing)
        try await change(Self.after, in: tab)
        try await wait { notes.done.count == 1 }
        // And that one can be edited, with its own notes left alone.
        controller.select(tab)
        controller.perform(.note)
        try await wait { controller.model.writing != nil }
    }

    // MARK: Who gets them

    func testAClosedTargetKeepsItsName() async throws {
        var tab = try await open(Self.before)
        try await write("一", on: "先连上的那个留下", in: tab)
        answers = [.unclear("timeout"), .refused("session not found")]
        try await send(tab)
        for _ in 0 ..< 2 {
            controller.agents.all = { [codex] in [codex] }
            senders = ["h:p-2"]
            XCTAssertEqual(controller.model.agent(for: tab), claude)
            controller.close()
            makeController()
            tab = try await open()
        }
        controller.agents.all = { [codex] in [codex] }
        try await send(tab)
        XCTAssertEqual(sent.map(\.session), ["session-of-h:p-1", "session-of-h:p-1"])
        XCTAssertNotNil(tab.notes?.batch)
        // One from before the name was kept.
        var old = try XCTUnwrap(tab.notes?.batch)
        old.agent = nil
        let decoded = try JSONDecoder().decode(DocumentNotesBatch.self, from: JSONEncoder().encode(old))
        XCTAssertNil(decoded.agent)
    }

    func testNoGuessUntilAllAreAsked() async throws {
        known = ["h:p-1"]
        let tab = try await open(Self.before)
        XCTAssertTrue(askedFor.isEmpty, "not for a document without notes")
        try await write("一", on: "先连上的那个留下", in: tab)
        try await wait { askedFor.last == ["h:p-2"] }
        XCTAssertNil(controller.model.agent(for: tab))
        controller.perform(.sendNotes)
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(sent.isEmpty)
        known = ["h:p-1", "h:p-2"]
        XCTAssertEqual(controller.model.agent(for: tab), claude)
        controller.choose(codex)
        known = []
        let count = askedFor.count
        controller.model.askForSenders(of: tab)
        XCTAssertEqual(askedFor.count, count, "the user has said it")
    }

    func testAskingThePanes() async throws {
        actor Log {
            var keys: [String] = [], prepared = 0
            func add(_ key: String) { keys.append(key) }
            func prepare() -> Int { prepared += 1; return prepared }
        }
        struct Gone: Error {}
        let model = PaneDocumentsModel(), log = Log(), file = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        let load: @Sendable (Int, String) async throws -> [SentDocument]? = { _, key in
            await log.add(key)
            if key == "gone" { throw Gone() }
            return key == "long" ? nil : [SentDocument(id: key, name: "a.md", url: "/v1/media/\(key)", date: .distantPast, source: file)]
        }
        func ask(_ keys: Set<String>) { model.ask(keys, prepare: { await log.prepare() }, load: load) }
        ask(["a", "gone", "long"])
        ask(["a", "b"])
        try await wait { model.asked == ["a", "b"] && !model.senders(of: file).isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        ask(["a", "b", "gone", "long"])
        try await Task.sleep(for: .milliseconds(50))
        let keys = await log.keys
        XCTAssertEqual(keys.sorted(), ["a", "b", "gone", "long"], "each once, and not again at once")
        let prepared = await log.prepared
        XCTAssertEqual(prepared, 2)
        XCTAssertEqual(model.senders(of: file), ["a", "b"])
        model.forgetAsked()
        XCTAssertTrue(model.asked.isEmpty)
        ask(["a"])
        try await wait { model.asked == ["a"] }
    }

    // MARK: Lines

    func testForgedLines() async throws {
        let tab = try await open("""
        # 标题

        <p data-nekox-from="x">第一段文字</p>

        <p data-nekox-from="999999">第二段文字</p>

        <p data-nekox-from="-3">第三段文字</p>

        <p data-nekox-line="1e9">第四段文字</p>

        最后一段
        """)
        for (quote, line) in [("第一段文字", 3), ("第二段文字", 5), ("第三段文字", 7), ("第四段文字", 9), ("最后一段", 11)] {
            try await write("?", on: quote, in: tab)
            XCTAssertEqual(tab.notes?.current?.line, line, quote)
        }
    }

    func testLinesFarDown() async throws {
        let rows = (0 ..< 300).map { "| 名称 \($0) | 说明 \($0 * 7919 % 10007) |" }
        let links = (0 ..< 100).map { "- 见 [第 \($0) 页](https://example.com/\($0)) 的**说明**" }
        let html = (0 ..< 200).map { "<li>这是列表里的第 \($0) 项，编号 \($0 * 7919 % 10007) 号</li>" }
        let code = (0 ..< 300).map { "let value\($0) = \($0)" }
        let lines = ["| a | b |", "|---|---|"] + rows + [""] + links + ["", "<ul>"] + html + ["</ul>", "", "```"] + code + ["```"]
        let tab = try await open(lines.joined(separator: "\n"))
        for quote in ["名称 250", "第 77 页", "第 150 项，编号", "value222 "] {
            try await write("?", on: quote, in: tab)
            let line = try XCTUnwrap(tab.notes?.current?.line)
            XCTAssertTrue(lines[line - 1].contains(quote), "\(quote): \(line)")
        }
    }

    // MARK: Look

    func testTheListComesWithTheFirstNote() async throws {
        let tab = try await open(Self.before)
        let web = try XCTUnwrap(controller.page?.webView), content = try XCTUnwrap(controller.window?.contentView)
        controller.window?.setContentSize(NSSize(width: 900, height: 700))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(web.frame.width, 900)
        try await write("一", on: "先连上的那个留下", in: tab)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(web.frame.width, 900 - DocumentNoteViews.listWidth)
        controller.perform(.toggleNotes)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(web.frame.width, 900)
        try await wait { try await ranges("open") == ["先连上的那个留下"] }
        controller.perform(.toggleNotes)
        controller.window?.setContentSize(NSSize(width: 500, height: 700))
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(web.frame.width, 500)
    }

    /// macOS 14.0 and 14.1 have no highlights.
    func testBoxesInPlaceOfHighlights() async throws {
        let tab = try await open(Self.before)
        try await write("一", on: "先连上的那个留下", in: tab)
        try await js("nekox.notes.withoutHighlights()")
        // The page hears of the note a moment later.
        try await wait {
            try await js("""
            const box = document.querySelector('#nekox-marks .current')?.getBoundingClientRect(), item = document.querySelector('li').getBoundingClientRect();
            return !!box && box.width > 50 && box.top >= item.top - 2 && box.bottom <= item.bottom + 2;
            """) as? Bool == true
        }
    }

    func testHundredsOfNotes() async throws {
        let paragraphs = (0 ..< 2000).map { "第 \($0) 段：这里写一些内容，编号 \($0 * 7919 % 10007)，用来看长文档里的**批注**够不够快。" }
        await files.set(paragraphs.joined(separator: "\n\n"), at: "/w/plan.md")
        let anchors = stride(from: 0, to: 2000, by: 4).map { i in
            let unit = paragraphs[i].replacingOccurrences(of: "**", with: "")
            return DocumentNote(text: "意见 \(i)", phase: .sent, anchor: .init(quote: "这里写一些内容", units: [unit], offset: "第\(i)段：".count, length: 7, before: "", after: "", place: i * 40))
        }
        var content = DocumentNotesStore.Content()
        content.notes = anchors
        try DocumentNotesStore(folder: folder.appending(path: "Notes")).keepNow(content, of: .file(hostID: "h", path: "/w/plan.md"))
        let tab = try await open()
        let notes = try XCTUnwrap(tab.notes)
        try await wait { try await ranges("open").count == 500 }
        XCTAssertTrue(notes.open.allSatisfy { !$0.isLost })
        // Only what is near the window has a colour, and scrolling brings the others.
        for y in [0, 40000, 20000] {
            let isColored = try await js("""
            document.scrollingElement.scrollTop = y;
            await new Promise((done) => setTimeout(done, 60));
            const seen = [...document.querySelectorAll('article > p')].filter((p) => { const box = p.getBoundingClientRect(); return box.bottom > 0 && box.top < innerHeight; });
            const wanted = seen.filter((p) => /^第 \\d+ 段/.test(p.innerText) && +/\\d+/.exec(p.innerText)[0] % 4 === 0).length;
            const has = [...CSS.highlights.get('nekox-note')].filter((r) => seen.some((p) => p.contains(r.startContainer))).length;
            return wanted > 0 && has === wanted && nekox.notes.colored().length < 100;
            """, ["y": y]) as? Bool
            XCTAssertEqual(isColored, true, "\(y)")
        }
        let changed = paragraphs.enumerated().map { $0 % 8 == 0 ? $1 + "改过了。" : $1 }
        let clock = ContinuousClock()
        let start = clock.now
        try await change(changed.joined(separator: "\n\n"), in: tab)
        try await wait { notes.done.count == 250 }
        let duration = clock.now - start
        print("500 notes in 2000 paragraphs after a change:", duration)
        XCTAssertEqual(notes.open.count, 250)
        XCTAssertLessThan(duration, .seconds(3))
    }
}
