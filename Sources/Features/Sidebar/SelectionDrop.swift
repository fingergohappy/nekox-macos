import AppKit
import SwiftUI

/// The highlight on its way to another row. It is one bar all the time: the edge in front goes ahead, the edge behind follows.
/// The longer it gets, the more its sides go in between its ends.
struct SelectionDropMotion {
    private struct Spring {
        let stiffness: Double
        let damping: Double

        func move(_ place: inout Double, _ speed: inout Double, to target: Double, in time: Double) {
            speed += (stiffness * (target - place) - 2 * damping * stiffness.squareRoot() * speed) * time
            place += speed * time
        }
    }

    private struct Value {
        var place: Double
        var speed = 0.0

        mutating func move(to target: Double, with spring: Spring, in time: Double) {
            spring.move(&place, &speed, to: target, in: time)
        }
    }

    private static let frontSpring = Spring(stiffness: 1500, damping: 0.86)
    private static let backSpring = Spring(stiffness: 420, damping: 1)
    /// For what differs from row to row: indent, width and height.
    private static let sizeSpring = Spring(stiffness: 700, damping: 1)
    private static let step = 1.0 / 240
    /// Whatever the height of the rows between.
    static let maxLength = 3.2 * 33.0
    /// Of the height of a row.
    static let minLength = 0.8
    private static let radius = 10.0
    static let maxWaist = 10.0

    private var top: Value
    private var bottom: Value
    private var left: Value
    private var right: Value
    private var height: Value
    private var goal: CGRect
    private(set) var goesDown = true

    init(at rect: CGRect) {
        top = Value(place: rect.minY)
        bottom = Value(place: rect.maxY)
        left = Value(place: rect.minX)
        right = Value(place: rect.maxX)
        height = Value(place: rect.height)
        goal = rect
    }

    var frame: CGRect {
        CGRect(x: left.place, y: top.place, width: right.place - left.place, height: bottom.place - top.place)
    }

    /// The part in front, as high as a row.
    var head: CGRect {
        CGRect(x: left.place, y: goesDown ? bottom.place - height.place : top.place, width: right.place - left.place, height: height.place)
    }

    mutating func advance(by time: Double, to rect: CGRect) {
        // Seen from the bar: it can still be above a row that the cursor came back to.
        if rect.midY != goal.midY, abs(rect.midY - frame.midY) > 1 { goesDown = rect.midY > frame.midY }
        goal = rect
        var rest = time
        while rest > 0 {
            let time = min(rest, Self.step)
            rest -= time
            left.move(to: rect.minX, with: Self.sizeSpring, in: time)
            right.move(to: rect.maxX, with: Self.sizeSpring, in: time)
            height.move(to: rect.height, with: Self.sizeSpring, in: time)
            top.move(to: rect.minY, with: goesDown ? Self.backSpring : Self.frontSpring, in: time)
            bottom.move(to: rect.maxY, with: goesDown ? Self.frontSpring : Self.backSpring, in: time)
            let length = bottom.place - top.place
            let allowed = min(max(length, Self.minLength * height.place), Self.maxLength)
            guard allowed != length else { continue }
            // The edge in front keeps its place.
            let speed = length > allowed ? (goesDown ? bottom.speed : top.speed) : nil
            if goesDown {
                top = Value(place: bottom.place - allowed, speed: speed ?? top.speed)
            } else {
                bottom = Value(place: top.place + allowed, speed: speed ?? bottom.speed)
            }
        }
    }

    /// The list got wider or narrower, and the bar with it.
    mutating func follow(from old: CGRect, to new: CGRect) {
        left.place += new.minX - old.minX
        right.place += new.maxX - old.maxX
        goal = new
    }

    /// Whether nobody could tell it from the highlight of the row.
    func isAt(_ rect: CGRect) -> Bool {
        let (front, back) = goesDown ? (bottom.place - rect.maxY, top.place - rect.minY) : (top.place - rect.minY, bottom.place - rect.maxY)
        return abs(front) < 1 && abs(back) < 2 && abs(left.place - rect.minX) < 1 && abs(right.place - rect.maxX) < 1
    }

    /// How far each side goes in at the middle. Next to nothing for a move by one row.
    var waist: Double {
        let part = min(1, max(0, bottom.place - top.place - height.place) / 60)
        return Self.maxWaist * part * part * (3 - 2 * part)
    }

