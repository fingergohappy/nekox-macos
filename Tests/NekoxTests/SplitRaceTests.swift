import AppKit
@testable import Nekox
import XCTest

/// New panes and closed ones while the host is slow, refuses, or is not there, and while the tab becomes another one.
final class SplitRaceTests: SplitTestCase {
    /// Axon's other door, for what the window asks of it.
    private final class Door: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var asked: [String] = []
        nonisolated(unsafe) static var answer: (_ asked: String) -> (after: Double, status: Int, body: String) = { _ in (0, 404, "{}") }

        override class func canInit(with _: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let asked = "\(request.httpMethod ?? "") \(request.url?.path ?? "")", answer = Self.answer(asked)
            if asked.contains("/split") || asked.contains("/focus") { Self.asked.append(asked) }
            DispatchQueue.global().asyncAfter(deadline: .now() + answer.after) { [self] in
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    private func start(_ plan: PretendAxon.Plan = .init()) async throws -> Rig {
        let rig = try Rig(plan: plan)
        addTeardownBlock { @MainActor in rig.end() }
        try await waitUntilFinished(rig)
        return rig
    }

    private func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func item(_ id: String, _ rig: Rig) -> AgentItem {
        var item = rig.item("p-1")
        item.key = "host-p-1:\(id)"
        item.pane.paneID = id
        item.displayName = id
        return item
    }

    private func tell(_ rig: Rig, _ root: AxonSplitNode, focused: String = "p-1") {
        rig.main.tabPool.syncAxonWindowLayouts(["host-p-1:w-p-1": AxonWindowSummary(
            hostId: "host-p-1", sessionId: "s", windowId: "w-p-1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(root: root, focusedPaneId: focused), activePaneId: focused
        )], allItemsByKey: [:])
    }

    /// The agents and shells that there are, by host.
    private func tell(_ rig: Rig, _ panes: [String: [AgentItem]]) {
        rig.main.tabPool.syncSnapshots(panes.map { HostSnapshot(host: HostConfig(id: $0, label: $0), online: true, items: $1) }, hiddenStore: HiddenStore(fileURL: nil))
    }

    private func beside(_ a: AxonSplitNode, _ b: AxonSplitNode, _ axis: AxonSplitAxis = .horizontal) -> AxonSplitNode { .split(axis: axis, ratio: 0.5, first: a, second: b) }
    private let whole = AxonSplitNode.split(
        axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-1"), second: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-2"), second: .leaf(paneId: "p-3"))
    )

    private func pane(_ slot: AxonTerminalSlot, _ rig: Rig) -> PretendAxon.Pane { rig.factory.panes.first { $0.key.hasSuffix(slot.deckID.dropFirst(3)) }!.value }

    private func type(_ text: String, _ slot: AxonTerminalSlot) { for letter in text { slot.sendInput(Data(String(letter).utf8)) } }

    private func newPane(_ rig: Rig, isThere: Bool = true) throws -> AxonTerminalSlot {
        let new = try XCTUnwrap(rig.main.tabPool.beginAxonSplit(axis: .horizontal))
        rig.stage.focusActiveTerminal()
        if isThere { rig.main.tabPool.finish(new, paneID: "p-9") }
        return new.slot
    }

    private let reads = "% \u{1B}[?2004h"

    // MARK: - What is typed

    func testWhatIsTypedWaitsUntilThePaneTakesKeys() async throws {
        let rig = try await start()
        rig.factory.plan.isReadOnly = true
        let slot = try newPane(rig), pane = pane(slot, rig)
        type("ls", slot)
        try await wait("it is connected") { !slot.isLoading }
        pane.write(reads)
        try await sleep(400)
        type(" -l", slot)
        try await sleep(100)
        XCTAssertEqual(pane.typed, "")
        pane.grant()
        try await wait("all of it") { pane.typed == "ls -l" }
        XCTAssertEqual(pane.typed, "ls -l")
    }

