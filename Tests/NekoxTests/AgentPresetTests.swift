import Foundation
@testable import Nekox
import XCTest

/// Codex starts without its shared server where it can. An old one does not know the flag for that, and would not start with it.
final class AgentPresetTests: XCTestCase {
    private var home = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appending(path: ".local/bin/other"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func install(_ name: String, _ script: String) throws {
        let file = home.appending(path: ".local/bin/\(name)")
        try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// macOS looks at a new program before it runs for the first time, which can take longer than the app waits for an answer.
    private func installKnown(_ name: String, _ script: String) throws {
        try install(name, script)
        _ = try run(home.appending(path: ".local/bin/\(name)").path, ["--help"])
    }

    /// As the real one: it takes the flag once if it knows it, and ends at any other.
    private func installCodex(isOld: Bool) throws {
        try installKnown("codex", """
        if [ "$1" = --help ]; then echo "Usage: codex [OPTIONS]"; \(isOld ? "" : "echo '      --no-daemon'; ")echo '  -h, --help'; exit 0; fi
        case "$*" in ""\(isOld ? "" : "|--no-daemon")) echo "started: $*" ;; *) echo "error: unexpected argument" >&2; exit 2 ;; esac
        """)
    }

    private func run(_ shell: String, _ arguments: [String]) throws -> (out: String, status: Int32) {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = arguments
        process.environment = ["HOME": home.path, "PATH": "\(home.path)/.local/bin:/usr/bin:/bin"]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), process.terminationStatus)
    }

    @MainActor private func codex(_ mine: [AgentPreset] = []) -> [AgentPreset] {
        AgentLauncherModel(host: HostConfig(id: "local", label: "local", local: true), sessionName: "s", userPresets: mine).presets.filter { $0.command.contains("codex") }
    }

    @MainActor func testTheListShowsOnePlainLine() throws {
        let preset = try XCTUnwrap(codex().first)
        XCTAssertEqual(preset.shownCommand, "codex --no-daemon")
        XCTAssertEqual(AgentLauncherModel.iconKind(for: preset.shownCommand), .codex)
    }

    /// They run as they are written, and take the place of the one of the app as before.
    @MainActor func testPresetsOfTheUserStayAsTheyAre() throws {
        for command in ["codex", "codex --no-daemon"] {
            let mine = AgentPreset(id: "mine", name: "Mine", command: command)
            XCTAssertEqual(codex([mine]), [mine])
            XCTAssertEqual(mine.launchCommand, command)
            XCTAssertEqual(mine.shownCommand, command)
        }
        XCTAssertEqual(codex([AgentPreset(name: "Mine", command: "codex --search")]).count, 2)
    }

    /// Axon gives the command to `sh` of the host.
    @MainActor func testAxonStartsAnOldAndANewCodex() throws {
        let command = try XCTUnwrap(codex().first?.launchCommand)
        for shell in ["/bin/sh", "/bin/dash", "/bin/bash", "/bin/zsh"] where FileManager.default.isExecutableFile(atPath: shell) {
            try installCodex(isOld: false)
            var result = try run(shell, ["-c", command])
            XCTAssertEqual(result.out, "started: --no-daemon", shell)
            XCTAssertEqual(result.status, 0, shell)
            try installCodex(isOld: true)
            result = try run(shell, ["-c", command])
            XCTAssertEqual(result.out, "started:", shell)
            XCTAssertEqual(result.status, 0, shell)
            try FileManager.default.removeItem(at: home.appending(path: ".local/bin/codex"))
            XCTAssertEqual(try run(shell, ["-c", command]).status, 127, "\(shell): as any program that is not there")
        }
    }

    /// Codex is the process of the pane, and no shell waits for it.
    @MainActor func testNoShellStaysBehind() throws {
        try installKnown("codex", #"if [ "$1" = --help ]; then echo "      --no-daemon"; else echo "$$"; fi"#)
        let command = try XCTUnwrap(codex().first?.launchCommand)
        let lines = try run("/bin/sh", ["-c", "echo $$; \(command)"]).out.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.first, lines.last)
    }

