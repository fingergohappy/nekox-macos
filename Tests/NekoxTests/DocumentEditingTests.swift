import AppKit
import Carbon.HIToolbox
@testable import Nekox
import WebKit
import XCTest

/// Editing with a real web view, off screen and without the keyboard. The input source of the user stays as it is.
@MainActor
final class DocumentEditingTests: XCTestCase {
    private actor Files {
        var texts: [String: String] = [:]
        var saves: [String] = []
        var problem: DocumentError?
        var pictures: [String: Data] = [:]
        var asked: [String] = []
        var isLossy = false
        private var isHeld = false
        func set(_ text: String?, at path: String) { texts[path] = text }
        func fail(_ problem: DocumentError?) { self.problem = problem }
        func set(_ picture: Data, for source: String) { pictures[source] = picture }
        func setLossy() { isLossy = true }
        func hold(_ isHeld: Bool) { self.isHeld = isHeld }
        static func version(_ text: String) -> String { "v" + Data(text.utf8).base64EncodedString() }

        func load(_ location: DocumentLocation, _ known: String?) throws -> LoadedDocument {
            if let problem { throw problem }
            guard case let .file(_, path) = location else { return LoadedDocument(location: location, version: "copy", text: "# copy") }
            guard let text = texts[path] else { throw DocumentError.notFound }
            let version = Self.version(text)
            return LoadedDocument(location: location, version: version, text: version == known ? nil : text, isLossy: isLossy)
        }

        func save(_ location: DocumentLocation, _ text: String, _ version: String) async throws -> String {
            while isHeld { try await Task.sleep(for: .milliseconds(5)) }
            if let problem { throw problem }
            guard case let .file(_, path) = location, let old = texts[path] else { throw DocumentError.notFound }
            guard Self.version(old) == version else { throw DocumentError.conflict(Self.version(old)) }
            texts[path] = text
            saves.append(text)
            return Self.version(text)
        }

        func picture(_ source: String) throws -> Data {
            asked.append(source)
            guard let data = pictures[source] else { throw DocumentError.notFound }
            return data
        }
    }

