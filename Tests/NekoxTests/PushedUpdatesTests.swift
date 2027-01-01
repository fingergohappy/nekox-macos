import AppKit
@testable import Nekox
import os
import XCTest

/// The list of windows follows what Axon tells. Everything is only asked for when something can have been missed.
@MainActor
final class PushedUpdatesTests: XCTestCase {
    private struct NoTmux: ScriptRunning {
        func runScript(host _: HostConfig, controlDir _: String, script _: String, timeout _: TimeInterval) async throws -> ShellRunResult {
            ShellRunResult(stdout: DiscoveryScripts.markerPanes + "\n" + DiscoveryScripts.markerPS, stderr: "", exitCode: 0)
        }
    }

    private var servers: [PushingAxon] = []
    private var states: [AppState] = []

    override func tearDown() async throws {
        states.forEach { $0.stopPollingLoop() }
        servers.forEach { $0.stop() }
        (states, servers) = ([], [])
    }

    private func wait(_ what: String, seconds: Double = 5, _ isDone: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !isDone(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone(), "never came: \(what)")
    }

    private func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private static func pane(_ key: String, provider: AgentProvider = .claude, state: AgentState = .running, session: String = "work") -> AxonPaneSummary {
        let id = String(key.split(separator: ":")[1])
        return AxonPaneSummary(key: key, paneId: id, session: session, windowId: "w-\(id)", windowName: id, fgCommand: "zsh", provider: provider, state: state, hookMsg: "begin", summary: "begin")
    }

    private static func window(_ pane: AxonPaneSummary, session: String = "s-1") -> AxonWindowSummary {
        AxonWindowSummary(
            hostId: pane.hostID, sessionId: session, windowId: pane.windowId, windowIndex: 0, windowName: pane.windowName,
            splitTree: AxonSplitTree(root: .leaf(paneId: pane.paneId), focusedPaneId: pane.paneId), activePaneId: pane.paneId
        )
    }

    private static func topology(_ panes: [AxonPaneSummary], seq: Int64 = 10) -> AxonTopologyResponse {
        AxonTopologyResponse(
            latestSeq: seq,
            hosts: ["mac", "far"].map { AxonHostSummary(id: $0, label: $0, online: true, snapshotComplete: true) },
            sessions: ["mac", "far"].map { AxonSessionSummary(hostId: $0, sessionId: "s-1", name: "work", windowCount: 1) },
            windows: panes.map { window($0) }, panes: panes
        )
    }

    /// As an agent tells it: `rev` counts the turns that ended.
    private static func told(_ pane: AxonPaneSummary, at second: Int = 1) -> (type: String, payload: [String: Any]) {
        ("pane.state", [
            "paneKey": pane.key, "provider": pane.provider.rawValue, "state": pane.state.rawValue, "unreadDone": pane.unreadDone,
            "hookMsg": pane.hookMsg, "updatedAt": "2026-12-31T10:00:\(second < 10 ? "0" : "")\(second)Z",
            "doneRev": pane.doneRev, "readThrough": pane.readThrough,
        ])
    }

    /// An agent on another machine has finished its turn.
    private static func finish(_ server: PushingAxon, _ key: String = "far:p-1", rev: UInt64, at second: Int, isTold: Bool = true) {
        var pane = pane(key, state: .done)
        (pane.unreadDone, pane.doneRev, pane.hookMsg, pane.summary) = (true, rev, "turn \(rev) is over", "turn \(rev) is over")
        server.change(isTold ? [told(pane, at: second)] : []) { topology in
            topology.panes = topology.panes.map { $0.key == key ? pane : $0 }
        }
    }

    private static func work(_ server: PushingAxon, _ key: String = "far:p-1", rev: UInt64, at second: Int) {
        var pane = pane(key)
        (pane.doneRev, pane.readThrough) = (rev, rev)
        server.change([told(pane, at: second)]) { topology in
            topology.panes = topology.panes.map { $0.key == key ? pane : $0 }
        }
    }

    private func start(
        _ panes: [AxonPaneSummary], pace: AxonControlClient.Pace = .init(), isRemote: Bool = false, _ change: (inout AxonTopologyResponse) -> Void = { _ in }
    ) async throws -> (PushingAxon, AppState) {
        let server = try PushingAxon(isRemote: isRemote)
        servers.append(server)
        server.change { $0 = Self.topology(panes) }
        server.change([], change)
        let client = AxonControlClient(endpoint: server.endpoint)
        await client.setPace(pace)
        let config = NekoxConfig(hosts: [HostConfig(id: "mac", label: "mac", local: true)], pollIntervalMs: 500)
        let state = AppState(config: config, hiddenStore: HiddenStore(fileURL: nil), discoveryEngine: DiscoveryEngine(runner: NoTmux()), axonClient: client)
        state.isInUse = { true }
        states.append(state)
        state.startPollingLoop()
        await wait("the first list") { server.isHeard && !state.snapshots.flatMap(\.items).isEmpty }
        return (server, state)
    }

    private func item(_ key: String, in state: AppState) -> AgentItem? { state.snapshots.flatMap(\.items).first { $0.key == key } }

    // MARK: When everything is asked for

    func testNobodyAsksWhileAxonTells() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")])
        await pause(700)
        let before = server.asked
        await pause(2500)
        XCTAssertEqual(server.asked, before, "five rounds of polling")

