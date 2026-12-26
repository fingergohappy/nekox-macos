import AppKit
import SwiftUI
@testable import Nekox
import XCTest

@MainActor
final class SidebarClickTests: XCTestCase {
    private final class Log {
        var calls: [String] = []
    }

    private struct Fixture {
        let state: AppState
        let nav: SidebarNavigationModel
        let window: NSWindow
        let host: NSView
        let log: Log
    }

    private func items(_ count: Int, session: String, running: Int = 0, host: String = "local") -> [AgentItem] {
        (0..<count).map { index in
            let id = "%\(session)\(index)"
            return AgentItem(
                key: "\(host):\(id)",
                pane: PaneInfo(
                    hostID: host, hostLabel: host, local: host == "local", paneID: id, session: session,
                    windowIndex: index, windowName: "win", paneIndex: 0, fgCommand: "claude", cwd: "/tmp"
                ),
                provider: .claude,
                state: index < running ? .running : .idle,
                displayName: "\(session) \(index)"
            )
        }
    }

    private func makeSidebar(_ items: [AgentItem], height: CGFloat = 480) -> Fixture {
        let hosts = [HostConfig(id: "local", label: "mini", local: true), HostConfig(id: "linux", label: "linux", ssh: "linux")]
        let state = AppState(config: NekoxConfig(hosts: hosts, showBareShells: true), hiddenStore: HiddenStore(fileURL: nil))
        state.snapshots = hosts.map { host in
            HostSnapshot(host: host, online: true, error: "", items: items.filter { $0.pane.hostID == host.id })
        }
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)
        let log = Log()
        let view = SidebarView(
            appState: state,
            navModel: nav,
            chromeState: SidebarChromeState(palette: ThemePresets.crispLight, focusZone: .sidebar, sidebarWidth: 300),
            onSelectRow: { log.calls.append("select \($0)"); nav.selectRow(id: $0, clicked: true) },
            onCommitItem: { log.calls.append("commit \($1)") },
            onToggleHost: {
                log.calls.append("host \($0)")
                _ = try? state.toggleHostCollapsed(hostID: $0, persist: false)
                nav.sync(with: state.projection)
            },
            onToggleSession: {
                log.calls.append("session \($0)")
                _ = try? state.toggleSessionCollapsed(hostSession: $0, persist: false)
                nav.sync(with: state.projection)
            },
            onFocusSidebar: {},
            onFilterChange: { _ in },
            onToggleBareShells: {},
            onCycleHostFilter: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: height), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        // The tests do not bring the app to the front, so the click that would do that has to count.
        let root = if #available(macOS 15.0, *) { AnyView(view.allowsWindowActivationEvents(true)) } else { AnyView(view) }
        let hostView = NSHostingView(rootView: root)
        hostView.sizingOptions = []
        hostView.safeAreaRegions = []
        window.contentView = hostView
        window.orderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        pump(hostView)
        return Fixture(state: state, nav: nav, window: window, host: hostView, log: log)
    }

    private func pump(_ view: NSView, _ ticks: Int = 8) {
        for _ in 0..<ticks {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// The one with the workspaces is the lower one.
    private func list(in view: NSView) throws -> NSScrollView {
        try XCTUnwrap(scrollViews(in: view).min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY })
    }

    /// `y` is from the top of what is in sight.
    private func click(_ y: CGFloat, in scrollView: NSScrollView, count: Int) throws {
        let frame = scrollView.convert(scrollView.bounds, to: nil)
        let window = try XCTUnwrap(scrollView.window)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: frame.minX + 90, y: frame.maxY - y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
            )), atStart: false)
            // From the queue, as this is what makes it the current event.
            let event = NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: type), until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
            NSApp.sendEvent(try XCTUnwrap(event))
        }
    }

    /// Returns how long it took until something came of it. `count` is the one of the system, 2 for the second click of a double click.
    @discardableResult
    private func click(_ y: CGFloat, in scrollView: NSScrollView, of sidebar: Fixture, count: Int = 1, calls: Int = 1) throws -> TimeInterval {
        let before = sidebar.log.calls.count
        let start = Date()
        try click(y, in: scrollView, count: count)
        while sidebar.log.calls.count < before + calls, Date().timeIntervalSince(start) < 1 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return Date().timeIntervalSince(start)
    }

    private func scroll(_ scrollView: NSScrollView, to y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        pump(scrollView)
    }

    func testFirstClickSelectsAtOnceAndSecondOneOpens() throws {
        let sidebar = makeSidebar(items(3, session: "a"))
        let list = try list(in: sidebar.host)
        let row: CGFloat = 2 + 6 + 31 + 3 + 3.5 + 1 + 24 + 2 + 16
        let elapsed = try click(row, in: list, of: sidebar)
        XCTAssertEqual(sidebar.log.calls, ["select item:local:%a0"])
        XCTAssertLessThan(elapsed, NSEvent.doubleClickInterval / 2, "it did not wait for a second click")
        // At once, before the row is drawn as the selected one.
        try click(row, in: list, of: sidebar, count: 2)
        XCTAssertEqual(sidebar.log.calls, ["select item:local:%a0", "commit item:local:%a0"])

        // The list moved, and the second click hit another row.
        try click(row + 33, in: list, of: sidebar, count: 2)
        XCTAssertEqual(sidebar.log.calls.last, "select item:local:%a1")
        // Clicked again later.
        try click(row + 33, in: list, of: sidebar)
        XCTAssertEqual(sidebar.log.calls.suffix(2), ["select item:local:%a1", "select item:local:%a1"])
    }

    func testClickDoesNotMoveTheListBelowThePointer() throws {
        let sidebar = makeSidebar(items(40, session: "a"))
        let list = try list(in: sidebar.host)
        scroll(list, to: 300)
        // The lowest row, partly out of sight. The cursor keys would scroll to it.
        let y = list.bounds.height - 6
        try click(y, in: list, of: sidebar)
        pump(sidebar.host, 4)
        XCTAssertEqual(list.documentVisibleRect.minY, 300, accuracy: 0.5)
        let clicked = try XCTUnwrap(sidebar.nav.selectedRowID)
        XCTAssertEqual(sidebar.log.calls, ["select \(clicked)"])
        try click(y, in: list, of: sidebar, count: 2)
        XCTAssertEqual(sidebar.log.calls.last, "commit \(clicked)")
        sidebar.nav.moveDown()
        pump(sidebar.host)
        XCTAssertGreaterThan(list.documentVisibleRect.minY, 310)
    }

    func testHeadersStayAtTheTopAndFoldThere() throws {
        let sidebar = makeSidebar(items(30, session: "a") + items(30, session: "b") + items(30, session: "c", host: "linux"))
        let list = try list(in: sidebar.host)
        let hostY = StickyHeaderMetrics.hostInset + 12
        let sessionY = StickyHeaderMetrics.sessionInset + 12
        /// Folds and unfolds. The rows go, and the header is still where it was clicked.
        func toggleTwice(_ y: CGFloat, _ calls: [String], _ message: String) throws {
            for _ in 0..<2 {
                try click(y, in: list, of: sidebar, calls: 2)
                XCTAssertEqual(sidebar.log.calls.suffix(2), calls[...], message)
                pump(sidebar.host, 15)
            }
        }
        scroll(list, to: 400)
        try toggleTwice(sessionY, ["select session:local:a", "session local:a"], "first session")
        scroll(list, to: 1500)
        try toggleTwice(sessionY, ["select session:local:b", "session local:b"], "it took the place of the first one")
        scroll(list, to: 1500)
        try toggleTwice(hostY, ["select host:local", "host local"], "first host")
        scroll(list, to: 2600)
        try click(hostY, in: list, of: sidebar, calls: 2)
        XCTAssertEqual(sidebar.log.calls.last, "host linux", "it took the place of the first one")
        pump(sidebar.host, 15)

        // Between the two headers is a gap. No row can be hit through it.
        scroll(list, to: 400)
        let count = sidebar.log.calls.count
        try click(StickyHeaderMetrics.sessionInset - 1.5, in: list, count: 1)
        pump(sidebar.host)
        XCTAssertEqual(sidebar.log.calls.count, count)
    }

    func testFoldingFarAwayDoesNotMoveTheList() throws {
        let sidebar = makeSidebar(items(5, session: "a") + items(60, session: "b"))
        let list = try list(in: sidebar.host)
        scroll(list, to: 900)
        try click(200, in: list, of: sidebar)
        _ = try sidebar.state.toggleSessionCollapsed(hostSession: "local:a", persist: false)
        sidebar.nav.sync(with: sidebar.state.projection)
        pump(sidebar.host, 20)
        XCTAssertGreaterThan(list.documentVisibleRect.minY, 600)
    }

    func testClickHoldsTheListOnlyOnce() {
        let sidebar = makeSidebar(items(3, session: "a"))
        let row = "item:local:%a1"
        sidebar.nav.selectRow(id: row, clicked: true)
        XCTAssertTrue(sidebar.nav.takeClick(on: row))
        XCTAssertFalse(sidebar.nav.takeClick(on: row))
        // Selected already: the list does not move, so nothing may be left behind.
        sidebar.nav.selectRow(id: row, clicked: true)
        XCTAssertFalse(sidebar.nav.takeClick(on: row))
        // The cursor went on before the row was drawn.
        sidebar.nav.selectRow(id: "item:local:%a2", clicked: true)
        sidebar.nav.moveUp()
        sidebar.nav.moveDown()
        XCTAssertFalse(sidebar.nav.takeClick(on: "item:local:%a2"))
    }

    func testCursorKeysDoNotStopBelowTheHeaders() throws {
        let sidebar = makeSidebar(items(40, session: "a"))
        let list = try list(in: sidebar.host)
        sidebar.nav.jumpBottom()
        pump(sidebar.host)
        for _ in 0..<20 {
            sidebar.nav.moveUp()
            pump(sidebar.host, 2)
        }
        let selected = try XCTUnwrap(sidebar.nav.selectedRowID)
        // The first row that no header covers.
        try click(StickyHeaderMetrics.coveredHeight + 10, in: list, of: sidebar)
        let rows = sidebar.nav.rows.map(\.id)
        let first = try XCTUnwrap(rows.firstIndex(of: try XCTUnwrap(sidebar.nav.selectedRowID)))
        let index = try XCTUnwrap(rows.firstIndex(of: selected))
        XCTAssertLessThanOrEqual(first, index)
        XCTAssertGreaterThan(first, index - 3, "it scrolled no further than it had to")
    }

    func testActiveSectionStaysAndLeavesRoomForTheWorkspaces() throws {
        let few = makeSidebar(items(30, session: "a", running: 2))
        let list = try list(in: few.host)
        let fixed = try XCTUnwrap(scrollViews(in: few.host).first { $0 !== list })
        let height = try XCTUnwrap(fixed.documentView).frame.height
        XCTAssertEqual(fixed.frame.height, height, accuracy: 1, "as high as its rows")
        XCTAssertGreaterThan(height, 80)
        scroll(list, to: 500)
        XCTAssertEqual(fixed.documentVisibleRect.minY, 0)
        try click(45, in: fixed, of: few)
        XCTAssertEqual(few.log.calls, ["select active:local:%a0"])

        let many = makeSidebar(items(30, session: "a", running: 30))
        XCTAssertGreaterThan(try self.list(in: many.host).frame.height, 120)

        let none = makeSidebar(items(30, session: "a"))
        XCTAssertGreaterThan(try self.list(in: none.host).frame.height, 270)

        // The same sidebar follows what comes and goes.
        func fixedHeight(running: Int) throws -> CGFloat {
            few.state.snapshots[0].items = items(30, session: "a", running: running)
            few.nav.sync(with: few.state.projection)
            pump(few.host)
            return fixed.frame.height
        }
        XCTAssertGreaterThan(try fixedHeight(running: 3), height + 20)
        XCTAssertEqual(try fixedHeight(running: 2), height, accuracy: 1)
        XCTAssertEqual(try fixedHeight(running: 0), 0, accuracy: 0.5)
    }

    func testStickyOffset() {
        func offset(_ top: CGFloat, room: CGFloat = 100) -> CGFloat { StickyHeaderMetrics.offset(top: top, inset: 4, room: room) }
        XCTAssertEqual(offset(50), 0, "still below the top")
        XCTAssertEqual(offset(4), 0)
        XCTAssertEqual(offset(-30), 34)
        XCTAssertEqual(offset(-300), 100, "pushed out by the end of its group")
        XCTAssertEqual(offset(-30, room: -2), 0)
    }
}
