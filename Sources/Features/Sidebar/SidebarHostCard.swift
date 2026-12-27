import SwiftUI

enum HostIconStyle {
    case macMini
    case macStudio
    case laptop
    case desktop
    case linuxServer
    case remoteServer

    static func resolve(for host: HostConfig) -> HostIconStyle {
        let haystack = "\(host.id) \(host.label) \(host.siligoMachineID)".lowercased()
        if haystack.contains("macmini") || haystack.contains("mini") {
            return .macMini
        }
        if haystack.contains("studio") {
            return .macStudio
        }
        if haystack.contains("mbp") || haystack.contains("mba") || haystack.contains("macbook") || haystack.contains("laptop") {
            return .laptop
        }
        if haystack.contains("imac") || haystack.contains("desktop") {
            return .desktop
        }
        if haystack.contains("fedora") || haystack.contains("ubuntu") || haystack.contains("debian")
            || haystack.contains("linux") || haystack.contains("arch") || haystack.contains("nixos")
        {
            return .linuxServer
        }
        return host.local ? .laptop : .remoteServer
    }

    var symbolName: String {
        switch self {
        case .macMini: "macmini.fill"
        case .macStudio: "macstudio.fill"
        case .laptop: "laptopcomputer"
        case .desktop: "desktopcomputer"
        case .linuxServer: "cpu.fill"
        case .remoteServer: "pc"
        }
    }

    func tintColor(palette: NekoxThemePalette) -> Color {
        switch self {
        case .macMini: palette.borderFocusSidebar.swiftUIColor
        case .macStudio: palette.ansi(5)
        case .laptop: palette.ansi(6)
        case .desktop: palette.ansi(4)
        case .linuxServer: palette.ansi(3)
        case .remoteServer: palette.ansi(2)
        }
    }
}

struct SidebarHostRow: View {
    let host: HostGroup
    let palette: NekoxThemePalette
    let sidebarWidth: CGFloat
    let isSelected: Bool
    let isSettled: Bool
    let isSidebarFocused: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onNewSession: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isRaisedGlass: Bool {
        isSelected && isSettled && isSidebarFocused && !host.isHidden
    }

    var body: some View {
        let hostTag: String = {
            if host.host.local { return L10n.s("本机", "local") }
            if host.host.effectiveTransport == NekoxConfig.transportMosh { return "mosh" }
            return "ssh"
        }()
        let iconStyle = HostIconStyle.resolve(for: host.host)
        let iconTint = iconStyle.tintColor(palette: palette)
        let iconBadgeShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let raised = isRaisedGlass

        HStack(spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                iconBadgeShape
                    .fill(
                        LinearGradient(
                            colors: [
                                iconTint.opacity(palette.isDark ? 0.24 : 0.14),
                                iconTint.opacity(palette.isDark ? 0.12 : 0.06),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        iconBadgeShape
                            .strokeBorder(
                                iconTint.opacity(palette.isDark ? 0.38 : 0.24),
                                lineWidth: 0.6
                            )
                    )
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: iconStyle.symbolName)
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.isDark ? iconTint.opacity(0.95) : iconTint)
                    }

                Circle()
                    .fill(
                        host.online
                            ? palette.stateDone.swiftUIColor
                            : palette.textMuted.swiftUIColor.opacity(0.50)
                    )
                    .frame(width: 6, height: 6)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                palette.bgSidebar.swiftUIColor,
                                lineWidth: 1.0
                            )
                    )
                    .offset(x: 1.5, y: 1.5)
            }
            .frame(width: 23, height: 23)

            Text(host.host.effectiveLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)

            if sidebarWidth >= 245 {
                Text(hostTag)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            Button(action: onNewSession) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(palette.veil(dark: 0.10, light: 0.07))
                    )
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .help(L10n.s("新建 Session (n / ⇧N)", "New Session (n / ⇧N)"))

            if host.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else if host.totalItemCount > 0 {
                Text("\(host.totalItemCount)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            } else if host.seen && !host.online {
                Text(L10n.s("离线", "Offline"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
                    .fixedSize()
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.70))
                .rotationEffect(.degrees(host.isCollapsed ? 0 : 90))
                .animation(.snappy(duration: 0.20), value: host.isCollapsed)
                .frame(width: 10, height: 10)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(minHeight: 28)
        .modifier(
            LiquidGlassSelectionModifier(
                isRaisedGlass: raised,
                isSelected: isSelected,
                isHidden: host.isHidden,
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
