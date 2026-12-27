@testable import Nekox
import XCTest

/// Whatever the user asks for is done, or waits on the screen. Nothing is done twice without the user.
@MainActor
final class VoiceOnceTests: XCTestCase {
    /// The two seconds, which last until the test says so.
    private final class Preview: @unchecked Sendable {
        private let lock = NSLock()
        private var value = true
        var isShort: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private var workspace = FakeVoiceWorkspace()
    private var audio = FakeVoiceAudio()
    private let preview = Preview()
    private var transports: [FakeVoiceTransport] = []
    private var transport: FakeVoiceTransport { transports[transports.count - 1] }

    private func started() async -> VoiceController {
        let controller = VoiceController(
            workspace: workspace, config: { AxonVoiceConfig(geminiApiKey: "k", geminiLiveModel: "m") }, audio: audio,
            tools: VoiceTools(workspace: workspace, wait: { [preview] _ in
                while !preview.isShort { try await Task.sleep(for: .milliseconds(5)) }
            }),
            makeTransport: { [unowned self] in
                transports.append(FakeVoiceTransport())
                return transport
            },
            timing: .init(idle: 60, backoff: [0.01, 0.01, 0.01], withdrawal: 0.05, stable: 0)
        )
        controller.start()
        await ready(1)
        transport.emit(.resumptionHandle("h1"))
        return controller
    }

    private func ready(_ count: Int) async {
        await waitUntil("connection \(count)") { transports.count == count && transport.config != nil }
        transport.emit(.ready)
        await settle()
    }

    /// Lets everything happen that can.
    private func settle() async { try? await Task.sleep(for: .milliseconds(15)) }

    private func broken() async {
        let count = transports.count + 1
        transport.close()
        await ready(count)
    }

    private func resumed() async {
        let count = transports.count + 1
        transport.emit(.turnComplete, .resumptionHandle("h2"), .reconnectRequested("30s"))
        await ready(count)
    }

    private func sound() async {
        let count = transport.sent.count
        audio.uplink?(.audio(Data(count: 2)))
        await waitUntil("said") { transport.sent.count > count }
    }

    /// After the model has finished. With `words` nil it is only a noise.
    private func say(_ words: String?) async {
        transport.emit(.turnComplete)
        await sound()
        audio.uplink?(.end)
        if let words { transport.emit(.inputTranscription(words)) }
        await settle()
    }

    private func call(_ id: String, _ name: String = "send_to_session", _ args: [String: Any] = ["message": "go"]) -> RealtimeVoiceFunctionCall {
        let args = ["sessionId": "s1"].merging(args) { $1 }
        return .init(id: id, name: name, argsJSON: (try? JSONSerialization.data(withJSONObject: args)) ?? Data())
    }

    private func output(_ id: String) async -> [String: Any] {
        await waitUntil("answer to \(id)") { transport.answers.joined().contains { $0.callId == id } }
        await settle()
        return transport.answers.joined().first { $0.callId == id }?.outputDictionary() ?? [:]
    }

    private func held(_ controller: VoiceController) -> [VoiceAction] { controller.tools.actions.filter { $0.stage == .held } }

    // MARK: - What people say

    /// How the server tells of the words that the user says next.
    private enum Order: CaseIterable { case wordsFirst, interruptionFirst, together, wordsOnly }
    private enum Gap: CaseIterable { case short, long }
    private enum Link: CaseIterable { case same, resumed, broken }
    private enum Saying: CaseIterable { case alsoB, onceMore, sendItAfterAll, allow, noTellB, afterwards }

    private struct Cell: CustomStringConvertible {
        let saying: Saying, order: Order, gap: Gap, link: Link
        var description: String { "\(saying), \(order), \(gap), \(link)" }

        /// Where it is not certain that the user means it again, it has to wait on the screen. Anywhere else that would be a nuisance.
        var isHeld: Bool {
            switch saying {
            case .alsoB, .noTellB, .afterwards: false
            // Without an interruption nothing tells these words from late ones, as the turn is not over.
            case .onceMore, .sendItAfterAll, .allow: link == .broken || link == .same && gap == .short && order == .wordsOnly
            }
        }
    }

    private func say(_ words: String, _ cell: Cell) async throws {
        // The model has finished its turn before the user goes on, or it has not.
        if cell.gap == .long { transport.emit(.turnComplete) }
        await sound()
        if cell.gap == .long { audio.uplink?(.end) }
        switch cell.order {
        case .wordsFirst: transport.emit(.inputTranscription(words), .interrupted)
        case .interruptionFirst: transport.emit(.interrupted, .inputTranscription(words))
        case .together:
            let message: [String: Any] = ["serverContent": ["inputTranscription": ["text": words], "interrupted": true]]
            for event in try GeminiLiveClient.parseServerMessage(JSONSerialization.data(withJSONObject: message)) { transport.emit(event) }
        case .wordsOnly: transport.emit(.inputTranscription(words))
        }
        await settle()
    }

