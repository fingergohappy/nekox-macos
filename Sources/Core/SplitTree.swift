import Foundation

public enum SplitAxis: String, Sendable, Equatable, Codable {
    /// Side-by-side left | right split (`⌃⌥V`).
    case horizontal
    /// Stacked top / bottom split (`⌃⌥S`).
    case vertical
}

public enum DockSplitPosition: String, CaseIterable, Sendable, Equatable, Codable {
    case left
    case right
    case top
    case bottom

    public var axis: SplitAxis {
        switch self {
        case .left, .right: .horizontal
        case .top, .bottom: .vertical
        }
    }

    public var insertBefore: Bool {
        switch self {
        case .left, .top: true
        case .right, .bottom: false
        }
    }

    public var next: DockSplitPosition {
        switch self {
        case .right: .left
        case .left: .bottom
        case .bottom: .top
        case .top: .right
        }
    }
}

public enum SplitDirection: Sendable, Equatable {
    case next
    case previous
}

public enum SplitCardinalDirection: Sendable, Equatable {
    case left
    case right
    case up
    case down
}

public indirect enum SplitNode<PaneID: Hashable & Sendable>: Sendable, Equatable {
    case leaf(PaneID)
    case split(axis: SplitAxis, ratio: Double, first: SplitNode<PaneID>, second: SplitNode<PaneID>)

    public var paneIDs: [PaneID] {
        switch self {
        case let .leaf(id):
            [id]
        case let .split(_, _, first, second):
            first.paneIDs + second.paneIDs
        }
    }

    public func contains(_ paneID: PaneID) -> Bool {
        switch self {
        case let .leaf(id):
            id == paneID
        case let .split(_, _, first, second):
            first.contains(paneID) || second.contains(paneID)
        }
    }

    public func hasSameStructure(as other: SplitNode<PaneID>) -> Bool {
        switch (self, other) {
        case let (.leaf(lhsID), .leaf(rhsID)):
            lhsID == rhsID
        case let (.split(lhsAxis, _, lhsFirst, lhsSecond), .split(rhsAxis, _, rhsFirst, rhsSecond)):
            lhsAxis == rhsAxis
                && lhsFirst.hasSameStructure(as: rhsFirst)
                && lhsSecond.hasSameStructure(as: rhsSecond)
        default:
            false
        }
    }

    public func hasMateriallyDifferentRatios(from other: SplitNode<PaneID>, tolerance: Double = 0.03) -> Bool {
        switch (self, other) {
        case let (.leaf(lhsID), .leaf(rhsID)):
            return lhsID != rhsID
        case let (.split(lhsAxis, lhsRatio, lhsFirst, lhsSecond), .split(rhsAxis, rhsRatio, rhsFirst, rhsSecond)):
            if lhsAxis != rhsAxis || abs(lhsRatio - rhsRatio) > tolerance {
                return true
            }
            return lhsFirst.hasMateriallyDifferentRatios(from: rhsFirst, tolerance: tolerance)
                || lhsSecond.hasMateriallyDifferentRatios(from: rhsSecond, tolerance: tolerance)
        default:
            return true
        }
    }

    public func map<T: Hashable & Sendable>(_ transform: (PaneID) -> T?) -> SplitNode<T>? {
        switch self {
        case let .leaf(id):
            return transform(id).map(SplitNode<T>.leaf)
        case let .split(axis, ratio, first, second):
            let mappedFirst = first.map(transform)
            let mappedSecond = second.map(transform)
            switch (mappedFirst, mappedSecond) {
            case let (.some(f), .some(s)):
                return .split(axis: axis, ratio: ratio, first: f, second: s)
            case let (.some(f), .none):
                return f
            case let (.none, .some(s)):
                return s
            case (.none, .none):
                return nil
            }
        }
    }

    func splitting(
        target: PaneID,
        axis: SplitAxis,
        newPaneID: PaneID,
        ratio: Double,
        insertBefore: Bool = false
    ) -> (node: SplitNode<PaneID>, didSplit: Bool) {
        switch self {
        case let .leaf(id):
            if id == target {
                let clamped = min(max(ratio, 0.15), 0.85)
                if insertBefore {
                    return (.split(axis: axis, ratio: clamped, first: .leaf(newPaneID), second: .leaf(id)), true)
                }
                return (.split(axis: axis, ratio: clamped, first: .leaf(id), second: .leaf(newPaneID)), true)
            }
            return (self, false)

        case let .split(existingAxis, existingRatio, first, second):
            let left = first.splitting(target: target, axis: axis, newPaneID: newPaneID, ratio: ratio, insertBefore: insertBefore)
            if left.didSplit {
                return (.split(axis: existingAxis, ratio: existingRatio, first: left.node, second: second), true)
            }
            let right = second.splitting(target: target, axis: axis, newPaneID: newPaneID, ratio: ratio, insertBefore: insertBefore)
            if right.didSplit {
                return (.split(axis: existingAxis, ratio: existingRatio, first: first, second: right.node), true)
            }
            return (self, false)
        }
    }

    fileprivate func leafRects(
        in rect: (x: Double, y: Double, w: Double, h: Double)
    ) -> [PaneID: (x: Double, y: Double, w: Double, h: Double)] {
        switch self {
        case let .leaf(id):
            return [id: rect]
        case let .split(axis, ratio, first, second):
            let clamped = min(max(ratio, 0.05), 0.95)
            let firstRect: (x: Double, y: Double, w: Double, h: Double)
            let secondRect: (x: Double, y: Double, w: Double, h: Double)
            switch axis {
            case .horizontal:
                let fw = rect.w * clamped
                firstRect = (rect.x, rect.y, fw, rect.h)
                secondRect = (rect.x + fw, rect.y, rect.w - fw, rect.h)
            case .vertical:
                let fh = rect.h * clamped
                firstRect = (rect.x, rect.y, rect.w, fh)
                secondRect = (rect.x, rect.y + fh, rect.w, rect.h - fh)
            }
            var result = first.leafRects(in: firstRect)
            for (k, v) in second.leafRects(in: secondRect) {
                result[k] = v
            }
            return result
        }
    }

    /// The panes that touch `pane` in the other half of its split, which gets the room when it closes.
    fileprivate func heirs(of pane: PaneID) -> [PaneID] {
        guard case let .split(axis, _, first, second) = self else { return [] }
        if case .leaf(pane) = first { return second.edge(axis, isStart: true) }
        if case .leaf(pane) = second { return first.edge(axis, isStart: false) }
        return first.heirs(of: pane) + second.heirs(of: pane)
    }

    /// The panes along the left or the right edge, or along the top or the bottom.
    private func edge(_ side: SplitAxis, isStart: Bool) -> [PaneID] {
        switch self {
        case let .leaf(id): [id]
        case let .split(axis, _, first, second):
            axis == side
                ? (isStart ? first : second).edge(side, isStart: isStart)
                : first.edge(side, isStart: isStart) + second.edge(side, isStart: isStart)
        }
    }

    func removing(_ target: PaneID) -> (node: SplitNode<PaneID>?, didRemove: Bool) {
        switch self {
        case let .leaf(id):
            if id == target {
                return (nil, true)
            }
            return (self, false)

        case let .split(axis, ratio, first, second):
            let left = first.removing(target)
            if left.didRemove {
                guard let remainingLeft = left.node else {
                    return (second, true)
                }
                return (.split(axis: axis, ratio: ratio, first: remainingLeft, second: second), true)
            }
            let right = second.removing(target)
            if right.didRemove {
                guard let remainingRight = right.node else {
                    return (first, true)
                }
                return (.split(axis: axis, ratio: ratio, first: first, second: remainingRight), true)
            }
            return (self, false)
        }
    }
}

