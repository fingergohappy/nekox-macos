import AppKit
@testable import Nekox
import XCTest

/// Whose size a pane has, and how long it keeps its old picture, when several things happen at once.
final class SplitSizeTests: SplitTestCase {
    private let phone = [50, 20]

    private func start(_ plan: PretendAxon.Plan = .init(), isSplit: Bool = true) async throws -> Rig {
        let rig = try Rig(plan: plan)
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        if isSplit {
            rig.take(.split)
            try await waitUntilFinished(rig)
        }
        return rig
    }

    private func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    // MARK: - Another device

    func testAfterAReconnectTheUserGetsTheSizeBackFromAPhone() async throws {
        let rig = try await start(), pane = rig.pane("p-1"), view = rig.size("p-1")
        pane.phoneTakes(phone)
        try await wait("the size of the phone") { rig.slot("p-1").serverViewportSize?.columns == 50 }
        pane.disconnect()
        try await wait("it is gone") { rig.slot("p-1").connectionState != .connected }
        try await wait("it is back") { rig.slot("p-1").connectionState == .connected && rig.slot("p-1").serverViewportSize != nil }
        try await sleep(300)
        XCTAssertEqual(pane.size, phone, "nobody has done anything here")
        rig.nudge()
        try await sleep(500)
        XCTAssertEqual(pane.size, view)
        XCTAssertEqual(rig.size("p-1"), view)
    }

    func testAPhoneThatTakesTheSizeWhileOursIsOnItsWay() async throws {
        let rig = try await start(.init(late: 100)), pane = rig.pane("p-1")
        rig.drag(to: 0.35)
        let wanted = pane.size
        try await wait("ours arrives") { pane.size != wanted }
        pane.phoneTakes(phone)
        try await sleep(250)
        XCTAssertEqual(pane.size, phone)
        let count = pane.sizes.count
        rig.nudge()
        try await sleep(400)
        XCTAssertEqual(pane.size, rig.size("p-1"), "the user has done something")
        XCTAssertEqual(pane.sizes.count, count + 1)
        pane.phoneTakes(phone)
        try await sleep(1200)
        XCTAssertEqual(pane.size, phone, "and now it is their turn")
        XCTAssertEqual(pane.sizes.count, count + 2, "\(pane.sizes)")
    }

    func testASizeThatWasRefusedOrNotSentIsSentAgain() async throws {
        for fate in [PretendAxon.Fate.refused, .failed] {
            let rig = try await start()
            rig.each { $0.nextFate = fate }
            rig.drag(to: 0.35)
            try await sleep(900)
            for name in ["p-1", "p-2"] { XCTAssertEqual(rig.pane(name).size, rig.size(name), "\(fate) \(name)") }
        }
    }

    /// The way back does not wait for an answer that will not come.
    func testBackToTheSizeThatTheServerHasStill() async throws {
        let rig = try await start()
        rig.each { $0.nextFate = .lost }
        rig.take(.zoom)
        try await sleep(1300)
        rig.each { $0.nextFate = nil }
        let reveal = try await follow(rig) { rig.take(.unzoom) }
        XCTAssertLessThan(reveal.seen, 580, "both of them")
        try await sleep(500)
        for name in ["p-1", "p-2"] { XCTAssertEqual(rig.pane(name).size, rig.size(name)) }
    }

    // MARK: - One after the other

    func testAnEarlierChangeDoesNotEndTheWaitOfALaterOne() async throws {
        let rig = try await start()
        rig.each { $0.plan.late = 800 }
        rig.take(.zoom)
        try await sleep(500)
        let start = ContinuousClock.now
        rig.take(.unzoom)
        // Its snapshot does not come in time, so it keeps the picture until the limit of the second change.
        try await wait("its own text") { rig.held.isEmpty }
        XCTAssertGreaterThan(start.duration(to: .now), .milliseconds(550))
    }

    func testAnOldSizeIsNotSentAfterANewerOne() async throws {
        let rig = try await start(), pane = rig.pane("p-1")
        pane.phoneTakes(phone)
        try await wait("the size of the phone") { rig.slot("p-1").serverViewportSize?.columns == 50 }
        rig.each { $0.plan.sending = 150 }
        rig.slot("p-1").syncViewportNowAndWait()
        try await sleep(60)
        rig.setDivider(to: 0.35)
        rig.slot("p-1").syncViewportNowAndWait()
        try await sleep(1500)
        XCTAssertEqual(pane.size, rig.size("p-1"), "\(pane.sizes)")
    }

    /// Whoever waits for it hears of it, also when a later one takes over.
    func testEachOneIsAnsweredOnce() async throws {
        let rig = try await start(), slot = rig.slot("p-1")
        var answers: [Int] = []
        for number in 0 ..< 3 {
            slot.syncViewportNowAndWait { answers.append(number) }
            try await sleep(40)
        }
        XCTAssertEqual(answers, [0, 1])
        try await sleep(300)
        XCTAssertEqual(answers, [0, 1, 2])
    }

