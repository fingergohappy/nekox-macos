import AVFoundation
@testable import Nekox
import XCTest

/// The first ones are from the iOS app.
final class VoiceTransportTests: XCTestCase {
    private func config(
        model: String = "gemini-4-live", tools: [RealtimeVoiceToolSpec] = [], handle: String? = nil
    ) -> RealtimeVoiceSessionConfig {
        RealtimeVoiceSessionConfig(
            apiKey: VoiceSecret("test key+1"), model: model, voiceName: "Charon", systemInstruction: "Be short",
            tools: tools, resumptionHandle: handle
        )
    }

    private func setup(_ config: RealtimeVoiceSessionConfig) throws -> [String: Any] {
        try XCTUnwrap(GeminiLiveClient.buildSetupPayload(config)["setup"] as? [String: Any])
    }

    func testModelNames() {
        XCTAssertEqual(GeminiLiveClient.normalizedModelPath(" gemini-live-1 "), "models/gemini-live-1")
        XCTAssertEqual(GeminiLiveClient.normalizedModelPath("models/x"), "models/x")
        XCTAssertEqual(GeminiLiveClient.normalizedModelPath(""), "models/\(GeminiLiveClient.defaultModel)")
    }

    func testTheKeyIsNeverPrinted() throws {
        let config = config()
        let request = try XCTUnwrap(GeminiLiveClient.request(apiKey: config.apiKey))
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test key+1")
        XCTAssertFalse(try XCTUnwrap(request.url).absoluteString.contains("test"))
        var dumped = ""
        dump(config, to: &dumped)
        for text in ["\(config)", String(reflecting: config), dumped] { XCTAssertFalse(text.contains("test key+1"), text) }
        XCTAssertEqual(
            config.apiKey.removed(from: "bad test key+1 at wss://host/x?key=test%20key%2B1 now"),
            "bad ••• at … now"
        )
        XCTAssertNil(GeminiLiveClient.request(apiKey: VoiceSecret(" ")))
    }

    func testSetup() throws {
        let tool = RealtimeVoiceToolSpec(
            name: "send", description: "Sends", parameters: [.init(name: "text", type: .string, description: "What")], required: ["text"]
        )
        var setup = try setup(config(tools: [tool], handle: "h1"))
        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")
        XCTAssertEqual((setup["generationConfig"] as? [String: Any])?["responseModalities"] as? [String], ["AUDIO"])
        XCTAssertEqual((setup["sessionResumption"] as? [String: String]), ["handle": "h1"])
        XCTAssertNotNil(setup["contextWindowCompression"])
        let declarations = try XCTUnwrap((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertEqual(declarations.first?["behavior"] as? String, "BLOCKING")
        XCTAssertEqual((declarations.first?["parameters"] as? [String: Any])?["required"] as? [String], ["text"])

        setup = try self.setup(config(model: "gemini-3.1-flash-live-preview", tools: [tool]))
        XCTAssertNil((setup["tools"] as? [[String: [[String: Any]]]])?.first?["functionDeclarations"]?.first?["behavior"])
        setup = try self.setup(config(model: "gemini-3.8-live-extended-thinking", tools: [tool]))
        XCTAssertEqual((setup["sessionResumption"] as? [String: String]), [:])
        XCTAssertNil((setup["tools"] as? [[String: [[String: Any]]]])?.first?["functionDeclarations"]?.first?["behavior"])
    }

    func testWhatIsSent() throws {
        func input(_ payload: [String: Any]) throws -> NSDictionary { try XCTUnwrap(payload["realtimeInput"] as? NSDictionary) }
        let data = Data([1, 2, 3, 4])
        let base64 = data.base64EncodedString()
        XCTAssertEqual(
            try input(GeminiLiveClient.buildAudioInputPayload(pcmData: data, sampleRate: 16_000)),
            ["audio": ["mimeType": "audio/pcm;rate=16000", "data": base64]]
        )
        XCTAssertEqual(try input(GeminiLiveClient.buildTextInputPayload("你好")), ["text": "你好"])
        XCTAssertEqual(
            try input(GeminiLiveClient.buildImageInputPayload(.init(data: data, mimeType: "image/jpeg"))),
            ["video": ["mimeType": "image/jpeg", "data": base64]]
        )
        XCTAssertEqual(try input(GeminiLiveClient.buildAudioEndPayload()), ["audioStreamEnd": true])
    }

    func testWhatTheServerSays() {
        func events(_ json: String) -> [RealtimeVoiceEvent] { GeminiLiveClient.parseServerMessage(Data(json.utf8)) }
        XCTAssertEqual(events(#"{"setupComplete":{}}"#), [.ready])
        // The base64 can come in lines.
        XCTAssertEqual(
            events(#"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"EAAg\nADAA"}}]},"outputTranscription":{"text":"Hi"},"turnComplete":true}}"#),
            [.audioChunk(Data([0x10, 0, 0x20, 0, 0x30, 0])), .outputTranscription("Hi"), .turnComplete]
        )
        XCTAssertEqual(events(#"{"serverContent":{"turnComplete":true,"interactionStatus":"IDLE"}}"#), [.turnComplete])
        XCTAssertEqual(events(#"{"serverContent":{"turnComplete":true,"interactionStatus":"IN_PROGRESS"}}"#), [.turnPaused])
        XCTAssertEqual(events(#"{"sessionResumptionUpdate":{"newHandle":"h"}}"#), [.resumptionInvalidated])
        XCTAssertEqual(events(#"{"serverContent":{"interrupted":true,"inputTranscription":{"text":"stop"}}}"#), [.interrupted, .inputTranscription("stop")])
        XCTAssertEqual(
            events(#"{"toolCall":{"functionCalls":[{"id":"a","name":"list_sessions"}]}}"#),
            [.toolCall([.init(id: "a", name: "list_sessions", argsJSON: Data("{}".utf8))])]
        )
        XCTAssertEqual(events(#"{"toolCallCancellation":{"ids":["a"]}}"#), [.toolCallCancellation(["a"])])
        XCTAssertEqual(events(#"{"sessionResumptionUpdate":{"newHandle":"h","resumable":true}}"#), [.resumptionHandle("h")])
        XCTAssertEqual(events(#"{"sessionResumptionUpdate":{"newHandle":"h","resumable":false}}"#), [.resumptionInvalidated])
        XCTAssertEqual(events(#"{"sessionResumptionUpdate":{}}"#), [.resumptionInvalidated])
        XCTAssertEqual(events(#"{"goAway":{"timeLeft":"9s"}}"#), [.reconnectRequested("9s")])
        XCTAssertEqual(events(#"{"error":{"message":"quota"}}"#), [.serverError("quota")])
        XCTAssertEqual(events("nonsense"), [])
    }
}
