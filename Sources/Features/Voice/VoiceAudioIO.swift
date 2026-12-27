import AVFAudio
import CoreAudio
import Observation

enum VoiceMicrophone: Sendable, Equatable {
    /// There is none, as on a Mac mini. Typing works.
    case missing
    /// The user has not answered the system's question yet.
    case asking
    case denied
    case failed
    /// Without echo cancellation it is off while an answer plays.
    case ready(cancelsEcho: Bool)

    var isReady: Bool { if case .ready = self { true } else { false } }
}

enum VoiceAudioEvent: Sendable, Equatable {
    case microphone(VoiceMicrophone)
    case speaker(isAvailable: Bool)
    /// The loudness of the user, for every twentieth of a second.
    case heard([CGFloat])
    /// That of the answer, as it comes out of the speaker.
    case spoken([CGFloat])
    case playing(Bool)
    /// By the user's headphones.
    case muted(Bool)
}

/// The sound of one session. Tests have their own, which opens nothing.
@MainActor
protocol VoiceAudio: AnyObject {
    /// `uplink` is called on an audio thread, in order.
    func start(isMuted: Bool, uplink: @escaping @Sendable (VoiceUplink) -> Void, onEvent: @escaping @MainActor (VoiceAudioEvent) -> Void)
    func play(_ pcm: Data)
    func stopPlaying()
    func setMuted(_ muted: Bool)
    func setHeld(_ held: Bool)
    /// Gives back the microphone and the speaker at once.
    func stop()
}

/// The devices that the user has chosen in the system.
struct VoiceDevices: Sendable, Equatable {
    var input: String?
    var output: String?

    static func current() -> VoiceDevices {
        VoiceDevices(
            input: uid(kAudioHardwarePropertyDefaultInputDevice),
            output: uid(kAudioHardwarePropertyDefaultOutputDevice)
        )
    }

    /// The name of the microphone that the user has chosen.
    static func inputName() -> String? {
        guard let device = device(kAudioHardwarePropertyDefaultInputDevice) else { return nil }
        return string(kAudioObjectPropertyName, of: device)
    }

    fileprivate static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func uid(_ selector: AudioObjectPropertySelector) -> String? {
        device(selector).flatMap { string(kAudioDevicePropertyDeviceUID, of: $0) }
    }

    private static func device(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = address(selector)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func string(_ selector: AudioObjectPropertySelector, of device: AudioObjectID) -> String? {
        var address = address(selector)
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }
}

/// The microphone for the settings. Looking at it does not open it.
@MainActor
@Observable
final class VoiceMicrophoneName {
    private(set) var name: String?
    private(set) var isDenied = false
    @ObservationIgnored private var deviceWatch: VoiceDeviceWatch?

    func watch() {
        read()
        deviceWatch = VoiceDeviceWatch { [weak self] in Task { @MainActor in self?.read() } }
    }

    func stop() { deviceWatch = nil }

    private func read() {
        name = VoiceDevices.inputName()
        isDenied = AVAudioApplication.shared.recordPermission == .denied
    }
}

/// Tells when the user chooses another device, for as long as it exists.
private final class VoiceDeviceWatch: @unchecked Sendable {
    private static let selectors = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice]
    private let queue = DispatchQueue(label: "nekox.voice.devices")
    private let listener: AudioObjectPropertyListenerBlock

    init(_ changed: @escaping @Sendable () -> Void) {
        listener = { _, _ in changed() }
        for selector in Self.selectors {
            var address = VoiceDevices.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        }
    }

    deinit {
        for selector in Self.selectors {
            var address = VoiceDevices.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        }
    }
}

@MainActor
final class VoiceAudioIO: VoiceAudio {
    /// What has not worked with the present devices, and is not tried again until they change.
    private struct GivenUp: Equatable {
        var voiceProcessing = false
        var microphone = false
        var speaker = false
    }

