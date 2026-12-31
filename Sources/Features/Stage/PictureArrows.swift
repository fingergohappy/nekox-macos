import AppKit
import SwiftUI

/// Lies over a picture, with an arrow on each side for the one before and the one after it.
struct PictureArrows: NSViewRepresentable {
    enum Look: Equatable {
        /// Over the black of the viewer.
        case large
        /// In the panel. They are there while the pointer is on the picture.
        case card(NekoxThemePalette)
    }

    let model: PaneImagesModel
    let swipe: PictureSwipe
    let look: Look
    let steps: [Int]
    var onHover: (Bool) -> Void = { _ in }
    var onStep: () -> Void = {}
    var onLeave: () -> Void = {}

    init(
        model: PaneImagesModel, swipe: PictureSwipe, look: Look,
        onHover: @escaping (Bool) -> Void = { _ in }, onStep: @escaping () -> Void = {}, onLeave: @escaping () -> Void = {}
    ) {
        self.model = model
        self.swipe = swipe
        self.look = look
        steps = [-1, 1].filter(swipe.hasPicture)
        self.onHover = onHover
        self.onStep = onStep
        self.onLeave = onLeave
    }

    func makeNSView(context _: Context) -> PictureArrowsView { PictureArrowsView(self) }
    func updateNSView(_ view: PictureArrowsView, context _: Context) { view.content = self }
}

/// Takes the mouse only on the arrows and close around them. All else is for the picture below.
final class PictureArrowsView: NSView {
    private static let side: CGFloat = 44

    var content: PictureArrows {
        didSet { refresh() }
    }
    private let arrows = [PictureArrow(-1), PictureArrow(1)]
    private var isOnPicture = false
    /// The pictures in the panel are not all as high. The arrow stays under the pointer.
    private var heldY: CGFloat?
    private var pressed: PictureArrow?
    /// The one that was in view when the button went down.
    private weak var picture: ImageZoomView?
    private var start = NSPoint.zero
    private var isPanning = false
    private var last: (step: Int, time: TimeInterval) = (0, 0)

