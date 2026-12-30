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

/// A host with its sessions.
struct SidebarHostCard: View {
    let host: HostGroup
    let foldedParents: Set<String>
    let navModel: SidebarNavigationModel
    let chromeState: SidebarChromeState
    let actions: SidebarRowActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = chromeState.palette
        let rowID = "host:\(host.id)"
        VStack(alignment: .leading, spacing: 3) {
            SelectableRow(selection: navModel.selection(of: rowID), chromeState: chromeState) { isSelected, isRaised in
                SidebarHostRow(
                    host: host,
                    palette: chromeState.palette,
                    showsTransport: chromeState.sidebarWidth >= 245,
                    isSelected: isSelected,
                    isRaised: isRaised,
                    onClick: {
                        actions.onSelectRow(rowID)
                        actions.onToggleHost(host.id)
                    },
                    onNewSession: { actions.onNewSessionForHost(host.host) }
                )
            }
            .modifier(RowPlace(rowID: rowID, navModel: navModel, chromeState: chromeState))
            .id(rowID)

            if !host.isCollapsed && !host.sessions.isEmpty {
                Rectangle()
                    .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.35 : 0.45))
                    .frame(height: 0.5)
                    .padding(.horizontal, 4)

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(host.sessions.enumerated()), id: \.element.id) { index, session in
                        SidebarSessionGroup(
                            session: session, foldedParents: foldedParents, navModel: navModel, chromeState: chromeState, actions: actions
                        )
                        .padding(.top, index == 0 ? 1 : 5)
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: host.sessions.map(\.isCollapsed))
            }
        }
        .padding(6)
        .background(
            SidebarFrostedCardBackground(
                palette: palette,
                cornerRadius: 12
            )
        )
    }
}

private struct SidebarHostRow: View {
    let host: HostGroup
    let palette: NekoxThemePalette
    let showsTransport: Bool
    let isSelected: Bool
    let isRaised: Bool
    let onClick: () -> Void
    let onNewSession: () -> Void

    @State private var isHovered = false

    var body: some View {
        let hostTag: String = {
            if host.host.local { return L10n.s("本机", "local") }
            if host.host.effectiveTransport == NekoxConfig.transportMosh { return "mosh" }
            return "ssh"
        }()
        let iconStyle = HostIconStyle.resolve(for: host.host)
        let iconTint = iconStyle.tintColor(palette: palette)
        let iconBadgeShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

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

                if host.isReady {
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
            }
            .frame(width: 23, height: 23)

            Text(host.host.effectiveLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)

            if showsTransport {
                Text(hostTag)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            SidebarAddButton(palette: palette, size: 18, isShown: isHovered || isSelected, action: onNewSession)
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
        .modifier(SidebarGroupSurface(
            isRaised: isRaised, isSelected: isSelected, isHidden: host.isHidden, palette: palette, isHovered: $isHovered, onClick: onClick
        ))
    }
}

/// The "+" of a host or a session, there only while somebody is at the row.
struct SidebarAddButton: View {
    let palette: NekoxThemePalette
    let size: CGFloat
    let isShown: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: size / 2 + 1, weight: .semibold))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: size == 18 ? 4.5 : 4, style: .continuous)
                        .fill(palette.veil(dark: 0.10, light: 0.07))
                )
        }
        .buttonStyle(.plain)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
    }
}

/// What the rows of hosts and sessions are drawn on, and how they are clicked.
struct SidebarGroupSurface: ViewModifier {
    let isRaised: Bool
    let isSelected: Bool
    let isHidden: Bool
    let palette: NekoxThemePalette
    @Binding var isHovered: Bool
    let onClick: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(
                LiquidGlassSelectionModifier(
                    isRaisedGlass: isRaised,
                    isSelected: isSelected,
                    isHidden: isHidden,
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
            .onTapGesture(perform: onClick)
    }
}