    private func check(_ cell: Cell) async throws {
        workspace = FakeVoiceWorkspace()
        workspace.state.pendingApprovals = [approval("p", "make")]
        audio = FakeVoiceAudio()
        transports = []
        preview.isShort = true
        let controller = await started()
        await say("first")
        let sendA = call("a"), toB = ["sessionId": "s2", "message": "go"]
        func relink() async {
            switch cell.link {
            case .same: break
            case .resumed: await resumed()
            case .broken: await broken()
            }
        }

        let words: String, wanted: RealtimeVoiceFunctionCall, log: String
        var alsoWanted: String?
        switch cell.saying {
        case .alsoB, .noTellB:
            // It resumes only once nothing is under way.
            preview.isShort = cell.link == .resumed
            transport.emit(.toolCall([sendA]))
            if cell.link == .resumed { _ = await output("a") } else { await waitUntil { controller.tools.action != nil } }
            await relink()
            alsoWanted = "send s1 go"
            (words, wanted, log) = cell.saying == .alsoB
                ? ("也给 B 说继续", call("b", "send_to_session", toB), "send s2 go")
                : ("不对，给 B 说停", call("b", "send_to_session", ["sessionId": "s2", "message": "stop"]), "send s2 stop")
        case .onceMore, .afterwards:
            transport.emit(.toolCall([sendA]))
            _ = await output("a")
            await relink()
            (words, wanted, log) = cell.saying == .onceMore
                ? ("再发一遍", call("b"), "send s1 go") : ("再给 B 说继续", call("b", "send_to_session", toB), "send s2 go")
        case .sendItAfterAll:
            preview.isShort = false
            transport.emit(.toolCall([sendA]))
            await waitUntil { controller.tools.action != nil }
            controller.tools.callOff()
            _ = await output("a")
            await relink()
            (words, wanted, log) = ("还是发吧", call("b"), "send s1 go")
        case .allow:
            transport.emit(.toolCall([call("a", "get_session_progress", [:])]))
            _ = await output("a")
            await relink()
            (words, wanted, log) = ("允许", call("b", "resolve_approval", ["permId": "p", "allow": true]), "allow p")
        }

        func count(_ log: String) -> Int { workspace.log.count { $0 == log } }
        let before = count(log)
        try await say(words, cell)
        transport.emit(.toolCall([wanted]))
        preview.isShort = true
        await waitUntil("answer in \(cell)") { transport.answers.joined().contains { $0.callId == "b" } }
        await settle()
        let done = count(log) - before
        XCTAssertEqual(done, cell.isHeld ? 0 : 1, "\(cell)")
        let target = log.contains(" s2 ") ? "agent s2" : "agent s1"
        XCTAssertEqual(held(controller).count { $0.target == target }, cell.isHeld ? 1 : 0, "\(cell): \(controller.tools.actions)")
        if let alsoWanted {
            XCTAssertEqual(count(alsoWanted) + held(controller).count { $0.target == "agent s1" }, 1, "\(cell): the first one")
        }

        // The model says it all once more on its own, also after words that come late.
        for round in 1 ... 2 {
            var again = [RealtimeVoiceFunctionCall(id: "again \(round)", name: wanted.name, argsJSON: wanted.argsJSON)]
            if cell.saying != .allow { again.append(call("a again \(round)")) }
            transport.emit(.toolCall(again))
            _ = await output("again \(round)")
            transport.emit(.inputTranscription(words))
        }
        for (entry, entries) in Dictionary(grouping: workspace.log, by: { $0 }) {
            let limit = cell.saying == .onceMore && entry == log && !cell.isHeld ? 2 : 1
            XCTAssertLessThanOrEqual(entries.count, limit, "\(cell): \(workspace.log)")
        }
        controller.end()
        await settle()
    }

    func testAllThatIsSaidIsDoneOrWaitsOnTheScreen() async throws {
        for saying in Saying.allCases {
            for order in Order.allCases {
                for gap in Gap.allCases {
                    for link in Link.allCases { try await check(Cell(saying: saying, order: order, gap: gap, link: link)) }
                }
            }
        }
    }

    // MARK: - Held

    /// With one that the model has asked for a second time.
    private func withHeld() async -> VoiceController {
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a"), call("b")]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertEqual(controller.tools.action?.stage, .held)
        return controller
    }

