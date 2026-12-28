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

    /// One microphone, whose sound has been dealt with as soon as this returns.
    private func feed(_ feed: VoiceCapture.Feed, _ capture: VoiceCapture, _ volume: Float, tenths: Int) throws {
        for i in 0 ..< tenths { try feed.process(buffer([volume], start: i * 4800)) }
        _ = capture.bufferCount
    }

    func testSilenceIsNotSent() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: true)
        try feed(microphone, capture, 0.0005, tenths: 20)
        XCTAssertEqual(sent.take(), [])

        try feed(microphone, capture, 0.3, tenths: 5)
        let speech = sent.take()
        // With what came just before, as the first sounds of a word are quiet.
        XCTAssertGreaterThan(speech.reduce(0, +), 5 * 3200 + 3200)
        XCTAssertFalse(speech.contains(0))

        try feed(microphone, capture, 0.0005, tenths: 20)
        let after = sent.take()
        XCTAssertEqual(after.last, 0)
        XCTAssertEqual(after.count { $0 == 0 }, 1)
        XCTAssertLessThan(after.reduce(0, +), 12 * 3200)
    }

    func testMuteStopsAtOnce() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: true)
        try feed(microphone, capture, 0.0005, tenths: 5)
        try feed(microphone, capture, 0.3, tenths: 3)
        _ = sent.take()
        capture.setMuted(true)
        _ = capture.bufferCount
        XCTAssertEqual(sent.take().last, 0)
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertEqual(sent.take(), [])
    }

    func testWithoutEchoCancellationAnAnswerIsNotHeard() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: false)
        capture.setPlaying(true)
        _ = capture.bufferCount
        try feed(microphone, capture, 0.0005, tenths: 5)
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertEqual(sent.take(), [])
        // The key is stronger.
        capture.setHeld(true)
        _ = capture.bufferCount
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertFalse(sent.take().isEmpty)
        capture.setHeld(false)
        _ = capture.bufferCount
        XCTAssertEqual(sent.take().last, 0)
        capture.setPlaying(false)
        _ = capture.bufferCount
        try feed(microphone, capture, 0.0005, tenths: 5)
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertFalse(sent.take().isEmpty)
    }

    func testAHeldKeySpeaksThoughMuted() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: true, send: sent.add, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: true)
        try feed(microphone, capture, 0.3, tenths: 10)
        XCTAssertEqual(sent.take(), [])
        capture.setHeld(true)
        _ = capture.bufferCount
        try feed(microphone, capture, 0.3, tenths: 10)
        capture.setHeld(false)
        _ = capture.bufferCount
        let all = sent.take()
        XCTAssertEqual(all.last, 0)
        // The 0.3 seconds before it counted as held are part of it.
        XCTAssertEqual(all.reduce(0, +), 13 * 3200)
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertEqual(sent.take(), [])
    }

    func testAPauseWhileHeldIsNotSentAsSilence() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: true, send: sent.add, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: true)
        capture.setHeld(true)
        _ = capture.bufferCount
        // A voice too quiet to be recognized still goes out.
        try feed(microphone, capture, 0.0005, tenths: 5)
        XCTAssertGreaterThanOrEqual(sent.take().reduce(0, +), 5 * 3200 - VoiceGate.frameBytes)
        try feed(microphone, capture, 0.3, tenths: 5)
        _ = sent.take()
        try feed(microphone, capture, 0.0005, tenths: 30)
        let pause = sent.take()
        XCTAssertFalse(pause.contains(0), "the user has not finished")
        XCTAssertLessThan(pause.reduce(0, +), 5 * 3200)
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertGreaterThan(sent.take().reduce(0, +), 5 * 3200)
    }

    func testLevels() throws {
        let loud = try MonoPCM16Resampler().process(buffer: buffer([0.5])).pcm
        let levels = VoiceCapture.levels(loud, sampleRate: 16_000)
        XCTAssertEqual(levels.count, 2)
        XCTAssertGreaterThan(levels[0], 0.8)
        XCTAssertEqual(VoiceCapture.levels(Data(count: 1600), sampleRate: 16_000), [0])
    }

    func testALateBufferOfTheLastMicrophoneDoesNotCount() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in })
        let earlier = capture.begin(voiceProcessing: true)
        let microphone = capture.begin(voiceProcessing: true)
        try feed(earlier, capture, 0.3, tenths: 5)
        XCTAssertEqual(capture.bufferCount, 0)
        XCTAssertEqual(sent.take(), [])
        // One without sound is no sign of life.
        microphone.process(try buffer([0.3], frames: 0))
        XCTAssertEqual(capture.bufferCount, 0)
        try feed(microphone, capture, 0.3, tenths: 5)
        XCTAssertEqual(capture.bufferCount, 5)
        XCTAssertFalse(sent.take().isEmpty)
    }

    /// Whatever happens to the sound afterwards, the thread of the audio system does not wait for it.
    func testAShortWordIsNoticedAlsoWhileMuted() throws {
        let sent = Sent()
        let capture = VoiceCapture(isMuted: true, send: sent.add, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: true)
        try feed(microphone, capture, 0.0005, tenths: 5)
        XCTAssertFalse(capture.hasSpeech(since: 1))
        // The word is over before the key counts as held.
        try feed(microphone, capture, 0.3, tenths: 2)
        XCTAssertEqual(sent.take(), [])
        capture.setHeld(true)
        try feed(microphone, capture, 0.0005, tenths: 2)
        XCTAssertTrue(capture.hasSpeech(since: 0.45))
        XCTAssertFalse(capture.hasSpeech(since: 0.2), "it began earlier")
        capture.setHeld(false)
        XCTAssertFalse(capture.hasSpeech(since: 0.2))
        let bytes = sent.take()
        XCTAssertGreaterThanOrEqual(bytes.reduce(0, +), 6400 + 640, "all of it goes out")
        XCTAssertEqual(bytes.last, 0)
    }

    func testWhatStillWaitsAtTheEndIsDropped() throws {
        let sent = Sent()
        let gate = DispatchSemaphore(value: 0)
        let capture = VoiceCapture(isMuted: false, send: sent.add, levels: { _ in gate.wait() })
        let microphone = capture.begin(voiceProcessing: true)
        for i in 0 ..< 5 { try microphone.process(buffer([0.3], start: i * 4800)) }
        // The first one is under way.
        Thread.sleep(forTimeInterval: 0.05)
        _ = sent.take()
        capture.end()
        for _ in 0 ..< 5 { gate.signal() }
        XCTAssertEqual(capture.bufferCount, 1)
        XCTAssertEqual(sent.take(), [])
    }

    func testTheAudioThreadWaitsForNobody() throws {
        let blocked = DispatchSemaphore(value: 0), done = expectation(description: "the tap has returned")
        let capture = VoiceCapture(isMuted: false, send: { _ in }, levels: { _ in blocked.wait() })
        let microphone = capture.begin(voiceProcessing: true)
        nonisolated(unsafe) let sound = try buffer([0.3])
        Thread.detachNewThread {
            for _ in 0 ..< 5 { microphone.process(sound) }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        for _ in 0 ..< 5 { blocked.signal() }
        XCTAssertEqual(capture.bufferCount, 5)
    }

    func testATenthOfASecondCostsLittle() throws {
        let capture = VoiceCapture(isMuted: false, send: { _ in }, levels: { _ in })
        let microphone = capture.begin(voiceProcessing: true)
        let sound = try buffer([0.3, 0.3, 0.3])
        var times: [Double] = []
        for _ in 0 ..< 200 {
            let start = DispatchTime.now().uptimeNanoseconds
            microphone.process(sound)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        times.sort()
        print("voice tap: median \(times[100]) ms, slowest \(times[199]) ms, for 100 ms of sound")
        XCTAssertLessThan(times[100], 20)
    }

    /// The tap of an engine that renders by hand, so without any device: not the thread that renders.
    func testATapIsNotCalledWhereTheSoundIsRendered() throws {
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var threads: Set<UInt> = [], queues: Set<String> = []
        }
        let seen = Seen(), engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2400)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        player.installTap(onBus: 0, bufferSize: 2400, format: nil, block: { @Sendable _, _ in
            seen.lock.withLock {
                seen.threads.insert(UInt(bitPattern: pthread_self()))
                seen.queues.insert(String(cString: __dispatch_queue_get_label(nil)))
            }
        })
        try engine.start()
        player.play()
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2400))
        for _ in 0 ..< 20 { _ = try engine.renderOffline(2400, to: output) }
        Thread.sleep(forTimeInterval: 0.2)
        player.removeTap(onBus: 0)
        engine.stop()
        let (threads, queues) = seen.lock.withLock { (seen.threads, seen.queues) }
        print("voice tap queues: \(queues)")
        XCTAssertFalse(threads.isEmpty)
        XCTAssertFalse(threads.contains(UInt(bitPattern: pthread_self())))
    }

    func testSilenceOfTheSpeakerIsToldOnce() throws {
        final class Told: @unchecked Sendable { var values: [[CGFloat]] = [] }
        let told = Told()
        let meter = VoiceMeter { told.values.append($0) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        func play(_ volume: Float) throws {
            let sound = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2400))
            sound.frameLength = 2400
            for i in 0 ..< 2400 { sound.floatChannelData![0][i] = sin(Float(i) * 0.1) * volume }
            meter.process(sound)
        }
        for _ in 0 ..< 10 { try play(0) }
        XCTAssertTrue(told.values.isEmpty)
        try play(0.5)
        XCTAssertGreaterThan(told.values[0].min() ?? 0, 0.8)
        for _ in 0 ..< 10 { try play(0) }
        XCTAssertEqual(told.values.count, 2)
        XCTAssertEqual(told.values[1], [0, 0])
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
