import AppKit
import QuartzCore

/// One movement of the cat, with its pictures ready to be shown. `source/pack.py` beside the drawings writes the files.
final class CatFilm: @unchecked Sendable {
    struct Frame {
        let image: CGImage
        /// In pixels of a 2x screen, from the middle of the ground on which the cat lies. Up is more.
        let place: CGRect
        /// Seconds, or for the breath a part of it.
        let start: Double
    }

    let lasts: Double
    let tracks: [String: [Frame]]

    init(lasts: Double, tracks: [String: [Frame]]) { (self.lasts, self.tracks) = (lasts, tracks) }

    private struct Index: Decodable {
        struct Entry: Decodable { let x, y, w, h, t: Double, at, size: Int }
        let lasts: Double
        let tracks: [String: [Entry]]
    }

    /// `limit`: no more than so many pictures of each track.
    static func load(_ name: String, limit: Int = .max) -> CatFilm? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "cat", subdirectory: "Sleep"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 8, data.prefix(4) == Data("CAT1".utf8)
        else { return nil }
        let length = data[4 ..< 8].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard length <= data.count - 8, let index = try? JSONDecoder().decode(Index.self, from: data[8 ..< 8 + length]) else { return nil }
        let pictures = data[(8 + length)...]
        let entries = index.tracks.flatMap { track in track.value.prefix(limit).map { (track.key, $0) } }
        let images = Images(count: entries.count)
        DispatchQueue.concurrentPerform(iterations: entries.count) { i in
            let entry = entries[i].1, start = pictures.startIndex + entry.at
            guard entry.at >= 0, entry.size > 0, start + entry.size <= pictures.endIndex else { return }
            images[i] = decoded(pictures[start ..< start + entry.size])
        }
        var tracks: [String: [Frame]] = [:]
        for (i, (track, entry)) in entries.enumerated() {
            guard let image = images[i] else { return nil }
            tracks[track, default: []].append(Frame(image: image, place: CGRect(x: entry.x, y: entry.y, width: entry.w, height: entry.h), start: entry.t))
        }
        return CatFilm(lasts: index.lasts, tracks: tracks)
    }

    private final class Images: @unchecked Sendable {
        private let lock = NSLock()
        private var images: [CGImage?]
        init(count: Int) { images = Array(repeating: nil, count: count) }
        subscript(i: Int) -> CGImage? {
            get { lock.withLock { images[i] } }
            set { lock.withLock { images[i] = newValue } }
        }
    }

    /// Unpacked here, and not when it is first drawn, which would be on the main thread.
    private static func decoded(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return drawn(width: image.width, height: image.height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    static func drawn(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        draw(context)
        return context.makeImage()
    }
}

extension CatFilm.Frame {
    /// Without what another layer shows there. A narrow edge stays, so that no gap can be seen between the two.
    func without(_ part: CGRect) -> CatFilm.Frame {
        let hole = part.insetBy(dx: 2, dy: 2).offsetBy(dx: -place.minX, dy: -place.minY)
        let rest = CatFilm.drawn(width: image.width, height: image.height) {
            $0.draw(image, in: CGRect(origin: .zero, size: place.size))
            $0.clear(hole)
        }
        return .init(image: rest ?? image, place: place, start: start)
    }
}

/// The cat as layers. The system plays its movements; Nekox only begins one now and then.
@MainActor
final class SleepCat {
    enum Act: Equatable {
        case nothing
        /// One picture and nothing else.
        case lies, stands, cannot
        case sleeps
        /// `isUp`: it has got up already when nobody looked.
        case wakes(isUp: Bool)

        var moves: Bool {
            switch self {
            case .sleeps, .wakes: true
            default: false
            }
        }
    }

    enum Gesture: String, CaseIterable { case ear, tail, paw }
    static let wakings = ["wake-1", "wake-2"]
    /// For the breath, which goes on and on. Without it the system draws the whole screen as often as it can, although few pictures are new:
    /// that was about 5 % of a core, and with it nothing that could be measured.
    static let calm = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
    /// For what is over in a moment: a small movement, and the cat that waits until its agent is up.
    static let quick = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

    let layer = CALayer()
    /// Breathes while the cat stands.
    private let trunk = CALayer(), body = CALayer(), patch = CALayer(), eyes = CALayer()
    private(set) var act = Act.nothing
    private(set) var isDark = true
    private var life: Task<Void, Never>?
    private var breath: CatFilm?
    private var isGestureNext = false
    private(set) var lastGesture: Gesture?
    /// For tests.
    var pause: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0), tolerance: .milliseconds(100)) }

    init() {
        layer.addSublayer(trunk)
        for one in [body, patch, eyes] {
            one.anchorPoint = .zero
            trunk.addSublayer(one)
        }
    }

    /// How many bytes of pictures its layers hold, apart from a movement that is being played.
    var bytes: Int { [body, patch, eyes].reduce(0) { $0 + ($1.contents.map { ($0 as! CGImage).bytesPerRow * ($0 as! CGImage).height } ?? 0) } }
    var isMoving: Bool { life != nil }
    var isAnimated: Bool { [trunk, body, patch, eyes].contains { $0.animationKeys()?.isEmpty == false } }
    func isAnimated(as key: String) -> Bool { [trunk, body, patch, eyes].contains { $0.animation(forKey: key) != nil } }

    func play(_ next: Act, isDark: Bool) {
        guard next != act || isDark != self.isDark else { return }
        let before = act, sameTone = isDark == self.isDark
        (act, self.isDark) = (next, isDark)
        life?.cancel()
        (life, breath, isGestureNext) = (nil, nil, false)
        // It gets up from where it lies, and that stays until the first picture of it is there.
        if case .wakes(isUp: false) = next, before == .sleeps || before == .lies, sameTone {
            return live { await $0.getUp() }
        }
        quiet {
            stop(body, patch, eyes, trunk)
            for one in [patch, eyes] { one.contents = nil }
            switch next {
            case .nothing: body.contents = nil
            case .lies, .sleeps, .wakes(isUp: false): show(film("sleep", limit: 1), in: body)
            case .stands, .wakes(isUp: true):
                let still = film("loop", limit: 1)
                show(still, in: body, also: still?.tracks["tail"]?.first)
            case .cannot: showCannot()
            }
        }
        switch next {
        case .sleeps: live { await $0.sleepOn() }
        case let .wakes(isUp): live { await isUp ? $0.standOn() : $0.getUp() }
        default: break
        }
    }

    /// It begins nothing more, and what it does goes on.
    func finish() {
        life?.cancel()
        life = nil
    }

    /// `next` begins something and says after how many seconds it wants to be asked again.
    private func live(_ next: @escaping @MainActor (SleepCat) async -> Double?) {
        let pause = pause
        life = Task { @MainActor [weak self] in
            // Nothing holds the cat while it only waits.
            while let seconds = await Self.ask(self, next) {
                guard (try? await pause(seconds)) != nil else { return }
            }
        }
    }

    private static func ask(_ cat: SleepCat?, _ next: @MainActor (SleepCat) async -> Double?) async -> Double? {
        guard let cat, !Task.isCancelled else { return nil }
        return await next(cat)
    }

    // MARK: - Asleep

    /// A few breaths, then a small movement, and so on.
    private func sleepOn() async -> Double? {
        guard isGestureNext else {
            if breath == nil {
                let film = await loaded("sleep")
                guard !Task.isCancelled else { return nil }
                breath = film
            }
            guard let breath else { return nil }
            let count = Int.random(in: 1 ... 3), length = Double.random(in: 3.8 ... 4.4)
            breathe(breath, seconds: length, count: count)
            isGestureNext = true
            return length * Double(count)
        }
        let gesture = Gesture.allCases.filter { $0 != lastGesture }.randomElement() ?? .ear
        guard let film = await loaded(gesture.rawValue), !Task.isCancelled, let still = breath?.tracks["cat"]?.first else { return nil }
        (lastGesture, isGestureNext) = (gesture, false)
        make(film, over: still)
        return film.lasts + 0.2
    }

    private func breathe(_ film: CatFilm, seconds: Double, count: Int) {
        guard let up = film.tracks["cat"], up.count > 1 else { return }
        // In, and out the same way. So few pictures are enough, because the back moves by less than two points.
        let frames = up + up.dropLast().reversed()
        let starts = up.map(\.start) + up.dropFirst().reversed().map { 1 - $0.start }
        let breath = flip(frames, starts: starts.map { $0 * seconds }, lasts: seconds, rate: Self.calm)
        breath.repeatCount = Float(count)
        body.add(breath, forKey: "nekox.cat.breath")
    }

    /// A small movement of one part, between two breaths.
    private func make(_ film: CatFilm, over still: CatFilm.Frame) {
        guard let frames = film.tracks["patch"], let first = frames.first else { return }
        quiet {
            let rest = flip([still.without(first.place)], starts: [0], lasts: film.lasts, rate: Self.quick)
            body.add(rest, forKey: "nekox.cat.rest")
            set(first, in: patch)
            patch.contents = nil
            patch.add(flip(frames, starts: frames.map(\.start), lasts: film.lasts, rate: Self.quick), forKey: "nekox.cat.gesture")
        }
    }

    // MARK: - Awake

    private func getUp() async -> Double? {
        guard let film = await loaded(Self.wakings.randomElement() ?? "wake-1"), let loop = await loaded("loop"), !Task.isCancelled,
              let frames = film.tracks["cat"] else { return nil }
        quiet {
            stop(body, patch, eyes, trunk)
            let now = CACurrentMediaTime(), rise = flip(frames, starts: frames.map(\.start), lasts: film.lasts)
            stand(loop, from: now, at: now + film.lasts)
            rise.beginTime = body.convertTime(now, from: nil)
            rise.fillMode = .backwards
            body.add(rise, forKey: "nekox.cat.up")
        }
        return nil
    }

    private func standOn() async -> Double? {
        guard let loop = await loaded("loop"), !Task.isCancelled else { return nil }
        let now = CACurrentMediaTime()
        quiet { stand(loop, from: now, at: now) }
        return nil
    }

    /// Stands and waits, as long as it takes.
    private func stand(_ loop: CatFilm, from now: Double, at begins: Double) {
        guard let still = loop.tracks["cat"]?.first, let tail = loop.tracks["tail"], let lids = loop.tracks["eyes"], let first = tail.first else { return }
        set(still.without(first.place), in: body)
        set(first, in: patch)
        if let lid = lids.first { set(lid, in: eyes) }
        eyes.contents = nil
        let sway = flip(tail, starts: tail.map(\.start), lasts: loop.lasts, rate: Self.quick)
        // The eyes are open in the picture below, up to the first of these and after the last.
        let blink = flip(lids, starts: lids.map(\.start), lasts: loop.lasts, rate: Self.quick, waits: true)
        let steps: [Double] = (0 ..< 12).map { step in
            let turn: Double = 2 * Double.pi * Double(step) / 12
            return 1.005 - 0.005 * cos(turn)
        }
        let breath = CAKeyframeAnimation(keyPath: "transform.scale.y")
        breath.values = steps
        breath.keyTimes = (0 ... 12).map { NSNumber(value: Double($0) / 12) }
        breath.calculationMode = .discrete
        breath.duration = loop.lasts
        breath.preferredFrameRateRange = Self.quick
        for (one, animation) in [(patch, sway), (eyes, blink), (trunk, breath)] as [(CALayer, CAAnimation)] {
            animation.repeatCount = .infinity
            animation.beginTime = one.convertTime(begins, from: nil)
            one.add(animation, forKey: "nekox.cat.loop")
        }
        // Until then it is in the pictures of the cat that gets up.
        guard begins > now else { return }
        let away = CABasicAnimation(keyPath: "opacity")
        (away.fromValue, away.toValue, away.duration, away.fillMode) = (0, 0, begins - now, .backwards)
        away.beginTime = patch.convertTime(now, from: nil)
        patch.add(away, forKey: "nekox.cat.away")
    }

    // MARK: - Pictures

    private func film(_ name: String, limit: Int = .max) -> CatFilm? { CatFilm.load("\(name)-\(isDark ? "dark" : "light")", limit: limit) }

    private func loaded(_ name: String) async -> CatFilm? {
        let name = "\(name)-\(isDark ? "dark" : "light")"
        return await Task.detached(priority: .userInitiated) { CatFilm.load(name) }.value
    }

    private func show(_ film: CatFilm?, in layer: CALayer, also part: CatFilm.Frame? = nil) {
        guard let still = film?.tracks["cat"]?.first else { return layer.contents = nil }
        set(part.map { still.without($0.place) } ?? still, in: layer)
        if let part { set(part, in: patch) }
    }

    private func showCannot() {
        guard let picture = SleepCover.picture("cannot-\(isDark ? "dark" : "light")") else { return body.contents = nil }
        let width = 468.0, height = width * Double(picture.height) / Double(picture.width)
        set(.init(image: picture, place: CGRect(x: -width / 2, y: 0, width: width, height: height), start: 0), in: body)
    }

    private func set(_ frame: CatFilm.Frame, in layer: CALayer) {
        layer.contents = frame.image
        layer.bounds = CGRect(origin: .zero, size: frame.place.size)
        layer.position = frame.place.origin
    }

    /// One picture after the other, without anything in between: so the screen is drawn only when there is a new one.
    private func flip(_ frames: [CatFilm.Frame], starts: [Double], lasts: Double, rate: CAFrameRateRange = .default, waits: Bool = false) -> CAAnimationGroup {
        var frames = frames, times = starts.map { NSNumber(value: min(1, max(0, $0 / lasts))) }
        // Before the first there is nothing.
        if waits, let nothing = CatFilm.drawn(width: 1, height: 1, { _ in }) {
            frames.insert(.init(image: nothing, place: frames[0].place, start: 0), at: 0)
            times.insert(0, at: 0)
        } else { times[0] = 0 }
        func keys(_ path: String, _ all: [Any], _ times: [NSNumber]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: path)
            (animation.values, animation.keyTimes, animation.calculationMode) = (all, times + [1], .discrete)
            return animation
        }
        var parts = [keys("contents", frames.map(\.image), times)]
        // Each picture is no larger than it has to be.
        if frames.contains(where: { $0.place != frames[0].place }) {
            parts.append(keys("bounds", frames.map { NSValue(rect: CGRect(origin: .zero, size: $0.place.size)) }, times))
            parts.append(keys("position", frames.map { NSValue(point: $0.place.origin) }, times))
        }
        let group = CAAnimationGroup()
        for part in parts { (part.duration, part.preferredFrameRateRange) = (lasts, rate) }
        (group.animations, group.duration, group.preferredFrameRateRange) = (parts, lasts, rate)
        return group
    }

    private func stop(_ layers: CALayer...) { for one in layers { one.removeAllAnimations() } }

    private func quiet(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
