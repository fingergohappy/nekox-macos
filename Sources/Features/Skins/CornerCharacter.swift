import AppKit

/// Where the character is: how far from the left and from the top, each from 0 to 1 of the room it has. So it is never outside, whatever
/// the size of the window.
struct CornerSpot: Equatable {
    var x = 1.0, y = 0.0

    /// At the top right.
    static let usual = CornerSpot()
    private static let key = "nekox.corner.v1"

    /// The same one for all tabs.
    @MainActor static func read(_ defaults: UserDefaults) -> CornerSpot {
        guard let values = defaults.array(forKey: key) as? [Double], values.count == 2, values.allSatisfy(\.isFinite) else { return .usual }
        return CornerSpot(x: min(max(values[0], 0), 1), y: min(max(values[1], 0), 1))
    }

    @MainActor func write(_ defaults: UserDefaults) {
        if self == .usual { defaults.removeObject(forKey: Self.key) } else { defaults.set([x, y], forKey: Self.key) }
    }

    /// Where the lower left of it can be. `area` is not flipped.
    private static func room(in area: NSRect) -> NSRect {
        let inner = area.insetBy(dx: CornerCharacter.margin, dy: CornerCharacter.margin), size = CornerCharacter.size
        return NSRect(x: inner.minX, y: inner.minY, width: max(0, inner.width - size), height: max(0, inner.height - size))
    }

    func frame(in area: NSRect) -> NSRect {
        let room = Self.room(in: area)
        return NSRect(x: (room.minX + room.width * x).rounded(), y: (room.maxY - room.height * y).rounded(), width: CornerCharacter.size, height: CornerCharacter.size)
    }

    /// Where it was let go. Near an edge it goes to the edge.
    init(of frame: NSRect, in area: NSRect) {
        func part(_ place: Double, _ length: Double) -> Double {
            if length <= 0 || place < CornerCharacter.snap { return 0 }
            return place > length - CornerCharacter.snap ? 1 : place / length
        }
        let room = Self.room(in: area)
        (x, y) = (part(frame.minX - room.minX, room.width), part(room.maxY - frame.minY, room.height))
    }

    init(x: Double = 1, y: Double = 0) { (self.x, self.y) = (x, y) }
}

/// A small character over the terminals of a tab, one for the whole tab. What it does tells what the agents there do.
/// It moves for a moment when that changes, and otherwise stands still: whatever moves all the time keeps WindowServer busy.
/// The user can put it somewhere else.
@MainActor
final class CornerCharacter {
    nonisolated static let size: CGFloat = 72, margin: CGFloat = 10, snap: CGFloat = 24
    /// Smaller stages have no room for it.
    static let smallest = NSSize(width: 320, height: 200)
    static let faint: Float = 0.25

    /// Who stands for a tab, and what all agents of the tab do together.
    struct Agent: Equatable {
        let tab: UUID
        let key: String
        let mood: Skin.Mood
        /// How many turns each agent of the tab has finished, by its key.
        let turns: [String: UInt64]
        let character: Skin.Character
    }

    /// For tests.
    struct Times {
        /// What changes back within this time was nothing.
        var settle = Duration.seconds(1)
        /// The user who looks on has read at once what is done, so it is shown for so long.
        var done = Duration.seconds(6)
        var look = Duration.milliseconds(400)
        /// To look takes the terminal a moment. While a program writes it is looked at once in `busy`, and while somebody types not at all.
        var calm = Duration.milliseconds(300), busy = Duration.seconds(3)
        /// From one movement in a tab to the next. What changes meanwhile changes only the picture.
        var rest = Duration.seconds(10)
        /// While it works, from one pose to the next.
        var beat = Duration.milliseconds(500)
        /// Whoever still waits for the user waves again after this time, and whoever has nothing to do moves now and then.
        var again = Duration.seconds(20), idle = 30.0 ... 60.0
        /// The user has left the Mac alone for so long, in seconds.
        var away = 60.0
        /// The place has to be free for so long.
        var clear = Duration.milliseconds(1500)
    }

