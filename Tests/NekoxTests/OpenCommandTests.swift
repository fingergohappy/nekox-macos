import Foundation
@testable import Nekox
import XCTest

/// With real programs: short scripts in a folder of their own. None of them stays for more than a few seconds.
@MainActor
final class OpenCommandTests: XCTestCase {
    private var folder = ""
    /// Everything that anybody could take for something else than a name.
    private let names = [
        "a b.md", "it's \"new\".md", "$(touch nekox-was-here).md", "`touch nekox-was-here`.md", "a;touch nekox-was-here;.md", "a\nb.md", "a\\b.md",
        "*?[a].md", "~.md", "-rf.md", "{host}{path}.md", "%20&|<>#!.md", "笔记（一）.md",
        // The same letter in both of its forms.
        "caf\u{e9}.md", "cafe\u{301}.md", "が.md", "か\u{3099}.md",
    ]

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox open \(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(atPath: folder) }

    private func script(_ name: String, _ text: String, mode: Int = 0o755) throws -> String {
        let path = "\(folder)/\(name)"
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "#!/bin/sh\n\(text)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        return path
    }

    private func words(_ text: String) -> [String]? { try? OpenCommand(text).words }

    private func problem(_ command: String, _ path: String = "/a.md", patience: TimeInterval = 10, environment: [String: String] = [:]) async throws -> OpenCommand.Problem? {
        let command = try OpenCommand(command)
        do {
            try await command.open(host: "h", path: path, patience: patience, environment: environment.merging(["PATH": "/usr/bin:/bin", "HOME": folder]) { own, _ in own })
            return nil
        } catch { return error }
    }