    func testTheSameRequestTwiceInOneMessageWaits() async {
        _ = await withHeld()
        XCTAssertEqual(transport.answers.map { $0.map(\.callId) }, [["a", "b"]], "answered together")
        let second = await output("b")
        XCTAssertNotNil(second["waiting"])
    }

    func testWhatIsHeldIsDoneOnceTheUserSaysSo() async throws {
        let controller = await withHeld()
        let id = try XCTUnwrap(controller.tools.action?.id)
        controller.tools.confirm(id)
        controller.tools.confirm(id)
        await waitUntil { controller.tools.action == nil }
        XCTAssertEqual(workspace.log, ["send s1 go", "send s1 go"])
        await waitUntil("the model hears of it") { transport.sent.last?.hasPrefix("text [Nekox] ") == true }
        // This interrupts the model as well, which is no word of the user.
        transport.emit(.interrupted, .toolCall([call("c")]))
        _ = await output("c")
        XCTAssertEqual(workspace.log.count, 2)
        XCTAssertEqual(held(controller).count, 1)
    }

    func testWhatIsHeldCanFail() async throws {
        let controller = await withHeld()
        workspace.state.sessions = []
        try controller.tools.confirm(XCTUnwrap(controller.tools.action?.id))
        await waitUntil { transport.sent.last?.contains("error: This session is gone.") == true }
        XCTAssertEqual(controller.tools.action?.stage, .held, "it stays")
        XCTAssertEqual(controller.tools.action?.failure, L10n.s("会话已经关了", "The session is closed"))
        XCTAssertEqual(workspace.log.count, 1)
        // The model tries it itself.
        transport.emit(.toolCall([call("c")]))
        _ = await output("c")
        XCTAssertEqual(workspace.log.count, 1)
    }

    func testWhatFailsAfterTheConversationStaysAndCanBeTriedAgain() async throws {
        let controller = await withHeld()
        transport.emit(.serverError("offline"))
        await waitUntil { !controller.isActive }
        let id = try XCTUnwrap(controller.tools.action?.id)
        workspace.error = .unclear("timeout")
        controller.tools.confirm(id)
        await waitUntil { controller.tools.action?.failure != nil }
        XCTAssertEqual(controller.tools.action?.stage, .held)
        workspace.error = .refused("offline")
        controller.tools.confirm(id)
        XCTAssertNil(controller.tools.action?.failure, "it is under way again")
        await waitUntil { controller.tools.action?.failure == "offline" }
        XCTAssertEqual(workspace.messageIDs.count, 3)
        XCTAssertEqual(workspace.messageIDs[1], workspace.messageIDs[2], "nobody knows whether the first one has arrived")
        // It is still there in the next conversation.
        controller.start()
        XCTAssertEqual(controller.tools.action?.failure, "offline")
        workspace.error = nil
        controller.tools.confirm(id)
        await waitUntil { controller.tools.action == nil }
        XCTAssertEqual(workspace.messageIDs.count, 4)
        controller.end()
    }

    func testWhatFailsIsShownBeforeTheOthersThatWait() async throws {
        let controller = await withHeld()
        transport.emit(.toolCall([call("c", "interrupt_session", [:]), call("d", "interrupt_session", [:])]))
        _ = await output("d")
        XCTAssertEqual(held(controller).count, 2)
        let id = try XCTUnwrap(controller.tools.action?.id)
        workspace.error = .refused("offline")
        controller.tools.confirm(id)
        await waitUntil { held(controller).contains { $0.failure == "offline" } }
        XCTAssertEqual(controller.tools.action?.id, id)
        XCTAssertEqual(held(controller).count, 2)
    }

    func testWhatIsUnderWayAtTheEndIsShownIfItFails() async {
        for isByUser in [true, false] {
            workspace = FakeVoiceWorkspace()
            transports = []
            let controller = await started()
            workspace.holds = true
            await say("send go")
            transport.emit(.toolCall([call("a")]))
            await waitUntil { workspace.gate != nil }
            if isByUser { controller.end() } else { transport.emit(.serverError("offline")) }
            await waitUntil { !controller.isActive }
            XCTAssertNil(controller.tools.action)
            workspace.error = .refused("offline")
            workspace.gate?.resume()
            await waitUntil { controller.tools.action?.failure == "offline" }
            XCTAssertEqual(controller.tools.action?.stage, .held)
            controller.tools.callOff()
            XCTAssertNil(controller.tools.action)
        }
    }

