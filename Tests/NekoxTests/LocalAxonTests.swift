@testable import Nekox
import os
import XCTest

/// What Nekox says while Axon is missing on this Mac. Nothing here looks for the Axon of the user.
@MainActor
final class LocalAxonTests: XCTestCase {
    private var folder = ""
    private var socket: String { "\(folder)/axon.sock" }

    override func setUp() async throws {
        // The path of a socket has to be short.
        folder = "/tmp/nx-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(atPath: folder) }

    private var looker: LocalAxon { LocalAxon(home: folder, searchPath: "", systemFolders: []) }

    @discardableResult
    private func putProgram(at path: String, mode: Int = 0o755) throws -> String {
        let file = "\(folder)/\(path)"
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: mode])
        return file
    }

    private func state(_ change: (inout NekoxConfig) -> Void = { _ in }) -> AppState {
        var config = NekoxConfig.defaults(hostname: "MacBook")
        config.axonSocketPath = socket
        change(&config)
        let state = AppState(config: config, hiddenStore: HiddenStore(fileURL: nil))
        state.localAxon = looker
        state.testedSocket = socket
        state.isInUse = { true }
        return state
    }

    /// One look every two seconds.
    private func look(_ state: AppState, times: Int) async { for _ in 0 ..< times { await state.lookForAxon() } }

    private func putService(_ program: String, label: String = "com.axon.daemon") throws {
        let agents = "\(folder)/Library/LaunchAgents"
        try FileManager.default.createDirectory(atPath: agents, withIntermediateDirectories: true)
        let agent: [String: Any] = ["Label": label, "ProgramArguments": [program, "daemon"]]
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: URL(filePath: "\(agents)/com.axon.daemon.plist"))
    }

    private func answer(_ items: [AgentItem] = []) -> [HostSnapshot] {
        [HostSnapshot(host: NekoxConfig.defaults(hostname: "MacBook").hosts[0], online: true, items: items)]
    }

    private let tmuxItem = AgentItem(
        key: "local:%1", pane: PaneInfo(hostID: "local", hostLabel: "MacBook", paneID: "%1", session: "work", windowIndex: 0, windowName: "zsh", cwd: "/tmp"),
        provider: .codex, state: .idle, displayName: "codex", dirName: "tmp"
    )

    // MARK: looking

    func testNoProgramAndNoSocketMeansNotInstalled() {
        XCTAssertEqual(looker.notice(socket: socket), .notInstalled)
        XCTAssertEqual(AxonNotice.notInstalled.command(), "curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh")
    }

    func testAProgramWithoutAnswerIsNotRunning() throws {
        let program = try putProgram(at: ".local/bin/axon")
        XCTAssertEqual(looker.notice(socket: socket), .notRunning(program: program))
        XCTAssertEqual(AxonNotice.notRunning(program: program).command(home: folder), "~/.local/bin/axon service install")
        XCTAssertEqual(AxonNotice.notRunning(program: "/opt/homebrew/bin/axon").command(home: folder), "/opt/homebrew/bin/axon service install")
        XCTAssertEqual(AxonNotice.notRunning(program: "/a b/it's/axon").command(home: folder), "'/a b/it'\\''s/axon' service install")
    }

    func testTheServiceKnowsWhereTheProgramIs() throws {
        let program = try putProgram(at: "elsewhere/axon")
        XCTAssertNil(looker.program())
        try putService(program)
        XCTAssertEqual(looker.program(), program)
        try FileManager.default.removeItem(atPath: program)
        XCTAssertNil(looker.program(), "the service is left over, but the program is gone")
    }

    func testAServiceThatIsThereIsStartedAndNotInstalledAnew() throws {
        try putProgram(at: ".local/bin/axon")
        XCTAssertEqual(looker.notice(socket: socket)?.command(home: folder), "~/.local/bin/axon service install")
        let program = try putProgram(at: "elsewhere/axon")
        try putService(program)
        XCTAssertEqual(looker.notice(socket: socket)?.command(home: folder), "~/elsewhere/axon service start", "install would lose its config")
        try FileManager.default.removeItem(atPath: program)
        XCTAssertEqual(looker.notice(socket: socket)?.command(home: folder), "~/.local/bin/axon service install")
    }

    func testAServiceWithAnOddPathIsNotShown() throws {
        let program = try putProgram(at: ".local/bin/axon")
        for odd in ["a\nb", "a\u{1B}b", "a\u{202E}b", "a\u{2028}b"] {
            try putService(try putProgram(at: "\(odd)/axon"))
            XCTAssertEqual(looker.notice(socket: socket), .notRunning(program: program), odd.debugDescription)
        }
        try putService("bin/axon")
        XCTAssertEqual(looker.notice(socket: socket), .notRunning(program: program), "not absolute")
        try putService(try putProgram(at: "elsewhere/axon"), label: "com.example.other")
        XCTAssertEqual(looker.notice(socket: socket), .notRunning(program: program), "the service of somebody else")
    }

    func testAFolderOrAPlainFileIsNoProgram() throws {
        try FileManager.default.createDirectory(atPath: "\(folder)/.local/bin/axon", withIntermediateDirectories: true)
        try putProgram(at: ".cargo/bin/axon", mode: 0o644)
        XCTAssertNil(looker.program())
    }

    func testASocketThatWasLeftBehindIsNoAnswer() throws {
        let server = try Server(socket)
        XCTAssertNil(looker.notice(socket: socket))
        server.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket))
        XCTAssertEqual(looker.notice(socket: socket), .notInstalled)
    }

    // MARK: who is told

    func testAMacWithoutAxonIsToldAndHasNoDot() async {
        let state = state()
        await look(state, times: 2)
        XCTAssertNil(state.axonNotice, "whether there is tmux is not known yet")
        state.applyTmuxSnapshotsForTesting(answer())
        XCTAssertEqual(state.axonNotice, .notInstalled)
        XCTAssertEqual(state.projection.hostGroups.map(\.isReady), [false])
    }

    func testWhoWorksInTmuxIsLeftAlone() async {
        let state = state()
        state.applyTmuxSnapshotsForTesting(answer([tmuxItem]))
        await look(state, times: 5)
        XCTAssertNil(state.axonNotice)
        XCTAssertEqual(state.projection.hostGroups.map(\.isReady), [true])
    }

    func testWhoHasOnlyOtherHostsIsLeftAlone() async throws {
        let state = state { $0.hosts.append(HostConfig(id: "linux", label: "linux", local: false, ssh: "linux", tmuxBin: "tmux")) }
        state.applyTmuxSnapshotsForTesting(answer())
        await look(state, times: 5)
        XCTAssertNil(state.axonNotice)
        // With the program on this Mac it is no longer somebody who has no use for it.
        try putProgram(at: ".local/bin/axon")
        await look(state, times: 5)
        XCTAssertEqual(state.axonNotice?.command(home: folder), "~/.local/bin/axon service install")
    }

    func testAnotherAddressOrNoneIsLeftAlone() async {
        for change: (inout NekoxConfig) -> Void in [
            { $0.axonSocketPath = "" },
            { $0.axonSocketPath = ""; $0.axonURL = "https://example.test:7420" },
            { $0.axonSocketPath = "/tmp/nx-forwarded.sock" },
        ] {
            let state = state(change)
            state.applyTmuxSnapshotsForTesting(answer())
            await look(state, times: 5)
            XCTAssertNil(state.axonNotice)
            XCTAssertNil(state.axonPause, "nothing to look for")
        }
    }

    func testAnAxonThatIsOnlySlowIsNotReported() async throws {
        let state = state()
        state.applyTmuxSnapshotsForTesting(answer())
        await state.lookForAxon()
        XCTAssertNil(state.axonNotice, "its program may just be replaced")
        try putProgram(at: ".local/bin/axon")
        // It takes up to 5 s to restart.
        await look(state, times: 4)
        XCTAssertNil(state.axonNotice)
        let server = try Server(socket)
        await state.lookForAxon()
        server.stop()
        await look(state, times: 4)
        XCTAssertNil(state.axonNotice, "it has answered, so this counts anew")
        await state.lookForAxon()
        XCTAssertNotNil(state.axonNotice)
    }

    func testALookThatEndsTooLateChangesNothing() async {
        let state = state()
        state.applyTmuxSnapshotsForTesting(answer())
        await state.lookForAxon()
        let last = Task { await state.lookForAxon() }
        await Task.yield()
        state.applyAxonUpdate(snapshots: answer(), windows: [:])
        await last.value
        XCTAssertNil(state.missingAxon)
    }

    func testItLooksOnlyWhileThatIsOfUse() async throws {
        let state = state()
        state.applyTmuxSnapshotsForTesting(answer([tmuxItem]))
        XCTAssertEqual(state.axonPause, .seconds(2))
        await look(state, times: 2)
        XCTAssertEqual(state.axonPause, .seconds(60), "in tmux, and without Axon")
        try putProgram(at: ".local/bin/axon")
        await state.lookForAxon()
        XCTAssertEqual(state.axonPause, .seconds(2))
        state.applyAxonUpdate(snapshots: answer(), windows: [:])
        XCTAssertNil(state.axonPause, "connected")
        state.applyAxonUpdate(snapshots: [], windows: [:])
        XCTAssertNotNil(state.axonPause, "gone again")
    }

    func testNobodyIsLookedForWhileNekoxIsNotInUse() async throws {
        let state = state()
        state.config.hosts[0].tmuxBin = "/nonexistent/tmux"
        var isInUse = false
        state.isInUse = { isInUse }
        state.startPollingLoop()
        defer { state.stopPollingLoop() }
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(state.missingAxon)
        isInUse = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await until("the notice") { state.missingAxon == .notInstalled }
    }

    // MARK: in the window

    func testTheNoticeGoesByItselfAsSoonAsAxonAnswers() async throws {
        executionTimeAllowance = 60
        var config = NekoxConfig.defaults(hostname: "MacBook")
        config.axonSocketPath = socket
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.hosts[0].tmuxBin = "/nonexistent/tmux"
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        main.appState.localAxon = looker
        main.appState.testedSocket = socket
        main.appState.isInUse = { true }
        addTeardownBlock { @MainActor in main.shutdown() }
        main.appState.startPollingLoop()
        try await until("the notice") { main.stageViewController.axonNotice == .notInstalled }

        let server = try Server(socket)
        defer { server.stop() }
        try await until("Axon") { main.appState.axonSnapshots.map(\.host.id) == ["macbook"] }
        XCTAssertNil(main.stageViewController.axonNotice)
        XCTAssertEqual(main.appState.projection.hostGroups.map(\.isReady), [true])
    }

    private func until(_ what: String, _ isDone: () -> Bool) async throws {
        for _ in 0 ..< 200 where !isDone() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(isDone(), "never came: \(what)")
    }

    // MARK: the address

    func testANewUserReachesTheAxonOfThisMac() throws {
        XCTAssertEqual(try ConfigStore.load(from: URL(filePath: "\(folder)/none.toml")).axonSocketPath, "~/.local/state/axon/axon.sock")
        XCTAssertEqual(try ConfigStore.parse(tomlString: "theme = \"auto\"").axonSocketPath, "~/.local/state/axon/axon.sock")
        XCTAssertEqual(try ConfigStore.parse(tomlString: "axon_url = \"https://example.test:7420\"").axonSocketPath, "")
        XCTAssertEqual(try ConfigStore.parse(tomlString: "axon_url = \"\"").axonSocketPath, "~/.local/state/axon/axon.sock")
        XCTAssertEqual(NekoxConfig.defaults().axonSocketPath, "", "tests start from this, and must not reach the Axon of the user")
    }

    func testAxonStaysOffOnceItIsTurnedOff() throws {
        let file = URL(filePath: "\(folder)/config.toml")
        let updated = try ConfigStore.update(in: file) { $0.theme = "dark" }
        XCTAssertEqual(updated.axonSocketPath, "~/.local/state/axon/axon.sock")
        try ConfigStore.update(in: file) { $0.axonSocketPath = "" }
        try ConfigStore.update(in: file) { $0.theme = "light" }
        XCTAssertFalse(try ConfigStore.load(from: file).isAxonConfigured)
    }

    // MARK: another address

    private let link = "nekox://pair?url=https%3A%2F%2Faxon.example%3A7420&token=fake&name=hub"
    private let remote = AxonEndpoint.remote(baseURL: URL(string: "https://axon.example:7420")!, token: "fake", deviceID: "", quicAddr: "", preferQuic: true)

    /// What Nekox and the button for a test connect to, for somebody who starts with `content` in the file.
    private func endpoints(_ content: String?, _ change: (SettingsViewModel) -> Void) async throws -> [AxonEndpoint?] {
        let file = URL(filePath: "\(folder)/config.toml")
        try? FileManager.default.removeItem(at: file)
        if let content { try content.write(to: file, atomically: true, encoding: .utf8) }
        let model = SettingsViewModel(config: try ConfigStore.load(from: file))
        change(model)
        var tested: AxonEndpoint?
        await model.testAxon {
            tested = $0
            return ""
        }
        let saved = try ConfigStore.update(in: file) { model.writeAxon(to: &$0) }
        model.sync(config: saved, activeSelection: .auto)
        // Once more, as somebody does who comes back to the page.
        let again = try ConfigStore.update(in: file) { model.writeAxon(to: &$0) }
        return [tested, AxonEndpoint.fromConfig(saved), AxonEndpoint.fromConfig(again), AxonEndpoint.fromConfig(try ConfigStore.load(from: file))]
    }

    func testAPairingLinkGoesBeforeTheAxonOfThisMac() async throws {
        for content in [nil, "theme = \"dark\"", "axon_socket_path = \"/tmp/nx-own.sock\""] {
            let found = try await endpoints(content) { XCTAssertNotNil($0.applyImportedPairingURI(link)) }
            XCTAssertEqual(found, [remote, remote, remote, remote], content ?? "no file")
        }
    }

    func testAnAddressGoesBeforeASocketThatNobodyWrote() async throws {
        let enter: (SettingsViewModel) -> Void = {
            $0.axonURL = " https://axon.example:7420 "
            $0.axonToken = "fake"
        }
        let implied = try await endpoints(nil, enter)
        XCTAssertEqual(implied, [remote, remote, remote, remote])
        // Also if it is the same path.
        for path in ["/tmp/nx-own.sock", NekoxConfig.defaultAxonSocketPath] {
            let own = AxonEndpoint.unixSocket(path: AxonEndpoint.expandTilde(path), token: "fake")
            let found = try await endpoints("axon_socket_path = \"\(path)\"", enter)
            XCTAssertEqual(found, [own, own, own, own])
        }
    }

    func testTheFieldsFollowTheFile() throws {
        // The file could not be read when Nekox started.
        let model = SettingsViewModel(config: .defaults())
        let file = URL(filePath: "\(folder)/config.toml")
        try "axon_url = \"https://axon.example:7420\"\naxon_token = \"fake\"\naxon_quic_addr = \"axon.example:7421\"\naxon_prefer_quic = false"
            .write(to: file, atomically: true, encoding: .utf8)
        var config = try ConfigStore.load(from: file)
        model.sync(config: config, activeSelection: .auto)
        XCTAssertEqual([model.axonSocketPath, model.axonURL, model.axonToken, model.axonQuicAddr], ["", "https://axon.example:7420", "fake", "axon.example:7421"])
        XCTAssertFalse(model.axonPreferQuic)
        model.sync(config: try ConfigStore.parse(tomlString: ""), activeSelection: .auto)
        XCTAssertEqual([model.axonSocketPath, model.axonURL], [NekoxConfig.defaultAxonSocketPath, ""])

        // Something else has changed, while the user types.
        config = model.config
        config.theme = "dark"
        model.axonURL = "https://half"
        model.sync(config: config, activeSelection: .auto)
        XCTAssertEqual(model.axonURL, "https://half")
    }
}

