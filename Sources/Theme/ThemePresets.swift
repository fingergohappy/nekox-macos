import AppKit
import Foundation
import GhosttyTerminal
import GhosttyTheme
import SwiftUI

public struct ThemeColorHex: Sendable, Hashable {
    public let rawValue: String
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(_ hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        precondition(stripped.count == 6, "Invalid hex color: \(hex)")
        guard
            let r = UInt8(stripped.prefix(2), radix: 16),
            let g = UInt8(stripped.dropFirst(2).prefix(2), radix: 16),
            let b = UInt8(stripped.dropFirst(4).prefix(2), radix: 16)
        else {
            preconditionFailure("Invalid hex digits in color: \(hex)")
        }
        let upper = stripped.uppercased()
        self.rawValue = "#\(upper)"
        self.red = r
        self.green = g
        self.blue = b
    }

    public init?(parsing hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.count == 6,
              let r = UInt8(stripped.prefix(2), radix: 16),
              let g = UInt8(stripped.dropFirst(2).prefix(2), radix: 16),
              let b = UInt8(stripped.dropFirst(4).prefix(2), radix: 16)
        else {
            return nil
        }
        let upper = stripped.uppercased()
        self.rawValue = "#\(upper)"
        self.red = r
        self.green = g
        self.blue = b
    }

    public var ghosttyHex: String {
        String(rawValue.dropFirst())
    }

