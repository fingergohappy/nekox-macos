import AppKit
import SwiftUI

public enum TabShortcutBadgePolicy {
    public static func shouldShowBadges(modifierFlags: NSEvent.ModifierFlags) -> Bool {
        modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
    }
}

public struct TabBarItemModel: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: TabKind
    public let title: String
    public let subtitleHost: String
    public let isActive: Bool
    public let paneCount: Int
    public let iconKind: SidebarIconKind?
    public let status: AgentStatus?
    public let isLoading: Bool
    public let backendKind: PaneBackendKind
    public let isPersisted: Bool

    public init(
        id: UUID,
        kind: TabKind = .localNative,
        title: String,
        subtitleHost: String = "local",
        isActive: Bool,
        paneCount: Int = 1,
        iconKind: SidebarIconKind? = nil,
        status: AgentStatus? = nil,
        isLoading: Bool = false,
        backendKind: PaneBackendKind = .tmux,
        isPersisted: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitleHost = subtitleHost
        self.isActive = isActive
        self.paneCount = paneCount
        self.iconKind = iconKind
        self.status = status
        self.isLoading = isLoading
        self.backendKind = backendKind
        self.isPersisted = isPersisted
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
    public let showCommandBadges: Bool
    public let activePaneFullID: String?
    public let activePaneDisplayID: String?
    public let activePaneIsAxon: Bool
    public let onCopyPaneID: ((String) -> Void)?
    public let onSelectTab: (UUID) -> Void
    public let onCloseTab: (UUID) -> Void
    public let onNewTab: () -> Void
    public let onFocusSidebar: () -> Void
    public let onFocusTerminal: () -> Void
    public let onOpenSearch: () -> Void
    public let onCycleAppearance: () -> Void
    public let onOpenThemePicker: (() -> Void)?
    /// The name of the theme that the picker shows only in the tab in front.
    var previewedTabTheme: String?
    var imageCount = 0
    var isImagesPanelOpen = false
    var onToggleImages: () -> Void = {}
    var documentCount = 0
    var hasNewDocuments = false
    var onOpenDocuments: () -> Void = {}
    /// Of the split with the focus.
    var sleepSwitch: SleepSwitch?
    var sleepShortcut = ShortcutActionID.toggleSleep.defaultBinding
    var onSleepOrWake: () -> Void = {}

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
        showCommandBadges: Bool = false,
        activePaneFullID: String? = nil,
        activePaneDisplayID: String? = nil,
        activePaneIsAxon: Bool = false,
        onCopyPaneID: ((String) -> Void)? = nil,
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
        self.showCommandBadges = showCommandBadges
        self.activePaneFullID = activePaneFullID
        self.activePaneDisplayID = activePaneDisplayID
        self.activePaneIsAxon = activePaneIsAxon
        self.onCopyPaneID = onCopyPaneID
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onNewTab = onNewTab
        self.onFocusSidebar = onFocusSidebar
        self.onFocusTerminal = onFocusTerminal
        self.onOpenSearch = onOpenSearch
        self.onCycleAppearance = onCycleAppearance
        self.onOpenThemePicker = onOpenThemePicker
    }

    /// Compares everything the tab bar displays. Closures are left out: they cannot be compared,
    /// and `StageViewController` always builds them with the same behavior.
    func hasSameContent(as other: TabBarView) -> Bool {
        tabs == other.tabs
            && palette == other.palette
            && appearanceMode == other.appearanceMode
            && themeBadgeText == other.themeBadgeText
            && isThemePreviewing == other.isThemePreviewing
            && focusZone == other.focusZone
            && isZenMode == other.isZenMode
            && attentionCount == other.attentionCount
            && showCommandBadges == other.showCommandBadges
            && activePaneFullID == other.activePaneFullID
            && activePaneDisplayID == other.activePaneDisplayID
            && activePaneIsAxon == other.activePaneIsAxon
            && previewedTabTheme == other.previewedTabTheme
            && imageCount == other.imageCount
            && isImagesPanelOpen == other.isImagesPanelOpen
            && documentCount == other.documentCount
            && hasNewDocuments == other.hasNewDocuments
            && sleepSwitch == other.sleepSwitch
            && sleepShortcut == other.sleepShortcut
    }

    private var isTerminalFocused: Bool {
        focusZone == .terminal
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Traffic lights live in the tab bar only when sidebar is collapsed (Zen mode).
            if isZenMode {
                Color.clear
                    .frame(width: 78, height: 42)
            } else {
                Color.clear
                    .frame(width: 8, height: 42)
            }

            // Redesigned native tab strip with subtle dividers between inactive tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        let nextTabIsActive = (index + 1 < tabs.count) && tabs[index + 1].isActive
                        TabChipView(
                            tab: tab,
                            tabIndex: index < 9 ? index + 1 : nil,
                            palette: palette,
                            isTerminalFocused: isTerminalFocused,
                            showCommandBadges: showCommandBadges,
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

                        if index < tabs.count - 1 && !tab.isActive && !nextTabIsActive {
                            Rectangle()
                                .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.50 : 0.72))
                                .frame(width: 0.5, height: 14)
                                .padding(.horizontal, 1)
                        }
                    }

                    HeaderIconButton(
                        systemName: "plus",
                        palette: palette,
                        helpText: L10n.s("新建标签页 (⌘T)", "New Tab (⌘T)"),
                        fontSize: 11.5,
                        size: 26,
                        action: onNewTab
                    )
                    .padding(.leading, 4)
                }
                .padding(.vertical, 7)
                .padding(.trailing, 8)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: tabs.map(\.id))
                .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.12), value: tabs.first(where: \.isActive)?.id)
            }

            Spacer(minLength: 8)

            // Trailing unified macOS 26 toolbar capsule
            HStack(spacing: 6) {
                if !isThemePreviewing, previewedTabTheme == nil,
                   let fullID = activePaneFullID,
                   let displayID = activePaneDisplayID,
                   !displayID.isEmpty
                {
                    PaneIDPillButton(
                        fullID: fullID,
                        displayID: displayID,
                        isAxon: activePaneIsAxon,
                        palette: palette
                    ) { copiedID in
                        onCopyPaneID?(copiedID)
                    }
                }

                if isThemePreviewing || previewedTabTheme != nil {
                    Text(previewedTabTheme.map { L10n.s("预览 · 仅此标签页 · \($0)", "Preview · This Tab · \($0)") } ?? L10n.s("预览 · \(palette.name)", "Preview · \(palette.name)"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11))
                        )
                        .fixedSize()
                } else {
                    HStack(spacing: 0) {
                        if let sleepSwitch {
                            HeaderIconButton(
                                systemName: sleepSwitch.icon,
                                palette: palette,
                                helpText: sleepSwitch.title + " (\(sleepShortcut))",
                                size: 28,
                                action: onSleepOrWake
                            )
                            .disabled(!sleepSwitch.isReady)
                            .opacity(sleepSwitch.isReady ? 1 : 0.4)
                            capsuleDivider
                        }
                        if isZenMode {
                            HeaderIconButton(
                                systemName: "sidebar.left",
                                palette: palette,
                                helpText: L10n.s("展开侧边栏 (⌥H)", "Expand Sidebar (⌥H)"),
                                size: 28,
                                badgeColor: attentionCount > 0 ? palette.stateDanger.swiftUIColor : nil,
                                action: onFocusSidebar
                            )
                            capsuleDivider
                            HeaderIconButton(
                                systemName: "magnifyingglass",
                                palette: palette,
                                helpText: L10n.s("快速跳转 (⌘F)", "Quick Jump (⌘F)"),
                                size: 28,
                                action: onOpenSearch
                            )
                        } else {
                            HeaderIconButton(
                                systemName: "magnifyingglass",
                                palette: palette,
                                helpText: L10n.s("快速跳转 (⌘F)", "Quick Jump (⌘F)"),
                                size: 28,
                                action: onOpenSearch
                            )
                            capsuleDivider
                            HeaderIconButton(
                                systemName: "paintpalette",
                                palette: palette,
                                helpText: L10n.s("切换主题 (T)", "Change Theme (T)"),
                                size: 28,
                                action: { (onOpenThemePicker ?? onCycleAppearance)() }
                            )
                        }
                        if imageCount > 0 {
                            capsuleDivider
                            imagesButton
                        }
                        if documentCount > 0 {
                            capsuleDivider
                            documentsButton
                        }
                    }
                    .padding(.horizontal, 2)
                    .frame(height: 28)
                    .modifier(ToolbarCapsuleGlassModifier(palette: palette))
                }
            }
            .padding(.trailing, 10)
        }
        .frame(height: 42)
        .background {
            ZStack {
                palette.bgHeader.swiftUIColor
                TabBarWindowDragArea()
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.45 : 0.55))
                .frame(height: 0.5)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var imagesButton: some View {
        let accent = palette.borderFocusSidebar
        return Button(action: onToggleImages) {
            HStack(spacing: 3.5) {
                Image(systemName: isImagesPanelOpen ? "photo.fill" : "photo")
                    .font(.system(size: 11.5, weight: .medium))
                Text("\(imageCount)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(
                isImagesPanelOpen ? palette.textOnAccent.swiftUIColor : palette.textSecondary.swiftUIColor
            )
            .padding(.horizontal, 8)
            .frame(height: 23)
            .background(Capsule(style: .continuous).fill(isImagesPanelOpen ? accent.swiftUIColor : .clear))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L10n.s("这个 Agent 发来的图片", "Pictures from this agent"))
        .accessibilityLabel(L10n.s("图片 \(imageCount)", "Pictures \(imageCount)"))
    }

    private var documentsButton: some View {
        Button(action: onOpenDocuments) {
            HStack(spacing: 3.5) {
                Image(systemName: hasNewDocuments ? "doc.text.fill" : "doc.text")
                    .font(.system(size: 11.5, weight: .medium))
                Text("\(documentCount)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle((hasNewDocuments ? palette.borderFocusSidebar : palette.textSecondary).swiftUIColor)
            .padding(.horizontal, 8)
            .frame(height: 23)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L10n.s("这个 Agent 发来的文档", "Documents from this agent"))
        .accessibilityLabel(L10n.s("文档 \(documentCount)", "Documents \(documentCount)"))
    }

    private var capsuleDivider: some View {
        Rectangle()
            .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.68))
            .frame(width: 0.5, height: 13)
    }
}

