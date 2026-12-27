import Foundation
@testable import Nekox
import XCTest

private final class AxonStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (status: Int, body: String)?
    nonisolated(unsafe) static var requests: [(path: String, body: [String: String])] = []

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
        Self.requests.append((request.url?.path ?? "", (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]))
        guard let answer = Self.answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AxonPromptTests: XCTestCase {
    func testWhatGoesToAxonAndWhatItsAnswersMean() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AxonStub.self]
        let endpoint = AxonEndpoint.remote(baseURL: URL(string: "http://127.0.0.1:1")!, token: "t", deviceID: "d")
        let client = AxonControlClient(endpoint: endpoint, session: URLSession(configuration: configuration))
        AxonStub.requests = []
        func send() async -> Result<Bool, DocumentNotesError> {
            do throws(DocumentNotesError) { return try await .success(client.sendPrompt(sessionID: "h:s-1", text: "text", messageID: "m-1")) } catch { return .failure(error) }
        }
        for (applied, isThere) in [("sent", true), ("queued", false)] {
            AxonStub.answer = (200, #"{"session":{},"queuedItem":null,"deliveryApplied":"\#(applied)"}"#)
            let result = await send()
            XCTAssertEqual(result, .success(isThere))
        }
        XCTAssertEqual(AxonStub.requests.first?.path, "/v1/sessions/h:s-1/prompt")
        // Not "terminal": Axon forgets those, and would deliver the message again.
        XCTAssertEqual(AxonStub.requests.first?.body, ["text": "text", "delivery": "auto", "origin": "iphone", "messageId": "m-1"])

        let error = #"{"error":{"code":"x","message":"why"}}"#
        for code in [400, 404, 409, 413] {
            AxonStub.answer = (code, error)
            let result = await send()
            XCTAssertEqual(result, .failure(.refused("why")))
        }
        // From here on it can have arrived.
        for code in [408, 500, 502, 503] {
            AxonStub.answer = (code, error)
            let result = await send()
            XCTAssertEqual(result, .failure(.unclear("why")))
        }
        AxonStub.answer = nil
        guard case .failure(.unclear) = await send() else { return XCTFail("the connection was lost on the way") }
        XCTAssertEqual(AxonControlClient.promptError(AxonTransportError.connectFailed(errno: 2, path: "/x")), .refused(AxonTransportError.connectFailed(errno: 2, path: "/x").localizedDescription))
        XCTAssertEqual(AxonControlClient.promptError(AxonTransportError.timeout(30)), .unclear(AxonTransportError.timeout(30).localizedDescription))
    }
}
