import AppKit
import Foundation
import GhosttyTerminal
import GhosttyTheme
import Observation

public enum ThemeAppearanceMode: String, CaseIterable, Sendable {
    case auto
    case crispLight
    case crispDark

    public var menuTitle: String {
        switch self {
        case .auto: "Auto (System)"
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

@MainActor
@Observable
public final class ThemeRegistry {
    public private(set) var mode: ThemeAppearanceMode
    public private(set) var systemIsDark: Bool

    public init(
        mode: ThemeAppearanceMode = .auto,
        systemIsDark: Bool = ThemeRegistry.detectSystemIsDark()
    ) {
        self.mode = mode
        self.systemIsDark = systemIsDark
    }

    public var activePalette: NekoxThemePalette {
        switch mode {
        case .auto:
            systemIsDark ? ThemePresets.crispDark : ThemePresets.crispLight
        case .crispLight:
            ThemePresets.crispLight
        case .crispDark:
            ThemePresets.crispDark
        }
    }

    public var effectiveColorScheme: TerminalColorScheme {
        activePalette.isDark ? .dark : .light
    }

    public var preferredNSAppearance: NSAppearance? {
        switch mode {
        case .auto: nil
        case .crispLight: NSAppearance(named: .aqua)
        case .crispDark: NSAppearance(named: .darkAqua)
        }
    }

    public var terminalTheme: TerminalTheme {
        ThemePresets.defaultGhosttyTheme
    }

    /// Number of community themes available via GhosttyTheme (wired for M5 picker).
    public var catalogThemeCount: Int {
        GhosttyThemeCatalog.allThemes.count
    }

    public func ghosttyTheme(named name: String) -> GhosttyThemeDefinition? {
        GhosttyThemeCatalog.theme(named: name)
    }

    public func setMode(_ newMode: ThemeAppearanceMode, applyingTo controller: TerminalController? = nil) {
        mode = newMode
        if let controller {
            apply(to: controller)
        }
    }

    public func updateSystemIsDark(_ isDark: Bool, applyingTo controller: TerminalController? = nil) {
        guard systemIsDark != isDark else { return }
        systemIsDark = isDark
        if mode == .auto, let controller {
            apply(to: controller)
        }
    }

    public func apply(to controller: TerminalController) {
        controller.setTheme(terminalTheme)
        controller.setColorScheme(effectiveColorScheme)
    }

    public static func detectSystemIsDark() -> Bool {
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)
        return appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
