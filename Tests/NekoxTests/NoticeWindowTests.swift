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
        var isCovered = true
        window.canSeeWindow = { true }
        window.isToastAreaCovered = { isCovered }
        update(window, .waiting)
        XCTAssertNil(stage.toastTitleForTesting)
        try await settle { window.notices.isKeeping }
        XCTAssertTrue(window.notices.isKeeping)
        isCovered = false
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: nil)
        XCTAssertNotNil(stage.toastTitleForTesting)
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
        let right = NSRect(x: -29700, y: -29800, width: 80, height: 50), left = right.offsetBy(dx: -250, dy: 0)
        XCTAssertTrue(main.isCovered(in: right, by: [nil, corner]))
        XCTAssertFalse(main.isCovered(in: left, by: [corner]), "it covers another part")
        XCTAssertFalse(main.isCovered(in: right, by: [nil, away]))
        main.orderFrontRegardless()
        XCTAssertFalse(main.isCovered(in: right, by: [corner]), "it is behind")
        main.order(.below, relativeTo: corner.windowNumber)
        XCTAssertTrue(main.isCovered(in: right, by: [corner]))
        corner.orderOut(nil)
        XCTAssertFalse(main.isCovered(in: right, by: [corner]))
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
            window.isToastAreaCovered = { true }
            window.notices.notify([event("h1:p1", "A")])
            try await settle { window.notices.isKeeping }
            XCTAssertTrue(window.notices.isKeeping, way)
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

    func testTheScreens() {
        let workspace = NotificationCenter(), distributed = NotificationCenter()
        var isLocked = false, isAsleep = false, changes = 0
        let screens = ScreenWatch(workspace: workspace, distributed: distributed, readsLocked: { isLocked }, readsAsleep: { isAsleep })
        let observer = screens.observe { changes += 1 }
        XCTAssertTrue(screens.isOn)
        for (center, off, on) in [
            (distributed, Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked")),
            (workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
        ] {
            center.post(name: off, object: nil)
            XCTAssertFalse(screens.isOn, off.rawValue)
            center.post(name: on, object: nil)
            XCTAssertTrue(screens.isOn, on.rawValue)
        }
        XCTAssertEqual(changes, 6)
        // Nobody said so.
        isLocked = true
        XCTAssertFalse(screens.isOn)
        (isLocked, isAsleep) = (false, true)
        XCTAssertFalse(screens.isOn)
        screens.stop(observer)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(changes, 6)
    }
}
