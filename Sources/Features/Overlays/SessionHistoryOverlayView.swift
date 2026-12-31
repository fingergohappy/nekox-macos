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
    private(set) var selection = ListSelection()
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

    /// Nil: all of them.
    static let providers = [nil] + AxonHistoryProvider.filterCases.map(Optional.some)

    public func setProvider(_ provider: AxonHistoryProvider?) { setProvider(provider, immediate: true) }

    /// Waits a little before it reads, as the key is often pressed a few times in a row.
    func moveProvider(by offset: Int) { setProvider(Self.providers.next(after: selectedProvider, by: offset), immediate: false) }

    private func setProvider(_ provider: AxonHistoryProvider?, immediate: Bool) {
        guard provider != selectedProvider else { return }
        selectedProvider = provider
        noticeMessage = nil
        scheduleLoad(immediate: immediate)
    }

    public func setHost(_ hostID: String?) {
        let normalized = (hostID?.isEmpty == true) ? nil : hostID
        guard normalized != selectedHostID else { return }
        selectedHostID = normalized
        noticeMessage = nil
        scheduleLoad(immediate: true)
    }

    public func moveDown() { move(by: 1) }

    public func moveUp() { move(by: -1) }

    private func move(by offset: Int) {
        // Set only when it changes: all of the window follows it.
        if noticeMessage != nil { noticeMessage = nil }
        selection.move(by: offset, in: sessions.count)
    }

    public func select(index: Int) {
        guard index >= 0, index < sessions.count else { return }
        selection.select(index)
        if noticeMessage != nil { noticeMessage = nil }
    }

    /// Stays beside the list while the user waits for another one.
    public func selectedSession() -> AxonHistorySession? {
        guard selection.gone == nil, sessions.indices.contains(selection.index) else { return nil }
        return sessions[selection.index]
    }

    /// For what a key does with it. Not one of the old list while the user waits for another one.
    func sessionForKey() -> AxonHistorySession? {
        guard selection.isStale else {
            if selection.gone != nil { noticeMessage = ListSelection.goneNotice }
            return selectedSession()
        }
        if isLoading { noticeMessage = L10n.s("还在读取，列表到了再按", "Still loading. Press it again when the list is in.") }
        return nil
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

    /// The sessions from before are still there. The user can go on with them, but has to select one first.
    private func fail(_ message: String) {
        isLoading = false
        errorMessage = message
        noticeMessage = nil
        selection.fail()
    }

    private func scheduleLoad(immediate: Bool) {
        requestGeneration &+= 1
        let gen = requestGeneration
        loadTask?.cancel()
        loadTask = nil
        selection.wait()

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
            fail(L10n.s("搜索词不能超过 256 个字符", "Query must be 256 characters or fewer"))
            return
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            fail(L10n.s("搜索词不能包含控制字符", "Query cannot contain control characters"))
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
                let old = self.sessions.map(\.id)
                self.sessions = response.sessions
                self.hostStatuses = response.hosts
                self.truncated = response.truncated
                self.hasLoaded = true
                self.isLoading = false
                self.errorMessage = nil
                self.noticeMessage = nil
                self.selection.take(response.sessions.map(\.id), after: old)
                self.mergeHostOptions(from: response.hosts)
            } catch {
                guard !Task.isCancelled, self.requestGeneration == gen else { return }
                self.hasLoaded = true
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

struct SessionHistoryOverlayView: View {
    let model: SessionHistoryModel
    let palette: NekoxThemePalette
    let onAction: (FocusAction) -> Void

    var body: some View {
        ListWindow(
            palette: palette,
            field: ListField(
                icon: "clock.arrow.circlepath",
                isBusy: { model.isLoading },
                text: Binding { model.query } set: { model.updateQuery($0) },
                placeholder: L10n.s("搜索历史会话", "Search Session History"),
                focusTrigger: { model.focusTrigger },
                hasClear: true,
                palette: palette
            ),
            choice: ListChoice(
                titles: SessionHistoryModel.providers.map { $0?.displayName ?? L10n.s("全部", "All") },
                selected: { SessionHistoryModel.providers.firstIndex(of: model.selectedProvider) ?? 0 }
            ) { model.setProvider(SessionHistoryModel.providers[$0]) },
            tools: AnyView(tools),
            notes: AnyView(ListNotes(
                isAxonAvailable: model.isAxonAvailable, error: model.errorMessage, notice: model.noticeMessage,
                offline: model.hostStatuses.filter { !$0.online }.map(\.hostId),
                truncated: model.truncated ? L10n.s("只显示最新的一部分", "Only the latest are shown") : nil,
                palette: palette
            )),
            side: (616, { !model.sessions.isEmpty }, AnyView(SessionDetail(model: model, palette: palette, onAction: onAction))),
            hints: { _ in [
                .init("↵", L10n.s("继续对话", "Resume"), action: { onAction(.overlayConfirm) }),
                .init("⌘↵", L10n.s("跳到窗口", "Go to Window"), action: { onAction(.overlayAlternative) }),
            ] },
            count: { model.sessions.count },
            onAction: onAction
        ) { place in
            ListRows(
                elements: model.sessions, selected: { model.selection.row }, height: place.list,
                empty: model.isLoading ? L10n.s("正在读取…", "Loading…")
                    : model.hasLoaded && model.errorMessage == nil ? L10n.s("没有历史会话", "No Sessions") : " ",
                palette: palette
            ) { sessionRow(index: $0, session: $1) }
        }
    }

    private var tools: some View {
        HStack(spacing: 8) {
            Button { model.refreshNow() } label: {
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
            ListHostMenu(hosts: model.availableHosts, selected: model.selectedHostID, palette: palette) { model.setHost($0) }
        }
    }

    private func sessionRow(index: Int, session: AxonHistorySession) -> some View {
        let live = model.isLive(session)
        let dirBase = DiscoveryEngine.dirBasename(session.cwd)
        let metaText = [session.hostId, dirBase].filter { !$0.isEmpty }.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 6) {
                palette.historyBadge(session.provider)

                Text(session.displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if live {
                    OverlayBadge(L10n.s("在线", "Live"), palette: palette, tint: palette.stateRunning)
                }
            }

            HStack(spacing: 6) {
                Text(metaText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let ts = OverlayTimestamp.short(session.updatedAt) {
                    Text(ts)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .fixedSize()
                }
            }

            if !session.matchSnippet.isEmpty {
                Text(palette.historySnippet(session))
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .listRow(palette: palette) { index == model.selection.row }
        .onTapGesture(count: 2) {
            model.select(index: index)
            onAction(.overlayConfirm)
        }
        .onTapGesture {
            model.select(index: index)
        }
    }
}

/// What is beside the list. A view of its own, so that only this is made again when another session is selected.
private struct SessionDetail: View {
    let model: SessionHistoryModel
    let palette: NekoxThemePalette
    let onAction: (FocusAction) -> Void

    var body: some View {
        if let session = model.selectedSession() {
            let live = model.isLive(session)
            let isCmdValid = AxonHistoryResumeValidator.isValidResumeCommand(for: session)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        palette.historyBadge(session.provider)
                        Text(session.hostId)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                        Spacer()
                        if let ts = OverlayTimestamp.short(session.updatedAt) {
                            Text(ts)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                        }
                    }

                    Text(session.displayTitle)
                        .font(.system(size: 14, weight: .semibold))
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
                            .foregroundStyle((isCmdValid ? palette.textSecondary : palette.readable(palette.stateDanger)).swiftUIColor)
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

                OverlayDivider(palette: palette)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !session.matchSnippet.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.s("匹配片段", "Match"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                                Text(palette.historySnippet(session))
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
                            OverlayEmptyText(L10n.s("没有对话内容", "No Messages"), palette: palette)
                        } else {
                            ForEach(Array(session.lastMessages.enumerated()), id: \.offset) { _, msg in
                                messageBubble(msg)
                            }
                        }
                    }
                    .padding(12)
                }

                OverlayDivider(palette: palette)

                HStack(spacing: 8) {
                    if live {
                        OverlayButton(title: L10n.s("跳到窗口", "Go to Window"), key: "⌘↵", palette: palette) { act(.overlayAlternative) }
                    }
                    Spacer(minLength: 0)
                    OverlayButton(title: L10n.s("继续对话", "Resume"), key: "↵", isPrimary: true, isBusy: model.isResuming, palette: palette) {
                        act(.overlayConfirm)
                    }
                    .disabled(model.isResuming || !isCmdValid)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        } else {
            Color.clear
        }
    }

    private func messageBubble(_ msg: AxonHistoryMessage) -> some View {
        let isUser = msg.role.lowercased() == "user"
        let roleColor = (isUser ? palette.borderFocusSidebar : palette.readable(palette.stateRunning)).swiftUIColor
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(isUser ? L10n.s("你", "User") : L10n.s("助手", "Assistant"))
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(roleColor)
                Spacer()
                if let ts = OverlayTimestamp.short(msg.timestamp) {
                    Text(ts)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
            }
            Text(msg.text)
                .font(.system(size: 11.2))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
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

    /// The buttons are for the session above them, also while the list is an old one.
    private func act(_ action: FocusAction) {
        model.select(index: model.selection.index)
        onAction(action)
    }
}

@MainActor
private extension NekoxThemePalette {
    func historyBadge(_ provider: AxonHistoryProvider) -> some View {
        let color = (SidebarIconKind(rawValue: provider.rawValue) ?? .shell).foregroundColor(in: self)
        return Text(provider.displayName)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(color.opacity(isDark ? 0.18 : 0.12))
            )
            .fixedSize()
    }

    func historySnippet(_ session: AxonHistorySession) -> AttributedString {
        AxonSearchHighlighter.splitUTF8ByteRange(
            in: session.matchSnippet,
            matchStart: session.matchStart,
            matchEnd: session.matchEnd
        )
        .highlighted(self, text: textSecondary, matchFont: .system(size: 10.8, weight: .bold))
    }
}
