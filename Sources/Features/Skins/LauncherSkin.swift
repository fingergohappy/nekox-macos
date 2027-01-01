import SwiftUI

/// The card of the launcher with a character that sits on its upper edge. Nothing of it lies over text, and it takes no clicks.
struct LauncherWithSkin<Card: View>: View {
    let pictures: [Skin.Picture]
    let store: SkinPictures
    let width: CGFloat
    var moves = false
    let palette: NekoxThemePalette
    @ViewBuilder let card: Card

    /// So much of it hangs over the edge that it sits there, and so far it is from the side of the card and from the top of the window.
    private static var overlap: CGFloat { 7 }
    private static var side: CGFloat { 18 }
    private static var top: CGFloat { 14 }
    private static var margin: CGFloat { 24 }

    var body: some View {
        GeometryReader { stage in
            // Without a picture, or without room for one, all is as without a skin.
            let isShown = !pictures.isEmpty && !store.hasFailed
            let margin = max(Self.margin, (stage.size.width - width) / 2)
            content(size: isShown ? size(in: stage.size) : 0, margin: margin)
                .padding(.horizontal, Self.margin)
                .padding(.bottom, OverlayMetrics.bottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// The list needs the height more in a low window.
    private func size(in stage: CGSize) -> CGFloat {
        let size = min(stage.height * 0.24, min(width, stage.width - Self.margin * 2) * 0.45, 156).rounded()
        return stage.height < 600 || size < 90 ? 0 : size
    }

    private func content(size: CGFloat, margin: CGFloat) -> some View {
        card
            .frame(maxWidth: width)
            .overlay(alignment: .topTrailing) {
                if size > 0 {
                    HStack(alignment: .bottom, spacing: 4) {
                        SkinAuthor(name: store.shown?.picture.author ?? "", palette: palette)
                            .padding(.bottom, Self.overlap + 6)
                        SkinFigure(pictures: pictures, size: size, store: store, moves: moves)
                    }
                    .padding(.horizontal, Self.side)
                    .offset(y: Self.overlap - size)
                    .allowsHitTesting(false)
                }
            }
            .background(alignment: .topTrailing) {
                if size > 0 {
                    // It ends at the top of the window and at its side, so nothing cuts it off.
                    let wide = min(size * 1.9, size + (Self.side + margin) * 2), high = size + Self.top * 2
                    SkinGlow(color: store.shown?.color, palette: palette)
                        .frame(width: wide, height: high)
                        .offset(x: (wide - size) / 2 - Self.side, y: Self.overlap - size - Self.top)
                }
            }
            .padding(.top, size > 0 ? max(OverlayMetrics.top, size - Self.overlap + Self.top) : OverlayMetrics.top)
    }
}
