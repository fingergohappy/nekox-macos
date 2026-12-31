import Foundation
import Observation

/// Three numbers, as in the names of the releases.
struct ReleaseVersion: Comparable {
    private let numbers: [Int]

    /// Nil for anything but `1.2.3`.
    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        guard parts.count == 3, numbers.count == 3 else { return nil }
        self.numbers = numbers
    }

    static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }

    static func isNewer(_ new: String?, than running: String) -> Bool {
        guard let new = new.flatMap(ReleaseVersion.init) else { return false }
        let end = running.firstIndex { "-+".contains($0) } ?? running.endIndex
        guard let numbers = ReleaseVersion(String(running[..<end])) else { return false }
        // A test version comes before the version that it tests.
        return running[end...].hasPrefix("-") ? new >= numbers : new > numbers
    }
}

/// What an Axon says about itself.
struct AxonInstall: Decodable, Equatable, Sendable {
    enum Kind: String { case own, deb, rpm, other }
    enum Stage: String { case downloading, installing, done, failed }

    struct Progress: Decodable, Equatable, Sendable {
        var stage: String
        var version: String
        var reason: String?
        var error: String?
    }

    var version: String
    var kind: String
    var update: Progress?

    /// A later Axon may know more than this Nekox.
    var knownKind: Kind { Kind(rawValue: kind) ?? .other }
}

/// Looks for new versions of Nekox and of every Axon, and has them installed. Nothing is loaded before the user has clicked.
@MainActor
@Observable
final class Updates {
    struct Machine: Equatable, Sendable {
        var host: HostConfig
        var isOnline: Bool
    }

    /// What this needs from the rest of Nekox.
    struct Parts {
        var machines: @MainActor () -> [Machine]
        /// Of every machine that Axon knows, also of those that are away.
        var versions: @MainActor () async -> [String: String]
        var install: @MainActor (_ hostID: String) async throws -> AxonInstall
        var start: @MainActor (_ hostID: String) async throws -> AxonInstall
        var newestAxon: @MainActor () async throws -> String
        var pause: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var now: @MainActor () -> Date = { .now }
    }

    enum State: Equatable {
        case update, latest, offline
        /// Something else looks after it.
        case foreign
        case waiting, downloading(Double), installing, reopen
        case failed(UpdateFailure)
        /// Needs a password, so the user runs this.
        case command(String)
    }

    struct Row: Equatable, Identifiable {
        /// Nil for Nekox.
        var host: HostConfig?
        var id: String { host.map { "axon:\($0.id)" } ?? "nekox" }
        var name: String
        var tag: String?
        var version: String
        var newVersion: String?
        var state: State
    }

    enum Foot: Equatable { case none, available, updating(Double?), attention }

    private enum Work: Equatable { case waiting, downloading, installing, failed(UpdateFailure) }

    static let command = "axon update"
    static let day: TimeInterval = 24 * 60 * 60
    /// An Axon that has restarted needs a moment until it answers, above all behind another one.
    static let patience: TimeInterval = 180
    /// A slow line may take its time, but the others wait as well.
    static let limit: TimeInterval = 30 * 60

    private(set) var isChecking = false
    private(set) var lastCheck: Date?
    private(set) var hasCheckFailed = false
    private(set) var isUpdatingAll = false

    private var newestAxon: String?
    private var newestApp: AppRelease?
    private var installs: [String: AxonInstall] = [:]
    private var versions: [String: String] = [:]
    private var works: [String: Work] = [:]
    /// How many updates there were.
    @ObservationIgnored private var runs: [String: Int] = [:]
    /// Counts up, because what `parts` and `app` have is not observed.
    private var outside = 0

    @ObservationIgnored private let parts: Parts
    @ObservationIgnored private let app: any AppUpdating
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var clock: Task<Void, Never>?

    init(parts: Parts, app: any AppUpdating, defaults: UserDefaults = .standard) {
        (self.parts, self.app, self.defaults) = (parts, app, defaults)
        lastCheck = defaults.object(forKey: Key.lastCheck) as? Date
        newestAxon = defaults.string(forKey: Key.axon)
        if let known = defaults.stringArray(forKey: Key.app), known.count == 2 { newestApp = AppRelease(version: known[0], build: known[1]) }
        app.onChange = { [weak self] in self?.outside += 1 }
    }

