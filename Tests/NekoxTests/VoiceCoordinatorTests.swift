import Carbon.HIToolbox
@testable import Nekox
import XCTest

@MainActor
final class VoiceCoordinatorTests: XCTestCase {
    private var settings = VoiceCoordinatorTests.configured

    private static var configured: NekoxConfig {
        var settings = NekoxConfig()
        settings.axonURL = "http://127.0.0.1:1"
        return settings
    }

    private var answer: Result<AxonVoiceConfig, any Error> = .success(AxonVoiceConfig(geminiApiKey: "k", geminiLiveModel: "m"))
    private let audio = FakeVoiceAudio()
    private var questions = 0
    private let pauses = Pauses()

    /// Lets the first ones pass.
    private actor Pauses {
        private(set) var seconds: [Double] = []
        private var passes = 0
        func pass(_ count: Int) { passes = count }
        func wait(_ time: Double) async throws {
            seconds.append(time)
            if seconds.count > passes { try await Task.sleep(for: .seconds(60)) }
        }
    }

    private final class HotKey: VoiceHotKey {
        var shortcut: KeyShortcut?
        var isRegistered = false
        var eventTime = 0.0
        let press: () -> Void
        init(_ press: @escaping () -> Void) { self.press = press }
        func register(_ shortcut: KeyShortcut) -> Bool {
            (self.shortcut, isRegistered) = (shortcut, true)
            return true
        }
        func unregister() { isRegistered = false }
    }

    private let workspace = FakeVoiceWorkspace()
    private var transports: [FakeVoiceTransport] = []
    private var keys: [HotKey] = []
    private var notes: [ShortcutActionID?] = []
    private var escape: HotKey? { keys.first { $0.isRegistered && $0.shortcut?.keyCode == UInt16(kVK_Escape) } }
    private var voiceKey: HotKey? { keys.first { $0.isRegistered && $0.shortcut?.keyCode != UInt16(kVK_Escape) } }

    /// With shortcuts that take nothing from anyone, and an action whose last look at Axon hangs.
    private func makeCoordinatorWithKeys() -> VoiceCoordinator {
        VoiceCoordinator(
            settings: { [unowned self] in settings }, fetch: { [unowned self] in try answer.get() },
            makeController: { [unowned self, audio, workspace] in
                VoiceController(
                    workspace: workspace, config: $0, audio: audio, tools: VoiceTools(workspace: workspace, wait: { _ in }),
                    makeTransport: { [unowned self] in
                        transports.append(FakeVoiceTransport())
                        return transports[transports.count - 1]
                    }
                )
            },
            makePanel: { _, _ in nil },
            makeKey: { [unowned self] _, press in
                keys.append(HotKey(press))
                return keys[keys.count - 1]
            },
            onTaken: { [unowned self] in notes.append($1) }
        )
    }

