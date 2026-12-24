import Foundation
import SwiftUI

private struct ChrysanthemumSpinnerView: View {
    let color: Color
    let size: CGFloat

    private static let spokeCount = 8

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.10)) { context in
            let rawStep = Int(floor(context.date.timeIntervalSinceReferenceDate * 10.0)) % Self.spokeCount
            let step = (rawStep + Self.spokeCount) % Self.spokeCount

            Canvas { graphics, canvasSize in
                let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let spokeWidth = max(1.25, size * 0.145)
                let spokeLength = max(2.6, size * 0.27)
                let innerRadius = max(1.6, size * 0.5 - spokeLength)
                let rect = CGRect(
                    x: -spokeWidth * 0.5,
                    y: -(innerRadius + spokeLength),
                    width: spokeWidth,
                    height: spokeLength
                )
                let capsule = Path(roundedRect: rect, cornerRadius: spokeWidth * 0.5)

                for i in 0..<Self.spokeCount {
                    let distance = (step - i + Self.spokeCount) % Self.spokeCount
                    let opacity = 0.18 + 0.82 * Double(Self.spokeCount - 1 - distance) / Double(Self.spokeCount - 1)
                    var ctx = graphics
                    ctx.translateBy(x: center.x, y: center.y)
                    ctx.rotate(by: .degrees(Double(i) * (360.0 / Double(Self.spokeCount))))
                    ctx.fill(capsule, with: .color(color.opacity(opacity)))
                }
            }
            .frame(width: size, height: size)
        }
    }
}

public struct AgentStatusGlyph: View {
    public let state: AgentState
    public let palette: NekoxThemePalette
    public var size: CGFloat = 13

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseExpanded = false

    public init(state: AgentState, palette: NekoxThemePalette, size: CGFloat = 13) {
        self.state = state
        self.palette = palette
        self.size = size
    }

    public var body: some View {
        ZStack {
            switch state {
            case .waiting:
                Circle()
                    .fill(palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.26 : 0.17))
                    .frame(width: size, height: size)
                    .scaleEffect(reduceMotion ? 1.0 : (pulseExpanded ? 1.28 : 0.92))
                    .opacity(reduceMotion ? 1.0 : (pulseExpanded ? 0.35 : 0.95))
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                            pulseExpanded = true
                        }
                    }
                    .onDisappear {
                        pulseExpanded = false
                    }
                Circle()
                    .fill(palette.stateDanger.swiftUIColor)
                    .frame(width: max(5.5, size * 0.58), height: max(5.5, size * 0.58))
            case .running:
                ChrysanthemumSpinnerView(
                    color: palette.stateRunning.swiftUIColor,
                    size: size
                )
            case .done:
                Circle()
                    .fill(palette.stateDone.swiftUIColor)
                    .frame(width: min(6.5, max(5, size * 0.54)), height: min(6.5, max(5, size * 0.54)))
            case .idle:
                Circle()
                    .stroke(palette.textMuted.swiftUIColor, lineWidth: 1.25)
                    .frame(width: max(4.5, size * 0.42), height: max(4.5, size * 0.42))
            }
        }
        .frame(width: size, height: size)
    }
}

public struct AgentRowView: View {
    public let projected: ProjectedItem
    public let palette: NekoxThemePalette
    public let isSelected: Bool
    public let isSidebarFocused: Bool
    public let sidebarWidth: CGFloat
    public let includeHost: Bool
    public let indented: Bool
    public let showSubtitle: Bool
    public let childSummary: ChildAgentSummary?
    public let onOpenDispatchGraph: (() -> Void)?
    public let onSelect: () -> Void
    public let onCommit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(
        projected: ProjectedItem,
        palette: NekoxThemePalette,
        isSelected: Bool,
        isSidebarFocused: Bool,
        sidebarWidth: CGFloat,
        includeHost: Bool,
        indented: Bool = false,
        showSubtitle: Bool = true,
        childSummary: ChildAgentSummary? = nil,
        onOpenDispatchGraph: (() -> Void)? = nil,
        onSelect: @escaping () -> Void,
        onCommit: @escaping () -> Void
    ) {
        self.projected = projected
        self.palette = palette
        self.isSelected = isSelected
        self.isSidebarFocused = isSidebarFocused
        self.sidebarWidth = sidebarWidth
        self.includeHost = includeHost
        self.indented = indented
        self.showSubtitle = showSubtitle
        self.childSummary = childSummary
        self.onOpenDispatchGraph = onOpenDispatchGraph
        self.onSelect = onSelect
        self.onCommit = onCommit
    }

