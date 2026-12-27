import AppKit
@testable import Nekox
import XCTest

/// Nothing here touches the screen: every part that would is a fake.
@MainActor
final class DesktopControlTests: XCTestCase {
    private final class Mac: DesktopSystem {
        var isLocked = false
        var permissions = DesktopPermissions(screen: true, accessibility: true)
        var requested: [DesktopPermission] = []
        var frontApp: DesktopApp? = DesktopApp(pid: 7, bundleID: "com.apple.Safari", name: "Safari")
        var others: [pid_t: DesktopApp] = [1: DesktopApp(pid: 1, bundleID: "com.nekox.app", name: "Nekox")]
        var windowAtPoint: (id: CGWindowID, pid: pid_t)? = (70, 7)
        var isSecureInputOn = false
        func request(_ permission: DesktopPermission) { requested.append(permission) }
        func app(of pid: pid_t) -> DesktopApp? { pid == frontApp?.pid ? frontApp : others[pid] }
        func window(at _: CGPoint) -> (id: CGWindowID, pid: pid_t)? { windowAtPoint }
        func owner(of window: CGWindowID) -> pid_t? { window == 70 ? 7 : nil }
        func frontWindow(of pid: pid_t) -> CGWindowID? { pid == 7 ? 70 : nil }
        func isOnDisplay(_ point: CGPoint) -> Bool { point.x >= 0 }
    }

    private final class Windows: DesktopOwnWindows {
        let pid: pid_t = 1
        var protected: Set<CGWindowID> = []
        var isProtectedKey = false
        var hasKeyboard = false
        var isTerminalFocused = false
        var leftOutOfScreenshots: [CGWindowID] = [99]
        func isTerminal(at _: CGPoint) -> Bool { false }
    }

