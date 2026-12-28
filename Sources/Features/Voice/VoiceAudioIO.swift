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
    /// Whether the user has begun to speak in the last `seconds`, also while nothing is sent.
    func hasSpeech(since seconds: Double) -> Bool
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

/// Tells the changes that come from here from those of the user's headphones. Both arrive the same way.
struct VoiceMuteEcho {
    private var expected: [(muted: Bool, time: TimeInterval)] = []

    mutating func expect(_ muted: Bool, at time: TimeInterval) { expected.append((muted, time)) }
    /// It did not happen.
    mutating func forgetLast() { _ = expected.popLast() }
    mutating func reset() { expected = [] }

    mutating func isOwn(_ muted: Bool, at time: TimeInterval) -> Bool {
        expected.removeAll { time - $0.time > 1 }
        guard let index = expected.firstIndex(where: { $0.muted == muted }) else { return false }
        // Changes that follow closely can arrive as one.
        expected.removeFirst(index + 1)
        return true
    }
}

/// What has not worked with the present devices, and is not tried again until they change.
struct VoiceGivenUp: Equatable {
    var voiceProcessing = false
    var microphone = false
    var speaker = false

    /// `isRecording` if the microphone was in use. If it was not, it can't be what has failed.
    mutating func next(isRecording: Bool) {
        if !isRecording { speaker = true } else if voiceProcessing { microphone = true } else { voiceProcessing = true }
    }
}

/// The part of the system's audio that is in use. Tests have their own, which opens nothing.
@MainActor
protocol VoiceEngine: AnyObject {
    var isRunning: Bool { get }
    /// Called on any thread when the system has changed the devices, which can stop the engine.
    func onChange(_ body: @escaping @Sendable () -> Void)
    func addPlayer(format: AVAudioFormat?)
    func enableVoiceProcessing() throws
    func inputFormat() -> AVAudioFormat
    func tapInput(bufferSize: AVAudioFrameCount, _ block: @escaping AVAudioNodeTapBlock)
    func tapPlayer(bufferSize: AVAudioFrameCount, _ block: @escaping AVAudioNodeTapBlock)
    func start() throws
    func play()
    func stopPlaying()
    func schedule(_ buffer: AVAudioPCMBuffer, _ played: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void)
    /// Nothing calls back after this.
    func close()

    var isInputMuted: Bool { get }
    func setInputMuted(_ muted: Bool) throws
    func listenForMute(_ handler: (@Sendable (Bool) -> Bool)?)
}

@MainActor
private final class VoiceSystemEngine: VoiceEngine {
    private let engine = AVAudioEngine()
    private var player: AVAudioPlayerNode?
    private var tapped: [AVAudioNode] = []
    private var observer: (any NSObjectProtocol)?

    var isRunning: Bool { engine.isRunning }

    func onChange(_ body: @escaping @Sendable () -> Void) {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in body() }
    }

    func addPlayer(format: AVAudioFormat?) {
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        self.player = player
    }

    func enableVoiceProcessing() throws {
        try engine.inputNode.setVoiceProcessingEnabled(true)
        // The user's music goes on at almost its own volume.
        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
    }

    func inputFormat() -> AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }
    func tapInput(bufferSize: AVAudioFrameCount, _ block: @escaping AVAudioNodeTapBlock) { tap(engine.inputNode, bufferSize, block) }
    func tapPlayer(bufferSize: AVAudioFrameCount, _ block: @escaping AVAudioNodeTapBlock) { if let player { tap(player, bufferSize, block) } }

    private func tap(_ node: AVAudioNode, _ bufferSize: AVAudioFrameCount, _ block: @escaping AVAudioNodeTapBlock) {
        // Without a format it is that of the node, whatever it is by then.
        node.installTap(onBus: 0, bufferSize: bufferSize, format: nil, block: block)
        tapped.append(node)
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func play() { player?.play() }
    func stopPlaying() { player?.stop() }
    func schedule(_ buffer: AVAudioPCMBuffer, _ played: @escaping @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void) {
        player?.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: played)
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for node in tapped { node.removeTap(onBus: 0) }
        tapped = []
        player?.stop()
        engine.stop()
    }

    var isInputMuted: Bool { AVAudioApplication.shared.isInputMuted }
    func setInputMuted(_ muted: Bool) throws { try AVAudioApplication.shared.setInputMuted(muted) }
    func listenForMute(_ handler: (@Sendable (Bool) -> Bool)?) { try? AVAudioApplication.shared.setInputMuteStateChangeHandler(handler) }
}

