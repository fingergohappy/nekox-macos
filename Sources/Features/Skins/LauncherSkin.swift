import SwiftUI

/// Where the character is while the user chooses an agent.
enum SkinPlace {
    /// Sits on the upper edge of the card.
    case above
    /// Sits in the card on the line of the footer, and leans out of it on the right.
    case inside

    /// The user still has to choose between the two.
    @MainActor static var chosen = SkinPlace.above
}

/// The card of the launcher with a character. Nothing of it lies over text, and it takes no clicks.
struct LauncherWithSkin<Card: View>: View {
    let place: SkinPlace
    let pictures: [Skin.Picture]
    let store: SkinPictures
    let width: CGFloat
    let palette: NekoxThemePalette
    /// Gets how much has to stay free on its right.
    @ViewBuilder let card: (CGFloat) -> Card

    private static var margin: CGFloat { 24 }

    var body: some View {
        GeometryReader { stage in
            // Without a picture, or without room for one, all is as without a skin.
            let isShown = !pictures.isEmpty && !store.hasFailed
            Group {
                switch place {
                case .above: above(size: isShown ? size(above: stage.size.height) : 0)
                case .inside: inside(room: isShown && stage.size.width >= width + 180 + Self.margin * 2 ? 180 : 0)
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.bottom, OverlayMetrics.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: Above

    /// The list needs the height more in a low window.
    private func size(above height: CGFloat) -> CGFloat {
        height < 600 ? 0 : min(height * 0.24, 156).rounded()
    }

    private func above(size: CGFloat) -> some View {
        // So much of it hangs over the edge that it sits there.
        let overlap: CGFloat = 7
        return card(0)
            .frame(maxWidth: width)
            .overlay(alignment: .topTrailing) {
                if size > 0 {
                    HStack(alignment: .bottom, spacing: 4) {
                        SkinAuthor(name: store.shown?.picture.author ?? "", palette: palette)
                            .padding(.bottom, overlap + 6)
                        SkinFigure(pictures: pictures, size: size, store: store)
                            .background {
                                SkinGlow(color: store.shown?.picture.color, palette: palette)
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

    // MARK: Inside

    private func inside(room: CGFloat) -> some View {
        card(room)
            .frame(maxWidth: width + room)
            .overlay(alignment: .bottomTrailing) {
                if room > 0 {
                    SkinFigure(pictures: pictures, size: room + 22, store: store)
                        .overlay(alignment: .topLeading) { SkinAuthor(name: store.shown?.picture.author ?? "", palette: palette).fixedSize().offset(y: -18) }
                        .offset(x: 28, y: -OverlayFooter.height + 4)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, OverlayMetrics.top)
    }
}
