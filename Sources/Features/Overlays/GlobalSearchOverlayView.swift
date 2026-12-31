import Foundation
import Observation
import SwiftUI

public struct GlobalSearchHostOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let online: Bool

    public init(id: String, label: String, online: Bool) {
        self.id = id
        self.label = label
        self.online = online
    }
}

@MainActor
@Observable
public final class GlobalSearchModel {
    public var query: String = ""
    public var scope: AxonSearchScope = .all
    public var selectedHostID: String? = nil
    public var availableHosts: [GlobalSearchHostOption]
    public var isRegex: Bool = false
    public var caseSensitive: Bool = false
    public var includeClosed: Bool = false
    public var contextLines: Int = 1

    public private(set) var isSearching: Bool = false
    public private(set) var hasSearched: Bool = false
    public internal(set) var hits: [AxonSearchHit] = []
    public private(set) var hostStatuses: [AxonSearchHostStatus] = []
    public private(set) var truncated: Bool = false
    public var errorMessage: String? = nil
    public var noticeMessage: String? = nil
    private(set) var selection = ListSelection() {
        didSet { preview.select(selectedHit()) }
    }
    public var selectedIndex: Int {
        get { selection.index }
        set { selection.select(newValue) }
    }
    public var focusTrigger: Int = 0
    public let isAxonAvailable: Bool
    public let preview: SearchPreviewModel

    @ObservationIgnored
    private let searchExecutor: (@Sendable (AxonSearchQuery) async throws -> AxonSearchResponse)?
    @ObservationIgnored
    private let debounceNanoseconds: UInt64
    @ObservationIgnored
    private var searchTask: Task<Void, Never>?
    @ObservationIgnored
    private var searchGeneration: UInt64 = 0

    public init(
        availableHosts: [GlobalSearchHostOption] = [],
        isAxonAvailable: Bool = true,
        debounceNanoseconds: UInt64 = 240_000_000,
        previewLoader: SearchPreviewLoader? = nil,
        searchExecutor: (@Sendable (AxonSearchQuery) async throws -> AxonSearchResponse)? = nil
    ) {
        self.availableHosts = availableHosts
        self.isAxonAvailable = isAxonAvailable
        self.debounceNanoseconds = debounceNanoseconds
        self.searchExecutor = searchExecutor
        self.preview = SearchPreviewModel(loader: previewLoader)
    }

    public func updateAvailableHosts(_ hosts: [GlobalSearchHostOption]) {
        self.availableHosts = hosts
    }

