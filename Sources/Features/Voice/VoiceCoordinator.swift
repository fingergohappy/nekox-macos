import AppKit
import Carbon.HIToolbox
import Observation

/// Brings together the conversation, its shortcut and its place on the screen. Without a key for Gemini there is nothing to see.
@MainActor
@Observable
final class VoiceCoordinator {
    /// Nil as long as Axon has not answered. Stays in memory.
    private(set) var service: AxonVoiceConfig?
    private(set) var isEnabled = false
    let controller: VoiceController

    @ObservationIgnored private let settings: () -> NekoxConfig
    @ObservationIgnored private let fetch: @MainActor () async throws -> AxonVoiceConfig
    /// Says that another app has the shortcut.
    @ObservationIgnored private let onTaken: (KeyShortcut) -> Void
    @ObservationIgnored private let key: VoiceKey
    @ObservationIgnored private let makePanel: @MainActor (VoiceController) -> VoicePanel?
    @ObservationIgnored private lazy var panel = makePanel(controller)
    @ObservationIgnored private var panelIsLoaded = false
    @ObservationIgnored private var hotKey: GlobalHotKey?
    /// Only while something can be called off. Any other time Esc belongs to the app in front.
    @ObservationIgnored private var escapeKey: GlobalHotKey?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var askedAt: TimeInterval = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private var endpoint: AxonEndpoint?
    @ObservationIgnored private var activation: (any NSObjectProtocol)?
    @ObservationIgnored private let registersKeys: Bool

