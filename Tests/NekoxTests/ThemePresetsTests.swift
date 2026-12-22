import GhosttyTerminal
@testable import Nekox
import XCTest

final class ThemePresetsTests: XCTestCase {
    func testCrispLightAndDarkExactTokens() {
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
    }

    func testAllTokensValidContrastAndNoYellowCast() {
        for preset in ThemePresets.allPresets {
            XCTAssertFalse(preset.id.isEmpty)
            XCTAssertFalse(preset.name.isEmpty)
            XCTAssertEqual(preset.ansiPalette.count, 16, "\(preset.id) must define 16 ANSI colors")

            for (token, color) in preset.allSemanticTokens {
                XCTAssertNotNil(ThemeColorHex(parsing: color.rawValue), "\(preset.id).\(token) invalid")
                XCTAssertEqual(color.rawValue.count, 7)
            }

            // Crisp contrast between terminal background and primary foreground.
            let contrast = preset.bgTerminal.contrastRatio(against: preset.textPrimary)
            XCTAssertGreaterThanOrEqual(contrast, 10.0, "\(preset.id) foreground/background contrast too low: \(contrast)")

            // Crisp neutral chrome: zero yellow cast (blue channel >= red channel on surfaces).
            XCTAssertGreaterThanOrEqual(preset.bgTerminal.blue, preset.bgTerminal.red, "\(preset.id) terminal bg has warm/yellow cast")
            XCTAssertGreaterThanOrEqual(preset.bgSidebar.blue, preset.bgSidebar.red, "\(preset.id) sidebar bg has warm/yellow cast")
            XCTAssertGreaterThanOrEqual(preset.bgHeader.blue, preset.bgHeader.red, "\(preset.id) header bg has warm/yellow cast")
        }
    }

    func testGhosttyConfigurationLoadsWithoutDiagnostics() {
        let lightRendered = ThemePresets.crispLight.toGhosttyTerminalConfiguration().rendered
        XCTAssertTrue(lightRendered.contains("background = FFFFFF"))
        XCTAssertTrue(lightRendered.contains("foreground = 111827"))
        XCTAssertTrue(lightRendered.contains("palette = 0="))
        XCTAssertTrue(lightRendered.contains("palette = 15="))

        let baseRendered = ThemePresets.baseGhosttyConfiguration.rendered
        XCTAssertTrue(baseRendered.contains("font-family = SF Mono"))
        XCTAssertTrue(baseRendered.contains("font-size = 13"))
    }

    @MainActor
    func testThemeRegistryModeSwitchingAndControllerSync() {
        let registry = ThemeRegistry(mode: .auto, systemIsDark: false)
        XCTAssertEqual(registry.activePalette.id, "crisp-light")
        XCTAssertNil(registry.preferredNSAppearance)

        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: registry.terminalTheme
        )
        registry.apply(to: controller)
        XCTAssertNil(controller.lastConfigurationIssue, "Unexpected Ghostty config issue: \(controller.lastConfigurationIssue ?? "")")

        registry.setMode(.crispDark, applyingTo: controller)
        XCTAssertEqual(registry.activePalette.id, "crisp-dark")
        XCTAssertEqual(controller.effectiveColorScheme, .dark)
        XCTAssertNotNil(registry.preferredNSAppearance)
        XCTAssertNil(controller.lastConfigurationIssue)

        registry.setMode(.crispLight, applyingTo: controller)
        XCTAssertEqual(registry.activePalette.id, "crisp-light")
        XCTAssertEqual(controller.effectiveColorScheme, .light)
        XCTAssertNotNil(registry.preferredNSAppearance)
        XCTAssertNil(controller.lastConfigurationIssue)

        registry.setMode(.auto, applyingTo: controller)
        registry.updateSystemIsDark(true, applyingTo: controller)
        XCTAssertEqual(registry.activePalette.id, "crisp-dark")
        XCTAssertEqual(controller.effectiveColorScheme, .dark)
        XCTAssertNil(registry.preferredNSAppearance)

        // Confirm GhosttyTheme catalog linked cleanly.
        XCTAssertGreaterThan(registry.catalogThemeCount, 100)
    }
}