    /// 3-tier width-adaptive right tag ensuring `%paneID` stays legible alongside CJK titles.
    public static func rightTag(
        for item: AgentItem,
        sidebarWidth: CGFloat,
        includeHost: Bool
    ) -> String {
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
        let paneID = item.pane.paneID
        let winPane = "\(item.pane.windowIndex).\(item.pane.paneIndex)"

        if sidebarWidth < 260 {
            return includeHost ? "\(host)·\(paneID)" : paneID
        }
        if sidebarWidth < 320 {
            return includeHost ? "\(host)·\(winPane) \(paneID)" : "\(winPane) \(paneID)"
        }
        return includeHost
            ? "\(host)·\(item.pane.session):\(winPane) \(paneID)"
            : "\(winPane) \(paneID)"
    }

    public nonisolated static func displayPaneID(for paneID: String) -> String {
        let trimmed = paneID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("p-") && trimmed.count > 2 {
            let body = String(trimmed.dropFirst(2))
            return body.count > 6 ? String(body.prefix(6)) : body
        }
        if trimmed.count <= 10 {
            return trimmed
        }
        return String(trimmed.prefix(8))
    }

    public static func copyablePaneID(for item: AgentItem) -> String {
        let trimmed = item.pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? item.key : trimmed
    }

    public static func compactPaneTag(for item: AgentItem, includeHost: Bool) -> String {
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
        let shortID = Self.displayPaneID(for: item.pane.paneID)
        if shortID.isEmpty {
            return includeHost ? host : ""
        }
        return includeHost ? "\(host) · \(shortID)" : shortID
    }

    private var isRaisedGlass: Bool {
        isSelected && isSidebarFocused && !projected.isHidden
    }

    public var body: some View {
        let item = projected.item
        let iconKind = SidebarIconKind.resolve(for: item)
        let isAgent = item.provider.isAgent
        let subtitle = showSubtitle && isAgent ? item.summary.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let tag = Self.compactPaneTag(for: item, includeHost: includeHost)
        let raised = isRaisedGlass

        HStack(spacing: 8.5) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        palette.isDark
                            ? Color.white.opacity(isSelected ? 0.14 : 0.08)
                            : Color.white.opacity(isSelected ? 0.96 : 0.84)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                palette.isDark
                                    ? Color.white.opacity(0.10)
                                    : Color.black.opacity(0.06),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(
                        color: palette.isDark ? .clear : Color.black.opacity(0.04),
                        radius: 1.5,
                        x: 0,
                        y: 0.5
                    )
                ProviderIconView(kind: iconKind, palette: palette)
                    .frame(width: 14, height: 14)
            }
            .frame(width: 22, height: 22)
            .fixedSize()

            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.displayName.isEmpty ? item.pane.windowName : item.displayName)
                    .font(.system(size: 12.5, weight: (isSelected || projected.isUnread) ? .semibold : (isAgent ? .medium : .regular)))
                    .foregroundStyle(isAgent || isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(
                            item.state == .waiting
                                ? palette.stateDanger.swiftUIColor
                                : palette.textSecondary.swiftUIColor
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(0)

            HStack(spacing: 5) {
                if indented && projected.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor.opacity(0.82))
                        .fixedSize()
                }

                if projected.isPersisted {
                    HStack(spacing: 2.5) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 7.5, weight: .bold))
                        Text(L10n.s("持久", "PERSIST"))
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(palette.stateDone.swiftUIColor)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.stateDone.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.13))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                palette.stateDone.swiftUIColor.opacity(palette.isDark ? 0.42 : 0.32),
                                lineWidth: 0.5
                            )
                    )
                    .fixedSize()
                    .help(L10n.s("已开启持久化：重启后自动恢复此 Agent 对话", "Persisted: auto-restores this agent session after reboot"))
                }

                if let summary = childSummary, summary.totalCount > 0 {
                    let badgeTint: Color = summary.hasWaiting
                        ? palette.stateDanger.swiftUIColor
                        : (summary.runningCount > 0
                            ? palette.stateRunning.swiftUIColor
                            : palette.textSecondary.swiftUIColor)
                    Button {
                        onOpenDispatchGraph?()
                    } label: {
                        HStack(spacing: 2.5) {
                            Text("↳\(summary.totalCount)")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            if summary.waitingCount > 0 {
                                Circle()
                                    .fill(palette.stateDanger.swiftUIColor)
                                    .frame(width: 4, height: 4)
                                Text("!\(summary.waitingCount)")
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            }
                        }
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(badgeTint.opacity(palette.isDark ? 0.18 : 0.11))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(badgeTint.opacity(palette.isDark ? 0.42 : 0.30), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(
                        summary.hasWaiting
                            ? L10n.s(
                                "已派生 \(summary.totalCount) 个子 Agent（\(summary.waitingCount) 个待确认），点击打开派单关系画板",
                                "\(summary.totalCount) spawned child agents (\(summary.waitingCount) waiting), click to open Dispatch Graph"
                            )
                            : L10n.s(
                                "已派生 \(summary.totalCount) 个子 Agent，点击打开派单关系画板",
                                "\(summary.totalCount) spawned child agents, click to open Dispatch Graph"
                            )
                    )
                }

                if item.state != .idle || item.unreadDone {
                    let glyphState: AgentState = (item.state == .idle && item.unreadDone) ? .done : item.state
                    AgentStatusGlyph(state: glyphState, palette: palette, size: 12)
                        .fixedSize()
                }

                if projected.isHidden {
                    HiddenBadgeView(palette: palette)
                        .fixedSize()
                } else {
                    if !indented && item.isAxonBacked {
                        Image(systemName: "bolt.horizontal.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor.opacity(0.82))
                            .fixedSize()
                    }
                    if !tag.isEmpty {
                        Text(tag)
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(raised ? 0.90 : 0.78))
                            .lineLimit(1)
                            .fixedSize()
                            .help(item.pane.paneID.isEmpty ? tag : item.pane.paneID)
                    }
                }
            }
            .layoutPriority(1)
        }
        .opacity(projected.isHidden && !isSelected ? 0.72 : 1.0)
        .padding(.leading, indented ? 10 : 8)
        .padding(.trailing, 8)
        .padding(.vertical, subtitle.isEmpty ? 5 : 6)
        .frame(minHeight: subtitle.isEmpty ? 32 : 42)
        .modifier(
            LiquidGlassSelectionModifier(
                isRaisedGlass: raised,
                isSelected: isSelected,
                isHidden: projected.isHidden,
                isHovered: isHovered,
                palette: palette,
                cornerRadius: 10,
                reduceMotion: reduceMotion
            )
        )
        .zIndex(raised ? 2 : 0)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSidebarFocused)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture(count: 2, perform: onCommit)
        .onTapGesture(count: 1, perform: onSelect)
    }
}

