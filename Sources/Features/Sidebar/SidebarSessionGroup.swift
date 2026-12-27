import SwiftUI

struct SidebarSessionRow: View {
    let session: SessionGroup
    /// The row of the host is out of sight.
    let showsHost: Bool
    let palette: NekoxThemePalette
    let isSelected: Bool
    let isSettled: Bool
    let isSidebarFocused: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onNewWindow: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isRaisedGlass: Bool {
        isSelected && isSettled && isSidebarFocused && !session.isHidden
    }

    var body: some View {
        let raised = isRaisedGlass

        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.65))
                .rotationEffect(.degrees(session.isCollapsed ? 0 : 90))
                .animation(.snappy(duration: 0.20), value: session.isCollapsed)
                .frame(width: 9, height: 9)

            if showsHost {
                Text("\(session.hostLabel) ›")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .fixedSize()
            }

            Text(session.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    isSelected
                        ? palette.textPrimary.swiftUIColor
                        : palette.textSecondary.swiftUIColor.opacity(0.92)
                )
                .lineLimit(1)
                .truncationMode(.tail)

            if session.isAxon {
                HStack(spacing: 2.5) {
                    Image(systemName: "bolt.horizontal.fill")
                        .font(.system(size: 7.5, weight: .bold))
                    Text("AXON")
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    Capsule(style: .continuous)
                        .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12))
                )
                .fixedSize()
            }

            Spacer(minLength: 4)

            Button(action: onNewWindow) {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 17, height: 17)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(palette.veil(dark: 0.10, light: 0.07))
                    )
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .help(L10n.s("新建 Agent / Window (⇧A)", "New Agent / Window (⇧A)"))

            if session.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else {
                Text("\(session.items.count)")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .frame(minHeight: 24)
        .modifier(
            LiquidGlassSelectionModifier(
                isRaisedGlass: raised,
                isSelected: isSelected,
                isHidden: session.isHidden,
                isHovered: isHovered,
                palette: palette,
                cornerRadius: 9,
                reduceMotion: reduceMotion
            )
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onSelect()
            onToggle()
        }
    }
}
