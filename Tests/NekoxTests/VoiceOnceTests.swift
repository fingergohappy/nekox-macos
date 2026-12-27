@testable import Nekox
import XCTest

/// Nothing is done twice, and nothing that the user has stopped comes back without a new word of the user.
@MainActor
final class VoiceOnceTests: XCTestCase {
    private final class Preview: @unchecked Sendable { var seconds = 0.0 }

    private let workspace = FakeVoiceWorkspace()
    private let audio = FakeVoiceAudio()
    private let preview = Preview()
    private var transports: [FakeVoiceTransport] = []
    private var transport: FakeVoiceTransport { transports[transports.count - 1] }

    private func started() async -> VoiceController {
        let controller = VoiceController(
            workspace: workspace, config: { AxonVoiceConfig(geminiApiKey: "k", geminiLiveModel: "m") }, audio: audio,
            tools: VoiceTools(workspace: workspace, wait: { [preview] _ in try await Task.sleep(for: .seconds(preview.seconds)) }),
            makeTransport: { [unowned self] in
                transports.append(FakeVoiceTransport())
                return transport
            },
            timing: .init(idle: 60, backoff: [0.01, 0.01, 0.01], stable: 0)
        )
        controller.start()
        await ready()
        transport.emit(.resumptionHandle("h1"))
        return controller
    }

    private func ready(_ count: Int = 1) async {
        await waitUntil("connection \(count)") { transports.count == count && transport.config != nil }
        transport.emit(.ready)
        try? await Task.sleep(for: .milliseconds(30))
    }

    private func reconnected() async {
        let count = transports.count + 1
        transport.close()
        await ready(count)
    }

    /// With `words` nil it is only a noise.
    private func say(_ words: String?) async {
        let count = transport.sent.count
        audio.uplink?(.audio(Data(count: 2)))
        audio.uplink?(.end)
        await waitUntil("said") { transport.sent.count >= count + 2 }
        if let words { transport.emit(.inputTranscription(words)) }
    }

    private func call(_ id: String, _ name: String = "send_to_session", _ args: [String: Any] = ["message": "go"]) -> RealtimeVoiceFunctionCall {
        let args = args.merging(["sessionId": "s1"]) { $1 }
        return .init(id: id, name: name, argsJSON: (try? JSONSerialization.data(withJSONObject: args)) ?? Data())
    }

    private func output(_ id: String) async -> [String: Any] {
        await waitUntil("answer to \(id)") { transport.answers.joined().contains { $0.callId == id } }
        return transport.answers.joined().first { $0.callId == id }?.outputDictionary() ?? [:]
    }

    // MARK: - Stopped

