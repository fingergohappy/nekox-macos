import AppKit
import QuartzCore

/// What the user types for an agent that is not up yet. Only this window has it: Axon does not know of it.
struct SleepBox {
    enum Piece: Equatable {
        /// Letters, and the keys that only go about in the text.
        case text(Data)
        case paste(String)
        /// Any other key. What comes after it can be for something else than the input box.
        case key(Data)

        var bytes: Data {
            switch self {
            case let .text(data), let .key(data): data
            case let .paste(text): TypeAhead.bytes(ofPaste: text, isMarked: true)
            }
        }
    }

    /// For a few lines. Who has more waits until the agent is there.
    static let limit = 2000
    private(set) var pieces: [Piece] = []
    /// As it is shown meanwhile.
    private(set) var text = ""
    /// Something was too much. From then on nothing is taken, or the next Return would send only the beginning.
    private(set) var isFull = false
    /// So many of them are sent, and nobody has told yet whether they have arrived.
    var underWay = 0
    var isEmpty: Bool { pieces.isEmpty }

    /// False if it does not take that.
    mutating func type(_ data: Data) -> Bool {
        guard hasRoom(for: data.count) else { return false }
        var rest = data[...]
        while let first = rest.first {
            if first == 0x1B {
                let (sign, length) = Self.sign(ofEscape: rest)
                text += sign
                let key = Data(rest.prefix(length))
                pieces.append("←→↑↓".contains(sign) ? .text(key) : .key(key))
                rest = rest.dropFirst(length)
            } else if first == 0x7F || first == 0x08 {
                // After a key that is no character, nobody knows here what it takes away.
                if let last = text.last, !Self.signs.contains(last) { text.removeLast() } else { text += "⌫" }
                pieces.append(.text(Data([first])))
                rest = rest.dropFirst()
            } else if first < 0x20 {
                text += first == 0x0D ? "⏎" : first == 0x0A ? "↵" : first == 0x09 ? "⇥" : "⌃" + String(UnicodeScalar(first + 0x40))
                pieces.append(.key(Data([first])))
                rest = rest.dropFirst()
            } else {
                let run = rest.prefix { $0 >= 0x20 && $0 != 0x7F }
                text += String(decoding: run, as: UTF8.self)
                pieces.append(.text(Data(run)))
                rest = rest.dropFirst(run.count)
            }
        }
        return true
    }

    mutating func paste(_ pasted: String) -> Bool {
        guard hasRoom(for: pasted.utf8.count) else { return false }
        text += pasted.replacingOccurrences(of: "\r\n", with: "\n").map { $0.isNewline ? "↵" : String($0) }.joined()
        pieces.append(.paste(pasted))
        return true
    }

    private mutating func hasRoom(for count: Int) -> Bool {
        if pieces.reduce(count, { $0 + $1.bytes.count }) > Self.limit { isFull = true }
        return !isFull
    }

    /// What can go at once: all up to the next key that may switch something, or that key alone.
    var next: ArraySlice<Piece> {
        let run = pieces.prefix { if case .key = $0 { false } else { true } }
        return run.isEmpty ? pieces.prefix(1) : run
    }

    /// What was under way has arrived.
    mutating func arrived() {
        pieces.removeFirst(underWay)
        underWay = 0
    }

    /// As text that the user can read and copy. Return is a new line, and other keys are left out.
    var readable: String {
        // What is sent can be there, whatever the user has typed after that.
        Self.readable(pieces.prefix(underWay)) + Self.readable(pieces.dropFirst(underWay))
    }

