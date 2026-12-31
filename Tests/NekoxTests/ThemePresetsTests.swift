import Foundation
import GhosttyTerminal
import GhosttyTheme
@testable import Nekox
import XCTest

final class ThemePresetsTests: XCTestCase {
    private let expectedPresetIDs = [
        "crisp-light",
        "crisp-dark",
        "tokyo-night",
        "catppuccin-mocha",
        "catppuccin-latte",
        "nord",
        "one-dark-pro",
        "rose-pine",
        "dracula",
        "gruvbox-dark",
        "github-light",
        "github-dark",
    ]

    func testCrispLightAndDarkExactTokensAndNoYellowCast() {
        let light = ThemePresets.crispLight
        XCTAssertEqual(light.bgTerminal.rawValue, "#FFFFFF")
        XCTAssertEqual(light.bgSidebar.rawValue, "#F5F6F8")
        XCTAssertEqual(light.borderFocusSidebar.rawValue, "#2563EB")
        XCTAssertEqual(light.borderFocusTerminal.rawValue, "#0891B2")
        XCTAssertEqual(light.textPrimary.rawValue, "#111827")
        XCTAssertFalse(light.isDark)

        let dark = ThemePresets.crispDark
        XCTAssertEqual(dark.bgTerminal.rawValue, "#111214")
        XCTAssertEqual(dark.bgSidebar.rawValue, "#181A1E")
        XCTAssertEqual(dark.borderFocusSidebar.rawValue, "#3B82F6")
        XCTAssertEqual(dark.borderFocusTerminal.rawValue, "#22D3EE")
        XCTAssertEqual(dark.textPrimary.rawValue, "#E6EAF0")
        XCTAssertTrue(dark.isDark)

        // Crisp neutral chrome: zero yellow cast (blue channel >= red channel on surfaces).
        for crisp in [light, dark] {
            XCTAssertGreaterThanOrEqual(crisp.bgTerminal.blue, crisp.bgTerminal.red, "\(crisp.id) terminal bg has warm/yellow cast")
            XCTAssertGreaterThanOrEqual(crisp.bgSidebar.blue, crisp.bgSidebar.red, "\(crisp.id) sidebar bg has warm/yellow cast")
            XCTAssertGreaterThanOrEqual(crisp.bgHeader.blue, crisp.bgHeader.red, "\(crisp.id) header bg has warm/yellow cast")
        }
    }

    func testAllTwelvePresetsHaveValidTokensSwatchesANSIAndContrast() {
        XCTAssertEqual(ThemePresets.allPresets.count, 12)
        XCTAssertEqual(ThemePresets.allPresets.map(\.id), expectedPresetIDs)

        for preset in ThemePresets.allPresets {
            XCTAssertFalse(preset.id.isEmpty)
            XCTAssertFalse(preset.name.isEmpty)
            XCTAssertFalse(preset.subtitle.isEmpty, "\(preset.id) missing subtitle")
            XCTAssertEqual(preset.swatches.count, 5, "\(preset.id) must define exactly 5 swatches")
            XCTAssertEqual(preset.ansiPalette.count, 16, "\(preset.id) must define 16 ANSI colors")

            for (token, color) in preset.allSemanticTokens {
                XCTAssertNotNil(ThemeColorHex(parsing: color.rawValue), "\(preset.id).\(token) invalid")
                XCTAssertEqual(color.rawValue.count, 7)
            }

            let contrast = preset.bgTerminal.contrastRatio(against: preset.textPrimary)
            XCTAssertGreaterThanOrEqual(contrast, 7.0, "\(preset.id) contrast too low: \(contrast)")

            let rendered = preset.toGhosttyTerminalConfiguration().rendered
            XCTAssertTrue(rendered.contains("background = \(preset.bgTerminal.ghosttyHex)"))
            XCTAssertTrue(rendered.contains("foreground = \(preset.textPrimary.ghosttyHex)"))
            XCTAssertTrue(rendered.contains("palette = 0="))
            XCTAssertTrue(rendered.contains("palette = 15="))
        }
    }

