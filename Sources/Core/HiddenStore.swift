import Foundation

public enum HiddenRuleKind: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case pane
    case session
    case host
    case provider
}

public struct HiddenRule: Sendable, Equatable, Hashable, Codable {
    public let kind: HiddenRuleKind
    public let value: String

    public init(kind: HiddenRuleKind, value: String) {
        self.kind = kind
        self.value = value
    }

    public var label: String {
        "[\(kind.rawValue)] \(value)"
    }
}

public struct HiddenData: Sendable, Equatable, Codable {
    public var panes: [String]
    public var sessions: [String]
    public var hosts: [String]
    public var providers: [String]
    public var collapsedHosts: [String]
    public var collapsedSessions: [String]
    public var pinned: [String]
    public var customNames: [String: String]

    public init(
        panes: [String] = [],
        sessions: [String] = [],
        hosts: [String] = [],
        providers: [String] = [],
        collapsedHosts: [String] = [],
        collapsedSessions: [String] = [],
        pinned: [String] = [],
        customNames: [String: String] = [:]
    ) {
        self.panes = Self.normalizeList(panes)
        self.sessions = Self.normalizeList(sessions)
        self.hosts = Self.normalizeList(hosts)
        self.providers = Self.normalizeList(providers)
        self.collapsedHosts = Self.normalizeList(collapsedHosts)
        self.collapsedSessions = Self.normalizeList(collapsedSessions)
        self.pinned = Self.normalizeList(pinned)
        self.customNames = Self.normalizeMap(customNames)
    }

    private enum CodingKeys: String, CodingKey {
        case panes
        case sessions
        case hosts
        case providers
        case collapsedHosts
        case collapsedSessions
        case pinned
        case customNames
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            panes: try container.decodeIfPresent([String].self, forKey: .panes) ?? [],
            sessions: try container.decodeIfPresent([String].self, forKey: .sessions) ?? [],
            hosts: try container.decodeIfPresent([String].self, forKey: .hosts) ?? [],
            providers: try container.decodeIfPresent([String].self, forKey: .providers) ?? [],
            collapsedHosts: try container.decodeIfPresent([String].self, forKey: .collapsedHosts) ?? [],
            collapsedSessions: try container.decodeIfPresent([String].self, forKey: .collapsedSessions) ?? [],
            pinned: try container.decodeIfPresent([String].self, forKey: .pinned) ?? [],
            customNames: try container.decodeIfPresent([String: String].self, forKey: .customNames) ?? [:]
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Always emit the 4 core rule arrays to match Go's hidden.json schema.
        try container.encode(Self.normalizeList(panes), forKey: .panes)
        try container.encode(Self.normalizeList(sessions), forKey: .sessions)
        try container.encode(Self.normalizeList(hosts), forKey: .hosts)
        try container.encode(Self.normalizeList(providers), forKey: .providers)

        // Match Go `omitempty` semantics for optional collections.
        let normCollapsedHosts = Self.normalizeList(collapsedHosts)
        if !normCollapsedHosts.isEmpty {
            try container.encode(normCollapsedHosts, forKey: .collapsedHosts)
        }
        let normCollapsedSessions = Self.normalizeList(collapsedSessions)
        if !normCollapsedSessions.isEmpty {
            try container.encode(normCollapsedSessions, forKey: .collapsedSessions)
        }
        let normPinned = Self.normalizeList(pinned)
        if !normPinned.isEmpty {
            try container.encode(normPinned, forKey: .pinned)
        }
        let normCustomNames = Self.normalizeMap(customNames)
        if !normCustomNames.isEmpty {
            try container.encode(normCustomNames, forKey: .customNames)
        }
    }

