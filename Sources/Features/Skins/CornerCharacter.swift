import AppKit

/// A small character in the corner of the terminal that the user is in. What it does tells what the agent does.
/// It moves for a moment when that changes, and otherwise stands still, so it costs nothing.
@MainActor
final class CornerCharacter {
    static let size: CGFloat = 72, margin: CGFloat = 10
    /// Smaller terminals have no room for it.
    static let smallest = NSSize(width: 320, height: 200)
    static let faint: Float = 0.25

    /// The agent in the terminal.
    struct Agent: Equatable {
        let key: String
        let mood: Skin.Mood
        /// How many turns it has finished.
        let turns: UInt64
        let character: Skin.Character
    }

    /// For tests.
    struct Times {
        /// What changes back within this time was nothing.
        var settle = Duration.seconds(1)
        /// The user who looks on has read at once what is done, so it is shown for so long.
        var done = Duration.seconds(6)
        var askAgain = Duration.seconds(15)
        var look = Duration.milliseconds(400)
        /// The corner has to be free for so long.
        var clear = Duration.milliseconds(1500)
    }

    let view = CornerView()
    var times = Times()
    private(set) var shown: (mood: Skin.Mood, file: URL)?
    private(set) var isFaint = false
    /// How often it has moved.
    private(set) var moves = 0
    private weak var card: PaneCard?
    private var agent: Agent?
    private var mood = Skin.Mood.awake
    /// How many of its turns have been shown as done.
    private var turns: UInt64 = 0
    private var mayMove = false
    private var change: Task<Void, Never>?, loading: Task<Void, Never>?, again: Task<Void, Never>?
    private var looking: Task<Void, Never>?, clearing: Task<Void, Never>?
    var isSeen: (NSWindow?) -> Bool = { WindowSight($0).isSeen && ScreenWatch.shared.isOn }

    /// Nil for the agent or the card: there is none. `isCovered`: something else needs the place.
    func show(_ next: Agent?, on card: PaneCard?, isCovered: Bool, mayMove: Bool) {
        guard let next, let card else { return leave() }
        self.mayMove = mayMove
        if !mayMove { again?.cancel(); again = nil }
        view.setCovered(isCovered || card.isStarting)
        guard card === self.card, next.key == agent?.key, next.character == agent?.character else {
            leave()
            (self.card, agent, mood, turns) = (card, next, next.mood, next.turns)
            card.place(view, size: Self.size, margin: Self.margin)
            card.onRead = { [weak self] in self?.textMayHaveChanged() }
            view.setCovered(isCovered || card.isStarting)
            listen()
            look(isFirst: true)
            return load(moves: false)
        }
        let old = agent
        agent = next
        guard next.mood != old?.mood || next.turns != old?.turns else { return }
        let isDone = next.mood == .awake && next.turns > turns
        change?.cancel()
        change = Task { [weak self, times] in
            guard (try? await Task.sleep(for: times.settle)) != nil else { return }
            if isDone {
                self?.become(.done)
                guard (try? await Task.sleep(for: times.done)) != nil else { return }
            }
            self?.become(next.mood)
        }
    }

    private func become(_ next: Skin.Mood) {
        if next == .done { turns = agent?.turns ?? turns }
        guard next != mood else { return }
        mood = next
        load(moves: true)
    }

    private func leave() {
        for task in [change, loading, again, looking, clearing] { task?.cancel() }
        (change, loading, again, looking, clearing) = (nil, nil, nil, nil, nil)
        output?.whenOutputComes(nil)
        card?.onRead = nil
        view.removeFromSuperview()
        view.clear()
        (card, agent, shown, isFaint) = (nil, nil, nil, false)
    }

    // MARK: The picture

