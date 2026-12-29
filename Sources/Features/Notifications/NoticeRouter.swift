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
    /// The user sees the main window, and what it shows there.
    var canSee: () -> Bool = { false }
    /// The panes that the user looks at.
    var keysInView: () -> Set<String> = { [] }
    var isMuted: () -> Bool = { false }
    var showInApp: ([NotificationEvent]) -> Void = { _ in }
    /// Takes back what the user has not seen in the app: it waits for its turn, or was there only for a moment.
    var takeQueued: () -> [NotificationEvent] = { [] }
    var dropQueued: (Set<String>) -> Void = { _ in }

    /// One after another, so that an older message never replaces a newer one of the same pane.
    private var outbox: [NotificationEvent] = []
    private var isSending = false
    /// Since the last one was given to the system. It can still be on its way then, and cannot be taken back.
    private var openedMeanwhile: Set<String> = []
    /// A system that does not answer must not hold back all the others.
    var patience = Duration.seconds(5)
    /// The system does not show these. They wait for the user.
    private var kept: [NotificationEvent] = []

    var isKeeping: Bool { !kept.isEmpty }

    init(system: any SystemNotices) { self.system = system }

    func notify(_ events: [NotificationEvent]) {
        // Every update of the panes gets here, mostly with nothing.
        guard !events.isEmpty || isKeeping else { return }
        if canSee() {
            showKept()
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
        Task { [weak self] in
            while await self?.sendNext() == true {}
        }
    }

    /// False if there is none.
    private func sendNext() async -> Bool {
        let isUsable = await answer { [system] in await system.isUsable() }
        // Opened meanwhile.
        guard !outbox.isEmpty else {
            isSending = false
            return false
        }
        let event = outbox.removeFirst(), key = event.itemKey
        guard !isMuted() else { return true }
        openedMeanwhile = []
        let isSent = !canSee() && isUsable ? await answer { [system] in await system.add(event) } : false
        if openedMeanwhile.contains(key) || keysInView().contains(key) {
            system.withdraw(itemKeys: [key])
        } else if !isSent {
            keep(event)
        }
        return true
    }

    /// False if none comes.
    private func answer(_ ask: @escaping @MainActor () async -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            let reply = Reply(continuation)
            let limit = Task { [patience] in
                try? await Task.sleep(for: patience)
                reply.give(false)
            }
            Task {
                reply.give(await ask())
                limit.cancel()
            }
        }
    }

    /// Only the first one counts.
    @MainActor private final class Reply {
        private var continuation: CheckedContinuation<Bool, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func give(_ value: Bool) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    /// The system is about to show it while Nekox is the active app. False if it must not: the app does it, or the user sees the pane.
    /// Nil is a test, which shows what the system does.
    func mayPresent(_ event: NotificationEvent?) -> Bool {
        if isMuted() { return false }
        guard let event else { return true }
        if openedMeanwhile.contains(event.itemKey) || keysInView().contains(event.itemKey) { return false }
        guard canSee() else { return true }
        show([event])
        return false
    }

    /// The window can be in view again, or out of it.
    func sightChanged() {
        opened(keysInView())
        if canSee() { showKept() } else { send(takeQueued()) }
    }

    private func showKept() {
        guard !kept.isEmpty else { return }
        let events = kept
        kept = []
        show(events)
    }

    /// The user looks at these, and needs no notice of them any more.
    func opened(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        openedMeanwhile.formUnion(keys)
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
