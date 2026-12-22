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
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider()
                        .opacity(palette.isDark ? 0.25 : 0.45)

                    if model.items.isEmpty {
                        emptyState
                    } else {
                        ScrollView(.vertical, showsIndicators: model.items.count > 7) {
                            VStack(spacing: 3) {
                                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, projected in
                                    row(index: index, projected: projected)
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 360)
                    }

                    Divider()
                        .opacity(palette.isDark ? 0.22 : 0.4)
                    footer
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .padding(.top, 78)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
            }

            Text(L10n.s("待处理 Agent", "Pending Agents"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            if !model.items.isEmpty {
                Text("\(model.items.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                    )
            }

            Spacer(minLength: 8)

            Text("⌘J / Esc")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(palette.stateDone.swiftUIColor)
            Text(L10n.s("全部已处理", "All Caught Up"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Text(L10n.s("当前没有等待确认或未读完成的 Agent", "No agents waiting for input or unread completions"))
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private func row(index: Int, projected: ProjectedItem) -> some View {
        let item = projected.item
        let isSelected = index == model.selectedIndex
        let isWaiting = item.state == .waiting
        let accent = isWaiting ? palette.stateWaiting.swiftUIColor : palette.stateDone.swiftUIColor
        let summary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)

        return Button {
            model.selectedIndex = index
            onSelectItem(item)
        } label: {
            HStack(spacing: 10) {
                if index < 9 {
                    Text("\(index + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? palette.borderFocusSidebar.swiftUIColor : palette.textMuted.swiftUIColor)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.06))
                        )
                }

                ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette)
                    .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.displayName.isEmpty ? item.pane.windowName : item.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                            .lineLimit(1)

                        Text(isWaiting ? L10n.s("等待回复", "Waiting") : L10n.s("已完成", "Done"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(accent.opacity(palette.isDark ? 0.20 : 0.12))
                            )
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
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.26 : 0.14)
                            : Color.clear
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                model.selectedIndex = index
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(L10n.s("1–9 秒跳 · j/k 选择 · ↵ 聚焦 · Esc 关闭", "1–9 Jump · j/k Select · ↵ Focus · Esc Close"))
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
