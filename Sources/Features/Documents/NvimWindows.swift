import Foundation

/// The windows with Neovim that the document window opened, and where the user was before.
struct NvimWindows {
    struct Ended: Equatable {
        let paneKey: String
        /// The tab the user had in front.
        let before: UUID?
    }

    private var open: [String: (hostID: String, before: UUID?)] = [:]

    mutating func add(_ paneKey: String, on hostID: String, before: UUID?) {
        open[paneKey] = (hostID, before)
    }

    /// Takes out those that are gone. A host that is away for a moment lists nothing, which means nothing.
    mutating func takeEnded(in snapshots: [HostSnapshot]) -> [Ended] {
        guard !open.isEmpty else { return [] }
        let online = snapshots.filter(\.online)
        let keys = Set(online.flatMap(\.items).map(\.key))
        let hosts = Set(online.flatMap { [$0.host.id, $0.host.effectiveLabel] + $0.items.map(\.pane.hostID) })
        let ended = open.filter { !keys.contains($0.key) && hosts.contains($0.value.hostID) }
        ended.keys.forEach { open[$0] = nil }
        return ended.map { Ended(paneKey: $0.key, before: $0.value.before) }
    }
}
