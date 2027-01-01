import AppKit

/// The frame around one terminal.
@MainActor
final class PaneCard: NSView {
    let slot: any SurfaceSlotHandle
    let contentView: NSView
    let picture = HeldPictureView()
    var onMouseDown: (() -> Void)?
    /// Comes before a new size, while the terminal still has the old one.
    var willResize: ((PaneCard) -> Void)?
    /// Whether the terminal still has to be told its size, and how often that has changed. Only the last turn counts.
    private(set) var isAwaitingSize = false
    private(set) var turn = 0
    /// To the stage, while it fills that alone. In a split it is still inside of the stage, so AppKit would keep them.
    var stageEdges: [NSLayoutConstraint] = [] { didSet { NSLayoutConstraint.deactivate(oldValue) } }
    private let clipView = NSView()
    private let neonBorderLayer = CAShapeLayer()

    init(slot: any SurfaceSlotHandle, contentView: NSView) {
        self.slot = slot
        self.contentView = contentView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = false

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = 10
        clipView.layer?.masksToBounds = true
        addSubview(clipView)

        contentView.removeFromSuperview()
        contentView.wantsLayer = true
        contentView.layer?.zPosition = 0
        clipView.addSubview(contentView)
        clipView.addSubview(picture)

        neonBorderLayer.fillColor = nil
        neonBorderLayer.zPosition = 50
        neonBorderLayer.masksToBounds = false
        clipView.layer?.addSublayer(neonBorderLayer)

        for (view, parent) in [(clipView, self), (contentView, clipView), (picture, clipView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: parent.topAnchor),
                view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            ])
        }
        // What they click, scroll or write into has to be what they see.
        (terminal as? LinkTerminalView)?.onUse = { [weak self] in
            self?.picture.release()
            self?.startView?.end()
            self?.onRead?()
        }
        (slot as? AxonTerminalSlot)?.onCopyMode = { [weak self] in self?.onCoverChange?() }
        (slot as? AxonTerminalSlot)?.onCat = { [weak self] in self?.onCoverChange?() }
        (terminal as? LinkTerminalView)?.onNewOutput = { [weak self] in
            guard let self else { return }
            if let output = terminalOutput { startView?.wait(for: output) }
            onNewOutput?()
        }
    }

    /// The user has scrolled or typed, so something else can be there now.
    var onRead: (() -> Void)?
    var isStarting: Bool { startView?.superview != nil }
    /// Something else lies over the terminal.
    var isTerminalCovered: Bool { isStarting || (slot as? AxonTerminalSlot)?.isInCopyMode == true || isUnderCat }
    /// Its agent sleeps or wakes up.
    var isUnderCat: Bool { (slot as? AxonTerminalSlot)?.isUnderCat == true }
    var onCoverChange: (() -> Void)?
    /// The terminal goes on with another `terminalOutput`.
    var onNewOutput: (() -> Void)?
    var terminalView: NSView? { terminal }
    var terminalOutput: TerminalOutput? { (terminal as? LinkTerminalView)?.output }

    private weak var startView: AgentStartView?

    /// Only while the terminal is empty. It goes with the first text, and the terminal has that by then.
    func show(_ start: AgentStart, palette: NekoxThemePalette) {
        guard !isStarting, let output = terminalOutput else { return }
        let view = AgentStartView(start, palette: palette)
        view.frame = clipView.bounds
        view.autoresizingMask = [.width, .height]
        clipView.addSubview(view)
        startView = view
        view.wait(for: output)
        // Not for a picture that was gone before anybody has seen it.
        view.onEnd = { [weak self] in self?.onCoverChange?() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var ownsContentView: Bool { contentView.superview === clipView && slot.nsView === contentView }

    private var terminal: NSView? {
        func find(in view: NSView) -> NSView? { view is LinkTerminalView ? view : view.subviews.lazy.compactMap { find(in: $0) }.first }
        return find(in: contentView)
    }

    func holdPicture(background: NSColor) {
        // Copy mode has its own text, and that has the new size at once.
        guard (slot as? AxonTerminalSlot)?.isInCopyMode != true, let terminal else { return }
        picture.hold(terminal, in: contentView, background: background)
    }

    func awaitsSize() {
        isAwaitingSize = true
        turn += 1
    }

    func getsSize() -> Int {
        isAwaitingSize = false
        turn += 1
        return turn
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size, frame.width > 1, frame.height > 1, window != nil {
            willResize?(self)
        }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        updateNeonBorderGeometry(outerLayer: layer, borderLayer: neonBorderLayer, bounds: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }

    func applyStyle(isFocused: Bool, glowEnabled: Bool, accentColor: NSColor, palette: NekoxThemePalette) {
        contentView.alphaValue = 1.0
        applyNeonCardStyle(
            outerLayer: layer,
            clipLayer: clipView.layer,
            borderLayer: neonBorderLayer,
            isFocused: isFocused,
            glowEnabled: glowEnabled,
            isDark: palette.isDark,
            accentColor: accentColor,
            subtleBorderColor: palette.borderSubtle.nsColor,
            backgroundColor: palette.bgTerminal.nsColor
        )
        updateNeonBorderGeometry(outerLayer: layer, borderLayer: neonBorderLayer, bounds: bounds)
    }
}

private func updateNeonBorderGeometry(
    outerLayer: CALayer?,
    borderLayer: CAShapeLayer,
    bounds: CGRect,
    cornerRadius: CGFloat = 10
) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    borderLayer.frame = bounds
    let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
    if insetRect.width > 1, insetRect.height > 1 {
        let cr = max(0, cornerRadius - 0.5)
        borderLayer.path = CGPath(roundedRect: insetRect, cornerWidth: cr, cornerHeight: cr, transform: nil)
    } else {
        borderLayer.path = nil
    }
    if bounds.width > 1, bounds.height > 1 {
        outerLayer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    } else {
        outerLayer?.shadowPath = nil
    }
    CATransaction.commit()
}

private func applyNeonCardStyle(
    outerLayer: CALayer?,
    clipLayer: CALayer?,
    borderLayer: CAShapeLayer,
    isFocused: Bool,
    glowEnabled: Bool,
    isDark: Bool,
    accentColor: NSColor,
    subtleBorderColor: NSColor,
    backgroundColor: NSColor
) {
    outerLayer?.cornerRadius = 10
    outerLayer?.masksToBounds = false
    outerLayer?.backgroundColor = backgroundColor.cgColor

    clipLayer?.cornerRadius = 10
    clipLayer?.masksToBounds = true
    clipLayer?.backgroundColor = backgroundColor.cgColor

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if isFocused && glowEnabled {
        let brightCore = accentColor.blended(withFraction: isDark ? 0.30 : 0.16, of: .white) ?? accentColor
        borderLayer.lineWidth = 1.0
        borderLayer.strokeColor = brightCore.withAlphaComponent(0.95).cgColor
        borderLayer.shadowColor = accentColor.cgColor
        borderLayer.shadowOffset = .zero
        borderLayer.shadowRadius = isDark ? 5.5 : 3.8
        borderLayer.shadowOpacity = isDark ? 0.92 : 0.68

        outerLayer?.shadowColor = accentColor.cgColor
        outerLayer?.shadowOffset = .zero
        outerLayer?.shadowRadius = isDark ? 8.5 : 6.5
        outerLayer?.shadowOpacity = isDark ? 0.72 : 0.56
    } else if isFocused {
        borderLayer.lineWidth = 1.25
        borderLayer.strokeColor = accentColor.withAlphaComponent(isDark ? 0.80 : 0.72).cgColor
        borderLayer.shadowOpacity = 0

        outerLayer?.shadowOpacity = 0
    } else {
        borderLayer.lineWidth = 0.75
        borderLayer.strokeColor = subtleBorderColor.withAlphaComponent(0.65).cgColor
        borderLayer.shadowOpacity = 0

        outerLayer?.shadowOpacity = 0
    }
    CATransaction.commit()
}
