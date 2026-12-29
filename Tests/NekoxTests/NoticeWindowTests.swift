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

    private func update(_ window: MainWindowController, _ state: AgentState, _ panes: [String] = ["p1", "p2"]) {
        let items = panes.map { pane in
            AgentItem(
                key: "h1:\(pane)", pane: PaneInfo(hostID: "h1", hostLabel: "h1", paneID: pane, session: pane, windowName: "win", cwd: "/tmp", backendKind: .native, windowID: "w-\(pane)"),
                provider: .claude, state: state, displayName: pane
            )
        }
        window.appState.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, error: "", items: items)], windows: [:])
    }

    private func event(_ key: String, _ title: String) -> NotificationEvent {
        NotificationEvent(itemKey: key, title: title, body: "b", reason: .unreadDone, paneID: key)
    }

    /// The report of the user: on the way back there were two.
    func testNothingInTheAppWhileItIsNotSeen() {
        let window = makeWindow()
        defer { window.shutdown() }
        XCTAssertNil(window.stageViewController.toastTitleForTesting)
        update(window, .waiting)
        XCTAssertNil(window.stageViewController.toastTitleForTesting)
    }

    /// The user has seen the alert that a note covers.
    func testAnAlertUnderANoteIsNotSentToTheSystem() {
        let window = makeWindow(), stage = window.stageViewController
        defer { window.shutdown() }
        var unseen: [String] = []
        stage.canUserSeeToasts = { true }
        stage.onQueuedToastsUnseen = { unseen += $0.map(\.title) }
        stage.queueNotificationToasts([event("a", "A"), event("b", "B")])
        stage.showNotificationToast(event("", "note"))
        stage.canUserSeeToasts = { false }
        stage.dismissToastForTesting()
        XCTAssertEqual(unseen, ["B"])
        XCTAssertNil(stage.toastTitleForTesting)
    }
}