    /// Reads it where nobody waits for it. Only the one that is shown is kept.
    private func load(moves: Bool) {
        guard let agent else { return }
        again?.cancel()
        again = nil
        loading?.cancel()
        let mood = mood, last = shown?.file, height = Int(Self.size * (card?.window?.backingScaleFactor ?? 2))
        let all = agent.character.pictures(for: mood), others = all.filter { $0 != last }
        // The next one counts if one cannot be read.
        let files = [(others.isEmpty ? all : others).randomElement(), agent.character.awake].compactMap { $0 } + (Skin.Character.cat?.pictures(for: mood) ?? [])
        loading = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { () -> Found? in
                for file in files {
                    if let picture = SkinPicture(file), let image = picture.frame(height: height) { return Found(file: file, image: image, isFilm: picture.isShort) }
                }
                return nil
            }.value
            guard !Task.isCancelled, let self else { return }
            shown = found.map { (mood, $0.file) }
            view.set(found?.image)
            guard let found else { return }
            if moves { move(found) }
            if mood == .ask { askAgain(found) }
        }
    }

    private struct Found: @unchecked Sendable {
        let file: URL
        let image: CGImage
        /// It moves by itself, and is over in a moment.
        let isFilm: Bool
    }

    private func askAgain(_ found: Found) {
        guard mayMove else { return }
        again = Task { [weak self, times] in
            while (try? await Task.sleep(for: times.askAgain, tolerance: .seconds(1))) != nil {
                guard let self else { return }
                move(found)
            }
        }
    }

    private func move(_ found: Found) {
        guard mayMove, !view.isCovered, isSeen(view.window) else { return }
        moves += 1
        guard found.isFilm else { return view.nudge() }
        view.play(found.file, height: found.image.height, then: found.image)
    }

    // MARK: Text below it

    private var output: TerminalOutput? { card?.terminalOutput }

    /// Only once for each look: a program that writes all the time is not looked at each time.
    private func listen() {
        output?.whenOutputComes { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.textMayHaveChanged() } }
        }
    }

    private func textMayHaveChanged() {
        guard looking == nil, card != nil else { return }
        looking = Task { [weak self, times] in
            guard (try? await Task.sleep(for: times.look)) != nil, let self else { return }
            looking = nil
            listen()
            look(isFirst: false)
        }
    }

    private func look(isFirst: Bool) {
        if isTextBelow {
            clearing?.cancel()
            clearing = nil
            setFaint(true, isFirst: isFirst)
        } else if isFaint, clearing == nil {
            clearing = Task { [weak self, times] in
                guard (try? await Task.sleep(for: times.clear)) != nil, let self else { return }
                clearing = nil
                if !isTextBelow { setFaint(false, isFirst: false) }
            }
        }
    }

    private func setFaint(_ isFaint: Bool, isFirst: Bool) {
        guard isFaint != self.isFaint else { return }
        self.isFaint = isFaint
        view.setOpacity(isFaint ? Self.faint : 1, isFaded: !isFirst)
    }

    private var isTextBelow: Bool {
        guard let output, let card, let text = output.viewportText else { return false }
        return Self.isText(text, below: Self.size + Self.margin, of: card.bounds.size, columns: output.columns)
    }

    /// Whether the square of `reach` in the corner at the top right has text. `text` has one line for each row.
    nonisolated static func isText(_ text: String, below reach: CGFloat, of size: NSSize, columns: Int) -> Bool {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard columns > 0, size.width > 0, size.height > 0 else { return false }
        let count = Int((reach / size.height * CGFloat(rows.count)).rounded(.up)), first = columns - Int((reach / size.width * CGFloat(columns)).rounded(.up))
        return rows.prefix(count).contains { row in
            var column = 0
            for scalar in row.unicodeScalars {
                column += width(of: scalar)
                if column > first, !scalar.properties.isWhitespace { return true }
            }
            return false
        }
    }

    private nonisolated static func width(of scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 0x1100 ... 0x115F, 0x2E80 ... 0x303E, 0x3041 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE6F, 0xFF00 ... 0xFF60,
             0xFFE0 ... 0xFFE6, 0x1F300 ... 0x1F64F, 0x1F900 ... 0x1F9FF, 0x20000 ... 0x3FFFD: return 2
        case 0 ..< 0x300: return 1
        default: break
        }
        return switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: 0
        default: 1
        }
    }
}

