import AppKit
import QuartzCore

/// What the user has typed for an agent that is not up yet, as it is shown meanwhile. The keys themselves wait elsewhere.
struct HeldText: Equatable {
    private(set) var text = ""

    mutating func type(_ data: Data) {
        var rest = data[...]
        while let first = rest.first {
            if first == 0x1B {
                let (sign, length) = Self.sign(ofEscape: rest)
                text += sign
                rest = rest.dropFirst(length)
            } else if first == 0x7F || first == 0x08 {
                // After a key that is no character, nobody knows here what it takes away.
                if let last = text.last, !Self.signs.contains(last) { text.removeLast() } else { text += "⌫" }
                rest = rest.dropFirst()
            } else if first < 0x20 {
                text += first == 0x0D ? "⏎" : first == 0x0A ? "↵" : first == 0x09 ? "⇥" : "⌃" + String(UnicodeScalar(first + 0x40))
                rest = rest.dropFirst()
            } else {
                let run = rest.prefix { $0 >= 0x20 && $0 != 0x7F }
                text += String(decoding: run, as: UTF8.self)
                rest = rest.dropFirst(run.count)
            }
        }
    }

    mutating func paste(_ pasted: String) {
        text += pasted.replacingOccurrences(of: "\r\n", with: "\n").map { $0.isNewline ? "↵" : String($0) }.joined()
    }

    private static let signs: Set<Character> = ["⏎", "⇥", "⌫", "←", "→", "↑", "↓", "⎋", "⌥"]

    private static func sign(ofEscape bytes: Data.SubSequence) -> (String, Int) {
        let all = Array(bytes.prefix(32))
        guard all.count > 1, all[1] == UInt8(ascii: "[") || all[1] == UInt8(ascii: "O") else { return all.count > 1 ? ("⌥", 1) : ("⎋", 1) }
        let end = all.dropFirst(2).firstIndex { (0x40 ... 0x7E).contains($0) } ?? all.count - 1
        let sign = switch all[end] {
        case UInt8(ascii: "A"): "↑"
        case UInt8(ascii: "B"): "↓"
        case UInt8(ascii: "C"): "→"
        case UInt8(ascii: "D"): "←"
        default: ""
        }
        return (sign, end + 1)
    }
}

/// Lies over the last screen of an agent whose process is not there: a cat that sleeps, gets up or cannot.
///
/// The system draws what moves. `CatWatch` says whether anything may.
@MainActor
final class SleepCover: NSView, WatchedCat {
    enum Stage: Equatable { case asleep, waking, cannot }

    private(set) var stage: Stage?
    var onRetry: (() -> Void)?
    var onMouseDown: (() -> Void)?
    /// Tests have no such setting of their own.
    var reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private let veil = CALayer(), glow = CAGradientLayer()
    let cat = SleepCat()
    private let watch: CatWatch
    private var catIsDark = true, hasGotUp = false
    private var ground: CGFloat = 0
    private var focusWatch: NSKeyValueObservation?
    private let box = NSView(), label = NSTextField(labelWithString: ""), caret = CALayer()
    private let retry = NSButton()
    private var palette: NekoxThemePalette?
    private(set) var typed = ""
    private(set) var composed = ""
    private var textWidth: CGFloat = 0

    /// The cat that stands is higher than its place.
    private static let place: CGFloat = 170, gap: CGFloat = 20
    private static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    override convenience init(frame: NSRect) { self.init(frame: frame, watch: .shared) }

    init(frame: NSRect, watch: CatWatch) {
        self.watch = watch
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        for one in [veil, glow] { layer?.addSublayer(one) }
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.locations = [0.25, 1]
        layer?.addSublayer(cat.layer)
        box.wantsLayer = true
        box.layer?.cornerRadius = 9
        box.layer?.borderWidth = 0.7
        box.layer?.addSublayer(caret)
        box.isHidden = true
        label.lineBreakMode = .byTruncatingHead
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        box.addSubview(label)
        addSubview(box)
        retry.isBordered = false
        retry.wantsLayer = true
        retry.layer?.cornerRadius = 8
        retry.imagePosition = .imageLeading
        retry.imageHugsTitle = true
        retry.target = self
        retry.action = #selector(tryAgain)
        retry.isHidden = true
        addSubview(retry)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tryAgain() { onRetry?() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The terminal has the mouse again as soon as it is there.
        guard !isLeaving, let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: retry) ? hit : self
    }

