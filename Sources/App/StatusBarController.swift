import AppKit
import Foundation
import Observation
import SwiftUI

public struct StatusBarAgentEntry: Equatable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String
    public let displayName: String
    public let hostLabel: String
    public let state: AgentState
    public let summary: String
    public let iconKind: SidebarIconKind

    public init(
        key: String,
        displayName: String,
        hostLabel: String,
        state: AgentState,
        summary: String,
        iconKind: SidebarIconKind = .shell
    ) {
        self.key = key
        self.displayName = displayName
        self.hostLabel = hostLabel
        self.state = state
        self.summary = summary
        self.iconKind = iconKind
    }
}

public struct StatusBarSummary: Equatable, Sendable {
    public let waitingItems: [StatusBarAgentEntry]
    public let unreadItems: [StatusBarAgentEntry]
    public let workingItems: [StatusBarAgentEntry]
    public let isMuted: Bool

    public init(
        waitingItems: [StatusBarAgentEntry] = [],
        unreadItems: [StatusBarAgentEntry] = [],
        workingItems: [StatusBarAgentEntry] = [],
        isMuted: Bool = false
    ) {
        self.waitingItems = waitingItems
        self.unreadItems = unreadItems
        self.workingItems = workingItems
        self.isMuted = isMuted
    }

    public var pendingItems: [StatusBarAgentEntry] { waitingItems + unreadItems }
    public var waitingCount: Int { waitingItems.count }
    public var unreadCount: Int { unreadItems.count }
    public var pendingCount: Int { pendingItems.count }
    public var workingCount: Int { workingItems.count }

    public var badgeText: String {
        if waitingCount > 0 { return "\(waitingCount)" }
        if unreadCount > 0 { return "\(unreadCount)" }
        if workingCount > 0 { return "\(workingCount)" }
        return ""
    }

    public var tooltip: String {
        var parts: [String] = []
        if waitingCount > 0 { parts.append("\(waitingCount) Confirm") }
        if unreadCount > 0 { parts.append("\(unreadCount) Unread") }
        if workingCount > 0 { parts.append("\(workingCount) Working") }
        let status = parts.isEmpty ? "All Clear" : parts.joined(separator: " · ")
        return isMuted ? "Nekox · \(status) (Muted)" : "Nekox · \(status)"
    }

    @MainActor
    public var localizedTooltip: String {
        var parts: [String] = []
        if waitingCount > 0 { parts.append("\(waitingCount) \(L10n.s("待确认", "Confirm"))") }
        if unreadCount > 0 { parts.append("\(unreadCount) \(L10n.s("未读", "Unread"))") }
        if workingCount > 0 { parts.append("\(workingCount) \(L10n.s("运行中", "Working"))") }
        let status = parts.isEmpty ? L10n.s("全部已读", "All Clear") : parts.joined(separator: " · ")
        return isMuted ? "Nekox · \(status) (\(L10n.s("已静音", "Muted")))" : "Nekox · \(status)"
    }
}

@MainActor
@Observable
final class StatusBarPopoverModel {
    var summary: StatusBarSummary
    var palette: NekoxThemePalette

    init(summary: StatusBarSummary = StatusBarSummary(), palette: NekoxThemePalette = ThemePresets.githubLight) {
        self.summary = summary
        self.palette = palette
    }
}

