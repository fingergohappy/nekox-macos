import AppKit
import Foundation
import GhosttyTerminal
import GhosttyTheme
import Observation

public enum ThemeAppearanceMode: String, CaseIterable, Sendable {
    case auto
    case crispLight
    case crispDark

    @MainActor
    public var menuTitle: String {
        switch self {
        case .auto: L10n.s("跟随系统", "Match System")
        case .crispLight: "Crisp Light"
        case .crispDark: "Crisp Dark"
        }
    }

    public var shortBadge: String {
        switch self {
        case .auto: "AUTO"
        case .crispLight: "LIGHT"
        case .crispDark: "DARK"
        }
    }
}

public struct AdaptiveThemePair: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let lightSelection: ThemeSelection
    public let darkSelection: ThemeSelection

    public var selection: ThemeSelection {
        id == "crisp" ? .auto : .adaptive(id)
    }

    public var configValue: String {
        selection.configValue
    }

    public static let allPairs: [AdaptiveThemePair] = [
        AdaptiveThemePair(
            id: "crisp",
            name: "Crisp",
            lightSelection: .preset(ThemePresets.crispLight.id),
            darkSelection: .preset(ThemePresets.crispDark.id)
        ),
        AdaptiveThemePair(
            id: "github",
            name: "GitHub",
            lightSelection: .preset(ThemePresets.githubLight.id),
            darkSelection: .preset(ThemePresets.githubDark.id)
        ),
        AdaptiveThemePair(
            id: "catppuccin",
            name: "Catppuccin",
            lightSelection: .preset(ThemePresets.catppuccinLatte.id),
            darkSelection: .preset(ThemePresets.catppuccinMocha.id)
        ),
        AdaptiveThemePair(
            id: "tokyo-night",
            name: "Tokyo Night",
            lightSelection: .ghostty("TokyoNight Day"),
            darkSelection: .preset(ThemePresets.tokyoNight.id)
        ),
        AdaptiveThemePair(
            id: "rose-pine",
            name: "Rosé Pine",
            lightSelection: .ghostty("Rose Pine Dawn"),
            darkSelection: .preset(ThemePresets.rosePine.id)
        ),
        AdaptiveThemePair(
            id: "gruvbox",
            name: "Gruvbox",
            lightSelection: .ghostty("Gruvbox Light"),
            darkSelection: .preset(ThemePresets.gruvboxDark.id)
        ),
        AdaptiveThemePair(
            id: "everforest",
            name: "Everforest",
            lightSelection: .ghostty("Everforest Light Med"),
            darkSelection: .ghostty("Everforest Dark Hard")
        ),
        AdaptiveThemePair(
            id: "solarized",
            name: "Solarized",
            lightSelection: .ghostty("iTerm2 Solarized Light"),
            darkSelection: .ghostty("iTerm2 Solarized Dark")
        ),
        AdaptiveThemePair(
            id: "ayu",
            name: "Ayu",
            lightSelection: .ghostty("Ayu Light"),
            darkSelection: .ghostty("Ayu Mirage")
        ),
    ]

    public static func pair(id: String) -> AdaptiveThemePair? {
        let lowered = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allPairs.first { $0.id == lowered }
    }
}

public enum ThemeSelection: Equatable, Hashable, Sendable {
    case auto
    case adaptive(String)
    case customAdaptive(light: String, dark: String)
    case preset(String)
    case ghostty(String)

    public var isAdaptive: Bool {
        switch self {
        case .auto, .adaptive, .customAdaptive: true
        case .preset, .ghostty: false
        }
    }

    public var configValue: String {
        switch self {
        case .auto: "auto"
        case let .adaptive(id): "auto:\(id)"
        case let .customAdaptive(light, dark): "light:\(light),dark:\(dark)"
        case let .preset(id): id
        case let .ghostty(name): name
        }
    }

    @MainActor
    public var resolvedLightSelection: ThemeSelection {
        switch self {
        case .auto:
            .preset(ThemePresets.crispLight.id)
        case let .adaptive(id):
            AdaptiveThemePair.pair(id: id)?.lightSelection ?? .preset(ThemePresets.crispLight.id)
        case let .customAdaptive(light, _):
            ThemeRegistry.resolveSingleSelection(from: light, fallbackDark: false)
        case .preset, .ghostty:
            self
        }
    }