    static func normalizeList(_ input: [String]) -> [String] {
        guard !input.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(input.count)
        for item in input {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || seen.contains(trimmed) {
                continue
            }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        result.sort()
        return result
    }

    static func normalizeMap(_ input: [String: String]) -> [String: String] {
        guard !input.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for (rawKey, rawValue) in input {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }
}

public enum HiddenStoreError: Error, LocalizedError, Equatable, Sendable {
    case refusingToOverwriteCorruptedFile(String)

    public var errorDescription: String? {
        switch self {
        case let .refusingToOverwriteCorruptedFile(message):
            return "refusing to overwrite corrupted hidden.json: \(message)"
        }
    }
}

public struct HiddenStore: Sendable, Equatable {
    public let fileURL: URL?
    public private(set) var data: HiddenData
    public private(set) var loadFailed: Bool
    public private(set) var isDirty: Bool
    private var undoStack: [HiddenRule] = []

    public init(
        fileURL: URL? = nil,
        data: HiddenData = HiddenData(),
        loadFailed: Bool = false,
        isDirty: Bool = false
    ) {
        self.fileURL = fileURL
        self.data = data
        self.loadFailed = loadFailed
        self.isDirty = isDirty
    }

    public static func defaultHiddenPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !xdg.isEmpty
        {
            return URL(fileURLWithPath: xdg)
                .appendingPathComponent("nekox", isDirectory: true)
                .appendingPathComponent("hidden.json")
        }
        return homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("nekox", isDirectory: true)
            .appendingPathComponent("hidden.json")
    }

    public static func load(
        from url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> HiddenStore {
        let targetURL = url ?? defaultHiddenPath(environment: environment)
        let fm = FileManager.default
        guard fm.fileExists(atPath: targetURL.path) else {
            return HiddenStore(fileURL: targetURL)
        }
        let raw = try Data(contentsOf: targetURL)
        let decoded = try JSONDecoder().decode(HiddenData.self, from: raw)
        return HiddenStore(fileURL: targetURL, data: decoded)
    }

    public static func loadOrRecover(
        from url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (store: HiddenStore, error: Error?) {
        let targetURL = url ?? defaultHiddenPath(environment: environment)
        do {
            let store = try load(from: targetURL, environment: environment)
            return (store, nil)
        } catch {
            return (HiddenStore(fileURL: targetURL, loadFailed: true), error)
        }
    }

    public mutating func save() throws {
        if loadFailed {
            throw HiddenStoreError.refusingToOverwriteCorruptedFile(fileURL?.path ?? "hidden.json")
        }
        guard let fileURL else { return }
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var payload = try encoder.encode(data)
        payload.append(0x0a)
        try payload.write(to: fileURL, options: .atomic)
        isDirty = false
    }

    public mutating func saveIfDirty() throws {
        guard isDirty else { return }
        try save()
    }

    // MARK: - Rules

    @discardableResult
    public mutating func addRule(_ kind: HiddenRuleKind, value: String, recordUndo: Bool = true) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let added = mutateList(for: kind) { list in
            guard !list.contains(trimmed) else { return false }
            list.append(trimmed)
            list.sort()
            return true
        }
        if added && recordUndo {
            undoStack.append(HiddenRule(kind: kind, value: trimmed))
        }
        if added {
            isDirty = true
        }
        return added
    }

    @discardableResult
    public mutating func removeRule(_ kind: HiddenRuleKind, value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let removed = mutateList(for: kind) { list in
            guard let index = list.firstIndex(of: trimmed) else { return false }
            list.remove(at: index)
            return true
        }
        if removed {
            isDirty = true
        }
        return removed
    }

    @discardableResult
    public mutating func toggleRule(_ kind: HiddenRuleKind, value: String, recordUndo: Bool = true) -> Bool {
        if removeRule(kind, value: value) {
            return false
        }
        addRule(kind, value: value, recordUndo: recordUndo)
        return true
    }

    @discardableResult
    public mutating func togglePane(_ key: String, recordUndo: Bool = true) -> Bool {
        toggleRule(.pane, value: key, recordUndo: recordUndo)
    }

    @discardableResult
    public mutating func toggleSession(_ hostSession: String, recordUndo: Bool = true) -> Bool {
        toggleRule(.session, value: hostSession, recordUndo: recordUndo)
    }

    @discardableResult
    public mutating func toggleHost(_ hostID: String, recordUndo: Bool = true) -> Bool {
        toggleRule(.host, value: hostID, recordUndo: recordUndo)
    }

    @discardableResult
    public mutating func toggleProvider(_ provider: String, recordUndo: Bool = true) -> Bool {
        toggleRule(.provider, value: provider, recordUndo: recordUndo)
    }

    @discardableResult
    public mutating func undo() -> HiddenRule? {
        guard let last = undoStack.popLast() else { return nil }
        _ = removeRule(last.kind, value: last.value)
        return last
    }

    /// Clears only hidden rules and the undo stack, preserving collapsed state, pinned keys, and custom names.
    public mutating func clearAll() {
        if count > 0 {
            isDirty = true
        }
        data.panes = []
        data.sessions = []
        data.hosts = []
        data.providers = []
        undoStack.removeAll()
    }

    public var count: Int {
        data.panes.count + data.sessions.count + data.hosts.count + data.providers.count
    }

    public var undoCount: Int {
        undoStack.count
    }

    public func listRules() -> [HiddenRule] {
        var out: [HiddenRule] = []
        out.reserveCapacity(count)
        for v in data.panes { out.append(HiddenRule(kind: .pane, value: v)) }
        for v in data.sessions { out.append(HiddenRule(kind: .session, value: v)) }
        for v in data.hosts { out.append(HiddenRule(kind: .host, value: v)) }
        for v in data.providers { out.append(HiddenRule(kind: .provider, value: v)) }
        return out
    }

    public func isHostHidden(_ hostID: String) -> Bool {
        data.hosts.contains(hostID.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func isSessionHidden(_ hostSession: String) -> Bool {
        data.sessions.contains(hostSession.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Returns the highest-precedence matching hidden rule (`pane > session > host > provider`).
    public func matchingRule(for item: AgentItem) -> HiddenRule? {
        if data.panes.contains(item.key) {
            return HiddenRule(kind: .pane, value: item.key)
        }
        let hostSession = "\(item.pane.hostID):\(item.pane.session)"
        if data.sessions.contains(hostSession) {
            return HiddenRule(kind: .session, value: hostSession)
        }
        if data.hosts.contains(item.pane.hostID) {
            return HiddenRule(kind: .host, value: item.pane.hostID)
        }
        let providerRaw = item.provider.rawValue
        if data.providers.contains(providerRaw) {
            return HiddenRule(kind: .provider, value: providerRaw)
        }
        return nil
    }

    public func isItemHidden(_ item: AgentItem) -> (hidden: Bool, reason: HiddenRuleKind?) {
        guard let rule = matchingRule(for: item) else {
            return (false, nil)
        }
        return (true, rule.kind)
    }

    // MARK: - Collapse State

    public func isHostCollapsed(_ hostID: String) -> Bool {
        data.collapsedHosts.contains(hostID.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func isSessionCollapsed(_ hostSession: String) -> Bool {
        data.collapsedSessions.contains(hostSession.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public mutating func setHostCollapsed(_ hostID: String, collapsed: Bool) {
        let trimmed = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if collapsed {
            if !data.collapsedHosts.contains(trimmed) {
                data.collapsedHosts.append(trimmed)
                data.collapsedHosts.sort()
                isDirty = true
            }
        } else {
            let before = data.collapsedHosts.count
            data.collapsedHosts.removeAll { $0 == trimmed }
            if data.collapsedHosts.count != before {
                isDirty = true
            }
        }
    }

    public mutating func setSessionCollapsed(_ hostSession: String, collapsed: Bool) {
        let trimmed = hostSession.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if collapsed {
            if !data.collapsedSessions.contains(trimmed) {
                data.collapsedSessions.append(trimmed)
                data.collapsedSessions.sort()
                isDirty = true
            }
        } else {
            let before = data.collapsedSessions.count
            data.collapsedSessions.removeAll { $0 == trimmed }
            if data.collapsedSessions.count != before {
                isDirty = true
            }
        }
    }

    @discardableResult
    public mutating func toggleHostCollapsed(_ hostID: String) -> Bool {
        let next = !isHostCollapsed(hostID)
        setHostCollapsed(hostID, collapsed: next)
        return next
    }

    @discardableResult
    public mutating func toggleSessionCollapsed(_ hostSession: String) -> Bool {
        let next = !isSessionCollapsed(hostSession)
        setSessionCollapsed(hostSession, collapsed: next)
        return next
    }

    public var hasAnyCollapsed: Bool {
        !data.collapsedHosts.isEmpty || !data.collapsedSessions.isEmpty
    }

    public mutating func expandAll() {
        if hasAnyCollapsed {
            isDirty = true
        }
        data.collapsedHosts = []
        data.collapsedSessions = []
    }

    public mutating func collapseAllSessions(_ hostSessions: [String]) {
        let next = HiddenData.normalizeList(hostSessions)
        if next != data.collapsedSessions {
            isDirty = true
        }
        data.collapsedSessions = next
    }

    // MARK: - Pinned

    public var pinnedKeys: [String] {
        data.pinned
    }

    public var pinnedCount: Int {
        data.pinned.count
    }

    public func isPinned(_ key: String) -> Bool {
        data.pinned.contains(key.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @discardableResult
    public mutating func togglePinned(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let index = data.pinned.firstIndex(of: trimmed) {
            data.pinned.remove(at: index)
            isDirty = true
            return false
        }
        data.pinned.append(trimmed)
        data.pinned.sort()
        isDirty = true
        return true
    }

    // MARK: - Custom Names

    public func customName(for key: String) -> String? {
        guard let raw = data.customNames[key] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public mutating func setCustomName(_ name: String?, for key: String) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedName.isEmpty {
            if data.customNames.removeValue(forKey: trimmedKey) != nil {
                isDirty = true
            }
        } else if data.customNames[trimmedKey] != trimmedName {
            data.customNames[trimmedKey] = trimmedName
            isDirty = true
        }
    }

    // MARK: - Private

    private mutating func mutateList(for kind: HiddenRuleKind, _ body: (inout [String]) -> Bool) -> Bool {
        switch kind {
        case .pane:
            body(&data.panes)
        case .session:
            body(&data.sessions)
        case .host:
            body(&data.hosts)
        case .provider:
            body(&data.providers)
        }
    }
}