    var path: CGPath {
        let frame = frame, waist = waist
        let radius = min(Self.radius, frame.width / 2, frame.height / 2)
        guard waist > 0.05 else {
            return CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let path = CGMutablePath()
        let (upper, lower) = (frame.minY + radius, frame.maxY - radius)
        // Straight up and down at the corners and in the middle, so that no bend shows.
        let bend = (lower - upper) / 4
        path.move(to: CGPoint(x: frame.minX + radius, y: frame.minY))
        path.addArc(tangent1End: CGPoint(x: frame.maxX, y: frame.minY), tangent2End: CGPoint(x: frame.maxX, y: upper), radius: radius)
        path.addCurve(
            to: CGPoint(x: frame.maxX - waist, y: frame.midY),
            control1: CGPoint(x: frame.maxX, y: upper + bend), control2: CGPoint(x: frame.maxX - waist, y: frame.midY - bend)
        )
        path.addCurve(
            to: CGPoint(x: frame.maxX, y: lower),
            control1: CGPoint(x: frame.maxX - waist, y: frame.midY + bend), control2: CGPoint(x: frame.maxX, y: lower - bend)
        )
        path.addArc(tangent1End: CGPoint(x: frame.maxX, y: frame.maxY), tangent2End: CGPoint(x: frame.midX, y: frame.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: frame.minX, y: frame.maxY), tangent2End: CGPoint(x: frame.minX, y: lower), radius: radius)
        path.addCurve(
            to: CGPoint(x: frame.minX + waist, y: frame.midY),
            control1: CGPoint(x: frame.minX, y: lower - bend), control2: CGPoint(x: frame.minX + waist, y: frame.midY + bend)
        )
        path.addCurve(
            to: CGPoint(x: frame.minX, y: upper),
            control1: CGPoint(x: frame.minX + waist, y: frame.midY - bend), control2: CGPoint(x: frame.minX, y: upper + bend)
        )
        path.addArc(tangent1End: CGPoint(x: frame.minX, y: frame.minY), tangent2End: CGPoint(x: frame.midX, y: frame.minY), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// Lies over the whole list and draws the highlight while it moves. Only the path of one layer changes, no row is drawn again.
final class SelectionDropView: NSView {
    weak var navModel: SidebarNavigationModel?
    var isEnabled: () -> Bool = { false }
    /// For tests: their window can be out of sight.
    var movesUnseen = false

    private let clip = CALayer()
    private let shape = CAShapeLayer()
    private(set) var motion: SelectionDropMotion?
    private var goal = CGRect.zero
    /// Nil from when the cursor moves until the next row has its place. Until then the bar goes on to where it went.
    private weak var row: NSView?
    private var framesWithoutRow = 0
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0

    override var isFlipped: Bool { true }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        clip.masksToBounds = true
        clip.addSublayer(shape)
        layer?.addSublayer(clip)
        shape.opacity = 0
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var color: NSColor = .clear {
        didSet { if color != oldValue { withoutAnimation { shape.fillColor = color.cgColor } } }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finish(fades: false) }
        super.viewWillMove(toWindow: newWindow)
    }

    /// The cursor is about to leave its row. Returns false if the highlight cannot go along: the next row then has it at once.
    func depart() -> Bool {
        guard isEnabled(), let window, movesUnseen || window.occlusionState.contains(.visible) else { return false }
        // Still on its way: it goes on from where it is.
        if motion == nil {
            guard let row = navModel?.selectedRowView, row.window === window else { return false }
            goal = convert(row.bounds, from: row)
            guard isInSight(goal) else { return false }
            motion = SelectionDropMotion(at: goal)
            withoutAnimation {
                shape.removeAllAnimations()
                shape.contentsScale = window.backingScaleFactor
                shape.opacity = 1
            }
            draw()
        }
        row = nil
        framesWithoutRow = 0
        if link == nil {
            lastFrame = CACurrentMediaTime()
            link = displayLink(target: self, selector: #selector(frame(_:)))
            link?.add(to: .main, forMode: .common)
        }
        return true
    }

    /// The row has its place, and the list has scrolled to it.
    func go(to row: NSView) {
        guard let motion, row === navModel?.selectedRowView, row.window === window, window != nil else { return }
        let rect = convert(row.bounds, from: row)
        // A header that stays at the top is not where it belongs, and what the list scrolled past is too far away.
        guard isInSight(rect), isInSight(motion.head) else {
            land()
            return
        }
        self.row = row
        goal = rect
    }

    private func land(arrived: Bool = false) {
        navModel?.landSelection(arrived: arrived)
        // Nobody waits for it any more.
        if motion != nil { finish(fades: false) }
    }

    @objc private func frame(_ link: CADisplayLink) {
        // After a hitch it goes on slowly instead of jumping.
        let time = min(0.05, max(0, link.targetTimestamp - lastFrame))
        lastFrame = link.targetTimestamp
        advance(by: time)
    }

    func advance(by time: Double) {
        guard motion != nil else { return }
        guard isEnabled() else { return land() }
        if let row {
            // The list changed below it.
            let rect = convert(row.bounds, from: row)
            guard row.window != nil, abs(rect.midY - goal.midY) < 1 else { return land() }
            if abs(rect.minX - goal.minX) >= 1 || abs(rect.maxX - goal.maxX) >= 1 {
                motion?.follow(from: goal, to: rect)
                goal = rect
            }
        } else {
            framesWithoutRow += 1
            // The cursor came back before the next row was drawn, so none reports.
            if framesWithoutRow > 3, let view = navModel?.awaitedRowView { go(to: view) }
        }
        guard var motion else { return }
        motion.advance(by: time, to: goal)
        self.motion = motion
        draw()
        if row != nil, motion.isAt(goal) { land(arrived: true) }
    }

    /// Whether anything of the highlight can be seen, also while it fades.
    var isDrawn: Bool { shape.opacity > 0 || shape.animation(forKey: "fade") != nil }

    /// `fades` while the row gets its raised look. Otherwise nothing stays, also not of the one before.
    func finish(fades: Bool) {
        link?.invalidate()
        link = nil
        row = nil
        let wasMoving = motion != nil
        motion = nil
        if wasMoving || !fades {
            shape.removeAllAnimations()
            withoutAnimation { shape.opacity = 0 }
        }
        guard wasMoving, fades, isEnabled() else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.add(fade, forKey: "fade")
    }

    private func isInSight(_ rect: CGRect) -> Bool {
        rect.midY > visibleRect.minY && rect.minY < visibleRect.maxY
    }

    private func draw() {
        guard let motion else { return }
        withoutAnimation {
            // It passes below the header at the top like the rows do.
            let cover = navModel?.headerCover.values.max() ?? 0
            let top = cover > 0 ? visibleRect.minY + cover : 0
            clip.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
            clip.bounds.origin.y = top
            shape.path = motion.path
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

extension EnvironmentValues {
    /// The highlight is still on its way to this row, so the row does not draw one.
    @Entry var isSelectionOnItsWay = false
}
