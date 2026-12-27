import AppKit
@testable import Nekox
import XCTest

/// Only the terminal that the user is in has a cursor.
final class TerminalCursorTests: TerminalMouseTestCase {
    private func waitForPicture(_ what: String, of pane: Pane, _ isRight: @escaping (Data) -> Bool) async throws {
        try await wait(what) { self.pixels(of: pane.slot.terminalView).map(isRight) == true }
    }

    /// Once nothing changes any more.
    private func picture(of view: NSView) async throws -> Data {
        var last: Data?
        for _ in 0 ..< 40 {
            try await Task.sleep(for: .milliseconds(80))
            let next = pixels(of: view)
            if let next, next == last { return next }
            last = next
        }
        return try XCTUnwrap(last)
    }

    func testWithoutTheFocusItLooksAsIfThereWereNone() async throws {
        let on = "\u{1B}[?25h", off = "\u{1B}[?25l"
        let screen = "\u{1B}[34mMgWÅ\u{1B}[0m \u{1B}[7mvim\u{1B}[0m 中文 end\r\n"
        // On a letter, a letter with colours, one half of a wide character, and nothing. As a box, a line and a bar, and in a colour of its own.
        for (place, look) in [
            ("\u{1B}[1;1H", "\u{1B}[2 q"), ("\u{1B}[1;7H", "\u{1B}[4 q"), ("\u{1B}[1;10H", "\u{1B}[6 q"),
            ("\u{1B}[1;11H", "\u{1B}[2 q\u{1B}]12;#ff0000\u{07}"), ("\u{1B}[5;5H", "\u{1B}[2 q"),
        ] {
            let name = (place + look).debugDescription
            let pane = try await makePane(screen + look + place + off)
            let without = try await picture(of: pane.slot.terminalView)
            pane.output(on)
            try await waitForPicture("cursor \(name)", of: pane) { $0 != without }
            let with = try await picture(of: pane.slot.terminalView)

            pane.window.makeFirstResponder(nil)
            try await waitForPicture("no cursor \(name)", of: pane) { $0 == without }
            // The program goes on, and shows its cursor whenever it is done.
            pane.output("\u{1B}7\(off)\u{1B}[3;1Hx\u{08} \(on)\u{1B}8")
            let later = try await picture(of: pane.slot.terminalView)
            XCTAssertEqual(later, without, name)

            pane.slot.focus(in: pane.window)
            try await waitForPicture("cursor again \(name)", of: pane) { $0 == with }

            // Another app is in front.
            pane.window.isInFront = false
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: pane.window)
            try await waitForPicture("not in front \(name)", of: pane) { $0 == without }
            pane.window.isInFront = true
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: pane.window)
            try await waitForPicture("in front \(name)", of: pane) { $0 == with }

