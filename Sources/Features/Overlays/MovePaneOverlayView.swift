import Foundation
import Observation
import SwiftUI

/// Where a split pane can go: a new window, or beside `item`'s pane in an existing window.
public struct MovePaneDestination: Identifiable, Equatable, Sendable {
    public var id: String
    public var item: AgentItem?
    public var title: String
    public var detail: String
    var searchText: String

    public static let newWindow = MovePaneDestination(
        id: "new",
        item: nil,
        title: "",
        detail: "",
        searchText: "新建窗口 new window"
    )

    /// A new window first, then the other windows on the pane's host, those in its own session first.
    public static func list(
        for source: AgentItem,
        among items: [AgentItem],
        displayName: (AgentItem) -> String
    ) -> [MovePaneDestination] {
        func windowKey(_ item: AgentItem) -> String {
            item.pane.windowID.isEmpty ? "\(item.pane.session):\(item.pane.windowIndex)" : item.pane.windowID
        }
        let sourceItem = items.first { $0.key == source.key } ?? source
        let sourceWindow = windowKey(sourceItem)
        var order: [String] = []
        var panes: [String: [AgentItem]] = [:]
        for item in items
            where item.pane.hostID == source.pane.hostID && item.isAxonBacked == source.isAxonBacked
        {
            let key = windowKey(item)
            guard key != sourceWindow else { continue }
            if panes[key] == nil { order.append(key) }
            panes[key, default: []].append(item)
        }
        let session = sourceItem.pane.session
        let sorted = order.filter { panes[$0]![0].pane.session == session }
            + order.filter { panes[$0]![0].pane.session != session }
        return [.newWindow] + sorted.map { key in
            let members = panes[key]!
            let first = members[0]
            let names = members.map(displayName).filter { !$0.isEmpty }.joined(separator: ", ")
            let title = first.pane.windowName.isEmpty ? names : first.pane.windowName
            let detail = names.isEmpty || names == title ? first.pane.session : "\(first.pane.session) · \(names)"
            return MovePaneDestination(
                id: key,
                item: first,
                title: title,
                detail: detail,
                searchText: "\(title) \(detail)".lowercased()
            )
        }
    }
}

@MainActor
@Observable
public final class MovePaneModel {
    public let source: AgentItem
    public private(set) var query: String = ""
    public private(set) var results: [MovePaneDestination] = []
    public var selectedIndex: Int = 0
    private var destinations: [MovePaneDestination]

    public init(source: AgentItem, destinations: [MovePaneDestination]) {
        self.source = source
        self.destinations = destinations
        results = destinations
    }

    public func updateDestinations(_ destinations: [MovePaneDestination]) {
        let selected = selectedDestination()?.id
        self.destinations = destinations
        filter()
        selectedIndex = results.firstIndex { $0.id == selected } ?? min(selectedIndex, max(0, results.count - 1))
    }

    public func updateQuery(_ query: String) {
        guard query != self.query else { return }
        self.query = query
        filter()
        selectedIndex = 0
    }

    public func moveDown() {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % results.count
    }

    public func moveUp() {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + results.count) % results.count
    }

    public func selectedDestination() -> MovePaneDestination? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    private func filter() {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        results = destinations.filter { destination in words.allSatisfy { destination.searchText.contains($0) } }
    }
}

struct MovePaneOverlayView: View {
    let model: MovePaneModel
    let palette: NekoxThemePalette
    let onAction: (FocusAction) -> Void

    var body: some View {
        ListWindow(
            palette: palette,
            field: ListField(
                icon: "macwindow.badge.plus",
                text: Binding { model.query } set: { model.updateQuery($0) },
                placeholder: L10n.s("将当前 Pane 移到…", "Move this pane to…"),
                palette: palette
            ),
            hints: { _ in [.init("↵", L10n.s("移动", "Move"), action: { onAction(.overlayConfirm) })] },
            count: { model.results.count },
            onAction: onAction
        ) { place in
            ListRows(
                elements: model.results, selected: { model.selectedIndex }, height: place.list,
                empty: L10n.s("没有匹配项", "No Matches"), palette: palette
            ) { row(index: $0, destination: $1) }
        }
    }

    private func row(index: Int, destination: MovePaneDestination) -> some View {
        let isNew = destination.item == nil
        return HStack(spacing: 9) {
            Image(systemName: isNew ? "plus" : "macwindow")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .frame(width: 16)
            Text(isNew ? L10n.s("新建窗口", "New Window") : destination.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Text(destination.detail)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: destination.detail.isEmpty ? 0 : 48, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .listRow(palette: palette) { index == model.selectedIndex }
        .onTapGesture {
            model.selectedIndex = index
            onAction(.overlayConfirm)
        }
    }
}