    private actor Elements: DesktopElements {
        var facts = DesktopElementFacts(pids: [7], windowID: 70, role: "AXButton", labels: ["OK"])
        /// One for each question, and the last one for the rest.
        var focuses = [DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXTextArea", isTextInput: true))]
        var pressed: [String] = []
        var forgotten = 0
        func use(_ facts: DesktopElementFacts) { self.facts = facts }
        func use(_ focuses: [DesktopFocus]) { self.focuses = focuses }
        func tree(of _: pid_t, window _: CGWindowID?, depth _: Int?) throws -> DesktopTree { throw DesktopError(.failed, "") }
        func facts(of _: DesktopElementID) -> DesktopElementFacts { facts }
        func press(_ element: DesktopElementID, action _: String?) { pressed.append(element.id) }
        func set(_: DesktopElementID, text _: String) {}
        func element(at _: CGPoint, in _: pid_t) -> DesktopElementFacts? { facts }
        func focus(in _: pid_t) -> DesktopFocus { focuses.count > 1 ? focuses.removeFirst() : focuses[0] }
        func forget() { forgotten += 1 }
    }

    private actor Screen: DesktopScreen {
        var hidden: [CGWindowID] = []
        func windows(front _: pid_t?) -> [DesktopWindow] { [] }
        func capture(_: DesktopShot, front _: pid_t?, without hidden: [CGWindowID]) -> DesktopImage {
            self.hidden = hidden
            return DesktopImage(data: Data(), width: 1, height: 1, scale: 1)
        }
    }

    private actor Input: DesktopInput {
        var log: [String] = []
        func click(_ point: CGPoint, button: DesktopMouseButton, count: Int) { log.append("click \(Int(point.x)) \(button) \(count)") }
        func scroll(_: CGPoint, dx _: Double, dy _: Double) { log.append("scroll") }
        func type(_ text: String) { log.append(text) }
        func press(_ key: DesktopKey) { log.append("<\(key.text)>") }
    }

    private struct Launcher: DesktopLauncher {
        func locate(_: DesktopOpening) -> DesktopLocated {
            DesktopLocated(app: .init(pid: 0, bundleID: "com.apple.Safari", name: "Safari"), application: URL(fileURLWithPath: "/"))
        }

        func open(_: DesktopLocated) {}
        func runShortcut(_: String, input _: String?) -> String { "" }
        /// Never comes to an end by itself.
        func runScript(_ source: String) async throws -> String {
            if source == "wait" { try await Task.sleep(for: .seconds(60)) }
            return source
        }
    }

    private let mac = Mac(), windows = Windows(), elements = Elements(), screen = Screen(), input = Input()
    private var now = ContinuousClock.now
    private var selected: [String] = []
    private let device = DesktopEventOrigin(processID: 0, stateID: 1)
    private let agent = DesktopCaller(id: "ffl:p-1", name: "docs", machine: "ffl", provider: "claude")
    private let other = DesktopCaller(id: "ffl:p-2", name: "voice", machine: "ffl", provider: "codex")
    private let click = DesktopAction.click(CGPoint(x: 5, y: 5), button: .left, count: 1)

    private func makeControl(_ change: (inout DesktopControl.Parts) -> Void = { _ in }) -> DesktopControl {
        var parts = DesktopControl.Parts(
            system: mac, windows: windows, elements: elements, screen: screen, input: input, launcher: Launcher(),
            inputSources: InputSources(current: { "pinyin" }, latin: { "abc" }, select: { [unowned self] in selected.append($0); return true }),
            now: { [unowned self] in now }, lingering: .milliseconds(20), lingeringWhileAllowed: .milliseconds(200), settling: .milliseconds(1)
        )
        change(&parts)
        let control = DesktopControl(parts: parts)
        control.setEnabled(true)
        return control
    }

    private func wait(_ what: String = "", file: StaticString = #filePath, line: UInt = #line, until isDone: () async -> Bool) async {
        for _ in 0 ..< 400 {
            if await isDone() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out \(what)", file: file, line: line)
    }

    /// The user reads the question and clicks.
    private func answer(_ control: DesktopControl, _ isAllowed: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        await wait("for a question", file: file, line: line) { control.request != nil }
        guard let request = control.request else { return }
        now += .seconds(1)
        XCTAssertTrue(control.answer(request.id, isAllowed: isAllowed, from: device), file: file, line: line)
    }

    private func start(_ control: DesktopControl, _ action: DesktopAction, _ caller: DesktopCaller? = nil) -> Task<DesktopValue, any Error> {
        let caller = caller ?? agent
        return Task { try await control.perform(action, for: caller) }
    }

    private func code(_ task: Task<DesktopValue, any Error>) async -> DesktopError.Code? {
        do { _ = try await task.value } catch { return (error as? DesktopError)?.code }
        return nil
    }

    // MARK: - Consent

    func testTheFirstActionIsAskedForAndTheNextOnesAreNotForHalfAnHour() async throws {
        let control = makeControl()
        let first = start(control, click)
        await answer(control, true)
        _ = try await first.value
        XCTAssertNil(control.request)
        _ = try await control.perform(click, for: agent)
        let log = await input.log
        XCTAssertEqual(log, ["click 5 left 1", "click 5 left 1"])
        XCTAssertEqual(control.minutesLeft(of: control.activeGrants[0]), 30)

        now += .seconds(1800)
        let late = start(control, click)
        await answer(control, false)
        let lateCode = await code(late)
        XCTAssertEqual(lateCode, .denied)
    }

    func testOnlyAPersonCanAnswerAndNotBeforeReading() async {
        let control = makeControl()
        let call = start(control, click)
        await wait { control.request != nil }
        guard let request = control.request else { return }
        XCTAssertFalse(control.answer(request.id, isAllowed: true, from: device), "too soon")
        now += .seconds(1)
        XCTAssertFalse(control.answer(request.id, isAllowed: true, from: nil))
        XCTAssertFalse(control.answer(request.id, isAllowed: true, from: .init(processID: 4242, stateID: 1)))
        XCTAssertFalse(control.answer(request.id, isAllowed: true, from: .init(processID: 0, stateID: -1)))
        XCTAssertFalse(control.answer(request.id, isAllowed: true, from: .init(processID: 0, stateID: 0)))
        XCTAssertFalse(control.answer(UUID(), isAllowed: true, from: device), "another question")
        XCTAssertEqual(control.request?.id, request.id)
        XCTAssertTrue(control.answer(request.id, isAllowed: true, from: device))
        let result = await code(call)
        XCTAssertNil(result)
    }

    func testWithoutAnAnswerItIsNotConfirmed() async {
        let control = makeControl { $0.confirmationTimeout = .milliseconds(20) }
        let result = await code(start(control, click))
        XCTAssertEqual(result, .notConfirmed)
        XCTAssertNil(control.request)
        let log = await input.log
        XCTAssertEqual(log, [])
    }

    func testARiskyActionIsAskedForAlsoWithAGrantAndGivesNone() async throws {
        let control = makeControl()
        await elements.use(DesktopElementFacts(pids: [7], windowID: 70, role: "AXButton", labels: ["Send"]))
        let first = start(control, click)
        await wait { control.request != nil }
        XCTAssertEqual(control.request?.asking, .once(.riskyControl))
        XCTAssertEqual(control.request?.control, "Send")
        XCTAssertEqual(control.request?.app?.name, "Safari")
        await answer(control, true)
        _ = try await first.value
        XCTAssertTrue(control.activeGrants.isEmpty)
        let second = start(control, click)
        await answer(control, false)
        let result = await code(second)
        XCTAssertEqual(result, .denied)
    }

    func testQuestionsComeOneAfterTheOther() async throws {
        let control = makeControl()
        let first = start(control, click), same = start(control, .scroll(.zero, dx: 0, dy: 1))
        await wait { control.request != nil }
        let second = start(control, click, other)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(control.request?.caller, agent)
        await answer(control, true)
        await wait { control.request?.caller == self.other }
        _ = try await first.value
        _ = try await same.value
        // While one waits for the user, another that is allowed goes on.
        _ = try await control.perform(click, for: agent)
        XCTAssertEqual(control.request?.caller, other)
        await answer(control, true)
        _ = try await second.value
        let log = await input.log
        XCTAssertEqual(log.count, 4)
    }

    func testATargetThatChangesMeanwhileIsNotOperated() async {
        let control = makeControl()
        let call = start(control, click)
        await wait { control.request != nil }
        await elements.use(DesktopElementFacts(pids: [7], windowID: 70, role: "AXButton", labels: ["Delete"]))
        await answer(control, true)
        let result = await code(call)
        XCTAssertEqual(result, .stale)
        let log = await input.log
        XCTAssertEqual(log, [])
    }

    // MARK: - Refusals

    func testOwnControlsAreRefusedWithoutAQuestion() async {
        let control = makeControl()
        func refused(_ action: DesktopAction, line: UInt = #line) async {
            let result = await code(start(control, action))
            XCTAssertEqual(result, .denied, line: line)
            XCTAssertNil(control.request, line: line)
        }
        windows.protected = [10]
        mac.windowAtPoint = (10, 1)
        await refused(click)
        await refused(.scroll(.zero, dx: 0, dy: 1))
        let press = DesktopAction.press(.init(snapshot: "s", id: "1"), action: nil)
        await elements.use(DesktopElementFacts(pids: [1], windowID: 10, role: "AXButton"))
        await refused(press)
        await elements.use(DesktopElementFacts(pids: [1], windowID: nil, role: "AXButton"))
        await refused(press)
        await refused(.key(DesktopKey(parsing: "ctrl+opt+escape")!))
        windows.isProtectedKey = true
        windows.hasKeyboard = true
        await refused(.key(.tab))
        await refused(.type("a"))
        let pressed = await elements.pressed
        XCTAssertEqual(pressed, [])
    }

    func testTheRestOfNekoxCanBeOperated() async throws {
        let control = makeControl()
        windows.protected = [10]
        mac.windowAtPoint = (11, 1)
        let call = start(control, click)
        await answer(control, true)
        _ = try await call.value
        await elements.use(DesktopElementFacts(pids: [1], windowID: nil, isInMenu: true, role: "AXMenuItem"))
        _ = try await control.perform(.press(.init(snapshot: "s", id: "4"), action: nil), for: agent)
        let pressed = await elements.pressed
        XCTAssertEqual(pressed, ["4"])
    }

    func testAShellInAPanelOfNekoxIsAskedForWhileAnotherAppIsInFront() async {
        let control = makeControl()
        windows.hasKeyboard = true
        windows.isTerminalFocused = true
        let call = start(control, .type("ls\n"))
        await wait { control.request != nil }
        XCTAssertEqual(control.request?.asking, .once(.sensitiveApp))
        XCTAssertEqual(control.request?.app?.name, "Nekox")
        call.cancel()
        let result = await code(call)
        XCTAssertEqual(result, .cancelled)
    }

    func testTheStatusAlwaysAnswersAndAsksForNoPermission() async throws {
        let control = makeControl()
        control.setEnabled(false)
        mac.permissions = DesktopPermissions()
        mac.isLocked = true
        let status = try await control.perform(.status, for: agent)
        XCTAssertEqual(status, .status(.init(enabled: false, permissions: .init(), isLocked: true, frontApp: "Safari")))
        let off = await code(start(control, .windows))
        XCTAssertEqual(off, .disabled)
        control.setEnabled(true)
        mac.isLocked = false
        let missing = await code(start(control, .windows))
        XCTAssertEqual(missing, .permission)
        XCTAssertEqual(mac.requested, [])
        control.requestPermission(.screen)
        XCTAssertEqual(mac.requested, [.screen])
    }

    // MARK: - Stopping

    func testStopCancelsEverythingAndTakesTheGrantsBack() async throws {
        let control = makeControl()
        let first = start(control, click)
        await answer(control, true)
        _ = try await first.value
        let script = start(control, .script("wait"))
        await answer(control, true)
        await wait { control.shown?.action == .script("wait") }
        let queued = start(control, click), asking = start(control, click, other)
        try await Task.sleep(for: .milliseconds(20))
        control.stop()
        for call in [script, queued, asking] {
            let result = await code(call)
            XCTAssertEqual(result, .cancelled)
        }
        XCTAssertNil(control.request)
        XCTAssertNil(control.shown)
        XCTAssertTrue(control.activeGrants.isEmpty)
        XCTAssertTrue(control.isEnabled)
        await wait { await self.elements.forgotten > 0 }
        // Nothing stays locked, and the agent has to be allowed again.
        let next = start(control, click)
        await answer(control, true)
        _ = try await next.value
    }

    func testTheSwitchStopsToo() async {
        let control = makeControl()
        let call = start(control, click)
        await wait { control.request != nil }
        control.setEnabled(false)
        let result = await code(call)
        XCTAssertEqual(result, .cancelled)
        XCTAssertNil(control.request)
    }

    func testRevokingIsForOneAgent() async throws {
        let control = makeControl()
        for caller in [agent, other] {
            let call = start(control, click, caller)
            await answer(control, true)
            _ = try await call.value
        }
        control.revoke(agent.id)
        XCTAssertEqual(control.activeGrants.map(\.caller), [other])
        _ = try await control.perform(click, for: other)
        XCTAssertNil(control.request)
    }

    // MARK: - Typing

    func testTypingStopsBeforeAPasswordFieldAndBeforeAButtonThatSends() async throws {
        let area = DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXTextArea", isTextInput: true))
        let password = DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXTextField", isSecure: true, isTextInput: true))
        let send = DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXButton", labels: ["Send"]))
        let control = makeControl()
        let first = start(control, click)
        await answer(control, true)
        _ = try await first.value

        await elements.use([area, area, password])
        let toPassword = await code(start(control, .type("me\tsecret")))
        XCTAssertEqual(toPassword, .stale)
        await elements.use([area, area, send])
        let toButton = await code(start(control, .type("hi\t\n")))
        XCTAssertEqual(toButton, .stale)
        let log = await input.log
        XCTAssertEqual(log, ["click 5 left 1", "me", "<tab>", "hi", "<tab>"])
    }

    func testTheInputMethodMakesWayForTextAndComesBack() async throws {
        let control = makeControl()
        let call = start(control, .type("hello"))
        await answer(control, true)
        _ = try await call.value
        XCTAssertEqual(selected, ["abc", "pinyin"])
        _ = try await control.perform(.key(DesktopKey(parsing: "cmd+c")!), for: agent)
        XCTAssertEqual(selected, ["abc", "pinyin"], "shortcuts do not go through it")
    }

    // MARK: - The note on the screen

    func testTheNoteStaysLongerForAnAgentThatIsAllowed() async throws {
        let control = makeControl()
        _ = try await control.perform(.screenshot(.frontWindow), for: agent)
        XCTAssertEqual(control.shown?.windowID, 70)
        XCTAssertEqual(control.shown?.app?.name, "Safari")
        let hidden = await screen.hidden
        XCTAssertEqual(hidden, [99], "the outline is not for the agent")
        await wait { control.shown == nil }

        let call = start(control, click)
        await wait { control.request != nil }
        XCTAssertNil(control.shown, "nothing happens yet")
        await answer(control, true)
        _ = try await call.value
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(control.shown?.caller, agent)
        await wait { control.shown == nil }
    }

    // MARK: - Windows

    private func request(_ asking: DesktopAsking, _ action: DesktopAction, app: String? = nil, control: String? = nil) -> DesktopRequest {
        DesktopRequest(
            caller: agent, action: action, asking: asking, app: app.map { .init(pid: 1, bundleID: "", name: $0) }, control: control, shownAt: now
        )
    }

    func testTheQuestionSaysWhatWillHappen() {
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        func text(_ request: DesktopRequest) -> String {
            request.sentence.parts.map { part in
                switch part {
                case let .plain(text), let .name(text), let .risk(text): text
                }
            }.joined()
        }
        L10n.shared.language = .zhHans
        XCTAssertEqual(text(request(.forAWhile, click, app: "Safari")), "操作这台 Mac")
        let send = request(.once(.riskyControl), click, app: "Safari", control: "发送")
        XCTAssertEqual(text(send), "在 Safari 点「发送」")
        XCTAssertTrue(send.sentence.parts.contains(.risk("发送")))
        XCTAssertEqual(text(request(.once(.script), .script("beep"))), "运行 AppleScript")
        XCTAssertEqual(request(.once(.script), .script("beep")).sentence.detail, "beep")
        L10n.shared.language = .en
        XCTAssertEqual(text(request(.forAWhile, click)), "Control this Mac")
        XCTAssertEqual(text(send), "Click “发送” in Safari")
        XCTAssertEqual(text(request(.once(.sensitiveApp), .type("ls"), app: "Terminal")), "Type in Terminal")
        XCTAssertEqual("a\u{202E}b\nc".onOneLine, "ab c")
        XCTAssertEqual("a\u{202E}b\nc".withoutHiddenCharacters, "a\u{FFFD}b\nc")
    }

    func testPanelsTakeNoKeyboardAndTheOutlineFollowsItsWindow() async throws {
        let control = makeControl()
        let panels = DesktopPanels(control: control, theme: ThemeRegistry())
        defer { panels.close() }
        var frame: NSRect? = NSRect(x: -19000, y: -19500, width: 300, height: 200)
        // Far away from every screen.
        panels.place = { _ in NSRect(x: -20000, y: -20000, width: 1400, height: 900) }
        panels.frame = { $0 == 70 ? frame : nil }

        let call = start(control, click)
        await wait { control.request != nil }
        XCTAssertTrue(panels.question.isVisible)
        XCTAssertFalse(panels.question.isKeyWindow)
        await answer(control, true)
        _ = try await call.value
        XCTAssertFalse(panels.question.isVisible)
        XCTAssertTrue(panels.note.isVisible)
        await wait { panels.outline.frame == NSRect(x: -19003, y: -19503, width: 306, height: 206) }
        frame = NSRect(x: -18000, y: -19500, width: 300, height: 200)
        await wait { panels.outline.frame.minX == -18003 }
        frame = nil
        await wait { !panels.outline.isVisible }
        for panel in [panels.question, panels.note, panels.outline] {
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertTrue(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
        }
        XCTAssertTrue(panels.outline.ignoresMouseEvents)
        control.stop()
        XCTAssertFalse(panels.note.isVisible)
    }

    private func event(_ type: CGEventType, pid: Int64, state: Int64) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        event.setIntegerValueField(.eventSourceStateID, value: state)
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    func testAClickKeepsWhereItCameFrom() throws {
        let view = DesktopClickView(frame: NSRect(x: -10000, y: -10000, width: 20000, height: 20000))
        var origins: [DesktopEventOrigin?] = []
        view.action = { origins.append($0) }
        for (down, up) in [(0, 0), (0, 4242), (4242, 0)] as [(Int64, Int64)] {
            view.mouseDown(with: try event(.leftMouseDown, pid: down, state: 1))
            view.mouseUp(with: try event(.leftMouseUp, pid: up, state: 1))
        }
        XCTAssertEqual(origins.map { $0?.isDevice }, [true, false, false], "both halves have to be of a device")
        view.mouseUp(with: try event(.leftMouseUp, pid: 0, state: 1))
        XCTAssertEqual(origins.count, 3, "not without its beginning")
        XCTAssertFalse(view.accessibilityPerformPress())
        XCTAssertEqual(origins.count, 3)
    }

    func testTheSwitchIsOffByDefaultAndKeptInTheConfig() throws {
        XCTAssertFalse(NekoxConfig.defaults().desktopControl)
        XCTAssertFalse(try ConfigStore.parse(tomlString: "").desktopControl)
        var config = NekoxConfig.defaults()
        XCTAssertFalse(ConfigStore.serialize(config).contains("desktop_control"))
        config.desktopControl = true
        XCTAssertTrue(try ConfigStore.parse(tomlString: ConfigStore.serialize(config)).desktopControl)
    }
}