    @MainActor
    public var resolvedDarkSelection: ThemeSelection {
        switch self {
        case .auto:
            .preset(ThemePresets.crispDark.id)
        case let .adaptive(id):
            AdaptiveThemePair.pair(id: id)?.darkSelection ?? .preset(ThemePresets.crispDark.id)
        case let .customAdaptive(_, dark):
            ThemeRegistry.resolveSingleSelection(from: dark, fallbackDark: true)
        case .preset, .ghostty:
            self
        }
    }

    @MainActor
    public func settingLight(_ newLight: ThemeSelection) -> ThemeSelection {
        let darkPartner: ThemeSelection
        if isAdaptive {
            darkPartner = resolvedDarkSelection
        } else if ThemeRegistry.palette(for: self, systemIsDark: true).isDark {
            darkPartner = self
        } else {
            darkPartner = .preset(ThemePresets.crispDark.id)
        }
        return .customAdaptive(
            light: newLight.resolvedLightSelection.configValue,
            dark: darkPartner.configValue
        )
    }

    @MainActor
    public func settingDark(_ newDark: ThemeSelection) -> ThemeSelection {
        let lightPartner: ThemeSelection
        if isAdaptive {
            lightPartner = resolvedLightSelection
        } else if !ThemeRegistry.palette(for: self, systemIsDark: false).isDark {
            lightPartner = self
        } else {
            lightPartner = .preset(ThemePresets.crispLight.id)
        }
        return .customAdaptive(
            light: lightPartner.configValue,
            dark: newDark.resolvedDarkSelection.configValue
        )
    }
}

@MainActor
@Observable
public final class ThemeRegistry {
    public private(set) var selection: ThemeSelection
    public private(set) var customOverrides: [String: String]
    public private(set) var isPreviewing: Bool = false
    public private(set) var systemIsDark: Bool
    @ObservationIgnored var tabThemes = TabThemes() { didSet { hadTabThemes = tabThemes.isInUse } }
    /// Whether the terminals have the same colours for light and dark because of them.
    @ObservationIgnored private var hadTabThemes = false

    public init(
        mode: ThemeAppearanceMode = .auto,
        systemIsDark: Bool = ThemeRegistry.detectSystemIsDark()
    ) {
        self.selection = Self.selection(from: mode)
        self.customOverrides = [:]
        self.systemIsDark = systemIsDark
    }

    public init(
        themeName: String,
        customOverrides: [String: String] = [:],
        systemIsDark: Bool = ThemeRegistry.detectSystemIsDark()
    ) {
        self.selection = Self.resolveSelection(from: themeName)
        self.customOverrides = customOverrides
        self.systemIsDark = systemIsDark
    }

    public var mode: ThemeAppearanceMode {
        switch selection {
        case .auto, .adaptive, .customAdaptive:
            .auto
        case let .preset(id) where id == ThemePresets.crispLight.id:
            .crispLight
        case let .preset(id) where id == ThemePresets.crispDark.id:
            .crispDark
        default:
            activePalette.isDark ? .crispDark : .crispLight
        }
    }

    public var configThemeValue: String {
        selection.configValue
    }

    public var badgeLabel: String {
        switch selection {
        case .auto:
            "AUTO"
        case let .adaptive(id):
            if let pair = AdaptiveThemePair.pair(id: id) {
                "\(pair.name.uppercased()) · \(systemIsDark ? "DARK" : "LIGHT")"
            } else {
                "AUTO"
            }
        case .customAdaptive:
            "\(activePalette.name.uppercased()) · \(systemIsDark ? "DARK" : "LIGHT")"
        case .preset, .ghostty:
            activePalette.name.uppercased()
        }
    }

    public static func palette(for selection: ThemeSelection, systemIsDark: Bool) -> NekoxThemePalette {
        switch selection {
        case .auto:
            return systemIsDark ? ThemePresets.crispDark : ThemePresets.crispLight
        case let .adaptive(id):
            guard let pair = AdaptiveThemePair.pair(id: id) else {
                return systemIsDark ? ThemePresets.crispDark : ThemePresets.crispLight
            }
            return palette(for: systemIsDark ? pair.darkSelection : pair.lightSelection, systemIsDark: systemIsDark)
        case let .customAdaptive(light, dark):
            let chosen = systemIsDark
                ? resolveSingleSelection(from: dark, fallbackDark: true)
                : resolveSingleSelection(from: light, fallbackDark: false)
            return palette(for: chosen, systemIsDark: systemIsDark)
        case let .preset(id):
            return ThemePresets.preset(id: id) ?? (systemIsDark ? ThemePresets.crispDark : ThemePresets.crispLight)
        case let .ghostty(name):
            if let def = findGhosttyTheme(named: name) {
                return NekoxThemePalette.fromGhosttyTheme(def)
            }
            return systemIsDark ? ThemePresets.crispDark : ThemePresets.crispLight
        }
    }

