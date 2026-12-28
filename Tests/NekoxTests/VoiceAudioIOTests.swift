import AVFoundation
@testable import Nekox
import XCTest

/// With an engine that only writes down what is asked of it. No device is opened.
@MainActor
final class VoiceAudioIOTests: XCTestCase {
    private final class Engine: VoiceEngine {
        var log: [String] = []
        var isRunning = false
        var refusesVoiceProcessing = false
        var refusesStart = false
        var isInputMuted = false
        private(set) var changed: (@Sendable () -> Void)?
        private(set) var muted: (@Sendable (Bool) -> Bool)?

        func onChange(_ body: @escaping @Sendable () -> Void) {
            log.append("observe")
            changed = body
        }
        func addPlayer(format _: AVAudioFormat?) { log.append("player") }
        func enableVoiceProcessing() throws {
            log.append("voice processing")
            if refusesVoiceProcessing { throw CancellationError() }
        }
        func inputFormat() -> AVAudioFormat {
            log.append("format")
            return AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        }
        func tapInput(bufferSize _: AVAudioFrameCount, _: @escaping AVAudioNodeTapBlock) { log.append("tap input") }
        func tapPlayer(bufferSize _: AVAudioFrameCount, _: @escaping AVAudioNodeTapBlock) { log.append("tap player") }
        func start() throws {
            log.append("start")
            if refusesStart { throw CancellationError() }
            isRunning = true
        }
        func play() { log.append("play") }
        func stopPlaying() { log.append("silence") }
        func schedule(_: AVAudioPCMBuffer, _: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void) { log.append("schedule") }
        func close() {
            log.append("close")
            isRunning = false
        }
        func setInputMuted(_ muted: Bool) throws {
            isInputMuted = muted
            _ = self.muted?(muted)
        }
        func listenForMute(_ handler: (@Sendable (Bool) -> Bool)?) { muted = handler }
    }

    private var engines: [Engine] = []
    private var events: [VoiceAudioEvent] = []
    private var permission = AVAudioApplication.recordPermission.granted
    private var questions: [@Sendable (Bool) -> Void] = []

    private func makeAudio(_ devices: VoiceDevices = VoiceDevices(input: "in", output: "out"), _ prepare: @escaping (Engine, Int) -> Void = { _, _ in }) -> VoiceAudioIO {
        VoiceAudioIO(
            devices: { devices }, permission: { [unowned self] in permission }, requestPermission: { [unowned self] in questions.append($0) },
            makeEngine: { [unowned self] in
                let engine = Engine()
                prepare(engine, engines.count)
                engines.append(engine)
                return engine
            }
        )
    }

    private func start(_ audio: VoiceAudioIO) {
        audio.start(isMuted: false, uplink: { _ in }, onEvent: { [unowned self] in events.append($0) })
    }

    func testTheEngineIsBuiltInOrder() {
        let audio = makeAudio()
        start(audio)
        XCTAssertEqual(engines[0].log, ["observe", "player", "voice processing", "format", "tap input", "tap player", "start", "play"])
        audio.stop()
        XCTAssertEqual(engines[0].log.last, "close")
        XCTAssertNil(engines[0].muted)
        XCTAssertTrue(audio.isAtRest)
    }

    func testAChangeWhileItStartsIsNotMissed() async {
        // The system stops the engine as soon as it has started.
        let audio = makeAudio { engine, index in if index == 0 { engine.refusesStart = false } }
        start(audio)
        engines[0].isRunning = false
        engines[0].changed?()
        await waitUntil("another engine") { engines.count == 2 }
        XCTAssertTrue(engines[1].isRunning)
        audio.stop()
    }

    func testWithoutVoiceProcessingItGoesOn() {
        let audio = makeAudio { engine, _ in engine.refusesVoiceProcessing = true }
        start(audio)
        XCTAssertEqual(engines.count, 2)
        XCTAssertEqual(engines[0].log.last, "close")
        XCTAssertFalse(engines[1].log.contains("voice processing"))
        XCTAssertEqual(events.last, .microphone(.ready(cancelsEcho: false)))
        audio.stop()
    }

    func testAFailingSpeakerIsNotTheFaultOfAMicrophoneThatIsNotInUse() {
        permission = .undetermined
        let audio = makeAudio { engine, _ in engine.refusesStart = true }
        start(audio)
        XCTAssertEqual(events, [.speaker(isAvailable: false), .microphone(.asking)])
        XCTAssertEqual(engines.count, 1)
        // The user is asked once, however often the devices change.
        audio.rebuild()
        audio.rebuild()
        XCTAssertEqual(questions.count, 1)
        audio.stop()
        // A new conversation asks for itself.
        start(audio)
        XCTAssertEqual(questions.count, 2)
        audio.stop()
    }

    func testOnlyWhatWasInUseIsGivenUp() {
        var given = VoiceGivenUp()
        given.next(isRecording: true)
        XCTAssertEqual(given, VoiceGivenUp(voiceProcessing: true))
        given.next(isRecording: true)
        XCTAssertEqual(given, VoiceGivenUp(voiceProcessing: true, microphone: true))
        given.next(isRecording: false)
        XCTAssertEqual(given, VoiceGivenUp(voiceProcessing: true, microphone: true, speaker: true))
        given = VoiceGivenUp()
        given.next(isRecording: false)
        XCTAssertEqual(given, VoiceGivenUp(speaker: true))
    }

    func testTheHeadphonesMuteAndTheButtonDoesNotEcho() async {
        let audio = makeAudio()
        start(audio)
        audio.setMuted(true)
        audio.setMuted(false)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(events.contains(.muted(true)) || events.contains(.muted(false)))
        _ = engines[0].muted?(true)
        await waitUntil("muted") { events.last == .muted(true) }
        audio.stop()
    }

    func testMuteEchoes() {
        var echo = VoiceMuteEcho()
        echo.expect(true, at: 0)
        echo.expect(false, at: 0.1)
        XCTAssertTrue(echo.isOwn(true, at: 0.2))
        XCTAssertTrue(echo.isOwn(false, at: 0.2))
        XCTAssertFalse(echo.isOwn(true, at: 0.3), "that was the user")
        // Two changes that arrive as one.
        echo.expect(true, at: 1)
        echo.expect(false, at: 1)
        XCTAssertTrue(echo.isOwn(false, at: 1.1))
        XCTAssertFalse(echo.isOwn(true, at: 1.2))
        // One that never arrives does not swallow a later gesture.
        echo.expect(true, at: 2)
        XCTAssertFalse(echo.isOwn(true, at: 4))
    }
}
