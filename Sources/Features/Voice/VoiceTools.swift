import Foundation
import Observation

/// Something that is about to be done in the user's name.
struct VoiceAction: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable { case send, sendNow, interrupt, create, resume, allow, deny }
    enum Stage: Sendable, Equatable {
        /// It is done in a moment, unless the user calls it off.
        case waiting
        /// It is done once the user says so, or never.
        case held
        case running
    }

    /// The call that asked for it, with its connection.
    let id: String
    var kind: Kind
    let provider: String
    /// The session or the directory that it is for.
    let target: String
    let host: String
    /// All that will be sent or allowed.
    let text: String
    /// What the user can choose from if it is held. Empty if there is only yes or no.
    var choices: [Kind] = []
    var stage = Stage.waiting
    /// Why it was not done although the user wanted it. It is held then.
    var failure: String?
}

/// The tools of the model. What changes something is shown first and checked again. If it is not certain that the user wants it
/// now, it stays on the screen until the user decides. Nothing disappears on its own.
@MainActor
@Observable
final class VoiceTools {
    private struct Refusal: Error {
        /// For the model.
        let reason: String
        /// For the user, where an action that was on the screen can end with it.
        var shown: String?
    }
    private typealias Output = [String: String]

    private struct Plan {
        var action: VoiceAction
        /// The same for the same request.
        let signature: String
        let isDoubtful: Bool
        let connection: Int
        let check: @MainActor () async throws -> Void
        let perform: @MainActor @Sendable (VoiceAction.Kind) async throws(DocumentNotesError) -> Output
    }

    static let previewSeconds = 2.0
    private static let providers = AxonHistoryProvider.allCases.map(\.rawValue)
    private static let calledOff: Output = ["cancelled": "true", "note": "The user stopped this. Nothing was done. Do not try again unless the user asks for it."]
    private static let onHold: Output = [
        "waiting": "true",
        "note": "Not done yet. The app shows it, and the user can confirm it there or say it once more. Do not try again on your own.",
    ]

    /// Oldest first.
    private var plans: [Plan] = []
    /// The tool that is at work.
    private(set) var running: String?

    /// Told how something ended that the user has confirmed on the screen.
    @ObservationIgnored var onConfirmed: (String) -> Void = { _ in }
    @ObservationIgnored private let workspace: any VoiceWorkspace
    @ObservationIgnored private let wait: @Sendable (Double) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var runningID: String?
    @ObservationIgnored private var ledger = VoiceLedger()
    @ObservationIgnored private var conversation = 0
    /// The first answer to each call that changes something.
    @ObservationIgnored private var answers: [String: Output] = [:]
    /// What the model has been shown, by the id of the approval, and when.
    @ObservationIgnored private var seenApprovals: [String: (approval: AxonOverview.Approval, input: Int, turn: Int)] = [:]
    @ObservationIgnored private var foundHistory: [String: AxonHistorySession] = [:]
    @ObservationIgnored private var messageIDs: [String: (id: String, time: TimeInterval)] = [:]

    init(
        workspace: any VoiceWorkspace,
        wait: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.workspace = workspace
        self.wait = wait
        self.now = now
    }

    /// All that is not over. The user sees one of them.
    var actions: [VoiceAction] { plans.map(\.action) }
    /// What runs out comes first, and what waits for the user comes last.
    var action: VoiceAction? {
        let actions = actions
        return actions.first { $0.stage == .waiting } ?? actions.first { $0.stage == .running } ?? actions.first
    }

    /// For a new conversation: the model has seen nothing yet.
    func reset() {
        seenApprovals = [:]
        foundHistory = [:]
        answers = [:]
        ledger.reset()
    }

    /// The conversation is over. What has begun goes on, but it is not shown any more unless it fails. If it was not the user who
    /// has ended it, what was not done stays on the screen.
    func leave(byUser: Bool) {
        conversation += 1
        holdAll()
        plans = byUser ? [] : plans.filter { $0.action.stage == .held }
        (running, runningID) = (nil, nil)
    }

