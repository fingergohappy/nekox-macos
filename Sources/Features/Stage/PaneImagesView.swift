import AppKit
import SwiftUI

/// Loads a picture in the size it is shown in.
private struct PaneImageContent: View {
    static let thumbnail = 400

    let model: PaneImagesModel
    let image: PaneImage
    let maxPixels: Int
    var fills = false
    let tint: Color

    @State private var bitmap: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            // Its thumbnail is there before the picture is.
            if let bitmap = bitmap ?? model.loadedBitmap(of: image, maxPixels: maxPixels) ?? model.loadedBitmap(of: image, maxPixels: Self.thumbnail) {
                Image(nsImage: bitmap)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: fills ? .fill : .fit)
            } else if failed {
                PictureFailure(hasText: !fills).foregroundStyle(tint)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: image.id) {
            failed = false
            let loaded = await model.bitmap(of: image, maxPixels: maxPixels)
            guard !Task.isCancelled else { return }
            bitmap = loaded
            failed = loaded == nil
        }
        .accessibilityLabel(image.name)
    }
}

private struct PictureFailure: View {
    var hasText = true

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "photo.badge.exclamationmark")
            if hasText { Text(L10n.s("图片取不到", "Picture not available")).font(.system(size: 11)) }
        }
    }
}

/// Hangs below its button at the top right, over the terminal.
struct PaneImagesPanel: View {
    static let width: CGFloat = 360
    private static let space = "panel"
    /// Room for the shadow.
    static let margins = EdgeInsets(top: 4, leading: 22, bottom: 26, trailing: 6)

    let model: PaneImagesModel
    let palette: NekoxThemePalette
    let swipe: PictureSwipe
    let onEnlarge: () -> Void
    /// While the user goes on with an arrow, the pictures get no less room than the ones before.
    @State private var heldHeight: CGFloat = 0
    @State private var isOnArrow = false

    init(model: PaneImagesModel, palette: NekoxThemePalette, swipe: PictureSwipe, onEnlarge: @escaping () -> Void) {
        self.model = model
        self.palette = palette
        self.swipe = swipe
        self.onEnlarge = onEnlarge
    }

    var body: some View {
        let images = model.images
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if let selected = model.selected {
                Button(action: onEnlarge) {
                    PicturePages(model: model, swipe: swipe, gap: 8) { image, _ in
                        PaneImageContent(model: model, image: image, maxPixels: 1000, tint: palette.textSecondary.swiftUIColor)
                            .frame(maxWidth: .infinity, minHeight: min(max(heldHeight, 90), 260), maxHeight: 260)
                    }
                    .background(palette.textPrimary.swiftUIColor.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOnArrow ? "" : L10n.s("点开放大", "Click to enlarge"))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { swipe.area = $0 }
                .overlay {
                    PictureArrows(
                        model: model, swipe: swipe, look: .card(palette),
                        onHover: { isOnArrow = $0 }, onStep: { heldHeight = swipe.area.height }, onLeave: { heldHeight = 0 }
                    )
                    .id(model.paneKey)
                }

                HStack(spacing: 6) {
                    Text(selected.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(Self.age(of: selected.date, now: context.date) + (images.count > 1 ? " · \(model.selectedIndex + 1)/\(images.count)" : ""))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                            .fixedSize()
                    }
                }
            }
            if images.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 7) {
                        ForEach(images) { image in
                            thumbnail(image, isSelected: image.id == model.selected?.id)
                        }
                    }
                    .padding(2)
                }
                .frame(height: 54)
            }
        }
        .padding(10)
        .frame(minWidth: 200, idealWidth: Self.width, maxWidth: Self.width)
        // Around the whole it would fall from each arrow on the picture too.
        .background(shape.fill(palette.bgElevated.swiftUIColor).shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.20), radius: 14, y: 6))
        .overlay(shape.strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 0.8))
        .padding(Self.margins)
        .coordinateSpace(.named(Self.space))
        .onChange(of: model.paneKey) { (heldHeight, isOnArrow) = (0, false) }
        .animation(nil, value: model.selectedID)
    }

    private func thumbnail(_ image: PaneImage, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button { model.select(image.id) } label: {
            PaneImageContent(model: model, image: image, maxPixels: PaneImageContent.thumbnail, fills: true, tint: palette.textSecondary.swiftUIColor)
                .frame(width: 78, height: 50)
                .background(palette.textPrimary.swiftUIColor.opacity(0.05))
                .clipShape(shape)
                .overlay(shape.strokeBorder(
                    isSelected ? palette.borderFocusSidebar.swiftUIColor : palette.borderSubtle.swiftUIColor, lineWidth: isSelected ? 2 : 0.6
                ))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(image.name)
    }

    static func age(of date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return L10n.s("刚刚", "now") }
        if minutes < 60 { return L10n.s("\(minutes) 分钟前", "\(minutes) min ago") }
        if minutes < 24 * 60 { return L10n.s("\(minutes / 60) 小时前", "\(minutes / 60) h ago") }
        return L10n.s("\(minutes / 1440) 天前", "\(minutes / 1440) d ago")
    }
}

/// Lets clicks on the shadow through to the terminal.
final class PaneImagesPanelHost: NSHostingView<PaneImagesPanel> {
    private var isOnPicture = false

    func isOnCard(_ point: NSPoint) -> Bool { cardArea.contains(point) }

