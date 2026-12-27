import Foundation
@testable import Nekox
import XCTest

private final class VoiceAxonStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer = (status: 200, body: "{}")
    nonisolated(unsafe) static var requests: [(line: String, body: NSDictionary)] = []

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary ?? [:]
        Self.requests.append(("\(request.httpMethod ?? "") \(request.url?.path ?? "")", body))
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.answer.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AxonVoiceTests: XCTestCase {
    private var client: AxonControlClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceAxonStub.self]
        let endpoint = AxonEndpoint.remote(baseURL: URL(string: "http://127.0.0.1:1")!, token: "t", deviceID: "d")
        return AxonControlClient(endpoint: endpoint, session: URLSession(configuration: configuration))
    }

    private static let session = #"""
    {"id":"ffl:s-1","title":"notes","shortTitle":"","provider":"claude","machineId":"ffl","paneId":"p-1","cwd":"/code","status":"running",
    "preview":"","unreadCount":0,"supportsSendNow":true,"queue":[{"id":"q1","text":"later","createdAt":"2026-12-27T00:00:00Z"}]}
    """#

    override func setUp() {
        VoiceAxonStub.requests = []
        VoiceAxonStub.answer = (200, "{}")
    }

    func testTheKey() async throws {
        VoiceAxonStub.answer = (200, #"{"geminiApiKey":" secret ","geminiLiveModel":"m","openaiApiKey":"x"}"#)
        let config = try await client.voiceConfig()
        XCTAssertEqual(config, AxonVoiceConfig(geminiApiKey: "secret", geminiLiveModel: "m"))
        XCTAssertFalse("\(config)".contains("secret"))
        VoiceAxonStub.answer = (200, "{}")
        let empty = try await client.voiceConfig()
        XCTAssertTrue(empty.geminiApiKey.isEmpty)
        XCTAssertEqual(VoiceAxonStub.requests.first?.line, "GET /v1/voice/config")
    }

    func testTheOverview() async throws {
        VoiceAxonStub.answer = (200, """
        {"machines":[{"id":"ffl","name":"ffl","os":"linux","online":true}],"sessions":[\(Self.session)],
        "pendingApprovals":[{"permId":"p","sessionId":"ffl:s-1","command":"ls","summary":"Bash","screenTail":"","status":"pending"},
        {"permId":"old","sessionId":"ffl:s-1","command":"ls","summary":"","screenTail":"","status":"approved"}],
        "pendingQuestions":[{"askId":"a","sessionId":"ffl:s-1","title":"","questions":[{"question":"Which?","options":[]}]}]}
        """)
        let overview = try await client.overview()
        XCTAssertEqual(overview.session("ffl:s-1")?.paneKey, "ffl:p-1")
        XCTAssertEqual(overview.session("ffl:s-1")?.queue, [.init(id: "q1", text: "later")])
        XCTAssertEqual(overview.approvals(of: "ffl:s-1").map(\.permId), ["p"])
        XCTAssertEqual(overview.pendingQuestions.first?.questions.first?.question, "Which?")
    }

    func testWhatChangesSomething() async throws {
        let client = client
        try await client.sendNow(sessionID: "ffl:s-1", queueItemID: "q1")
        try await client.answerApproval(sessionID: "ffl:s-1", permID: "p", allow: false)
        try await client.interrupt(sessionID: "ffl:s-1")
        VoiceAxonStub.answer = (201, #"{"session":\#(Self.session)}"#)
        let session = try await client.startAgent(hostID: "ffl", provider: "claude", cwd: "/code", prompt: "go", title: "notes")
        XCTAssertEqual(session.id, "ffl:s-1")
        XCTAssertEqual(VoiceAxonStub.requests.map(\.line), [
            "POST /v1/sessions/ffl:s-1/send-now", "POST /v1/sessions/ffl:s-1/approve", "POST /v1/sessions/ffl:s-1/keys", "POST /v1/sessions",
        ])
        XCTAssertEqual(VoiceAxonStub.requests.map(\.body), [
            ["queueItemId": "q1"], ["permId": "p", "decision": "deny"], ["keys": ["Esc"]],
            ["machineId": "ffl", "provider": "claude", "cwd": "/code", "initialPrompt": "go", "title": "notes"],
        ])
    }

    func testWhetherItMayHaveHappened() async {
        let client = client
        for (status, isRefused) in [(404, true), (500, false)] {
            VoiceAxonStub.answer = (status, #"{"error":{"code":"x","message":"why"}}"#)
            do throws(DocumentNotesError) {
                try await client.interrupt(sessionID: "s")
                XCTFail("\(status)")
            } catch {
                XCTAssertEqual(error, isRefused ? .refused("why") : .unclear("why"))
            }
        }
    }
}
