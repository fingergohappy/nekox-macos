import SwiftUI

public struct TabBarItemModel: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: TabKind
    public let title: String
    public let subtitleHost: String
    public let isActive: Bool
    public let paneCount: Int
    public let iconKind: SidebarIconKind?
    public let state: AgentState?
    public let isLoading: Bool

    public init(
        id: UUID,
        kind: TabKind = .localNative,
        title: String,
        subtitleHost: String = "local",
        isActive: Bool,
        paneCount: Int = 1,
        iconKind: SidebarIconKind? = nil,
        state: AgentState? = nil,
        isLoading: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitleHost = subtitleHost
        self.isActive = isActive
        self.paneCount = paneCount
        self.iconKind = iconKind
        self.state = state
        self.isLoading = isLoading
    }
}

public struct TabBarView: View {
    public let tabs: [TabBarItemModel]
    public let palette: NekoxThemePalette
    public let appearanceMode: ThemeAppearanceMode
    public let themeBadgeText: String?
    public let isThemePreviewing: Bool
    public let focusZone: FocusZone
    public let isZenMode: Bool
    public let attentionCount: Int
    public let onSelectTab: (UUID) -> Void
    public let onCloseTab: (UUID) -> Void
    public let onNewTab: () -> Void
    public let onFocusSidebar: () -> Void
    public let onFocusTerminal: () -> Void
    public let onOpenSearch: () -> Void
    public let onCycleAppearance: () -> Void
    public let onOpenThemePicker: (() -> Void)?
    public let onOpenSettings: (() -> Void)?

    public init(
        tabs: [TabBarItemModel],
        palette: NekoxThemePalette,
        appearanceMode: ThemeAppearanceMode,
        themeBadgeText: String? = nil,
        isThemePreviewing: Bool = false,
        focusZone: FocusZone = .terminal,
        isZenMode: Bool = false,
        attentionCount: Int = 0,
        onSelectTab: @escaping (UUID) -> Void,
        onCloseTab: @escaping (UUID) -> Void,
        onNewTab: @escaping () -> Void,
        onFocusSidebar: @escaping () -> Void = {},
        onFocusTerminal: @escaping () -> Void = {},
        onOpenSearch: @escaping () -> Void = {},
        onCycleAppearance: @escaping () -> Void,
        onOpenThemePicker: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.tabs = tabs
        self.palette = palette
        self.appearanceMode = appearanceMode
        self.themeBadgeText = themeBadgeText
        self.isThemePreviewing = isThemePreviewing
        self.focusZone = focusZone
        self.isZenMode = isZenMode
        self.attentionCount = attentionCount
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onNewTab = onNewTab
        self.onFocusSidebar = onFocusSidebar
        self.onFocusTerminal = onFocusTerminal
        self.onOpenSearch = onOpenSearch
        self.onCycleAppearance = onCycleAppearance
        self.onOpenThemePicker = onOpenThemePicker
        self.onOpenSettings = onOpenSettings
    }

