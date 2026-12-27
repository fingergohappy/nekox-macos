import SwiftUI

struct SidebarSessionRow: View {
    let session: SessionGroup
    /// The row of the host is out of sight.
    let showsHost: Bool
    let palette: NekoxThemePalette
    let isSelected: Bool
    let isRaised: Bool
    let onClick: () -> Void
    let onNewWindow: () -> Void

    @State private var isHovered = false

    var body: some View {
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

            SidebarAddButton(palette: palette, size: 17, isShown: isHovered || isSelected, action: onNewWindow)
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
        .modifier(SidebarGroupSurface(
            isRaised: isRaised, isSelected: isSelected, isHidden: session.isHidden, palette: palette, isHovered: $isHovered, onClick: onClick
        ))
    }
}