@MainActor
public final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let popoverModel: StatusBarPopoverModel

    private let onSelectItem: (String) -> Void
    private let onShowWindow: () -> Void
    private let onOpenSearch: () -> Void
    private let onOpenAttentionQueue: () -> Void
    private let onToggleMute: () -> Void
    private let onQuit: () -> Void

    public init(
        initialPalette: NekoxThemePalette = ThemePresets.githubLight,
        onSelectItem: @escaping (String) -> Void,
        onShowWindow: @escaping () -> Void,
        onOpenSearch: @escaping () -> Void,
        onOpenAttentionQueue: @escaping () -> Void,
        onToggleMute: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.popoverModel = StatusBarPopoverModel(palette: initialPalette)
        self.onSelectItem = onSelectItem
        self.onShowWindow = onShowWindow
        self.onOpenSearch = onOpenSearch
        self.onOpenAttentionQueue = onOpenAttentionQueue
        self.onToggleMute = onToggleMute
        self.onQuit = onQuit
        super.init()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let icon = Self.makeNekoxMenuBarIcon()
            button.image = icon
            button.imagePosition = .imageLeading
            button.toolTip = popoverModel.summary.tooltip
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: initialPalette.isDark ? .darkAqua : .aqua)

        let rootView = StatusBarPopoverView(
            model: popoverModel,
            onSelectItem: { [weak self] key in
                self?.closePopover()
                self?.onSelectItem(key)
            },
            onShowWindow: { [weak self] in
                self?.closePopover()
                self?.onShowWindow()
            },
            onOpenSearch: { [weak self] in
                self?.closePopover()
                self?.onOpenSearch()
            },
            onOpenAttentionQueue: { [weak self] in
                self?.closePopover()
                self?.onOpenAttentionQueue()
            },
            onToggleMute: { [weak self] in
                self?.onToggleMute()
            },
            onQuit: { [weak self] in
                self?.closePopover()
                self?.onQuit()
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = .preferredContentSize
        popover.contentViewController = hostingController

        self.statusItem = item
    }

    /// Minimalist symmetric `> _ •` wink cat silhouette (18×18pt template image).
    public static func makeNekoxMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let stroke = NSBezierPath()
            stroke.lineWidth = 1.35
            stroke.lineCapStyle = .round
            stroke.lineJoinStyle = .round

            // Sleek rounded cat-head silhouette with pointed ears and gentle brow
            stroke.move(to: NSPoint(x: 9.0, y: 2.6))
            stroke.curve(
                to: NSPoint(x: 2.5, y: 7.4),
                controlPoint1: NSPoint(x: 5.2, y: 2.6),
                controlPoint2: NSPoint(x: 2.6, y: 4.6)
            )
            stroke.line(to: NSPoint(x: 2.2, y: 11.8))
            stroke.line(to: NSPoint(x: 2.8, y: 15.0))
            stroke.line(to: NSPoint(x: 6.1, y: 12.6))
            stroke.curve(
                to: NSPoint(x: 11.9, y: 12.6),
                controlPoint1: NSPoint(x: 7.7, y: 13.05),
                controlPoint2: NSPoint(x: 10.3, y: 13.05)
            )
            stroke.line(to: NSPoint(x: 15.2, y: 15.0))
            stroke.line(to: NSPoint(x: 15.8, y: 11.8))
            stroke.line(to: NSPoint(x: 15.5, y: 7.4))
            stroke.curve(
                to: NSPoint(x: 9.0, y: 2.6),
                controlPoint1: NSPoint(x: 15.4, y: 4.6),
                controlPoint2: NSPoint(x: 12.8, y: 2.6)
            )
            stroke.close()

            // Left wink eye `>`
            stroke.move(to: NSPoint(x: 5.0, y: 9.8))
            stroke.line(to: NSPoint(x: 7.3, y: 8.2))
            stroke.line(to: NSPoint(x: 5.0, y: 6.6))

            // Center mouth `_`
            stroke.move(to: NSPoint(x: 7.6, y: 5.3))
            stroke.line(to: NSPoint(x: 10.4, y: 5.3))

            NSColor.black.setStroke()
            stroke.stroke()

            // Right solid eye dot `•`
            let eyeDot = NSBezierPath(ovalIn: NSRect(x: 10.75, y: 6.95, width: 2.5, height: 2.5))
            NSColor.black.setFill()
            eyeDot.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    public static func makeSummary(
        from projection: SidebarProjection,
        hiddenStore: HiddenStore,
        isMuted: Bool,
        hideChildAgents: Bool = true
    ) -> StatusBarSummary {
        var waiting: [StatusBarAgentEntry] = []
        var unread: [StatusBarAgentEntry] = []
        var working: [StatusBarAgentEntry] = []

        for item in projection.allItems {
            let (isHidden, _) = hiddenStore.isItemHidden(item)
            guard !isHidden else { continue }

            let name = item.displayName.isEmpty
                ? (item.pane.windowName.isEmpty ? item.pane.paneID : item.pane.windowName)
                : item.displayName
            let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
            let entry = StatusBarAgentEntry(
                key: item.key,
                displayName: name,
                hostLabel: host,
                state: item.state,
                summary: item.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                iconKind: SidebarIconKind.resolve(for: item)
            )

            // Always surface waiting confirmations even for folded spawned child agents.
            if item.isWaitingForConfirmation {
                waiting.append(entry)
            } else if item.isWorker || (hideChildAgents && item.isChild(in: projection.parentKeys)) {
                continue
            } else if item.state == .running {
                working.append(entry)
            } else if item.isUnreadCompletion {
                unread.append(entry)
            }
        }

        let sortByHostAndName: (StatusBarAgentEntry, StatusBarAgentEntry) -> Bool = { lhs, rhs in
            if lhs.hostLabel != rhs.hostLabel {
                return lhs.hostLabel < rhs.hostLabel
            }
            return lhs.displayName < rhs.displayName
        }

        waiting.sort(by: sortByHostAndName)
        unread.sort(by: sortByHostAndName)
        working.sort(by: sortByHostAndName)

        return StatusBarSummary(
            waitingItems: waiting,
            unreadItems: unread,
            workingItems: working,
            isMuted: isMuted
        )
    }

    public func update(summary: StatusBarSummary) {
        popoverModel.summary = summary
        guard let button = statusItem?.button else { return }
        button.toolTip = summary.localizedTooltip

        if summary.waitingCount > 0 {
            let attr = NSMutableAttributedString(string: " ")
            attr.append(NSAttributedString(
                string: "●",
                attributes: [
                    .foregroundColor: NSColor.systemRed,
                    .font: NSFont.systemFont(ofSize: 7.5, weight: .bold),
                    .baselineOffset: 1.5,
                ]
            ))
            attr.append(NSAttributedString(
                string: " \(summary.waitingCount)",
                attributes: [
                    .foregroundColor: NSColor.labelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                    .baselineOffset: 0.5,
                ]
            ))
            button.attributedTitle = attr
        } else if summary.unreadCount > 0 {
            let attr = NSMutableAttributedString(string: " ")
            attr.append(NSAttributedString(
                string: "●",
                attributes: [
                    .foregroundColor: NSColor.systemGreen,
                    .font: NSFont.systemFont(ofSize: 7.5, weight: .bold),
                    .baselineOffset: 1.5,
                ]
            ))
            attr.append(NSAttributedString(
                string: " \(summary.unreadCount)",
                attributes: [
                    .foregroundColor: NSColor.labelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                    .baselineOffset: 0.5,
                ]
            ))
            button.attributedTitle = attr
        } else if summary.workingCount > 0 {
            let attr = NSMutableAttributedString(string: " ")
            attr.append(NSAttributedString(
                string: "●",
                attributes: [
                    .foregroundColor: NSColor.systemBlue,
                    .font: NSFont.systemFont(ofSize: 7.5, weight: .bold),
                    .baselineOffset: 1.5,
                ]
            ))
            attr.append(NSAttributedString(
                string: " \(summary.workingCount)",
                attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                    .baselineOffset: 0.5,
                ]
            ))
            button.attributedTitle = attr
        } else {
            button.attributedTitle = NSAttributedString(string: "")
            button.title = ""
        }
    }

    public func updatePalette(_ palette: NekoxThemePalette) {
        popoverModel.palette = palette
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
    }

    public func teardown() {
        closePopover()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }
}

