import AppKit
@testable import Nekox
import XCTest

/// Notices in the real window. A test has no notifications of the system, and its window is never in view by itself.
@MainActor
final class NoticeWindowTests: XCTestCase {
    private func makeWindow() -> MainWindowController {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let window = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        _ = window.stageViewController.view
        window.appState.notificationsMuted = false
        update(window, .running)
        return window
    }

    private func item(_ pane: String, _ state: AgentState = .waiting) -> AgentItem {
        AgentItem(
            key: "h1:\(pane)", pane: PaneInfo(hostID: "h1", hostLabel: "h1", paneID: pane, session: pane, windowName: "win", cwd: "/tmp", backendKind: .native, windowID: "w-\(pane)"),
            provider: .claude, state: state, displayName: pane
        )
    }

    private func update(_ window: MainWindowController, _ state: AgentState, _ panes: [String] = ["p1", "p2"]) {
        let items = panes.map { item($0, state) }
        window.appState.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, error: "", items: items)], windows: [:])
    }

    private func event(_ key: String, _ title: String) -> NotificationEvent {
        NotificationEvent(itemKey: key, title: title, body: "b", reason: .unreadDone, paneID: key)
    }

    private func settle(until isDone: () -> Bool) async throws {
        for _ in 0 ..< 200 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
    }

    private static let turns: [(String, NotificationCenter, Notification.Name)] = [
        ("another space", NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
        ("the screen sleeps or wakes", NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification),
        ("another app", .default, NSApplication.didResignActiveNotification),
        ("covered", .default, NSWindow.didChangeOcclusionStateNotification),
        ("another window of Nekox", .default, NSWindow.didBecomeKeyNotification),
    ]

    /// Axon may put an agent to sleep that is in no window on screen. It does not matter in which app the user works.
    func testWhatIsOnScreenIsTold() async throws {
        let server = try PushingAxon(), window = makeWindow()
        defer { server.stop() }
        defer { window.shutdown() }
        let client = AxonControlClient(endpoint: server.endpoint)
        window.appState.axonClient = client
        await client.startEventStream()
        func told(_ keys: [String], _ why: String) async throws {
            try await settle { server.shown.last == keys }
            XCTAssertEqual(server.shown.last, keys, why)
        }
        try await told([], "nothing is open")
        var isOnScreen = true
        window.isWindowOnScreen = { isOnScreen }
        window.canSeeWindow = { false }
        window.tabPool.commit(item: item("p1"), activate: true)
        try await told(["h1:p1"], "a tab")
        window.tabPool.commit(item: item("p2"), activate: true)
        try await told(["h1:p2"], "another one is in front of it")
        for (why, name) in [
            ("in the Dock", NSWindow.didMiniaturizeNotification), ("covered", NSWindow.didChangeOcclusionStateNotification),
        ] {
            isOnScreen = false
            NotificationCenter.default.post(name: name, object: nil)
            try await told([], why)
            isOnScreen = true
            NotificationCenter.default.post(name: name, object: nil)
            try await told(["h1:p2"], "back from that")
        }
    }

    /// The report of the user: on the way back there were two.
    func testNothingInTheAppWhileItIsNotSeen() {
        let window = makeWindow()
        defer { window.shutdown() }
        XCTAssertNil(window.stageViewController.toastTitleForTesting)
        update(window, .waiting)
        XCTAssertNil(window.stageViewController.toastTitleForTesting)
    }

    /// It was there for a moment only, as the user left. The system has to tell, or the app later.
    func testAToastThatTheUserHadNoTimeToRead() async throws {
        for (way, center, name) in Self.turns {
            let window = makeWindow(), stage = window.stageViewController
            defer { window.shutdown() }
            var isSeen = true
            window.canSeeWindow = { isSeen }
            window.notices.notify([event("a", "A"), event("b", "B")])
            XCTAssertEqual(stage.toastTitleForTesting, "A", way)
            isSeen = false
            center.post(name: name, object: nil)
            XCTAssertNil(stage.toastTitleForTesting, way)
            try await settle { window.notices.isKeeping }
            // There is no system here, so it waits for the user.
            isSeen = true
            center.post(name: name, object: nil)
            XCTAssertEqual(stage.toastTitleForTesting, "A", way)
            stage.dismissToastForTesting()
            XCTAssertEqual(stage.toastTitleForTesting, "B", way)
        }
    }

    /// Nobody says that the window went out of view.
    func testAToastThatNobodySaw() async throws {
        let window = makeWindow(), stage = window.stageViewController
        defer { window.shutdown() }
        var isSeen = true
        window.canSeeWindow = { isSeen }
        stage.toastReadingTime = .milliseconds(30)
        window.notices.notify([event("a", "A")])
        isSeen = false
        try await settle { window.notices.isKeeping }
        XCTAssertNil(stage.toastTitleForTesting)
        XCTAssertTrue(window.notices.isKeeping)
    }

    func testAToastThatTheUserHasRead() async throws {
        let window = makeWindow(), stage = window.stageViewController
        defer { window.shutdown() }
        var isSeen = true
        window.canSeeWindow = { isSeen }
        stage.toastReadingTime = .milliseconds(1)
        window.notices.notify([event("a", "A")])
        try await Task.sleep(for: .milliseconds(200))
        isSeen = false
        XCTAssertEqual(stage.takeUnseenToasts(), [])
        window.notices.sightChanged()
        XCTAssertEqual(stage.toastTitleForTesting, "A", "it ends by itself")
    }

    /// The system gets an alert that a note covers only if the user could not read it before.
    func testAnAlertUnderANote() async throws {
        for hasRead in [true, false] {
            let window = makeWindow(), stage = window.stageViewController
            defer { window.shutdown() }
            var unseen: [String] = []
            stage.canUserSeeToasts = { true }
            stage.onToastsUnseen = { unseen += $0.map(\.title) }
            stage.toastReadingTime = hasRead ? .milliseconds(1) : .seconds(60)
            stage.queueNotificationToasts([event("a", "A"), event("b", "B")])
            try await Task.sleep(for: .milliseconds(200))
            stage.showNotificationToast(event("", "note"))
            stage.canUserSeeToasts = { false }
            stage.dismissToastForTesting()
            XCTAssertEqual(unseen, hasRead ? ["B"] : ["A", "B"])
            XCTAssertNil(stage.toastTitleForTesting)
        }
    }

    func testAnAlertUnderANoteOfAnAgentThatIsOpened() {
        let window = makeWindow(), stage = window.stageViewController
        defer { window.shutdown() }
        window.canSeeWindow = { true }
        window.notices.notify([event("a", "A")])
        stage.showNotificationToast(event("", "note"))
        window.notices.opened(["a"])
        stage.dismissToastForTesting()
        XCTAssertNil(stage.toastTitleForTesting)
        XCTAssertEqual(stage.takeUnseenToasts(), [])
    }

    /// Settings, documents or the quick terminal are where the toasts are. The window itself is in view.
    func testAnotherWindowCoversTheToasts() async throws {
        let window = makeWindow(), stage = window.stageViewController
        defer { window.shutdown() }
        var covered = [try XCTUnwrap(stage.toastArea)]
        window.canSeeWindow = { true }
        window.coveredAreas = { covered }
        update(window, .waiting)
        XCTAssertNil(stage.toastTitleForTesting)
        try await settle { window.notices.isKeeping }
        XCTAssertTrue(window.notices.isKeeping)
        covered = []
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: nil)
        try await settle { stage.toastTitleForTesting != nil }
        XCTAssertNotNil(stage.toastTitleForTesting)
    }

    /// `p1` on the left and `p2` on the right, with the focus in `p1`.
    private func makeSplit() throws -> MainWindowController {
        let window = makeWindow()
        window.canSeeWindow = { true }
        updateSplit(window, .running)
        window.tabPool.commit(item: item("p1", .running), activate: true)
        updateSplit(window, .running)
        window.focusTerminal()
        window.stageViewController.refreshUI()
        window.window?.layoutIfNeeded()
        XCTAssertEqual(window.itemKeysInView(), ["h1:p1", "h1:p2"])
        return window
    }

    private func updateSplit(_ window: MainWindowController, _ state: AgentState) {
        let items = ["p1", "p2"].map { pane in
            var item = item(pane, state)
            item.pane.windowID = "w1"
            item.unreadDone = state == .done
            item.pane.doneRev = state == .done ? 1 : 0
            return item
        }
        let split = AxonWindowSummary(
            hostId: "h1", sessionId: "s1", windowId: "w1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p1"), second: .leaf(paneId: "p2")), focusedPaneId: "p1"),
            activePaneId: "p1"
        )
        window.appState.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, error: "", items: items)], windows: ["h1:w1": split])
        window.appState.onPolled?()
    }

    private func isUnread(_ window: MainWindowController, _ key: String) -> Bool {
        window.appState.snapshots.flatMap(\.items).first { $0.key == key }?.unreadDone == true
    }

    /// A pane counts by its own place. Only what the user can see of the others has nothing to do with it.
    func testACoveredPaneIsNotLookedAt() async throws {
        let window = try makeSplit(), stage = window.stageViewController
        defer { window.shutdown() }
        let left = try XCTUnwrap(stage.area(ofPane: "h1:p1")), right = try XCTUnwrap(stage.area(ofPane: "h1:p2")), all = try XCTUnwrap(stage.stageArea)
        XCTAssertLessThan(left.maxX, right.minX + 1)
        XCTAssertGreaterThan(left.width, all.width / 3)
        var covered = [NSRect(x: left.minX - 50, y: left.minY - 50, width: 60, height: 60)]
        window.coveredAreas = { covered }
        XCTAssertEqual(window.itemKeysInView(), ["h1:p2"], "a corner is enough")
        covered = [NSRect(x: all.maxX + 10, y: all.minY, width: 900, height: 1000)]
        XCTAssertEqual(window.itemKeysInView(), ["h1:p1", "h1:p2"], "beside it")

        // The toasts are in view, so the app tells, and only of the one that is covered. That one stays unread.
        covered = [left.insetBy(dx: 40, dy: 40)]
        updateSplit(window, .done)
        XCTAssertEqual(stage.toastTitleForTesting, "claude @ h1 / p1")
        XCTAssertEqual(stage.takeUnseenToasts().map(\.itemKey), ["h1:p1"])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(isUnread(window, "h1:p1"))
        window.focusTerminal()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(isUnread(window, "h1:p1"), "the focus alone does not mean that the user reads it")
        covered = []
        updateSplit(window, .done)
        try await settle { !isUnread(window, "h1:p1") }
        XCTAssertFalse(isUnread(window, "h1:p1"), "the user looks at it")
    }

    /// The report of the reviewer: another window comes to the front, and the notices of the pane behind it went away unread.
    func testWhatIsBehindAnotherWindowKeepsItsNotices() async throws {
        let window = try makeSplit(), stage = window.stageViewController
        defer { window.shutdown() }
        var covered = [try XCTUnwrap(stage.stageArea)]
        window.coveredAreas = { covered }
        updateSplit(window, .waiting)
        try await settle { window.notices.isKeeping }
        XCTAssertTrue(window.notices.isKeeping, "there is no system here, so they wait for the user")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: nil)
        window.appState.onPreviewDebounced?(item("p1"))
        XCTAssertTrue(window.notices.isKeeping)
        XCTAssertTrue(window.notificationManager.mayPresent(event("h1:p1", "A")))
        covered = []
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: nil)
        XCTAssertFalse(window.notices.isKeeping)
        XCTAssertNil(stage.toastTitleForTesting, "both panes are in view again")
    }

    /// The real one, far away from every screen: with it, the user looks at no pane, on whichever screen the window is. It tells itself
    /// when it is gone, at the end of the slide.
    func testTheQuickTerminal() async throws {
        let window = try makeSplit(), stage = window.stageViewController, quick = window.quickTerminal
        defer { window.shutdown() }
        quick.panel.takesKeyboard = false
        quick.place = { (NSRect(x: -30000, y: 0, width: 1000, height: 800), NSRect(x: -30000, y: 60, width: 1000, height: 715)) }
        var isOver = true
        window.coveredAreas = { isOver && quick.isInFront ? [stage.stageArea ?? .zero] : [] }
        quick.show()
        XCTAssertEqual(window.itemKeysInView(), [])
        window.notices.notify([event("h1:p9", "A")])
        updateSplit(window, .done)
        try await settle { window.notices.isKeeping }
        XCTAssertNil(stage.toastTitleForTesting)
        quick.hide()
        XCTAssertEqual(window.itemKeysInView(), [], "it is still there")
        XCTAssertNil(stage.toastTitleForTesting)
        try await settle { stage.toastTitleForTesting != nil }
        XCTAssertEqual(stage.toastTitleForTesting, "A")
        XCTAssertEqual(window.itemKeysInView(), ["h1:p1", "h1:p2"])
        XCTAssertTrue(isUnread(window, "h1:p1"), "until the next update")

        // On another screen it leaves the toasts in view.
        isOver = false
        quick.show()
        stage.dismissToastForTesting()
        updateSplit(window, .running)
        updateSplit(window, .waiting)
        XCTAssertEqual(stage.toastTitleForTesting, "claude @ h1 / p1")
        XCTAssertTrue(isWaiting(window, "h1:p1"))
    }

    private func isWaiting(_ window: MainWindowController, _ key: String) -> Bool {
        window.appState.snapshots.flatMap(\.items).first { $0.key == key }?.state == .waiting
    }

    /// One for every frame would be hundreds of questions to the system.
    func testAWindowThatIsDragged() async throws {
        let window = makeWindow()
        defer { window.shutdown() }
        var asked = 0, isSeen = false
        window.canSeeWindow = {
            asked += 1
            return isSeen
        }
        window.notices.notify([event("a", "A")])
        try await settle { window.notices.isKeeping }
        try await Task.sleep(for: .milliseconds(50))
        asked = 0
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            for _ in 0 ..< 200 { NotificationCenter.default.post(name: name, object: nil) }
        }
        XCTAssertEqual(asked, 0)
        isSeen = true
        try await settle { window.stageViewController.toastTitleForTesting != nil }
        XCTAssertEqual(window.stageViewController.toastTitleForTesting, "A", "the last one counts")
        XCTAssertLessThan(asked, 10)
    }

    /// Nothing of the toasts goes on in a window that is closed.
    func testTheWindowCloses() async throws {
        let window = makeWindow(), stage = window.stageViewController
        window.canSeeWindow = { true }
        stage.toastReadingTime = .milliseconds(50)
        window.notices.notify([event("a", "A"), event("b", "B")])
        XCTAssertEqual(stage.toastTitleForTesting, "A")
        var unseen: [String] = []
        stage.onToastsUnseen = { unseen += $0.map(\.title) }
        window.shutdown()
        window.canSeeWindow = { false }
        XCTAssertNil(stage.toastTitleForTesting)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(unseen, [])
        XCTAssertEqual(stage.takeUnseenToasts(), [])
    }

    /// Far off all screens, so that nobody sees these windows.
    func testWhatIsInFront() {
        func makePanel(_ x: CGFloat) -> NSPanel {
            let panel = NSPanel(contentRect: NSRect(x: x, y: -30000, width: 400, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces]
            panel.orderFrontRegardless()
            return panel
        }
        let main = makePanel(-30000), corner = makePanel(-29700), away = makePanel(-28000)
        defer { [main, corner, away].forEach { $0.orderOut(nil) } }
        XCTAssertEqual(main.frames(inFront: [nil, corner, away]), [corner.frame, away.frame])
        XCTAssertEqual(main.frames(inFront: [nil]), [])
        main.orderFrontRegardless()
        XCTAssertEqual(main.frames(inFront: [corner, away]), [], "they are behind")
        main.order(.below, relativeTo: corner.windowNumber)
        XCTAssertTrue(main.frames(inFront: [corner]) == [corner.frame])
        corner.orderOut(nil)
        XCTAssertEqual(main.frames(inFront: [corner]), [])
    }

    /// The area is in the top right corner of the window, where the toast is.
    func testWhereTheToastsAre() throws {
        let window = makeWindow(), stage = window.stageViewController
        defer { window.shutdown() }
        window.window?.layoutIfNeeded()
        let area = try XCTUnwrap(stage.toastArea)
        stage.showNotificationToast(event("a", "A long title that needs all of the room that there is for it, and then some"))
        window.window?.layoutIfNeeded()
        XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(try XCTUnwrap(stage.toastFrameForTesting)), "\(area) \(String(describing: stage.toastFrameForTesting))")
    }

    /// Every way to look at an agent, or to call it read, is the end of its notices.
    func testOpenedInAnyWay() async throws {
        let ways: [(String, (MainWindowController, AgentItem) -> Void)] = [
            ("shown from the sidebar", { $0.appState.onPreviewDebounced?($1) }),
            ("called read in the sidebar", { $0.markItemReadFromSidebar($1) }),
            ("the steps of a worker", { $0.openWorkerSteps($1) }),
        ]
        for (way, open) in ways {
            let window = makeWindow()
            defer { window.shutdown() }
            window.appState.axonClient = AxonControlClient(endpoint: .remote(baseURL: URL(string: "http://127.0.0.1:1")!, token: "", deviceID: ""))
            window.canSeeWindow = { true }
            var covered = [try XCTUnwrap(window.stageViewController.stageArea)]
            window.coveredAreas = { covered }
            window.notices.notify([event("h1:p1", "A")])
            try await settle { window.notices.isKeeping }
            XCTAssertTrue(window.notices.isKeeping, way)
            covered = []
            open(window, item("p1"))
            XCTAssertFalse(window.notices.isKeeping, way)
        }
    }

    /// At once, not with the next update.
    func testNoLongerMuted() {
        let window = makeWindow()
        defer { window.shutdown() }
        window.canSeeWindow = { false }
        window.toggleNotificationsMuted()
        update(window, .waiting)
        XCTAssertFalse(window.notificationManager.mayPresent(event("a", "A")))
        window.toggleNotificationsMuted()
        XCTAssertTrue(window.notificationManager.mayPresent(event("a", "A")))
    }

    func testTheScreens() async throws {
        let workspace = NotificationCenter(), distributed = NotificationCenter()
        var isLocked = false, isAsleep = false, changes = 0
        let screens = ScreenWatch(workspace: workspace, distributed: distributed, readsLocked: { isLocked }, readsAsleep: { isAsleep })
        screens.recheckDelay = .milliseconds(20)
        let observer = screens.observe { changes += 1 }
        XCTAssertTrue(screens.isOn)
        for (off, on) in [
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
        ] {
            workspace.post(name: off, object: nil)
            XCTAssertFalse(screens.isOn, off.rawValue)
            workspace.post(name: on, object: nil)
            XCTAssertTrue(screens.isOn, on.rawValue)
        }
        XCTAssertEqual(changes, 4)
        // The answer can change a moment after the system has said so.
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            changes = 0
            distributed.post(name: .init(name), object: nil)
            XCTAssertEqual(changes, 1)
            isLocked.toggle()
            try await settle { changes == 2 }
            XCTAssertEqual(changes, 2, name)
        }
        // Nobody said so.
        isLocked = true
        XCTAssertFalse(screens.isOn)
        (isLocked, isAsleep) = (false, true)
        XCTAssertFalse(screens.isOn)
        screens.stop(observer)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(changes, 2)
    }

    /// A screen saver can begin like a lock and end without a word. The same for sleep.
    func testAnEndThatNobodyAnnounces() async throws {
        let workspace = NotificationCenter(), distributed = NotificationCenter()
        let screens = ScreenWatch(workspace: workspace, distributed: distributed, readsLocked: { false }, readsAsleep: { false })
        distributed.post(name: .init("com.apple.screenIsLocked"), object: nil)
        XCTAssertFalse(screens.isLocked, "the system says that it is not")
        XCTAssertTrue(screens.isOn)
        screens.timeToSleep = .milliseconds(20)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertFalse(screens.isOn)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(screens.isOn)
    }
}
