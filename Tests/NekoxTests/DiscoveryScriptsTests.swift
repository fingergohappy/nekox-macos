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
        try checkPOSIXSyntax(DiscoveryScripts.buildHookScript(), name: "buildHookScript")
        try checkPOSIXSyntax(DiscoveryScripts.buildUpdateInstalledHookScript(), name: "buildUpdateInstalledHookScript")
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

    func testViewSessionNameHashAndExactTargetsAvoidCollisions() throws {
        let zh1 = DiscoveryScripts.viewSessionName(deckID: "deck1", targetSession: "工作")
        let zh2 = DiscoveryScripts.viewSessionName(deckID: "deck1", targetSession: "开发")
        XCTAssertNotEqual(zh1, zh2, "Distinct non-ASCII session names must not collide")

        let longPrefix = String(repeating: "a", count: 35)
        let long1 = DiscoveryScripts.viewSessionName(deckID: "deck1", targetSession: "\(longPrefix)_one")
        let long2 = DiscoveryScripts.viewSessionName(deckID: "deck1", targetSession: "\(longPrefix)_two")
        XCTAssertNotEqual(long1, long2, "Distinct >32-char session names must not collide")

        let target = PaneInfo(hostID: "h", local: true, paneID: "%1", session: "api", windowIndex: 2)
        let target2 = PaneInfo(hostID: "h", local: true, paneID: "%2", session: "api-gateway", windowIndex: 1)
        let attach = DiscoveryScripts.buildAttachCommand(deckID: "d", target: target)
        let view1 = DiscoveryScripts.viewSessionName(deckID: "d", targetSession: "api")
        XCTAssertTrue(attach.contains("has-session -t =\(view1)") || attach.contains("has-session -t '=\(view1)'"), "attach must use exact '=' target: \(attach)")
        XCTAssertTrue(attach.contains("new-session -d -t =api") || attach.contains("new-session -d -t '=api'"), "attach new-session must use exact '=' target: \(attach)")
        XCTAssertTrue(attach.contains("select-window -t =\(view1):2") || attach.contains("select-window -t '=\(view1):2'"), "select-window must use exact '=' target: \(attach)")

        let same = DiscoveryScripts.buildSameSessionSelectScript(deckID: "d", target: target)
        XCTAssertTrue(same.contains("switch-client") && same.contains("=\(view1):2"), "same-session switch-client must use exact '=' target: \(same)")

        let sw = DiscoveryScripts.buildSwitchClientScript(deckID: "d", oldTarget: target, newTarget: target2)
        let view2 = DiscoveryScripts.viewSessionName(deckID: "d", targetSession: "api-gateway")
        XCTAssertTrue(sw.contains("=\(view2):1"), "switch-client must use exact '=' target: \(sw)")
        XCTAssertTrue(sw.contains("list-clients -t '=\(view1)'") || sw.contains("list-clients -t =\(view1)"), "list-clients must use exact '=' target: \(sw)")

        let detach = DiscoveryScripts.buildDetachViewScript(deckID: "d", target: target)
        XCTAssertTrue(detach.contains("detach-client -s '=\(view1)'") || detach.contains("detach-client -s =\(view1)"), "detach must use exact '=' target: \(detach)")

        let refresh = DiscoveryScripts.buildRefreshClientScript(deckID: "d", target: target)
        XCTAssertTrue(refresh.contains("list-clients -t '=\(view1)'") || refresh.contains("list-clients -t =\(view1)"), "refresh must use exact '=' target: \(refresh)")
    }

    func testExactSessionMatchDoesNotMatchPrefixOnLiveTmux() throws {
        guard let tmuxPath = ShellRunner.findExecutable(named: "tmux")
            ?? (FileManager.default.isExecutableFile(atPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/tmux").path)
                ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/tmux").path : nil)
        else {
            throw XCTSkip("tmux not installed")
        }
        let socket = "nekox_exact_test_\(getpid())_\(UUID().uuidString.prefix(6))"
        let env = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
        func run(_ args: [String]) -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tmuxPath)
            p.arguments = ["-L", socket, "-f", "/dev/null"] + args
            p.environment = env
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try? p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        defer {
            _ = run(["kill-server"])
            try? FileManager.default.removeItem(atPath: "/private/tmp/tmux-\(getuid())/\(socket)")
        }
        XCTAssertEqual(run(["new-session", "-d", "-s", "_nx_d_api-gateway", "sleep 10"]), 0)
        // Without '=' prefix matching hits _nx_d_api-gateway; with '=' it must NOT match.
        XCTAssertEqual(run(["has-session", "-t", "_nx_d_api"]), 0)
        XCTAssertNotEqual(run(["has-session", "-t", "=_nx_d_api"]), 0)
        XCTAssertEqual(run(["has-session", "-t", "=_nx_d_api-gateway"]), 0)
    }

    // R1: set-option and set-hook require '=name:' (trailing colon) so status off and destroy-unattached apply on live tmux.
    func testAttachAndSwitchViewScriptsSetStatusOffAndDestroyUnattachedOnLiveTmux() async throws {
        guard let tmuxPath = ShellRunner.findExecutable(named: "tmux")
            ?? (FileManager.default.isExecutableFile(atPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/tmux").path)
                ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/tmux").path : nil)
        else {
            throw XCTSkip("tmux not installed")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-r1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let socket = "nekox_r1_test_\(getpid())_\(UUID().uuidString.prefix(6))"
        let wrapperURL = tempDir.appendingPathComponent("tmux-r1")
        let wrapperBody = """
        #!/bin/sh
        exec \(ShellRunner.shellQuote(tmuxPath)) -L \(ShellRunner.shellQuote(socket)) -f /dev/null "$@"
        """
        try Data(wrapperBody.utf8).write(to: wrapperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

        let env = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
        func runTmux(_ args: [String]) -> (status: Int32, stdout: String) {
            let p = Process()
            p.executableURL = wrapperURL
            p.arguments = args
            p.environment = env
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try? p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        func runSh(_ script: String) -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script]
            p.environment = env
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            try? p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        defer {
            _ = runTmux(["kill-server"])
            try? FileManager.default.removeItem(atPath: "/private/tmp/tmux-\(getuid())/\(socket)")
            try? FileManager.default.removeItem(at: tempDir)
        }

        XCTAssertEqual(runTmux(["new-session", "-d", "-s", "work", "-n", "main", "/bin/cat"]).status, 0)
        XCTAssertEqual(runTmux(["new-session", "-d", "-s", "work-extra", "-n", "main", "/bin/cat"]).status, 0)
        XCTAssertEqual(runTmux(["new-session", "-d", "-s", "other", "-n", "main", "/bin/cat"]).status, 0)
        let workPaneID = runTmux(["list-panes", "-t", "=work:", "-F", "#{pane_id}"]).stdout
        let otherPaneID = runTmux(["list-panes", "-t", "=other:", "-F", "#{pane_id}"]).stdout

        let workPane = PaneInfo(hostID: "h", local: true, tmuxBin: wrapperURL.path, paneID: workPaneID, session: "work", windowIndex: 0)
        let otherPane = PaneInfo(hostID: "h", local: true, tmuxBin: wrapperURL.path, paneID: otherPaneID, session: "other", windowIndex: 0)
        let viewWork = DiscoveryScripts.viewSessionName(deckID: "r1", targetSession: "work")
        let viewOther = DiscoveryScripts.viewSessionName(deckID: "r1", targetSession: "other")

        let attachCmd = DiscoveryScripts.buildAttachCommand(deckID: "r1", target: workPane)
        let pty = PTYProcess(
            config: PTYProcess.LaunchConfig(
                executable: "/bin/sh",
                arguments: ["-c", attachCmd],
                environment: env,
                workingDirectory: "/tmp"
            ),
            onOutput: { _ in },
            onExit: { _, _ in }
        )
        try pty.start()
        defer { pty.terminate() }

        var attached = false
        for _ in 0 ..< 60 {
            if !runTmux(["list-clients", "-t", "=\(viewWork)", "-F", "#{client_tty}"]).stdout.isEmpty {
                attached = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(attached, "expected client attached to \(viewWork)")

        XCTAssertEqual(runTmux(["show-options", "-v", "-t", "=\(viewWork):", "status"]).stdout, "off", "attach script must set status off")
        XCTAssertTrue(runTmux(["show-hooks", "-t", "=\(viewWork):"]).stdout.contains("client-attached"), "attach script must install client-attached hook")
        XCTAssertEqual(runTmux(["show-options", "-v", "-t", "=\(viewWork):", "destroy-unattached"]).stdout, "on", "client-attached hook must set destroy-unattached on")

        let switchCmd = DiscoveryScripts.buildSwitchClientScript(deckID: "r1", oldTarget: workPane, newTarget: otherPane)
        XCTAssertEqual(runSh(switchCmd), 0)
        XCTAssertEqual(runTmux(["show-options", "-v", "-t", "=\(viewOther):", "status"]).stdout, "off", "switch script must set status off")
        XCTAssertEqual(runTmux(["show-options", "-v", "-t", "=\(viewOther):", "destroy-unattached"]).stdout, "on", "switch script must set destroy-unattached on")

        pty.terminate()
        var destroyed = false
        for _ in 0 ..< 60 {
            let hasWork = runTmux(["has-session", "-t", "=\(viewWork)"]).status == 0
            let hasOther = runTmux(["has-session", "-t", "=\(viewOther)"]).status == 0
            if !hasWork && !hasOther {
                destroyed = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(destroyed, "view sessions must auto-destroy after client detaches")
        XCTAssertEqual(runTmux(["has-session", "-t", "=work"]).status, 0)
        XCTAssertEqual(runTmux(["has-session", "-t", "=other"]).status, 0)
    }

    func testHookScriptHandlesAgyFullyIdleAndAlwaysExitsZero() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("nekox-hook-test-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let hookURL = tempDir.appendingPathComponent("nekox-hook")
        try Data(DiscoveryScripts.buildHookScript().utf8).write(to: hookURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: hookURL.path)

        let logURL = tempDir.appendingPathComponent("tmux.log")
        let mockTmuxURL = tempDir.appendingPathComponent("tmux")
        let mockTmux = """
        #!/bin/sh
        printf '%s\\n' "$*" >> \(ShellRunner.shellQuote(logURL.path))
        exit 0
        """
        try Data(mockTmux.utf8).write(to: mockTmuxURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: mockTmuxURL.path)

        func runHook(args: [String], stdin: String) throws -> (exitCode: Int32, stdout: String, tmuxCalls: String) {
            try? fm.removeItem(at: logURL)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [hookURL.path] + args
            proc.environment = [
                "HOME": tempDir.path,
                "PATH": "\(tempDir.path):/usr/bin:/bin",
                "TMUX_PANE": "%7",
            ]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            try inPipe.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
            try inPipe.fileHandleForWriting.close()
            proc.waitUntilExit()
            let stdout = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let calls = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            return (proc.terminationStatus, stdout, calls)
        }

        // Compact protojson: fullyIdle:false
        let compactFalse = try runHook(args: ["--provider", "agy", "--state", "idle"], stdin: #"{"executionNum":0,"fullyIdle":false,"hookEventName":"Stop"}"#)
        XCTAssertEqual(compactFalse.exitCode, 0)
        XCTAssertEqual(compactFalse.stdout, "{}\n")
        XCTAssertTrue(compactFalse.tmuxCalls.contains("@nx_state running"))
        XCTAssertTrue(compactFalse.tmuxCalls.contains("@nx_bg_stop_ts "))
        XCTAssertFalse(compactFalse.tmuxCalls.contains("@nx_state idle"))

        // Spaced JSON: "fullyIdle": false
        let spacedFalse = try runHook(args: ["--provider", "agy", "--state", "idle"], stdin: #"{"executionNum": 0, "fullyIdle": false, "hookEventName": "Stop"}"#)
        XCTAssertEqual(spacedFalse.exitCode, 0)
        XCTAssertEqual(spacedFalse.stdout, "{}\n")
        XCTAssertTrue(spacedFalse.tmuxCalls.contains("@nx_state running"))
        XCTAssertTrue(spacedFalse.tmuxCalls.contains("@nx_bg_stop_ts "))

        // Trailing brace variant: {"fullyIdle":false}
        let endFalse = try runHook(args: ["--provider", "agy", "--state", "idle"], stdin: #"{"fullyIdle":false}"#)
        XCTAssertEqual(endFalse.exitCode, 0)
        XCTAssertEqual(endFalse.stdout, "{}\n")
        XCTAssertTrue(endFalse.tmuxCalls.contains("@nx_state running"))

        // fullyIdle:true -> idle + unsets @nx_bg_stop_ts
        let trueCase = try runHook(args: ["--provider", "agy", "--state", "idle"], stdin: #"{"executionNum":0,"fullyIdle":true,"hookEventName":"Stop"}"#)
        XCTAssertEqual(trueCase.exitCode, 0)
        XCTAssertEqual(trueCase.stdout, "{}\n")
        XCTAssertTrue(trueCase.tmuxCalls.contains("@nx_state idle"))
        XCTAssertTrue(trueCase.tmuxCalls.contains("-u -t %7 @nx_bg_stop_ts"))

        // Missing field -> legacy behavior (idle)
        let missingCase = try runHook(args: ["--provider", "agy", "--state", "idle"], stdin: "{}")
        XCTAssertEqual(missingCase.exitCode, 0)
        XCTAssertEqual(missingCase.stdout, "{}\n")
        XCTAssertTrue(missingCase.tmuxCalls.contains("@nx_state idle"))
        XCTAssertTrue(missingCase.tmuxCalls.contains("-u -t %7 @nx_bg_stop_ts"))

        // Escaped text containing \"fullyIdle\":false while actual field is true -> must NOT falsely match
        let spoofedText = #"{"lastUserInput":"\"fullyIdle\":false","fullyIdle":true}"#
        let spoofedCase = try runHook(args: ["--provider", "agy", "--state", "idle"], stdin: spoofedText)
        XCTAssertEqual(spoofedCase.exitCode, 0)
        XCTAssertEqual(spoofedCase.stdout, "{}\n")
        XCTAssertTrue(spoofedCase.tmuxCalls.contains("@nx_state idle"))

        // Non-agy provider ignores fullyIdle:false
        let claudeCase = try runHook(args: ["--provider", "claude", "--state", "idle"], stdin: #"{"fullyIdle":false}"#)
        XCTAssertEqual(claudeCase.exitCode, 0)
        XCTAssertEqual(claudeCase.stdout, "{}\n")
        XCTAssertTrue(claudeCase.tmuxCalls.contains("@nx_state idle"))

        // agy running clears @nx_bg_stop_ts
        let runCase = try runHook(args: ["--provider", "agy", "--state", "running"], stdin: "{}")
        XCTAssertEqual(runCase.exitCode, 0)
        XCTAssertEqual(runCase.stdout, "{}\n")
        XCTAssertTrue(runCase.tmuxCalls.contains("@nx_state running"))
        XCTAssertTrue(runCase.tmuxCalls.contains("-u -t %7 @nx_bg_stop_ts"))

        // clear unsets @nx_bg_stop_ts
        let clearCase = try runHook(args: ["--provider", "agy", "--state", "clear"], stdin: "{}")
        XCTAssertEqual(clearCase.exitCode, 0)
        XCTAssertEqual(clearCase.stdout, "{}\n")
        XCTAssertTrue(clearCase.tmuxCalls.contains("-u -t %7 @nx_bg_stop_ts"))
    }

    func testSyncLocalHookScriptUpdatesOnlyExistingNekoxHook() throws {
        let fm = FileManager.default
        let fakeHome = fm.temporaryDirectory.appendingPathComponent("nekox-sync-hook-\(UUID().uuidString)")
        let binDir = fakeHome.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fakeHome) }

        let hookURL = binDir.appendingPathComponent("nekox-hook")

        // 1. Missing file -> untouched, returns false.
        XCTAssertFalse(DiscoveryScripts.syncLocalHookScriptIfInstalled(homeDirectory: fakeHome))
        XCTAssertFalse(fm.fileExists(atPath: hookURL.path))

        // 2. Custom non-nekox script -> untouched, returns false.
        let custom = "#!/bin/sh\necho custom\n"
        try Data(custom.utf8).write(to: hookURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: hookURL.path)
        XCTAssertFalse(DiscoveryScripts.syncLocalHookScriptIfInstalled(homeDirectory: fakeHome))
        XCTAssertEqual(try String(contentsOf: hookURL, encoding: .utf8), custom)

        // 3. Old nekox hook -> updated with 0755, returns true; second run returns false.
        let legacy = "#!/bin/sh\n# nekox lifecycle hook: old version\nprintf '{}\\n'\n"
        try Data(legacy.utf8).write(to: hookURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: hookURL.path)
        XCTAssertTrue(DiscoveryScripts.syncLocalHookScriptIfInstalled(homeDirectory: fakeHome))
        let updated = try String(contentsOf: hookURL, encoding: .utf8)
        XCTAssertEqual(updated, DiscoveryScripts.buildHookScript())
        let attrs = try fm.attributesOfItem(atPath: hookURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(perms & 0o777, 0o755)
        XCTAssertFalse(DiscoveryScripts.syncLocalHookScriptIfInstalled(homeDirectory: fakeHome))
    }
}