    nonisolated static func changesSomething(_ name: String) -> Bool {
        ["send_to_session", "send_now", "interrupt_session", "create_session", "resume_history_session", "resolve_approval"].contains(name)
    }

    // MARK: - The user

    /// What is on the screen is not to be done.
    func callOff() {
        guard let action, action.stage != .running, let index = plans.firstIndex(where: { $0.action.id == action.id }) else { return }
        ledger.stopped(plans.remove(at: index).signature, call: action.id)
        if action.stage == .waiting { previewTask?.cancel() }
    }

    /// What is held is to be done. `kind` is the choice, if there is one. If it can't be done it is held again.
    func confirm(_ id: String, as kind: VoiceAction.Kind? = nil) {
        guard let index = plans.firstIndex(where: { $0.action.id == id && $0.action.stage == .held }) else { return }
        let action = plans[index].action
        guard action.choices.isEmpty ? kind == nil : kind.map(action.choices.contains) == true else { return }
        plans[index].action.kind = kind ?? action.kind
        plans[index].action.stage = .running
        plans[index].action.failure = nil
        let plan = plans[index], conversation = conversation
        ledger.began(plan.signature, call: id, on: plan.connection)
        Task {
            let output: Output, failure: String?
            do {
                try await plan.check()
                output = await perform(plan)
                failure = output["error"]
            } catch {
                output = ["error": Self.reason(error)]
                failure = (error as? Refusal)?.shown ?? Self.reason(error)
            }
            over(plan, failure: failure)
            if self.conversation == conversation {
                let rest = failure == nil ? "" : " It is still on the screen, where the user can confirm it again."
                onConfirmed("The user confirmed on the screen: \(Self.what(plan.action)). \(Self.line(output))\(rest)")
            }
        }
    }

    /// The user has taken the word, so what was about to be done waits. `isCertain` is false if it can have been the app.
    func userSpoke(isCertain: Bool = true) {
        if isCertain { ledger.userSpoke() } else { ledger.turnEnded() }
        holdAll()
    }

    private func holdAll() {
        for index in plans.indices where plans[index].action.stage == .waiting {
            plans[index].action.stage = .held
            previewTask?.cancel()
        }
    }

    // MARK: - What the ledger has to know

    func wordsCame() { ledger.wordsCame() }
    func turnEnded() { ledger.turnEnded() }
    func saved() { ledger.saved() }
    func connectionChanged() {
        // The model may not know any more what it has seen.
        seenApprovals = seenApprovals.filter { ledger.isSaved($0.value.turn) }
        ledger.connectionChanged()
    }

    /// `pending` are the calls without an answer.
    func arrival(pending: [(call: String, moment: VoiceMoment)] = []) -> VoiceMoment {
        ledger.arrival(pending: Set(pending.map { Self.key($0.call, $0.moment.connection) }))
    }

    /// `calls` are those of the present connection that the server has taken back.
    func withdraw(_ calls: [String]) { ledger.withdrawn(Set(calls.map { Self.key($0, ledger.connection) })) }
    var input: Int { ledger.input }

    /// Another connection can use the same ids.
    private static func key(_ call: String, _ connection: Int) -> String { "\(connection)/\(call)" }

    // MARK: - Calls

    /// `moment` is when the call came.
    func run(_ call: RealtimeVoiceFunctionCall, at moment: VoiceMoment? = nil) async -> RealtimeVoiceToolResponse {
        let moment = moment ?? arrival(), conversation = conversation
        let id = Self.key(call.id, moment.connection)
        running = call.name
        runningID = id
        defer { if self.conversation == conversation, runningID == id { (running, runningID) = (nil, nil) } }
        var output: [String: Any]
        do {
            if !Self.changesSomething(call.name) {
                output = try await read(call)
            } else if let first = answers[id] {
                output = first
            } else {
                output = try await act(plan(call, id: id, at: moment), at: moment, in: conversation)
            }
        } catch {
            output = ["error": Self.reason(error)]
        }
        if self.conversation == conversation, let output = output as? Output, Self.changesSomething(call.name) { answers[id] = output }
        return RealtimeVoiceToolResponse(callId: call.id, name: call.name, outputDictionary: output)
    }