// MARK: - SwiftUI Popover View

private struct StatusBarPopoverView: View {
    let model: StatusBarPopoverModel
    let onSelectItem: (String) -> Void
    let onShowWindow: () -> Void
    let onOpenSearch: () -> Void
    let onOpenAttentionQueue: () -> Void
    let onToggleMute: () -> Void
    let onQuit: () -> Void

    private var palette: NekoxThemePalette { model.palette }
    private var summary: StatusBarSummary { model.summary }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.45)

            if summary.waitingItems.isEmpty && summary.unreadItems.isEmpty && summary.workingItems.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        if !summary.waitingItems.isEmpty {
                            sectionBlock(
                                title: L10n.s("待确认", "Confirm"),
                                count: summary.waitingCount,
                                tint: palette.stateDanger.swiftUIColor,
                                items: summary.waitingItems,
                                actionTitle: summary.waitingCount > 4 ? L10n.s("查看全部", "Queue") : nil,
                                onSectionAction: onOpenAttentionQueue
                            )
                        }

                        if !summary.unreadItems.isEmpty {
                            sectionBlock(
                                title: L10n.s("未读", "Unread"),
                                count: summary.unreadCount,
                                tint: palette.stateDone.swiftUIColor,
                                items: summary.unreadItems,
                                actionTitle: summary.waitingItems.isEmpty && summary.unreadCount > 4 ? L10n.s("查看全部", "Queue") : nil,
                                onSectionAction: onOpenAttentionQueue
                            )
                        }

                        if !summary.workingItems.isEmpty {
                            sectionBlock(
                                title: L10n.s("运行中", "Working"),
                                count: summary.workingCount,
                                tint: palette.stateRunning.swiftUIColor,
                                items: summary.workingItems,
                                actionTitle: nil,
                                onSectionAction: nil
                            )
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 360)
            }

            Divider().opacity(0.45)
            footer
        }
        .frame(width: 324)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: palette.isDark
                        ? [palette.bgSidebar.swiftUIColor.opacity(0.72), palette.bgTerminal.swiftUIColor.opacity(0.60)]
                        : [palette.bgSidebar.swiftUIColor.opacity(0.55), Color.white.opacity(0.40)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: StatusBarController.makeNekoxMenuBarIcon())
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 17, height: 17)
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            Text("Nekox")
                .font(.system(size: 13, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            if summary.waitingCount > 0 {
                statusBadgePill(count: summary.waitingCount, color: palette.stateDanger.swiftUIColor)
            }
            if summary.unreadCount > 0 {
                statusBadgePill(count: summary.unreadCount, color: palette.stateDone.swiftUIColor)
            }
            if summary.workingCount > 0 {
                statusBadgePill(count: summary.workingCount, color: palette.stateRunning.swiftUIColor)
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                headerIconButton(
                    systemName: summary.isMuted ? "bell.slash.fill" : "bell.fill",
                    active: summary.isMuted,
                    help: summary.isMuted
                        ? L10n.s("恢复通知", "Unmute Notifications")
                        : L10n.s("静音通知", "Mute Notifications"),
                    action: onToggleMute
                )
                headerIconButton(
                    systemName: "magnifyingglass",
                    active: false,
                    help: L10n.s("快速跳转 (⌘F)", "Quick Jump (⌘F)"),
                    action: onOpenSearch
                )
                headerIconButton(
                    systemName: "macwindow",
                    active: false,
                    help: L10n.s("打开 Nekox 主窗口", "Show Nekox Window"),
                    action: onShowWindow
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func statusBadgePill(count: Int, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text("\(count)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(palette.isDark ? 0.22 : 0.13))
        )
    }

    private func headerIconButton(
        systemName: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(
                    active
                        ? palette.stateWaiting.swiftUIColor
                        : palette.textSecondary.swiftUIColor
                )
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            active
                                ? palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12)
                                : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func sectionBlock(
        title: String,
        count: Int,
        tint: Color,
        items: [StatusBarAgentEntry],
        actionTitle: String?,
        onSectionAction: (() -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(tint)
                    .frame(width: 5.5, height: 5.5)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(tint.opacity(palette.isDark ? 0.20 : 0.12))
                    )
                Spacer()
                if let actionTitle, let onSectionAction {
                    Button(actionTitle, action: onSectionAction)
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 4) {
                ForEach(items) { entry in
                    StatusBarPopoverRow(
                        entry: entry,
                        palette: palette,
                        onSelect: { onSelectItem(entry.key) }
                    )
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(palette.stateDone.swiftUIColor.opacity(0.85))
            Text(L10n.s("全部 Agent 均已就绪", "All Agents Clear"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Text(L10n.s("当前没有未读或运行中的任务", "No unread or working tasks right now"))
                .font(.system(size: 11))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            Button(action: onShowWindow) {
                Text(L10n.s("打开 Nekox", "Open Nekox"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12))
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var footer: some View {
        HStack {
            Button(action: onShowWindow) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(L10n.s("显示主窗口", "Show Window"))
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.90))
            }
            .buttonStyle(.plain)

            Spacer()

            Button(action: onQuit) {
                Text(L10n.s("退出", "Quit"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

private struct StatusBarPopoverRow: View {
    let entry: StatusBarAgentEntry
    let palette: NekoxThemePalette
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let glyphState: AgentState = (entry.state == .idle) ? .done : entry.state

        Button(action: onSelect) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(
                            palette.isDark
                                ? Color.white.opacity(0.10)
                                : Color.white.opacity(0.88)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .strokeBorder(
                                    palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.06),
                                    lineWidth: 0.5
                                )
                        )
                    ProviderIconView(kind: entry.iconKind, palette: palette)
                        .frame(width: 14, height: 14)
                }
                .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(entry.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                    if !entry.summary.isEmpty {
                        Text(entry.summary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(
                                entry.state == .waiting
                                    ? palette.stateDanger.swiftUIColor
                                    : palette.textSecondary.swiftUIColor
                            )
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 5) {
                    AgentStatusGlyph(state: glyphState, palette: palette, size: 11)
                    if !entry.hostLabel.isEmpty {
                        Text(entry.hostLabel)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.06))
                            )
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                shape.fill(
                    palette.isDark
                        ? Color.white.opacity(isHovered ? 0.14 : 0.06)
                        : Color.white.opacity(isHovered ? 0.85 : 0.48)
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color.white.opacity(isHovered ? 0.28 : 0.14), Color.white.opacity(0.04)]
                            : [Color.white.opacity(isHovered ? 0.98 : 0.82), Color.black.opacity(isHovered ? 0.08 : 0.04)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.65
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}