@MainActor
final class VoiceAudioIO: VoiceAudio {

    private let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: RealtimeVoiceAudioSpec.geminiLive.outputSampleRate, channels: 1, interleaved: false
    )
    private var onEvent: (@MainActor (VoiceAudioEvent) -> Void)?
    private var capture: VoiceCapture?
    private var watch: VoiceDeviceWatch?
    private var engine: (any VoiceEngine)?
    private var hasSpeaker = false
    private var devices = VoiceDevices()
    private var givenUp = VoiceGivenUp()
    private var isRecording = false
    private var asksPermission = false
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
    private var ownMutes = VoiceMuteEcho()
    /// Counts sessions, so that what comes late from an earlier one is recognized.
    private var run = 0
    private let currentDevices: () -> VoiceDevices

    private let permission: () -> AVAudioApplication.recordPermission
    private let requestPermission: (@escaping @Sendable (Bool) -> Void) -> Void
    private let makeEngine: @MainActor () -> any VoiceEngine

    init(
        devices: @escaping () -> VoiceDevices = { .current() },
        permission: @escaping () -> AVAudioApplication.recordPermission = { AVAudioApplication.shared.recordPermission },
        requestPermission: @escaping (@escaping @Sendable (Bool) -> Void) -> Void = { AVAudioApplication.requestRecordPermission(completionHandler: $0) },
        makeEngine: @escaping @MainActor () -> any VoiceEngine = { VoiceSystemEngine() }
    ) {
        currentDevices = devices
        self.permission = permission
        self.requestPermission = requestPermission
        self.makeEngine = makeEngine
    }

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
        capture?.end()
        tearDown()
        capture = nil
        onEvent = nil
        unheard = []
        isPlaying = false
        givenUp = VoiceGivenUp()
        (isRecording, asksPermission) = (false, false)
        ownMutes.reset()
        rebuilds = []
    }

    /// Nothing is open, listened to or waited for.
    var isAtRest: Bool {
        engine == nil && watch == nil && capture == nil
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

    func hasSpeech(since seconds: Double) -> Bool { capture?.hasSpeech(since: seconds) ?? false }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        capture?.setMuted(muted)
        setSystemMuted(muted)
    }

    /// Keeps the headphones' own idea of it the same.
    private func setSystemMuted(_ muted: Bool) {
        guard listensForGesture, let engine, engine.isInputMuted != muted else { return }
        ownMutes.expect(muted, at: ProcessInfo.processInfo.systemUptime)
        do { try engine.setInputMuted(muted) } catch { ownMutes.forgetLast() }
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
        if hasSpeaker, let engine {
            engine.stopPlaying()
            if engine.isRunning { engine.play() }
        }
        setPlaying(false)
    }

    private func schedule(_ id: Int, _ pcm: Data) {
        guard hasSpeaker, let engine, engine.isRunning, let buffer = playbackBuffer(pcm) else { return }
        engine.schedule(buffer, Self.hop { [weak self, weak engine] _ in
            // A player that has been stopped reports its buffers as well.
            guard let self, let engine, self.engine === engine, let index = unheard.firstIndex(where: { $0.id == id }) else { return }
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
        givenUp.next(isRecording: isRecording)
    }

    /// Builds the engine for the present devices, with less and less until it starts.
    func rebuild() {
        while true {
            tearDown()
            // Every time anew: a microphone that is gone must not be asked for.
            let now = currentDevices()
            if now != devices {
                devices = now
                givenUp = VoiceGivenUp()
                rebuilds = []
            }
            let microphone = microphone()
            isRecording = microphone.isReady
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
        switch permission() {
        case .granted: return givenUp.microphone ? .failed : .ready(cancelsEcho: !givenUp.voiceProcessing)
        case .denied: return .denied
        case .undetermined:
            // Another device while the question is open does not make it a second one.
            guard !asksPermission else { return .asking }
            asksPermission = true
            let run = run
            requestPermission(Self.hop { [weak self] _ in
                guard let self, self.run == run, onEvent != nil else { return }
                asksPermission = false
                rebuild()
            })
            return .asking
        @unknown default: return .denied
        }
    }

    private func build(microphone: VoiceMicrophone, hasSpeaker: Bool) -> Bool {
        let engine = makeEngine()
        self.engine = engine
        // Starting can already change the configuration.
        engine.onChange(Self.hop { [weak self, weak engine] in
            guard let self, let engine, self.engine === engine else { return }
            scheduleRebuild()
        })
        // Voice processing takes both sides, and the format of the microphone follows from it. So the speaker comes first.
        if hasSpeaker { engine.addPlayer(format: playbackFormat) }
        self.hasSpeaker = hasSpeaker
        // Without a microphone even asking for the input node is an exception.
        if case let .ready(cancelsEcho) = microphone, let capture {
            if cancelsEcho {
                do { try engine.enableVoiceProcessing() } catch { return false }
            }
            let format = engine.inputFormat()
            guard format.sampleRate > 0, format.channelCount > 0 else { return false }
            engine.tapInput(bufferSize: AVAudioFrameCount(format.sampleRate / 10), Self.tap(capture.begin(voiceProcessing: cancelsEcho)))
        }
        if hasSpeaker {
            let run = run
            engine.tapPlayer(bufferSize: 2400, Self.meter(Self.hop { [weak self] levels in
                guard let self, self.run == run, isPlaying else { return }
                onEvent?(.spoken(levels))
            }))
        }
        do { try engine.start() } catch { return false }

        if hasSpeaker { engine.play() }
        for (id, pcm) in unheard { schedule(id, pcm) }
        if microphone.isReady {
            listenForMuteGesture(engine)
            checkMicrophone(engine)
        }
        return true
    }

    /// Voice processing can start and then deliver nothing.
    private func checkMicrophone(_ engine: any VoiceEngine) {
        checkTask = Task { [weak self, weak engine] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil,
                  let self, let engine, self.engine === engine, capture?.bufferCount == 0 else { return }
            giveUpNext()
            rebuild()
        }
    }

    private func listenForMuteGesture(_ engine: any VoiceEngine) {
        let run = run
        engine.listenForMute(Self.muteHandler { [weak self] muted in
            guard let self, self.run == run else { return }
            if ownMutes.isOwn(muted, at: ProcessInfo.processInfo.systemUptime) { return }
            isMuted = muted
            capture?.setMuted(muted)
            onEvent?(.muted(muted))
        })
        listensForGesture = true
        setSystemMuted(isMuted)
    }

    private func tearDown() {
        checkTask?.cancel()
        guard let engine else { return }
        if listensForGesture {
            listensForGesture = false
            engine.listenForMute(nil)
        }
        self.engine = nil
        hasSpeaker = false
        engine.close()
    }

    // MARK: - Other threads

    // A closure written in a method of this class belongs to the main actor, and traps on the thread of the audio system.

    private nonisolated static func tap(_ feed: VoiceCapture.Feed) -> AVAudioNodeTapBlock {
        { buffer, _ in feed.process(buffer) }
    }

    private nonisolated static func meter(_ body: @escaping @Sendable ([CGFloat]) -> Void) -> AVAudioNodeTapBlock {
        let meter = VoiceMeter(body)
        return { buffer, _ in meter.process(buffer) }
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