private struct PaneIDPillButton: View {
    let fullID: String
    let displayID: String
    let isAxon: Bool
    let palette: NekoxThemePalette
    let onCopy: (String) -> Void

    @State private var isHovered = false
    @State private var didCopy = false

    var body: some View {
        Button {
            onCopy(fullID)
            didCopy = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1400))
                didCopy = false
            }
        } label: {
            HStack(spacing: 4.5) {
                if isAxon {
                    Image(systemName: "bolt.horizontal.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                }
                Text(displayID)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(isHovered ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(didCopy ? palette.stateDone.swiftUIColor : palette.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(ToolbarCapsuleGlassModifier(palette: palette))
        .help(L10n.s("点击复制完整 ID：\(fullID)", "Click to copy full ID: \(fullID)"))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

private struct TabBarWindowDragArea: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        DraggableView()
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class DraggableView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2, let window {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                switch action {
                case "Minimize":
                    window.performMiniaturize(nil)
                case "None":
                    break
                default:
                    window.performZoom(nil)
                }
                return
            }
            super.mouseUp(with: event)
        }
    }
}

private struct HeaderIconButton: View {
    let systemName: String
    let palette: NekoxThemePalette
    let helpText: String
    var fontSize: CGFloat = 12
    var size: CGFloat = 28
    var badgeColor: Color? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(isHovered ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .frame(width: size, height: size - 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            isHovered
                                ? palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.10 : 0.07)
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
                .contentShape(Capsule(style: .continuous))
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
    let showCommandBadges: Bool
    let activeTabNamespace: Namespace.ID
    let onSelect: () -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isCloseHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if let tabIndex {
                Text("\(tabIndex)")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .opacity(showCommandBadges ? 0.15 : 1.0)
            }

            leadingGlyph
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(statusLabel)
                .accessibilityHidden(statusLabel.isEmpty)
                // A tab that is opened is no longer unread. Its cat goes at once, and does not fade with the rest of the tab.
                .animation(nil, value: tab.status)
                .opacity(showCommandBadges && tabIndex != nil ? 0.15 : 1.0)

            Text(tab.title)
                .font(.system(size: 12, weight: tab.isActive ? (isTerminalFocused ? .semibold : .medium) : .regular))
                .italic(tab.kind == .preview)
                .foregroundStyle(
                    tab.isActive
                        ? (isTerminalFocused ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                        : palette.textSecondary.swiftUIColor
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 152, alignment: .leading)

            if !tab.subtitleHost.isEmpty && tab.kind != .preview {
                Text("· \(tab.subtitleHost)")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }

            if let status = tab.status, status.hasMoon {
                AgentStatusMoon(status: status, palette: palette)
            }

            if tab.kind != .localNative && tab.backendKind != .tmux {
                Image(systemName: "bolt.horizontal.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor.opacity(tab.isActive && isTerminalFocused ? 0.88 : 0.65))
                    .fixedSize()
            }

            if tab.isPersisted {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.stateDone.swiftUIColor)
                    .fixedSize()
                    .help(L10n.s("已开启持久化：重启自动恢复", "Persisted across reboot"))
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
            .help(tab.kind == .localNative
                ? L10n.s("关闭标签页 (⌘W)", "Close Tab (⌘W)")
                : L10n.s("关闭标签页，Pane 继续运行 (⌘W)", "Close Tab, Keep the Pane Running (⌘W)"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .frame(minWidth: 96, maxWidth: 204)
        .frame(height: 28)
        .modifier(
            ActiveTabGlassModifier(
                isActive: tab.isActive,
                isTerminalFocused: isTerminalFocused,
                isHovered: isHovered,
                isPreview: tab.kind == .preview,
                isChromaticTheme: isChromaticTheme,
                palette: palette,
                activeTabNamespace: activeTabNamespace
            )
        )
        .overlay(alignment: .leading) {
            if let tabIndex {
                let badgeShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                HStack(spacing: 1.5) {
                    Text("⌘")
                        .font(.system(size: 9, weight: .semibold))
                    Text("\(tabIndex)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(palette.textOnAccent.swiftUIColor)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(badgeShape.fill(palette.borderFocusSidebar.swiftUIColor))
                .overlay(
                    badgeShape.strokeBorder(palette.textOnAccent.swiftUIColor.opacity(0.32), lineWidth: 0.75)
                )
                .shadow(
                    color: Color.black.opacity(palette.isDark ? 0.50 : 0.24),
                    radius: 6,
                    x: 0,
                    y: 2
                )
                .padding(.leading, 6)
                .opacity(showCommandBadges ? 1.0 : 0.0)
                .scaleEffect(showCommandBadges ? 1.0 : (reduceMotion ? 1.0 : 0.76))
                .offset(y: showCommandBadges ? -1.0 : (reduceMotion ? 0.0 : 3.0))
                .animation(
                    reduceMotion
                        ? nil
                        : (showCommandBadges
                            ? .spring(duration: 0.20, bounce: 0.26)
                            : .easeOut(duration: 0.12)),
                    value: showCommandBadges
                )
                .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help([tab.title, statusLabel].filter { !$0.isEmpty }.joined(separator: "\n"))
        .animation(.easeOut(duration: 0.20), value: tab.isActive)
        .animation(.easeOut(duration: 0.16), value: isTerminalFocused)
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }

    private var statusLabel: String { tab.iconKind?.label(tab.status) ?? "" }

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
        case .committedTmux, .preview:
            if let status = tab.status {
                Group {
                    if status.hasCat {
                        // There is no room for both.
                        AgentStatusCat(status: status, palette: palette, size: 13)
                    } else {
                        ProviderIconView(kind: tab.iconKind ?? .shell, palette: palette, compact: true, status: status)
                            .ring(of: status, palette, cornerRadius: 4)
                    }
                }
                // The ring has room in every state, so that no tab moves when one changes.
                .padding(.horizontal, 1.5)
            } else if let icon = tab.iconKind {
                ProviderIconView(kind: icon, palette: palette, compact: true)
                    .opacity(tab.kind == .preview ? 0.82 : 1)
            } else if tab.kind == .preview {
                Circle()
                    .fill(palette.textMuted.swiftUIColor)
                    .frame(width: 6, height: 6)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
        }
    }

    private var isChromaticTheme: Bool {
        let c = palette.bgTerminal
        let chroma = Int(max(c.red, max(c.green, c.blue))) - Int(min(c.red, min(c.green, c.blue)))
        return chroma > 18
    }
}

private struct ToolbarCapsuleGlassModifier: ViewModifier {
    let palette: NekoxThemePalette

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 4) {
                content
                    .glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
            }
        } else {
            content
                .background(
                    Capsule(style: .continuous)
                        .fill(palette.veil(dark: 0.08, light: 0.045))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.65), lineWidth: 0.5)
                )
        }
    }
}

private struct ActiveTabGlassModifier: ViewModifier {
    let isActive: Bool
    let isTerminalFocused: Bool
    let isHovered: Bool
    let isPreview: Bool
    let isChromaticTheme: Bool
    let palette: NekoxThemePalette
    let activeTabNamespace: Namespace.ID

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        if isActive {
            if isTerminalFocused {
                if #available(macOS 26.0, *) {
                    content
                        .glassEffect(.regular.interactive(), in: shape)
                        .matchedGeometryEffect(id: "activeTabPill", in: activeTabNamespace)
                } else {
                    content
                        .background {
                            if isChromaticTheme {
                                shape
                                    .fill(palette.bgTerminal.swiftUIColor.opacity(isPreview ? 0.76 : 1.0))
                                    .overlay(
                                        shape.fill(
                                            LinearGradient(
                                                colors: palette.isDark
                                                    ? [palette.veil(0.10), Color.clear]
                                                    : [palette.bgTerminal.swiftUIColor.opacity(0.35), Color.clear],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
                                    )
                                    .matchedGeometryEffect(id: "activeTabPill", in: activeTabNamespace)
                            } else {
                                shape
                                    .fill(
                                        LinearGradient(
                                            colors: palette.isDark
                                                ? [palette.veil(0.15), palette.veil(0.09)]
                                                : [palette.bgTerminal.swiftUIColor.opacity(0.98), palette.bgTerminal.swiftUIColor.opacity(0.86)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .matchedGeometryEffect(id: "activeTabPill", in: activeTabNamespace)
                            }
                        }
                        .overlay(
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: palette.isDark
                                        ? [palette.veil(0.28), palette.veil(0.08), Color.black.opacity(0.28)]
                                        : [palette.bgTerminal.swiftUIColor.opacity(0.98), palette.bgTerminal.swiftUIColor.opacity(0.50), palette.veil(0.10)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                        )
                        .shadow(color: Color.black.opacity(palette.isDark ? 0.36 : 0.07), radius: 1.5, x: 0, y: 0.75)
                        .shadow(color: Color.black.opacity(palette.isDark ? 0.26 : 0.07), radius: 5, x: 0, y: 2)
                }
            } else {
                content
                    .background(
                        shape
                            .fill(palette.veil(dark: 0.08, light: 0.055))
                            .matchedGeometryEffect(id: "activeTabPill", in: activeTabNamespace)
                    )
                    .overlay(
                        shape.strokeBorder(
                            palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.45 : 0.55),
                            lineWidth: 0.5
                        )
                    )
            }
        } else if isHovered {
            content
                .background(
                    shape.fill(palette.textPrimary.swiftUIColor.opacity(palette.isDark ? 0.055 : 0.04))
                )
        } else {
            content
        }
    }
}
