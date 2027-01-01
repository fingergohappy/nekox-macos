import Foundation

/// What the user can do with the sleep of an agent: the same in the menu, on the button and with the key.
struct SleepSwitch: Equatable {
    let wakes: Bool
    /// Not while it is on its way from one to the other.
    let isReady: Bool

    /// Nil for what can never sleep. What only cannot sleep now says so when it is asked.
    init?(_ item: AgentItem) {
        guard item.canSleep else { return nil }
        wakes = item.sleep != nil
        isReady = item.sleep.map { [.asleep, .failed].contains($0.state) } ?? true
    }

    var icon: String { wakes ? "sun.max" : "moon" }
    @MainActor var title: String { wakes ? L10n.s("唤醒", "Wake Up") : L10n.s("休眠", "Sleep") }
}

/// One request at a time for each agent, however often the user asks.
@MainActor
final class SleepRequests {
    private var running: Set<String> = []
    /// How long the list may take to show what the answer has said.
    var patience = Duration.seconds(3)

    /// `work` returns what to do if the list never shows the change, or nil if nothing has changed.
    func run(_ key: String, until isShown: @escaping @MainActor () -> Bool, _ work: @escaping @MainActor () async -> (@MainActor () -> Void)?) {
        guard running.insert(key).inserted else { return }
        Task { @MainActor in
            if let giveUp = await work() {
                let end = ContinuousClock.now + patience
                while !isShown(), .now < end { try? await Task.sleep(for: .milliseconds(20)) }
                if !isShown() { giveUp() }
            }
            running.remove(key)
        }
    }
}
