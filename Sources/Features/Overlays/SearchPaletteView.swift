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
    public private(set) var selectedIndex: Int = 0
    /// The one that was selected has gone from the list, and `place` is where it was. Nobody takes its place before the user moves or
    /// types: a key pressed just now was meant for that one.
    private var gone: (key: String, place: Int)?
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
        recompute(keeping: nil)
    }

    public func updateCandidates(_ items: [ProjectedItem], includeHidden: Bool, showBareShells: Bool) {
        self.allCandidates = items
        self.includeHidden = includeHidden
        self.showBareShells = showBareShells
        recompute(keeping: gone?.key ?? selectedItem()?.key)
    }

    public func updateQuery(_ newQuery: String) {
        // The field also reports when an input method has given up, or when it loses the focus.
        guard newQuery != query else { return }
        query = newQuery
        noticeMessage = nil
        selectedIndex = 0
        recompute(keeping: nil)
    }

    public func moveDown() {
        guard !results.isEmpty else { return }
        select((gone?.place ?? selectedIndex + 1) % results.count)
    }

    public func moveUp() {
        guard !results.isEmpty else { return }
        select(((gone?.place ?? selectedIndex) - 1 + results.count) % results.count)
    }

    func select(_ index: Int) {
        noticeMessage = nil
        gone = nil
        selectedIndex = index
    }

    /// The row to show as the selected one.
    var selectedRow: Int? { gone == nil ? selectedIndex : nil }

    public func jumpNextAttention() {
        guard !results.isEmpty else { return }
        let attentionIndices = results.indices.filter { idx in
            let item = results[idx].projected.item
            return item.state == .waiting || item.state == .done || item.unreadDone
        }
        guard !attentionIndices.isEmpty else {
            moveDown()
            return
        }
        // From where the cursor is, also when that one is read by now.
        select(attentionIndices.first { $0 >= gone?.place ?? selectedIndex + 1 } ?? attentionIndices[0])
    }

    public func selectedItem() -> AgentItem? {
        guard gone == nil, selectedIndex >= 0, selectedIndex < results.count else { return nil }
        return results[selectedIndex].projected.item
    }

    /// For what a key does with it. If it does nothing, the user hears why.
    func itemForKey() -> AgentItem? {
        if gone != nil { noticeMessage = L10n.s("刚才选中的已经不在列表里", "What was selected is no longer in the list") }
        return selectedItem()
    }

    private func recompute(keeping key: String?) {
        let filtered = SearchMatcher.filter(
            items: allCandidates,
            query: query,
            includeHidden: includeHidden
        )
        results = filtered
        if let restored = filtered.firstIndex(where: { $0.projected.item.key == key }) {
            selectedIndex = restored
            if gone != nil { (gone, noticeMessage) = (nil, nil) }
        } else {
            gone = key.map { ($0, min(gone?.place ?? selectedIndex, filtered.count)) }
            selectedIndex = max(0, min(selectedIndex, filtered.count - 1))
        }
    }
}

public struct SearchPaletteView: View {
    @Bindable public var model: SearchPaletteModel
    public let palette: NekoxThemePalette
    /// Copies the ID, as it does everywhere else. Nil if it does something else here.
    private let copyKey: String?
    public let onSelectItem: (AgentItem) -> Void
    private let onInsertID: (() -> Void)?
    private let onCopyID: (() -> Void)?
    public let onOpenGlobalSearch: (() -> Void)?
    public let onOpenSessionHistory: (() -> Void)?
    public let onDismiss: () -> Void

    public init(
        model: SearchPaletteModel,
        palette: NekoxThemePalette,
        onSelectItem: @escaping (AgentItem) -> Void,
        copyKey: String? = "⌘Y",
        onInsertID: (() -> Void)? = nil,
        onCopyID: (() -> Void)? = nil,
        onOpenGlobalSearch: (() -> Void)? = nil,
        onOpenSessionHistory: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onSelectItem = onSelectItem
        self.copyKey = copyKey
        self.onInsertID = onInsertID
        self.onCopyID = onCopyID
        self.onOpenGlobalSearch = onOpenGlobalSearch
        self.onOpenSessionHistory = onOpenSessionHistory
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette) {
                VStack(spacing: 0) {
                    inputBar
                    if let notice = model.noticeMessage { OverlayBanner(notice, palette: palette) }
                    OverlayDivider(palette: palette)
                    resultsList
                    footerBar
                }
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 24)
            .padding(.top, OverlayMetrics.top)
            .padding(.bottom, OverlayMetrics.bottom)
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
                placeholder: model.showBareShells
                    ? L10n.s("跳转到 Agent、终端或主机", "Jump to an Agent, Terminal or Host")
                    : L10n.s("跳转到 Agent 或主机", "Jump to an Agent or Host"),
                palette: palette,
                font: .systemFont(ofSize: 14, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateQuery($0) }
            )
            .frame(height: 22)

            OverlayBadge("\(model.results.count)", palette: palette)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.results.isEmpty {
                    OverlayEmptyText(L10n.s("没有匹配项", "No Matches"), palette: palette)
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
            .frame(maxHeight: 340)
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
        let projected = result.projected
        let item = projected.item
        let isSelected = index == model.selectedRow
        let title = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        let subtitle = rowSubtitle(for: item, isHidden: projected.isHidden)

        return HStack(spacing: 9) {
            if index < 9 {
                OverlayKeycap("\(index + 1)", palette: palette)
            } else {
                Color.clear.frame(width: 19, height: 16)
            }

            AgentStatusGlyph(state: item.state, palette: palette, size: 12)
                .fixedSize()

            ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette)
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
        .overlayRow(isSelected: isSelected, palette: palette)
        .onTapGesture {
            model.select(index)
            onSelectItem(item)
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

    private var footerBar: some View {
        OverlayFooter(hints: [
            .init("↵", L10n.s("打开", "Open")),
            .init("⌘↵", L10n.s("填入 ID", "Insert ID"), action: onInsertID),
            copyKey.map { .init($0, L10n.s("复制 ID", "Copy ID"), action: onCopyID) },
            .init("Tab", L10n.s("下一个待办", "Next To Do")),
            onOpenGlobalSearch.map { .init("⇧⌘F", L10n.s("全局搜索", "Global Search"), action: $0) },
            onOpenSessionHistory.map { .init("⇧⌘H", L10n.s("历史会话", "History"), action: $0) },
            .init("↑↓", L10n.s("选择", "Select")),
        ].compactMap { $0 }, palette: palette)
    }
}
