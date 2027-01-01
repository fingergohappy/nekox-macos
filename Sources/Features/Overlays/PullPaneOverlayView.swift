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
    private(set) var selection = ListSelection()
    var noticeMessage: String?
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
        guard newQuery != query else { return }
        query = newQuery
        noticeMessage = nil
        selection = ListSelection()
        results = []
        recompute()
    }

    public func setPosition(_ newPosition: DockSplitPosition) {
        position = newPosition
    }

    func movePosition(by offset: Int) { position = DockSplitPosition.allCases.next(after: position, by: offset) }

    public func moveDown() { move(by: 1) }

    public func moveUp() { move(by: -1) }

    private func move(by offset: Int) {
        if noticeMessage != nil { noticeMessage = nil }
        selection.move(by: offset, in: results.count)
    }

    func select(_ index: Int) {
        noticeMessage = nil
        selection.select(index)
    }

    public func selectedItem() -> AgentItem? {
        guard let row = selection.row, results.indices.contains(row) else { return nil }
        return results[row].projected.item
    }

    /// For what a key does with it. If it does nothing, the user hears why.
    func itemForKey() -> AgentItem? {
        if selection.gone != nil { noticeMessage = ListSelection.goneNotice }
        return selectedItem()
    }

    private func recompute() {
        let old = results.map(\.projected.item.key), hadGone = selection.gone != nil
        results = SearchMatcher.filter(items: allCandidates, query: query, includeHidden: false)
        selection.follow(from: old, to: results.map(\.projected.item.key))
        if hadGone, selection.gone == nil { noticeMessage = nil }
    }
}

struct PullPaneOverlayView: View {
    let model: PullPaneModel
    let palette: NekoxThemePalette
    let onAction: (FocusAction) -> Void

    var body: some View {
        ListWindow(
            palette: palette,
            field: ListField(
                icon: "rectangle.split.2x1",
                text: Binding { model.query } set: { model.updateQuery($0) },
                placeholder: L10n.s("拉入当前窗口", "Pull into This Window"),
                focusTrigger: { model.focusTrigger },
                palette: palette
            ),
            choice: ListChoice(
                name: L10n.s("切换方向", "Direction"),
                titles: [L10n.s("左", "Left"), L10n.s("右", "Right"), L10n.s("上", "Top"), L10n.s("下", "Bottom")],
                icons: ["arrow.left", "arrow.right", "arrow.up", "arrow.down"],
                selected: { DockSplitPosition.allCases.firstIndex(of: model.position) ?? 0 }
            ) { model.setPosition(DockSplitPosition.allCases[$0]) },
            notes: AnyView(ListNotice(text: { model.noticeMessage }, palette: palette)),
            hints: { _ in [
                .init("↵", L10n.s("拉入", "Pull"), action: { onAction(.overlayConfirm) }),
                .init("⌘←→↑↓", L10n.s("拉到这一边", "Pull to That Side")),
            ] },
            count: { model.results.count },
            onAction: onAction
        ) { place in
            ListRows(
                elements: model.results, selected: { model.selection.row }, height: place.list,
                empty: model.query.isEmpty ? L10n.s("没有可拉入的 Pane", "No Panes to Pull") : L10n.s("没有匹配项", "No Matches"),
                palette: palette
            ) { resultRow(index: $0, result: $1) }
        }
    }

    private func resultRow(index: Int, result: SearchMatchResult) -> some View {
        let item = result.projected.item
        let title = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
        let window = item.pane.windowName == title ? "" : item.pane.windowName

        return HStack(spacing: 9) {
            ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette, status: AgentStatus(item))
                .ring(of: AgentStatus(item), palette, cornerRadius: 5.5, isWorker: item.isWorker)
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

                Text("\(host) / \(item.pane.session)\(window.isEmpty ? "" : " · \(window)")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AgentStatusCat(status: AgentStatus(item), palette: palette)

            if !item.isAxonBacked {
                Text(item.pane.paneID)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .listRow(palette: palette) { index == model.selection.row }
        .onTapGesture {
            model.select(index)
            onAction(.overlayConfirm)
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
}
