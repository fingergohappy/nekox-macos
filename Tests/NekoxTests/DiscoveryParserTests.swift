import Foundation
@testable import Nekox
import XCTest

final class DiscoveryParserTests: XCTestCase {
    func testParseProcessTreeAndHugeLine() {
        let hugeArg = String(repeating: "x", count: 150 * 1024)
        let raw = [
            "1677 1325 Ss ttys001 -zsh",
            "1770 1677 S+ ttys001 /usr/local/bin/agy --resume",
            "66737 66731 S+ ttys000 /usr/bin/ssh -o RemoteCommand=none \(hugeArg)",
            "9001 1 S ?? /Applications/My App/Contents/MacOS/My App --flag",
        ].joined(separator: "\n")

        let nodes = DiscoveryEngine.parseProcessTree(raw)
        XCTAssertEqual(nodes.count, 4)
        XCTAssertEqual(nodes[0].comm, "zsh")
        XCTAssertEqual(nodes[1].comm, "agy")
        XCTAssertEqual(nodes[1].tty, "ttys001")
        XCTAssertEqual(DiscoveryEngine.normalizeTTY(nodes[3].tty), "")
        XCTAssertEqual(DiscoveryEngine.normalizeTTY("/dev/ttys005"), "ttys005")
    }

    func testDetectProviderAllFiveAgentsWrappersAndThreeGates() {
        let tree = DiscoveryEngine.parseProcessTree([
            // agy direct foreground
            "100 1 Ss ttys001 -zsh",
            "101 100 S+ ttys001 agy --resume",
            // claude via node wrapper
            "200 1 Ss pts/3 -bash",
            "201 200 S+ pts/3 node /opt/cli/claude",
            // codex via bun wrapper
            "250 1 Ss ttys002 -zsh",
            "251 250 S+ ttys002 bun /opt/cli/codex.js",
            // pi via python3 wrapper
            "280 1 Ss ttys003 -zsh",
            "281 280 S+ ttys003 python3 /opt/cli/pi-coding-agent",
            // codex stopped with Ctrl-Z (T+) -> rejected
            "300 1 Ss ttys004 -zsh",
            "301 300 T+ ttys004 codex",
            // pi in background (no '+') -> rejected
            "400 1 Ss+ ttys005 -zsh",
            "401 400 S ttys005 pi",
            // opencode direct foreground
            "500 1 Ss ttys006 -zsh",
            "501 500 S+ ttys006 opencode",
            // bare shell on tty with no agent
            "600 1 Ss+ ttys007 -zsh",
            // nested wrapper vs direct child: direct child wins by depth score
            "700 1 Ss ttys008 -zsh",
            "701 700 S+ ttys008 claude",
            "702 701 S+ ttys008 node /opt/cli/codex",
        ].joined(separator: "\n"))

        let cases: [(PaneInfo, AgentProvider, Bool)] = [
            (PaneInfo(panePID: 100, paneTTY: "/dev/ttys001"), .agy, true),
            (PaneInfo(panePID: 200, paneTTY: "/dev/pts/3"), .claude, true),
            (PaneInfo(panePID: 250, paneTTY: "/dev/ttys002"), .codex, true),
            (PaneInfo(panePID: 280, paneTTY: "/dev/ttys003"), .pi, true),
            (PaneInfo(panePID: 300, paneTTY: "/dev/ttys004"), .shell, false),
            (PaneInfo(panePID: 400, paneTTY: "/dev/ttys005"), .shell, false),
            (PaneInfo(panePID: 500, paneTTY: "/dev/ttys006"), .opencode, true),
            (PaneInfo(panePID: 600, paneTTY: "/dev/ttys007"), .shell, false),
            (PaneInfo(panePID: 700, paneTTY: "/dev/ttys008"), .claude, true),
        ]

        for (pane, expectedProvider, expectedIsAgent) in cases {
            let result = DiscoveryEngine.detectProvider(pane: pane, tree: tree)
            XCTAssertEqual(result.provider, expectedProvider, "Failed for tty \(pane.paneTTY)")
            XCTAssertEqual(result.isAgent, expectedIsAgent, "Failed isAgent for tty \(pane.paneTTY)")
        }

        // Empty tree fallback uses fgCommand.
        let fallback = DiscoveryEngine.detectProvider(pane: PaneInfo(fgCommand: "codex"), tree: [])
        XCTAssertEqual(fallback.provider, .codex)
        XCTAssertTrue(fallback.isAgent)
    }

