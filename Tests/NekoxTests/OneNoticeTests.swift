import AppKit
@testable import Nekox
import os
import UserNotifications
import XCTest

/// The user hears of a message once, in the app or from the system.
@MainActor
final class OneNoticeTests: XCTestCase {
    /// Shows what it gets when the test says so, like the system, which needs a moment.
    private final class System: SystemNotices {
        var isAllowed = true, takes = true
        var onAdd: () -> Void = {}
        private(set) var waiting: [NotificationEvent] = [], shown: [String] = [], withdrawn: Set<String> = []
        var hangs = "", hung: [CheckedContinuation<Void, Never>] = [], questions = 0, withdrawals = 0
        let given = OSAllocatedUnfairLock(initialState: 0)
        /// The questions that nobody waits for any more.
        var givenUp: Int { given.withLock { $0 } }
        private func hang() async {
            await withTaskCancellationHandler { await withCheckedContinuation { hung.append($0) } } onCancel: { [given] in given.withLock { $0 += 1 } }
        }

        func isUsable() async -> Bool {
            questions += 1
            await Task.yield()
            if hangs == "isUsable" { await hang() }
            return isAllowed
        }

        func add(_ event: NotificationEvent) async -> Bool {
            await Task.yield()
            if hangs == "add" {
                await hang()
                return false
            }
            onAdd()
            if takes { waiting.append(event) }
            return takes
        }

        func withdraw(itemKeys: Set<String>) {
            withdrawals += 1
            withdrawn.formUnion(itemKeys)
            waiting.removeAll { itemKeys.contains($0.itemKey) }
        }

        /// It only asks an app that is the active one.
        func showNext(_ router: NoticeRouter, isAppActive: Bool) {
            guard !waiting.isEmpty else { return }
            let event = waiting.removeFirst()
            if !isAppActive || router.mayPresent(event) { shown.append(event.title) }
        }
    }

    private struct Window {
        var isAppActive = true, isVisible = true, isMiniaturized = false, isUncovered = true, isOnActiveSpace = true, isScreenOn = true
        @MainActor var isSeen: Bool {
            MainWindowController.canUserSee(isAppActive: isAppActive, isScreenOn: isScreenOn, window: WindowSight(
                isWindowVisible: isVisible, isOcclusionVisible: isUncovered, isMiniaturized: isMiniaturized, isOnActiveSpace: isOnActiveSpace, isAppHidden: false
            ))
        }
    }

    private static let ways: [(String, Window)] = [
        ("another space", Window(isUncovered: false, isOnActiveSpace: false)),
        ("another space, and the window is still called visible", Window(isOnActiveSpace: false)),
        ("the screen is locked or asleep, and the window is still called visible", Window(isScreenOn: false)),
        ("another space with another app", Window(isAppActive: false, isUncovered: false)),
        ("in the Dock", Window(isMiniaturized: true, isUncovered: false)),
        ("covered by the window of another app", Window(isAppActive: false, isUncovered: false)),
        ("in view on one display, another app in use on the other", Window(isAppActive: false)),
        ("closed", Window(isVisible: false, isUncovered: false)),
    ]

    private var system = System(), window = Window(), isAreaCovered = false, inApp: [String] = [], queued: [NotificationEvent] = [], inView: Set<String> = [], isMuted = false
    private var router: NoticeRouter!

    override func setUp() async throws {
        system = System()
        window = Window()
        (inApp, queued, inView, isMuted, isAreaCovered) = ([], [], [], false, false)
        router = NoticeRouter(system: system)
        router.canSee = { [unowned self] in window.isSeen && !isAreaCovered }
        router.keysInView = { [unowned self] in window.isSeen ? inView : [] }
        router.isMuted = { [unowned self] in isMuted }
        router.showInApp = { [unowned self] in inApp += $0.map(\.title) }
        router.takeQueued = { [unowned self] in
            defer { queued = [] }
            return queued
        }
        router.dropQueued = { [unowned self] keys in queued.removeAll { keys.contains($0.itemKey) } }
    }

    private func event(_ key: String, _ title: String? = nil) -> NotificationEvent {
        NotificationEvent(itemKey: key, title: title ?? key, body: "b", reason: .unreadDone, paneID: key)
    }

    private func settle() async { for _ in 0 ..< 200 { await Task.yield() } }

    private func showAll() { while !system.waiting.isEmpty { system.showNext(router, isAppActive: window.isAppActive) } }

