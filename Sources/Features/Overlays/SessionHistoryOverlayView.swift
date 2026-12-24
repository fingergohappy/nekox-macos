import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
public final class SessionHistoryModel {
    public var query: String = ""
    public var selectedProvider: AxonHistoryProvider? = nil
    public var selectedHostID: String? = nil
    public var availableHosts: [GlobalSearchHostOption]
    public var livePaneKeys: Set<String>

    public private(set) var isLoading: Bool = false
    public private(set) var hasLoaded: Bool = false
    public var isResuming: Bool = false
    public private(set) var sessions: [AxonHistorySession] = []
    public private(set) var hostStatuses: [AxonSearchHostStatus] = []
    public private(set) var truncated: Bool = false
    public var errorMessage: String? = nil
    public var noticeMessage: String? = nil
    public var selectedIndex: Int = 0
    public var focusTrigger: Int = 0
    public let isAxonAvailable: Bool

    @ObservationIgnored
    private let historyLoader: (@Sendable (AxonHistorySessionsQuery) async throws -> AxonHistorySessionsResponse)?
    @ObservationIgnored
    private let debounceNanoseconds: UInt64
    @ObservationIgnored
    private var loadTask: Task<Void, Never>?
    @ObservationIgnored
    private var requestGeneration: UInt64 = 0

    public init(
        availableHosts: [GlobalSearchHostOption] = [],
        livePaneKeys: Set<String> = [],
        isAxonAvailable: Bool = true,
        debounceNanoseconds: UInt64 = 240_000_000,
        historyLoader: (@Sendable (AxonHistorySessionsQuery) async throws -> AxonHistorySessionsResponse)? = nil
    ) {
        self.availableHosts = availableHosts
        self.livePaneKeys = livePaneKeys
        self.isAxonAvailable = isAxonAvailable
        self.debounceNanoseconds = debounceNanoseconds
        self.historyLoader = historyLoader
    }

    public func loadInitial() {
        scheduleLoad(immediate: true)
    }

    public func refreshNow() {
        noticeMessage = nil
        scheduleLoad(immediate: true)
    }

    public func updateTopology(hosts: [GlobalSearchHostOption], livePaneKeys: Set<String>) {
        self.availableHosts = hosts
        self.livePaneKeys = livePaneKeys
    }

