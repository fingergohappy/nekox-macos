import Foundation

/// What the voice can see and do. Tests have their own.
@MainActor
protocol VoiceWorkspace: AnyObject {
    /// The name that the user sees for this session.
    func name(of session: AxonOverview.Session) -> String
    /// The names of the agents, so that the model recognizes them when it hears them.
    var names: [String] { get }
    /// The pane that the user looks at.
    var currentPaneKey: String? { get }
    func overview() async throws -> AxonOverview
    func conversation(sessionID: String) async throws -> [AxonChatItem]
    func diff(sessionID: String) async throws -> AxonDiff
    func history(_ query: AxonHistorySessionsQuery) async throws -> [AxonHistorySession]
    /// False if there is no such pane any more.
    func focus(paneKey: String) -> Bool

    /// Returns false if it waits in the queue.
    func send(_ text: String, to sessionID: String, messageID: String) async throws(DocumentNotesError) -> Bool
    func sendNow(sessionID: String, queueItemID: String?) async throws(DocumentNotesError)
    func interrupt(sessionID: String) async throws(DocumentNotesError)
    func answer(_ approval: AxonOverview.Approval, allow: Bool) async throws(DocumentNotesError)
    func create(hostID: String, provider: String, cwd: String, prompt: String, title: String) async throws(DocumentNotesError) -> AxonOverview.Session
    /// Returns the key of the new pane.
    func resume(_ session: AxonHistorySession) async throws(DocumentNotesError) -> String
}

@MainActor
final class AxonVoiceWorkspace: VoiceWorkspace {
    private let appState: AppState
    private let select: @MainActor (String) -> Void

    init(appState: AppState, select: @escaping @MainActor (String) -> Void) {
        self.appState = appState
        self.select = select
    }

    private var item: (String) -> AgentItem? {
        { [appState] key in appState.projection.allItems.first { $0.key == key } }
    }

    private func client() throws(DocumentNotesError) -> AxonControlClient {
        guard let client = appState.axonClient else {
            throw .refused(L10n.s("未连接 Axon 后台服务", "Axon daemon is not connected"))
        }
        return client
    }

    func name(of session: AxonOverview.Session) -> String {
        let name = item(session.paneKey)?.displayName ?? ""
        return [name, session.title, session.provider].first { !$0.isEmpty } ?? session.id
    }

    var names: [String] {
        appState.projection.allItems.filter { $0.provider.isAgent && !appState.hiddenState(of: $0).hidden }.map(\.displayName)
    }
    var currentPaneKey: String? { appState.selectedKey }

    func overview() async throws -> AxonOverview { try await Self.visible(client().overview(), in: appState) }

    /// What the user has hidden from the sidebar does not exist for the voice either.
    static func visible(_ overview: AxonOverview, in appState: AppState) -> AxonOverview {
        let hidden = hiddenPaneKeys(in: appState)
        func isHidden(_ host: String) -> Bool { appState.hiddenStore.isHostHidden(appState.canonicalHostID(for: host)) }
        let sessions = overview.sessions.filter { !hidden.contains($0.paneKey) && !isHidden($0.machineId) }
        let left = Set(overview.sessions.map(\.id)).subtracting(sessions.map(\.id))
        return AxonOverview(
            machines: overview.machines.filter { !isHidden($0.id) }, sessions: sessions,
            pendingApprovals: overview.pendingApprovals.filter { !left.contains($0.sessionId) },
            pendingQuestions: overview.pendingQuestions.filter { !left.contains($0.sessionId) }
        )
    }

    private static func hiddenPaneKeys(in appState: AppState) -> Set<String> {
        Set(appState.projection.allItems.filter { appState.hiddenState(of: $0).hidden }.map(\.key))
    }
    func conversation(sessionID: String) async throws -> [AxonChatItem] { try await client().conversation(sessionID: sessionID) }
    func diff(sessionID: String) async throws -> AxonDiff { try await client().diff(sessionID: sessionID) }
    func history(_ query: AxonHistorySessionsQuery) async throws -> [AxonHistorySession] {
        let hidden = Self.hiddenPaneKeys(in: appState)
        return try await client().historySessions(query).sessions.filter { session in
            !(session.activePaneKey.map(hidden.contains) ?? false)
                && !appState.hiddenStore.isHostHidden(appState.canonicalHostID(for: session.hostId))
        }
    }

    func focus(paneKey: String) -> Bool {
        guard item(paneKey) != nil else { return false }
        select(paneKey)
        return true
    }

    func send(_ text: String, to sessionID: String, messageID: String) async throws(DocumentNotesError) -> Bool {
        try await client().sendPrompt(sessionID: sessionID, text: text, messageID: messageID)
    }

    func sendNow(sessionID: String, queueItemID: String?) async throws(DocumentNotesError) {
        try await client().sendNow(sessionID: sessionID, queueItemID: queueItemID)
    }

    func interrupt(sessionID: String) async throws(DocumentNotesError) {
        try await client().interrupt(sessionID: sessionID)
    }

    func answer(_ approval: AxonOverview.Approval, allow: Bool) async throws(DocumentNotesError) {
        try await client().answerApproval(sessionID: approval.sessionId, permID: approval.permId, allow: allow)
    }

    func create(hostID: String, provider: String, cwd: String, prompt: String, title: String) async throws(DocumentNotesError) -> AxonOverview.Session {
        let session = try await client().startAgent(hostID: hostID, provider: provider, cwd: cwd, prompt: prompt, title: title)
        await appState.syncAxonProjectionFromClient()
        return session
    }

    func resume(_ session: AxonHistorySession) async throws(DocumentNotesError) -> String {
        let client = try client()
        // Next to the other agents of the host, as in the history of the main window.
        let present = appState.axonSnapshots.first { $0.host.id == session.hostId }?.items.map(\.pane.session) ?? []
        let title = String(String.UnicodeScalarView(session.displayTitle.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(24)))
            .trimmingCharacters(in: .whitespaces)
        let window = title.isEmpty ? session.provider.rawValue : title
        let cwd = session.cwd.isEmpty ? nil : session.cwd
        do {
            var target: String?
            for name in ["agents"] + present where target == nil && !name.isEmpty {
                target = await client.resolveSessionID(hostID: session.hostId, sessionName: name)
            }
            let created = if let target {
                try await client.createWindow(hostID: session.hostId, sessionID: target, name: window, command: session.resumeCommand, cwd: cwd)
            } else {
                try await client.createSession(hostID: session.hostId, name: "agents", windowName: window, command: session.resumeCommand, cwd: cwd)
            }
            await appState.syncAxonProjectionFromClient()
            return created.paneKey
        } catch {
            throw AxonControlClient.promptError(error)
        }
    }
}
