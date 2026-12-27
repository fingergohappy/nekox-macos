import AVFoundation
import os

/// Makes one channel out of those of a microphone. The voice is often in only one of them, such as one input of an audio
/// interface, so silent channels must not make it quieter.
struct VoiceChannelMixer {
    private var levels: [Float] = []
    private var gains: [Float] = []

    mutating func reset() { (levels, gains) = ([], []) }

    /// With voice processing the first channel is the result, and any others are what it was made from.
    mutating func mix(_ buffer: AVAudioPCMBuffer, firstOnly: Bool = false) -> [Float] {
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        guard frames > 0, count > 0 else { return [] }
        let stride = buffer.format.isInterleaved ? count : 1
        let sample: (Int, Int) -> Float
        if buffer.format.commonFormat == .pcmFormatFloat32, let data = buffer.floatChannelData {
            sample = { channel, frame in stride == 1 ? data[channel][frame] : data[0][frame * stride + channel] }
        } else if buffer.format.commonFormat == .pcmFormatInt16, let data = buffer.int16ChannelData {
            sample = { channel, frame in Float(stride == 1 ? data[channel][frame] : data[0][frame * stride + channel]) / 32768 }
        } else {
            return []
        }
        if count == 1 || firstOnly { return (0 ..< frames).map { sample(0, $0) } }

        let isFirst = levels.count != count
        if isFirst { levels = Array(repeating: 0, count: count) }
        for channel in 0 ..< count {
            var sum: Float = 0
            for frame in 0 ..< frames { sum += sample(channel, frame) * sample(channel, frame) }
            levels[channel] = max((sum / Float(frames)).squareRoot(), levels[channel] * 0.95)
        }
        // Those within 12 dB of the loudest one.
        let limit = (levels.max() ?? 0) * 0.25
        let isActive = levels.map { $0 > 0 && $0 >= limit }
        let share = 1 / Float(max(1, isActive.count { $0 }))
        let target = isActive.map { $0 ? share : 0 }
        // A sudden change would be a click.
        let start = isFirst ? target : gains
        gains = target
        return (0 ..< frames).map { frame in
            let progress = Float(frame + 1) / Float(frames)
            var sum: Float = 0
            for channel in 0 ..< count where start[channel] > 0 || target[channel] > 0 {
                sum += sample(channel, frame) * (start[channel] + (target[channel] - start[channel]) * progress)
            }
            return sum
        }
    }
}

/// From the iOS app, apart from the channels.
final class MonoPCM16Resampler {
    let targetSampleRate: Double
    private var phase: Double = 0
    private var mixer = VoiceChannelMixer()

    init(targetSampleRate: Double = RealtimeVoiceAudioSpec.geminiLive.inputSampleRate) {
        self.targetSampleRate = targetSampleRate
    }

    func reset() {
        phase = 0
        mixer.reset()
    }

    func process(buffer: AVAudioPCMBuffer, firstChannelOnly: Bool = false) -> (pcm: Data, rms: CGFloat) {
        let mono = mixer.mix(buffer, firstOnly: firstChannelOnly)
        let sourceRate = buffer.format.sampleRate
        guard !mono.isEmpty, sourceRate > 0, targetSampleRate > 0 else { return (Data(), 0) }
        let square = mono.reduce(0.0) { $0 + Double($1 * $1) }
        let rms = CGFloat(min(1, (square / Double(mono.count)).squareRoot() * 4.5))

        var out = Data()
        out.reserveCapacity((Int(Double(mono.count) * targetSampleRate / sourceRate) + 2) * 2)
        func append(_ value: Float) {
            withUnsafeBytes(of: Int16((max(-1, min(1, value)) * 32767).rounded()).littleEndian) { out.append(contentsOf: $0) }
        }
        if abs(sourceRate - targetSampleRate) < 1 {
            phase = 0
            mono.forEach(append)
            return (out, rms)
        }

        let step = sourceRate / targetSampleRate
        let last = mono.count - 1
        func filtered(_ i: Int) -> Float {
            step < 1.5 ? mono[i] : 0.25 * mono[max(0, i - 1)] + 0.5 * mono[i] + 0.25 * mono[min(last, i + 1)]
        }
        var position = phase
        while position < Double(mono.count) {
            let index = Int(position)
            let (a, b) = (filtered(index), filtered(min(index + 1, last)))
            append(a + (b - a) * Float(position - Double(index)))
            position += step
        }
        phase = position - Double(mono.count)
        return (out, rms)
    }
}

/// Tells speech from the noise of the room by its loudness, one frame of 20 ms after the other.
struct VoiceGate {
    static let frameBytes = 640

