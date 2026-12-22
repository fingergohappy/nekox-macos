import Foundation
@testable import Nekox
import XCTest

final class DiscoveryScriptsTests: XCTestCase {
    private func checkPOSIXSyntax(_ script: String, name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n"]

        let stdin = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardError = stderr
        try process.run()

        let data = Data(script.utf8)
        try stdin.fileHandleForWriting.write(contentsOf: data)
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()

        let errOutput = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, "\(name) failed sh -n:\n\(errOutput)\nScript:\n\(script)", file: file, line: line)
    }

    func testAllGeneratedScriptsPassPOSIXSyntaxCheck() throws {
        let target = PaneInfo(
            hostID: "remote",
            local: false,
            ssh: "linux",
            tmuxBin: "/opt/bin/tmux",
            paneID: "%42",
            session: "dev's work",
            windowIndex: 2
        )
        let target2 = PaneInfo(
            hostID: "remote",
            local: false,
            ssh: "linux",
            tmuxBin: "/opt/bin/tmux",
            paneID: "%9",
            session: "ops 2",
            windowIndex: 1
        )

        try checkPOSIXSyntax(DiscoveryScripts.buildCollectScript(tmuxBin: "tmux"), name: "buildCollectScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildKillPaneScript(tmuxBin: "tmux", paneID: "%42"), name: "buildKillPaneScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildRenameWindowScript(tmuxBin: "tmux", paneID: "%42", newName: "new win's name"), name: "buildRenameWindowScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildRenameSessionScript(tmuxBin: "tmux", oldName: "old", newName: "new"), name: "buildRenameSessionScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildSendEscapeScript(tmuxBin: "tmux", paneID: "%42"), name: "buildSendEscapeScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildNewWindowScript(tmuxBin: "tmux", sessionName: "work", windowName: "api", cwd: "~/code", command: "claude"), name: "buildNewWindowScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildNewSessionScript(tmuxBin: "tmux", sessionName: "work", windowName: "sh", cwd: "~", command: ""), name: "buildNewSessionScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildAttachCommand(deckID: "deck1", target: target), name: "buildAttachCommand")
        try checkPOSIXSyntax(DiscoveryScripts.buildSameSessionSelectScript(deckID: "deck1", target: target), name: "buildSameSessionSelectScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildSwitchClientScript(deckID: "deck1", oldTarget: target, newTarget: target2), name: "buildSwitchClientScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildDetachViewScript(deckID: "deck1", target: target), name: "buildDetachViewScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildRefreshClientScript(deckID: "deck1", target: target), name: "buildRefreshClientScript")
    }

    func testCollectScriptUsesZeroCapturePaneAndHookOptions() {
        let script = DiscoveryScripts.buildCollectScript(tmuxBin: "tmux")
        XCTAssertTrue(script.contains("<|NX|>"))
        XCTAssertTrue(script.contains("@nx_state"))
        XCTAssertTrue(script.contains("@nx_state_ts"))
        XCTAssertTrue(script.contains("@nx_state_msg"))
        XCTAssertTrue(script.contains("$4 != \"?\""))
        XCTAssertTrue(script.contains("substr($0, 1, 512)"))
        XCTAssertFalse(script.contains("capture-pane"))
    }

    func testPaneIDValidationAndKillScriptProtections() throws {
        for valid in ["%0", "%1", "%42", "%9999"] {
            XCTAssertTrue(DiscoveryScripts.isValidPaneID(valid), "Expected valid: \(valid)")
        }
        for invalid in ["", "%", "42", "%4a", "%1;id", "foo", "%-1"] {
            XCTAssertFalse(DiscoveryScripts.isValidPaneID(invalid), "Expected invalid: \(invalid)")
            XCTAssertThrowsError(try DiscoveryScripts.buildKillPaneScript(tmuxBin: "tmux", paneID: invalid))
            XCTAssertThrowsError(try DiscoveryScripts.buildRenameWindowScript(tmuxBin: "tmux", paneID: invalid, newName: "x"))
            XCTAssertThrowsError(try DiscoveryScripts.buildSendEscapeScript(tmuxBin: "tmux", paneID: invalid))
        }

        let kill = try DiscoveryScripts.buildKillPaneScript(tmuxBin: "tmux", paneID: "%42")
        XCTAssertTrue(kill.contains("is_uint()"))
        XCTAssertTrue(kill.contains("read_start()"))
        XCTAssertTrue(kill.contains("snapshot_pairs()"))
        XCTAssertTrue(kill.contains("alive_pairs()"))
        XCTAssertTrue(kill.contains("prot[\"0\"] = 1"))
        XCTAssertTrue(kill.contains("prot[\"1\"] = 1"))
        XCTAssertTrue(kill.contains("prot[self] = 1"))
        XCTAssertTrue(kill.contains("kill -TERM"))
        XCTAssertTrue(kill.contains("kill -KILL"))
        XCTAssertTrue(kill.contains("ps -o lstart="))
        XCTAssertTrue(kill.contains("/proc/$_pid/stat"))
    }

    func testDualChannelSSHAndMoshArgs() {
        let ctlArgs = ShellRunner.buildSSHControlArgs(controlDir: "/tmp", role: .ctl)
        let ttyArgs = ShellRunner.buildSSHControlArgs(controlDir: "/tmp", role: .tty)
        let ctlJoined = ctlArgs.joined(separator: " ")
        let ttyJoined = ttyArgs.joined(separator: " ")

        XCTAssertTrue(ctlJoined.contains("Compression=no"))
        XCTAssertTrue(ctlJoined.contains("Ciphers=chacha20-poly1305@openssh.com"))
        XCTAssertTrue(ctlJoined.contains("ControlMaster=auto"))
        XCTAssertTrue(ctlJoined.contains("ControlPersist=300"))
        XCTAssertTrue(ctlJoined.contains("ControlPath=/tmp/nekox-ctl-%C"))
        XCTAssertTrue(ctlJoined.contains("ServerAliveInterval=15"))
        XCTAssertTrue(ctlJoined.contains("ServerAliveCountMax=2"))
        XCTAssertTrue(ctlJoined.contains("BatchMode=yes"))
        XCTAssertTrue(ctlJoined.contains("ConnectTimeout=3"))

        XCTAssertTrue(ttyJoined.contains("ControlPath=/tmp/nekox-tty-%C"))
        XCTAssertFalse(ttyJoined.contains("BatchMode=yes"))
        XCTAssertNotEqual(ctlJoined, ttyJoined)

        let env = ShellRunner.envWithoutTMUX(["TMUX": "/tmp/tmux-1,1,0", "TMUX_PANE": "%1", "PATH": "/usr/bin"])
        XCTAssertNil(env["TMUX"])
        XCTAssertNil(env["TMUX_PANE"])
        XCTAssertEqual(env["PATH"], "/usr/bin")

        let moshArgs = ShellRunner.buildMoshArgs(
            host: HostConfig(id: "linux", ssh: "linux", transport: "mosh"),
            controlDir: "/tmp",
            remoteCommand: "tmux attach"
        ).joined(separator: " ")
        XCTAssertTrue(moshArgs.contains("ControlPath=/tmp/nekox-ctl-%C"))
        XCTAssertTrue(moshArgs.contains("mosh-server"))
    }

    func testShellRunnerDoesNotHangWhenBackgroundChildInheritsPipes() async throws {
        let runner = ShellRunner()
        let host = HostConfig(id: "local", label: "local", local: true)
        let start = Date()
        let result = try await runner.runScript(
            host: host,
            controlDir: "/tmp",
            script: "sh -c 'sleep 5 & printf \"OK\\n\"'\n",
            timeout: 3.0
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(result.stdout, "OK\n")
        XCTAssertLessThan(elapsed, 1.5, "Expected inherited-pipe command to return quickly, took \(elapsed)s")
    }

    func testShellRunnerTimeoutCancelsCleanly() async {
        let runner = ShellRunner()
        let host = HostConfig(id: "local", label: "local", local: true)
        let start = Date()
        do {
            _ = try await runner.runScript(
                host: host,
                controlDir: "/tmp",
                script: "sleep 10\n",
                timeout: 0.2
            )
            XCTFail("Expected ShellRunnerError.timedOut")
        } catch let error as ShellRunnerError {
            if case .timedOut = error {
                XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
            } else {
                XCTFail("Unexpected ShellRunnerError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
