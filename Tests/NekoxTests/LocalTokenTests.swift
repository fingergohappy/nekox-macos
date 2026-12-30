import AppKit
@testable import Nekox
import os
import XCTest

/// The token of the Axon of this Mac. The home, the Axon and the tokens are made up: nothing here reads the config of the user.
@MainActor
final class LocalTokenTests: XCTestCase {
    private var home = ""
    private var socket: String { "\(home)/.local/state/axon/axon.sock" }
    private var axonConfig: String { "\(home)/.config/axon/config.toml" }
    private let first = "made-up-first", second = "made-up-second", users = "made-up-by-the-user"
    private let before = LocalAxon.own.withLock { $0 }
    private var servers: [Doorman] = []

    override func setUp() async throws {
        // The path of a socket has to be short.
        home = "/tmp/nx-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: (socket as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let home = home
        LocalAxon.own.withLock { $0 = LocalAxon(home: home, searchPath: "", systemFolders: []) }
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        servers = []
        let before = before
        LocalAxon.own.withLock { $0 = before }
        try? FileManager.default.removeItem(atPath: home)
    }

    private func serve(_ token: String, at path: String? = nil) throws -> Doorman {
        let server = try Doorman(path ?? socket, token: token)
        servers.append(server)
        return server
    }

    private func write(_ text: String, to path: String? = nil) throws {
        let path = path ?? axonConfig
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func putService(_ arguments: [String], environment: [String: String] = [:], label: String = "com.axon.daemon") throws {
        let folder = "\(home)/Library/LaunchAgents"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let agent: [String: Any] = ["Label": label, "ProgramArguments": ["/opt/axon"] + arguments, "EnvironmentVariables": environment]
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: URL(filePath: "\(folder)/com.axon.daemon.plist"))
    }

    /// As for somebody who has no config of Nekox. Only the home is another one.
    private func config(_ change: (inout NekoxConfig) -> Void = { _ in }) throws -> NekoxConfig {
        var config = try ConfigStore.parse(tomlString: "", hostname: "MacBook")
        config.axonSocketPath = socket
        change(&config)
        return config
    }

    private func client(_ config: NekoxConfig, environment: [String: String] = [:]) throws -> AxonControlClient {
        AxonControlClient(endpoint: try XCTUnwrap(AxonEndpoint.fromConfig(config, environment: environment)))
    }

    private func isLetIn(_ client: AxonControlClient) async -> Bool {
        do {
            _ = try await client.fetchTopology()
            return true
        } catch {
            for text in ["\(error)", error.localizedDescription, AxonControlClient.extractServerErrorMessage(from: error)] {
                for token in [first, second, users] { XCTAssertFalse(text.contains(token), "a token in an error") }
            }
            return false
        }
    }

    private func until(_ what: String, _ isDone: () -> Bool) async throws {
        for _ in 0 ..< 200 where !isDone() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(isDone(), "never came: \(what)")
    }

    // MARK: the token

    func testTheTokenThatAxonHasIsUsed() async throws {
        let server = try serve(first)
        try write("node_id = \"mac\"\nauth_token = \"\(first)\" # mine\n")
        let client = try client(try config())
        let isIn = await isLetIn(client)
        XCTAssertTrue(isIn)
        // Voice asks the same way.
        let voice = try await client.voiceConfig()
        XCTAssertEqual(voice.geminiLiveModel, "made-up-model")
        XCTAssertEqual(server.seen.map(\.token), [first, first])
    }

    func testATokenThatComesLaterAndOneThatChanges() async throws {
        let server = try serve("")
        // The same connection all the time: Nekox stays open while the user runs `axon pair`.
        let client = try client(try config())
        var isIn = await isLetIn(client)
        XCTAssertTrue(isIn, "nobody has asked for a token yet")
        for token in [first, second] {
            server.token = token
            isIn = await isLetIn(client)
            XCTAssertFalse(isIn)
            try write("auth_token = \"\(token)\"")
            isIn = await isLetIn(client)
            XCTAssertTrue(isIn)
        }
    }

