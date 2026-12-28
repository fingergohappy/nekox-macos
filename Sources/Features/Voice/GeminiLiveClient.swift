import Foundation

/// Waits until the connection is open.
private final class GeminiLiveOpening: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RealtimeVoiceError?, Never>?
    private var isSettled = false

    func wait(for task: URLSessionWebSocketTask, seconds: Double) async -> RealtimeVoiceError? {
        let timeout = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            self?.settle(.timedOut)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isTooLate = lock.withLock {
                    if !isSettled { self.continuation = continuation }
                    return isSettled
                }
                if isTooLate { continuation.resume(returning: .notConnected) } else { task.resume() }
            }
        } onCancel: {
            settle(.notConnected)
        }
    }

    func settle(_ error: RealtimeVoiceError?) {
        let waiting = lock.withLock {
            isSettled = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: error)
    }

    func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didOpenWithProtocol _: String?) {
        settle(nil)
    }

    func urlSession(_: URLSession, webSocketTask _: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        settle(.closed(code: code.rawValue, reason: String(decoding: reason ?? Data(), as: UTF8.self)))
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        // A refused handshake says why only in the status.
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        settle(status >= 400 ? .closed(code: status, reason: "") : .network((error as? URLError)?.errorCode ?? 0))
    }
}

actor GeminiLiveClient: RealtimeVoiceTransport {
    /// For an Axon that has a key and names no model.
    static let defaultModel = "gemini-4-live"

    private var session: URLSession?
    private var opening: GeminiLiveOpening?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    // MARK: - Messages

    /// The key goes into a header, as in Google's Python SDK. In the address it could end up in an error.
    static func request(apiKey: VoiceSecret) -> URLRequest? {
        guard !apiKey.isEmpty, let url = URL(
            string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        ) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(apiKey.value, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    static func normalizedModelPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = trimmed.isEmpty ? defaultModel : trimmed
        return model.hasPrefix("models/") ? model : "models/\(model)"
    }

    static func buildSetupPayload(_ config: RealtimeVoiceSessionConfig) -> [String: Any] {
        let model = normalizedModelPath(config.model)
        var setup: [String: Any] = [
            "model": model,
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": config.voiceName]]],
            ],
            "systemInstruction": ["parts": [["text": config.systemInstruction]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            // Without it a session ends after 15 minutes, and after 2 once it has seen an image.
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
        ]
        let handle = config.resumptionHandle ?? ""
        setup["sessionResumption"] = handle.isEmpty ? [String: Any]() : ["handle": handle]
        if !config.tools.isEmpty {
            // Newer models go on talking during a call by default, and then never say that the user has called it off. Those that
            // think for longer have no other way, and 3.1 always waits and does not know the setting.
            let isBlocking: Bool? = ["extended-thinking", "gemini-3.1-flash-live"].contains(where: model.contains) ? nil : true
            setup["tools"] = [["functionDeclarations": config.tools.map { $0.toGeminiDeclaration(isBlocking: isBlocking) }]]
        }
        return ["setup": setup]
    }

    static func buildAudioInputPayload(pcmData: Data, sampleRate: Int) -> [String: Any] {
        ["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=\(sampleRate)", "data": pcmData.base64EncodedString()]]]
    }

    static func buildTextInputPayload(_ text: String) -> [String: Any] {
        ["realtimeInput": ["text": text]]
    }

    static func buildImageInputPayload(_ image: RealtimeVoiceImage) -> [String: Any] {
        ["realtimeInput": ["video": ["mimeType": image.mimeType, "data": image.data.base64EncodedString()]]]
    }

    static func buildAudioEndPayload() -> [String: Any] {
        ["realtimeInput": ["audioStreamEnd": true]]
    }

    static func buildToolResponsePayload(_ responses: [RealtimeVoiceToolResponse]) -> [String: Any] {
        ["toolResponse": ["functionResponses": responses.map {
            ["id": $0.callId, "name": $0.name, "response": ["output": $0.outputDictionary()]]
        }]]
    }

    static func parseServerMessage(_ data: Data) -> [RealtimeVoiceEvent] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        if let error = root["error"] as? [String: Any] {
            return [.serverError(error["message"] as? String ?? "")]
        }
        var events: [RealtimeVoiceEvent] = []
        if root["setupComplete"] != nil { events.append(.ready) }

        if let content = root["serverContent"] as? [String: Any] {
            for part in (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] {
                if let inline = part["inlineData"] as? [String: Any],
                   (inline["mimeType"] as? String)?.lowercased().hasPrefix("audio/pcm") == true,
                   let encoded = inline["data"] as? String,
                   let pcm = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters), !pcm.isEmpty
                {
                    events.append(.audioChunk(pcm))
                }
                if let text = part["text"] as? String, !text.isEmpty, part["thought"] as? Bool != true {
                    events.append(.modelText(text))
                }
            }
            func transcript(_ key: String) -> String? {
                let text = (content[key] as? [String: Any])?["text"] as? String
                return text?.isEmpty == false ? text : nil
            }
            if let text = transcript("outputTranscription") { events.append(.outputTranscription(text)) }
            if content["interrupted"] as? Bool == true { events.append(.interrupted) }
            // The words that have interrupted the answer belong to what comes after it.
            if let text = transcript("inputTranscription") { events.append(.inputTranscription(text)) }
            if content["turnComplete"] as? Bool == true {
                events.append(content["interactionStatus"] as? String == "IN_PROGRESS" ? .turnPaused : .turnComplete)
            }
        }

        let calls = ((root["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] ?? []).compactMap { item -> RealtimeVoiceFunctionCall? in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let args = item["args"] as? [String: Any] ?? [:]
            return RealtimeVoiceFunctionCall(
                id: item["id"] as? String ?? UUID().uuidString,
                name: name,
                argsJSON: (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
            )
        }
        if !calls.isEmpty { events.append(.toolCall(calls)) }
        if let ids = (root["toolCallCancellation"] as? [String: Any])?["ids"] as? [String], !ids.isEmpty {
            events.append(.toolCallCancellation(ids))
        }

        if let update = root["sessionResumptionUpdate"] as? [String: Any] {
            // The server leaves out what is false or empty.
            if update["resumable"] as? Bool == true, let handle = update["newHandle"] as? String, !handle.isEmpty {
                events.append(.resumptionHandle(handle))
            } else {
                events.append(.resumptionInvalidated)
            }
        }
        if let goAway = root["goAway"] as? [String: Any] {
            events.append(.reconnectRequested(goAway["timeLeft"] as? String))
        }
        return events
    }

    // MARK: - Connection

    func connect(
        config: RealtimeVoiceSessionConfig,
        onEvent: @escaping @Sendable (RealtimeVoiceEvent) -> Void,
        onClose: @escaping @Sendable (RealtimeVoiceError) -> Void
    ) async throws(RealtimeVoiceError) {
        disconnect()
        guard let request = Self.request(apiKey: config.apiKey) else { throw .missingAPIKey }

        let opening = GeminiLiveOpening()
        let session = URLSession(configuration: .ephemeral, delegate: opening, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 << 20
        (self.opening, self.session, self.task) = (opening, session, task)

        let key = config.apiKey
        if let error = await opening.wait(for: task, seconds: 15) {
            // Not that of a later connection.
            if self.task === task { disconnect() }
            throw Self.cleaned(error, key)
        }
        guard self.task === task else { throw .notConnected }
        try await send(Self.buildSetupPayload(config))
        guard self.task === task else { throw .notConnected }

        receiveTask = Task {
            while !Task.isCancelled {
                let payload: Data
                do {
                    switch try await task.receive() {
                    case let .string(text): payload = Data(text.utf8)
                    case let .data(data): payload = data
                    @unknown default: continue
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    let code = task.closeCode.rawValue
                    onClose(Self.cleaned(
                        code > 0
                            ? .closed(code: code, reason: String(decoding: task.closeReason ?? Data(), as: UTF8.self))
                            : .network((error as? URLError)?.errorCode ?? 0),
                        key
                    ))
                    return
                }
                for event in Self.parseServerMessage(payload) {
                    if case let .serverError(message) = event {
                        onEvent(.serverError(key.removed(from: message)))
                    } else {
                        onEvent(event)
                    }
                }
            }
        }
    }

    private static func cleaned(_ error: RealtimeVoiceError, _ key: VoiceSecret) -> RealtimeVoiceError {
        guard case let .closed(code, reason) = error else { return error }
        return .closed(code: code, reason: String(key.removed(from: reason).prefix(200)))
    }

    func sendAudioPCM(_ pcmData: Data) async throws(RealtimeVoiceError) {
        try await send(Self.buildAudioInputPayload(pcmData: pcmData, sampleRate: Int(RealtimeVoiceAudioSpec.geminiLive.inputSampleRate)))
    }

    func sendAudioEnd() async throws(RealtimeVoiceError) {
        try await send(Self.buildAudioEndPayload())
    }

    func sendTextTurn(_ text: String) async throws(RealtimeVoiceError) {
        try await send(Self.buildTextInputPayload(text))
    }

    func sendImage(_ image: RealtimeVoiceImage) async throws(RealtimeVoiceError) {
        try await send(Self.buildImageInputPayload(image))
    }

    func sendToolResponses(_ responses: [RealtimeVoiceToolResponse]) async throws(RealtimeVoiceError) {
        try await send(Self.buildToolResponsePayload(responses))
    }

    func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        opening?.settle(.notConnected)
        opening = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func send(_ payload: [String: Any]) async throws(RealtimeVoiceError) {
        guard let task else { throw .notConnected }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        do {
            try await task.send(.string(String(decoding: data, as: UTF8.self)))
        } catch {
            throw .network((error as? URLError)?.errorCode ?? 0)
        }
    }
}