    public var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(red) / 255.0,
            green: CGFloat(green) / 255.0,
            blue: CGFloat(blue) / 255.0,
            alpha: 1.0
        )
    }

    public var swiftUIColor: Color {
        Color(
            .sRGB,
            red: Double(red) / 255.0,
            green: Double(green) / 255.0,
            blue: Double(blue) / 255.0,
            opacity: 1.0
        )
    }

    /// WCAG relative luminance in sRGB [0, 1].
    public var relativeLuminance: Double {
        func linearize(_ channel: UInt8) -> Double {
            let s = Double(channel) / 255.0
            return s <= 0.03928 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    /// WCAG contrast ratio in [1, 21].
    public func contrastRatio(against other: ThemeColorHex) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    /// Linearly blends this color toward `other` in sRGB space.
    /// `ratio == 0` returns `self`; `ratio == 1` returns `other`.
    public func blended(with other: ThemeColorHex, ratio: Double) -> ThemeColorHex {
        let t = min(max(ratio, 0.0), 1.0)
        func lerp(_ a: UInt8, _ b: UInt8) -> UInt8 {
            let value = Double(a) * (1.0 - t) + Double(b) * t
            return UInt8(min(max(value.rounded(), 0.0), 255.0))
        }
        let r = lerp(red, other.red)
        let g = lerp(green, other.green)
        let b = lerp(blue, other.blue)
        return ThemeColorHex(String(format: "#%02X%02X%02X", r, g, b))
    }

    /// Iteratively blends toward white or black until `contrastRatio(against: background) >= minRatio`.
    public func ensuringContrast(
        against background: ThemeColorHex,
        minRatio: Double,
        preferLight: Bool
    ) -> ThemeColorHex {
        if contrastRatio(against: background) >= minRatio {
            return self
        }
        let target = preferLight ? ThemeColorHex("#FFFFFF") : ThemeColorHex("#000000")
        var candidate = self
        for step in 1 ... 20 {
            let ratio = Double(step) / 20.0
            candidate = blended(with: target, ratio: ratio)
            if candidate.contrastRatio(against: background) >= minRatio {
                return candidate
            }
        }
        return target
    }
}

public struct NekoxThemePalette: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let isDark: Bool

    // Surface tokens (DESIGN.md section 5.2)
    public let bgTerminal: ThemeColorHex
    public let bgSidebar: ThemeColorHex
    public let bgHeader: ThemeColorHex
    public let bgElevated: ThemeColorHex
    public let bgSelected: ThemeColorHex

    // Border & focus tokens
    public let borderSubtle: ThemeColorHex
    public let borderFocusSidebar: ThemeColorHex
    public let borderFocusTerminal: ThemeColorHex

    // Text tokens
    public let textPrimary: ThemeColorHex
    public let textSecondary: ThemeColorHex
    public let textMuted: ThemeColorHex

    // Status & brand tokens
    public let stateWaiting: ThemeColorHex
    public let stateRunning: ThemeColorHex
    public let stateDone: ThemeColorHex
    public let stateDanger: ThemeColorHex
    public let brandShell: ThemeColorHex

    // Terminal cursor & selection
    public let cursorColor: ThemeColorHex
    public let cursorText: ThemeColorHex
    public let selectionBackground: ThemeColorHex
    public let selectionForeground: ThemeColorHex

    // ANSI 0..15
    public let ansiPalette: [ThemeColorHex]

    // 5 preview swatches displayed in the theme picker
    public let swatches: [ThemeColorHex]

    public init(
        id: String,
        name: String,
        subtitle: String = "",
        isDark: Bool,
        bgTerminal: ThemeColorHex,
        bgSidebar: ThemeColorHex,
        bgHeader: ThemeColorHex,
        bgElevated: ThemeColorHex,
        bgSelected: ThemeColorHex,
        borderSubtle: ThemeColorHex,
        borderFocusSidebar: ThemeColorHex,
        borderFocusTerminal: ThemeColorHex,
        textPrimary: ThemeColorHex,
        textSecondary: ThemeColorHex,
        textMuted: ThemeColorHex,
        stateWaiting: ThemeColorHex,
        stateRunning: ThemeColorHex,
        stateDone: ThemeColorHex,
        stateDanger: ThemeColorHex,
        brandShell: ThemeColorHex,
        cursorColor: ThemeColorHex,
        cursorText: ThemeColorHex,
        selectionBackground: ThemeColorHex,
        selectionForeground: ThemeColorHex,
        ansiPalette: [ThemeColorHex],
        swatches: [ThemeColorHex]? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.isDark = isDark
        self.bgTerminal = bgTerminal
        self.bgSidebar = bgSidebar
        self.bgHeader = bgHeader
        self.bgElevated = bgElevated
        self.bgSelected = bgSelected
        self.borderSubtle = borderSubtle
        self.borderFocusSidebar = borderFocusSidebar
        self.borderFocusTerminal = borderFocusTerminal
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.stateWaiting = stateWaiting
        self.stateRunning = stateRunning
        self.stateDone = stateDone
        self.stateDanger = stateDanger
        self.brandShell = brandShell
        self.cursorColor = cursorColor
        self.cursorText = cursorText
        self.selectionBackground = selectionBackground
        self.selectionForeground = selectionForeground
        self.ansiPalette = ansiPalette
        if let swatches, swatches.count == 5 {
            self.swatches = swatches
        } else {
            self.swatches = [bgSidebar, bgTerminal, textPrimary, borderFocusSidebar, stateDone]
        }
    }

    public var allSemanticTokens: [String: ThemeColorHex] {
        [
            "bg.terminal": bgTerminal,
            "bg.sidebar": bgSidebar,
            "bg.header": bgHeader,
            "bg.elevated": bgElevated,
            "bg.selected": bgSelected,
            "border.subtle": borderSubtle,
            "border.focus.sidebar": borderFocusSidebar,
            "border.focus.terminal": borderFocusTerminal,
            "text.primary": textPrimary,
            "text.secondary": textSecondary,
            "text.muted": textMuted,
            "state.waiting": stateWaiting,
            "state.running": stateRunning,
            "state.done": stateDone,
            "state.danger": stateDanger,
            "brand.shell": brandShell,
            "cursor.color": cursorColor,
            "cursor.text": cursorText,
            "selection.background": selectionBackground,
            "selection.foreground": selectionForeground,
        ]
    }

    public func applyingOverrides(_ overrides: [String: String]) -> NekoxThemePalette {
        guard !overrides.isEmpty else { return self }

        var bgTerminal = self.bgTerminal
        var bgSidebar = self.bgSidebar
        var bgHeader = self.bgHeader
        var bgElevated = self.bgElevated
        var bgSelected = self.bgSelected
        var borderSubtle = self.borderSubtle
        var borderFocusSidebar = self.borderFocusSidebar
        var borderFocusTerminal = self.borderFocusTerminal
        var textPrimary = self.textPrimary
        var textSecondary = self.textSecondary
        var textMuted = self.textMuted
        var stateWaiting = self.stateWaiting
        var stateRunning = self.stateRunning
        var stateDone = self.stateDone
        var stateDanger = self.stateDanger
        var brandShell = self.brandShell
        var cursorColor = self.cursorColor
        var cursorText = self.cursorText
        var selectionBackground = self.selectionBackground
        var selectionForeground = self.selectionForeground
        var ansiPalette = self.ansiPalette

        for (rawKey, rawValue) in overrides {
            guard let color = ThemeColorHex(parsing: rawValue) else { continue }
            let key = rawKey
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "_", with: ".")

            switch key {
            case "bg.terminal": bgTerminal = color
            case "bg.sidebar": bgSidebar = color
            case "bg.header": bgHeader = color
            case "bg.elevated": bgElevated = color
            case "bg.selected": bgSelected = color
            case "border.subtle": borderSubtle = color
            case "border.focus.sidebar": borderFocusSidebar = color
            case "border.focus.terminal": borderFocusTerminal = color
            case "text.primary": textPrimary = color
            case "text.secondary": textSecondary = color
            case "text.muted": textMuted = color
            case "state.waiting": stateWaiting = color
            case "state.running": stateRunning = color
            case "state.done": stateDone = color
            case "state.danger": stateDanger = color
            case "brand.shell": brandShell = color
            case "cursor.color": cursorColor = color
            case "cursor.text": cursorText = color
            case "selection.background": selectionBackground = color
            case "selection.foreground": selectionForeground = color
            default:
                if key.hasPrefix("ansi.") {
                    let indexStr = key.dropFirst("ansi.".count)
                    if let idx = Int(indexStr), idx >= 0, idx < ansiPalette.count {
                        ansiPalette[idx] = color
                    }
                }
            }
        }

        return NekoxThemePalette(
            id: id,
            name: name,
            subtitle: subtitle,
            isDark: bgTerminal.relativeLuminance < 0.22,
            bgTerminal: bgTerminal,
            bgSidebar: bgSidebar,
            bgHeader: bgHeader,
            bgElevated: bgElevated,
            bgSelected: bgSelected,
            borderSubtle: borderSubtle,
            borderFocusSidebar: borderFocusSidebar,
            borderFocusTerminal: borderFocusTerminal,
            textPrimary: textPrimary,
            textSecondary: textSecondary,
            textMuted: textMuted,
            stateWaiting: stateWaiting,
            stateRunning: stateRunning,
            stateDone: stateDone,
            stateDanger: stateDanger,
            brandShell: brandShell,
            cursorColor: cursorColor,
            cursorText: cursorText,
            selectionBackground: selectionBackground,
            selectionForeground: selectionForeground,
            ansiPalette: ansiPalette,
            swatches: [bgSidebar, bgTerminal, textPrimary, borderFocusSidebar, stateDone]
        )
    }

    public static func fromGhosttyTheme(_ definition: GhosttyThemeDefinition) -> NekoxThemePalette {
        let isDark = definition.isDark
        let fallback = isDark ? ThemePresets.crispDark : ThemePresets.crispLight
        let black = ThemeColorHex("#000000")
        let white = ThemeColorHex("#FFFFFF")

        let bgTerminal = ThemeColorHex(parsing: definition.background) ?? fallback.bgTerminal
        let rawFG = ThemeColorHex(parsing: definition.foreground) ?? fallback.textPrimary
        let textPrimary = rawFG.ensuringContrast(
            against: bgTerminal,
            minRatio: 4.5,
            preferLight: isDark
        )

        var ansi: [ThemeColorHex] = []
        ansi.reserveCapacity(16)
        for idx in 0 ..< 16 {
            if let raw = definition.palette[idx], let parsed = ThemeColorHex(parsing: raw) {
                ansi.append(parsed)
            } else {
                ansi.append(fallback.ansiPalette[idx])
            }
        }

        // Derive harmonious UI chrome around the terminal background.
        let bgSidebar: ThemeColorHex
        let bgHeader: ThemeColorHex
        let bgElevated: ThemeColorHex
        let borderSubtle: ThemeColorHex
        if isDark {
            if bgTerminal.relativeLuminance < 0.008 {
                bgSidebar = bgTerminal.blended(with: white, ratio: 0.05)
                bgHeader = bgTerminal.blended(with: white, ratio: 0.03)
            } else {
                bgSidebar = bgTerminal.blended(with: black, ratio: 0.18)
                bgHeader = bgTerminal.blended(with: black, ratio: 0.11)
            }
            bgElevated = bgTerminal.blended(with: white, ratio: 0.09)
            borderSubtle = bgTerminal.blended(with: white, ratio: 0.14)
        } else {
            bgSidebar = bgTerminal.blended(with: black, ratio: 0.045)
            bgHeader = bgTerminal.blended(with: black, ratio: 0.025)
            bgElevated = bgTerminal.blended(with: black, ratio: 0.085)
            borderSubtle = bgTerminal.blended(with: black, ratio: 0.12)
        }

        let rawBlue = ThemeColorHex(parsing: definition.palette[4] ?? "")
            ?? ThemeColorHex(parsing: definition.palette[12] ?? "")
            ?? fallback.borderFocusSidebar
        let rawCyan = ThemeColorHex(parsing: definition.palette[6] ?? "")
            ?? ThemeColorHex(parsing: definition.palette[14] ?? "")
            ?? fallback.borderFocusTerminal
        let rawGreen = ThemeColorHex(parsing: definition.palette[2] ?? "")
            ?? fallback.stateDone
        let rawOrange = ThemeColorHex(parsing: definition.palette[3] ?? "")
            ?? fallback.stateWaiting
        let rawRed = ThemeColorHex(parsing: definition.palette[1] ?? "")
            ?? fallback.stateDanger

        let borderFocusSidebar = rawBlue.ensuringContrast(
            against: bgSidebar,
            minRatio: 3.0,
            preferLight: isDark
        )
        let borderFocusTerminal = rawCyan.ensuringContrast(
            against: bgHeader,
            minRatio: 3.0,
            preferLight: isDark
        )
        let stateWaiting = rawOrange.ensuringContrast(
            against: bgSidebar,
            minRatio: 3.0,
            preferLight: isDark
        )
        let stateRunning = rawCyan.ensuringContrast(
            against: bgSidebar,
            minRatio: 3.0,
            preferLight: isDark
        )
        let stateDone = rawGreen.ensuringContrast(
            against: bgSidebar,
            minRatio: 3.0,
            preferLight: isDark
        )
        let stateDanger = rawRed.ensuringContrast(
            against: bgSidebar,
            minRatio: 3.0,
            preferLight: isDark
        )

        let bgSelected = bgSidebar.blended(with: borderFocusSidebar, ratio: isDark ? 0.20 : 0.13)
        let textSecondary = textPrimary.blended(with: bgSidebar, ratio: isDark ? 0.34 : 0.38)
        let textMuted = textPrimary.blended(with: bgSidebar, ratio: isDark ? 0.56 : 0.56)
        let brandShell = textSecondary

        let cursorColor = definition.cursorColor.flatMap(ThemeColorHex.init(parsing:)) ?? borderFocusTerminal
        let cursorText = definition.cursorText.flatMap(ThemeColorHex.init(parsing:)) ?? bgTerminal
        let selectionBackground = definition.selectionBackground.flatMap(ThemeColorHex.init(parsing:))
            ?? bgTerminal.blended(with: borderFocusSidebar, ratio: isDark ? 0.28 : 0.20)
        let selectionForeground = definition.selectionForeground.flatMap(ThemeColorHex.init(parsing:)) ?? textPrimary

        return NekoxThemePalette(
            id: definition.name,
            name: definition.name,
            subtitle: isDark ? "GhosttyTheme · 深色社区主题" : "GhosttyTheme · 浅色社区主题",
            isDark: isDark,
            bgTerminal: bgTerminal,
            bgSidebar: bgSidebar,
            bgHeader: bgHeader,
            bgElevated: bgElevated,
            bgSelected: bgSelected,
            borderSubtle: borderSubtle,
            borderFocusSidebar: borderFocusSidebar,
            borderFocusTerminal: borderFocusTerminal,
            textPrimary: textPrimary,
            textSecondary: textSecondary,
            textMuted: textMuted,
            stateWaiting: stateWaiting,
            stateRunning: stateRunning,
            stateDone: stateDone,
            stateDanger: stateDanger,
            brandShell: brandShell,
            cursorColor: cursorColor,
            cursorText: cursorText,
            selectionBackground: selectionBackground,
            selectionForeground: selectionForeground,
            ansiPalette: ansi,
            swatches: [bgSidebar, bgTerminal, textPrimary, borderFocusSidebar, stateDone]
        )
    }

    /// `subtitle` in the language of the app.
    @MainActor
    public var localizedSubtitle: String {
        let english: String = switch id {
        case "crisp-light": "Default light · pure white, cool gray"
        case "crisp-dark": "Default dark · graphite, blue and cyan"
        case "tokyo-night": "Deep indigo night"
        case "catppuccin-mocha": "Soft pastel dark"
        case "catppuccin-latte": "Clear cool light"
        case "nord": "Arctic blue gray"
        case "one-dark-pro": "Classic VS Code dark"
        case "rose-pine": "Muted plum and rose"
        case "dracula": "Vivid pink and purple"
        case "gruvbox-dark": "Retro warm brown"
        case "github-light": "White, high contrast"
        case "github-dark": "Deep navy gray"
        default: isDark ? "Dark" : "Light"
        }
        return L10n.s(subtitle, english)
    }

    public func toGhosttyTerminalConfiguration() -> TerminalConfiguration {
        TerminalConfiguration { builder in
            builder.withBackground(bgTerminal.ghosttyHex)
            builder.withForeground(textPrimary.ghosttyHex)
            builder.withCursorColor(cursorColor.rawValue)
            builder.withCursorText(cursorText.rawValue)
            builder.withSelectionBackground(selectionBackground.rawValue)
            builder.withSelectionForeground(selectionForeground.rawValue)
            for (index, color) in ansiPalette.enumerated() {
                builder.withPalette(index, color: color.rawValue)
            }
        }
    }
}