public struct SplitTree<PaneID: Hashable & Sendable>: Sendable, Equatable {
    public let root: SplitNode<PaneID>
    public let focusedPaneID: PaneID

    public init(rootPaneID: PaneID) {
        self.root = .leaf(rootPaneID)
        self.focusedPaneID = rootPaneID
    }

    public init(root: SplitNode<PaneID>, focusedPaneID: PaneID) {
        self.root = root
        self.focusedPaneID = root.contains(focusedPaneID) ? focusedPaneID : (root.paneIDs.first ?? focusedPaneID)
    }

    public var paneIDs: [PaneID] {
        root.paneIDs
    }

    public var paneCount: Int {
        paneIDs.count
    }

    public var isSplit: Bool {
        if case .split = root {
            return true
        }
        return false
    }

    public func splittingFocused(
        axis: SplitAxis,
        newPaneID: PaneID,
        ratio: Double = 0.5
    ) -> SplitTree<PaneID> {
        let result = root.splitting(target: focusedPaneID, axis: axis, newPaneID: newPaneID, ratio: ratio)
        guard result.didSplit else { return self }
        return SplitTree(root: result.node, focusedPaneID: newPaneID)
    }

    public func splittingFocused(
        position: DockSplitPosition,
        newPaneID: PaneID,
        ratio: Double = 0.5
    ) -> SplitTree<PaneID> {
        let result = root.splitting(
            target: focusedPaneID,
            axis: position.axis,
            newPaneID: newPaneID,
            ratio: ratio,
            insertBefore: position.insertBefore
        )
        guard result.didSplit else { return self }
        return SplitTree(root: result.node, focusedPaneID: newPaneID)
    }

