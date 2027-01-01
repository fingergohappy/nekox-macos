import AppKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// A terminal that is closed leaves nothing behind. Each that stayed would keep its pictures too, which is up to 30 MB.
///
/// The app empties its autorelease pool with every event. A test takes none, so a terminal that was in a window in front stays in the
/// pool of the test until the end. That is why these are not `async`, and why every step here has a pool of its own.
final class TerminalReleaseTests: SplitTestCase {
    private final class Weak {
        weak var it: AnyObject?
        let name: String
        init(_ it: AnyObject?, _ name: String) { (self.it, self.name) = (it, name) }
    }

    private var closed: [Weak] = []

    private func step<T>(for seconds: Double = 0.1, _ body: () throws -> T) rethrows -> T {
        try autoreleasepool {
            let result = try body()
            let end = Date.now + seconds
            while Date.now < end { RunLoop.main.run(mode: .default, before: min(end, Date.now + 0.02)) }
            return result
        }
    }

    private func wait(_ what: String, seconds: Double = 5, until condition: () -> Bool) {
        let end = Date.now + seconds
        while Date.now < end, !step(for: 0.02, condition) {}
        XCTAssertTrue(autoreleasepool(invoking: condition), what)
    }

    private func note(_ slot: any SurfaceSlotHandle, _ name: String) {
        closed.append(Weak(slot, "\(name): slot"))
        closed.append(Weak((slot as? LocalTerminalSlot)?.terminalView ?? (slot as? AxonTerminalSlot)?.terminalView, "\(name): terminal"))
        XCTAssertNotNil(closed.last?.it)
    }

    private func assertAllGone(file: StaticString = #filePath, line: UInt = #line) {
        func left() -> [String] { closed.filter { $0.it != nil }.map(\.name) }
        let end = Date.now + 5
        while Date.now < end, !step({ left().isEmpty }) {}
        XCTAssertEqual(autoreleasepool { left() }, [], file: file, line: line)
    }

    private func stage(x: CGFloat = 0) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: x, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // In front of everything, as the window of the user is.
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in window.close() }
        return window
    }

    func testATerminalThatWasInAWindowIsReleased() throws {
        let factory = ShellFactory(), windows = [stage(), stage(x: 100)]
        for name in ["one window", "another window", "a window again"] {
            try step {
                let slot = factory.shell("sleep 30"), view = try XCTUnwrap(slot.nsView)
                note(slot, name)
                view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
                try step(for: 1.2) {
                    windows[0].contentView?.addSubview(view)
                    try slot.start()
                    slot.setVisible(true)
                }
                if name == "another window" { step(for: 0.5) { windows[1].contentView?.addSubview(view) } }
                if name == "a window again" {
                    step(for: 0.3) { view.removeFromSuperview() }
                    step(for: 0.3) { windows[0].contentView?.addSubview(view) }
                }
                XCTAssertTrue(slot.isRunning, name)
                slot.terminate()
                view.removeFromSuperview()
            }
        }
        assertAllGone()
    }

    private func slots(_ tab: ManagedTab) -> [any SurfaceSlotHandle] {
        var all = Array(tab.localSlots.merging(tab.dockedSlots) { one, _ in one }.values)
        if let slot = tab.tmuxSlot, !all.contains(where: { $0.id == slot.id }) { all.append(slot) }
        return all
    }

    /// Everything that happens to a pane in the window: opened, split, zoomed, hidden behind another tab, closed.
    private func useAndClose(isLocal: Bool) throws {
        let rig = try step(for: 0.5) { try Rig(command: isLocal ? "sleep 300" : nil) }
        addTeardownBlock { @MainActor in rig.end() }
        rig.main.window?.orderFrontRegardless()
        for round in 1 ... 3 {
            let tab = try step(for: 0.8) { () -> UUID in
                if isLocal { rig.main.openNewTab() } else { rig.stage.commitTmuxItem(rig.item("p-1")) }
                return try XCTUnwrap(rig.main.tabPool.activeTab).id
            }
            func active() -> ManagedTab? { rig.main.tabPool.tabs.first { $0.id == tab } }
            step(for: 0.8) { rig.take(.split) }
            step {
                let all = active().map(slots) ?? []
                XCTAssertEqual(all.count, 2)
                for (i, slot) in all.enumerated() { note(slot, "round \(round), pane \(i)") }
            }
            step(for: 0.4) { rig.take(.zoom) }
            step(for: 0.4) { rig.take(.unzoom) }
            // Another tab in front, and back.
            let other = try step(for: 0.4) { () -> UUID in
                if isLocal { rig.main.openNewTab() } else { rig.stage.commitTmuxItem(rig.item("p-9")) }
                let other = try XCTUnwrap(rig.main.tabPool.activeTab)
                XCTAssertNotEqual(other.id, tab)
                slots(other).forEach { note($0, "round \(round), other tab") }
                return other.id
            }
            step(for: 0.4) { rig.main.tabPool.closeTab(id: other) }
            step(for: 0.4) { rig.main.tabPool.activateTab(id: tab) }
            step(for: 0.4) { rig.take(.close) }
            step {
                let left = active().map(slots) ?? []
                XCTAssertEqual(left.count, 1)
                for slot in left { XCTAssertTrue(slot.isRunning, "round \(round): what is still open goes on") }
            }
            step(for: 0.4) { rig.main.tabPool.closeTab(id: tab) }
        }
        assertAllGone()
    }

    func testClosedShellsOfTheWindowAreReleased() throws { try useAndClose(isLocal: true) }

    /// A shell that gets a tab of its own, and then a pane of Axon next to it.
    func testAShellThatMovesIsReleased() throws {
        let rig = try step(for: 0.8) { try Rig(command: "sleep 300") }, pool = rig.main.tabPool
        addTeardownBlock { @MainActor in rig.end() }
        rig.main.window?.orderFrontRegardless()
        step(for: 0.8) { rig.take(.split) }
        step(for: 0.8) { _ = pool.moveFocusedLocalPaneToNewTab() }
        XCTAssertEqual(pool.tabs.count, 2)
        step(for: 0.8) { _ = pool.dockPane(item: rig.item("p-2"), position: .right, in: pool.activeTab!.id) }
        step {
            XCTAssertEqual(pool.tabs.map { slots($0).count }.sorted(), [1, 2])
            for slot in pool.tabs.flatMap(slots) {
                XCTAssertTrue(slot.isRunning)
                note(slot, "\(type(of: slot))")
            }
        }
        step(for: 0.8) { rig.take(.close) }
        step { for slot in pool.tabs.flatMap(slots) { XCTAssertTrue(slot.isRunning) } }
        for id in pool.tabs.map(\.id) { step(for: 0.4) { pool.closeTab(id: id) } }
        assertAllGone()
    }

    func testAShellThatEndsByItselfIsReleased() throws {
        let rig = try step(for: 0.5) { try Rig(command: "sleep 1") }
        addTeardownBlock { @MainActor in rig.end() }
        rig.main.window?.orderFrontRegardless()
        step { rig.main.tabPool.tabs.flatMap(slots).forEach { note($0, "the shell") } }
        XCTAssertFalse(closed.isEmpty)
        wait("its tab closes") { rig.main.tabPool.tabs.isEmpty }
        assertAllGone()
    }
    func testClosedPanesOfAxonAreReleased() throws { try useAndClose(isLocal: false) }
}
