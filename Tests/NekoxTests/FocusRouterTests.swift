import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

final class FocusRouterTests: XCTestCase {
    private func snap(
        _ keyCode: Int,
        mods: NSEvent.ModifierFlags = [],
        chars: String? = nil
    ) -> KeyEventSnapshot {
        KeyEventSnapshot(
            keyCode: UInt16(keyCode),
            modifierFlags: mods,
            charactersIgnoringModifiers: chars
        )
    }

    func testInterceptsM1Shortcuts() {
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_T, mods: [.command], chars: "t")), .newLocalTab)
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_W, mods: [.command], chars: "w")), .closeCurrentPaneOrTab)
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_LeftBracket, mods: [.command, .shift], chars: "{")), .previousTab)
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_RightBracket, mods: [.command, .shift], chars: "}")), .nextTab)
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_D, mods: [.command], chars: "d")), .splitHorizontal)
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_D, mods: [.command, .shift], chars: "D")), .splitVertical)
        XCTAssertEqual(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_Q, mods: [.command], chars: "q")), .quitApp)

        let numberKeys: [(Int, String, Int)] = [
            (kVK_ANSI_1, "1", 0),
            (kVK_ANSI_2, "2", 1),
            (kVK_ANSI_3, "3", 2),
            (kVK_ANSI_4, "4", 3),
            (kVK_ANSI_5, "5", 4),
            (kVK_ANSI_6, "6", 5),
            (kVK_ANSI_7, "7", 6),
            (kVK_ANSI_8, "8", 7),
            (kVK_ANSI_9, "9", 8),
        ]
        for (code, ch, expectedIndex) in numberKeys {
            XCTAssertEqual(
                FocusRouter.matchM1Shortcut(snap(code, mods: [.command], chars: ch)),
                .selectTab(expectedIndex)
            )
        }
    }

    func testNeverSwallowsTerminalOrTmuxKeys() {
        // F8
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_F8, mods: [])))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_F8, mods: [.shift])))

        // Ctrl+Option+H/J/K/L and Ctrl+Option+V/S
        let ctrlOpt: NSEvent.ModifierFlags = [.control, .option]
        for (code, ch) in [
            (kVK_ANSI_H, "h"),
            (kVK_ANSI_J, "j"),
            (kVK_ANSI_K, "k"),
            (kVK_ANSI_L, "l"),
            (kVK_ANSI_V, "v"),
            (kVK_ANSI_S, "s"),
        ] {
            XCTAssertNil(FocusRouter.matchM1Shortcut(snap(code, mods: ctrlOpt, chars: ch)))
        }

        // Plain Vim / typing keys
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_J, mods: [], chars: "j")))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_K, mods: [], chars: "k")))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_T, mods: [], chars: "t")))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_D, mods: [], chars: "d")))

        // Option+H / Option+L (not intercepted in M1)
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_H, mods: [.option], chars: "h")))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_L, mods: [.option], chars: "l")))

        // Cmd+C / Cmd+V (handled directly by AppTerminalView)
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_C, mods: [.command], chars: "c")))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_V, mods: [.command], chars: "v")))

        // Cmd+Ctrl+T or Cmd+Option+D must pass through
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_T, mods: [.command, .control], chars: "t")))
        XCTAssertNil(FocusRouter.matchM1Shortcut(snap(kVK_ANSI_D, mods: [.command, .option], chars: "d")))
    }
}