    private static func readable(_ pieces: ArraySlice<Piece>) -> String {
        // Where the cursor is after one of those, nobody knows here. Too much is better than too little.
        let knowsCursor = pieces.allSatisfy { piece in
            if case .paste = piece { return true }
            return piece.bytes.first.map { $0 >= 0x20 || [0x08, 0x0A, 0x0D].contains($0) } ?? true
        }
        return pieces.reduce(into: "") { text, piece in
            switch piece {
            case let .paste(pasted): text += pasted
            case let .text(data), let .key(data):
                switch data.first {
                case 0x1B?: break
                case 0x0D?, 0x0A?: text += "\n"
                case 0x09?: text += "\t"
                case 0x7F?, 0x08?: if knowsCursor, text.last?.isNewline == false { text.removeLast() }
                case let first? where first < 0x20: break
                default: text += String(decoding: data, as: UTF8.self)
                }
            }
        }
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
/// Nothing moves while it sleeps. When it gets up, the system draws the movement, and Nekox does nothing for it.
@MainActor
final class SleepCover: NSView {
    enum Stage: Equatable { case asleep, waking, cannot }
    private enum Pose: String, CaseIterable {
        case sleep, peek, stretch, cannot

        /// So that it is the same cat in all of them.
        var width: CGFloat {
            switch self {
            case .sleep, .peek: 230
            case .stretch: 228
            case .cannot: 234
            }
        }
    }

    private(set) var stage: Stage?
    var onRetry: (() -> Void)?
    var onMouseDown: (() -> Void)?
    /// Tests have no such setting of their own.
    var reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private let veil = CALayer(), glow = CAGradientLayer()
    private var cats: [Pose: CALayer] = [:]
    private var sizes: [Pose: CGSize] = [:]
    private var catsAreDark: Bool?
    private let box = NSView(), label = NSTextField(labelWithString: ""), caret = CALayer()
    private let why = NSTextField(labelWithString: "")
    /// It cannot wake up because of this, and the user can want it all the same.
    private(set) var change: AxonEnvChange?
    private let retry = NSButton()
    private var palette: NekoxThemePalette?
    private(set) var typed = ""
    private(set) var composed = ""
    private(set) var isFull = false
    private var textWidth: CGFloat = 0

    /// The cat that stretches is higher than its place.
    private static let place: CGFloat = 170, gap: CGFloat = 20
    private static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        for one in [veil, glow] { layer?.addSublayer(one) }
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.locations = [0.25, 1]
        for pose in Pose.allCases {
            let cat = CALayer()
            cat.contentsGravity = .resizeAspect
            // All of them lie on the same ground.
            cat.anchorPoint = CGPoint(x: 0.5, y: 0)
            cat.opacity = 0
            layer?.addSublayer(cat)
            cats[pose] = cat
        }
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
        why.font = .systemFont(ofSize: 12.5)
        why.alignment = .center
        why.lineBreakMode = .byTruncatingTail
        why.isHidden = true
        addSubview(why)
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
        guard let hit = super.hitTest(point) else { return nil }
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
            caret.backgroundColor = new.cursorColor.nsColor.cgColor
            let blue = new.borderFocusSidebar, white = ThemeColorHex("#FFFFFF")
            let onBlue = (white.contrastRatio(against: blue) >= 3 ? white : new.textOnAccent).nsColor
            retry.layer?.backgroundColor = blue.nsColor.cgColor
            retry.contentTintColor = onBlue
            retry.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            why.textColor = new.textPrimary.nsColor
            nameButton()
            loadCats(isDark: new.bgTerminal.relativeLuminance < 0.4)
        }
        write()
    }

