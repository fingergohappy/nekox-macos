@testable import Nekox
import XCTest

/// Sparkle without Sparkle.
@MainActor
final class PretendApp: AppUpdating {
    var version = "0.5.0"
    var build = "700"
    var canUpdate = true
    var phase = AppUpdatePhase.idle { didSet { onChange() } }
    var onChange: () -> Void = {}
    var release: Result<AppRelease?, UpdateFailure> = .success(nil)
    var log: (String) -> Void = { _ in }

    func newest() async throws -> AppRelease? { log("look nekox"); return try release.get() }
    func install() { log("install nekox"); phase = .downloading(0) }
    func reopen() { log("reopen") }
}

/// Machines with Axon, and what has been asked of them.
@MainActor
final class UpdatesWorld {
    var machines: [Updates.Machine] = []
    var versions: [String: String] = [:]
    /// What each one answers, one after the other. The last one stays.
    var answers: [String: [Result<AxonInstall, UpdateFailure>]] = [:]
    var newest: Result<String, UpdateFailure> = .success("0.6.0")
    var log: [String] = []
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    /// The seconds of a test do not take any time.
    var pause: (Duration) async throws -> Void = { _ in await Task.yield() }
    var onInstall: (String) async -> Void = { _ in }
    let app = PretendApp()
    let defaults: UserDefaults

    init(_ name: String) {
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        app.log = { [weak self] in self?.log.append($0) }
    }

    func add(_ id: String, _ version: String = "0.5.0", kind: String = "own", local: Bool = false, isOnline: Bool = true) {
        machines.append(.init(host: HostConfig(id: id, label: id, local: local), isOnline: isOnline))
        if isOnline { answers[id] = [.success(AxonInstall(version: version, kind: kind))] }
        versions[id] = version
    }

    private func answer(_ id: String) throws -> AxonInstall {
        guard let next = answers[id]?.first else { throw UpdateFailure(.network) }
        if answers[id]!.count > 1 { answers[id]!.removeFirst() }
        return try next.get()
    }

    func updates() -> Updates {
        Updates(parts: .init(
            machines: { self.machines }, versions: { self.versions }, install: { id in
                let answer = Result { try self.answer(id) }
                await self.onInstall(id)
                return try answer.get()
            },
            start: { self.log.append("update \($0)"); return try self.answer($0) },
            newestAxon: { self.log.append("look axon"); return try self.newest.get() },
            pause: { self.now += Double($0.components.seconds); try await self.pause($0) }, now: { self.now }
        ), app: app, defaults: defaults)
    }
}

@MainActor
final class UpdatesTests: XCTestCase {
    private func world() -> UpdatesWorld { UpdatesWorld("nekox-updates-\(name.filter { $0.isLetter })") }

    private func install(_ version: String, _ stage: String, reason: String? = nil) -> Result<AxonInstall, UpdateFailure> {
        .success(AxonInstall(version: version, kind: "own", update: .init(stage: stage, version: "0.6.0", reason: reason)))
    }

