import CryptoKit
@testable import Nekox
import XCTest

/// Follows the Axon of this Mac by its events, and compares that every 5 seconds with an answer that has everything. It only reads, and nothing
/// is shown or notified. Skipped unless it is told for how many seconds:
///
///     TEST_RUNNER_NEKOX_LIVE_AXON=600 xcodebuild test … -only-testing:NekoxTests/LiveAxonTests -test-timeouts-enabled NO
///
/// Of what agents and users write it prints only the length and a hash. Windows in a session `_bench_tmp` are for tests, and it prints all of them.
@MainActor
final class LiveAxonTests: XCTestCase {
    private struct NoTmux: ScriptRunning {
        func runScript(host _: HostConfig, controlDir _: String, script _: String, timeout _: TimeInterval) async throws -> ShellRunResult {
            ShellRunResult(stdout: DiscoveryScripts.markerPanes + "\n" + DiscoveryScripts.markerPS, stderr: "", exitCode: 0)
        }
    }

    private typealias Values = [String: String]
    nonisolated private static let gone = "-", testSession = "_bench_tmp", tolerance = 2.0
    /// What no program tells. Axon looks for it itself, every 4 seconds on a machine where nothing happens, but for a full answer at once.
    private static func tolerance(of path: String) -> Double {
        ["cwd", "dirName", "fgCommand"].contains(path.split(separator: "|").last) ? 5 : tolerance
    }

    private static let plain: Set<String> = [
        "state", "provider", "doneRev", "readThrough", "unreadDone", "fgCommand", "online", "snapshotComplete", "windowPaneCount", "windowIndex", "paneIndex",
        "pinned", "persisted", "attached", "ctxPct", "quotaPct", "modelId", "modelLabel", "startedAt", "panePid", "panePID", "windowCount", "hasFailed",
        "windowWidth", "windowHeight", "backend",
    ]

    /// What was known, and since when.
    private final class Track {
        private(set) var values: Values = [:]
        private(set) var changes: [String: [(at: Double, value: String)]] = [:]

        func take(_ next: Values, at time: Double) -> [String] {
            guard next != values else { return [] }
            let changed = Set(values.keys).union(next.keys).filter { values[$0] != next[$0] }
            for path in changed { changes[path, default: []].append((time, next[path] ?? LiveAxonTests.gone)) }
            values = next
            return changed.sorted()
        }

        /// Seconds between the answer and the moment nearest to it in which this was known. Nil if that is too long.
        func distance(of value: String, in path: String, from asked: Double, to answered: Double) -> Double? {
            let all = changes[path] ?? []
            var best: Double?
            for (index, entry) in ([(at: 0, value: LiveAxonTests.gone)] + all).enumerated() where entry.value == value {
                let end = index < all.count ? all[index].at : .infinity
                best = min(best ?? .infinity, max(entry.at - answered, asked - end, 0))
            }
            return best
        }

        func firstTime(of value: String, in path: String, after time: Double) -> Double? {
            (changes[path] ?? []).first { $0.at >= time && $0.value == value }?.at
        }
    }

    private struct Difference { let path: String, since: Double, want: String, have: String; var until: Double? }

    private static func values(of any: Any, _ name: String, without: Set<String> = []) -> Values {
        var result: Values = [name: "there"]
        for child in Mirror(reflecting: any).children {
            guard let label = child.label, !without.contains(label) else { continue }
            result["\(name)|\(label)"] = "\(child.value)"
        }
        return result
    }

    private static func values(_ hosts: [AxonHostSummary], _ sessions: [AxonSessionSummary], _ windows: [AxonWindowSummary], _ panes: [AxonPaneSummary]) -> Values {
        var all: Values = [:]
        for host in hosts { all["host \(host.id)|online"] = "\(host.online && host.snapshotComplete)" }
        for one in sessions { all.merge(values(of: one, "session \(one.hostId):\(one.name)")) { $1 } }
        for one in windows { all.merge(values(of: one, "window \(one.hostId):\(one.windowId)")) { $1 } }
        for one in panes { all.merge(values(of: one, "pane \(one.key)")) { $1 } }
        return all
    }