    let view = CornerView()
    var times = Times()
    var idleSeconds: @MainActor () -> Double = UserActivity.idleSeconds
    /// The user has put it somewhere.
    var onDrop: () -> Void = {}
    /// Whether it waits for anything. For tests.
    var isWaiting: Bool { [change, loading, looking, acting].contains { $0 != nil } }
    /// How often another pose was shown, and how often of that together with news of the terminal.
    private(set) var beats = 0, sharedBeats = 0
    private var acting: Task<Void, Never>?
    /// Waits for what the terminal shows next.
    private var onNews: (() -> Void)?
    private let id = UUID()
    private let defaults: UserDefaults
    private(set) var shown: (mood: Skin.Mood, file: URL)?
    private(set) var isFaint = false
    /// How often it has moved.
    private(set) var moves = 0
    private var lastMoves: [UUID: ContinuousClock.Instant] = [:]
    /// How often it has looked for text, and when.
    private(set) var looks = 0
    private var lastLook: ContinuousClock.Instant?
    /// How often it has asked for a picture.
    private(set) var loads = 0
    private var agent: Agent?
    private var mood = Skin.Mood.awake
    /// Those that have been shown as done, or were there before.
    private var turns: [String: UInt64] = [:]
    private var mayMove = false
    private weak var stage: NSView?
    private var isTaken: (NSRect) -> Bool = { _ in false }
    private var change: Task<Void, Never>?, loading: Task<Void, Never>?, looking: Task<Void, Never>?
    /// What `change` waits to show.
    private var goal: Goal?
    /// There has been no text below it since then.
    private var clearSince: ContinuousClock.Instant?
    var isSeen: (NSWindow?) -> Bool = { WindowSight($0).isSeen && ScreenWatch.shared.isOn }

    private struct Goal: Equatable {
        let mood: Skin.Mood
        /// Shown as done first.
        let isDone: Bool
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Without it nobody knows whether somebody types.
        UserActivity.watch()
        view.area = { [weak self] in self?.stage?.frame }
        view.onDrop = { [weak self] in self?.drop(at: $0) }
        view.onAttention = { [weak self] in self?.showOpacity(isFaded: true) }
    }

    /// Nil: there is none. `cards` are the panes that are seen, `stage` is the view with all of them, and `isTaken` says whether something
    /// else needs a place.
    func show(_ next: Agent?, over cards: [PaneCard], in stage: NSView, mayMove: Bool, isTaken: @escaping (NSRect) -> Bool) {
        guard let next, let parent = stage.superview else { return leave() }
        let isSwitched = mayMove != self.mayMove
        defer { if isSwitched, loading == nil { act(isEntry: false) } }
        (self.stage, self.mayMove, self.isTaken) = (stage, mayMove, isTaken)
        view.isAnimated = mayMove
        self.cards = cards.map { Card(card: $0) }
        let isNew = view.superview !== parent
        if isNew {
            parent.addSubview(view, positioned: .above, relativeTo: stage)
            UserActivity.onKey[id] = { [weak self] in self?.view.showPose(nil) }
        }
        place(isFirst: isNew)
        guard let old = agent, next.tab == old.tab, next.key == old.key, next.character == old.character else {
            change?.cancel()
            (agent, mood, turns, goal) = (next, next.mood, next.turns, nil)
            return load(moves: false)
        }
        agent = next
        // Panes that came or went have not finished anything.
        turns = Dictionary(uniqueKeysWithValues: next.turns.map { ($0.key, turns[$0.key] ?? $0.value) })
        guard next.mood != old.mood || next.turns != old.turns else { return }
        let goal = Goal(mood: next.mood, isDone: next.mood == .awake && next.turns.contains { $0.value > turns[$0.key] ?? $0.value })
        // Other agents that finish meanwhile do not make it wait longer.
        guard goal != self.goal else { return }
        self.goal = goal
        change?.cancel()
        change = Task { [weak self, times] in
            guard (try? await Task.sleep(for: times.settle)) != nil else { return }
            self?.goal = nil
            if goal.isDone {
                self?.become(.done)
                guard (try? await Task.sleep(for: times.done)) != nil else { return }
            }
            self?.become(goal.mood)
        }
    }

    func end() { leave() }

    private func become(_ next: Skin.Mood) {
        if next == .done { turns = agent?.turns ?? turns }
        guard next != mood else { return }
        mood = next
        load(moves: true)
    }

