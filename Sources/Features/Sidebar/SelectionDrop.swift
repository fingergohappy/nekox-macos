import AppKit
import SwiftUI

/// One edge of the highlight on its way. The system plays it, and this knows where it is on the screen.
struct SelectionDropEdge {
    struct Spring {
        let stiffness: Double
        /// 1 would not swing at all. It has to be less.
        let damping: Double
    }

    /// Seen from where it belongs.
    private(set) var offset = 0.0
    private(set) var speed = 0.0
    var spring = Spring(stiffness: 700, damping: 0.98)

    func after(_ time: Double) -> SelectionDropEdge {
        let own = spring.stiffness.squareRoot()
        let (fade, swing) = (own * spring.damping, own * (1 - spring.damping * spring.damping).squareRoot())
        let rest = (speed + fade * offset) / swing
        let (part, sine, cosine) = (exp(-fade * time), sin(swing * time), cos(swing * time))
        var edge = self
        edge.offset = part * (offset * cosine + rest * sine)
        edge.speed = part * swing * (rest * cosine - offset * sine) - fade * edge.offset
        return edge
    }

    mutating func goalMoved(by distance: Double) { offset -= distance }

    var isMoving: Bool { abs(offset) > 0.01 || abs(speed) > 1 }

    /// Goes on from its place and speed to where it belongs, with `extra` on top all the way.
    func animation(of keyPath: String, reversed: Bool = false, extra: Double = 0) -> CASpringAnimation {
        // Its speed is told as a part of the way, so there has to be one.
        let from = abs(offset) < 0.5 ? (speed > 0 ? -0.5 : 0.5) : offset
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.isAdditive = true
        animation.fromValue = (reversed ? -from : from) + extra
        animation.toValue = extra
        animation.mass = 1
        animation.stiffness = spring.stiffness
        animation.damping = 2 * spring.damping * spring.stiffness.squareRoot()
        animation.initialVelocity = -speed / from
        animation.duration = animation.settlingDuration
        return animation
    }
}

/// The highlight on its way to another row: the edge in front goes ahead, the edge behind follows.
struct SelectionDropMotion {
    private static let front = SelectionDropEdge.Spring(stiffness: 1500, damping: 0.86)
    private static let rowHeight = 33.0

    private(set) var goal: CGRect
    private var start: CFTimeInterval
    private var top = SelectionDropEdge(), bottom = SelectionDropEdge(), left = SelectionDropEdge(), right = SelectionDropEdge()

    init(at rect: CGRect, time: CFTimeInterval) { (goal, start) = (rect, time) }

    func frame(at time: CFTimeInterval) -> CGRect {
        let offsets = [left, top, right, bottom].map { $0.after(time - start).offset }
        return CGRect(
            x: goal.minX + offsets[0], y: goal.minY + offsets[1],
            width: goal.width + offsets[2] - offsets[0], height: goal.height + offsets[3] - offsets[1]
        )
    }

    /// Goes on from where it is and as fast as it is.
    mutating func move(to rect: CGRect, at time: CFTimeInterval) {
        let way = rect.midY - frame(at: time).midY
        for edge in [\Self.top, \.bottom, \.left, \.right] { self[keyPath: edge] = self[keyPath: edge].after(time - start) }
        top.goalMoved(by: rect.minY - goal.minY)
        bottom.goalMoved(by: rect.maxY - goal.maxY)
        left.goalMoved(by: rect.minX - goal.minX)
        right.goalMoved(by: rect.maxX - goal.maxX)
        // On a long way the edge behind would stay too far behind.
        let back = SelectionDropEdge.Spring(stiffness: min(1000, 420 * max(1, abs(way) / (6 * Self.rowHeight))), damping: 0.98)
        (top.spring, bottom.spring) = way > 0 ? (back, Self.front) : (Self.front, back)
        (goal, start) = (rect, time)
    }

    /// The list got wider or narrower, and the highlight with it.
    mutating func follow(to rect: CGRect) { goal = rect }

    /// When nobody can tell it from the highlight of the row any more.
    var arrival: CFTimeInterval {
        let step = 1.0 / 240
        let last = stride(from: 1.0, to: 0, by: -step).first { time in
            [top, bottom, left, right].contains { abs($0.after(time).offset) >= 1.5 }
        }
        return start + (last.map { $0 + step } ?? 0)
    }

    private static func animations(of position: String, and size: String, from start: SelectionDropEdge, to end: SelectionDropEdge) -> [CASpringAnimation] {
        guard start.isMoving || end.isMoving else { return [] }
        // The system adds them one by one, and takes a size below zero on the way for one above. So the first one adds a lot
        // that the second one takes away again. They have to end together.
        let sizes = [end.animation(of: size, extra: 10000), start.animation(of: size, reversed: true, extra: -10000)]
        let duration = sizes.map(\.duration).max() ?? 0
        for animation in sizes { animation.duration = duration }
        return [start.animation(of: position)] + sizes
    }

    var animations: [CASpringAnimation] {
        let all = Self.animations(of: "position.y", and: "bounds.size.height", from: top, to: bottom)
            + Self.animations(of: "position.x", and: "bounds.size.width", from: left, to: right)
        for animation in all {
            // It starts when it was looked at, not when the system gets it.
            animation.beginTime = start
            animation.fillMode = .backwards
        }
        return all
    }
}

