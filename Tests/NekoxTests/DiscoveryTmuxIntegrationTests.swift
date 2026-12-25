import Darwin
import Foundation
@testable import Nekox
import XCTest

final class DiscoveryTmuxIntegrationTests: XCTestCase {
    private static func findTmuxBinary() -> String? {
        if let found = ShellRunner.findExecutable(named: "tmux") {
            return found
        }
        let userLocal = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/tmux").path
        if FileManager.default.isExecutableFile(atPath: userLocal) {
            return userLocal
        }
        return nil
    }

    private func makeIsolatedTmuxWrapper(tmuxPath: String) throws -> (wrapperPath: String, tempDir: URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-tmux-it-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let shortID = String(UUID().uuidString.prefix(8))
        let socketName = "nekox_m2_test_\(getpid())_\(shortID)"
        let wrapperURL = tempDir.appendingPathComponent("tmux-isolated")
        let body = """
        #!/bin/sh
        exec \(ShellRunner.shellQuote(tmuxPath)) -L \(ShellRunner.shellQuote(socketName)) -f /dev/null "$@"
        """
        try Data(body.utf8).write(to: wrapperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

        addTeardownBlock {
            let killProc = Process()
            killProc.executableURL = wrapperURL
            killProc.arguments = ["kill-server"]
            killProc.standardOutput = Pipe()
            killProc.standardError = Pipe()
            try? killProc.run()
            killProc.waitUntilExit()
            let socketPath = "/private/tmp/tmux-\(getuid())/\(socketName)"
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: tempDir)
        }

        return (wrapperURL.path, tempDir)
    }

    private func runTmux(wrapperPath: String, args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: wrapperPath)
        process.arguments = args
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.environment = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
        try process.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(
                domain: "NekoxTmuxTest",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: String(decoding: errData, as: UTF8.self)]
            )
        }
        return String(decoding: outData, as: UTF8.self)
    }

    func testDiscoverHookVariablesCreateRenameAndKillStubbornSubtree() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "it-local", local: true, tmuxBin: wrapperPath)
        let engine = DiscoveryEngine(controlDir: tempDir.path)

        // 1. Create a session and window through DiscoveryEngine.
        let createdPane = try await engine.createSession(
            host: host,
            sessionName: "work",
            windowName: "first",
            cwd: tempDir.path
        )
        XCTAssertTrue(DiscoveryScripts.isValidPaneID(createdPane.paneID))
        XCTAssertEqual(createdPane.session, "work")
        XCTAssertEqual(createdPane.windowName, "first")

        let secondPane = try await engine.createWindow(
            host: host,
            sessionName: "work",
            windowName: "second",
            cwd: tempDir.path
        )
        XCTAssertEqual(secondPane.session, "work")

        // 2. Rename window and stamp @nx_state* hook options on the isolated tmux server.
        try await engine.renameWindow(host: host, paneID: createdPane.paneID, newName: "renamed")
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-option", "-p", "-t", createdPane.paneID, "@nx_state", "waiting"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-option", "-p", "-t", createdPane.paneID, "@nx_state_ts", "1700000000"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-option", "-p", "-t", createdPane.paneID, "@nx_state_msg", "waiting for input"])

        // 3. Poll via DiscoveryEngine (zero capture-pane).
        let snap = await engine.pollHost(host)
        XCTAssertTrue(snap.online, "pollHost failed: \(snap.error)")
        XCTAssertEqual(snap.items.count, 2)
        let discovered = try XCTUnwrap(snap.items.first { $0.pane.paneID == createdPane.paneID })
        XCTAssertEqual(discovered.pane.windowName, "renamed")
        XCTAssertEqual(discovered.pane.hookState, "waiting")
        XCTAssertEqual(discovered.pane.hookStateTS, 1_700_000_000)
        XCTAssertEqual(discovered.pane.hookMsg, "waiting for input")

        // 4. Spawn a stubborn child process ignoring HUP/TERM inside secondPane and reap it via killPane.
        // Switch secondPane to a clean /bin/sh so user shell startup plugins cannot interfere with send-keys.
        _ = try runTmux(wrapperPath: wrapperPath, args: ["respawn-pane", "-k", "-t", secondPane.paneID, "/bin/sh"])
        try await Task.sleep(for: .milliseconds(100))

        let pidFile = tempDir.appendingPathComponent("stubborn.pid")
        let launchCmd = "sh -c 'trap \"\" HUP TERM; sleep 60' </dev/null >/dev/null 2>&1 & echo $! > \(ShellRunner.shellQuote(pidFile.path))"
        _ = try runTmux(wrapperPath: wrapperPath, args: ["send-keys", "-t", secondPane.paneID, "-l", launchCmd])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["send-keys", "-t", secondPane.paneID, "C-m"])

        var stubbornPID: pid_t = 0
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let parsed = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
               parsed > 1
            {
                stubbornPID = parsed
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard stubbornPID > 1 else {
            let paneDump = (try? runTmux(wrapperPath: wrapperPath, args: ["capture-pane", "-p", "-t", secondPane.paneID])) ?? ""
            XCTFail("Failed to launch stubborn child process; pane output:\n\(paneDump)")
            return
        }
        let pidToReap = stubbornPID
        addTeardownBlock {
            _ = kill(pidToReap, SIGKILL)
        }
        XCTAssertEqual(kill(stubbornPID, 0), 0, "Expected stubborn child \(stubbornPID) to be alive before killPane")

        try await engine.killPane(host: host, paneID: secondPane.paneID, timeout: 5.0)

        XCTAssertNotEqual(kill(stubbornPID, 0), 0, "Expected stubborn child \(stubbornPID) to be reaped by killPane")
        let remainingPanes = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-a", "-F", "#{pane_id}"])
        XCTAssertFalse(remainingPanes.contains(secondPane.paneID))
    }
}
