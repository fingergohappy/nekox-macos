import SwiftUI

/// The field of an overlay and the choice in one row, with the choice in a second one where the field gets too short.
/// A layout of its own, because the field must stay the same one: another one would lose the focus and what an input method has begun.
struct ListHeader: Layout {
    enum Kind { case field, choice }
    struct Part: LayoutValueKey { static let defaultValue = Kind.field }

    static let height: CGFloat = 48
    private static let secondRow: CGFloat = 38
    private static let shortestField: CGFloat = 220
    private static let gap: CGFloat = 10
    private static let leading: CGFloat = 14
    private static let trailing: CGFloat = 10

    private struct Parts {
        var field: LayoutSubview?
        var choice: LayoutSubview?
        var choiceSize = CGSize.zero
        var hasSecondRow = false
    }

    private func parts(_ subviews: Subviews, width: CGFloat) -> Parts {
        var parts = Parts()
        for view in subviews {
            switch view[Part.self] {
            case .field: parts.field = view
            case .choice: (parts.choice, parts.choiceSize) = (view, view.sizeThatFits(.unspecified))
            }
        }
        parts.hasSecondRow = parts.choice != nil && width - Self.leading - Self.trailing - parts.choiceSize.width - Self.gap < Self.shortestField
        return parts
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 560
        return CGSize(width: width, height: Self.height + (parts(subviews, width: width).hasSecondRow ? Self.secondRow : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let parts = parts(subviews, width: bounds.width)
        let middle = bounds.minY + Self.height / 2
        var end = bounds.maxX - Self.trailing
        if let choice = parts.choice {
            if parts.hasSecondRow {
                let room = bounds.width - 2 * Self.trailing
                choice.place(
                    at: CGPoint(x: bounds.minX + Self.trailing, y: bounds.minY + Self.height - 4), anchor: .topLeading,
                    proposal: parts.choiceSize.width <= room ? .unspecified : ProposedViewSize(width: room, height: parts.choiceSize.height)
                )
            } else {
                choice.place(at: CGPoint(x: end, y: middle), anchor: .trailing, proposal: .unspecified)
                end -= parts.choiceSize.width + Self.gap
            }
        }
        let start = bounds.minX + Self.leading
        parts.field?.place(at: CGPoint(x: start, y: middle), anchor: .leading, proposal: ProposedViewSize(width: max(0, end - start), height: 22))
    }
}
