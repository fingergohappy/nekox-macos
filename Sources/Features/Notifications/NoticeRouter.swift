import Foundation

/// The notifications of the system, as far as Nekox needs them.
@MainActor
protocol SystemNotices: AnyObject {
    /// Whether the user gets to see them: allowed, and not switched off.
    func isUsable() async -> Bool
    /// False if the system did not take it.
    func add(_ event: NotificationEvent) async -> Bool
    /// Also from Notification Center.
    func withdraw(itemKeys: Set<String>)
}

/// Tells the user of a message once: in the app while its window is in view, and by the system otherwise.
@MainActor
final class NoticeRouter {
    private let system: any SystemNotices
    /// The user sees the main window.
    var canSee: () -> Bool = { false }
    /// The panes that the user looks at.
    var keysInView: () -> Set<String> = { [] }
    var isMuted: () -> Bool = { false }
    var showInApp: ([NotificationEvent]) -> Void = { _ in }
    /// Takes back what waits for its turn in the app and was never shown.
    var takeQueued: () -> [NotificationEvent] = { [] }
    var dropQueued: (Set<String>) -> Void = { _ in }

    /// One after another, so that an older message never replaces a newer one of the same pane.
    private var outbox: [NotificationEvent] = []
    private var isSending = false
    /// The system does not show these. They wait for the user.
    private var kept: [NotificationEvent] = []

    init(system: any SystemNotices) { self.system = system }

    func notify(_ events: [NotificationEvent]) {
        // Every update of the panes gets here, mostly with nothing.
        guard !events.isEmpty else { return }
        if canSee() {
            cameBack()
            showInApp(events)
        } else {
            send(takeQueued() + events)
        }
    }

    /// The user has left before these were shown.
    func send(_ events: [NotificationEvent]) {
        guard !isMuted() else { return }
        for event in events { Self.put(event, in: &outbox) }
        guard !isSending, !outbox.isEmpty else { return }
        isSending = true
        Task {
            while !outbox.isEmpty {
                let isUsable = await system.isUsable()
                // Opened meanwhile.
                guard !outbox.isEmpty else { break }
                let event = outbox.removeFirst()
                if isMuted() { continue }
                if !canSee(), isUsable, await system.add(event) {
                    if keysInView().contains(event.itemKey) { system.withdraw(itemKeys: [event.itemKey]) }
                } else {
                    keep(event)
                }
            }
            isSending = false
        }
    }

    /// The system is about to show it while Nekox is the active app. False if it must not: the app does it, or the user sees the pane.
    func mayPresent(_ event: NotificationEvent) -> Bool {
        if isMuted() { return false }
        guard canSee() else { return true }
        show([event])
        return false
    }

    /// The window can be in view again.
    func cameBack() {
        guard canSee() else { return }
        opened(keysInView())
        let events = kept
        kept = []
        show(events)
    }

    /// The user looks at these, and needs no notice of them any more.
    func opened(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        outbox.removeAll { keys.contains($0.itemKey) }
        kept.removeAll { keys.contains($0.itemKey) }
        dropQueued(keys)
        system.withdraw(itemKeys: keys)
    }

    private func keep(_ event: NotificationEvent) {
        // The user can be back by now.
        if canSee() { show([event]) } else { Self.put(event, in: &kept) }
    }

    private func show(_ events: [NotificationEvent]) {
        let inView = keysInView(), events = events.filter { !inView.contains($0.itemKey) }
        if !isMuted(), !events.isEmpty { showInApp(events) }
    }

    /// Only the last one of a pane counts.
    private static func put(_ event: NotificationEvent, in events: inout [NotificationEvent]) {
        events.removeAll { $0.itemKey == event.itemKey }
        events.append(event)
    }
}
