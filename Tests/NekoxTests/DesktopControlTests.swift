import AppKit
@testable import Nekox
import XCTest

/// Nothing here touches the screen: every part that would is a fake.
@MainActor
final class DesktopControlTests: XCTestCase {
    private final class Mac: DesktopSystem {
        var isLocked = false
        var allowed = DesktopPermissions(screen: true, accessibility: true)
        var lookups = 0
        var permissions: DesktopPermissions {
            lookups += 1
            return allowed
        }
        var requested: [DesktopPermission] = []
        var frontApp: DesktopApp? = DesktopApp(pid: 7, bundleID: "com.apple.Safari", name: "Safari")
        var others: [pid_t: DesktopApp] = [1: DesktopApp(pid: 1, bundleID: "com.nekox.app", name: "Nekox")]
        var windowAtPoint: (id: CGWindowID, pid: pid_t)? = (70, 7)
        var isSecureInputOn = false
        func request(_ permission: DesktopPermission) { requested.append(permission) }
        func app(of pid: pid_t) -> DesktopApp? { pid == frontApp?.pid ? frontApp : others[pid] }
        func window(at _: CGPoint) -> (id: CGWindowID, pid: pid_t)? { windowAtPoint }
        var owners: [CGWindowID: pid_t] = [70: 7]
        func owner(of window: CGWindowID) -> pid_t? { owners[window] }
        func frontWindow(of pid: pid_t) -> CGWindowID? { pid == 7 ? 70 : nil }
        func title(of window: CGWindowID) -> String? { window == 70 ? "Inbox" : nil }
        func isOnDisplay(_ point: CGPoint) -> Bool { point.x >= 0 }
    }

    private final class Windows: DesktopOwnWindows {
        let pid: pid_t = 1
        var protected: Set<CGWindowID> = []
        var isProtectedBehindMenus = false
        var isProtectedKey = false
        var hasKeyboard = false
        var isTerminalFocused = false
        var taken: DesktopKey?
        func takes(_ key: DesktopKey) -> Bool { key == taken }
        var leftOutOfScreenshots: [CGWindowID] = [99]
        var appearances: [CGWindowID] = []
        func isTerminal(at _: CGPoint) -> Bool { false }
        func isOwnFile(_ file: URL) -> Bool { file.path == "/own/config.toml" }
    }