    func testAConfigThatCannotBeUsedGivesNoToken() async throws {
        _ = try serve(first)
        let client = try client(try config())
        let look: (String) async -> Void = { what in
            let isIn = await self.isLetIn(client)
            XCTAssertFalse(isIn, what)
            XCTAssertEqual(LocalAxon.own.withLock { $0 }.notice(socket: self.socket), .refused, what)
        }
        await look("no file")
        for text in ["auth_token = \"\(first)", "auth_token = 7", "auth_token = \"\"", "[auth_token]", "auth_token = \"\(first)\\r\\nX: y\""] {
            try write(text)
            await look(text)
        }
        try write("auth_token = \"\(first)\"")
        let isIn = await isLetIn(client)
        XCTAssertTrue(isIn, "to be sure that the rest would do")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: axonConfig)
        await look("not readable")
        try FileManager.default.removeItem(atPath: axonConfig)
        try FileManager.default.createDirectory(atPath: axonConfig, withIntermediateDirectories: true)
        await look("a folder")
    }

    func testTheConfigIsWhereAxonFindsIt() async throws {
        _ = try serve(first)
        let client = try client(try config())
        try write("auth_token = \"\(second)\"")
        try write("auth_token = \"\(first)\"", to: "\(home)/own dir/axon.toml")
        let own = "\(home)/own dir/axon.toml"
        var isIn = await isLetIn(client)
        XCTAssertFalse(isIn, "without a service it is the usual one")
        for (arguments, environment) in [
            (["daemon", "--config", own], [:]), (["--config=\(own)", "daemon"], [:]), (["daemon", "--config", "~/own dir/axon.toml"], [:]),
            (["daemon"], ["AXON_CONFIG": own]), (["daemon", "--config", own], ["AXON_CONFIG": axonConfig]),
        ] as [([String], [String: String])] {
            try putService(arguments, environment: environment)
            isIn = await isLetIn(client)
            XCTAssertTrue(isIn, "\(arguments) \(environment)")
        }
        try putService(["daemon", "--config", own], label: "com.example.other")
        isIn = await isLetIn(client)
        XCTAssertFalse(isIn, "the service of somebody else")
        // The daemon does not start without the file that it is told to read.
        try write("auth_token = \"\(first)\"")
        for arguments in [["daemon", "--config", "\(home)/none.toml"], ["daemon", "--config"]] {
            try putService(arguments)
            isIn = await isLetIn(client)
            XCTAssertEqual(isIn, arguments.count == 2, "\(arguments)")
        }
    }

    func testTheConfigOfAnAxonWithAnotherSocketIsNotUsed() async throws {
        _ = try serve(first)
        let client = try client(try config())
        for (path, expected) in [("~/other.sock", false), ("~/.local/state/axon/axon.sock", true), (socket, true)] {
            try write("unix_socket = \"\(path)\"\nauth_token = \"\(first)\"")
            let isIn = await isLetIn(client)
            XCTAssertEqual(isIn, expected, path)
        }
    }

    func testWhatTheUserHasEnteredGoesFirst() async throws {
        let server = try serve(first)
        try write("auth_token = \"\(first)\"")
        var isIn = await isLetIn(try client(try config { $0.axonToken = users }))
        XCTAssertFalse(isIn)
        isIn = await isLetIn(try client(try config(), environment: ["AXON_TOKEN": users]))
        XCTAssertFalse(isIn)
        XCTAssertEqual(server.seen.map(\.token), [users, users])
        XCTAssertEqual(LocalAxon.own.withLock { $0 }.notice(socket: socket, token: users), .refused)
        server.token = users
        XCTAssertNil(LocalAxon.own.withLock { $0 }.notice(socket: socket, token: users))
    }

    func testNobodyElseGetsIt() async throws {
        try write("auth_token = \"\(first)\"")
        let other = "\(home)/other.sock"
        let server = try serve("", at: other)
        let own = try client(try config { $0.axonSocketPath = other })
        let isIn = await isLetIn(own)
        XCTAssertTrue(isIn)
        _ = try await AxonDesktopSocket(path: other).isSupported()
        XCTAssertEqual(server.seen.map(\.token), ["", ""])

        // Another host, also if it is this one by its address.
        Remote.seen.withLock { $0 = [] }
        let setup = URLSessionConfiguration.ephemeral
        setup.protocolClasses = [Remote.self]
        for address in ["https://axon.example:7420", "http://127.0.0.1:7420", "http://localhost:7420"] {
            let remote = try config { $0.axonSocketPath = ""; $0.axonURL = address }
            let endpoint = try XCTUnwrap(AxonEndpoint.fromConfig(remote, environment: [:]))
            _ = try? await AxonControlClient(endpoint: endpoint, session: URLSession(configuration: setup)).fetchTopology()
        }
        XCTAssertEqual(Remote.seen.withLock { $0 }, [nil, nil, nil])
    }

    /// Somebody can have put something else in the place of the socket.
    func testOnlyASocketOfTheUserGetsIt() async throws {
        try write("auth_token = \"\(first)\"")
        let local = LocalAxon.own.withLock { $0 }
        XCTAssertEqual(local.headers(socket: socket, token: ""), [:], "nothing there")

        let elsewhere = "\(home)/elsewhere.sock"
        let server = try serve("", at: elsewhere)
        try FileManager.default.createSymbolicLink(atPath: socket, withDestinationPath: elsewhere)
        let isIn = await isLetIn(try client(try config()))
        XCTAssertTrue(isIn)
        _ = try await AxonDesktopSocket(path: socket).isSupported()
        XCTAssertNil(local.notice(socket: socket))
        XCTAssertEqual(server.seen.map(\.token), ["", "", ""], "a link")
        XCTAssertEqual(local.headers(socket: socket, token: users), ["Authorization": "Bearer \(users)"], "what the user has entered is not held back")

        try FileManager.default.removeItem(atPath: socket)
        try write("", to: socket)
        XCTAssertEqual(local.headers(socket: socket, token: ""), [:], "a plain file")

        try FileManager.default.removeItem(atPath: socket)
        _ = try serve(first)
        XCTAssertEqual(local.headers(socket: socket, token: ""), ["Authorization": "Bearer \(first)"], "to be sure that the rest would do")
    }

    /// Axon waits 3 seconds for a host that sleeps, if it is asked for all of them.
    func testNobodyWaitsForTheOtherHosts() async throws {
        let server = try serve(first)
        server.hasSleepingPeer = true
        try write("auth_token = \"\(first)\"")
        let local = LocalAxon.own.withLock { $0 }, clock = ContinuousClock()
        var start = clock.now
        XCTAssertNil(local.notice(socket: socket))
        XCTAssertLessThan(clock.now - start, .seconds(1), "the notice")
        let model = SettingsViewModel(config: try config())
        start = clock.now
        await model.testAxon()
        XCTAssertLessThan(clock.now - start, .seconds(1), "the settings")
        XCTAssertEqual(model.axonTestStatus, .connected("v9.9.9 · seq=1"))
        // It is still the token that decides.
        server.token = second
        XCTAssertEqual(local.notice(socket: socket), .refused)
        await model.testAxon()
        guard case .failed = model.axonTestStatus else { return XCTFail("\(model.axonTestStatus)") }
    }

    func testDesktopControlHasItToo() async throws {
        let server = try serve(first)
        try write("auth_token = \"\(first)\"")
        let link = AxonDesktopSocket(config: try config())
        _ = try await link.isSupported()
        XCTAssertEqual(server.seen.map(\.token), [first])
        // The adapter compares it to know whether something has changed, so it must not have the token in it.
        try write("auth_token = \"\(second)\"")
        XCTAssertEqual(link, AxonDesktopSocket(config: try config()))
        XCTAssertFalse("\(link)".contains(first))
        _ = try await link.isSupported()
        XCTAssertEqual(server.seen.map(\.token), [first, second])
    }

    // MARK: the settings

    func testTheTestInTheSettingsTellsTheTruth() async throws {
        let server = try serve(first)
        let model = SettingsViewModel(config: try config())
        await model.testAxon()
        guard case let .failed(text) = model.axonTestStatus else { return XCTFail("\(model.axonTestStatus)") }
        XCTAssertFalse(text.contains("401"), text)
        try write("auth_token = \"\(first)\"")
        await model.testAxon()
        XCTAssertEqual(model.axonTestStatus, .connected("v9.9.9 · seq=1"))
        // It is neither in the field nor in the file.
        XCTAssertEqual([model.axonToken, model.pairingToken], ["", ""])
        let file = URL(filePath: "\(home)/nekox.toml")
        try ConfigStore.update(in: file) { model.writeAxon(to: &$0) }
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(first))
        server.token = second
        await model.testAxon()
        guard case let .failed(again) = model.axonTestStatus else { return XCTFail("\(model.axonTestStatus)") }
        for token in [first, second] { XCTAssertFalse(again.contains(token)) }
    }

    // MARK: in the window

    private func window(_ change: (inout NekoxConfig) -> Void = { _ in }) throws -> MainWindowController {
        let main = MainWindowController(config: try config {
            $0.disableNotifications = true
            $0.muteMobilePushWhenDesktopActive = false
            $0.hosts[0].tmuxBin = "/nonexistent/tmux"
            change(&$0)
        }, hiddenStore: HiddenStore(fileURL: nil))
        main.appState.localAxon = LocalAxon.own.withLock { $0 }
        main.appState.testedSocket = socket
        main.appState.isInUse = { true }
        addTeardownBlock { @MainActor in main.shutdown() }
        main.appState.startPollingLoop()
        return main
    }

    func testARefusalIsShownAndGoesWithTheRightToken() async throws {
        executionTimeAllowance = 60
        let server = try serve(first)
        let main = try window()
        try await until("the notice") { main.stageViewController.axonNotice == .refused }
        XCTAssertNil(AxonNotice.refused.command())
        XCTAssertEqual(main.appState.projection.hostGroups.map(\.isReady), [false])
        main.stageViewController.onOpenAxonSettings?()
        XCTAssertEqual(main.settingsViewModel?.selectedTab, .hosts)

        // As `axon pair` does, while Nekox is open.
        try write("auth_token = \"\(first)\"")
        try await until("Axon") { main.appState.axonSnapshots.map(\.host.id) == ["macbook"] }
        XCTAssertNil(main.stageViewController.axonNotice)
        XCTAssertEqual(main.appState.config.axonToken, "")
        try await until("the events") { server.seen.contains { $0.token == first && $0.path.hasPrefix("/v1/ws?") } }
    }

    /// Only for the eye: TEST_RUNNER_NEKOX_SHOTS names the folder.
    func testShots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["NEKOX_SHOTS"] else { throw XCTSkip("no folder for the pictures") }
        executionTimeAllowance = 120
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        let server = try serve(first)
        for (theme, name) in [("crisp-light", "light"), ("crisp-dark", "dark")] {
            for (language, code) in [(AppLanguage.zhHans, "zh"), (.en, "en")] {
                server.token = first
                let main = try window { $0.theme = theme; $0.language = language.rawValue }
                try await until("the notice") { main.stageViewController.axonNotice == .refused }
                try await shoot(main, "\(folder)/refused-\(name)-\(code).png")
                server.token = ""
                try await until("Axon") { !main.appState.axonSnapshots.isEmpty }
                try await shoot(main, "\(folder)/empty-\(name)-\(code).png")
            }
        }
    }

    private func shoot(_ main: MainWindowController, _ path: String) async throws {
        let window = try XCTUnwrap(main.window)
        window.setContentSize(NSSize(width: 1100, height: 680))
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(600))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: path))
    }
}

