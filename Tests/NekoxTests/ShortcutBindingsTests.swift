import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

final class ShortcutBindingsTests: XCTestCase {
    private func snap(
        _ keyCode: Int,
        mods: NSEvent.ModifierFlags = [],
        charsIgnoringMods: String? = nil
    ) -> KeyEventSnapshot {
        KeyEventSnapshot(
            keyCode: UInt16(keyCode),
            modifierFlags: mods,
            charactersIgnoringModifiers: charsIgnoringMods
        )
    }

    func testKeyShortcutParseSerializeAndDisplayRoundTrip() throws {
        let cases: [(String, String, String)] = [
            ("cmd+k", "cmd+k", "⌘K"),
            ("cmd+shift+d", "shift+cmd+d", "⇧⌘D"),
            ("opt+h", "opt+h", "⌥H"),
            ("cmd+left", "cmd+left", "⌘←"),
            ("cmd+comma", "cmd+comma", "⌘,"),
            ("opt+[", "opt+[", "⌥["),
            ("opt+\\", "opt+\\", "⌥\\"),
            ("alt+r", "opt+r", "⌥R"),
            ("ctrl+f5", "ctrl+f5", "⌃F5"),
        ]

        for (raw, canonical, display) in cases {
            let parsed = try XCTUnwrap(KeyShortcut(parsing: raw), "Failed to parse \(raw)")
            XCTAssertEqual(parsed.configString, canonical)
            XCTAssertEqual(parsed.displayString, display)
            XCTAssertEqual(KeyShortcut(parsing: parsed.configString), parsed)
        }

        // Bare printable keys without modifiers must be rejected.
        XCTAssertNil(KeyShortcut(parsing: "k"))
        XCTAssertNil(KeyShortcut(parsing: "shift+k"))
        XCTAssertNil(KeyShortcut(parsing: "escape"))
        XCTAssertNil(KeyShortcut(parsing: ""))
    }

    func testConfigStoreRoundTripsShortcutsTable() throws {
        let toml = """
        poll_interval_ms = 1500
        show_bare_shells = true
        theme = "crisp-light"

        [shortcuts]
        quick_jump = "cmd+j"
        split_horizontal = "cmd+shift+e"

        [[hosts]]
        id = "local"
        local = true
        """

        let parsed = try ConfigStore.parse(tomlString: toml, hostname: "mac")
        XCTAssertEqual(parsed.shortcuts["quick_jump"], "cmd+j")
        XCTAssertEqual(parsed.shortcuts["split_horizontal"], "cmd+shift+e")

        let serialized = ConfigStore.serialize(parsed, hostname: "mac")
        XCTAssertTrue(serialized.contains("[shortcuts]"))
        XCTAssertTrue(serialized.contains("quick_jump = \"cmd+j\""))
        XCTAssertTrue(serialized.contains("split_horizontal = \"cmd+shift+e\""))

        let reparsed = try ConfigStore.parse(tomlString: serialized, hostname: "mac")
        XCTAssertEqual(reparsed.shortcuts, parsed.shortcuts)
    }

