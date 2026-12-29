import AppKit

/// A picture to look at closely. It starts as large as fits, a very long one as wide as fits and at its top.
final class ImageZoomView: NSScrollView, PictureViewer {
    /// How many screens high a picture is that nobody could read as a whole.
    private static let longRatio: CGFloat = 2.5

    private final class Canvas: NSView {
        var image: NSImage {
            didSet { needsDisplay = true }
        }
        var onClick: ((NSPoint) -> Void)?
        var isEnlarged = false {
            didSet { if isEnlarged != oldValue { window?.invalidateCursorRects(for: self) } }
        }
        private var start = NSPoint.zero
        private var wasDragged = false

        init(_ image: NSImage) {
            self.image = image
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        override func draw(_: NSRect) {
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        override func resetCursorRects() {
            if #available(macOS 15.0, *) { addCursorRect(visibleRect, cursor: isEnlarged ? .zoomOut : .zoomIn) }
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            wasDragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            // A hand is never quite still when it clicks.
            let point = event.locationInWindow
            guard wasDragged || hypot(point.x - start.x, point.y - start.y) >= 3,
                  let clip = superview as? NSClipView, let scrollView = enclosingScrollView
            else { return }
            wasDragged = true
            let scale = scrollView.magnification
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -event.deltaX / scale, dy: -event.deltaY / scale)).origin)
            scrollView.reflectScrolledClipView(clip)
        }

        override func mouseUp(with event: NSEvent) {
            if !wasDragged { onClick?(convert(event.locationInWindow, from: nil)) }
        }
    }

    /// Keeps a picture that is smaller than the room in its middle.
    private final class CenteringClipView: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposed)
            guard let size = documentView?.frame.size else { return rect }
            if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
            if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
            return rect
        }
    }

    var onClickBeside: (() -> Void)?
    /// Gets what the fingers and the wheel do, unless they zoom.
    var onScroll: ((NSEvent) -> Void)?
    /// Asked for what comes with Command.
    var zooms: (NSEvent) -> Bool = { _ in true }
    private let canvas: Canvas
    private(set) var startMagnification: CGFloat = 1
    private var isEnlarged = false {
        didSet { canvas.isEnlarged = magnification > startMagnification * 1.01 }
    }

    init(_ image: NSImage) {
        canvas = Canvas(image)
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = canvas
        drawsBackground = false
        contentView.drawsBackground = false
        // Otherwise a title bar above it pushes the picture down.
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        scrollerKnobStyle = .light
        allowsMagnification = true
        canvas.onClick = { [weak self] in self?.toggle(at: $0) }
        // It springs back after a pinch that went too far.
        NotificationCenter.default.addObserver(
            self, selector: #selector(noteMagnification), name: NSScrollView.didEndLiveMagnifyNotification, object: self
        )
        updateSize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The keys belong to the viewer around it.
    override var acceptsFirstResponder: Bool { false }

    /// One of the same size is the same picture with more pixels. It stays as large and where it is.
    func show(_ image: NSImage) {
        guard image !== canvas.image else { return }
        let size = canvas.image.size
        canvas.image = image
        if size == image.size { return }
        isEnlarged = false
        updateSize()
    }

    /// The view can live on for a while after it is gone from the screen. The picture does not: it can take 160 MB.
    func clear() {
        canvas.image = NSImage()
        canvas.layer?.contents = nil
        onScroll = nil
        zooms = { _ in true }
        onClickBeside = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        let isNew = newSize != frame.size
        super.setFrameSize(newSize)
        if isNew { fit() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { updateSize() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSize()
    }

    /// At magnification 1 a pixel of the picture is one of the screen.
    private func updateSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        canvas.setFrameSize(NSSize(width: canvas.image.size.width / scale, height: canvas.image.size.height / scale))
        fit()
    }

    private func fit() {
        let room = frame.size
        let size = canvas.frame.size
        guard room.width > 0, room.height > 0, size.width > 0, size.height > 0 else { return }
        let whole = min(room.width / size.width, room.height / size.height)
        let wide = min(room.width / size.width, 1)
        startMagnification = min(size.height * wide > room.height * Self.longRatio ? wide : whole, 2)
        minMagnification = min(whole, startMagnification)
        maxMagnification = max(4, startMagnification * 4)
        if isEnlarged {
            // The user chose this size, but it can be out of bounds now, or be the start.
            magnification = min(max(magnification, minMagnification), maxMagnification)
            noteMagnification()
        }
        if !isEnlarged { magnification = startMagnification }
        let origin = isEnlarged ? contentView.bounds.origin : .zero
        contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
        canvas.isEnlarged = isEnlarged && magnification > startMagnification
    }

    /// Whether there is more of it where `distance` would bring it from.
    func canPan(_ distance: CGFloat) -> Bool {
        let visible = contentView.bounds
        guard visible.width < canvas.frame.width - 1 else { return false }
        return distance > 0 ? visible.minX > 1 : visible.maxX < canvas.frame.width - 1
    }

    private var showsWholeHeight: Bool { contentView.bounds.height >= canvas.frame.height - 1 }

    var showsWhole: Bool { showsWholeHeight && contentView.bounds.width >= canvas.frame.width - 1 }

    private func enlarge(to value: CGFloat, at point: NSPoint) {
        setMagnification(min(max(value, minMagnification), maxMagnification), centeredAt: point)
        noteMagnification()
    }

    @objc private func noteMagnification() {
        isEnlarged = abs(magnification / startMagnification - 1) > 0.01
    }

    /// Between the start and the size where every pixel shows, or twice the start if that shows them already.
    private func toggle(at point: NSPoint) {
        if isEnlarged {
            isEnlarged = false
            fit()
        } else {
            enlarge(to: startMagnification < 0.9 ? 1 : startMagnification * 2, at: point)
        }
    }

    // MARK: PictureViewer

    func zoom(_ step: Int) {
        guard step != 0 else {
            isEnlarged = false
            return fit()
        }
        let visible = documentVisibleRect
        enlarge(to: magnification * (step > 0 ? 1.25 : 0.8), at: NSPoint(x: visible.midX, y: visible.midY))
    }

    func scroll(_ direction: Int) -> Bool {
        let visible = contentView.bounds
        guard !showsWholeHeight else { return false }
        contentView.scroll(to: contentView.constrainBoundsRect(visible.offsetBy(dx: 0, dy: CGFloat(direction) * visible.height * 0.8)).origin)
        reflectScrolledClipView(contentView)
        return true
    }

    // MARK: Mouse and trackpad

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        noteMagnification()
    }

    override func smartMagnify(with event: NSEvent) {
        toggle(at: canvas.convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        // A list that still rolls when the user presses ⌘C is no zoom.
        guard event.modifierFlags.contains(.command), event.momentumPhase.isEmpty, zooms(event) else {
            if let onScroll { onScroll(event) } else { pan(with: event) }
            return
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        enlarge(to: magnification * exp(delta), at: canvas.convert(event.locationInWindow, from: nil))
    }

    func pan(with event: NSEvent) { super.scrollWheel(with: event) }

    // Only clicks beside the picture get here.
    override func mouseDown(with _: NSEvent) {}
    override func mouseUp(with _: NSEvent) { onClickBeside?() }
}