/// Nobody is there. It only notes who is asked with which token.
private final class Remote: URLProtocol, @unchecked Sendable {
    static let seen = OSAllocatedUnfairLock<[String?]>(initialState: [])
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "Authorization")
        Self.seen.withLock { $0.append(token) }
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
    override func stopLoading() {}
}

/// An Axon with one host and no windows. As the real one it tells everybody about its health, and the rest only who has the token.
private final class Doorman: @unchecked Sendable {
    private struct State {
        var token = ""
        var seen: [(path: String, token: String)] = []
        var hasSleepingPeer = false
        var isStopped = false
    }

    private let fd: Int32
    private let state: OSAllocatedUnfairLock<State>
    private let isOver = DispatchSemaphore(value: 0)

    var token: String {
        get { state.withLock { $0.token } }
        set { state.withLock { $0.token = newValue } }
    }
    var hasSleepingPeer: Bool {
        get { state.withLock { $0.hasSleepingPeer } }
        set { state.withLock { $0.hasSleepingPeer = newValue } }
    }
    /// What was asked for, and with which token.
    var seen: [(path: String, token: String)] { state.withLock { $0.seen } }

    init(_ path: String, token: String) throws {
        state = OSAllocatedUnfairLock(initialState: State(token: token))
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard fd >= 0, isBound == 0, listen(fd, 16) == 0 else { throw POSIXError(.EIO) }
        let topology = AxonTopologyResponse(latestSeq: 1, hosts: [AxonHostSummary(id: "macbook", online: true, snapshotComplete: true)])
        let hosts = String(decoding: try JSONEncoder().encode(topology), as: UTF8.self)
        let answers = [
            "/v1/health": #"{"ok":true,"version":"9.9.9","protocolVersion":1,"latestSeq":1}"#,
            "/v1/topology": hosts,
            "/v1/topology?local=1": hosts,
            "/v1/voice/config": #"{"geminiLiveModel":"made-up-model"}"#,
        ]
        let (fd, state, isOver) = (fd, state, isOver)
        Thread.detachNewThread {
            // Looks up every time, because closing a socket does not wake up who waits for it.
            while !state.withLock({ $0.isStopped }) {
                var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&waiting, 1, 50) > 0 else { continue }
                let one = accept(fd, nil, nil)
                guard one >= 0 else { continue }
                var on: Int32 = 1
                setsockopt(one, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var bytes = [UInt8](repeating: 0, count: 8192)
                let count = read(one, &bytes, bytes.count)
                if count > 0 {
                    let lines = String(decoding: bytes[..<count], as: UTF8.self).components(separatedBy: "\r\n")
                    let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let prefix = "Authorization: Bearer "
                    let given = lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) } ?? ""
                    let isIn = state.withLock { state in
                        state.seen.append((path, given))
                        return state.token.isEmpty || state.token == given
                    }
                    if isIn, path == "/v1/topology", state.withLock({ $0.hasSleepingPeer }) { sleep(3) }
                    let (status, body) = path != "/v1/health" && !isIn
                        ? ("401 Unauthorized", #"{"error":{"code":"unauthorized","message":"unauthorized"}}"#)
                        : answers[path].map { ("200 OK", $0) } ?? ("404 Not Found", "")
                    let answer = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
                    answer.withUnsafeBytes { _ = write(one, $0.baseAddress, $0.count) }
                }
                close(one)
            }
            close(fd)
            isOver.signal()
        }
    }

    func stop() {
        state.withLock { $0.isStopped = true }
        isOver.wait()
    }
}
