import AppKit
import SwiftUI

/// The pictures of a window that is open, as large as they are shown there. They go with it.
@MainActor
@Observable
final class SkinPictures {
    struct Shown: Equatable {
        let picture: Skin.Picture
        let image: CGImage
        static func == (a: Shown, b: Shown) -> Bool { a.image === b.image }
    }

    /// The one before stays until the next one is there.
    private(set) var shown: Shown?
    private(set) var hasFailed = false
    @ObservationIgnored private var known: [URL: Shown] = [:]
    @ObservationIgnored private var height = 0

    func show(_ pictures: [Skin.Picture], height: Int) async {
        if height != self.height { known = [:] }
        self.height = height
        if let first = pictures.first, let ready = known[first.file] {
            (shown, hasFailed) = (ready, false)
            return
        }
        let read = await SkinPicture.first(of: pictures, height: height)
        // The user is at another one by now.
        guard !Task.isCancelled else { return }
        let new = read.map { Shown(picture: $0.picture, image: $0.image) }
        if let new, let first = pictures.first { known[first.file] = new }
        (shown, hasFailed) = (new, new == nil)
    }
}

/// A character with the cat. It fades out at the bottom, so that it stands in what is there and not on top of it.
struct SkinFigure: View {
    let pictures: [Skin.Picture]
    let height: CGFloat
    /// The part at the bottom that fades.
    var fade: CGFloat = 0.2
    let store: SkinPictures

    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Wanted: Equatable {
        let pictures: [Skin.Picture]
        let height: Int
    }

    var body: some View {
        let wanted = Wanted(pictures: pictures, height: Int((height * scale).rounded()))
        ZStack(alignment: .bottom) {
            if let shown = store.shown {
                Image(decorative: shown.image, scale: scale)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: height)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 1 - fade), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                    .id(shown.picture.file)
                    .transition(.opacity)
            }
        }
        .frame(height: height, alignment: .bottom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.shown)
        .task(id: wanted) { await store.show(wanted.pictures, height: wanted.height) }
        .accessibilityHidden(true)
    }
}

/// Light in the colour of the character.
struct SkinGlow: View {
    let color: ThemeColorHex?
    let palette: NekoxThemePalette
    var strength = 1.0

    var body: some View {
        if let color {
            EllipticalGradient(
                colors: [color.swiftUIColor.opacity((palette.isDark ? 0.30 : 0.20) * strength), color.swiftUIColor.opacity(0)],
                center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
            )
            .animation(.easeOut(duration: 0.16), value: color)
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
    let skin: Skin
    let pictures: [Skin.Picture]

    /// Nil for a shell, which has nothing to wait for.
    init?(command: String, name: String, skin: Skin?) {
        guard let skin, ModelFamily.isAgent(command: command) else { return nil }
        let pictures = skin.pictures(for: ModelFamily(command: command))
        guard !pictures.isEmpty else { return nil }
        (self.name, self.skin, self.pictures) = (name, skin, pictures)
    }
}

/// Lies over a terminal that is still empty. The terminal does not wait for it: it gets what the agent writes first, and then this goes.
@MainActor
final class AgentStartView: NSView {
    /// Of an agent that never writes anything.
    static let limit = Duration.seconds(20)

    private let store = SkinPictures()
    private var timeout: Task<Void, Never>?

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

    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// At once: it may not lie over text.
    func end() {
        timeout?.cancel()
        removeFromSuperview()
    }
}

struct AgentStartPicture: View {
    let start: AgentStart
    let palette: NekoxThemePalette
    let store: SkinPictures

    var body: some View {
        GeometryReader { place in
            let height = min(place.size.height * 0.86, place.size.width * 0.9, 620).rounded()
            if height > 160 {
                ZStack(alignment: .bottomTrailing) {
                    SkinGlow(color: store.shown?.picture.color, palette: palette, strength: 0.7)
                        .frame(width: height * 1.5, height: height * 1.2)
                        .offset(x: height * 0.28, y: height * 0.2)
                    HStack(alignment: .bottom, spacing: 20) {
                        VStack(alignment: .trailing, spacing: 6) {
                            Text(L10n.s("正在启动 \(start.name)", "Starting \(start.name)"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textPrimary.swiftUIColor)
                                .lineLimit(1)
                            SkinAuthor(name: start.skin.author, palette: palette)
                        }
                        .padding(.bottom, 26)
                        SkinFigure(pictures: start.pictures, height: height, fade: 0.14, store: store)
                            .padding(.trailing, 24)
                    }
                    .opacity(store.shown == nil ? 0 : 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
    }
}