    private func wait(_ what: String, _ isDone: () -> Bool) async throws {
        for _ in 0 ..< 200 where !isDone() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isDone(), "never came: \(what)")
    }

    func testACommandIsSplitAsItIsQuoted() {
        XCTAssertEqual(words("markpad {host}:{path}"), ["markpad", "{host}:{path}"])
        XCTAssertEqual(words("  a\t-x \n {path}  "), ["a", "-x", "{path}"])
        XCTAssertEqual(words(#""/My Apps/a" 'b c' d\ e "" {path}"#), ["/My Apps/a", "b c", "d e", "", "{path}"])
        XCTAssertEqual(words(#"a x"y z"'"' "\"\\\n" '\' {path}"#), ["a", #"xy z""#, #""\\n"#, #"\"#, "{path}"])
        // Nothing of a shell.
        XCTAssertEqual(words("a $HOME;b | c > `d` $(e) * {path}"), ["a", "$HOME;b", "|", "c", ">", "`d`", "$(e)", "*", "{path}"])
    }

    func testWhatIsNoCommand() {
        func problem(_ text: String) -> OpenCommand.Problem? {
            do { _ = try OpenCommand(text) } catch { return error }
            return nil
        }
        XCTAssertEqual(problem("  \n"), .empty)
        for text in ["a \"{path}", "a '{path}", "a {path} \"b\\\""] { XCTAssertEqual(problem(text), .openQuote) }
        for text in ["a", "a {host}", "{path}", "a { path }"] { XCTAssertEqual(problem(text), .noPath) }
        XCTAssertNil(problem("a --file={path}"))
    }

    func testTheNameOfAProgram() throws {
        XCTAssertEqual(try OpenCommand("\(OpenCommand.markPad) {host}:{path}").name, "MarkPad")
        XCTAssertEqual(try OpenCommand("~/bin/edit {path}").name, "edit")
    }

    func testPlaceholdersAreFilledOnce() throws {
        let command = try OpenCommand("~/x -u axon://{host}{path} {path} ~/y {host}")
        XCTAssertEqual(command.arguments(host: "{path}", path: "/{host}/{path}", home: "/u"), ["-u", "axon://{path}/{host}/{path}", "/{host}/{path}", "/u/y", "{path}"])
        for name in names {
            let arguments = try OpenCommand("x {host}:{path}").arguments(host: "h", path: "/w/\(name)", home: "/u")
            XCTAssertEqual(arguments.map { Data($0.utf8) }, [Data("h:/w/\(name)".utf8)])
        }
    }

    func testWhichFilesItTakes() throws {
        let some = try OpenCommand("x {path}"), all = try OpenCommand("x {host}:{path}"), isLocal = { $0 == "here" }
        XCTAssertTrue(some.takes(.file(hostID: "here", path: "/a.md"), isLocal: isLocal))
        XCTAssertFalse(some.takes(.file(hostID: "there", path: "/a.md"), isLocal: isLocal))
        XCTAssertTrue(all.takes(.file(hostID: "there", path: "/a.md"), isLocal: isLocal))
        // Neither a copy, nor what is no whole path.
        for location in [DocumentLocation.copy(url: "/v1/media/1", name: "a.md"), .file(hostID: "here", path: "~/a.md"), .file(hostID: "here", path: "/a\0.md")] {
            XCTAssertFalse(all.takes(location, isLocal: isLocal))
        }
        // A host is a name, and nothing that the program could take for something else.
        for host in ["", "-o", "a\0b", "a/b", "a:b", "a\nb"] { XCTAssertFalse(all.takes(.file(hostID: host, path: "/a.md"), isLocal: isLocal), host) }
        XCTAssertTrue(all.takes(.file(hostID: "研发 mac-1.local", path: "/a.md"), isLocal: isLocal))
        XCTAssertFalse(try OpenCommand("{host} {path}").takes(.file(hostID: "there", path: "/a.md"), isLocal: isLocal), "the program is none of them")
    }

    func testTheProgramGetsEveryNameAsItIs() async throws {
        let program = try script("write down", "printf '%s\\0' \"$PWD\" \"$@\" > \"${0%/*}/got\"")
        for name in names {
            let problem = try await problem("'\(program)' -x {host}:{path} 'b c'", "/w/\(name)")
            XCTAssertNil(problem)
            let got = try Data(contentsOf: URL(filePath: "\(folder)/got")).split(separator: 0, omittingEmptySubsequences: false).dropLast().map { Data($0) }
            XCTAssertEqual(got, ["/", "-x", "h:/w/\(name)", "b c"].map { Data($0.utf8) }, name)
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder)), ["write down", "got"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/nekox-was-here"))
    }

    func testWhereAProgramIsLookedFor() async throws {
        _ = try script("one/nekox-first", "exit 0")
        _ = try script(".local/bin/nekox-second", "nekox-first")
        _ = try script("bin/nekox-third", "exit 0")
        let environment = ["PATH": "relative::\(folder)/one"]
        for command in ["nekox-first", "nekox-second", "~/bin/nekox-third"] {
            let problem = try await problem("\(command) {path}", environment: environment)
            XCTAssertNil(problem, command)
        }
        for command in ["nekox-third", "bin/nekox-third", "./nekox-third", "~/nekox-third"] {
            let problem = try await problem("\(command) {path}", environment: environment)
            XCTAssertEqual(problem, .noProgram("nekox-third"), command)
        }
        XCTAssertEqual(OpenCommand.folders(path: "/bin:/usr/local/bin:/bin", home: "/u"), ["/bin", "/usr/local/bin", "/opt/homebrew/bin", "/u/.local/bin"])
    }

    func testWhatCannotStart() async throws {
        try FileManager.default.createDirectory(atPath: "\(folder)/Mark.app", withIntermediateDirectories: true)
        let isNone = try await problem("'\(folder)/none' {path}"), isApp = try await problem("'\(folder)/Mark.app' {path}")
        XCTAssertEqual(isNone, .noProgram("none"))
        XCTAssertEqual(isApp, .noProgram("Mark"))
        let plain = try script("plain", "exit 0", mode: 0o644)
        let isPlain = try await problem("'\(plain)' {path}")
        XCTAssertEqual(isPlain, .notStarted("plain", reason: String(cString: strerror(EACCES))))
    }

    func testAnEndWithAnErrorIsTold() async throws {
        let program = try script("fail", "echo; printf '\\033 no such host \\r\\n'; echo more; exit 3")
        let ended = try await problem("'\(program)' {path}")
        XCTAssertEqual(ended, .ended("fail", code: 3, text: "no such host"))
        let silent = try script("silent", "exit 1"), killed = try script("killed", "kill -9 $$")
        let isSilent = try await problem("'\(silent)' {path}"), isKilled = try await problem("'\(killed)' {path}")
        XCTAssertEqual(isSilent, .ended("silent", code: 1, text: ""))
        XCTAssertEqual(isKilled, .killed("killed", signal: 9))
        for problem in [OpenCommand.Problem.ended("x", code: 1, text: ""), .ended("x", code: 1, text: "y"), .killed("x", signal: 9)] { XCTAssertFalse(problem.message.isEmpty) }
    }

    func testMuchOutputIsReadButNotKept() async throws {
        let program = try script("loud", "echo start; head -c 30000000 /dev/zero; exit 4")
        let loud = try await problem("'\(program)' {path}")
        XCTAssertEqual(loud, .ended("loud", code: 4, text: "start"))
        let line = try script("line", "head -c 30000000 /dev/zero | tr '\\0' x; exit 5")
        let long = try await problem("'\(line)' {path}")
        XCTAssertEqual(long, .ended("line", code: 5, text: String(repeating: "x", count: 300)))
    }

    /// Nobody waits for an editor, and it goes on by itself.
    func testAProgramThatStays() async throws {
        let program = try script("stay", "sleep 1.5; head -c 300000 /dev/zero; echo done > \"${0%/*}/done\"; exit 1")
        let start = Date.now
        let problem = try await problem("'\(program)' {path}", patience: 0.3)
        XCTAssertNil(problem)
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 1.3)
        try await wait("the end of it") { FileManager.default.fileExists(atPath: "\(folder)/done") }
    }

    func testWhatAProgramLeavesBehindDoesNotHoldUsUp() async throws {
        let program = try script("leave", "sleep 3 & exit 2")
        let start = Date.now
        let problem = try await problem("'\(program)' {path}")
        XCTAssertEqual(problem, .ended("leave", code: 2, text: ""))
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 2.5)
    }

    func testAnEndAtTheLastMomentIsTold() async throws {
        // It ends before the time is up, and what it has left behind keeps the output open until after that.
        let program = try script("late", "sleep 8 & exit 7")
        let outcome = await ProgramStart(grace: 4).run(program, [], environment: [:], patience: 2)
        XCTAssertEqual(outcome, .ended(7, text: ""))
    }

    /// After Nekox has quit, what an editor says goes nowhere.
    func testAnEditorSurvivesTheEndOfNekox() async throws {
        let program = try script("editor", "kill -PIPE $$; echo alive > \"${0%/*}/alive\"")
        let problem = try await problem("'\(program)' {path}")
        XCTAssertNil(problem)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(folder)/alive"))
    }

    func testTheConfig() throws {
        XCTAssertFalse(NekoxConfig.defaults().opensMarkdownWithCommand)
        var config = try ConfigStore.parse(tomlString: "theme = \"auto\"")
        XCTAssertFalse(config.opensMarkdownWithCommand)
        XCTAssertEqual(config.markdownCommand, "")
        XCTAssertFalse(ConfigStore.serialize(config).contains("markdown"))
        config.markdownCommand = #""/My Apps/a\b" 'c' {host}:{path}"#
        XCTAssertEqual(try ConfigStore.parse(tomlString: ConfigStore.serialize(config)), config)
        config.opensMarkdownWithCommand = true
        XCTAssertEqual(try ConfigStore.parse(tomlString: ConfigStore.serialize(config)), config)
    }
}
