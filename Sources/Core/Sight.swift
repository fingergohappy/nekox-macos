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

    private var wasLocked = false
    private var wentToSleep = false
    private let readsLocked: () -> Bool
    private let readsAsleep: () -> Bool
    private var handlers: [UUID: () -> Void] = [:]

    /// The system says it before its own answer changes, so both count.
    var isLocked: Bool { wasLocked || readsLocked() }
    var isAsleep: Bool { wentToSleep || readsAsleep() }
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
                    self.handlers.values.forEach { $0() }
                }
            }
        }
        on(distributed, .init("com.apple.screenIsLocked")) { $0.wasLocked = true }
        on(distributed, .init("com.apple.screenIsUnlocked")) { $0.wasLocked = false }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] { on(workspace, name) { $0.wentToSleep = true } }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] { on(workspace, name) { $0.wentToSleep = false } }
    }

    /// Until `stop` gets what this returns.
    func observe(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func stop(_ id: UUID) { handlers[id] = nil }
}

extension NSWindow {
    /// Whether one of these windows of the app is in front of that part of this one, on the screen.
    func isCovered(in area: NSRect, by others: [NSWindow?]) -> Bool {
        let above = (NSWindow.windowNumbers(options: []) ?? []).map(\.intValue).prefix { $0 != windowNumber }
        return others.contains { other in
            guard let other else { return false }
            return above.contains(other.windowNumber) && other.isVisible && other.frame.intersects(area)
        }
    }
}