    private func actionThatHangs(_ voice: VoiceCoordinator) async throws {
        voice.toggle()
        await waitUntil { transports.last?.config != nil }
        let transport = try XCTUnwrap(transports.last)
        workspace.holdsOverview = true
        transport.emit(.ready, .toolCall([.init(id: "a", name: "send_to_session", argsJSON: Data(#"{"sessionId":"s1","message":"go"}"#.utf8))]))
        await waitUntil("first look") { workspace.overviewGate != nil }
        workspace.letGoOfOverview()
        await waitUntil("last look") { workspace.overviewGate != nil && escape != nil }
    }

    func testEscapeIsFreeAsSoonAsTheConversationIsOver() async throws {
        let ends: [(String, (VoiceCoordinator) -> Void)] = [
            ("ended", { $0.controller.end() }),
            ("switched off", { [unowned self] in
                settings.voice = false
                $0.settingsChanged()
            }),
            ("another Axon", { [unowned self] in
                settings.axonURL = "http://127.0.0.1:2"
                $0.settingsChanged()
            }),
            ("called off", { [unowned self] _ in escape?.press() }),
            ("shut down", { $0.shutdown() }),
        ]
        for (name, end) in ends {
            settings = Self.configured
            keys = []
            let voice = makeCoordinatorWithKeys()
            voice.start()
            await waitUntil { voice.isAvailable }
            try await actionThatHangs(voice)
            end(voice)
            XCTAssertNil(escape, name)
            await settle()
            XCTAssertNil(escape, "\(name), and it stays so")
            workspace.holdsOverview = false
            workspace.letGoOfOverview()
            await settle()
            XCTAssertEqual(workspace.log, [], name)
            voice.shutdown()
        }
    }

    func testEscapeAndReturnForWhatIsHeld() async throws {
        let voice = makeCoordinatorWithKeys()
        voice.start()
        await waitUntil { voice.isAvailable }
        voice.toggle()
        await waitUntil { transports.last?.config != nil }
        let go = { (id: String) in RealtimeVoiceFunctionCall(id: id, name: "send_to_session", argsJSON: Data(#"{"sessionId":"s1","message":"go"}"#.utf8)) }
        transports[0].emit(.ready, .toolCall([go("a"), go("b")]))
        await waitUntil { voice.controller.tools.action?.stage == .held && escape != nil }
        escape?.press()
        XCTAssertNil(voice.controller.tools.action)
        XCTAssertNil(escape)

        transports[0].emit(.toolCall([go("c")]))
        await waitUntil { voice.controller.tools.action?.stage == .held && escape != nil }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "voice-panel-tests"))
        let panel = VoicePanel(controller: voice.controller, theme: ThemeRegistry(mode: .crispDark), defaults: defaults, onRetry: {}, onEnd: {})
        XCTAssertFalse(panel.window.canBecomeKey)
        panel.setTakesKeyboard(text: false, held: true)
        XCTAssertTrue(panel.window.canBecomeKey)
        XCTAssertFalse(panel.window.isKeyWindow, "not without a click")
        func press(isRepeat: Bool) throws {
            try panel.window.keyDown(with: XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: isRepeat, keyCode: 36
            )))
        }
        try press(isRepeat: true)
        XCTAssertEqual(voice.controller.tools.action?.stage, .held)
        try press(isRepeat: false)
        await waitUntil { workspace.log.count == 2 }
        await settle()
        XCTAssertNil(escape)

        // It stays after the conversation, and Esc is free all the same.
        transports[0].emit(.toolCall([go("d")]))
        await waitUntil { voice.controller.tools.action?.stage == .held && escape != nil }
        transports[0].emit(.serverError("quota"))
        await waitUntil { !voice.controller.isActive }
        XCTAssertNil(escape)
        await settle()
        XCTAssertNil(escape)
        XCTAssertEqual(voice.controller.tools.action?.stage, .held)
        voice.shutdown()
    }

    func testWithoutAnAxonNothingIsAskedAndNothingWaits() async {
        settings = NekoxConfig()
        answer = .failure(URLError(.cannotConnectToHost))
        let voice = makeCoordinator()
        voice.start()
        voice.look()
        voice.appBecameActive()
        await settle()
        XCTAssertEqual(questions, 0)
        let waited = await pauses.seconds
        XCTAssertEqual(waited, [])
        settings = Self.configured
        voice.settingsChanged()
        await waitUntil { questions == 1 }
        voice.shutdown()
    }

    func testAShortcutGivenAwayWhileVoiceWasOffIsNotTakenBack() async {
        settings.voice = false
        settings.shortcuts = ["open_settings": "alt+shift+space"]
        let voice = makeCoordinatorWithKeys()
        voice.start()
        voice.look()
        await waitUntil { voice.isConfigured }
        XCTAssertEqual(notes, [])
        settings.voice = true
        voice.settingsChanged()
        voice.settingsChanged()
        XCTAssertTrue(voice.isAvailable)
        XCTAssertFalse(voice.takesShortcut)
        XCTAssertNil(voiceKey)
        XCTAssertEqual(notes, [.openSettings], "said once")
        settings.shortcuts = [:]
        voice.settingsChanged()
        XCTAssertNotNil(voiceKey)
        XCTAssertTrue(voice.takesShortcut)
        voice.shutdown()
        XCTAssertNil(voiceKey)
    }

    func testTheKeyboardGoesBackToTheWindowThatHadIt() {
        let main = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: true)
        main.isReleasedWhenClosed = false
        let settings = NSWindow(contentRect: main.frame, styleMask: [.titled], backing: .buffered, defer: true)
        settings.isReleasedWhenClosed = false
        XCTAssertTrue(VoicePanel.heir(of: settings, main: main) === main, "it is closed")
        settings.orderFrontRegardless()
        XCTAssertTrue(VoicePanel.heir(of: settings, main: main) === settings)
        settings.close()
        XCTAssertTrue(VoicePanel.heir(of: nil, main: main) === main)
    }

    func testTheFieldKnowsTheUsualShortcuts() throws {
        let window = VoicePanelWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        text.string = "hello"
        window.contentView = text
        window.makeFirstResponder(text)
        func press(_ key: String, _ flags: NSEvent.ModifierFlags = .command) throws -> Bool {
            try window.performKeyEquivalent(with: XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
            )))
        }
        XCTAssertTrue(try press("a"))
        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 5))
        XCTAssertFalse(try press("a", [.command, .shift]))
        XCTAssertFalse(try press("k"))
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(50)) }

    /// Without shortcuts and windows.
    private func makeCoordinator() -> VoiceCoordinator {
        VoiceCoordinator(
            settings: { [unowned self] in settings },
            fetch: { [unowned self] in
                questions += 1
                return try answer.get()
            },
            makeController: { [audio] in
                VoiceController(workspace: FakeVoiceWorkspace(), config: $0, audio: audio, makeTransport: { FakeVoiceTransport() })
            },
            makePanel: { _, _ in nil }, makeKey: nil, sleep: { [pauses] in try await pauses.wait($0) }
        )
    }

    func testThereIsNoVoiceWithoutAKey() async {
        answer = .success(AxonVoiceConfig(geminiApiKey: " "))
        let voice = makeCoordinator()
        voice.start()
        await waitUntil { voice.service != nil }
        XCTAssertFalse(voice.isConfigured)
        voice.toggle()
        XCTAssertEqual(audio.log, [])
        voice.shutdown()
    }

    func testAnOlderAxonHasNone() async {
        answer = .failure(AxonTransportError.httpStatus(code: 404, body: ""))
        let voice = makeCoordinator()
        voice.start()
        await waitUntil { voice.service != nil }
        XCTAssertFalse(voice.isAvailable)
        voice.shutdown()
    }

    func testSwitchingItOffEndsTheConversation() async {
        let voice = makeCoordinator()
        voice.start()
        await waitUntil { voice.isAvailable }
        XCTAssertEqual(voice.model, "m")
        voice.toggle()
        XCTAssertTrue(audio.isOpen)
        settings.voice = false
        voice.settingsChanged()
        XCTAssertFalse(audio.isOpen)
        XCTAssertFalse(voice.isAvailable)
        XCTAssertTrue(voice.isConfigured)
        voice.shutdown()
    }

    func testSwitchedOffItLeavesAxonAlone() async {
        settings.voice = false
        let voice = makeCoordinator()
        voice.start()
        voice.appBecameActive()
        voice.axonConnected()
        settings.axonURL = "http://127.0.0.1:2"
        voice.settingsChanged()
        await settle()
        XCTAssertEqual(questions, 0)

        // The settings show whether there is a key, and ask for it once.
        answer = .failure(URLError(.cannotConnectToHost))
        voice.look()
        await settle()
        XCTAssertEqual(questions, 1)
        answer = .success(AxonVoiceConfig(geminiApiKey: "k"))
        voice.look()
        await waitUntil { voice.isConfigured }
        voice.look()
        await settle()
        XCTAssertEqual(questions, 2)
        XCTAssertFalse(voice.isAvailable)
        let waited = await pauses.seconds
        XCTAssertEqual(waited, [])

        settings.voice = true
        voice.settingsChanged()
        XCTAssertTrue(voice.isAvailable)
        voice.shutdown()
    }

    func testSwitchingItOffStopsTheQuestions() async {
        answer = .failure(URLError(.cannotConnectToHost))
        await pauses.pass(1)
        let voice = makeCoordinator()
        voice.start()
        await waitUntil { questions == 2 }
        settings.voice = false
        voice.settingsChanged()
        voice.appBecameActive()
        await settle()
        XCTAssertEqual(questions, 2)
        voice.shutdown()
    }

    func testItAsksRarerAndRarerUntilAxonIsBack() async {
        answer = .failure(URLError(.cannotConnectToHost))
        await pauses.pass(5)
        let voice = makeCoordinator()
        voice.start()
        await waitUntil { questions == 6 }
        await settle()
        var waited = await pauses.seconds
        XCTAssertEqual(waited, [30, 60, 120, 240, 300, 300])
        voice.axonConnected()
        await settle()
        waited = await pauses.seconds
        XCTAssertEqual(waited.last, 30, "from the beginning")
        answer = .success(AxonVoiceConfig(geminiApiKey: "k"))
        voice.axonConnected()
        await waitUntil { voice.isAvailable }
        XCTAssertEqual(questions, 8)
        voice.shutdown()
    }

    func testTheHiddenPanelHasNoViews() async throws {
        let controller = VoiceController(
            workspace: FakeVoiceWorkspace(), config: { AxonVoiceConfig(geminiApiKey: "k") }, audio: audio, makeTransport: { FakeVoiceTransport() }
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "voice-panel-tests"))
        defer { defaults.removePersistentDomain(forName: "voice-panel-tests") }
        let panel = VoicePanel(controller: controller, theme: ThemeRegistry(mode: .crispDark), defaults: defaults, onRetry: {}, onEnd: {})
        let screen = NSRect(x: -20000, y: -20000, width: 1000, height: 800)
        panel.screens = { ([screen], screen) }
        controller.start()
        panel.show()
        let content = { [weak view = panel.content] in view }
        XCTAssertGreaterThan(try XCTUnwrap(content()).frame.width, 100)
        await settle()
        controller.end()
        panel.hide()
        XCTAssertNil(panel.content)
        await waitUntil("the views are gone") { content() == nil }
    }

    func testAnotherAxonEndsTheConversation() async {
        let voice = makeCoordinator()
        voice.start()
        await waitUntil { voice.isAvailable }
        voice.toggle()
        settings.axonURL = "http://127.0.0.1:2"
        voice.settingsChanged()
        XCTAssertFalse(audio.isOpen)
        XCTAssertNil(voice.service)
        voice.shutdown()
    }

    func testTheSettingIsKept() throws {
        XCTAssertTrue(settings.voice)
        XCTAssertFalse(ConfigStore.serialize(settings, hostname: "mac").contains("voice"))
        settings.voice = false
        settings.shortcuts = ["voice": "ctrl+opt+space"]
        let read = try ConfigStore.parse(tomlString: ConfigStore.serialize(settings, hostname: "mac"), hostname: "mac")
        XCTAssertFalse(read.voice)
        XCTAssertEqual(ShortcutRegistry(configMap: read.shortcuts).binding(for: .voice).displayString, "⌃⌥Space")
        XCTAssertEqual(ShortcutRegistry.empty.binding(for: .voice).displayString, "⌥⇧Space")
    }

    func testHotKeysDoNotTakeEachOthersEvents() {
        var log: [String] = []
        let first = GlobalHotKey { log.append("first") }
        let second = GlobalHotKey(onRelease: { log.append("up") }) { log.append("down") }
        let ids = (1 ... 500).map { EventHotKeyID(signature: 0x4E4B_4F58, id: $0) }
        let firstIDs = ids.filter { first.take($0, isPress: true) }, secondIDs = ids.filter { second.take($0, isPress: true) }
        XCTAssertEqual(firstIDs.count, 1)
        XCTAssertEqual(secondIDs.count, 1)
        XCTAssertNotEqual(firstIDs[0].id, secondIDs[0].id)
        XCTAssertTrue(second.take(secondIDs[0], isPress: false))
        XCTAssertEqual(log, ["first", "down", "up"])
    }

    func testThePanelStaysWhereTheUserHasPutIt() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertEqual(VoicePanel.anchor(saved: nil, screens: [screen], current: screen), NSPoint(x: 500, y: 28))
        XCTAssertEqual(VoicePanel.anchor(saved: NSPoint(x: 100, y: 200), screens: [screen], current: screen), NSPoint(x: 100, y: 200))
        XCTAssertEqual(VoicePanel.anchor(saved: NSPoint(x: 5000, y: 200), screens: [screen], current: screen), NSPoint(x: 500, y: 28), "that screen is gone")
        let frame = VoicePanel.frame(size: CGSize(width: 300, height: 60), anchor: NSPoint(x: 100, y: 780), screen: screen)
        XCTAssertEqual(frame, NSRect(x: 0, y: 740, width: 300, height: 60))
    }

    func testTheBarShowsTheEndOfALongAnswer() {
        XCTAssertEqual(VoiceBar.end(of: " short. "), "short.")
        XCTAssertEqual(VoiceBar.end(of: String(repeating: "a", count: 80) + "。 The last one. And this.", limit: 40), "The last one. And this.")
        XCTAssertEqual(VoiceBar.end(of: String(repeating: "a", count: 50), limit: 10), "…aaaaaaaaaa")
    }
}
