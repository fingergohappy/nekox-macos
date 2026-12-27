import SwiftUI

struct SidebarBackdrop: View {
    let palette: NekoxThemePalette

    var body: some View {
        let base = palette.bgSidebar
        let term = palette.bgTerminal
        let elev = palette.bgElevated
        let accent = palette.borderFocusSidebar
        let warm = palette.stateWaiting
        let running = palette.stateRunning
        let topColor = palette.isDark
            ? base.blended(with: elev, ratio: 0.24)
            : base
        let midColor = palette.isDark
            ? base
            : base.blended(with: term, ratio: 0.22)
        let bottomColor = palette.isDark
            ? base.blended(with: term, ratio: 0.30)
            : base.blended(with: elev, ratio: 0.30)
        ZStack {
            LinearGradient(
                colors: [
                    topColor.swiftUIColor,
                    midColor.swiftUIColor,
                    bottomColor.swiftUIColor,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [
                    accent.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.10),
                    .clear,
                ],
                center: .topLeading,
                startRadius: 8,
                endRadius: 230
            )
            RadialGradient(
                colors: [
                    warm.swiftUIColor.opacity(palette.isDark ? 0.09 : 0.075),
                    .clear,
                ],
                center: UnitPoint(x: 0.92, y: 0.54),
                startRadius: 10,
                endRadius: 220
            )
            RadialGradient(
                colors: [
                    running.swiftUIColor.opacity(palette.isDark ? 0.10 : 0.08),
                    .clear,
                ],
                center: UnitPoint(x: 0.10, y: 0.88),
                startRadius: 12,
                endRadius: 230
            )
        }
    }
}

struct SidebarFrostedCardBackground: View {
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    var accentTint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: palette.isDark
                            ? [palette.veil(0.08), palette.veil(0.02)]
                            : [palette.bgTerminal.swiftUIColor.opacity(0.28), palette.bgTerminal.swiftUIColor.opacity(0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay {
                if let accentTint {
                    shape.fill(accentTint.opacity(palette.isDark ? 0.08 : 0.04))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [palette.veil(0.26), palette.veil(0.08), Color.black.opacity(0.30)]
                            : [
                                palette.bgTerminal.swiftUIColor.opacity(0.92),
                                palette.bgTerminal.swiftUIColor.opacity(0.38),
                                (accentTint ?? palette.textPrimary.swiftUIColor).opacity(accentTint != nil ? 0.22 : 0.08),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.26 : 0.045),
                radius: 2,
                x: 0,
                y: 1
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.20 : 0.065),
                radius: 9,
                x: 0,
                y: 3
            )
    }
}

struct SidebarFrostedChromeBackground: View {
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    let isHovered: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: palette.isDark
                            ? [
                                palette.veil(isHovered ? 0.13 : 0.09),
                                palette.veil(isHovered ? 0.06 : 0.03),
                            ]
                            : [
                                palette.bgTerminal.swiftUIColor.opacity(isHovered ? 0.54 : 0.42),
                                palette.bgTerminal.swiftUIColor.opacity(isHovered ? 0.34 : 0.24),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [palette.veil(0.22), palette.veil(0.08)]
                            : [palette.bgTerminal.swiftUIColor.opacity(0.88), palette.veil(0.065)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.6
                )
            )
    }
}
