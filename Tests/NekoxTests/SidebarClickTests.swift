import AppKit
import ApplicationServices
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
        let chrome: SidebarChromeState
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
        let chrome = SidebarChromeState(palette: ThemePresets.crispLight, focusZone: .sidebar, sidebarWidth: 300)
        let view = SidebarView(
            appState: state,
            navModel: nav,
            chromeState: chrome,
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
        return Fixture(state: state, nav: nav, window: window, host: hostView, log: log, chrome: chrome)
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

    /// Everything below the tabs scrolls together.
    private func list(in view: NSView) throws -> NSScrollView {
        let all = scrollViews(in: view)
        XCTAssertEqual(all.count, 1)
        return try XCTUnwrap(all.first)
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

    func testOnlyTheSessionStaysAtTheTopAndFoldsThere() throws {
        let sidebar = makeSidebar(items(30, session: "a") + items(30, session: "b") + items(30, session: "c", host: "linux"))
        let list = try list(in: sidebar.host)
        /// Folds and unfolds. The rows go, and the header is still where it was clicked.
        func toggleTwice(_ session: String, _ message: String) throws {
            for _ in 0..<2 {
                try click(12, in: list, of: sidebar, calls: 2)
                XCTAssertEqual(sidebar.log.calls.suffix(2), ["select session:\(session)", "session \(session)"], message)
                pump(sidebar.host, 15)
            }
        }
        scroll(list, to: 400)
        try toggleTwice("local:a", "first session")
        scroll(list, to: 1500)
        try toggleTwice("local:b", "it took the place of the first one")
        // Below the last one is nothing that could keep it at the top: the list ends there, and it goes down with it.
        scroll(list, to: 2600)
        try click(12, in: list, of: sidebar, calls: 2)
        XCTAssertEqual(sidebar.log.calls.suffix(2), ["select session:linux:c", "session linux:c"], "of another host")
        pump(sidebar.host, 15)
        let end = try XCTUnwrap(list.documentView).frame.height
        XCTAssertEqual(list.documentVisibleRect.maxY, end, accuracy: 1, "no gap below the end")
        try click(end - 10 - 6 - 12 - list.documentVisibleRect.minY, in: list, of: sidebar, calls: 2)
        XCTAssertEqual(sidebar.log.calls.suffix(2), ["select session:linux:c", "session linux:c"], "still in sight")

        // Nothing else covers the rows below it.
        scroll(list, to: 400)
        try click(StickyHeaderMetrics.coveredHeight + 6, in: list, of: sidebar)
        XCTAssertTrue(try XCTUnwrap(sidebar.nav.selectedRowID).hasPrefix("item:local:%a"))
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

    private func drop(in sidebar: Fixture) throws -> SelectionDropView {
        let drop = try XCTUnwrap(sidebar.nav.selectionDrop)
        drop.movesUnseen = true
        return drop
    }

    /// No row draws the highlight as long as it is on its way.
    private func isAwaited(_ sidebar: Fixture) -> Bool {
        sidebar.nav.selectedRowID.map { !sidebar.nav.selection(of: $0).isSelected } ?? false
    }

    func testTheHighlightMovesAndTheRowGetsItWhenItIsThere() throws {
        let sidebar = makeSidebar(items(30, session: "a"))
        let drop = try drop(in: sidebar)
        sidebar.nav.selectRow(id: "item:local:%a1")
        pump(sidebar.host, 60)
        XCTAssertNil(drop.motion)
        XCTAssertTrue(sidebar.nav.selection(of: "item:local:%a1").isSettled)

        sidebar.nav.moveDown()
        XCTAssertFalse(sidebar.nav.selection(of: "item:local:%a1").isSelected)
        XCTAssertTrue(isAwaited(sidebar))
        // At once, before anything is drawn.
        XCTAssertEqual(drop.motion?.goal, sidebar.nav.places["item:local:%a2"])
        pump(sidebar.host, 1)
        // On to the next one before it is there. The row between them never gets it.
        nonisolated(unsafe) var isDrawnAgain = false
        withObservationTracking { _ = sidebar.nav.selection(of: "item:local:%a2").isSelected } onChange: { isDrawnAgain = true }
        sidebar.nav.moveDown()
        XCTAssertTrue(isAwaited(sidebar))
        XCTAssertEqual(drop.motion?.goal, sidebar.nav.places["item:local:%a3"])
        pump(sidebar.host, 30)
        XCTAssertNil(drop.motion)
        XCTAssertFalse(drop.isDrawn)
        XCTAssertTrue(sidebar.nav.selection(of: "item:local:%a3").isSettled)
        XCTAssertFalse(isDrawnAgain)
    }

    func testTheHighlightTurnsBackAtOnce() throws {
        let sidebar = makeSidebar(items(30, session: "a"))
        let drop = try drop(in: sidebar)
        sidebar.nav.selectRow(id: "item:local:%a1")
        pump(sidebar.host, 60)
        sidebar.nav.moveDown()
        sidebar.nav.moveUp()
        XCTAssertEqual(drop.motion?.goal, sidebar.nav.places["item:local:%a1"])
        pump(sidebar.host, 30)
        XCTAssertNil(drop.motion)
        XCTAssertTrue(sidebar.nav.selection(of: "item:local:%a1").isSettled)
    }

    /// The rows keep their places, whichever is selected.
    func testNoRowMovesForTheSelection() throws {
        let sidebar = makeSidebar(items(30, session: "a") + items(5, session: "b"))
        pump(sidebar.host, 10)
        let places = sidebar.nav.places
        XCTAssertEqual(Set(places.keys), Set(sidebar.nav.rows.map(\.id)))
        for _ in 0 ..< 6 {
            sidebar.nav.moveDown()
            pump(sidebar.host, 12)
        }
        XCTAssertEqual(sidebar.nav.places, places)
    }

    func testAHeaderThatIsPushedOutCoversNothing() throws {
        let sidebar = makeSidebar(items(30, session: "a") + items(30, session: "c", host: "linux"))
        let list = try list(in: sidebar.host)
        scroll(list, to: 300)
        XCTAssertEqual(sidebar.nav.headerCover, ["session:local:a": 26])
        // The host row is at the top now, and the session above it is gone.
        sidebar.nav.selectRow(id: "host:linux")
        pump(sidebar.host)
        let drop = try XCTUnwrap(sidebar.nav.selectionDrop), host = try XCTUnwrap(sidebar.nav.places["host:linux"])
        scroll(list, to: try XCTUnwrap(list.documentView).convert(host, from: drop).minY)
        XCTAssertEqual(sidebar.nav.headerCover, [:])
    }

    func testTheHighlightDoesNotMoveWhenTheListChanges() throws {
        let sidebar = makeSidebar(items(30, session: "a", running: 2) + items(30, session: "b"))
        let drop = try drop(in: sidebar)
        func start() {
            sidebar.nav.selectRow(id: "item:local:%a3")
            pump(sidebar.host, 60)
            sidebar.nav.moveDown()
            pump(sidebar.host, 1)
            XCTAssertNotNil(drop.motion)
        }
        func assertGone(_ message: String) {
            XCTAssertNil(drop.motion, message)
            XCTAssertFalse(isAwaited(sidebar), message)
        }
        start()
        _ = sidebar.nav.applyFilter(.working, appState: sidebar.state)
        assertGone("another tab")
        _ = sidebar.nav.applyFilter(.all, appState: sidebar.state)
        pump(sidebar.host)
        start()
        _ = try sidebar.state.toggleSessionCollapsed(hostSession: "local:a", persist: false)
        sidebar.nav.sync(with: sidebar.state.projection)
        assertGone("folded")
        _ = try sidebar.state.toggleSessionCollapsed(hostSession: "local:a", persist: false)
        sidebar.nav.sync(with: sidebar.state.projection)
        pump(sidebar.host)
        start()
        // Too far to see both ends.
        sidebar.nav.jumpBottom()
        pump(sidebar.host, 3)
        assertGone("out of sight")
        // Only a header that stays at the top is in sight, not the place where it belongs.
        let list = try list(in: sidebar.host)
        scroll(list, to: 500)
        try click(120, in: list, of: sidebar)
        pump(sidebar.host, 60)
        sidebar.nav.selectRow(id: "session:local:a", clicked: true)
        pump(sidebar.host, 3)
        assertGone("header at the top")
    }

    func testNothingOfTheHighlightStaysWhenTheListChanges() throws {
        let sidebar = makeSidebar(items(30, session: "a") + items(30, session: "b"))
        let drop = try drop(in: sidebar)
        func fold() throws {
            _ = try sidebar.state.toggleSessionCollapsed(hostSession: "local:b", persist: false)
            sidebar.nav.sync(with: sidebar.state.projection)
        }
        func start() {
            sidebar.nav.selectRow(id: "item:local:%a1")
            pump(sidebar.host, 60)
            for _ in 0..<5 { sidebar.nav.moveDown() }
        }
        start()
        XCTAssertNotNil(drop.motion)
        try fold()
        XCTAssertFalse(drop.isDrawn, "on its way")
        start()
        for _ in 0 ..< 200 where drop.motion != nil { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        XCTAssertNil(drop.motion)
        XCTAssertTrue(drop.isDrawn, "fades")
        try fold()
        XCTAssertFalse(drop.isDrawn, "there already")
    }

    func testTheHighlightFollowsTheWidthAndTheFocus() throws {
        let sidebar = makeSidebar(items(30, session: "a"))
        let drop = try drop(in: sidebar)
        func start() {
            sidebar.nav.selectRow(id: "item:local:%a1")
            pump(sidebar.host, 60)
            for _ in 0..<5 { sidebar.nav.moveDown() }
            pump(sidebar.host, 2)
        }
        start()
        let before = try XCTUnwrap(drop.motion).goal
        sidebar.window.setContentSize(NSSize(width: 380, height: 480))
        pump(sidebar.host, 1)
        let after = try XCTUnwrap(drop.motion).goal
        XCTAssertGreaterThan(after.width, before.width + 40)
        XCTAssertEqual(after, sidebar.nav.places["item:local:%a6"])
        XCTAssertEqual(drop.bar.bounds.width, after.width)

        start()
        XCTAssertNotNil(drop.motion)
        sidebar.chrome.focusZone = .terminal
        pump(sidebar.host, 2)
        XCTAssertNil(drop.motion)
        XCTAssertFalse(drop.isDrawn)
        XCTAssertFalse(isAwaited(sidebar))
        // The row draws it from the start there.
        sidebar.nav.moveDown()
        XCTAssertFalse(isAwaited(sidebar))
        XCTAssertFalse(drop.isDrawn)
    }

    func testClickHoldsTheListOnlyOnce() {
        let sidebar = makeSidebar(items(3, session: "a"))
        // The highlight would go there without a word from the row.
        sidebar.nav.selectionDrop = nil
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

    /// The rows are somewhere else once those above them are gone, but nobody drew them there yet.
    func testAKeyRightAfterAChangeGoesByTheNewPlaces() throws {
        var all = items(60, session: "a")
        for index in all.indices { all[index].state = index < 30 ? .waiting : .idle }
        let sidebar = makeSidebar(all)
        sidebar.state.groupingMode = .byStatus
        sidebar.nav.sync(with: sidebar.state.projection)
        let list = try list(in: sidebar.host)
        let drop = try drop(in: sidebar)
        sidebar.nav.selectRow(id: "sitem:local:%a31")
        pump(sidebar.host, 60)
        for index in 5 ..< 30 { sidebar.state.hiddenStore.togglePane("local:%a\(index)") }
        sidebar.nav.sync(with: sidebar.state.projection)
        sidebar.nav.moveUp()
        XCTAssertEqual(sidebar.nav.selectedRowID, "sitem:local:%a30")
        XCTAssertNil(drop.motion, "it does not know where to")
        pump(sidebar.host, 20)
        XCTAssertTrue(sidebar.nav.selection(of: "sitem:local:%a30").isSelected)
        let row = try XCTUnwrap(sidebar.nav.places["sitem:local:%a30"]), above = try XCTUnwrap(sidebar.nav.places["sitem:local:%a4"])
        XCTAssertLessThan(row.minY, 400)
        XCTAssertLessThanOrEqual(list.documentVisibleRect.minY, above.maxY + 12, "with its title")
        XCTAssertGreaterThanOrEqual(list.documentVisibleRect.maxY, row.maxY)
        sidebar.nav.moveDown()
        XCTAssertNotNil(drop.motion, "now it does")
    }

    /// A list that is drawn only when the test says so: every row has 40 points.
    private func undrawnList(_ count: Int) throws -> (nav: SidebarNavigationModel, list: NSScrollView, show: (Int) -> Void, draw: (Range<Int>) -> Void) {
        final class Document: NSView { override var isFlipped: Bool { true } }
        let all = items(count, session: "a")
        let host = HostConfig(id: "local", label: "mini", local: true)
        let state = AppState(config: NekoxConfig(hosts: [host], showBareShells: true), hiddenStore: HiddenStore(fileURL: nil))
        state.groupingMode = .byStatus
        let nav = SidebarNavigationModel()
        let list = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 300, height: 40 * count))
        let drop = SelectionDropView(frame: document.bounds)
        document.addSubview(drop)
        list.documentView = document
        nav.selectionDrop = drop
        addTeardownBlock { @MainActor in withExtendedLifetime((list, state)) {} }
        return (nav, list, { shown in
            state.snapshots = [HostSnapshot(host: host, online: true, items: Array(all.prefix(shown)))]
            nav.sync(with: state.projection)
        }, { range in
            for (index, row) in nav.rows.enumerated() where range.contains(index) {
                nav.place(row.id, at: CGRect(x: 0, y: 40 * index, width: 300, height: 40))
            }
        })
    }

    private func run(for seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testTheListGoesToARowOnlyByItsNewPlace() throws {
        let (nav, list, show, draw) = try undrawnList(30)
        show(20)
        draw(0 ..< 20)
        let id = nav.rows[15].id
        show(19)
        nav.selectRow(id: id)
        nav.show(id, scrolls: true)
        run(for: 0.03)
        if nav.placesAreOld { XCTAssertEqual(list.documentVisibleRect.minY, 0, "its place is the one from before") }
        // Another row tells that they are new. This one stayed where it was, and nobody tells that.
        draw(3 ..< 4)
        run(for: 0.03)
        XCTAssertGreaterThan(list.documentVisibleRect.minY, 400)

        // Nor any other row.
        let first = nav.rows[0].id
        show(18)
        nav.selectRow(id: first)
        nav.show(first, scrolls: true)
        run(for: 0.3)
        XCTAssertEqual(list.documentVisibleRect.minY, 0)
    }

    func testAnEarlierChangeDoesNotMakeThePlacesNew() throws {
        let (nav, _, show, draw) = try undrawnList(30)
        // The machine can be too slow for it.
        for attempt in 0 ..< 20 {
            show(20)
            draw(0 ..< 20)
            XCTAssertFalse(nav.placesAreOld)
            show(19)
            let start = CACurrentMediaTime()
            run(for: 0.07)
            show(18)
            let second = CACurrentMediaTime()
            while CACurrentMediaTime() < start + 0.12 { run(for: 0.005) }
            let areOld = nav.placesAreOld
            guard second < start + 0.09, CACurrentMediaTime() < second + 0.09 else { continue }
            XCTAssertTrue(areOld, "attempt \(attempt)")
            run(for: 0.3)
            XCTAssertFalse(nav.placesAreOld)
            return
        }
        throw XCTSkip("Nothing came in time.")
    }

    /// The first row of a section brings the title above it, and the first one of the list everything.
    func testCursorKeysShowTheTitleOfASection() throws {
        var all = items(44, session: "a")
        for index in all.indices {
            all[index].state = index < 22 ? .waiting : .idle
            all[index].unreadDone = index >= 22
        }
        let sidebar = makeSidebar(all)
        let list = try list(in: sidebar.host)
        for key in ["local:%a3", "local:%a5"] { _ = try sidebar.state.togglePinned(key: key, persist: false) }
        let drop = try XCTUnwrap(sidebar.nav.selectionDrop)
        /// The first rows of the sections, from below.
        func check(_ name: String, _ sections: [String]) {
            sidebar.nav.sync(with: sidebar.state.projection)
            pump(sidebar.host)
            for moves in [false, true] {
                drop.movesUnseen = moves
                sidebar.nav.jumpBottom()
                pump(sidebar.host)
                XCTAssertGreaterThan(list.documentVisibleRect.minY, 500, name)
                var seen: [String] = []
                while let index = sidebar.nav.selectedIndex, index > 0 {
                    let before = list.documentVisibleRect.minY
                    sidebar.nav.moveUp()
                    let atOnce = list.documentVisibleRect.minY
                    pump(sidebar.host, 2)
                    let top = list.documentVisibleRect.minY
                    let id = sidebar.nav.rows[index - 1].id
                    if moves { XCTAssertEqual(top, atOnce, accuracy: 0.5, "\(name): it scrolls once for \(id)") }
                    XCTAssertLessThanOrEqual(top, before + 0.5, name)
                    guard sections.contains(id) else { continue }
                    seen.append(id)
                    guard index > 1, let above = sidebar.nav.places[sidebar.nav.rows[index - 2].id] else { continue }
                    // The letters of the title begin a little below the last row of the section above.
                    XCTAssertLessThanOrEqual(top, above.maxY + 12, "\(name): \(id)")
                }
                XCTAssertEqual(seen, sections, name)
                XCTAssertEqual(list.documentVisibleRect.minY, 0, accuracy: 0.5, name)
            }
        }
        check("pinned", ["pin:local:%a3"])
        sidebar.state.groupingMode = .byStatus
        check("by state", ["sitem:local:%a22", "sitem:local:%a0", "pin:local:%a3"])
        sidebar.state.groupingMode = .byHost
        sidebar.state.filter = .todo
        check("to do", ["active:local:%a22", "active:local:%a0"])
    }

    func testTabsWithoutTheTree() throws {
        let sidebar = makeSidebar(items(30, session: "a", running: 2))
        let list = try list(in: sidebar.host)
        sidebar.state.snapshots[0].items[1].unreadDone = true
        // No heading above a single group.
        _ = sidebar.nav.applyFilter(.working, appState: sidebar.state)
        pump(sidebar.host)
        XCTAssertEqual(sidebar.nav.rows.map(\.id), ["active:local:%a0", "active:local:%a1"])
        try click(20, in: list, of: sidebar)
        XCTAssertEqual(sidebar.log.calls, ["select active:local:%a0"])
        _ = sidebar.nav.applyFilter(.todo, appState: sidebar.state)
        pump(sidebar.host)
        XCTAssertEqual(sidebar.nav.rows.map(\.id), ["active:local:%a1"])
        try click(45, in: list, of: sidebar)
        XCTAssertEqual(sidebar.log.calls.last, "select active:local:%a1")
    }

    /// What VoiceOver reads in the window. The test asks about itself only.
    private func labels(in window: NSWindow) -> [String] {
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
        }
        func all(_ element: AXUIElement, _ depth: Int) -> [String] {
            guard depth < 40 else { return [] }
            return [value(element, "AXDescription") as? String].compactMap(\.self)
                + (value(element, "AXChildren") as? [AXUIElement] ?? []).flatMap { all($0, depth + 1) }
        }
        return (value(app, "AXWindows") as? [AXUIElement] ?? []).filter { value($0, "AXTitle") as? String == window.title }.flatMap { all($0, 0) }
    }

    func testAFailedAgentSaysSo() throws {
        try XCTSkipIf(DesktopMac().isLocked, "While the screen is locked, no app gives out its controls.")
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        L10n.shared.language = .zhHans
        let sidebar = makeSidebar(items(1, session: "a"))
        sidebar.window.title = "a failed agent of the test"
        for state in ["failed", "running", "failed"] {
            sidebar.state.applyAxonWorkers([AxonWorker(workerKey: "local:w-1", state: state, parentPaneKey: "local:%a0")])
            sidebar.nav.sync(with: sidebar.state.projection)
            pump(sidebar.host)
            let labels = labels(in: sidebar.window)
            XCTAssertEqual(labels.contains("Claude，失败"), state == "failed", state)
            XCTAssertEqual(labels.contains("Claude，工作中"), state == "running", state)
        }
    }

    func testTheNumbersAboveAndBelowTheListAgree() throws {
        try XCTSkipIf(DesktopMac().isLocked, "While the screen is locked, no app gives out its controls.")
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        L10n.shared.language = .zhHans
        var all = items(7, session: "a", running: 6)
        all[1].parentPaneKey = all[0].key // works for another one
        all[2].provider = .shell
        let sidebar = makeSidebar(all + items(1, session: "b", running: 1, host: "linux"))
        sidebar.window.title = "sidebar of the test"
        let state = sidebar.state
        _ = try state.hidePane(key: all[3].key, persist: false)
        state.applyAxonWorkers([
            AxonWorker(workerKey: "local:w-1", state: "running", parentPaneKey: all[0].key),
            AxonWorker(workerKey: "local:w-2", state: "idle_cold", parentPaneKey: all[0].key),
        ])
        func check(_ working: Int, _ hosts: String, line: UInt = #line) {
            sidebar.nav.sync(with: state.projection)
            pump(sidebar.host)
            XCTAssertEqual(state.tabItems.working.count, working, line: line)
            let found = labels(in: sidebar.window)
            for label in [working > 0 ? "工作中 \(working)" : "工作中", "\(working) 个工作中", hosts] {
                XCTAssertTrue(found.contains(label), "\(label) is not in \(found)", line: line)
            }
        }
        check(5, "2 台主机在线")
        state.snapshots[1].online = false
        check(5, "1/2 台主机在线，掉线：linux")
        // Nobody wants to hear about a host that is hidden.
        _ = try state.hideHost(hostID: "linux", persist: false)
        check(4, "1 台主机在线")
        state.snapshots[0].items = []
        check(0, "1 台主机在线")

        L10n.shared.language = .en
        XCTAssertEqual(SidebarFooter.hostLabel(count: 1, offline: []), "1 host online")
        XCTAssertEqual(SidebarFooter.hostLabel(count: 3, offline: ["mbp", "fedora"]), "1 of 3 hosts online, offline: mbp, fedora")
    }

    func testTheTabsFitIntoTheNarrowestSidebar() {
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        let room = MainWindowController.minSidebarWidth - 20
        for (language, filter) in [AppLanguage.zhHans, .en].flatMap({ language in [SidebarFilter.all, .todo, .working].map { (language, $0) } }) {
            L10n.shared.language = language
            func width(_ count: Int, in room: CGFloat) -> CGFloat {
                NSHostingController(rootView: SidebarTabBar(
                    palette: ThemePresets.crispLight, filter: filter, totalCount: count, todoCount: count, workingCount: count,
                    isWaiting: true, onFilterChange: { _ in }
                )).sizeThatFits(in: NSSize(width: room, height: 26)).width
            }
            // What it needs. It takes no less than that.
            XCTAssertLessThanOrEqual(width(888, in: 1), room, "\(language) \(filter)")
            XCTAssertGreaterThan(width(888, in: 1), width(8, in: 1) + 20, "the numbers are there")
            XCTAssertEqual(width(888, in: 300), 300, accuracy: 0.5)
        }
    }

    func testToDoGroups() {
        func row(_ id: String, _ state: AgentState) -> ProjectedItem {
            var item = items(1, session: id)[0]
            item.state = state
            item.unreadDone = true
            return ProjectedItem(item: item, isUnread: true)
        }
        // The last one went on working.
        let groups = SidebarList.todoGroups([row("a", .waiting), row("b", .idle), row("c", .done), row("d", .running)])
        XCTAssertEqual(groups.map(\.state), [.waiting, .done])
        XCTAssertEqual(groups.map { $0.items.map(\.item.pane.session) }, [["a"], ["b", "c", "d"]])
        XCTAssertTrue(SidebarList.todoGroups([]).isEmpty)
    }

    func testStickyOffset() {
        XCTAssertEqual(StickyHeaderMetrics.offset(top: 50, room: 100), 0, "still below the top")
        XCTAssertEqual(StickyHeaderMetrics.offset(top: 0, room: 100), 0)
        XCTAssertEqual(StickyHeaderMetrics.offset(top: -30, room: 100), 30)
        XCTAssertEqual(StickyHeaderMetrics.offset(top: -300, room: 100), 100, "pushed out by the end of its group")
        XCTAssertEqual(StickyHeaderMetrics.offset(top: -30, room: -2), 0)
        XCTAssertEqual(StickyHeaderMetrics.cover(top: 0, room: 100), 0)
        XCTAssertEqual(StickyHeaderMetrics.cover(top: -30, room: 100), 26)
        XCTAssertEqual(StickyHeaderMetrics.cover(top: -110, room: 100), 16)
        XCTAssertEqual(StickyHeaderMetrics.cover(top: -300, room: 100), 0)
    }
}
