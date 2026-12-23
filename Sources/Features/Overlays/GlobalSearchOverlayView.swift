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
    public private(set) var hits: [AxonSearchHit] = []
    public private(set) var hostStatuses: [AxonSearchHostStatus] = []
    public private(set) var truncated: Bool = false
    public var errorMessage: String? = nil
    public var noticeMessage: String? = nil
    public var selectedIndex: Int = 0
    public var focusTrigger: Int = 0
    public let isAxonAvailable: Bool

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
        searchExecutor: (@Sendable (AxonSearchQuery) async throws -> AxonSearchResponse)? = nil
    ) {
        self.availableHosts = availableHosts
        self.isAxonAvailable = isAxonAvailable
        self.debounceNanoseconds = debounceNanoseconds
        self.searchExecutor = searchExecutor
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
        guard newScope != scope else { return }
        scope = newScope
        noticeMessage = nil
        scheduleSearch(immediate: true)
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
        guard !hits.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % hits.count
        noticeMessage = nil
    }

    public func moveUp() {
        guard !hits.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + hits.count) % hits.count
        noticeMessage = nil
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
    }

    private func scheduleSearch(immediate: Bool) {
        searchGeneration &+= 1
        let gen = searchGeneration
        searchTask?.cancel()
        searchTask = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            hasSearched = false
            hits = []
            hostStatuses = []
            truncated = false
            errorMessage = nil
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
            isSearching = false
            errorMessage = L10n.s("搜索词不能超过 256 个字符", "Query must be 256 characters or fewer")
            return
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            isSearching = false
            errorMessage = L10n.s("搜索词不能包含控制字符", "Query cannot contain control characters")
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
                self.selectedIndex = 0
                self.mergeHostOptions(from: response.hosts)
            } catch {
                guard !Task.isCancelled, self.searchGeneration == gen else { return }
                self.isSearching = false
                self.hasSearched = true
                self.errorMessage = AxonControlClient.extractServerErrorMessage(from: error)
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
    public let onSelectHit: (AxonSearchHit) -> Void
    public let onDismiss: () -> Void

    public init(
        model: GlobalSearchModel,
        palette: NekoxThemePalette,
        onSelectHit: @escaping (AxonSearchHit) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onSelectHit = onSelectHit
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(spacing: 0) {
                    inputBar
                    filterBar
                    statusBanners
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    resultsList
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footerBar
                }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 24)
            .padding(.top, 44)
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
            banner(
                icon: "exclamationmark.triangle.fill",
                color: palette.stateWaiting.swiftUIColor,
                text: L10n.s("未连接 Axon 后台服务，无法执行跨节点全局搜索", "Axon daemon is not connected; cluster search is unavailable")
            )
        } else if let error = model.errorMessage, !error.isEmpty {
            banner(
                icon: "xmark.octagon.fill",
                color: Color.red,
                text: error
            )
        } else if let notice = model.noticeMessage, !notice.isEmpty {
            banner(
                icon: "info.circle.fill",
                color: palette.borderFocusSidebar.swiftUIColor,
                text: notice
            )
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

    private func banner(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(color.opacity(palette.isDark ? 0.14 : 0.09))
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
            .frame(maxHeight: 400)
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
        let isSelected = index == model.selectedIndex
        let kindColor = badgeColor(for: hit.kind)
        let location = [hit.hostId, hit.workspaceSession, hit.windowName]
            .filter { !$0.isEmpty }
            .joined(separator: " / ")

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
                    Text("L\(hit.lineNumber)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .fixedSize()
                } else if let ts = Self.shortTimestamp(hit.timestamp) {
                    Text(ts)
                        .font(.system(size: 9.8, design: .monospaced))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .fixedSize()
                }
            }

            if hit.kind == .screen {
                VStack(alignment: .leading, spacing: 1.5) {
                    ForEach(Array(hit.before.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.82))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Text(highlightedSnippet(hit, monospaced: true))
                        .font(.system(size: 11.2, design: .monospaced))
                        .lineLimit(2)
                        .truncationMode(.tail)

                    ForEach(Array(hit.after.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.82))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.72))
                )
            } else {
                Text(highlightedSnippet(hit, monospaced: hit.kind == .meta))
                    .font(hit.kind == .meta ? .system(size: 11, design: .monospaced) : .system(size: 11.5))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .padding(.leading, 2)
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

    private func highlightedSnippet(_ hit: AxonSearchHit, monospaced: Bool) -> AttributedString {
        let parts = AxonSearchHighlighter.splitUTF8ByteRange(
            in: hit.snippet,
            matchStart: hit.matchStart,
            matchEnd: hit.matchEnd
        )
        var out = AttributedString()
        if !parts.prefix.isEmpty {
            var p = AttributedString(parts.prefix)
            p.foregroundColor = palette.textSecondary.swiftUIColor
            out.append(p)
        }
        if !parts.match.isEmpty {
            var m = AttributedString(parts.match)
            m.foregroundColor = palette.textPrimary.swiftUIColor
            m.backgroundColor = palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.36 : 0.24)
            m.font = monospaced
                ? .system(size: 11.2, weight: .bold, design: .monospaced)
                : .system(size: 11.5, weight: .bold)
            out.append(m)
        }
        if !parts.suffix.isEmpty {
            var s = AttributedString(parts.suffix)
            s.foregroundColor = palette.textSecondary.swiftUIColor
            out.append(s)
        }
        if out.characters.isEmpty && !hit.snippet.isEmpty {
            var fallback = AttributedString(hit.snippet)
            fallback.foregroundColor = palette.textSecondary.swiftUIColor
            out.append(fallback)
        }
        return out
    }

    private static func shortTimestamp(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let date else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt.string(from: date)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                OverlayKeycap("↑/↓", palette: palette)
                Text(L10n.s("选择", "Select"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("↵", palette: palette)
                Text(L10n.s("跳转 Pane", "Jump to Pane"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            Spacer(minLength: 8)
            if model.hasSearched {
                Text(L10n.s("\(model.hits.count) 条匹配", "\(model.hits.count) hits"))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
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