    private func leave() {
        for task in [change, loading, looking, acting] { task?.cancel() }
        (change, loading, looking, acting, goal, clearSince, onNews) = (nil, nil, nil, nil, nil, nil, nil)
        UserActivity.onKey[id] = nil
        below.forEach(ignore)
        (cards, below) = ([], [])
        view.removeFromSuperview()
        view.clear()
        (agent, shown, still, isFaint, lastLook) = (nil, nil, nil, false, nil)
    }

    // MARK: The place

    private struct Card { weak var card: PaneCard? }
    private struct Below: Equatable {
        weak var card: PaneCard?
        /// A terminal can get another one, as when tmux has to be started in another way.
        weak var output: TerminalOutput?
        /// The part of the card that it lies on.
        let part: NSRect
        static func == (a: Below, b: Below) -> Bool { a.card === b.card && a.output === b.output && a.part == b.part }
    }

    private var cards: [Card] = []
    private var below: [Below] = []

    /// Again after the panes or the window have another size.
    func place(isFirst: Bool = false) {
        guard let stage, view.superview != nil, !view.isDragging else { return }
        let area = stage.frame, frame = CornerSpot.read(defaults).frame(in: area)
        if view.frame != frame { view.frame = frame }
        view.isHidden = area.width < Self.smallest.width || area.height < Self.smallest.height
        let found = cards.compactMap { entry -> Below? in
            guard let card = entry.card, card.window != nil else { return nil }
            let part = card.convert(view.bounds, from: view).intersection(card.bounds)
            return part.isEmpty ? nil : Below(card: card, output: card.terminalOutput, part: part)
        }
        view.setCovered(isTaken(frame))
        guard found != below else { return }
        below.forEach(ignore)
        below = found
        for entry in below { entry.card?.onRead = { [weak self] in self?.textMayHaveChanged() } }
        listen()
        (lastLook, clearSince) = (nil, nil)
        guard isFirst else { return textMayHaveChanged() }
        guard isBusy else { return look(isFirst: true) }
        // Nobody knows yet what is there.
        setFaint(true, isFirst: true)
        textMayHaveChanged()
    }

    /// Nil: where it usually is.
    private func drop(at frame: NSRect?) {
        guard let area = stage?.frame else { return }
        let old = view.frame
        (frame.map { CornerSpot(of: $0, in: area) } ?? .usual).write(defaults)
        place()
        if mayMove { view.glide(from: old) }
        showOpacity(isFaded: true)
        onDrop()
    }

    // MARK: The picture

    /// Reads it where nobody waits for it.
    private func load(moves: Bool) {
        guard let agent else { return }
        loading?.cancel()
        acting?.cancel()
        view.showPose(nil)
        loads += 1
        let mood = mood, last = shown?.file, height = Int(Self.size * (view.window?.backingScaleFactor ?? 2))
        let all = agent.character.pictures(for: mood), others = all.filter { $0 != last }
        // The next one counts if one cannot be read.
        let files = [(others.isEmpty ? all : others).randomElement(), agent.character.awake].compactMap { $0 } + (Skin.Character.cat?.pictures(for: mood) ?? [])
        loading = Task { [weak self] in
            let found = await CornerPictures.shared.first(of: files, height: height)
            guard !Task.isCancelled, let self else { return }
            shown = found.map { (mood, $0.file) }
            view.set(found?.image)
            (still, loading) = (found, nil)
            // Whoever works, or has nothing to do, has no movement for the beginning that the next one would have to wait for.
            let isEntry = moves && (!hasAction || mood == .ask || mood == .done) && mayMoveNow()
            if isEntry, let found, !hasAction {
                if found.isFilm { view.play(found.file, height: found.image.height, then: found.image) } else { view.nudge() }
            }
            act(isEntry: isEntry)
        }
    }

    private func mayMoveNow() -> Bool {
        guard mayAct, let tab = agent?.tab else { return false }
        lastMoves = lastMoves.filter { .now - $0.value < times.rest }
        guard lastMoves[tab] == nil else { return false }
        lastMoves[tab] = .now
        moves += 1
        return true
    }

