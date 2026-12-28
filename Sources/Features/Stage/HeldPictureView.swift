import AppKit
import IOSurface

/// The last picture of a terminal, over the terminal itself until that is painted for its new size.
///
/// The picture is neither moved nor stretched. Where the pane has become larger, the background shows, and where it has become
/// smaller, the picture ends.
@MainActor
final class HeldPictureView: NSView {
    private let picture = NSView()
    /// Of the picture in the card it was taken in, from the top left.
    private var place = NSRect.zero
    /// How far down the text goes, from the top of the card.
    private var endOfText: CGFloat = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 40
        layer?.masksToBounds = true
        picture.wantsLayer = true
        addSubview(picture)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    var isHolding: Bool { !isHidden }

    /// Shows what `terminal` shows now. Without a picture yet there is nothing to hold.
    func hold(_ terminal: NSView, in card: NSView, background: NSColor) {
        guard !isHolding, let layer = terminal.layer, let contents = Self.copy(of: layer) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        self.layer?.backgroundColor = background.cgColor
        let frame = terminal.convert(terminal.bounds, to: card)
        place = NSRect(x: frame.minX, y: card.bounds.height - frame.maxY, width: frame.width, height: frame.height)
        endOfText = place.minY + Self.heightOfText(in: terminal)
        picture.layer?.contents = contents
        picture.layer?.contentsScale = layer.contentsScale
        picture.layer?.contentsGravity = .topLeft
        isHidden = false
        needsLayout = true
    }

    /// Lets the terminal be seen again, at once: two texts in each other cannot be read.
    func release() {
        isHidden = true
        picture.layer?.contents = nil
    }

    override func layout() {
        super.layout()
        // A terminal that loses rows drops the empty ones below the text first, and then scrolls.
        let scrolled = min(max(0, endOfText - bounds.height), max(0, place.maxY - bounds.height))
        let frame = NSRect(x: place.minX, y: bounds.height - place.maxY + scrolled, width: place.width, height: place.height)
        if picture.frame != frame { picture.frame = frame }
    }

    private static func heightOfText(in terminal: NSView) -> CGFloat {
        guard let rows = (terminal as? LinkTerminalView)?.output?.viewportText?.components(separatedBy: "\n"), rows.count > 1 else { return terminal.bounds.height }
        let empty = rows.reversed().prefix { $0.allSatisfy(\.isWhitespace) }.count
        let padding = CGFloat(ThemePresets.terminalPaddingY)
        return padding * 2 + (terminal.bounds.height - padding * 2) * CGFloat(rows.count - empty) / CGFloat(rows.count)
    }

    /// Ghostty paints its next pictures into the same few surfaces, so this one has to be copied.
    private static func copy(of layer: CALayer) -> Any? {
        guard let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() else { return nil }
        let source = contents as! IOSurface
        guard source.planeCount == 0, source.allocationSize >= source.bytesPerRow * source.height, let copy = IOSurface(properties: [
            .width: source.width, .height: source.height, .bytesPerElement: source.bytesPerElement,
            .bytesPerRow: source.bytesPerRow, .pixelFormat: source.pixelFormat,
        ]), copy.bytesPerRow == source.bytesPerRow else { return nil }
        guard source.lock(options: .readOnly, seed: nil) == KERN_SUCCESS else { return nil }
        defer { source.unlock(options: .readOnly, seed: nil) }
        guard copy.lock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
        memcpy(copy.baseAddress, source.baseAddress, source.bytesPerRow * source.height)
        copy.unlock(options: [], seed: nil)
        // The color space is one of them.
        if let all = source.allAttachments() { copy.setAllAttachments(all) }
        return copy
    }
}