    private enum Key {
        static let lastCheck = "updates.lastCheck", axon = "updates.axon", app = "updates.nekox"
    }

    // MARK: What there is

    /// Of those that can answer now.
    var online: Set<String> { Set(parts.machines().filter(\.isOnline).map(\.host.id)) }

    var rows: [Row] {
        _ = outside
        // This Mac first, as the user looks for it there.
        let machines = parts.machines()
        return [appRow] + (machines.filter(\.host.local) + machines.filter { !$0.host.local }).map(row)
    }

    private var appRow: Row {
        let isNew = app.canUpdate && newestApp.map { $0.build.compare(app.build, options: .numeric) == .orderedDescending } == true
        let state: State = switch app.phase {
        case .idle where works[""] == .waiting: .waiting
        case .idle: !app.canUpdate ? .foreign : isNew ? .update : .latest
        case let .downloading(part): .downloading(part)
        case .installing: .installing
        case .ready: .reopen
        case let .failed(failure): .failed(failure)
        }
        return Row(host: nil, name: "Nekox", version: app.version, newVersion: isNew ? newestApp?.version : nil, state: state)
    }

    private func row(_ machine: Machine) -> Row {
        let host = machine.host, install = installs[host.id]
        let version = install?.version ?? versions[host.id] ?? ""
        let isNew = ReleaseVersion.isNewer(newestAxon, than: version)
        let kind = install?.knownKind
        var row = Row(
            host: host, name: host.effectiveLabel, tag: host.local ? L10n.s("本机", "This Mac") : nil, version: version,
            newVersion: isNew && kind != .other ? newestAxon : nil, state: .latest
        )
        if kind == .deb || kind == .rpm { row.tag = kind?.rawValue }
        row.state = switch works[host.id] {
        case .waiting: .waiting
        case .downloading: .downloading(-1)
        case .installing: .installing
        case let .failed(failure): .failed(failure)
        // One that says nothing of updates is too old for them, and looks the same.
        case nil where !machine.isOnline || install == nil: .offline
        case nil where kind == .other: .foreign
        case nil where !isNew: .latest
        case nil: kind == .own ? .update : .command(Self.command)
        }
        if row.state == .offline { row.newVersion = nil }
        return row
    }

    private static func canStart(_ row: Row) -> Bool {
        switch row.state {
        case .update: true
        case .failed: row.newVersion != nil
        default: false
        }
    }

    /// Without those that have failed: the user looks at them one by one.
    var canUpdateAll: Bool { !isUpdatingAll && rows.filter { $0.state == .update }.count > 1 }

    var foot: Foot {
        let states = rows.map(\.state)
        for state in states { if case let .downloading(part) = state { return .updating(part < 0 ? nil : part) } }
        if states.contains(.installing) || states.contains(.waiting) { return .updating(nil) }
        if states.contains(where: { if case .failed = $0 { true } else { false } }) { return .attention }
        let isWaiting = states.contains { state in
            switch state {
            case .update, .reopen, .command: true
            default: false
            }
        }
        return isWaiting ? .available : .none
    }

    // MARK: Looking