public enum ThemePresets {
    /// Padding on each side of the grid, in points. `AxonTerminalSlot` computes grid sizes from it.
    public static let terminalPaddingX = 16
    public static let terminalPaddingY = 14

    public static let baseGhosttyConfiguration = TerminalConfiguration { builder in
        builder.withFontFamily(TerminalFont.family)
        builder.withFontSize(13)
        builder.withCursorStyle(.block)
        builder.withCursorStyleBlink(true)
        builder.withWindowPaddingX(terminalPaddingX)
        builder.withWindowPaddingY(terminalPaddingY)
        builder.withCustom("window-padding-balance", "true")
        builder.withCustom("adjust-cell-height", "12%")
        builder.withCustom("scrollback-limit", "2000000")
        builder.withCustom("copy-on-select", "clipboard")
        // Nobody is asked: `NekoxClipboardConfirmation` decides. With "allow", panes in the background could write too.
        builder.withCustom("clipboard-write", "ask")
        builder.withCustom("clipboard-read", "deny")
        builder.withCustom("link-url", "true")
        // Shift always selects, and `LinkTerminalView` finds links with it. A program cannot ask for it (XTSHIFTESCAPE).
        builder.withCustom("mouse-shift-capture", "never")
        builder.withCustom("image-storage-limit", "64000000")
    }

