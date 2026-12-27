import Carbon.HIToolbox
@testable import Nekox
import XCTest

@MainActor
final class VoiceCoordinatorTests: XCTestCase {
    private var settings = NekoxConfig()
    private var answer: Result<AxonVoiceConfig, any Error> = .success(AxonVoiceConfig(geminiApiKey: "k", geminiLiveModel: "m"))
    private let audio = FakeVoiceAudio()

    /// Without shortcuts and windows.
    private func makeCoordinator() -> VoiceCoordinator {
        VoiceCoordinator(
            settings: { [unowned self] in settings }, fetch: { [unowned self] in try answer.get() },
            makeController: { [audio] in
                VoiceController(workspace: FakeVoiceWorkspace(), config: $0, audio: audio, makeTransport: { FakeVoiceTransport() })
            },
            makePanel: { _, _ in nil }, registersKeys: false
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