    public func updateQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        noticeMessage = nil
        errorMessage = nil
        scheduleSearch(immediate: false)
    }

    public func setScope(_ newScope: AxonSearchScope) {
        setScope(newScope, immediate: true)
    }

    /// Goes round. Waits a little before it searches, as the key is often pressed a few times in a row.
    func moveScope(by offset: Int) {
        setScope(AxonSearchScope.allCases.next(after: scope, by: offset), immediate: false)
    }

    private func setScope(_ newScope: AxonSearchScope, immediate: Bool) {
        guard newScope != scope else { return }
        scope = newScope
        noticeMessage = nil
        scheduleSearch(immediate: immediate)
    }

    public func setHost(_ hostID: String?) {
        let normalized = (hostID?.isEmpty == true) ? nil : hostID
        guard normalized != selectedHostID else { return }
        selectedHostID = normalized
        noticeMessage = nil
        scheduleSearch(immediate: true)
    }

    public func toggleRegex() {
        isRegex.toggle()
        noticeMessage = nil
        scheduleSearch(immediate: true)
    }

    public func toggleCaseSensitive() {
        caseSensitive.toggle()
        noticeMessage = nil
        scheduleSearch(immediate: true)
    }

    public func toggleIncludeClosed() {
        includeClosed.toggle()
        noticeMessage = nil
        scheduleSearch(immediate: true)
    }

    public func moveDown() {
        move(by: 1)
    }

    public func moveUp() {
        move(by: -1)
    }

    private func move(by offset: Int) {
        // Set only when it changes: all of the window follows it.
        if noticeMessage != nil { noticeMessage = nil }
        selection.move(by: offset, in: hits.count)
    }

    /// For what a key does with it. While the list is an old one the key does nothing, and says so: the search can take seconds, and
    /// nobody has seen yet what it will bring.
    func hitForKey() -> AxonSearchHit? {
        guard selection.isStale else {
            if selection.gone != nil { noticeMessage = ListSelection.goneNotice }
            return selectedHit()
        }
        if isSearching { noticeMessage = L10n.s("还在搜索，结果到了再按", "Still searching. Press it again when the results are in.") }
        return nil
    }

    public func selectedHit() -> AxonSearchHit? {
        guard selection.gone == nil, hits.indices.contains(selectedIndex) else { return nil }
        return hits[selectedIndex]
    }

    public func cancel() {
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        preview.stop()
    }

    /// The hits of the search before are still there. The user can go on with them, but has to select one first.
    private func fail(_ message: String) {
        isSearching = false
        errorMessage = message
        noticeMessage = nil
        selection.fail()
    }

    private func scheduleSearch(immediate: Bool) {
        searchGeneration &+= 1
        let gen = searchGeneration
        searchTask?.cancel()
        searchTask = nil
        selection.wait()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            hasSearched = false
            hits = []
            hostStatuses = []
            truncated = false
            errorMessage = nil
            selection = ListSelection()
            return
        }

        guard isAxonAvailable, let executor = searchExecutor else {
            isSearching = false
            hasSearched = false
            hits = []
            hostStatuses = []
            truncated = false
            return
        }

        if trimmed.count > 256 {
            fail(L10n.s("搜索词不能超过 256 个字符", "Query must be 256 characters or fewer"))
            return
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            fail(L10n.s("搜索词不能包含控制字符", "Query cannot contain control characters"))
            return
        }

        let request = AxonSearchQuery(
            q: trimmed,
            scope: scope,
            host: selectedHostID,
            regex: isRegex,
            caseSensitive: caseSensitive,
            context: contextLines,
            limit: 50,
            includeClosed: includeClosed
        )
        let delay = immediate ? 0 : debounceNanoseconds

        isSearching = true
        errorMessage = nil

        searchTask = Task { @MainActor [weak self] in
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self, self.searchGeneration == gen else { return }

            do {
                let response = try await executor(request)
                guard !Task.isCancelled, self.searchGeneration == gen else { return }
                let old = self.hits.map(\.id)
                self.hits = response.hits
                self.hostStatuses = response.hosts
                self.truncated = response.truncated
                self.hasSearched = true
                self.isSearching = false
                self.errorMessage = nil
                self.noticeMessage = nil
                self.preview.reset()
                self.selection.take(response.hits.map(\.id), after: old)
                self.mergeHostOptions(from: response.hosts)
            } catch {
                guard !Task.isCancelled, self.searchGeneration == gen else { return }
                self.hasSearched = true
                self.fail(AxonControlClient.extractServerErrorMessage(from: error))
            }
        }
    }

    private func mergeHostOptions(from statuses: [AxonSearchHostStatus]) {
        guard !statuses.isEmpty else { return }
        var map: [String: GlobalSearchHostOption] = [:]
        var order: [String] = []
        for opt in availableHosts {
            map[opt.id] = opt
            order.append(opt.id)
        }
        for st in statuses {
            if let existing = map[st.hostId] {
                map[st.hostId] = GlobalSearchHostOption(id: existing.id, label: existing.label, online: st.online)
            } else {
                map[st.hostId] = GlobalSearchHostOption(id: st.hostId, label: st.hostId, online: st.online)
                order.append(st.hostId)
            }
        }
        availableHosts = order.compactMap { map[$0] }
    }
}

struct GlobalSearchOverlayView: View {
    let model: GlobalSearchModel
    let palette: NekoxThemePalette
    /// Nil if it does something else here.
    var copyKey: String? = "⌘Y"
    let onAction: (FocusAction) -> Void

    var body: some View {
        ListWindow(
            palette: palette,
            field: ListField(
                isBusy: { model.isSearching },
                text: Binding { model.query } set: { model.updateQuery($0) },
                placeholder: L10n.s("搜索所有节点", "Search All Nodes"),
                focusTrigger: { model.focusTrigger },
                palette: palette
            ),
            choice: ListChoice(
                titles: AxonSearchScope.allCases.map(\.localizedTitle),
                selected: { AxonSearchScope.allCases.firstIndex(of: model.scope) ?? 0 }
            ) { model.setScope(AxonSearchScope.allCases[$0]) },
            tools: AnyView(tools),
            notes: AnyView(ListNotes(
                isAxonAvailable: model.isAxonAvailable, error: model.errorMessage, notice: model.noticeMessage,
                offline: model.hostStatuses.filter { !$0.online }.map(\.hostId),
                truncated: model.truncated ? L10n.s("只显示一部分", "Only some are shown") : nil,
                palette: palette
            )),
            // Below this neither column has room for a useful line.
            side: (760, { !model.hits.isEmpty }, AnyView(SearchPreviewPane(model: model.preview, palette: palette))),
            onSide: { model.preview.setVisible($0) },
            hints: { hasPreview in [
                .init("↵", L10n.s("跳转", "Jump"), action: { onAction(.overlayConfirm) }),
                .init("⌘↵", L10n.s("填入 ID", "Insert ID"), action: { onAction(.overlayAlternative) }),
                copyKey.map { .init($0, L10n.s("复制 ID", "Copy ID"), action: { onAction(.copyActivePaneID) }) },
            ].compactMap { $0 } + (hasPreview ? [.init("⌃D/⌃U", L10n.s("翻预览", "Scroll Preview"))] : []) },
            count: { model.hits.count },
            onAction: onAction
        ) { place in
            ListRows(elements: model.hits, selected: { model.selection.row }, height: place.list, empty: empty, palette: palette) {
                hitRow(index: $0, hit: $1)
            }
        }
    }

