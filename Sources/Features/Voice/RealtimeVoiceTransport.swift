import Foundation

// Copied from the iOS app, where the same names are in use. What only one of the two needs is left out here.

/// A key of the user. It stays out of whatever prints or logs a value that contains it.
struct VoiceSecret: Sendable, Equatable, Decodable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String

    init(_ value: String) { self.value = value.trimmingCharacters(in: .whitespacesAndNewlines) }
    init(from decoder: any Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }

    var isEmpty: Bool { value.isEmpty }
    var description: String { "•••" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }

    /// The text without the key and without any address.
    func removed(from text: String) -> String {
        var text = text
        if !value.isEmpty {
            for form in [value, AxonControlClient.escapeQueryValue(value)] { text = text.replacingOccurrences(of: form, with: "•••") }
        }
        return text.replacingOccurrences(of: #"\b(wss?|https?)://\S+"#, with: "…", options: .regularExpression)
    }
}

struct RealtimeVoiceAudioSpec: Equatable, Sendable {
    let inputSampleRate: Double
    let outputSampleRate: Double

    static let geminiLive = RealtimeVoiceAudioSpec(inputSampleRate: 16_000, outputSampleRate: 24_000)
}

enum RealtimeVoiceParamType: String, Equatable, Sendable {
    case string
    case integer
    case boolean
}

struct RealtimeVoiceToolParam: Equatable, Sendable {
    let name: String
    let type: RealtimeVoiceParamType
    let description: String
}

struct RealtimeVoiceToolSpec: Equatable, Sendable {
    let name: String
    let description: String
    var parameters: [RealtimeVoiceToolParam] = []
    var required: [String] = []

    /// `isBlocking` is nil for a model that takes no such setting.
    func toGeminiDeclaration(isBlocking: Bool? = nil) -> [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = ["type": parameter.type.rawValue.uppercased(), "description": parameter.description]
        }
        var schema: [String: Any] = ["type": "OBJECT", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        var declaration: [String: Any] = ["name": name, "description": description, "parameters": schema]
        if let isBlocking { declaration["behavior"] = isBlocking ? "BLOCKING" : "NON_BLOCKING" }
        return declaration
    }
}

struct RealtimeVoiceFunctionCall: Equatable, Sendable {
    let id: String
    let name: String
    let argsJSON: Data

    func argsDictionary() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: argsJSON) as? [String: Any]) ?? [:]
    }
}

struct RealtimeVoiceToolResponse: Equatable, Sendable {
    let callId: String
    let name: String
    let outputJSON: Data

    init(callId: String, name: String, outputDictionary: [String: Any]) {
        self.callId = callId
        self.name = name
        outputJSON = (try? JSONSerialization.data(withJSONObject: outputDictionary)) ?? Data("{}".utf8)
    }

    func outputDictionary() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: outputJSON) as? [String: Any]) ?? [:]
    }
}

struct RealtimeVoiceSessionConfig: Sendable {
    let apiKey: VoiceSecret
    let model: String
    let voiceName: String
    let systemInstruction: String
    let tools: [RealtimeVoiceToolSpec]
    let resumptionHandle: String?
}

enum RealtimeVoiceEvent: Sendable, Equatable {
    case ready
    case audioChunk(Data)
    case modelText(String)
    case inputTranscription(String)
    case outputTranscription(String)
    case interrupted
    case turnComplete
    /// The end of a turn after which the model still thinks or works, and will say more.
    case turnPaused
    case toolCall([RealtimeVoiceFunctionCall])
    case toolCallCancellation([String])
    case resumptionHandle(String)
    /// The session can't be resumed from where it is right now, such as in the middle of an answer.
    case resumptionInvalidated
    /// The server is about to close the connection.
    case reconnectRequested(String?)
    case serverError(String)
}

enum RealtimeVoiceError: Error, Sendable, Equatable {
    case missingAPIKey
    case notConnected
    case timedOut
    /// The code of a `URLError`. Its other contents can name the address.
    case network(Int)
    case closed(code: Int, reason: String)

    @MainActor var message: String {
        switch self {
        case .missingAPIKey: L10n.s("Axon 上没有配置 Gemini key", "No Gemini key is set in Axon")
        case .notConnected: L10n.s("没有连上 Gemini", "Not connected to Gemini")
        case .timedOut: L10n.s("连接 Gemini 超时", "Gemini did not answer in time")
        case let .network(code): L10n.s("连不上 Gemini（\(code)）", "Can't reach Gemini (\(code))")
        case let .closed(code, reason):
            L10n.s("Gemini 断开了连接（\(code)）", "Gemini closed the connection (\(code))") + (reason.isEmpty ? "" : L10n.s("：", ": ") + reason)
        }
    }
}

struct RealtimeVoiceImage: Sendable, Equatable {
    let data: Data
    /// JPEG or PNG.
    let mimeType: String
}

protocol RealtimeVoiceTransport: Sendable {
    func connect(
        config: RealtimeVoiceSessionConfig,
        onEvent: @escaping @Sendable (RealtimeVoiceEvent) -> Void,
        onClose: @escaping @Sendable (RealtimeVoiceError) -> Void
    ) async throws(RealtimeVoiceError)
    func sendAudioPCM(_ pcmData: Data) async throws(RealtimeVoiceError)
    /// The user has finished speaking, and no more sound comes for now.
    func sendAudioEnd() async throws(RealtimeVoiceError)
    func sendTextTurn(_ text: String) async throws(RealtimeVoiceError)
    /// The model looks at one image a second at most.
    func sendImage(_ image: RealtimeVoiceImage) async throws(RealtimeVoiceError)
    func sendToolResponses(_ responses: [RealtimeVoiceToolResponse]) async throws(RealtimeVoiceError)
    func disconnect() async
}
