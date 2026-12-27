import AppKit
import Carbon.HIToolbox
import GhosttyTerminal
@testable import Nekox
import XCTest

final class CopyModeTests: XCTestCase {
    private func state(_ text: String, columns: Int = 80, screenRows: Int = 24, viewRows: Int = 24) -> CopyModeState {
        CopyModeState(rows: CopyScreenParser.rows(ansi: text, columns: columns), screenRows: screenRows, viewRows: viewRows)
    }

    @discardableResult
    private func type(_ keys: String, into state: inout CopyModeState) -> CopyOutcome {
        var outcome = CopyOutcome.ignored
        for key in keys { outcome = state.handle(.character(key)) }
        return outcome
    }

    func testParserKeepsColorsAndColumns() {
        let rows = CopyScreenParser.rows(ansi: "\u{1B}[1;31mred\u{1B}[0m\u{1B}[3Cx\r\n\u{1B}[38;2;1;2;3m你好\u{1B}[48;5;200m!\u{1B}[m\n\u{1B}]8;;http://a\u{07}link\u{1B}]8;;\u{1B}\\", columns: 80)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].cells.map(\.text).joined(), "red   x")
        XCTAssertEqual(rows[0].cells[0].style.foreground, .palette(1))
        XCTAssertTrue(rows[0].cells[0].style.bold)
        XCTAssertEqual(rows[0].cells[6].style, CopyStyle())
        XCTAssertEqual(rows[1].starts, [0, 2, 4])
        XCTAssertEqual(rows[1].cells[0].style.foreground, .rgb(1, 2, 3))
        XCTAssertEqual(rows[1].cells[2].style.background, .palette(200))
        XCTAssertEqual(rows[2].cells.map(\.text).joined(), "link")
        XCTAssertEqual(rows[1].index(atColumn: 3), 1)
        // A cut-off sequence and a huge cursor move must not break anything.
        XCTAssertEqual(CopyScreenParser.rows(ansi: "a\u{1B}[999999999Cb\u{1B}[3", columns: 10)[0].width, 11)
    }

    func testCharacterWidthsMatchTheTerminal() {
        for (text, width) in [("a", 1), ("中", 2), ("，", 2), ("─", 1), ("✶", 1), ("⏵", 1), ("❯", 1), ("🔇", 2), ("✅", 2), ("⚙", 1), ("\u{FE0F}", 0), ("\u{0301}", 0), ("한", 2)] {
            XCTAssertEqual(CopyScreenParser.width(of: text.unicodeScalars.first!), width, text)
        }
    }

    func testCopyJoinsWrappedRowsButNotRules() {
        var s = state("abcdefghij\nklm  \n──────────\nnext", columns: 10)
        type("ggVG", into: &s)
        XCTAssertEqual(type("y", into: &s), .copy("abcdefghijklm\n──────────\nnext"))
        // A double-width character that doesn't fit moves to the next row and leaves one column empty.
        var wide = state("abcdefg中\n文", columns: 10)
        type("ggvG", into: &wide)
        XCTAssertEqual(type("y", into: &wide), .copy("abcdefg中文"))
        // One leading blank is the space between words. An indent starts a new line.
        var space = state("1234567890\n next\n1234567890\n  indented", columns: 10)
        type("ggVG", into: &space)
        XCTAssertEqual(type("y", into: &space), .copy("1234567890 next\n1234567890\n  indented"))
    }

    func testCharacterAndBlockSelection() {
        var s = state("one two\n你好 world\nlast")
        type("gwv", into: &s)
        type("j", into: &s)
        XCTAssertEqual(s.column(of: s.cursor), 2 + 2 - 0, "column 4 is the space after the two wide characters")
        XCTAssertEqual(type("y", into: &s), .copy("two\n你好"))

        var block = state("a你b\nabcd\n\nabcd")
        type("gl", into: &block)
        XCTAssertEqual(block.handle(.control("v")), .changed)
        type("jjj", into: &block)
        XCTAssertEqual(type("y", into: &block), .copy("你\nbc\n\nbc"))

        var swap = state("one two three")
        type("wve", into: &swap)
        type("o", into: &swap)
        type("b", into: &swap)
        XCTAssertEqual(type("y", into: &swap), .copy("one two"))
    }

    func testLeavingWithoutSelectionCopiesNothing() {
        for key in [CopyKey.character("y"), .enter, .escape, .character("q")] {
            var s = state("text")
            XCTAssertEqual(s.handle(key), .exit)
        }
    }

    func testWordMovementAndLineEnds() {
        var s = state("foo.bar  中文字 x_1\n\nend  ")
        type("g", into: &s)
        var cells: [Int] = []
        for _ in 0 ..< 5 {
            type("w", into: &s)
            cells.append(s.cursor.cell)
        }
        XCTAssertEqual(cells, [3, 4, 9, 13, 0])
        XCTAssertEqual(s.cursor.row, 2)
        type("b", into: &s)
        XCTAssertEqual(s.cursor, .init(row: 0, cell: 13))
        type("bb", into: &s)
        XCTAssertEqual(s.cursor.cell, 4)
        type("e", into: &s)
        XCTAssertEqual(s.cursor.cell, 6)
        type("$", into: &s)
        XCTAssertEqual(s.cursor.cell, 15)
        type("jj", into: &s)
        XCTAssertEqual(s.cursor, .init(row: 2, cell: 2))
        // The edges are safe.
        type("wwweeehhhhhjjjgbbbkkk0^", into: &s)
        XCTAssertEqual(s.cursor, .init(row: 0, cell: 0))
        var empty = state("")
        type("wbe$0^gGjkhlvoyn", into: &empty)
        _ = empty.handle(.control("v"))
        XCTAssertEqual(type("y", into: &empty), .copy(""))
    }

    func testScrollingKeepsTheCursorOnScreen() {
        let text = (0 ..< 100).map { "line \($0)" }.joined(separator: "\n")
        var s = state(text, screenRows: 20, viewRows: 20)
        XCTAssertEqual(s.top, 80)
        XCTAssertEqual(s.cursor.row, 99)
        _ = s.handle(.control("u"))
        XCTAssertEqual(s.top, 70)
        XCTAssertEqual(s.cursor.row, 89)
        type("g", into: &s)
        XCTAssertEqual(s.top, 0)
        s.scroll(by: 30)
        XCTAssertEqual([s.top, s.cursor.row], [30, 30])
        s.setViewRows(5)
        XCTAssertTrue((s.top ..< s.top + 5).contains(s.cursor.row))
        s.scroll(by: 10000)
        XCTAssertEqual(s.top, 95)
        s.scroll(by: -10000)
        XCTAssertEqual(s.top, 0)
    }

    func testSearch() {
        var s = state("Alpha\n中文 alpha beta\nALPHA")
        XCTAssertTrue(s.search("alpha", forward: false))
        XCTAssertEqual(s.matches.count, 3)
        XCTAssertEqual(s.cursor, .init(row: 1, cell: 3))
        type("n", into: &s)
        XCTAssertEqual(s.cursor.row, 0)
        type("N", into: &s)
        XCTAssertEqual(s.cursor.row, 1)
        XCTAssertTrue(s.search("Alpha", forward: true), "capital letters make the search exact")
        XCTAssertEqual(s.matches.count, 1)
        XCTAssertTrue(s.search("文", forward: true))
        XCTAssertEqual(s.cursor, .init(row: 1, cell: 1))
        let before = s.cursor
        XCTAssertFalse(s.search("missing", forward: true))
        XCTAssertEqual(s.cursor, before)
    }

    @MainActor
    func testViewTakesKeysFromAChineseInputMethodAndCopies() throws {
        let palette = ThemePresets.crispDark
        let view = CopyModeView(
            frame: NSRect(x: 0, y: 0, width: 400, height: 200),
            rows: CopyScreenParser.rows(ansi: "hello world", columns: 40),
            screenRows: 10, cell: NSSize(width: 8, height: 16), padding: NSPoint(x: 16, y: 14), palette: { palette }
        )
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        XCTAssertNil(view.inputContext, "without an input context, letters are never composed")
        view.takeFocus()
        XCTAssertTrue(window.firstResponder === view)
        var results: [String?] = []
        view.onFinish = { results.append($0) }

        view.perform(.character("/"))
        XCTAssertFalse(window.firstResponder === view)
        view.takeFocus()
        XCTAssertFalse(window.firstResponder === view, "a refresh must not interrupt typing a search")
        // Another split took the focus while the search was open. Coming back must not leave the keys there.
        let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        view.addSubview(other)
        window.makeFirstResponder(other)
        view.takeFocus()
        XCTAssertFalse(window.firstResponder === other)
        XCTAssertTrue((window.firstResponder as? NSTextView)?.isFieldEditor == true, "back in the search field")
        other.removeFromSuperview()
        view.finishSearch("world")
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertEqual(view.state.cursor.cell, 6)
        for (code, text) in [(kVK_ANSI_V, "v"), (kVK_ANSI_E, "e"), (kVK_ANSI_Y, "y")] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)))
            view.keyDown(with: event)
        }
        XCTAssertEqual(results, ["world"])
    }

    @MainActor
    func testTheInputMethodMakesWayForCopyMode() {
        final class KeyWindow: NSWindow {
            var key = true
            override var isKeyWindow: Bool { key }
        }
        var source = "pinyin"
        let view = CopyModeView(
            frame: NSRect(x: 0, y: 0, width: 400, height: 200),
            rows: CopyScreenParser.rows(ansi: "hello 世界", columns: 40),
            screenRows: 10, cell: NSSize(width: 8, height: 16), padding: .zero,
            inputSources: InputSources(current: { source }, latin: { source == "abc" ? nil : "abc" }, select: { source = $0; return true }),
            palette: { ThemePresets.crispDark }
        )
        let window = KeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        defer { window.close() }
        view.takeFocus()
        XCTAssertEqual(source, "abc")

        view.perform(.character("/"))
        XCTAssertEqual(source, "pinyin", "the search may be for Chinese")
        view.finishSearch("世")
        XCTAssertEqual(source, "abc")

        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertEqual(source, "pinyin", "another window is in front")
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(source, "abc")

        view.removeFromSuperview()
        XCTAssertEqual(source, "pinyin", "back in the terminal")
    }

    @MainActor
    func testKeysWorkWithAChineseInputMethod() throws {
        let cases: [(code: Int, mods: NSEvent.ModifierFlags, typed: String, key: CopyKey)] = [
            (kVK_ANSI_4, .shift, "¥", .character("$")),
            (kVK_ANSI_6, .shift, "……", .character("^")),
            (kVK_ANSI_Slash, .shift, "？", .character("?")),
            (kVK_ANSI_LeftBracket, .control, "【", .control("[")),
            (kVK_ANSI_4, .shift, "$", .character("$")),
            (kVK_ANSI_Slash, [], "/", .character("/")),
        ]
        for c in cases {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: c.mods, timestamp: 0, windowNumber: 0, context: nil, characters: c.typed, charactersIgnoringModifiers: c.typed, isARepeat: false, keyCode: UInt16(c.code)))
            XCTAssertEqual(CopyModeView.key(for: event), c.key, c.typed)
        }
    }

    @MainActor
    func testTextIsDrawnWithTheFontOfTheTerminal() {
        let faces = TerminalFont.faces(ofSize: 13)
        XCTAssertEqual(faces.count, 4)
        if NSFontManager.shared.availableMembers(ofFontFamily: TerminalFont.family) == nil {
            XCTAssertEqual(faces.map(\.fontName), ["Regular", "Bold", "Italic", "BoldItalic"].map { "JetBrainsMono-" + $0 })
        }
        let widths = Set(faces.map { ("0" as NSString).size(withAttributes: [.font: $0]).width })
        XCTAssertEqual(widths.count, 1, "all faces share one grid")
    }
}