    private static func reason(_ error: any Error) -> String {
        (error as? Refusal)?.reason ?? (error as? DocumentNotesError)?.message ?? AxonControlClient.extractServerErrorMessage(from: error)
    }

    private func act(_ plan: Plan, at moment: VoiceMoment, in conversation: Int) async throws -> Output {
        guard self.conversation == conversation else { return Self.calledOff }
        let id = plan.action.id
        // The later request takes the place of the same one before it.
        plans.removeAll { $0.signature == plan.signature && $0.action.stage == .held }
        plans.append(plan)
        guard !plan.isDoubtful, !ledger.isDoubtful(plan.signature, at: moment) else {
            plans[plans.count - 1].action.stage = .held
            return Self.onHold
        }
        let preview = Task { [wait] in _ = try? await wait(Self.previewSeconds) }
        previewTask = preview
        await preview.value
        if let end = end(of: id) { return end }
        do {
            // Much can have changed since the model looked.
            try await plan.check()
        } catch {
            if let end = end(of: id) { return end }
            over(plan)
            throw error
        }
        if let end = end(of: id) { return end }
        let output = await perform(plan)
        // Once the conversation is over nobody else tells the user.
        over(plan, failure: self.conversation == conversation ? nil : output["error"])
        return output
    }

    /// Nil as long as it can go on.
    private func end(of id: String) -> Output? {
        switch plans.first(where: { $0.action.id == id })?.action.stage {
        case .waiting, .running: nil
        case .held: Self.onHold
        case nil: Self.calledOff
        }
    }

    /// From here on it can't be taken back, so nothing cancels it.
    private func perform(_ plan: Plan) async -> Output {
        if let index = plans.firstIndex(where: { $0.action.id == plan.action.id }) { plans[index].action.stage = .running }
        ledger.began(plan.signature, call: plan.action.id, on: plan.connection)
        return await Task {
            do throws(DocumentNotesError) {
                return try await plan.perform(plan.action.kind)
            } catch {
                if case .unclear = error { return ["error": error.message, "note": "It may have happened. Look before doing it again."] }
                return ["error": error.message]
            }
        }.value
    }

    /// With a `failure` it is on the screen again, in place of the same request that has come meanwhile.
    private func over(_ plan: Plan, failure: String? = nil) {
        ledger.ended(plan.signature)
        plans.removeAll { $0.action.id == plan.action.id || failure != nil && $0.signature == plan.signature && $0.action.stage == .held }
        guard let failure else { return }
        var plan = plan
        plan.action.stage = .held
        plan.action.failure = failure
        // In front of all others that wait, so that the user sees it.
        plans.insert(plan, at: 0)
    }

    /// One action, for the model.
    private static func what(_ action: VoiceAction) -> String {
        "\(action.kind.rawValue) \(action.target)" + (action.text.isEmpty ? "" : " \"\(clipped(action.text, 200))\"")
    }