struct LiquidGlassSelectionModifier: ViewModifier {
    let isRaisedGlass: Bool
    let isSelected: Bool
    let isHidden: Bool
    let isHovered: Bool
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if isHidden {
            content
                .background {
                    if isSelected {
                        shape.fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.065))
                    } else if isHovered {
                        shape.fill(Color.primary.opacity(palette.isDark ? 0.06 : 0.04))
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        isSelected
                            ? palette.stateWaiting.swiftUIColor.opacity(0.55)
                            : palette.borderSubtle.swiftUIColor,
                        style: StrokeStyle(lineWidth: 1, dash: [3.5, 2.5])
                    )
                )
        } else if isRaisedGlass {
            raisedGlassContent(content, shape: shape)
        } else if isSelected {
            content
                .background(
                    shape.fill(Color.primary.opacity(palette.isDark ? 0.11 : 0.075))
                )
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(palette.isDark ? 0.14 : 0.08),
                        lineWidth: 0.5
                    )
                )
        } else if isHovered {
            content
                .background(
                    shape.fill(Color.white.opacity(palette.isDark ? 0.08 : 0.42))
                )
        } else {
            content
        }
    }

    @ViewBuilder
    private func raisedGlassContent(_ content: Content, shape: RoundedRectangle) -> some View {
        let glassFill = LinearGradient(
            stops: palette.isDark
                ? [
                    .init(color: Color.white.opacity(0.16), location: 0.0),
                    .init(color: Color.white.opacity(0.095), location: 0.52),
                    .init(color: Color.white.opacity(0.06), location: 1.0),
                ]
                : [
                    .init(color: palette.textPrimary.swiftUIColor.opacity(0.055), location: 0.0),
                    .init(color: palette.textPrimary.swiftUIColor.opacity(0.095), location: 0.52),
                    .init(color: palette.textPrimary.swiftUIColor.opacity(0.065), location: 1.0),
                ],
            startPoint: .top,
            endPoint: .bottom
        )

        let bevelStroke = shape.strokeBorder(
            LinearGradient(
                colors: palette.isDark
                    ? [Color.white.opacity(0.42), Color.white.opacity(0.14), Color.black.opacity(0.46)]
                    : [
                        Color.white.opacity(0.88),
                        palette.textPrimary.swiftUIColor.opacity(0.11),
                        palette.textPrimary.swiftUIColor.opacity(0.22),
                    ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: 1.0
        )

        content
            .background(shape.fill(glassFill))
            .overlay(bevelStroke)
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.44 : 0.11),
                radius: 2,
                x: 0,
                y: 1
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.34 : 0.14),
                radius: 8,
                x: 0,
                y: 4
            )
            .scaleEffect(reduceMotion ? 1.0 : 1.016)
            .offset(y: reduceMotion ? 0 : -1.5)
    }
}

public struct HiddenBadgeView: View {
    public let palette: NekoxThemePalette

    public init(palette: NekoxThemePalette) {
        self.palette = palette
    }

    public var body: some View {
        Text("hidden")
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(palette.stateWaiting.swiftUIColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        palette.stateWaiting.swiftUIColor.opacity(0.55),
                        style: StrokeStyle(lineWidth: 0.9, dash: [2.5, 2.0])
                    )
            )
    }
}