        // A new window, on this Mac and on another one, a program in it, and its end.
        for host in ["mac", "far"] {
            var pane = Self.pane("\(host):p-2", provider: .shell, state: .idle)
            func delta(_ panes: [AxonPaneSummary], removed: [String] = []) throws -> (type: String, payload: [String: Any]) {
                let panes = try JSONSerialization.jsonObject(with: JSONEncoder().encode(panes))
                return ("topology.delta", ["upsertedPanes": panes, "removedPaneKeys": removed, "reason": "x"])
            }
            let new = pane
            server.change([try delta([pane])]) { $0.panes.append(new) }
            await wait("the new window on \(host)", seconds: 1) { self.item("\(host):p-2", in: state) != nil }
            pane.fgCommand = "nvim"
            server.change([try delta([pane])])
            await wait("the program on \(host)", seconds: 1) { self.item("\(host):p-2", in: state)?.pane.fgCommand == "nvim" }
            server.change([("pane.exited", ["paneKey": pane.key, "reason": "x"])]) { $0.panes.removeAll { $0.key == new.key } }
            await wait("the end on \(host)", seconds: 1) { self.item("\(host):p-2", in: state) == nil }
        }
        server.change([("host.status", ["hostId": "far", "online": false, "snapshotComplete": false, "rttMs": 0, "error": "gone", "bootId": ""])])
        await wait("the host that is gone", seconds: 1) { state.snapshots.contains { $0.host.id == "far" && !$0.online } || state.axonSnapshots.contains { $0.host.id == "far" && !$0.online } }
        XCTAssertEqual(server.asked, before)

