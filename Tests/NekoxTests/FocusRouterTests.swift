import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

final class FocusRouterTests: XCTestCase {
    private func snap(
        _ keyCode: Int,
        mods: NSEvent.ModifierFlags = [],
        charsIgnoringMods: String? = nil,
        chars: String? = nil
    ) -> KeyEventSnapshot {
        KeyEventSnapshot(
            keyCode: UInt16(keyCode),
            modifierFlags: mods,
            charactersIgnoringModifiers: charsIgnoringMods,
            characters: chars
        )
    }

    func testGlobalShortcutsFireInBothZones() {
        let cases: [(KeyEventSnapshot, FocusAction)] = [
            (snap(kVK_ANSI_H, mods: [.option], charsIgnoringMods: "h"), .focusSidebar),
            (snap(kVK_ANSI_H, mods: [.control, .shift], charsIgnoringMods: "H"), .focusSidebar),
            (snap(kVK_ANSI_L, mods: [.option], charsIgnoringMods: "l"), .focusTerminal),
            (snap(kVK_ANSI_L, mods: [.control, .shift], charsIgnoringMods: "L"), .focusTerminal),
            (snap(kVK_ANSI_B, mods: [.command], charsIgnoringMods: "b"), .toggleZenMode),
            (snap(kVK_ANSI_Backslash, mods: [.option], charsIgnoringMods: "\\"), .toggleZenMode),
            (snap(kVK_ANSI_LeftBracket, mods: [.option], charsIgnoringMods: "["), .shrinkSidebar),
            (snap(kVK_ANSI_RightBracket, mods: [.option], charsIgnoringMods: "]"), .widenSidebar),
            (snap(kVK_ANSI_Equal, mods: [.option], charsIgnoringMods: "="), .resetSidebarWidth),
            (snap(kVK_ANSI_T, mods: [.command], charsIgnoringMods: "t"), .newLocalTab),
            (snap(kVK_ANSI_W, mods: [.command], charsIgnoringMods: "w"), .closeCurrentPaneOrTab),
            (snap(kVK_ANSI_LeftBracket, mods: [.command, .shift], charsIgnoringMods: "{"), .previousTab),
            (snap(kVK_ANSI_RightBracket, mods: [.command, .shift], charsIgnoringMods: "}"), .nextTab),
            (snap(kVK_ANSI_D, mods: [.command], charsIgnoringMods: "d"), .splitHorizontal),
            (snap(kVK_ANSI_D, mods: [.command, .shift], charsIgnoringMods: "D"), .splitVertical),
            (snap(kVK_ANSI_Q, mods: [.command], charsIgnoringMods: "q"), .quitApp),
        ]

        for (event, expected) in cases {
            XCTAssertEqual(FocusRouter.route(event, zone: .sidebar), expected)
            XCTAssertEqual(FocusRouter.route(event, zone: .terminal), expected)
        }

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
            let s = snap(code, mods: [.command], charsIgnoringMods: ch)
            XCTAssertEqual(FocusRouter.route(s, zone: .sidebar), .selectTab(expectedIndex))
            XCTAssertEqual(FocusRouter.route(s, zone: .terminal), .selectTab(expectedIndex))
        }
    }

    func testSidebarNavigationIsImmuneToChineseIME() {
        // Simulates active Chinese IME where `characters` is a CJK glyph ("我"),
        // even when `charactersIgnoringModifiers` is nil or also non-ASCII.
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_J, mods: [], charsIgnoringMods: "j", chars: "我"), zone: .sidebar),
            .sidebarMoveDown
        )
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_J, mods: [], charsIgnoringMods: nil, chars: "我"), zone: .sidebar),
            .sidebarMoveDown
        )

        let imeCases: [(Int, NSEvent.ModifierFlags, FocusAction)] = [
            (kVK_ANSI_J, [], .sidebarMoveDown),
            (kVK_DownArrow, [], .sidebarMoveDown),
            (kVK_ANSI_K, [], .sidebarMoveUp),
            (kVK_UpArrow, [], .sidebarMoveUp),
            (kVK_ANSI_G, [], .sidebarJumpTop),
            (kVK_ANSI_G, [.shift], .sidebarJumpBottom),
            (kVK_Return, [], .sidebarOpenOrToggle),
            (kVK_ANSI_KeypadEnter, [], .sidebarOpenOrToggle),
            (kVK_ANSI_L, [], .sidebarCommitAndFocus),
            (kVK_ANSI_T, [], .sidebarOpenInBackground),
            (kVK_RightArrow, [], .sidebarRight),
            (kVK_Space, [], .sidebarToggleCollapse),
            (kVK_ANSI_Z, [], .sidebarToggleCollapse),
            (kVK_LeftArrow, [], .sidebarLeft),
            (kVK_ANSI_Z, [.shift], .sidebarToggleCollapseAll),
            (kVK_ANSI_P, [], .sidebarTogglePin),
            (kVK_ANSI_R, [.control], .sidebarForceRefresh),
            (kVK_Tab, [], .sidebarNextAttention),
            (kVK_ANSI_A, [], .sidebarFilterAll),
            (kVK_ANSI_S, [], .sidebarToggleBareShells),
            (kVK_ANSI_B, [], .sidebarFilterWaiting),
            (kVK_ANSI_W, [], .sidebarFilterRunning),
            (kVK_ANSI_I, [], .sidebarFilterIdle),
            (kVK_ANSI_F, [], .sidebarCycleHostFilter),
            (kVK_ANSI_O, [], .sidebarToggleGrouping),
            (kVK_ANSI_LeftBracket, [], .sidebarShrinkWidth),
            (kVK_ANSI_RightBracket, [], .sidebarWidenWidth),
            (kVK_ANSI_Equal, [], .sidebarResetWidth),
            (kVK_ANSI_Backslash, [], .sidebarCollapseZen),
            (kVK_ANSI_Q, [], .sidebarQuit),
            (kVK_ANSI_1, [], .sidebarDirectSelect(0)),
            (kVK_ANSI_9, [], .sidebarDirectSelect(8)),
        ]

        for (code, mods, expected) in imeCases {
            let s = snap(code, mods: mods, charsIgnoringMods: nil, chars: "我")
            XCTAssertEqual(FocusRouter.route(s, zone: .sidebar), expected)
        }
    }

    func testTerminalZonePassesThroughAllNonGlobalKeys() {
        // F8
        XCTAssertNil(FocusRouter.route(snap(kVK_F8), zone: .terminal))
        XCTAssertNil(FocusRouter.route(snap(kVK_F8, mods: [.shift]), zone: .terminal))

        // Ctrl+Option+H/J/K/L and Ctrl+Option+V/S (reserved for user tmux)
        let ctrlOpt: NSEvent.ModifierFlags = [.control, .option]
        for (code, ch) in [
            (kVK_ANSI_H, "h"),
            (kVK_ANSI_J, "j"),
            (kVK_ANSI_K, "k"),
            (kVK_ANSI_L, "l"),
            (kVK_ANSI_V, "v"),
            (kVK_ANSI_S, "s"),
        ] {
            XCTAssertNil(FocusRouter.route(snap(code, mods: ctrlOpt, charsIgnoringMods: ch), zone: .terminal))
        }

        // Cmd+C / Cmd+V (handled directly by TerminalView)
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_C, mods: [.command], charsIgnoringMods: "c"), zone: .terminal))
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_V, mods: [.command], charsIgnoringMods: "v"), zone: .terminal))

        // Sidebar single keys must never trigger when terminal is focused.
        for (code, mods, ch) in [
            (kVK_ANSI_J, NSEvent.ModifierFlags(), "j"),
            (kVK_ANSI_K, [], "k"),
            (kVK_ANSI_L, [], "l"),
            (kVK_ANSI_T, [], "t"),
            (kVK_ANSI_P, [], "p"),
            (kVK_ANSI_Q, [], "q"),
            (kVK_ANSI_1, [], "1"),
            (kVK_Tab, [], "\t"),
            (kVK_ANSI_R, [.control], "r"),
            (kVK_ANSI_Z, [.shift], "Z"),
        ] {
            XCTAssertNil(FocusRouter.route(snap(code, mods: mods, charsIgnoringMods: ch), zone: .terminal))
        }

        // Extra modifiers on global keys must pass through.
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_T, mods: [.command, .control], charsIgnoringMods: "t"), zone: .terminal))
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_D, mods: [.command, .option], charsIgnoringMods: "d"), zone: .terminal))
    }

    func testOverlayZoneOnlyAllowsGlobalHotkeys() {
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_J, mods: [], charsIgnoringMods: "j"), zone: .overlay(.search)))
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_H, mods: [.option], charsIgnoringMods: "h"), zone: .overlay(.search)),
            .focusSidebar
        )
    }
}