    /// 1. Crisp Light — pure white, cool neutral grays, zero yellow cast.
    public static let crispLight = NekoxThemePalette(
        id: "crisp-light",
        name: "Crisp Light",
        subtitle: "默认浅色 · 纯白苹果冷灰",
        isDark: false,
        bgTerminal: ThemeColorHex("#FFFFFF"),
        bgSidebar: ThemeColorHex("#F5F6F8"),
        bgHeader: ThemeColorHex("#FAFAFB"),
        bgElevated: ThemeColorHex("#ECEEF2"),
        bgSelected: ThemeColorHex("#EAF2FF"),
        borderSubtle: ThemeColorHex("#E5E7EB"),
        borderFocusSidebar: ThemeColorHex("#2563EB"),
        borderFocusTerminal: ThemeColorHex("#0891B2"),
        textPrimary: ThemeColorHex("#111827"),
        textSecondary: ThemeColorHex("#64748B"),
        textMuted: ThemeColorHex("#94A3B8"),
        stateWaiting: ThemeColorHex("#EA580C"),
        stateRunning: ThemeColorHex("#0891B2"),
        stateDone: ThemeColorHex("#16A34A"),
        stateDanger: ThemeColorHex("#DC2626"),
        brandShell: ThemeColorHex("#64748B"),
        cursorColor: ThemeColorHex("#0891B2"),
        cursorText: ThemeColorHex("#FFFFFF"),
        selectionBackground: ThemeColorHex("#DBEAFE"),
        selectionForeground: ThemeColorHex("#111827"),
        ansiPalette: [
            ThemeColorHex("#1F2937"),
            ThemeColorHex("#DC2626"),
            ThemeColorHex("#16A34A"),
            ThemeColorHex("#D97706"),
            ThemeColorHex("#2563EB"),
            ThemeColorHex("#7C3AED"),
            ThemeColorHex("#0891B2"),
            ThemeColorHex("#E2E8F0"),
            ThemeColorHex("#64748B"),
            ThemeColorHex("#EF4444"),
            ThemeColorHex("#15803D"),
            ThemeColorHex("#B45309"),
            ThemeColorHex("#1D4ED8"),
            ThemeColorHex("#6D28D9"),
            ThemeColorHex("#0E7490"),
            ThemeColorHex("#F8FAFC"),
        ],
        swatches: [
            ThemeColorHex("#F5F6F8"),
            ThemeColorHex("#FFFFFF"),
            ThemeColorHex("#111827"),
            ThemeColorHex("#2563EB"),
            ThemeColorHex("#16A34A"),
        ]
    )

    /// 2. Crisp Dark — cool carbon black, slate graphite chrome, cobalt/cyan focus accents.
    public static let crispDark = NekoxThemePalette(
        id: "crisp-dark",
        name: "Crisp Dark",
        subtitle: "默认深色 · 碳黑石墨蓝青",
        isDark: true,
        bgTerminal: ThemeColorHex("#111214"),
        bgSidebar: ThemeColorHex("#181A1E"),
        bgHeader: ThemeColorHex("#14161A"),
        bgElevated: ThemeColorHex("#23262D"),
        bgSelected: ThemeColorHex("#1C273A"),
        borderSubtle: ThemeColorHex("#272A32"),
        borderFocusSidebar: ThemeColorHex("#3B82F6"),
        borderFocusTerminal: ThemeColorHex("#22D3EE"),
        textPrimary: ThemeColorHex("#E6EAF0"),
        textSecondary: ThemeColorHex("#8B93A3"),
        textMuted: ThemeColorHex("#5C6474"),
        stateWaiting: ThemeColorHex("#FB923C"),
        stateRunning: ThemeColorHex("#22D3EE"),
        stateDone: ThemeColorHex("#34D399"),
        stateDanger: ThemeColorHex("#F87171"),
        brandShell: ThemeColorHex("#8B93A3"),
        cursorColor: ThemeColorHex("#22D3EE"),
        cursorText: ThemeColorHex("#111214"),
        selectionBackground: ThemeColorHex("#263B59"),
        selectionForeground: ThemeColorHex("#E6EAF0"),
        ansiPalette: [
            ThemeColorHex("#181A1E"),
            ThemeColorHex("#F87171"),
            ThemeColorHex("#34D399"),
            ThemeColorHex("#FBBF24"),
            ThemeColorHex("#60A5FA"),
            ThemeColorHex("#C084FC"),
            ThemeColorHex("#22D3EE"),
            ThemeColorHex("#CBD5E1"),
            ThemeColorHex("#5C6474"),
            ThemeColorHex("#FCA5A5"),
            ThemeColorHex("#6EE7B7"),
            ThemeColorHex("#FCD34D"),
            ThemeColorHex("#93C5FD"),
            ThemeColorHex("#D8B4FE"),
            ThemeColorHex("#67E8F9"),
            ThemeColorHex("#F8FAFC"),
        ],
        swatches: [
            ThemeColorHex("#181A1E"),
            ThemeColorHex("#111214"),
            ThemeColorHex("#E6EAF0"),
            ThemeColorHex("#3B82F6"),
            ThemeColorHex("#34D399"),
        ]
    )