    // MARK: Actions

    private var still: CornerPicture?
    /// They belong to the picture of the state without a number, and not to others or to one that stepped in.
    private var actions: [Skin.Action] {
        guard let agent, let still, agent.character.pictures(for: mood).first == still.file else { return [] }
        return agent.character.actions[Skin.state(of: mood)] ?? []
    }
    private var hasAction: Bool { !actions.isEmpty }

    /// Until the state is another one. Between two poses nothing is left that runs.
    private func act(isEntry: Bool) {
        acting?.cancel()
        (acting, onNews) = (nil, nil)
        view.setPoses([])
        let actions = actions, mood = mood
        guard let still, !actions.isEmpty, mayMove else { return }
        acting = Task { [weak self, times] in
            var good = actions
            /// The first that can be read as a whole. No more are opened, and only now. Those that cannot be read are not tried again.
            @MainActor func ready(_ actions: [Skin.Action]) async -> (action: Skin.Action, poses: [CornerPicture])? {
                for action in actions where !Task.isCancelled {
                    let poses = await CornerPictures.shared.poses(action.poses, like: still)
                    if poses.count == action.poses.count, !Task.isCancelled { return (action, poses) }
                    good.removeAll { $0 == action }
                }
                return nil
            }
            @MainActor func play() async {
                guard self?.mayAct == true, let one = await ready(good.shuffled()) else { return }
                await self?.play(one.action, one.poses, still)
            }
            switch mood {
            case .work:
                if let one = await ready(actions) { await self?.keepWorking(one.poses, still) }
            case .done:
                if isEntry { await play() }
            case .ask:
                if isEntry { await play() }
                while !good.isEmpty, (try? await Task.sleep(for: times.again, tolerance: times.again * 0.05)) != nil { await play() }
            case .awake:
                while !good.isEmpty, (try? await Task.sleep(for: .seconds(Double.random(in: times.idle)), tolerance: .seconds(times.idle.lowerBound * 0.05))) != nil { await play() }
            }
        }
    }

    /// Once. Whatever stops it stops it at once, and it does not go on later.
    private func play(_ action: Skin.Action, _ poses: [CornerPicture], _ still: CornerPicture) async {
        let begun = ContinuousClock.now
        guard mayAct else { return }
        view.setPoses(poses, like: still)
        for step in action.steps {
            guard mayAct, !UserActivity.hasTyped(since: begun) else { break }
            view.showPose(step.pose)
            beats += 1
            guard (try? await Task.sleep(for: .seconds(step.seconds), tolerance: .milliseconds(20))) != nil else { return }
        }
        view.showPose(nil)
    }

