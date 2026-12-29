import AppKit

/// Whether a window can be in front of the user. The one place for all who ask.
struct WindowSight {
    var isWindowVisible: Bool
    var isOcclusionVisible: Bool
    var isMiniaturized: Bool
    /// Known before the system says that the window is covered.
    var isOnActiveSpace: Bool
    var isAppHidden: Bool

    var isSeen: Bool { isWindowVisible && isOcclusionVisible && !isMiniaturized && isOnActiveSpace && !isAppHidden }
}

extension WindowSight {
    @MainActor
    init(_ window: NSWindow?) {
        self.init(
            isWindowVisible: window?.isVisible ?? false,
            isOcclusionVisible: window?.occlusionState.contains(.visible) ?? false,
            isMiniaturized: window?.isMiniaturized ?? false,
            isOnActiveSpace: window?.isOnActiveSpace ?? false,
            isAppHidden: NSApp?.isHidden ?? false
        )
    }
}

/// Whether the screens show the user anything: they are awake, and nobody has locked them.
@MainActor
final class ScreenWatch {
    static let shared = ScreenWatch()

    private var wentToSleep: ContinuousClock.Instant?
    private let readsLocked: () -> Bool
    private let readsAsleep: () -> Bool
    private var handlers: [UUID: () -> Void] = [:]

    /// What it says when it locks or unlocks can have no counterpart, as with a screen saver. So only its answer counts, and that is
    /// asked for again a moment later, when it has surely changed.
    var isLocked: Bool { readsLocked() }
    var recheckDelay = Duration.seconds(1)
    /// The screens are still on when the Mac is about to sleep. Later its own answer is enough here too.
    var isAsleep: Bool { readsAsleep() || wentToSleep.map { .now - $0 < timeToSleep } == true }
    var timeToSleep = Duration.seconds(5)
    var isOn: Bool { !isLocked && !isAsleep }

    init(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributed: NotificationCenter = DistributedNotificationCenter.default(),
        readsLocked: @escaping () -> Bool = { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false },
        readsAsleep: @escaping () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    ) {
        self.readsLocked = readsLocked
        self.readsAsleep = readsAsleep
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ change: @escaping @MainActor (ScreenWatch) -> Void) {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    change(self)
                    self.tell()
                }
            }
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            on(distributed, .init(name)) { screens in
                Task { [weak screens, delay = screens.recheckDelay] in
                    try? await Task.sleep(for: delay)
                    screens?.tell()
                }
            }
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] { on(workspace, name) { $0.wentToSleep = .now } }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] { on(workspace, name) { $0.wentToSleep = nil } }
    }

    private func tell() { handlers.values.forEach { $0() } }

    /// Until `stop` gets what this returns.
    func observe(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func stop(_ id: UUID) { handlers[id] = nil }
}

extension NSWindow {
    /// Where these windows of the app are, on the screen, as far as they are in front of this one.
    func frames(inFront others: [NSWindow?]) -> [NSRect] {
        let others = others.compactMap(\.self).filter(\.isVisible)
        guard !others.isEmpty else { return [] }
        let above = (NSWindow.windowNumbers(options: []) ?? []).map(\.intValue).prefix { $0 != windowNumber }
        return others.filter { above.contains($0.windowNumber) }.map(\.frame)
    }
}
