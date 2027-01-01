import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

final class FocusRouterTests: XCTestCase {
    private func snap(
        _ keyCode: Int,
        mods: NSEvent.ModifierFlags = [],
        charsIgnoringMods: String? = nil,
        chars: String? = nil,
        hasMarkedText: Bool = false
    ) -> KeyEventSnapshot {
        KeyEventSnapshot(
            keyCode: UInt16(keyCode),
            modifierFlags: mods,
            charactersIgnoringModifiers: charsIgnoringMods,
            characters: chars,
            hasMarkedText: hasMarkedText
        )
    }

    func testGlobalShortcutsFireInBothZones() {
        let cases: [(KeyEventSnapshot, FocusAction)] = [
            (snap(kVK_ANSI_E, mods: [.command], charsIgnoringMods: "e"), .focusSidebar),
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
            (snap(kVK_LeftArrow, mods: [.command, .numericPad, .function]), .previousTab),
            (snap(kVK_RightArrow, mods: [.command, .numericPad, .function]), .nextTab),
            (snap(kVK_ANSI_V, mods: [.control, .option], charsIgnoringMods: "v"), .splitHorizontal),
            (snap(kVK_ANSI_S, mods: [.control, .option], charsIgnoringMods: "s"), .splitVertical),
            (snap(kVK_ANSI_H, mods: [.control, .option], charsIgnoringMods: "h"), .focusSplitLeft),
            (snap(kVK_ANSI_J, mods: [.control, .option], charsIgnoringMods: "j"), .focusSplitDown),
            (snap(kVK_ANSI_K, mods: [.control, .option], charsIgnoringMods: "k"), .focusSplitUp),
            (snap(kVK_ANSI_L, mods: [.control, .option], charsIgnoringMods: "l"), .focusSplitRight),
            (snap(kVK_ANSI_Q, mods: [.control, .option], charsIgnoringMods: "q"), .closeSplitPane),
            (snap(kVK_ANSI_Z, mods: [.control, .option], charsIgnoringMods: "z"), .toggleSplitZoom),
            (snap(kVK_ANSI_P, mods: [.control, .option], charsIgnoringMods: "p"), .pullPane),
            (snap(kVK_ANSI_B, mods: [.control, .option], charsIgnoringMods: "b"), .undockSplitPane),
            (snap(kVK_ANSI_Y, mods: [.command, .option], charsIgnoringMods: "y"), .enterCopyMode),
            (snap(kVK_ANSI_Y, mods: [.control, .option], charsIgnoringMods: "y"), .enterCopyMode),
            (snap(kVK_ANSI_LeftBracket, mods: [.control, .option], charsIgnoringMods: "["), .enterCopyMode),
            (snap(kVK_ANSI_E, mods: [.control, .option], charsIgnoringMods: "e"), .pickText),
            (snap(kVK_ANSI_Y, mods: [.command], charsIgnoringMods: "y"), .copyActivePaneID),
            (snap(kVK_ANSI_F, mods: [.command], charsIgnoringMods: "f"), .openSearchPalette),
            (snap(kVK_ANSI_K, mods: [.command], charsIgnoringMods: "k"), .previousAgent),
            (snap(kVK_ANSI_U, mods: [.command], charsIgnoringMods: "u"), .pageUp),
            (snap(kVK_ANSI_D, mods: [.command], charsIgnoringMods: "d"), .pageDown),
            (snap(kVK_ANSI_F, mods: [.command, .shift], charsIgnoringMods: "F"), .openGlobalSearch),
            (snap(kVK_ANSI_H, mods: [.command, .shift], charsIgnoringMods: "H"), .openSessionHistory),
            (snap(kVK_ANSI_J, mods: [.command], charsIgnoringMods: "j"), .nextAgent),
            (snap(kVK_Tab, mods: [.control], charsIgnoringMods: "\t"), .lastAgent),
            (snap(kVK_ANSI_J, mods: [.command, .shift], charsIgnoringMods: "J"), .openAttentionQueue),
            (snap(kVK_ANSI_Comma, mods: [.command], charsIgnoringMods: ","), .openSettings),
            (snap(kVK_ANSI_Q, mods: [.command], charsIgnoringMods: "q"), .quitApp),
        ]

        for (event, expected) in cases {
            XCTAssertEqual(FocusRouter.route(event, zone: .sidebar), expected)
            XCTAssertEqual(FocusRouter.route(event, zone: .terminal), expected)
        }

        // Esc dismisses Settings overlay while Return stays free for text fields / controls.
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_Escape), zone: .overlay(.settings)),
            .overlayDismiss
        )
        XCTAssertNil(FocusRouter.route(snap(kVK_Return), zone: .overlay(.settings)))

        // Cmd+F also works inside any overlay.
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_F, mods: [.command], charsIgnoringMods: "f"), zone: .overlay(.help)),
            .openSearchPalette
        )
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_F, mods: [.command], charsIgnoringMods: "f"), zone: .overlay(.killConfirm)),
            .openSearchPalette
        )

        // So does Ctrl+Tab, while Tab and Ctrl+Shift+Tab stay what they were.
        for kind in [OverlayKind.search, .renameAgent, .help] {
            XCTAssertEqual(FocusRouter.route(snap(kVK_Tab, mods: [.control], charsIgnoringMods: "\t"), zone: .overlay(kind)), .lastAgent)
        }
        XCTAssertNil(FocusRouter.route(snap(kVK_Tab, charsIgnoringMods: "\t"), zone: .terminal))
        XCTAssertEqual(FocusRouter.route(snap(kVK_Tab, charsIgnoringMods: "\t"), zone: .sidebar), .sidebarNextAttention)
        for zone in [FocusZone.terminal, .sidebar] {
            XCTAssertNil(FocusRouter.route(snap(kVK_Tab, mods: [.control, .shift], charsIgnoringMods: "\u{19}"), zone: zone))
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
            (kVK_Space, [], .sidebarMarkReadOrToggleCollapse),
            (kVK_ANSI_Z, [], .sidebarToggleCollapse),
            (kVK_LeftArrow, [], .sidebarLeft),
            (kVK_ANSI_Z, [.shift], .sidebarToggleCollapseAll),
            (kVK_ANSI_P, [], .sidebarTogglePin),
            (kVK_ANSI_C, [], .sidebarToggleChildren),
            (kVK_ANSI_R, [.control], .sidebarForceRefresh),
            (kVK_Tab, [], .sidebarNextAttention),
            (kVK_ANSI_A, [], .sidebarFilterAll),
            (kVK_ANSI_S, [], .sidebarToggleBareShells),
            (kVK_ANSI_B, [], .sidebarFilterTodo),
            (kVK_ANSI_W, [], .sidebarFilterWorking),
            (kVK_ANSI_F, [], .sidebarCycleHostFilter),
            (kVK_ANSI_O, [], .sidebarToggleGrouping),
            (kVK_ANSI_Slash, [], .sidebarOpenSearch),
            (kVK_ANSI_H, [], .sidebarLeft),
            (kVK_ANSI_X, [.shift], .sidebarHideOrUnhide),
            (kVK_ANSI_U, [], .sidebarUndoHide),
            (kVK_ANSI_H, [.shift], .sidebarTogglePeekHidden),
            (kVK_ANSI_V, [], .sidebarOpenHiddenManager),
            (kVK_ANSI_R, [], .sidebarRenameDisplayName),
            (kVK_ANSI_R, [.shift], .sidebarRenameWindow),
            (kVK_ANSI_N, [], .sidebarNewWindow),
            (kVK_ANSI_N, [.shift], .sidebarNewSession),
            (kVK_ANSI_A, [.shift], .sidebarNewAgent),
            (kVK_ANSI_X, [], .sidebarSendEscape),
            (kVK_ANSI_K, [.shift], .sidebarKillPane),
            (kVK_ANSI_M, [.shift], .sidebarToggleMute),
            (kVK_ANSI_T, [.shift], .sidebarOpenThemePicker),
            (kVK_ANSI_Slash, [.shift], .sidebarToggleHelp),
            (kVK_ANSI_LeftBracket, [], .sidebarShrinkWidth),
            (kVK_ANSI_RightBracket, [], .sidebarWidenWidth),
            (kVK_ANSI_Comma, [.shift], .sidebarShrinkWidth),
            (kVK_ANSI_Period, [.shift], .sidebarWidenWidth),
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

        // Unbound Ctrl+Option keys continue passing through to terminal/tmux.
        let ctrlOpt: NSEvent.ModifierFlags = [.control, .option]
        for (code, ch) in [
            (kVK_ANSI_F, "f"),
            (kVK_ANSI_G, "g"),
            (kVK_ANSI_O, "o"),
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
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_D, mods: [.command, .shift], charsIgnoringMods: "D"), zone: .terminal))
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_P, mods: [.command], charsIgnoringMods: "p"), zone: .terminal))
    }

    func testTextInputOverlayPassesTypingAndIMERespectsMarkedText() {
        let textOverlays: [OverlayKind] = [.search, .globalSearch, .sessionHistory, .renameAgent, .renameWindow, .newSession, .newWindow]
        for kind in textOverlays {
            // Ordinary typing & Chinese IME characters pass through 100%.
            XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_J, mods: [], charsIgnoringMods: "j", chars: "j"), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_H, mods: [], charsIgnoringMods: "h", chars: "我"), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_K, mods: [.shift], charsIgnoringMods: "K", chars: "K"), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_Space, mods: [], charsIgnoringMods: " ", chars: " "), zone: .overlay(kind)))

            // Esc / Enter work when IME is not actively composing.
            XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(kind)), .overlayDismiss)
            XCTAssertEqual(FocusRouter.route(snap(kVK_Return), zone: .overlay(kind)), .overlayConfirm)
            XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_KeypadEnter), zone: .overlay(kind)), .overlayConfirm)

            // When IME has marked text, even Esc / Enter / arrows pass straight through.
            XCTAssertNil(FocusRouter.route(snap(kVK_Escape, hasMarkedText: true), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_Return, hasMarkedText: true), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_UpArrow, hasMarkedText: true), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_DownArrow, hasMarkedText: true), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_Tab, hasMarkedText: true), zone: .overlay(kind)))

            // Global hotkeys still win.
            XCTAssertEqual(
                FocusRouter.route(snap(kVK_ANSI_H, mods: [.option], charsIgnoringMods: "h"), zone: .overlay(kind)),
                .focusSidebar
            )
        }

        // Search & Global Search overlays specifically handle navigation keys.
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(.search)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.search)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, mods: [.control], charsIgnoringMods: "k"), zone: .overlay(.search)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, mods: [.control], charsIgnoringMods: "j"), zone: .overlay(.search)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Tab), zone: .overlay(.search)), .overlayNextChoice)
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(.globalSearch)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.globalSearch)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, mods: [.control], charsIgnoringMods: "k"), zone: .overlay(.globalSearch)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, mods: [.control], charsIgnoringMods: "j"), zone: .overlay(.globalSearch)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(.sessionHistory)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.sessionHistory)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, mods: [.control], charsIgnoringMods: "k"), zone: .overlay(.sessionHistory)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, mods: [.control], charsIgnoringMods: "j"), zone: .overlay(.sessionHistory)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return, mods: [.command]), zone: .overlay(.sessionHistory)), .overlayAlternative)
        XCTAssertNil(FocusRouter.route(snap(kVK_Return, mods: [.command], hasMarkedText: true), zone: .overlay(.sessionHistory)))

        // Non-search text prompts leave arrows/Ctrl+J/Ctrl+K untouched; Tab toggles backend only on .newSession.
        for kind in [OverlayKind.renameAgent, .renameWindow, .newSession, .newWindow] {
            XCTAssertNil(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(kind)))
            XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_J, mods: [.control]), zone: .overlay(kind)))
            if kind == .newSession {
                XCTAssertEqual(FocusRouter.route(snap(kVK_Tab), zone: .overlay(kind)), .overlayToggleSessionBackend)
            } else {
                XCTAssertNil(FocusRouter.route(snap(kVK_Tab), zone: .overlay(kind)))
            }
        }
    }

    func testNonTextOverlaysUseIMEImmuneRouting() {
        // killConfirm
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Y, chars: "我"), zone: .overlay(.killConfirm)), .overlayConfirm)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return, chars: "\r"), zone: .overlay(.killConfirm)), .overlayConfirm)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.killConfirm)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_N, chars: "我"), zone: .overlay(.killConfirm)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Space, chars: " "), zone: .overlay(.killConfirm)), .overlayToggleProcesses)
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_J, chars: "我"), zone: .overlay(.killConfirm)))

        // hiddenManager
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, chars: "我"), zone: .overlay(.hiddenManager)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, chars: "我"), zone: .overlay(.hiddenManager)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_D, chars: "我"), zone: .overlay(.hiddenManager)), .overlayHiddenDelete)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return), zone: .overlay(.hiddenManager)), .overlayHiddenDelete)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_1, chars: "我"), zone: .overlay(.hiddenManager)), .overlayHiddenAddRule(.pane))
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_2, chars: "我"), zone: .overlay(.hiddenManager)), .overlayHiddenAddRule(.session))
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_3, chars: "我"), zone: .overlay(.hiddenManager)), .overlayHiddenAddRule(.host))
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_4, chars: "我"), zone: .overlay(.hiddenManager)), .overlayHiddenAddRule(.provider))
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_C, mods: [.shift], chars: "我"), zone: .overlay(.hiddenManager)), .overlayHiddenClearAll)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.hiddenManager)), .overlayDismiss)

        // help
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Slash, mods: [.shift], chars: "？"), zone: .overlay(.help)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Q, chars: "我"), zone: .overlay(.help)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.help)), .overlayDismiss)

        // themePicker (IME-immune grid navigation)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_H, chars: "我"), zone: .overlay(.themePicker)), .overlayMoveLeft)
        XCTAssertEqual(FocusRouter.route(snap(kVK_LeftArrow), zone: .overlay(.themePicker)), .overlayMoveLeft)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_L, chars: "我"), zone: .overlay(.themePicker)), .overlayMoveRight)
        XCTAssertEqual(FocusRouter.route(snap(kVK_RightArrow), zone: .overlay(.themePicker)), .overlayMoveRight)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, chars: "我"), zone: .overlay(.themePicker)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.themePicker)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, chars: "我"), zone: .overlay(.themePicker)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(.themePicker)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Slash, chars: "、"), zone: .overlay(.themePicker)), .overlayThemeSearch)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return), zone: .overlay(.themePicker)), .overlayConfirm)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_KeypadEnter), zone: .overlay(.themePicker)), .overlayConfirm)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.themePicker)), .overlayDismiss)
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_X, chars: "我"), zone: .overlay(.themePicker)))
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_S, chars: "我"), zone: .overlay(.themePicker)), .overlayThemeSwitchScope)
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_S, chars: "s"), zone: .overlay(.themePickerSearch)))

        // themePickerSearch (text-input safe with IME marked-text guard)
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_J, chars: "j"), zone: .overlay(.themePickerSearch)))
        XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_H, chars: "我"), zone: .overlay(.themePickerSearch)))
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(.themePickerSearch)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.themePickerSearch)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, mods: [.control], charsIgnoringMods: "k"), zone: .overlay(.themePickerSearch)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, mods: [.control], charsIgnoringMods: "j"), zone: .overlay(.themePickerSearch)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Tab), zone: .overlay(.themePickerSearch)), .overlayThemeToggleSearch)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return), zone: .overlay(.themePickerSearch)), .overlayConfirm)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.themePickerSearch)), .overlayDismiss)
        XCTAssertNil(FocusRouter.route(snap(kVK_Escape, hasMarkedText: true), zone: .overlay(.themePickerSearch)))
        XCTAssertNil(FocusRouter.route(snap(kVK_Return, hasMarkedText: true), zone: .overlay(.themePickerSearch)))
        XCTAssertNil(FocusRouter.route(snap(kVK_Tab, hasMarkedText: true), zone: .overlay(.themePickerSearch)))

        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.movePane)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, mods: [.control]), zone: .overlay(.movePane)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return), zone: .overlay(.movePane)), .overlayConfirm)
        XCTAssertNil(FocusRouter.route(snap(kVK_Return, hasMarkedText: true), zone: .overlay(.movePane)))
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.movePane)), .overlayDismiss)

        // The ID of the selected agent, into the terminal or copied. The second one is the shortcut of the user.
        let changed = ShortcutRegistry(configMap: ["copy_pane_id": "cmd+shift+j"])
        for kind in [OverlayKind.search, .globalSearch] {
            for key in [kVK_Return, kVK_ANSI_KeypadEnter] {
                XCTAssertEqual(FocusRouter.route(snap(key, mods: [.command]), zone: .overlay(kind)), .overlayAlternative)
                XCTAssertNil(FocusRouter.route(snap(key, mods: [.command], hasMarkedText: true), zone: .overlay(kind)))
            }
            let copy = snap(kVK_ANSI_Y, mods: [.command], charsIgnoringMods: "y"), other = snap(kVK_ANSI_J, mods: [.command, .shift], charsIgnoringMods: "j")
            XCTAssertEqual(FocusRouter.route(copy, zone: .overlay(kind)), .copyActivePaneID)
            XCTAssertNil(FocusRouter.route(snap(kVK_ANSI_Y, mods: [.command], charsIgnoringMods: "y", hasMarkedText: true), zone: .overlay(kind)))
            XCTAssertEqual(FocusRouter.route(other, zone: .overlay(kind), shortcuts: changed), .copyActivePaneID)
            XCTAssertNil(FocusRouter.route(copy, zone: .overlay(kind), shortcuts: changed))
        }
        // The user can give the copy a key that these overlays have for themselves. There it is theirs, and nobody is told otherwise.
        let taken = ShortcutRegistry(configMap: ["copy_pane_id": "cmd+return"]), arrow = ShortcutRegistry(configMap: ["copy_pane_id": "cmd+left"])
        let enter = snap(kVK_Return, mods: [.command])
        XCTAssertEqual(FocusRouter.route(enter, zone: .terminal, shortcuts: taken), .copyActivePaneID)
        for kind in [OverlayKind.search, .globalSearch, .pickText] {
            XCTAssertEqual(FocusRouter.route(enter, zone: .overlay(kind), shortcuts: taken), .overlayAlternative)
            XCTAssertNil(FocusRouter.route(snap(kVK_LeftArrow, mods: [.command]), zone: .overlay(kind), shortcuts: arrow))
            XCTAssertEqual(FocusRouter.copyIDKey(in: kind, shortcuts: .empty), "⌘Y")
            XCTAssertEqual(FocusRouter.copyIDKey(in: kind, shortcuts: changed), "⇧⌘J")
            for shortcuts in [taken, arrow] { XCTAssertNil(FocusRouter.copyIDKey(in: kind, shortcuts: shortcuts)) }
        }
        XCTAssertEqual(FocusRouter.route(enter, zone: .overlay(.sessionHistory), shortcuts: taken), .overlayAlternative)

        // pickText overlay: Tab changes the category, as in the global search, and so does Ctrl+F. Cmd+Return inserts.
        for (key, action) in [
            (snap(kVK_Tab), .overlayNextChoice), (snap(kVK_Tab, mods: [.shift]), .overlayPreviousChoice), (snap(kVK_ANSI_F, mods: [.control]), .overlayNextChoice),
            (snap(kVK_Return, mods: [.command]), .overlayAlternative), (snap(kVK_ANSI_KeypadEnter, mods: [.command]), .overlayAlternative),
            (snap(kVK_Tab, hasMarkedText: true), nil), (snap(kVK_Tab, mods: [.shift], hasMarkedText: true), nil), (snap(kVK_Return, mods: [.command], hasMarkedText: true), nil), (snap(kVK_ANSI_E, mods: [.control, .option]), .pickText),
            (snap(kVK_UpArrow), .overlayMoveUp), (snap(kVK_DownArrow), .overlayMoveDown), (snap(kVK_ANSI_J, mods: [.control]), .overlayMoveDown),
            (snap(kVK_ANSI_K, mods: [.control]), .overlayMoveUp), (snap(kVK_Return), .overlayConfirm), (snap(kVK_Escape), .overlayDismiss), (snap(kVK_ANSI_F, charsIgnoringMods: "f"), nil),
        ] as [(KeyEventSnapshot, FocusAction?)] {
            XCTAssertEqual(FocusRouter.route(key, zone: .overlay(.pickText)), action)
        }

        // pullPane overlay: Tab cycles direction, Cmd+Arrow docks immediately overriding global tab switch.
        XCTAssertEqual(FocusRouter.route(snap(kVK_Tab), zone: .overlay(.pullPane)), .overlayNextChoice)
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow), zone: .overlay(.pullPane)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow), zone: .overlay(.pullPane)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_J, mods: [.control]), zone: .overlay(.pullPane)), .overlayMoveDown)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_K, mods: [.control]), zone: .overlay(.pullPane)), .overlayMoveUp)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Return), zone: .overlay(.pullPane)), .overlayConfirm)
        XCTAssertEqual(FocusRouter.route(snap(kVK_Escape), zone: .overlay(.pullPane)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_LeftArrow, mods: [.command]), zone: .overlay(.pullPane)), .overlayDockDirection(.left))
        XCTAssertEqual(FocusRouter.route(snap(kVK_RightArrow, mods: [.command]), zone: .overlay(.pullPane)), .overlayDockDirection(.right))
        XCTAssertEqual(FocusRouter.route(snap(kVK_UpArrow, mods: [.command]), zone: .overlay(.pullPane)), .overlayDockDirection(.top))
        XCTAssertEqual(FocusRouter.route(snap(kVK_DownArrow, mods: [.command]), zone: .overlay(.pullPane)), .overlayDockDirection(.bottom))
        XCTAssertNil(FocusRouter.route(snap(kVK_LeftArrow, mods: [.command], hasMarkedText: true), zone: .overlay(.pullPane)))
        XCTAssertNil(FocusRouter.route(snap(kVK_Tab, hasMarkedText: true), zone: .overlay(.pullPane)))
    }

    func testSidebarCopyPaneIDShortcut() {
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Y, chars: "y"), zone: .sidebar), .sidebarCopyPaneID)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Y, chars: "我"), zone: .sidebar), .sidebarCopyPaneID)
        XCTAssertEqual(FocusRouter.route(snap(0xFFFF, charsIgnoringMods: "y"), zone: .sidebar), .sidebarCopyPaneID)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Y, mods: [.command], chars: "y"), zone: .terminal), .copyActivePaneID)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_Y, mods: [.command], chars: "我"), zone: .sidebar), .copyActivePaneID)
    }

    func testAgentPersistenceShortcuts() {
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_P, mods: [.shift], chars: "P"), zone: .sidebar), .sidebarTogglePersist)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_P, mods: [.shift], chars: "我"), zone: .sidebar), .sidebarTogglePersist)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_P, mods: [.command, .shift], chars: "P"), zone: .terminal), .toggleActivePersist)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_P, mods: [.command, .shift], chars: "我"), zone: .sidebar), .toggleActivePersist)
    }

    func testSleepShortcut() {
        for (zone, chars) in [(FocusZone.terminal, "S"), (.sidebar, "我")] {
            XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_S, mods: [.command, .shift], chars: chars), zone: zone), .toggleActiveSleep)
        }
    }

    func testTabShortcutBadgePolicyOnlyShowsOnCommandAlone() {
        XCTAssertTrue(TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: .command))
        XCTAssertFalse(TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: []))
        XCTAssertFalse(TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: [.command, .shift]))
        XCTAssertFalse(TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: [.command, .option]))
        XCTAssertFalse(TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: [.command, .control]))
        XCTAssertFalse(TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: .control))
    }

    func testOverlayLeavesCmdArrowsForTextInputAndMapsCmdWToDismiss() {
        for kind in [OverlayKind.search, .globalSearch, .sessionHistory, .renameAgent, .newSession, .settings] {
            XCTAssertNil(FocusRouter.route(snap(kVK_LeftArrow, mods: [.command]), zone: .overlay(kind)), "expected Cmd+Left free in \(kind)")
            XCTAssertNil(FocusRouter.route(snap(kVK_RightArrow, mods: [.command]), zone: .overlay(kind)), "expected Cmd+Right free in \(kind)")
            XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_W, mods: [.command], charsIgnoringMods: "w"), zone: .overlay(kind)), .overlayDismiss)
        }
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_W, mods: [.command], charsIgnoringMods: "w"), zone: .overlay(.help)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_ANSI_W, mods: [.command], charsIgnoringMods: "w"), zone: .overlay(.pullPane)), .overlayDismiss)
        XCTAssertEqual(FocusRouter.route(snap(kVK_LeftArrow, mods: [.command]), zone: .overlay(.pullPane)), .overlayDockDirection(.left))
    }
}
