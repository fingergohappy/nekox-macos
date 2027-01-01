import Foundation
import Observation
import SwiftUI

public struct SearchMatchResult: Identifiable, Sendable, Equatable {
    public var id: String { projected.id }
    public let projected: ProjectedItem
    public let score: Int
    public let titleMatchRanges: [Range<String.Index>]

    public init(
        projected: ProjectedItem,
        score: Int,
        titleMatchRanges: [Range<String.Index>] = []
    ) {
        self.projected = projected
        self.score = score
        self.titleMatchRanges = titleMatchRanges
    }
}

public enum SearchMatcher: Sendable {
    public static func filter(
        items: [ProjectedItem],
        query: String,
        includeHidden: Bool
    ) -> [SearchMatchResult] {
        let candidates = includeHidden ? items : items.filter { !$0.isHidden }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return candidates.enumerated()
                .sorted { lhs, rhs in
                    let a = lhs.element
                    let b = rhs.element
                    let rankA = emptyQueryRank(a)
                    let rankB = emptyQueryRank(b)
                    if rankA != rankB { return rankA < rankB }
                    return lhs.offset < rhs.offset
                }
                .map { SearchMatchResult(projected: $0.element, score: 0, titleMatchRanges: []) }
        }

        let tokens = trimmed
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(result: SearchMatchResult, index: Int)] = []
        scored.reserveCapacity(candidates.count)

        for (index, projected) in candidates.enumerated() {
            let item = projected.item
            let title = item.displayName.isEmpty ? item.pane.windowName : item.displayName
            let titleLower = title.lowercased()
            let hostFields = "\(item.pane.hostLabel) \(item.pane.hostID)".lowercased()
            let sessionFields = "\(item.pane.session) \(item.pane.windowName) \(item.pane.paneID)".lowercased()
            let metaFields = "\(item.provider.rawValue) \(item.provider.short) \(item.pane.fgCommand) \(item.dirName) \(item.pane.cwd) \(item.summary)".lowercased()
            let fullHaystack = "\(titleLower) \(hostFields) \(sessionFields) \(metaFields)"

            var totalScore = 0
            var allMatched = true
            var titleRanges: [Range<String.Index>] = []

            for token in tokens {
                if let range = title.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) {
                    titleRanges.append(range)
                    totalScore += (range.lowerBound == title.startIndex ? 120 : 90)
                    continue
                }
                if let fuzzy = fuzzyMatchRanges(in: title, query: token) {
                    titleRanges.append(contentsOf: fuzzy.ranges)
                    totalScore += fuzzy.score
                    continue
                }
                if sessionFields.contains(token) {
                    totalScore += 55
                    continue
                }
                if hostFields.contains(token) {
                    totalScore += 50
                    continue
                }
                if metaFields.contains(token) {
                    totalScore += 35
                    continue
                }
                if fullHaystack.contains(token) {
                    totalScore += 20
                    continue
                }
                allMatched = false
                break
            }

            guard allMatched else { continue }

            // Mild priority boost for non-hidden attention items when scores tie.
            if !projected.isHidden {
                if item.state == .waiting { totalScore += 18 }
                else if item.state == .done || item.unreadDone { totalScore += 12 }
                else if projected.isPinned { totalScore += 8 }
            } else {
                totalScore -= 10
            }

            let mergedRanges = mergeRanges(titleRanges, in: title)
            scored.append((
                SearchMatchResult(projected: projected, score: totalScore, titleMatchRanges: mergedRanges),
                index
            ))
        }

        scored.sort { lhs, rhs in
            if lhs.result.score != rhs.result.score {
                return lhs.result.score > rhs.result.score
            }
            return lhs.index < rhs.index
        }
        return scored.map(\.result)
    }

    private static func emptyQueryRank(_ projected: ProjectedItem) -> Int {
        if projected.isHidden { return 5 }
        if projected.item.state == .waiting { return 0 }
        if projected.item.state == .done || projected.item.unreadDone { return 1 }
        if projected.isPinned { return 2 }
        if projected.item.state == .running { return 3 }
        return 4
    }

    private static func fuzzyMatchRanges(
        in text: String,
        query: String
    ) -> (ranges: [Range<String.Index>], score: Int)? {
        guard !query.isEmpty, !text.isEmpty else { return nil }
        let queryChars = Array(query.lowercased())
        var ranges: [Range<String.Index>] = []
        var qIdx = 0
        var idx = text.startIndex
        var consecutive = 0
        var score = 0

        while idx < text.endIndex && qIdx < queryChars.count {
            let nextIdx = text.index(after: idx)
            let ch = text[idx].lowercased()
            if ch == String(queryChars[qIdx]) {
                ranges.append(idx..<nextIdx)
                consecutive += 1
                score += 18 + consecutive * 8
                qIdx += 1
            } else {
                consecutive = 0
            }
            idx = nextIdx
        }
        guard qIdx == queryChars.count else { return nil }
        return (ranges, score)
    }

    private static func mergeRanges(
        _ ranges: [Range<String.Index>],
        in text: String
    ) -> [Range<String.Index>] {
        guard ranges.count > 1 else { return ranges }
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                let newUpper = max(last.upperBound, range.upperBound)
                merged[merged.count - 1] = last.lowerBound..<min(newUpper, text.endIndex)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

@MainActor
@Observable
public final class SearchPaletteModel {
    public var query: String = ""
    public var includeHidden: Bool
    public var showBareShells: Bool
    public private(set) var allCandidates: [ProjectedItem]
    public private(set) var results: [SearchMatchResult] = []
    /// As in the sidebar.
    static let filters: [SidebarFilter] = [.all, .todo, .working]
    private(set) var filter = SidebarFilter.all
    private(set) var selection = ListSelection()
    public var focusTrigger: Int = 0
    var noticeMessage: String?

    public init(
        items: [ProjectedItem],
        includeHidden: Bool,
        showBareShells: Bool,
        initialQuery: String = ""
    ) {
        self.allCandidates = items
        self.includeHidden = includeHidden
        self.showBareShells = showBareShells
        self.query = initialQuery
        recompute()
    }

    public func updateCandidates(_ items: [ProjectedItem], includeHidden: Bool, showBareShells: Bool) {
        self.allCandidates = items
        self.includeHidden = includeHidden
        self.showBareShells = showBareShells
        recompute()
    }

    public func updateQuery(_ newQuery: String) {
        // The field also reports when an input method has given up, or when it loses the focus.
        guard newQuery != query else { return }
        query = newQuery
        noticeMessage = nil
        selection = ListSelection()
        results = []
        recompute()
    }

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

    func show(_ filter: SidebarFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        noticeMessage = nil
        recompute()
        // The user has asked for another list, and sees it now.
        if selection.gone != nil { select(0) }
    }

    func moveFilter(by offset: Int) { show(Self.filters.next(after: filter, by: offset)) }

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
        results = SearchMatcher.filter(
            items: allCandidates,
            query: query,
            includeHidden: includeHidden
        ).filter { filter == .all || filter.matches($0.projected.item) }
        selection.follow(from: old, to: results.map(\.projected.item.key))
        if hadGone, selection.gone == nil { noticeMessage = nil }
    }
}

