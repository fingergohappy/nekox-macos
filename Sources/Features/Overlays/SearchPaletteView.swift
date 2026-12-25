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
    public var selectedIndex: Int = 0
    public var focusTrigger: Int = 0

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
        query = newQuery
        selectedIndex = 0
        recompute()
    }

    public func moveDown() {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % results.count
    }

    public func moveUp() {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + results.count) % results.count
    }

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
        if let currentPos = attentionIndices.firstIndex(of: selectedIndex) {
            selectedIndex = attentionIndices[(currentPos + 1) % attentionIndices.count]
        } else {
            selectedIndex = attentionIndices[0]
        }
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
            includeHidden: includeHidden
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

public struct SearchPaletteView: View {
    @Bindable public var model: SearchPaletteModel
    public let palette: NekoxThemePalette
    public let onSelectItem: (AgentItem) -> Void
    public let onOpenGlobalSearch: (() -> Void)?
    public let onOpenSessionHistory: (() -> Void)?
    public let onDismiss: () -> Void

    public init(
        model: SearchPaletteModel,
        palette: NekoxThemePalette,
        onSelectItem: @escaping (AgentItem) -> Void,
        onOpenGlobalSearch: (() -> Void)? = nil,
        onOpenSessionHistory: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onSelectItem = onSelectItem
        self.onOpenGlobalSearch = onOpenGlobalSearch
        self.onOpenSessionHistory = onOpenSessionHistory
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
            .frame(maxWidth: 540)
            .padding(.horizontal, 24)
            .padding(.top, 52)
        }
    }

    private var inputBar: some View {
        HStack(spacing: 9) {
            Text("/")
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.stateWaiting.swiftUIColor)

            OverlayTextField(
                text: Binding(
                    get: { model.query },
                    set: { model.updateQuery($0) }
                ),
                placeholder: model.showBareShells ? "搜索 Agent / 普通终端 / 主机 / session…" : "搜索 Agent / 主机 / session…",
                palette: palette,
                font: .systemFont(ofSize: 14.5, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateQuery($0) }
            )
            .frame(height: 22)

            Text("\(model.showBareShells ? "AGENT + 终端" : "仅 AGENT") · \(model.results.count) 匹配")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.results.isEmpty {
                    Text("没有匹配项")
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
        let isSelected = index == model.selectedIndex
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
                            ? palette.stateWaiting.swiftUIColor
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
        let cleanSummary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSummary.isEmpty {
            return "\(prefix) · \(cleanSummary)"
        }
        if isHidden {
            return "\(prefix) · \(item.provider.isAgent ? item.provider.rawValue : "普通终端") (H 偷看)"
        }
        if !item.pane.fgCommand.isEmpty {
            return "\(prefix) · \(item.pane.fgCommand)"
        }
        return prefix
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                OverlayKeycap("↑/↓", palette: palette)
                Text("选择")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("↵", palette: palette)
                Text("打开独立 Tab")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("Tab", palette: palette)
                Text("下一待办")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            if let onOpenGlobalSearch {
                Button(action: onOpenGlobalSearch) {
                    HStack(spacing: 4) {
                        OverlayKeycap("⇧⌘F", palette: palette, tint: palette.borderFocusSidebar.swiftUIColor)
                        Text("全局搜索")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    }
                }
                .buttonStyle(.plain)
            }
            if let onOpenSessionHistory {
                Button(action: onOpenSessionHistory) {
                    HStack(spacing: 4) {
                        OverlayKeycap("⇧⌘H", palette: palette, tint: palette.borderFocusSidebar.swiftUIColor)
                        Text("历史续聊")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                OverlayKeycap("Esc", palette: palette)
                Text("关闭")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }
}
