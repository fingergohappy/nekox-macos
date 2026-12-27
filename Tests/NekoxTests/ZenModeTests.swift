import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// ⌘B, as often and as fast as anybody likes.
final class ZenModeTests: TerminalMouseTestCase {
    /// The sizes that a terminal was given.
    private final class Sizes: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var count: Int { lock.withLock { all.count } }
        func append(_ size: String) { lock.withLock { all.append(size) } }
    }

    /// Answers like Axon: the lease and a picture at once, and new output for each size.
    private final class Server: AxonTermTransport, @unchecked Sendable {
        private let sizes: Sizes
        private let lock = NSLock()
        private var queue: [AxonTermFrame] = []
        private var waiter: CheckedContinuation<AxonTermFrame, Error>?
        private var isClosed = false

        init(sizes: Sizes) { self.sizes = sizes }

        func connect() async throws {}

        func send(_ frame: AxonTermFrame) async throws {
            switch frame.payload {
            case let .subscribe(wanted):
                answer(frame.streamID, .streamState(AxonStreamState(state: .connected, paneKey: wanted.paneKey, leaseGranted: true, leaseGen: 1)))
                answer(frame.streamID, .hydrateSnapshot(cursorX: 0, cursorY: 2, cols: 100, rows: 30, rawBytes: Data("\u{1B}[H\u{1B}[Jhello\r\nworld\r\n".utf8)))
            case let .resize(cols, rows):
                sizes.append("\(cols) x \(rows)")
                answer(frame.streamID, .output(Data("\(cols) x \(rows)\r\n".utf8)))
            default: break
            }
        }

        private func answer(_ stream: UInt32, _ payload: AxonTermPayload) {
            let frame = AxonTermFrame(streamID: stream, payload: payload)
            lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                if waiter == nil { queue.append(frame) }
                defer { waiter = nil }
                return waiter
            }?.resume(returning: frame)
        }

        func close() {
            lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                isClosed = true
                defer { waiter = nil }
                return waiter
            }?.resume(throwing: AxonQuicError.streamClosed)
        }

        func receive() async throws -> AxonTermFrame {
            try await withCheckedThrowingContinuation { continuation in
                let next: Result<AxonTermFrame, Error>? = lock.withLock {
                    if isClosed { return .failure(AxonQuicError.streamClosed) }
                    if queue.isEmpty { waiter = continuation; return nil }
                    return .success(queue.removeFirst())
                }
                if let next { continuation.resume(with: next) }
            }
        }
    }

    private final class Factory: TabSurfaceSlotFactory {
        let shells = ShellFactory()
        let sizes = Sizes()
        func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle { shells.shell("sleep 300", title: initialTitle) }
        func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
            AxonTerminalSlot(
                deckID: deckID, target: item, controller: shells.controller,
                endpoint: .unixSocket(path: "/tmp/unused-axon.sock"), transportFactory: { [sizes] _ in Server(sizes: sizes) }
            )
        }
    }

    private static let widthKey = "nekox.sidebarWidth.v2"
    /// The window that a part of a test has for itself.
    private struct Own: @unchecked Sendable { let main: MainWindowController }
    @TaskLocal private static var own: Own?
    private var first: MainWindowController!
    private var main: MainWindowController { Self.own?.main ?? first }
    private let factory = Factory()
    /// What went into the settings, which are those of whoever works on this Mac.
    private var savedWidths: [Double] = []
    private var width: CGFloat = 300

    override func setUp() async throws {
        try await super.setUp()
        let selector = #selector(UserDefaults.set(_:forKey:) as (UserDefaults) -> (Double, String) -> Void)
        let method = try XCTUnwrap(class_getInstanceMethod(UserDefaults.self, selector))
        typealias Setter = @convention(c) (UserDefaults, Selector, Double, NSString) -> Void
        let original = method_getImplementation(method)
        let set = unsafeBitCast(original, to: Setter.self)
        let own: @convention(block) (UserDefaults, Double, NSString) -> Void = { [weak self] defaults, value, key in
            guard key as String == Self.widthKey else { return set(defaults, selector, value, key) }
            MainActor.assumeIsolated { self?.savedWidths.append(value) }
        }
        method_setImplementation(method, imp_implementationWithBlock(own))
        addTeardownBlock { @MainActor in
            // What is still to be saved comes after 200 ms.
            try? await Task.sleep(for: .milliseconds(300))
            method_setImplementation(method, original)
        }
        first = try makeWindow(factory)
    }

    private func makeWindow(_ factory: Factory) throws -> MainWindowController {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil), slotFactoryOverride: factory)
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 700), display: true)
        window.orderFront(nil)
        main.setSidebarWidth(width, persist: false)
        addTeardownBlock { @MainActor [main] in
            main.window?.orderOut(nil)
            main.shutdown()
        }
        return main
    }

    private func item(_ id: String, host: String = "alpha") -> AgentItem {
        AgentItem(
            key: "\(host):\(id)",
            pane: PaneInfo(hostID: host, hostLabel: host, paneID: id, session: "main", windowName: "win", cwd: "/tmp", backendKind: .native, windowID: "w-\(id)"),
            provider: .shell, state: .idle, displayName: id
        )
    }

    private var split: NSSplitViewController { main.window!.contentViewController as! NSSplitViewController }
    private var stage: StageViewController { main.stageViewController }
    private func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func curtains(in view: NSView? = nil) -> [NSView] {
        let view = view ?? stage.view
        return (String(describing: type(of: view)) == "ReflowCurtainView" ? [view] : []) + view.subviews.flatMap { curtains(in: $0) }
    }

    /// What is wrong with the window once it has come to rest.
    private func problems(_ what: String) -> [String] {
        var found: [String] = []
        let bar = split.splitViewItems[0], barView = bar.viewController.view, content = split.view.bounds.width
        let stageFrame = stage.view.convert(stage.view.bounds, to: split.view)
        if bar.isCollapsed != main.isZenMode { found.append("sidebar collapsed: \(bar.isCollapsed)") }
        if main.sidebarWidth != width { found.append("the width is \(main.sidebarWidth), not \(width)") }
        if savedWidths.contains(where: { $0 != Double(width) }) { found.append("saved \(savedWidths)") }
        if !main.isZenMode {
            let frame = barView.convert(barView.bounds, to: split.view)
            if barView.isHiddenOrHasHiddenAncestor || abs(frame.width - width) > 1 || abs(frame.minX) > 1 { found.append("sidebar at \(frame)") }
        }
        let left = main.isZenMode ? 0 : width
        if abs(stageFrame.minX - left) > 2 || abs(stageFrame.maxX - content) > 2 { found.append("stage at \(stageFrame)") }
        let covered = curtains().filter { !$0.isHidden }
        if !covered.isEmpty { found.append("\(covered.count) covered, \(covered.filter { !$0.isHiddenOrHasHiddenAncestor }.count) of them shown") }
        for slot in main.tabPool.activeSurfaceSlots() {
            guard let view = slot.nsView, view.window === main.window, !view.isHiddenOrHasHiddenAncestor else { 
                let names = sequence(first: slot.nsView, next: { $0?.superview }).compactMap { $0 }.map { "\(type(of: $0))\($0.isHidden ? "(hidden)" : "") \(Int($0.frame.width))x\(Int($0.frame.height))" }
                found.append("no terminal \(slot.title) active=\(slot.id == main.tabPool.activeTab.flatMap { main.tabPool.activeSlot(for: $0) }?.id): \(names)")
                continue
            }
            var layer = view.layer
            while let next = layer {
                if next.opacity < 1 || (next.presentation()?.opacity ?? 1) < 0.99 || !CATransform3DIsIdentity(next.transform) { found.append("see-through: \(next.delegate.map { "\(type(of: $0))" } ?? "?")") }
                layer = next.superlayer
            }
            let terminal = (slot as? LocalTerminalSlot)?.terminalView ?? (slot as? AxonTerminalSlot)?.terminalView
            guard let terminal, let picture = picture(of: terminal) else { found.append("nothing drawn"); continue }
            let scale = main.window!.backingScaleFactor
            if abs(CGFloat(picture.width) / scale - terminal.bounds.width) > 2 || abs(CGFloat(picture.height) / scale - terminal.bounds.height) > 2 {
                found.append("a picture of \(picture.width) x \(picture.height) in \(terminal.bounds.size)")
            }
            let bytes = picture.dataProvider?.data as Data?
            if let bytes, Set(stride(from: 0, to: bytes.count, by: 1021).lazy.map { bytes[$0] }).count < 3 { found.append("empty") }
        }
        return found.map { "\(what): \($0)" }
    }

    /// Waits until nothing is wrong any more, and stays so. What is left after that is stuck.
    private func problemsAtRest(_ what: String, within limit: Int) async throws -> [String] {
        var good = 0, found: [String] = []
        for _ in 0 ..< limit / 50 {
            try await sleep(50)
            found = problems(what)
            good = found.isEmpty ? good + 1 : 0
            if good == 4 { return [] }
        }
        return found
    }

    /// Here and in each of the other tabs.
    private func allProblems(_ what: String) async throws -> [String] {
        var found = try await problemsAtRest(what, within: 2500)
        for tab in main.tabPool.tabs where tab.id != main.tabPool.activeTabID {
            stage.activateTab(id: tab.id, focusTerminal: false)
            found += try await problemsAtRest("\(what), then \(tab.title)", within: 1200)
        }
        return found
    }

    private let gaps = [0, 50, 120, 200, 300]

    /// Panes of two hosts side by side in one tab.
    private func openMerged() {
        let tab = stage.commitTmuxItem(item("p-1"))
        main.tabPool.dockPane(item: item("p-2", host: "beta"), position: .right, in: tab.id)
        main.focusTerminal()
    }

    /// Each of them in a window of its own, all at the same time: nearly all of the time is spent on waiting.
    private func together<Value: Sendable>(_ values: [Value], _ part: @escaping @MainActor @Sendable (Value) async throws -> [String]) async throws -> [String] {
        try await withThrowingTaskGroup(of: [String].self) { group in
            for value in values {
                let own = Own(main: try makeWindow(Factory()))
                group.addTask { try await Self.$own.withValue(own) { try await part(value) } }
            }
            var found: [String] = []
            for try await part in group { found += part }
            return found
        }
    }

    private func check(
        _ name: String, _ gaps: [Int]? = nil,
        _ open: @escaping @MainActor @Sendable () async throws -> Void, _ act: @escaping @MainActor @Sendable (Int) async throws -> Void
    ) async throws {
        let found = try await together(gaps ?? self.gaps) { [self] gap in
            try await open()
            let before = try await problemsAtRest("\(name) before \(gap) ms", within: 4000)
            guard before.isEmpty else { return before }
            try await act(gap)
            return try await allProblems("\(name) after \(gap) ms")
        }
        XCTAssertEqual(found, [], name)
    }

    private struct Look {
        var isCovered: Bool, isFading: Bool, at: Int
    }

    /// Each change of what the user sees, with the time in milliseconds.
    private func looks(within limit: Int, _ act: (Int) -> Void = { _ in }) async throws -> [Look] {
        let start = ContinuousClock.now
        var looks: [Look] = []
        func time() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }
        func note() {
            let up = curtains().filter { !$0.isHidden }
            let look = Look(isCovered: !up.isEmpty, isFading: up.contains { $0.layer?.animation(forKey: "nekox.reflow.curtain") != nil }, at: time())
            if looks.last.map({ $0.isCovered != look.isCovered || $0.isFading != look.isFading }) ?? true { looks.append(look) }
        }
        while time() < limit {
            act(time())
            note()
            try await sleep(8)
            // Also before the next act, which can cover again what has just begun to fade.
            note()
        }
        return looks
    }

    /// Covered at once, uncovered when the sidebar is gone, and never again.
    func testOnce() async throws {
        main.openNewTab()
        let before = try await problemsAtRest("before", within: 3000)
        XCTAssertEqual(before, [])
        for isZen in [true, false] {
            main.toggleZenMode()
            let looks = try await looks(within: 1800)
            XCTAssertEqual(looks.map(\.isCovered), [true, true, false])
            XCTAssertEqual(looks.map(\.isFading), [false, true, false])
            XCTAssertGreaterThan(looks[1].at, 240)
            XCTAssertLessThan(looks[1].at, 700)
            XCTAssertEqual(problems("zen \(isZen)"), [])
        }
    }

    /// The divider in hand for longer than anything may stay covered.
    func testTheDividerInHand() async throws {
        stage.commitTmuxItem(item("p-1"))
        let before = try await problemsAtRest("before", within: 3000)
        XCTAssertEqual(before, [])
        let sizes = factory.sizes.count
        var early: [Int] = []
        let looks = try await looks(within: 5200) { time in
            guard time < 4000 else { return }
            // A terminal that keeps its number of columns for 120 ms tells it by itself, so this does not linger anywhere.
            split.splitView.setPosition(300 + CGFloat(abs(time * 3 / 10 % 120 - 60)), ofDividerAt: 0)
            if factory.sizes.count != sizes + early.count { early.append(time) }
        }
        XCTAssertEqual(early, [], "when a size went out on the way")
        XCTAssertEqual(looks.map(\.isCovered), [true, true, false], "\(looks)")
        XCTAssertEqual(looks.map(\.isFading), [false, true, false], "\(looks)")
        XCTAssertGreaterThan(looks[1].at, 4000)
        XCTAssertLessThan(looks[1].at, 4600)
        XCTAssertGreaterThan(factory.sizes.count, sizes)
        XCTAssertNotEqual(main.sidebarWidth, width)
        width = main.sidebarWidth
        XCTAssertEqual(problems("after the drag"), [])
    }

    /// The edge of the window, let go just before the time is over. The terminals still get their time to settle.
    func testTheEdgeInHand() async throws {
        main.openNewTab()
        let before = try await problemsAtRest("before", within: 3000)
        XCTAssertEqual(before, [])
        let note = Notification(name: NSWindow.didResizeNotification)
        main.windowWillStartLiveResize(note)
        try await sleep(1440)
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 960, height: 620), display: true)
        main.windowDidEndLiveResize(note)
        let looks = try await looks(within: 1200)
        XCTAssertEqual(looks.map(\.isCovered), [true, true, false], "\(looks)")
        XCTAssertGreaterThanOrEqual(looks[1].at, 105)
        XCTAssertEqual(problems("after the drag"), [])
    }

    private func checkTwice(_ name: String, _ open: @escaping @MainActor @Sendable () async throws -> Void) async throws {
        try await check(name, [0, 50, 120, 200, 300, 460, 700], open) { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            main.toggleZenMode()
            XCTAssertFalse(main.isZenMode)
        }
    }

    func testTwiceInAShell() async throws { try await checkTwice("shell") { [self] in main.openNewTab() } }
    func testTwiceInAPreview() async throws { try await checkTwice("preview") { [self] in stage.previewTmuxItem(item("p-1")) } }
    func testTwiceInAMergedTab() async throws { try await checkTwice("merged") { [self] in openMerged() } }

    func testThreeTimes() async throws {
        try await check("three times") { [self] in _ = stage.commitTmuxItem(item("p-1")) } _: { [self] gap in
            for _ in 0 ..< 3 {
                main.toggleZenMode()
                try await sleep(gap)
            }
            XCTAssertTrue(main.isZenMode)
        }
    }

    func testAnotherTabMeanwhile() async throws {
        try await check("tab and back") { [self] in
            main.openNewTab()
            main.openNewTab()
        } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            stage.selectTab(at: 0)
            main.toggleZenMode()
            try await sleep(gap)
            stage.selectTab(at: 1)
        }
        try await check("another tab once") { [self] in
            main.openNewTab()
            stage.commitTmuxItem(item("p-1"))
        } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            stage.selectTab(at: 0)
        }
    }

    func testAPreviewMeanwhile() async throws {
        try await check("next preview") { [self] in stage.previewTmuxItem(item("p-1")) } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            stage.previewTmuxItem(item("p-2", host: "beta"))
            try await sleep(gap)
            main.toggleZenMode()
        }
        try await check("preview to tab") { [self] in stage.previewTmuxItem(item("p-1")) } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            stage.commitTmuxItem(item("p-1"))
            main.toggleZenMode()
        }
    }

    func testSplitsMeanwhile() async throws {
        try await check("split") { [self] in main.openNewTab() } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            stage.splitFocused(axis: .horizontal)
            main.toggleZenMode()
        }
        try await check("zoom") { [self] in
            main.openNewTab()
            stage.splitFocused(axis: .vertical)
        } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            main.toggleActiveSplitZoom()
            try await sleep(gap)
            main.toggleZenMode()
            main.toggleActiveSplitZoom()
        }
        try await check("zoom, merged") { [self] in openMerged() } _: { [self] gap in
            main.toggleActiveSplitZoom()
            try await sleep(gap)
            main.toggleZenMode()
            main.toggleActiveSplitZoom()
        }
    }

    /// Without ⌘B.
    func testOnePaneAndAllOfThem() async throws {
        try await check("split and zoom", [0, 400], { [self] in main.openNewTab() }) { [self] gap in
            stage.splitFocused(axis: .horizontal)
            for _ in 0 ..< 2 {
                try await sleep(gap)
                main.toggleActiveSplitZoom()
            }
        }
        try await check("zoom, merged", [0, 400], { [self] in openMerged() }) { [self] gap in
            main.toggleActiveSplitZoom()
            try await sleep(gap)
            main.toggleActiveSplitZoom()
        }
        try await check("there and back", [0, 100, 400], { [self] in
            main.openNewTab()
            main.openNewTab()
        }) { [self] gap in
            stage.selectTab(at: 0)
            try await sleep(gap)
            stage.selectTab(at: 1)
        }
    }

    /// Going to full screen can fail, and then nobody says that it is over.
    func testNothingStaysCovered() async throws {
        main.openNewTab()
        let before = try await problemsAtRest("before", within: 3000)
        XCTAssertEqual(before, [])
        stage.beginStageReflowTransition()
        XCTAssertEqual(curtains().filter { !$0.isHidden }.count, 1)
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 960, height: 620), display: true)
        let found = try await problemsAtRest("without an end", within: 2600)
        XCTAssertEqual(found, [])
    }

    func testTheWindowMeanwhile() async throws {
        try await check("size") { [self] in main.openNewTab() } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            main.window?.setFrame(NSRect(x: 0, y: 0, width: gap % 100 == 0 ? 1000 : 1200, height: 640), display: true)
            try await sleep(gap)
            main.toggleZenMode()
        }
        try await check("card") { [self] in main.openNewTab() } _: { [self] gap in
            main.toggleZenMode()
            main.toggleAttentionQueue()
            try await sleep(gap)
            main.toggleZenMode()
            try await sleep(gap)
            main.dismissOverlay()
        }
        try await check("width") { [self] in main.openNewTab() } _: { [self] gap in
            main.toggleZenMode()
            main.setSidebarWidth(width, persist: true)
            try await sleep(gap)
            main.focusSidebar()
        }
        // The widths on the way back are not the user's, also when a width is set meanwhile.
        try await check("width on the way back", [0, 30, 60, 120, 200]) { [self] in
            main.openNewTab()
            main.toggleZenMode()
        } _: { [self] gap in
            main.toggleZenMode()
            try await sleep(gap)
            main.setSidebarWidth(width, persist: false)
        }
    }

    func testAnything() async throws {
        struct Random: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return state ^ (state >> 29)
            }
        }
        let found = try await together([UInt64(1), 2, 3, 4, 5]) { [self] seed in
            var random = Random(state: seed)
            var isZen = main.isZenMode, steps: [String] = []
            main.openNewTab()
            for step in 0 ..< 80 {
                let kind = Int.random(in: 0 ..< 16, using: &random), number = Int.random(in: 0 ..< 8, using: &random)
                let tabs = main.tabPool.tabs
                steps.append("\(kind)/\(number)")
                switch kind {
                case 0 ... 5:
                    main.toggleZenMode()
                    isZen.toggle()
                case 6, 7: stage.selectTab(at: number % max(tabs.count, 1), focusTerminal: number > 3)
                case 8: stage.previewTmuxItem(item("p-\(number)", host: number % 2 == 0 ? "alpha" : "beta"))
                case 9: stage.commitTmuxItem(item("p-\(number)", host: number % 2 == 0 ? "alpha" : "beta"))
                case 10 where tabs.count < 5: main.openNewTab()
                case 11 where (main.tabPool.activeTab?.paneCount ?? 9) < 3: stage.splitFocused(axis: number % 2 == 0 ? .horizontal : .vertical)
                case 12: main.toggleActiveSplitZoom()
                case 13 where number > 5: openMerged()
                case 13: number % 2 == 0 ? main.toggleAttentionQueue() : main.dismissOverlay()
                case 14: main.window?.setFrame(NSRect(x: 0, y: 0, width: 900 + number * 50, height: 600 + number * 10), display: true)
                case 15:
                    if number > 5, tabs.count > 2 { stage.closeTab(id: tabs[number % tabs.count].id) }
                    else if number > 3 {
                        main.focusSidebar()
                        isZen = false
                    } else { main.focusTerminal() }
                default: break
                }
                let wait = [0, 0, 5, 16, 40, 90, 130, 180, 260][Int.random(in: 0 ..< 9, using: &random)]
                if wait > 0 { try await sleep(wait) }
                XCTAssertEqual(main.isZenMode, isZen, "seed \(seed), step \(step)")
            }
            main.dismissOverlay()
            let found = try await allProblems("seed \(seed)")
            return found.isEmpty ? [] : found + [steps.joined(separator: " ")]
        }
        XCTAssertEqual(found, [])
    }
}