    init(_ content: PictureArrows) {
        self.content = content
        super.init(frame: .zero)
        for arrow in arrows {
            arrow.onPress = { [weak self] in self?.move(by: $0) }
            addSubview(arrow)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self
        ))
        // Nobody says when the pointer leaves while another app is in front.
        NotificationCenter.default.addObserver(self, selector: #selector(leave), name: NSApplication.didResignActiveNotification, object: nil)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Room around an arrow where a click does nothing.
    private var margin: CGFloat { content.look == .large ? 12 : 6 }
    private var isShown: Bool { content.look == .large || isOnPicture }

    private func refresh() {
        for arrow in arrows {
            arrow.look = content.look
            arrow.isHidden = !content.steps.contains(arrow.step)
            let alpha: CGFloat = isShown ? 1 : 0
            if window == nil {
                arrow.alphaValue = alpha
            } else if arrow.alphaValue != alpha {
                arrow.animator().alphaValue = alpha
            }
        }
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    override func layout() {
        super.layout()
        let half = Self.side / 2
        let y = min(heldY ?? bounds.midY, bounds.height - half) - half
        for arrow in arrows {
            let x = arrow.step < 0 ? margin : bounds.width - margin - Self.side
            arrow.frame = NSRect(x: x, y: y, width: Self.side, height: Self.side)
        }
    }

    // MARK: Mouse

    /// A user who clicks fast is still clicking when the last arrow goes. That must not reach what is below.
    private func isClicking(_ step: Int) -> Bool {
        last.step == step && ProcessInfo.processInfo.systemUptime - last.time < NSEvent.doubleClickInterval
    }

    private func around(_ point: NSPoint) -> PictureArrow? {
        guard isShown, bounds.contains(point) else { return nil }
        return arrows.first {
            $0.frame.insetBy(dx: -margin, dy: -margin).contains(point) && (content.swipe.hasPicture($0.step) || isClicking($0.step))
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        around(convert(point, from: superview)) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        start = event.locationInWindow
        isPanning = false
        pressed = nil
        if let arrow = around(point) {
            if content.swipe.hasPicture(arrow.step) {
                if arrow.frame.contains(point) { pressed = arrow }
            } else {
                last.time = ProcessInfo.processInfo.systemUptime
            }
        }
        picture = content.swipe.view
        picture?.documentView?.mouseDown(with: event)
    }

    /// An enlarged picture moves with the hand, wherever that began.
    override func mouseDragged(with event: NSEvent) {
        guard let picture, !picture.showsWhole else { return }
        let point = event.locationInWindow
        guard isPanning || hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
        isPanning = true
        picture.documentView?.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        // The keys can have brought another picture since.
        guard !isPanning, let pressed, content.swipe.hasPicture(pressed.step),
              pressed.frame.contains(convert(event.locationInWindow, from: nil))
        else { return }
        move(by: pressed.step)
    }

    private func move(by step: Int) {
        last = (step, ProcessInfo.processInfo.systemUptime)
        if content.look != .large, isOnPicture {
            heldY = heldY ?? bounds.midY
            content.onStep()
        }
        content.model.move(by: step)
        if !content.swipe.hasPicture(step) { hover(nil) }
    }

    override func scrollWheel(with event: NSEvent) {
        if let picture = content.swipe.view { picture.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        if let picture = content.swipe.view { picture.magnify(with: event) } else { super.magnify(with: event) }
    }

    override func smartMagnify(with event: NSEvent) {
        if let picture = content.swipe.view { picture.smartMagnify(with: event) } else { super.smartMagnify(with: event) }
    }

    override func resetCursorRects() {
        // The picture below has a magnifying glass.
        guard content.look == .large else { return }
        for arrow in arrows where !arrow.isHidden { addCursorRect(arrow.frame.insetBy(dx: -margin, dy: -margin), cursor: .arrow) }
    }

    // MARK: Pointer

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }

    override func mouseExited(with _: NSEvent) { leave() }

    @objc private func leave() {
        hover(nil)
        guard isOnPicture else { return }
        isOnPicture = false
        heldY = nil
        refresh()
        content.onLeave()
    }

    private func follow(_ event: NSEvent) {
        if !isOnPicture {
            isOnPicture = true
            refresh()
        }
        let point = convert(event.locationInWindow, from: nil)
        hover(arrows.first { content.swipe.hasPicture($0.step) && $0.frame.contains(point) })
    }

    private func hover(_ arrow: PictureArrow?) {
        guard arrows.contains(where: { $0.isHovered != ($0 === arrow) }) else { return }
        for each in arrows { each.isHovered = each === arrow }
        content.onHover(arrow != nil)
    }
}

private final class PictureArrow: NSView {
    let step: Int
    var onPress: ((Int) -> Void)?
    var look = PictureArrows.Look.large {
        didSet { if look != oldValue { needsDisplay = true } }
    }
    var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    init(_ step: Int) {
        self.step = step
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func accessibilityLabel() -> String? {
        step < 0 ? L10n.s("上一张", "Previous") : L10n.s("下一张", "Next")
    }

    override func accessibilityPerformPress() -> Bool {
        guard !isHidden else { return false }
        onPress?(step)
        return true
    }

    override func draw(_: NSRect) {
        let size: CGFloat, sign: CGFloat, fills: [NSColor], line: NSColor, color: NSColor
        switch look {
        case .large:
            // Dark below the white, as the picture can be white too.
            (size, sign) = (36, 15)
            fills = isHovered ? [NSColor(white: 0.36, alpha: 0.96)] : [.black.withAlphaComponent(0.55), .white.withAlphaComponent(0.12)]
            line = .white.withAlphaComponent(isHovered ? 0.6 : 0.2)
            color = .white.withAlphaComponent(isHovered ? 1 : 0.9)
        case let .card(palette):
            (size, sign) = (28, 11)
            let text = palette.textPrimary.nsColor
            fills = [palette.bgElevated.nsColor.withAlphaComponent(isHovered ? 1 : 0.9)] + (isHovered ? [text.withAlphaComponent(0.14)] : [])
            line = text.withAlphaComponent(isHovered ? 0.35 : 0.2)
            color = isHovered ? text : palette.textSecondary.nsColor
        }
        let circle = NSBezierPath(ovalIn: NSRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size))
        for fill in fills {
            fill.setFill()
            circle.fill()
        }
        line.setStroke()
        circle.lineWidth = 0.8
        circle.stroke()
        let style = NSImage.SymbolConfiguration(pointSize: sign, weight: .semibold).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: step < 0 ? "chevron.left" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(style)
        else { return }
        // The tip of an arrow looks lighter than its open side.
        let x = bounds.midX - image.size.width / 2 + CGFloat(step)
        image.draw(in: NSRect(origin: NSPoint(x: x, y: bounds.midY - image.size.height / 2), size: image.size))
    }
}
