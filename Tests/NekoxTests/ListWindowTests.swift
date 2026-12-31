import AppKit
import Carbon.HIToolbox
@testable import Nekox
import SwiftUI
import XCTest

/// What all windows with a field and a list share.
@MainActor
final class ListWindowTests: XCTestCase {
    private static let kinds: [OverlayKind] = [.search, .globalSearch, .sessionHistory, .pullPane, .movePane, .documents, .pickText]

    func testTheKeysAreTheSameInAllOfThem() {
        for kind in Self.kinds {
            func route(_ key: Int, _ modifiers: NSEvent.ModifierFlags = [], isComposing: Bool = false) -> FocusAction? {
                FocusRouter.route(KeyEventSnapshot(keyCode: UInt16(key), modifierFlags: modifiers, hasMarkedText: isComposing), zone: .overlay(kind))
            }
            XCTAssertTrue(kind.isSearchList && kind.isTextInput)
            for (key, modifiers, action) in [
                (kVK_Tab, [], .overlayNextChoice), (kVK_Tab, .shift, .overlayPreviousChoice),
                (kVK_UpArrow, [], .overlayMoveUp), (kVK_DownArrow, [], .overlayMoveDown),
                (kVK_ANSI_K, .control, .overlayMoveUp), (kVK_ANSI_J, .control, .overlayMoveDown),
                (kVK_Return, [], .overlayConfirm), (kVK_ANSI_KeypadEnter, [], .overlayConfirm),
                (kVK_Return, .command, .overlayAlternative), (kVK_ANSI_KeypadEnter, .command, .overlayAlternative),
                (kVK_Escape, [], .overlayDismiss),
            ] as [(Int, NSEvent.ModifierFlags, FocusAction)] {
                XCTAssertEqual(route(key, modifiers), action, "\(kind) \(key)")
                XCTAssertNil(route(key, modifiers, isComposing: true), "\(kind) \(key): an input method keeps its keys")
            }
        }
    }

    // MARK: The size

    func testItIsAsLargeAsTheStageAllows() {
        func place(_ width: CGFloat, _ height: CGFloat, _ pane: CGRect? = nil, side: CGFloat? = nil) -> ListPlace {
            ListPlace(over: pane ?? CGRect(x: 0, y: 43, width: width, height: height - 43), in: CGSize(width: width, height: height), side: side)
        }
        XCTAssertEqual(place(990, 760).width, 693)
        XCTAssertEqual(place(700, 760).width, 560, "never narrower than it was")
        XCTAssertEqual(place(2300, 1400).width, 960)
        XCTAssertEqual(PickList.rows(in: place(990, 760).list), 15)
        XCTAssertEqual(PickList.rows(in: place(2300, 1400).list), 27)
        // With something beside the list, which goes when there is no room.
        XCTAssertEqual(place(1120, 760, side: 760).width, 1080)
        XCTAssertEqual(place(2300, 1400, side: 760).width, 1200)
        XCTAssertEqual(place(2300, 1400, side: 760).column, 480)
        XCTAssertEqual(place(800, 760, side: 760).column, 340)
        XCTAssertNil(place(780, 760, side: 760).column)
        XCTAssertNil(place(2300, 1400).column)
        for width in stride(from: CGFloat(200), through: 3000, by: 140) {
            for height in stride(from: CGFloat(200), through: 2200, by: 95) {
                for pane in [nil, CGRect(x: width / 2, y: 43, width: width / 2, height: height - 43), CGRect(x: 0, y: height / 2, width: width, height: height / 2)] {
                    for side in [nil, CGFloat(760)] {
                        let place = place(width, height, pane, side: side), what = "\(width) \(height) \(place)"
                        XCTAssertGreaterThanOrEqual(place.x, 16, what)
                        XCTAssertGreaterThanOrEqual(place.y, 16, what)
                        XCTAssertLessThanOrEqual(place.x + place.width, width - 16, what)
                        XCTAssertLessThanOrEqual(place.y + ListHeader.height + 37 + place.list, height - 16, what)
                        if height >= 600 { XCTAssertGreaterThanOrEqual(PickList.rows(in: place.list), 15, what) }
                    }
                }
            }
        }
    }

