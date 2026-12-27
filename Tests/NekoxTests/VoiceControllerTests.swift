@testable import Nekox
import XCTest

@MainActor
final class VoiceControllerTests: XCTestCase {
    private let workspace = FakeVoiceWorkspace()
    private let audio = FakeVoiceAudio()
    private var transports: [FakeVoiceTransport] = []
    private var service: AxonVoiceConfig? = AxonVoiceConfig(geminiApiKey: "test-key", geminiLiveModel: "m")

    private func makeController(idle: Double = 60, stable: Double = 0, preview: Double = 0, silence: Double = 100) -> VoiceController {
        VoiceController(
            workspace: workspace, config: { [unowned self] in service }, audio: audio,
            tools: VoiceTools(workspace: workspace, wait: { _ in try await Task.sleep(for: .seconds(preview)) }),
            makeTransport: { [unowned self] in
                transports.append(FakeVoiceTransport())
                return transports[transports.count - 1]
            },
            timing: .init(idle: idle, backoff: [0.01, 0.01], withdrawal: 0.05, silence: silence, stable: stable)
        )
    }

    /// With the first connection ready.
    private func started(_ controller: VoiceController) async {
        controller.start()
        await connected()
        transports[0].emit(.ready)
        await waitUntil("ready") { controller.phase == .listening }
    }

    private func connected(_ count: Int = 1) async {
        await waitUntil("connection \(count)") { transports.count == count && transports[count - 1].config != nil }
    }

    private func send(_ id: String = "a") -> RealtimeVoiceEvent {
        .toolCall([.init(id: id, name: "send_to_session", argsJSON: Data(#"{"sessionId":"s1","message":"go"}"#.utf8))])
    }

    // MARK: - Open and closed

    func testNothingIsOpenOutsideOfAConversation() async {
        let controller = makeController()
        XCTAssertEqual(audio.log, [])
        XCTAssertTrue(transports.isEmpty)
        await started(controller)
        XCTAssertTrue(audio.isOpen)
        controller.end()
        XCTAssertFalse(audio.isOpen)
        XCTAssertEqual(controller.phase, .idle)
        await waitUntil("disconnected") { transports[0].isDisconnected }
    }

    func testWithoutAKeyNothingOpens() {
        service = nil
        let controller = makeController()
        controller.start()
        guard case .failed = controller.phase else { return XCTFail("\(controller.phase)") }
        XCTAssertEqual(audio.log, [])
        controller.end()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testItEndsWhenNothingHappens() async {
        let controller = makeController(idle: 0.2)
        await started(controller)
        await waitUntil("end") { controller.phase == .idle }
        XCTAssertFalse(audio.isOpen)
    }

    func testItDoesNotEndDuringAnAnswer() async {
        let controller = makeController(idle: 0.2)
        await started(controller)
        transports[0].emit(.audioChunk(Data(count: 4)))
        await waitUntil { controller.phase == .speaking }
        try? await Task.sleep(for: .seconds(0.5))
        XCTAssertEqual(controller.phase, .speaking)
        audio.stopPlaying()
        await waitUntil("end") { controller.phase == .idle }
    }

    // MARK: - Speaking

    func testWhatIsSaidBeforeTheConnectionIsThereArrivesInOrder() async {
        let controller = makeController()
        controller.start()
        await connected()
        audio.uplink?(.audio(Data(count: 2)))
        audio.uplink?(.audio(Data(count: 4)))
        audio.uplink?(.end)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transports[0].sent, [])
        transports[0].emit(.ready)
        await waitUntil { transports[0].sent.count == 3 }
        XCTAssertEqual(transports[0].sent, ["audio 2", "audio 4", "end"])
    }

    func testTheUserInterruptsAnAnswer() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.audioChunk(Data(count: 4)), .outputTranscription("one "), .outputTranscription("two"))
        await waitUntil { controller.spoken == "one two" }
        transports[0].emit(.interrupted)
        await waitUntil { controller.phase == .listening }
        XCTAssertEqual(audio.log.last, "silence")
        transports[0].emit(.outputTranscription("three"))
        await waitUntil { controller.spoken == "three" }
    }

    func testTheRestOfAnAnswerIsNotPlayedOnceTheKeyIsHeld() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.audioChunk(Data(count: 4)))
        await waitUntil { controller.phase == .speaking }
        controller.setHeld(true)
        transports[0].emit(.audioChunk(Data(count: 6)), .turnComplete, .audioChunk(Data(count: 8)))
        await waitUntil { audio.log.contains("play 8") }
        XCTAssertFalse(audio.log.contains("play 6"))
    }

