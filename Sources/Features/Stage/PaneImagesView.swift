import AppKit
import SwiftUI

/// Loads a picture in the size it is shown in.
private struct PaneImageContent: View {
    let model: PaneImagesModel
    let image: PaneImage
    let maxPixels: Int
    var fills = false
    let tint: Color
    /// Set in full size, where the picture can be made larger still.
    var onDismiss: (() -> Void)?

    @State private var bitmap: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let bitmap, let onDismiss {
                ZoomableImage(model: model, bitmap: bitmap, onDismiss: onDismiss)
            } else if let bitmap {
                Image(nsImage: bitmap)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: fills ? .fill : .fit)
            } else if failed {
                VStack(spacing: 5) {
                    Image(systemName: "photo.badge.exclamationmark")
                    if !fills { Text(L10n.s("图片取不到", "Picture not available")).font(.system(size: 11)) }
                }
                .foregroundStyle(tint)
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

/// Hangs below its button at the top right, over the terminal.
struct PaneImagesPanel: View {
    static let width: CGFloat = 360
    /// Room for the shadow.
    static let margins = EdgeInsets(top: 4, leading: 22, bottom: 26, trailing: 6)

    let model: PaneImagesModel
    let palette: NekoxThemePalette
    let onEnlarge: () -> Void

    var body: some View {
        let images = model.images
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if let selected = model.selected {
                Button(action: onEnlarge) {
                    PaneImageContent(model: model, image: selected, maxPixels: 1000, tint: palette.textSecondary.swiftUIColor)
                        .frame(maxWidth: .infinity, minHeight: 90, maxHeight: 260)
                        .background(palette.textPrimary.swiftUIColor.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.s("点开放大", "Click to enlarge"))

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
        .background(shape.fill(palette.bgElevated.swiftUIColor))
        .overlay(shape.strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 0.8))
        .shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.20), radius: 14, y: 6)
        .padding(Self.margins)
        .animation(nil, value: model.selectedID)
    }

    private func thumbnail(_ image: PaneImage, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button { model.select(image.id) } label: {
            PaneImageContent(model: model, image: image, maxPixels: 400, fills: true, tint: palette.textSecondary.swiftUIColor)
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
    func isOnCard(_ point: NSPoint) -> Bool {
        let margins = PaneImagesPanel.margins
        let top = isFlipped ? margins.top : margins.bottom
        return NSRect(
            x: margins.leading, y: top,
            width: bounds.width - margins.leading - margins.trailing, height: bounds.height - margins.top - margins.bottom
        ).contains(point)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isOnCard(convert(point, from: superview)) ? super.hitTest(point) : nil
    }
}

/// One picture as large as the stage.
struct ImageViewerOverlay: View {
    let model: PaneImagesModel
    let onCopy: () -> Void
    let onSave: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.82)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            VStack(spacing: 12) {
                if let selected = model.selected {
                    // A long page is still sharp when it is as wide as the stage.
                    PaneImageContent(model: model, image: selected, maxPixels: 16384, tint: .white, onDismiss: onDismiss)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ViewThatFits(in: .horizontal) {
                        footer(selected, showsLabels: true)
                        footer(selected, showsLabels: false)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                }
            }
            .padding(EdgeInsets(top: 20, leading: 24, bottom: 14, trailing: 24))
        }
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