    private let files = Files()
    private var folder: URL!
    private var drafts: DocumentDrafts!
    private var controller: DocumentWindowController!
    private var questions: [DocumentQuestion] = []
    private var answers: [DocumentAnswer] = []
    private var source = "pinyin"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox-drafts-\(UUID().uuidString)")
        controller = makeController()
    }

    override func tearDown() async throws {
        controller.close()
        controller = nil
        drafts.finish()
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeController() -> DocumentWindowController {
        drafts = DocumentDrafts(folder: folder)
        let controller = DocumentWindowController(
            theme: ThemeRegistry(), autosaveName: nil, refreshInterval: .seconds(3600), drafts: drafts,
            inputSources: InputSources(
                current: { [weak self] in self?.source },
                latin: { [weak self] in self?.source == "abc" ? nil : "abc" },
                select: { [weak self] in self?.source = $0; return true }
            ),
            source: { [files] in
                DocumentSource(
                    load: { try await files.load($0, $1) }, list: { _, _ in [] },
                    save: { try await files.save($0, $1, $2) }, picture: { try await files.picture($1) }
                )
            }
        )
        controller.takesKeyboard = false
        controller.ask = { [weak self] question in
            guard let self else { return .cancel }
            questions.append(question)
            return answers.isEmpty ? .cancel : answers.removeFirst()
        }
        return controller
    }

    private func open(_ text: String?, at path: String = "/w/a.md") async throws -> DocumentTab {
        if let text { await files.set(text, at: path) }
        controller.open(.file(hostID: "h", path: path))
        controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let tab = try XCTUnwrap(controller.model.tabs.first { $0.location == .file(hostID: "h", path: path) })
        try await wait { tab.hasContent && tab.version != nil && tab.load == nil }
        return tab
    }

    private func edit(_ text: String?, at path: String = "/w/a.md") async throws -> DocumentTab {
        let tab = try await open(text, at: path)
        if !tab.isEditing { await controller.edit(tab) }
        XCTAssertTrue(tab.isEditing)
        return tab
    }

    private func wait(_ condition: () async throws -> Bool, line: UInt = #line) async throws {
        let end = Date.now + 15
        while try await !condition() {
            guard Date.now < end else { return XCTFail("timeout", line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func js(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? { try await controller.page?.call(body, arguments) }
    private func press(_ keys: String...) async throws { _ = try await js("nekox.editor.press(...keys)", ["keys": keys]) }
    private func type(_ text: String) async throws { _ = try await js("nekox.editor.type(text)", ["text": text]) }
    private func ex(_ line: String) async throws { _ = try await js("nekox.editor.ex(line)", ["line": line]) }
    private var text: String { get async throws { try await js("return nekox.editor.view()?.state.doc.toString() ?? ''") as? String ?? "" } }
    private func disk(_ path: String = "/w/a.md") async -> String? { await files.texts[path] }
    private var panel: String { get async throws { try await js("return document.querySelector('.cm-vim-panel')?.innerText ?? ''") as? String ?? "" } }

    /// Writes at the start, as the user would.
    private func write(_ text: String, in tab: DocumentTab) async throws {
        try await press("g", "g", "i")
        try await type(text)
        try await press("<Esc>")
        try await wait { tab.isDirty }
    }

    func testWritingAndSavingWithTheKeysOfVim() async throws {
        let tab = try await edit("# A\n\ntext\n")
        XCTAssertEqual(tab.mode, "normal")
        try await write("new ", in: tab)
        XCTAssertEqual(controller.window?.isDocumentEdited, true)
        try await wait { try await js("return document.querySelector('#nekox-page').innerText") as? String == "new # A\n\ntext" }
        try await ex("w")
        try await wait { !tab.isDirty }
        let saved = await disk()
        XCTAssertEqual(saved, "new # A\n\ntext\n")
        XCTAssertEqual(controller.window?.isDocumentEdited, false)
        XCTAssertTrue(tab.isEditing)
        // Again, from the version it has now.
        try await press("0", "d", "w")
        try await wait { tab.isDirty }
        try await ex("wq")
        try await wait { !tab.isEditing }
        let again = await disk()
        XCTAssertEqual(again, "# A\n\ntext\n")
        XCTAssertEqual(questions, [])
        let heading = try await js("return document.querySelector('h1').innerText") as? String
        XCTAssertEqual(heading, "A")
        let isHidden = try await js("return document.body.classList.contains('editing')") as? Bool
        XCTAssertEqual(isHidden, false)
    }

    func testLeavingWithChangesNeedsAnAnswer() async throws {
        let tab = try await edit("one\n")
        try await write("x", in: tab)
        try await ex("q")
        try await wait { try await panel.contains(L10n.s("加 ! 强制执行", "add ! to override")) }
        XCTAssertTrue(tab.isEditing)
        try await ex("w other.md")
        try await wait { try await panel.contains(L10n.s("只能存储到原文件", "Can only save to this file")) }
        try await ex("q!")
        try await wait { !tab.isEditing }
        XCTAssertFalse(tab.isDirty)
        let shown = try await js("return document.querySelector('#nekox-page').innerText") as? String
        XCTAssertEqual(shown, "one")
        let saves = await files.saves
        XCTAssertEqual(saves, [])
    }

    func testTheFileKeepsItsLineEndings() async throws {
        for (index, content) in ["\u{FEFF}a\r\nb\r\n", "a\r\nb\nc", "a\nb", "\n\n", ""].enumerated() {
            let path = "/w/\(index).md"
            let tab = try await edit(content, at: path)
            try await press("G", "$", "i")
            try await type("中")
            try await wait { tab.isDirty }
            await controller.save(tab)
            let saved = await disk(path)
            let written = try XCTUnwrap(saved)
            XCTAssertEqual(Data(written.replacingOccurrences(of: "中", with: "").utf8), Data(content.utf8), path)
            XCTAssertNotEqual(written, content)
        }
    }

    func testAConflictIsForTheUserToDecide() async throws {
        let tab = try await edit("one\ntwo\n")
        try await write("mine ", in: tab)
        // Nothing is overwritten without a word.
        await files.set("one\nother\n", at: "/w/a.md")
        var isSaved = await controller.save(tab)
        XCTAssertFalse(isSaved)
        XCTAssertEqual(questions, [.conflict(name: "a.md")])
        var now = await disk()
        XCTAssertEqual(now, "one\nother\n")
        XCTAssertTrue(tab.isDirty)
        XCTAssertNotNil(tab.newerVersion)

        answers = [.compare]
        isSaved = await controller.save(tab)
        XCTAssertFalse(isSaved)
        let marks = try await js("return document.querySelectorAll('.cm-changedLine, .cm-deletedChunk').length") as? Int
        XCTAssertGreaterThan(marks ?? 0, 0)
        let mine = try await text
        XCTAssertEqual(mine, "mine one\ntwo\n")
        // Having seen it, the user can save.
        isSaved = await controller.save(tab)
        XCTAssertTrue(isSaved)
        now = await disk()
        XCTAssertEqual(now, "mine one\ntwo\n")

        try await write("more ", in: tab)
        await files.set("third\n", at: "/w/a.md")
        answers = [.overwrite]
        isSaved = await controller.save(tab)
        XCTAssertTrue(isSaved)
        now = await disk()
        XCTAssertEqual(now, "more mine one\ntwo\n")

        try await write("again ", in: tab)
        await files.set("fourth\n", at: "/w/a.md")
        answers = [.reload]
        isSaved = await controller.save(tab)
        XCTAssertFalse(isSaved)
        let reloaded = try await text
        XCTAssertEqual(reloaded, "fourth\n")
        try await wait { !tab.isDirty }
        // The user's text is not lost with that.
        try await press("u")
        let undone = try await text
        XCTAssertEqual(undone, "again more mine one\ntwo\n")
        XCTAssertEqual(answers, [])
    }

    func testTheEditorFollowsTheFileWhileNothingIsWritten() async throws {
        let tab = try await edit("one\n\ntwo\n\nthree\n")
        try await press("G", "k")
        await files.set("zero\n\none\n\ntwo\n\nthree\n", at: "/w/a.md")
        await controller.refresh(tab)
        let followed = try await text
        XCTAssertEqual(followed, "zero\n\none\n\ntwo\n\nthree\n")
        XCTAssertFalse(tab.isDirty)
        let line = try await js("const s = nekox.editor.view().state; return s.doc.lineAt(s.selection.main.head).text") as? String
        XCTAssertEqual(line, "three")
        try await write("x", in: tab)
        await files.set("other\n", at: "/w/a.md")
        await controller.refresh(tab)
        let kept = try await text
        XCTAssertEqual(kept, "xzero\n\none\n\ntwo\n\nthree\n")
        XCTAssertNotNil(tab.newerVersion)
        // As it was: nothing is wrong any more.
        await files.set("zero\n\none\n\ntwo\n\nthree\n", at: "/w/a.md")
        await controller.refresh(tab)
        XCTAssertNil(tab.newerVersion)
    }

    func testWhatIsWrittenDuringASaveIsNotTakenForSaved() async throws {
        let tab = try await edit("one\n")
        try await write("a", in: tab)
        await files.hold(true)
        let first = Task { await controller.save(tab) }
        try await wait { tab.saving != nil }
        try await Task.sleep(for: .milliseconds(100))
        try await write("b", in: tab)
        let second = Task { await controller.save(tab) }
        await files.hold(false)
        let results = await [first.value, second.value]
        XCTAssertEqual(results, [true, true])
        let saves = await files.saves
        XCTAssertEqual(saves, ["aone\n", "baone\n"])
        XCTAssertFalse(tab.isDirty)
        XCTAssertEqual(questions, [])
    }

    func testAFailedSaveKeepsTheText() async throws {
        let tab = try await edit("one\n")
        try await write("x", in: tab)
        for problem in [DocumentError.offline, .diskFull, .readOnly, .unsupported] {
            await files.fail(problem)
            let isSaved = await controller.save(tab)
            XCTAssertFalse(isSaved)
            try await wait { try await panel.contains(problem.message) }
        }
        // Closing does not go on either.
        answers = [.save]
        controller.perform(.closeTab)
        try await wait { questions.count == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(controller.model.tabs.count, 1)
        XCTAssertTrue(tab.isDirty)
        await files.fail(nil)
        let isSaved = await controller.save(tab)
        XCTAssertTrue(isSaved)
    }

    func testClosingAsksForEachDocument() async throws {
        let a = try await edit("a\n", at: "/w/a.md")
        try await write("x", in: a)
        let b = try await edit("b\n", at: "/w/b.md")
        try await write("y", in: b)
        let clean = try await open("c\n", at: "/w/c.md")
        XCTAssertTrue(controller.hasUnsavedChanges)
        let window = try XCTUnwrap(controller.window)

        answers = [.cancel]
        controller.close(a)
        try await wait { questions.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.model.tabs.count, 3)
        controller.close(clean)
        XCTAssertEqual(controller.model.tabs.count, 2)

        // The window: the first is saved, and the second one stops it.
        questions = []
        answers = [.save, .cancel]
        XCTAssertFalse(controller.windowShouldClose(window))
        try await wait { questions.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(controller.window)
        var saved = await disk("/w/a.md")
        XCTAssertEqual(saved, "xa\n")
        XCTAssertFalse(a.isDirty)
        let kept = try await text
        XCTAssertEqual(kept, "yb\n")

        // The app.
        questions = []
        answers = [.discard]
        let isSettled = await controller.settleAll()
        XCTAssertTrue(isSettled)
        XCTAssertEqual(questions, [.save(name: "b.md")])
        XCTAssertFalse(controller.hasUnsavedChanges)
        saved = await disk("/w/b.md")
        XCTAssertEqual(saved, "b\n")
        XCTAssertNil(drafts.draft(of: b.location))
        XCTAssertTrue(controller.windowShouldClose(window))
    }

    func testUnsavedTextSurvivesTheEndOfTheAppAndOfItsWebProcess() async throws {
        let location = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        var tab = try await edit("one\n")
        try await write("x", in: tab)
        try await wait { drafts.draft(of: location) != nil }
        XCTAssertEqual(drafts.draft(of: location)?.text, "xone\n")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(names.count, 1)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: names[0]).path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        let page = try XCTUnwrap(controller.page)
        page.webViewWebContentProcessDidTerminate(page.webView)
        try await wait { tab.isEditing && tab.isDirty }
        var restored = try await text
        XCTAssertEqual(restored, "xone\n")

        // Without a question, as when the app is killed. Meanwhile the file changes.
        controller.close()
        controller = makeController()
        await files.set("other\n", at: "/w/a.md")
        tab = try await open(nil)
        try await wait { tab.isEditing && tab.isDirty }
        restored = try await text
        XCTAssertEqual(restored, "xone\n")
        XCTAssertNotNil(tab.newerVersion)
        await controller.save(tab)
        XCTAssertEqual(questions, [.conflict(name: "a.md")])
        let now = await disk()
        XCTAssertEqual(now, "other\n")
        answers = [.overwrite]
        await controller.save(tab)
        XCTAssertFalse(tab.isDirty)
        XCTAssertNil(drafts.draft(of: location))
    }

    func testTheInputMethodFollowsTheMode() async throws {
        let tab = try await edit("one\n")
        XCTAssertEqual(source, "abc")
        try await press("i")
        try await wait { source == "pinyin" }
        try await press("<Esc>")
        try await wait { source == "abc" }
        // Another document, and back.
        _ = try await open("b", at: "/w/b.md")
        XCTAssertEqual(source, "pinyin")
        controller.select(tab)
        try await wait { source == "abc" }
        try await wait { try await text == "one\n" }
        try await ex("q")
        try await wait { source == "pinyin" }
        // A user who writes with the Latin keyboard keeps it.
        source = "abc"
        try await wait { tab.load == nil }
        await controller.edit(tab)
        try await press("i")
        try await wait { tab.mode == "insert" }
        XCTAssertEqual(source, "abc")
    }

    func testWhatCannotBeEdited() async throws {
        controller.open(.copy(url: "/v1/media/1", name: "copy.md"))
        let copy = try XCTUnwrap(controller.model.selected)
        try await wait { copy.hasContent }
        controller.perform(.edit)
        try await wait { controller.model.notice == DocumentError.readOnly.message }
        XCTAssertFalse(copy.isEditing)
        await files.setLossy()
        let lossy = try await open("broken")
        controller.perform(.edit)
        try await wait { controller.model.notice == DocumentError.notUTF8.message }
        XCTAssertFalse(lossy.isEditing)
    }

    func testThePlaceStaysBetweenReadingAndEditing() async throws {
        let tab = try await open((0 ..< 200).map { "## Part \($0)\n\nSome text of part \($0)." }.joined(separator: "\n\n"))
        _ = try await js("nekox.jump('part-100')")
        try await wait { try await (js("return document.scrollingElement.scrollTop") as? Double ?? 0) > 1000 }
        await controller.edit(tab)
        let line = try await js("const s = nekox.editor.view().state; return s.doc.lineAt(s.selection.main.head).text") as? String
        XCTAssertEqual(line, "## Part 100")
        try await press("G")
        try await ex("q")
        try await wait { !tab.isEditing }
        try await wait {
            try await js("const box = [...document.querySelectorAll('h2')].at(-1).getBoundingClientRect(); return box.top < innerHeight && box.bottom > 0") as? Bool == true
        }
    }

    // MARK: Real keys

    private var time: TimeInterval = 0

    private func hit(_ code: Int, _ characters: String, _ mods: NSEvent.ModifierFlags = [], times: Int = 1) throws {
        let window = try XCTUnwrap(controller.window)
        for count in 0 ..< times {
            time += 1
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: time, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: count > 0, keyCode: UInt16(code)
            )))
        }
    }

    private func switchOver(times: Int = 1) throws { try hit(kVK_ANSI_Slash, "/", [.command], times: times) }

    /// The line and the column of the cursor, from 1 and from 0.
    private var place: [Int] {
        get async throws {
            let script = "const s = nekox.editor.view().state, head = s.selection.main.head, line = s.doc.lineAt(head); return [line.number, head - line.from]"
            return try await js(script) as? [Int] ?? []
        }
    }

    func testAKeyThatIsHeldDown() async throws {
        // What the system asks before it offers accents instead.
        let isOffered = CFPreferencesCopyAppValue("ApplePressAndHoldEnabled" as CFString, kCFPreferencesCurrentApplication) as? Bool
        XCTAssertEqual(isOffered, false)

        let line = "one two three four five six seven"
        let tab = try await edit(Array(repeating: line, count: 20).joined(separator: "\n"))
        XCTAssertEqual(controller.window?.firstResponder, controller.page?.webView)
        for (code, key, end) in [
            (kVK_ANSI_L, "l", [1, 5]), (kVK_ANSI_H, "h", [1, 0]), (kVK_ANSI_J, "j", [6, 0]), (kVK_ANSI_K, "k", [1, 0]),
            (kVK_ANSI_W, "w", [1, 24]), (kVK_ANSI_B, "b", [1, 0]),
        ] {
            try hit(code, key, times: 5)
            try await wait { try await place == end }
        }
        try hit(kVK_ANSI_X, "x", times: 5)
        try await wait { try await text.hasPrefix("wo three") }
        try hit(kVK_ANSI_I, "i")
        try await wait { tab.mode == "insert" }
        try hit(kVK_ANSI_L, "l", times: 5)
        try await wait { try await text.hasPrefix("lllllwo three") }
    }

    func testTheKeyBetweenReadingAndEditing() async throws {
        let parts = (0 ..< 60).map { "## Part \($0)\n\nSome text of part \($0)." }.joined(separator: "\n\n")
        let tab = try await open(parts)
        _ = try await js("nekox.jump('part-30')")
        try await wait { try await (js("return document.scrollingElement.scrollTop") as? Double ?? 0) > 500 }

        // Held down it is still one.
        try switchOver(times: 4)
        try await wait { tab.isEditing }
        let start = try await place
        XCTAssertEqual(start, [121, 0])
        for (keys, mode) in [(["j", "j"], "normal"), (["v", "l"], "normal"), (["i"], "insert")] {
            for key in keys { try await press(key) }
            try await wait { tab.mode == mode }
            let line = try await place[0]
            try switchOver()
            try await wait { !tab.isEditing && tab.load == nil }
            let caret = try await js("return nekox.caret.line(nekox.inside.docs.get(id))?.line", ["id": tab.id]) as? Int
            XCTAssertEqual(caret, line, mode)
            try switchOver()
            try await wait { tab.isEditing && tab.load == nil }
            let back = try await place[0]
            XCTAssertEqual(back, line, mode)
        }
        XCTAssertEqual(questions, [])
        let now = try await text
        XCTAssertEqual(now, parts, "the editor has a command of its own for this key")

        // Twice, faster than the editor opens and closes.
        try switchOver()
        try switchOver()
        await controller.toggling?.value
        XCTAssertTrue(tab.isEditing)
    }

    func testTheKeyWithTextThatIsNotSaved() async throws {
        let tab = try await edit("text\n")
        try hit(kVK_ANSI_I, "i")
        try await wait { tab.mode == "insert" }
        // Nothing in between: the page has not told yet that there is something to save.
        try hit(kVK_ANSI_A, "a")
        try hit(kVK_ANSI_B, "b")
        try switchOver()
        await controller.toggling?.value
        XCTAssertEqual(questions, [.save(name: "a.md")])
        XCTAssertTrue(tab.isEditing)
        let kept = try await text
        XCTAssertEqual(kept, "abtext\n")

        answers = [.save]
        try switchOver()
        try await wait { !tab.isEditing && tab.load == nil }
        let saved = await disk()
        XCTAssertEqual(saved, "abtext\n")
        try await wait { try await js("return document.querySelector('#nekox-page').innerText") as? String == "abtext" }

        answers = [.discard]
        try switchOver()
        try await wait { tab.isEditing && tab.load == nil }
        try await write("no ", in: tab)
        try switchOver()
        try await wait { !tab.isEditing && tab.load == nil }
        let same = await disk()
        XCTAssertEqual(same, "abtext\n")
    }

    func testTheKeyInTheMiddleOfAWord() async throws {
        let tab = try await edit("text\n")
        try hit(kVK_ANSI_I, "i")
        try await wait { tab.mode == "insert" }
        let view = try XCTUnwrap(controller.page?.webView as? any NSTextInputClient)
        view.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        answers = [.save]
        try switchOver()
        try await wait { !tab.isEditing && tab.load == nil }
        XCTAssertEqual(questions, [.save(name: "a.md")])
        let saved = await disk()
        XCTAssertEqual(saved, "ni haotext\n")
    }

    // MARK: While the page takes its time

    /// The editor does it, or answers, only after a while.
    private func slow(_ name: String, answer: Bool = false, by ms: Int = 300) async throws {
        _ = try await js("""
        const { editor } = nekox, wait = () => new Promise((done) => setTimeout(done, ms));
        const own = editor.own ??= { ...editor };
        editor[name] = async (...values) => {
          if (!answers) await wait();
          const result = own[name](...values);
          if (answers) await wait();
          return result;
        };
        """, ["name": name, "answers": answer, "ms": ms])
    }

    private func isInFront(_ tab: DocumentTab, editing text: String?, line: UInt = #line) async throws {
        let found = try await js("""
        const view = nekox.editor.view();
        return [nekox.inside.current?.id, view?.state.doc.toString() ?? null, document.body.classList.contains('editing'), document.querySelectorAll('.cm-editor').length];
        """) as? [Any]
        XCTAssertEqual(controller.model.selectedID, tab.id, line: line)
        XCTAssertEqual(found?[0] as? String, tab.id, "the page shows another document", line: line)
        XCTAssertEqual(found?[1] as? String, text, line: line)
        XCTAssertEqual(found?[2] as? Bool, text != nil, line: line)
        XCTAssertEqual(found?[3] as? Int, text == nil ? 0 : 1, line: line)
        XCTAssertEqual(tab.isEditing, text != nil, line: line)
    }

    func testAnotherTabWhileTheEditorCloses() async throws {
        let ways: [(String, isChanged: Bool, () async throws -> Void)] = [
            ("the key", false, { try self.switchOver() }),
            ("the key, and saving", true, { self.answers = [.save]; try self.switchOver() }),
            (":q", false, { try await self.ex("q") }),
            (":wq", true, { try await self.ex("wq") }),
        ]
        for (index, (name, isChanged, act)) in ways.enumerated() {
            for isEditing in [true, false] {
                let a = try await edit("# A\n\none\n\ntwo\n", at: "/w/a\(index)\(isEditing).md")
                let b = try await open("b\n", at: "/w/b\(index)\(isEditing).md")
                if isEditing { await controller.edit(b) }
                controller.select(a)
                try await wait { try await text == "# A\n\none\n\ntwo\n" && a.load == nil }
                try await press("G")
                if isChanged { try await write("x", in: a) }
                try await slow("isDirty")
                try await slow("leave")
                await files.hold(isChanged)
                try await act()
                if isChanged { try await wait { a.saving != nil } } else { try await Task.sleep(for: .milliseconds(100)) }
                controller.select(b)
                try await Task.sleep(for: .milliseconds(100))
                await files.hold(false)
                try await wait { !a.isEditing && a.saving == nil && a.load == nil && b.load == nil }
                try await Task.sleep(for: .milliseconds(400))
                try await isInFront(b, editing: isEditing ? "b\n" : nil)
                XCTAssertEqual(controller.window?.title, b.location.name, name)

                controller.select(a)
                let shown = (isChanged ? "x# A" : "A") + "\n\none\n\ntwo"
                try await wait { a.load == nil }
                try await wait { try await js("return document.querySelector('#nekox-page').innerText") as? String == shown }
                try await isInFront(a, editing: nil)
                let caret = try await js("return nekox.caret.line(nekox.inside.current)?.line") as? Int
                XCTAssertEqual(caret, isChanged ? 1 : 5, name)
                controller.close(a)
                controller.close(b)
                if controller.window == nil { controller = makeController() }
            }
        }
        XCTAssertEqual(questions, [.save(name: "a1true.md"), .save(name: "a1false.md")])
    }

    func testNoQuestionAboutADocumentThatIsNotInFrontAnyMore() async throws {
        let a = try await edit("a\n", at: "/w/a.md")
        try await write("x", in: a)
        let b = try await edit("b\n", at: "/w/b.md")
        controller.select(a)
        try await wait { try await text == "xa\n" && a.load == nil }
        try await slow("isDirty")
        try switchOver()
        try await Task.sleep(for: .milliseconds(100))
        controller.select(b)
        await controller.toggling?.value
        try await wait { b.load == nil }
        try await isInFront(b, editing: "b\n")
        XCTAssertEqual(questions, [])
        controller.select(a)
        try await wait { try await text == "xa\n" }
        try await isInFront(a, editing: "xa\n")
        XCTAssertTrue(a.isDirty)
    }

    func testADraftIsNotLostToAnEditorThatOpensMeanwhile() async throws {
        let location = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        let ways: [(String, () throws -> Void)] = [
            ("the key", { try self.switchOver() }),
            ("the pencil", { self.controller.toggleEditing() }),
            ("i", { try self.hit(kVK_ANSI_I, "i") }),
            ("e", { try self.hit(kVK_ANSI_E, "e") }),
        ]
        for (name, act) in ways {
            // At once, while the page opens it, and once it has done that but has not said so.
            for (delay, answer) in [(0, false), (100, false), (100, true)] {
                await files.set("one\n", at: "/w/a.md")
                drafts.keep(.init(version: Files.version("one\n"), text: "draft one\n"), of: location)
                // With this one the editor is loaded.
                let other = try await edit("b\n", at: "/w/b.md")
                try await slow("open", answer: answer)
                controller.open(location)
                let tab = try XCTUnwrap(controller.model.selected)
                let end = Date.now + 15
                while !tab.hasContent, Date.now < end { await Task.yield() }
                try await Task.sleep(for: .milliseconds(delay))
                try act()
                try await wait { tab.isEditing && tab.load == nil }
                try await Task.sleep(for: .milliseconds(500))
                let note = "\(name), after \(delay) ms, \(answer)"
                XCTAssertTrue(tab.isEditing, note)
                XCTAssertTrue(tab.isDirty, note)
                let restored = try await text
                XCTAssertEqual(restored, "draft one\n", note)
                XCTAssertEqual(drafts.draft(of: location)?.text, "draft one\n", note)

                // It goes once it is in the file, and not before.
                questions = []
                answers = [.cancel, .save]
                try switchOver()
                await controller.toggling?.value
                XCTAssertEqual(drafts.draft(of: location)?.text, "draft one\n", note)
                try switchOver()
                try await wait { !tab.isEditing && tab.load == nil }
                XCTAssertEqual(questions.count, 2, note)
                XCTAssertNil(drafts.draft(of: location), note)
                let saved = await disk()
                XCTAssertEqual(saved, "draft one\n", note)
                controller.close(tab)
                controller.close(other)
                controller = makeController()
                answers = []
            }
        }
    }

    /// The first editor of a window has its library to load.
    func testADraftAndTheKeyInANewWindow() async throws {
        let location = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        await files.set("one\n", at: "/w/a.md")
        drafts.keep(.init(version: Files.version("older\n"), text: "draft\n"), of: location)
        controller.open(location)
        let tab = try XCTUnwrap(controller.model.selected)
        let end = Date.now + 15
        while !tab.hasContent, Date.now < end { await Task.yield() }
        try switchOver()
        try await wait { tab.isEditing && tab.load == nil }
        await controller.toggling?.value
        try await Task.sleep(for: .milliseconds(300))
        let restored = try await text
        XCTAssertEqual(restored, "draft\n")
        XCTAssertEqual(drafts.draft(of: location)?.text, "draft\n")
        // It was made from an older one than the file has now.
        await controller.save(tab)
        XCTAssertEqual(questions, [.conflict(name: "a.md")])
        let now = await disk()
        XCTAssertEqual(now, "one\n")
    }

    func testWritingWhileADraftIsFoundToBeTheFile() async throws {
        let location = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        await files.set("one\n", at: "/w/a.md")
        let other = try await edit("b\n", at: "/w/b.md")
        drafts.keep(.init(version: Files.version("older\n"), text: "one\n"), of: location)
        try await slow("isDirty", answer: true)
        controller.open(location)
        let tab = try XCTUnwrap(controller.model.selected)
        try await wait { tab.isEditing }
        try await type("x")
        try await wait { tab.load == nil && tab.opening == nil }
        XCTAssertTrue(tab.isDirty)
        try await wait { drafts.draft(of: location)?.text == "xone\n" }
        controller.perform(.closeTab)
        try await wait { questions == [.save(name: "a.md")] }
        // It is made from the file as it is now.
        let isSaved = await controller.save(tab)
        XCTAssertTrue(isSaved)
        XCTAssertEqual(questions.count, 1)
        XCTAssertFalse(other.isDirty)
    }

    /// The page can answer late, for a document that was closed and opened again by then.
    func testAnAnswerForAClosedDocumentRemovesNoDraft() async throws {
        let location = DocumentLocation.file(hostID: "h", path: "/w/a.md")
        await files.set("one\n", at: "/w/a.md")
        _ = try await edit("b\n", at: "/w/b.md")
        drafts.keep(.init(version: Files.version("one\n"), text: "one\n"), of: location)
        try await slow("isDirty", answer: true, by: 2500)
        let start = ContinuousClock.now
        controller.open(location)
        let first = try XCTUnwrap(controller.model.selected)
        try await wait { first.isEditing }
        _ = try await js("nekox.editor.isDirty = nekox.editor.own.isDirty")
        controller.perform(.closeTab)
        try await wait { !controller.model.tabs.contains { $0.id == first.id } }
        controller.open(location)
        let second = try XCTUnwrap(controller.model.selected)
        XCTAssertNotEqual(second.id, first.id)
        try await wait { second.hasContent && second.version != nil && second.load == nil }
        await controller.edit(second)
        try await wait {
            let shown = try await text
            return second.isEditing && shown == "one\n"
        }
        try await write("x", in: second)
        try await wait { drafts.draft(of: location)?.text == "xone\n" }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(2400), "the first answer is still to come")
        try await Task.sleep(until: start + .milliseconds(3200))
        XCTAssertEqual(drafts.draft(of: location)?.text, "xone\n")
    }

    func testOneAnswerForAllTheKeysBeforeIt() async throws {
        let tab = try await edit("one\n")
        try await write("x", in: tab)
        try await slow("isDirty")
        answers = [.cancel, .discard]
        try switchOver()
        try switchOver()
        await controller.toggling?.value
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(questions.count, 1)
        try await isInFront(tab, editing: "xone\n")
        // One that comes after it asks again.
        try switchOver()
        try await wait { !tab.isEditing && tab.load == nil }
        XCTAssertEqual(questions.count, 2)
        try await isInFront(tab, editing: nil)
    }

    func testWhatIsWrittenWhileTheEditorClosesIsNotLost() async throws {
        let tab = try await edit("one\n")
        for (key, act) in [("the key", { try self.switchOver() }), (":q", { try await self.ex("q") })] as [(String, () async throws -> Void)] {
            for closes in [false, true] {
                try await slow("leave")
                questions = []
                try await act()
                try await Task.sleep(for: .milliseconds(100))
                try await type("x")
                // The page has not said yet that it stays.
                if closes { controller.perform(.closeTab) }
                try await Task.sleep(for: .milliseconds(500))
                try await isInFront(tab, editing: "xone\n")
                XCTAssertTrue(tab.isDirty, key)
                XCTAssertEqual(questions, closes ? [.save(name: "a.md")] : [], key)
                try await wait { drafts.draft(of: tab.location)?.text == "xone\n" }
                try await press("u")
                try await wait { !tab.isDirty && tab.load == nil }
            }
        }
        // Nothing to save any more, and no word about it.
        try await slow("leave")
        try await slow("take", by: 600)
        try switchOver()
        controller.perform(.save)
        try await wait { !tab.isEditing && tab.load == nil && tab.saving == nil }
        XCTAssertNil(controller.model.notice)
        try await isInFront(tab, editing: nil)
    }

    func testSavingWhatIsWrittenWhileTheEditorCloses() async throws {
        let other = try await open("b\n", at: "/w/b.md")
        let tab = try await edit("one\n")
        try await slow("leave", by: 600)
        try switchOver()
        try await Task.sleep(for: .milliseconds(100))
        try await type("x")
        answers = [.save]
        controller.perform(.closeTab)
        try await wait { controller.model.tabs.map(\.id) == [other.id] }
        XCTAssertEqual(questions, [.save(name: "a.md")])
        let saved = await disk()
        XCTAssertEqual(saved, "xone\n")
        XCTAssertNil(drafts.draft(of: tab.location))
    }

    func testNeovim() async throws {
        let tab = try await edit("one\n")
        var opened: [DocumentLocation] = []
        var problem: DocumentError?
        controller.openInNvim = {
            if let problem { throw problem }
            opened.append($0)
        }
        controller.perform(.nvim)
        try await wait { opened == [tab.location] }
        try await write("x", in: tab)
        controller.perform(.nvim)
        try await wait { try await panel.contains(L10n.s("加 ! 强制执行", "add ! to override")) }
        XCTAssertEqual(opened.count, 1)
        try await ex("q!")
        try await wait { !tab.isEditing && tab.load == nil }
        problem = .noEditor
        controller.perform(.nvim)
        try await wait { controller.model.notice == DocumentError.noEditor.message }
    }

    func testTheCommandOfTheUser() async throws {
        let tab = try await edit("one\n")
        var opened: [DocumentLocation] = [], onDisk: [String?] = []
        var problem: OpenCommand.Problem?
        controller.openWithCommand = { [self] location async throws(OpenCommand.Problem) in
            if let problem { throw problem }
            onDisk.append(await disk())
            opened.append(location)
        }
        controller.perform(.command)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(opened, [], "there is no command")

        controller.model.command = try OpenCommand("/opt/Mark.app/Contents/MacOS/mark {path}")
        XCTAssertNil(controller.model.program(for: tab), "the file is on another machine")
        controller.perform(.command)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(opened, [])

        controller.model.isLocal = { $0 == "h" }
        XCTAssertEqual(controller.model.program(for: tab), "Mark")
        controller.perform(.command)
        try await wait { opened == [tab.location] }
        XCTAssertEqual(questions, [])
        controller.perform(.command, isRepeat: true)

        // What is not saved stays, unless the user says something else.
        try await write("x", in: tab)
        answers = [.cancel]
        controller.perform(.command)
        try await wait { questions == [.save(name: "a.md")] }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(tab.isDirty)
        answers = [.save]
        controller.perform(.command)
        try await wait { opened.count == 2 }
        XCTAssertEqual(onDisk, ["one\n", "xone\n"], "the program reads what was just saved")

        // While the question is there, the user goes back to this window in the settings.
        try await write("y", in: tab)
        let command = controller.model.command, ask = controller.ask
        controller.ask = { [self] _ in
            controller.model.command = nil
            return .save
        }
        controller.perform(.command)
        try await wait { await disk() == "yxone\n" && !tab.isDirty }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(opened.count, 2)
        (controller.model.command, controller.ask) = (command, ask)

        try await ex("q")
        try await wait { !tab.isEditing && tab.load == nil }
        problem = .ended("Mark", code: 1, text: "no")
        controller.perform(.command)
        try await wait { controller.model.notice == problem?.message }
        problem = .ended("Mark", code: 1, text: String(repeating: "long ", count: 60))
        controller.perform(.command)
        try await wait { controller.model.notice == problem?.message }
        try await Task.sleep(for: .milliseconds(200))
        let content = try XCTUnwrap(controller.window?.contentView), notice = try XCTUnwrap(content.subviews.first { $0 is DocumentNoticeHost })
        content.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(notice.frame.width, content.bounds.width)
        XCTAssertGreaterThan(notice.frame.width, 300)

        var late: [DocumentLocation] = []
        controller.onLateProblem = { location, _ in late.append(location) }
        controller.openWithCommand = { [self] _ async throws(OpenCommand.Problem) in
            controller.close()
            throw .noProgram("Mark")
        }
        controller.perform(.command)
        try await wait { late == [.file(hostID: "h", path: "/w/a.md")] }
    }

    func testACopyStaysInTheWindow() async throws {
        controller.model.command = try OpenCommand("mark {host}:{path}")
        await files.fail(nil)
        controller.open(.copy(url: "/v1/media/1", name: "a.md"))
        let tab = try XCTUnwrap(controller.model.selected)
        try await wait { tab.hasContent }
        XCTAssertNil(controller.model.program(for: tab))
    }

    func testAWindowWithNeovimEnds() {
        func snapshot(_ online: Bool, _ keys: [String]) -> HostSnapshot {
            let items = keys.map { AgentItem(key: $0, pane: PaneInfo(hostID: "h", paneID: String($0.dropFirst(2))), provider: .shell, state: .idle, displayName: $0) }
            return HostSnapshot(host: HostConfig(id: "h", label: "h", ssh: "h"), online: online, items: items)
        }
        var windows = NvimWindows()
        let tab = UUID()
        windows.add("h:p-1", on: "h", before: tab)
        XCTAssertEqual(windows.takeEnded(in: [snapshot(true, ["h:p-0", "h:p-1"])]), [])
        XCTAssertEqual(windows.takeEnded(in: [snapshot(false, [])]), [], "only away")
        XCTAssertEqual(windows.takeEnded(in: []), [])
        XCTAssertEqual(windows.takeEnded(in: [snapshot(true, ["h:p-0"])]), [.init(paneKey: "h:p-1", before: tab)])
        XCTAssertEqual(windows.takeEnded(in: [snapshot(true, ["h:p-0"])]), [])
    }

    func testLeavingDuringASaveShowsWhatWasSaved() async throws {
        let tab = try await edit("one\n")
        try await write("x", in: tab)
        await files.hold(true)
        let saving = Task { await controller.save(tab) }
        try await wait { tab.saving != nil }
        try await Task.sleep(for: .milliseconds(100))
        try await ex("q!")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(tab.isEditing, "it waits for the save")
        await files.hold(false)
        let isSaved = await saving.value
        XCTAssertTrue(isSaved)
        try await wait { !tab.isEditing && tab.load == nil }
        let shown = try await js("return document.querySelector('#nekox-page').innerText") as? String
        XCTAssertEqual(shown, "xone")
        await controller.edit(tab)
        let again = try await text
        XCTAssertEqual(again, "xone\n")
    }

    func testTheWebProcessEndsDuringASave() async throws {
        let tab = try await edit("one\n")
        try await write("a", in: tab)
        await files.hold(true)
        let saving = Task { await controller.save(tab) }
        try await wait { tab.saving != nil }
        try await Task.sleep(for: .milliseconds(100))
        try await write("b", in: tab)
        try await wait { drafts.draft(of: tab.location)?.text == "baone\n" }
        let page = try XCTUnwrap(controller.page)
        page.webViewWebContentProcessDidTerminate(page.webView)
        await files.hold(false)
        _ = await saving.value
        try await wait { tab.isEditing && tab.isDirty }
        let restored = try await text
        XCTAssertEqual(restored, "baone\n")
        let isSaved = await controller.save(tab)
        XCTAssertTrue(isSaved, "no conflict with what was saved before")
        let saves = await files.saves
        XCTAssertEqual(saves, ["aone\n", "baone\n"])
        XCTAssertEqual(questions, [])
    }

    func testAnUnfinishedOverwriteAsksAgain() async throws {
        let tab = try await edit("one\n")
        try await write("x", in: tab)
        await files.set("theirs\n", at: "/w/a.md")
        let ask = controller.ask
        controller.ask = { [files] question in
            await files.fail(.offline)
            return await ask(question)
        }
        answers = [.overwrite, .cancel]
        var isSaved = await controller.save(tab)
        XCTAssertFalse(isSaved)
        await files.fail(nil)
        await controller.refresh(tab)
        XCTAssertNotNil(tab.newerVersion)
        controller.ask = ask
        isSaved = await controller.save(tab)
        XCTAssertFalse(isSaved)
        XCTAssertEqual(questions.count, 2)
        let now = await disk()
        XCTAssertEqual(now, "theirs\n")
    }

    func testADraftKeepsItsVersion() async throws {
        let first = try await edit("one\n", at: "/w/a.md")
        try await write("x", in: first)
        try await wait { drafts.draft(of: first.location) != nil }
        _ = try await open("b", at: "/w/b.md")
        // It is not in front, so there is no editor for it after this.
        let page = try XCTUnwrap(controller.page)
        page.webViewWebContentProcessDidTerminate(page.webView)
        await files.set("theirs\n", at: "/w/a.md")
        XCTAssertTrue(first.isDirty)
        let isSaved = await controller.save(first)
        XCTAssertFalse(isSaved)
        XCTAssertEqual(questions, [.conflict(name: "a.md")])
        let now = await disk()
        XCTAssertEqual(now, "theirs\n")

        // The file says the same as the draft by now.
        await files.set("xone\n", at: "/w/a.md")
        controller.select(first)
        // The page is asked whether they differ once more after the editor is there.
        try await wait { first.isEditing && !first.isDirty && first.load == nil && first.newerVersion == nil }
        XCTAssertNil(drafts.draft(of: first.location))
    }

    func testNoKeysForADocumentBehindAnother() async throws {
        let tab = try await edit("one\n")
        try await press("i")
        controller.open(.file(hostID: "h", path: "/w/none.md"))
        try await wait { controller.model.selected?.problem == .notFound }
        try await wait { try await js("return nekox.editor.view() === undefined && !document.querySelector('.cm-editor')") as? Bool == true }
        controller.select(tab)
        try await wait { try await text == "one\n" }
        let isShown = try await js("return !!document.querySelector('#nekox-editor .cm-editor')") as? Bool
        XCTAssertEqual(isShown, true)
    }

    func testPicturesOfTheDocument() async throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 7, pixelsHigh: 5, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        await files.set(png, for: "img/a%20b.png?x#y")
        await files.set(Data("<svg xmlns='http://www.w3.org/2000/svg' width='9' height='4' onload=\"document.title='ran'\"><script>document.title='ran'</script></svg>".utf8), for: "b.svg")
        await files.set(Data("no picture".utf8), for: "bad.png")
        _ = try await open("""
        ![a](<img/a b.png?x#y>) ![b](b.svg) ![gone](gone.png) ![bad](bad.png)

        ![abs](/etc/a.png) ![web](https://example.com/a.png) ![up](file:///etc/a.png) ![text](notes.txt) ![own](nekox-doc://app/viewer.css)

        <img src="b.svg" onerror="document.title='ran'">

        `![code](code.png)`
        """)
        try await wait { try await js("return document.querySelectorAll('img.local-picture').length") as? Int == 3 }
        let sizes = try await js("return [...document.querySelectorAll('img.local-picture')].map((i) => i.naturalWidth)") as? [Int]
        XCTAssertEqual(sizes, [7, 9, 9])
        try await wait { await files.asked.count == 5 }
        let asked = await files.asked
        XCTAssertEqual(Set(asked), ["img/a%20b.png?x#y", "b.svg", "gone.png", "bad.png"])
        let title = try await js("return document.title") as? String
        XCTAssertEqual(title, "")
        let labels = try await js("return document.querySelectorAll('.picture').length") as? Int
        XCTAssertEqual(labels, 6)
        // One that is there later.
        await files.set(png, for: "gone.png")
        controller.perform(.refresh)
        try await wait { try await js("return document.querySelectorAll('img.local-picture').length") as? Int == 4 }
    }
}