    public func focusing(_ paneID: PaneID) -> SplitTree<PaneID> {
        guard root.contains(paneID) else { return self }
        return SplitTree(root: root, focusedPaneID: paneID)
    }

    public func movingFocus(_ direction: SplitDirection) -> SplitTree<PaneID> {
        let ids = paneIDs
        guard ids.count > 1, let currentIndex = ids.firstIndex(of: focusedPaneID) else {
            return self
        }
        let nextIndex: Int = switch direction {
        case .next:
            (currentIndex + 1) % ids.count
        case .previous:
            (currentIndex - 1 + ids.count) % ids.count
        }
        return SplitTree(root: root, focusedPaneID: ids[nextIndex])
    }

    public func neighborPane(in direction: SplitCardinalDirection) -> PaneID? {
        let rects = root.leafRects(in: (x: 0, y: 0, w: 1, h: 1))
        guard rects.count > 1, let origin = rects[focusedPaneID] else { return nil }
        let eps = 1e-6
        let originCenterX = origin.x + origin.w * 0.5
        let originCenterY = origin.y + origin.h * 0.5

        var bestCandidate: (id: PaneID, gap: Double, negOverlap: Double, centerDist: Double)?

        for (candidateID, rect) in rects where candidateID != focusedPaneID {
            let gap: Double
            let overlap: Double
            let centerDist: Double

            switch direction {
            case .left:
                guard rect.x + rect.w <= origin.x + eps else { continue }
                gap = max(0, origin.x - (rect.x + rect.w))
                overlap = min(origin.y + origin.h, rect.y + rect.h) - max(origin.y, rect.y)
                centerDist = abs((rect.y + rect.h * 0.5) - originCenterY)
            case .right:
                guard rect.x >= origin.x + origin.w - eps else { continue }
                gap = max(0, rect.x - (origin.x + origin.w))
                overlap = min(origin.y + origin.h, rect.y + rect.h) - max(origin.y, rect.y)
                centerDist = abs((rect.y + rect.h * 0.5) - originCenterY)
            case .up:
                guard rect.y + rect.h <= origin.y + eps else { continue }
                gap = max(0, origin.y - (rect.y + rect.h))
                overlap = min(origin.x + origin.w, rect.x + rect.w) - max(origin.x, rect.x)
                centerDist = abs((rect.x + rect.w * 0.5) - originCenterX)
            case .down:
                guard rect.y >= origin.y + origin.h - eps else { continue }
                gap = max(0, rect.y - (origin.y + origin.h))
                overlap = min(origin.x + origin.w, rect.x + rect.w) - max(origin.x, rect.x)
                centerDist = abs((rect.x + rect.w * 0.5) - originCenterX)
            }

            let negOverlap = -max(0, overlap)
            let candidate = (id: candidateID, gap: gap, negOverlap: negOverlap, centerDist: centerDist)
            if let current = bestCandidate {
                let gapBetter = candidate.gap + eps < current.gap
                let gapTie = abs(candidate.gap - current.gap) <= eps
                let overlapBetter = candidate.negOverlap + eps < current.negOverlap
                let overlapTie = abs(candidate.negOverlap - current.negOverlap) <= eps
                let distBetter = candidate.centerDist + eps < current.centerDist
                if gapBetter || (gapTie && (overlapBetter || (overlapTie && distBetter))) {
                    bestCandidate = candidate
                }
            } else {
                bestCandidate = candidate
            }
        }

        return bestCandidate?.id
    }

    /// Closes the currently focused pane. Returns `nil` when closing the last pane.
    public func closingFocused() -> SplitTree<PaneID>? {
        closing(focusedPaneID)
    }

    /// Closes the given pane. Returns `nil` when closing the last pane.
    ///
    /// The focus goes to who gets its room. Where several panes do, it goes to the one used last, and `recent` begins with that.
    public func closing(_ paneID: PaneID, recent: [PaneID] = []) -> SplitTree<PaneID>? {
        guard root.contains(paneID) else { return self }
        guard let newRoot = root.removing(paneID).node else { return nil }
        guard paneID == focusedPaneID else { return SplitTree(root: newRoot, focusedPaneID: focusedPaneID) }
        let heirs = root.heirs(of: paneID)
        return SplitTree(root: newRoot, focusedPaneID: recent.first(where: heirs.contains) ?? heirs[0])
    }

    /// Closes all but these. Returns `nil` when none is left.
    func keeping(_ kept: Set<PaneID>, recent: [PaneID]) -> SplitTree<PaneID>? {
        // The focused one last, so that its room goes to somebody who stays.
        let gone = paneIDs.filter { !kept.contains($0) && $0 != focusedPaneID } + (kept.contains(focusedPaneID) ? [] : [focusedPaneID])
        return gone.reduce(self) { $0?.closing($1, recent: recent) }
    }
}