    func testAPaneThatEndsIsNotWaitedFor() async throws {
        let rig = try await start(), slot = rig.slot("p-1")
        var answered: ContinuousClock.Instant?
        slot.syncViewportNowAndWait { answered = .now }
        try await sleep(40)
        let end = ContinuousClock.now
        slot.terminate()
        try await wait("an answer") { answered != nil }
        XCTAssertLessThan(end.duration(to: answered!), .milliseconds(50))
    }

    // MARK: - A size that changes meanwhile

    func testANewPaneThatBeganWithAnEstimate() async throws {
        let rig = try await start(isSplit: false)
        rig.factory.plan.estimate = [40, 12]
        rig.factory.plan.delay = 0
        let reveal = try await follow(rig) { rig.take(.split) }
        XCTAssertLessThan(reveal.start, 520)
        XCTAssertEqual(reveal.unfinished, [])
        XCTAssertEqual(rig.pane("p-2").size, rig.size("p-2"))
    }

    func testAViewThatChangesWhileItsSizeIsSent() async throws {
        for pause in [60, 110] {
            let rig = try await start(), slot = rig.slot("p-1"), view = try XCTUnwrap(slot.nsView)
            let before = rig.size("p-1")
            slot.syncViewportNowAndWait()
            try await sleep(pause)
            // As when Ghostty tells the size of a character a little later: only the view itself hears of it.
            let edge = try XCTUnwrap(view.superview?.constraints.first { $0.isActive && $0.constant == 0 && [$0.firstAttribute, $0.secondAttribute].contains(.trailing) && ($0.firstItem === view || $0.secondItem === view) })
            edge.constant = edge.firstItem === view ? -60 : 60
            view.superview?.layoutSubtreeIfNeeded()
            try await sleep(700)
            XCTAssertNotEqual(rig.size("p-1"), before)
            XCTAssertEqual(rig.pane("p-1").size, rig.size("p-1"), "after \(pause) ms")
        }
    }

    /// Each size makes the program paint once more, so what is in the user's hand gives its size when it is let go.
    func testADragThatBeginsBeforeTheAnswerSendsNothingOnTheWay() async throws {
        let rig = try await start()
        rig.each { $0.plan.isMute = true }
        rig.nudge()
        try await sleep(60)
        let before = ["p-1", "p-2"].map { rig.pane($0).sizes }
        for step in 0 ..< 40 {
            rig.drag(to: 0.5 + Double(step % 10) * 0.03)
            try await sleep(20)
        }
        XCTAssertEqual(["p-1", "p-2"].map { rig.pane($0).sizes }, before)
        rig.each { $0.plan.isMute = false }
        try await wait("the sizes after it") { ["p-1", "p-2"].allSatisfy { rig.pane($0).size == rig.size($0) } }
    }

    // MARK: - Pictures

    func testASplitDoesNotShowWhatIsDragged() async throws {
        let rig = try await start(isSplit: false)
        rig.take(.split)
        try await sleep(30)
        rig.stage.beginStageReflowTransition()
        for _ in 0 ..< 40 {
            try await sleep(20)
            XCTAssertEqual(rig.held.count, 1)
        }
        rig.stage.endStageReflowTransition()
        try await waitUntilFinished(rig)
    }

    func testTheEndOfADragDoesNotShowASplit() async throws {
        let rig = try await start()
        for step in [Step.zoom, .unzoom, .close, .split] {
            rig.stage.beginStageReflowTransition()
            rig.stage.endStageReflowTransition()
            try await sleep(50)
            let reveal = try await follow(rig) { rig.take(step) }
            XCTAssertGreaterThan(reveal.start, 100, "\(step)")
            XCTAssertEqual(reveal.unfinished, [], "\(step)")
            XCTAssertEqual(reveal.again, 0, "\(step)")
            try await waitUntilFinished(rig)
        }
    }

    func testASplitInTheMiddleOfADrag() async throws {
        let rig = try await start(isSplit: false)
        rig.stage.beginStageReflowTransition()
        rig.take(.split)
        for _ in 0 ..< 40 {
            try await sleep(20)
            XCTAssertEqual(rig.held.count, 1)
        }
        rig.stage.endStageReflowTransition()
        try await waitUntilFinished(rig)
    }

    // MARK: - All of it, one after the other

    enum Act: String, CaseIterable { case split, zoom, unzoom, close, drag, sidebar, phone, late, lost, reconnect }