    // MARK: The field

    private func all<T: NSView>(_: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(T.self, in: $0) }
    }

    /// The choice goes below the field when that gets too short, and the field stays the same one, with the focus and what is being composed.
    func testTheFieldStaysWhileTheWindowGetsNarrow() async throws {
        let model = GlobalSearchModel()
        let host = NSHostingView(rootView: GlobalSearchOverlayView(model: model, palette: ThemePresets.crispDark, onAction: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let field = try XCTUnwrap(all(NSTextField.self, in: host).first { $0.isEditable })
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertIdentical(field.currentEditor(), editor)
        let wide = field.convert(field.bounds, to: host)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        for width in [CGFloat(560), 1200, 420, 1200, 360] {
            window.setContentSize(NSSize(width: width, height: 760))
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(all(NSTextField.self, in: host).filter(\.isEditable), [field])
            XCTAssertIdentical(window.firstResponder, editor)
            XCTAssertTrue(editor.hasMarkedText())
            let place = field.convert(field.bounds, to: host)
            XCTAssertEqual(place.minY, wide.minY, accuracy: 1, "the field does not go up or down")
            XCTAssertGreaterThan(place.width, 190, "\(width)")
        }
    }

    private func show(_ view: some View, width: CGFloat, height: CGFloat) -> (window: NSWindow, host: NSView) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    /// The parts above the list take from it, not from the keys at the bottom.
    func testTheKeysStayInALowWindow() async throws {
        struct No: Error {}
        let hosts = [AxonSearchHostStatus(hostId: "away", online: false)]
        let history = SessionHistoryModel(debounceNanoseconds: 0) { query in
            if query.q == "no" { throw No() }
            return AxonHistorySessionsResponse(sessions: (1 ... 30).map { AxonHistorySession(hostId: "a", provider: .claude, nativeSessionId: "\($0)", title: "\($0)") }, hosts: hosts)
        }
        history.loadInitial()
        let search = GlobalSearchModel(debounceNanoseconds: 0) { query in
            if query.q == "no" { throw No() }
            return AxonSearchResponse(query: query.q, hits: (1 ... 30).map { AxonSearchHit(kind: .screen, hostId: "a", paneKey: "a:p-\($0)", snippet: "x") }, hosts: hosts)
        }
        search.updateQuery("x")
        try await Task.sleep(for: .milliseconds(300))
        history.updateQuery("no")
        search.updateQuery("no")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual([history.sessions.count, search.hits.count], [30, 30])
        XCTAssertNotNil(history.errorMessage)
        XCTAssertNotNil(search.errorMessage)
        let palette = ThemePresets.crispDark
        for (width, height) in [(660, 437), (1000, 437), (1000, 580), (360, 437)] as [(CGFloat, CGFloat)] {
            for (name, view) in [
                ("history", AnyView(SessionHistoryOverlayView(model: history, palette: palette, onAction: { _ in }))),
                ("search", AnyView(GlobalSearchOverlayView(model: search, palette: palette, onAction: { _ in }))),
            ] {
                let (window, host) = show(view, width: width, height: height)
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(300))
                let lists = all(NSScrollView.self, in: host).map { $0.convert($0.bounds, to: host) }
                let list = try XCTUnwrap(lists.min { $0.minX < $1.minX }, name)
                XCTAssertLessThanOrEqual(list.maxY, height - 16 - 36, "\(name) \(width) \(height): \(lists)")
                XCTAssertGreaterThan(list.height, 100, "\(name) \(width) \(height)")
            }
        }
    }

    func testALongNameLeavesRoomForTheField() async throws {
        let name = "a-machine-with-a-very-long-name-indeed"
        let model = GlobalSearchModel(availableHosts: [GlobalSearchHostOption(id: "a", label: name, online: true)])
        model.setHost("a")
        let (window, host) = show(GlobalSearchOverlayView(model: model, palette: ThemePresets.crispDark, onAction: { _ in }), width: 360, height: 437)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let field = try XCTUnwrap(all(NSTextField.self, in: host).first(where: \.isEditable))
        XCTAssertGreaterThan(field.frame.width, 190)
        XCTAssertEqual(ListHostMenu.short(name), "a-machi…e-indeed")
        XCTAssertEqual(ListHostMenu.short("mini"), "mini")
    }

    private final class Flag: @unchecked Sendable { var isSet = false }

    /// A key makes only the two rows and what is beside the list again.
    func testAKeyDoesNotMakeAllOfTheWindowAgain() async throws {
        let history = SessionHistoryModel(debounceNanoseconds: 0) { _ in
            AxonHistorySessionsResponse(sessions: ["1", "2", "3"].map { AxonHistorySession(hostId: "a", provider: .claude, nativeSessionId: $0) })
        }
        history.loadInitial()
        let search = GlobalSearchModel()
        search.hits = ["1", "2", "3"].map { AxonSearchHit(kind: .screen, hostId: "a", paneKey: "a:p-\($0)") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(history.sessions.count, 3)
        let palette = ThemePresets.crispDark
        func isMadeAgain(_ body: () -> Void, by key: () -> Void) -> Bool {
            let flag = Flag()
            withObservationTracking(body) { flag.isSet = true }
            key()
            return flag.isSet
        }
        XCTAssertFalse(isMadeAgain({ _ = SessionHistoryOverlayView(model: history, palette: palette, onAction: { _ in }).body }, by: history.moveDown))
        XCTAssertFalse(isMadeAgain({ _ = GlobalSearchOverlayView(model: search, palette: palette, onAction: { _ in }).body }, by: search.moveDown))
        XCTAssertEqual([history.selection.row, search.selection.row], [1, 1])
        XCTAssertFalse(isMadeAgain({ _ = SessionHistoryOverlayView(model: history, palette: palette, onAction: { _ in }).body }, by: { history.select(index: 2) }))
        // It would see it.
        XCTAssertTrue(isMadeAgain({ _ = GlobalSearchOverlayView(model: search, palette: palette, onAction: { _ in }).body }, by: { search.noticeMessage = "x" }))
    }

    // MARK: The selected row

    func testAfterAFailureTheUserSelectsAgain() {
        for (offset, wanted) in [(1, 0), (-1, 2)] {
            var selection = ListSelection()
            selection.select(1)
            selection.wait()
            selection.move(by: 1, in: 3)
            selection.fail()
            XCTAssertNil(selection.row)
            selection.move(by: offset, in: 3)
            XCTAssertEqual(selection.row, wanted)
        }
    }

    /// Of an old list, while the user waits for another one.
    func testAClickSaysWhichOne() {
        let old = ["a", "b", "c"]
        for (new, wanted) in [(["x", "y", "z"], nil), (["x", "c"], 1), ([], nil)] as [([String], Int?)] {
            var selection = ListSelection()
            selection.wait()
            selection.move(by: 1, in: 3)
            selection.select(2)
            XCTAssertEqual(selection.row, 2)
            selection.take(new, after: old)
            XCTAssertEqual(selection.row, wanted, "\(new)")
        }
        // Without a click the keys count in the new list.
        var selection = ListSelection()
        selection.wait()
        selection.move(by: 2, in: 3)
        selection.take(["x", "y", "z"], after: old)
        XCTAssertEqual(selection.row, 2)
    }

    /// The window stays when the one that was clicked is closed.
    func testAnotherHitDoesNotTakeThePlaceOfTheClickedOne() async throws {
        let model = GlobalSearchModel(debounceNanoseconds: 80_000_000) { query in
            AxonSearchResponse(query: query.q, hits: ["1", "2", "3"].map { AxonSearchHit(kind: .screen, hostId: "a", paneKey: "a:p-\(query.q)\($0)", active: false) })
        }
        func searched() async throws {
            for _ in 0 ..< 200 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        }
        model.updateQuery("x")
        try await searched()
        model.updateQuery("y")
        model.moveDown()
        model.moveDown()
        model.selectedIndex = 0
        XCTAssertEqual(model.hitForKey()?.paneKey, "a:p-x1")
        try await searched()
        XCTAssertEqual(model.hits.first?.paneKey, "a:p-y1")
        XCTAssertNil(model.selection.row)
        XCTAssertNil(model.hitForKey())
        XCTAssertNotNil(model.noticeMessage)
        model.moveDown()
        XCTAssertEqual(model.hitForKey()?.paneKey, "a:p-y1")
        XCTAssertNil(model.noticeMessage)
    }

    func testNobodyTakesThePlaceOfTheOneThatHasGone() {
        for (gone, down, up) in [(0, "b", "c"), (1, "c", "a"), (2, "a", "b")] {
            let all = ["a", "b", "c"], rest = all.filter { $0 != all[gone] }
            var selection = ListSelection()
            selection.select(gone)
            selection.follow(from: all, to: rest)
            XCTAssertNil(selection.row)
            var back = selection
            back.follow(from: rest, to: all)
            XCTAssertEqual(back.row, gone)
            for (offset, wanted) in [(1, down), (-1, up)] {
                var moved = selection
                moved.move(by: offset, in: rest.count)
                XCTAssertEqual(moved.row.map { rest[$0] }, wanted, "\(gone) \(offset)")
            }
            // Until there is nothing left, and then something again.
            selection.follow(from: rest, to: [])
            selection.move(by: 1, in: 0)
            XCTAssertNil(selection.row)
            selection.follow(from: [], to: ["x"])
            XCTAssertNil(selection.row)
            selection.move(by: 1, in: 1)
            XCTAssertEqual(selection.row, 0)
        }
    }

    func testAPaneThatHasGoneIsNotReplaced() {
        let items = ["1", "2", "3"].map { id in
            ProjectedItem(item: AgentItem(key: "a:\(id)", pane: PaneInfo(hostID: "a", hostLabel: "a", paneID: id, session: "s"), provider: .claude, state: .idle, displayName: id), hiddenReason: nil)
        }
        let model = PullPaneModel(items: items)
        model.moveDown()
        model.updateCandidates([items[0], items[2]])
        XCTAssertNil(model.itemForKey())
        XCTAssertNotNil(model.noticeMessage)
        // An input method has given up.
        model.updateQuery(model.query)
        XCTAssertNil(model.itemForKey())
        model.moveDown()
        XCTAssertNil(model.noticeMessage)
        XCTAssertEqual(model.itemForKey()?.key, "a:3")
        model.updateCandidates([items[0]])
        model.updateQuery("1")
        XCTAssertEqual(model.itemForKey()?.key, "a:1")
    }

    func testAnotherCategoryHasASelectedRow() {
        let items = [("1", AgentState.waiting), ("2", .running), ("3", .done)].map { id, state in
            ProjectedItem(item: AgentItem(key: "a:\(id)", pane: PaneInfo(hostID: "a", hostLabel: "a", paneID: id, session: "s"), provider: .claude, state: state, displayName: id), hiddenReason: nil)
        }
        let model = SearchPaletteModel(items: items, includeHidden: false, showBareShells: true)
        model.select(1)
        XCTAssertEqual(model.itemForKey()?.key, "a:3")
        model.moveFilter(by: 1)
        XCTAssertEqual(model.itemForKey()?.key, "a:3", "it is in this one too")
        model.moveFilter(by: 1)
        XCTAssertEqual(model.itemForKey()?.key, "a:2")
        XCTAssertNil(model.noticeMessage)
    }

    func testTheOldHistoryIsNoAnswer() async throws {
        let model = SessionHistoryModel(debounceNanoseconds: 80_000_000) { query in
            AxonHistorySessionsResponse(sessions: ["1", "2", "3"].map { AxonHistorySession(hostId: "a", provider: .claude, nativeSessionId: query.q + $0) })
        }
        func loaded() async throws {
            for _ in 0 ..< 200 where model.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        }
        model.loadInitial()
        XCTAssertNil(model.sessionForKey())
        try await loaded()
        XCTAssertEqual(model.sessionForKey()?.nativeSessionId, "1")
        model.updateQuery("x")
        XCTAssertNil(model.sessionForKey())
        XCTAssertNotNil(model.noticeMessage)
        model.moveDown()
        try await loaded()
        XCTAssertNil(model.noticeMessage)
        XCTAssertEqual(model.sessionForKey()?.nativeSessionId, "x2")

        // One that the user clicks is the one, and nobody takes its place when the list comes.
        model.updateQuery("y")
        model.select(index: 2)
        XCTAssertEqual(model.sessionForKey()?.nativeSessionId, "x3")
        try await loaded()
        XCTAssertEqual(model.sessions.first?.nativeSessionId, "y1")
        XCTAssertNil(model.selectedSession())
        XCTAssertNil(model.sessionForKey())
        XCTAssertNotNil(model.noticeMessage)
        model.moveUp()
        XCTAssertNil(model.noticeMessage)
        XCTAssertNotNil(model.sessionForKey())

        // It cannot be read. The old list is of use as soon as one of it is selected.
        model.updateQuery(String(repeating: "x", count: 257))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.selectedSession())
        XCTAssertNil(model.sessionForKey())
        model.moveDown()
        XCTAssertEqual(model.sessionForKey()?.nativeSessionId, "y1")
    }

    /// Few rows beside something high.
    func testAShortListBeginsAtTheTop() async throws {
        let model = SessionHistoryModel(debounceNanoseconds: 0) { _ in
            AxonHistorySessionsResponse(sessions: [AxonHistorySession(hostId: "a", provider: .claude, nativeSessionId: "1", title: "one")])
        }
        model.loadInitial()
        let host = NSHostingView(rootView: SessionHistoryOverlayView(model: model, palette: ThemePresets.crispDark, onAction: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1200, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(model.sessions.count, 1)
        let lists = all(NSScrollView.self, in: host).map { $0.convert($0.bounds, to: host) }, field = try XCTUnwrap(all(NSTextField.self, in: host).first(where: \.isEditable))
        let list = try XCTUnwrap(lists.min { $0.minX < $1.minX }), middle = field.convert(field.bounds, to: host).midY
        XCTAssertEqual(list.minY, middle + ListHeader.height / 2, accuracy: 3, "\(lists)")
    }

    // MARK: What Tab goes through

    func testTabGoesRound() {
        XCTAssertEqual([1, 2, 3].next(after: 3, by: 1), 1)
        XCTAssertEqual([1, 2, 3].next(after: 1, by: -1), 3)
        XCTAssertEqual([1, 2, 3].next(after: 9, by: 1), 1)

        let pull = PullPaneModel(items: [], initialPosition: .right)
        var sides: [DockSplitPosition] = []
        for offset in [1, 1, 1, 1, -1, -1] { pull.movePosition(by: offset); sides.append(pull.position) }
        XCTAssertEqual(sides, [.top, .bottom, .left, .right, .left, .bottom])

        let history = SessionHistoryModel()
        var agents: [AxonHistoryProvider?] = []
        for offset in [1, 1, 1, 1, 1, -1] { history.moveProvider(by: offset); agents.append(history.selectedProvider) }
        XCTAssertEqual(agents, [.claude, .codex, .agy, .pi, nil, .pi])
    }

    /// The key is often pressed a few times in a row, and each reading takes all machines.
    func testTheHistoryIsReadOnceForAFewKeys() async throws {
        let asked = Asked()
        let model = SessionHistoryModel(debounceNanoseconds: 60_000_000) { query in
            await asked.add(query.provider?.rawValue ?? "")
            return AxonHistorySessionsResponse()
        }
        for _ in 0 ..< 3 { model.moveProvider(by: 1) }
        try await Task.sleep(for: .milliseconds(400))
        let all = await asked.all
        XCTAssertEqual(all, ["agy"])
    }

    private actor Asked {
        var all: [String] = []
        func add(_ text: String) { all.append(text) }
    }
}