    private var empty: String {
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return " " }
        if model.isSearching { return L10n.s("正在搜索…", "Searching…") }
        return model.hasSearched && model.errorMessage == nil ? L10n.s("没有匹配项", "No Matches") : " "
    }

    private var tools: some View {
        HStack(spacing: 4) {
            optionToggleButton(
                label: ".*", isActive: model.isRegex, help: L10n.s("正则表达式", "Regular expression"),
                action: { model.toggleRegex() }
            )
            optionToggleButton(
                label: "Aa", isActive: model.caseSensitive, help: L10n.s("区分大小写", "Case sensitive"),
                action: { model.toggleCaseSensitive() }
            )
            optionToggleButton(
                label: L10n.s("历史", "Closed"), isActive: model.includeClosed, help: L10n.s("包含已关闭会话", "Include closed sessions"),
                action: { model.toggleIncludeClosed() }
            )
            ListHostMenu(hosts: model.availableHosts, selected: model.selectedHostID, palette: palette) { model.setHost($0) }
                .padding(.leading, 4)
        }
    }

    private func hitRow(index: Int, hit: AxonSearchHit) -> some View {
        let kindColor = badgeColor(for: hit.kind)
        let location = hit.location

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Text(hit.kind.badgeTitle)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(kindColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(kindColor.opacity(palette.isDark ? 0.18 : 0.12))
                    )
                    .fixedSize()

                Text(hit.primaryTitle)
                    .font(.system(size: 12.2, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)

                if !location.isEmpty {
                    Text(location)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 6)

                if !hit.active {
                    Text(L10n.s("已关闭", "Closed"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(palette.bgElevated.swiftUIColor)
                        )
                        .fixedSize()
                }

                if hit.kind == .screen && hit.lineNumber > 0 {
                    Text(String("L\(hit.lineNumber)"))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .fixedSize()
                } else if let ts = OverlayTimestamp.short(hit.timestamp) {
                    Text(ts)
                        .font(.system(size: 9.8, design: .monospaced))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .fixedSize()
                }
            }

            Text(highlightedSnippet(hit))
                .font(hit.kind == .timeline ? .system(size: 11.5) : .system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, 2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .listRow(palette: palette) { index == model.selection.row }
        .onTapGesture {
            model.selectedIndex = index
            onAction(.overlayConfirm)
        }
    }

    private func optionToggleButton(
        label: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(
                    isActive
                        ? palette.borderFocusSidebar.swiftUIColor
                        : palette.textSecondary.swiftUIColor
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            isActive
                                ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.14)
                                : palette.bgElevated.swiftUIColor.opacity(0.65)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isActive
                                ? palette.borderFocusSidebar.swiftUIColor.opacity(0.55)
                                : palette.borderSubtle.swiftUIColor.opacity(0.45),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func badgeColor(for kind: AxonSearchHitKind) -> Color {
        switch kind {
        case .screen: palette.stateRunning.swiftUIColor
        case .timeline: palette.borderFocusSidebar.swiftUIColor
        case .meta: palette.stateWaiting.swiftUIColor
        }
    }

    /// The match has to be in the part of the line that fits.
    private func highlightedSnippet(_ hit: AxonSearchHit) -> AttributedString {
        let isMonospaced = hit.kind != .timeline
        return hit.snippetParts.startingNearMatch().highlighted(
            palette,
            text: palette.textSecondary,
            matchFont: .system(size: isMonospaced ? 11 : 11.5, weight: .bold, design: isMonospaced ? .monospaced : .default)
        )
    }
}

extension AxonSearchHit {
    /// Where it is, without what the title says already.
    var location: String {
        [hostId, workspaceSession, windowName == primaryTitle ? "" : windowName]
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
    }
}

extension AxonSnippetParts {
    /// With a few characters before the match only.
    func startingNearMatch(keeping count: Int = 20) -> AxonSnippetParts {
        let lead = prefix.drop(while: \.isWhitespace)
        guard !match.isEmpty, lead.count > count + 4 else {
            return AxonSnippetParts(prefix: String(lead), match: match, suffix: suffix)
        }
        return AxonSnippetParts(prefix: "…" + lead.suffix(count), match: match, suffix: suffix)
    }
}