    private let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: RealtimeVoiceAudioSpec.geminiLive.outputSampleRate, channels: 1, interleaved: false
    )
    private var onEvent: (@MainActor (VoiceAudioEvent) -> Void)?
    private var capture: VoiceCapture?
    private var watch: VoiceDeviceWatch?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var engineObserver: (any NSObjectProtocol)?
    private var devices = VoiceDevices()
    private var givenUp = GivenUp()
    private var rebuilds: [TimeInterval] = []
    private var rebuildTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var tailTask: Task<Void, Never>?
    private var releaseTask: Task<Void, Never>?
    /// What has not been heard yet. It outlives the engine, so an answer goes on with the next device.
    private var unheard: [(id: Int, pcm: Data)] = []
    private var lastID = 0
    private var isPlaying = false
    private var isMuted = false
    private var listensForGesture = false
    /// The change that comes from here and not from the headphones.
    private var ownMute: Bool?
    /// Counts sessions, so that what comes late from an earlier one is recognized.
    private var run = 0
    private let currentDevices: () -> VoiceDevices

    init(devices: @escaping () -> VoiceDevices = { .current() }) { currentDevices = devices }

    func start(isMuted: Bool, uplink: @escaping @Sendable (VoiceUplink) -> Void, onEvent: @escaping @MainActor (VoiceAudioEvent) -> Void) {
        stop()
        let run = run
        self.onEvent = onEvent
        self.isMuted = isMuted
        capture = VoiceCapture(isMuted: isMuted, send: uplink, levels: Self.hop { [weak self] levels in
            guard self?.run == run else { return }
            self?.onEvent?(.heard(levels))
        })
        watch = VoiceDeviceWatch(Self.hop { [weak self] in
            guard self?.run == run else { return }
            self?.scheduleRebuild()
        })
        devices = currentDevices()
        rebuild()
    }

    func stop() {
        run += 1
        for task in [rebuildTask, checkTask, tailTask, releaseTask] { task?.cancel() }
        (rebuildTask, checkTask, tailTask, releaseTask) = (nil, nil, nil, nil)
        watch = nil
        tearDown()
        capture = nil
        onEvent = nil
        unheard = []
        isPlaying = false
        givenUp = GivenUp()
        rebuilds = []
    }

    /// Nothing is open, listened to or waited for.
    var isAtRest: Bool {
        engine == nil && player == nil && engineObserver == nil && watch == nil && capture == nil
            && [rebuildTask, checkTask, tailTask, releaseTask].allSatisfy { $0 == nil }
    }

    func setHeld(_ held: Bool) {
        releaseTask?.cancel()
        if held {
            capture?.setHeld(true)
            setSystemMuted(false)
        } else {
            // The end of the last word is still on its way from the microphone.
            releaseTask = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil, let self else { return }
                capture?.setHeld(false)
                setSystemMuted(isMuted)
            }
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        capture?.setMuted(muted)
        setSystemMuted(muted)
    }

    /// Keeps the headphones' own idea of it the same.
    private func setSystemMuted(_ muted: Bool) {
        guard listensForGesture, AVAudioApplication.shared.isInputMuted != muted else { return }
        ownMute = muted
        try? AVAudioApplication.shared.setInputMuted(muted)
    }

    // MARK: - Playing

    func play(_ pcm: Data) {
        guard onEvent != nil, devices.output != nil, !givenUp.speaker, pcm.count >= 2 else { return }
        lastID += 1
        unheard.append((lastID, pcm))
        setPlaying(true)
        schedule(lastID, pcm)
    }

    func stopPlaying() {
        unheard = []
        player?.stop()
        if engine?.isRunning == true { player?.play() }
        setPlaying(false)
    }

    private func schedule(_ id: Int, _ pcm: Data) {
        guard let engine, engine.isRunning, let player, let buffer = playbackBuffer(pcm) else { return }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: Self.hop { [weak self, weak player] _ in
            // A player that has been stopped reports its buffers as well.
            guard let self, let player, self.player === player, let index = unheard.firstIndex(where: { $0.id == id }) else { return }
            unheard.removeFirst(index + 1)
            if unheard.isEmpty { setPlaying(false) }
        })
    }

    private func playbackBuffer(_ pcm: Data) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard let playbackFormat, let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { bytes in
            for i in 0 ..< frames {
                samples[i] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
            }
        }
        return buffer
    }

    private func setPlaying(_ playing: Bool) {
        tailTask?.cancel()
        if playing {
            capture?.setPlaying(true)
        } else {
            // The room is still loud for a moment.
            tailTask = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                self?.capture?.setPlaying(false)
            }
        }
        guard isPlaying != playing else { return }
        isPlaying = playing
        onEvent?(.playing(playing))
    }

    // MARK: - Engine

    private func scheduleRebuild() {
        rebuildTask?.cancel()
        // One change of device comes as several notifications.
        rebuildTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil, let self, onEvent != nil else { return }
            if currentDevices() == devices {
                if engine?.isRunning == true { return }
                let time = ProcessInfo.processInfo.systemUptime
                rebuilds = rebuilds.filter { time - $0 < 10 } + [time]
                if rebuilds.count > 3 { giveUpNext() }
            }
            rebuild()
        }
    }

    private func giveUpNext() {
        rebuilds = []
        if devices.input != nil, !givenUp.microphone {
            if givenUp.voiceProcessing { givenUp.microphone = true } else { givenUp.voiceProcessing = true }
        } else {
            givenUp.speaker = true
        }
    }

    /// Builds the engine for the present devices, with less and less until it starts.
    private func rebuild() {
        while true {
            tearDown()
            // Every time anew: a microphone that is gone must not be asked for.
            let now = currentDevices()
            if now != devices {
                devices = now
                givenUp = GivenUp()
                rebuilds = []
            }
            let microphone = microphone()
            let hasSpeaker = devices.output != nil && !givenUp.speaker
            if !hasSpeaker { stopPlaying() }
            if microphone.isReady || hasSpeaker, !build(microphone: microphone, hasSpeaker: hasSpeaker) {
                giveUpNext()
                continue
            }
            onEvent?(.speaker(isAvailable: hasSpeaker))
            onEvent?(.microphone(microphone))
            return
        }
    }

    private func microphone() -> VoiceMicrophone {
        guard devices.input != nil else { return .missing }
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return givenUp.microphone ? .failed : .ready(cancelsEcho: !givenUp.voiceProcessing)
        case .denied: return .denied
        case .undetermined:
            let run = run
            AVAudioApplication.requestRecordPermission(completionHandler: Self.hop { [weak self] _ in
                guard let self, self.run == run, onEvent != nil else { return }
                rebuild()
            })
            return .asking
        @unknown default: return .denied
        }
    }

    private func build(microphone: VoiceMicrophone, hasSpeaker: Bool) -> Bool {
        let engine = AVAudioEngine()
        self.engine = engine
        // Without a microphone even asking for the input node is an exception.
        if case let .ready(cancelsEcho) = microphone, let capture {
            let input = engine.inputNode
            if cancelsEcho {
                do { try input.setVoiceProcessingEnabled(true) } catch { return false }
                // The user's music goes on at almost its own volume.
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return false }
            capture.begin(voiceProcessing: cancelsEcho)
            input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format, block: Self.tap(capture))
        }
        if hasSpeaker {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
            let run = run
            player.installTap(onBus: 0, bufferSize: 2400, format: playbackFormat, block: Self.meter(Self.hop { [weak self] levels in
                guard let self, self.run == run, isPlaying else { return }
                onEvent?(.spoken(levels))
            }))
            self.player = player
        }
        engine.prepare()
        do { try engine.start() } catch { return false }

        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil,
            using: Self.hop { [weak self, weak engine] (_: Notification) in
                guard let self, let engine, self.engine === engine else { return }
                scheduleRebuild()
            }
        )
        player?.play()
        for (id, pcm) in unheard { schedule(id, pcm) }
        if microphone.isReady {
            listenForMuteGesture()
            checkMicrophone(engine)
        }
        return true
    }

    /// Voice processing can start and then deliver nothing.
    private func checkMicrophone(_ engine: AVAudioEngine) {
        checkTask = Task { [weak self, weak engine] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil,
                  let self, let engine, self.engine === engine, capture?.bufferCount == 0 else { return }
            giveUpNext()
            rebuild()
        }
    }

    private func listenForMuteGesture() {
        let run = run
        try? AVAudioApplication.shared.setInputMuteStateChangeHandler(Self.muteHandler { [weak self] muted in
            guard let self, self.run == run else { return }
            defer { ownMute = nil }
            if muted == ownMute { return }
            isMuted = muted
            capture?.setMuted(muted)
            onEvent?(.muted(muted))
        })
        listensForGesture = true
        setSystemMuted(isMuted)
    }

    private func tearDown() {
        checkTask?.cancel()
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        guard let engine else { return }
        if listensForGesture {
            listensForGesture = false
            try? AVAudioApplication.shared.setInputMuteStateChangeHandler(nil)
        }
        let player = player
        self.player = nil
        self.engine = nil
        player?.stop()
        engine.stop()
    }

    // MARK: - Other threads

    // A closure written in a method of this class belongs to the main actor, and traps on the thread of the audio system.

    private nonisolated static func tap(_ capture: VoiceCapture) -> AVAudioNodeTapBlock {
        { buffer, _ in capture.process(buffer) }
    }

    private nonisolated static func meter(_ body: @escaping @Sendable ([CGFloat]) -> Void) -> AVAudioNodeTapBlock {
        let meter = MonoPCM16Resampler()
        return { buffer, _ in body(VoiceCapture.levels(meter.process(buffer: buffer).pcm, sampleRate: meter.targetSampleRate)) }
    }

    private nonisolated static func muteHandler(_ body: @escaping @MainActor @Sendable (Bool) -> Void) -> @Sendable (Bool) -> Bool {
        { muted in
            Task { @MainActor in body(muted) }
            return true
        }
    }

    private nonisolated static func hop(_ body: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
        { Task { @MainActor in body() } }
    }

    private nonisolated static func hop<T>(_ body: @escaping @MainActor @Sendable (T) -> Void) -> @Sendable (T) -> Void {
        { value in
            nonisolated(unsafe) let value = value
            Task { @MainActor in body(value) }
        }
    }
}