    func testRegistryConflictDetectionAndFocusRouterOverride() throws {
        let registry = ShortcutRegistry(configMap: [
            "quick_jump": "cmd+shift+k",
            "new_tab": "cmd+t", // equals default -> dropped from overrides
            "invalid_key": "bogus", // malformed -> ignored
        ])

        XCTAssertTrue(registry.isCustomized(.openSearchPalette))
        XCTAssertFalse(registry.isCustomized(.newLocalTab))
        XCTAssertEqual(registry.overrides.count, 1)

        let cmdShiftK = try XCTUnwrap(KeyShortcut(parsing: "cmd+shift+k"))
        let cmdT = try XCTUnwrap(KeyShortcut(parsing: "cmd+t"))
        XCTAssertEqual(ShortcutActionID.nextAgent.defaultBinding, KeyShortcut(parsing: "cmd+j"))
        XCTAssertEqual(ShortcutActionID.openAttentionQueue.defaultBinding, KeyShortcut(parsing: "cmd+shift+j"))
        // Every default works without being set by the user, and no two are the same.
        XCTAssertEqual(Set(ShortcutActionID.allCases.map(\.defaultBinding)).count, ShortcutActionID.allCases.count)
        for action in ShortcutActionID.allCases {
            let key = action.defaultBinding
            let press = KeyEventSnapshot(keyCode: key.keyCode, modifierFlags: key.modifierFlags)
            XCTAssertEqual(FocusRouter.route(press, zone: .terminal), action.focusAction, action.rawValue)
        }
        XCTAssertNil(registry.conflictingAction(for: cmdShiftK, excluding: .openSearchPalette))
        let voice = ShortcutActionID.voice.defaultBinding
        XCTAssertEqual(registry.conflictingAction(for: voice, excluding: .newLocalTab), .voice)
        XCTAssertNil(registry.conflictingAction(for: voice, excluding: .newLocalTab, isVoiceAvailable: false))
        XCTAssertEqual(registry.conflictingAction(for: cmdShiftK, excluding: .newLocalTab), .openSearchPalette)
        XCTAssertEqual(registry.conflictingAction(for: cmdT, excluding: .openSearchPalette), .newLocalTab)

        // While voice is off its shortcut works for whatever else has it, its own or a chosen one.
        for spelling in [voice.configString, "ctrl+opt+shift+v"] {
            let both = ShortcutRegistry(configMap: ["voice": "ctrl+opt+shift+v", "open_settings": spelling])
            let key = try XCTUnwrap(KeyShortcut(parsing: spelling))
            let press = KeyEventSnapshot(keyCode: key.keyCode, modifierFlags: key.modifierFlags)
            XCTAssertEqual(FocusRouter.route(press, zone: .terminal, shortcuts: both, isVoiceAvailable: false), .openSettings)
        }
        let voicePress = KeyEventSnapshot(keyCode: voice.keyCode, modifierFlags: voice.modifierFlags)
        XCTAssertNil(FocusRouter.route(voicePress, zone: .terminal, isVoiceAvailable: false))

        // New custom binding ⇧⌘K triggers .openSearchPalette.
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_K, mods: [.command, .shift], charsIgnoringMods: "K"), zone: .terminal, shortcuts: registry),
            .openSearchPalette
        )
        // The old default binding ⌘F is suppressed once overridden.
        XCTAssertNil(
            FocusRouter.route(snap(kVK_ANSI_F, mods: [.command], charsIgnoringMods: "f"), zone: .terminal, shortcuts: registry)
        )
        // Untouched defaults keep working normally.
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_T, mods: [.command], charsIgnoringMods: "t"), zone: .terminal, shortcuts: registry),
            .newLocalTab
        )
    }

    func testVimSplitDefaultBindingsAndOverrideSuppression() throws {
        let expected: [(ShortcutActionID, String)] = [
            (.splitHorizontal, "ctrl+opt+v"),
            (.splitVertical, "ctrl+opt+s"),
            (.focusSplitLeft, "ctrl+opt+h"),
            (.focusSplitDown, "ctrl+opt+j"),
            (.focusSplitUp, "ctrl+opt+k"),
            (.focusSplitRight, "ctrl+opt+l"),
            (.closeSplitPane, "ctrl+opt+q"),
            (.toggleSplitZoom, "ctrl+opt+z"),
            (.pullPane, "ctrl+opt+p"),
            (.undockSplitPane, "ctrl+opt+b"),
        ]
        for (action, raw) in expected {
            let shortcut = try XCTUnwrap(KeyShortcut(parsing: raw))
            XCTAssertEqual(action.defaultBinding, shortcut, "Default mismatch for \(action.rawValue)")
        }

        let overridden = ShortcutRegistry(configMap: [
            "split_horizontal": "cmd+opt+v",
            "close_split_pane": "ctrl+opt+w",
        ])
        XCTAssertEqual(
            overridden.toConfigMap()["split_horizontal"],
            "opt+cmd+v"
        )
        XCTAssertEqual(
            overridden.toConfigMap()["close_split_pane"],
            "ctrl+opt+w"
        )
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_V, mods: [.command, .option], charsIgnoringMods: "v"), zone: .terminal, shortcuts: overridden),
            .splitHorizontal
        )
        XCTAssertNil(
            FocusRouter.route(snap(kVK_ANSI_V, mods: [.control, .option], charsIgnoringMods: "v"), zone: .terminal, shortcuts: overridden)
        )
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_D, mods: [.command], charsIgnoringMods: "d"), zone: .terminal, shortcuts: overridden),
            .pageDown
        )
        XCTAssertEqual(
            FocusRouter.route(snap(kVK_ANSI_W, mods: [.control, .option], charsIgnoringMods: "w"), zone: .terminal, shortcuts: overridden),
            .closeSplitPane
        )
        XCTAssertNil(
            FocusRouter.route(snap(kVK_ANSI_Q, mods: [.control, .option], charsIgnoringMods: "q"), zone: .terminal, shortcuts: overridden)
        )
    }
}