    /// What the user did comes back as true.
    private func perform(_ act: Act, _ rig: Rig) -> Bool {
        let isSplit = rig.isSplit, isZoomed = isSplit && rig.slots.count == 1
        func toggle() -> Bool {
            guard isSplit else { return false }
            rig.take(.zoom)
            return true
        }
        switch act {
        case .split: if !isSplit { rig.take(.split); return true }
        case .close: if isSplit { rig.take(.close); return true }
        case .zoom: if !isZoomed { return toggle() }
        case .unzoom: if isZoomed { return toggle() }
        case .drag: rig.drag(to: rig.divider < 0.45 ? 0.5 : 0.4); return true
        case .sidebar: rig.main.toggleZenMode(); return true
        case .phone: rig.pane("p-1").phoneTakes(phone)
        case .late: rig.each { $0.plan.late = 300 }; return toggle()
        case .lost:
            rig.each { $0.nextFate = .unanswered }
            return toggle()
        case .reconnect: rig.each { $0.disconnect() }
        }
        return false
    }

    private func problems(_ rig: Rig, isOfPhone: Bool) -> [String] {
        (rig.held.isEmpty ? [] : ["\(rig.held.count) with an old picture"]) + rig.slots.compactMap { slot in
            let name = slot.target.displayName, size = rig.pane(name).size
            if size == rig.size(name) || (isOfPhone && name == "p-1" && size == phone) { return nil }
            return "\(name) has \(rig.pane(name).sizes.suffix(6)), the view \(rig.size(name)), told \(slot.serverViewportSize.map { "\($0)" } ?? "nothing"), \(slot.connectionState), lease \(slot.leaseMachine.canSendInteractive)"
        }
    }

    private func play(_ acts: [Act], pause: Int, _ rig: Rig) async throws -> [String] {
        // From the same beginning each time.
        rig.each { $0.plan.late = 0; $0.nextFate = nil }
        if rig.main.isZenMode { rig.main.toggleZenMode() }
        if rig.isSplit, rig.slots.count == 1 { rig.take(.unzoom) }
        if rig.isSplit != (acts[0] != .split) { rig.take(rig.isSplit ? .close : .split) }
        try await sleep(300)
        rig.nudge()
        var found: [String] = []
        func rest(isOfPhone: Bool) async throws {
            var good = 0
            for _ in 0 ..< 80 {
                try await sleep(50)
                found = problems(rig, isOfPhone: isOfPhone)
                good = found.isEmpty ? good + 1 : 0
                if good == 5 { return }
            }
        }
        try await rest(isOfPhone: false)
        guard found.isEmpty else { return found.map { "before \(acts.map(\.rawValue)), after \(rig.last): \($0)" } }
        rig.last = "\(acts.map(\.rawValue)) \(pause)"
        let before = rig.slots.map { ($0.target.displayName, rig.pane($0.target.displayName).sizes.count) }
        var isOfPhone = false
        for act in acts {
            // Before it hears of the phone, a pane that keeps its size here has nothing to take back. Then either is right.
            let isKnown = rig.slot("p-1").serverViewportSize.map { [$0.columns, $0.rows] == phone } == true
            let isOurs = perform(act, rig)
            if act == .phone { isOfPhone = true } else if isOurs, isKnown, rig.slots.contains(where: { $0.target.displayName == "p-1" }) { isOfPhone = false }
            try await sleep(pause)
        }
        try await rest(isOfPhone: isOfPhone)
        let counts = rig.factory.panes.mapValues(\.sizes.count)
        try await sleep(250)
        if rig.factory.panes.mapValues(\.sizes.count) != counts { found.append("sizes are still sent") }
        for (name, count) in before where rig.factory.panes["host-\(name):\(name)"] != nil {
            let new = rig.pane(name).sizes.dropFirst(count)
            // The sidebar moves everything twice: with its own steps and at its end.
            if new.count > acts.count * 3 { found.append("\(name) had \(Array(new))") }
        }
        return found.map { "\(acts.map(\.rawValue).joined(separator: ", ")) every \(pause) ms: \($0)" }
    }

    /// Each list in a window of its own, all at the same time.
    private func check(_ lists: [[(acts: [Act], pause: Int)]]) async throws {
        let parts = try await withThrowingTaskGroup(of: [String].self) { group in
            for list in lists {
                let rig = try await start()
                let part: @MainActor @Sendable () async throws -> [String] = { [self] in
                    var found: [String] = []
                    for (acts, pause) in list { found += try await play(acts, pause: pause, rig) }
                    return found
                }
                group.addTask { try await part() }
            }
            var found: [String] = []
            for try await part in group { found += part }
            return found
        }
        let found = parts.sorted()
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    func testEachAfterEachOther() async throws {
        for pause in [40, 180] { try await check(Act.allCases.map { first in Act.allCases.map { ([first, $0], pause) } }) }
    }

    func testThreeInARow() async throws {
        var seed: UInt64 = 7
        func next(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % count
        }
        try await check((0 ..< 10).map { _ in
            (0 ..< 12).map { _ in ((0 ..< 3).map { _ in Act.allCases[next(Act.allCases.count)] }, [20, 90, 250][next(3)]) }
        })
    }
}
