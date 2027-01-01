import AppKit

/// When somebody last did something in Nekox on this Mac. A pane can be open on several devices, and it has the size of the one that
/// was used last. News from Axon, a new title or a new layout also give the focus and new sizes, and those are from nobody.
@MainActor
enum UserActivity {
    /// So long after a key or a click, what the app does is because of it.
    static let span: Duration = .seconds(1)

    private static var last: ContinuousClock.Instant?, lastKey: ContinuousClock.Instant?
    private static var monitor: Any?

    static var isRecent: Bool { last.map { $0.duration(to: .now) < span } ?? false }

    /// What can wait waits until the keys are over.
    static var isTyping: Bool { lastKey.map { $0.duration(to: .now) < span } ?? false }

    static func note() { last = .now }
    static func noteKey() { (last, lastKey) = (.now, .now) }
    static func forget() { (last, lastKey) = (nil, nil) }

    static func watch() {
        guard monitor == nil else { return }
        let types: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .scrollWheel]
        monitor = NSEvent.addLocalMonitorForEvents(matching: types) { event in
            // What is left of a movement goes on by itself.
            if event.type != .scrollWheel || event.momentumPhase.isEmpty { MainActor.assumeIsolated { event.type == .keyDown ? noteKey() : note() } }
            return event
        }
        // The keys and clicks that lead to these do not come through the app.
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification, NSMenu.didSendActionNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in MainActor.assumeIsolated { note() } }
        }
    }
}