    func testWhatIsTypedOutlastsALostConnection() async throws {
        let rig = try await start(), slot = try newPane(rig), pane = pane(slot, rig)
        try await wait("it is connected") { !slot.isLoading }
        type("ls", slot)
        pane.plan.isMute = true
        pane.disconnect()
        try await sleep(3300)
        type(" -l", slot)
        pane.plan.isMute = false
        pane.disconnect()
        try await wait("it is back") { slot.leaseMachine.canSendInteractive }
        pane.write(reads)
        try await wait("all of it") { pane.typed == "ls -l" }
        XCTAssertEqual(pane.typed, "ls -l")
    }

    /// The first picture of a pane says nothing of its shell, which can still be busy with its settings.
    func testThePictureOfANewPaneIsNoOutput() async throws {
        let rig = try await start(), slot = try newPane(rig), pane = pane(slot, rig)
        type("ls", slot)
        try await wait("it is connected") { !slot.isLoading }
        try await sleep(900)
        XCTAssertEqual(pane.typed, "")
        pane.write("welcome\r\n")
        try await sleep(900)
        XCTAssertEqual(pane.typed, "", "more comes after a whole line")
        pane.write(reads)
        try await wait("all of it") { pane.typed == "ls" }
    }

    func testKeysThatStopAProgramDoNotWait() async throws {
        for key in ["\u{03}", "\u{04}", "\u{1A}", "\u{1C}"] {
            let rig = try await start(), slot = try newPane(rig), pane = pane(slot, rig)
            type("ab", slot)
            try await wait("it is connected") { slot.leaseMachine.canSendInteractive }
            type(key, slot)
            try await sleep(80)
            XCTAssertEqual(pane.typed, "ab" + key, key.debugDescription)
        }
    }

    func testF3WithAnotherKeyIsNoAnswer() async throws {
        let rig = try await start(), slot = try newPane(rig), pane = pane(slot, rig)
        type("a", slot)
        slot.sendInput(Data("\u{1B}[1;2R".utf8))
        try await wait("it is connected") { slot.leaseMachine.canSendInteractive }
        try await sleep(60)
        pane.write(reads)
        try await wait("both") { !pane.typed.isEmpty }
        XCTAssertEqual(pane.typed, "a\u{1B}[1;2R")
    }