    override func mouseDown(with _: NSEvent) { onMouseDown?() }
    // What is below does not scroll and has nothing to select.
    override func scrollWheel(with _: NSEvent) {}
    override func mouseDragged(with _: NSEvent) {}

    // MARK: - Drops

    /// It lies over the terminal, and what is dropped on it is for that.
    func takeDrops(for terminal: NSView) {
        below = terminal
        registerForDraggedTypes(terminal.registeredDraggedTypes)
    }

    private weak var below: NSView?
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { below?.draggingEntered(sender) ?? [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { below?.draggingUpdated(sender) ?? [] }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { below?.performDragOperation(sender) ?? false }

    // MARK: - What it shows

    func paint(_ new: NekoxThemePalette) {
        guard new != palette else { return }
        palette = new
        still {
            let back = new.bgTerminal.nsColor
            veil.backgroundColor = back.withAlphaComponent(0.62).cgColor
            glow.colors = [back.withAlphaComponent(new.isDark ? 0.91 : 0.95).cgColor, back.withAlphaComponent(0).cgColor]
            box.layer?.backgroundColor = new.bgElevated.nsColor.cgColor
            box.layer?.borderColor = new.borderSubtle.nsColor.cgColor
            caret.backgroundColor = new.cursorColor.nsColor.cgColor
            let blue = new.borderFocusSidebar, white = ThemeColorHex("#FFFFFF")
            let onBlue = (white.contrastRatio(against: blue) >= 3 ? white : new.textOnAccent).nsColor
            retry.layer?.backgroundColor = blue.nsColor.cgColor
            retry.contentTintColor = onBlue
            retry.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            retry.attributedTitle = NSAttributedString(string: " " + L10n.s("重试", "Try Again"), attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: onBlue,
            ])
        }
        catIsDark = new.bgTerminal.relativeLuminance < 0.4
        watch.update()
        write()
    }

    static func picture(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "webp", subdirectory: "Sleep"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func show(_ next: Stage) {
        guard next != stage else { return }
        stage = next
        retry.isHidden = next != .cannot
        let label = switch next {
        case .asleep: L10n.s("休眠中", "Asleep")
        case .waking: L10n.s("唤醒中", "Waking up")
        case .cannot: L10n.s("无法唤醒", "Cannot wake up")
        }
        setAccessibilityLabel(label)
        if next != .waking { hasGotUp = false }
        watch.update()
        needsLayout = true
    }

    // MARK: - The cat

    var sight: CatSight {
        guard let window, superview != nil, !isHiddenOrHasHiddenAncestor else { return .away }
        return watch.sees(window) ? .seen : .unseen
    }

    var wantsToMove: Bool { !isLeaving && !reducesMotion() && (stage == .asleep || stage == .waking) }
    var isWaking: Bool { stage == .waking }
    var focus: Int {
        guard let window, let superview, let responder = window.firstResponder as? NSView, responder.isDescendant(of: superview) else { return 0 }
        return window.isKeyWindow ? 2 : 1
    }

    func follow(sight: CatSight, moves: Bool) {
        guard !isLeaving else {
            if sight == .away { cat.play(.nothing, isDark: catIsDark) }
            return
        }
        let act: SleepCat.Act = switch (stage, sight) {
        case (nil, _), (_, .away): .nothing
        case (.cannot, _): .cannot
        case (.asleep, _): moves ? .sleeps : .lies
        case (.waking, _): moves ? .wakes(isUp: hasGotUp) : .stands
        }
        if case .wakes = act, case .wakes = cat.act, catIsDark == cat.isDark { return }
        cat.play(act, isDark: catIsDark)
        // What the user has not seen from its beginning is not played later.
        if stage == .waking { hasGotUp = true }
    }

    /// Whether anything moves here.
    var isMoving: Bool { cat.isMoving }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWatch = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watch.update() }
        }
        if window == nil { watch.remove(self) } else { watch.add(self) }
        if window == nil { cat.play(.nothing, isDark: catIsDark) }
    }

    override func viewDidHide() {
        super.viewDidHide()
        watch.update()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        watch.update()
    }

    /// `composed` is what the input method has not settled yet.
    func show(typed: String, composed: String) {
        guard typed != self.typed || composed != self.composed else { return }
        (self.typed, self.composed) = (typed, composed)
        write()
    }

    private func write() {
        guard let palette else { return }
        box.isHidden = typed.isEmpty && composed.isEmpty
        let color = palette.textPrimary.nsColor
        // More than there is room for is never seen.
        let text = NSMutableAttributedString(string: String(typed.suffix(200)), attributes: [.font: Self.font, .foregroundColor: color])
        text.append(NSAttributedString(string: composed, attributes: [
            .font: Self.font, .foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]))
        textWidth = text.size().width
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingHead
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
        needsLayout = true
    }

    /// Where the text is written, for the candidates of the input method.
    var place: NSRect {
        layoutSubtreeIfNeeded()
        guard !box.isHidden else { return NSRect(x: bounds.midX, y: max(0, ground - Self.gap - 32), width: 1, height: 32) }
        return NSRect(x: box.frame.minX + caret.frame.minX, y: box.frame.minY, width: 1, height: box.frame.height)
    }

    /// It is gone at once for everybody but the eye: the terminal can be read first, and then the cat hops away.
    func leave() {
        onRetry = nil
        onMouseDown = nil
        guard !reducesMotion(), sight == .seen else { return removeFromSuperview() }
        isLeaving = true
        // The pictures of a cat that gets up can still be on their way.
        cat.finish()
        unregisterDraggedTypes()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
        func animate(_ layer: CALayer?, _ path: String, _ values: [Double], _ times: [Double], for seconds: Double) {
            let animation = CAKeyframeAnimation(keyPath: path)
            (animation.values, animation.keyTimes, animation.duration) = (values, times.map { NSNumber(value: $0) }, seconds)
            animation.timingFunctions = values.dropFirst().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
            // Nothing comes back before the view goes.
            (animation.fillMode, animation.isRemovedOnCompletion) = (.forwards, false)
            layer?.add(animation, forKey: "nekox.sleep.leave." + path)
        }
        for one in [veil, glow, box.layer, retry.layer] { animate(one, "opacity", [1, 0], [0, 1], for: 0.16) }
        animate(cat.layer, "opacity", [1, 1, 0], [0, 0.3, 1], for: 0.33)
        animate(cat.layer, "position.y", [0, -2.5, 32].map { ground + $0 }, [0, 0.15, 1], for: 0.33)
        CATransaction.commit()
        watch.update()
    }

    private(set) var isLeaving = false

    // MARK: - Layout

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        still {
            veil.frame = bounds
            // In a small split it gets smaller.
            let scale = min(1, bounds.width / 320, bounds.height / 340)
            let middle = CGPoint(x: bounds.midX, y: bounds.midY)
            glow.frame = CGRect(x: middle.x - 330 * scale, y: middle.y - 250 * scale, width: 660 * scale, height: 500 * scale)
            // In a very small one, what is below the cat comes first.
            let gap = Self.gap * scale, rows = (box.isHidden ? 0 : 32) + (retry.isHidden ? 0 : box.isHidden ? 29 : 41)
            let bottom = max(middle.y - Self.place * scale / 2, gap + CGFloat(rows) + 6)
            ground = bottom
            // On a whole pixel, or the lines get soft.
            let pixels = window?.backingScaleFactor ?? 2
            cat.layer.position = CGPoint(x: (middle.x * pixels).rounded() / pixels, y: (bottom * pixels).rounded() / pixels)
            // Its pictures are for a 2x screen.
            cat.layer.transform = CATransform3DMakeScale(scale / 2, scale / 2, 1)
            let top = bottom - gap
            // The label needs a little more than it says, or it leaves out the first word.
            let wanted = label.intrinsicContentSize, width = min(ceil(max(wanted.width, textWidth)) + 6, max(20, min(bounds.width - 60, 560)))
            box.frame = NSRect(x: round(middle.x - (width + 35) / 2), y: round(top - 32), width: width + 35, height: 32)
            label.frame = NSRect(x: 12, y: round((32 - wanted.height) / 2), width: width, height: wanted.height)
            caret.frame = CGRect(x: 11 + width, y: 8.5, width: 7, height: 15)
            let button = NSSize(width: ceil(retry.intrinsicContentSize.width) + 28, height: 29)
            // What was typed stays in sight, also when it cannot get up.
            let below = box.isHidden ? top : box.frame.minY - 12
            retry.frame = NSRect(x: round(middle.x - button.width / 2), y: round(below - button.height), width: button.width, height: button.height)
        }
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