/// Lies over the whole list and draws the highlight while it moves. The system plays the way, so nothing here runs until it is there.
final class SelectionDropView: NSView {
    weak var navModel: SidebarNavigationModel?
    var isEnabled: () -> Bool = { false }
    /// For tests: their window can be out of sight.
    var movesUnseen = false

    private let clip = CALayer()
    let bar = CALayer()
    private(set) var motion: SelectionDropMotion?

    override var isFlipped: Bool { true }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        clip.masksToBounds = true
        clip.addSublayer(bar)
        layer?.addSublayer(clip)
        bar.anchorPoint = .zero
        bar.cornerRadius = 10
        bar.cornerCurve = .continuous
        bar.opacity = 0
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var color: NSColor = .clear {
        didSet { if color != oldValue { withoutAnimation { bar.backgroundColor = color.cgColor } } }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finish(fades: false) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        guard let list = enclosingScrollView?.contentView else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled), name: NSView.boundsDidChangeNotification, object: list)
    }

    @objc private func listScrolled(_: Notification) { updateClip() }

    /// Starts on the way to another row, and scrolls to it first. Returns false if there is no way to show: that row then has the highlight at once.
    func move(from start: CGRect, to goal: CGRect, scrollingAbove above: CGFloat?) -> Bool {
        guard isEnabled(), let window, movesUnseen || window.occlusionState.contains(.visible) else { return false }
        let time = CACurrentMediaTime()
        var motion = motion ?? SelectionDropMotion(at: start, time: time)
        let place = motion.frame(at: time)
        guard isInSight(place) else { return false }
        if let above { scroll(to: goal, above: above) }
        // A header that stays at the top is not where it belongs, and what the list scrolled past is too far away.
        guard isInSight(goal), isInSight(place) else { return false }
        motion.move(to: goal, at: time)
        self.motion = motion
        withoutAnimation {
            updateClip()
            bar.removeAllAnimations()
            bar.contentsScale = window.backingScaleFactor
            bar.opacity = 1
            put(goal)
            for animation in motion.animations {
                animation.beginTime = bar.convertTime(animation.beginTime, from: nil)
                bar.add(animation, forKey: nil)
            }
        }
        return true
    }

    /// The row it goes to is somewhere else now. Returns false if it cannot follow.
    func follow(to goal: CGRect) -> Bool {
        guard let motion, abs(goal.midY - motion.goal.midY) < 1 else { return false }
        self.motion?.follow(to: goal)
        withoutAnimation { put(goal) }
        return true
    }

    private func put(_ rect: CGRect) {
        bar.position = rect.origin
        bar.bounds = CGRect(origin: .zero, size: rect.size)
    }

    func scroll(to rect: CGRect, above: CGFloat) {
        guard rect.height > 0, let scrollView = enclosingScrollView, let document = scrollView.documentView, document.bounds.height > 0 else { return }
        let rect = convert(rect, to: document)
        // In a low window what is above matters more: headers can cover the row there.
        let below = min(20, max(0, scrollView.documentVisibleRect.height - rect.height - above))
        let padded = CGRect(x: rect.minX, y: rect.minY - above, width: rect.width, height: rect.height + above + below)
            .intersection(document.bounds)
        guard !padded.isNull, !padded.isEmpty, !scrollView.documentVisibleRect.contains(padded) else { return }
        document.scrollToVisible(padded)
    }

    /// Whether anything of the highlight can be seen, also while it fades.
    var isDrawn: Bool { bar.opacity > 0 || bar.animation(forKey: "fade") != nil }

    /// `fades` while the row gets its raised look. Otherwise nothing stays, also not of the one before.
    func finish(fades: Bool) {
        let wasMoving = motion != nil
        motion = nil
        guard wasMoving || !fades else { return }
        withoutAnimation {
            bar.removeAllAnimations()
            bar.opacity = 0
        }
        guard wasMoving, fades, isEnabled() else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        bar.add(fade, forKey: "fade")
    }

    private func isInSight(_ rect: CGRect) -> Bool {
        rect.midY > visibleRect.minY && rect.minY < visibleRect.maxY
    }

    /// It passes below the header at the top like the rows do.
    func updateClip() {
        guard motion != nil else { return }
        let cover = navModel?.headerCover.values.max() ?? 0
        let top = cover > 0 ? visibleRect.minY + cover : 0
        withoutAnimation {
            clip.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
            clip.bounds.origin.y = top
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

struct SelectionDrop: NSViewRepresentable {
    let navModel: SidebarNavigationModel
    let palette: NekoxThemePalette
    let isEnabled: () -> Bool

    func makeNSView(context _: Context) -> SelectionDropView {
        SelectionDropView(frame: .zero)
    }

    func updateNSView(_ view: SelectionDropView, context _: Context) {
        view.navModel = navModel
        view.isEnabled = isEnabled
        view.color = palette.textPrimary.nsColor.withAlphaComponent(palette.isDark ? 0.13 : 0.085)
        navModel.selectionDrop = view
    }
}