    func testGhosttyThemeDerivationForLightAndDarkCommunityThemes() {
        XCTAssertGreaterThanOrEqual(GhosttyThemeCatalog.allThemes.count, 485)

        let darkDef = GhosttyThemeCatalog.allThemes.first { $0.isDark }!
        let lightDef = GhosttyThemeCatalog.allThemes.first { !$0.isDark }!

        let derivedDark = NekoxThemePalette.fromGhosttyTheme(darkDef)
        XCTAssertTrue(derivedDark.isDark)
        XCTAssertEqual(derivedDark.id, darkDef.name)
        XCTAssertEqual(derivedDark.name, darkDef.name)
        XCTAssertEqual(derivedDark.swatches.count, 5)
        XCTAssertEqual(derivedDark.ansiPalette.count, 16)
        XCTAssertGreaterThanOrEqual(
            derivedDark.bgTerminal.contrastRatio(against: derivedDark.textPrimary),
            4.5
        )
        XCTAssertNotEqual(derivedDark.bgSidebar, derivedDark.bgTerminal)

        let derivedLight = NekoxThemePalette.fromGhosttyTheme(lightDef)
        XCTAssertFalse(derivedLight.isDark)
        XCTAssertEqual(derivedLight.id, lightDef.name)
        XCTAssertEqual(derivedLight.swatches.count, 5)
        XCTAssertEqual(derivedLight.ansiPalette.count, 16)
        XCTAssertGreaterThanOrEqual(
            derivedLight.bgTerminal.contrastRatio(against: derivedLight.textPrimary),
            4.5
        )
        XCTAssertNotEqual(derivedLight.bgSidebar, derivedLight.bgTerminal)

        // Pure-black edge case keeps sidebar/header visually distinct.
        let pureBlackDef = GhosttyThemeDefinition(
            name: "Pure Black Test",
            background: "000000",
            foreground: "E5E5E5"
        )
        let pureBlackPalette = NekoxThemePalette.fromGhosttyTheme(pureBlackDef)
        XCTAssertTrue(pureBlackPalette.isDark)
        XCTAssertNotEqual(pureBlackPalette.bgSidebar, pureBlackPalette.bgTerminal)
        XCTAssertNotEqual(pureBlackPalette.bgHeader, pureBlackPalette.bgTerminal)
    }

    func testStateTextIsReadableInLightThemes() {
        for palette in ThemePresets.allPresets + GhosttyThemeCatalog.allThemes.map({ NekoxThemePalette.fromGhosttyTheme($0) }) {
            for state in [palette.stateDanger, palette.stateRunning, palette.stateDone, palette.stateWaiting] {
                let text = palette.readable(state)
                if palette.isDark {
                    XCTAssertEqual(text, state, palette.name)
                    continue
                }
                for row in [palette.bgSidebar, palette.bgSelected] {
                    XCTAssertGreaterThanOrEqual(text.contrastRatio(against: row), 4.5, palette.name)
                    XCTAssertGreaterThanOrEqual(text.contrastRatio(against: row.blended(with: state, ratio: 0.13)), 4.5, palette.name)
                }
            }
        }
    }

    func testCustomOverridesSupportSemanticAndANSIKeys() {
        let overridden = ThemePresets.tokyoNight.applyingOverrides([
            "bg.terminal": "#101218",
            "state_waiting": "#FF9900",
            "ansi.1": "#FF0033",
            "bg.sidebar": "not-a-color",
        ])
        XCTAssertEqual(overridden.bgTerminal.rawValue, "#101218")
        XCTAssertEqual(overridden.stateWaiting.rawValue, "#FF9900")
        XCTAssertEqual(overridden.ansiPalette[1].rawValue, "#FF0033")
        // Invalid value is ignored safely.
        XCTAssertEqual(overridden.bgSidebar, ThemePresets.tokyoNight.bgSidebar)
    }

    func testGhosttyConfigurationLoadsWithoutDiagnostics() {
        let baseRendered = ThemePresets.baseGhosttyConfiguration.rendered
        XCTAssertTrue(baseRendered.contains("font-family = SF Mono"))
        XCTAssertTrue(baseRendered.contains("font-size = 13"))
    }

    @MainActor
    func testThemeRegistrySelectionOverridesAndControllerSync() {
        let registry = ThemeRegistry(mode: .auto, systemIsDark: false)
        XCTAssertEqual(registry.activePalette.id, "crisp-light")
        XCTAssertNil(registry.preferredNSAppearance)

        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: registry.terminalTheme
        )
        registry.apply(to: controller)
        XCTAssertNil(controller.lastConfigurationIssue, "Unexpected Ghostty config issue: \(controller.lastConfigurationIssue ?? "")")

        // Verify all 12 curated presets load cleanly into TerminalController.
        for preset in ThemePresets.allPresets {
            registry.setSelection(.preset(preset.id), isPreview: false, applyingTo: controller)
            XCTAssertEqual(registry.activePalette.id, preset.id)
            XCTAssertEqual(controller.effectiveColorScheme, preset.isDark ? .dark : .light)
            XCTAssertNotNil(registry.preferredNSAppearance)
            XCTAssertNil(controller.lastConfigurationIssue, "Ghostty diagnostic for \(preset.id): \(controller.lastConfigurationIssue ?? "")")
        }