    private func eventually(_ what: String, _ isTrue: () -> Bool) async throws {
        for _ in 0 ..< 500 where !isTrue() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue(), what)
    }

    private func states(_ updates: Updates) -> [String: Updates.State] {
        Dictionary(uniqueKeysWithValues: updates.rows.map { ($0.name, $0.state) })
    }

    func testOnlyAHigherVersionIsNewer() {
        XCTAssertTrue(ReleaseVersion.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(ReleaseVersion.isNewer("0.5.0", than: "0.5.0-rc1"))
        XCTAssertTrue(ReleaseVersion.isNewer("0.5.1", than: "0.5.0+own"))
        for running in ["0.5.0", "0.5.0+own", "0.5.1", "1.0.0", "0.6.0-rc1", "", "what"] { XCTAssertFalse(ReleaseVersion.isNewer("0.5.0", than: running), running) }
        for text in [nil, "", "9", "9.9", "9.9.x", "9.9.9.9", "9.9.+9"] { XCTAssertFalse(ReleaseVersion.isNewer(text, than: "0.5.0"), text ?? "nil") }
    }

    func testTheNewestVersionIsReadFromTheAddress() {
        XCTAssertEqual(AxonReleases.version(in: "https://github.com/fingergohappy/axon/releases/tag/v0.6.0"), "0.6.0")
        for place in ["https://github.com/fingergohappy/axon/releases", "/releases/tag/v0.6.0-rc1", "/releases/tag/0.6.0"] {
            XCTAssertNil(AxonReleases.version(in: place), place)
        }
    }

    func testEveryMachineShowsWhatCanBeDone() async {
        let world = world()
        world.app.release = .success(AppRelease(version: "0.6.0", build: "800"))
        world.add("server", "0.6.0")
        world.add("studio", local: true)
        world.add("debian", kind: "deb")
        world.add("fedora", kind: "rpm")
        world.add("built", kind: "somethingNew")
        world.add("laptop", isOnline: false)
        world.add("old")
        world.answers["old"] = nil
        let updates = world.updates()
        XCTAssertEqual(updates.foot, .none)
        await updates.check()
        XCTAssertEqual(updates.rows.map(\.name), ["Nekox", "studio", "server", "debian", "fedora", "built", "laptop", "old"])
        XCTAssertEqual(states(updates), [
            "Nekox": .update, "studio": .update, "server": .latest, "debian": .command("axon update"), "fedora": .command("axon update"),
            "built": .foreign, "laptop": .offline, "old": .offline,
        ])
        XCTAssertEqual(updates.rows.map(\.newVersion), ["0.6.0", "0.6.0", nil, "0.6.0", "0.6.0", nil, nil, nil])
        // What a machine had when it was last there.
        XCTAssertEqual(updates.rows.last { $0.name == "laptop" }?.version, "0.5.0")
        XCTAssertEqual(updates.foot, .available)
        XCTAssertTrue(updates.canUpdateAll)
        XCTAssertFalse(world.log.contains { $0.hasPrefix("update") || $0.hasPrefix("install") }, "nothing starts by itself")
    }

    func testOthersComeFirstThenThisMacThenNekox() async throws {
        let world = world()
        world.app.release = .success(AppRelease(version: "0.6.0", build: "800"))
        world.add("studio", local: true)
        world.add("server")
        world.add("laptop")
        let updates = world.updates()
        await updates.check()
        world.log = []
        for id in ["studio", "laptop"] {
            // Away for a while in between.
            world.answers[id] = [install("0.5.0", "downloading"), install("0.5.0", "installing"), .failure(.init(.network)), .failure(.init(.network)), install("0.6.0", "done")]
        }
        // One that fails does not keep the others.
        world.answers["server"] = [install("0.5.0", "downloading"), install("0.5.0", "failed", reason: "start")]
        updates.updateAll()
        XCTAssertFalse(updates.canUpdateAll)
        XCTAssertEqual(updates.foot, .updating(nil))
        try await eventually("Nekox is last") { world.log.last == "install nekox" }
        XCTAssertEqual(world.log, ["update server", "update laptop", "update studio", "install nekox"])
        XCTAssertEqual(states(updates), ["Nekox": .downloading(0), "studio": .latest, "server": .failed(.init(.start)), "laptop": .latest])
        world.app.phase = .ready
        XCTAssertEqual(states(updates)["Nekox"], .reopen)
        XCTAssertFalse(world.log.contains("reopen"), "the user says when")
        updates.reopen()
        XCTAssertEqual(world.log.last, "reopen")
        XCTAssertEqual(updates.foot, .attention)
    }

    func testAFailureCanBeTriedAgain() async throws {
        let world = world()
        world.add("studio", local: true)
        let updates = world.updates()
        await updates.check()
        world.answers["studio"] = [install("0.5.0", "downloading"), install("0.5.0", "failed", reason: "aNewReason")]
        updates.update(updates.rows[1])
        try await eventually("it fails") { updates.rows[1].state == .failed(.init(.other)) }
        world.answers["studio"] = [install("0.5.0", "installing"), install("0.6.0", "done")]
        updates.update(updates.rows[1])
        try await eventually("it goes well") { updates.rows[1].state == .latest }
        XCTAssertEqual(updates.foot, .none)
    }

    func testAMachineThatDoesNotComeBackHasFailed() async throws {
        let world = world()
        world.add("studio", local: true)
        let updates = world.updates()
        await updates.check()
        world.answers["studio"] = [install("0.5.0", "installing"), .failure(.init(.network))]
        let start = world.now
        updates.update(updates.rows[1])
        try await eventually("it gives up") { updates.rows[1].state == .failed(.init(.interrupted)) }
        XCTAssertGreaterThan(world.now.timeIntervalSince(start), Updates.patience)
    }

    func testAnUpdateThatNeverEndsDoesNotKeepTheOthers() async throws {
        let world = world()
        world.add("studio", local: true)
        world.add("server")
        let updates = world.updates()
        await updates.check()
        world.answers["server"] = [install("0.5.0", "downloading")]
        world.answers["studio"] = [install("0.5.0", "installing"), install("0.6.0", "done")]
        updates.updateAll()
        try await eventually("the next one is done") { updates.rows[1].state == .latest }
        XCTAssertEqual(updates.rows[2].state, .failed(.init(.interrupted)))
    }

    func testAnUpdateThatEndsAfterItsTimeIsSeen() async throws {
        for isGitHubThere in [true, false] {
            let world = world()
            world.add("studio", local: true)
            world.add("server")
            world.add("laptop")
            let updates = world.updates()
            await updates.check()
            for id in ["server", "laptop"] {
                world.answers[id] = [install("0.5.0", "installing")]
                updates.update(updates.rows.first { $0.name == id }!)
            }
            try await eventually("nobody waits any more") { self.states(updates).values.filter { $0 == .failed(.init(.interrupted)) }.count == 2 }

            world.answers["server"] = [install("0.6.0", "done")]
            await updates.look()
            XCTAssertEqual(states(updates)["server"], .latest)
            XCTAssertEqual(states(updates)["laptop"], .failed(.init(.interrupted)), "that one is as it was")

            // The user looks again.
            world.answers["laptop"] = [install("0.6.0", "done")]
            if !isGitHubThere { world.newest = .failure(.init(.network)) }
            await updates.check()
            let row = updates.rows.first { $0.name == "laptop" }
            XCTAssertEqual(row?.version, "0.6.0")
            XCTAssertEqual(row?.state, .latest)
            XCTAssertNil(row?.newVersion)
        }
    }

    func testAnOldAnswerDoesNotHideWhatHasHappenedSince() async throws {
        let world = world()
        world.add("server")
        // Of the update before.
        world.answers["server"] = [.success(AxonInstall(version: "0.5.0", kind: "own", update: .init(stage: "done", version: "0.5.0")))]
        let updates = world.updates()
        await updates.check()

        // This answer is on its way while an update begins and ends.
        var isHeld = true
        world.onInstall = { _ in while isHeld { try? await Task.sleep(for: .milliseconds(2)) } }
        let look = Task { await updates.look() }
        try await Task.sleep(for: .milliseconds(30))
        world.answers["server"] = [install("0.6.0", "done")]
        updates.update(updates.rows[1])
        try await eventually("the update") { updates.rows[1].version == "0.6.0" }
        isHeld = false
        await look.value
        XCTAssertEqual(updates.rows[1].version, "0.6.0")

        // One that did not even begin has failed, whatever the machine says of the last one.
        world.newest = .success("0.7.0")
        world.answers["server"] = [install("0.6.0", "done")]
        await updates.check()
        world.answers["server"] = [.failure(.init(.other)), install("0.6.0", "done")]
        updates.update(updates.rows[1])
        try await eventually("the failure") { updates.rows[1].state == .failed(.init(.other)) }
        await updates.look()
        XCTAssertEqual(updates.rows[1].state, .failed(.init(.other)))
    }

    func testThePackageOfTheOtherProcessorIsRefused() {
        let own = [true, false].map { NekoxUpdater.isForThisMac("Nekox-v1.0.0-macos-\($0 ? "arm64" : "x86_64").dmg") }
        XCTAssertEqual(own.filter { $0 }.count, 1)
    }

    func testOnceADayAndOnlyIfTheUserWants() async {
        let world = world()
        world.add("studio", local: true)
        let updates = world.updates()
        await updates.hourly(isOn: false)
        XCTAssertEqual(world.log, [])
        XCTAssertNil(updates.lastCheck)
        await updates.hourly(isOn: true)
        XCTAssertEqual(Set(world.log), ["look axon", "look nekox"])
        world.log = []
        world.now += Updates.day - 60
        await updates.hourly(isOn: true)
        XCTAssertEqual(world.log, [])

        // After a new start it still knows, without a look at GitHub.
        let next = world.updates()
        await next.hourly(isOn: true)
        XCTAssertEqual(world.log, [])
        XCTAssertEqual(next.rows[1].state, .update)
        world.now += 120
        await next.hourly(isOn: true)
        XCTAssertEqual(Set(world.log), ["look axon", "look nekox"])
    }

    func testACheckWithoutAnAnswerDoesNotCount() async {
        let world = world()
        world.newest = .failure(.init(.network))
        let updates = world.updates()
        await updates.check()
        XCTAssertTrue(updates.hasCheckFailed)
        XCTAssertNil(updates.lastCheck)
        world.newest = .success("0.6.0")
        await updates.check()
        XCTAssertFalse(updates.hasCheckFailed)
        XCTAssertEqual(updates.lastCheck, world.now)
    }

    func testTheMenuOpensThePageAndLooks() async throws {
        let world = world()
        world.add("studio", local: true)
        let rig = try SplitTestCase.Rig(), main = rig.main
        defer { rig.end() }
        main.use(world.updates())
        main.checkForUpdates()
        XCTAssertEqual(main.settingsViewModel?.selectedTab, .updates)
        try await eventually("it looks") { world.log.contains("look axon") }
    }

    func testABuildOfXcodeIsLeftAlone() async {
        let world = world()
        world.app.canUpdate = false
        world.app.release = .success(AppRelease(version: "0.6.0", build: "800"))
        let updates = world.updates()
        await updates.check()
        XCTAssertEqual(updates.rows[0].state, .foreign)
        XCTAssertFalse(world.log.contains("look nekox"))
        XCTAssertFalse(NekoxUpdater().canUpdate, "the tests run in such a build")
    }

    func testTheAnswerOfAxon() throws {
        let text = #"{"version":"0.5.0","kind":"own","later":1,"update":{"stage":"failed","version":"0.6.0","reason":"noSpace","error":"x"}}"#
        let install = try JSONDecoder().decode(AxonInstall.self, from: Data(text.utf8))
        XCTAssertEqual(install, AxonInstall(version: "0.5.0", kind: "own", update: .init(stage: "failed", version: "0.6.0", reason: "noSpace", error: "x")))
        XCTAssertEqual(try JSONDecoder().decode(AxonInstall.self, from: Data(#"{"version":"0.5.0","kind":"nix"}"#.utf8)).knownKind, .other)
    }

    func testTheSwitchIsOnUntilTheUserTurnsItOff() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).toml")
        defer { try? FileManager.default.removeItem(at: file) }
        var config = NekoxConfig.defaults()
        XCTAssertTrue(config.checksForUpdates)
        try ConfigStore.save(config, to: file)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("check_for_updates"))
        config.checksForUpdates = false
        try ConfigStore.save(config, to: file)
        XCTAssertFalse(try ConfigStore.load(from: file).checksForUpdates)
    }

    /// Nobody can put another key or another address in place of these without another build.
    func testTheKeyIsPartOfTheApp() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info["SUPublicEDKey"] as? String, "JNtOWJYxZgzUyYikGT+YkQ9GC1i4DwKx+h2fe9DdRBA=")
        let feed = try XCTUnwrap(info["SUFeedURL"] as? String)
        XCTAssertNotNil(feed.wholeMatch(of: /https:\/\/github\.com\/fingergohappy\/nekox-macos\/releases\/latest\/download\/appcast-(arm64|x86_64)\.xml/), feed)
        for key in ["SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"] { XCTAssertEqual(info[key] as? Bool, true, key) }
        for key in ["SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates", "SUEnableSystemProfiling"] { XCTAssertEqual(info[key] as? Bool, false, key) }
    }
}
