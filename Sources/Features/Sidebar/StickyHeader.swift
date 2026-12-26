import AppKit
import SwiftUI

/// Keeps the header of a group at the top of the list while the rows of the group scroll away below it.
/// The end of the group pushes it out. The part around it needs `.coordinateSpace(.named(group))`.
struct StickyHeader<Content: View>: View {
    let group: String
    /// Where it stops, from the top of what is in sight. Leaves room for the headers it is nested in.
    let inset: CGFloat
    /// How far the backing reaches beyond the header, to the edges of the card and to the header above.
    let bleed: EdgeInsets
    let isCollapsed: Bool
    let isSelected: () -> Bool
    let palette: NekoxThemePalette
    @ViewBuilder let content: Content

    @State private var home = StickyHeaderHome()

    var body: some View {
        content
            .visualEffect { [group, inset] view, proxy in
                view.offset(y: StickyHeaderMetrics.offset(proxy, group: group, inset: inset))
            }
            .background {
                backing
                    .padding(EdgeInsets(top: -bleed.top, leading: -bleed.leading, bottom: -bleed.bottom, trailing: -bleed.trailing))
                    .visualEffect { [group, inset] view, proxy in
                        let offset = StickyHeaderMetrics.offset(proxy, group: group, inset: inset)
                        return view.offset(y: offset).opacity(offset > 0 ? 1 : 0)
                    }
            }
            .background { StickyHeaderHomeView(home: home) }
            // Its rows are gone, and it would go out of sight with them. Others can fold far away, and nobody looks there.
            .onChange(of: isCollapsed) { _, collapsed in
                if collapsed, isSelected() { home.scrollBack(to: inset) }
            }
    }

    /// Opaque: the rows pass below it.
    private var backing: some View {
        Rectangle()
            .fill(palette.bgSidebar.blended(with: ThemeColorHex("#FFFFFF"), ratio: palette.isDark ? 0.13 : 0).swiftUIColor)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(palette.isDark ? 0.16 : 0.11))
                    .frame(height: 0.5)
            }
    }
}

enum StickyHeaderMetrics {
    static let hostHeight: CGFloat = 31
    static let sessionHeight: CGFloat = 24
    static let hostInset: CGFloat = 4
    static let sessionInset: CGFloat = hostInset + hostHeight + 3
    /// What the headers of a row can cover.
    static let coveredHeight: CGFloat = sessionInset + sessionHeight + 3

    nonisolated static func offset(_ proxy: GeometryProxy, group: String, inset: CGFloat) -> CGFloat {
        guard let bounds = proxy.bounds(of: .named(group)) else { return 0 }
        return offset(
            top: proxy.frame(in: .scrollView).minY, inset: inset, room: bounds.maxY - proxy.size.height
        )
    }

    /// `top` is where the header would be without this, `room` how far it can go down in its group.
    nonisolated static func offset(top: CGFloat, inset: CGFloat, room: CGFloat) -> CGFloat {
        max(0, min(inset - top, room))
    }
}

/// Where a header is when it does not stick.
@MainActor
private final class StickyHeaderHome {
    weak var view: NSView?

    func scrollBack(to inset: CGFloat) {
        guard let view, let scrollView = view.enclosingScrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let target = max(0, document.convert(view.bounds, from: view).minY - inset)
        guard clip.bounds.minY > target else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(clip)
    }
}

private struct StickyHeaderHomeView: NSViewRepresentable {
    let home: StickyHeaderHome

    func makeNSView(context _: Context) -> NSView {
        let view = NonHitTestingAnchorView(frame: .zero)
        home.view = view
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {
        home.view = view
    }
}

/// The first view is as high as what is in it, up to half of the room. The second one gets the rest.
/// Beyond that the first has to scroll, so that the workspaces never go out of sight.
struct FixedTopLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard subviews.count == 2 else { return }
        // A scroll view that may be as high as it wants is as high as its content.
        let content = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let top = min(content, (bounds.height / 2).rounded())
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: top))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + top),
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height - top)
        )
    }
}
