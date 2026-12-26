@testable import Nekox
import XCTest

final class AgentTimesTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ key: String, _ state: AgentState, unread: Bool = false, doneRev: UInt64 = 0, name: String? = nil) -> AgentItem {
        let parts = key.split(separator: ":").map(String.init)
        var pane = PaneInfo(hostID: parts[0], hostLabel: parts[0], paneID: parts[1], session: "work", backendKind: .native)
        pane.doneRev = doneRev
        return AgentItem(key: key, pane: pane, provider: .claude, state: state, unreadDone: unread, displayName: name ?? parts[1])
    }

    func testAnAgentThatIsPassedByWasNotOpened() {
        var times = AgentTimes()
        var visit: AgentTimes.Visit?
        func order() -> [String] { times.opened.sorted { $0.value > $1.value }.map(\.key) }
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        XCTAssertTrue(times.open("a", inPassing: false, visit: &visit, now: at(0)))
        XCTAssertFalse(times.open("a", inPassing: false, visit: &visit, now: at(1)), "it only reports its focus again")
        XCTAssertFalse(times.open("b", inPassing: true, visit: &visit, now: at(10)))
        XCTAssertFalse(times.open("b", inPassing: true, visit: &visit, now: at(20)))
        XCTAssertEqual(order(), ["a"], "it moves up once the user goes on, or the next step would lead back to a")
        XCTAssertTrue(times.open("c", inPassing: true, visit: &visit, now: at(21)))
        XCTAssertEqual(order(), ["b", "a"])
        XCTAssertFalse(times.open("d", inPassing: true, visit: &visit, now: at(22)), "c was only on the way")
        XCTAssertTrue(times.open("d", inPassing: false, visit: &visit, now: at(23)), "the user stays after all")
        XCTAssertEqual(order(), ["d", "b", "a"])
        XCTAssertTrue(times.open("a", inPassing: false, visit: &visit, now: at(30)))
        XCTAssertEqual(order(), ["a", "d", "b"])

        // A glance, and then a while in the sidebar.
        XCTAssertFalse(times.open("b", inPassing: true, visit: &visit, now: at(40)))
        AgentTimes.leave(&visit, now: at(40.5))
        XCTAssertTrue(times.open("c", inPassing: false, visit: &visit, now: at(60)))
        XCTAssertEqual(order(), ["c", "a", "d", "b"])
        // This time they read it first.
        XCTAssertFalse(times.open("b", inPassing: true, visit: &visit, now: at(70)))
        AgentTimes.leave(&visit, now: at(75))
        XCTAssertTrue(times.open("d", inPassing: false, visit: &visit, now: at(80)))
        XCTAssertEqual(order(), ["d", "b", "c", "a"])

        for number in 0 ..< 600 { _ = times.open("n\(number)", inPassing: false, visit: &visit, now: at(100 + Double(number))) }
        XCTAssertEqual(times.opened.count, AgentTimes.maxCount)
        XCTAssertEqual(order().first, "n599")
    }

    func testNewsKeepTheirTimeAlsoAfterARestart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("recent.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var times = AgentTimes(fileURL: file)
        XCTAssertTrue(times.update(items: [item("h:a", .waiting), item("h:b", .idle, unread: true, doneRev: 1), item("h:c", .running)], now: start))
        XCTAssertEqual(times.news.mapValues(\.news), ["h:a": .waiting, "h:b": .unread])
        var visit: AgentTimes.Visit?
        _ = times.open("h:c", inPassing: false, visit: &visit, now: start)
        times.save()

        times = AgentTimes(fileURL: file)
        XCTAssertEqual(times.opened, ["h:c": start])
        let later = start.addingTimeInterval(60)
        XCTAssertFalse(times.update(items: [item("h:a", .waiting, doneRev: 5), item("h:b", .idle, unread: true, doneRev: 1)], now: later))
        XCTAssertFalse(times.update(items: [], now: later), "the host can be offline")
        XCTAssertTrue(times.update(items: [item("h:a", .running), item("h:b", .done, doneRev: 2)], now: later))
        XCTAssertNil(times.news["h:a"])
        XCTAssertEqual(times.news["h:b"]?.date, later, "it finished once more")

        try Data("{".utf8).write(to: file)
        XCTAssertTrue(AgentTimes(fileURL: file).opened.isEmpty)
    }

    @MainActor
    func testTheListByStatusFollowsTheUser() throws {
        let hosts = ["h", "g"].map { HostConfig(id: $0, label: $0) }
        let state = AppState(config: NekoxConfig(hosts: hosts), hiddenStore: HiddenStore())
        state.groupingMode = .byStatus
        func apply(_ items: [AgentItem]) {
            state.applyAxonUpdate(snapshots: hosts.map { host in
                HostSnapshot(host: host, online: true, items: items.filter { $0.pane.hostID == host.id })
            }, windows: [:])
        }
        func groups() -> [String] {
            state.projection.statusGroups.map { "\($0.state.rawValue): " + $0.items.map(\.item.displayName).joined(separator: " ") }
        }
        var items = [
            item("h:1", .idle, name: "支付"), item("g:2", .idle, name: "登录"), item("h:3", .idle, name: "任务10"), item("g:4", .idle, name: "任务2"),
            item("h:5", .running, name: "zeta"), item("g:6", .running, name: "Alpha"),
        ]
        apply(items)
        XCTAssertEqual(groups(), ["running: Alpha zeta", "idle: 登录 任务2 任务10 支付"], "by name, whatever the host")

        XCTAssertTrue(state.noteOpened("h:3", inPassing: false))
        XCTAssertTrue(state.noteOpened("h:1", inPassing: false))
        XCTAssertTrue(state.noteOpened("h:5", inPassing: false))
        XCTAssertEqual(groups(), ["running: zeta Alpha", "idle: 支付 任务10 登录 任务2"])

        // Stepping past agents leaves the list alone, so nothing has to be drawn again.
        final class Counter: @unchecked Sendable { var count = 0 }
        let changes = Counter()
        withObservationTracking { _ = state.projection } onChange: { changes.count += 1 }
        for key in ["g:2", "h:3", "g:4", nil] { XCTAssertFalse(state.noteOpened(key, inPassing: true)) }
        XCTAssertEqual(changes.count, 0)
        XCTAssertTrue(state.noteOpened("h:1", inPassing: false))
        XCTAssertEqual(changes.count, 1)
        XCTAssertTrue(state.noteOpened("h:5", inPassing: false))

        // Who began to wait first is first. Of those that finished, it is the last one.
        items[0].state = .waiting
        items[1].unreadDone = true
        apply(items)
        items[2].state = .waiting
        items[3].unreadDone = true
        apply(items)
        XCTAssertEqual(groups(), ["waiting: 支付 任务10", "done: 任务2 登录", "running: zeta Alpha"])
        XCTAssertEqual(state.projection.statusGroups.flatMap(\.items).filter(\.isUnread).count, 4)

        // Between two steps it looks idle, and goes on a moment later.
        items[4].state = .idle
        apply(items)
        XCTAssertEqual(groups().last, "running: zeta Alpha")
        state.endPause(of: "h:5")
        XCTAssertEqual(groups().suffix(2), ["running: Alpha", "idle: zeta"])
        XCTAssertEqual(SidebarNavigationModel.flatten(projection: state.projection).first?.id, "sitem:h:1")
    }
}
