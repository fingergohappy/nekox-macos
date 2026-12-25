import Foundation

/// An agent and the one it works for: whoever dispatched to it last, else whoever opened it.
public struct ChildRecord: Codable, Sendable, Equatable {
    public let parent: String
    public let child: String
    public var title: String
    public var headline: String
    public var provider: AgentProvider
    public var hostID: String
    public var hostLabel: String
    public var session: String
    /// Nil when the parent opened it and has not dispatched to it.
    public var dispatchedAt: Date?
    /// When the last dispatched task was reported as done.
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
        var expanded: [String]
    }

    public let fileURL: URL?
    /// By child, so that each one has a single place.
    public private(set) var records: [String: ChildRecord] = [:]
    /// Parents whose children are listed right below them.
    public var expanded: Set<String> = []

    /// A missing or damaged file means an empty history: nothing in it is worth an error.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let contents = try? JSONDecoder().decode(Contents.self, from: data)
        else { return }
        records = Dictionary(contents.records.map { ($0.child, $0) }, uniquingKeysWith: { first, _ in first })
        expanded = Set(contents.expanded)
    }

    public func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let contents = Contents(records: records.values.sorted { $0.child < $1.child }, expanded: expanded.sorted())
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

        func parent(of key: String) -> String? { next[key]?.parent ?? openers[key] }
        func isBelow(_ key: String, _ ancestor: String) -> Bool {
            var seen: Set<String> = []
            var current = key
            while seen.insert(current).inserted, let up = parent(of: current) {
                if up == ancestor { return true }
                current = up
            }
            return false
        }

        for (child, opener) in openers where live[child] != nil {
            if let record = next[child], record.parent == opener || live[record.parent] != nil || !isOnline(record.parent) { continue }
            next[child] = Self.record(parent: opener, child: child, item: live[child])
        }

        let arrived = edges.filter { !$0.isInternalReply && ["delivered", "queued"].contains($0.status.lowercased()) }
        let groups = Dictionary(grouping: arrived, by: { [$0.senderPaneKey, $0.targetPaneKey] }).map { pair, group in
            (
                sender: pair[0],
                child: pair[1],
                latest: group.max { $0.createdAt < $1.createdAt } ?? group[0],
                // Without a readable time it counts as long over, rather than as new on every update.
                updated: group.compactMap { Self.date($0.updatedAt) ?? Self.date($0.createdAt) }.max() ?? .distantPast,
                isActive: group.contains(where: \.isActive)
            )
        }
        for group in groups.sorted(by: { ($0.latest.createdAt, $0.sender) < ($1.latest.createdAt, $1.sender) }) {
            let (sender, child) = (group.sender, group.child)
            let sentAt = Self.date(group.latest.createdAt) ?? group.updated
            let finished = group.isActive ? nil : group.updated
            if next[child]?.parent != sender || next[child]?.dispatchedAt == nil {
                if let finished, now.timeIntervalSince(finished) > Self.lifetime { continue }
            }
            if next[child]?.parent != sender {
                // Reporting back to an agent you work for doesn't make it work for you.
                guard sender != child, live[sender] != nil, !isBelow(sender, child) else { continue }
                if let current = next[child], let known = current.dispatchedAt, known >= sentAt,
                   live[current.parent] != nil || !isOnline(current.parent) { continue }
                if let target = live[child], !target.provider.isAgent { continue }
                let isGone = live[child] == nil && isOnline(child)
                let ended = finished ?? (isGone ? group.updated : nil)
                if let ended, now.timeIntervalSince(ended) > Self.lifetime { continue }
                var record = Self.record(parent: sender, child: child, item: live[child])
                if isGone { record.closedAt = ended }
                next[child] = record
            }
            next[child]?.dispatchedAt = sentAt
            next[child]?.finishedAt = finished
            next[child]?.headline = group.latest.headline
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
        let isWorthSaving = withoutTitles(next) != withoutTitles(records)
        records = next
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