    public var activePalette: NekoxThemePalette { palette(of: selection) }

    private struct PaletteKey: Hashable {
        var theme: ThemeSelection
        var systemIsDark: Bool
        var overrides: [String: String]
    }

    @ObservationIgnored private var palettes: [PaletteKey: NekoxThemePalette] = [:]
    @ObservationIgnored private(set) var palettesMade = 0

    /// Kept, because many ask for the same one all the time, and those of Ghostty have most of their colours computed.
    func palette(of theme: ThemeSelection) -> NekoxThemePalette {
        let key = PaletteKey(theme: theme, systemIsDark: systemIsDark, overrides: customOverrides)
        if let known = palettes[key] { return known }
        // Going through the picker shows one after another.
        if palettes.count >= 20 { palettes.removeAll() }
        let palette = Self.palette(for: theme, systemIsDark: systemIsDark).applyingOverrides(customOverrides)
        palettes[key] = palette
        palettesMade += 1
        return palette
    }

    public var effectiveColorScheme: TerminalColorScheme {
        activePalette.isDark ? .dark : .light
    }

    public var preferredNSAppearance: NSAppearance? {
        switch selection {
        case .auto, .adaptive, .customAdaptive:
            nil
        case .preset, .ghostty:
            activePalette.isDark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        }
    }

    public var terminalTheme: TerminalTheme {
        // A terminal with its own theme says light or dark for itself, and the package takes that for all of them.
        if tabThemes.isInUse {
            let config = activePalette.toGhosttyTerminalConfiguration()
            return TerminalTheme(light: config, dark: config)
        }
        switch selection {
        case .auto:
            let light = ThemePresets.crispLight.applyingOverrides(customOverrides).toGhosttyTerminalConfiguration()
            let dark = ThemePresets.crispDark.applyingOverrides(customOverrides).toGhosttyTerminalConfiguration()
            return TerminalTheme(light: light, dark: dark)
        case let .adaptive(id):
            if let pair = AdaptiveThemePair.pair(id: id) {
                let light = Self.palette(for: pair.lightSelection, systemIsDark: false)
                    .applyingOverrides(customOverrides)
                    .toGhosttyTerminalConfiguration()
                let dark = Self.palette(for: pair.darkSelection, systemIsDark: true)
                    .applyingOverrides(customOverrides)
                    .toGhosttyTerminalConfiguration()
                return TerminalTheme(light: light, dark: dark)
            }
            let light = ThemePresets.crispLight.applyingOverrides(customOverrides).toGhosttyTerminalConfiguration()
            let dark = ThemePresets.crispDark.applyingOverrides(customOverrides).toGhosttyTerminalConfiguration()
            return TerminalTheme(light: light, dark: dark)
        case let .customAdaptive(lightName, darkName):
            let lightSelection = Self.resolveSingleSelection(from: lightName, fallbackDark: false)
            let darkSelection = Self.resolveSingleSelection(from: darkName, fallbackDark: true)
            let light = Self.palette(for: lightSelection, systemIsDark: false)
                .applyingOverrides(customOverrides)
                .toGhosttyTerminalConfiguration()
            let dark = Self.palette(for: darkSelection, systemIsDark: true)
                .applyingOverrides(customOverrides)
                .toGhosttyTerminalConfiguration()
            return TerminalTheme(light: light, dark: dark)
        case .preset, .ghostty:
            let config = activePalette.toGhosttyTerminalConfiguration()
            return TerminalTheme(light: config, dark: config)
        }
    }

    /// Number of community themes available via GhosttyTheme.
    public var catalogThemeCount: Int {
        GhosttyThemeCatalog.allThemes.count
    }

    public func ghosttyTheme(named name: String) -> GhosttyThemeDefinition? {
        Self.findGhosttyTheme(named: name)
    }

