import Foundation
import Observation

/// Something that is about to be done in the user's name.
struct VoiceAction: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable { case send, sendNow, interrupt, create, resume, allow, deny }
    enum Stage: Sendable, Equatable {
        /// It can still be called off.
        case waiting
        case running
    }

    /// The call that asked for it.
    let id: String
    let kind: Kind
    let provider: String
    /// The session or the directory that it is for.
    let target: String
    let host: String
    /// All that will be sent or allowed.
    let text: String
    var stage = Stage.waiting
}

/// The tools of the model. What changes something is shown first, checked again, and done at most once.
@MainActor
@Observable
final class VoiceTools {
    private struct Refusal: Error { let reason: String }
    private typealias Output = [String: String]

    private struct Plan {
        let action: VoiceAction
        /// The same for the same request.
        let signature: String
        /// The input that the user has to have followed with an answer.
        let after: Int?
        let check: @MainActor () async throws -> Void
        let perform: @MainActor @Sendable () async throws(DocumentNotesError) -> Output
    }

    private struct Waiting {
        let plan: Plan
        let moment: VoiceMoment
    }

    static let previewSeconds = 2.0
    private static let providers = AxonHistoryProvider.allCases.map(\.rawValue)

    private(set) var action: VoiceAction?
    /// The tool that is at work.
    private(set) var running: String?

    @ObservationIgnored private let workspace: any VoiceWorkspace
    @ObservationIgnored private let wait: @Sendable (Double) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private var previewTask: Task<Void, any Error>?
    /// What the user can still call off.
    @ObservationIgnored private var waiting: Waiting?
    @ObservationIgnored private var calledOffID: String?
    @ObservationIgnored private var runningID: String?
    @ObservationIgnored private var ledger = VoiceLedger()
    @ObservationIgnored private var conversation = 0
    /// What the model has been shown, by the id of the approval, and what the user had said until then.
    @ObservationIgnored private var seenApprovals: [String: (approval: AxonOverview.Approval, input: Int)] = [:]
    @ObservationIgnored private var foundHistory: [String: AxonHistorySession] = [:]
    @ObservationIgnored private var messageIDs: [String: (id: String, time: TimeInterval)] = [:]
    @ObservationIgnored private var performing: [String: Task<Output, Never>] = [:]

    init(
        workspace: any VoiceWorkspace,
        wait: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.workspace = workspace
        self.wait = wait
        self.now = now
    }

    /// For a new conversation: the model has seen nothing yet.
    func reset() {
        seenApprovals = [:]
        foundHistory = [:]
        ledger.reset()
        leave()
    }

    /// The conversation is over. What has begun goes on, but it is not shown any more.
    func leave() {
        conversation += 1
        (action, waiting, running, runningID, calledOffID) = (nil, nil, nil, nil, nil)
    }

    static func changesSomething(_ name: String) -> Bool {
        ["send_to_session", "send_now", "interrupt_session", "create_session", "resume_history_session", "resolve_approval"].contains(name)
    }

    /// By the user, during the two seconds.
    func callOff() {
        if let waiting { callOff(waiting, input: ledger.now.input) }
    }

    /// The user has stopped all that was asked for, by speaking or writing instead. `isSaid` if those words are the present input.
    func stopAll(isSaid: Bool, hitAction: Bool) {
        let input = isSaid ? ledger.interrupted() : ledger.now.input
        if let waiting { callOff(waiting, input: input) }
        ledger.stopAll(input: input, hitAction: hitAction)
    }

    /// By the server, because the user has interrupted the model.
    func withdraw(_ calls: [String]) {
        if let waiting, calls.contains(waiting.plan.action.id) { callOff(waiting, input: ledger.interrupted()) }
        ledger.withdrawn(calls)
    }

    private func callOff(_ waiting: Waiting, input: Int) {
        ledger.callOff(
            waiting.plan.signature, call: waiting.plan.action.id, what: Self.what(waiting.plan.action, "stopped by the user, not done"),
            at: waiting.moment, input: input, time: now()
        )
        calledOffID = waiting.plan.action.id
        previewTask?.cancel()
        // At once, as the check can take a while.
        self.waiting = nil
        action = nil
    }

    // What the user says, and what the model gets to hear.
    func userBegan() { ledger.userBegan() }
    func userWasHeard() { ledger.userWasHeard() }
    func connectionChanged() { ledger.connectionChanged() }
    func arrival() -> VoiceMoment { ledger.arrival() }
    func told(_ calls: [String]) { ledger.told(calls) }
    var input: Int { ledger.now.input }
    var settledInput: Int { ledger.settledInput }