    private var floor: Float?
    private var loudFrames = 0
    private(set) var quietFrames = 0
    private(set) var isOpen = false

    mutating func reset() { self = VoiceGate() }

    /// True from the first frames of speech until it has been quiet for `hold` frames.
    mutating func hears(_ frame: Data, hold: Int) -> Bool {
        let level = Self.decibels(frame)
        var floor = floor ?? min(level, -40)
        // Falls into every pause between words, and rises slowly enough to stay below speech.
        floor += level < floor ? (level - floor) * 0.3 : 0.04
        floor = min(max(floor, -70), -25)
        self.floor = floor

        if level > max(floor + (isOpen ? 6 : 10), isOpen ? -56 : -52) {
            loudFrames += 1
            quietFrames = 0
            // A click is shorter.
            if loudFrames >= 3 { isOpen = true }
        } else {
            loudFrames = 0
            quietFrames += 1
            if quietFrames > hold { isOpen = false }
        }
        return isOpen
    }

    static func decibels(_ frame: Data) -> Float {
        guard frame.count >= 2 else { return -100 }
        let sum = frame.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 1, by: 2).reduce(Float(0)) {
                let sample = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $1, as: Int16.self))) / 32768
                return $0 + sample * sample
            }
        }
        return max(-100, 10 * log10(sum / Float(frame.count / 2)))
    }
}

/// What leaves the microphone for the server.
enum VoiceUplink: Sendable, Equatable {
    case audio(Data)
    /// The user has stopped speaking, or let go of the key.
    case end
    /// Written by the user.
    case text(String)
}

/// Turns the sound of the microphone into what is sent. All of its state belongs to one queue, on which things happen in the
/// order in which they were asked for. Nobody waits for a lock.
final class VoiceCapture: @unchecked Sendable {
    /// The sound of one microphone, until there is another. Used by one tap, which calls one block after the other.
    final class Feed: @unchecked Sendable {
        private let capture: VoiceCapture
        private let id: Int
        private let firstChannelOnly: Bool
        private let resampler = MonoPCM16Resampler()

        fileprivate init(_ capture: VoiceCapture, id: Int, firstChannelOnly: Bool) {
            (self.capture, self.id, self.firstChannelOnly) = (capture, id, firstChannelOnly)
        }

        /// The buffer belongs to the audio system and is not kept.
        func process(_ buffer: AVAudioPCMBuffer) {
            let (pcm, _) = resampler.process(buffer: buffer, firstChannelOnly: firstChannelOnly)
            guard !pcm.isEmpty else { return }
            capture.queue.async { [capture, id] in capture.take(pcm, from: id) }
        }
    }

    /// Speech is recognized a little after it has begun.
    private static let leadFrames = 15
    /// The server ends a turn after 0.8 seconds, and wants to know about a pause of more than one.
    private static let holdFrames = 50
    private static let messageBytes = VoiceGate.frameBytes * 2

    private let queue = DispatchQueue(label: "nekox.voice.capture", qos: .userInteractive)
    private let send: @Sendable (VoiceUplink) -> Void
    private let levels: @Sendable ([CGFloat]) -> Void
    private var gate = VoiceGate()
    private var rest = Data()
    private var lead: [Data] = []
    private var message = Data()
    private var isSending = false
    private var isMuted: Bool
    private var isHeld = false
    private var hasSpoken = false
    private var isPlaying = false
    private var isHalfDuplex = false
    private var feed = 0
    private var buffers = 0
    private var frames = 0
    /// The frame in which the user began to speak.
    private var speechFrame: Int?
    /// Not on the queue, as that would come after all that still waits there.
    private let isOver = OSAllocatedUnfairLock(initialState: false)

    /// `levels` are the loudness of what is heard, for every twentieth of a second. Both are called on the queue.
    init(isMuted: Bool, send: @escaping @Sendable (VoiceUplink) -> Void, levels: @escaping @Sendable ([CGFloat]) -> Void) {
        self.isMuted = isMuted
        self.send = send
        self.levels = levels
    }

    /// How many buffers with sound have come from the current microphone. Waits for what is under way.
    var bufferCount: Int { queue.sync { buffers } }

    /// Another microphone, or the same with other processing.
    func begin(voiceProcessing: Bool) -> Feed {
        let id = queue.sync {
            // Without it the microphone hears the answer, and the model would interrupt itself.
            isHalfDuplex = !voiceProcessing
            buffers = 0
            rest = Data()
            feed += 1
            return feed
        }
        return Feed(self, id: id, firstChannelOnly: voiceProcessing)
    }