        await state.refreshNow()
        XCTAssertEqual(server.asked, before + 1, "the user came back")
        await state.refreshTmux()
        XCTAssertEqual(server.asked, before + 1)
    }

    /// The answer of the server stays as it was, so only the events can have told it.
    func testSleepIsSeenWithoutAsking() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1", state: .idle), Self.pane("far:p-1", state: .idle)])
        await pause(700)
        let before = server.asked
        for key in ["mac:p-1", "far:p-1"] {
            func tell(_ sleep: AxonPaneSleep.State?, error: String? = nil) async {
                var payload: [String: Any] = ["paneKey": key, "sleep": NSNull()]
                if let sleep { payload["sleep"] = ["state": sleep.rawValue, "error": error ?? NSNull(), "cols": 90, "rows": 30] as [String: Any] }
                server.change([("pane.sleep", payload)])
                await wait("\(key): \(sleep?.rawValue ?? "awake")", seconds: 1) {
                    let item = self.item(key, in: state)
                    return item != nil && item?.sleep?.state == sleep && item?.sleep?.error == error
                }
            }
            // It is about to end, and stays after all.
            await tell(.ending)
            await tell(nil)
            await tell(.ending)
            await tell(.asleep)
            await tell(.waking)
            await tell(.failed, error: "no such file")
            await tell(.waking)
            await tell(nil)
        }
        XCTAssertEqual(server.asked, before)
    }

    func testWhatNobodyToldIsFoundLater() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1")], pace: .init(snapshot: .seconds(2)))
        await pause(300)
        let before = server.asked
        server.change { $0.panes[0].title = "lost" }
        await pause(1000)
        XCTAssertEqual(item("mac:p-1", in: state)?.pane.title, "")
        await wait("the change", seconds: 3) { self.item("mac:p-1", in: state)?.pane.title == "lost" }
        await pause(1000)
        XCTAssertEqual(server.asked, before + 1)
    }

    func testAxonSaysThatSomethingIsMissing() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1")])
        await pause(300)
        let before = server.asked
        server.change { $0.panes[0].title = "lost" }
        server.say("resync.required")
        await wait("the change", seconds: 1) { self.item("mac:p-1", in: state)?.pane.title == "lost" }
        XCTAssertEqual(server.asked, before + 1)
    }

    /// Without the stream it is as it was before there was one.
    func testWithoutTheStreamEveryRoundAsks() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1")])
        await pause(300)
        server.refusesListeners = true
        server.hangUp()
        await pause(200)
        let before = server.asked
        server.change { $0.panes[0].title = "nobody tells" }
        await wait("the change", seconds: 1.5) { self.item("mac:p-1", in: state)?.pane.title == "nobody tells" }
        await pause(2500)
        XCTAssertGreaterThanOrEqual(server.asked, before + 4)

        server.refusesListeners = false
        await wait("the stream", seconds: 7) { server.isHeard }
        await pause(300)
        let after = server.asked
        await pause(2000)
        XCTAssertEqual(server.asked, after)
    }

    /// A connection can be dead without a word, as after a sleep.
    func testASilentStreamIsLeft() async throws {
        for isRemote in [false, true] {
            let pace = AxonControlClient.Pace(silence: 1, check: .milliseconds(300), patience: 0.7)
            let (server, state) = try await start([Self.pane("mac:p-1")], pace: pace, isRemote: isRemote)
            if isRemote {
                await pause(1500)
                XCTAssertEqual(server.listened, 1, "it answers")
            }
            let before = server.listened
            server.fallSilent()
            Self.finish(server, "mac:p-1", rev: 1, at: 5)
            await wait("another stream", seconds: 4) { server.listened > before }
            await wait("what was told meanwhile") { self.item("mac:p-1", in: state)?.pane.doneRev == 1 }
        }
    }

    /// Axon only says that it is back. What is there now has to be asked for, and nothing of it is new.
    func testAHostThatComesBack() async throws {
        var waiting = Self.pane("far:p-1", state: .waiting), done = Self.pane("far:p-2", state: .done)
        waiting.hookMsg = "may I?"
        (done.unreadDone, done.doneRev) = (true, 3)
        let far = [waiting, done]
        func setFar(_ topology: inout AxonTopologyResponse, online: Bool, _ panes: [AxonPaneSummary]) {
            topology.hosts[1].online = online
            topology.hosts[1].snapshotComplete = online
            topology.panes = topology.panes.filter { $0.hostID != "far" } + panes
        }
        let status: (Bool) -> (type: String, payload: [String: Any]) = { online in
            ("host.status", ["hostId": "far", "online": online, "snapshotComplete": online, "rttMs": 0, "error": "", "bootId": ""])
        }
        let (server, state) = try await start([Self.pane("mac:p-1")], pace: .init(again: .seconds(1))) { setFar(&$0, online: false, []) }
        // At the start it could be late only, so it is asked for a few times more.
        await pause(3500)
        let notices = Notices(state), before = server.asked
        server.change([status(true)]) { setFar(&$0, online: true, far) }
        await wait("its windows", seconds: 1) { self.item("far:p-1", in: state)?.state == .waiting && self.item("far:p-2", in: state) != nil }
        XCTAssertEqual(server.asked, before + 1)
        // A pane that closed while it was away.
        server.change([status(false)]) { setFar(&$0, online: false, far) }
        await wait("that it is gone", seconds: 1) { state.axonSnapshots.contains { $0.host.id == "far" && !$0.online } }
        // The answer can still be from before.
        let mid = server.asked
        server.change([status(true)])
        await wait("the old answer", seconds: 2) { server.asked > mid }
        await pause(150)
        XCTAssertFalse(state.axonSnapshots.allSatisfy(\.online))
        server.change { setFar(&$0, online: true, [waiting]) }
        await wait("its windows", seconds: 3) { self.item("far:p-2", in: state) == nil && state.axonSnapshots.allSatisfy(\.online) }
        await pause(300)
        let after = server.asked
        XCTAssertGreaterThanOrEqual(after, mid + 2)
        await pause(1500)
        XCTAssertEqual(server.asked, after)
        XCTAssertEqual(notices.bodies, [], "nothing has happened")
    }

    /// After a sleep all of them come back at once. One with a bad network comes and goes, and counts as it is in the end.
    func testManyHostsAndOneThatComesAndGoes() async throws {
        let names = ["far", "old", "new"]
        func set(_ topology: inout AxonTopologyResponse, _ online: Bool, _ hosts: [String]) {
            for index in topology.hosts.indices where hosts.contains(topology.hosts[index].id) {
                (topology.hosts[index].online, topology.hosts[index].snapshotComplete) = (online, online)
            }
        }
        func status(_ host: String, _ online: Bool) -> (type: String, payload: [String: Any]) {
            ("host.status", ["hostId": host, "online": online, "snapshotComplete": online, "rttMs": 0, "error": "", "bootId": ""])
        }
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")], pace: .init(again: .seconds(1))) { topology in
            topology.hosts += ["old", "new"].map { AxonHostSummary(id: $0, label: $0, online: true, snapshotComplete: true) }
            set(&topology, false, names)
        }
        func isThere(_ host: String) -> Bool { state.axonSnapshots.contains { $0.host.id == host && $0.online } }
        await pause(3500)
        var before = server.asked
        for host in names {
            server.change([status(host, true)]) { set(&$0, true, [host]) }
            await pause(20)
        }
        await wait("all of them", seconds: 1) { names.allSatisfy(isThere) }
        XCTAssertEqual(server.asked, before + 1)

        await pause(1100)
        before = server.asked
        let begin = ContinuousClock.now
        for turn in 1 ... 41 {
            let online = turn.isMultiple(of: 2) == false
            server.change([status("far", online)]) { topology in
                set(&topology, online, ["far"])
                topology.panes[1].title = "turn \(turn)"
            }
            await pause(50)
        }
        let seconds = Int((ContinuousClock.now - begin) / .seconds(1))
        await wait("how it is in the end", seconds: 2) { isThere("far") && self.item("far:p-1", in: state)?.pane.title == "turn 41" }
        await pause(1500)
        XCTAssertLessThanOrEqual(server.asked - before, seconds + 2, "once a second at the most")
    }

    /// It did not answer in time when everything was asked for. No event tells that it is there.
    func testAHostThatWasOnlyLate() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")], pace: .init(again: .milliseconds(300)))
        await pause(300)
        func isThere() -> Bool { state.axonSnapshots.contains { $0.host.id == "far" && $0.online } }
        func set(_ online: Bool) {
            server.change { ($0.hosts[1].online, $0.hosts[1].snapshotComplete) = (online, online) }
        }
        set(false)
        let late = Task { await state.refreshNow() }
        await wait("that it seems to be gone", seconds: 1) { !isThere() }
        await late.value
        set(true)
        await wait("that it is there", seconds: 1) { isThere() }
        // One that stays away is not asked for without end.
        set(false)
        await state.refreshNow()
        await pause(2500)
        var after = server.asked
        await pause(1000)
        XCTAssertEqual(server.asked, after)
        XCTAssertFalse(isThere())

        // Nor when there is no answer at all.
        server.failures = 1000
        server.change([("host.status", ["hostId": "far", "online": true, "snapshotComplete": true, "rttMs": 0, "error": "", "bootId": ""])])
        await pause(2500)
        XCTAssertLessThanOrEqual(server.asked, after + 5)
        XCTAssertGreaterThan(server.asked, after)
        after = server.asked
        await pause(1000)
        XCTAssertEqual(server.asked, after)
    }

    func testAHostThatIsLateAtTheStart() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")], pace: .init(again: .milliseconds(500))) {
            ($0.hosts[1].online, $0.hosts[1].snapshotComplete) = (false, false)
        }
        func isThere() -> Bool { state.axonSnapshots.contains { $0.host.id == "far" && $0.online } }
        XCTAssertFalse(isThere())
        server.change { ($0.hosts[1].online, $0.hosts[1].snapshotComplete) = (true, true) }
        await wait("that it is there", seconds: 1.5) { isThere() }
        await pause(200)
        let after = server.asked
        await pause(1200)
        XCTAssertEqual(server.asked, after)
    }

    /// Two of them are on their way at the same time, and the first one comes last.
    func testTheLaterAnswerCounts() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1")])
        await pause(300)
        server.delay = 0.8
        let before = server.asked
        let slow = Task { await state.refreshNow() }
        await wait("the first request") { server.asked > before }
        server.delay = 0
        server.change { $0.panes[0].title = "newer" }
        server.say("resync.required")
        await wait("the second answer", seconds: 0.6) { self.item("mac:p-1", in: state)?.pane.title == "newer" }
        await slow.value
        await pause(300)
        XCTAssertEqual(item("mac:p-1", in: state)?.pane.title, "newer")

        // The one that was asked for afterwards fails. The first one does not count as news of what is missing.
        server.delay = 0.6
        let count = server.asked, first = Task { await state.refreshNow() }
        await wait("the first request") { server.asked > count }
        (server.delay, server.failures) = (0, 1)
        server.change { $0.panes[0].title = "newest" }
        server.say("resync.required")
        await first.value
        await wait("another one", seconds: 2) { self.item("mac:p-1", in: state)?.pane.title == "newest" }
    }

    /// Nobody listened yet when the first answer came.
    func testWhatCameBeforeSomebodyListens() async throws {
        let server = try PushingAxon()
        servers.append(server)
        server.change { $0 = Self.topology([Self.pane("mac:p-1")]) }
        let client = AxonControlClient(endpoint: server.endpoint), told = OSAllocatedUnfairLock(initialState: 0)
        await client.startEventStream()
        await wait("the stream") { server.isHeard }
        await client.setOnUpdate { snapshots, _ in told.withLock { $0 += snapshots.flatMap(\.items).count } }
        XCTAssertEqual(told.withLock { $0 }, 1)
        await client.stopEventStream()
    }

    func testAStreamThatIsStartedAgainAndAgain() async throws {
        for isRemote in [false, true] {
            let server = try PushingAxon(isRemote: isRemote)
            servers.append(server)
            server.change { $0 = Self.topology([Self.pane("mac:p-1")]) }
            let client = AxonControlClient(endpoint: server.endpoint)
            for milliseconds in [0, 1, 3, 10, 30, 0] {
                await client.startEventStream()
                await pause(milliseconds)
            }
            await wait("the last one") { server.isHeard }
            await pause(700)
            // URLSession sometimes leaves a connection open that is cancelled before the server has answered, in whatever way.
            if !isRemote { XCTAssertEqual(server.listeners, 1, "the others are closed") }
            let isOpen = await client.isStreamOpen
            XCTAssertTrue(isOpen, "the end of an old one is not the end of this one")
            await client.stopEventStream()
            if !isRemote { await wait("the end") { !server.isHeard } }
            let isStillOpen = await client.isStreamOpen
            XCTAssertFalse(isStillOpen)
        }
    }

    /// The answer can be older than what was told while it was on its way.
    func testAnOldAnswerTakesNothingBack() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("mac:p-2")])
        await pause(300)
        server.delay = 0.6
        let answer = Task { await state.refreshNow() }
        await pause(200)
        // Only in the event, as it was after the server had written its answer.
        Self.finish(server, "mac:p-1", rev: 1, at: 5)
        await wait("the event", seconds: 0.35) { self.item("mac:p-1", in: state)?.state == .done }
        var seen: Set<AgentState> = []
        state.onSnapshotsUpdated = { snapshots in snapshots.flatMap(\.items).filter { $0.key == "mac:p-1" }.forEach { seen.insert($0.state) } }
        let asked = server.asked
        await answer.value
        await pause(300)
        XCTAssertGreaterThan(asked, 1, "the answer was on its way when the event came")
        XCTAssertEqual(item("mac:p-1", in: state)?.state, .done)
        XCTAssertEqual(seen.subtracting([.done]), [], "not even for a moment")
    }

    // MARK: Notices

    /// Everything that the user would be told, and when.
    @MainActor
    private final class Notices {
        private let manager = NotificationManager()
        private(set) var events: [NotificationEvent] = []

        init(_ state: AppState) {
            _ = manager.processSnapshots(state.snapshots, hiddenStore: state.hiddenStore, isMuted: false, visibleKeys: [], isAppActive: false)
            state.onSnapshotsUpdated = { [weak self, weak state] in
                guard let self, let state else { return }
                events += manager.processSnapshots($0, hiddenStore: state.hiddenStore, isMuted: false, visibleKeys: [], isAppActive: false)
            }
        }

        var bodies: [String] { events.map(\.body) }
    }

    func testAnAgentOnAnotherMachineIsDoneOnce() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")], pace: .init(snapshot: .seconds(1)))
        let notices = Notices(state)
        for (host, rev) in [("far", 1), ("mac", 1), ("far", 2)] as [(String, UInt64)] {
            let count = notices.events.count, begin = ContinuousClock.now
            Self.finish(server, "\(host):p-1", rev: rev, at: Int(rev) * 10)
            await wait("the notice for \(host)", seconds: 1) { notices.events.count > count }
            XCTAssertLessThan(ContinuousClock.now - begin, .milliseconds(500), "nothing has to be asked for")
            XCTAssertEqual(notices.events.last?.itemKey, "\(host):p-1")
            XCTAssertEqual(notices.events.last?.body, "turn \(rev) is over", "with the words of this turn")
            // Everything is asked for in between, and the stream begins anew.
            await pause(1300)
            server.hangUp()
            await wait("the stream") { server.isHeard }
            await pause(300)
            XCTAssertEqual(notices.events.count, count + 1)
            Self.work(server, "\(host):p-1", rev: rev, at: Int(rev) * 10 + 5)
            await wait("the next turn", seconds: 1) { self.item("\(host):p-1", in: state)?.state == .running }
        }
        XCTAssertEqual(notices.events.map(\.itemKey), ["far:p-1", "mac:p-1", "far:p-1"])
    }

    /// What is told of another host is applied again to an answer that may not have it, and can come twice.
    func testNothingIsToldTwiceWhenEventsAreAppliedAgain() async throws {
        let panes = ["far:p-1", "far:p-2"].map { Self.pane($0) }
        let (server, state) = try await start(panes)
        await pause(300)
        let notices = Notices(state)
        var asks = Self.pane("far:p-1", state: .waiting), done = Self.pane("far:p-2", state: .done)
        (asks.hookMsg, done.hookMsg) = ("may I?", "it is over")
        (done.unreadDone, done.doneRev) = (true, 1)
        let told = [Self.told(asks, at: 5), Self.told(done, at: 5)]
        func check(_ what: String) async {
            await pause(400)
            XCTAssertEqual(notices.bodies.sorted(), ["it is over", "may I?"], what)
            XCTAssertEqual(state.tabItems.todo.map(\.item.key).sorted(), ["far:p-1", "far:p-2"], what)
            XCTAssertEqual(state.projection.attentionCount, 2, what)
        }
        // The answer is on its way when they are told, and does not have them.
        server.delay = 0.5
        let answer = Task { await state.refreshNow() }
        await pause(150)
        server.change(told)
        await wait("the notices", seconds: 0.3) { notices.events.count == 2 }
        await answer.value
        await check("an old answer")
        server.delay = 0
        server.change { topology in
            for pane in [asks, done] { topology.panes = topology.panes.map { $0.key == pane.key ? pane : $0 } }
        }
        await state.refreshNow()
        await check("a new answer")
        // It has them already, and now they come.
        server.tellAgain(2)
        await check("late events")
        for _ in 0 ..< 3 {
            server.tellAgain(2)
            await state.refreshNow()
        }
        await check("again and again")
        server.hangUp()
        await wait("the stream") { server.isHeard }
        await check("another stream")

        // Both go on, and need the user once more.
        for pane in panes {
            var next = pane
            (next.doneRev, next.readThrough) = (1, 1)
            server.change([Self.told(next, at: 10)]) { topology in topology.panes = topology.panes.map { $0.key == next.key ? next : $0 } }
        }
        await wait("the next turn", seconds: 1) { state.projection.attentionCount == 0 }
        (asks.hookMsg, done.hookMsg) = ("and this?", "also over")
        (asks.doneRev, asks.readThrough, done.doneRev, done.readThrough) = (1, 1, 2, 1)
        server.change([Self.told(asks, at: 15), Self.told(done, at: 15)])
        await wait("the next notices", seconds: 1) { notices.events.count == 4 }
        // The user reads the one that is over.
        server.change([("pane.read", ["paneKey": "far:p-2", "unreadDone": false, "readAt": "", "doneRev": 2, "readThrough": 2])]) { topology in
            var read = done
            (read.state, read.unreadDone, read.readThrough) = (.idle, false, 2)
            for pane in [asks, read] { topology.panes = topology.panes.map { $0.key == pane.key ? pane : $0 } }
        }
        await wait("one less", seconds: 1) { state.projection.attentionCount == 1 }
        // All of it once more, slowly enough that each is shown: the first question, the work and the second question.
        for what in ["before an answer", "after it"] {
            server.tellAgain(7, pause: 0.12)
            await pause(400)
            XCTAssertEqual(notices.bodies.dropFirst(2).sorted(), ["also over", "and this?"], what)
            XCTAssertEqual(state.tabItems.todo.map(\.item.key), ["far:p-1"], what)
            XCTAssertEqual(state.projection.attentionCount, 1, what)
            await state.refreshNow()
        }
    }

    /// The connection was lost for a moment or for long. The events of that time are never told.
    func testWhatEndedWithoutAConnectionIsToldAfterwards() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")])
        let notices = Notices(state)
        for (rev, away) in [(1, 100), (2, 4000), (3, 1500)] as [(UInt64, Int)] {
            server.stop()
            await pause(away / 2)
            Self.finish(server, rev: rev * 2 - 1, at: Int(rev) * 10)
            Self.finish(server, rev: rev * 2, at: Int(rev) * 10 + 1)
            if rev == 3 { server.forgetLog() }
            await pause(away / 2)
            XCTAssertEqual(notices.events.count, Int(rev) - 1)
            try server.open()
            await wait("the notice", seconds: 7) { notices.events.count == Int(rev) }
            XCTAssertEqual(notices.bodies.last, "turn \(rev * 2) is over")
            await wait("the stream", seconds: 7) { server.isHeard }
            await pause(1200)
            XCTAssertEqual(notices.events.count, Int(rev), "only once")
            Self.work(server, rev: rev * 2, at: Int(rev) * 10 + 5)
            await wait("the next turn", seconds: 1) { self.item("far:p-1", in: state)?.state == .running }
        }
    }

    // MARK: Which events count

    func testTalkingChangesNoList() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1")])
        await pause(400)
        let client = try XCTUnwrap(state.axonClient)
        let updates = OSAllocatedUnfairLock(initialState: 0)
        await client.setOnUpdate { _, _ in updates.withLock { $0 += 1 } }
        // It is told at once how things are.
        updates.withLock { $0 = 0 }
        for number in 0 ..< 40 {
            server.change([("timeline.append", ["item": ["id": "\(number)", "type": "assistant", "markdown": "text"]])], sessionID: "mac:a")
            server.change([("approval.resolved", ["id": "\(number)"])], sessionID: "mac:a")
        }
        await pause(1300)
        XCTAssertEqual(updates.withLock { $0 }, 0)
        // The same again is no news either.
        for second in 1 ... 3 { server.change([Self.told(Self.pane("mac:p-1"), at: second)]) }
        await pause(1300)
        XCTAssertEqual(updates.withLock { $0 }, 0)
        server.change([Self.told(Self.pane("mac:p-1", state: .waiting), at: 4)])
        await wait("a change", seconds: 1) { updates.withLock { $0 } == 1 }
    }

    func testChangesWithoutEndAreShownMeanwhile() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1"), Self.pane("far:p-1")])
        await pause(400)
        let client = try XCTUnwrap(state.axonClient)
        let updates = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
        await client.setOnUpdate { _, _ in updates.withLock { $0.append(.now) } }
        updates.withLock { $0 = [] }
        let begin = ContinuousClock.now
        let both = [AgentState.waiting, .running].map { Self.told(Self.pane("mac:p-1", state: $0)) }
        let texts = try both.map { try JSONSerialization.data(withJSONObject: $0.payload) }
        // Not from here: what is told has to come without a pause, whatever else the Mac does.
        let (sent, pauses) = await withCheckedContinuation { (done: CheckedContinuation<(Int, Int), Never>) in
            Thread.detachNewThread {
                var count = 0, pauses = 0, last = ContinuousClock.now
                while ContinuousClock.now - begin < .milliseconds(1500) {
                    let payload = try? JSONSerialization.jsonObject(with: texts[count % 2]) as? [String: Any]
                    server.change([("pane.state", payload ?? [:])])
                    count += 1
                    if .now - last > .milliseconds(30) { pauses += 1 }
                    last = .now
                    usleep(5000)
                }
                done.resume(returning: (count, pauses))
            }
        }
        await pause(400)
        let times = [begin] + updates.withLock { $0 }
        XCTAssertGreaterThanOrEqual(times.count, 6, "every 0.2 seconds at the latest")
        // Without a pause there is one every 0.2 seconds. A Mac that is busy leaves pauses, and each lets one more through. Those on the way to
        // the client are not counted here, so there is room for some.
        XCTAssertLessThanOrEqual(times.count, max(12, sent / 10) + pauses, "not every single one of \(sent)")
        XCTAssertLessThan(zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? .seconds(9), .milliseconds(450))
        let shown = await client.currentSnapshots().flatMap(\.items).first { $0.key == "mac:p-1" }?.state
        XCTAssertEqual(shown, sent.isMultiple(of: 2) ? .running : .waiting, "also the last one")
    }

    /// What an agent says of its work comes with every step. It can wait a little, what it needs can not.
    func testTextWaitsForMore() async throws {
        let (server, state) = try await start([Self.pane("mac:p-1")])
        await pause(400)
        let client = try XCTUnwrap(state.axonClient)
        let updates = OSAllocatedUnfairLock(initialState: [ContinuousClock.Instant]())
        await client.setOnUpdate { _, _ in updates.withLock { $0.append(.now) } }
        updates.withLock { $0 = [] }
        func say(_ text: String, _ agentState: AgentState = .running) {
            var pane = Self.pane("mac:p-1", state: agentState)
            pane.hookMsg = text
            server.change([Self.told(pane)])
        }
        let begin = ContinuousClock.now
        var step = 0
        while ContinuousClock.now - begin < .milliseconds(700) {
            say("step \(step)")
            step += 1
            await pause(50)
        }
        await wait("the text", seconds: 1) { updates.withLock { $0.count } == 1 }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(updates.withLock { $0.first }) - begin, .seconds(1))
        say("one more")
        say("may I?", .waiting)
        await wait("the question", seconds: 0.4) { updates.withLock { $0.count } == 2 }
        await pause(1200)
        XCTAssertEqual(updates.withLock { $0.count }, 2)
        let shown = await client.currentSnapshots().flatMap(\.items).first
        XCTAssertEqual(shown?.summary, "may I?")
    }

    // MARK: The projector

    private func event(_ seq: Int64, _ type: String, _ payload: [String: Any]) throws -> AxonEventEnvelope {
        let data = try JSONSerialization.data(withJSONObject: ["seq": seq, "ts": "2026-12-31T10:00:00Z", "type": type, "payload": payload])
        return try XCTUnwrap(AxonEventEnvelope(event: data))
    }

    private func session(_ id: String, pane: String, provider: String = "claude", status: String = "running", title: String, cwd: String = "/src/nekox") -> [String: Any] {
        let parts = pane.split(separator: ":").map(String.init)
        return ["session": [
            "id": id, "machineId": parts[0], "paneId": parts[1], "provider": provider, "status": status, "title": title, "cwd": cwd, "preview": "reads",
            "modelId": "m", "modelLabel": "M", "ctxPct": 12, "quotaText": "7d", "quotaPct": 30,
        ]]
    }

    func testAConversationTellsWhatItsPaneShows() throws {
        var projector = AxonTopologyProjector()
        projector.replace(with: Self.topology([Self.pane("mac:p-1", provider: .shell, state: .idle)]))
        func pane() throws -> AxonPaneSummary { try XCTUnwrap(projector.panesByKey["mac:p-1"]) }

        // An agent begins: first the conversation is told, then its pane.
        XCTAssertEqual(projector.take(try event(11, "session.upsert", session("mac:a", pane: "mac:p-1", title: "Fix it"))), .none)
        XCTAssertEqual(try pane().title, "")
        var told = Self.pane("mac:p-1")
        told.hookMsg = "reads"
        told.summary = "reads"
        XCTAssertEqual(projector.take(try event(12, "pane.state", Self.told(told, at: 1).payload)), .changed)
        XCTAssertEqual(try pane().title, "Fix it")
        XCTAssertEqual(try [pane().summary, pane().cwd, pane().dirName, pane().modelLabel, pane().quotaText], ["reads", "/src/nekox", "nekox", "M", "7d"])
        XCTAssertEqual(try pane().ctxPct, 12)

        XCTAssertEqual(projector.take(try event(13, "session.upsert", session("mac:a", pane: "mac:p-1", title: "Fix it all"))), .text)
        XCTAssertEqual(projector.take(try event(14, "session.upsert", session("mac:a", pane: "mac:p-1", title: "Fix it all"))), .none)
        XCTAssertEqual(projector.take(try event(15, "session.upsert", session("mac:a", pane: "mac:p-1", status: "waiting", title: "Fix it all"))), .changed)
        XCTAssertEqual(try pane().state, .waiting)

        // It ends, and nothing of it is left.
        XCTAssertEqual(projector.take(try event(16, "session.remove", ["sessionId": "mac:a"])), .none)
        var shell = Self.pane("mac:p-1", provider: .shell, state: .idle)
        shell.hookMsg = ""
        XCTAssertEqual(projector.take(try event(17, "pane.state", Self.told(shell, at: 2).payload)), .changed)
        XCTAssertEqual(try [pane().title, pane().summary, pane().modelLabel, pane().quotaText], ["", "", "", ""])
        XCTAssertEqual(try pane().ctxPct, 0)
        // One that nobody has read keeps the colour of it.
        var done = Self.pane("mac:p-1", state: .done)
        (done.unreadDone, done.doneRev) = (true, 4)
        projector.take(try event(18, "pane.state", Self.told(done, at: 3).payload))
        projector.take(try event(19, "session.upsert", session("mac:b", pane: "mac:p-1", status: "idle", title: "Next")))
        XCTAssertEqual(try pane().state, .done)
        XCTAssertEqual(try pane().title, "Next")
    }

    /// Of a session on another host nothing is told but its windows and panes.
    func testSessionsOfOtherHostsAreKnown() throws {
        var projector = AxonTopologyProjector()
        projector.replace(with: Self.topology([Self.pane("far:p-1")]))
        func id(_ name: String) -> String? { projector.sessionsByKey["far:\(name)"]?.sessionId }
        func layout(_ pane: AxonPaneSummary, session: String) -> [String: Any] {
            [
                "hostId": pane.hostID, "windowId": pane.windowId, "sessionId": session, "windowIndex": 3, "windowName": pane.windowName,
                "splitTree": ["root": ["kind": "leaf", "paneId": pane.paneId], "focusedPaneId": pane.paneId], "paneRects": [] as [Any],
                "activePaneId": pane.paneId, "windowWidth": 80, "windowHeight": 24,
            ]
        }
        func delta(_ panes: [AxonPaneSummary]) throws -> [String: Any] {
            ["upsertedPanes": try JSONSerialization.jsonObject(with: JSONEncoder().encode(panes)), "removedPaneKeys": [] as [String], "reason": "x"]
        }
        // In any order.
        let second = Self.pane("far:p-2", session: "new"), third = Self.pane("far:p-3", session: "newer")
        projector.take(try event(11, "pane.layout", layout(second, session: "s-2")))
        projector.take(try event(12, "topology.delta", delta([second])))
        XCTAssertEqual(id("new"), "s-2")
        projector.take(try event(13, "topology.delta", delta([third])))
        projector.take(try event(14, "pane.layout", layout(third, session: "s-3")))
        XCTAssertEqual(id("newer"), "s-3")
        XCTAssertEqual(projector.windowsByKey["far:w-p-3"]?.windowIndex, 3)

        // Another name for all of its panes.
        projector.take(try event(15, "topology.delta", delta([Self.pane("far:p-2", session: "renamed")])))
        XCTAssertEqual([id("renamed"), id("new"), id("work")], ["s-2", nil, "s-1"])
        // A window goes to another session. That one keeps its name, and so does the one that it was in.
        projector.take(try event(16, "topology.delta", delta([Self.pane("far:p-4")])))
        projector.take(try event(17, "pane.layout", layout(Self.pane("far:p-4"), session: "s-2")))
        projector.take(try event(18, "topology.delta", delta([Self.pane("far:p-4", session: "renamed")])))
        XCTAssertEqual([id("renamed"), id("work"), id("newer")], ["s-2", "s-1", "s-3"])

        // With its last pane a window is gone, and with its last window a session.
        projector.take(try event(19, "pane.exited", ["paneKey": "far:p-2", "reason": "x"]))
        XCTAssertNil(projector.windowsByKey["far:w-p-2"])
        XCTAssertEqual(id("renamed"), "s-2")
        projector.take(try event(20, "pane.exited", ["paneKey": "far:p-4", "reason": "x"]))
        XCTAssertNil(id("renamed"))
        projector.take(try event(21, "topology.delta", delta([Self.pane("far:p-4")])))
        XCTAssertEqual(projector.windowsByKey["far:w-p-4"]?.sessionId, "s-1", "the pane came back")
    }

    /// A new session is told without a window, and how many it has is never told.
    func testTheWindowsOfASessionAreCounted() throws {
        var projector = AxonTopologyProjector()
        projector.replace(with: Self.topology([Self.pane("mac:p-1"), Self.pane("far:p-1")]))
        func count(_ name: String) -> UInt32? { projector.sessionsByKey["mac:\(name)"]?.windowCount }
        func add(_ key: String, session: String, at seq: Int64) throws {
            let panes = try JSONSerialization.jsonObject(with: JSONEncoder().encode([Self.pane(key, session: session)]))
            projector.take(try event(seq, "topology.delta", ["upsertedPanes": panes, "removedPaneKeys": [] as [String], "reason": "x"]))
        }
        projector.take(try event(11, "session.created", ["hostId": "mac", "sessionId": "s-2", "name": "new"]))
        try add("mac:p-2", session: "new", at: 12)
        XCTAssertEqual(count("new"), 1)
        try add("mac:p-3", session: "new", at: 13)
        try add("mac:p-3", session: "new", at: 14)
        XCTAssertEqual([count("new"), count("work")], [2, 1])
        projector.take(try event(15, "pane.exited", ["paneKey": "mac:p-2", "reason": "x"]))
        XCTAssertEqual(count("new"), 1)
        projector.take(try event(16, "pane.exited", ["paneKey": "mac:p-3", "reason": "x"]))
        XCTAssertNil(count("new"))
        XCTAssertEqual([count("work"), projector.sessionsByKey["far:work"]?.windowCount], [1, 1])
    }

    func testTwoSessionsWithTheSameName() throws {
        var projector = AxonTopologyProjector()
        var topology = Self.topology([Self.pane("mac:p-1"), Self.pane("mac:p-2")])
        topology.sessions.append(AxonSessionSummary(hostId: "mac", sessionId: "s-2", name: "work", windowCount: 1))
        topology.windows[1].sessionId = "s-2"
        projector.replace(with: topology)
        func ids() -> [String] { projector.makeSnapshots().flatMap(\.items).sorted { $0.key < $1.key }.map(\.pane.sessionID) }
        XCTAssertEqual(ids(), ["s-1", "s-2"])
        for (seq, key) in [(11, "mac:p-1"), (12, "mac:p-2")] {
            let panes = try JSONSerialization.jsonObject(with: JSONEncoder().encode([Self.pane(key, state: .waiting)]))
            projector.take(try event(Int64(seq), "topology.delta", ["upsertedPanes": panes, "removedPaneKeys": [] as [String], "reason": "x"]))
            XCTAssertEqual(ids(), ["s-1", "s-2"])
        }
    }

    /// All of its panes are told to be gone, one by one, and nothing of the window itself.
    func testAWindowWithSeveralPanesIsClosed() throws {
        var projector = AxonTopologyProjector()
        var topology = Self.topology([Self.pane("far:p-1", session: "other"), Self.pane("mac:p-1")])
        var second = Self.pane("far:p-2", session: "other")
        second.windowId = "w-p-1"
        topology.panes.append(second)
        topology.sessions[1].name = "other"
        topology.windows[0].splitTree = AxonSplitTree(root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-1"), second: .leaf(paneId: "p-2")), focusedPaneId: "p-1")
        projector.replace(with: topology)
        projector.take(try event(11, "pane.exited", ["paneKey": "far:p-1", "reason": "x"]))
        XCTAssertNotNil(projector.windowsByKey["far:w-p-1"], "one is left")
        projector.take(try event(12, "pane.exited", ["paneKey": "far:p-2", "reason": "x"]))
        XCTAssertEqual(Array(projector.windowsByKey.keys), ["mac:w-p-1"])
        XCTAssertEqual(Array(projector.sessionsByKey.keys), ["mac:work"])
    }

    /// Panes of other programs than Axon have no window to be named after.
    func testAPaneKeepsItsNames() throws {
        var projector = AxonTopologyProjector()
        projector.replace(with: Self.topology([Self.pane("mac:p-1")]))
        projector.take(try event(11, "pane.meta", ["paneKey": "mac:p-1", "displayName": "mine", "pinned": true, "persisted": false, "windowName": "", "session": ""]))
        let pane = try XCTUnwrap(projector.panesByKey["mac:p-1"])
        XCTAssertEqual([pane.displayName, pane.windowName, pane.session], ["mine", "p-1", "work"])
    }

    /// An answer has everything up to its number. What is told while it is on its way can be in it or not.
    func testEventsAndAnswersInAnyOrder() throws {
        var projector = AxonTopologyProjector()
        func pane() throws -> AxonPaneSummary { try XCTUnwrap(projector.panesByKey["far:p-1"]) }
        projector.replace(with: Self.topology([Self.pane("far:p-1")], seq: 20))
        let waiting = Self.pane("far:p-1", state: .waiting)
        XCTAssertEqual(projector.take(try event(19, "pane.state", Self.told(waiting).payload)), .none)
        XCTAssertEqual(projector.take(try event(20, "pane.exited", ["paneKey": "far:p-1", "reason": "x"])), .none)
        XCTAssertEqual(try pane().state, .running)
        XCTAssertEqual(projector.take(try event(0, "resync.required", [:])), .resync)

        // A turn ends, and the user reads it.
        var done = Self.pane("far:p-1", state: .done), read = Self.pane("far:p-1", state: .idle)
        (done.unreadDone, done.doneRev, read.doneRev, read.readThrough) = (true, 4, 4, 4)
        let told = [
            try event(21, "pane.state", Self.told(done, at: 2).payload),
            try event(22, "pane.read", ["paneKey": "far:p-1", "unreadDone": false, "readAt": "", "doneRev": 4, "readThrough": 4]),
        ]
        for (answer, what) in [(Self.pane("far:p-1"), "neither"), (done, "the end"), (read, "both")] {
            for count in 1 ... 2 {
                projector.beginSnapshot()
                told.prefix(count).forEach { projector.take($0) }
                projector.replace(with: Self.topology([answer], seq: 20))
                projector.endSnapshot()
                let isRead = count == 2 || what == "both"
                XCTAssertEqual(try pane().state, isRead ? .idle : .done, "\(what), \(count) told")
                XCTAssertEqual(try pane().unreadDone, !isRead, "\(what), \(count) told")
                XCTAssertEqual(try pane().doneRev, 4)
            }
        }
        // The next turn has ended in the answer already.
        done.doneRev = 5
        done.readThrough = 4
        done.hookMsg = "the next one"
        projector.beginSnapshot()
        told.forEach { projector.take($0) }
        projector.replace(with: Self.topology([done], seq: 20))
        projector.endSnapshot()
        XCTAssertEqual(try [pane().doneRev, pane().readThrough], [5, 4])
        XCTAssertEqual(try pane().state, .done)
        XCTAssertEqual(try pane().hookMsg, "the next one")
    }
}