    private func nameButton() {
        guard let color = retry.contentTintColor else { return }
        let name = change == nil ? L10n.s("重试", "Try Again") : L10n.s("仍要唤醒", "Wake Anyway")
        retry.attributedTitle = NSAttributedString(string: " " + name, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: color,
        ])
        retry.setAccessibilityLabel(name)
    }

    /// In a few words, so that the user knows what the button accepts.
    static func words(for change: AxonEnvChange) -> String {
        guard !change.names.isEmpty else { return L10n.s("读不到启动环境", "Cannot read its environment") }
        let first = change.names.prefix(2).joined(separator: L10n.s("、", ", ")), more = change.names.count - 2
        let names = more > 0 ? first + L10n.s(" 等 \(change.names.count) 项", " and \(more) more") : first
        return L10n.s("启动环境变了：", "Environment changed: ") + names
    }

    private func loadCats(isDark: Bool) {
        guard catsAreDark != isDark else { return }
        catsAreDark = isDark
        for (pose, cat) in cats {
            let picture = Self.picture("\(pose.rawValue)-\(isDark ? "dark" : "light")")
            cat.contents = picture
            sizes[pose] = picture.map { CGSize(width: $0.width, height: $0.height) }
        }
    }

    static func picture(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "webp", subdirectory: "Sleep"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// `change` is why it cannot, if the user can decide about that.
    func show(_ next: Stage, because change: AxonEnvChange? = nil) {
        let change = next == .cannot ? change : nil
        if change != self.change {
            self.change = change
            why.stringValue = change.map { Self.words(for: $0) } ?? ""
            // There is not always room for all of them.
            let names = change.flatMap { $0.names.isEmpty ? nil : $0.names.joined(separator: "\n") }
            (why.toolTip, retry.toolTip) = (names, names)
            why.isHidden = change == nil
            nameButton()
            setAccessibilityHelp(change.map { Self.words(for: $0) })
            needsLayout = true
        }
        guard next != stage else { return }
        let before = stage
        stage = next
        retry.isHidden = next != .cannot
        let label = switch next {
        case .asleep: L10n.s("休眠中", "Asleep")
        case .waking: L10n.s("唤醒中", "Waking up")
        case .cannot: L10n.s("无法唤醒", "Cannot wake up")
        }
        setAccessibilityLabel(label)
        let pose: Pose = switch next {
        case .asleep: .sleep
        case .waking: .stretch
        case .cannot: .cannot
        }
        still {
            for (one, cat) in cats {
                cat.removeAllAnimations()
                cat.opacity = one == pose ? 1 : 0
            }
        }
        if next == .waking, !reducesMotion() { getUp(from: before == .cannot ? .cannot : .sleep) }
        needsLayout = true
    }

    /// It opens one eye, and then it stretches until it is up.
    private func getUp(from first: Pose) {
        let now = CACurrentMediaTime()
        func fade(_ pose: Pose, _ steps: [(at: Double, opacity: Float)]) {
            guard let cat = cats[pose], let last = steps.last else { return }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = steps.map(\.opacity)
            fade.keyTimes = steps.map { NSNumber(value: $0.at / last.at) }
            fade.duration = last.at
            cat.add(fade, forKey: "nekox.sleep.fade")
        }
        fade(first, [(0, 1), (0.12, 0)])
        fade(.peek, [(0, 0), (0.12, 1), (0.65, 1), (0.85, 0)])
        fade(.stretch, [(0, 0), (0.65, 0), (0.85, 1)])
        let stretch = CAKeyframeAnimation(keyPath: "transform.scale.y")
        stretch.values = [1, 1.05, 1, 0.95, 1]
        stretch.calculationMode = .cubic
        stretch.duration = 1.96
        stretch.repeatCount = .infinity
        stretch.beginTime = now + 0.85
        cats[.stretch]?.add(stretch, forKey: "nekox.sleep.stretch")
    }

    /// Whether anything moves here.
    var isMoving: Bool { cats.values.contains { !($0.animationKeys() ?? []).isEmpty } }

    /// `composed` is what the input method has not settled yet.
    func show(_ typed: SleepBox, composed: String) {
        guard typed.text != self.typed || composed != self.composed || typed.isFull != isFull else { return }
        (self.typed, self.composed, isFull) = (typed.text, composed, typed.isFull)
        write()
    }

    private func write() {
        guard let palette else { return }
        box.isHidden = typed.isEmpty && composed.isEmpty && !isFull
        // It takes no more.
        box.layer?.borderColor = (isFull ? palette.stateWaiting : palette.borderSubtle).nsColor.cgColor
        box.layer?.borderWidth = isFull ? 1.5 : 0.7
        caret.isHidden = isFull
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
        let below = cats[.sleep]?.frame.minY ?? bounds.midY
        guard !box.isHidden else { return NSRect(x: bounds.midX, y: max(0, below - Self.gap - 32), width: 1, height: 32) }
        return NSRect(x: box.frame.minX + caret.frame.minX, y: box.frame.minY, width: 1, height: box.frame.height)
    }

    /// It is gone at once for everybody but the eye.
    func leave() {
        onRetry = nil
        onMouseDown = nil
        guard !reducesMotion(), window != nil, let layer else { return removeFromSuperview() }
        isLeaving = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.35
        layer.opacity = 0
        layer.add(fade, forKey: "nekox.sleep.leave")
        CATransaction.commit()
    }

    private(set) var isLeaving = false

    // MARK: - Layout

    override func layout() {
        super.layout()
        still {
            veil.frame = bounds
            // In a small split it gets smaller.
            let rows = CGFloat((box.isHidden ? 0 : 32) + (retry.isHidden ? 0 : box.isHidden ? 29 : 41) + (why.isHidden ? 0 : 27))
            let room = why.isHidden ? 1 : max(0.1, (bounds.height - rows - 10) / 160)
            let scale = min(1, bounds.width / 320, bounds.height / 340, room)
            let middle = CGPoint(x: bounds.midX, y: bounds.midY)
            glow.frame = CGRect(x: middle.x - 330 * scale, y: middle.y - 250 * scale, width: 660 * scale, height: 500 * scale)
            // In a very small one, what is below the cat comes first.
            let gap = Self.gap * scale
            let bottom = max(middle.y - Self.place * scale / 2, gap + rows + 6)
            for (pose, cat) in cats {
                let ratio = sizes[pose].map { $0.height / $0.width } ?? 0
                cat.bounds = CGRect(x: 0, y: 0, width: pose.width * scale, height: pose.width * scale * ratio)
                cat.position = CGPoint(x: middle.x, y: bottom)
                cat.contentsScale = window?.backingScaleFactor ?? 2
            }
            let top = bottom - gap
            // The label needs a little more than it says, or it leaves out the first word.
            let wanted = label.intrinsicContentSize, width = min(ceil(max(wanted.width, textWidth)) + 6, max(20, min(bounds.width - 60, 560)))
            box.frame = NSRect(x: round(middle.x - (width + 35) / 2), y: round(top - 32), width: width + 35, height: 32)
            label.frame = NSRect(x: 12, y: round((32 - wanted.height) / 2), width: width, height: wanted.height)
            caret.frame = CGRect(x: 11 + width, y: 8.5, width: 7, height: 15)
            let button = NSSize(width: ceil(retry.intrinsicContentSize.width) + 28, height: 29)
            // What was typed stays in sight, also when it cannot get up.
            var below = box.isHidden ? top : box.frame.minY - 12
            if !why.isHidden {
                let width = min(ceil(why.intrinsicContentSize.width) + 4, max(20, bounds.width - 32))
                why.frame = NSRect(x: round(middle.x - width / 2), y: round(below - 17), width: width, height: 17)
                below -= 27
            }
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