    /// Whether the user has begun to speak in the last `seconds`, also while nothing is sent.
    func hasSpeech(since seconds: Double) -> Bool {
        queue.sync { speechFrame.map { Double(frames - $0) <= seconds * 50 } ?? false }
    }

    /// At once: what still waits on the queue is dropped.
    func end() { isOver.withLock { $0 = true } }

    func setPlaying(_ playing: Bool) { queue.async { self.isPlaying = playing } }

    func setMuted(_ muted: Bool) {
        queue.async { [self] in
            isMuted = muted
            if muted, !isHeld { stop() }
        }
    }

    /// While the user holds the key everything goes out, whatever else is set.
    func setHeld(_ held: Bool) {
        queue.async { [self] in
            guard isHeld != held else { return }
            isHeld = held
            hasSpoken = false
            if !held { stop() }
        }
    }

    private func take(_ pcm: Data, from feed: Int) {
        guard feed == self.feed, !isOver.withLock({ $0 }) else { return }
        buffers += 1
        rest.append(pcm)
        var start = rest.startIndex
        while rest.endIndex - start >= VoiceGate.frameBytes {
            take(Data(rest[start ..< start + VoiceGate.frameBytes]))
            start += VoiceGate.frameBytes
        }
        rest = Data(rest[start...])
        levels(Self.levels(pcm, sampleRate: RealtimeVoiceAudioSpec.geminiLive.inputSampleRate).map { isListening ? $0 : 0 })
    }

    private var hearsAnswer: Bool { isHalfDuplex && isPlaying }
    private var isListening: Bool { isHeld || !isMuted && !hearsAnswer }

    private func take(_ frame: Data) {
        frames += 1
        let wasOpen = gate.isOpen
        let hears = (isHeld || !hearsAnswer) && gate.hears(frame, hold: isHeld ? Self.leadFrames : Self.holdFrames)
        if hears, !wasOpen, !hearsAnswer { speechFrame = frames }
        guard isListening else {
            if isSending { stop() }
            // The user speaks as soon as the key goes down, before it counts as held.
            remember(frame)
            return
        }
        if hears { hasSpoken = true }
        if isHeld, hears || !hasSpoken {
            push(frame)
        } else if isHeld {
            // The server would take a pause for the end, and the user has not finished. So it does not get to hear one.
            remember(frame)
        } else if hears {
            push(frame)
        } else {
            if isSending { stop() }
            remember(frame)
        }
    }

    private func remember(_ frame: Data) {
        lead.append(frame)
        if lead.count > Self.leadFrames { lead.removeFirst(lead.count - Self.leadFrames) }
    }

    private func push(_ frame: Data) {
        isSending = true
        for frame in lead + [frame] {
            message.append(frame)
            if message.count >= Self.messageBytes { flush() }
        }
        lead = []
    }

    private func flush() {
        guard !message.isEmpty else { return }
        send(.audio(message))
        message = Data()
    }

    private func stop() {
        lead = []
        gate.reset()
        guard isSending else { return }
        isSending = false
        flush()
        send(.end)
    }

    static func levels(_ pcm: Data, sampleRate: Double) -> [CGFloat] {
        let size = Int(sampleRate / 20) * 2
        return stride(from: 0, to: pcm.count, by: size).map { start in
            level(VoiceGate.decibels(Data(pcm.dropFirst(start).prefix(size))))
        }
    }

    /// From -50 to -10 dB, which is what speech covers.
    private static func level(_ decibels: Float) -> CGFloat { CGFloat(min(1, max(0, (decibels + 50) / 40))) }

    /// The same for what is played, straight from the samples of its only channel.
    static func levels(_ buffer: AVAudioPCMBuffer) -> [CGFloat] {
        guard let samples = buffer.floatChannelData?[0] else { return [] }
        let frames = Int(buffer.frameLength), size = max(1, Int(buffer.format.sampleRate / 20))
        return stride(from: 0, to: frames, by: size).map { start in
            let end = min(frames, start + size)
            var sum: Float = 0
            for i in start ..< end { sum += samples[i] * samples[i] }
            return level(10 * log10(sum / Float(end - start)))
        }
    }
}

/// The loudness of the answer while there is one. The tap goes on through the silence, of which only the beginning is told.
final class VoiceMeter: @unchecked Sendable {
    private let tell: @Sendable ([CGFloat]) -> Void
    private var isSilent = true

    init(_ tell: @escaping @Sendable ([CGFloat]) -> Void) { self.tell = tell }

    func process(_ buffer: AVAudioPCMBuffer) {
        let levels = VoiceCapture.levels(buffer)
        let wasSilent = isSilent
        isSilent = levels.allSatisfy { $0 == 0 }
        if !isSilent || !wasSilent { tell(levels) }
    }
}
