import Foundation
@testable import Nekox
import XCTest

@MainActor
final class FakeVoiceWorkspace: VoiceWorkspace {
    var state = AxonOverview(
        machines: [.init(id: "ffl", online: true), .init(id: "mini", online: false)],
        sessions: [.make("s1", status: "running"), .make("s2", status: "idle")],
        pendingApprovals: [], pendingQuestions: []
    )
    var found: [AxonHistorySession] = []
    var error: DocumentNotesError?
    /// Holds what has begun until it is let go.
    var gate: CheckedContinuation<Void, Never>?
    var holds = false
    private(set) var log: [String] = []
    private(set) var messageIDs: [String] = []
    private(set) var focused: [String] = []

    var names: [String] { ["notes"] }
    var currentPaneKey: String? { "ffl:p-s1" }
    func name(of session: AxonOverview.Session) -> String { session.title }
    var holdsOverview = false
    private(set) var overviewGate: CheckedContinuation<Void, Never>?
    func overview() async throws -> AxonOverview {
        if holdsOverview { await withCheckedContinuation { overviewGate = $0 } }
        return state
    }
    func letGoOfOverview() {
        let gate = overviewGate
        overviewGate = nil
        gate?.resume()
    }
    func conversation(sessionID _: String) async throws -> [AxonChatItem] { [] }
    func diff(sessionID _: String) async throws -> AxonDiff {
        AxonDiff(isGitRepo: true, branch: "main", additions: 3, deletions: 1, files: [.init(path: "a.swift", additions: 3, deletions: 1)])
    }
    func history(_: AxonHistorySessionsQuery) async throws -> [AxonHistorySession] { found }
    func focus(paneKey: String) -> Bool {
        focused.append(paneKey)
        return true
    }

    private func act(_ text: String) async throws(DocumentNotesError) {
        log.append(text)
        if holds { await withCheckedContinuation { gate = $0 } }
        if let error { throw error }
    }

    func send(_ text: String, to sessionID: String, messageID: String) async throws(DocumentNotesError) -> Bool {
        messageIDs.append(messageID)
        try await act("send \(sessionID) \(text)")
        return true
    }
    func sendNow(sessionID: String, queueItemID: String?) async throws(DocumentNotesError) { try await act("now \(sessionID) \(queueItemID ?? "-")") }
    func interrupt(sessionID: String) async throws(DocumentNotesError) { try await act("interrupt \(sessionID)") }
    func answer(_ approval: AxonOverview.Approval, allow: Bool) async throws(DocumentNotesError) { try await act("\(allow ? "allow" : "deny") \(approval.permId)") }
    func create(hostID: String, provider: String, cwd: String, prompt _: String, title _: String) async throws(DocumentNotesError) -> AxonOverview.Session {
        try await act("create \(hostID) \(provider) \(cwd)")
        return .make("new", status: "running")
    }
    func resume(_ session: AxonHistorySession) async throws(DocumentNotesError) -> String {
        try await act("resume \(session.id)")
        return "ffl:p-new"
    }
}

extension AxonOverview.Session {
    static func make(_ id: String, status: String, queue: [AxonOverview.QueuedPrompt] = []) -> Self {
        .init(
            id: id, title: "agent \(id)", provider: "claude", machineId: "ffl", paneId: "p-\(id)", cwd: "/code", status: status, preview: "",
            supportsSendNow: false, queue: queue
        )
    }
}

final class FakeVoiceTransport: RealtimeVoiceTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var onEvent: (@Sendable (RealtimeVoiceEvent) -> Void)?
    private var onClose: (@Sendable (RealtimeVoiceError) -> Void)?
    private var items: [String] = []
    private var responses: [[RealtimeVoiceToolResponse]] = []
    private var used: RealtimeVoiceSessionConfig?
    var error: RealtimeVoiceError?

    var sent: [String] { lock.withLock { items } }
    var config: RealtimeVoiceSessionConfig? { lock.withLock { used } }
    /// Those of one message together.
    var answers: [[RealtimeVoiceToolResponse]] { lock.withLock { responses } }
    var isDisconnected: Bool { sent.contains("disconnect") }
    private func add(_ text: String) { lock.withLock { items.append(text) } }

    func emit(_ events: RealtimeVoiceEvent...) { for event in events { lock.withLock { onEvent }?(event) } }
    func close(_ error: RealtimeVoiceError = .network(-1005)) { lock.withLock { onClose }?(error) }

    func connect(
        config: RealtimeVoiceSessionConfig, onEvent: @escaping @Sendable (RealtimeVoiceEvent) -> Void,
        onClose: @escaping @Sendable (RealtimeVoiceError) -> Void
    ) async throws(RealtimeVoiceError) {
        lock.withLock { (self.onEvent, self.onClose, used) = (onEvent, onClose, config) }
        if let error { throw error }
    }
    func sendAudioPCM(_ pcmData: Data) async throws(RealtimeVoiceError) { add("audio \(pcmData.count)") }
    func sendAudioEnd() async throws(RealtimeVoiceError) { add("end") }
    func sendTextTurn(_ text: String) async throws(RealtimeVoiceError) { add("text \(text)") }
    func sendImage(_ image: RealtimeVoiceImage) async throws(RealtimeVoiceError) { add("image \(image.mimeType)") }
    func sendToolResponses(_ responses: [RealtimeVoiceToolResponse]) async throws(RealtimeVoiceError) {
        lock.withLock { self.responses.append(responses) }
        for response in responses { add("tool \(response.callId) \(response.outputDictionary().keys.sorted().joined(separator: ","))") }
    }
    func disconnect() async { add("disconnect") }
}

@MainActor
final class FakeVoiceAudio: VoiceAudio {
    var microphone = VoiceMicrophone.ready(cancelsEcho: true)
    private(set) var log: [String] = []
    private(set) var isOpen = false
    private(set) var uplink: (@Sendable (VoiceUplink) -> Void)?
    private(set) var onEvent: (@MainActor (VoiceAudioEvent) -> Void)?

    func start(isMuted: Bool, uplink: @escaping @Sendable (VoiceUplink) -> Void, onEvent: @escaping @MainActor (VoiceAudioEvent) -> Void) {
        log.append(isMuted ? "start muted" : "start")
        isOpen = true
        (self.uplink, self.onEvent) = (uplink, onEvent)
        onEvent(.microphone(microphone))
    }
    func play(_ pcm: Data) {
        log.append("play \(pcm.count)")
        onEvent?(.playing(true))
    }
    func stopPlaying() {
        log.append("silence")
        onEvent?(.playing(false))
    }
    func setMuted(_ muted: Bool) { log.append(muted ? "mute" : "unmute") }
    func setHeld(_ held: Bool) { log.append(held ? "hold" : "let go") }
    var hasSpeech = false
    func hasSpeech(since _: Double) -> Bool { hasSpeech }
    func stop() {
        if isOpen { log.append("stop") }
        isOpen = false
    }
}

@MainActor
func waitUntil(_ what: String = "", seconds: Double = 3, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        guard Date() < end else { return XCTFail("never happened: \(what)", file: file, line: line) }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// The server has saved everything up to here. What is said before the controller knows would count as saved too.
@MainActor
func saved(_ controller: VoiceController, _ transport: FakeVoiceTransport) async {
    transport.emit(.resumptionHandle("h1"), .outputTranscription("saved"))
    await waitUntil("saved") { controller.spoken == "saved" }
}
