import AppKit
@testable import Nekox
import XCTest

/// Hosts without tmux are not asked for it all the time.
@MainActor
final class DiscoveryPaceTests: XCTestCase {
    private final class Runner: ScriptRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String: Int] = [:]
        private var withTmux: Set<String> = []
        private var offline: Set<String> = []

        func set(tmux: Set<String> = [], offline: Set<String> = []) {
            lock.withLock { (withTmux, self.offline) = (tmux, offline) }
        }

        func count(_ host: String) -> Int { lock.withLock { asked[host] ?? 0 } }

        func runScript(host: HostConfig, controlDir _: String, script _: String, timeout: TimeInterval) async throws -> ShellRunResult {
            let (hasTmux, isOffline) = lock.withLock {
                asked[host.id, default: 0] += 1
                return (withTmux.contains(host.id), offline.contains(host.id))
            }
            if isOffline { throw ShellRunnerError.timedOut(timeout: timeout) }
            let pane = ["%1", "main", "0", "zsh", "0", "10", "/dev/ttys001", "zsh", "/tmp"].joined(separator: DiscoveryScripts.paneFieldSep)
            let lines = [DiscoveryScripts.markerPanes] + (hasTmux ? [pane] : []) + [DiscoveryScripts.markerPS]
            return ShellRunResult(stdout: lines.joined(separator: "\n"), stderr: "", exitCode: 0)
        }
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func wait(_ what: String, seconds: Double = 5, _ isDone: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !isDone(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isDone(), what)
    }

    func testAHostRestsOnlyWithoutTmux() async {
        let runner = Runner()
        let engine = DiscoveryEngine(controlDir: "/tmp", runner: runner)
        let quiet = HostConfig(id: "quiet", ssh: "quiet"), busy = HostConfig(id: "busy", ssh: "busy"), other = HostConfig(id: "other", ssh: "other")
        /// Returns who was asked, and who has panes.
        func look(_ seconds: TimeInterval, _ hosts: [HostConfig]? = nil) async -> [String] {
            let hosts = hosts ?? [quiet, busy, other]
            let before = hosts.map { runner.count($0.id) }
            let result = await engine.pollAll(hosts: hosts, resting: ["quiet": 15, "busy": 15], now: start.addingTimeInterval(seconds))
            XCTAssertEqual(result.map(\.host), hosts)
            return zip(hosts, before).filter { runner.count($0.id) > $1 }.map(\.0.id) + result.filter { !$0.items.isEmpty }.map { "\($0.host.id)+" }
        }
        runner.set(tmux: ["busy"])
        var seen = await look(0)
        XCTAssertEqual(seen, ["quiet", "busy", "other", "busy+"])
        for seconds in [1.5, 3, 14.9] {
            seen = await look(seconds)
            XCTAssertEqual(seen, ["busy", "other", "busy+"], "after \(seconds) s")
        }
        seen = await look(15)
        XCTAssertEqual(seen, ["quiet", "busy", "other", "busy+"])

        // It gets tmux. From then on it is like the other one.
        runner.set(tmux: ["busy", "quiet"])
        seen = await look(20)
        XCTAssertEqual(seen, ["busy", "other", "busy+"])
        for seconds in [30, 31.5, 33] {
            seen = await look(seconds)
            XCTAssertEqual(seen, ["quiet", "busy", "other", "quiet+", "busy+"])
        }
        // They can be back in a moment, or only one answer was wrong.
        runner.set()
        for seconds in [34.5, 36, 47.5] {
            seen = await look(seconds)
            XCTAssertEqual(seen, ["quiet", "busy", "other"], "after \(seconds) s")
        }
        seen = await look(49)
        XCTAssertEqual(seen, ["other"])

        // Without an answer there is nothing to rest on.
        runner.set(offline: ["quiet"])
        for seconds in [65, 66.5, 68] {
            seen = await look(seconds, [quiet])
            XCTAssertEqual(seen, ["quiet"])
        }
        runner.set()
        seen = await look(69.5, [quiet])
        XCTAssertEqual(seen, ["quiet"])
        seen = await look(71, [quiet])
        XCTAssertEqual(seen, [])
        seen = await look(72, [HostConfig(id: "quiet", ssh: "elsewhere")])
        XCTAssertEqual(seen, ["quiet"], "that is another machine")
        seen = await look(10, [HostConfig(id: "quiet", ssh: "elsewhere")])
        XCTAssertEqual(seen, ["quiet"], "the clock was set back")
    }

    private func axonHost(_ id: String, online: Bool = true, running command: String = "zsh") -> HostSnapshot {
        let pane = PaneInfo(hostID: id, hostLabel: id, paneID: "p1", session: "s", fgCommand: command, backendKind: .native, windowID: "w1")
        let item = AgentItem(key: "\(id):p1", pane: pane, provider: .shell, state: .idle, displayName: command)
        return HostSnapshot(host: HostConfig(id: id, label: id), online: online, items: [item])
    }

    func testOnlyAHostThatAxonSeesRests() {
        let hosts = [HostConfig(id: "local", label: "mini", local: true)] + ["a", "b", "c", "d"].map { HostConfig(id: $0, ssh: $0) }
        let state = AppState(config: NekoxConfig(hosts: hosts), hiddenStore: HiddenStore(fileURL: nil), discoveryEngine: DiscoveryEngine(runner: Runner()))
        var isInUse = true
        state.isInUse = { isInUse }
        XCTAssertEqual(state.restingHosts, ["local": 15], "nothing else tells when the others go offline")
        state.applyAxonUpdate(snapshots: [
            axonHost("a"), axonHost("b", online: false), axonHost("c", running: "tmux: client"),
        ], windows: [:])
        XCTAssertEqual(state.restingHosts, ["local": 15, "a": 15])
        isInUse = false
        XCTAssertEqual(state.restingHosts, ["local": 60, "a": 60])
        state.applyAxonUpdate(snapshots: [axonHost("a", online: false), axonHost("b"), axonHost("c")], windows: [:])
        XCTAssertEqual(state.restingHosts, ["local": 60, "b": 60, "c": 60])
    }

    func testTheLoopGoesOnAndWhatTheUserDoesLooksAtOnce() async {
        let runner = Runner()
        let config = NekoxConfig(hosts: [HostConfig(id: "local", label: "mini", local: true)], pollIntervalMs: 500)
        let state = AppState(config: config, hiddenStore: HiddenStore(fileURL: nil), discoveryEngine: DiscoveryEngine(runner: runner))
        state.isInUse = { true }
        var rounds = 0, updates = 0
        state.onPolled = { rounds += 1 }
        state.onSnapshotsUpdated = { _ in updates += 1 }
        state.refreshSoon()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(runner.count("local"), 0, "it has not started")

        state.startPollingLoop()
        await wait("the rounds") { rounds >= 4 }
        XCTAssertEqual(runner.count("local"), 1, "the rest of Nekox hears of every round")
        XCTAssertEqual(updates, 1, "but there was nothing new in them")
        await state.refreshNow()
        XCTAssertEqual(runner.count("local"), 2)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await wait("the app came to the front") { runner.count("local") == 3 }
        runner.set(tmux: ["local"])
        state.refreshSoon()
        await wait("every round again") { runner.count("local") >= 7 }
        state.stopPollingLoop()
        try? await Task.sleep(for: .milliseconds(100))
        let last = runner.count("local")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(runner.count("local"), last)
    }

    func testTheSettingsLookAtOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nekox-pace-\(UUID().uuidString)")
        let tmux = folder.appending(path: "tmux"), log = folder.appending(path: "log")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("#!/bin/sh\necho asked >> '\(log.path)'\n".utf8).write(to: tmux)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmux.path)
        func asked() -> Int { (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").count ?? 0 }

        var config = NekoxConfig(hosts: [HostConfig(id: "local", label: "mini", local: true, tmuxBin: tmux.path)], pollIntervalMs: 500)
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { controller.shutdown() }
        controller.appState.isInUse = { true }
        controller.appState.startPollingLoop()
        defer { controller.appState.stopPollingLoop() }
        await wait("the first round") { asked() == 1 && !controller.appState.tmuxSnapshots.isEmpty }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(asked(), 1)
        controller.loadSettings(initialTab: .hosts)
        await wait("the settings") { asked() == 2 }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(asked(), 2)
    }

    /// Runs the script with a `tmux` and a `ps` of its own. Returns what it says, and what it ran.
    private func collect(panes: String) throws -> (output: String, ran: [String]) {
        let home = FileManager.default.temporaryDirectory.appending(path: "nekox-pace-\(UUID().uuidString)")
        let bin = home.appending(path: ".local/bin"), log = home.appending(path: "log")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(panes.utf8).write(to: home.appending(path: "panes"))
        for (name, body) in [("tmux", "cat '\(home.path)/panes'"), ("ps", "echo '10 1 Ss ttys001 -zsh'")] {
            let file = bin.appending(path: name)
            try Data("#!/bin/sh\necho \(name) >> '\(log.path)'\n\(body)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", DiscoveryScripts.buildCollectScript()]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return (output, try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init))
    }

    func testWithoutPanesNobodyAsksForTheProcesses() throws {
        let (panes, ps) = (DiscoveryScripts.markerPanes, DiscoveryScripts.markerPS)
        let nothing = try collect(panes: "")
        XCTAssertEqual(nothing.output, "\(panes)\n\(ps)\n")
        XCTAssertEqual(nothing.ran, ["tmux"])
        let rows = "%1<|NX|>a\\nb %s 中文\n%2<|NX|>c\n"
        let some = try collect(panes: rows)
        XCTAssertEqual(some.output, "\(panes)\n\(rows)\(ps)\n10 1 Ss ttys001 -zsh\n")
        XCTAssertEqual(some.ran, ["tmux", "ps"])
    }
}