/// Takes no clicks.
@MainActor
final class CornerView: NSView {
    private let figure = CALayer()
    private var film: Task<Void, Never>?
    private(set) var isCovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.zPosition = 42
        figure.anchorPoint = CGPoint(x: 0.5, y: 0)
        figure.contentsGravity = .resizeAspect
        layer?.addSublayer(figure)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        hideIfCramped()
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        hideIfCramped()
    }

    private func hideIfCramped() {
        guard let room = superview?.bounds.size else { return }
        isHidden = room.width < CornerCharacter.smallest.width || room.height < CornerCharacter.smallest.height
    }

    override func layout() {
        super.layout()
        quiet {
            figure.bounds = bounds
            figure.position = CGPoint(x: bounds.midX, y: 0)
        }
    }

    var image: CGImage? { figure.contents.map { $0 as! CGImage } }
    var opacity: Float { figure.opacity }

    func set(_ image: CGImage?) {
        film?.cancel()
        film = nil
        quiet { figure.contents = image }
    }

    func clear() {
        set(nil)
        figure.removeAllAnimations()
        isCovered = false
        layer?.removeAllAnimations()
        quiet {
            figure.opacity = 1
            layer?.opacity = 1
        }
    }

    /// Something else is there.
    func setCovered(_ isCovered: Bool) {
        guard isCovered != self.isCovered else { return }
        self.isCovered = isCovered
        fade(layer, to: isCovered ? 0 : 1)
    }

    func setOpacity(_ opacity: Float, isFaded: Bool) {
        guard isFaded else { return quiet { figure.opacity = opacity } }
        fade(figure, to: opacity)
    }

    private func fade(_ layer: CALayer?, to opacity: Float) {
        guard let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (layer.presentation()?.opacity ?? layer.opacity, opacity, 0.2)
        fade.preferredFrameRateRange = Self.calm
        quiet { layer.opacity = opacity }
        layer.add(fade, forKey: "nekox.corner.fade")
    }

    private static let calm = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

    /// A little hop, for a picture that does not move by itself.
    func nudge() {
        func keys(_ path: String, _ values: [Double]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: path)
            (animation.values, animation.duration, animation.preferredFrameRateRange) = (values, 0.6, Self.calm)
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
            return animation
        }
        let hop = CAAnimationGroup()
        hop.animations = [keys("transform.scale.y", [1, 0.93, 1.05, 0.98, 1]), keys("transform.scale.x", [1, 1.04, 0.97, 1.01, 1])]
        (hop.duration, hop.preferredFrameRateRange) = (0.6, Self.calm)
        figure.add(hop, forKey: "nekox.corner.hop")
    }

    /// Once, one frame after the other. No more of them are in memory than the one that is shown.
    func play(_ file: URL, height: Int, then still: CGImage) {
        film?.cancel()
        let last = Still(image: still)
        film = Task.detached(priority: .userInitiated) { [weak self] in
            guard let picture = SkinPicture(file) else { return }
            var next = ContinuousClock.now
            for (index, delay) in picture.delays.enumerated() {
                let frame = picture.frame(index, height: height).map(Still.init)
                guard !Task.isCancelled, await self?.take(frame) != nil else { return }
                next += .seconds(delay)
                guard (try? await Task.sleep(until: next, tolerance: .milliseconds(5), clock: .continuous)) != nil else { return }
            }
            await self?.take(last)
        }
    }

    private struct Still: @unchecked Sendable { let image: CGImage }

    private func take(_ frame: Still?) {
        guard film?.isCancelled == false, let frame else { return }
        quiet { figure.contents = frame.image }
    }

    private func quiet(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