    private actor Elements: DesktopElements {
        var facts = DesktopElementFacts(pids: [7], windowID: 70, role: "AXButton", labels: ["OK"])
        /// One for each question, and the last one for the rest.
        var focuses = [DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXTextArea", isTextInput: true))]
        var pressed: [String] = []
        var forgotten = 0
        var isAnythingThere = true
        func use(_ facts: DesktopElementFacts) { self.facts = facts }
        func findNothing() { isAnythingThere = false }
        func use(_ focuses: [DesktopFocus]) { self.focuses = focuses }
        var onTree: (@MainActor @Sendable () -> Void)?
        func whenReading(_ body: @escaping @MainActor @Sendable () -> Void) { onTree = body }
        func tree(of _: pid_t, window _: CGWindowID?, depth _: Int?) async throws -> DesktopTree {
            guard let onTree else { throw DesktopError(.failed, "") }
            await onTree()
            return DesktopTree(snapshot: "s", root: DesktopNode(id: "1", role: "AXWindow", title: "", value: nil, isSecure: false, frame: DesktopFrame(.zero), isEnabled: true, actions: []), isTruncated: nil)
        }
        func focus(on _: DesktopElementID) -> DesktopFocus { focuses[0] }
        func facts(of _: DesktopElementID) -> DesktopElementFacts { facts }
        func press(_ element: DesktopElementID, action _: String?, pass _: DesktopPass) { pressed.append(element.id) }
        func set(_: DesktopElementID, text _: String, pass _: DesktopPass) {}
        func element(at _: CGPoint, in _: pid_t) -> DesktopElementFacts? { isAnythingThere ? facts : nil }
        func focus(in _: pid_t) -> DesktopFocus { focuses.count > 1 ? focuses.removeFirst() : focuses[0] }
        var dialog: [String] = []
        func show(dialog: [String]) { self.dialog = dialog }
        func dialogButtons(in _: pid_t) -> [String] { dialog }
        func forget() { forgotten += 1 }
    }

    private actor Screen: DesktopScreen {
        var hidden: [CGWindowID] = []
        func windows(front _: pid_t?) -> [DesktopWindow] { [] }
        var shot: DesktopShot?
        var isSlow = false
        func takeLong() { isSlow = true }
        var onCapture: (@MainActor @Sendable () -> Void)?
        func whenCapturing(_ body: (@MainActor @Sendable () -> Void)?) { onCapture = body }
        func capture(_ shot: DesktopShot, without hidden: [CGWindowID]) async throws -> DesktopImage {
            if isSlow { try await Task.sleep(for: .seconds(60)) }
            await onCapture?()
            self.hidden = hidden
            self.shot = shot
            return DesktopImage(data: Data(), width: 1, height: 1, scale: 1)
        }
    }

    private actor Input: DesktopInput {
        var log: [String] = []
        func click(_ point: CGPoint, button: DesktopMouseButton, count: Int, pass: DesktopPass) throws {
            try pass.run { log.append("click \(Int(point.x)) \(button) \(count)") }
        }

        func scroll(_: CGPoint, dx _: Double, dy _: Double, pass: DesktopPass) throws { try pass.run { log.append("scroll") } }
        func type(_ text: String, pass: DesktopPass) throws { try pass.run { log.append(text) } }
        var onPress: (@Sendable () -> Void)?
        func whenPressing(_ body: @escaping @Sendable () -> Void) { onPress = body }
        func press(_ key: DesktopKey, pass: DesktopPass) throws {
            try pass.run { log.append("<\(key.text)>") }
            onPress?()
        }
    }

    private actor Launcher: DesktopLauncher {
        /// Where it finds an app, one after the other, and the last one for the rest.
        @MainActor var applications = ["/Applications/Safari.app"]
        @MainActor var link: URL?
        var opened: [DesktopLocated] = []

        @MainActor
        func locate(_: DesktopOpening) -> DesktopLocated {
            let path = applications.count > 1 ? applications.removeFirst() : applications[0]
            return DesktopLocated(app: .init(pid: 0, bundleID: "com.apple.Safari", name: "Safari"), application: URL(fileURLWithPath: path), link: link)
        }

        func open(_ located: DesktopLocated, pass _: DesktopPass) { opened.append(located) }
        func runShortcut(_: String, input _: String?, pass _: DesktopPass) -> String { "" }
        /// Never comes to an end by itself.
        func runScript(_ source: String, pass _: DesktopPass) async throws -> String {
            if source == "wait" { try await Task.sleep(for: .seconds(60)) }
            return source
        }
    }

    private let mac = Mac(), windows = Windows(), elements = Elements(), screen = Screen(), input = Input(), launcher = Launcher()
    private var now = ContinuousClock.now
    private var selected: [String] = []
    private let agent = DesktopCaller(id: "ffl:p-1", name: "docs", machine: "ffl", provider: "claude")
    private let other = DesktopCaller(id: "ffl:p-2", name: "voice", machine: "ffl", provider: "codex")
    private let click = DesktopAction.click(CGPoint(x: 5, y: 5), button: .left, count: 1)

    private func makeControl(_ change: (inout DesktopControl.Parts) -> Void = { _ in }) -> DesktopControl {
        var parts = DesktopControl.Parts(
            system: mac, windows: windows, elements: elements, screen: screen, input: input, launcher: launcher,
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
        XCTAssertTrue(control.answer(request.id, isAllowed: isAllowed), file: file, line: line)
    }

    private func start(_ control: DesktopControl, _ action: DesktopAction, _ caller: DesktopCaller? = nil) -> Task<DesktopValue, any Error> {
        let caller = caller ?? agent
        return Task { try await control.perform(action, for: caller) }
    }

    private func code(_ task: Task<DesktopValue, any Error>) async -> DesktopError.Code? {
        do { _ = try await task.value } catch { return (error as? DesktopError)?.code }
        return nil
    }

    /// Allowed for half an hour, by hand.
    private func allow(_ control: DesktopControl) async throws {
        let call = start(control, click)
        await answer(control, true)
        _ = try await call.value
    }

    /// Whether the user is asked for this one, although the agent has been allowed.
    private func isAsked(_ control: DesktopControl, _ action: DesktopAction) async -> Bool {
        var isDone = false
        let call = start(control, action)
        Task {
            _ = try? await call.value
            isDone = true
        }
        await wait { control.request != nil || isDone }
        let isAsked = control.request != nil
        call.cancel()
        await wait { isDone }
        return isAsked
    }

    // MARK: - After the review

    func testTheMenusOfNekoxAreThoseOfItsTerminalWhileThatHasTheFocus() async throws {
        let control = makeControl()
        try await allow(control)
        await elements.use(DesktopElementFacts(pids: [1], windowID: nil, isInMenu: true, role: "AXMenuItem", labels: ["Paste"]))
        let press = DesktopAction.press(.init(snapshot: "s", id: "1"), action: nil)
        let before = await isAsked(control, press)
        XCTAssertFalse(before)
        windows.isTerminalFocused = true
        let pressed = await isAsked(control, press)
        XCTAssertTrue(pressed)
        mac.windowAtPoint = (12, 1)
        let clicked = await isAsked(control, click)
        XCTAssertTrue(clicked)
    }

    func testAnAppThatCannotBeRecognizedIsAskedForEachTime() async throws {
        let control = makeControl()
        try await allow(control)
        // The menu bar belongs to the window server, which is no app.
        mac.windowAtPoint = (3, 999)
        await elements.findNothing()
        let atMenuBar = await isAsked(control, click)
        XCTAssertTrue(atMenuBar)
        // An app that says nothing about its controls is still an app.
        mac.windowAtPoint = (70, 7)
        let inApp = await isAsked(control, click)
        XCTAssertFalse(inApp)
        await elements.use([DesktopFocus()])
        let typing = await isAsked(control, .type("a"))
        XCTAssertFalse(typing)
    }

    func testTypingWaitsUntilTheFocusHasMoved() async throws {
        let control = makeControl { $0.settling = .milliseconds(60) }
        try await allow(control)
        await input.whenPressing { [elements] in
            Task {
                try? await Task.sleep(for: .milliseconds(25))
                await elements.use([DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXTextField", isSecure: true, isTextInput: true))])
            }
        }
        let result = await code(start(control, .type("me\tsecret")))
        XCTAssertEqual(result, .stale)
        let log = await input.log
        XCTAssertEqual(log, ["click 5 left 1", "me", "<tab>"])
    }

    func testConsentForOneButtonIsNotForAnother() async throws {
        let control = makeControl()
        await elements.use([DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXTextField", isTextInput: true), defaultLabels: ["Send"])])
        await input.whenPressing { [elements] in
            Task { await elements.use([DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXButton", labels: ["Delete"]), defaultLabels: ["Send"])]) }
        }
        let call = start(control, .type("x\t\n"))
        await answer(control, true)
        let result = await code(call)
        XCTAssertEqual(result, .stale)
        let log = await input.log
        XCTAssertEqual(log, ["x", "<tab>"])
    }

    func testNothingIsPressedAfterAStop() async throws {
        let control = makeControl { $0.settling = .milliseconds(60) }
        let call = start(control, .key(DesktopKey(parsing: "a")!))
        await answer(control, true)
        await wait("for the other keyboard") { self.selected == ["abc"] }
        control.stop()
        let result = await code(call)
        XCTAssertEqual(result, .cancelled)
        let log = await input.log
        XCTAssertEqual(log, [])
        XCTAssertEqual(selected, ["abc", "pinyin"])
    }

    func testAStopRightAfterTheAnswerLeavesNoGrant() async {
        for stop in [{ $0.stop() }, { $0.setEnabled(false) }, { $0.revoke("ffl:p-1") }] as [(DesktopControl) -> Void] {
            let control = makeControl()
            let call = start(control, click)
            await wait { control.request != nil }
            now += .seconds(1)
            XCTAssertTrue(control.answer(control.request!.id, isAllowed: true))
            stop(control)
            let result = await code(call)
            XCTAssertEqual(result, .cancelled)
            XCTAssertTrue(control.activeGrants.isEmpty)
            let log = await input.log
            XCTAssertEqual(log, [])
        }
    }

    func testTheNoteDoesNotComeBackAfterAStop() async throws {
        let control = makeControl()
        await screen.takeLong()
        let script = start(control, .script("wait"))
        await answer(control, true)
        await wait { control.shown?.action == .script("wait") }
        let shot = start(control, .screenshot(.display(1)))
        await wait { control.shown?.action == .screenshot(.display(1)) }
        var wasShown = false
        control.stop()
        control.onChange = { wasShown = wasShown || control.shown != nil }
        for call in [script, shot] { _ = await code(call) }
        XCTAssertFalse(wasShown)
        XCTAssertNil(control.shown)
    }

    func testWhatIsTooLongToReadIsRefused() async {
        let control = makeControl()
        let long = String(repeating: "a", count: 20001)
        let element = DesktopElementID(snapshot: "s", id: "1")
        for action in [.script(long), .set(element, text: long), .shortcut(name: "a", input: long), .type(long)] as [DesktopAction] {
            let call = start(control, action)
            let unwanted = Task {
                while control.request == nil { try await Task.sleep(for: .milliseconds(5)) }
                call.cancel()
            }
            let result = await code(call)
            unwanted.cancel()
            XCTAssertEqual(result, .invalid)
        }
    }

    func testNekoxCannotBeToldWhatToRun() async {
        let control = makeControl()
        func refused(_ action: DesktopAction, line: UInt = #line) async {
            let result = await code(start(control, action))
            XCTAssertEqual(result, .denied, line: line)
            XCTAssertNil(control.request, line: line)
        }
        launcher.link = URL(fileURLWithPath: "/own/config.toml")
        await refused(.open(.url(URL(fileURLWithPath: "/own/config.toml"))))
        // In an editor.
        let editor = DesktopElementFacts(pids: [7], windowID: 70, role: "AXTextArea", isTextInput: true, document: URL(fileURLWithPath: "/own/config.toml"))
        await elements.use(editor)
        await elements.use([DesktopFocus(element: editor)])
        await refused(click)
        await refused(.type("a"))
        await refused(.set(.init(snapshot: "s", id: "1"), text: "a"))
        windows.isProtectedBehindMenus = true
        await elements.use(DesktopElementFacts(pids: [1], windowID: nil, isInMenu: true, role: "AXMenuItem", labels: ["Paste"]))
        await refused(.press(.init(snapshot: "s", id: "1"), action: nil))
    }

    func testTheWindowsWhereNekoxIsToldWhatToRunAreForTheUserAlone() {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        (config.axonSocketPath, config.axonURL) = ("", "")
        let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { controller.shutdown() }
        XCTAssertEqual(controller.windowsForTheUserAlone, [])
        for tab in SettingsTab.allCases {
            controller.loadSettings(initialTab: tab)
            XCTAssertEqual(controller.windowsForTheUserAlone.count, 1, "\(tab)")
            XCTAssertFalse(controller.windowsForTheUserAlone.contains { $0 === controller.window })
        }
        controller.openAgentLauncher(host: HostConfig(id: "h1", label: "h1"), isAxon: false)
        XCTAssertTrue(controller.windowsForTheUserAlone.contains { $0 === controller.window })
        controller.dismissOverlay()
        XCTAssertFalse(controller.windowsForTheUserAlone.contains { $0 === controller.window })
        controller.openSessionHistory()
        XCTAssertTrue(controller.windowsForTheUserAlone.contains { $0 === controller.window })
        XCTAssertEqual(controller.windowsWithSecrets.count, 1, "the main window may be seen")
        XCTAssertFalse(controller.windowsWithSecrets.contains { $0 === controller.window })
    }

    /// Nothing has to look at the right moment: whatever opens one says so, also when it is closed at once.
    func testEverySecretThatComesUpIsReported() {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        (config.axonSocketPath, config.axonURL) = ("", "")
        let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { controller.shutdown() }
        var reported: [NSWindow] = []
        controller.onSecret = { reported.append($0) }
        controller.loadSettings(initialTab: .appearance)
        XCTAssertEqual(reported, controller.windowsWithSecrets)

        let documents = DocumentWindowController(theme: ThemeRegistry(), autosaveName: nil, refreshInterval: .seconds(3600), source: { nil })
        documents.takesKeyboard = false
        controller.use(documents)
        reported = []
        documents.open(.file(hostID: "h", path: "/tmp/notes.md"))
        XCTAssertEqual(reported, [])
        XCTAssertEqual(controller.windowsWithSecrets.count, 1)
        documents.open(.file(hostID: "h", path: ConfigStore.defaultConfigPath().path))
        XCTAssertEqual(reported, [documents.window])
        XCTAssertTrue(controller.windowsWithSecrets.contains { $0 === documents.window })
        documents.select(documents.model.tabs[0])
        XCTAssertEqual(reported.count, 1)
        XCTAssertTrue(controller.windowsWithSecrets.contains { $0 === documents.window }, "the page may still show it")
    }

    func testTheConfigIsKnownByItsRealPath() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("mine.toml"), link = folder.appendingPathComponent("config.toml")
        try Data().write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        for path in [link.path, real.path, real.path.replacingOccurrences(of: "mine.toml", with: "MINE.toml")] {
            XCTAssertTrue(DesktopNekoxWindows.isConfig(path, link), path)
        }
        XCTAssertFalse(DesktopNekoxWindows.isConfig("/other/nekox/config.toml", link))
        XCTAssertTrue(DesktopNekoxWindows.isConfig("~/.config/nekox/config.toml", URL(fileURLWithPath: NSHomeDirectory() + "/.config/nekox/config.toml")))
    }

    func testWindowsWithSecretsAreNotRead() async {
        let control = makeControl()
        mac.frontApp = DesktopApp(pid: 1, bundleID: "com.nekox.app", name: "Nekox")
        mac.owners[99] = 1
        for action in [.screenshot(.window(99)), .tree(windowID: 99, depth: nil)] as [DesktopAction] {
            let result = await code(start(control, action))
            XCTAssertEqual(result, .denied)
        }
        // Without a window of its own in front, a tree would be that of all of them.
        let all = await code(start(control, .tree(windowID: nil, depth: nil)))
        XCTAssertEqual(all, .notFound)
    }

    func testANumberInTheTitleThatChangesStopsTheAction() async {
        let control = makeControl()
        var facts = DesktopElementFacts(pids: [7], windowID: 70, windowTitle: .init(text: "Transfer $10"), role: "AXButton", labels: ["OK"])
        await elements.use(facts)
        let call = start(control, click)
        await wait { control.request != nil }
        facts.windowTitle.text = "Transfer $10000"
        await elements.use(facts)
        await answer(control, true)
        let result = await code(call)
        XCTAssertEqual(result, .stale)
    }

    func testNotSavingIsAskedForOnlyInADialog() async throws {
        let control = makeControl()
        try await allow(control)
        let key = DesktopAction.key(DesktopKey(parsing: "cmd+d")!)
        let bookmark = await isAsked(control, key)
        XCTAssertFalse(bookmark)
        await elements.show(dialog: ["Save", "Cancel", "Don’t Save"])
        let dialog = await isAsked(control, key)
        XCTAssertTrue(dialog)
    }

    func testManyLinesAreTypedInSecondsAndStopWhereTheFocusLeaves() async throws {
        let control = makeControl { $0.settling = .milliseconds(150) }
        try await allow(control)
        let text = String(repeating: "line\n", count: 100), begin = ContinuousClock.now
        _ = try await control.perform(.type(text), for: agent)
        XCTAssertLessThan(ContinuousClock.now - begin, .seconds(5))
        let count = await input.log.count
        XCTAssertEqual(count, 201)

        await input.whenPressing { [elements] in
            Task { await elements.use([DesktopFocus(element: .init(pids: [7], windowID: 71, role: "AXTextArea", isTextInput: true))]) }
        }
        let result = await code(start(control, .type(text)))
        XCTAssertEqual(result, .stale)
        let log = await input.log
        XCTAssertEqual(log.count, 203)
    }

    func testWhatIsOpenedIsWhatTheUserSaw() async throws {
        let control = makeControl()
        launcher.applications = ["/tmp/A.app"]
        let call = start(control, .open(.app("A")))
        await wait { control.request != nil }
        XCTAssertEqual(control.request?.sentence.detail, "/tmp/A.app")
        launcher.applications = ["/tmp/B.app"]
        await answer(control, true)
        let changed = await code(call)
        XCTAssertEqual(changed, .stale)

        // Looked up once for the question, once after it, and not again for the opening.
        launcher.applications = ["/tmp/A.app", "/tmp/A.app", "/tmp/B.app"]
        let next = start(control, .open(.app("A")))
        await answer(control, true)
        _ = try await next.value
        let opened = await launcher.opened
        XCTAssertEqual(opened.map(\.application.path), ["/tmp/A.app"])
    }

    func testTheEndOfTheTimeStopsAnAction() async {
        let control = makeControl()
        let asking = Task { try await control.perform(self.click, for: self.agent, within: .milliseconds(50)) }
        let asked = await code(asking)
        XCTAssertEqual(asked, .cancelled)
        XCTAssertNil(control.request)
        let running = Task { try await control.perform(.script("wait"), for: self.agent, within: .milliseconds(300)) }
        await answer(control, true)
        let result = await code(running)
        XCTAssertEqual(result, .cancelled)
    }

    func testAPasswordManagerIsNotReadWithoutAQuestion() async throws {
        let control = makeControl()
        mac.others[8] = DesktopApp(pid: 8, bundleID: "com.apple.Passwords", name: "Passwords")
        mac.owners[80] = 8
        for action in [.tree(windowID: 80, depth: nil), .screenshot(.window(80))] as [DesktopAction] {
            let call = start(control, action)
            await wait { control.request != nil }
            XCTAssertEqual(control.request?.app?.name, "Passwords")
            await answer(control, false)
            let result = await code(call)
            XCTAssertEqual(result, .denied)
        }
        mac.owners[99] = 1
        let own = await code(start(control, .screenshot(.window(99))))
        XCTAssertEqual(own, .denied, "the question itself")
    }

    func testAllowWorksOnlyAfterTheEndHasBeenSeen() async throws {
        let control = makeControl()
        let panels = DesktopPanels(control: control, theme: ThemeRegistry())
        defer { panels.close() }
        panels.place = { _ in NSRect(x: -20000, y: -20000, width: 1400, height: 900) }
        func all<T: NSView>(_: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return (view as? T).map { [$0] } ?? view.subviews.flatMap { all(T.self, in: $0) }
        }
        func allow() throws {
            let buttons = all(DesktopClickView.self, in: panels.question.contentView)
            try XCTUnwrap(buttons.first { $0.accessibilityLabel() == L10n.s("允许一次", "Allow Once") }).action?()
        }

        let long = start(control, .script((1 ... 200).map { "beep \($0)" }.joined(separator: "\n")))
        await wait { control.request != nil }
        panels.question.contentView?.layoutSubtreeIfNeeded()
        now += .seconds(1)
        let detail = try XCTUnwrap(all(DesktopDetailView.self, in: panels.question.contentView).first)
        XCTAssertEqual(detail.frame.height, 200, accuracy: 1)
        XCTAssertFalse(try XCTUnwrap(detail.verticalScroller).isHidden)
        XCTAssertEqual(detail.contentView.bounds.minY, 0, "it begins with its beginning")
        XCTAssertGreaterThan(try XCTUnwrap(detail.verticalScroller).frame.width, 5)
        try allow()
        XCTAssertNotNil(control.request, "there is more to read")
        let height = try XCTUnwrap(detail.documentView).frame.height
        detail.contentView.scroll(to: NSPoint(x: 0, y: height / 2))
        XCTAssertFalse(panels.reading.isAtEnd)
        detail.contentView.scroll(to: NSPoint(x: 0, y: height - detail.contentView.bounds.height))
        await wait("for the end") { panels.reading.isAtEnd }
        try allow()
        XCTAssertNil(control.request)
        _ = try await long.value

        let short = start(control, .script("beep"))
        await wait { control.request != nil }
        panels.question.contentView?.layoutSubtreeIfNeeded()
        now += .seconds(1)
        await wait("for the end of a short one") { panels.reading.isAtEnd }
        try allow()
        XCTAssertNil(control.request)
        _ = try await short.value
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

    func testAnAnswerCountsOnlyAfterReadingAndForItsQuestion() async {
        let control = makeControl()
        let call = start(control, click)
        await wait { control.request != nil }
        guard let request = control.request else { return }
        XCTAssertFalse(control.answer(request.id, isAllowed: true), "too soon")
        now += .seconds(1)
        XCTAssertFalse(control.answer(UUID(), isAllowed: true), "another question")
        XCTAssertEqual(control.request?.id, request.id)
        XCTAssertTrue(control.answer(request.id, isAllowed: true))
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
        XCTAssertEqual(control.request?.asking, .once(.riskyControl("Send")))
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

    func testAKeyThatNekoxTakesMeanwhileIsNotPressed() async {
        let escape = DesktopKey(parsing: "escape")!
        let control = makeControl { [unowned self] parts in
            parts.inputSources = InputSources(current: { "pinyin" }, latin: { "abc" }, select: { [unowned self] _ in
                windows.taken = escape
                return true
            })
        }
        let call = start(control, .key(escape))
        await answer(control, true)
        let result = await code(call)
        XCTAssertEqual(result, .denied)
        let log = await input.log
        XCTAssertEqual(log, [])
    }

    // MARK: - Together with the voice

    private final class HotKey: VoiceHotKey {
        var shortcut: KeyShortcut?
        var isRegistered = false
        let eventTime = 0.0
        let press: () -> Void
        init(_ press: @escaping () -> Void) { self.press = press }
        func register(_ shortcut: KeyShortcut) -> Bool {
            (self.shortcut, isRegistered) = (shortcut, true)
            return true
        }
        func unregister() { isRegistered = false }
    }

    /// The real main window, with a voice that shows an action which waits for the user, and the windows that desktop control
    /// gets from it.
    @MainActor
    private final class Voice {
        let controller: MainWindowController
        let voice: VoiceCoordinator
        let workspace = FakeVoiceWorkspace(), transport = FakeVoiceTransport()
        var keys: [HotKey] = []
        var reported: [NSWindow] = []
        private var calls = 0
        private(set) var panel: VoicePanel?
        var tools: VoiceTools { voice.controller.tools }
        var isGuarded = true
        var escape: HotKey? { keys.first { $0.isRegistered && $0.shortcut?.displayString == KeyShortcut(keyCode: 53).displayString } }

        init() throws {
            var config = NekoxConfig.defaults()
            config.hosts = []
            config.disableNotifications = true
            config.muteMobilePushWhenDesktopActive = false
            config.desktopControl = false
            (config.axonSocketPath, config.axonURL) = ("", "")
            controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
            var settings = NekoxConfig()
            settings.axonURL = "http://127.0.0.1:1"
            settings.voice = true
            final class Box { weak var voice: Voice? }
            let box = Box(), workspace = workspace, transport = transport
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "voice-panel-tests"))
            voice = VoiceCoordinator(
                settings: { settings }, fetch: { AxonVoiceConfig(geminiApiKey: "k", geminiLiveModel: "m") },
                makeController: {
                    VoiceController(
                        workspace: workspace, config: $0, audio: FakeVoiceAudio(), tools: VoiceTools(workspace: workspace, wait: { _ in }),
                        makeTransport: { transport }
                    )
                },
                makePanel: { controller, onRetry in
                    let panel = VoicePanel(
                        controller: controller, theme: ThemeRegistry(mode: .crispDark), defaults: defaults, isGuarded: { box.voice?.isGuarded ?? false },
                        onRetry: onRetry, onEnd: {}
                    )
                    let screen = NSRect(x: -20000, y: -20000, width: 1000, height: 800)
                    panel.screens = { ([screen], screen) }
                    box.voice?.panel = panel
                    return panel
                },
                makeKey: { _, press in
                    let key = HotKey(press)
                    box.voice?.keys.append(key)
                    return key
                }
            )
            box.voice = self
            controller.use(voice)
            controller.loadDesktopCenter()
            let report = controller.onSecret
            controller.onSecret = { [unowned self] in
                reported.append($0)
                report($0)
            }
            voice.start()
        }

        /// The model asks for the same thing twice, so the second one waits for the user.
        func hold() async {
            if !voice.controller.isActive {
                await waitUntil { voice.isAvailable }
                voice.toggle()
                await waitUntil { transport.config != nil }
                transport.emit(.ready)
            }
            calls += 1
            transport.emit(.toolCall(["a", "b"].map {
                .init(id: "\($0)\(calls)", name: "send_to_session", argsJSON: Data(#"{"sessionId":"s1","message":"go"}"#.utf8))
            }))
            await waitUntil("held") { tools.action?.stage == .held && tools.running == nil && escape != nil }
        }

        func close() {
            voice.shutdown()
            controller.shutdown()
        }
    }

    func testNoAgentCanTouchOrSeeTheVoice() async throws {
        let voice = try Voice()
        defer { voice.close() }
        XCTAssertNil(voice.voice.window, "there is none before it is needed")
        await voice.hold()
        let window = try XCTUnwrap(voice.panel?.window)
        XCTAssertEqual(voice.reported, [window], "a picture that is being taken is thrown away")
        let own = try XCTUnwrap(voice.controller.desktopCenter?.windows)
        let id = try XCTUnwrap(CGWindowID(exactly: window.windowNumber))
        XCTAssertTrue(own.protected.contains(id))
        XCTAssertEqual(own.appearances, [id])

        let control = makeControl { $0.windows = own }
        func refused(_ action: DesktopAction, line: UInt = #line) async {
            let result = await code(start(control, action))
            XCTAssertEqual(result, .denied, line: line)
            XCTAssertNil(control.request, line: line)
        }
        mac.others[own.pid] = DesktopApp(pid: own.pid, bundleID: "com.nekox.app", name: "Nekox")
        mac.owners[id] = own.pid
        mac.windowAtPoint = (id, own.pid)
        await refused(click)
        await refused(.scroll(.zero, dx: 0, dy: 1))
        await elements.use(DesktopElementFacts(pids: [own.pid], windowID: id, role: "AXButton"))
        let press = DesktopAction.press(.init(snapshot: "s", id: "1"), action: nil)
        await refused(press)
        await refused(.screenshot(.window(id)))
        await refused(.tree(windowID: id, depth: nil))
        _ = try await control.perform(.screenshot(.display(1)), for: agent)
        let hidden = await screen.hidden
        XCTAssertTrue(hidden.contains(id))

        // These would not get to the app in front.
        let escape = DesktopKey(parsing: "escape")!, shortcut = DesktopKey(parsing: "opt+shift+space")!
        await refused(.key(escape))
        await refused(.key(shortcut))
        XCTAssertEqual(voice.tools.action?.stage, .held)
        XCTAssertEqual(voice.workspace.log.count, 1)

        voice.escape?.press()
        XCTAssertNil(voice.tools.action)
        let isAsked = await isAsked(control, .key(escape))
        XCTAssertTrue(isAsked, "Esc is a key like any other again")
        let log = await input.log
        XCTAssertEqual(log, [])
    }

    private func clickViews(in view: NSView?) -> [DesktopClickView] {
        guard let view else { return [] }
        return (view as? DesktopClickView).map { [$0] } ?? view.subviews.flatMap(clickViews)
    }

    func testAnyoneButAnAgentCanConfirmWhatTheVoiceHolds() async throws {
        let voice = try Voice()
        defer { voice.close() }
        await voice.hold()
        await wait("for the button") { clickViews(in: voice.panel?.content).first?.action != nil }
        let confirm = try XCTUnwrap(clickViews(in: voice.panel?.content).first)
        XCTAssertEqual(confirm.accessibilityLabel(), L10n.s("确认", "Confirm"))
        func click(_ pid: pid_t) throws {
            let middle = confirm.convert(NSPoint(x: confirm.bounds.midX, y: confirm.bounds.midY), to: nil)
            try confirm.mouseDown(with: event(.leftMouseDown, pid: pid, at: middle))
            try confirm.mouseUp(with: event(.leftMouseUp, pid: pid, at: middle))
        }
        try click(getpid())
        XCTAssertEqual(voice.tools.action?.stage, .held)
        try click(Self.stranger)
        await wait("for the click of a remote desktop") { voice.workspace.log.count == 2 }

        voice.voice.controller.send(text: "again")
        await voice.hold()
        let sent = voice.workspace.log.count
        await wait("for the next button") { clickViews(in: voice.panel?.content).first.map { $0 !== confirm && $0.action != nil } ?? false }
        XCTAssertEqual(clickViews(in: voice.panel?.content).first?.accessibilityPerformPress(), true)
        await wait("for VoiceOver") { voice.workspace.log.count == sent + 1 }
    }

    /// Without desktop control there is nobody to keep away.
    func testTheButtonsOfTheVoiceAreOrdinaryOnesWithoutDesktopControl() async throws {
        let voice = try Voice()
        defer { voice.close() }
        voice.isGuarded = false
        await voice.hold()
        voice.panel?.content?.layoutSubtreeIfNeeded()
        XCTAssertNotNil(voice.panel?.content)
        XCTAssertEqual(clickViews(in: voice.panel?.content), [])
    }

    /// The question of desktop control and that of the voice are on the screen at the same time.
    func testDesktopControlAndTheVoiceKeepToTheirOwn() async throws {
        let voice = try Voice()
        defer { voice.close() }
        await voice.hold()
        let own = try XCTUnwrap(voice.controller.desktopCenter?.windows)
        let control = makeControl { $0.windows = own }
        let call = start(control, click)
        await wait { control.request != nil }

        // Esc is for the voice.
        voice.escape?.press()
        XCTAssertNil(voice.tools.action)
        XCTAssertNotNil(control.request)

        // The answer is for the agent.
        voice.voice.controller.send(text: "again")
        await voice.hold()
        let sent = voice.workspace.log.count
        await answer(control, true)
        _ = try await call.value
        XCTAssertEqual(voice.tools.action?.stage, .held)
        XCTAssertEqual(voice.workspace.log.count, sent)

        // So is the emergency stop.
        let next = start(control, .script("wait"))
        await wait { control.request != nil }
        control.stop()
        let result = await code(next)
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(voice.tools.action?.stage, .held)
        XCTAssertTrue(voice.voice.controller.isActive)

        // And what the user confirms for the voice allows no agent anything.
        let last = start(control, click)
        await wait { control.request != nil }
        try voice.tools.confirm(XCTUnwrap(voice.tools.action?.id))
        await wait { voice.workspace.log.count == sent + 1 }
        XCTAssertNotNil(control.request)
        await answer(control, false)
        let denied = await code(last)
        XCTAssertEqual(denied, .denied)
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
        XCTAssertEqual(control.request?.asking, .once(.sensitiveApp(nil)))
        XCTAssertEqual(control.request?.app?.name, "Nekox")
        call.cancel()
        let result = await code(call)
        XCTAssertEqual(result, .cancelled)
    }

    func testTheStatusAlwaysAnswersAndAsksForNoPermission() async throws {
        let control = makeControl()
        control.setEnabled(false)
        mac.allowed = DesktopPermissions()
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

        await elements.use([area, area, area, password])
        let toPassword = await code(start(control, .type("me\tsecret")))
        XCTAssertEqual(toPassword, .stale)
        await elements.use([area, area, area, send])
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

    private func field(_ name: String, _ role: String = "AXTextField", in window: CGWindowID = 70, isSecure: Bool = false) -> DesktopFocus {
        DesktopFocus(element: .init(
            pids: [7], windowID: window, role: role, labels: ["Text"], isSecure: isSecure, isTextInput: true, text: .init(reference: name as CFString)
        ))
    }

    /// What is typed and what comes of it, when the focus goes there with the first Return or Tab.
    private func type(_ text: String, from start: DesktopFocus, to next: DesktopFocus) async throws -> (error: DesktopError?, log: [String]) {
        let input = Input(), elements = Elements()
        let control = makeControl { ($0.input, $0.elements) = (input, elements) }
        await elements.use([start])
        try await allow(control)
        await input.whenPressing { Task { await elements.use([next]) } }
        var error: DesktopError?
        do { _ = try await control.perform(.type(text), for: agent) } catch let failure { error = failure }
        return (error, Array(await input.log.dropFirst()))
    }

    func testTypingStopsWhenTheFocusLeavesTheTextInTheSameWindow() async throws {
        let area = field("body", "AXTextArea")
        let places: [(String, DesktopFocus)] = [
            ("the page", DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXWebArea"))),
            ("a button", DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXButton", labels: ["Submit"]))),
            ("another field with the same name", field("search")),
            ("another text with the same name", field("other", "AXTextArea")),
            ("nothing", DesktopFocus()),
        ]
        for (what, place) in places {
            let (error, log) = try await type("one\ntwo\nthree", from: area, to: place)
            XCTAssertEqual(error?.code, .stale, what)
            XCTAssertEqual(log, ["one", "<return>"], what)
            XCTAssertTrue(error?.message.contains("4 of 13 characters") == true, "\(what): \(error?.message ?? "")")
        }
    }

    func testOnlyATabOfTheTextLeadsToTheNextField() async throws {
        let first = field("first"), second = field("second")
        let toField = try await type("Ada\tLovelace\t", from: first, to: second)
        XCTAssertNil(toField.error)
        XCTAssertEqual(toField.log, ["Ada", "<tab>", "Lovelace", "<tab>"])
        let toRichText = try await type("Ada\tHello", from: first, to: field("body", "AXGroup"))
        XCTAssertNil(toRichText.error)
        for (what, place) in [
            ("a password", field("second", isSecure: true)), ("another window", field("second", in: 71)),
            ("a button", DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXButton", labels: ["OK"]))),
        ] {
            let (error, log) = try await type("Ada\tLovelace", from: first, to: place)
            XCTAssertEqual(error?.code, .stale, what)
            XCTAssertEqual(log, ["Ada", "<tab>"], what)
        }
        // The tab has done its work: from the second field nothing but another one leads on.
        let elements = Elements(), input = Input()
        let control = makeControl { ($0.input, $0.elements) = (input, elements) }
        await elements.use([first])
        try await allow(control)
        await elements.use([first, first, first, second, second, second, first])
        let result = await code(start(control, .type("a\t" + String(repeating: "b", count: 60))))
        XCTAssertEqual(result, .stale)
    }

    func testTypingGoesOnInTheSameTextAndWhereThereWasNone() async throws {
        // Every paragraph is an element of its own, in one text for editing.
        var paragraph = field("body", "AXGroup")
        paragraph.element?.labels = ["The second paragraph"]
        let rich = try await type("one\ntwo", from: field("body", "AXTextArea"), to: paragraph)
        XCTAssertNil(rich.error)
        XCTAssertEqual(rich.log, ["one", "<return>", "two"])
        // A canvas has no text field at all.
        let canvas = DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXGroup"))
        let drawn = try await type("one\ntwo", from: canvas, to: DesktopFocus(element: .init(pids: [7], windowID: 70, role: "AXWebArea")))
        XCTAssertNil(drawn.error)
    }

    func testAKeyForATextFieldIsNotPressedElsewhere() async throws {
        let control = makeControl()
        await elements.use([field("first")])
        try await allow(control)
        await elements.use([field("first"), field("second")])
        let result = await code(start(control, .key(DesktopKey(parsing: "a")!)))
        XCTAssertEqual(result, .stale)
    }

    /// With the real controls of a window, up to the question.
    func testConfirmingAFieldAsksForTheDefaultButton() async throws {
        try XCTSkipIf(DesktopMac().isLocked, "While the screen is locked, no app gives out its controls.")
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 10, y: 100, width: 200, height: 24)), button = NSButton(title: "Delete", target: nil, action: nil)
        button.frame = NSRect(x: 10, y: 20, width: 100, height: 30)
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(button)
        window.defaultButtonCell = button.cell as? NSButtonCell
        window.orderFrontRegardless()
        defer { window.close() }

        let real = DesktopAccessibility(), pid = ProcessInfo.processInfo.processIdentifier
        mac.others[pid] = DesktopApp(pid: pid, bundleID: "com.example.files", name: "Files")
        let control = makeControl { $0.elements = real }
        try await allow(control)
        let tree = try await real.tree(of: pid, window: CGWindowID(exactly: window.windowNumber), depth: nil)
        func all(_ node: DesktopNode) -> [DesktopNode] { [node] + node.children.flatMap(all) }
        let node = try XCTUnwrap(all(tree.root).first { $0.role == "AXTextField" })
        let confirm = DesktopAction.press(.init(snapshot: tree.snapshot, id: node.id), action: "AXConfirm")
        let isRisky = await isAsked(control, confirm)
        XCTAssertTrue(isRisky)
        button.title = "Find"
        let isOrdinary = await isAsked(control, confirm)
        XCTAssertFalse(isOrdinary)
    }

    func testAPictureWithASecretWindowThatCameUpMeanwhileIsThrownAway() async throws {
        let control = makeControl(), windows = windows
        let screenshot = DesktopAction.screenshot(.display(1))
        // Opened, and closed again before the picture was there.
        await screen.whenCapturing { windows.appearances.append(98) }
        let gone = await code(start(control, screenshot))
        XCTAssertEqual(gone, .stale)
        // Still there, but nobody has said when it came.
        await screen.whenCapturing { windows.leftOutOfScreenshots.append(98) }
        let open = await code(start(control, screenshot))
        XCTAssertEqual(open, .stale)
        // It is known by now, so the next picture is without it.
        await screen.whenCapturing(nil)
        let next = await code(start(control, screenshot))
        XCTAssertNil(next)
        let hidden = await screen.hidden
        XCTAssertEqual(hidden, [99, 98])
    }

    func testAWindowThatShowedASecretMeanwhileIsNotHandedOut() async throws {
        let control = makeControl(), windows = windows
        mac.owners[80] = 1
        for (action, code) in [(.screenshot(.window(80)), .stale), (.tree(windowID: 80, depth: nil), .stale), (.screenshot(.window(70)), nil)]
            as [(DesktopAction, DesktopError.Code?)]
        {
            await screen.whenCapturing { windows.appearances.append(80) }
            await elements.whenReading { windows.appearances.append(80) }
            let result = await self.code(start(control, action))
            XCTAssertEqual(result, code, "\(action)")
        }
    }

    // MARK: - The note on the screen

    func testTheNoteStaysLongerForAnAgentThatIsAllowed() async throws {
        let control = makeControl()
        _ = try await control.perform(.screenshot(.frontWindow), for: agent)
        XCTAssertEqual(control.shown?.windowID, 70)
        XCTAssertEqual(control.shown?.app?.name, "Safari")
        let shot = await screen.shot
        XCTAssertEqual(shot, .window(70), "the one that was looked at")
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
        var target = DesktopTarget(apps: app.map { [.init(pid: 1, bundleID: "", name: $0)] } ?? [])
        if let control { target.element = .init(role: "AXButton", labels: [control]) }
        return DesktopRequest(caller: agent, action: action, asking: asking, target: target, shownAt: now)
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
        let first = request(.forAWhile, click, app: "Safari", control: "打开")
        XCTAssertEqual(text(first), "操作这台 Mac")
        XCTAssertEqual(first.sentence.step, [.plain("在 "), .name("Safari"), .plain(" "), .plain("点"), .plain("「"), .name("打开"), .plain("」")])
        let send = request(.once(.riskyControl("发送")), click, app: "Safari", control: "邮件")
        XCTAssertEqual(text(send), "在 Safari 点「发送」")
        XCTAssertTrue(send.sentence.parts.contains(.risk("发送")))
        XCTAssertEqual(text(request(.once(.script), .script("beep"))), "运行 AppleScript")
        XCTAssertEqual(request(.once(.script), .script("beep")).sentence.detail, "beep")
        L10n.shared.language = .en
        XCTAssertEqual(text(request(.forAWhile, click)), "Control this Mac")
        XCTAssertEqual(text(send), "Click “发送” in Safari")
        XCTAssertEqual(text(request(.once(.sensitiveApp(.init(pid: 2, bundleID: "", name: "Terminal"))), .type("ls"), app: "Safari")), "Type in Terminal")
        XCTAssertEqual(text(request(.once(.riskyControl("Send")), .key(.returnKey), app: "Mail", control: "Subject")), "Press “return” for “Send” in Mail")
        XCTAssertEqual(text(request(.once(.unknown), click)), "Click “5, 5”")
        XCTAssertEqual("a\u{202E}b\nc".onOneLine, "a\u{FFFD}b c")
        XCTAssertEqual("a\u{202E}b\nc".withoutHiddenCharacters, "a\u{FFFD}b↵\nc")
        XCTAssertEqual("ls\n".withoutHiddenCharacters, "ls↵", "it would run")
        XCTAssertEqual(DesktopCaller(id: "ffl:p-6d77c574d9264186", name: "\u{0} \n", machine: "ffl", provider: "claude").title, "claude")
        XCTAssertEqual(DesktopCaller(id: "ffl:p-6d77c574d9264186", name: "", machine: "ffl", provider: "claude").pane, "p-6d77c574")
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
        await wait("for the outline") { panels.outline.isVisible }
        XCTAssertNil(control.shown, "only the question is there")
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

    /// No process has a number this high.
    private static let stranger: pid_t = 999_999

    private func event(_ type: CGEventType, pid: pid_t, state: CGEventSourceStateID = .hidSystemState, at place: NSPoint = .zero) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.eventSourceStateID, value: Int64(state.rawValue))
        let made = try XCTUnwrap(NSEvent(cgEvent: event))
        // Without a window, the place is the one on the screen.
        event.location = CGPoint(x: event.location.x + place.x - made.locationInWindow.x, y: event.location.y - place.y + made.locationInWindow.y)
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    /// A process that a program called `axon` has started.
    private func startedByAxon(_ body: (pid_t) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-axon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let axon = Process(), output = Pipe()
        let program = folder.appendingPathComponent("axon")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/bash"), to: program)
        // The system does not run a copy that has kept its signature.
        try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", program.path]).waitUntilExit()
        axon.executableURL = program
        axon.arguments = ["-c", "sleep 60 & echo $!; wait"]
        axon.standardOutput = output
        try axon.run()
        let child = try XCTUnwrap(pid_t(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer {
            kill(child, SIGKILL)
            axon.terminate()
            axon.waitUntilExit()
        }
        XCTAssertTrue(DesktopProcess.isAgent(axon.processIdentifier))
        try body(child)
    }

    func testOnlyTheClicksOfAnAgentDoNotCount() throws {
        let view = DesktopClickView(frame: NSRect(x: -10000, y: -10000, width: 20000, height: 20000))
        var count = 0
        view.action = { count += 1 }
        func click(_ down: pid_t, _ up: pid_t, _ state: CGEventSourceStateID = .hidSystemState) throws -> Bool {
            let before = count
            try view.mouseDown(with: event(.leftMouseDown, pid: down, state: state))
            try view.mouseUp(with: event(.leftMouseUp, pid: up, state: state))
            return count > before
        }
        for state in [CGEventSourceStateID.hidSystemState, .combinedSessionState, .privateState] {
            XCTAssertTrue(try click(0, 0, state), "a device, or what the system makes of its keys")
            XCTAssertTrue(try click(Self.stranger, Self.stranger, state), "a remote desktop or a tool for the mouse")
        }
        XCTAssertTrue(try click(1, 1), "a process of the system")
        XCTAssertFalse(try click(getpid(), getpid()), "desktop control")
        try startedByAxon {
            XCTAssertFalse(try click($0, $0))
            XCTAssertFalse(try click(0, $0), "both halves count")
            XCTAssertFalse(try click($0, 0))
        }
        count = 0
        try view.mouseUp(with: event(.leftMouseUp, pid: 0))
        XCTAssertEqual(count, 0, "not without its beginning")
        XCTAssertTrue(view.accessibilityPerformPress())
        XCTAssertEqual(count, 1)
        XCTAssertTrue(view.isAccessibilityElement())
    }

    func testAnAgentIsKnownByTheProcessesAboveIt() {
        let table: [pid_t: (name: String, parent: pid_t)] = [
            10: ("axon", 1), 11: ("zsh", 10), 12: ("claude", 11), 13: ("cliclick", 12),
            20: ("zsh", 1), 21: ("axon-notes", 20), 30: ("a", 31), 31: ("b", 30),
        ]
        let agents = [10, 11, 12, 13, 20, 21, 30, 40, 1, 0, -1].filter { DesktopProcess.isAgent($0) { table[$0] } }
        XCTAssertEqual(agents, [10, 11, 12, 13])
    }

    func testTheClosedSettingsDoNotLookAtThePermissions() async throws {
        let model = SettingsViewModel(initialTab: .desktop, config: .defaults(), activeSelection: ThemeRegistry().selection)
        model.desktop = makeControl()
        let settings = SettingsWindowController(model: model, onSelectTheme: { _ in }, onUpdateConfig: { _ in }, onOpenConfigFile: {}, onRevealConfigFile: {})
        let window = try XCTUnwrap(settings.window)
        func looksAgain() async -> Bool {
            let before = mac.lookups
            for _ in 0 ..< 60 where mac.lookups == before { try? await Task.sleep(for: .milliseconds(50)) }
            return mac.lookups > before
        }
        window.orderFrontRegardless()
        let atFirst = await looksAgain(), later = await looksAgain()
        XCTAssertTrue(atFirst && later)
        window.close()
        try await Task.sleep(for: .milliseconds(100))
        let closed = await looksAgain()
        XCTAssertFalse(closed)
        // It comes back with the same views.
        window.orderFrontRegardless()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        let reopened = await looksAgain(), goesOn = await looksAgain()
        XCTAssertTrue(reopened && goesOn)
        window.close()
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