    func testGroupedSessionFilteringAndUnreadDoneTransitions() async {
        let engine = DiscoveryEngine(controlDir: "/tmp")
        let host = HostConfig(id: "local", label: "mini", local: true)

        func makeRaw(state: String, ts: String, msg: String) -> String {
            let sep = DiscoveryScripts.paneFieldSep
            return [
                DiscoveryScripts.markerPanes,
                ["%1", "work", "1", "agy", "0", "100", "/dev/ttys001", "agy", "/tmp/demo-app", "", state, ts, msg].joined(separator: sep),
                ["%1", "work", "1", "agy", "0", "100", "/dev/ttys001", "agy", "/tmp/demo-app", "", state, ts, msg].joined(separator: sep),
                ["%2", "_nx_abc_work", "1", "agy", "0", "100", "/dev/ttys001", "agy", "/tmp/demo-app", "", "running", "1", ""].joined(separator: sep),
                ["%4", "_ad_old_work", "1", "agy", "0", "100", "/dev/ttys001", "agy", "/tmp/demo-app", "", "running", "1", ""].joined(separator: sep),
                ["%3", "work", "2", "zsh", "0", "200", "/dev/ttys002", "zsh", "/tmp", "", "running", "1", "stale"].joined(separator: sep),
                DiscoveryScripts.markerPS,
                "100 1 Ss ttys001 -zsh",
                "101 100 S+ ttys001 agy",
                "200 1 Ss+ ttys002 -zsh",
            ].joined(separator: "\n")
        }

        let items1 = await engine.buildItems(host: host, raw: makeRaw(state: "running", ts: "100", msg: ""))
        XCTAssertEqual(items1.count, 2)
        XCTAssertEqual(items1[0].state, .running)
        XCTAssertEqual(items1[0].displayName, "agy")
        XCTAssertEqual(items1[0].dirName, "demo-app")
        XCTAssertEqual(items1[1].provider, .shell)
        XCTAssertEqual(items1[1].state, .idle)

        // Transition running -> idle while inactive produces unread done.
        let items2 = await engine.buildItems(host: host, raw: makeRaw(state: "idle", ts: "105", msg: ""))
        XCTAssertEqual(items2[0].state, .done)
        XCTAssertTrue(items2[0].unreadDone)

        // markRead clears unread done back to idle.
        await engine.markRead(key: items2[0].key)
        let items3 = await engine.buildItems(host: host, raw: makeRaw(state: "idle", ts: "105", msg: ""), activeKey: items2[0].key)
        XCTAssertEqual(items3[0].state, .idle)
        XCTAssertFalse(items3[0].unreadDone)

        // waiting propagates @nx_state_msg into summary.
        let items4 = await engine.buildItems(host: host, raw: makeRaw(state: "waiting", ts: "110", msg: "等待确认"))
        XCTAssertEqual(items4[0].state, .waiting)
        XCTAssertEqual(items4[0].summary, "等待确认")
    }

    func testStatePriorityAndProviderMetadata() {
        XCTAssertEqual(AgentState.waiting.priority, 0)
        XCTAssertEqual(AgentState.running.priority, 1)
        XCTAssertEqual(AgentState.done.priority, 2)
        XCTAssertEqual(AgentState.idle.priority, 3)

        XCTAssertEqual(AgentProvider.claude.short, "cld")
        XCTAssertEqual(AgentProvider.codex.short, "cdx")
        XCTAssertEqual(AgentProvider.opencode.short, "oc")
        XCTAssertEqual(AgentProvider.shell.short, "sh")
        XCTAssertFalse(AgentProvider.shell.isAgent)
        XCTAssertTrue(AgentProvider.agy.isAgent)
    }

    func testPollAllIsolatesOfflineHostsAndPreventsReentrancy() async {
        let runner = StubScriptRunner { host, _, _, _ in
            if host.id == "offline" {
                throw ShellRunnerError.timedOut(timeout: 0.1)
            }
            let sep = DiscoveryScripts.paneFieldSep
            let output = [
                DiscoveryScripts.markerPanes,
                ["%1", "main", "0", "zsh", "0", "10", "/dev/ttys001", "zsh", "/tmp", "", "", "0", ""].joined(separator: sep),
                DiscoveryScripts.markerPS,
                "10 1 Ss+ ttys001 -zsh",
            ].joined(separator: "\n")
            return ShellRunResult(stdout: output, stderr: "", exitCode: 0)
        }

        let engine = DiscoveryEngine(controlDir: "/tmp", runner: runner, perHostTimeout: 1.0)
        let hosts = [
            HostConfig(id: "online", label: "online", local: true),
            HostConfig(id: "offline", label: "offline", ssh: "dead-host"),
        ]
        let snaps = await engine.pollAll(hosts: hosts)
        XCTAssertEqual(snaps.count, 2)
        XCTAssertTrue(snaps[0].online)
        XCTAssertEqual(snaps[0].items.count, 1)
        XCTAssertFalse(snaps[1].online)
        XCTAssertFalse(snaps[1].error.isEmpty)
    }

    func testComputeDisplayNameAndFormatHubTitle() {
        let p1 = PaneInfo(paneID: "%7", session: "work", windowName: "claude", cwd: "/tmp/projects/demo")
        let base1 = DiscoveryEngine.computeDisplayName(pane: p1, provider: .claude)
        let fmt1 = DiscoveryEngine.formatHubTitle(base: base1, dirName: DiscoveryEngine.dirBasename(p1.cwd))
        XCTAssertEqual(fmt1.primary, "claude")
        XCTAssertEqual(fmt1.contextSuffix, "(demo)")

        let p2 = PaneInfo(paneID: "%9", session: "cfg", windowName: "nvim", cwd: "/tmp/nvim/")
        let base2 = DiscoveryEngine.computeDisplayName(pane: p2, provider: .shell)
        let fmt2 = DiscoveryEngine.formatHubTitle(base: base2, dirName: DiscoveryEngine.dirBasename(p2.cwd))
        XCTAssertEqual(fmt2.primary, "nvim")
        XCTAssertEqual(fmt2.contextSuffix, "")
    }