    /// 3. Tokyo Night
    public static let tokyoNight = NekoxThemePalette(
        id: "tokyo-night",
        name: "Tokyo Night",
        subtitle: "深靛蓝冷夜",
        isDark: true,
        bgTerminal: ThemeColorHex("#1A1B26"),
        bgSidebar: ThemeColorHex("#16161E"),
        bgHeader: ThemeColorHex("#13131A"),
        bgElevated: ThemeColorHex("#24283B"),
        bgSelected: ThemeColorHex("#283457"),
        borderSubtle: ThemeColorHex("#292E42"),
        borderFocusSidebar: ThemeColorHex("#7AA2F7"),
        borderFocusTerminal: ThemeColorHex("#7DCFFF"),
        textPrimary: ThemeColorHex("#C0CAF5"),
        textSecondary: ThemeColorHex("#9AA5CE"),
        textMuted: ThemeColorHex("#565F89"),
        stateWaiting: ThemeColorHex("#FF9E64"),
        stateRunning: ThemeColorHex("#7DCFFF"),
        stateDone: ThemeColorHex("#9ECE6A"),
        stateDanger: ThemeColorHex("#F7768E"),
        brandShell: ThemeColorHex("#9AA5CE"),
        cursorColor: ThemeColorHex("#C0CAF5"),
        cursorText: ThemeColorHex("#1A1B26"),
        selectionBackground: ThemeColorHex("#33467C"),
        selectionForeground: ThemeColorHex("#C0CAF5"),
        ansiPalette: [
            ThemeColorHex("#15161E"),
            ThemeColorHex("#F7768E"),
            ThemeColorHex("#9ECE6A"),
            ThemeColorHex("#E0AF68"),
            ThemeColorHex("#7AA2F7"),
            ThemeColorHex("#BB9AF7"),
            ThemeColorHex("#7DCFFF"),
            ThemeColorHex("#A9B1D6"),
            ThemeColorHex("#414868"),
            ThemeColorHex("#F7768E"),
            ThemeColorHex("#9ECE6A"),
            ThemeColorHex("#E0AF68"),
            ThemeColorHex("#7AA2F7"),
            ThemeColorHex("#BB9AF7"),
            ThemeColorHex("#7DCFFF"),
            ThemeColorHex("#C0CAF5"),
        ],
        swatches: [
            ThemeColorHex("#16161E"),
            ThemeColorHex("#1A1B26"),
            ThemeColorHex("#C0CAF5"),
            ThemeColorHex("#7AA2F7"),
            ThemeColorHex("#9ECE6A"),
        ]
    )

    /// 4. Catppuccin Mocha
    public static let catppuccinMocha = NekoxThemePalette(
        id: "catppuccin-mocha",
        name: "Catppuccin Mocha",
        subtitle: "柔和马卡龙暗色",
        isDark: true,
        bgTerminal: ThemeColorHex("#1E1E2E"),
        bgSidebar: ThemeColorHex("#181825"),
        bgHeader: ThemeColorHex("#14141F"),
        bgElevated: ThemeColorHex("#313244"),
        bgSelected: ThemeColorHex("#2B2A46"),
        borderSubtle: ThemeColorHex("#313244"),
        borderFocusSidebar: ThemeColorHex("#CBA6F7"),
        borderFocusTerminal: ThemeColorHex("#89DCEB"),
        textPrimary: ThemeColorHex("#CDD6F4"),
        textSecondary: ThemeColorHex("#A6ADC8"),
        textMuted: ThemeColorHex("#6C7086"),
        stateWaiting: ThemeColorHex("#FAB387"),
        stateRunning: ThemeColorHex("#89DCEB"),
        stateDone: ThemeColorHex("#A6E3A1"),
        stateDanger: ThemeColorHex("#F38BA8"),
        brandShell: ThemeColorHex("#A6ADC8"),
        cursorColor: ThemeColorHex("#F5E0DC"),
        cursorText: ThemeColorHex("#1E1E2E"),
        selectionBackground: ThemeColorHex("#45475A"),
        selectionForeground: ThemeColorHex("#CDD6F4"),
        ansiPalette: [
            ThemeColorHex("#45475A"),
            ThemeColorHex("#F38BA8"),
            ThemeColorHex("#A6E3A1"),
            ThemeColorHex("#F9E2AF"),
            ThemeColorHex("#89B4FA"),
            ThemeColorHex("#F5C2E7"),
            ThemeColorHex("#94E2D5"),
            ThemeColorHex("#BAC2DE"),
            ThemeColorHex("#585B70"),
            ThemeColorHex("#F38BA8"),
            ThemeColorHex("#A6E3A1"),
            ThemeColorHex("#F9E2AF"),
            ThemeColorHex("#89B4FA"),
            ThemeColorHex("#F5C2E7"),
            ThemeColorHex("#94E2D5"),
            ThemeColorHex("#A6ADC8"),
        ],
        swatches: [
            ThemeColorHex("#181825"),
            ThemeColorHex("#1E1E2E"),
            ThemeColorHex("#CDD6F4"),
            ThemeColorHex("#CBA6F7"),
            ThemeColorHex("#A6E3A1"),
        ]
    )

    /// 5. Catppuccin Latte
    public static let catppuccinLatte = NekoxThemePalette(
        id: "catppuccin-latte",
        name: "Catppuccin Latte",
        subtitle: "清透冷白浅色",
        isDark: false,
        bgTerminal: ThemeColorHex("#EFF1F5"),
        bgSidebar: ThemeColorHex("#E6E9EF"),
        bgHeader: ThemeColorHex("#DCE0E8"),
        bgElevated: ThemeColorHex("#CCD0DA"),
        bgSelected: ThemeColorHex("#D5E1F8"),
        borderSubtle: ThemeColorHex("#BCC0CC"),
        borderFocusSidebar: ThemeColorHex("#1E66F5"),
        borderFocusTerminal: ThemeColorHex("#04A5E5"),
        textPrimary: ThemeColorHex("#4C4F69"),
        textSecondary: ThemeColorHex("#6C6F85"),
        textMuted: ThemeColorHex("#8C8FA1"),
        stateWaiting: ThemeColorHex("#FE640B"),
        stateRunning: ThemeColorHex("#04A5E5"),
        stateDone: ThemeColorHex("#40A02B"),
        stateDanger: ThemeColorHex("#D20F39"),
        brandShell: ThemeColorHex("#6C6F85"),
        cursorColor: ThemeColorHex("#1E66F5"),
        cursorText: ThemeColorHex("#EFF1F5"),
        selectionBackground: ThemeColorHex("#ACB0BE"),
        selectionForeground: ThemeColorHex("#4C4F69"),
        ansiPalette: [
            ThemeColorHex("#5C5F77"),
            ThemeColorHex("#D20F39"),
            ThemeColorHex("#40A02B"),
            ThemeColorHex("#DF8E1D"),
            ThemeColorHex("#1E66F5"),
            ThemeColorHex("#EA76CB"),
            ThemeColorHex("#179299"),
            ThemeColorHex("#ACB0BE"),
            ThemeColorHex("#6C6F85"),
            ThemeColorHex("#D20F39"),
            ThemeColorHex("#40A02B"),
            ThemeColorHex("#DF8E1D"),
            ThemeColorHex("#1E66F5"),
            ThemeColorHex("#EA76CB"),
            ThemeColorHex("#179299"),
            ThemeColorHex("#BCC0CC"),
        ],
        swatches: [
            ThemeColorHex("#E6E9EF"),
            ThemeColorHex("#EFF1F5"),
            ThemeColorHex("#4C4F69"),
            ThemeColorHex("#1E66F5"),
            ThemeColorHex("#40A02B"),
        ]
    )

