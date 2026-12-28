import Foundation

struct AxonVoiceConfig: Decodable, Sendable, Equatable {
    var geminiApiKey: VoiceSecret
    var geminiLiveModel: String

    private enum CodingKeys: String, CodingKey { case geminiApiKey, geminiLiveModel }

    init(geminiApiKey: String, geminiLiveModel: String = "") {
        self.geminiApiKey = VoiceSecret(geminiApiKey)
        self.geminiLiveModel = geminiLiveModel
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        geminiApiKey = try c.decodeIfPresent(VoiceSecret.self, forKey: .geminiApiKey) ?? VoiceSecret("")
        geminiLiveModel = try c.decodeIfPresent(String.self, forKey: .geminiLiveModel) ?? ""
    }
}

/// The agents of all hosts and what they ask, at one moment.
struct AxonOverview: Decodable, Sendable, Equatable {
    struct Machine: Decodable, Sendable, Equatable {
        var id: String
        var online: Bool
    }

    struct QueuedPrompt: Decodable, Sendable, Equatable {
        var id, text: String
    }

    struct Session: Decodable, Sendable, Equatable {
        var id, title, provider, machineId, paneId, cwd, status, preview: String
        var supportsSendNow: Bool
        var queue: [QueuedPrompt]

        var paneKey: String { "\(machineId):\(paneId)" }
        var isRunning: Bool { status == "running" }
    }

    struct Approval: Decodable, Sendable, Equatable {
        var permId, sessionId, command, summary, status: String
    }

    struct Question: Decodable, Sendable, Equatable {
        struct Item: Decodable, Sendable, Equatable { var question: String }
        var sessionId: String
        var questions: [Item]
    }

    var machines: [Machine]
    var sessions: [Session]
    var pendingApprovals: [Approval]
    var pendingQuestions: [Question]

    func session(_ id: String) -> Session? { sessions.first { $0.id == id } }
    func approvals(of sessionID: String) -> [Approval] { pendingApprovals.filter { $0.sessionId == sessionID && $0.status == "pending" } }
}

struct AxonDiff: Decodable, Sendable, Equatable {
    struct File: Decodable, Sendable, Equatable {
        var path: String
        var additions, deletions: Int
    }

    var isGitRepo: Bool
    var branch: String
    var additions, deletions: Int
    var files: [File]
}

extension AxonControlClient {
    func voiceConfig() async throws -> AxonVoiceConfig {
        try await getJSON(AxonVoiceConfig.self, pathAndQuery: "/v1/voice/config", timeoutSeconds: Self.pollingTimeoutSeconds)
    }

    func overview(timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds) async throws -> AxonOverview {
        try await getJSON(AxonOverview.self, pathAndQuery: "/v1/bootstrap", timeoutSeconds: timeoutSeconds)
    }

    func diff(sessionID: String) async throws -> AxonDiff {
        try await getJSON(AxonDiff.self, pathAndQuery: "/v1/sessions/\(Self.escapePathSegment(sessionID))/diff")
    }

    // What changes something says whether it is known not to have happened, the way `sendPrompt` does.

    /// Takes this one out of the queue and gives it to the agent. Without one, the agent hurries with what it has been given.
    func sendNow(sessionID: String, queueItemID: String?) async throws(DocumentNotesError) {
        struct Body: Encodable { let queueItemId: String? }
        try await change("/v1/sessions/\(Self.escapePathSegment(sessionID))/send-now", Body(queueItemId: queueItemID))
    }

    /// Esc, which also says no to a question. So only for an agent that is at work.
    func interrupt(sessionID: String) async throws(DocumentNotesError) {
        struct Body: Encodable { let keys: [String] }
        try await change("/v1/sessions/\(Self.escapePathSegment(sessionID))/keys", Body(keys: ["Esc"]))
    }

    func answerApproval(sessionID: String, permID: String, allow: Bool) async throws(DocumentNotesError) {
        struct Body: Encodable { let permId, decision: String }
        try await change("/v1/sessions/\(Self.escapePathSegment(sessionID))/approve", Body(permId: permID, decision: allow ? "allow" : "deny"))
    }

    /// Starts an agent in a new window, the way the phone does.
    func startAgent(hostID: String, provider: String, cwd: String, prompt: String, title: String) async throws(DocumentNotesError) -> AxonOverview.Session {
        struct Body: Encodable { let machineId, provider, cwd, initialPrompt, title: String }
        struct Reply: Decodable { let session: AxonOverview.Session }
        let data = try await change("/v1/sessions", Body(machineId: hostID, provider: provider, cwd: cwd, initialPrompt: prompt, title: title))
        do { return try JSONDecoder().decode(Reply.self, from: data).session } catch { throw Self.promptError(error) }
    }

    @discardableResult
    private func change(_ path: String, _ body: some Encodable) async throws(DocumentNotesError) -> Data {
        do {
            return try await sendJSON(method: "POST", pathAndQuery: path, body: body, timeoutSeconds: Self.promptTimeoutSeconds)
        } catch {
            throw Self.promptError(error)
        }
    }
}
