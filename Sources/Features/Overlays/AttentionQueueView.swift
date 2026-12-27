import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
public final class AttentionQueueModel {
    public private(set) var items: [ProjectedItem]
    public var selectedIndex: Int = 0

    public init(items: [ProjectedItem]) {
        self.items = Self.sort(items)
    }

    public func updateItems(_ next: [ProjectedItem]) {
        let previousKey = selectedItem()?.key
        items = Self.sort(next)
        if items.isEmpty {
            selectedIndex = 0
        } else if let previousKey,
                  let restored = items.firstIndex(where: { $0.item.key == previousKey })
        {
            selectedIndex = restored
        } else if selectedIndex >= items.count {
            selectedIndex = items.count - 1
        }
    }

    public func moveUp() {
        guard !items.isEmpty else { return }
        selectedIndex = max(0, selectedIndex - 1)
    }

    public func moveDown() {
        guard !items.isEmpty else { return }
        selectedIndex = min(items.count - 1, selectedIndex + 1)
    }

    public func selectedItem() -> AgentItem? {
        item(at: selectedIndex)
    }

    public func item(at index: Int) -> AgentItem? {
        guard index >= 0, index < items.count else { return nil }
        return items[index].item
    }

    private static func sort(_ raw: [ProjectedItem]) -> [ProjectedItem] {
        var waiting: [ProjectedItem] = []
        var done: [ProjectedItem] = []
        for entry in raw {
            if entry.item.state == .waiting {
                waiting.append(entry)
            } else {
                done.append(entry)
            }
        }
        return waiting + done
    }
}

public struct AttentionQueueView: View {
    @Bindable public var model: AttentionQueueModel
    public let palette: NekoxThemePalette
    public let onSelectItem: (AgentItem) -> Void
    public let onDismiss: () -> Void

    public init(
        model: AttentionQueueModel,
        palette: NekoxThemePalette,
        onSelectItem: @escaping (AgentItem) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onSelectItem = onSelectItem
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    OverlayDivider(palette: palette)

                    if model.items.isEmpty {
                        emptyState
                    } else {
                        OverlayListHeight(limit: 360) {
                            ScrollView(.vertical, showsIndicators: model.items.count > 7) {
                                VStack(spacing: 3) {
                                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, projected in
                                        row(index: index, projected: projected)
                                    }
                                }
                                .padding(8)
                            }
                        }
                    }

                    footer
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .padding(.top, OverlayMetrics.top)
            .padding(.bottom, OverlayMetrics.bottom)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            OverlayIconTile(systemName: "bell.badge.fill", palette: palette)

            Text(L10n.s("未读 Agent", "Unread Agents"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            if !model.items.isEmpty {
                OverlayBadge("\(model.items.count)", palette: palette)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(palette.stateDone.swiftUIColor)
            Text(L10n.s("全部已读", "All Caught Up"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private func row(index: Int, projected: ProjectedItem) -> some View {
        let item = projected.item
        let isSelected = index == model.selectedIndex
        let isWaiting = item.state == .waiting
        let state: AgentState = isWaiting ? .waiting : .done
        let summary = item.plainSummary

        return Button {
            model.selectedIndex = index
            onSelectItem(item)
        } label: {
            HStack(spacing: 10) {
                if index < 9 {
                    OverlayKeycap("\(index + 1)", palette: palette)
                }

                ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.displayName.isEmpty ? item.pane.windowName : item.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                            .lineLimit(1)

                        OverlayBadge(state.title, palette: palette, tint: palette.color(of: state))
                    }

                    Text(summary.isEmpty ? "\(item.pane.session):\(item.pane.windowIndex).\(item.pane.paneIndex)" : summary)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                Text("\(item.pane.hostLabel) · \(item.pane.paneID)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .overlayRow(isSelected: isSelected, palette: palette)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                model.selectedIndex = index
            }
        }
    }

    private var footer: some View {
        OverlayFooter(hints: model.items.isEmpty ? [] : [
            .init("↵", L10n.s("打开", "Open")),
            .init("1–9", L10n.s("直接打开", "Open Directly")),
            .init("j/k", L10n.s("选择", "Select")),
        ], palette: palette)
    }
}