    /// 6. Nord
    public static let nord = NekoxThemePalette(
        id: "nord",
        name: "Nord",
        subtitle: "北欧冰川冷蓝灰",
        isDark: true,
        bgTerminal: ThemeColorHex("#2E3440"),
        bgSidebar: ThemeColorHex("#272C36"),
        bgHeader: ThemeColorHex("#242933"),
        bgElevated: ThemeColorHex("#3B4252"),
        bgSelected: ThemeColorHex("#364559"),
        borderSubtle: ThemeColorHex("#434C5E"),
        borderFocusSidebar: ThemeColorHex("#88C0D0"),
        borderFocusTerminal: ThemeColorHex("#8FBCBB"),
        textPrimary: ThemeColorHex("#D8DEE9"),
        textSecondary: ThemeColorHex("#A5B1C2"),
        textMuted: ThemeColorHex("#6B778D"),
        stateWaiting: ThemeColorHex("#D08770"),
        stateRunning: ThemeColorHex("#88C0D0"),
        stateDone: ThemeColorHex("#A3BE8C"),
        stateDanger: ThemeColorHex("#BF616A"),
        brandShell: ThemeColorHex("#A5B1C2"),
        cursorColor: ThemeColorHex("#D8DEE9"),
        cursorText: ThemeColorHex("#2E3440"),
        selectionBackground: ThemeColorHex("#434C5E"),
        selectionForeground: ThemeColorHex("#ECEFF4"),
        ansiPalette: [
            ThemeColorHex("#3B4252"),
            ThemeColorHex("#BF616A"),
            ThemeColorHex("#A3BE8C"),
            ThemeColorHex("#EBCB8B"),
            ThemeColorHex("#81A1C1"),
            ThemeColorHex("#B48EAD"),
            ThemeColorHex("#88C0D0"),
            ThemeColorHex("#E5E9F0"),
            ThemeColorHex("#4C566A"),
            ThemeColorHex("#BF616A"),
            ThemeColorHex("#A3BE8C"),
            ThemeColorHex("#EBCB8B"),
            ThemeColorHex("#81A1C1"),
            ThemeColorHex("#B48EAD"),
            ThemeColorHex("#8FBCBB"),
            ThemeColorHex("#ECEFF4"),
        ],
        swatches: [
            ThemeColorHex("#272C36"),
            ThemeColorHex("#2E3440"),
            ThemeColorHex("#D8DEE9"),
            ThemeColorHex("#88C0D0"),
            ThemeColorHex("#A3BE8C"),
        ]
    )

    /// 7. One Dark Pro
    public static let oneDarkPro = NekoxThemePalette(
        id: "one-dark-pro",
        name: "One Dark Pro",
        subtitle: "经典 VS Code 暗色",
        isDark: true,
        bgTerminal: ThemeColorHex("#282C34"),
        bgSidebar: ThemeColorHex("#21252B"),
        bgHeader: ThemeColorHex("#1D2026"),
        bgElevated: ThemeColorHex("#323842"),
        bgSelected: ThemeColorHex("#2C3B50"),
        borderSubtle: ThemeColorHex("#3A404B"),
        borderFocusSidebar: ThemeColorHex("#61AFEF"),
        borderFocusTerminal: ThemeColorHex("#56B6C2"),
        textPrimary: ThemeColorHex("#B5BCC9"),
        textSecondary: ThemeColorHex("#8D95A5"),
        textMuted: ThemeColorHex("#5C6370"),
        stateWaiting: ThemeColorHex("#E5C07B"),
        stateRunning: ThemeColorHex("#56B6C2"),
        stateDone: ThemeColorHex("#98C379"),
        stateDanger: ThemeColorHex("#E06C75"),
        brandShell: ThemeColorHex("#8D95A5"),
        cursorColor: ThemeColorHex("#61AFEF"),
        cursorText: ThemeColorHex("#282C34"),
        selectionBackground: ThemeColorHex("#3E4451"),
        selectionForeground: ThemeColorHex("#D7DAE0"),
        ansiPalette: [
            ThemeColorHex("#21252B"),
            ThemeColorHex("#E06C75"),
            ThemeColorHex("#98C379"),
            ThemeColorHex("#E5C07B"),
            ThemeColorHex("#61AFEF"),
            ThemeColorHex("#C678DD"),
            ThemeColorHex("#56B6C2"),
            ThemeColorHex("#ABB2BF"),
            ThemeColorHex("#5C6370"),
            ThemeColorHex("#E06C75"),
            ThemeColorHex("#98C379"),
            ThemeColorHex("#E5C07B"),
            ThemeColorHex("#61AFEF"),
            ThemeColorHex("#C678DD"),
            ThemeColorHex("#56B6C2"),
            ThemeColorHex("#D7DAE0"),
        ],
        swatches: [
            ThemeColorHex("#21252B"),
            ThemeColorHex("#282C34"),
            ThemeColorHex("#B5BCC9"),
            ThemeColorHex("#61AFEF"),
            ThemeColorHex("#98C379"),
        ]
    )