    static func line(_ output: [String: Any]) -> String {
        clipped(output.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "), 600)
    }

    // MARK: - Actions

    private func plan(_ call: RealtimeVoiceFunctionCall, id: String, at moment: VoiceMoment) async throws -> Plan {
        let args = call.argsDictionary()
        func plan(
            _ kind: VoiceAction.Kind, _ target: (provider: String, name: String, host: String), _ text: String, key: [String], choices: [VoiceAction.Kind] = [], isDoubtful: Bool = false,
            check: @escaping @MainActor () async throws -> Void,
            perform: @escaping @MainActor @Sendable (VoiceAction.Kind) async throws(DocumentNotesError) -> Output
        ) -> Plan {
            Plan(
                action: VoiceAction(id: id, kind: kind, provider: target.provider, target: target.name, host: target.host, text: text, choices: choices),
                signature: ([call.name] + key).joined(separator: "\u{1f}"), isDoubtful: isDoubtful, connection: moment.connection,
                check: check, perform: perform
            )
        }
        let workspace = workspace

        switch call.name {
        case "send_to_session":
            let text = try Self.text(args, "message")
            let session = try await session(args)
            let signature = "\(session.id)\u{1f}\(text)"
            // Stays the same until Axon has said yes or no, so a second try can't arrive twice.
            // Not for ever: later on the same words are another message.
            if let earlier = messageIDs[signature], now() - earlier.time >= 600 { messageIDs[signature] = nil }
            return plan(.send, title(session), text, key: [session.id, text], check: { _ = try await self.present(session) }) { _ async throws(DocumentNotesError) in
                let messageID = self.messageIDs[signature]?.id ?? UUID().uuidString
                self.messageIDs[signature] = (messageID, self.now())
                do throws(DocumentNotesError) {
                    let isDelivered = try await workspace.send(text, to: session.id, messageID: messageID)
                    self.messageIDs[signature] = nil
                    return ["result": isDelivered ? "sent" : "waiting in the queue of the session"]
                } catch {
                    if case .refused = error { self.messageIDs[signature] = nil }
                    throw error
                }
            }

        case "send_now":
            let session = try await session(args)
            let wanted = args["queueItemId"] as? String ?? ""
            guard let item = wanted.isEmpty ? session.queue.first : session.queue.first(where: { $0.id == wanted }) else {
                // The agent can hold messages itself, and has a key for this.
                guard wanted.isEmpty, session.supportsSendNow, session.isRunning else { throw Refusal(reason: "Nothing waits in the queue of this session.") }
                return plan(.sendNow, title(session), "", key: [session.id], check: {
                    guard try await self.present(session).isRunning else { throw Refusal(reason: "The agent is not running any more.", shown: L10n.s("agent 已经停了", "The agent has stopped")) }
                }) { _ async throws(DocumentNotesError) in
                    try await workspace.sendNow(sessionID: session.id, queueItemID: nil)
                    return ["result": "asked the agent to hurry with what it has"]
                }
            }
            // The same request with an id and without one, whatever is first in the queue by now.
            return plan(.sendNow, title(session), item.text, key: [session.id], check: {
                guard try await self.present(session).queue.contains(item) else { throw Refusal(reason: "This message is not in the queue any more.", shown: L10n.s("已经不在队列里", "Not in the queue any more")) }
            }) { _ async throws(DocumentNotesError) in
                try await workspace.sendNow(sessionID: session.id, queueItemID: item.id)
                return ["result": "sent"]
            }

        case "interrupt_session":
            let session = try await session(args)
            let check: @MainActor () async throws -> Void = {
                // Anywhere else the same key does something else.
                guard try await self.present(session).isRunning else { throw Refusal(reason: "The agent is not running.", shown: L10n.s("agent 已经停了", "The agent has stopped")) }
            }
            try await check()
            return plan(.interrupt, title(session), "", key: [session.id], check: check) { _ async throws(DocumentNotesError) in
                try await workspace.interrupt(sessionID: session.id)
                return ["result": "interrupted"]
            }

        case "create_session":
            let host = try Self.text(args, "hostId"), provider = try Self.text(args, "provider").lowercased(), cwd = try Self.text(args, "cwd")
            let prompt = (args["initialPrompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.providers.contains(provider) else { throw Refusal(reason: "provider must be one of \(Self.providers.joined(separator: ", ")).") }
            let check: @MainActor () async throws -> Void = {
                let machines = try await workspace.overview().machines
                guard machines.contains(where: { $0.id == host && $0.online }) else {
                    throw Refusal(
                        reason: "No such host online. Online: \(machines.filter(\.online).map(\.id).joined(separator: ", "))", shown: L10n.s("主机离线", "The host is offline")
                    )
                }
            }
            try await check()
            return plan(.create, (provider, title.isEmpty ? cwd : "\(title) · \(cwd)", host), prompt, key: [host, provider, cwd, prompt, title], check: check) { _ async throws(DocumentNotesError) in
                let session = try await workspace.create(hostID: host, provider: provider, cwd: cwd, prompt: prompt, title: title)
                return ["result": "created", "sessionId": session.id]
            }

        case "resume_history_session":
            let id = try Self.text(args, "historyId")
            guard let found = foundHistory[id] else { throw Refusal(reason: "Unknown historyId. Call search_history_sessions first.") }
            guard AxonHistoryResumeValidator.isValidResumeCommand(for: found) else { throw Refusal(reason: "The command to resume it is not safe.") }
            let check: @MainActor () async throws -> Void = {
                let overview = try await workspace.overview()
                guard overview.machines.contains(where: { $0.id == found.hostId && $0.online }) else { throw Refusal(reason: "The host is offline.", shown: L10n.s("主机离线", "The host is offline")) }
                if let key = found.activePaneKey, let session = overview.sessions.first(where: { $0.paneKey == key }) {
                    throw Refusal(reason: "It is running already, as session \(session.id). Use focus_session.", shown: L10n.s("已经在运行", "Already running"))
                }
            }
            try await check()
            return plan(.resume, (found.provider.rawValue, found.displayTitle, found.hostId), found.cwd, key: [id], check: check) { _ async throws(DocumentNotesError) in
                _ = try await workspace.resume(found)
                return ["result": "resumed. It shows up in list_sessions after a moment."]
            }

        case "resolve_approval":
            let permission = try Self.text(args, "permId")
            guard let allow = args["allow"] as? Bool else { throw Refusal(reason: "allow must be true or false.") }
            let overview = try await workspace.overview()
            let session = try Self.session(args, in: overview)
            guard let approval = overview.approvals(of: session.id).first(where: { $0.permId == permission }) else {
                throw Refusal(reason: "It is not waiting any more. Call get_session_progress again.")
            }
            let command = approval.command.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = command.isEmpty ? approval.summary.trimmingCharacters(in: .whitespacesAndNewlines) : command
            let isVisible = Self.isAllVisible(text)
            guard !allow || isVisible else {
                throw Refusal(reason: "This can't be allowed by voice, as the user could not see all of it. Show the session with focus_session and let the user answer there.")
            }
            // Only what the user says after hearing about it is an answer.
            let isAnswered = seenApprovals[permission].map { $0.approval == approval && moment.input > $0.input } ?? false
            return plan(
                allow ? .allow : .deny, title(session), text, key: [permission], choices: isVisible ? [.allow, .deny] : [.deny], isDoubtful: !isAnswered,
                check: {
                    guard try await workspace.overview().approvals(of: session.id).contains(approval) else {
                        throw Refusal(reason: "It is not waiting any more, or has changed. Call get_session_progress again.", shown: L10n.s("审批已处理或有变化", "Already answered, or changed"))
                    }
                }
            ) { kind async throws(DocumentNotesError) in
                // However it ends, the model has to look again before the next answer.
                self.seenApprovals[permission] = nil
                try await workspace.answer(approval, allow: kind == .allow)
                return ["result": kind == .allow ? "allowed" : "denied"]
            }

        default: throw Refusal(reason: "Unknown tool.")
        }
    }

    // MARK: - Reading

    private func read(_ call: RealtimeVoiceFunctionCall) async throws -> [String: Any] {
        let args = call.argsDictionary()
        switch call.name {
        case "list_sessions":
            let overview = try await workspace.overview()
            let host = args["host"] as? String ?? "", query = args["query"] as? String ?? ""
            let sessions = overview.sessions.filter { session in
                (host.isEmpty || session.machineId.caseInsensitiveCompare(host) == .orderedSame)
                    && (query.isEmpty || [workspace.name(of: session), session.title, session.cwd, session.provider].contains { $0.localizedCaseInsensitiveContains(query) })
            }
            return [
                "count": sessions.count,
                "sessions": sessions.prefix(40).map { describe($0, in: overview) },
                "hosts": overview.machines.map { ["hostId": $0.id, "online": $0.online] as [String: Any] },
            ]

        case "get_session_progress":
            let overview = try await workspace.overview()
            let session = try Self.session(args, in: overview)
            let messages = try await workspace.conversation(sessionID: session.id).filter { $0.isMessage || !$0.labels.isEmpty }.suffix(12)
            let approvals = overview.approvals(of: session.id)
            for approval in approvals where seenApprovals[approval.permId]?.approval != approval {
                seenApprovals[approval.permId] = (approval, ledger.input, ledger.turn)
            }
            var output = describe(session, in: overview)
            output["recent"] = messages.map { item -> [String: String] in
                ["type": item.type, "text": item.isMessage ? Self.clipped(item.message, 800) : Self.clipped(item.labels.joined(separator: " "), 200)]
            }
            output["pendingApprovals"] = approvals.map { ["permId": $0.permId, "summary": $0.summary, "command": Self.clipped($0.command, 2000)] }
            output["questions"] = overview.pendingQuestions.filter { $0.sessionId == session.id }.flatMap { $0.questions.map(\.question) }
            output["queue"] = session.queue.map { ["queueItemId": $0.id, "text": Self.clipped($0.text, 200)] }
            return output

        case "get_session_diff":
            let session = try await session(args)
            let diff = try await workspace.diff(sessionID: session.id)
            guard diff.isGitRepo else { return ["result": "This directory is not a git repository."] }
            return [
                "branch": diff.branch, "additions": diff.additions, "deletions": diff.deletions, "fileCount": diff.files.count,
                "files": diff.files.prefix(40).map { ["path": $0.path, "additions": $0.additions, "deletions": $0.deletions] as [String: Any] },
            ]

        case "search_history_sessions":
            let host = args["host"] as? String ?? ""
            let found = try await workspace.history(AxonHistorySessionsQuery(
                q: args["query"] as? String ?? "",
                provider: (args["provider"] as? String).flatMap { AxonHistoryProvider(rawValue: $0.lowercased()) },
                host: host.isEmpty ? nil : host,
                limit: min(15, max(1, args["limit"] as? Int ?? 8))
            ))
            for session in found { foundHistory[session.id] = session }
            return ["sessions": found.map { [
                "historyId": $0.id, "hostId": $0.hostId, "provider": $0.provider.rawValue, "title": $0.displayTitle, "cwd": $0.cwd,
                "updatedAt": $0.updatedAt, "lastMessage": Self.clipped($0.lastMessages.last?.text ?? "", 200), "isRunning": $0.activePaneKey != nil,
            ] as [String: Any] }]

        case "focus_session":
            let session = try await session(args)
            guard workspace.focus(paneKey: session.paneKey) else { throw Refusal(reason: "This session has no window in Nekox.") }
            return ["result": "shown"]

        default: throw Refusal(reason: "Unknown tool.")
        }
    }

    private func describe(_ session: AxonOverview.Session, in overview: AxonOverview) -> [String: Any] {
        [
            "sessionId": session.id, "hostId": session.machineId, "title": workspace.name(of: session), "provider": session.provider,
            "status": session.status, "cwd": session.cwd, "preview": Self.clipped(session.preview, 160),
            "approvalCount": overview.approvals(of: session.id).count,
            "isOnScreen": session.paneKey == workspace.currentPaneKey,
        ]
    }

    private func title(_ session: AxonOverview.Session) -> (provider: String, name: String, host: String) {
        (session.provider, workspace.name(of: session), session.machineId)
    }

    private func session(_ args: [String: Any]) async throws -> AxonOverview.Session {
        try await Self.session(args, in: workspace.overview())
    }

    private static func session(_ args: [String: Any], in overview: AxonOverview) throws -> AxonOverview.Session {
        guard let session = try overview.session(text(args, "sessionId")) else { throw Refusal(reason: "No such session. Call list_sessions.") }
        return session
    }

    /// The same session, still in the same pane.
    private func present(_ session: AxonOverview.Session) async throws -> AxonOverview.Session {
        guard let present = try await workspace.overview().session(session.id), present.paneKey == session.paneKey else {
            throw Refusal(reason: "This session is gone.", shown: L10n.s("会话已经关了", "The session is closed"))
        }
        return present
    }

    private static func text(_ args: [String: Any], _ name: String) throws -> String {
        let text = (args[name] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Refusal(reason: "\(name) is required.") }
        return text
    }

    static let previewLines = 14

    /// Whether the user sees all of it before it is allowed: something, all lines, and nothing that has no shape of its own or
    /// turns the order of the letters around.
    static func isAllVisible(_ text: String) -> Bool {
        let isPlain = text.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control: "\n\r\t".unicodeScalars.contains($0)
            case .format, .privateUse, .unassigned, .surrogate, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        return isPlain && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && VoiceActionText.fits(.allow, text)
    }

    /// The end of a message says how it stands.
    private static func clipped(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        return "\(text.prefix(limit / 3)) … \(text.suffix(limit * 2 / 3))"
    }
}

extension VoiceTools {
    nonisolated static func specs() -> [RealtimeVoiceToolSpec] {
        let session = RealtimeVoiceToolParam(name: "sessionId", type: .string, description: "Exact sessionId from list_sessions")
        let provider = "claude, codex, agy, pi or opencode"
        return [
            .init(
                name: "list_sessions", description: "Lists the agent sessions on all hosts with their status, and the hosts.",
                parameters: [
                    .init(name: "host", type: .string, description: "Only this hostId"),
                    .init(name: "query", type: .string, description: "Part of the title, directory or provider"),
                ]
            ),
            .init(
                name: "get_session_progress",
                description: "The latest messages of a session, its status, what it asks the user to approve or answer, and its queue.",
                parameters: [session], required: ["sessionId"]
            ),
            .init(
                name: "get_session_diff", description: "The files changed in the git repository of a session, with line counts.",
                parameters: [session], required: ["sessionId"]
            ),
            .init(
                name: "search_history_sessions", description: "Searches earlier conversations with agents, also those that are closed.",
                parameters: [
                    .init(name: "query", type: .string, description: "Words to look for"),
                    .init(name: "provider", type: .string, description: provider),
                    .init(name: "host", type: .string, description: "Only this hostId"),
                    .init(name: "limit", type: .integer, description: "1 to 15"),
                ]
            ),
            .init(
                name: "send_to_session", description: "Sends a message to an agent. If it is busy the message waits in its queue.",
                parameters: [session, .init(name: "message", type: .string, description: "The message, in full")],
                required: ["sessionId", "message"]
            ),
            .init(
                name: "send_now", description: "Has a message that waits in the queue of a session delivered at once.",
                parameters: [session, .init(name: "queueItemId", type: .string, description: "From get_session_progress. Without it, the first one")],
                required: ["sessionId"]
            ),
            .init(
                name: "interrupt_session", description: "Stops what a running agent is doing.", parameters: [session], required: ["sessionId"]
            ),
            .init(
                name: "create_session", description: "Starts a new agent in a directory of a host.",
                parameters: [
                    .init(name: "hostId", type: .string, description: "From list_sessions"),
                    .init(name: "provider", type: .string, description: provider),
                    .init(name: "cwd", type: .string, description: "An existing directory"),
                    .init(name: "initialPrompt", type: .string, description: "Its first task"),
                    .init(name: "title", type: .string, description: "A short name"),
                ],
                required: ["hostId", "provider", "cwd"]
            ),
            .init(
                name: "resume_history_session", description: "Continues an earlier conversation in a new window.",
                parameters: [.init(name: "historyId", type: .string, description: "From search_history_sessions")], required: ["historyId"]
            ),
            .init(
                name: "resolve_approval",
                description: "Answers what an agent asks to be allowed. Only after get_session_progress, and only as the user said.",
                parameters: [
                    session,
                    .init(name: "permId", type: .string, description: "From get_session_progress"),
                    .init(name: "allow", type: .boolean, description: "true allows, false denies"),
                ],
                required: ["sessionId", "permId", "allow"]
            ),
            .init(name: "focus_session", description: "Shows a session in the Nekox window.", parameters: [session], required: ["sessionId"]),
        ]
    }
}