    func testWhatTheUserStoppedDoesNotComeBackWithTheNextConnection() async {
        preview.seconds = 30
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        await waitUntil { controller.tools.action != nil }
        controller.tools.callOff()
        _ = await output("a")
        preview.seconds = 0
        await reconnected()
        XCTAssertEqual(transport.sent, [], "the words that led to it are not said again")
        transport.emit(.toolCall([call("b")]))
        let again = await output("b")
        XCTAssertNotNil(again["cancelled"])
        // Not in other words either.
        transport.emit(.toolCall([call("c", "send_to_session", ["message": "go!"])]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, [])

        await say("send it after all")
        transport.emit(.toolCall([call("d")]))
        _ = await output("d")
        XCTAssertEqual(workspace.log, ["send s1 go"])
    }

    func testANoiseIsNoReasonToTryAgain() async {
        preview.seconds = 30
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        await waitUntil { controller.tools.action != nil }
        controller.tools.callOff()
        _ = await output("a")
        preview.seconds = 0
        await say(nil)
        transport.emit(.toolCall([call("b")]))
        _ = await output("b")
        transport.emit(.inputTranscription("<noise>"), .toolCall([call("c", "send_to_session", ["message": "go!"])]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, [])
    }

    func testWhoeverSpeaksOverAnActionCanAskForAnother() async {
        preview.seconds = 30
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        await waitUntil { controller.tools.action != nil }
        await say("no, stop")
        transport.emit(.interrupted, .toolCallCancellation(["a"]))
        await waitUntil { controller.tools.action == nil }
        preview.seconds = 0
        transport.emit(.toolCall([call("b", "send_to_session", ["message": "stop"])]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["send s1 stop"])
        await say("and now the first")
        transport.emit(.toolCall([call("c")]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, ["send s1 stop", "send s1 go"])
        XCTAssertFalse(transport.answers.joined().contains { $0.callId == "a" })
    }

    func testAWithdrawalCanTakeAMoment() async {
        preview.seconds = 30
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        await waitUntil { controller.tools.action != nil }
        transport.emit(.interrupted)
        try? await Task.sleep(for: .milliseconds(500))
        transport.emit(.toolCallCancellation(["a"]))
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(transport.answers.isEmpty, "it has been taken back")
        XCTAssertEqual(workspace.log, [])
    }

    // MARK: - Twice

    func testTheSameCallTwiceInOneMessageIsDoneOnceAndAnsweredTogether() async {
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a"), call("b"), call("c", "list_sessions")]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertEqual(transport.answers.map { $0.map(\.callId) }, [["a", "b", "c"]])
        XCTAssertTrue(controller.isActive)
    }

    func testASecondCallBeforeTheAnswerToTheFirstIsNotDone() async {
        _ = await started()
        await say("send go")
        workspace.holds = true
        transport.emit(.toolCall([call("a")]))
        await waitUntil { workspace.gate != nil }
        transport.emit(.toolCall([call("b")]))
        try? await Task.sleep(for: .milliseconds(30))
        workspace.holds = false
        workspace.gate?.resume()
        let second = await output("b")
        XCTAssertNotNil(second["alreadyDone"])
        XCTAssertEqual(workspace.log, ["send s1 go"])
    }

    func testALateHandleDoesNotForgetWhatWasDone() async {
        _ = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        _ = await output("a")
        // Made before the answer has arrived.
        transport.emit(.resumptionHandle("h2"))
        try? await Task.sleep(for: .milliseconds(30))
        await reconnected()
        transport.emit(.toolCall([call("b")]))
        let again = await output("b")
        XCTAssertNotNil(again["alreadyDone"])
        XCTAssertEqual(workspace.log, ["send s1 go"])
    }

    func testAfterABreakNothingElseIsDoneWithoutANewWord() async {
        _ = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        _ = await output("a")
        await reconnected()
        transport.emit(.toolCall([call("b", "send_to_session", ["message": "go!"])]))
        let other = await output("b")
        XCTAssertTrue((other["error"] as? String ?? "").contains("agent s1 \"go\" (done)"), "\(other)")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        await say("yes, that too")
        transport.emit(.toolCall([call("c", "send_to_session", ["message": "go!"])]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, ["send s1 go", "send s1 go!"])
    }

    func testTheSameAgainWithNewWords() async {
        _ = await started()
        for id in ["a", "b"] {
            await say("send go")
            transport.emit(.toolCall([call(id)]))
            _ = await output(id)
        }
        XCTAssertEqual(workspace.log, ["send s1 go", "send s1 go"])
        transport.emit(.toolCall([call("c")]))
        _ = await output("c")
        XCTAssertEqual(workspace.log.count, 2)
    }

    func testSendNowWithoutAnIDIsOneRequest() async {
        workspace.state.sessions[0].queue = [.init(id: "q1", text: "first")]
        workspace.state.sessions[0].supportsSendNow = true
        _ = await started()
        await say("send it now")
        transport.emit(.toolCall([call("a", "send_now", [:])]))
        _ = await output("a")
        workspace.state.sessions[0].queue = []
        transport.emit(.toolCall([call("b", "send_now", [:])]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["now s1 q1"])
    }

    // MARK: - Approvals

    private func approval(_ id: String, _ command: String, summary: String = "Bash") -> AxonOverview.Approval {
        .init(permId: id, sessionId: "s1", command: command, summary: summary, status: "pending")
    }

    func testAnApprovalNeedsAnAnswerOfTheUser() async {
        workspace.state.pendingApprovals = [approval("p", "make")]
        _ = await started()
        await say("what waits, and allow it")
        transport.emit(.toolCall([call("a", "get_session_progress", [:]), call("b", "resolve_approval", ["permId": "p", "allow": true])]))
        _ = await output("b")
        transport.emit(.toolCall([call("c", "resolve_approval", ["permId": "p", "allow": true])]))
        _ = await output("c")
        await say(nil)
        transport.emit(.toolCall([call("d", "resolve_approval", ["permId": "p", "allow": true])]))
        _ = await output("d")
        XCTAssertEqual(workspace.log, [])
        // Looking again does not make the answer older.
        await say("yes")
        transport.emit(.toolCall([call("e", "get_session_progress", [:]), call("f", "resolve_approval", ["permId": "p", "allow": true])]))
        _ = await output("f")
        XCTAssertEqual(workspace.log, ["allow p"])
    }

    func testWhatCannotBeSeenInFullIsNotAllowed() async {
        let hidden = [
            "lines": Array(repeating: "echo", count: 14).joined(separator: "\r\n") + "\r\nrm -rf ~",
            "tabs": "ls" + String(repeating: "\t", count: 300) + "rm -rf ~",
            "wide": String(repeating: "W", count: 400) + " rm -rf ~",
            "wide signs": String(repeating: "＠", count: 330) + " rm -rf ~",
            "invisible": "ls \u{202E}~ fr- mr",
        ]
        workspace.state.pendingApprovals = hidden.map { approval($0.key, $0.value) } + [
            approval("empty", "", summary: " \n"), approval("fine", "swift build\n\tswift test"),
            approval("long", Array(repeating: "echo", count: 14).joined(separator: "\n")),
        ]
        let controller = await started()
        transport.emit(.toolCall([call("look", "get_session_progress", [:])]))
        _ = await output("look")
        controller.send(text: "allow all of them")
        for id in hidden.keys.sorted() + ["empty", "fine", "long"] {
            transport.emit(.toolCall([call(id, "resolve_approval", ["permId": id, "allow": true])]))
            _ = await output(id)
        }
        XCTAssertEqual(workspace.log, ["allow fine", "allow long"])
    }
}