    /// 8. Rosé Pine
    public static let rosePine = NekoxThemePalette(
        id: "rose-pine",
        name: "Rosé Pine",
        subtitle: "紫烟冷玫低对比",
        isDark: true,
        bgTerminal: ThemeColorHex("#191724"),
        bgSidebar: ThemeColorHex("#1F1D2E"),
        bgHeader: ThemeColorHex("#1B1928"),
        bgElevated: ThemeColorHex("#26233A"),
        bgSelected: ThemeColorHex("#322C4A"),
        borderSubtle: ThemeColorHex("#312E45"),
        borderFocusSidebar: ThemeColorHex("#C4A7E7"),
        borderFocusTerminal: ThemeColorHex("#9CCFD8"),
        textPrimary: ThemeColorHex("#E0DEF4"),
        textSecondary: ThemeColorHex("#908CAA"),
        textMuted: ThemeColorHex("#6E6A86"),
        stateWaiting: ThemeColorHex("#F6C177"),
        stateRunning: ThemeColorHex("#9CCFD8"),
        stateDone: ThemeColorHex("#9CCFD8"),
        stateDanger: ThemeColorHex("#EB6F92"),
        brandShell: ThemeColorHex("#908CAA"),
        cursorColor: ThemeColorHex("#C4A7E7"),
        cursorText: ThemeColorHex("#191724"),
        selectionBackground: ThemeColorHex("#403D52"),
        selectionForeground: ThemeColorHex("#E0DEF4"),
        ansiPalette: [
            ThemeColorHex("#26233A"),
            ThemeColorHex("#EB6F92"),
            ThemeColorHex("#31748F"),
            ThemeColorHex("#F6C177"),
            ThemeColorHex("#9CCFD8"),
            ThemeColorHex("#C4A7E7"),
            ThemeColorHex("#EBBCBA"),
            ThemeColorHex("#E0DEF4"),
            ThemeColorHex("#6E6A86"),
            ThemeColorHex("#EB6F92"),
            ThemeColorHex("#31748F"),
            ThemeColorHex("#F6C177"),
            ThemeColorHex("#9CCFD8"),
            ThemeColorHex("#C4A7E7"),
            ThemeColorHex("#EBBCBA"),
            ThemeColorHex("#E0DEF4"),
        ],
        swatches: [
            ThemeColorHex("#1F1D2E"),
            ThemeColorHex("#191724"),
            ThemeColorHex("#E0DEF4"),
            ThemeColorHex("#C4A7E7"),
            ThemeColorHex("#9CCFD8"),
        ]
    )

    /// 9. Dracula
    public static let dracula = NekoxThemePalette(
        id: "dracula",
        name: "Dracula",
        subtitle: "高对比紫粉荧光",
        isDark: true,
        bgTerminal: ThemeColorHex("#282A36"),
        bgSidebar: ThemeColorHex("#21222C"),
        bgHeader: ThemeColorHex("#1D1E27"),
        bgElevated: ThemeColorHex("#343746"),
        bgSelected: ThemeColorHex("#3A3656"),
        borderSubtle: ThemeColorHex("#44475A"),
        borderFocusSidebar: ThemeColorHex("#BD93F9"),
        borderFocusTerminal: ThemeColorHex("#8BE9FD"),
        textPrimary: ThemeColorHex("#F8F8F2"),
        textSecondary: ThemeColorHex("#B4B8CE"),
        textMuted: ThemeColorHex("#6272A4"),
        stateWaiting: ThemeColorHex("#FFB86C"),
        stateRunning: ThemeColorHex("#8BE9FD"),
        stateDone: ThemeColorHex("#50FA7B"),
        stateDanger: ThemeColorHex("#FF5555"),
        brandShell: ThemeColorHex("#B4B8CE"),
        cursorColor: ThemeColorHex("#F8F8F2"),
        cursorText: ThemeColorHex("#282A36"),
        selectionBackground: ThemeColorHex("#44475A"),
        selectionForeground: ThemeColorHex("#F8F8F2"),
        ansiPalette: [
            ThemeColorHex("#21222C"),
            ThemeColorHex("#FF5555"),
            ThemeColorHex("#50FA7B"),
            ThemeColorHex("#F1FA8C"),
            ThemeColorHex("#BD93F9"),
            ThemeColorHex("#FF79C6"),
            ThemeColorHex("#8BE9FD"),
            ThemeColorHex("#F8F8F2"),
            ThemeColorHex("#6272A4"),
            ThemeColorHex("#FF6E6E"),
            ThemeColorHex("#69FF94"),
            ThemeColorHex("#FFFFA5"),
            ThemeColorHex("#D6ACFF"),
            ThemeColorHex("#FF92DF"),
            ThemeColorHex("#A4FFFF"),
            ThemeColorHex("#FFFFFF"),
        ],
        swatches: [
            ThemeColorHex("#21222C"),
            ThemeColorHex("#282A36"),
            ThemeColorHex("#F8F8F2"),
            ThemeColorHex("#BD93F9"),
            ThemeColorHex("#50FA7B"),
        ]
    )

    /// 10. Gruvbox Dark
    public static let gruvboxDark = NekoxThemePalette(
        id: "gruvbox-dark",
        name: "Gruvbox Dark",
        subtitle: "复古暖棕极客经典",
        isDark: true,
        bgTerminal: ThemeColorHex("#282828"),
        bgSidebar: ThemeColorHex("#1D2021"),
        bgHeader: ThemeColorHex("#191B1C"),
        bgElevated: ThemeColorHex("#3C3836"),
        bgSelected: ThemeColorHex("#36413C"),
        borderSubtle: ThemeColorHex("#504945"),
        borderFocusSidebar: ThemeColorHex("#83A598"),
        borderFocusTerminal: ThemeColorHex("#8EC07C"),
        textPrimary: ThemeColorHex("#EBDBB2"),
        textSecondary: ThemeColorHex("#BDAE93"),
        textMuted: ThemeColorHex("#928374"),
        stateWaiting: ThemeColorHex("#FE8019"),
        stateRunning: ThemeColorHex("#83A598"),
        stateDone: ThemeColorHex("#B8BB26"),
        stateDanger: ThemeColorHex("#FB4934"),
        brandShell: ThemeColorHex("#BDAE93"),
        cursorColor: ThemeColorHex("#EBDBB2"),
        cursorText: ThemeColorHex("#282828"),
        selectionBackground: ThemeColorHex("#504945"),
        selectionForeground: ThemeColorHex("#EBDBB2"),
        ansiPalette: [
            ThemeColorHex("#282828"),
            ThemeColorHex("#CC241D"),
            ThemeColorHex("#98971A"),
            ThemeColorHex("#D79921"),
            ThemeColorHex("#458588"),
            ThemeColorHex("#B16286"),
            ThemeColorHex("#689D6A"),
            ThemeColorHex("#A89984"),
            ThemeColorHex("#928374"),
            ThemeColorHex("#FB4934"),
            ThemeColorHex("#B8BB26"),
            ThemeColorHex("#FABD2F"),
            ThemeColorHex("#83A598"),
            ThemeColorHex("#D3869B"),
            ThemeColorHex("#8EC07C"),
            ThemeColorHex("#EBDBB2"),
        ],
        swatches: [
            ThemeColorHex("#1D2021"),
            ThemeColorHex("#282828"),
            ThemeColorHex("#EBDBB2"),
            ThemeColorHex("#83A598"),
            ThemeColorHex("#B8BB26"),
        ]
    )