    func testWritingWithoutAMicrophone() async {
        audio.microphone = .missing
        let controller = makeController()
        controller.start()
        XCTAssertTrue(controller.takesText)
        controller.send(text: " which ones wait? ")
        await connected()
        transports[0].emit(.ready)
        await waitUntil { transports[0].sent == ["text which ones wait?"] }
        XCTAssertEqual(controller.phase, .thinking)
        transports[0].emit(.audioChunk(Data(count: 4)))
        await waitUntil { controller.phase == .speaking }
        // The user plugs one in.
        audio.onEvent?(.microphone(.ready(cancelsEcho: true)))
        XCTAssertFalse(controller.takesText)
    }

    func testMuteByTheHeadphones() async {
        let controller = makeController()
        await started(controller)
        audio.onEvent?(.muted(true))
        XCTAssertTrue(controller.isMuted)
        controller.setMuted(false)
        XCTAssertEqual(audio.log.last, "unmute")
    }

    // MARK: - Connection

    func testALostConnectionGoesOnWhereItWas() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"), .resumptionInvalidated)
        transports[0].close()
        await connected(2)
        XCTAssertEqual(transports[1].config?.resumptionHandle, "h1")
        XCTAssertTrue(audio.isOpen, "the user can go on speaking")
        audio.uplink?(.audio(Data(count: 2)))
        transports[1].emit(.ready)
        await waitUntil { transports[1].sent == ["audio 2"] }
    }

    func testWhatWasNotSavedIsSaidAgain() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"))
        audio.uplink?(.audio(Data(count: 2)))
        audio.uplink?(.end)
        await waitUntil { transports[0].sent.count == 2 }
        controller.send(text: "and this")
        await waitUntil { transports[0].sent.count == 3 }
        transports[0].close()
        await connected(2)
        audio.uplink?(.audio(Data(count: 4)))
        transports[1].emit(.ready)
        await waitUntil { transports[1].sent.count == 4 }
        XCTAssertEqual(transports[1].sent, ["audio 2", "end", "text and this", "audio 4"])
        // Answered, so not a third time.
        audio.uplink?(.end)
        await waitUntil { transports[1].sent.count == 5 }
        transports[1].emit(.audioChunk(Data(count: 4)), .turnComplete)
        await waitUntil { controller.phase == .speaking }
        try? await Task.sleep(for: .milliseconds(30))
        transports[1].close()
        await connected(3)
        transports[2].emit(.ready)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(transports[2].sent, [])
    }

    func testTheEndOfAnInterruptedAnswerIsNoAnswerToWhatInterruptedIt() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"), .audioChunk(Data(count: 4)))
        await waitUntil { controller.phase == .speaking }
        controller.send(text: "no, this")
        await waitUntil { transports[0].sent.count == 1 }
        transports[0].emit(.interrupted, .turnComplete)
        try? await Task.sleep(for: .milliseconds(30))
        transports[0].close()
        await connected(2)
        transports[1].emit(.ready)
        await waitUntil { transports[1].sent == ["text no, this"] }
    }

    func testAnAnnouncedEndWaitsForTheUserToFinish() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"))
        audio.uplink?(.audio(Data(count: 2)))
        await waitUntil { transports[0].sent.count == 1 }
        transports[0].emit(.reconnectRequested("30s"), .reconnectRequested("30s"))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(transports.count, 1)
        audio.uplink?(.end)
        await waitUntil { transports[0].sent.count == 2 }
        transports[0].emit(.turnComplete)
        await connected(2)
        XCTAssertEqual(controller.phase, .connecting)
    }

    func testItGivesUpAfterAFewTries() async {
        let controller = makeController(stable: 60)
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"))
        for count in 1 ... 2 {
            transports[count - 1].close()
            await connected(count + 1)
            transports[count].emit(.ready)
            await waitUntil { controller.phase == .listening }
        }
        transports[2].close()
        await waitUntil { if case .failed = controller.phase { true } else { false } }
        XCTAssertEqual(transports.count, 3)
        XCTAssertFalse(audio.isOpen)
    }

    func testARefusalIsNotTriedAgain() async {
        let controller = makeController()
        controller.start()
        await connected()
        transports[0].close(.closed(code: 1007, reason: "bad key"))
        await waitUntil { if case .failed = controller.phase { true } else { false } }
        XCTAssertEqual(transports.count, 1)
        controller.start()
        await connected(2)
        XCTAssertNil(transports[1].config?.resumptionHandle)
    }

    func testAServerErrorEndsIt() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"), .serverError("quota"))
        await waitUntil { controller.phase == .failed("quota") }
        XCTAssertFalse(audio.isOpen)
        XCTAssertEqual(transports.count, 1)
    }

    func testAnAnnouncedEndWaitsForAPlaceToGoOnFrom() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionInvalidated, .reconnectRequested("30s"))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(transports.count, 1)
        transports[0].emit(.resumptionHandle("h2"))
        await connected(2)
        XCTAssertEqual(transports[1].config?.resumptionHandle, "h2")
        XCTAssertEqual(VoiceController.seconds("1.5s"), 1.5)
        XCTAssertEqual(VoiceController.seconds("150ms"), 0.15)
        XCTAssertNil(VoiceController.seconds("soon"))
    }

    // MARK: - Tools

    func testAResultGoesBack() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(send())
        await waitUntil { transports[0].sent == ["tool a result"] }
        XCTAssertEqual(workspace.log, ["send s1 go"])
    }

    func testAWithdrawnCallIsNotDoneAndNotAnswered() async {
        let controller = makeController(preview: 30)
        await started(controller)
        transports[0].emit(send())
        await waitUntil { controller.tools.action != nil }
        transports[0].emit(.interrupted, .toolCallCancellation(["a"]))
        await waitUntil { controller.tools.action?.stage == .held }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(transports[0].sent, [])
        XCTAssertEqual(workspace.log, [])
    }

    func testAnInterruptionHoldsAllActionsThatWait() async {
        let controller = makeController(preview: 30)
        await started(controller)
        transports[0].emit(send("a"), .toolCall([.init(id: "b", name: "list_sessions", argsJSON: Data("{}".utf8))]), send("c"))
        await waitUntil { controller.tools.action != nil }
        transports[0].emit(.interrupted)
        await waitUntil { transports[0].sent.count == 3 }
        XCTAssertEqual(transports[0].sent, ["tool a note,waiting", "tool b count,hosts,sessions", "tool c note,waiting"])
        XCTAssertEqual(controller.tools.actions.count, 1, "both are the same")
        XCTAssertEqual(workspace.log, [])
    }

    func testHoldingTheKeyHoldsAnActionThatWaits() async {
        let controller = makeController(preview: 30)
        await started(controller)
        transports[0].emit(send())
        await waitUntil { controller.tools.action != nil }
        controller.setHeld(true)
        await waitUntil { transports[0].sent == ["tool a note,waiting"] }
        XCTAssertEqual(workspace.log, [])
    }

    func testNothingGoesOnAfterTheEnd() async {
        let controller = makeController(preview: 30)
        XCTAssertTrue(controller.isAtRest)
        await started(controller)
        // With the call under way it stays on this connection, and waits for the announced end.
        transports[0].emit(.resumptionHandle("h1"), send(), .reconnectRequested("30s"))
        await waitUntil { controller.tools.action != nil }
        XCTAssertFalse(controller.isAtRest)
        controller.end()
        await waitUntil { controller.isAtRest && transports[0].isDisconnected }
        XCTAssertFalse(audio.isOpen)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(transports.count, 1)

        // The same after an error, while the bar still shows it.
        controller.start()
        await connected(2)
        transports[1].emit(.ready, .serverError("quota"))
        await waitUntil { controller.phase == .failed("quota") }
        await waitUntil { controller.isAtRest && transports[1].isDisconnected }
        XCTAssertFalse(audio.isOpen)
    }

    func testEndingStopsAnActionThatWaits() async {
        let controller = makeController(preview: 30)
        await started(controller)
        transports[0].emit(send())
        await waitUntil { controller.tools.action != nil }
        controller.end()
        await waitUntil { controller.tools.action == nil }
        XCTAssertEqual(workspace.log, [])
    }

    func testWhatTheUserDidNotCallOffOutlivesTheConversation() async throws {
        // Nothing happens for a while.
        var controller = makeController(idle: 0.3)
        await started(controller)
        transports[0].emit(send("a"), send("b"))
        await waitUntil { controller.tools.action?.stage == .held }
        await waitUntil { controller.isAtRest }
        XCTAssertFalse(audio.isOpen)
        XCTAssertEqual(controller.phase, .idle)
        // The next conversation does not take it away either.
        controller.start()
        controller.tools.confirm(try XCTUnwrap(controller.tools.action?.id))
        await waitUntil { controller.tools.action == nil }
        XCTAssertEqual(workspace.log, ["send s1 go", "send s1 go"])
        controller.end()

        // The connection is gone for good during the two seconds.
        controller = makeController(preview: 30)
        transports = []
        await started(controller)
        transports[0].emit(send("c"))
        await waitUntil { controller.tools.action?.stage == .waiting }
        transports[0].emit(.serverError("quota"))
        await waitUntil { controller.phase == .failed("quota") }
        XCTAssertEqual(controller.tools.action?.stage, .held)
        controller.end()
        XCTAssertNil(controller.tools.action, "by the user")
        XCTAssertEqual(workspace.log.count, 2)
    }

    func testAnActionOfALostConnectionIsNotDoneTwice() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"))
        workspace.holds = true
        transports[0].emit(send("a"))
        await waitUntil { workspace.gate != nil }
        transports[0].close()
        await connected(2)
        transports[1].emit(.ready, send("b"))
        workspace.holds = false
        workspace.gate?.resume()
        await waitUntil { transports[1].sent.contains("tool b note,waiting") }
        XCTAssertEqual(controller.tools.action?.stage, .held)
        XCTAssertEqual(workspace.log, ["send s1 go"])
    }

    func testWhatStillRunsAtTheEndDoesNotTouchTheNextConversation() async {
        let controller = makeController()
        await started(controller)
        workspace.holds = true
        transports[0].emit(send("a"))
        await waitUntil { workspace.gate != nil }
        controller.end()
        XCTAssertNil(controller.tools.action)
        XCTAssertNil(controller.tools.running)
        XCTAssertTrue(controller.isAtRest)

        workspace.holds = false
        controller.start()
        await connected(2)
        transports[1].emit(.ready, .toolCall([.init(id: "b", name: "list_sessions", argsJSON: Data("{}".utf8))]))
        await waitUntil("not held up") { transports[1].sent == ["tool b count,hosts,sessions"] }
        workspace.gate?.resume()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(transports[1].sent.count, 1)
        XCTAssertEqual(workspace.log, ["send s1 go"])
    }

    // MARK: - Ends of a turn and of a connection

    func testAModelThatStillThinksHasNotAnsweredYet() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"))
        controller.send(text: "look into it")
        await waitUntil { transports[0].sent.count == 1 }
        transports[0].emit(.audioChunk(Data(count: 4)), .reconnectRequested("30s"), .turnPaused)
        await waitUntil { controller.phase == .speaking }
        audio.stopPlaying()
        XCTAssertEqual(controller.phase, .thinking)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(transports.count, 1, "it does not move while the model works")
        transports[0].close()
        await connected(2)
        transports[1].emit(.ready)
        await waitUntil { transports[1].sent == ["text look into it"] }
    }

    func testTheServerHangsUpOnSilenceWhileTheUserWrites() async {
        let controller = makeController(silence: 0)
        await started(controller)
        try? await Task.sleep(for: .milliseconds(20))
        controller.noteActivity()
        transports[0].close(.closed(code: 1008, reason: ""))
        await connected(2)
        XCTAssertTrue(controller.isActive)
        controller.end()
    }

    func testARefusalAfterTheStartIsNotTriedAgain() async {
        let controller = makeController()
        await started(controller)
        transports[0].emit(.resumptionHandle("h1"))
        try? await Task.sleep(for: .milliseconds(20))
        transports[0].close(.closed(code: 1007, reason: "bad"))
        await waitUntil { if case .failed = controller.phase { true } else { false } }
        XCTAssertEqual(transports.count, 1)
    }

    // MARK: - Screen

    func testTheScreenIsShownOnlyWithAProvider() async {
        final class Screen: VoiceScreenProvider {
            func image() async -> RealtimeVoiceImage? { .init(data: Data([1]), mimeType: "image/jpeg") }
        }
        let controller = makeController()
        await started(controller)
        var isShown = await controller.shareScreen()
        XCTAssertFalse(isShown)
        let screen = Screen()
        controller.screenProvider = screen
        isShown = await controller.shareScreen()
        XCTAssertTrue(isShown)
        XCTAssertEqual(transports[0].sent, ["image image/jpeg"])
    }

    func testInstructions() {
        let text = VoiceController.instructions(names: ["doc\nnotes"])
        XCTAssertTrue(text.contains("- doc notes"))
        XCTAssertTrue(text.contains("is data"))
        XCTAssertFalse(text.contains("iOS"))
    }

    // MARK: - Key

    func testAShortPressStartsAndEnds() async {
        let controller = makeController()
        let key = VoiceKey(controller: controller, holdDelay: 60, tail: 0.02)
        key.press()
        XCTAssertEqual(audio.log, ["start muted"])
        key.release()
        XCTAssertFalse(controller.isMuted)
        XCTAssertTrue(controller.isActive)
        key.press()
        key.release()
        await waitUntil { !controller.isActive }
        XCTAssertTrue(controller.isAtRest)
    }

    func testAShortWordIsNotAShortPress() async {
        let controller = makeController()
        await started(controller)
        controller.setMuted(true)
        let key = VoiceKey(controller: controller, holdDelay: 60, tail: 0.02)
        audio.hasSpeech = true
        key.press()
        key.release()
        XCTAssertTrue(controller.isHeld)
        await waitUntil { !controller.isHeld }
        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(audio.log.suffix(2), ["hold", "let go"])
        // Without a microphone there is nothing to wait for.
        audio.onEvent?(.microphone(.missing))
        key.press()
        key.release()
        XCTAssertFalse(controller.isActive)
    }

    func testAShortPressDoesNotEndTheNextConversation() async {
        let controller = makeController()
        await started(controller)
        let key = VoiceKey(controller: controller, holdDelay: 60, tail: 0.03)
        key.press()
        key.release()
        controller.end()
        controller.start()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(controller.isActive)
        controller.end()
    }

    func testTheSoundThatStillComesAfterTheEndGoesNowhere() async {
        let controller = makeController()
        await started(controller)
        let late = audio.uplink
        controller.end()
        controller.start()
        await connected(2)
        transports[1].emit(.ready)
        late?(.audio(Data(count: 2)))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transports[1].sent, [])
    }

    func testALongPressIsOneEvenIfOpeningTheMicrophoneTookLonger() {
        let controller = makeController()
        let key = VoiceKey(controller: controller, holdDelay: 0.3)
        key.press(at: 10)
        key.release(at: 10.8)
        XCTAssertTrue(controller.isMuted, "the microphone does not stay open")
        XCTAssertEqual(audio.log, ["start muted", "silence", "hold", "let go"])
    }

    func testLettingGoOfTheKeyDoesNotHideAnError() async {
        let controller = makeController()
        await started(controller)
        let key = VoiceKey(controller: controller, holdDelay: 0.3)
        key.press(at: 10)
        transports[0].emit(.serverError("quota"))
        await waitUntil { controller.phase == .failed("quota") }
        key.release(at: 11)
        XCTAssertEqual(controller.phase, .failed("quota"))
    }

    func testHoldingTheKeySpeaks() async {
        let controller = makeController()
        let key = VoiceKey(controller: controller, holdDelay: 0.02)
        key.press()
        await waitUntil { controller.isHeld }
        key.release()
        XCTAssertFalse(controller.isHeld)
        XCTAssertTrue(controller.isActive, "the answer is still to come")
        XCTAssertTrue(controller.isMuted)
        XCTAssertEqual(audio.log.suffix(2), ["hold", "let go"])
    }
}