    public func searchGhosttyThemes(_ query: String) -> [GhosttyThemeDefinition] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return GhosttyThemeCatalog.allThemes
        }
        return GhosttyThemeCatalog.search(trimmed)
    }

    public func setMode(_ newMode: ThemeAppearanceMode, applyingTo controller: TerminalController? = nil) {
        setSelection(Self.selection(from: newMode), isPreview: false, applyingTo: controller)
    }

    public func setSelection(
        _ newSelection: ThemeSelection,
        isPreview: Bool = false,
        applyingTo controller: TerminalController? = nil
    ) {
        selection = newSelection
        isPreviewing = isPreview
        if let controller {
            apply(to: controller)
        }
    }

    public func setTheme(
        named name: String,
        isPreview: Bool = false,
        applyingTo controller: TerminalController? = nil
    ) {
        setSelection(Self.resolveSelection(from: name), isPreview: isPreview, applyingTo: controller)
    }

    public func setCustomOverrides(
        _ overrides: [String: String],
        applyingTo controller: TerminalController? = nil
    ) {
        customOverrides = overrides
        if let controller {
            apply(to: controller)
        }
    }

    public func updateSystemIsDark(_ isDark: Bool, applyingTo controller: TerminalController? = nil) {
        guard systemIsDark != isDark else { return }
        systemIsDark = isDark
        if selection.isAdaptive, let controller {
            apply(to: controller)
        }
    }

    public func apply(to controller: TerminalController) {
        TerminalColors.setIsDark(activePalette.isDark, isFixed: tabThemes.isInUse, for: controller)
        // The last terminal with its own theme can have left the controller on the wrong side. That would show for a moment.
        if hadTabThemes, !tabThemes.isInUse { controller.setColorScheme(effectiveColorScheme) }
        hadTabThemes = tabThemes.isInUse
        controller.setTheme(terminalTheme)
        controller.setColorScheme(effectiveColorScheme)
    }

    public static func resolveSingleSelection(from raw: String, fallbackDark: Bool) -> ThemeSelection {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        let fallback: ThemeSelection = fallbackDark
            ? .preset(ThemePresets.crispDark.id)
            : .preset(ThemePresets.crispLight.id)
        if trimmed.isEmpty {
            return fallback
        }
        if lowered == "light" {
            return .preset(ThemePresets.crispLight.id)
        }
        if lowered == "dark" {
            return .preset(ThemePresets.crispDark.id)
        }
        if let preset = ThemePresets.preset(id: trimmed) {
            return .preset(preset.id)
        }
        if let ghostty = findGhosttyTheme(named: trimmed) {
            return .ghostty(ghostty.name)
        }
        return fallback
    }

    public static func resolveSelection(from themeName: String) -> ThemeSelection {
        let trimmed = themeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if trimmed.isEmpty || lowered == "auto" {
            return .auto
        }
        if lowered.hasPrefix("auto:") {
            let pairID = String(lowered.dropFirst("auto:".count))
            if pairID == "crisp" {
                return .auto
            }
            if let pair = AdaptiveThemePair.pair(id: pairID) {
                return .adaptive(pair.id)
            }
            return .auto
        }
        if lowered.contains("light:") && lowered.contains("dark:") {
            var lightValue: String?
            var darkValue: String?
            for segment in trimmed.split(separator: ",", omittingEmptySubsequences: true) {
                let piece = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let colonIdx = piece.firstIndex(of: ":") else { continue }
                let key = piece[..<colonIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let value = piece[piece.index(after: colonIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if key == "light" {
                    lightValue = value
                } else if key == "dark" {
                    darkValue = value
                }
            }
            if let lightValue, let darkValue {
                let resolvedLight = resolveSingleSelection(from: lightValue, fallbackDark: false)
                let resolvedDark = resolveSingleSelection(from: darkValue, fallbackDark: true)
                return .customAdaptive(light: resolvedLight.configValue, dark: resolvedDark.configValue)
            }
        }
        if lowered == "light" {
            return .preset(ThemePresets.crispLight.id)
        }
        if lowered == "dark" {
            return .preset(ThemePresets.crispDark.id)
        }
        if let preset = ThemePresets.preset(id: trimmed) {
            return .preset(preset.id)
        }
        if let ghostty = findGhosttyTheme(named: trimmed) {
            return .ghostty(ghostty.name)
        }
        return .auto
    }

    public static func findGhosttyTheme(named name: String) -> GhosttyThemeDefinition? {
        if let exact = GhosttyThemeCatalog.theme(named: name) {
            return exact
        }
        let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return GhosttyThemeCatalog.allThemes.first { $0.name.lowercased() == lowered }
    }

    public static func detectSystemIsDark() -> Bool {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)
        return appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func selection(from mode: ThemeAppearanceMode) -> ThemeSelection {
        switch mode {
        case .auto: .auto
        case .crispLight: .preset(ThemePresets.crispLight.id)
        case .crispDark: .preset(ThemePresets.crispDark.id)
        }
    }
}
