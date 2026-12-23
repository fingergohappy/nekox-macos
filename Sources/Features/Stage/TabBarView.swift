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
    public let backendKind: PaneBackendKind

    public init(
        id: UUID,
        kind: TabKind = .localNative,
        title: String,
        subtitleHost: String = "local",
        isActive: Bool,
        paneCount: Int = 1,
        iconKind: SidebarIconKind? = nil,
        state: AgentState? = nil,
        isLoading: Bool = false,
        backendKind: PaneBackendKind = .tmux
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
        self.backendKind = backendKind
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

    @Namespace private var activeTabNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        onOpenThemePicker: (() -> Void)? = nil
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
    }

    private var isTerminalFocused: Bool {
        focusZone == .terminal
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Traffic lights live in the tab bar only when sidebar is collapsed (Zen mode).
            if isZenMode {
                Color.clear
                    .frame(width: 78, height: 40)
            } else {
                Color.clear
                    .frame(width: 6, height: 40)
            }

            // Hybrid tab strip (committed tmux + local native + single italic preview)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        TabChipView(
                            tab: tab,
                            tabIndex: index < 9 ? index + 1 : nil,
                            palette: palette,
                            isTerminalFocused: isTerminalFocused,
                            activeTabNamespace: activeTabNS,
                            onSelect: { onSelectTab(tab.id) },
                            onClose: { onCloseTab(tab.id) }
                        )
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .scale(scale: 0.92).combined(with: .opacity),
                                    removal: .scale(scale: 0.90).combined(with: .opacity)
                                )
                        )
                    }

                    HeaderIconButton(
                        systemName: "plus",
                        palette: palette,
                        helpText: "New Local Tab (⌘T)",
                        fontSize: 11.5,
                        action: onNewTab
                    )
                    .padding(.leading, 2)
                }
                .padding(.vertical, 6)
                .padding(.trailing, 8)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: tabs.map(\.id))
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.12), value: tabs.first(where: \.isActive)?.id)
            }

            Spacer(minLength: 8)

            // Trailing minimal icon actions
            HStack(spacing: 4) {
                if isThemePreviewing {
                    Text("Preview · \(palette.name)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11))
                        )
                        .fixedSize()
                } else if isZenMode {
                    HeaderIconButton(
                        systemName: "sidebar.left",
                        palette: palette,
                        helpText: "Expand Sidebar (⌥H)",
                        badgeColor: attentionCount > 0 ? palette.stateWaiting.swiftUIColor : nil,
                        action: onFocusSidebar
                    )
                    HeaderIconButton(
                        systemName: "magnifyingglass",
                        palette: palette,
                        helpText: "Quick Jump (⌘K)",
                        action: onOpenSearch
                    )
                } else {
                    HeaderIconButton(
                        systemName: "magnifyingglass",
                        palette: palette,
                        helpText: "Quick Jump (⌘K)",
                        action: onOpenSearch
                    )
                    HeaderIconButton(
                        systemName: "paintpalette",
                        palette: palette,
                        helpText: "Themes (T)",
                        action: { (onOpenThemePicker ?? onCycleAppearance)() }
                    )
                }
            }
            .padding(.trailing, 8)
        }
        .frame(height: 40)
        .background(palette.bgHeader.swiftUIColor)
        .ignoresSafeArea(.container, edges: .top)
    }
}

private struct HeaderIconButton: View {
    let systemName: String
    let palette: NekoxThemePalette
    let helpText: String
    var fontSize: CGFloat = 12
    var badgeColor: Color? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(isHovered ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isHovered
                                ? palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.08 : 0.06)
                                : Color.clear
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if let badgeColor {
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 5.5, height: 5.5)
                            .padding(.top, 4.5)
                            .padding(.trailing, 4.5)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }
}

private struct TabChipView: View {
    let tab: TabBarItemModel
    let tabIndex: Int?
    let palette: NekoxThemePalette
    let isTerminalFocused: Bool
    let activeTabNamespace: Namespace.ID
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false
    @State private var isCloseHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if let tabIndex {
                Text("\(tabIndex)")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.45))
            }

            leadingGlyph

            Text(tab.title)
                .font(.system(size: 12, weight: tab.isActive ? .medium : .regular))
                .italic(tab.kind == .preview)
                .foregroundStyle(
                    tab.isActive
                        ? (isTerminalFocused ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                        : palette.textSecondary.swiftUIColor
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 170, alignment: .leading)

            if !tab.subtitleHost.isEmpty && tab.kind != .preview {
                Text("· \(tab.subtitleHost)")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.70))
                    .fixedSize()
            }

            if tab.kind != .localNative {
                let isAxon = tab.backendKind != .tmux
                Text(isAxon ? "AXON" : "tmux")
                    .font(.system(size: 8.5, weight: isAxon ? .bold : .medium, design: .monospaced))
                    .foregroundStyle(
                        isAxon
                            ? palette.borderFocusSidebar.swiftUIColor
                            : palette.textMuted.swiftUIColor.opacity(0.80)
                    )
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                isAxon
                                    ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12)
                                    : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                            )
                    )
                    .fixedSize()
            }

            if tab.paneCount > 1 {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .fixedSize()
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isCloseHovered ? palette.textPrimary.swiftUIColor : palette.textMuted.swiftUIColor)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle()
                            .fill(
                                isCloseHovered
                                    ? palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.12 : 0.08)
                                    : Color.clear
                            )
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(tab.isActive || isHovered ? 0.75 : 0)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isCloseHovered = hovering
                }
            }
            .help(tab.kind == .localNative ? "Close Tab (⌘W)" : "Detach Viewer Tab (⌘W)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .frame(height: 28)
        .background(backgroundShape)
        .overlay(borderShape)
        .shadow(
            color: tab.isActive && isTerminalFocused
                ? Color.black.opacity(palette.isDark ? 0.28 : 0.07)
                : Color.clear,
            radius: 3,
            x: 0,
            y: 1
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.easeOut(duration: 0.20), value: tab.isActive)
        .animation(.easeOut(duration: 0.16), value: isTerminalFocused)
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }

    @ViewBuilder
    private var leadingGlyph: some View {
        switch tab.kind {
        case .localNative:
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(
                    tab.isActive
                        ? palette.textPrimary.swiftUIColor.opacity(0.80)
                        : palette.textMuted.swiftUIColor
                )
        case .committedTmux:
            if let state = tab.state, state != .idle {
                AgentStatusGlyph(state: state, palette: palette, size: 11)
            } else if let icon = tab.iconKind {
                ProviderIconView(kind: icon, palette: palette, compact: true)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
        case .preview:
            if let icon = tab.iconKind {
                ProviderIconView(kind: icon, palette: palette, compact: true)
                    .opacity(0.82)
            } else {
                Circle()
                    .fill(previewDotColor)
                    .frame(width: 6, height: 6)
            }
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
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isTerminalFocused
                        ? (tab.kind == .preview
                            ? palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.72 : 0.80)
                            : palette.bgTerminal.swiftUIColor)
                        : palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.48 : 0.58)
                )
                .matchedGeometryEffect(id: "activeTabPill", in: activeTabNamespace)
        } else if isHovered {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.05 : 0.04))
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var borderShape: some View {
        if tab.isActive {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [
                                Color.white.opacity(tab.kind == .preview ? 0.12 : 0.16),
                                Color.white.opacity(tab.kind == .preview ? 0.03 : 0.04),
                            ]
                            : [
                                Color.white.opacity(tab.kind == .preview ? 0.72 : 0.85),
                                Color.black.opacity(tab.kind == .preview ? 0.06 : 0.09),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
        } else {
            EmptyView()
        }
    }
}
