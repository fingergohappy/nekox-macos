import AppKit
import SwiftUI

/// Moves the pictures with the fingers, and to the next one when they let go.
@MainActor
@Observable
final class PictureSwipe {
    static let duration = 0.28

    private(set) var offset: CGFloat = 0
    /// The fingers are gone, and the pictures slide to where they belong.
    private(set) var isSettling = false
    /// From one picture to the next.
    var step: CGFloat = 1
    /// Where the pictures are in the panel.
    @ObservationIgnored var area = CGRect.zero
    /// The picture in full size, which can be larger than its room.
    @ObservationIgnored weak var view: ImageZoomView?
    /// What moves no picture, if there is no `view` for it.
    @ObservationIgnored var onPass: (NSEvent) -> Void = { _ in }
    @ObservationIgnored var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    @ObservationIgnored private let model: PaneImagesModel
    @ObservationIgnored private let scroller = PictureScroller()
    @ObservationIgnored private var distance: CGFloat = 0
    @ObservationIgnored private var settling: Task<Void, Never>?

    init(_ model: PaneImagesModel) {
        self.model = model
        scroller.canPan = { [weak self] in self?.view?.canPan($0) ?? false }
        scroller.showsWhole = { [weak self] in self?.view?.showsWhole ?? true }
        scroller.onPass = { [weak self] in self?.pass($0) }
        scroller.onWheel = { [weak self] step in
            self?.stop()
            self?.model.move(by: step)
        }
        scroller.onSwipeStart = { [weak self] in self?.stop() }
        scroller.onSwipe = { [weak self] in self?.follow($0) }
        scroller.onSwipeEnd = { [weak self] in self?.letGo(speed: $0) }
    }

    func handle(_ event: NSEvent) {
        guard model.images.count > 1 else {
            // The others can go in the middle of a swipe.
            scroller.drop()
            return pass(event)
        }
        scroller.handle(event)
    }

    /// Whether Command makes a zoom of the event.
    func zooms(with event: NSEvent) -> Bool { scroller.zooms(with: event) }

    private func pass(_ event: NSEvent) {
        if let view { view.pan(with: event) } else { onPass(event) }
    }

    private func stop() {
        settling?.cancel()
        isSettling = false
        offset = 0
    }

    private func hasPicture(_ step: Int) -> Bool {
        model.images.indices.contains(model.selectedIndex + step)
    }

    private func follow(_ distance: CGFloat) {
        self.distance = distance
        guard !reducesMotion() else { return }
        // Past the last one it goes the harder the further it is.
        let room = step * 0.5
        offset = hasPicture(distance > 0 ? -1 : 1) ? min(max(distance, -step), step) : distance * room / (room + abs(distance)) * 0.6
    }

    private func letGo(speed: CGFloat?) {
        let next = distance > 0 ? -1 : 1
        isSettling = !reducesMotion()
        if let speed, hasPicture(next) {
            let onward = distance > 0 ? speed : -speed
            let isFar = abs(distance) > step * 0.4 && onward > -200
            let isFast = abs(distance) > 20 && onward > 500
            if isFar || isFast { model.move(by: next) }
        }
        offset = 0
        guard isSettling else { return }
        settling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.duration + 0.05))
            if !Task.isCancelled { self?.isSettling = false }
        }
    }
}

/// The picture in view, with the ones before and after it beside it.
struct PicturePages<Page: View>: View {
    let model: PaneImagesModel
    let swipe: PictureSwipe
    let gap: CGFloat
    @ViewBuilder let page: (_ image: PaneImage, _ isCurrent: Bool) -> Page

