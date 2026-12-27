@testable import Nekox
import XCTest

@MainActor
final class VoiceToolsTests: XCTestCase {
    private let workspace = FakeVoiceWorkspace()
    private var time = 0.0
    private lazy var tools = VoiceTools(workspace: workspace, wait: { _ in try Task.checkCancellation() }, now: { [unowned self] in time })
    private let approval = AxonOverview.Approval(permId: "p1", sessionId: "s1", command: "rm -rf build", summary: "Bash", status: "pending")

    private func call(_ name: String, _ args: [String: Any] = [:], id: String = UUID().uuidString) -> RealtimeVoiceFunctionCall {
        .init(id: id, name: name, argsJSON: (try? JSONSerialization.data(withJSONObject: args)) ?? Data())
    }

    private func run(_ name: String, _ args: [String: Any] = [:]) async -> [String: Any] {
        await tools.run(call(name, args)).outputDictionary()
    }

    private func say() {
        tools.turnEnded()
        tools.wordsCame()
    }

    /// Waits for two seconds that only end when they are cut off.
    private func slowTools() -> VoiceTools {
        VoiceTools(workspace: workspace, wait: { _ in try await Task.sleep(for: .seconds(60)) })
    }

    func testEveryToolIsKnown() async {
        let names = VoiceTools.specs().map(\.name)
        XCTAssertEqual(names.count, 11)
        for name in names {
            let error = await run(name)["error"] as? String
            XCTAssertNotEqual(error, "Unknown tool.", name)
        }
        XCTAssertEqual(workspace.log, [], "nothing is done without its arguments")
    }

    // MARK: - Approvals

    func testAnApprovalHasToBeLookedAtFirst() async {
        workspace.state.pendingApprovals = [approval]
        let args: [String: Any] = ["sessionId": "s1", "permId": "p1", "allow": true]
        var output = await run("resolve_approval", args)
        XCTAssertNotNil(output["waiting"])
        XCTAssertEqual(tools.action?.stage, .held)
        XCTAssertEqual(workspace.log, [])

        _ = await run("get_session_progress", ["sessionId": "s1"])
        say()
        output = await run("resolve_approval", args)
        XCTAssertEqual(output["result"] as? String, "allowed")
        XCTAssertEqual(workspace.log, ["allow p1"])
    }

    func testAnApprovalThatHasChangedIsNotAnswered() async {
        workspace.state.pendingApprovals = [approval]
        _ = await run("get_session_progress", ["sessionId": "s1"])
        // During the two seconds.
        var changed = approval
        changed.command = "rm -rf /"
        let workspace = workspace
        let tools = VoiceTools(workspace: workspace, wait: { _ in await MainActor.run { workspace.state.pendingApprovals = [changed] } })
        _ = await tools.run(call("get_session_progress", ["sessionId": "s1"]))
        tools.userSpoke()
        let output = await tools.run(call("resolve_approval", ["sessionId": "s1", "permId": "p1", "allow": true])).outputDictionary()
        XCTAssertNotNil(output["error"])
        XCTAssertEqual(workspace.log, [])
    }

    // MARK: - Two seconds

    func testTheActionIsShownInFullAndCanBeCalledOff() async {
        let tools = slowTools()
        let task = Task { await tools.run(call("send_to_session", ["sessionId": "s1", "message": "go on"])) }
        await waitUntil { tools.action != nil }
        XCTAssertEqual(tools.action?.target, "agent s1")
        XCTAssertEqual(tools.action?.host, "ffl")
        XCTAssertEqual(tools.action?.text, "go on")
        XCTAssertEqual(tools.action?.stage, .waiting)
        tools.callOff()
        let output = await task.value.outputDictionary()
        XCTAssertNotNil(output["cancelled"])
        XCTAssertNil(tools.action)
        XCTAssertEqual(workspace.log, [])
    }

    func testTheEndStopsWhatHasNotBegun() async {
        let tools = slowTools()
        let task = Task { await tools.run(call("interrupt_session", ["sessionId": "s1"])) }
        await waitUntil { tools.action != nil }
        tools.leave(byUser: true)
        let output = await task.value.outputDictionary()
        XCTAssertNotNil(output["cancelled"])
        XCTAssertEqual(workspace.log, [])
    }

    func testOnlyARunningAgentIsInterrupted() async {
        let output = await run("interrupt_session", ["sessionId": "s2"])
        XCTAssertNotNil(output["error"])
        XCTAssertEqual(workspace.log, [])
    }

    // MARK: - Once

    func testWhatHasBegunGoesOnAndIsNotDoneTwice() async {
        workspace.holds = true
        let message = ["sessionId": "s1", "message": "go on"]
        let task = Task { await tools.run(call("send_to_session", message)) }
        await waitUntil { workspace.gate != nil }
        XCTAssertEqual(tools.action?.stage, .running)
        tools.callOff()
        tools.userSpoke()
        XCTAssertEqual(tools.action?.stage, .running)
        workspace.holds = false
        workspace.gate?.resume()
        _ = await task.value

        // The model asks again on its own.
        let output = await run("send_to_session", message)
        XCTAssertNotNil(output["waiting"])
        XCTAssertEqual(workspace.log, ["send s1 go on"])
    }

