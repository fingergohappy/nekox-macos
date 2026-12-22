import SwiftUI

public struct TabBarItemModel: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let isActive: Bool
    public let paneCount: Int
}

public struct TabBarView: View {
    public let tabs: [TabBarItemModel]
    public let palette: NekoxThemePalette
    public let appearanceMode: ThemeAppearanceMode
    public let onSelectTab: (UUID) -> Void
    public let onCloseTab: (UUID) -> Void
    public let onNewTab: () -> Void
    public let onCycleAppearance: () -> Void

    public init(
        tabs: [TabBarItemModel],
        palette: NekoxThemePalette,
        appearanceMode: ThemeAppearanceMode,
        onSelectTab: @escaping (UUID) -> Void,
        onCloseTab: @escaping (UUID) -> Void,
        onNewTab: @escaping () -> Void,
        onCycleAppearance: @escaping () -> Void
    ) {
        self.tabs = tabs
        self.palette = palette
        self.appearanceMode = appearanceMode
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onNewTab = onNewTab
        self.onCycleAppearance = onCycleAppearance
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Leading safe area for macOS fused traffic-light buttons.
            Color.clear
                .frame(width: 78, height: 44)

            // Tab strip + add button
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tabs) { tab in
                        TabChipView(
                            tab: tab,
                            palette: palette,
                            onSelect: { onSelectTab(tab.id) },
                            onClose: { onCloseTab(tab.id) }
                        )
                    }

                    Button(action: onNewTab) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                            Text("⌘T")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.textMuted.swiftUIColor)
                        }
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.bgElevated.swiftUIColor.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("New Local Tab (⌘T)")
                    .padding(.leading, 2)
                }
                .padding(.vertical, 6)
                .padding(.trailing, 8)
            }

            Spacer(minLength: 8)

            // Right-side status & quick appearance toggle
            HStack(spacing: 6) {
                Button(action: onCycleAppearance) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(palette.stateRunning.swiftUIColor)
                            .frame(width: 6, height: 6)
                        Text("NATIVE · \(appearanceMode.shortBadge)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.bgElevated.swiftUIColor)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Switch Appearance (Auto / Crisp Light / Crisp Dark)")
            }
            .padding(.trailing, 14)
        }
        .frame(height: 44)
        .background(palette.bgHeader.swiftUIColor)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor)
                .frame(height: 1)
        }
    }
}

private struct TabChipView: View {
    let tab: TabBarItemModel
    let palette: NekoxThemePalette
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Text(">_")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(
                    tab.isActive
                        ? palette.borderFocusTerminal.swiftUIColor
                        : palette.brandShell.swiftUIColor
                )

            Text(tab.title)
                .font(.system(size: 12, weight: tab.isActive ? .semibold : .regular))
                .foregroundStyle(
                    tab.isActive
                        ? palette.textPrimary.swiftUIColor
                        : palette.textSecondary.swiftUIColor
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 180, alignment: .leading)

            Text("local")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .fixedSize()

            if tab.paneCount > 1 {
                Text("⌘D×\(tab.paneCount)")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.borderFocusTerminal.swiftUIColor)
                    .fixedSize()
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .frame(width: 15, height: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(tab.isActive || isHovered ? 1.0 : 0.45)
            .help("Close Tab (⌘W)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    tab.isActive
                        ? palette.bgTerminal.swiftUIColor
                        : (isHovered ? palette.bgElevated.swiftUIColor.opacity(0.6) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    tab.isActive ? palette.borderSubtle.swiftUIColor : Color.clear,
                    lineWidth: 1
                )
        )
        .overlay(alignment: .bottom) {
            if tab.isActive {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(palette.borderFocusTerminal.swiftUIColor)
                    .frame(height: 2)
                    .padding(.horizontal, 8)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