    /// 11. GitHub Light
    public static let githubLight = NekoxThemePalette(
        id: "github-light",
        name: "GitHub Light",
        subtitle: "纯白高对比代码评审",
        isDark: false,
        bgTerminal: ThemeColorHex("#FFFFFF"),
        bgSidebar: ThemeColorHex("#F5F6F8"),
        bgHeader: ThemeColorHex("#F8F9FB"),
        bgElevated: ThemeColorHex("#EAEEF2"),
        bgSelected: ThemeColorHex("#E6F0FF"),
        borderSubtle: ThemeColorHex("#E2E7ED"),
        borderFocusSidebar: ThemeColorHex("#0969DA"),
        borderFocusTerminal: ThemeColorHex("#0550AE"),
        textPrimary: ThemeColorHex("#1F2328"),
        textSecondary: ThemeColorHex("#57606A"),
        textMuted: ThemeColorHex("#8C959F"),
        stateWaiting: ThemeColorHex("#BC4C00"),
        stateRunning: ThemeColorHex("#0969DA"),
        stateDone: ThemeColorHex("#1A7F37"),
        stateDanger: ThemeColorHex("#CF222E"),
        brandShell: ThemeColorHex("#57606A"),
        cursorColor: ThemeColorHex("#0969DA"),
        cursorText: ThemeColorHex("#FFFFFF"),
        selectionBackground: ThemeColorHex("#B6E3FF"),
        selectionForeground: ThemeColorHex("#1F2328"),
        ansiPalette: [
            ThemeColorHex("#24292F"),
            ThemeColorHex("#CF222E"),
            ThemeColorHex("#116329"),
            ThemeColorHex("#4D2D00"),
            ThemeColorHex("#0969DA"),
            ThemeColorHex("#8250DF"),
            ThemeColorHex("#1B7C83"),
            ThemeColorHex("#6E7781"),
            ThemeColorHex("#57606A"),
            ThemeColorHex("#A40E26"),
            ThemeColorHex("#1A7F37"),
            ThemeColorHex("#633C01"),
            ThemeColorHex("#218BFF"),
            ThemeColorHex("#A475F9"),
            ThemeColorHex("#3192AA"),
            ThemeColorHex("#8C959F"),
        ],
        swatches: [
            ThemeColorHex("#F6F8FA"),
            ThemeColorHex("#FFFFFF"),
            ThemeColorHex("#1F2328"),
            ThemeColorHex("#0969DA"),
            ThemeColorHex("#1A7F37"),
        ]
    )

    /// 12. GitHub Dark
    public static let githubDark = NekoxThemePalette(
        id: "github-dark",
        name: "GitHub Dark",
        subtitle: "深邃海军灰暗色",
        isDark: true,
        bgTerminal: ThemeColorHex("#0D1117"),
        bgSidebar: ThemeColorHex("#161B22"),
        bgHeader: ThemeColorHex("#11161D"),
        bgElevated: ThemeColorHex("#21262D"),
        bgSelected: ThemeColorHex("#182A42"),
        borderSubtle: ThemeColorHex("#30363D"),
        borderFocusSidebar: ThemeColorHex("#58A6FF"),
        borderFocusTerminal: ThemeColorHex("#56D4DD"),
        textPrimary: ThemeColorHex("#E6EDF3"),
        textSecondary: ThemeColorHex("#8B949E"),
        textMuted: ThemeColorHex("#6E7681"),
        stateWaiting: ThemeColorHex("#D29922"),
        stateRunning: ThemeColorHex("#58A6FF"),
        stateDone: ThemeColorHex("#3FB950"),
        stateDanger: ThemeColorHex("#F85149"),
        brandShell: ThemeColorHex("#8B949E"),
        cursorColor: ThemeColorHex("#58A6FF"),
        cursorText: ThemeColorHex("#0D1117"),
        selectionBackground: ThemeColorHex("#1F3A5F"),
        selectionForeground: ThemeColorHex("#E6EDF3"),
        ansiPalette: [
            ThemeColorHex("#484F58"),
            ThemeColorHex("#FF7B72"),
            ThemeColorHex("#3FB950"),
            ThemeColorHex("#D29922"),
            ThemeColorHex("#58A6FF"),
            ThemeColorHex("#BC8CFF"),
            ThemeColorHex("#39C5CF"),
            ThemeColorHex("#B1BAC4"),
            ThemeColorHex("#6E7681"),
            ThemeColorHex("#FFA198"),
            ThemeColorHex("#56D364"),
            ThemeColorHex("#E3B341"),
            ThemeColorHex("#79C0FF"),
            ThemeColorHex("#D2A8FF"),
            ThemeColorHex("#56D4DD"),
            ThemeColorHex("#FFFFFF"),
        ],
        swatches: [
            ThemeColorHex("#161B22"),
            ThemeColorHex("#0D1117"),
            ThemeColorHex("#E6EDF3"),
            ThemeColorHex("#58A6FF"),
            ThemeColorHex("#3FB950"),
        ]
    )

    public static let allPresets: [NekoxThemePalette] = [
        crispLight,
        crispDark,
        tokyoNight,
        catppuccinMocha,
        catppuccinLatte,
        nord,
        oneDarkPro,
        rosePine,
        dracula,
        gruvboxDark,
        githubLight,
        githubDark,
    ]

    public static func preset(id: String) -> NekoxThemePalette? {
        let lowered = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allPresets.first { $0.id.lowercased() == lowered || $0.name.lowercased() == lowered }
    }

    public static var defaultGhosttyTheme: TerminalTheme {
        TerminalTheme(
            light: crispLight.toGhosttyTerminalConfiguration(),
            dark: crispDark.toGhosttyTerminalConfiguration()
        )
    }
}