    private var isTerminalFocused: Bool {
        focusZone == .terminal
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Traffic lights live in the tab bar only when sidebar is collapsed (Zen mode).
            if isZenMode {
                Color.clear
                    .frame(width: 78, height: 38)
            } else {
                Color.clear
                    .frame(width: 8, height: 38)
            }

            // Hybrid tab strip (committed tmux + local native + single italic preview)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        TabChipView(
                            tab: tab,
                            tabIndex: index < 9 ? index + 1 : nil,
                            palette: palette,
                            isTerminalFocused: isTerminalFocused,
                            onSelect: { onSelectTab(tab.id) },
                            onClose: { onCloseTab(tab.id) }
                        )
                    }

                    Button(action: onNewTab) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                            Text("⌘T")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.textMuted.swiftUIColor)
                        }
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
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
                .padding(.vertical, 5)
                .padding(.trailing, 8)
            }

            Spacer(minLength: 8)

            // Trailing status badges
            HStack(spacing: 6) {
                if isThemePreviewing {
                    Text("预览中: \(palette.name.uppercased())")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.borderFocusSidebar.swiftUIColor.opacity(0.38), lineWidth: 1)
                        )
                        .fixedSize()
                } else if isZenMode {
                    pillBadge(
                        text: "ZEN · 100%",
                        dotColor: palette.stateDone.swiftUIColor,
                        textColor: palette.stateDone.swiftUIColor,
                        bgColor: palette.stateDone.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.10),
                        borderColor: palette.stateDone.swiftUIColor.opacity(0.30)
                    )
                    if attentionCount > 0 {
                        Button(action: onFocusSidebar) {
                            HStack(spacing: 4) {
                                Text("◆ \(attentionCount) 待处理")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.15 : 0.11))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(palette.stateWaiting.swiftUIColor.opacity(0.32), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    hintButton(key: "⌥H", label: "展开侧栏", action: onFocusSidebar)
                } else {
                    hintButton(key: "⌘K", label: "跳转", action: onOpenSearch)
                    if isTerminalFocused {
                        pillBadge(
                            text: "TERMINAL",
                            dotColor: palette.borderFocusTerminal.swiftUIColor,
                            textColor: palette.borderFocusTerminal.swiftUIColor,
                            bgColor: palette.borderFocusTerminal.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.10),
                            borderColor: palette.borderFocusTerminal.swiftUIColor.opacity(0.32)
                        )
                        hintButton(key: "⌥H", label: "列表", action: onFocusSidebar)
                    } else {
                        hintButton(key: "⌥L", label: "进终端", action: onFocusTerminal)
                    }

                    Button(action: { (onOpenThemePicker ?? onCycleAppearance)() }) {
                        Text(themeBadgeText ?? appearanceMode.shortBadge)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(palette.bgElevated.swiftUIColor.opacity(0.75))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Choose Theme (T in sidebar)")

                    if let onOpenSettings {
                        Button(action: onOpenSettings) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                                .frame(width: 24, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(palette.bgElevated.swiftUIColor.opacity(0.75))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("设置 (⌘,)")
                    }
                }
            }
            .padding(.trailing, 12)
        }
        .frame(height: 38)
        .background(palette.bgHeader.swiftUIColor)
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor)
                .frame(height: 1)
        }
    }

    private func pillBadge(
        text: String,
        dotColor: Color,
        textColor: Color,
        bgColor: Color,
        borderColor: Color
    ) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .tracking(0.4)
                .foregroundStyle(textColor)
        }
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(
            Capsule(style: .continuous)
                .fill(bgColor)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
        .fixedSize()
    }

    private func hintButton(key: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(key)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(palette.isDark ? Color(white: 0.145) : Color.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                    )
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

private struct TabChipView: View {
    let tab: TabBarItemModel
    let tabIndex: Int?
    let palette: NekoxThemePalette
    let isTerminalFocused: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if let tabIndex {
                Text("\(tabIndex)")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }

            leadingGlyph

            Text(tab.title)
                .font(.system(size: 11.8, weight: tab.isActive ? .semibold : .regular))
                .italic(tab.kind == .preview)
                .foregroundStyle(
                    tab.isActive
                        ? palette.textPrimary.swiftUIColor
                        : palette.textSecondary.swiftUIColor
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 170, alignment: .leading)

            if !tab.subtitleHost.isEmpty && tab.kind != .preview {
                Text(tab.subtitleHost)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(palette.bgElevated.swiftUIColor)
                    )
                    .fixedSize()
            }

            if tab.kind == .localNative && tab.paneCount > 1 {
                Text("⌘D×\(tab.paneCount)")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.borderFocusTerminal.swiftUIColor)
                    .fixedSize()
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(tab.isActive || isHovered ? 0.95 : 0.35)
            .help(tab.kind == .localNative ? "Close Tab (⌘W)" : "Detach Viewer Tab (⌘W)")
        }
        .padding(.leading, 9)
        .padding(.trailing, 7)
        .frame(height: 26)
        .background(backgroundShape)
        .overlay(borderShape)
        .overlay(alignment: .bottom) {
            if tab.isActive {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(
                        isTerminalFocused
                            ? palette.borderFocusTerminal.swiftUIColor
                            : palette.borderFocusSidebar.swiftUIColor
                    )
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

    @ViewBuilder
    private var leadingGlyph: some View {
        switch tab.kind {
        case .localNative:
            Text(">_")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(
                    tab.isActive
                        ? palette.borderFocusTerminal.swiftUIColor
                        : palette.brandShell.swiftUIColor
                )
        case .committedTmux:
            if let state = tab.state, state != .idle {
                AgentStatusGlyph(state: state, palette: palette, size: 10)
            } else if let icon = tab.iconKind {
                ProviderIconView(kind: icon, palette: palette, compact: true)
            } else {
                AgentStatusGlyph(state: .idle, palette: palette, size: 10)
            }
        case .preview:
            Circle()
                .fill(previewDotColor)
                .frame(width: 6, height: 6)
        }
    }

    private var previewDotColor: Color {
        switch tab.state {
        case .waiting: palette.stateWaiting.swiftUIColor
        case .running: palette.stateRunning.swiftUIColor
        case .done: palette.stateDone.swiftUIColor
        case .idle, .none: palette.textMuted.swiftUIColor
        }
    }

    @ViewBuilder
    private var backgroundShape: some View {
        if tab.isActive {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.bgTerminal.swiftUIColor)
        } else if isHovered {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.bgElevated.swiftUIColor.opacity(0.6))
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var borderShape: some View {
        if tab.kind == .preview {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    palette.textMuted.swiftUIColor.opacity(tab.isActive ? 0.65 : 0.45),
                    style: StrokeStyle(lineWidth: 1, dash: [3.5, 2.5])
                )
        } else if tab.isActive {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
        } else {
            EmptyView()
        }
    }
}