    private func comeBack() async {
        window = Window()
        router.sightChanged()
        await settle()
    }

    func testInViewOnlyTheAppTells() async {
        router.notify([event("a"), event("b")])
        await settle()
        XCTAssertEqual(inApp, ["a", "b"])
        XCTAssertTrue(system.waiting.isEmpty)
    }

    func testOutOfViewOnlyTheSystemTells() async throws {
        for (way, away) in Self.ways {
            try await setUp()
            window = away
            router.notify([event("a"), event("b")])
            await settle()
            showAll()
            XCTAssertEqual(system.shown, ["a", "b"], way)
            await comeBack()
            XCTAssertEqual(inApp, [], "\(way): nothing is made up for")
        }
    }

    func testWithoutTheSystemItWaitsForTheUser() async throws {
        for (way, away) in Self.ways {
            for isAllowed in [false, true] {
                try await setUp()
                system.isAllowed = isAllowed
                system.takes = false
                window = away
                router.notify([event("a", "a1"), event("b")])
                await settle()
                router.notify([event("a", "a2")])
                await settle()
                XCTAssertEqual(inApp, [], way)
                await comeBack()
                XCTAssertEqual(inApp, ["b", "a2"], way)
                await comeBack()
                XCTAssertEqual(inApp.count, 2, "\(way): once")
            }
        }
    }

    func testBackBeforeTheBanner() async {
        window.isAppActive = false
        router.notify([event("a"), event("b")])
        await settle()
        system.showNext(router, isAppActive: false)
        await comeBack()
        showAll()
        XCTAssertEqual(system.shown, ["a"], "this one was out already")
        XCTAssertEqual(inApp, ["b"])
    }

    /// The user comes back while the system is asked, or as it takes the notice.
    func testBackWhileItIsSent() async throws {
        window.isAppActive = false
        router.notify([event("a")])
        await comeBack()
        showAll()
        XCTAssertEqual(inApp, ["a"])
        try await setUp()
        system.onAdd = { [unowned self] in window = Window() }
        window.isAppActive = false
        router.notify([event("a")])
        await settle()
        router.sightChanged()
        showAll()
        XCTAssertEqual(inApp, ["a"])
        XCTAssertEqual(system.shown, [])
    }

    /// Nekox is the active app but on another space, so the system asks, and shows it.
    func testTheActiveAppOutOfView() async {
        window.isUncovered = false
        router.notify([event("a")])
        await settle()
        showAll()
        XCTAssertEqual(system.shown, ["a"])
        XCTAssertEqual(inApp, [])
    }

    /// The user works in Nekox, with one of its other windows where the toasts are.
    func testAnotherWindowCoversTheToasts() async {
        isAreaCovered = true
        inView = ["a"]
        router.notify([event("b")])
        await settle()
        XCTAssertEqual(system.waiting.map(\.title), ["b"])
        XCTAssertFalse(router.mayPresent(event("a")), "the user looks at a")
        showAll()
        XCTAssertEqual(system.shown, ["b"])
        XCTAssertEqual(inApp, [])
        system.isAllowed = false
        router.notify([event("c")])
        await settle()
        XCTAssertEqual(inApp, [])
        isAreaCovered = false
        router.sightChanged()
        XCTAssertEqual(inApp, ["c"])
    }

    /// The user has a look at the pane while the system takes the notice, which nobody can take back at that moment.
    func testOpenedWhileItIsSent() async {
        window.isAppActive = false
        system.onAdd = { [unowned self] in
            (window, inView) = (Window(), ["a"])
            router.sightChanged()
            (window.isAppActive, inView) = (false, [])
            router.sightChanged()
        }
        router.notify([event("a")])
        await settle()
        showAll()
        XCTAssertEqual(inApp + system.shown, [])
        // The next one of the pane is another matter.
        system.onAdd = {}
        router.notify([event("a", "a2")])
        await settle()
        showAll()
        XCTAssertEqual(system.shown, ["a2"])
    }

    /// Nothing is lost, and the others do not wait forever.
    func testASystemThatDoesNotAnswer() async throws {
        router.patience = .milliseconds(20)
        for hangs in ["isUsable", "add"] {
            system.hangs = hangs
            window.isAppActive = false
            router.notify([event("\(hangs) a"), event("\(hangs) b")])
            for _ in 0 ..< 200 where !system.waiting.isEmpty || inApp.count < 2 {
                try await Task.sleep(for: .milliseconds(5))
                if router.isKeeping, system.givenUp >= 2 { await comeBack() }
            }
            XCTAssertEqual(inApp.sorted(), ["\(hangs) a", "\(hangs) b"])
            XCTAssertEqual(system.givenUp, system.hung.count, "the questions end too")
            system.given.withLock { $0 = 0 }
            system.hung.forEach { $0.resume() }
            system.hung = []
            inApp = []
        }
    }