    public func updateQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        noticeMessage = nil
        errorMessage = nil
        let isCleared = newQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        scheduleLoad(immediate: isCleared)
    }

    public func setProvider(_ provider: AxonHistoryProvider?) {
        guard provider != selectedProvider else { return }
        selectedProvider = provider
        noticeMessage = nil
        scheduleLoad(immediate: true)
    }

    public func setHost(_ hostID: String?) {
        let normalized = (hostID?.isEmpty == true) ? nil : hostID
        guard normalized != selectedHostID else { return }
        selectedHostID = normalized
        noticeMessage = nil
        scheduleLoad(immediate: true)
    }

    public func moveDown() {
        guard !sessions.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % sessions.count
        noticeMessage = nil
    }

    public func moveUp() {
        guard !sessions.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + sessions.count) % sessions.count
        noticeMessage = nil
    }

    public func select(index: Int) {
        guard index >= 0, index < sessions.count else { return }
        selectedIndex = index
        noticeMessage = nil
    }

    public func selectedSession() -> AxonHistorySession? {
        guard selectedIndex >= 0, selectedIndex < sessions.count else { return nil }
        return sessions[selectedIndex]
    }

    public func isLive(_ session: AxonHistorySession) -> Bool {
        guard let key = session.activePaneKey, !key.isEmpty else { return false }
        return livePaneKeys.contains(key)
    }

    public func cancel() {
        requestGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    private func scheduleLoad(immediate: Bool) {
        requestGeneration &+= 1
        let gen = requestGeneration
        loadTask?.cancel()
        loadTask = nil

        guard isAxonAvailable, let loader = historyLoader else {
            isLoading = false
            hasLoaded = false
            sessions = []
            hostStatuses = []
            truncated = false
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 256 {
            isLoading = false
            errorMessage = L10n.s("搜索词不能超过 256 个字符", "Query must be 256 characters or fewer")
            return
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            isLoading = false
            errorMessage = L10n.s("搜索词不能包含控制字符", "Query cannot contain control characters")
            return
        }

        let request = AxonHistorySessionsQuery(
            q: trimmed,
            provider: selectedProvider,
            host: selectedHostID,
            limit: 30,
            tail: 4
        )
        let delay = immediate ? 0 : debounceNanoseconds

        isLoading = true
        errorMessage = nil

        loadTask = Task { @MainActor [weak self] in
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self, self.requestGeneration == gen else { return }

            do {
                let response = try await loader(request)
                guard !Task.isCancelled, self.requestGeneration == gen else { return }
                self.sessions = response.sessions
                self.hostStatuses = response.hosts
                self.truncated = response.truncated
                self.hasLoaded = true
                self.isLoading = false
                self.errorMessage = nil
                self.selectedIndex = 0
                self.mergeHostOptions(from: response.hosts)
            } catch {
                guard !Task.isCancelled, self.requestGeneration == gen else { return }
                self.isLoading = false
                self.hasLoaded = true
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

public struct SessionHistoryOverlayView: View {
    @Bindable public var model: SessionHistoryModel
    public let palette: NekoxThemePalette
    public let onResume: (AxonHistorySession) -> Void
    public let onJumpActive: (AxonHistorySession) -> Void
    public let onDismiss: () -> Void

    public init(
        model: SessionHistoryModel,
        palette: NekoxThemePalette,
        onResume: @escaping (AxonHistorySession) -> Void,
        onJumpActive: @escaping (AxonHistorySession) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onResume = onResume
        self.onJumpActive = onJumpActive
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
                    HStack(spacing: 0) {
                        sessionList
                            .frame(width: 356)
                        Divider().overlay(palette.borderSubtle.swiftUIColor)
                        detailPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: 416)
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footerBar
                }
            }
            .frame(maxWidth: 840)
            .padding(.horizontal, 24)
            .padding(.top, 38)
        }
    }

    private var inputBar: some View {
        HStack(spacing: 9) {
            Group {
                if model.isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "clock.arrow.circlepath")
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
                placeholder: L10n.s("搜索历史 Agent 对话（留空浏览最新记录）…", "Search historical agent sessions (empty to browse latest)…"),
                palette: palette,
                font: .systemFont(ofSize: 14.5, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateQuery($0) }
            )
            .frame(height: 22)

            if !model.query.isEmpty {
                Button {
                    model.updateQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                providerPill(title: L10n.s("全部", "All"), provider: nil)
                ForEach(AxonHistoryProvider.filterCases) { provider in
                    providerPill(title: provider.displayName, provider: provider)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.72))
            )

            Spacer(minLength: 8)

            Button {
                model.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 24, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.60 : 0.80))
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.s("重新扫描历史会话", "Rescan session history"))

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

    private func providerPill(title: String, provider: AxonHistoryProvider?) -> some View {
        let isSelected = (model.selectedProvider == provider)
        return Button {
            model.setProvider(provider)
        } label: {
            Text(title)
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
                text: L10n.s("未连接 Axon 后台服务，无法查询跨节点历史会话", "Axon daemon is not connected; session history is unavailable")
            )
        } else if let error = model.errorMessage, !error.isEmpty {
            banner(icon: "xmark.octagon.fill", color: .red, text: error)
        } else if let notice = model.noticeMessage, !notice.isEmpty {
            banner(icon: "info.circle.fill", color: palette.borderFocusSidebar.swiftUIColor, text: notice)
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
                        Text(L10n.s("已截断最新部分结果，可按关键词或节点筛选", "Results truncated — filter by keyword or host"))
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

    private var sessionList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.sessions.isEmpty && model.isLoading {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.s("正在扫描各节点历史对话…", "Scanning session logs across nodes…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if model.sessions.isEmpty && model.hasLoaded && model.errorMessage == nil {
                    VStack(spacing: 7) {
                        Image(systemName: "tray")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.75))
                        Text(L10n.s("没有匹配的历史会话", "No matching history sessions"))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.sessions.enumerated()), id: \.offset) { index, session in
                            sessionRow(index: index, session: session)
                                .id(index)
                        }
                    }
                    .padding(9)
                }
            }
            .onChange(of: model.selectedIndex) {
                guard model.selectedIndex >= 0, model.selectedIndex < model.sessions.count else { return }
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(model.selectedIndex)
                }
            }
        }
    }

    private func sessionRow(index: Int, session: AxonHistorySession) -> some View {
        let isSelected = index == model.selectedIndex
        let live = model.isLive(session)
        let dirBase = DiscoveryEngine.dirBasename(session.cwd)
        let metaText = [session.hostId, dirBase].filter { !$0.isEmpty }.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 6) {
                providerBadge(session.provider)

                Text(session.displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if live {
                    Text(L10n.s("在线", "Live"))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.stateRunning.swiftUIColor)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(palette.stateRunning.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.12))
                        )
                        .fixedSize()
                }
            }

            HStack(spacing: 6) {
                Text(metaText)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let ts = Self.shortTimestamp(session.updatedAt) {
                    Text(ts)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .fixedSize()
                }
            }

            if !session.matchSnippet.isEmpty {
                Text(highlightedSnippet(session))
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 9)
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
        .onTapGesture(count: 2) {
            model.select(index: index)
            onResume(session)
        }
        .onTapGesture {
            model.select(index: index)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let session = model.selectedSession() {
            let live = model.isLive(session)
            let isCmdValid = AxonHistoryResumeValidator.isValidResumeCommand(for: session)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        providerBadge(session.provider)
                        Text(session.hostId)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                        Spacer()
                        if let ts = Self.shortTimestamp(session.updatedAt) {
                            Text(ts)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.textMuted.swiftUIColor)
                        }
                    }

                    Text(session.displayTitle)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(2)

                    Text(session.cwd.isEmpty ? "~" : session.cwd)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.head)

                    HStack(spacing: 6) {
                        Text(session.resumeCommand)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(isCmdValid ? palette.textMuted.swiftUIColor : .red)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.78))
                            )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().overlay(palette.borderSubtle.swiftUIColor.opacity(0.6))

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !session.matchSnippet.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.s("匹配片段", "Match"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                                Text(highlightedSnippet(session))
                                    .font(.system(size: 11.2))
                                    .lineLimit(3)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.12 : 0.08))
                            )
                        }

                        if session.lastMessages.isEmpty {
                            Text(L10n.s("暂无可预览的对话消息", "No message preview available"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textMuted.swiftUIColor)
                                .padding(.vertical, 12)
                        } else {
                            ForEach(Array(session.lastMessages.enumerated()), id: \.offset) { _, msg in
                                messageBubble(msg)
                            }
                        }
                    }
                    .padding(12)
                }

                Divider().overlay(palette.borderSubtle.swiftUIColor.opacity(0.6))

                HStack(spacing: 8) {
                    if live {
                        Button {
                            onJumpActive(session)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(palette.stateRunning.swiftUIColor)
                                    .frame(width: 6, height: 6)
                                Text(L10n.s("在线 · 跳转", "Jump to Live"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                OverlayKeycap("⌘↵", palette: palette)
                            }
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(palette.bgElevated.swiftUIColor)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(palette.stateRunning.swiftUIColor.opacity(0.45), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Button {
                        onResume(session)
                    } label: {
                        HStack(spacing: 6) {
                            if model.isResuming {
                                ProgressView().controlSize(.mini)
                            }
                            Text(L10n.s("继续对话", "Resume in New Window"))
                                .font(.system(size: 11.5, weight: .semibold))
                            OverlayKeycap("↵", palette: palette, tint: .white)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isCmdValid ? palette.borderFocusSidebar.swiftUIColor : palette.textMuted.swiftUIColor)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isResuming || !isCmdValid)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.6))
                Text(L10n.s("选择一条历史会话预览最后几轮对话", "Select a session to preview recent messages"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func messageBubble(_ msg: AxonHistoryMessage) -> some View {
        let isUser = msg.role.lowercased() == "user"
        let roleColor = isUser ? palette.borderFocusSidebar.swiftUIColor : palette.stateRunning.swiftUIColor
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(isUser ? L10n.s("你", "User") : L10n.s("助手", "Assistant"))
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(roleColor)
                Spacer()
                if let ts = Self.shortTimestamp(msg.timestamp) {
                    Text(ts)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
            }
            Text(msg.text)
                .font(.system(size: 11.2))
                .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.92))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isUser
                        ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.10 : 0.06)
                        : palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.72)
                )
        )
    }

    private func providerBadge(_ provider: AxonHistoryProvider) -> some View {
        let color = providerColor(provider)
        return Text(provider.displayName)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(palette.isDark ? 0.18 : 0.12))
            )
            .fixedSize()
    }

    private func providerColor(_ provider: AxonHistoryProvider) -> Color {
        switch provider {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: palette.stateRunning.swiftUIColor
        case .agy: palette.borderFocusSidebar.swiftUIColor
        case .pi: Color(red: 0.62, green: 0.45, blue: 0.88)
        case .opencode: palette.stateWaiting.swiftUIColor
        }
    }

    private func highlightedSnippet(_ session: AxonHistorySession) -> AttributedString {
        let parts = AxonSearchHighlighter.splitUTF8ByteRange(
            in: session.matchSnippet,
            matchStart: session.matchStart,
            matchEnd: session.matchEnd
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
            m.font = .system(size: 10.8, weight: .bold)
            out.append(m)
        }
        if !parts.suffix.isEmpty {
            var s = AttributedString(parts.suffix)
            s.foregroundColor = palette.textSecondary.swiftUIColor
            out.append(s)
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
                Text(L10n.s("新窗口续聊", "Resume"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 4) {
                OverlayKeycap("⌘↵", palette: palette)
                Text(L10n.s("跳转在线", "Jump Live"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            Spacer(minLength: 8)
            if model.hasLoaded {
                Text(L10n.s("\(model.sessions.count) 条会话", "\(model.sessions.count) sessions"))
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