    /// A program that is not a new shell gets its keys at once, as the login of the quick terminal does.
    func testOtherProgramsDoNotWait() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let slot = LocalTerminalSlot(controller: ShellFactory().controller, launchConfig: .init(executable: "/bin/sh", arguments: ["-c", "printf 'password: '; read word; echo \"$word\" > \(file.path)"]))
        try slot.start()
        defer { slot.terminate() }
        slot.sendInput(Data("secret\r".utf8))
        try await sleep(250)
        XCTAssertEqual(try? String(contentsOf: file, encoding: .utf8), "secret\n")
    }

    /// The tab is closed, but the pane is still there: what was typed arrives. If the pane is gone too, the user is told.
    func testWhatIsTypedIntoATabThatIsClosed() async throws {
        for isGone in [false, true] {
            let rig = try await start(), pool = rig.main.tabPool, slot = try newPane(rig), pane = pane(slot, rig)
            var lost: [Int] = []
            pool.onUnsentInput = { lost.append($0) }
            try await wait("it is connected") { !slot.isLoading }
            type("ls\r", slot)
            if isGone { slot.onExit?(0) } else { pool.closeTab(id: try XCTUnwrap(pool.activeTabID)) }
            try await sleep(100)
            XCTAssertEqual(lost, isGone ? [2] : [])
            pane.write(reads)
            try await sleep(300)
            XCTAssertEqual(pane.typed, isGone ? "" : "ls\r")
            XCTAssertFalse(slot.isRunning)
        }
    }

    // MARK: - Pastes and files

    private func paste(_ text: String, into slot: AxonTerminalSlot) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        slot.terminalView.paste(nil)
    }

    /// What the user was asked about, and their answer to it.
    private func answerPastes(_ isAllowed: Bool) -> () -> [String] {
        final class Asked { var about: [String] = [] }
        let asked = Asked()
        NekoxClipboardConfirmation.pastePresenterForTesting = { text, _, answer in
            asked.about.append(text)
            answer(isAllowed)
        }
        addTeardownBlock { @MainActor in NekoxClipboardConfirmation.pastePresenterForTesting = nil }
        return { asked.about }
    }

    func testAPasteStaysAPaste() async throws {
        let asked = answerPastes(true)
        let rig = try await start(), slot = try newPane(rig), pane = pane(slot, rig)
        try await wait("it is connected") { !slot.isLoading }
        type("x", slot)
        paste("echo a\necho b\n", into: slot)
        try await sleep(100)
        type("y", slot)
        XCTAssertEqual(pane.typed, "")
        pane.write(reads)
        try await wait("all of it") { pane.typed.hasSuffix("y") }
        XCTAssertEqual(pane.typed, "x\u{1B}[200~echo a\necho b\n\u{1B}[201~y")
        XCTAssertEqual(asked(), [])
    }

    /// Nothing says that this program can tell a paste from keys.
    func testAPasteIntoAShellThatWouldRunItIsAskedAbout() async throws {
        for isAllowed in [true, false] {
            let asked = answerPastes(isAllowed)
            let rig = try await start(), slot = try newPane(rig), pane = pane(slot, rig)
            try await wait("it is connected") { !slot.isLoading }
            type("x", slot)
            paste("echo a\necho b\n", into: slot)
            try await sleep(100)
            type("y", slot)
            // It goes ahead of the paste, which is not to run.
            type("\u{03}", slot)
            try await sleep(80)
            XCTAssertEqual(pane.typed, "x\u{03}")
            pane.write("$ ")
            try await wait("the rest") { pane.typed.hasSuffix("y") }
            XCTAssertEqual(asked(), ["echo a\necho b\n"])
            XCTAssertEqual(pane.typed, "x\u{03}" + (isAllowed ? "echo a\recho b\r" : "") + "y")
        }
    }

    func testAPictureForAPaneThatIsNotThereYet() async throws {
        let rig = try await start()
        final class Keys: @unchecked Sendable { let lock = NSLock(); var all: [String] = [] }
        let keys = Keys()
        rig.factory.upload = { key in
            keys.lock.withLock { keys.all.append(key) }
            return ["/there/picture.png"]
        }
        let new = try XCTUnwrap(rig.main.tabPool.beginAxonSplit(axis: .horizontal))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        pasteboard.clearContents()
        pasteboard.setData(try XCTUnwrap(image.representation(using: .png, properties: [:])), forType: .png)
        XCTAssertTrue(new.slot.uploadFiles(from: pasteboard, isDrop: false))
        try await sleep(100)
        XCTAssertEqual(keys.lock.withLock { keys.all }, [], "nobody knows the pane yet")
        rig.main.tabPool.finish(new, paneID: "p-9")
        try await wait("it is sent") { !keys.lock.withLock { keys.all }.isEmpty }
        XCTAssertEqual(keys.lock.withLock { keys.all }, ["host-p-1:p-9"])
        try await sleep(100)
        let pane = pane(new.slot, rig)
        pane.write(reads)
        try await wait("the path") { pane.typed.contains("/there/picture.png") }
    }

    // MARK: - The tab becomes another one

    func testAPreviewThatIsKeptWhileItsSplitIsMade() async throws {
        let rig = try await start(), pool = rig.main.tabPool
        pool.closeTab(id: try XCTUnwrap(pool.activeTabID))
        rig.stage.previewTmuxItem(rig.item("p-1"))
        try await waitUntilFinished(rig)
        let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
        type("ls", new.slot)
        let tab = pool.commit(item: rig.item("p-1"))
        XCTAssertEqual(tab.paneCount, 2)
        tell(rig, .leaf(paneId: "p-1"))
        XCTAssertEqual(tab.paneCount, 2, "the host does not know of it yet")
        pool.finish(new, paneID: "p-9")
        tell(rig, beside(.leaf(paneId: "p-1"), .leaf(paneId: "p-9")))
        XCTAssertTrue(tab.tmuxPaneSlots["p-9"] === new.slot, "the same terminal")
        XCTAssertTrue(new.slot.isRunning)
        try await wait("it is connected") { !new.slot.isLoading }
        pane(new.slot, rig).write(reads)
        try await wait("all of it") { self.pane(new.slot, rig).typed == "ls" }
    }

    func testAPaneThatIsPulledInWhileASplitIsMade() async throws {
        for isPreview in [true, false] {
            let rig = try await start(), pool = rig.main.tabPool, note = isPreview ? "preview" : "tab"
            if isPreview {
                pool.closeTab(id: try XCTUnwrap(pool.activeTabID))
                rig.stage.previewTmuxItem(rig.item("p-1"))
                try await waitUntilFinished(rig)
            }
            let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
            type("ls", new.slot)
            pool.dockPane(item: rig.item("p-2"), position: .right, in: try XCTUnwrap(pool.activeTabID))
            let tab = try XCTUnwrap(pool.activeTab)
            XCTAssertEqual(tab.dockedSlots.count, 3, note)
            pool.finish(new, paneID: "p-9")
            XCTAssertEqual(new.slot.target.key, "host-p-1:p-9", note)
            // This was asked before the pane was there.
            tell(rig, ["host-p-1": [rig.item("p-1")], "host-p-2": [rig.item("p-2")]])
            XCTAssertEqual(tab.dockedSlots.count, 3, note)
            try await wait("it is connected") { !new.slot.isLoading }
            pane(new.slot, rig).write(reads)
            try await wait("all of it") { self.pane(new.slot, rig).typed == "ls" }
            XCTAssertEqual(pane(new.slot, rig).typed, "ls", note)
        }
    }

    // MARK: - Panes that go meanwhile

    func testARefusedSplitWhoseTabHasLostItsFirstPane() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        tell(rig, beside(.leaf(paneId: "p-1"), .leaf(paneId: "p-2")))
        let first = try XCTUnwrap(tab.tmuxPaneSlots["p-1"] as? AxonTerminalSlot), second = try XCTUnwrap(tab.tmuxPaneSlots["p-2"] as? AxonTerminalSlot)
        pool.focusTmuxPane(paneID: "p-1", in: tab.id)
        let new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
        first.onExit?(0)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, new.id)
        pool.finish(new, paneID: nil)
        XCTAssertEqual(tab.paneCount, 1)
        XCTAssertTrue(pool.activeSlot(for: tab) === second, "the one that is left")
        XCTAssertEqual(tab.itemKey, "host-p-1:p-2")
        XCTAssertTrue(second.isRunning)
        XCTAssertFalse(new.slot.isRunning)
        tell(rig, ["host-p-1": [item("p-2", rig)]])
        XCTAssertEqual(pool.tabs.count, 1)
    }

    func testARefusedSplitThatIsAllThatIsLeft() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        let first = try XCTUnwrap(tab.tmuxSlot as? AxonTerminalSlot), new = try XCTUnwrap(pool.beginAxonSplit(axis: .horizontal))
        first.onExit?(0)
        pool.finish(new, paneID: nil)
        XCTAssertEqual(pool.tabs.count, 0)
        XCTAssertFalse(new.slot.isRunning)
    }

    func testTwoClosedInARowDoNotComeBack() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        tell(rig, whole)
        for pane in ["p-3", "p-2"] {
            pool.focusTmuxPane(paneID: pane, in: tab.id)
            pool.takeOut(pane, of: tab, within: .seconds(5))
        }
        XCTAssertEqual(tab.paneCount, 1)
        // The host has closed none of them yet, then the first.
        tell(rig, whole)
        XCTAssertEqual(tab.paneCount, 1)
        tell(rig, beside(.leaf(paneId: "p-1"), .leaf(paneId: "p-2")))
        XCTAssertEqual(tab.paneCount, 1)
        pool.finishTakingOut("p-2", of: tab, isClosed: false)
        tell(rig, beside(.leaf(paneId: "p-1"), .leaf(paneId: "p-2")))
        XCTAssertEqual(tab.paneCount, 2, "that one is still there")
    }

    /// The list of agents comes before the layout, and both say that the first pane is gone.
    func testTheHostHearsWhereTheFocusWent() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        // Both of the others are beside the first one, and the lower one was used last.
        let right = beside(.leaf(paneId: "p-2"), .leaf(paneId: "p-3"), .vertical)
        tell(rig, beside(.leaf(paneId: "p-1"), right))
        pool.focusTmuxPane(paneID: "p-3", in: tab.id)
        pool.focusTmuxPane(paneID: "p-1", in: tab.id)
        try await sleep(50)
        var told: [String] = []
        pool.onFocusAxonPane = { told.append($0) }
        tell(rig, ["host-p-1": [item("p-2", rig), item("p-3", rig)]])
        tell(rig, right, focused: "p-2")
        let next = try XCTUnwrap(tab.tmuxSplitTree?.focusedPaneID)
        XCTAssertEqual(next, "p-3")
        try await sleep(50)
        XCTAssertEqual(told, ["host-p-1:p-3"])
        XCTAssertEqual(pool.heir(of: "host-p-1:p-1"), "host-p-1:p-3")
    }

    func testTheHeirOfAPaneOfAnotherHost() async throws {
        let rig = try await start(), pool = rig.main.tabPool
        rig.take(.split)
        try await waitUntilFinished(rig)
        rig.slot("p-2").onExit?(0)
        XCTAssertEqual(pool.heir(of: "host-p-2:p-2"), "host-p-1:p-1")
    }

    // MARK: - What the host is asked

    private func startWithDoor(_ answer: @escaping (String) -> (after: Double, status: Int, body: String)) async throws -> Rig {
        let rig = try await start()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Door.self]
        Door.asked = []
        Door.answer = answer
        rig.main.appState.axonClient = AxonControlClient(
            endpoint: .remote(baseURL: URL(string: "http://127.0.0.1:1")!, token: "t", deviceID: "d"), session: URLSession(configuration: configuration)
        )
        return rig
    }

    func testASplitOfAPaneThatWasRefusedIsNotAskedFor() async throws {
        let rig = try await startWithDoor { $0.contains("/split") ? (0.05, 500, #"{"error":{"message":"no"}}"#) : (0, 404, "{}") }
        rig.main.performSplit(axis: .horizontal)
        rig.main.performSplit(axis: .vertical)
        XCTAssertEqual(rig.main.tabPool.activeTab?.paneCount, 3)
        try await wait("both are gone") { rig.main.tabPool.activeTab?.paneCount == 1 }
        try await sleep(200)
        XCTAssertEqual(Door.asked.filter { $0.contains("/split") }, ["POST /v1/panes/host-p-1:p-1/split"])
        XCTAssertTrue(rig.main.window?.firstResponder === rig.slot("p-1").terminalView)
    }

    /// Each only after the one before it.
    func testTheHostIsAskedOneAfterTheOther() async throws {
        nonisolated(unsafe) var number = 7
        let rig = try await startWithDoor { asked in
            guard asked.hasPrefix("POST"), asked.contains("/split") else { return (0.05, 200, "{}") }
            number += 1
            return (0.05, 200, #"{"paneKey":"host-p-1:p-\#(number)"}"#)
        }
        let pool = rig.main.tabPool
        rig.main.performSplit(axis: .horizontal)
        let first = try XCTUnwrap(pool.activeTab?.newAxonPanes.first)
        rig.main.performSplit(axis: .vertical)
        pool.focusTmuxPane(paneID: first.id, in: try XCTUnwrap(pool.activeTabID))
        rig.main.closeActiveSplitPane()
        try await wait("all of them") { Door.asked.contains { $0.hasPrefix("DELETE") } }
        try await sleep(200)
        XCTAssertEqual(Door.asked.filter { $0.contains("/split") }, ["POST /v1/panes/host-p-1:p-1/split", "POST /v1/panes/host-p-1:p-8/split", "DELETE /v1/panes/host-p-1:p-8/split"])
        XCTAssertFalse(Door.asked.contains { $0.contains("new-") }, "\(Door.asked)")
    }

    /// The sidebar ends one pane. The others of its tab stay, also when it is the one that the tab goes by.
    func testEndingOnePaneFromTheSidebar() async throws {
        let rig = try await start(), pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        tell(rig, whole)
        let other = try XCTUnwrap(tab.tmuxPaneSlots["p-3"])
        for (key, left) in [("p-1", ["p-2", "p-3"]), ("p-2", ["p-3"])] {
            rig.stage.closeTabs(matchingItemKey: "host-p-1:\(key)")
            XCTAssertEqual(tab.tmuxSplitTree?.paneIDs ?? [tab.item?.pane.paneID ?? ""], left)
            XCTAssertEqual(pool.tabs.count, 1, key)
        }
        XCTAssertTrue(pool.activeSlot(for: tab) === other)
        rig.stage.closeTabs(matchingItemKey: "host-p-1:p-3")
        XCTAssertEqual(pool.tabs.count, 0)
    }

    /// Dragged far beyond the edge, it stays where the panes have room, and comes back with the mouse.
    func testADividerLeavesRoomOnBothSides() async throws {
        let rig = try await start()
        rig.take(.split)
        try await waitUntilFinished(rig)
        func find(in view: NSView) -> NSView? { view.subviews.lazy.compactMap { $0.accessibilityRole() == .splitter && !$0.isHiddenOrHasHiddenAncestor ? $0 : find(in: $0) }.first }
        let divider = try XCTUnwrap(find(in: rig.stage.view)), start = divider.convert(NSPoint(x: divider.bounds.midX, y: 100), to: nil)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: 0, windowNumber: divider.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        divider.mouseDown(with: try event(.leftMouseDown, start.x))
        for x in [-3000, 5000] as [CGFloat] {
            divider.mouseDragged(with: try event(.leftMouseDragged, x))
            XCTAssertGreaterThan(rig.divider, 0.02, "\(x)")
            XCTAssertLessThan(rig.divider, 0.98, "\(x)")
            for name in ["p-1", "p-2"] { XCTAssertGreaterThan(rig.slot(name).nsView?.bounds.width ?? 0, 20, "\(name) at \(x)") }
        }
        divider.mouseDragged(with: try event(.leftMouseDragged, start.x))
        XCTAssertEqual(rig.divider, 0.5, accuracy: 0.01)
        divider.mouseUp(with: try event(.leftMouseUp, start.x))
    }

    // MARK: - The picture from before

    func testCopyModeAndTheMouseAreNotBehindAPicture() async throws {
        let rig = try await start(.init(late: 400))
        rig.take(.split)
        let card = try XCTUnwrap(rig.held.first), slot = rig.slot("p-1")
        guard card.picture.isHolding else { throw XCTSkip("nothing is drawn while the display is off") }
        slot.beginCopyMode(ansi: "old\nlines\n") { rig.main.themeRegistry.activePalette }
        XCTAssertFalse(card.picture.isHolding)
        slot.endCopyMode()
        try await waitUntilFinished(rig)
        rig.take(.close)
        XCTAssertTrue(card.picture.isHolding)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 400, y: 300), modifierFlags: [], timestamp: 0, windowNumber: card.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        slot.terminalView.mouseDown(with: event)
        XCTAssertFalse(card.picture.isHolding)
    }

    /// A tab that is still on its way out does not lie over a split.
    func testASplitWhileTheTabBeforeGoesOut() async throws {
        for isSplit in [false, true] {
            let rig = try await start(), pool = rig.main.tabPool
            rig.stage.commitTmuxItem(rig.item("p-5"))
            if isSplit {
                pool.dockPane(item: rig.item("p-6"), position: .right, in: try XCTUnwrap(pool.activeTabID))
                rig.stage.refreshUI()
            }
            try await waitUntilFinished(rig)
            // It has come in itself by then.
            try await sleep(500)
            XCTAssertEqual(pool.tabs.count, 2)
            func others() -> [String] {
                let shown = Set(pool.activeSurfaceSlots().map(\.id))
                func cards(in view: NSView) -> [PaneCard] { view.subviews.flatMap { ($0 as? PaneCard).map { [$0] } ?? cards(in: $0) } }
                return cards(in: rig.stage.view).filter { !shown.contains($0.slot.id) && !$0.isHiddenOrHasHiddenAncestor }.map(\.slot.title).sorted()
            }
            rig.stage.activateTab(id: pool.tabs[0].id, focusTerminal: true)
            try await sleep(20)
            XCTAssertEqual(others().count, isSplit ? 2 : 1, "it is still on its way out")
            rig.take(.split)
            XCTAssertEqual(others(), [], isSplit ? "a split tab" : "one pane")
            try await sleep(300)
            XCTAssertEqual(others(), [])
            XCTAssertEqual(rig.slots.count, 2)
        }
    }

    // MARK: - A phone

    /// It has just taken the size, and nobody has said so here yet.
    func testAPaneThatComesBackWhileThePhoneTakesIt() async throws {
        for ms in [20, 60] {
            let rig = try await start()
            rig.take(.split)
            try await waitUntilFinished(rig)
            rig.main.toggleActiveSplitZoom()
            try await waitUntilFinished(rig)
            // p-1 is behind p-2 now.
            let pane = rig.pane("p-1"), slot = rig.slot("p-1"), size = rig.size("p-1")
            pane.plan.late = Double(ms)
            pane.phoneTakes([50, 20])
            XCTAssertEqual(slot.serverViewportSize.map { [$0.columns, $0.rows] }, size)
            rig.main.toggleActiveSplitZoom()
            try await sleep(900)
            XCTAssertEqual(pane.size, size, "\(ms) ms")
            pane.phoneTakes([50, 20])
            try await sleep(900)
            XCTAssertEqual(pane.size, [50, 20], "and now it is their turn")
        }
    }

    /// It lies over the pane that loads, also when that moves.
    func testTheNoteOfLoadingMovesWithItsPane() async throws {
        let rig = try await start()
        rig.factory.plan.firstLate = 5000
        rig.take(.split)
        let slot = rig.slot("p-2")
        func note(in view: NSView) -> NSView? { view.subviews.lazy.compactMap { String(describing: Swift.type(of: $0)).contains("LoadingOverlay") ? $0 : note(in: $0) }.first }
        func note() -> NSView? { note(in: rig.stage.view) }
        func isOverIt() -> Bool {
            guard let note = note(), let card = sequence(first: slot.nsView, next: { $0?.superview }).compactMap({ $0 as? PaneCard }).first else { return false }
            let a = note.convert(note.bounds, to: nil), b = card.convert(card.bounds, to: nil)
            return abs(a.minX - b.minX) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
        }
        try await wait("the note") { note()?.isHidden == false }
        XCTAssertTrue(isOverIt())
        rig.setDivider(to: 0.3)
        rig.main.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(isOverIt(), "after the divider")
        rig.main.window?.setContentSize(NSSize(width: 900, height: 600))
        rig.main.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(isOverIt(), "after the window")
    }
}