    var body: some View {
        let selected = model.selectedIndex
        CurrentPageLayout {
            ForEach(model.nearImages) { image in
                let index = model.images.firstIndex(of: image) ?? selected
                let position = CGFloat(index - selected) * swipe.step + swipe.offset
                page(image, index == selected)
                    .layoutValue(key: IsCurrentPage.self, value: index == selected)
                    .allowsHitTesting(index == selected)
                    .accessibilityHidden(index != selected)
                    .offset(x: position)
                    .animation(swipe.isSettling ? .smooth(duration: PictureSwipe.duration) : nil, value: position)
                    .transition(.identity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { swipe.step = max($0 + gap, 1) }
    }
}

private struct IsCurrentPage: LayoutValueKey {
    static let defaultValue = false
}

/// As large as the picture in view. The others get the same room.
private struct CurrentPageLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        subviews.first { $0[IsCurrentPage.self] }?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for page in subviews {
            page.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// Holds the picture in full size, and smaller ones of those beside it. More would fill the memory.
@MainActor
@Observable
final class PictureLoader {
    /// 32 MB, and as sharp as a screen can show it as a whole.
    nonisolated static let previewArea = 8_000_000.0
    private nonisolated static let maxPixels = 16384

    private struct Decoded: @unchecked Sendable {
        let image: CGImage
        let size: CGSize
        let isWhole: Bool
    }

    /// One at a time, as each can take 160 MB.
    private actor Decoder {
        func decode(_ data: Data, maxArea: Double) -> Decoded? {
            guard !Task.isCancelled, let size = PaneImagesModel.size(of: data, maxPixels: PictureLoader.maxPixels),
                  let image = PaneImagesModel.decode(data, maxPixels: PictureLoader.maxPixels, maxArea: maxArea)
            else { return nil }
            return Decoded(image: image, size: size, isWhole: abs(size.width - CGFloat(image.width)) < 2)
        }
    }

    private(set) var pictures: [String: NSImage] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private var previews: [String: NSImage] = [:]
    /// Those that show all there is already.
    @ObservationIgnored private var whole: Set<String> = []
    @ObservationIgnored private var files: [String: Data] = [:]
    @ObservationIgnored private var currentID: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let decoder = Decoder()
    @ObservationIgnored private let model: PaneImagesModel

    init(_ model: PaneImagesModel) {
        self.model = model
    }

    /// The first one is in view.
    func load(_ images: [PaneImage]) {
        task?.cancel()
        let ids = Set(images.map(\.id))
        files = files.filter { ids.contains($0.key) }
        previews = previews.filter { ids.contains($0.key) }
        failed = []
        // The large one goes before there is another.
        let large = images.first.flatMap { $0.id == currentID && pictures[$0.id] !== previews[$0.id] ? pictures[$0.id] : nil }
        currentID = images.first?.id
        pictures = previews
        if let currentID, let large { pictures[currentID] = large }
        task = Task { [weak self] in
            for (index, image) in images.enumerated() {
                await self?.loadPreview(of: image)
                if index == 0, large == nil { await self?.loadWhole(image) }
            }
        }
    }

    func stop() {
        load([])
        whole = []
    }

    private func loadPreview(of image: PaneImage) async {
        guard previews[image.id] == nil, !Task.isCancelled else { return }
        let data = try? await model.data(of: image)
        guard !Task.isCancelled else { return }
        guard let data else {
            failed.insert(image.id)
            return
        }
        let decoded = await decoder.decode(data, maxArea: Self.previewArea)
        guard !Task.isCancelled else { return }
        guard let picture = decoded.map({ NSImage(cgImage: $0.image, size: $0.size) }) ?? NSImage(data: data) else {
            failed.insert(image.id)
            return
        }
        if decoded?.isWhole ?? true { whole.insert(image.id) } else { files[image.id] = data }
        previews[image.id] = picture
        if pictures[image.id] == nil { pictures[image.id] = picture }
    }

    private func loadWhole(_ image: PaneImage) async {
        guard !whole.contains(image.id), let data = files[image.id] else { return }
        // Not while it slides in, and not for one that the user only passes.
        try? await Task.sleep(for: .seconds(PictureSwipe.duration))
        guard !Task.isCancelled, let decoded = await decoder.decode(data, maxArea: PaneImagesModel.maxArea), !Task.isCancelled
        else { return }
        pictures[image.id] = NSImage(cgImage: decoded.image, size: decoded.size)
    }
}

struct ZoomableImage: NSViewRepresentable {
    let model: PaneImagesModel
    let swipe: PictureSwipe
    let bitmap: NSImage?
    let isCurrent: Bool
    let isSettling: Bool
    let onDismiss: () -> Void

    func makeNSView(context _: Context) -> ImageZoomView {
        let view = ImageZoomView(bitmap ?? NSImage())
        view.onScroll = { [weak swipe] in swipe?.handle($0) }
        view.zooms = { [weak swipe] in swipe?.zooms(with: $0) ?? true }
        return view
    }

    func updateNSView(_ view: ImageZoomView, context _: Context) {
        view.onClickBeside = onDismiss
        if let bitmap { view.show(bitmap) }
        if isCurrent {
            model.viewer = view
            swipe.view = view
        } else if !isSettling {
            // Out of view. It starts over when the user comes back.
            view.zoom(0)
        }
    }

    static func dismantleNSView(_ view: ImageZoomView, coordinator _: ()) { view.clear() }
}
