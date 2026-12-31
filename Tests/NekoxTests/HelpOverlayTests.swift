import AppKit
@testable import Nekox
import XCTest

@MainActor
final class HelpOverlayTests: XCTestCase {
    func testEveryShortcutOfTheSettingsIsListedOnce() {
        let listed = HelpOverlayView.globalGroups.flatMap(\.actions)
        XCTAssertEqual(Set(listed), Set(ShortcutActionID.allCases))
        XCTAssertEqual(listed.count, Set(listed).count)
        for group in HelpOverlayView.globalGroups {
            XCTAssertTrue(group.actions.allSatisfy { $0.category == group.category })
        }
    }

    func testChangedShortcutIsShown() {
        func keys(_ registry: ShortcutRegistry) -> [String] {
            HelpOverlayView.globalSections(shortcuts: registry).flatMap(\.rows).flatMap(\.keys)
        }
        let action = ShortcutActionID.focusSidebar
        XCTAssertTrue(keys(.empty).contains(action.defaultBinding.displayString))
        XCTAssertTrue(keys(.empty).contains("⌥H"))
        let changed = keys(ShortcutRegistry(configMap: [action.rawValue: "cmd+shift+u"]))
        XCTAssertTrue(changed.contains("⇧⌘U"))
        let copy = HelpOverlayView.overlaySection(shortcuts: ShortcutRegistry(configMap: ["copy_pane_id": "cmd+shift+j"])).rows.flatMap(\.keys)
        XCTAssertTrue(copy.contains("⇧⌘J"))
        XCTAssertFalse(copy.contains("⌘Y"))
        let taken = HelpOverlayView.overlaySection(shortcuts: ShortcutRegistry(configMap: ["copy_pane_id": "cmd+left"])).rows.flatMap(\.keys)
        XCTAssertFalse(taken.contains("⌘←"))
        // The global search scrolls with it.
        let old = L10n.shared.language
        defer { L10n.shared.language = old }
        L10n.shared.language = .en
        let half = HelpOverlayView.overlaySection(shortcuts: ShortcutRegistry(configMap: ["copy_pane_id": "ctrl+d"])).rows.map(\.text)
        XCTAssertTrue(half.contains("Quick Jump: Copy the ID"))
        XCTAssertTrue(HelpOverlayView.overlaySection(shortcuts: .empty).rows.map(\.text).contains("Quick Jump, Global Search: Copy the ID"))
        XCTAssertFalse(changed.contains(action.defaultBinding.displayString))
    }

    /// Every action a key of the sidebar has is reached by a key in the help, and every key in the help does something.
    func testSidebarKeysMatchTheRouter() {
        func action(_ key: String) -> FocusAction? {
            let named: [String: (code: UInt16, chars: String)] = [
                "↓": (125, ""), "↑": (126, ""), "←": (123, ""), "→": (124, ""), "↵": (36, "\r"), "Tab": (48, "\t"), "Space": (49, " "),
            ]
            var flags: NSEvent.ModifierFlags = []
            var chars = key, code = UInt16.max
            if let special = named[key] {
                (code, chars) = special
            } else if key == "1–9" {
                chars = "1"
            } else if key.hasPrefix("⌃") {
                flags = .control
                chars = String(key.dropFirst())
            } else if key == "?" || key != key.lowercased() {
                flags = .shift
            }
            return FocusRouter.matchSidebarAction(KeyEventSnapshot(
                keyCode: code, modifierFlags: flags, charactersIgnoringModifiers: chars, characters: chars
            ))
        }
        let keys = HelpOverlayView.sidebarSections.flatMap(\.rows).flatMap(\.keys)
        XCTAssertEqual(keys.count, Set(keys).count)
        for key in keys { XCTAssertNotNil(action(key), key) }

        let shown = keys.compactMap(action)
        for character in "abcdefghijklmnopqrstuvwxyz1/[]=\\ \t" {
            if let reached = action(String(character)) { XCTAssertTrue(shown.contains(reached), "\(character)") }
            if character.isLetter, let reached = action(character.uppercased()) { XCTAssertTrue(shown.contains(reached), character.uppercased()) }
        }
    }
}
