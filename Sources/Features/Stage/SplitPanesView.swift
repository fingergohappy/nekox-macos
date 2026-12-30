import AppKit

/// The panes of one tab, side by side.
///
/// All of them are direct subviews and get their place from the tree. A pane whose place does not change is not touched by a split,
/// a zoom or the end of another pane.
@MainActor
final class SplitPanesView: NSView {
    static let gap: CGFloat = 6
    private static let smallest: CGFloat = 40

    /// With the ratios as they were asked for, and as the user has dragged them since.
    private var asked: SplitNode<UUID>
    private(set) var tree: SplitNode<UUID>
    private(set) var zoomed: UUID?
    private var cards: [UUID: PaneCard] = [:]
    private var dividers: [Divider] = []
    /// While the user drags a divider, and when they let go of it.
    var onDrag: (() -> Void)?
    var onDrop: (() -> Void)?
    var onPlaced: (() -> Void)?

    override var isFlipped: Bool { true }

    init(tree: SplitNode<UUID>) {
        asked = tree
        self.tree = tree
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ next: SplitNode<UUID>, zoomed: UUID?, cards newCards: [UUID: PaneCard]) {
        tree = keepingRatios(in: next)
        asked = next
        self.zoomed = zoomed
        for (id, card) in cards where newCards[id] !== card && card.superview === self { card.removeFromSuperview() }
        cards = newCards
        for card in cards.values where card.superview !== self {
            card.stageEdges = []
            addSubview(card)
            card.translatesAutoresizingMaskIntoConstraints = true
        }
        let count = tree.paneIDs.count - 1
        while dividers.count > count { dividers.removeLast().removeFromSuperview() }
        while dividers.count < count {
            let divider = Divider(index: dividers.count, panes: self)
            dividers.append(divider)
            addSubview(divider)
        }
        // What comes back is seen before it gets its size, so that it can keep its picture.
        for (id, card) in cards { card.isHidden = zoomed != nil && zoomed != id }
        for divider in dividers { divider.isHidden = zoomed != nil }
        place()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    private func place() {
        guard bounds.width > 10, bounds.height > 10, !cards.isEmpty else { return }
        defer { onPlaced?() }
        if let zoomed {
            if let card = cards[zoomed], card.frame != bounds { card.frame = bounds }
            return
        }
        var index = 0
        func put(_ node: SplitNode<UUID>, _ rect: NSRect) {
            switch node {
            case let .leaf(id):
                if let card = cards[id], card.frame != rect { card.frame = rect }
            case let .split(axis, ratio, first, second):
                let length = max(0, (axis == .horizontal ? rect.width : rect.height) - Self.gap)
                let least = Self.least(of: length)
                let part = min(max((length * ratio).rounded(), least), length - least)
                let edge: CGRectEdge = axis == .horizontal ? .minXEdge : .minYEdge
                let (a, rest) = rect.divided(atDistance: part, from: edge)
                let (between, b) = rest.divided(atDistance: Self.gap, from: edge)
                dividers[index].take(between, of: rect, axis: axis, ratio: ratio)
                index += 1
                put(first, a)
                put(second, b)
            }
        }
        put(tree, bounds)
    }

    private static func least(of length: CGFloat) -> CGFloat { min(smallest, (length / 2).rounded(.down)) }

    // MARK: - Dividers

    /// Where the divider is, from 0 to 1. The first one is that of the whole view.
    func moveDivider(_ index: Int, to ratio: Double) {
        var next = 0
        func change(_ node: SplitNode<UUID>) -> SplitNode<UUID> {
            guard case let .split(axis, old, first, second) = node else { return node }
            let isThis = next == index
            next += 1
            let a = change(first), b = change(second)
            return .split(axis: axis, ratio: isThis ? min(max(ratio, 0), 1) : old, first: a, second: b)
        }
        tree = change(tree)
        place()
    }

    /// The user's own places stay, unless other ones are asked for now. A split is the same one if two of its panes were on its two
    /// sides before.
    private func keepingRatios(in next: SplitNode<UUID>) -> SplitNode<UUID> {
        func find(_ a: UUID, _ b: UUID, in node: SplitNode<UUID>) -> (axis: SplitAxis, ratio: Double)? {
            guard case let .split(axis, ratio, first, second) = node else { return nil }
            if first.contains(a), second.contains(b) { return (axis, ratio) }
            return find(a, b, in: first) ?? find(a, b, in: second)
        }
        guard case let .split(axis, ratio, first, second) = next else { return next }
        var kept = ratio
        if let a = first.paneIDs.first(where: asked.contains), let b = second.paneIDs.first(where: asked.contains),
           let before = find(a, b, in: asked), before.axis == axis, abs(before.ratio - ratio) <= 0.035,
           let now = find(a, b, in: tree) { kept = now.ratio }
        return .split(axis: axis, ratio: kept, first: keepingRatios(in: first), second: keepingRatios(in: second))
    }

    private final class Divider: NSView {
        private let index: Int
        private weak var panes: SplitPanesView?
        private var whole = NSRect.zero
        private var axis = SplitAxis.horizontal
        private var ratio = 0.5
        /// Where in the divider the mouse took it.
        private var grip: CGFloat = 0

        init(index: Int, panes: SplitPanesView) {
            self.index = index
            self.panes = panes
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.splitter)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var mouseDownCanMoveWindow: Bool { false }

        func take(_ frame: NSRect, of whole: NSRect, axis: SplitAxis, ratio: Double) {
            self.whole = whole
            self.axis = axis
            self.ratio = ratio
            guard self.frame != frame else { return }
            self.frame = frame
            window?.invalidateCursorRects(for: self)
        }

        override func accessibilityValue() -> Any? { ratio }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
        }

        private func place(of event: NSEvent, in panes: SplitPanesView) -> CGFloat {
            let point = panes.convert(event.locationInWindow, from: nil)
            return axis == .horizontal ? point.x - whole.minX : point.y - whole.minY
        }

        override func mouseDown(with event: NSEvent) {
            guard let panes else { return }
            grip = place(of: event, in: panes) - (axis == .horizontal ? frame.minX - whole.minX : frame.minY - whole.minY)
        }

        override func mouseDragged(with event: NSEvent) {
            let length = (axis == .horizontal ? whole.width : whole.height) - SplitPanesView.gap
            guard length > 0, let panes else { return }
            panes.onDrag?()
            // Beyond what the panes need, the divider would stay behind the mouse on the way back.
            let least = SplitPanesView.least(of: length)
            panes.moveDivider(index, to: min(max(place(of: event, in: panes) - grip, least), length - least) / length)
        }

        override func mouseUp(with _: NSEvent) { panes?.onDrop?() }
    }
}