    /// The user is back, and need not wait for the end of the question.
    func testBackWhileTheSystemDoesNotAnswer() async {
        router.patience = .seconds(60)
        system.hangs = "isUsable"
        window.isAppActive = false
        let events = (1 ... 5).map { event("e\($0)") }
        router.notify(events)
        await settle()
        XCTAssertEqual(inApp, [])
        await comeBack()
        XCTAssertEqual(inApp, events.map(\.title))
        system.hangs = ""
        system.hung.forEach { $0.resume() }
        system.hung = []
        await settle()
        XCTAssertEqual(inApp.count, 5)
        XCTAssertEqual(system.waiting, [])
        XCTAssertEqual(system.questions, 1)
        // And it goes on.
        window.isAppActive = false
        router.notify([event("f")])
        await settle()
        XCTAssertEqual(system.waiting.map(\.title), ["f"])
    }

    /// Every one of them is a call to another process.
    func testNoNeedlessQuestions() async {
        window.isAppActive = false
        router.notify([event("a")])
        await settle()
        XCTAssertEqual(system.questions, 1)
        router.notify([])
        await comeBack()
        router.send([event("b")])
        await settle()
        XCTAssertEqual(inApp, ["b"])
        XCTAssertEqual(system.questions, 1, "the app shows it")

        // What is taken back once is gone, until there is another one.
        inView = ["a"]
        for _ in 0 ..< 50 { router.sightChanged() }
        XCTAssertEqual(system.withdrawals, 1)
        XCTAssertEqual(system.waiting, [])
        window.isAppActive = false
        router.notify([event("a", "a2")])
        await settle()
        XCTAssertEqual(system.waiting.map(\.title), ["a2"])
        await comeBack()
        XCTAssertEqual(system.withdrawals, 2)
        XCTAssertEqual(system.waiting, [])
    }

