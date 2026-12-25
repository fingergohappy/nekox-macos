import Foundation

/// An agent and the one that opened it. A dispatch between two windows the user opened makes neither a child.
public struct ChildRecord: Codable, Sendable, Equatable {
    public let parent: String
    public let child: String
    public var title: String
    public var headline: String
    public var provider: AgentProvider
    public var hostID: String
    public var hostLabel: String
    public var session: String
    /// Nil when the parent has not dispatched to it.
    public var dispatchedAt: Date?
    /// When the last task from its parent was reported as done.
    public var finishedAt: Date?
    /// When the window, or the agent in it, was gone.
    public var closedAt: Date?

    public var endedAt: Date? { finishedAt ?? closedAt }

    mutating func describe(_ item: AgentItem) {
        title = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        provider = item.provider
        hostID = item.pane.hostID
        hostLabel = item.pane.hostLabel
        session = item.pane.session
    }

    /// Stands in for the window after it is gone.
    var closedItem: AgentItem {
        AgentItem(
            key: child,
            pane: PaneInfo(
                hostID: hostID,
                hostLabel: hostLabel,
                paneID: String(child.drop { $0 != ":" }.dropFirst()),
                session: session,
                windowName: title,
                backendKind: .native
            ),
            provider: provider,
            state: .idle,
            displayName: title
        )
    }
}

/// Remembers the children of each agent. Axon deletes a finished dispatch as soon as its window is
/// closed, so without this a parent would lose its children the moment they are done.
public struct ChildHistory: Sendable, Equatable {
    /// How long a finished child stays listed.
    public static let lifetime: TimeInterval = 24 * 60 * 60

    private struct Contents: Codable {
        var records: [ChildRecord]
        /// Missing in files from when children were folded unless listed as expanded.
        var folded: [String]?
    }

    public let fileURL: URL?
    /// By child, so that each one has a single place.
    public private(set) var records: [String: ChildRecord] = [:]
    /// Parents whose children the user folded.
    public var folded: Set<String> = []

    /// A missing or damaged file means an empty history: nothing in it is worth an error.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let contents = try? JSONDecoder().decode(Contents.self, from: data)
        else { return }
        records = Dictionary(contents.records.map { ($0.child, $0) }, uniquingKeysWith: { first, _ in first })
        folded = Set(contents.folded ?? [])
    }

    public func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let contents = Contents(records: records.values.sorted { $0.child < $1.child }, folded: folded.sorted())
        guard let data = try? encoder.encode(contents) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Returns true when something worth saving changed. A new title alone is not: agents change it all the time.
    public mutating func update(
        items: [AgentItem],
        openers: [String: String],
        edges: [AxonDispatchEdge],
        isOnline: (_ key: String) -> Bool,
        now: Date = Date()
    ) -> Bool {
        let live = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var next = records

        // Also moves the ones that were listed below an agent that only dispatched to them.
        for (child, item) in live where item.provider.isAgent {
            guard let opener = openers[child] else { next[child] = nil; continue }
            if next[child]?.parent != opener { next[child] = Self.record(parent: opener, child: child, item: item) }
        }

        let arrived = edges.filter { !$0.isInternalReply && ["delivered", "queued"].contains($0.status.lowercased()) }
        for (child, group) in Dictionary(grouping: arrived.filter { next[$0.targetPaneKey]?.parent == $0.senderPaneKey }, by: \.targetPaneKey) {
            let latest = group.max { $0.createdAt < $1.createdAt } ?? group[0]
            // Without a readable time it counts as long over, rather than as new on every update.
            let updated = group.compactMap { Self.date($0.updatedAt) ?? Self.date($0.createdAt) }.max() ?? .distantPast
            let finished = group.contains(where: \.isActive) ? nil : updated
            if next[child]?.dispatchedAt == nil, let finished, now.timeIntervalSince(finished) > Self.lifetime { continue }
            next[child]?.dispatchedAt = Self.date(latest.createdAt) ?? updated
            next[child]?.finishedAt = finished
            next[child]?.headline = latest.headline
        }

        for (child, var record) in next {
            let item = live[child].flatMap { $0.provider.isAgent ? $0 : nil }
            if let item {
                record.describe(item)
                record.closedAt = nil
            } else if live[child] != nil || isOnline(child) {
                record.closedAt = record.closedAt ?? now
            }
            next[child] = record
            guard let ended = record.endedAt, now.timeIntervalSince(ended) > Self.lifetime else { continue }
            if let item, let opener = openers[child] {
                // Whoever opened it keeps it, without the old task.
                next[child] = Self.record(parent: opener, child: child, item: item)
            } else {
                next[child] = nil
            }
        }

        func withoutTitles(_ records: [String: ChildRecord]) -> [String: ChildRecord] {
            records.mapValues {
                var record = $0
                record.title = ""
                return record
            }
        }
        // An agent that opens another one after all of its children are gone starts unfolded again.
        let stillFolded = folded.intersection(next.values.map(\.parent))
        let isWorthSaving = withoutTitles(next) != withoutTitles(records) || stillFolded != folded
        records = next
        folded = stillFolded
        return isWorthSaving
    }

    private static func record(parent: String, child: String, item: AgentItem?) -> ChildRecord {
        let host = String(child.prefix { $0 != ":" })
        var record = ChildRecord(
            parent: parent, child: child, title: "", headline: "", provider: .shell, hostID: host, hostLabel: host, session: ""
        )
        if let item { record.describe(item) }
        return record
    }

    private static func date(_ raw: String) -> Date? {
        (try? Date.ISO8601FormatStyle().parse(raw))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
    }
}
