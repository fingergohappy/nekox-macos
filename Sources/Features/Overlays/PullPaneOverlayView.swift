import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
public final class PullPaneModel {
    public var query: String = ""
    public var position: DockSplitPosition
    public private(set) var allCandidates: [ProjectedItem]
    public private(set) var results: [SearchMatchResult] = []
    public var selectedIndex: Int = 0
    public var focusTrigger: Int = 0

    public init(
        items: [ProjectedItem],
        initialPosition: DockSplitPosition = .right,
        initialQuery: String = ""
    ) {
        self.allCandidates = items
        self.position = initialPosition
        self.query = initialQuery
        recompute()
    }

    public func updateCandidates(_ items: [ProjectedItem]) {
        allCandidates = items
        recompute()
    }

    public func updateQuery(_ newQuery: String) {
        query = newQuery
        selectedIndex = 0
        recompute()
    }

    public func setPosition(_ newPosition: DockSplitPosition) {
        position = newPosition
    }

    public func cyclePosition() {
        position = position.next
    }

    public func moveDown() {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % results.count
    }

    public func moveUp() {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + results.count) % results.count
    }

    public func selectedItem() -> AgentItem? {
        guard selectedIndex >= 0, selectedIndex < results.count else { return nil }
        return results[selectedIndex].projected.item
    }

    private func recompute() {
        let previousKey = selectedItem()?.key
        let filtered = SearchMatcher.filter(
            items: allCandidates,
            query: query,
            includeHidden: false
        )
        results = filtered
        if filtered.isEmpty {
            selectedIndex = 0
        } else if let previousKey,
                  let restored = filtered.firstIndex(where: { $0.projected.item.key == previousKey })
        {
            selectedIndex = restored
        } else if selectedIndex >= filtered.count {
            selectedIndex = filtered.count - 1
        }
    }
}

public struct PullPaneOverlayView: View {
    @Bindable public var model: PullPaneModel
    public let palette: NekoxThemePalette
    public let onConfirm: (AgentItem, DockSplitPosition) -> Void
    public let onDismiss: () -> Void

    public init(
        model: PullPaneModel,
        palette: NekoxThemePalette,
        onConfirm: @escaping (AgentItem, DockSplitPosition) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onConfirm = onConfirm
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(spacing: 0) {
                    headerBar
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    inputBar
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    resultsList
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footerBar
                }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 24)
            .padding(.top, 52)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)

            Text(L10n.s("拉入 Pane 到当前窗口", "Pull Pane into Current Window"))
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                ForEach(DockSplitPosition.allCases, id: \.self) { pos in
                    directionPill(pos)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }

    private func directionPill(_ pos: DockSplitPosition) -> some View {
        let isActive = (model.position == pos)
        return Button {
            model.setPosition(pos)
        } label: {
            Text(directionLabel(pos))
                .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.white : palette.textSecondary.swiftUIColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? palette.borderFocusSidebar.swiftUIColor : palette.bgElevated.swiftUIColor)
                )
        }
        .buttonStyle(.plain)
    }

    private func directionLabel(_ pos: DockSplitPosition) -> String {
        switch pos {
        case .left: L10n.s("← 左", "← Left")
        case .right: L10n.s("→ 右", "→ Right")
        case .top: L10n.s("↑ 上", "↑ Top")
        case .bottom: L10n.s("↓ 下", "↓ Bottom")
        }
    }

    private var inputBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor)

            OverlayTextField(
                text: Binding(
                    get: { model.query },
                    set: { model.updateQuery($0) }
                ),
                placeholder: L10n.s("搜索任意主机 / tmux / Axon pane…", "Search any host / tmux / Axon pane…"),
                palette: palette,
                font: .systemFont(ofSize: 14, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateQuery($0) }
            )
            .frame(height: 22)

            Text("\(model.results.count)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.results.isEmpty {
                    Text(L10n.s("没有可拉入的 Pane", "No panes available to pull"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                            resultRow(index: index, result: result)
                                .id(result.id)
                        }
                    }
                    .padding(10)
                }
            }
            .frame(maxHeight: 320)
            .onChange(of: model.selectedIndex) {
                guard model.selectedIndex >= 0, model.selectedIndex < model.results.count else { return }
                let id = model.results[model.selectedIndex].id
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func resultRow(index: Int, result: SearchMatchResult) -> some View {
        let item = result.projected.item
        let isSelected = index == model.selectedIndex
        let title = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel

        return HStack(spacing: 9) {
            AgentStatusGlyph(state: item.state, palette: palette, size: 12)
                .fixedSize()

            ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette)
                .fixedSize()

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(highlightedTitle(title, ranges: result.titleMatchRanges))
                        .font(.system(size: 13, weight: item.provider.isAgent ? .medium : .regular))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if item.isAxonBacked {
                        Text("AXON")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(0.14))
                            )
                            .fixedSize()
                    }
                }

                Text("\(host) / \(item.pane.session)\(item.pane.windowName.isEmpty ? "" : " · \(item.pane.windowName)")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !item.isAxonBacked {
                Text(item.pane.paneID)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? palette.bgSelected.swiftUIColor : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.borderFocusSidebar.swiftUIColor.opacity(0.42)
                        : Color.clear,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            model.selectedIndex = index
            onConfirm(item, model.position)
        }
    }

    private func highlightedTitle(_ title: String, ranges: [Range<String.Index>]) -> AttributedString {
        var attr = AttributedString(title)
        attr.foregroundColor = palette.textPrimary.swiftUIColor
        for range in ranges {
            if let attrRange = Range(range, in: attr) {
                attr[attrRange].foregroundColor = palette.borderFocusSidebar.swiftUIColor
                attr[attrRange].font = .system(size: 13, weight: .bold)
            }
        }
        return attr
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                OverlayKeycap("↵", palette: palette)
                Text(L10n.s("拉入", "Pull"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("Tab", palette: palette)
                Text(L10n.s("切方向", "Direction"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("⌘←/→/↑/↓", palette: palette)
                Text(L10n.s("一步落地", "Dock Now"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                OverlayKeycap("Esc", palette: palette)
                Text(L10n.s("关闭", "Close"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }
}
