import AppKit

/// How much of a cat there has to be.
enum CatSight: Equatable {
    /// Its tab is not in front, or it is in no window. The view is asked to draw before the user sees it again.
    case away
    /// Its window is covered, minimized or on another Space, or the screen is off. The window can come back before Nekox hears of it.
    case unseen
    case seen
}

@MainActor
protocol WatchedCat: AnyObject {
    var sight: CatSight { get }
    /// Whether it has something to play at all.
    var wantsToMove: Bool { get }
    var isWaking: Bool { get }
    /// 2: the keys go there. 1: they would if its window were in front. 0: neither.
    var focus: Int { get }
    func follow(sight: CatSight, moves: Bool)
}

/// Lets one cat move at a time, and none that nobody looks at.
@MainActor
final class CatWatch {
    static let shared = CatWatch()

    private let cats = NSHashTable<AnyObject>.weakObjects()
    private let screens: ScreenWatch
    /// Tests have windows that nobody can see.
    var sight: (NSWindow?) -> WindowSight
    private weak var last: (any WatchedCat)?
    private var timer: Task<Void, Never>?
    private(set) var isUserAway = false
    private var isUpdating = false, isStale = false
    /// The user wants characters that move.
    var mayMove = true { didSet { if mayMove != oldValue { update() } } }

    /// After so many seconds without a key or the mouse, nobody looks.
    var idleLimit = 300.0
    /// How often it asks whether the user is back. Only then does it ask at all.
    var askAgain = 2.0
    var idleSeconds: () -> Double = {
        CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0
    }

    init(center: NotificationCenter = .default, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, screens: ScreenWatch = .shared,
         sight: @escaping (NSWindow?) -> WindowSight = { WindowSight($0) }) {
        (self.screens, self.sight) = (screens, sight)
        for name in [
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.didBecomeKeyNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification,
        ] { on(center, name) }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] { on(workspace, name) }
        _ = screens.observe { [weak self] in self?.update() }
    }

    private func on(_ center: NotificationCenter, _ name: Notification.Name) {
        _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }

    func sees(_ window: NSWindow?) -> Bool { sight(window).isSeen && screens.isOn }

    func add(_ cat: any WatchedCat) {
        cats.add(cat)
        update()
    }

    func remove(_ cat: any WatchedCat) {
        cats.remove(cat)
        update()
    }

    func update() {
        // A cat that follows can change something itself.
        guard !isUpdating else { return isStale = true }
        isUpdating = true
        defer { isUpdating = false }
        repeat {
            isStale = false
            let all = cats.allObjects.compactMap { $0 as? any WatchedCat }.map { ($0, $0.sight) }
            let ready = mayMove ? all.filter { $0.1 == .seen && $0.0.wantsToMove }.map(\.0) : []
            watchUser(!ready.isEmpty)
            let chosen = isUserAway ? nil : Self.choose(from: ready.filter(\.isWaking), last) ?? Self.choose(from: ready, last)
            if let chosen { last = chosen }
            // The one that stops comes first.
            for (cat, sight) in all where cat !== chosen { cat.follow(sight: sight, moves: false) }
            chosen?.follow(sight: .seen, moves: true)
        } while isStale
    }

    /// The one with the focus. Without any, it stays the same one.
    private static func choose(from cats: [any WatchedCat], _ last: (any WatchedCat)?) -> (any WatchedCat)? {
        let most = cats.map(\.focus).max(), best = cats.filter { $0.focus == most }
        return best.first { $0 === last } ?? best.first
    }

    /// One look when the time can be over, and more of them only while the user is away.
    private func watchUser(_ isNeeded: Bool) {
        timer?.cancel()
        timer = nil
        guard isNeeded else { return isUserAway = false }
        let asked = idleSeconds(), idle = asked.isFinite ? max(0, asked) : 0
        isUserAway = idle >= idleLimit
        let next = isUserAway ? askAgain : idleLimit - idle + 0.05
        timer = Task { @MainActor [weak self] in
            guard (try? await Task.sleep(for: .seconds(next), tolerance: .seconds(next / 10))) != nil else { return }
            self?.update()
        }
    }
}