    @MainActor
    func testAgyBackgroundStopSuppressesPrematureDoneAndFallsBackAfterTenMinutes() async {
        let engine = DiscoveryEngine(controlDir: "/tmp")
        let host = HostConfig(id: "local", label: "mini", local: true)
        let sep = DiscoveryScripts.paneFieldSep

        func makeRaw(state: String, ts: String, bgStopTS: String) -> String {
            [
                DiscoveryScripts.markerPanes,
                ["%1", "work", "1", "agy", "0", "100", "/dev/ttys001", "agy", "/tmp/demo", "", state, ts, "", "", bgStopTS].joined(separator: sep),
                DiscoveryScripts.markerPS,
                "100 1 Ss ttys001 -zsh",
                "101 100 S+ ttys001 agy",
            ].joined(separator: "\n")
        }

        // Case 1: running -> Stop(fullyIdle:false) -> stays running -> final Stop(fullyIdle:true) -> done once.
        var evaluator = NotificationEvaluator()
        let t0 = await engine.buildItems(host: host, raw: makeRaw(state: "running", ts: "1000", bgStopTS: ""), now: Date(timeIntervalSince1970: 1000))
        evaluator.prime(items: t0)
        XCTAssertEqual(t0[0].state, .running)

        let t1 = await engine.buildItems(host: host, raw: makeRaw(state: "running", ts: "1005", bgStopTS: "1005"), now: Date(timeIntervalSince1970: 1010))
        XCTAssertEqual(t1[0].state, .running, "agy Stop with fullyIdle=false must keep pane running before 10m")
        XCTAssertEqual(t1[0].pane.bgStopTS, 1005)
        XCTAssertTrue(evaluator.evaluate(items: t1, isMuted: false, activeKey: nil, isAppActive: false).isEmpty)

        let t2 = await engine.buildItems(host: host, raw: makeRaw(state: "idle", ts: "1040", bgStopTS: ""), now: Date(timeIntervalSince1970: 1040))
        XCTAssertEqual(t2[0].state, .done)
        XCTAssertTrue(t2[0].unreadDone)
        let e2 = evaluator.evaluate(items: t2, isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(e2.count, 1)
        XCTAssertEqual(e2[0].reason, .unreadDone)

        // Case 2: background service stays up -> after 10 minutes (600s) emits done exactly once.
        let engine2 = DiscoveryEngine(controlDir: "/tmp")
        var eval2 = NotificationEvaluator()
        let d0 = await engine2.buildItems(host: host, raw: makeRaw(state: "running", ts: "2000", bgStopTS: "2000"), now: Date(timeIntervalSince1970: 2000))
        eval2.prime(items: d0)
        XCTAssertEqual(d0[0].state, .running)

        let d599 = await engine2.buildItems(host: host, raw: makeRaw(state: "running", ts: "2000", bgStopTS: "2000"), now: Date(timeIntervalSince1970: 2599))
        XCTAssertEqual(d599[0].state, .running)
        XCTAssertTrue(eval2.evaluate(items: d599, isMuted: false, activeKey: nil, isAppActive: false).isEmpty)

        let d600 = await engine2.buildItems(host: host, raw: makeRaw(state: "running", ts: "2000", bgStopTS: "2000"), now: Date(timeIntervalSince1970: 2600))
        XCTAssertEqual(d600[0].state, .done)
        XCTAssertTrue(d600[0].unreadDone)
        let ed600 = eval2.evaluate(items: d600, isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(ed600.count, 1)
        XCTAssertEqual(ed600[0].reason, .unreadDone)

        let d610 = await engine2.buildItems(host: host, raw: makeRaw(state: "running", ts: "2000", bgStopTS: "2000"), now: Date(timeIntervalSince1970: 2610))
        XCTAssertEqual(d610[0].state, .done)
        XCTAssertTrue(eval2.evaluate(items: d610, isMuted: false, activeKey: nil, isAppActive: false).isEmpty)

        await engine2.markRead(key: d610[0].key)
        let d620 = await engine2.buildItems(host: host, raw: makeRaw(state: "running", ts: "2000", bgStopTS: "2000"), now: Date(timeIntervalSince1970: 2620))
        XCTAssertEqual(d620[0].state, .idle)
        XCTAssertTrue(eval2.evaluate(items: d620, isMuted: false, activeKey: nil, isAppActive: false).isEmpty)
    }
}

private struct StubScriptRunner: ScriptRunning {
    let handler: @Sendable (HostConfig, String, String, TimeInterval) async throws -> ShellRunResult

    func runScript(
        host: HostConfig,
        controlDir: String,
        script: String,
        timeout: TimeInterval
    ) async throws -> ShellRunResult {
        try await handler(host, controlDir, script, timeout)
    }
}
