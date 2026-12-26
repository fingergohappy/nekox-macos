import Foundation

/// When the user was last in each agent, and since when it waits or is unread. The list by status is in this order.
public struct AgentTimes: Sendable, Equatable {
    public enum News: String, Codable, Sendable {
        case waiting, unread
    }

    public struct Since: Codable, Sendable, Equatable {
        public let news: News
        public let doneRev: UInt64
        public let date: Date
    }

    private struct Contents: Codable {
        var opened: [String: Date]
        var news: [String: Since]
    }

    /// A stay in an agent that the user only stepped to. It is kept apart, because it changes nothing in the list yet.
    public struct Visit: Sendable, Equatable {
        let key: String
        let since: Date
    }

    /// An agent the user steps past on the way to another one was not opened. After this long it was.
    static let stay: TimeInterval = 2
    /// Closed windows are not told apart from those of a host that is offline, so the oldest ones make room.
    static let maxCount = 500

    public let fileURL: URL?
    public private(set) var opened: [String: Date] = [:]
    public private(set) var news: [String: Since] = [:]

    /// A missing or damaged file means that nothing is known: nothing in it is worth an error.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let contents = try? JSONDecoder().decode(Contents.self, from: data)
        else { return }
        opened = contents.opened
        news = contents.news
    }

    public func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(Contents(opened: opened, news: news)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Notes that the terminal of `key` has the focus. Returns true when the order changed.
    ///
    /// With `inPassing` it counts only once the user goes on from there: if it moved up at once,
    /// the next step would lead back to where they came from.
    public mutating func open(_ key: String, inPassing: Bool, visit: inout Visit?, now: Date = Date()) -> Bool {
        let before = opened
        if let last = visit, last.key != key || !inPassing {
            if last.key != key, now.timeIntervalSince(last.since) >= Self.stay {
                opened[last.key] = max(last.since, opened[last.key] ?? .distantPast)
            }
            visit = nil
        }
        if inPassing {
            if visit == nil { visit = Visit(key: key, since: now) }
        } else if opened.max(by: { $0.value < $1.value })?.key != key {
            // The same agent reports its focus again and again.
            opened[key] = now
        }
        if opened.count > Self.maxCount {
            opened = Dictionary(uniqueKeysWithValues: opened.sorted { $0.value > $1.value }.prefix(Self.maxCount).map { ($0.key, $0.value) })
        }
        return opened != before
    }

    /// Notes that the focus left the terminal. What the user does elsewhere is no stay in the agent.
    public static func leave(_ visit: inout Visit?, now: Date = Date()) {
        if let last = visit, now.timeIntervalSince(last.since) < stay { visit = nil }
    }

    /// Notes which agents began or ceased to wait or to be unread. Returns true when any did.
    public mutating func update(items: [AgentItem], now: Date = Date()) -> Bool {
        var next = news
        for item in items {
            guard let kind: News = item.isWaitingForConfirmation ? .waiting : item.isUnreadCompletion ? .unread : nil else {
                next[item.key] = nil
                continue
            }
            // It can finish once more before the user has read the first result.
            if let known = next[item.key], known.news == kind, kind == .waiting || known.doneRev == item.pane.doneRev { continue }
            next[item.key] = Since(news: kind, doneRev: item.pane.doneRev, date: now)
        }
        if next.count > Self.maxCount {
            next = Dictionary(uniqueKeysWithValues: next.sorted { $0.value.date > $1.value.date }.prefix(Self.maxCount).map { ($0.key, $0.value) })
        }
        guard next != news else { return false }
        news = next
        return true
    }
}
