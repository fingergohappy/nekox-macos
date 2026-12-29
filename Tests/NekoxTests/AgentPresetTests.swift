import Foundation
@testable import Nekox
import XCTest

/// Codex starts without its shared server where it can. An old one does not know the flag for that, and would not start with it.
final class AgentPresetTests: XCTestCase {
    private var home = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appending(path: ".local/bin"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func install(_ name: String, _ script: String) throws {
        let file = home.appending(path: ".local/bin/\(name)")
        try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// As the real one: it takes the flag once if it knows it, and ends at any other.
    private func installCodex(isOld: Bool) throws {
        try install("codex", """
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
        try install("codex", #"if [ "$1" = --help ]; then echo "      --no-daemon"; else echo "$$"; fi"#)
        let command = try XCTUnwrap(codex().first?.launchCommand)
        let lines = try run("/bin/sh", ["-c", "echo $$; \(command)"]).out.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.first, lines.last)
    }

    /// In tmux the command is typed into the user's shell, which can have an alias that brings the flag already.
    @MainActor func testWhatIsTypedInTmux() throws {
        let preset = try XCTUnwrap(codex().first), log = home.appending(path: "typed")
        try install("tmux", """
        case "$2" in
        has-session) exit 0 ;;
        new-window) echo "%7<|NX|>rest" ;;
        send-keys) [ "$5" = -l ] && printf '%s' "$6" > "$HOME/typed" ;;
        esac
        exit 0
        """)
        func typed(_ preset: AgentPreset) throws -> String {
            try? FileManager.default.removeItem(at: log)
            let script = DiscoveryScripts.buildNewWindowScript(tmuxBin: "tmux", sessionName: "s", windowName: "w", command: preset.command, optionalFlag: preset.optionalFlag)
            XCTAssertEqual(try run("/bin/sh", ["-c", script]).out, "%7<|NX|>rest")
            return try String(contentsOf: log, encoding: .utf8)
        }
        for isOld in [false, true] {
            try installCodex(isOld: isOld)
            let line = try typed(preset)
            XCTAssertEqual(line, isOld ? "codex" : "env codex --no-daemon")
            XCTAssertEqual(try typed(AgentPreset(name: "Mine", command: "codex -m 'a b'")), "codex -m 'a b'")
            let alias = isOld ? "" : "alias codex='codex --no-daemon'\n"
            XCTAssertEqual(try run("/bin/zsh", ["-f", "-c", "\(alias)eval \(ShellRunner.shellQuote(line))"]).out, isOld ? "started:" : "started: --no-daemon")
        }
    }
}
