import AppKit
import Foundation

public struct StatusBarAgentEntry: Equatable, Sendable {
    public let key: String
    public let displayName: String
    public let hostLabel: String
    public let state: AgentState
    public let summary: String

    public init(
        key: String,
        displayName: String,
        hostLabel: String,
        state: AgentState,
        summary: String
    ) {
        self.key = key
        self.displayName = displayName
        self.hostLabel = hostLabel
        self.state = state
        self.summary = summary
    }
}

public struct StatusBarSummary: Equatable, Sendable {
    public let pendingItems: [StatusBarAgentEntry]
    public let workingItems: [StatusBarAgentEntry]
    public let isMuted: Bool

    public init(
        pendingItems: [StatusBarAgentEntry] = [],
        workingItems: [StatusBarAgentEntry] = [],
        isMuted: Bool = false
    ) {
        self.pendingItems = pendingItems
        self.workingItems = workingItems
        self.isMuted = isMuted
    }

    public var pendingCount: Int { pendingItems.count }
    public var workingCount: Int { workingItems.count }

    public var badgeText: String {
        if pendingCount > 0 { return "\(pendingCount)" }
        if workingCount > 0 { return "\(workingCount)" }
        return ""
    }

    public var tooltip: String {
        var parts: [String] = []
        if pendingCount > 0 { parts.append("\(pendingCount) Pending") }
        if workingCount > 0 { parts.append("\(workingCount) Working") }
        let status = parts.isEmpty ? "All Clear" : parts.joined(separator: " · ")
        return isMuted ? "Nekox · \(status) (Muted)" : "Nekox · \(status)"
    }
}