    /// What is typed into a new window of a tmux that only writes that down.
    private func typed(_ preset: AgentPreset) throws -> String {
        let log = home.appending(path: "typed")
        try? FileManager.default.removeItem(at: log)
        try install("tmux", """
        case "$2" in
        has-session) exit 0 ;;
        new-window) echo "%7<|NX|>rest" ;;
        send-keys) [ "$5" = -l ] && printf '%s' "$6" > "$HOME/typed" ;;
        esac
        exit 0
        """)
        let script = DiscoveryScripts.buildNewWindowScript(tmuxBin: "tmux", sessionName: "s", windowName: "w", command: preset.command, optionalFlag: preset.optionalFlag)
        XCTAssertEqual(try run("/bin/sh", ["-c", script]).out, "%7<|NX|>rest")
        return try String(contentsOf: log, encoding: .utf8)
    }

    /// These programs end in any case, also if what is tested does not end them.
    private let itself = "(sleep 20; kill -KILL $$) >/dev/null 2>&1 &"

    /// The pane is closed while the program is asked.
    @MainActor func testNothingIsLeftOfAQuestionThatIsBrokenOff() async throws {
        try install("codex", #"echo $$ >>"$HOME/pids"; \#(itself) sleep 20 & echo $! >>"$HOME/pids"; sleep 20"#)
        let process = Process(), pids = home.appending(path: "pids")
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = try ["-c", XCTUnwrap(codex().first?.launchCommand)]
        process.environment = ["HOME": home.path, "PATH": "\(home.path)/.local/bin:/usr/bin:/bin"]
        try process.run()
        try await Task.sleep(for: .seconds(1))
        kill(process.processIdentifier, SIGKILL)
        try await Task.sleep(for: .seconds(FlagCheck.limit))
        let all = try String(contentsOf: pids, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) }
        XCTAssertEqual(all.count, 2)
        for pid in all { XCTAssertNotEqual(kill(pid, 0), 0, "it still runs") }
    }

