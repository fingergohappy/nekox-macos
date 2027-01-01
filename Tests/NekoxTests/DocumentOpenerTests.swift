import AppKit
@testable import Nekox
import XCTest

/// Where a document goes that the user opens, from every place where they can. Nothing is started here.
@MainActor
final class DocumentOpenerTests: XCTestCase {
    private var config = NekoxConfig.defaults()
    private var started: [String] = []
    private var here: [DocumentOpener.Document] = []
    private var problems: [OpenCommand.Problem] = []
    private var failure: OpenCommand.Problem?
    private let file = DocumentLocation.file(hostID: "here", path: "/w/a.md"), far = DocumentLocation.file(hostID: "there", path: "/w/b.md")
    private let copy = DocumentLocation.copy(url: "/v1/media/1", name: "a.md")

    private func use(_ command: String) { (config.markdownCommand, config.opensMarkdownWithCommand) = (command, true) }

    private func source(_ load: @escaping @Sendable (DocumentLocation) async throws -> LoadedDocument) -> DocumentSource {
        DocumentSource(load: { at, _ in try await load(at) }, list: { _, _ in [ListedDocument(path: "listed.md", date: .now)] })
    }

    private func watch(_ opener: DocumentOpener) {
        opener.launch = { [self] command, host, path async throws(OpenCommand.Problem) in
            started.append(([command.name] + command.arguments(host: host, path: path)).joined(separator: " "))
            if let failure { throw failure }
        }
        opener.source = { [self] in source { LoadedDocument(location: $0, version: "1", text: "") } }
    }

    private func opener() -> DocumentOpener {
        let opener = DocumentOpener(config: { [self] in config }, isLocal: { $0 == "here" }, source: { nil })
        watch(opener)
        opener.openHere = { [self] in here.append($0) }
        opener.onProblem = { [self] in problems.append($1) }
        return opener
    }