    /// It can still come, so the next look takes it back again.
    func testANoticeThatComesLate() async throws {
        router.patience = .milliseconds(20)
        system.hangs = "add"
        window.isAppActive = false
        router.notify([event("a")])
        // It waits for its turn before that, too.
        for _ in 0 ..< 200 where system.givenUp == 0 || !router.isKeeping { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(system.givenUp, 1)
        inView = ["a"]
        await comeBack()
        await comeBack()
        XCTAssertEqual(system.withdrawals, 2)
        system.hung.forEach { $0.resume() }
        system.hung = []
    }

    /// The calls of the system know nothing of the task that waits for them.
    func testACallThatNeverAnswers() async {
        let isAnswered = await NotificationManager.answer { $0(true) }
        XCTAssertTrue(isAnswered)
        let question = Task { await NotificationManager.answer { _ in } }
        await settle()
        question.cancel()
        let answer = await question.value
        XCTAssertFalse(answer)
    }

    func testAnOlderOneDoesNotReplaceANewerOne() async {
        queued = [event("a", "old"), event("b")]
        window.isAppActive = false
        router.notify([event("a", "new")])
        await settle()
        XCTAssertEqual(system.waiting.map(\.title), ["b", "new"])
        XCTAssertTrue(queued.isEmpty)
    }

    func testOpenedTakesItBack() async {
        window.isAppActive = false
        router.notify([event("a"), event("b")])
        await settle()
        window = Window()
        inView = ["a"]
        queued = [event("a")]
        router.sightChanged()
        XCTAssertEqual(system.withdrawn, ["a"])
        XCTAssertTrue(queued.isEmpty)
        showAll()
        XCTAssertEqual(inApp, ["b"], "the user looks at a")
    }

    /// Neither place tells of the pane that the user sees on the way back.
    func testBackInThePaneItself() async {
        for isAllowed in [true, false] {
            system.isAllowed = isAllowed
            window.isAppActive = false
            router.notify([event("a")])
            await settle()
            inView = ["a"]
            await comeBack()
            showAll()
            XCTAssertEqual(inApp + system.shown, [])
        }
    }

    func testMuted() async {
        window.isAppActive = false
        system.isAllowed = false
        router.notify([event("a")])
        await settle()
        isMuted = true
        router.send([event("b")])
        await comeBack()
        XCTAssertFalse(router.mayPresent(event("c")))
        XCTAssertFalse(router.mayPresent(nil))
        isMuted = false
        XCTAssertTrue(router.mayPresent(nil), "a test")
        await comeBack()
        XCTAssertEqual(inApp + system.shown, [])
    }

    /// To and fro at any moment: each message is told once.
    func testToAndFro() async throws {
        for seed in 1 ... 300 {
            try await setUp()
            var random = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15
            func pick(_ count: Int) -> Int {
                random ^= random << 13
                random ^= random >> 7
                random ^= random << 17
                return Int(random % UInt64(count))
            }
            var toasts: [String] = []
            router.showInApp = { [unowned self] in queued += $0 }
            /// As the window does it, one after another.
            func nextToast() {
                guard !queued.isEmpty else { return }
                if window.isSeen { toasts.append(queued.removeFirst().title) } else { router.send(router.takeQueued()) }
            }
            var sent: [String] = []
            for step in 0 ..< 40 {
                switch pick(6) {
                case 0, 1:
                    window = window.isSeen ? Self.ways[pick(Self.ways.count)].1 : Window()
                    router.sightChanged()
                case 2:
                    sent.append("e\(step)")
                    router.notify([event("e\(step)")])
                case 3: system.showNext(router, isAppActive: window.isAppActive)
                case 4: nextToast()
                default: system.isAllowed = pick(3) > 0
                }
                for _ in 0 ..< pick(4) { await Task.yield() }
            }
            await comeBack()
            showAll()
            while !queued.isEmpty { nextToast() }
            XCTAssertEqual((toasts + system.shown).sorted(), sent.sorted(), "seed \(seed)")
        }
    }

    func testWhatTheSystemGets() {
        XCTAssertEqual(NotificationManager.presentation(isShown: true), [.banner, .list, .sound])
        XCTAssertEqual(NotificationManager.presentation(isShown: false), [])
        let events = [
            NotificationEvent(itemKey: "h:p1", title: "t", body: "b", reason: .waiting, paneID: "p1"),
            NotificationEvent(itemKey: "h:p1", title: "t", body: "b", reason: .unreadDone, paneID: "p1", markdown: "**b**"),
        ]
        for event in events { XCTAssertEqual(NotificationManager.event(from: NotificationManager.request(for: event)), event) }
        XCTAssertNil(NotificationManager.event(from: NotificationManager.request(for: events[0], identifier: "nekox.test.1")))
        for (isAllowed, hasBanners, hasCenter, expected) in [(true, true, true, true), (true, true, false, true), (true, false, true, true), (true, false, false, false), (false, true, true, false)] {
            XCTAssertEqual(NotificationManager.isUsable(isAllowed: isAllowed, hasBanners: hasBanners, hasCenter: hasCenter), expected)
        }
    }

    /// The whole window, in a process without notifications of the system.
    func testTheWindowTellsWhenTheUserIsBack() async throws {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let ways: [(String, (MainWindowController) -> Void)] = [
            ("active", { _ in NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }),
            ("uncovered", { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: $0.window) }),
            ("out of the Dock", { NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: $0.window) }),
            ("back on its space", { _ in NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }),
            ("awake", { _ in NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil) }),
            ("any update", { $0.notices.notify([]) }),
        ]
        for (way, happen) in ways {
            let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil)), stage = controller.stageViewController
            defer { controller.shutdown() }
            _ = stage.view
            controller.appState.notificationsMuted = false
            var isSeen = false
            controller.notices.canSee = { isSeen }
            controller.notices.notify([event("h:a"), event("h:b")])
            await settle()
            XCTAssertNil(stage.toastTitleForTesting, way)
            isSeen = true
            happen(controller)
            XCTAssertEqual(stage.toastTitleForTesting, "h:a", way)
            stage.showNotificationToast(event("", "note"))
            stage.dismissToastForTesting()
            XCTAssertEqual(stage.toastTitleForTesting, "h:a", way)
            // `h:b` was never shown.
            isSeen = false
            stage.dismissToastForTesting()
            await settle()
            XCTAssertNil(stage.toastTitleForTesting, way)
            isSeen = true
            happen(controller)
            XCTAssertEqual(stage.toastTitleForTesting, "h:b", way)
            stage.dismissToastForTesting()
            XCTAssertNil(stage.toastTitleForTesting, way)
        }
    }
}
