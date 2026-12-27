import AppKit
import Carbon.HIToolbox
import Observation

/// A shortcut that works in every app. Tests have their own, which takes nothing from anyone.
@MainActor
protocol VoiceHotKey: AnyObject {
    var shortcut: KeyShortcut? { get }
    var isRegistered: Bool { get }
    var eventTime: TimeInterval { get }
    func register(_ shortcut: KeyShortcut) -> Bool
    func unregister()
}

extension GlobalHotKey: VoiceHotKey {}

/// Brings together the conversation, its shortcut and its place on the screen. Without a key for Gemini there is nothing to see.
@MainActor
@Observable
final class VoiceCoordinator {
    /// Nil as long as Axon has not answered. Stays in memory.
    private(set) var service: AxonVoiceConfig?
    private(set) var isEnabled = false
    let controller: VoiceController

    /// Its window has just come on the screen.
    @ObservationIgnored var onShow: (NSWindow) -> Void = { _ in }
    @ObservationIgnored private let settings: () -> NekoxConfig
    @ObservationIgnored private let fetch: @MainActor () async throws -> AxonVoiceConfig
    typealias MakeKey = @MainActor (_ onRelease: @escaping () -> Void, _ action: @escaping () -> Void) -> any VoiceHotKey

    /// Says that another action has the shortcut, or without one that another app has it.
    @ObservationIgnored private let onTaken: (KeyShortcut, ShortcutActionID?) -> Void
    /// The action that has the shortcut.
    @ObservationIgnored private var conflict: (shortcut: KeyShortcut, action: ShortcutActionID)?
    @ObservationIgnored private let key: VoiceKey
    @ObservationIgnored private let makePanel: @MainActor (VoiceController) -> VoicePanel?
    @ObservationIgnored private lazy var panel = makePanel(controller)
    @ObservationIgnored private var panelIsLoaded = false
    @ObservationIgnored private var hotKey: (any VoiceHotKey)?
    /// Only while something can be called off. Any other time Esc belongs to the app in front.
    @ObservationIgnored private var escapeKey: (any VoiceHotKey)?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var askedAt: TimeInterval = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let sleep: @Sendable (Double) async throws -> Void
    @ObservationIgnored private var endpoint: AxonEndpoint?
    @ObservationIgnored private var activation: (any NSObjectProtocol)?
    /// Nil in tests that need no shortcuts.
    @ObservationIgnored private let makeKey: MakeKey?
    @ObservationIgnored private var isFollowing = false

    init(
        settings: @escaping () -> NekoxConfig,
        fetch: @escaping @MainActor () async throws -> AxonVoiceConfig,
        makeController: (@escaping @MainActor () -> AxonVoiceConfig?) -> VoiceController,
        makePanel: @escaping @MainActor (VoiceController, _ onRetry: @escaping () -> Void) -> VoicePanel?,
        makeKey: MakeKey? = { GlobalHotKey(onRelease: $0, action: $1) },
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0), tolerance: .seconds($0 / 10)) },
        onTaken: @escaping (KeyShortcut, ShortcutActionID?) -> Void = { _, _ in }
    ) {
        self.settings = settings
        self.fetch = fetch
        self.makeKey = makeKey
        self.sleep = sleep
        self.onTaken = onTaken
        final class Box { weak var coordinator: VoiceCoordinator? }
        let box = Box()
        controller = makeController { box.coordinator?.service }
        key = VoiceKey(controller: controller)
        self.makePanel = { controller in makePanel(controller) { controller.start() } }
        box.coordinator = self
        // Not only once the change has been observed: Esc has to be free at once.
        controller.onEnd = { [weak self] in self?.escapeKey?.unregister() }
    }

    convenience init(
        appState: AppState, theme: ThemeRegistry, select: @escaping @MainActor (String) -> Void,
        onTaken: @escaping (KeyShortcut, ShortcutActionID?) -> Void
    ) {
        self.init(
            settings: { appState.config },
            fetch: {
                guard let client = appState.axonClient else { throw RealtimeVoiceError.notConnected }
                return try await client.voiceConfig()
            },
            makeController: { VoiceController(workspace: AxonVoiceWorkspace(appState: appState, select: select), config: $0) },
            makePanel: { controller, onRetry in
                VoicePanel(
                    controller: controller, theme: theme, isGuarded: { appState.config.desktopControl }, onRetry: onRetry, onEnd: { controller.end() }
                )
            },
            onTaken: onTaken
        )
    }

    var isConfigured: Bool { service?.geminiApiKey.isEmpty == false }
    var isAvailable: Bool { isEnabled && isConfigured }
    /// In the app the shortcut works the same way, unless it is that of another action.
    var takesShortcut: Bool { isAvailable && conflict == nil }
    /// Nil until it has been on the screen.
    var window: NSWindow? { panelIsLoaded ? panel?.window : nil }
    /// What it has taken from all apps right now.
    var shortcuts: [KeyShortcut] { [hotKey, escapeKey].compactMap { $0?.isRegistered == true ? $0?.shortcut : nil } }
    var model: String {
        let model = service?.geminiLiveModel ?? ""
        return model.isEmpty ? GeminiLiveClient.defaultModel : model
    }

    func start() {
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        }
        settingsChanged()
        isFollowing = true
        follow()
    }

    func shutdown() {
        isFollowing = false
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
        guard endpoint != nil else { return }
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
        guard let makeKey else { return }
        let registry = ShortcutRegistry(configMap: settings().shortcuts)
        let shortcut = registry.binding(for: .voice)
        // While voice was off the user can have given its shortcut to something else.
        let other = isAvailable ? registry.conflictingAction(for: shortcut, excluding: .voice) : nil
        let isNoted = conflict.map { $0.shortcut == shortcut && $0.action == other } ?? false
        conflict = other.map { (shortcut, $0) }
        guard isAvailable, other == nil else {
            key.cancel()
            hotKey?.unregister()
            hotKey = nil
            if let other, !isNoted { onTaken(shortcut, other) }
            return
        }
        let hotKey = hotKey ?? makeKey({ [weak self] in self?.released() }, { [weak self] in self?.pressed() })
        self.hotKey = hotKey
        let isNew = hotKey.shortcut != shortcut
        if hotKey.isRegistered, !isNew { return }
        key.cancel()
        if !hotKey.register(shortcut), isNew { onTaken(shortcut, nil) }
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
        guard isFollowing else { return }
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func update() {
        let action = controller.tools.action
        // What is held stays when the conversation ends by itself.
        let isShown = controller.phase != .idle || action != nil
        // An action takes the place of the field, and then nothing would show where the letters go.
        let takesText = controller.takesText && controller.isActive && action == nil
        let isHeld = action?.stage == .held
        let canCallOff = controller.isActive && (isHeld || action?.stage == .waiting)
        if isShown {
            panelIsLoaded = true
            panel?.setTakesKeyboard(text: takesText, held: isHeld)
            if let panel, !panel.isShown {
                panel.show()
                if panel.isShown { onShow(panel.window) }
            }
        } else if panelIsLoaded {
            panel?.hide()
        }
        guard let makeKey else { return }
        if canCallOff {
            let escapeKey = escapeKey ?? makeKey({}, { [weak self] in
                self?.controller.tools.callOff()
                self?.escapeKey?.unregister()
            })
            self.escapeKey = escapeKey
            if !escapeKey.isRegistered { _ = escapeKey.register(KeyShortcut(keyCode: UInt16(kVK_Escape))) }
        } else {
            escapeKey?.unregister()
        }
    }
}
