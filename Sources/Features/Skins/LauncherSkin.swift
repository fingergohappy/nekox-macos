import SwiftUI

/// The card of the launcher with a character that sits on its upper edge. Nothing of it lies over text, and it takes no clicks.
struct LauncherWithSkin<Card: View>: View {
    let pictures: [Skin.Picture]
    let store: SkinPictures
    let width: CGFloat
    let palette: NekoxThemePalette
    @ViewBuilder let card: Card

    var body: some View {
        GeometryReader { stage in
            // Without a picture, or without room for one, all is as without a skin.
            let isShown = !pictures.isEmpty && !store.hasFailed
            content(size: isShown ? size(above: stage.size.height) : 0)
                .padding(.horizontal, 24)
                .padding(.bottom, OverlayMetrics.bottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// The list needs the height more in a low window.
    private func size(above height: CGFloat) -> CGFloat {
        height < 600 ? 0 : min(height * 0.24, 156).rounded()
    }

    private func content(size: CGFloat) -> some View {
        // So much of it hangs over the edge that it sits there.
        let overlap: CGFloat = 7
        return card
            .frame(maxWidth: width)
            .overlay(alignment: .topTrailing) {
                if size > 0 {
                    HStack(alignment: .bottom, spacing: 4) {
                        SkinAuthor(name: store.shown?.picture.author ?? "", palette: palette)
                            .padding(.bottom, overlap + 6)
                        SkinFigure(pictures: pictures, size: size, store: store)
                            .background {
                                SkinGlow(color: store.shown?.color, palette: palette)
                                    .frame(width: size * 1.9, height: size * 1.5)
                            }
                    }
                    .fixedSize()
                    .padding(.trailing, 18)
                    .offset(y: overlap - size)
                    .allowsHitTesting(false)
                }
            }
            .padding(.top, size > 0 ? max(OverlayMetrics.top, size - overlap + 14) : OverlayMetrics.top)
    }
}
