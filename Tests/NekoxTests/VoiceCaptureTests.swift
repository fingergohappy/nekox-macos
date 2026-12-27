import AVFoundation
@testable import Nekox
import XCTest

final class VoiceCaptureTests: XCTestCase {
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [VoiceUplink] = []
        func add(_ item: VoiceUplink) { lock.withLock { items.append(item) } }
        /// Bytes of sound, with a 0 for every end.
        func take() -> [Int] {
            lock.withLock {
                defer { items = [] }
                return items.map { if case let .audio(data) = $0 { data.count } else { 0 } }
            }
        }
    }

    /// One volume per channel. The sound is a tone that goes on from `start`.
    private func buffer(_ volumes: [Float], rate: Double = 48_000, start: Int = 0, frames: Int = 4800) throws -> AVAudioPCMBuffer {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(volumes.count)))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try XCTUnwrap(buffer.floatChannelData)
        for (channel, volume) in volumes.enumerated() {
            for i in 0 ..< frames { data[channel][i] = sin(Float(start + i) * 2 * .pi * 440 / Float(rate)) * volume }
        }
        return buffer
    }

    // MARK: - From the iOS app

    func testDownsamplesToOneChannel() throws {
        let result = try MonoPCM16Resampler(targetSampleRate: 16_000).process(buffer: buffer([0.5, 0]))
        XCTAssertEqual(result.pcm.count, 3200)
        XCTAssertGreaterThan(result.rms, 0.2)
    }

    func testBuffersOfAnyLengthJoinWithoutAGap() throws {
        let whole = try MonoPCM16Resampler().process(buffer: buffer([0.5]))
        let resampler = MonoPCM16Resampler()
        let parts = try resampler.process(buffer: buffer([0.5], frames: 1025)).pcm
            + resampler.process(buffer: buffer([0.5], start: 1025, frames: 4800 - 1025)).pcm
        XCTAssertEqual(parts.count, whole.pcm.count)
    }

    // MARK: - Channels

    func testSilentChannelsDoNotMakeTheVoiceQuieter() throws {
        var mixer = VoiceChannelMixer()
        for volumes in [[0, 0, 0.5, 0], [0.5, 0.5], [0.5, 0.5, 0, 0.01]] as [[Float]] {
            mixer.reset()
            XCTAssertEqual(try mixer.mix(buffer(volumes)).max() ?? 0, 0.5, accuracy: 0.01, "\(volumes)")
        }
        mixer.reset()
        XCTAssertEqual(try mixer.mix(buffer([0, 0])).max(), 0)
    }

    func testOnlyTheFirstChannelCountsWithVoiceProcessing() throws {
        var mixer = VoiceChannelMixer()
        XCTAssertEqual(try mixer.mix(buffer([0.1, 0.9, 0.9]), firstOnly: true).max() ?? 0, 0.1, accuracy: 0.01)
    }

    // MARK: - What goes out

    private func feed(_ capture: VoiceCapture, _ volume: Float, tenths: Int) throws {
        for i in 0 ..< tenths { try capture.process(buffer([volume], start: i * 4800)) }
    }

    func testSilenceIsNotSent() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        capture.begin(voiceProcessing: true)
        try feed(capture, 0.0005, tenths: 20)
        XCTAssertEqual(sent.take(), [])

        try feed(capture, 0.3, tenths: 5)
        let speech = sent.take()
        // With what came just before, as the first sounds of a word are quiet.
        XCTAssertGreaterThan(speech.reduce(0, +), 5 * 3200 + 3200)
        XCTAssertFalse(speech.contains(0))

        try feed(capture, 0.0005, tenths: 20)
        let after = sent.take()
        XCTAssertEqual(after.last, 0)
        XCTAssertEqual(after.count { $0 == 0 }, 1)
        XCTAssertLessThan(after.reduce(0, +), 12 * 3200)
    }

    func testMuteStopsAtOnce() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        capture.begin(voiceProcessing: true)
        try feed(capture, 0.0005, tenths: 5)
        try feed(capture, 0.3, tenths: 3)
        _ = sent.take()
        capture.setMuted(true)
        XCTAssertEqual(sent.take().last, 0)
        try feed(capture, 0.3, tenths: 5)
        XCTAssertEqual(sent.take(), [])
    }

    func testWithoutEchoCancellationAnAnswerIsNotHeard() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        capture.begin(voiceProcessing: false)
        capture.setPlaying(true)
        try feed(capture, 0.0005, tenths: 5)
        try feed(capture, 0.3, tenths: 5)
        XCTAssertEqual(sent.take(), [])
        // The key is stronger.
        capture.setHeld(true)
        try feed(capture, 0.3, tenths: 5)
        XCTAssertFalse(sent.take().isEmpty)
        capture.setHeld(false)
        XCTAssertEqual(sent.take().last, 0)
        capture.setPlaying(false)
        try feed(capture, 0.0005, tenths: 5)
        try feed(capture, 0.3, tenths: 5)
        XCTAssertFalse(sent.take().isEmpty)
    }

    func testAHeldKeySpeaksThoughMuted() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: true, send: sent.add, levels: { _ in })
        capture.begin(voiceProcessing: true)
        try feed(capture, 0.3, tenths: 10)
        XCTAssertEqual(sent.take(), [])
        capture.setHeld(true)
        try feed(capture, 0.3, tenths: 10)
        capture.setHeld(false)
        let all = sent.take()
        XCTAssertEqual(all.last, 0)
        // The 0.3 seconds before it counted as held are part of it.
        XCTAssertEqual(all.reduce(0, +), 13 * 3200)
        try feed(capture, 0.3, tenths: 5)
        XCTAssertEqual(sent.take(), [])
    }

    func testAPauseWhileHeldIsNotSentAsSilence() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: true, send: sent.add, levels: { _ in })
        capture.begin(voiceProcessing: true)
        capture.setHeld(true)
        // A voice too quiet to be recognized still goes out.
        try feed(capture, 0.0005, tenths: 5)
        XCTAssertGreaterThanOrEqual(sent.take().reduce(0, +), 5 * 3200 - VoiceGate.frameBytes)
        try feed(capture, 0.3, tenths: 5)
        _ = sent.take()
        try feed(capture, 0.0005, tenths: 30)
        let pause = sent.take()
        XCTAssertFalse(pause.contains(0), "the user has not finished")
        XCTAssertLessThan(pause.reduce(0, +), 5 * 3200)
        try feed(capture, 0.3, tenths: 5)
        XCTAssertGreaterThan(sent.take().reduce(0, +), 5 * 3200)
    }

    func testLevels() throws {
        let loud = try MonoPCM16Resampler().process(buffer: buffer([0.5])).pcm
        let levels = VoiceCapture.levels(loud, sampleRate: 16_000)
        XCTAssertEqual(levels.count, 2)
        XCTAssertGreaterThan(levels[0], 0.8)
        XCTAssertEqual(VoiceCapture.levels(Data(count: 1600), sampleRate: 16_000), [0])
    }

    /// With no devices at all, so that nothing is opened in a test.
    @MainActor
    func testNothingIsLeftAfterTheEnd() {
        let audio = VoiceAudioIO(devices: { VoiceDevices() })
        XCTAssertTrue(audio.isAtRest)
        audio.start(isMuted: false, uplink: { _ in }, onEvent: { _ in })
        audio.setHeld(true)
        audio.setHeld(false)
        XCTAssertFalse(audio.isAtRest)
        audio.stop()
        XCTAssertTrue(audio.isAtRest)
    }
}