    /// Cancelling the task stops an action that has not begun. One that has goes on to its end. `moment` is when the call came.
    func run(_ call: RealtimeVoiceFunctionCall, at moment: VoiceMoment? = nil) async -> RealtimeVoiceToolResponse {
        let moment = moment ?? ledger.arrival(), conversation = conversation
        running = call.name
        runningID = call.id
        defer { if self.conversation == conversation, runningID == call.id { (running, runningID) = (nil, nil) } }
        var output: [String: Any]
        do {
            try Task.checkCancellation()
            output = if let plan = try await plan(call, at: moment) { try await carryOut(plan, at: moment) } else { try await read(call) }
        } catch let refusal as Refusal {
            output = ["error": refusal.reason]
        } catch where error is CancellationError || Task.isCancelled {
            output = VoiceLedger.calledOff
        } catch {
            output = ["error": AxonControlClient.extractServerErrorMessage(from: error)]
        }
        return RealtimeVoiceToolResponse(callId: call.id, name: call.name, outputDictionary: output)
    }

    // MARK: - Actions

    private func carryOut(_ plan: Plan, at moment: VoiceMoment) async throws -> Output {
        let signature = plan.signature, id = plan.action.id, conversation = conversation
        if let task = performing[signature] {
            // Begun in an earlier conversation, or for a call that has lost its connection.
            let output = await task.value
            if Self.isSettled(output), self.conversation == conversation {
                ledger.settle(signature, call: id, what: Self.what(plan.action, "done before"), output: output, at: moment, time: now())
            }
            return Self.again(output)
        }
        var after = plan.after
        switch ledger.judge(signature, call: id, at: moment, time: now()) {
        case let .known(output): return Self.again(output)
        case let .refuse(reason): throw Refusal(reason: reason)
        case let .go(input): after = [after, input].compactMap { $0 }.max()
        }

        try Task.checkCancellation()
        calledOffID = nil
        action = plan.action
        waiting = Waiting(plan: plan, moment: moment)
        // By now it can be that of a later conversation.
        defer { if self.conversation == conversation, action?.id == id { (action, waiting) = (nil, nil) } }
        let wait = wait
        let preview = Task { try await wait(Self.previewSeconds) }
        previewTask = preview
        try await withTaskCancellationHandler { try await preview.value } onCancel: { preview.cancel() }
        try stopIfCalledOff(id, conversation)
        // Much can have changed since the model looked.
        try await plan.check()
        try stopIfCalledOff(id, conversation)
        // By now the words are here, if it was more than a noise.
        if let after, !ledger.hasHeard(after: after) { throw Refusal(reason: "It is not clear that the user has said so. Ask, and wait for the answer.") }

        // From here on it can't be taken back, so nothing cancels it.
        ledger.begin(at: moment)
        waiting = nil
        action?.stage = .running
        let task = Task { @MainActor [plan] () -> Output in
            @MainActor func settle(_ output: Output, _ end: String) -> Output {
                // The model of a later conversation knows nothing of this one.
                if self.conversation == conversation {
                    self.ledger.settle(signature, call: id, what: Self.what(plan.action, end), output: output, at: moment, time: self.now())
                }
                return output
            }
            do throws(DocumentNotesError) {
                return try await settle(plan.perform(), "done")
            } catch {
                switch error {
                case .unclear: return settle(["error": error.message, "note": "It may have happened. Look before doing it again."], "may have happened")
                default: return ["error": error.message]
                }
            }
        }
        performing[signature] = task
        let output = await task.value
        performing[signature] = nil
        return output
    }

    private func stopIfCalledOff(_ id: String, _ conversation: Int) throws {
        try Task.checkCancellation()
        if calledOffID == id || self.conversation != conversation { throw CancellationError() }
    }

    /// Whether it was done, or may have been. If it was refused nothing has happened.
    private static func isSettled(_ output: Output) -> Bool { output["error"] == nil || output["note"] != nil }

    /// The answer to a repeated request.
    private static func again(_ output: Output) -> Output {
        isSettled(output) && output["cancelled"] == nil ? output.merging(["alreadyDone": "true"]) { $1 } : output
    }

    /// One action and its end, for the model.
    private static func what(_ action: VoiceAction, _ end: String) -> String {
        let text = action.text.isEmpty ? "" : " \"\(clipped(action.text, 200))\""
        return "\(action.kind.rawValue) \(action.target)\(text) (\(end))"
    }

