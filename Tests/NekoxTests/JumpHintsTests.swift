import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Nekox

@MainActor
final class JumpHintsTests: XCTestCase {
    private func press(_ code: Int, _ mods: NSEvent.ModifierFlags = []) -> KeyEventSnapshot {
        KeyEventSnapshot(keyCode: UInt16(code), modifierFlags: mods)
    }

    func testLabelsAreUniqueTwoLetterAndLeaveOptionHAndL() throws {
        for count in [1, 7, 49, 50, 300] {
            let ids = (0 ..< count).map { "row\($0)" }
            let hints = try XCTUnwrap(JumpHints(rowIDs: ids))
            let labels = ids.compactMap { hints.label(for: $0) }
            XCTAssertEqual(Set(labels).count, count)
            XCTAssertTrue(labels.allSatisfy { $0.count == 2 && !$0.contains("h") && !$0.contains("l") })
        }
        XCTAssertNil(JumpHints(rowIDs: []))
    }

    func testFirstLetterNarrowsAndSecondJumps() throws {
        let ids = (0 ..< 10).map { "row\($0)" }
        var hints = try XCTUnwrap(JumpHints(rowIDs: ids))
        XCTAssertEqual(hints.label(for: "row8"), "ss")
        XCTAssertEqual(hints.type("s"), .typed)
        XCTAssertEqual(hints.label(for: "row8"), "s")
        XCTAssertNil(hints.label(for: "row0"))
        XCTAssertEqual(hints.type("s"), .jump(rowID: "row8"))

        var miss = try XCTUnwrap(JumpHints(rowIDs: ids))
        XCTAssertEqual(miss.type("q"), .cancelled)
    }

    private func makeNav() -> SidebarNavigationModel {
        let nav = SidebarNavigationModel()
        let items = ["a", "b"].map { id in
            ProjectedItem(
                item: AgentItem(key: "m:\(id)", pane: PaneInfo(hostID: "m", paneID: id, windowName: id), provider: .claude, state: .idle),
                isPinned: true
            )
        }
        nav.sync(with: SidebarProjection(
            allItems: items.map(\.item), filteredItems: items, visibleItems: items, pinnedItems: items, unreadItems: [],
            hostGroups: [], statusGroups: [], hasWaitingUnread: false, hiddenItemCount: 0
        ))
        return nav
    }

    func testKeysJumpWithAndWithoutOptionHeld() throws {
        for mods in [NSEvent.ModifierFlags.option, []] {
            let nav = makeNav()
            nav.toggleJumpHints()
            XCTAssertEqual(nav.handleJumpKey(press(kVK_ANSI_A, mods)), SidebarNavigationCommand.none)
            guard case let .commitAndFocus(item)? = nav.handleJumpKey(press(kVK_ANSI_S, mods)) else {
                return XCTFail("expected a jump")
            }
            XCTAssertEqual(item.key, "m:b")
            XCTAssertNil(nav.jumpHints)
        }
    }

    func testOtherKeysHideTheLabels() {
        let cases: [(KeyEventSnapshot, Bool)] = [
            (press(kVK_Escape), true),
            (press(kVK_ANSI_X), true), // would send Escape to the agent
            (press(kVK_ANSI_L, .option), false),
            (press(kVK_ANSI_K, .command), false),
            (press(kVK_DownArrow), false),
        ]
        for (key, swallowed) in cases {
            let nav = makeNav()
            nav.toggleJumpHints()
            XCTAssertEqual(nav.handleJumpKey(key) != nil, swallowed, "\(key.keyCode)")
            XCTAssertNil(nav.jumpHints)
        }
        let nav = makeNav()
        XCTAssertNil(nav.handleJumpKey(press(kVK_ANSI_A)))
        nav.toggleJumpHints()
        nav.toggleJumpHints()
        XCTAssertNil(nav.jumpHints)
    }

    func testOnlyOptionAloneInTheSidebarShowsLabels() {
        let router = FocusRouter(initialZone: .sidebar) { _ in }
        var presses = 0
        router.onSidebarOptionPress = { presses += 1 }
        router.handleModifiers(.option)
        router.handleModifiers([])
        XCTAssertEqual(presses, 1)
        router.handleModifiers(.command)
        router.handleModifiers([.command, .option])
        router.handleModifiers(.option)
        router.handleModifiers([])
        XCTAssertEqual(presses, 1, "Option was part of a Command shortcut")
        router.zone = .terminal
        router.handleModifiers(.option)
        XCTAssertEqual(presses, 1)
    }
}
