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

public struct MovePaneOverlayView: View {
    @Bindable public var model: MovePaneModel
    public let palette: NekoxThemePalette
    public let onConfirm: (MovePaneDestination) -> Void
    public let onDismiss: () -> Void

    public init(
        model: MovePaneModel,
        palette: NekoxThemePalette,
        onConfirm: @escaping (MovePaneDestination) -> Void,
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
                    inputBar
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    resultsList
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footerBar
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .padding(.top, 52)
        }
    }

    private var inputBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "macwindow.badge.plus")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)

            OverlayTextField(
                text: Binding(
                    get: { model.query },
                    set: { model.updateQuery($0) }
                ),
                placeholder: L10n.s("将当前 Pane 移到…", "Move this pane to…"),
                palette: palette,
                font: .systemFont(ofSize: 14, weight: .medium),
                focusTrigger: 0,
                onTextChange: { model.updateQuery($0) }
            )
            .frame(height: 22)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.results.isEmpty {
                    Text(L10n.s("没有匹配的窗口", "No matching windows"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, destination in
                            row(index: index, destination: destination)
                                .id(destination.id)
                        }
                    }
                    .padding(10)
                }
            }
            .frame(maxHeight: 320)
            .onChange(of: model.selectedIndex) {
                guard let id = model.selectedDestination()?.id else { return }
                proxy.scrollTo(id)
            }
        }
    }

    private func row(index: Int, destination: MovePaneDestination) -> some View {
        let isNew = destination.item == nil
        let isSelected = index == model.selectedIndex
        return HStack(spacing: 9) {
            Image(systemName: isNew ? "plus" : "macwindow")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .frame(width: 16)
            Text(isNew ? L10n.s("新建窗口", "New Window") : destination.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
                .layoutPriority(1)
            Text(destination.detail)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? palette.bgSelected.swiftUIColor : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            model.selectedIndex = index
            onConfirm(destination)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            hint("↵", L10n.s("移动", "Move"))
            hint("↑↓", L10n.s("选择", "Select"))
            Spacer(minLength: 8)
            hint("Esc", L10n.s("关闭", "Close"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            OverlayKeycap(key, palette: palette)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
    }
}
