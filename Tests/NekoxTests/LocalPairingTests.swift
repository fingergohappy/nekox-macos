import AppKit
@testable import Nekox
import XCTest

/// `axon pair`, played by scripts.
@MainActor
final class LocalPairingTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pairing-\(UUID().uuidString)")
    private static let link = "nekox://pair?url=https%3A%2F%2Fa.example&token=t&name=a"
    private static let payload = PairingPayload(url: "https://a.example", token: "t", name: "a")

    override func setUp() async throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDown() async throws {
        for pid in pids { kill(pid, SIGKILL) }
        try FileManager.default.removeItem(at: folder)
    }

    /// Notes its process, and says so if another one still runs.
    private func axon(_ body: String) throws -> String {
        let file = folder.appendingPathComponent("axon"), notes = folder.path
        let script = """
        #!/bin/sh
        for p in $(cat '\(notes)/pids' 2>/dev/null); do kill -0 $p 2>/dev/null && echo $p >> '\(notes)/overlaps'; done
        echo $$ >> '\(notes)/pids'
        \(body)
        """
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private var pids: [pid_t] { lines("pids").compactMap { pid_t($0) } }
    private var alive: Int { pids.filter { kill($0, 0) == 0 }.count }

    private func wait(_ what: String, for seconds: Double = 5, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("still waiting: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - The program

    func testItsAnswer() async throws {
        var found = await PairingURIHelper.runPairing(try axon("echo '\(Self.link)'; echo 'a warning' >&2"), ["pair"])
        XCTAssertEqual(found, .success(Self.payload))
        found = await PairingURIHelper.runPairing(try axon("echo 'Error: pair requires public_url or --url' >&2; exit 1"), ["pair"])
        XCTAssertEqual(found, .failure(.said("pair requires public_url or --url")))
        for silent in ["exit 1", "echo nothing useful", "echo 'Error: bad link NEKOX://PAIR?URL=x&TOKEN=y' >&2; exit 1"] {
            found = await PairingURIHelper.runPairing(try axon(silent), ["pair"])
            XCTAssertEqual(found, .failure(.silent), silent)
        }
        found = await PairingURIHelper.runPairing(folder.path + "/none", ["pair"])
        guard case .failure(.said) = found else { return XCTFail("\(found)") }
    }

    func testMoreThanAPipeHoldsDoesNotStopIt() async throws {
        let flood = "head -c 400000 /dev/zero | tr '\\0' x"
        let found = await PairingURIHelper.runPairing(try axon("\(flood) >&2; echo '\(Self.link)'; \(flood); \(flood) >&2"), ["pair"])
        XCTAssertEqual(found, .success(Self.payload))

        let output = try await CommandRun.run(try axon("\(flood); \(flood) >&2; exit 3"), [], timeout: 10, limit: 1000)
        XCTAssertEqual(output.status, 3)
        XCTAssertEqual([output.text.count, output.errors.count], [1000, 1000])
    }

    func testOneThatDoesNotEndIsEnded() async throws {
        for body in ["exec sleep 60", "trap '' TERM; while :; do :; done", "exec yes"] {
            let start = ContinuousClock.now
            let found = await PairingURIHelper.runPairing(try axon(body), ["pair"], timeout: 0.4)
            XCTAssertEqual(found, .failure(.timedOut), body)
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(3), body)
            XCTAssertEqual(alive, 0, body)
        }
    }

    func testWhatItLeavesBehindDoesNotHoldTheAnswer() async throws {
        let start = ContinuousClock.now
        let found = await PairingURIHelper.runPairing(try axon("sleep 4 & echo '\(Self.link)'"), ["pair"])
        XCTAssertEqual(found, .success(Self.payload))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
    }

    func testACanceledOneIsGoneWhenItReturns() async throws {
        let path = try axon("exec sleep 60")
        let task = Task { await PairingURIHelper.runPairing(path, ["pair"]) }
        try await wait("start") { alive == 1 }
        task.cancel()
        _ = await task.value
        XCTAssertEqual(alive, 0)

        let early = Task { await PairingURIHelper.runPairing(path, ["pair"]) }
        early.cancel()
        _ = await early.value
        XCTAssertEqual(alive, 0)
    }

    // MARK: - Its reason

    func testAReasonIsOneShortLine() {
        XCTAssertEqual(PairingURIHelper.reason(in: "\nError: read config\n\nCaused by:\n    No such file\n"), "read config: No such file")
        XCTAssertNil(PairingURIHelper.reason(in: " \n"))
        XCTAssertEqual(PairingURIHelper.reason(in: String(repeating: "a word ", count: 90))?.count, 200)
        XCTAssertEqual(
            PairingURIHelper.reason(in: "TOML parse error at line 3, column 9\n  |\n3 | auth_tokn hunter\n  |         ^\nexpected `=`"),
            "TOML parse error at line 3, column 9: expected `=`"
        )
    }

    func testTheNameOfAFieldIsNoSecret() {
        for text in [
            "pair requires public_url or --url",
            "pair requires auth_token",
            "a phone needs an auth_token to get in, and there is none. Run `axon pair` in a terminal, or `axon pair --address <LAN or Tailscale IP of this machine>`, and Axon makes one.\nBy hand: add auth_token = \"<long random text>\" at the top of /Users/somebody/.config/axon/config.toml, then run axon service restart",
            "Axon listens on 127.0.0.1:7420 only, and public_url is not set, so a phone does not know the way in. Run `axon pair` in a terminal to choose an address, or name one of this machine: axon pair --address 192.168.1.20\nIf a proxy leads here, add its address at the top of /Users/somebody/.config/axon/config.toml: public_url = \"https://axon.example.com\"",
            "with tls_cert the phone needs the name that is in the certificate. Add it at the top of /etc/axon.toml: public_url = \"https://<name>:7420\"",
            "nothing was saved in /Users/somebody/.config/axon/config.toml\n\nCaused by:\n    it is read-only. Make it writable, or add this yourself: auth_token, public_url",
            "this machine has no LAN or Tailscale address. Install Tailscale here and on the phone, then run axon pair again",
            "unexpected argument, usage: axon pair [--token <TOKEN>]",
        ] {
            XCTAssertNotNil(PairingURIHelper.reason(in: "Error: " + text), text)
        }
    }

    func testWhatLooksLikeALinkOrATokenIsNotShown() {
        for text in [
            "bad link siligo://pair?url=x", "bad link NEKOX://PAIR?url=x", "bad link NekoX:\n//pair", "bad link nek\n  ox://pair", "see other://pair?x",
            "bad link siligo:\n  //pair",
            "auth_token=abc", "auth_token = \"abc\"", "AUTH_TOKEN = abc", "auth_token =\n  abc", "auth_to\nken = abc", "{\"token\": \"abc\"}", "token: abc",
            "the token 3f2a9c is wrong", "the token\n3f2a9c", "token `correcthorsebatterystaple` is wrong", "client_secret=x", "the secret: x",
            "Authorization: Bearer abc", "authorization: BEARER\nabc", "invalid 3f2a9c7be01d4c55a1b2c3d4e5f60718", "invalid 3f2a9c7be01d4c\n55a1b2c3d4e5f60718",
            "cannot reach https://me:pw@host.example",
        ] {
            XCTAssertNil(PairingURIHelper.reason(in: "Error: " + text), text)
        }
    }

    // MARK: - The page

    func testAFailureIsToldWithoutAClick() async throws {
        let model = SettingsViewModel(config: .defaults())
        var answer: Result<PairingPayload, PairingFailure> = .failure(.said("pair requires auth_token"))
        model.findLocalPairing = { answer }
        func ask(silent: Bool) async throws {
            model.loadLocalPairing(silent: silent)
            XCTAssertTrue(model.isLoadingLocalPairing)
            try await wait("answer") { !model.isLoadingLocalPairing }
        }
        try await ask(silent: true)
        XCTAssertEqual(model.errorMessage?.hasSuffix("pair requires auth_token"), true)
        model.leavePhonePage()
        XCTAssertNil(model.errorMessage)
        model.errorMessage = "another"
        model.leavePhonePage()
        XCTAssertEqual(model.errorMessage, "another")

        for failure in [PairingFailure.silent, .timedOut] {
            answer = .failure(failure)
            try await ask(silent: true)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertNotEqual(model.errorMessage, "another")
        }

        // A port that is not in the answer goes.
        model.pairingQuicPort = "7999"
        answer = .success(Self.payload)
        try await ask(silent: true)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.statusMessage)
        XCTAssertEqual([model.pairingURL, model.pairingToken, model.pairingName, model.pairingQuicPort], ["https://a.example", "t", "a", ""])
        try await ask(silent: false)
        XCTAssertNotNil(model.statusMessage)
    }

    func testThePageAndTheButtonShareOne() async throws {
        let model = SettingsViewModel(config: .defaults())
        let path = try axon("sleep 0.3; echo '\(Self.link)'")
        model.findLocalPairing = { await PairingURIHelper.runPairing(path, ["pair"]) }
        model.enterPhonePage()
        model.loadLocalPairing(silent: false)
        model.enterPhonePage()
        try await wait("answer") { !model.isLoadingLocalPairing }
        XCTAssertEqual(pids.count, 1)
        XCTAssertNotNil(model.statusMessage, "the click is answered")
    }

    func testTenVisitsLeaveNothingBehind() async throws {
        let model = SettingsViewModel(config: .defaults())
        // It does not go at once, so the next visit comes before that.
        let path = try axon("trap 'sleep 0.1; exit 1' TERM; while :; do sleep 0.02; done")
        model.findLocalPairing = { await PairingURIHelper.runPairing(path, ["pair"]) }
        for visit in 1 ... 10 {
            model.enterPhonePage()
            XCTAssertTrue(model.isLoadingLocalPairing)
            if visit % 2 == 0 {
                let before = pids.count
                try await wait("start \(visit)") { pids.count > before }
            }
            XCTAssertLessThanOrEqual(alive, 1)
            model.leavePhonePage()
            XCTAssertFalse(model.isLoadingLocalPairing)
            model.errorMessage = "of another page"
        }
        try await wait("end") { alive == 0 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(alive, 0)
        XCTAssertGreaterThanOrEqual(pids.count, 5)
        XCTAssertEqual(lines("overlaps"), [])
        XCTAssertEqual(model.errorMessage, "of another page")
        XCTAssertFalse(model.isLoadingLocalPairing)
    }

    func testTheWindowStartsAndEndsIt() async throws {
        let model = SettingsViewModel(initialTab: .appearance, config: .defaults())
        var begun = 0, ended = 0
        model.findLocalPairing = {
            begun += 1
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            ended += 1
            return .failure(.said("late"))
        }
        let controller = SettingsWindowController(
            model: model, onSelectTheme: { _ in }, onUpdateConfig: { _ in }, onOpenConfigFile: {}, onRevealConfigFile: {}
        )
        defer { controller.close() }
        controller.present(relativeTo: nil, appearance: nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(begun, 0)

        model.selectedTab = .phone
        try await wait("page") { begun == 1 }
        model.selectedTab = .appearance
        try await wait("leaving it") { ended == 1 }
        model.selectedTab = .phone
        try await wait("page again") { begun == 2 }
        controller.window?.close()
        try await wait("closing the window") { ended == 2 }
        controller.present(relativeTo: nil, appearance: nil)
        try await wait("opening it on the same page") { begun == 3 }
        controller.window?.close()
        try await wait("closing it again") { ended == 3 }
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoadingLocalPairing)
    }
}
