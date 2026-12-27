import AppKit
import SwiftUI

/// The highlight on its way to another row. The head goes ahead and the tail follows on a neck that gets thinner.
/// Too far apart they part: the head goes on alone, and what stays behind shrinks away.
struct SelectionDropMotion {
    /// The middle of a row, its left and right edge and its height.
    private typealias Place = SIMD4<Double>

    private struct Spring {
        let stiffness: Double
        let damping: Double

        func move(_ place: inout Place, _ speed: inout Place, to target: Place, in time: Double) {
            speed += (stiffness * (target - place) - 2 * damping * stiffness.squareRoot() * speed) * time
            place += speed * time
        }
    }

    private static let headSpring = Spring(stiffness: 820, damping: 0.8)
    private static let tailSpring = Spring(stiffness: 190, damping: 0.95)
    private static let step = 1.0 / 240
    /// Lengths are in rows, whatever the height of the rows between.
    static let rowHeight = 33.0
    static let tearLength = 3.4

    private var head: Place
    private var headSpeed = Place.zero
    private var tail: Place
    private var tailSpeed = Place.zero
    /// What stayed behind, and how much of it is left.
    private var rest: (place: Place, size: Double)?

    init(at rect: CGRect) {
        head = Self.place(rect)
        tail = head
    }

    var isTorn: Bool { rest != nil }
    var headY: Double { head[0] }
    var tailY: Double { tail[0] }

    private static func place(_ rect: CGRect) -> Place {
        Place(rect.midY, rect.minX, rect.maxX, rect.height)
    }

    mutating func advance(by time: Double, to rect: CGRect) {
        let target = Self.place(rect)
        var left = time
        while left > 0 {
            let time = min(left, Self.step)
            left -= time
            Self.headSpring.move(&head, &headSpeed, to: target, in: time)
            Self.tailSpring.move(&tail, &tailSpeed, to: target, in: time)
            if abs(headY - tailY) > Self.tearLength * Self.rowHeight {
                rest = (tail, 1)
                (tail, tailSpeed) = (head, headSpeed)
            }
            if var rest {
                rest.size -= time * 5.5
                rest.place[0] += (headY - rest.place[0]) * time * 2
                self.rest = rest.size > 0 ? rest : nil
            }
        }
    }

    /// Whether nobody could tell it from the highlight of the row.
    func isAt(_ rect: CGRect) -> Bool {
        let target = Self.place(rect)
        func isNear(_ place: Place, _ limit: Double) -> Bool {
            let gap = place - target
            return max(gap.max(), -gap.min()) < limit
        }
        return rest == nil && isNear(head, 1) && isNear(tail, 2)
    }

    /// One area, as it is filled only once: all parts run the same way around.
    var path: CGPath {
        let path = CGMutablePath()
        let distance = abs(headY - tailY) / Self.rowHeight
        let stretch = min(1, distance / 2.6)
        let headWidth = (head[2] - head[1]) / 2, tailWidth = (tail[2] - tail[1]) / 2
        let h = (x: (head[1] + head[2]) / 2, half: headWidth - 4 * stretch, height: head[3] - 4 * stretch)
        let t = (x: (tail[1] + tail[2]) / 2, half: tailWidth * (1 - 0.62 * stretch), height: tail[3] * (1 - 0.42 * stretch))
        let down: Double = headY < tailY ? -1 : 1
        let near = headY - down * (h.height / 2 - 1)
        // Closer than that they overlap.
        if (near - tailY) * down > 0 {
            let neck = max(5, (min(headWidth, tailWidth) - 10) * pow(1 - min(1, distance / Self.tearLength), 1.7))
            let middle = (tailY + near) / 2, x = (h.x + t.x) / 2
            let tailEnd = max(0, t.half - t.height / 2), headEnd = max(0, h.half - 12)
            let side = down
            path.move(to: CGPoint(x: t.x + side * tailEnd, y: tailY))
            path.addCurve(
                to: CGPoint(x: x + side * neck, y: middle),
                control1: CGPoint(x: x + side * (neck + (tailEnd - neck) * 0.25), y: tailY + down * t.height * 0.45),
                control2: CGPoint(x: x + side * neck, y: middle)
            )
            path.addCurve(
                to: CGPoint(x: h.x + side * headEnd, y: near),
                control1: CGPoint(x: x + side * neck, y: middle + (near - middle) * 0.6),
                control2: CGPoint(x: x + side * (neck + (h.half - neck) * 0.35), y: near)
            )
            path.addLine(to: CGPoint(x: h.x - side * headEnd, y: near))
            path.addCurve(
                to: CGPoint(x: x - side * neck, y: middle),
                control1: CGPoint(x: x - side * (neck + (h.half - neck) * 0.35), y: near),
                control2: CGPoint(x: x - side * neck, y: middle + (near - middle) * 0.6)
            )
            path.addCurve(
                to: CGPoint(x: t.x - side * tailEnd, y: tailY),
                control1: CGPoint(x: x - side * neck, y: middle),
                control2: CGPoint(x: x - side * (neck + (tailEnd - neck) * 0.25), y: tailY + down * t.height * 0.45)
            )
            path.closeSubpath()
        }
        Self.add(to: path, x: t.x, y: tailY, half: t.half, height: t.height, radius: 10 + 8 * stretch)
        if let rest {
            let place = rest.place
            Self.add(
                to: path, x: (place[1] + place[2]) / 2, y: place[0], half: (place[2] - place[1]) / 2 * 0.38 * rest.size,
                height: place[3] * 0.58 * rest.size, radius: 20
            )
        }
        Self.add(to: path, x: h.x, y: headY, half: h.half, height: h.height, radius: 10)
        return path
    }

    private static func add(to path: CGMutablePath, x: Double, y: Double, half: Double, height: Double, radius: Double) {
        guard half > 0, height > 0 else { return }
        let radius = min(radius, half, height / 2)
        path.addRoundedRect(
            in: CGRect(x: x - half, y: y - height / 2, width: 2 * half, height: height), cornerWidth: radius, cornerHeight: radius
        )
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
    /// Nil from when the cursor moves until the next row has its place. Until then the drop goes on to where it went.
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
        guard isInSight(rect), isInSight(CGRect(x: rect.minX, y: motion.headY - rect.height / 2, width: rect.width, height: rect.height)) else {
            land()
            return
        }
        self.row = row
        goal = rect
    }

    private func land() {
        navModel?.landSelection()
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
        if let row {
            // The list changed below it.
            guard row.window != nil, abs(convert(row.bounds, from: row).midY - goal.midY) < 1 else { return land() }
        } else {
            framesWithoutRow += 1
            // The cursor came back before the next row was drawn, so none reports.
            if framesWithoutRow > 3, let view = navModel?.awaitedRowView { go(to: view) }
        }
        guard var motion else { return }
        motion.advance(by: time, to: goal)
        self.motion = motion
        draw()
        if row != nil, motion.isAt(goal) { land() }
    }

    /// `fades` while the row gets its raised look.
    func finish(fades: Bool) {
        link?.invalidate()
        link = nil
        row = nil
        guard motion != nil else { return }
        motion = nil
        withoutAnimation { shape.opacity = 0 }
        guard fades, isEnabled() else { return }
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