    /// Nil for a tool that only reads.
    private func plan(_ call: RealtimeVoiceFunctionCall, at moment: VoiceMoment) async throws -> Plan? {
        guard Self.changesSomething(call.name) else { return nil }
        let args = call.argsDictionary()
        func plan(
            _ kind: VoiceAction.Kind, _ target: (provider: String, name: String, host: String), _ text: String, key: [String], after: Int? = nil,
            check: @escaping @MainActor () async throws -> Void,
            perform: @escaping @MainActor @Sendable () async throws(DocumentNotesError) -> Output
        ) -> Plan {
            Plan(
                action: VoiceAction(id: call.id, kind: kind, provider: target.provider, target: target.name, host: target.host, text: text),
                signature: ([kind.rawValue] + key).joined(separator: "\u{1f}"), after: after, check: check, perform: perform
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
            let earlier = messageIDs[signature].flatMap { now() - $0.time < 600 ? $0.id : nil }
            let messageID = earlier ?? UUID().uuidString
            return plan(.send, title(session), text, key: [session.id, text], check: { _ = try await self.present(session) }) { () async throws(DocumentNotesError) in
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
                    guard try await self.present(session).isRunning else { throw Refusal(reason: "The agent is not running any more.") }
                }) { () async throws(DocumentNotesError) in
                    try await workspace.sendNow(sessionID: session.id, queueItemID: nil)
                    return ["result": "asked the agent to hurry with what it has"]
                }
            }
            // Without an id it is the same request, whatever is first in the queue by now.
            return plan(.sendNow, title(session), item.text, key: wanted.isEmpty ? [session.id] : [session.id, wanted], check: {
                guard try await self.present(session).queue.contains(item) else { throw Refusal(reason: "This message is not in the queue any more.") }
            }) { () async throws(DocumentNotesError) in
                try await workspace.sendNow(sessionID: session.id, queueItemID: item.id)
                return ["result": "sent"]
            }

        case "interrupt_session":
            let session = try await session(args)
            let check: @MainActor () async throws -> Void = {
                // Anywhere else the same key does something else.
                guard try await self.present(session).isRunning else { throw Refusal(reason: "The agent is not running.") }
            }
            try await check()
            return plan(.interrupt, title(session), "", key: [session.id], check: check) { () async throws(DocumentNotesError) in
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
                    throw Refusal(reason: "No such host online. Online: \(machines.filter(\.online).map(\.id).joined(separator: ", "))")
                }
            }
            try await check()
            return plan(.create, (provider, title.isEmpty ? cwd : "\(title) · \(cwd)", host), prompt, key: [host, provider, cwd, prompt, title], check: check) { () async throws(DocumentNotesError) in
                let session = try await workspace.create(hostID: host, provider: provider, cwd: cwd, prompt: prompt, title: title)
                return ["result": "created", "sessionId": session.id]
            }

        case "resume_history_session":
            let id = try Self.text(args, "historyId")
            guard let found = foundHistory[id] else { throw Refusal(reason: "Unknown historyId. Call search_history_sessions first.") }
            guard AxonHistoryResumeValidator.isValidResumeCommand(for: found) else { throw Refusal(reason: "The command to resume it is not safe.") }
            let check: @MainActor () async throws -> Void = {
                let overview = try await workspace.overview()
                guard overview.machines.contains(where: { $0.id == found.hostId && $0.online }) else { throw Refusal(reason: "The host is offline.") }
                if let key = found.activePaneKey, let session = overview.sessions.first(where: { $0.paneKey == key }) {
                    throw Refusal(reason: "It is running already, as session \(session.id). Use focus_session.")
                }
            }
            try await check()
            return plan(.resume, (found.provider.rawValue, found.displayTitle, found.hostId), found.cwd, key: [id], check: check) { () async throws(DocumentNotesError) in
                _ = try await workspace.resume(found)
                return ["result": "resumed. It shows up in list_sessions after a moment."]
            }

        case "resolve_approval":
            let id = try Self.text(args, "permId")
            guard let allow = args["allow"] as? Bool else { throw Refusal(reason: "allow must be true or false.") }
            let session = try await session(args)
            guard let (seen, input) = seenApprovals[id], seen.sessionId == session.id else {
                throw Refusal(reason: "This approval has not been looked at. Call get_session_progress first and tell the user what it is about.")
            }
            guard moment.input > input else {
                throw Refusal(reason: "The user has not answered yet. Say what it is about, ask, and wait for the answer.")
            }
            let command = seen.command.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = command.isEmpty ? seen.summary.trimmingCharacters(in: .whitespacesAndNewlines) : command
            guard !allow || Self.isAllVisible(text) else {
                throw Refusal(reason: "This can't be allowed by voice, as the user could not see all of it. Show the session with focus_session and let the user answer there.")
            }
            let check: @MainActor () async throws -> Void = {
                guard try await workspace.overview().approvals(of: session.id).contains(seen) else {
                    self.seenApprovals[id] = nil
                    throw Refusal(reason: "It is not waiting any more, or has changed. Call get_session_progress again.")
                }
            }
            try await check()
            return plan(allow ? .allow : .deny, title(session), text, key: [id], after: input, check: check) { () async throws(DocumentNotesError) in
                // However it ends, the model has to look again before the next answer.
                self.seenApprovals[id] = nil
                try await workspace.answer(seen, allow: allow)
                return ["result": allow ? "allowed" : "denied"]
            }

        default: return nil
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
                seenApprovals[approval.permId] = (approval, ledger.now.input)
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
            throw Refusal(reason: "This session is gone.")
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
