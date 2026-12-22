import Foundation

public struct SiliGoMachine: Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var name: String

    public init(id: String = "", name: String = "") {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

public struct SiliGoSession: Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var machineID: String
    public var paneID: String
    public var cwd: String
    public var shortTitle: String
    public var title: String
    public var attached: Bool
    public var pinned: Bool
    public var provider: String

    public init(
        id: String = "",
        machineID: String = "",
        paneID: String = "",
        cwd: String = "",
        shortTitle: String = "",
        title: String = "",
        attached: Bool = false,
        pinned: Bool = false,
        provider: String = ""
    ) {
        self.id = id
        self.machineID = machineID
        self.paneID = paneID
        self.cwd = cwd
        self.shortTitle = shortTitle
        self.title = title
        self.attached = attached
        self.pinned = pinned
        self.provider = provider
    }

    enum CodingKeys: String, CodingKey {
        case id
        case machineID = "machineId"
        case paneID = "paneId"
        case cwd
        case shortTitle
        case title
        case attached
        case pinned
        case provider
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.machineID = try container.decodeIfPresent(String.self, forKey: .machineID) ?? ""
        self.paneID = try container.decodeIfPresent(String.self, forKey: .paneID) ?? ""
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        self.shortTitle = try container.decodeIfPresent(String.self, forKey: .shortTitle) ?? ""
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.attached = try container.decodeIfPresent(Bool.self, forKey: .attached) ?? false
        self.pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        self.provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
    }
}

public struct SiliGoBootstrap: Codable, Sendable, Equatable {
    public var machines: [SiliGoMachine]
    public var sessions: [SiliGoSession]

    public init(machines: [SiliGoMachine] = [], sessions: [SiliGoSession] = []) {
        self.machines = machines
        self.sessions = sessions
    }

    enum CodingKeys: String, CodingKey {
        case machines
        case sessions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.machines = try container.decodeIfPresent([SiliGoMachine].self, forKey: .machines) ?? []
        self.sessions = try container.decodeIfPresent([SiliGoSession].self, forKey: .sessions) ?? []
    }
}

public struct SiliGoMatchedSession: Sendable, Equatable, Hashable {
    public var sessionID: String
    public var shortTitle: String
    public var attached: Bool

    public init(sessionID: String, shortTitle: String, attached: Bool) {
        self.sessionID = sessionID
        self.shortTitle = shortTitle
        self.attached = attached
    }
}

public enum SiliGoClientError: Error, LocalizedError, Sendable, Equatable {
    case notConfigured
    case invalidURL(String)
    case emptyName
    case invalidResponse
    case httpError(operation: String, statusCode: Int)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "siligod client not configured"
        case let .invalidURL(raw):
            return "invalid siligod url: \(raw)"
        case .emptyName:
            return "empty name"
        case .invalidResponse:
            return "invalid siligod HTTP response"
        case let .httpError(operation, statusCode):
            return "siligod \(operation): HTTP \(statusCode)"
        }
    }
}

public final class SiliGoClient: @unchecked Sendable {
    public let baseURL: String
    public let token: String
    private let session: URLSession

    public var isConfigured: Bool {
        !baseURL.isEmpty && !token.isEmpty
    }

    public init(baseURL: String, token: String, session: URLSession? = nil) {
        let trimmedURL = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = trimmedURL
        self.token = trimmedToken

        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 2.5
            configuration.timeoutIntervalForResource = 2.5
            // Bypass system HTTP proxies so LAN / Tailscale calls connect directly.
            configuration.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Creates a client from `NekoxConfig`.
    /// When `config.siligodURL` is empty, returns a silent no-op client with zero file I/O,
    /// zero environment lookups, zero network requests, and zero logs.
    public static func fromConfig(
        _ config: NekoxConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        session: URLSession? = nil
    ) -> SiliGoClient {
        let url = config.siligodURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            return SiliGoClient(baseURL: "", token: "", session: session)
        }
        var token = config.siligodToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            token = environment["SILIGOD_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return SiliGoClient(baseURL: url, token: token, session: session)
    }

    // MARK: - Request Builders

    public func makeBootstrapRequest() throws -> URLRequest {
        guard isConfigured else {
            throw SiliGoClientError.notConfigured
        }
        let endpoint = "\(baseURL)/v1/bootstrap"
        guard let url = URL(string: endpoint) else {
            throw SiliGoClientError.invalidURL(endpoint)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    public func makeRenameRequest(sessionID: String, newName: String) throws -> URLRequest {
        guard isConfigured else {
            throw SiliGoClientError.notConfigured
        }
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw SiliGoClientError.emptyName
        }
        let escapedID = Self.pathEscape(sessionID)
        let endpoint = "\(baseURL)/v1/sessions/\(escapedID)"
        guard let url = URL(string: endpoint) else {
            throw SiliGoClientError.invalidURL(endpoint)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "shortTitle": trimmedName,
            "title": trimmedName,
        ])
        return request
    }

    // MARK: - HTTP Operations

    public func fetchBootstrap() async throws -> SiliGoBootstrap? {
        guard isConfigured else {
            return nil
        }
        let request = try makeBootstrapRequest()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SiliGoClientError.invalidResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw SiliGoClientError.httpError(operation: "bootstrap", statusCode: http.statusCode)
        }
        return try JSONDecoder().decode(SiliGoBootstrap.self, from: data)
    }