    func testAnApprovalThatFailsKeepsItsChoices() async throws {
        workspace.state.pendingApprovals = [approval("p", "make")]
        let controller = await started()
        transport.emit(.toolCall([call("a", "resolve_approval", ["permId": "p", "allow": true])]))
        _ = await output("a")
        let id = try XCTUnwrap(controller.tools.action?.id)
        workspace.error = .refused("offline")
        controller.tools.confirm(id, as: .allow)
        await waitUntil { controller.tools.action?.failure == "offline" }
        XCTAssertEqual(controller.tools.action?.choices, [.allow, .deny])
        workspace.error = nil
        controller.tools.confirm(id, as: .deny)
        await waitUntil { controller.tools.action == nil }
        XCTAssertEqual(workspace.log, ["allow p", "deny p"])
    }

    func testWhatIsHeldCanBeCalledOffOrAskedForAgain() async {
        let controller = await withHeld()
        controller.tools.callOff()
        XCTAssertNil(controller.tools.action)
        transport.emit(.toolCall([call("c")]))
        _ = await output("c")
        XCTAssertEqual(held(controller).count, 1)
        await say("yes, once more")
        transport.emit(.toolCall([call("d")]))
        _ = await output("d")
        XCTAssertEqual(workspace.log.count, 2)
        XCTAssertNil(controller.tools.action, "it took the place of the one that was held")
    }

    func testANoiseIsNoWord() async {
        let controller = await withHeld()
        await say(nil)
        transport.emit(.inputTranscription("<noise>"), .toolCall([call("c")]))
        _ = await output("c")
        XCTAssertEqual(workspace.log.count, 1)
        XCTAssertEqual(held(controller).count, 1)
    }

    // MARK: - Stopped