        // Verify community GhosttyTheme resolution + custom override.
        let community = GhosttyThemeCatalog.allThemes[0]
        let communityRegistry = ThemeRegistry(
            themeName: community.name,
            customOverrides: ["text.primary": "#F0F4F8"],
            systemIsDark: true
        )
        XCTAssertEqual(communityRegistry.selection, .ghostty(community.name))
        XCTAssertEqual(communityRegistry.activePalette.textPrimary.rawValue, "#F0F4F8")
        communityRegistry.apply(to: controller)
        XCTAssertNil(controller.lastConfigurationIssue)

        // Verify auto mode follows system appearance changes.
        registry.setMode(.auto, applyingTo: controller)
        registry.updateSystemIsDark(true, applyingTo: controller)
        XCTAssertEqual(registry.activePalette.id, "crisp-dark")
        XCTAssertEqual(controller.effectiveColorScheme, .dark)
        XCTAssertNil(registry.preferredNSAppearance)
        XCTAssertGreaterThanOrEqual(registry.catalogThemeCount, 485)
    }

    @MainActor
    func testThemePickerLivePreviewSearchCancelAndPersist() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-theme-picker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.toml")
        let initialTOML = """
        # keep this comment
        poll_interval_ms = 1200
        theme = "crisp-light"

        [theme_custom]
        "state.waiting" = "#FF9900"

        [[hosts]]
        id = "local"
        label = "mac"
        local = true

        [[hosts]]
        id = "linux"
        ssh = "linux-box"
        """
        try Data(initialTOML.utf8).write(to: configURL, options: .atomic)

        var config = try ConfigStore.load(from: configURL, hostname: "mac")
        let registry = ThemeRegistry(themeName: config.theme, customOverrides: config.themeCustom, systemIsDark: false)
        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: registry.terminalTheme
        )
        registry.apply(to: controller)

        // 1) Preview via h/j/k/l then Cancel (Esc) -> restores original theme without touching config.toml.
        let model1 = ThemePickerModel(originalSelection: registry.selection, systemIsDark: false)
        var previewEvents: [ThemeSelection] = []
        model1.onPreviewSelection = { selection in
            previewEvents.append(selection)
            registry.setSelection(selection, isPreview: true, applyingTo: controller)
        }

        model1.moveRight() // 0 (crisp-light) -> 1 (crisp-dark)
        XCTAssertEqual(registry.activePalette.id, "crisp-dark")
        XCTAssertTrue(registry.isPreviewing)

        model1.moveDown() // 1 (crisp-dark) -> 3 (catppuccin-mocha)
        XCTAssertEqual(registry.activePalette.id, "catppuccin-mocha")

        model1.moveLeft() // 3 -> 2 (tokyo-night)
        XCTAssertEqual(registry.activePalette.id, "tokyo-night")
        XCTAssertEqual(previewEvents.count, 3)

        model1.cancel(restoring: registry, controller: controller)
        XCTAssertEqual(registry.selection, .preset("crisp-light"))
        XCTAssertFalse(registry.isPreviewing)
        let unchangedContent = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertEqual(unchangedContent, initialTOML)

        // 2) Search community themes + Apply (Enter) -> persists theme while preserving hosts, comments & theme_custom.
        let model2 = ThemePickerModel(originalSelection: registry.selection, systemIsDark: false)
        model2.onPreviewSelection = { selection in
            registry.setSelection(selection, isPreview: true, applyingTo: controller)
        }
        model2.enterSearchMode()
        XCTAssertEqual(model2.filteredCommunity.count, GhosttyThemeCatalog.allThemes.count)

        model2.updateSearchQuery("tokyo")
        XCTAssertFalse(model2.filteredCommunity.isEmpty)
        let chosen = model2.filteredCommunity[0].name
        XCTAssertEqual(model2.currentSelection, .ghostty(chosen))
        XCTAssertEqual(registry.selection, .ghostty(chosen))

        let applied = try model2.apply(
            to: registry,
            config: &config,
            configURL: configURL,
            controller: controller,
            persist: true
        )
        // The field of the search tells its text once more when it loses the focus.
        model2.updateSearchQuery("tokyo")
        XCTAssertFalse(registry.isPreviewing)
        XCTAssertEqual(applied, .ghostty(chosen))
        XCTAssertFalse(registry.isPreviewing)
        XCTAssertEqual(config.theme, chosen)

        let savedText = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(savedText.contains("# keep this comment"))
        XCTAssertTrue(savedText.contains("linux-box"))
        XCTAssertTrue(savedText.contains("[theme_custom]"))
        XCTAssertTrue(savedText.contains("\"state.waiting\" = \"#FF9900\""))

        let reloaded = try ConfigStore.load(from: configURL, hostname: "mac")
        XCTAssertEqual(reloaded.theme, chosen)
        XCTAssertEqual(reloaded.hosts.count, 2)
        XCTAssertEqual(reloaded.themeCustom["state.waiting"], "#FF9900")
        XCTAssertEqual(reloaded.pollIntervalMs, 1200)
    }

    @MainActor
    func testAdaptiveThemePairsResolveLightAndDarkAndSwitchWithSystemAppearance() {
        XCTAssertGreaterThanOrEqual(AdaptiveThemePair.allPairs.count, 9)
        for pair in AdaptiveThemePair.allPairs {
            let light = ThemeRegistry.palette(for: pair.lightSelection, systemIsDark: false)
            let dark = ThemeRegistry.palette(for: pair.darkSelection, systemIsDark: true)
            XCTAssertFalse(light.isDark, "Expected light variant for \(pair.id) to be light")
            XCTAssertTrue(dark.isDark, "Expected dark variant for \(pair.id) to be dark")
            XCTAssertNotEqual(light.bgTerminal, dark.bgTerminal, "Expected distinct backgrounds for \(pair.id)")
        }

        XCTAssertEqual(ThemeRegistry.resolveSelection(from: "auto:crisp"), .auto)
        let githubSel = ThemeRegistry.resolveSelection(from: "auto:github")
        XCTAssertEqual(githubSel, .adaptive("github"))
        XCTAssertEqual(githubSel.configValue, "auto:github")
        XCTAssertTrue(githubSel.isAdaptive)

        let registry = ThemeRegistry(themeName: "auto:catppuccin", systemIsDark: false)
        XCTAssertEqual(registry.selection, .adaptive("catppuccin"))
        XCTAssertEqual(registry.mode, .auto)
        XCTAssertNil(registry.preferredNSAppearance)
        XCTAssertFalse(registry.activePalette.isDark)
        XCTAssertEqual(registry.activePalette.id, "catppuccin-latte")

        registry.updateSystemIsDark(true)
        XCTAssertTrue(registry.activePalette.isDark)
        XCTAssertEqual(registry.activePalette.id, "catppuccin-mocha")
    }

    @MainActor
    func testCustomAdaptiveLightDarkPairingRoundTripsAndSwitches() {
        let forward = ThemeRegistry.resolveSelection(from: "light:catppuccin-latte,dark:tokyo-night")
        XCTAssertEqual(forward, .customAdaptive(light: "catppuccin-latte", dark: "tokyo-night"))
        XCTAssertEqual(forward.configValue, "light:catppuccin-latte,dark:tokyo-night")
        XCTAssertTrue(forward.isAdaptive)

        let reversed = ThemeRegistry.resolveSelection(from: "dark:tokyo-night, light:catppuccin-latte")
        XCTAssertEqual(reversed, forward)

        let registry = ThemeRegistry(themeName: forward.configValue, systemIsDark: false)
        XCTAssertNil(registry.preferredNSAppearance)
        XCTAssertEqual(registry.mode, .auto)
        XCTAssertEqual(registry.activePalette.id, "catppuccin-latte")
        XCTAssertFalse(registry.activePalette.isDark)

        registry.updateSystemIsDark(true)
        XCTAssertEqual(registry.activePalette.id, "tokyo-night")
        XCTAssertTrue(registry.activePalette.isDark)

        let fromSingleLight = ThemeSelection.preset("github-light").settingDark(.preset("gruvbox-dark"))
        XCTAssertEqual(fromSingleLight, .customAdaptive(light: "github-light", dark: "gruvbox-dark"))

        let fromSingleDark = ThemeSelection.preset("tokyo-night").settingLight(.preset("catppuccin-latte"))
        XCTAssertEqual(fromSingleDark, .customAdaptive(light: "catppuccin-latte", dark: "tokyo-night"))

        let keepDark = fromSingleLight.settingLight(.preset("catppuccin-latte"))
        XCTAssertEqual(keepDark, .customAdaptive(light: "catppuccin-latte", dark: "gruvbox-dark"))

        let keepLight = fromSingleLight.settingDark(.preset("rose-pine"))
        XCTAssertEqual(keepLight, .customAdaptive(light: "github-light", dark: "rose-pine"))

        let lightPalette = ThemeRegistry.palette(for: forward, systemIsDark: false)
        let darkPalette = ThemeRegistry.palette(for: forward, systemIsDark: true)
        XCTAssertNotEqual(lightPalette.bgTerminal, darkPalette.bgTerminal)
        let dualTerminal = registry.terminalTheme
        XCTAssertNotNil(dualTerminal.light)
        XCTAssertNotNil(dualTerminal.dark)
    }
}