    var cardArea: NSRect {
        let margins = PaneImagesPanel.margins
        let top = isFlipped ? margins.top : margins.bottom
        return NSRect(
            x: margins.leading, y: top,
            width: bounds.width - margins.leading - margins.trailing, height: bounds.height - margins.top - margins.bottom
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOnCard(convert(point, from: superview)) else { return nil }
        return NSApp.currentEvent?.type == .scrollWheel ? self : super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        scroll(with: event, at: convert(event.locationInWindow, from: nil))
    }

    func scroll(with event: NSEvent, at point: NSPoint) {
        let swipe = rootView.swipe
        // A gesture stays with the picture it began on, also when the next one is not as high.
        if event.momentumPhase.isEmpty, event.phase.isDisjoint(with: [.changed, .stationary, .ended, .cancelled]) {
            isOnPicture = swipe.area.contains(point)
        }
        if isOnPicture {
            swipe.onPass = { [weak self] in self?.passOn($0) }
            swipe.handle(event)
        } else if let thumbnails = Self.scrollView(in: self), thumbnails.convert(thumbnails.bounds, to: self).contains(point) {
            thumbnails.scrollWheel(with: Self.sideways(event) ?? event)
        } else {
            passOn(event)
        }
    }

    private func passOn(_ event: NSEvent) { super.scrollWheel(with: event) }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        for child in view.subviews {
            if let found = child as? NSScrollView ?? scrollView(in: child) { return found }
        }
        return nil
    }

    /// What a wheel turns up and down, for a row that goes from left to right.
    private static func sideways(_ event: NSEvent) -> NSEvent? {
        guard event.phase.isEmpty, event.momentumPhase.isEmpty, event.scrollingDeltaX == 0, let turned = event.cgEvent?.copy() else { return nil }
        let fields: [(CGEventField, CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
            (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2),
        ]
        let fixed = turned.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let values = fields.map { turned.getIntegerValueField($0.0) }
        for ((up, across), value) in zip(fields, values) {
            turned.setIntegerValueField(up, value: 0)
            turned.setIntegerValueField(across, value: value)
        }
        turned.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        turned.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed)
        return NSEvent(cgEvent: turned)
    }
}

/// One picture as large as the stage.
struct ImageViewerOverlay: View {
    let model: PaneImagesModel
    let onCopy: () -> Void
    let onSave: () -> Void
    let onDismiss: () -> Void
    @State private var swipe: PictureSwipe
    @State private var loader: PictureLoader

    init(model: PaneImagesModel, onCopy: @escaping () -> Void, onSave: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.model = model
        self.onCopy = onCopy
        self.onSave = onSave
        self.onDismiss = onDismiss
        _swipe = State(initialValue: PictureSwipe(model))
        _loader = State(initialValue: PictureLoader(model))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.82)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            VStack(spacing: 12) {
                if let selected = model.selected {
                    PicturePages(model: model, swipe: swipe, gap: Self.margins.leading + Self.margins.trailing) { image, isCurrent in
                        page(image, isCurrent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        PictureArrows(model: model, swipe: swipe, look: .large)
                            .padding(.leading, -Self.margins.leading)
                            .padding(.trailing, -Self.margins.trailing)
                    }
                    ViewThatFits(in: .horizontal) {
                        footer(selected, showsLabels: true)
                        footer(selected, showsLabels: false)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                }
            }
            .padding(Self.margins)
        }
        .clipped()
        .onChange(of: near, initial: true) { _, images in loader.load(images) }
        .onDisappear { loader.stop() }
    }

    private static let margins = EdgeInsets(top: 20, leading: 24, bottom: 14, trailing: 24)

    /// The one in view first.
    private var near: [PaneImage] {
        guard let selected = model.selected else { return [] }
        return [selected] + model.nearImages.filter { $0 != selected }
    }

    private func page(_ image: PaneImage, _ isCurrent: Bool) -> some View {
        let bitmap = loader.pictures[image.id]
        return ZStack {
            ZoomableImage(model: model, swipe: swipe, bitmap: bitmap, isCurrent: isCurrent, isSettling: swipe.isSettling, onDismiss: onDismiss)
            if bitmap == nil {
                Group {
                    if loader.failed.contains(image.id) { PictureFailure() } else { ProgressView().controlSize(.small) }
                }
                .foregroundStyle(.white)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel(image.name)
    }

    private func footer(_ selected: PaneImage, showsLabels: Bool) -> some View {
        HStack(spacing: showsLabels ? 14 : 8) {
            Text(selected.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 60, idealWidth: showsLabels ? 160 : 60)
            if model.images.count > 1 {
                Text("\(model.selectedIndex + 1)/\(model.images.count)").monospacedDigit().opacity(0.75).fixedSize()
                key("←", L10n.s("上一张", "Previous"), showsLabels) { model.move(by: -1) }
                key("→", L10n.s("下一张", "Next"), showsLabels) { model.move(by: 1) }
            }
            key("−", L10n.s("缩小", "Smaller"), false) { model.viewer?.zoom(-1) }
            key("+", L10n.s("放大", "Larger"), false) { model.viewer?.zoom(1) }
            key("0", L10n.s("还原", "Fit"), showsLabels) { model.viewer?.zoom(0) }
            key("⌘C", L10n.s("复制图片", "Copy"), showsLabels, action: onCopy)
            key("⌘S", L10n.s("保存", "Save"), showsLabels, action: onSave)
            key("Esc", L10n.s("关闭", "Close"), showsLabels, action: onDismiss)
        }
    }

    private func key(_ key: String, _ label: String, _ showsLabel: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(key)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.18)))
                if showsLabel { Text(label).opacity(0.85) }
            }
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
