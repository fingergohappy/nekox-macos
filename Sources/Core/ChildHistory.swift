import Foundation

/// An agent and the one that opened it. A dispatch between two windows the user opened makes neither a child.
public struct ChildRecord: Codable, Sendable, Equatable {
    public let parent: String
    public let child: String
    public var headline: String
    /// Nil when the parent has not dispatched to it.
    public var dispatchedAt: Date?
    /// When the last task from its parent was reported as done.
    public var finishedAt: Date?
}

/// Remembers who opened each agent that is still there, and what became of the task it got.
public struct ChildHistory: Sendable, Equatable {
    /// How long the result of a task is shown.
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

    /// Returns true when something changed. `unlisted` are agents without a row. What they opened is below their parent.
    public mutating func update(
        items: [AgentItem],
        openers: [String: String],
        edges: [AxonDispatchEdge],
        isOnline: (_ key: String) -> Bool,
        unlisted: Set<String> = [],
        now: Date = Date()
    ) -> Bool {
        let live = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var next = records

        // Also moves the ones that were listed below an agent that only dispatched to them.
        for (child, item) in live where item.provider.isAgent {
            guard let opener = openers[child] else { next[child] = nil; continue }
            if next[child]?.parent != opener { next[child] = ChildRecord(parent: opener, child: child, headline: "") }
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

        for (child, record) in next {
            // The window is closed, or the agent in it has quit. A host that is offline says nothing about either.
            let isGone = live[child].map { !$0.provider.isAgent } ?? isOnline(child)
            guard !isGone else { next[child] = nil; continue }
            guard let finished = record.finishedAt, now.timeIntervalSince(finished) > Self.lifetime else { continue }
            next[child] = openers[child].map { ChildRecord(parent: $0, child: child, headline: "") }
        }

        // An agent that opens another one after all of its children are gone starts unfolded again.
        let stillFolded = folded.intersection(next.values.filter { !unlisted.contains($0.child) }.map { record in
            var parent = record.parent
            var seen: Set<String> = []
            while unlisted.contains(parent), seen.insert(parent).inserted, let up = next[parent]?.parent { parent = up }
            return parent
        })
        let isChanged = next != records || stillFolded != folded
        records = next
        folded = stillFolded
        return isChanged
    }

    private static func date(_ raw: String) -> Date? {
        (try? Date.ISO8601FormatStyle().parse(raw))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
    }
}