@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    private static let maxPendingMenuItems = 12
    private static let maxWorkingMenuItems = 10

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var currentSummary = StatusBarSummary()

    private let onSelectItem: (String) -> Void
    private let onShowWindow: () -> Void
    private let onOpenSearch: () -> Void
    private let onOpenAttentionQueue: () -> Void
    private let onToggleMute: () -> Void
    private let onQuit: () -> Void

    public init(
        onSelectItem: @escaping (String) -> Void,
        onShowWindow: @escaping () -> Void,
        onOpenSearch: @escaping () -> Void,
        onOpenAttentionQueue: @escaping () -> Void,
        onToggleMute: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.onSelectItem = onSelectItem
        self.onShowWindow = onShowWindow
        self.onOpenSearch = onOpenSearch
        self.onOpenAttentionQueue = onOpenAttentionQueue
        self.onToggleMute = onToggleMute
        self.onQuit = onQuit
        super.init()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        menu.delegate = self

        if let button = item.button {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            if let icon = NSImage(systemSymbolName: "cat.fill", accessibilityDescription: "Nekox")?.withSymbolConfiguration(symbolConfig) {
                icon.isTemplate = true
                button.image = icon
            }
            button.imagePosition = .imageLeading
            button.toolTip = currentSummary.tooltip
        }

        self.statusItem = item
    }

    public static func makeSummary(
        from projection: SidebarProjection,
        hiddenStore: HiddenStore,
        isMuted: Bool
    ) -> StatusBarSummary {
        var pending: [StatusBarAgentEntry] = []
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
                summary: item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            )

            if item.state == .waiting || item.state == .done || item.unreadDone {
                pending.append(entry)
            } else if item.state == .running {
                working.append(entry)
            }
        }

        pending.sort { lhs, rhs in
            if lhs.state.priority != rhs.state.priority {
                return lhs.state.priority < rhs.state.priority
            }
            if lhs.hostLabel != rhs.hostLabel {
                return lhs.hostLabel < rhs.hostLabel
            }
            return lhs.displayName < rhs.displayName
        }

        working.sort { lhs, rhs in
            if lhs.hostLabel != rhs.hostLabel {
                return lhs.hostLabel < rhs.hostLabel
            }
            return lhs.displayName < rhs.displayName
        }

        return StatusBarSummary(
            pendingItems: pending,
            workingItems: working,
            isMuted: isMuted
        )
    }

    public func update(summary: StatusBarSummary) {
        currentSummary = summary
        guard let button = statusItem?.button else { return }
        button.toolTip = summary.tooltip

        if summary.pendingCount > 0 {
            let attr = NSMutableAttributedString(string: " ")
            attr.append(NSAttributedString(
                string: "●",
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                    .baselineOffset: 1.0,
                ]
            ))
            attr.append(NSAttributedString(
                string: " \(summary.pendingCount)",
                attributes: [
                    .foregroundColor: NSColor.labelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
                ]
            ))
            button.attributedTitle = attr
        } else if summary.workingCount > 0 {
            let attr = NSMutableAttributedString(string: " ")
            attr.append(NSAttributedString(
                string: "●",
                attributes: [
                    .foregroundColor: NSColor.systemBlue,
                    .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                    .baselineOffset: 1.0,
                ]
            ))
            attr.append(NSAttributedString(
                string: " \(summary.workingCount)",
                attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                ]
            ))
            button.attributedTitle = attr
        } else {
            button.attributedTitle = NSAttributedString(string: "")
            button.title = ""
        }
    }

    public func teardown() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let headerTitle: String
        if currentSummary.pendingCount == 0 && currentSummary.workingCount == 0 {
            headerTitle = L10n.s("Nekox · 全部就绪", "Nekox · All Clear")
        } else {
            headerTitle = "Nekox · \(currentSummary.pendingCount) Pending · \(currentSummary.workingCount) Working"
        }
        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        if !currentSummary.pendingItems.isEmpty {
            menu.addItem(.separator())
            menu.addItem(sectionHeaderItem(L10n.s("待处理", "Pending")))
            for entry in currentSummary.pendingItems.prefix(Self.maxPendingMenuItems) {
                let color: NSColor = entry.state == .waiting ? .systemOrange : .systemGreen
                menu.addItem(makeAgentMenuItem(entry: entry, dotColor: color))
            }
            if currentSummary.pendingItems.count > Self.maxPendingMenuItems {
                let extra = currentSummary.pendingItems.count - Self.maxPendingMenuItems
                let more = NSMenuItem(title: "  … +\(extra)", action: nil, keyEquivalent: "")
                more.isEnabled = false
                menu.addItem(more)
            }
        }

        if !currentSummary.workingItems.isEmpty {
            menu.addItem(.separator())
            menu.addItem(sectionHeaderItem(L10n.s("运行中", "Working")))
            for entry in currentSummary.workingItems.prefix(Self.maxWorkingMenuItems) {
                menu.addItem(makeAgentMenuItem(entry: entry, dotColor: .systemBlue))
            }
            if currentSummary.workingItems.count > Self.maxWorkingMenuItems {
                let extra = currentSummary.workingItems.count - Self.maxWorkingMenuItems
                let more = NSMenuItem(title: "  … +\(extra)", action: nil, keyEquivalent: "")
                more.isEnabled = false
                menu.addItem(more)
            }
        }

        menu.addItem(.separator())

        let showItem = NSMenuItem(
            title: L10n.s("显示 Nekox 主窗口", "Show Nekox Window"),
            action: #selector(handleShowWindow(_:)),
            keyEquivalent: ""
        )
        showItem.target = self
        menu.addItem(showItem)

        let searchItem = NSMenuItem(
            title: L10n.s("快速跳转…", "Quick Jump…"),
            action: #selector(handleOpenSearch(_:)),
            keyEquivalent: ""
        )
        searchItem.target = self
        menu.addItem(searchItem)

        let queueItem = NSMenuItem(
            title: L10n.s("待处理队列…", "Pending Queue…"),
            action: #selector(handleOpenAttentionQueue(_:)),
            keyEquivalent: ""
        )
        queueItem.target = self
        menu.addItem(queueItem)

        let muteItem = NSMenuItem(
            title: L10n.s("静音通知", "Mute Notifications"),
            action: #selector(handleToggleMute(_:)),
            keyEquivalent: ""
        )
        muteItem.target = self
        muteItem.state = currentSummary.isMuted ? .on : .off
        menu.addItem(muteItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: L10n.s("退出 Nekox", "Quit Nekox"),
            action: #selector(handleQuit(_:)),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func sectionHeaderItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func makeAgentMenuItem(entry: StatusBarAgentEntry, dotColor: NSColor) -> NSMenuItem {
        let label = entry.hostLabel.isEmpty
            ? entry.displayName
            : "\(entry.displayName)  ·  \(entry.hostLabel)"
        let item = NSMenuItem(
            title: label,
            action: #selector(handleSelectAgent(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = entry.key
        item.toolTip = entry.summary.isEmpty ? nil : entry.summary

        let config = NSImage.SymbolConfiguration(pointSize: 7.5, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [dotColor]))
        if let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            item.image = dot
        }
        return item
    }

    // MARK: - Actions

    @objc private func handleSelectAgent(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        onSelectItem(key)
    }

    @objc private func handleShowWindow(_: Any?) {
        onShowWindow()
    }

    @objc private func handleOpenSearch(_: Any?) {
        onOpenSearch()
    }

    @objc private func handleOpenAttentionQueue(_: Any?) {
        onOpenAttentionQueue()
    }

    @objc private func handleToggleMute(_: Any?) {
        onToggleMute()
    }

    @objc private func handleQuit(_: Any?) {
        onQuit()
    }
}
