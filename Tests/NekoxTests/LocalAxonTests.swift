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
        return state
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
        try FileManager.default.createDirectory(atPath: "\(folder)/Library/LaunchAgents", withIntermediateDirectories: true)
        let agent = try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": [program, "daemon"]], format: .xml, options: 0)
        try agent.write(to: URL(filePath: "\(folder)/Library/LaunchAgents/com.axon.daemon.plist"))
        XCTAssertEqual(looker.program(), program)
        try FileManager.default.removeItem(atPath: program)
        XCTAssertNil(looker.program(), "the service is left over, but the program is gone")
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
        await state.lookForAxon()
        XCTAssertNil(state.axonNotice, "whether there is tmux is not known yet")
        state.applyTmuxSnapshotsForTesting(answer())
        XCTAssertEqual(state.axonNotice, .notInstalled)
        XCTAssertEqual(state.projection.hostGroups.map(\.isReady), [false])
    }

    func testWhoWorksInTmuxIsLeftAlone() async {
        let state = state()
        state.applyTmuxSnapshotsForTesting(answer([tmuxItem]))
        await state.lookForAxon()
        XCTAssertNil(state.axonNotice)
        XCTAssertEqual(state.projection.hostGroups.map(\.isReady), [true])
    }

    func testWhoHasOnlyOtherHostsIsLeftAlone() async throws {
        let state = state { $0.hosts.append(HostConfig(id: "linux", label: "linux", local: false, ssh: "linux", tmuxBin: "tmux")) }
        state.applyTmuxSnapshotsForTesting(answer())
        await state.lookForAxon()
        XCTAssertNil(state.axonNotice)
        // With the program on this Mac it is no longer somebody who has no use for it.
        try putProgram(at: ".local/bin/axon")
        await state.lookForAxon()
        await state.lookForAxon()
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
            await state.lookForAxon()
            XCTAssertNil(state.axonNotice)
        }
    }

    func testAnAxonThatIsOnlySlowIsNotReported() async throws {
        try putProgram(at: ".local/bin/axon")
        let state = state()
        state.applyTmuxSnapshotsForTesting(answer())
        await state.lookForAxon()
        XCTAssertNil(state.axonNotice)
        let server = try Server(socket)
        await state.lookForAxon()
        XCTAssertNil(state.axonNotice)
        server.stop()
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
        addTeardownBlock { @MainActor in main.shutdown() }
        main.appState.startPollingLoop()
        try await until("the notice") { main.stageViewController.axonNotice == .notInstalled }

        let server = try Server(socket)
        try await until("Axon") { main.appState.axonSnapshots.map(\.host.id) == ["macbook"] }
        XCTAssertNil(main.stageViewController.axonNotice)
        XCTAssertEqual(main.appState.projection.hostGroups.map(\.isReady), [true])
        server.stop()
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
