import SwiftUI

/// The field, the choice and the tools in one row. Where the field gets too short the choice goes below it, and then the tools.
/// A layout of its own, because the field must stay the same one: another one would lose the focus and what an input method has begun.
struct ListHeader: Layout {
    enum Kind { case field, choice, tools }
    struct Part: LayoutValueKey { static let defaultValue = Kind.field }

    static let height: CGFloat = 48
    static let secondRow: CGFloat = 38
    private static let shortestField: CGFloat = 220
    private static let gap: CGFloat = 10
    private static let leading: CGFloat = 14
    private static let trailing: CGFloat = 10

    private struct Parts {
        var field: LayoutSubview?
        var choice: LayoutSubview?
        var tools: LayoutSubview?
        var choiceSize = CGSize.zero
        var toolsSize = CGSize.zero
        /// Below the field.
        var isChoiceBelow = false
        var areToolsBelow = false
        /// They get a row of their own if there is no room beside the choice.
        var rows: CGFloat = 0
    }

    private func parts(_ subviews: Subviews, width: CGFloat) -> Parts {
        var parts = Parts()
        for view in subviews {
            switch view[Part.self] {
            case .field: parts.field = view
            case .choice: (parts.choice, parts.choiceSize) = (view, view.sizeThatFits(.unspecified))
            case .tools: (parts.tools, parts.toolsSize) = (view, view.sizeThatFits(.unspecified))
            }
        }
        let choice = parts.choice == nil ? 0 : parts.choiceSize.width + Self.gap, tools = parts.tools == nil ? 0 : parts.toolsSize.width + Self.gap
        let room = width - Self.leading - Self.trailing - Self.shortestField
        parts.isChoiceBelow = parts.choice != nil && room < choice + tools
        parts.areToolsBelow = parts.tools != nil && room < tools
        parts.rows = switch (parts.isChoiceBelow, parts.areToolsBelow) {
        case (false, false): 0
        case (true, true): choice + parts.toolsSize.width <= width - 2 * Self.trailing ? 1 : 2
        default: 1
        }
        return parts
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 560
        return CGSize(width: width, height: Self.height + parts(subviews, width: width).rows * Self.secondRow)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let parts = parts(subviews, width: bounds.width)
        let middle = bounds.minY + Self.height / 2
        var end = bounds.maxX - Self.trailing
        if let tools = parts.tools {
            if parts.areToolsBelow {
                let row = bounds.minY + Self.height - 4 + (parts.rows - 1) * Self.secondRow
                tools.place(at: CGPoint(x: end, y: row + (Self.secondRow - 8) / 2), anchor: .trailing, proposal: .unspecified)
            } else {
                tools.place(at: CGPoint(x: end, y: middle), anchor: .trailing, proposal: .unspecified)
                end -= parts.toolsSize.width + Self.gap
            }
        }
        if let choice = parts.choice {
            if parts.isChoiceBelow {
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