    public func renameSession(sessionID: String, newName: String) async throws {
        guard isConfigured else {
            return
        }
        let request = try makeRenameRequest(sessionID: sessionID, newName: newName)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SiliGoClientError.invalidResponse
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw SiliGoClientError.httpError(operation: "rename", statusCode: http.statusCode)
        }
    }

    // MARK: - Matching & Display Name Semantics

    /// Maps nekox item keys (`"hostID:paneID"`) to SiliGo Hub sessions.
    public static func resolveMatches(
        hosts: [HostConfig],
        items: [AgentItem],
        bootstrap: SiliGoBootstrap?
    ) -> [String: SiliGoMatchedSession] {
        guard let bootstrap, !bootstrap.sessions.isEmpty, !items.isEmpty else {
            return [:]
        }

        var knownMachines: [String: SiliGoMachine] = [:]
        for machine in bootstrap.machines {
            knownMachines[machine.id.lowercased()] = machine
        }
        for sess in bootstrap.sessions {
            let key = sess.machineID.lowercased()
            if knownMachines[key] == nil, !sess.machineID.isEmpty {
                knownMachines[key] = SiliGoMachine(id: sess.machineID, name: sess.machineID)
            }
        }

        // Index sessions by lowercase machineId -> paneId -> Session.
        var byMachine: [String: [String: SiliGoSession]] = [:]
        for sess in bootstrap.sessions {
            let mk = sess.machineID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let pk = sess.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mk.isEmpty, !pk.isEmpty else { continue }
            byMachine[mk, default: [:]][pk] = sess
        }

        var itemsByHost: [String: [AgentItem]] = [:]
        for item in items {
            itemsByHost[item.pane.hostID, default: []].append(item)
        }

        var hostToMachine: [String: String] = [:]
        for host in hosts {
            // 1) Explicit siligo_machine_id
            let explicit = host.siligoMachineID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !explicit.isEmpty, knownMachines[explicit] != nil {
                hostToMachine[host.id] = explicit
                continue
            }

            // 2) Case-insensitive match against machine.id / machine.name (or dot prefix)
            let aliases = hostAliases(for: host)
            var matched = ""
            for (mk, machine) in knownMachines {
                if aliases.contains(where: { machineMatchesAlias(machine, alias: $0) }) {
                    matched = mk
                    break
                }
            }
            if !matched.isEmpty {
                hostToMachine[host.id] = matched
                continue
            }

            // 3) Auto-fingerprint via (paneID, cwd) overlap
            var bestMK = ""
            var bestScore = 0
            for (mk, sessMap) in byMachine {
                var score = 0
                for item in itemsByHost[host.id] ?? [] {
                    guard let sess = sessMap[item.pane.paneID] else { continue }
                    let icwd = item.pane.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let scwd = sess.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if !icwd.isEmpty, !scwd.isEmpty, icwd == scwd {
                        score += 1
                    }
                }
                if score > bestScore {
                    bestScore = score
                    bestMK = mk
                }
            }
            if !bestMK.isEmpty, bestScore > 0 {
                hostToMachine[host.id] = bestMK
            }
        }

        var result: [String: SiliGoMatchedSession] = [:]
        for item in items {
            guard let mk = hostToMachine[item.pane.hostID],
                  let sess = byMachine[mk]?[item.pane.paneID]
            else { continue }
            var shortTitle = sess.shortTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if shortTitle.isEmpty {
                shortTitle = sess.title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            result[item.key] = SiliGoMatchedSession(
                sessionID: sess.id,
                shortTitle: shortTitle,
                attached: sess.attached
            )
        }
        return result
    }

    /// Explicit custom names always win; default dir-basename titles only replace
    /// generic window names on attached sessions.
    public static func shouldUseSyncedName(_ match: SiliGoMatchedSession, for item: AgentItem) -> Bool {
        let shortTitle = match.shortTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shortTitle.isEmpty else { return false }
        if item.dirName.isEmpty || item.dirName.caseInsensitiveCompare(shortTitle) != .orderedSame {
            return true
        }
        return match.attached && isGenericWindowName(item.pane.windowName)
    }

    // MARK: - Helpers

    private static func hostAliases(for host: HostConfig) -> [String] {
        [host.id, host.effectiveLabel, host.ssh]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func machineMatchesAlias(_ machine: SiliGoMachine, alias: String) -> Bool {
        let mid = machine.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mname = machine.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if alias == mid || alias == mname {
            return true
        }
        if let dotIndex = mname.firstIndex(of: "."), String(mname[..<dotIndex]) == alias {
            return true
        }
        return false
    }

    private static func isGenericWindowName(_ name: String) -> Bool {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "agy", "claude", "codex", "pi", "opencode", "zsh", "bash", "sh", "fish":
            true
        default:
            false
        }
    }

    /// Encodes a single URL path segment, escaping `/`, `%`, `?`, `#`, spaces, etc.
    /// (Matches Go's `url.PathEscape`.)
    static func pathEscape(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }
}