    func testTheSameMessageCanBeSentAgainOnceTheModelKnows() async {
        let message = ["sessionId": "s1", "message": "go on"]
        for id in ["a", "b"] {
            say()
            _ = await tools.run(call("send_to_session", message, id: id))
        }
        XCTAssertEqual(workspace.log.count, 2)
        XCTAssertEqual(Set(workspace.messageIDs).count, 2)
    }

    func testAnActionStoppedDuringTheLastLookIsGoneAtOnce() async {
        workspace.holdsOverview = true
        let tools = VoiceTools(workspace: workspace, wait: { _ in })
        let task = Task { await tools.run(call("send_to_session", ["sessionId": "s1", "message": "go on"])) }
        await waitUntil { workspace.overviewGate != nil }
        workspace.letGoOfOverview()
        await waitUntil { tools.action != nil && workspace.overviewGate != nil }
        tools.callOff()
        XCTAssertNil(tools.action)
        workspace.holdsOverview = false
        workspace.letGoOfOverview()
        let output = await task.value.outputDictionary()
        XCTAssertNotNil(output["cancelled"])
        XCTAssertEqual(workspace.log, [])
    }

    func testWhatTheUserCannotSeeIsNotAllowed() async {
        var long = approval
        long.command = String(repeating: "echo something; ", count: 60)
        workspace.state.pendingApprovals = [long]
        _ = await run("get_session_progress", ["sessionId": "s1"])
        say()
        var output = await run("resolve_approval", ["sessionId": "s1", "permId": "p1", "allow": true])
        XCTAssertNotNil(output["error"])
        output = await run("resolve_approval", ["sessionId": "s1", "permId": "p1", "allow": false])
        XCTAssertEqual(output["result"] as? String, "denied")
        XCTAssertEqual(workspace.log, ["deny p1"])
    }

    func testAnUnclearMessageKeepsItsID() async {
        let message = ["sessionId": "s1", "message": "go on"]
        workspace.error = .unclear("timeout")
        let output = await run("send_to_session", message)
        XCTAssertNotNil(output["error"])
        workspace.error = nil
        _ = await run("send_to_session", message)
        XCTAssertEqual(workspace.messageIDs.count, 1, "the user has not asked for it again")
        say()
        _ = await run("send_to_session", message)
        XCTAssertEqual(workspace.messageIDs.count, 2)
        XCTAssertEqual(Set(workspace.messageIDs).count, 1, "Axon has to see that it is the same")

        time += 200
        say()
        _ = await run("send_to_session", message)
        XCTAssertEqual(Set(workspace.messageIDs).count, 2)
    }

    func testAnUnclearMessageIsForgottenAfterAWhile() async {
        let message = ["sessionId": "s1", "message": "go on"]
        workspace.error = .unclear("timeout")
        _ = await run("send_to_session", message)
        time += 700
        say()
        _ = await run("send_to_session", message)
        XCTAssertEqual(Set(workspace.messageIDs).count, 2, "by now it is another message")
    }

    func testWhatWasRefusedCanBeTriedAgain() async {
        let message = ["sessionId": "s1", "message": "go on"]
        workspace.error = .refused("no")
        _ = await run("send_to_session", message)
        workspace.error = nil
        var output = await run("send_to_session", message)
        XCTAssertNotNil(output["waiting"], "by the user")
        say()
        output = await run("send_to_session", message)
        XCTAssertEqual(output["result"] as? String, "sent")
    }

    // MARK: - The others

    func testSendNowTakesTheFirstOfTheQueue() async {
        workspace.state.sessions[0].queue = [.init(id: "q1", text: "first"), .init(id: "q2", text: "second")]
        _ = await run("send_now", ["sessionId": "s1"])
        XCTAssertEqual(workspace.log, ["now s1 q1"])
        let output = await run("send_now", ["sessionId": "s2"])
        XCTAssertNotNil(output["error"], "there is nothing in it")
    }

    func testCreateNeedsAHostThatIsOnline() async {
        var output = await run("create_session", ["hostId": "mini", "provider": "claude", "cwd": "/x"])
        XCTAssertNotNil(output["error"])
        output = await run("create_session", ["hostId": "ffl", "provider": "bash", "cwd": "/x"])
        XCTAssertNotNil(output["error"])
        output = await run("create_session", ["hostId": "ffl", "provider": "Claude", "cwd": "/x"])
        XCTAssertEqual(output["sessionId"] as? String, "new")
        XCTAssertEqual(workspace.log, ["create ffl claude /x"])
    }

    func testReading() async {
        var output = await run("list_sessions", ["query": "S2"])
        XCTAssertEqual(output["count"] as? Int, 1)
        output = await run("get_session_diff", ["sessionId": "s1"])
        XCTAssertEqual(output["additions"] as? Int, 3)
        output = await run("focus_session", ["sessionId": "s2"])
        XCTAssertEqual(workspace.focused, ["ffl:p-s2"])
        output = await run("get_session_progress", ["sessionId": "gone"])
        XCTAssertNotNil(output["error"])
    }
}