    /// `isOn` is asked again every hour, because the user can switch it.
    func start(isOn: @escaping () -> Bool) {
        clock?.cancel()
        clock = Task { [weak self] in
            // Nothing that has to be there in the first seconds.
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                await self?.hourly(isOn: isOn())
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    func stop() { clock?.cancel() }

    func hourly(isOn: Bool) async {
        guard isOn else { return }
        // Asks only the own machines, so that the icon is right also without a check.
        guard isDue else { return await look() }
        await check()
    }

    private var isDue: Bool {
        guard let lastCheck else { return true }
        // The clock of the Mac can have been wrong.
        return abs(parts.now().timeIntervalSince(lastCheck)) >= Self.day
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        async let machines: Void = look()
        async let axon = newestVersion()
        let nekox = app.canUpdate ? await Result { try await app.newest() } : .success(nil)
        var isWhole = true
        if let version = await axon {
            newestAxon = version
            defaults.set(version, forKey: Key.axon)
        } else {
            isWhole = false
        }
        switch nekox {
        case let .success(release):
            newestApp = release
            defaults.set(release.map { [$0.version, $0.build] }, forKey: Key.app)
        case .failure: isWhole = false
        }
        await machines
        hasCheckFailed = !isWhole
        guard isWhole else { return }
        // What has failed can be tried again, and a new version may do better.
        works = works.filter { if case .failed = $0.value { false } else { true } }
        lastCheck = parts.now()
        defaults.set(lastCheck, forKey: Key.lastCheck)
    }

    private func newestVersion() async -> String? { try? await parts.newestAxon() }

    private func learn(_ id: String) async {
        let before = runs[id]
        let install = try? await parts.install(id)
        // An update that has begun since then knows more.
        guard isAtRest(id), runs[id] == before else { return }
        installs[id] = install
        // It has come to its end after nobody waited any more.
        if let install, !ReleaseVersion.isNewer(newestAxon, than: install.version) { works[id] = nil }
    }

    private func isAtRest(_ id: String) -> Bool {
        switch works[id] {
        case nil, .failed: true
        case .waiting, .downloading, .installing: false
        }
    }

    /// Asks every machine what it runs. This goes no further than Axon.
    func look() async {
        let ids = parts.machines().filter(\.isOnline).map(\.host.id)
        async let known = parts.versions()
        await withTaskGroup(of: Void.self) { group in
            for id in ids where isAtRest(id) {
                group.addTask { await self.learn(id) }
            }
        }
        versions.merge(await known) { $1 }
        outside += 1
    }

    // MARK: Updating

    func update(_ row: Row) {
        guard Self.canStart(row) else { return }
        guard let id = row.host?.id else { return app.install() }
        works[id] = .downloading
        Task { await run(id) }
    }

    func reopen() { app.reopen() }

    /// The machine that the others are reached through comes after them, and Nekox last.
    func updateAll() {
        guard canUpdateAll else { return }
        let rows = rows.filter { $0.state == .update }
        let ids = (rows.filter { $0.host?.local == false } + rows.filter { $0.host?.local == true }).compactMap(\.host?.id)
        let withApp = rows.contains { $0.host == nil }
        isUpdatingAll = true
        for id in ids { works[id] = .waiting }
        if withApp { works[""] = .waiting }
        Task {
            for id in ids { await run(id) }
            works[""] = nil
            if withApp { app.install() }
            isUpdatingAll = false
        }
    }

    private func run(_ id: String) async {
        runs[id, default: 0] += 1
        works[id] = .downloading
        do {
            let begin = parts.now()
            var now = try await parts.start(id)
            var lastWord = parts.now()
            while true {
                if parts.now().timeIntervalSince(begin) > Self.limit { throw UpdateFailure(.interrupted) }
                installs[id] = now
                switch now.update.flatMap({ AxonInstall.Stage(rawValue: $0.stage) }) {
                case .downloading: works[id] = .downloading
                case .installing: works[id] = .installing
                case .done:
                    works[id] = nil
                    return
                case .failed:
                    let reason = now.update?.reason.flatMap(UpdateFailure.Reason.init) ?? .other
                    throw UpdateFailure(reason, detail: now.update?.error ?? "")
                case nil: throw UpdateFailure(.other)
                }
                // It is away for some seconds, and so is every machine behind it.
                repeat {
                    try await parts.pause(.seconds(1))
                    if let answer = try? await parts.install(id) {
                        now = answer
                        lastWord = parts.now()
                        break
                    }
                    if parts.now().timeIntervalSince(lastWord) > Self.patience { throw UpdateFailure(.interrupted) }
                } while true
            }
        } catch {
            works[id] = .failed(error as? UpdateFailure ?? UpdateFailure(.other, detail: AxonControlClient.extractServerErrorMessage(from: error)))
        }
    }
}

private extension Result where Failure == any Error {
    @MainActor init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

/// Where GitHub leads to the newest release that is neither a draft nor a test version.
enum AxonReleases {
    static let latest = URL(string: "https://github.com/fingergohappy/axon/releases/latest")!

    static func newest(_ url: URL = latest) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        // The address is the answer. The page behind it is of no use.
        let (_, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let place = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), let version = version(in: place) else {
            throw UpdateFailure(.network)
        }
        return version
    }

    static func version(in place: String) -> String? {
        guard let last = place.components(separatedBy: "/releases/tag/v").dropFirst().first, ReleaseVersion(last) != nil else { return nil }
        return last
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
    }
}
