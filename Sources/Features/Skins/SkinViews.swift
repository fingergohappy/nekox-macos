import AppKit
import SwiftUI

/// The picture that a window shows, as large as it is there. No other one is kept, and it goes with the window.
@MainActor
@Observable
final class SkinPictures {
    struct Shown: Equatable {
        let picture: Skin.Picture
        let image: CGImage
        let color: ThemeColorHex?
        static func == (a: Shown, b: Shown) -> Bool { a.image === b.image }
    }

    /// For a moment in place of the picture. `part` is how large it is, where the picture is 1.
    struct Pose {
        let image: CGImage
        let part: CGFloat
    }

    var pose: Pose?
    /// How many poses were shown.
    private(set) var beats = 0
    /// Once for each window.
    private var hasMoved = false
    static let pause = Duration.milliseconds(500)

    /// The one before stays until the next one is there.
    private(set) var shown: Shown?
    private(set) var hasFailed = false

    func show(_ pictures: [Skin.Picture], height: Int, mayMove: Bool = false) async {
        let read = await SkinPicture.first(of: pictures, height: height)
        // The user is at another one by now.
        guard !Task.isCancelled else { return }
        (shown, hasFailed, pose) = (read.map { Shown(picture: $0.picture, image: $0.image, color: $0.color) }, read == nil, nil)
        if mayMove, !hasMoved, let read { await move(read) }
    }

    /// Nobody waits for it: with the first key it is over.
    private func move(_ still: SkinPicture.Still) async {
        let begun = ContinuousClock.now
        guard let action = still.picture.actions.randomElement() else { return }
        // There may be no terminal yet that has asked for the keys.
        UserActivity.watch()
        let id = UUID()
        UserActivity.onKey[id] = { [weak self] in self?.pose = nil }
        defer { UserActivity.onKey[id] = nil }
        let like = CornerPicture(file: still.picture.file, image: still.image, isFilm: false, pixels: still.pixels)
        var poses: [Pose] = []
        for file in action.poses {
            guard let pose = await SkinDecoder.windows.pose(file, like: like) else { return }
            poses.append(Pose(image: pose.image, part: CGFloat(pose.pixels) / CGFloat(still.pixels)))
        }
        guard (try? await Task.sleep(until: begun + Self.pause, clock: .continuous)) != nil else { return }
        hasMoved = true
        defer { pose = nil }
        for step in action.steps {
            guard !UserActivity.hasTyped(since: begun) else { return }
            pose = poses[step.pose]
            beats += 1
            guard (try? await Task.sleep(for: .seconds(step.seconds), tolerance: .milliseconds(20))) != nil else { return }
        }
    }
}

/// A character with the cat, on the lower edge of a square.
struct SkinFigure: View {
    let pictures: [Skin.Picture]
    let size: CGFloat
    let store: SkinPictures
    var moves = false

    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Wanted: Equatable {
        let pictures: [Skin.Picture]
        let height: Int
        /// The launcher can open again while it is open. That one has its own.
        let store: ObjectIdentifier
    }

    var body: some View {
        let wanted = Wanted(pictures: pictures, height: Int((size * scale).rounded()), store: ObjectIdentifier(store))
        ZStack(alignment: .bottom) {
            if let shown = store.shown {
                Image(decorative: shown.image, scale: scale)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size, alignment: .bottom)
                    .opacity(store.pose == nil ? 1 : 0)
                    .id(shown.picture.file)
                    .transition(.opacity)
            }
            if let pose = store.pose {
                Image(decorative: pose.image, scale: scale)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size * pose.part, height: size * pose.part, alignment: .bottom)
                    .frame(width: size, height: size, alignment: .bottom)
            }
        }
        .frame(width: size, height: size, alignment: .bottom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.shown)
        .task(id: wanted) { await store.show(wanted.pictures, height: wanted.height, mayMove: moves && !reduceMotion) }
        .accessibilityHidden(true)
    }
}

/// Light in the colour of the character.
struct SkinGlow: View {
    let color: ThemeColorHex?
    let palette: NekoxThemePalette
    var strength = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let color {
            EllipticalGradient(
                colors: [color.swiftUIColor.opacity((palette.isDark ? 0.30 : 0.20) * strength), color.swiftUIColor.opacity(0)],
                center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: color)
            .allowsHitTesting(false)
        }
    }
}

/// Who has drawn it, small in a corner.
struct SkinAuthor: View {
    let name: String
    let palette: NekoxThemePalette

    var body: some View {
        if !name.isEmpty {
            Text(name)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.bgSidebar.swiftUIColor.opacity(0.78), in: Capsule())
        }
    }
}

// MARK: - While an agent starts

/// What a new pane shows until its agent writes something. Decided when it starts: what is learned later does not change it.
@MainActor
struct AgentStart {
    let name: String
    let pictures: [Skin.Picture]

    /// Nil for a shell, which has nothing to wait for.
    init?(command: String, name: String, skin: Skin?) {
        guard let skin, ModelFamily.isAgent(command: command) else { return nil }
        let pictures = skin.pictures(for: ModelFamily(command: command))
        guard !pictures.isEmpty else { return nil }
        (self.name, self.pictures) = (name, pictures)
    }
}

/// Lies over a terminal that is still empty. The terminal does not wait for it: it gets what the agent writes first, and then this goes.
@MainActor
final class AgentStartView: NSView {
    /// Of an agent that never writes anything.
    static let limit = Duration.seconds(20)

    private let store = SkinPictures()
    private var timeout: Task<Void, Never>?
    var onEnd: (() -> Void)?
    /// Looks at all that it gets, until there is text.
    private weak var output: TerminalOutput?

    init(_ start: AgentStart, palette: NekoxThemePalette) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 45
        layer?.masksToBounds = true
        let host = NSHostingView(rootView: AgentStartPicture(start: start, palette: palette, store: store))
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.limit)
            if !Task.isCancelled { self?.end() }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { output?.whenTextComes(nil) }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// Ends with the first text there, also if that has come already.
    func wait(for output: TerminalOutput) {
        self.output?.whenTextComes(nil)
        self.output = output
        output.whenTextComes { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.end() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.end() }
            }
        }
        // Most are new and have had none. To look takes the terminal a moment, so whoever types gets no picture instead.
        guard output.hasHadText else { return }
        if UserActivity.isTyping || output.viewportText?.contains(where: { !$0.isWhitespace }) == true { end() }
    }

    /// At once: it may not lie over text.
    func end() {
        timeout?.cancel()
        output?.whenTextComes(nil)
        output = nil
        guard superview != nil else { return }
        removeFromSuperview()
        onEnd?()
    }
}

struct AgentStartPicture: View {
    let start: AgentStart
    let palette: NekoxThemePalette
    let store: SkinPictures

    var body: some View {
        GeometryReader { place in
            let size = min(place.size.height * 0.42, place.size.width * 0.5, 240).rounded()
            if size >= 90 {
                VStack(spacing: 14) {
                    SkinFigure(pictures: start.pictures, size: size, store: store)
                        .background {
                            SkinGlow(color: store.shown?.color, palette: palette, strength: 0.7)
                                .frame(width: size * 2.2, height: size * 1.7)
                        }
                    Text(L10n.s("正在启动 \(start.name)", "Starting \(start.name)"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottomTrailing) { SkinAuthor(name: store.shown?.picture.author ?? "", palette: palette).padding(10) }
                .opacity(store.shown == nil ? 0 : 1)
            }
        }
    }
}