/// Answers every request with a host that has no windows.
private final class Server: @unchecked Sendable {
    private let fd: Int32
    private let isStopped = OSAllocatedUnfairLock(initialState: false)
    private let isOver = DispatchSemaphore(value: 0)

    init(_ path: String) throws {
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard fd >= 0, isBound == 0, listen(fd, 16) == 0 else { throw POSIXError(.EIO) }
        let topology = AxonTopologyResponse(latestSeq: 1, hosts: [AxonHostSummary(id: "macbook", online: true, snapshotComplete: true)])
        let body = String(decoding: try JSONEncoder().encode(topology), as: UTF8.self)
        let answer = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
        let (fd, isStopped, isOver) = (fd, isStopped, isOver)
        Thread.detachNewThread {
            // Looks up every time, because closing a socket does not wake up who waits for it.
            while !isStopped.withLock({ $0 }) {
                var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&waiting, 1, 50) > 0 else { continue }
                let one = accept(fd, nil, nil)
                guard one >= 0 else { continue }
                var on: Int32 = 1
                setsockopt(one, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var request = [UInt8](repeating: 0, count: 8192)
                if read(one, &request, request.count) > 0 { answer.withUnsafeBytes { _ = write(one, $0.baseAddress, $0.count) } }
                close(one)
            }
            close(fd)
            isOver.signal()
        }
    }

    func stop() {
        isStopped.withLock { $0 = true }
        isOver.wait()
    }
}