    private func keepWorking(_ poses: [CornerPicture], _ still: CornerPicture) async {
        view.setPoses(poses, like: still)
        var due = ContinuousClock.now, next = 0
        while !Task.isCancelled {
            guard mayAct else {
                view.showPose(nil)
                guard (try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(200))) != nil else { return }
                continue
            }
            let beat = times.beat
            due = max(due, .now - beat) + beat
            guard (try? await Task.sleep(until: due - beat * 0.4, tolerance: beat * 0.1, clock: .continuous)) != nil else { return }
            // The screen is drawn for the terminal anyway, if that has something new soon.
            let isShared = await news(until: due)
            guard !Task.isCancelled else { return }
            guard mayAct else { continue }
            view.showPose(next)
            next = (next + 1) % poses.count
            beats += 1
            if isShared { sharedBeats += 1 }
        }
    }

    private var mayAct: Bool {
        mayMove && !view.isCovered && !view.isDragging && !view.isHidden && !UserActivity.isTyping && idleSeconds() < times.away && isSeen(view.window)
    }

    /// Whether the terminal has got something until then.
    private func news(until due: ContinuousClock.Instant) async -> Bool {
        await withCheckedContinuation { told in
            var isOver = false
            @MainActor func end(_ hasNews: Bool) {
                guard !isOver else { return }
                isOver = true
                told.resume(returning: hasNews)
            }
            onNews = { end(true) }
            listen()
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, (due - .now) / .seconds(1))) { MainActor.assumeIsolated { end(false) } }
        }
    }

    // MARK: Text below it

    /// Only once for each look: a program that writes all the time is not looked at each time.
    private func listen() {
        for entry in below {
            entry.output?.whenOutputComes { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.onNews?()
                        self?.textMayHaveChanged()
                    }
                }
            }
        }
    }

    private func ignore(_ entry: Below) {
        entry.output?.whenOutputComes(nil)
        entry.card?.onRead = nil
    }

    private func textMayHaveChanged() { lookSoon(after: times.look) }

    /// The only way to the text of a terminal besides the first look, and it waits as long as somebody types.
    private func lookSoon(after time: Duration) {
        guard looking == nil, view.superview != nil else { return }
        looking = Task { [weak self] in
            guard (try? await Task.sleep(for: time)) != nil else { return }
            while self?.isBusy == true {
                guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
            }
            guard let self else { return }
            looking = nil
            listen()
            look(isFirst: false)
        }
    }

    private var isBusy: Bool {
        if UserActivity.isTyping { return true }
        guard let lastLook, .now - lastLook < times.busy else { return false }
        return below.contains { $0.output?.lastReceived.map { .now - $0 < times.calm } ?? false }
    }

    private func look(isFirst: Bool) {
        (looks, lastLook) = (looks + 1, .now)
        guard !isTextBelow else {
            clearSince = nil
            return setFaint(true, isFirst: isFirst)
        }
        guard isFaint else { return }
        let since = clearSince ?? .now
        clearSince = since
        if .now - since >= times.clear { setFaint(false, isFirst: false) } else { lookSoon(after: times.clear) }
    }

    private func setFaint(_ isFaint: Bool, isFirst: Bool) {
        guard isFaint != self.isFaint else { return }
        self.isFaint = isFaint
        showOpacity(isFaded: !isFirst)
    }

    /// Clear as long as the user is at it.
    private func showOpacity(isFaded: Bool) {
        view.setOpacity(isFaint && !view.isHovered && !view.isDragging ? Self.faint : 1, isFaded: isFaded)
    }

    private var isTextBelow: Bool {
        below.contains { entry in
            guard let card = entry.card, let terminal = card.terminalView, let output = entry.output, let text = output.viewportText else { return false }
            // It can be smaller than its card, or larger: another device decides then.
            let whole = terminal.bounds, part = terminal.convert(entry.part, from: card).intersection(whole)
            guard !part.isEmpty else { return false }
            let top = terminal.isFlipped ? part.minY - whole.minY : whole.maxY - part.maxY
            return Self.isText(text, in: NSRect(x: part.minX - whole.minX, y: top, width: part.width, height: part.height), of: whole.size, columns: output.columns)
        }
    }

    /// Whether there is text in `part` of a terminal, which is measured from its top left. `text` has one line for each row.
    nonisolated static func isText(_ text: String, in part: NSRect, of size: NSSize, columns: Int) -> Bool {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard columns > 0, size.width > 0, size.height > 0 else { return false }
        func range(_ start: CGFloat, _ end: CGFloat, _ whole: CGFloat, _ count: Int) -> Range<Int> {
            let first = min(count, max(0, Int((start / whole * CGFloat(count) + 0.001).rounded(.down))))
            return first ..< max(first, min(count, Int((end / whole * CGFloat(count) - 0.001).rounded(.up))))
        }
        let seen = range(part.minX, part.maxX, size.width, columns)
        return rows[range(part.minY, part.maxY, size.height, rows.count)].contains { row in
            var column = 0
            for scalar in row.unicodeScalars {
                guard column < seen.upperBound else { return false }
                column += width(of: scalar)
                if column > seen.lowerBound, !scalar.properties.isWhitespace { return true }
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

/// A picture at the size it has on the screen.
final class CornerPicture: @unchecked Sendable {
    let file: URL
    let image: CGImage
    /// It moves by itself, and is over in a moment.
    let isFilm: Bool
    /// Of the file, before it was made as small as it is shown.
    let pixels: Int

    init(file: URL, image: CGImage, isFilm: Bool, pixels: Int) { (self.file, self.image, self.isFilm, self.pixels) = (file, image, isFilm, pixels) }
}

extension SkinDecoder {
    func picture(_ file: URL, height: Int) -> CornerPicture? {
        guard let picture = open(file), let image = picture.frame(height: height) else { return nil }
        return CornerPicture(file: file, image: image, isFilm: picture.isShort, pixels: picture.height)
    }

    /// At the scale of `still`, also if it is larger.
    func pose(_ file: URL, like still: CornerPicture) -> CornerPicture? {
        guard let picture = open(file) else { return nil }
        let part = Double(picture.height) / Double(still.pixels)
        // Of another shape it would be stretched, or be somewhere else.
        let shape = Double(picture.width) / Double(picture.height) * Double(still.image.height) / Double(still.image.width)
        // A wide one is in the middle and not on the lower edge, so a larger one would not be in the same place.
        guard (0.5 ... 1.5).contains(part), part == 1 || picture.width <= picture.height, (0.98 ... 1.02).contains(shape), let image = picture.frame(height: Int((Double(still.image.height) * part).rounded())) else { return nil }
        return CornerPicture(file: file, image: image, isFilm: false, pixels: picture.height)
    }
}

/// The few pictures that come again and again, each read once for all tabs and windows. One takes 80 KB.
@MainActor
final class CornerPictures {
    static let shared = CornerPictures()
    static let most = 16

    private struct Key: Hashable { let file: URL, height: Int, still: URL? }
    /// The last one that was used is at the end.
    private var kept: [(key: Key, picture: CornerPicture)] = []
    private var reading: [Key: Task<CornerPicture?, Never>] = [:]
    /// How many have been decoded.
    private(set) var decodes = 0

    func first(of files: [URL], height: Int) async -> CornerPicture? {
        for file in files where !Task.isCancelled {
            let key = Key(file: file, height: height, still: nil)
            if let picture = await picture(key, { await SkinDecoder.corner.picture(file, height: height) }) { return picture }
        }
        return nil
    }

    /// Without those that cannot be read.
    func poses(_ files: [URL], like still: CornerPicture) async -> [CornerPicture] {
        var found: [CornerPicture] = []
        for file in files where !Task.isCancelled {
            let key = Key(file: file, height: still.image.height, still: still.file)
            if let pose = await picture(key, { await SkinDecoder.corner.pose(file, like: still) }) { found.append(pose) }
        }
        return found
    }

    private func picture(_ key: Key, _ read: @escaping @Sendable () async -> CornerPicture?) async -> CornerPicture? {
        if let index = kept.firstIndex(where: { $0.key == key }) {
            kept.append(kept.remove(at: index))
            return kept.last?.picture
        }
        if let task = reading[key] { return await picture(key, from: task, read) }
        decodes += 1
        let task = Task(priority: .userInitiated) { await read() }
        reading[key] = task
        let picture = await picture(key, from: task, read)
        // Forgotten in the meantime: the file can be another one by now.
        guard reading[key] == task else { return picture }
        reading[key] = nil
        if let picture { kept.append((key, picture)) }
        if kept.count > Self.most { kept.removeFirst() }
        return picture
    }

    /// Again if it was forgotten, and somebody still waits for it.
    private func picture(_ key: Key, from task: Task<CornerPicture?, Never>, _ read: @escaping @Sendable () async -> CornerPicture?) async -> CornerPicture? {
        let picture = await task.value
        return picture == nil && task.isCancelled && !Task.isCancelled ? await self.picture(key, read) : picture
    }

    /// The files can have changed, or nobody needs them any more.
    func forget() {
        reading.values.forEach { $0.cancel() }
        (kept, reading) = ([], [:])
    }
}

/// Only what is drawn takes the mouse, and nothing ever takes the keyboard.
@MainActor
final class CornerView: NSView {
    private let figure = CALayer()
    private var film: (frames: Task<Void, Never>, end: Task<Void, Never>, still: CGImage)?
    /// All poses of one action, ready, so that nothing has to be sent to the screen again when they take turns.
    private var poses: [CALayer] = []
    private(set) var pose: Int?
    private(set) var isCovered = false
    /// Without it all that changes changes at once.
    var isAnimated = true { didSet { if !isAnimated, oldValue { stop() } } }

    /// All that moves, at once.
    private func stop() {
        [layer, figure].forEach { $0?.removeAllAnimations() }
        endFilm()
    }

    /// Where it may be, in the coordinates of its superview.
    var area: () -> NSRect? = { nil }
    /// The user has put it somewhere. Nil: back to where it usually is.
    var onDrop: (NSRect?) -> Void = { _ in }
    /// The mouse came or went.
    var onAttention: () -> Void = {}
    private(set) var isHovered = false { didSet { if isHovered != oldValue { onAttention() } } }
    private(set) var isDragging = false { didSet { if isDragging != oldValue { onAttention() } } }
    /// Where in it the mouse went down, and where that was.
    private var grip: (inside: NSPoint, start: NSPoint)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        figure.anchorPoint = CGPoint(x: 0.5, y: 0)
        figure.contentsGravity = .resizeAspect
        layer?.addSublayer(figure)
        setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        quiet {
            figure.bounds = bounds
            figure.position = CGPoint(x: bounds.midX, y: 0)
            poses.forEach { $0.position = figure.position }
        }
    }

    // MARK: The mouse

    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    /// The terminal below gets all but the left button, and that too where nothing is drawn.
    override func hitTest(_ point: NSPoint) -> NSView? {
        switch NSApp.currentEvent?.type {
        case .scrollWheel, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .magnify, .swipe: return nil
        default: return isDrawn(at: convert(point, from: superview)) ? self : nil
        }
    }

    /// For a moment it is seen somewhere else, or in another shape, than where it will be. The terminal gets the mouse until then.
    private var isMoving: Bool { layer?.animation(forKey: Self.glideKey) != nil || figure.animation(forKey: Self.hopKey) != nil }
    private static let glideKey = "nekox.corner.glide", hopKey = "nekox.corner.hop"

    func isDrawn(at point: NSPoint) -> Bool {
        guard !isHidden, !isCovered, !isMoving, bounds.contains(point), let image else { return false }
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        guard let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ), let alpha = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        alpha.pointee = 0
        // The point that is asked for comes to lie in the middle of the only pixel.
        context.draw(image, in: NSRect(x: bounds.midX - size.width / 2 - point.x + 0.5, y: bounds.midY - size.height / 2 - point.y + 0.5, width: size.width, height: size.height))
        return alpha.pointee > 30
    }

    override func mouseEntered(with _: NSEvent) { isHovered = true }
    override func mouseExited(with _: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2, let superview else {
            grip = nil
            return onDrop(nil)
        }
        let point = superview.convert(event.locationInWindow, from: nil)
        grip = (NSPoint(x: point.x - frame.minX, y: point.y - frame.minY), point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grip, let superview, let area = area() else { return }
        let point = superview.convert(event.locationInWindow, from: nil)
        // A hand that clicks is not quite still.
        guard isDragging || hypot(point.x - grip.start.x, point.y - grip.start.y) >= 3 else { return }
        isDragging = true
        setFrameOrigin(NSPoint(
            x: min(max(point.x - grip.inside.x, area.minX), max(area.minX, area.maxX - frame.width)),
            y: min(max(point.y - grip.inside.y, area.minY), max(area.minY, area.maxY - frame.height))
        ))
    }

    override func mouseUp(with _: NSEvent) {
        grip = nil
        guard isDragging else { return }
        isDragging = false
        onDrop(frame)
    }

    /// The last bit to the edge.
    func glide(from old: NSRect) {
        guard old.origin != frame.origin else { return }
        let glide = CABasicAnimation(keyPath: "position")
        (glide.fromValue, glide.toValue) = (NSPoint(x: old.minX - frame.minX, y: old.minY - frame.minY), NSPoint.zero)
        (glide.isAdditive, glide.duration, glide.timingFunction) = (true, 0.16, CAMediaTimingFunction(name: .easeOut))
        layer?.add(glide, forKey: Self.glideKey)
    }

    // MARK: The picture

    var image: CGImage? { figure.contents.map { $0 as! CGImage } }

    func setPoses(_ pictures: [CornerPicture], like still: CornerPicture? = nil) {
        showPose(nil)
        quiet {
            poses.forEach { $0.removeFromSuperlayer() }
            poses = pictures.map { picture in
                let pose = CALayer(), part = CGFloat(picture.pixels) / CGFloat(still?.pixels ?? picture.pixels)
                pose.anchorPoint = CGPoint(x: 0.5, y: 0)
                pose.bounds = CGRect(x: 0, y: 0, width: bounds.width * part, height: bounds.height * part)
                pose.position = CGPoint(x: bounds.midX, y: 0)
                (pose.contentsGravity, pose.contents, pose.opacity, pose.isHidden) = (.resizeAspect, picture.image, figure.opacity, true)
                layer?.addSublayer(pose)
                return pose
            }
        }
    }

    /// At once. Nil: the still picture.
    func showPose(_ next: Int?) {
        let next = next.flatMap { poses.indices.contains($0) ? $0 : nil }
        guard next != pose else { return }
        quiet {
            figure.isHidden = next != nil
            for (index, layer) in poses.enumerated() where layer.isHidden != (index != next) { layer.isHidden = index != next }
        }
        pose = next
    }

    /// As long as nothing else is there.
    private(set) var opacity: Float = 1
    /// How much of it the user sees.
    var seen: Float { figure.opacity }

    func set(_ image: CGImage?) {
        endFilm()
        quiet { figure.contents = image }
        setPoses([])
    }

    func clear() {
        set(nil)
        (grip, isCovered) = (nil, false)
        (isDragging, isHovered) = (false, false)
        figure.removeAllAnimations()
        layer?.removeAllAnimations()
        opacity = 1
        quiet { figure.opacity = 1 }
    }

    /// Something else is there.
    func setCovered(_ isCovered: Bool) {
        guard isCovered != self.isCovered else { return }
        self.isCovered = isCovered
        if isCovered { showPose(nil) }
        fade()
    }

    func setOpacity(_ opacity: Float, isFaded: Bool) {
        guard opacity != self.opacity else { return }
        self.opacity = opacity
        guard isFaded else { return setOpacityOfAll(isCovered ? 0 : opacity) }
        fade()
    }

    private func setOpacityOfAll(_ opacity: Float) { quiet { ([figure] + poses).forEach { $0.opacity = opacity } } }

    private func fade() {
        let opacity = isCovered ? 0 : opacity
        guard opacity != figure.opacity else { return }
        guard isAnimated else { return setOpacityOfAll(opacity) }
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (figure.presentation()?.opacity ?? figure.opacity, opacity, 0.2)
        fade.preferredFrameRateRange = Self.calm
        setOpacityOfAll(opacity)
        figure.add(fade, forKey: "nekox.corner.fade")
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
        figure.add(hop, forKey: Self.hopKey)
    }

    /// Once, one frame after the other. No more of them are in memory than the one that is shown.
    func play(_ file: URL, height: Int, then still: CGImage) {
        endFilm()
        let last = Still(image: still), end = ContinuousClock.now + Self.longest
        let frames = Task.detached(priority: .userInitiated) { [weak self] in
            // The file can be another one than when it was looked at.
            guard let picture = SkinPicture(file), picture.isShort else { return }
            var next = ContinuousClock.now
            for (index, delay) in picture.delays.enumerated() {
                let frame = picture.frame(index, height: height).map(Still.init)
                guard !Task.isCancelled, .now < end, await self?.take(frame) != nil else { break }
                next += .seconds(delay)
                guard next < end else { break }
                guard (try? await Task.sleep(until: next, tolerance: .milliseconds(5), clock: .continuous)) != nil else { return }
            }
            await self?.take(last)
        }
        // Also if a frame is late.
        film = (frames, Task { [weak self] in
            guard (try? await Task.sleep(until: end, clock: .continuous)) != nil else { return }
            self?.endFilm()
        }, still)
    }

    private static let longest = Duration.milliseconds(1500)

    /// What was there before it is there again.
    private func endFilm() {
        guard let film else { return }
        self.film = nil
        film.frames.cancel()
        film.end.cancel()
        quiet { figure.contents = film.still }
    }

    private struct Still: @unchecked Sendable { let image: CGImage }

    private func take(_ frame: Still?) {
        guard film?.frames.isCancelled == false, let frame else { return }
        quiet { figure.contents = frame.image }
    }

    private func quiet(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
