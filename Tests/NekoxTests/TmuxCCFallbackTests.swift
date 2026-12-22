import Foundation
@testable import Nekox
import XCTest

private actor CountingVersionRunner: ScriptRunning {
    var calls = 0
    var handler: @Sendable (HostConfig, String, String, TimeInterval) async throws -> ShellRunResult

    init(handler: @escaping @Sendable (HostConfig, String, String, TimeInterval) async throws -> ShellRunResult) {
        self.handler = handler
    }

    func runScript(
        host: HostConfig,
        controlDir: String,
        script: String,
        timeout: TimeInterval
    ) async throws -> ShellRunResult {
        calls += 1
        return try await handler(host, controlDir, script, timeout)
    }
}

final class TmuxCCFallbackTests: XCTestCase {
    func testParseTmuxVersionFormats() {
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.4")?.major, 3)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.4")?.minor, 4)

        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.2a\n")?.major, 3)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.2a\n")?.minor, 2)

        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux next-3.6")?.major, 3)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux next-3.6")?.minor, 6)

        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.0a")?.major, 3)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.0a")?.minor, 0)

        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 2.9")?.major, 2)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 2.9")?.minor, 9)

        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.1-rc1")?.major, 3)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.1-rc1")?.minor, 1)

        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.8")?.major, 3)
        XCTAssertEqual(ShellRunner.parseTmuxVersion("tmux 3.8")?.minor, 8)

        XCTAssertNil(ShellRunner.parseTmuxVersion("tmux master"))
        XCTAssertNil(ShellRunner.parseTmuxVersion(""))
        XCTAssertNil(ShellRunner.parseTmuxVersion("not tmux"))
    }

    @MainActor
    func testFallbackDecisionsForVersionMoshAndExplicitDisable() {
        let defaultHost = HostConfig(id: "linux", ssh: "linux")
        let disabledHost = HostConfig(id: "old", ssh: "old", controlMode: false)
        let moshHost = HostConfig(id: "mosh", ssh: "mosh", transport: "mosh", controlMode: true)

        XCTAssertTrue(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: defaultHost, tmuxVersion: (3, 1)))
        XCTAssertTrue(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: defaultHost, tmuxVersion: (3, 8)))
        XCTAssertTrue(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: defaultHost, tmuxVersion: (4, 0)))

        XCTAssertFalse(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: defaultHost, tmuxVersion: (3, 0)))
        XCTAssertFalse(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: defaultHost, tmuxVersion: (2, 9)))
        XCTAssertFalse(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: defaultHost, tmuxVersion: nil))

        XCTAssertFalse(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: disabledHost, tmuxVersion: (3, 8)))
        XCTAssertFalse(LiveTabSurfaceSlotFactory.shouldUseControlMode(host: moshHost, tmuxVersion: (3, 8)))
    }

    func testBuildControlModeInvocationUsesIsolatedCCChannelAndNoPTY() {
        let remoteHost = HostConfig(id: "linux", ssh: "dev-box", tmuxBin: "/opt/bin/tmux")
        let remoteInv = ShellRunner.buildControlModeInvocation(
            host: remoteHost,
            controlDir: "/tmp",
            session: "my'sess",
            environment: ["PATH": "/usr/bin"]
        )
        XCTAssertEqual(remoteInv.executable, "/usr/bin/ssh")
        XCTAssertTrue(remoteInv.arguments.contains("-T"))
        XCTAssertFalse(remoteInv.arguments.contains("-t"))
        let joined = remoteInv.arguments.joined(separator: " ")
        XCTAssertTrue(joined.contains("ControlPath=/tmp/nekox-cc-%C"))
        XCTAssertTrue(joined.contains("BatchMode=yes"))
        XCTAssertFalse(joined.contains("nekox-ctl-%C"))
        XCTAssertFalse(joined.contains("nekox-tty-%C"))
        XCTAssertTrue(joined.contains("exec '/opt/bin/tmux' -C attach-session -t 'my'\\''sess'"))

        let localHost = HostConfig(id: "local", local: true, tmuxBin: "tmux")
        let localInv = ShellRunner.buildControlModeInvocation(
            host: localHost,
            controlDir: "/tmp",
            session: "work",
            environment: ["TMUX": "/tmp/tmux-1,2,0", "TMUX_PANE": "%1", "PATH": "/usr/bin"]
        )
        XCTAssertEqual(localInv.executable, "/bin/sh")
        XCTAssertEqual(localInv.arguments.first, "-c")
        XCTAssertNil(localInv.environment["TMUX"])
        XCTAssertNil(localInv.environment["TMUX_PANE"])
        XCTAssertTrue(localInv.arguments.last?.contains("exec 'tmux' -C attach-session -t 'work'") == true)
    }

    func testSessionManagerCachesTmuxVersionAndSkipsCachingTransientErrors() async {
        let runner = CountingVersionRunner { host, _, _, _ in
            if host.id == "flaky" {
                throw ShellRunnerError.timedOut(timeout: 0.2)
            }
            if host.id == "legacy" {
                return ShellRunResult(stdout: "tmux 3.0a\n", stderr: "", exitCode: 0)
            }
            return ShellRunResult(stdout: "tmux 3.4\n", stderr: "", exitCode: 0)
        }
        let manager = TmuxCCSessionManager(controlDir: "/tmp", scriptRunner: runner)

        let modern = HostConfig(id: "modern", ssh: "modern")
        let legacy = HostConfig(id: "legacy", ssh: "legacy")
        let flaky = HostConfig(id: "flaky", ssh: "flaky")

        let first = await manager.shouldUseControlMode(for: modern)
        let second = await manager.shouldUseControlMode(for: modern)
        XCTAssertTrue(first)
        XCTAssertTrue(second)

        let legacyAllowed = await manager.shouldUseControlMode(for: legacy)
        XCTAssertFalse(legacyAllowed)

        // Transient timeout should not poison the cache.
        let flaky1 = await manager.shouldUseControlMode(for: flaky)
        let flaky2 = await manager.shouldUseControlMode(for: flaky)
        XCTAssertFalse(flaky1)
        XCTAssertFalse(flaky2)

        // modern: 1 call (cached), legacy: 1 call, flaky: 2 calls (uncached)
        let totalCalls = await runner.calls
        XCTAssertEqual(totalCalls, 4)
    }
}