    /// Without a session of its own, the end of the question would be the end of others, so the program is not asked.
    @MainActor func testNoSessionNoQuestion() throws {
        let command = try XCTUnwrap(codex().first?.launchCommand), asked = home.appending(path: "asked")
        try installKnown("codex", #"if [ "$1" = --help ]; then : >"$HOME/asked"; echo "      --no-daemon"; else echo "started: $*"; fi"#)
        let failures = [
            // The leader of a group gets no session. This is the real answer.
            "it leads a group": "setpgrp(0, 0);",
            "no answer": "BEGIN { no warnings; *POSIX::setsid = sub { undef } }",
            "zero": "BEGIN { no warnings; *POSIX::setsid = sub { 0 } }",
        ]
        for (way, start) in failures {
            try install("perl", #"shift; shift; code=$1; shift; exec /usr/bin/perl -MPOSIX -e '\#(start)'" $code" "$@""#)
            try FileManager.default.removeItem(at: asked)
            XCTAssertEqual(try run("/bin/sh", ["-c", command]).out, "started:", way)
            XCTAssertFalse(FileManager.default.fileExists(atPath: asked.path), way)
            FileManager.default.createFile(atPath: asked.path, contents: nil)
        }
        try FileManager.default.removeItem(at: home.appending(path: ".local/bin/perl"))
        XCTAssertEqual(try run("/bin/sh", ["-c", command]).out, "started: --no-daemon")
    }

    /// Whatever the program does when it is asked, it starts soon, and nothing of the question goes on.
    @MainActor func testAProgramThatDoesNotAnswer() throws {
        let preset = try XCTUnwrap(codex().first), command = try XCTUnwrap(preset.launchCommand), pids = home.appending(path: "pids")
        let help = "echo '      --no-daemon'; exit 0"
        let ways = [
            "does not end": "trap '' TERM HUP INT; sleep 20; sleep 20",
            "is slow": "sleep 6; \(help)",
            "writes lines without end": "exec yes 'some line'",
            "writes one line without end": "exec tr '\\0' x </dev/zero",
            "writes errors without end": "exec yes >&2",
            "has a child that does not end": "sleep 20 & echo $! >>\"$HOME/pids\"; sleep 20",
            "leaves a child": "sleep 20 & echo $! >>\"$HOME/pids\"; echo '  -h, --help'; exit 0",
            "reads the terminal": "read x </dev/tty; exit 0",
            "knows a longer flag": "echo '  --no-daemon-now'; exit 0",
        ]
        for (way, body) in ways {
            try install("codex", """
            if [ "$1" = --help ]; then echo $$ >>"$HOME/pids"; \(itself) \(body); fi
            echo "started: $*"
            """)
            for isTmux in [false, true] {
                try? FileManager.default.removeItem(at: pids)
                let start = ContinuousClock.now
                if isTmux {
                    XCTAssertEqual(try typed(preset), "codex", way)
                } else {
                    XCTAssertEqual(try run("/bin/sh", ["-c", command]).out, "started:", way)
                }
                XCTAssertLessThan(ContinuousClock.now - start, .seconds(FlagCheck.limit + 2), way)
                usleep(200_000)
                // None if it was ended before it had begun.
                for pid in ((try? String(contentsOf: pids, encoding: .utf8)) ?? "").split(separator: "\n").compactMap({ Int32($0) }) {
                    XCTAssertNotEqual(kill(pid, 0), 0, "\(way): it still runs")
                }
            }
        }
    }

    /// The name can stand for another version in the user's shell. The one that was asked is the one that starts.
    @MainActor func testTwoVersionsInTmux() throws {
        try installCodex(isOld: false)
        let line = try typed(XCTUnwrap(codex().first))
        try install("other/codex", "echo old")
        XCTAssertEqual(try run("/bin/zsh", ["-f", "-c", "PATH=\"$HOME/.local/bin/other:$PATH\"; eval \(ShellRunner.shellQuote(line))"]).out, "started: --no-daemon")
    }

    @MainActor func testAProgramWithASpaceInItsPath() throws {
        let program = home.appending(path: ".local/bin/other/it's my codex").path
        let preset = AgentPreset(name: "Spaces", command: program, optionalFlag: "--no-daemon")
        for knows in [true, false] {
            try installKnown("other/it's my codex", "if [ \"$1\" = --help ]; then echo '  \(knows ? "--no-daemon" : "--help")'; else echo \"started: $*\"; fi")
            let expected = knows ? "started: --no-daemon" : "started:"
            XCTAssertEqual(try run("/bin/sh", ["-c", XCTUnwrap(preset.launchCommand)]).out, expected)
            XCTAssertEqual(try run("/bin/zsh", ["-f", "-c", typed(preset)]).out, expected)
        }
    }

    /// In tmux the command is typed into the user's shell, which can have an alias that brings the flag already.
    @MainActor func testWhatIsTypedInTmux() throws {
        let preset = try XCTUnwrap(codex().first)
        for isOld in [false, true] {
            try installCodex(isOld: isOld)
            let line = try typed(preset)
            XCTAssertEqual(line, isOld ? "codex" : "\(home.path)/.local/bin/codex --no-daemon")
            XCTAssertEqual(try typed(AgentPreset(name: "Mine", command: "codex -m 'a b'")), "codex -m 'a b'")
            let alias = isOld ? "" : "alias codex='codex --no-daemon'\n"
            XCTAssertEqual(try run("/bin/zsh", ["-f", "-c", "\(alias)eval \(ShellRunner.shellQuote(line))"]).out, isOld ? "started:" : "started: --no-daemon")
        }
    }
}
