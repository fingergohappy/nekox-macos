import AppKit
import Foundation
import GhosttyTerminal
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
}

public struct NekoxThemePalette: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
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
    public static let baseGhosttyConfiguration = TerminalConfiguration { builder in
        builder.withFontFamily("SF Mono")
        builder.withFontSize(13)
        builder.withCursorStyle(.block)
        builder.withCursorStyleBlink(true)
        builder.withWindowPaddingX(18)
        builder.withWindowPaddingY(16)
        builder.withCustom("window-padding-balance", "true")
    }

    /// Crisp Light — pure white, cool neutral grays, zero yellow cast.
    public static let crispLight = NekoxThemePalette(
        id: "crisp-light",
        name: "Crisp Light",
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
            ThemeColorHex("#1F2937"), // 0 black
            ThemeColorHex("#DC2626"), // 1 red
            ThemeColorHex("#16A34A"), // 2 green
            ThemeColorHex("#D97706"), // 3 amber/yellow
            ThemeColorHex("#2563EB"), // 4 blue
            ThemeColorHex("#7C3AED"), // 5 magenta
            ThemeColorHex("#0891B2"), // 6 cyan
            ThemeColorHex("#E2E8F0"), // 7 white
            ThemeColorHex("#64748B"), // 8 bright black
            ThemeColorHex("#EF4444"), // 9 bright red
            ThemeColorHex("#15803D"), // 10 bright green
            ThemeColorHex("#B45309"), // 11 bright yellow
            ThemeColorHex("#1D4ED8"), // 12 bright blue
            ThemeColorHex("#6D28D9"), // 13 bright magenta
            ThemeColorHex("#0E7490"), // 14 bright cyan
            ThemeColorHex("#F8FAFC"), // 15 bright white
        ]
    )

    /// Crisp Dark — cool carbon black, slate graphite chrome, cobalt/cyan focus accents.
    public static let crispDark = NekoxThemePalette(
        id: "crisp-dark",
        name: "Crisp Dark",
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
            ThemeColorHex("#181A1E"), // 0 black
            ThemeColorHex("#F87171"), // 1 red
            ThemeColorHex("#34D399"), // 2 green
            ThemeColorHex("#FBBF24"), // 3 yellow
            ThemeColorHex("#60A5FA"), // 4 blue
            ThemeColorHex("#C084FC"), // 5 magenta
            ThemeColorHex("#22D3EE"), // 6 cyan
            ThemeColorHex("#CBD5E1"), // 7 white
            ThemeColorHex("#5C6474"), // 8 bright black
            ThemeColorHex("#FCA5A5"), // 9 bright red
            ThemeColorHex("#6EE7B7"), // 10 bright green
            ThemeColorHex("#FCD34D"), // 11 bright yellow
            ThemeColorHex("#93C5FD"), // 12 bright blue
            ThemeColorHex("#D8B4FE"), // 13 bright magenta
            ThemeColorHex("#67E8F9"), // 14 bright cyan
            ThemeColorHex("#F8FAFC"), // 15 bright white
        ]
    )

    public static let allPresets: [NekoxThemePalette] = [
        crispLight,
        crispDark,
    ]

    public static var defaultGhosttyTheme: TerminalTheme {
        TerminalTheme(
            light: crispLight.toGhosttyTerminalConfiguration(),
            dark: crispDark.toGhosttyTerminalConfiguration()
        )
    }
}