    func testEscapeStopsOneAndNotTheOthers() async {
        let controller = await started()
        await say("send go to both")
        preview.isShort = false
        transport.emit(.toolCall([call("a"), call("b", "send_to_session", ["sessionId": "s2", "message": "go"])]))
        await waitUntil { controller.tools.action != nil }
        controller.tools.callOff()
        await waitUntil { controller.tools.action?.target == "agent s2" }
        XCTAssertEqual(controller.tools.action?.stage, .waiting)
        preview.isShort = true
        let first = await output("a")
        XCTAssertNotNil(first["cancelled"])
        XCTAssertEqual(workspace.log, ["send s2 go"])
        // Other words for the same thing.
        transport.emit(.toolCall([call("c", "send_to_session", ["message": "go!"])]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, ["send s2 go"])
        XCTAssertEqual(held(controller).map(\.text), ["go!"])
    }

    func testWhatTheUserSpeaksOverWaitsAndCanBeAskedForAgainBeforeItIsAnswered() async {
        let controller = await started()
        await say("send go")
        preview.isShort = false
        transport.emit(.toolCall([call("a")]))
        await waitUntil { controller.tools.action != nil }
        transport.emit(.interrupted)
        await waitUntil { controller.tools.action?.stage == .held }
        preview.isShort = true
        // Still waiting for the withdrawal of the first.
        transport.emit(.toolCall([call("b")]), .toolCallCancellation(["a"]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertNil(controller.tools.action)
        XCTAssertFalse(transport.answers.joined().contains { $0.callId == "a" })
    }

    func testAWithdrawalWithoutAnInterruptionWhileItIsLookedUp() async {
        let controller = await started()
        await say("send go")
        workspace.holdsOverview = true
        transport.emit(.toolCall([call("a")]))
        await waitUntil { workspace.overviewGate != nil }
        transport.emit(.toolCallCancellation(["a"]))
        await broken()
        XCTAssertEqual(transport.sent, [], "the words that led to it are not said again")
        workspace.holdsOverview = false
        workspace.letGoOfOverview()
        await waitUntil { controller.tools.action?.stage == .held }
        XCTAssertEqual(workspace.log, [])
    }

    func testWhatWasDoneAndTakenBackIsNotDoneAgain() async {
        let controller = await started()
        await say("send go")
        workspace.holds = true
        transport.emit(.toolCall([call("a")]))
        await waitUntil { workspace.gate != nil }
        transport.emit(.interrupted, .toolCallCancellation(["a"]), .toolCall([call("b")]))
        await settle()
        workspace.holds = false
        workspace.gate?.resume()
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertEqual(held(controller).count, 1)
    }

    // MARK: - Twice

    func testACallThatComesTwiceHasOneAnswer() async {
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        _ = await output("a")
        await say("and what now")
        transport.emit(.toolCall([call("a")]))
        await waitUntil { transport.answers.count == 2 }
        XCTAssertEqual(transport.answers[0], transport.answers[1])
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertNil(controller.tools.action)
    }

    func testABreakDoesNotStopWhatIsOnTheScreen() async {
        let controller = await started()
        await say("send go")
        preview.isShort = false
        transport.emit(.toolCall([call("a")]))
        await waitUntil { controller.tools.action != nil }
        await broken()
        XCTAssertEqual(controller.tools.action?.stage, .waiting)
        XCTAssertEqual(transport.sent, [], "the words that led to it are not said again")
        preview.isShort = true
        await waitUntil { transport.sent == ["text [Nekox] Before the connection broke you called send_to_session. result: sent"] }
        XCTAssertEqual(workspace.log, ["send s1 go"])
        transport.emit(.toolCall([call("a")]))
        _ = await output("a")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertEqual(held(controller).count, 1)
    }

    func testALateHandleDoesNotForgetWhatWasDone() async {
        let controller = await started()
        await say("send go")
        transport.emit(.toolCall([call("a")]))
        _ = await output("a")
        // Made before the answer has arrived.
        transport.emit(.resumptionHandle("h2"))
        await broken()
        await say("something else")
        transport.emit(.toolCall([call("b")]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["send s1 go"])
        XCTAssertEqual(held(controller).count, 1)
    }

    func testSendNowIsOneRequestWithAnIDAndWithout() async {
        workspace.state.sessions[0].queue = [.init(id: "q1", text: "first")]
        workspace.state.sessions[0].supportsSendNow = true
        let controller = await started()
        await say("send it now")
        transport.emit(.toolCall([call("a", "send_now", ["queueItemId": "q1"])]))
        _ = await output("a")
        workspace.state.sessions[0].queue = []
        transport.emit(.toolCall([call("b", "send_now", [:])]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["now s1 q1"])
        XCTAssertEqual(held(controller).count, 1)
    }

    // MARK: - Approvals

    private func approval(_ id: String, _ command: String, summary: String = "Bash") -> AxonOverview.Approval {
        .init(permId: id, sessionId: "s1", command: command, summary: summary, status: "pending")
    }

    func testAnApprovalNeedsAnAnswerOfTheUser() async throws {
        workspace.state.pendingApprovals = [approval("p", "make")]
        let controller = await started()
        let allow = ["permId": "p", "allow": true] as [String: Any]
        await say("what waits, and allow it")
        transport.emit(.toolCall([call("a", "get_session_progress", [:]), call("b", "resolve_approval", allow)]))
        _ = await output("b")
        transport.emit(.toolCall([call("c", "resolve_approval", allow)]))
        _ = await output("c")
        XCTAssertEqual(workspace.log, [])
        XCTAssertEqual(held(controller).map(\.choices), [[.allow, .deny]])
        // It is the user who chooses.
        let id = try XCTUnwrap(controller.tools.action?.id)
        controller.tools.confirm(id)
        await settle()
        XCTAssertEqual(workspace.log, [])
        controller.tools.confirm(id, as: .deny)
        await waitUntil { workspace.log == ["deny p"] }

        // Looking again does not make the answer older.
        workspace.state.pendingApprovals = [approval("q", "make")]
        transport.emit(.toolCall([call("d", "get_session_progress", [:])]))
        _ = await output("d")
        await say("yes")
        transport.emit(.toolCall([call("e", "get_session_progress", [:]), call("f", "resolve_approval", ["permId": "q", "allow": true])]))
        _ = await output("f")
        XCTAssertEqual(workspace.log, ["deny p", "allow q"])
    }

    func testTheHeldKeyIsAnAnswerBeforeTheWordsArrive() async {
        workspace.state.pendingApprovals = [approval("p", "make")]
        let controller = await started()
        transport.emit(.toolCall([call("a", "get_session_progress", [:])]))
        _ = await output("a")
        controller.setHeld(true)
        controller.setHeld(false)
        transport.emit(.toolCall([call("b", "resolve_approval", ["permId": "p", "allow": true])]))
        _ = await output("b")
        XCTAssertEqual(workspace.log, ["allow p"])
    }

    func testWhatCannotBeSeenInFullIsNotAllowed() async throws {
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
        // Held it can only be denied.
        transport.emit(.toolCall([call("no", "resolve_approval", ["permId": "wide", "allow": false]), call("no 2", "resolve_approval", ["permId": "wide", "allow": false])]))
        _ = await output("no")
        XCTAssertEqual(workspace.log.last, "deny wide")
        let action = try XCTUnwrap(controller.tools.action)
        XCTAssertEqual(action.choices, [.deny])
        controller.tools.confirm(action.id, as: .allow)
        await settle()
        XCTAssertEqual(workspace.log.count, 3)
    }
}