    /// As the sidebar gets it.
    private static func values(_ snapshots: [HostSnapshot]) -> Values {
        var all: Values = [:]
        for snapshot in snapshots {
            all["listed host \(snapshot.host.id)|online"] = "\(snapshot.online)"
            for item in snapshot.items {
                all.merge(values(of: item, "listed \(item.key)", without: ["pane"])) { $1 }
                all.merge(values(of: item.pane, "listed \(item.key)")) { $1 }
            }
        }
        return all
    }

    private static func told(_ path: String, _ value: String, isTest: Bool) -> String {
        guard !isTest, let field = path.split(separator: "|").dropFirst().last, !plain.contains(String(field)) else { return value }
        let hash = SHA256.hash(data: Data(value.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
        return "\(value.count) characters \(hash)"
    }

    private static var now: Double { Date().timeIntervalSince1970 }

    func testEventsTellTheSameAsALookAtEverything() async throws {
        let seconds = ProcessInfo.processInfo.environment["NEKOX_LIVE_AXON"].flatMap(Double.init) ?? 0
        try XCTSkipIf(seconds <= 0, "only when asked for")
        executionTimeAllowance = seconds + 120
        let own = LocalAxon.own.withLock { $0 }
        LocalAxon.own.withLock { $0.home = NSHomeDirectory() }
        defer { LocalAxon.own.withLock { $0 = own } }
        let endpoint = AxonEndpoint.unixSocket(path: "\(NSHomeDirectory())/\(AxonEndpoint.defaultSocketRelativePath)")
        var config = NekoxConfig(hosts: [])
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        let client = AxonControlClient(endpoint: endpoint), other = AxonControlClient(endpoint: endpoint)
        let state = AppState(config: config, hiddenStore: HiddenStore(fileURL: nil), discoveryEngine: DiscoveryEngine(runner: NoTmux()), axonClient: client)
        state.isInUse = { true }
        state.startPollingLoop()
        defer { state.stopPollingLoop() }
        try await Task.sleep(for: .seconds(5))
        XCTAssertFalse(state.axonSnapshots.isEmpty)

        let track = Track()
        var testPanes: Set<String> = [], testWindows: Set<String> = [], begin = 0.0
        func isTest(_ path: String) -> Bool {
            path.contains(":\(Self.testSession)") || testPanes.contains { path.contains($0) } || testWindows.contains { path.contains($0) }
        }
        func look() async {
            let known = await client.projector
            for pane in known.panesByKey.values where pane.session == Self.testSession {
                testPanes.insert(pane.key)
                testWindows.insert("\(pane.hostID):\(pane.windowId)")
            }
            var next = Self.values(Array(known.hostsByID.values), Array(known.sessionsByKey.values), Array(known.windowsByKey.values), Array(known.panesByKey.values))
            next.merge(Self.values(state.axonSnapshots)) { $1 }
            let time = Self.now, isFirst = begin == 0
            if isFirst { begin = time }
            for path in track.take(next, at: isFirst ? 0 : time) where !isFirst && isTest(path) {
                let field = path.split(separator: "|").dropFirst().last.map(String.init)
                guard field == nil || ["fgCommand", "cwd", "windowCount", "state"].contains(field) else { continue }
                print(String(format: "LIVE %.3f saw ", time) + "\(path) = \(next[path] ?? Self.gone)")
            }
        }
        await look()
        let sampler = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                await look()
            }
        }
        defer { sampler.cancel() }

        /// Waits until the events have had their time as well.
        func askForEverything(andWait seconds: Double) async throws -> (values: Values, shared: Set<String>, asked: Double, answered: Double)? {
            let asked = Self.now
            guard let topology = try? await other.fetchTopology() else { return nil }
            let answered = Self.now
            var all = Self.values(topology.hosts, topology.sessions, topology.windows, topology.panes)
            all.merge(Self.values(await other.currentProjection().snapshots)) { $1 }
            try await Task.sleep(for: .seconds(seconds))
            let names = Dictionary(topology.sessions.map { ("session \($0.hostId):\($0.name)", 1) }, uniquingKeysWith: +)
            return (all, Set(names.filter { $0.value > 1 }.keys), asked, answered)
        }
        var differences: [Difference] = [], open: [String: Int] = [:], brief: [String] = [], looked: [String] = []
        var looks = 0, compared = 0, late: [Double] = [], missed = 0
        while Self.now - begin < seconds {
            let started = Self.now
            guard let look = try await askForEverything(andWait: Self.tolerance + 0.3) else {
                missed += 1
                try await Task.sleep(for: .seconds(5))
                continue
            }
            looks += 1
            var wrong: [String] = []
            for path in Set(look.values.keys).union(track.values.keys).union(open.keys) {
                // The client keeps sessions by name, so of several with the same name it has only one.
                guard !look.shared.contains(String(path.prefix { $0 != "|" })) else { continue }
                compared += 1
                let distance = track.distance(of: look.values[path] ?? Self.gone, in: path, from: look.asked, to: look.answered) ?? .infinity
                guard distance <= Self.tolerance else {
                    wrong.append(path)
                    continue
                }
                if distance > 0 { late.append(distance) }
                if let index = open.removeValue(forKey: path) {
                    differences[index].until = track.firstTime(of: differences[index].want, in: path, after: differences[index].since) ?? look.answered
                }
            }
            // The answer can have caught something that was so for a moment only, and no event tells of that. Then it is another one by now, and
            // the one that the events have told.
            let next = wrong.isEmpty ? nil : try await askForEverything(andWait: 3)
            for path in wrong where open[path] == nil {
                let value = look.values[path] ?? Self.gone
                if let distance = track.distance(of: value, in: path, from: look.asked, to: look.answered), distance <= Self.tolerance(of: path) {
                    looked.append("\(path) \(String(format: "%.1f", distance)) s")
                } else if let next, case let later = next.values[path] ?? Self.gone, later != value,
                   track.distance(of: later, in: path, from: next.asked, to: next.answered) ?? .infinity <= Self.tolerance
                {
                    brief.append(path)
                } else {
                    open[path] = differences.count
                    differences.append(Difference(path: path, since: look.answered, want: value, have: track.values[path] ?? Self.gone))
                }
            }
            try await Task.sleep(for: .seconds(max(0, started + 5 - Self.now)))
        }

        let changed = track.changes.reduce(into: [String: Int]()) { all, entry in
            let count = entry.value.filter { $0.at > 0 }.count
            guard count > 0 else { return }
            let parts = entry.key.split(separator: "|")
            all[(entry.key.hasPrefix("listed") ? "listed " : "") + (parts.count > 1 ? String(parts.last!) : "there or not"), default: 0] += count
        }
        print("LIVE \(looks) looks (\(missed) without an answer), \(compared) values compared, \(late.count) within \(Self.tolerance) s, the latest \(String(format: "%.2f", late.max() ?? 0)) s")
        if !looked.isEmpty { print("LIVE later, because Axon looks for it only now and then: \(looked.sorted().joined(separator: ", "))") }
        for path in Set(brief).sorted() { print("LIVE only for a moment: \(path), \(brief.count { $0 == path }) times") }
        print("LIVE changes: \(changed.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        print("LIVE hosts: \(track.values.filter { $0.key.hasPrefix("host") }.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })")
        for one in differences {
            let time = one.until.map { String(format: "%.1f s", $0 - one.since) } ?? "until the end"
            print(String(format: "LIVE DIFFERENT at %.3f ", one.since) + "\(one.path): everything has \(Self.told(one.path, one.want, isTest: isTest(one.path))), "
                + "the events \(Self.told(one.path, one.have, isTest: isTest(one.path))), for \(time)")
        }
        XCTAssertGreaterThan(looks, 0)
        XCTAssertEqual(Set(differences.map(\.path)).sorted(), [])
    }
}
