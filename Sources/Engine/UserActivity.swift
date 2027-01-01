import AppKit

/// When somebody last did something in Nekox on this Mac. A pane can be open on several devices, and it has the size of the one that
/// was used last. News from Axon, a new title or a new layout also give the focus and new sizes, and those are from nobody.
@MainActor
enum UserActivity {
    /// So long after a key or a click, what the app does is because of it.
    static let span: Duration = .seconds(1)

    private static var last: ContinuousClock.Instant?, lastKey: ContinuousClock.Instant?
    private static var monitor: Any?
    private static var observers: [any NSObjectProtocol] = []

    static var isRecent: Bool { last.map { $0.duration(to: .now) < span } ?? false }

    /// What can wait waits until the keys are over.
    static var isTyping: Bool { lastKey.map { $0.duration(to: .now) < span } ?? false }

    static func note() { last = .now }
    static func noteKey() {
        (last, lastKey) = (.now, .now)
        onKey.values.forEach { $0() }
    }

    /// For what has to stop with the first key.
    static var onKey: [UUID: @MainActor () -> Void] = [:]
    static func hasTyped(since start: ContinuousClock.Instant) -> Bool { lastKey.map { $0 > start } ?? false }

    /// Seconds since the last key or movement of the mouse, in any app.
    static func idleSeconds() -> Double {
        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null)
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }
    static func forget() { (last, lastKey) = (nil, nil) }

    static func watch() {
        guard monitor == nil else { return }
        let types: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .scrollWheel]
        monitor = NSEvent.addLocalMonitorForEvents(matching: types) { event in
            // What is left of a movement goes on by itself.
            if event.type != .scrollWheel || event.momentumPhase.isEmpty {
                // With ⌘ it is a command and no text.
                let isKey = event.type == .keyDown && !event.modifierFlags.contains(.command)
                MainActor.assumeIsolated { isKey ? noteKey() : note() }
            }
            return event
        }
        // The keys and clicks that lead to these do not come through the app.
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification, NSMenu.didSendActionNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in MainActor.assumeIsolated { note() } })
        }
    }

    /// For tests: as before anybody has asked for it.
    static func unwatch() {
        monitor.map(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
        (monitor, observers) = (nil, [])
    }
}