struct SearchPaletteView: View {
    let model: SearchPaletteModel
    let palette: NekoxThemePalette
    /// Copies the ID, as it does everywhere else. Nil if it does something else here.
    var copyKey: String? = "⌘Y"
    var hasAxon = false
    let onAction: (FocusAction) -> Void

    var body: some View {
        ListWindow(
            palette: palette,
            field: ListField(
                text: Binding { model.query } set: { model.updateQuery($0) },
                placeholder: model.showBareShells
                    ? L10n.s("跳转到 Agent、终端或主机", "Jump to an Agent, Terminal or Host")
                    : L10n.s("跳转到 Agent 或主机", "Jump to an Agent or Host"),
                focusTrigger: { model.focusTrigger },
                palette: palette
            ),
            choice: ListChoice(
                titles: [L10n.s("全部", "All"), L10n.s("待办", "To Do"), L10n.s("工作中", "Working")],
                selected: { SearchPaletteModel.filters.firstIndex(of: model.filter) ?? 0 }
            ) { model.show(SearchPaletteModel.filters[$0]) },
            notes: AnyView(ListNotice(text: { model.noticeMessage }, palette: palette)),
            hints: { _ in [
                .init("↵", L10n.s("打开", "Open"), action: { onAction(.overlayConfirm) }),
                .init("⌘↵", L10n.s("填入 ID", "Insert ID"), action: { onAction(.overlayAlternative) }),
                copyKey.map { .init($0, L10n.s("复制 ID", "Copy ID"), action: { onAction(.copyActivePaneID) }) },
            ].compactMap { $0 } + (hasAxon ? [
                .init("⇧⌘F", L10n.s("全局搜索", "Global Search"), action: { onAction(.openGlobalSearch) }),
                .init("⇧⌘H", L10n.s("历史会话", "History"), action: { onAction(.openSessionHistory) }),
            ] : []) },
            count: { model.results.count },
            onAction: onAction
        ) { place in
            ListRows(
                elements: model.results, selected: { model.selection.row }, height: place.list,
                empty: L10n.s("没有匹配项", "No Matches"), palette: palette
            ) { resultRow(index: $0, result: $1) }
        }
    }

    private func resultRow(index: Int, result: SearchMatchResult) -> some View {
        let projected = result.projected
        let item = projected.item
        let title = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        let subtitle = rowSubtitle(for: item, isHidden: projected.isHidden)

        return HStack(spacing: 9) {
            if index < 9 {
                OverlayKeycap("\(index + 1)", palette: palette)
            } else {
                Color.clear.frame(width: 19, height: 16)
            }

            ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette, status: AgentStatus(item))
                .ring(of: AgentStatus(item), palette, cornerRadius: 5.5, isWorker: item.isWorker)
                .fixedSize()

            VStack(alignment: .leading, spacing: 1.5) {
                Text(highlightedTitle(title, ranges: result.titleMatchRanges))
                    .font(.system(size: 13, weight: item.provider.isAgent ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(
                        item.state == .waiting && !projected.isHidden
                            ? palette.readable(palette.stateDanger).swiftUIColor
                            : palette.textSecondary.swiftUIColor
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AgentStatusCat(status: AgentStatus(item), palette: palette)

            if projected.isHidden {
                HiddenBadgeView(palette: palette)
                    .fixedSize()
            } else {
                Text("\(item.pane.windowIndex).\(item.pane.paneIndex) \(item.pane.paneID)")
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

    private func rowSubtitle(for item: AgentItem, isHidden: Bool) -> String {
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
        let prefix = "\(host) / \(item.pane.session)"
        let cleanSummary = item.plainSummary
        if !cleanSummary.isEmpty {
            return "\(prefix) · \(cleanSummary)"
        }
        if isHidden {
            return "\(prefix) · \(item.provider.isAgent ? item.provider.rawValue : L10n.s("普通终端", "Shell"))"
        }
        if !item.pane.fgCommand.isEmpty {
            return "\(prefix) · \(item.pane.fgCommand)"
        }
        return prefix
    }
}