    private func wait(_ what: String, line: UInt = #line, _ isDone: () -> Bool) async throws {
        for _ in 0 ..< 200 where !isDone() { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(isDone(), "never came: \(what)", line: line)
    }

    func testTheWindowOfNekoxUnlessTheUserSaysOtherwise() async throws {
        let opener = opener()
        opener.open(.init(location: file))
        config.markdownCommand = "mark {path}"
        opener.open(.init(location: file))
        use("mark {path}")
        opener.open(.init(location: file), here: true)
        XCTAssertEqual(here.map(\.location), [file, file, file])
        opener.open(.init(location: file))
        try await wait("the program") { started == ["mark /w/a.md"] }
        XCTAssertEqual(here.count, 3)
        XCTAssertEqual(problems, [])
    }

    func testAFileOfAnotherMachineNeedsTheHost() async throws {
        let opener = opener()
        use("mark {path}")
        opener.open(.init(location: far))
        XCTAssertEqual(here.map(\.location), [far])
        use("mark {host}:{path}")
        opener.open(.init(location: far))
        try await wait("the program") { started == ["mark there:/w/b.md"] }
        XCTAssertEqual(here.count, 1)
    }

    func testWithoutTheFileItsCopyIsShown() async throws {
        let opener = opener()
        use("mark {host}:{path}")
        opener.open(.init(location: copy))
        XCTAssertEqual(here.map(\.location), [copy])

        // The file is asked for, and can have another name there.
        opener.source = { [self] in source { _ in LoadedDocument(location: .file(hostID: "there", path: "/real/b.md"), version: "1", text: "") } }
        opener.open(.init(location: far, fallback: copy))
        try await wait("the program") { started == ["mark there:/real/b.md"] }
        opener.source = { [self] in source { _ in throw DocumentError.tooLarge } }
        opener.open(.init(location: far, fallback: copy))
        try await wait("a large one") { started.last == "mark there:/w/b.md" }

        // What comes back is looked at once more.
        for (index, found) in [DocumentLocation.file(hostID: "there", path: "-x.md"), copy].enumerated() {
            opener.source = { [self] in source { _ in LoadedDocument(location: found, version: "1", text: "") } }
            opener.open(.init(location: far, fallback: copy))
            try await wait("the window") { here.count == index + 2 }
            XCTAssertEqual(here.last?.location, far)
        }

        opener.patience = .milliseconds(200)
        for (index, delay) in [0, 0, 5].enumerated() {
            opener.source = { [self] in
                source { _ in
                    try await Task.sleep(for: .seconds(delay))
                    throw index == 0 ? DocumentError.notFound : .offline
                }
            }
            opener.open(.init(location: far, fallback: copy))
            try await wait("the window") { here.count == index + 4 }
        }
        XCTAssertEqual(here.last?.fallback, copy)
        XCTAssertEqual(started.count, 2)
        XCTAssertEqual(problems, [])
    }

    func testWhatDidNotOpenIsTold() async throws {
        let opener = opener()
        use("mark {path}")
        failure = .ended("mark", code: 1, text: "no")
        opener.open(.init(location: file))
        try await wait("the reason") { problems == [.ended("mark", code: 1, text: "no")] }
        // Somebody has written it into the file.
        use("mark")
        opener.open(.init(location: file))
        XCTAssertEqual(problems.last, .noPath)
        XCTAssertNil(opener.command)
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(here.count, 0)
    }

    // MARK: The settings

    func testTheTestOfTheSettings() async throws {
        let opener = opener(), model = MarkdownSettingsModel()
        let folder = FileManager.default.temporaryDirectory.appending(path: "nekox-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        model.tryOut = { command async throws(OpenCommand.Problem) in try await opener.tryOut(command, host: "here", folder: folder) }
        model.command = "/Applications/Mark.app/mark {host}:{path}"
        await model.runTest()
        XCTAssertEqual(model.test, .handedOver("Mark"))
        XCTAssertEqual(started, ["Mark here:\(folder.path)/Nekox.md"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(folder.path)/Nekox.md"))

        failure = .noProgram("Mark")
        await model.runTest()
        XCTAssertEqual(model.test, .failed(OpenCommand.Problem.noProgram("Mark").message))
        model.command = "mark"
        XCTAssertNil(model.test, "it was about another command")
        XCTAssertEqual(model.problem, .noPath)
        await model.runTest()
        XCTAssertEqual(started.count, 2)

        // Nor does a late answer say anything about the next one.
        model.command = "slow {path}"
        model.tryOut = { _ async throws(OpenCommand.Problem) in model.command = "next {path}" }
        await model.runTest()
        XCTAssertNil(model.test)
        model.tryOut = { command async throws(OpenCommand.Problem) in
            guard command.name == "first" else { throw .noProgram("second") }
            try? await Task.sleep(for: .milliseconds(200))
        }
        model.command = "first {path}"
        async let first: Void = model.runTest()
        try await wait("the first") { model.test == .running }
        model.command = "second {path}"
        model.tryOut = { _ async throws(OpenCommand.Problem) in
            try? await Task.sleep(for: .milliseconds(600))
            throw .noProgram("second")
        }
        async let second: Void = model.runTest()
        _ = await (first, second)
        XCTAssertEqual(model.test, .failed(OpenCommand.Problem.noProgram("second").message))
    }

    func testWhatIsTypedStaysUntilTheCommandChanges() throws {
        let model = SettingsViewModel(config: config)
        XCTAssertFalse(model.markdown.usesCommand)
        (model.markdown.usesCommand, model.markdown.command) = (true, "ma")
        config.theme = "dark"
        model.sync(config: config, activeSelection: .auto)
        XCTAssertEqual(model.markdown.command, "ma")
        use("mark {path}")
        model.sync(config: config, activeSelection: .auto)
        XCTAssertTrue(model.markdown.usesCommand)
        XCTAssertEqual(model.markdown.command, "mark {path}")
    }

    // MARK: The main window

    private func main() throws -> MainWindowController {
        config.hosts = [HostConfig(id: "here", label: "here", local: true)]
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        (config.axonSocketPath, config.axonURL) = ("", "")
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        addTeardownBlock { @MainActor in main.shutdown() }
        watch(main.documentOpener)
        main.documentOpener.openHere = { [self] in here.append($0) }
        main.appState.applyAxonUpdate(snapshots: ["here", "there"].map { host in
            let pane = PaneInfo(hostID: host, hostLabel: host, paneID: "p-1", session: "work", cwd: "/w", backendKind: .native)
            return HostSnapshot(host: HostConfig(id: host, label: host, local: host == "here"), online: true, items: [
                AgentItem(key: "\(host):p-1", pane: pane, provider: .claude, state: .idle, displayName: host),
            ])
        }, windows: [:])
        main.sidebarNav.sync(with: main.appState.projection)
        return main
    }

    private func sent(_ id: String, _ source: DocumentLocation?) -> SentDocument {
        SentDocument(id: id, name: "\(id).md", url: "/v1/media/\(id)", date: .now, source: source)
    }

    func testEveryPlaceAsksTheSameOne() async throws {
        use("mark {host}:{path}")
        let main = try main()
        XCTAssertTrue(main.sidebarNav.selectItem(key: "there:p-1"))

        // An agent sends one. That alone starts nothing.
        main.appState.paneDocuments.add([sent("x", .file(hostID: "there", path: "/w/x.md"))], to: "there:p-1")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(started, [])
        main.stageViewController.onOpenDocuments?()
        try await wait("a sent one") { started == ["mark there:/w/x.md"] }

        main.tabPool.onOpenDocument?("sub/y.md", "there:p-1")
        try await wait("a path in the terminal") { started.last == "mark there:/w/sub/y.md" }

        // It is too large for the window of Nekox only.
        let usual = main.documentOpener.source
        main.documentOpener.source = { [self] in source { _ in throw DocumentError.tooLarge } }
        main.tabPool.onOpenDocument?("z.md", "there:p-1")
        try await wait("a large one") { started.last == "mark there:/w/z.md" }
        main.documentOpener.source = usual
        started.removeLast()

        main.openDocumentPicker()
        XCTAssertEqual(main.focusZone, .overlay(.documents))
        main.handleFocusAction(.overlayConfirm)
        try await wait("the first in the list") { started.count == 3 }
        XCTAssertEqual(started.last, "mark there:/w/x.md")
        XCTAssertEqual(here.count, 0)

        main.openDocumentPicker()
        main.handleFocusAction(.overlayAlternative)
        XCTAssertEqual(here.map(\.location), [.file(hostID: "there", path: "/w/x.md")])
        XCTAssertNotEqual(main.focusZone, .overlay(.documents))
        XCTAssertEqual(started.count, 3)

        // Back to how it was, without a new start.
        var changed = config
        changed.opensMarkdownWithCommand = false
        main.applyConfigChange(previous: config, current: changed, model: nil)
        main.stageViewController.onOpenDocuments?()
        main.tabPool.onOpenDocument?("sub/y.md", "there:p-1")
        main.openDocumentPicker()
        main.handleFocusAction(.overlayConfirm)
        try await wait("all three") { here.count == 4 }
        XCTAssertEqual(started.count, 3)
    }

    func testTheNoticeHasTheWayBack() async throws {
        use("mark {path}")
        let main = try main()
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 600), display: true)
        XCTAssertTrue(main.appState.isLocalHost("here"))
        XCTAssertFalse(main.appState.isLocalHost("there"))
        failure = .ended("mark", code: 1, text: "no")
        main.tabPool.onOpenDocument?("a.md", "here:p-1")
        let stage = main.stageViewController
        try await wait("the notice") { stage.toastTitleForTesting?.contains("a.md") == true }
        func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        let button = try XCTUnwrap(buttons(stage.view).first { $0.title == L10n.s("用内置窗口打开", "Open in Nekox") && !$0.isHiddenOrHasHiddenAncestor })
        button.performClick(nil)
        XCTAssertEqual(here.map(\.location), [file])
        XCTAssertEqual(here.first?.loaded?.version, "1", "it has been loaded before")
        XCTAssertEqual(started.count, 1)
    }

    func testTheSettingsTryItOnThisMac() async throws {
        let main = try main()
        main.loadSettings(initialTab: .general)
        defer { main.windowsWithSecrets.first?.close() }
        let model = try XCTUnwrap(main.settingsViewModel).markdown
        model.command = "mark {host} {path}"
        await model.runTest()
        XCTAssertEqual(model.test, .handedOver("mark"))
        XCTAssertEqual(started.count, 1)
        XCTAssertTrue(started[0].hasPrefix("mark ") && started[0].hasSuffix("/Nekox.md"), started[0])
        XCTAssertFalse(started[0].hasPrefix("mark there"))
    }
}
