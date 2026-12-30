import AppKit
@testable import Nekox
import XCTest

/// What programs hear of light and dark. No terminal is there: the test says what Ghostty would.
@MainActor
final class TerminalOutputTests: XCTestCase {
    private final class Program: @unchecked Sendable {
        private let lock = NSLock()
        private var all = Data()
        var got: String { lock.withLock { String(decoding: all, as: UTF8.self) } }
        func take(_ data: Data) { lock.withLock { all += data } }
    }

    private let ask = "\u{1B}[?2031h", dark = "\u{1B}[?997;1n", light = "\u{1B}[?997;2n"
    private var program = Program()
    private var output: TerminalOutput!
    private var isDark = true

    override func setUp() async throws {
        let program = Program()
        self.program = program
        isDark = true
        output = TerminalOutput(write: { program.take($0) }, resize: { _ in })
        output.isDark = { [weak self] in self?.isDark }
    }

    private func item(_ id: String, _ command: String, _ provider: AgentProvider = .shell) -> AgentItem {
        AgentItem(key: "h:\(id)", pane: PaneInfo(hostID: "h", hostLabel: "h", paneID: id, session: "s", windowName: id, fgCommand: command), provider: provider, state: .idle, displayName: id)
    }

    private func write(_ text: String, of pane: String? = nil) { output.receive(Data(text.utf8), of: pane) }

    /// Returns all that the program has got, once nothing more comes.
    private func ghostty(_ text: String) async throws -> String {
        output.session.sendInput(Data(text.utf8))
        return try await rest()
    }

    private func rest() async throws -> String {
        try await Task.sleep(for: .milliseconds(30))
        return program.got
    }

    func testOnlyWhoAskedIsTold() async throws {
        var got = try await ghostty(dark)
        XCTAssertEqual(got, "")
        // In pieces, and together with something else.
        write("\u{1B}[?20")
        write("31;1004h")
        got = try await ghostty(dark)
        XCTAssertEqual(got, dark)
        write("\u{1B}[?2031l")
        got = try await ghostty(dark)
        XCTAssertEqual(got, dark)
        write("\(ask)\u{1B}c")
        got = try await ghostty(dark)
        XCTAssertEqual(got, dark)
    }

    func testWhatIsSavedComesBack() async throws {
        write("\(ask)\u{1B}[?2031s\u{1B}[?2031l")
        var got = try await ghostty(dark)
        XCTAssertEqual(got, "")
        write("\u{1B}[?2031r")
        got = try await ghostty(dark)
        XCTAssertEqual(got, dark)
    }

    /// For one change Ghostty says first what was, then what is.
    func testItIsToldOnceWhatIsNow() async throws {
        write(ask)
        output.session.sendInput(Data(light.utf8))
        let got = try await ghostty(dark)
        XCTAssertEqual(got, dark)
    }

    func testEveryQuestionGetsAnAnswer() async throws {
        write("\u{1B}[?996n\u{1B}[?996")
        write("n")
        output.session.sendInput(Data(dark.utf8))
        var got = try await ghostty(dark)
        XCTAssertEqual(got, dark + dark)
        got = try await ghostty(dark)
        XCTAssertEqual(got, dark + dark, "nobody has asked again")
    }

    /// Keys and text come through as they are, whatever is between them.
    func testNothingElseIsLost() async throws {
        var got = try await ghostty("ab\(dark)\u{1B}[A\(light)c")
        XCTAssertEqual(got, "ab\u{1B}[Ac")
        write(ask)
        got = try await ghostty("x\(light)y")
        XCTAssertEqual(got, "ab\u{1B}[Acxy\(dark)")
        for text in ["\u{1B}[?997;", "\u{1B}[?997;3n", "\u{1B}[?997;1", "\u{1B}[?997;1u", "997;1n", "\u{1B}", "\u{1B}[?1;2c", "\u{1B}[200~中文\r\u{1B}[201~", "\u{1B}[?997;\u{1B}[?997;5n!"] {
            let before = program.got
            got = try await ghostty(text)
            XCTAssertEqual(got, before + text)
        }
        // A big paste, with a report in the middle.
        let paste = String(repeating: "paste ü 0123456789\r", count: 60000), before = program.got.utf8.count
        got = try await ghostty(paste + dark + paste)
        XCTAssertEqual(got.utf8.count, before + 2 * paste.utf8.count + dark.utf8.count)
    }

    func testWhatComesLateIsNotForTheNextPane() async throws {
        let first = item("1", "nvim"), second = item("2", "cat")
        output.follow(first)
        write("\(ask)\u{1B}[?996n")
        // Said on the way, and arrives when the other one is here.
        output.session.sendInput(Data(light.utf8))
        output.leavePane()
        output.session.sendInput(Data(light.utf8))
        write("\u{1B}[?2031l\(ask)", of: first.key)
        output.begin(second, reset: Data())
        write("\(ask)\u{1B}[?996n", of: first.key)
        var got = try await ghostty(light + light)
        XCTAssertEqual(got, "")

        // It asks for itself.
        write(ask, of: second.key)
        got = try await ghostty(light)
        XCTAssertEqual(got, dark)
        output.begin(first, reset: Data())
        got = try await ghostty(light)
        XCTAssertEqual(got, dark + dark)
    }

    /// It is told once it is in front again.
    func testAProgramThatRunsAnotherHearsOfItLater() async throws {
        output.follow(item("1", "nvim"))
        write(ask)
        output.begin(item("2", "cat"), reset: Data())
        output.begin(item("1", "make"), reset: Data())
        var got = try await ghostty(dark)
        XCTAssertEqual(got, "")
        output.follow(item("1", "nvim"))
        got = try await rest()
        XCTAssertEqual(got, dark)
        output.follow(item("1", "nvim"))
        got = try await rest()
        XCTAssertEqual(got, dark)
    }
}