    init(
        settings: @escaping () -> NekoxConfig,
        fetch: @escaping @MainActor () async throws -> AxonVoiceConfig,
        makeController: (@escaping @MainActor () -> AxonVoiceConfig?) -> VoiceController,
        makePanel: @escaping @MainActor (VoiceController, _ onRetry: @escaping () -> Void) -> VoicePanel?,
        registersKeys: Bool = true,
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0), tolerance: .seconds($0 / 10)) },
        onTaken: @escaping (KeyShortcut) -> Void = { _ in }
    ) {
        self.settings = settings
        self.fetch = fetch
        self.registersKeys = registersKeys
        self.sleep = sleep
        self.onTaken = onTaken
        final class Box { weak var coordinator: VoiceCoordinator? }
        let box = Box()
        controller = makeController { box.coordinator?.service }
        key = VoiceKey(controller: controller)
        self.makePanel = { controller in makePanel(controller) { controller.start() } }
        box.coordinator = self
    }

    convenience init(
        appState: AppState, theme: ThemeRegistry, select: @escaping @MainActor (String) -> Void, onTaken: @escaping (KeyShortcut) -> Void
    ) {
        self.init(
            settings: { appState.config },
            fetch: {
                guard let client = appState.axonClient else { throw RealtimeVoiceError.notConnected }
                return try await client.voiceConfig()
            },
            makeController: { VoiceController(workspace: AxonVoiceWorkspace(appState: appState, select: select), config: $0) },
            makePanel: { controller, onRetry in
                VoicePanel(controller: controller, theme: theme, onRetry: onRetry, onEnd: { controller.end() })
            },
            onTaken: onTaken
        )
    }

    var isConfigured: Bool { service?.geminiApiKey.isEmpty == false }
    var isAvailable: Bool { isEnabled && isConfigured }
    var model: String {
        let model = service?.geminiLiveModel ?? ""
        return model.isEmpty ? GeminiLiveClient.defaultModel : model
    }

    func start() {
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        }
        settingsChanged()
        follow()
    }

    func shutdown() {
        stopAsking()
        if let activation { NotificationCenter.default.removeObserver(activation) }
        controller.end()
        key.cancel()
        if panelIsLoaded { panel?.hide() }
        hotKey?.unregister()
        escapeKey?.unregister()
    }

    func settingsChanged() {
        let settings = settings()
        let wasEnabled = isEnabled
        isEnabled = settings.voice
        let endpoint = AxonEndpoint.fromConfig(settings)
        let isOther = endpoint != self.endpoint
        if isOther {
            // The conversation is about the agents of the other one.
            controller.end()
            service = nil
            self.endpoint = endpoint
        }
        if isOther || wasEnabled != isEnabled {
            stopAsking()
            // Switched off, it leaves Axon alone.
            if isEnabled { ask(again: true) }
        }
        availabilityChanged()
    }

    /// From the menu bar, or when the shortcut could not be registered.
    func toggle(byKey: Bool = false) {
        guard isAvailable else { return }
        if controller.isActive { return controller.end() }
        controller.start()
        if byKey { showForWriting() }
    }

    // MARK: - Key of the service

    /// For the settings, which show whether there is a key also while voice is off.
    func look() {
        guard service == nil || Self.now - askedAt >= 60 else { return }
        ask(again: isEnabled)
    }

    func axonConnected() {
        guard isEnabled else { return }
        failures = 0
        ask(again: true)
    }

    /// The key may have been entered meanwhile.
    func appBecameActive() {
        guard isEnabled, Self.now - askedAt >= 60 else { return }
        ask(again: true)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Rarer and rarer, up to five minutes. When Axon is back it says so.
    static func pause(afterFailures count: Int) -> Double { min(300, 30 * pow(2, Double(count - 1))) }

    private func ask(again: Bool) {
        fetchTask?.cancel()
        askedAt = Self.now
        fetchTask = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let pause = await self?.askOnce(), again else { return }
                guard (try? await sleep(pause)) != nil else { return }
            }
        }
    }

    /// How long to wait before the next time, or nil if there was an answer.
    private func askOnce() async -> Double? {
        askedAt = Self.now
        do {
            let answer = try await fetch()
            if !Task.isCancelled { set(answer) }
            return nil
        } catch AxonTransportError.httpStatus(404, _) {
            // An older Axon.
            if !Task.isCancelled { set(AxonVoiceConfig(geminiApiKey: "")) }
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            failures += 1
            return Self.pause(afterFailures: failures)
        }
    }

    private func stopAsking() {
        fetchTask?.cancel()
        fetchTask = nil
        failures = 0
    }

    private func set(_ answer: AxonVoiceConfig) {
        failures = 0
        if service != answer { service = answer }
        availabilityChanged()
    }

    private func availabilityChanged() {
        if !isEnabled || service != nil && !isConfigured { controller.end() }
        guard registersKeys else { return }
        guard isAvailable else {
            key.cancel()
            hotKey?.unregister()
            hotKey = nil
            return
        }
        let shortcut = ShortcutRegistry(configMap: settings().shortcuts).binding(for: .voice)
        let hotKey = hotKey ?? GlobalHotKey(onRelease: { [weak self] in self?.released() }) { [weak self] in self?.pressed() }
        self.hotKey = hotKey
        let isNew = hotKey.shortcut != shortcut
        if hotKey.isRegistered, !isNew { return }
        key.cancel()
        if !hotKey.register(shortcut), isNew { onTaken(shortcut) }
    }

    private func pressed() {
        let wasActive = controller.isActive
        if let hotKey { key.press(at: hotKey.eventTime) }
        if !wasActive { showForWriting() }
    }

    private func released() {
        if let hotKey { key.release(at: hotKey.eventTime) }
    }

    /// Whoever comes with the keyboard can write at once if there is no microphone.
    private func showForWriting() {
        update()
        panel?.focusField()
    }

    // MARK: - What is on the screen

    private func follow() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func update() {
        let isShown = controller.phase != .idle
        let takesText = controller.takesText && controller.isActive
        let canCallOff = controller.tools.action?.stage == .waiting
        if isShown {
            panel?.setTakesText(takesText)
            panel?.show()
        } else if panelIsLoaded {
            panel?.hide()
        }
        guard registersKeys else { return }
        if canCallOff {
            let escapeKey = escapeKey ?? GlobalHotKey { [weak self] in self?.controller.tools.callOff() }
            self.escapeKey = escapeKey
            if !escapeKey.isRegistered { _ = escapeKey.register(KeyShortcut(keyCode: UInt16(kVK_Escape))) }
        } else {
            escapeKey?.unregister()
        }
        if isShown { panelIsLoaded = true }
    }
}
