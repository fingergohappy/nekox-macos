import AppKit

/// Tells what the user means with the wheel or two fingers: another picture, or a move within the one there is.
/// A gesture is one or the other to its end, and brings one picture at most.
@MainActor
final class PictureScroller {
    private enum Gesture {
        /// Not enough of it yet. The events wait for whom they are for.
        case undecided([NSEvent])
        case swiping
        /// The fingers are gone, but what rolls on is still of that swipe.
        case swiped
        case passing
    }

    /// How long the fingers move before the first event tells of it.
    private static let frame: TimeInterval = 1 / 60
    /// The least distance that has a direction.
    private static let slack: CGFloat = 4
    /// Turns of a wheel that are further apart have nothing to do with each other.
    private static let pause: TimeInterval = 0.3
    /// A wheel that spins fast brings no more pictures than anyone can see.
    private static let wheelInterval: TimeInterval = 0.15
    /// As far as a wheel without notches turns for a picture.
    private static let wheelDistance: CGFloat = 30

    /// Whether the picture can still move that way, to the right above zero.
    var canPan: (CGFloat) -> Bool = { _ in false }
    /// Otherwise a wheel scrolls up and down in it.
    var showsWhole: () -> Bool = { true }
    /// Everything that is not for another picture.
    var onPass: (NSEvent) -> Void = { _ in }
    var onWheel: (_ step: Int) -> Void = { _ in }
    var onSwipeStart: () -> Void = {}
    /// How far the fingers are from where they started.
    var onSwipe: (_ distance: CGFloat) -> Void = { _ in }
    /// Points in a second. None if the system took the gesture away.
    var onSwipeEnd: (_ speed: CGFloat?) -> Void = { _ in }

    private var gesture = Gesture.passing
    private var way = CGPoint.zero
    private var last: [(time: TimeInterval, x: CGFloat)] = []
    private var wheelTime: TimeInterval = 0
    private var changeTime: TimeInterval = 0
    private var wheelWay: CGFloat = 0
    private var wheelPans = false

    func handle(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty else {
            // What rolls on after a swipe would bring more pictures, or move the new one.
            if case .passing = gesture { onPass(event) }
            return
        }
        guard !event.phase.isEmpty else { return turn(event) }
        if !event.phase.isDisjoint(with: [.mayBegin, .began]) {
            drop()
            gesture = .undecided([])
            way = .zero
            last = [(event.timestamp - Self.frame, 0)]
            // Two fingers that only rest there.
            if event.phase.contains(.mayBegin) { return onPass(event) }
        }
        way.x += event.scrollingDeltaX
        way.y += event.scrollingDeltaY
        // A flick can be over before it is clear that it is one.
        last.append((event.timestamp, way.x))
        last.removeAll { event.timestamp - $0.time > 0.1 }
        let isOver = !event.phase.isDisjoint(with: [.ended, .cancelled])
        switch gesture {
        case .passing:
            onPass(event)
        case let .undecided(waiting):
            let events = waiting + [event]
            if max(abs(way.x), abs(way.y)) < Self.slack, !isOver {
                gesture = .undecided(events)
            } else if abs(way.x) >= Self.slack, abs(way.x) > 1.5 * abs(way.y), !canPan(way.x) {
                gesture = .swiping
                onSwipeStart()
                swipe(event, isOver: isOver)
            } else {
                gesture = .passing
                events.forEach(onPass)
            }
        case .swiping:
            swipe(event, isOver: isOver)
        case .swiped:
            // This one began somewhere else, and is not for the pictures.
            guard !isOver else { return }
            gesture = .passing
            onPass(event)
        }
    }

    /// Whether Command makes a zoom of the event. A gesture that began without it stays what it was.
    func zooms(with event: NSEvent) -> Bool {
        if !event.phase.isDisjoint(with: [.changed, .stationary, .ended, .cancelled]) {
            switch gesture {
            case .undecided, .swiping: return false
            case .swiped, .passing: break
            }
        }
        drop()
        return true
    }

    /// Nothing more comes of the gesture there is.
    func drop() {
        if case .swiping = gesture { onSwipeEnd(nil) }
        gesture = .passing
    }

    private func swipe(_ event: NSEvent, isOver: Bool) {
        onSwipe(way.x)
        guard isOver else { return }
        gesture = .swiped
        let time = last.count > 1 ? event.timestamp - last[0].time : 0
        onSwipeEnd(event.phase.contains(.cancelled) ? nil : time > 0 ? (way.x - last[0].x) / time : 0)
    }

    /// A mouse with a wheel. Its events have no beginning and no end.
    private func turn(_ event: NSEvent) {
        var (x, y) = (event.scrollingDeltaX, event.scrollingDeltaY)
        if event.modifierFlags.contains(.shift), x == 0 { (x, y) = (y, 0) }
        let isSideways = abs(x) > abs(y)
        let delta = isSideways ? x : y
        guard delta != 0 else { return onPass(event) }
        if event.timestamp - wheelTime > Self.pause { (wheelPans, wheelWay) = (false, 0) }
        wheelTime = event.timestamp
        // At the end of the picture it takes a new start to get to the next one.
        if isSideways ? canPan(x) : !showsWhole() { wheelPans = true }
        guard !wheelPans else { return onPass(event) }
        wheelWay += delta
        guard !event.hasPreciseScrollingDeltas || abs(wheelWay) >= Self.wheelDistance,
              event.timestamp - changeTime >= Self.wheelInterval
        else { return }
        changeTime = event.timestamp
        wheelWay = 0
        onWheel(delta < 0 ? 1 : -1)
    }
}
