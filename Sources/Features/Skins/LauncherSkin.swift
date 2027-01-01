import SwiftUI

/// Where the character is while the user chooses an agent.
enum SkinPlace {
    /// Beside the card and a little behind it.
    case beside
    /// In the card, and out of it at the top.
    case inside

    /// The user still has to choose between the two.
    @MainActor static var chosen = SkinPlace.beside
}

/// The card of the launcher with a character. Nothing of it lies over text, and it takes no clicks.
struct LauncherWithSkin<Card: View>: View {
    let place: SkinPlace
    let pictures: [Skin.Picture]
    let author: String
    let store: SkinPictures
    let width: CGFloat
    let palette: NekoxThemePalette
    /// Gets how much has to stay free on its right.
    @ViewBuilder let card: (CGFloat) -> Card

    private static var margin: CGFloat { 24 }
    /// How much wider the pictures are than they are high, for the room that they need.
    private static var ratio: CGFloat { 0.8 }

    var body: some View {
        GeometryReader { stage in
            let free = stage.size.width - Self.margin * 2 - width
            // Without a picture, or without room for one, all is as without a skin.
            let isShown = !pictures.isEmpty && !store.hasFailed && free >= 170
            Group {
                switch place {
                case .beside: beside(isShown: isShown, free: free)
                case .inside: inside(isShown: isShown)
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, OverlayMetrics.top)
            .padding(.bottom, OverlayMetrics.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: Beside

    private func beside(isShown: Bool, free: CGFloat) -> some View {
        let visible = min(free, 290)
        return card(0)
            .frame(maxWidth: width)
            .background {
                if isShown {
                    GeometryReader { card in
                        // A part of the hair goes behind the card.
                        let height = min(max(card.size.height + 34, 330), visible / (Self.ratio * 0.9)).rounded()
                        let hidden = height * Self.ratio * 0.1
                        ZStack(alignment: .bottomLeading) {
                            SkinGlow(color: store.shown?.picture.color, palette: palette, strength: 1.3)
                                .frame(width: height * 1.3, height: height * 1.25)
                                .offset(x: -height * 0.25, y: height * 0.1)
                            SkinFigure(pictures: pictures, height: height, store: store)
                            SkinAuthor(name: author, palette: palette)
                                .offset(x: hidden + 12, y: -2)
                        }
                        .frame(width: height * Self.ratio, height: height, alignment: .bottomLeading)
                        // The head is above the card. What does not fit beside a low card goes on below it.
                        .offset(x: card.size.width - hidden, y: -34)
                    }
                    .allowsHitTesting(false)
                }
            }
            // Both together are in the middle.
            .offset(x: isShown ? -visible / 2 : 0)
    }

    // MARK: Inside

    private func inside(isShown: Bool) -> some View {
        let room: CGFloat = isShown ? 190 : 0
        return card(room)
            .frame(maxWidth: width + room)
            .overlay {
                if isShown {
                    GeometryReader { card in
                        let footer: CGFloat = 36
                        let height = min(max(card.size.height - footer + 30, 230), 330).rounded()
                        SkinFigure(pictures: pictures, height: height, fade: 0.12, store: store)
                            .frame(width: room, alignment: .leading)
                            .overlay(alignment: .bottomTrailing) { SkinAuthor(name: author, palette: palette).padding(6) }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(.bottom, footer)
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}
