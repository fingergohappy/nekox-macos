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
    /// The hits are those of another search than the user has asked for by now.
    private(set) var isStale = false
    /// What the arrow keys did meanwhile. It counts in the new list.
    @ObservationIgnored
    private var steps = 0
    public internal(set) var hits: [AxonSearchHit] = []
    public private(set) var hostStatuses: [AxonSearchHostStatus] = []
    public private(set) var truncated: Bool = false
    public var errorMessage: String? = nil
    public var noticeMessage: String? = nil
    public var selectedIndex: Int = 0 {
        didSet { preview.select(selectedHit()) }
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
        let all = AxonSearchScope.allCases
        guard let index = all.firstIndex(of: scope) else { return }
        setScope(all[((index + offset) % all.count + all.count) % all.count], immediate: false)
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
        noticeMessage = nil
        if isStale {
            steps += offset
        } else if !hits.isEmpty {
            // With none selected they begin at either end.
            selectedIndex = (max(selectedIndex, offset < 0 ? 0 : -1) + offset + hits.count) % hits.count
        }
    }

    /// For what a key does with it. While the list is an old one the key does nothing, and says so: the search can take seconds, and
    /// nobody has seen yet what it will bring.
    func hitForKey() -> AxonSearchHit? {
        guard isStale else { return selectedHit() }
        if isSearching { noticeMessage = L10n.s("还在搜索，结果到了再按", "Still searching. Press it again when the results are in.") }
        return nil
    }

    public func selectedHit() -> AxonSearchHit? {
        guard selectedIndex >= 0, selectedIndex < hits.count else { return nil }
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
        isStale = false
        selectedIndex = -1
    }

    private func scheduleSearch(immediate: Bool) {
        searchGeneration &+= 1
        let gen = searchGeneration
        searchTask?.cancel()
        searchTask = nil
        isStale = true
        steps = 0

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            hasSearched = false
            hits = []
            hostStatuses = []
            truncated = false
            errorMessage = nil
            isStale = false
            selectedIndex = 0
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
                self.hits = response.hits
                self.hostStatuses = response.hosts
                self.truncated = response.truncated
                self.hasSearched = true
                self.isSearching = false
                self.errorMessage = nil
                self.noticeMessage = nil
                self.isStale = false
                self.preview.reset()
                let count = max(1, response.hits.count)
                self.selectedIndex = (self.steps % count + count) % count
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

public struct GlobalSearchOverlayView: View {
    @Bindable public var model: GlobalSearchModel
    public let palette: NekoxThemePalette
    private let copyKey: String?
    public let onSelectHit: (AxonSearchHit) -> Void
    public let onDismiss: () -> Void

    public init(
        model: GlobalSearchModel,
        palette: NekoxThemePalette,
        copyKey: String? = "⌘Y",
        onSelectHit: @escaping (AxonSearchHit) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.copyKey = copyKey
        self.onSelectHit = onSelectHit
        self.onDismiss = onDismiss
    }

    private static let margin: CGFloat = 24
    private static let maxWidth: CGFloat = 1080
    /// Below this neither column has room for a useful line.
    private static let minWidthForPreview: CGFloat = 760

    public var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width - 2 * Self.margin, Self.maxWidth)
            let isWide = width >= Self.minWidthForPreview
            OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
                OverlayGlassCard(palette: palette) {
                    VStack(spacing: 0) {
                        inputBar
                        filterBar
                        statusBanners
                        Divider().overlay(palette.borderSubtle.swiftUIColor)
                        columns(listWidth: isWide && !model.hits.isEmpty ? (width * 0.4).rounded() : nil)
                            .frame(maxHeight: isWide ? 520 : 400)
                        Divider().overlay(palette.borderSubtle.swiftUIColor)
                        footerBar(hasPreview: isWide)
                    }
                }
                .frame(maxWidth: isWide ? Self.maxWidth : 680)
                .padding(.horizontal, Self.margin)
                .padding(.top, 44)
                .padding(.bottom, Self.margin)
            }
            .onChange(of: isWide, initial: true) { model.preview.setVisible(isWide) }
        }
    }

    private func columns(listWidth: CGFloat?) -> some View {
        HStack(spacing: 0) {
            resultsList
                .frame(width: listWidth)
            if listWidth != nil {
                Divider().overlay(palette.borderSubtle.swiftUIColor)
                SearchPreviewPane(model: model.preview, palette: palette)
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 9) {
            Group {
                if model.isSearching {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                }
            }
            .frame(width: 18, height: 18)

            OverlayTextField(
                text: Binding(
                    get: { model.query },
                    set: { model.updateQuery($0) }
                ),
                placeholder: L10n.s("跨节点搜索屏幕 / 对话 / 元数据…", "Search screens / chats / metadata across nodes…"),
                palette: palette,
                font: .systemFont(ofSize: 14.5, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateQuery($0) }
            )
            .frame(height: 22)

            HStack(spacing: 4) {
                optionToggleButton(
                    label: ".*",
                    isActive: model.isRegex,
                    help: L10n.s("正则表达式", "Regular expression"),
                    action: { model.toggleRegex() }
                )
                optionToggleButton(
                    label: "Aa",
                    isActive: model.caseSensitive,
                    help: L10n.s("区分大小写", "Case sensitive"),
                    action: { model.toggleCaseSensitive() }
                )
                optionToggleButton(
                    label: L10n.s("历史", "Closed"),
                    isActive: model.includeClosed,
                    help: L10n.s("包含已关闭会话", "Include closed sessions"),
                    action: { model.toggleIncludeClosed() }
                )
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(AxonSearchScope.allCases) { scope in
                    let isSelected = (model.scope == scope)
                    Button {
                        model.setScope(scope)
                    } label: {
                        Text(scope.localizedTitle)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(
                                isSelected
                                    ? palette.borderFocusSidebar.swiftUIColor
                                    : palette.textSecondary.swiftUIColor
                            )
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12)
                                            : Color.clear
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.72))
            )
            OverlayKeycap("Tab", palette: palette)

            Spacer(minLength: 8)

            Menu {
                Button {
                    model.setHost(nil)
                } label: {
                    HStack {
                        Text(L10n.s("全部节点", "All Nodes"))
                        if model.selectedHostID == nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                if !model.availableHosts.isEmpty {
                    Divider()
                    ForEach(model.availableHosts) { host in
                        Button {
                            model.setHost(host.id)
                        } label: {
                            HStack {
                                Text(host.online ? host.label : "\(host.label) (\(L10n.s("离线", "offline")))")
                                if model.selectedHostID == host.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(selectedHostDotColor)
                        .frame(width: 6, height: 6)
                    Text(selectedHostTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.65 : 0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.borderSubtle.swiftUIColor.opacity(0.6), lineWidth: 0.75)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 9)
    }

    private var selectedHostTitle: String {
        guard let selected = model.selectedHostID else {
            return L10n.s("全部节点", "All Nodes")
        }
        return model.availableHosts.first(where: { $0.id == selected })?.label ?? selected
    }

    private var selectedHostDotColor: Color {
        guard let selected = model.selectedHostID else {
            return palette.borderFocusSidebar.swiftUIColor
        }
        let online = model.availableHosts.first(where: { $0.id == selected })?.online ?? false
        return online ? palette.stateRunning.swiftUIColor : palette.stateWaiting.swiftUIColor
    }

    @ViewBuilder
    private var statusBanners: some View {
        let offlineHosts = model.hostStatuses.filter { !$0.online }
        if !model.isAxonAvailable {
            OverlayBanner(
                L10n.s("未连接 Axon 后台服务，无法执行跨节点全局搜索", "Axon daemon is not connected; cluster search is unavailable"),
                icon: "exclamationmark.triangle.fill", tint: palette.stateWaiting, palette: palette
            )
        } else if let error = model.errorMessage, !error.isEmpty {
            OverlayBanner(error, icon: "xmark.octagon.fill", tint: palette.stateDanger, palette: palette)
        } else if let notice = model.noticeMessage, !notice.isEmpty {
            OverlayBanner(notice, palette: palette)
        }

        if !offlineHosts.isEmpty || model.truncated {
            HStack(spacing: 10) {
                if !offlineHosts.isEmpty {
                    let names = offlineHosts.map(\.hostId).joined(separator: ", ")
                    HStack(spacing: 4) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.s("离线节点：\(names)", "Offline: \(names)"))
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
                }
                if model.truncated {
                    HStack(spacing: 4) {
                        Image(systemName: "scissors")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.s("结果已截断，请缩小范围或指定节点", "Results truncated — narrow query or filter host"))
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.12 : 0.08))
        }
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emptyState(
                        icon: "text.magnifyingglass",
                        text: L10n.s("输入关键词检索全集群终端屏幕、Agent 对话和元数据", "Type to search terminal screens, agent chats, and metadata across nodes")
                    )
                } else if model.hits.isEmpty && !model.isSearching && model.hasSearched && model.errorMessage == nil {
                    emptyState(
                        icon: "magnifyingglass",
                        text: L10n.s("没有找到匹配结果", "No matching results")
                    )
                } else if model.hits.isEmpty && model.isSearching {
                    emptyState(
                        icon: "ellipsis.circle",
                        text: L10n.s("正在检索全集群…", "Searching cluster…")
                    )
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.hits.enumerated()), id: \.offset) { index, hit in
                            hitRow(index: index, hit: hit)
                                .id(index)
                        }
                    }
                    .padding(10)
                }
            }
            .onChange(of: model.selectedIndex) {
                guard model.selectedIndex >= 0, model.selectedIndex < model.hits.count else { return }
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(model.selectedIndex)
                }
            }
        }
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.75))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 24)
    }

    private func hitRow(index: Int, hit: AxonSearchHit) -> some View {
        let isSelected = index == model.selectedIndex && !model.isStale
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
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? palette.bgSelected.swiftUIColor : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.borderFocusSidebar.swiftUIColor.opacity(0.45)
                        : Color.clear,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            model.selectedIndex = index
            onSelectHit(hit)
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

    private func footerBar(hasPreview: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                OverlayKeycap("↑/↓", palette: palette)
                Text(L10n.s("选择", "Select"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("↵", palette: palette)
                Text(L10n.s("跳转", "Jump"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            OverlayHint("⌘↵", L10n.s("填入 ID", "Insert ID"), palette: palette)
            if let copyKey { OverlayHint(copyKey, L10n.s("复制 ID", "Copy ID"), palette: palette) }
            if hasPreview {
                HStack(spacing: 4) {
                    OverlayKeycap("⌃D/⌃U", palette: palette)
                    Text(L10n.s("翻预览", "Scroll Preview"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
            }
            HStack(spacing: 4) {
                OverlayKeycap("Esc", palette: palette)
                Text(L10n.s("关闭", "Close"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            Spacer(minLength: 8)
            if model.hasSearched {
                Text(L10n.s("\(model.hits.count) 条匹配", "\(model.hits.count) hits"))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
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
