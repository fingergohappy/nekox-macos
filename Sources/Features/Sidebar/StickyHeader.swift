import AppKit
import SwiftUI

/// Keeps the header of a group at the top of the list while the rows of the group scroll away below it.
/// The end of the group pushes it out. The part around it needs `.coordinateSpace(.named(group))`.
struct StickyHeader<Content: View>: View {
    let group: String
    /// How far the backing reaches beyond the header, to the edges of the card.
    let bleed: EdgeInsets
    let isCollapsed: Bool
    let isSelected: () -> Bool
    /// Told how much of the list is below it at the top.
    let onCover: (CGFloat) -> Void
    let palette: NekoxThemePalette
    /// Told whether it sticks now, as what it is nested in is out of sight then.
    @ViewBuilder let content: (Bool) -> Content

    @State private var isStuck = false
    @State private var home = StickyHeaderHome()

    var body: some View {
        content(isStuck)
            .visualEffect { [group] view, proxy in
                view.offset(y: StickyHeaderMetrics.offset(proxy, group: group))
            }
            .background {
                backing
                    .padding(EdgeInsets(top: -bleed.top, leading: -bleed.leading, bottom: -bleed.bottom, trailing: -bleed.trailing))
                    .visualEffect { [group] view, proxy in
                        let offset = StickyHeaderMetrics.offset(proxy, group: group)
                        return view.offset(y: offset).opacity(offset > 0 ? 1 : 0)
                    }
            }
            .background { StickyHeaderHomeView(home: home) }
            .onGeometryChange(for: CGFloat.self) { [group] proxy in
                StickyHeaderMetrics.cover(proxy, group: group)
            } action: {
                if isStuck != ($0 > 0) { isStuck = $0 > 0 }
                onCover($0)
            }
            .onDisappear { onCover(0) }
            // Its rows are gone, and it would go out of sight with them. Others can fold far away, and nobody looks there.
            .onChange(of: isCollapsed) { _, collapsed in
                if collapsed, isSelected() { home.scrollBack() }
            }
    }

    /// Opaque: the rows pass below it.
    private var backing: some View {
        Rectangle()
            .fill(palette.bgSidebar.blended(with: palette.textPrimary, ratio: palette.isDark ? 0.13 : 0).swiftUIColor)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.veil(dark: 0.16, light: 0.11))
                    .frame(height: 0.5)
            }
    }
}

enum StickyHeaderMetrics {
    nonisolated static let height: CGFloat = 24
    /// What the header of a row can cover.
    static let coveredHeight: CGFloat = height + 3

    nonisolated static func offset(_ proxy: GeometryProxy, group: String) -> CGFloat {
        guard let bounds = proxy.bounds(of: .named(group)) else { return 0 }
        return offset(top: proxy.frame(in: .scrollView).minY, room: bounds.maxY - proxy.size.height)
    }

    nonisolated static func cover(_ proxy: GeometryProxy, group: String) -> CGFloat {
        guard let bounds = proxy.bounds(of: .named(group)) else { return 0 }
        return cover(top: proxy.frame(in: .scrollView).minY, room: bounds.maxY - proxy.size.height)
    }

    /// Down to where the header hides the rows. None once the end of its group has pushed it out.
    nonisolated static func cover(top: CGFloat, room: CGFloat) -> CGFloat {
        let offset = offset(top: top, room: room)
        return offset > 0 ? max(0, top + offset + height + 2) : 0
    }

    /// `top` is where the header would be without this, `room` how far it can go down in its group.
    nonisolated static func offset(top: CGFloat, room: CGFloat) -> CGFloat {
        max(0, min(-top, room))
    }
}

private final class NonHitTestingAnchorView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// Where a header is when it does not stick.
@MainActor
private final class StickyHeaderHome {
    weak var view: NSView?

    func scrollBack() {
        guard let view, let scrollView = view.enclosingScrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let target = max(0, document.convert(view.bounds, from: view).minY)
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