            // The program hides it, and it stays hidden.
            pane.window.makeFirstResponder(nil)
            pane.output(off)
            pane.slot.focus(in: pane.window)
            let hidden = try await picture(of: pane.slot.terminalView)
            XCTAssertEqual(hidden, without, name)
        }
    }

    func testProgramsHearOfTheFocus() async throws {
        let pane = try await makePane("hello\u{1B}[?1004h")
        pane.window.makeFirstResponder(nil)
        try await wait("focus out") { pane.transport.input.hasSuffix("\u{1B}[O") }
        pane.slot.focus(in: pane.window)
        try await wait("focus in") { pane.transport.input.hasSuffix("\u{1B}[I") }
    }

    func testAShellOnThisMac() async throws {
        let slot = ShellFactory().shell("sleep 30")
        let window = show(slot.terminalView)
        defer { slot.terminate() }
        slot.setVisible(true)
        try slot.start()
        // The window gives it the focus as soon as it is there.
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(500))
        let without = try await picture(of: slot.terminalView)
        slot.focus(in: window)
        try await wait("cursor") { self.pixels(of: slot.terminalView) != without }
        window.makeFirstResponder(nil)
        try await wait("no cursor") { self.pixels(of: slot.terminalView) == without }
        // It blinks with the focus, and may not come back without it.
        for _ in 0 ..< 15 {
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(pixels(of: slot.terminalView), without)
        }
    }

    /// The terminal keeps only the last megabyte of what comes before it is in a window.
    func testMuchOutputBeforeItIsInAWindow() async throws {
        let done = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: done) }
        let slot = ShellFactory().shell("yes 'some more text' | head -c 3000000; touch '\(done.path)'; sleep 30")
        defer { slot.terminate() }
        try slot.start()
        try await wait("output") { FileManager.default.fileExists(atPath: done.path) }
        try await Task.sleep(for: .milliseconds(200))

        let window = show(slot.terminalView, isInFront: false)
        slot.setVisible(true)
        let first = try await picture(of: slot.terminalView)
        XCTAssertEqual((slot.terminalView as? LinkTerminalView)?.showsCursor, false)
        window.isInFront = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        slot.focus(in: window)
        try await wait("cursor") { self.pixels(of: slot.terminalView) != first }
        window.makeFirstResponder(nil)
        // This one was told while the terminal was there.
        let later = try await picture(of: slot.terminalView)
        XCTAssertEqual(first, later)
    }

    // MARK: What the terminal is told

    private func run(_ parts: [String], hiddenFrom start: Int = 0) -> String {
        run(parts.map { Data($0.utf8) }, hiddenFrom: start)
    }

    private func run(_ parts: [Data], hiddenFrom start: Int) -> String {
        var filter = CursorFilter()
        var result = Data()
        for (index, part) in parts.enumerated() {
            if index == start { result += filter.show(false) ?? Data() }
            result += filter.filter(part)
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// Ghostty takes 24 numbers, and with more of them it ignores all.
    private func manyModes(_ count: Int) -> String {
        "\u{1B}[?" + String(repeating: "2004;", count: count - 1) + "25h"
    }

    func testOnlyWhatShowsTheCursorIsFollowedByAnotherWord() {
        let off = "\u{1B}[?25l"
        XCTAssertEqual(run(["a", "b"]), off + "ab")
        for text in ["\u{1B}[?25h", "\u{1B}[?12;25h", "\u{1B}[?25;1h", "\u{1B}c", "\u{1B}[!p", "\u{1B}[?25r", "\u{1B}[?025h", "\u{1B}[?;25h", manyModes(24)] {
            XCTAssertEqual(run(["a\(text)b"]), "\(off)a\(text)\(off)b", text.debugDescription)
        }
        for text in ["\u{1B}[25h", "\u{1B}[?25l", "\u{1B}[?250h", "\u{1B}[?1049h", "\u{1B}(c", "\u{1B}]0;\u{07}", "\u{1B}P[?25h\u{1B}\\", "\u{1B}[?25$p", "\u{1B}[?25s", "\u{1B}[?25:1h", "\u{1B}[?25;1$h", "\u{1B}[?25;1?h", "\u{1B}[1!p", manyModes(25)] {
            XCTAssertEqual(run(["a\(text)b"]), "\(off)a\(text)b", text.debugDescription)
        }
        // With the user in it nothing changes at all.
        var filter = CursorFilter()
        let data = Data("a\u{1B}[?25l\u{1B}[?25h\u{1B}cb".utf8)
        XCTAssertEqual(filter.filter(data), data)
    }

    func testTheProgramGetsBackWhatItWants() {
        func shown(after text: String) -> Data? {
            var filter = CursorFilter()
            _ = filter.show(false)
            _ = filter.filter(Data(text.utf8))
            return filter.show(true)
        }
        XCTAssertEqual(shown(after: "a"), CursorFilter.on)
        XCTAssertNil(shown(after: "\u{1B}[?25l"))
        XCTAssertEqual(shown(after: "\u{1B}[?25l\u{1B}[?25h"), CursorFilter.on)
        XCTAssertEqual(shown(after: "\u{1B}[?25s\u{1B}[?25l\u{1B}[?25r"), CursorFilter.on)
        XCTAssertNil(shown(after: "\u{1B}[?25l\u{1B}[?25s\u{1B}[?25h\u{1B}[?25r"))
        XCTAssertEqual(shown(after: "\u{1B}[?25l\u{1B}c"), CursorFilter.on)
        XCTAssertNil(shown(after: "\u{1B}[?025l"))
        for ignored in ["\u{1B}[?25;1$l", "\u{1B}[?25;1?l", "\u{1B}[?25:1l"] {
            XCTAssertEqual(shown(after: ignored), CursorFilter.on, ignored.debugDescription)
        }
    }

    /// Ghostty takes the controls with 8 bits in some places only.
    func testControlsWithEightBits() {
        func told(after bytes: [UInt8]) -> Data? {
            var filter = CursorFilter()
            _ = filter.filter(Data(bytes))
            return filter.show(false)
        }
        // These are over, so the terminal can be told at once.
        for start in ["\u{1B}_G", "\u{1B}^a", "\u{1B}Xa", "\u{1B}[1", "\u{1B}", "\u{1B}("] {
            XCTAssertEqual(told(after: start.utf8 + [0x9C]), CursorFilter.off, start.debugDescription)
        }
        // These go on: it may be a part of a character.
        for start in ["\u{1B}Pq", "\u{1B}]0;"] {
            XCTAssertNil(told(after: start.utf8 + [0x9C]), start.debugDescription)
        }
        // And these begin another one.
        for start: UInt8 in [0x90, 0x98, 0x9B, 0x9D, 0x9E, 0x9F] {
            XCTAssertNil(told(after: Array("\u{1B}_G".utf8) + [start]), "\(start)")
        }
    }

    /// The focus can go in the middle of a character, a sequence or a string, and none of them may break.
    func testNothingIsPutIntoTheMiddleOfAnything() {
        let off = "\u{1B}[?25l"
        let pieces = ["é", "中", "🎉", "\u{1B}[1;32m", "\u{1B}(B", "\u{1B}]0;中文 title\u{07}", "\u{1B}]8;;https://a.b\u{1B}\\", "\u{1B}P1$r0m\u{1B}\\", "\u{1B}_Ga=T;AAAA\u{1B}\\", "\u{1B}[?1049h"]
        for piece in pieces {
            let all = Data("a\(piece)b".utf8)
            for cut in 0 ... all.count {
                // Byte by byte, as well as in two parts.
                let bytes = all.map { Data([$0]) }
                for (parts, start) in [([Data(all.prefix(cut)), Data(all.dropFirst(cut))], 1), (bytes, cut)] where start < parts.count {
                    let result = run(parts, hiddenFrom: start)
                    XCTAssertTrue(
                        ["\(off)a\(piece)b", "a\(off)\(piece)b", "a\(piece)\(off)b", "a\(piece)b\(off)"].contains(result),
                        "\(piece.debugDescription) at \(cut): \(result.debugDescription)"
                    )
                }
            }
        }
    }
}
