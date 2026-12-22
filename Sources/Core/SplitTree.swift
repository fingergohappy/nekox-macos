import Foundation

public enum SplitAxis: String, Sendable, Equatable, Codable {
    /// Side-by-side left | right split (`⌘D`).
    case horizontal
    /// Stacked top / bottom split (`⌘⇧D`).
    case vertical
}

public enum SplitDirection: Sendable, Equatable {
    case next
    case previous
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

    fileprivate func splitting(
        target: PaneID,
        axis: SplitAxis,
        newPaneID: PaneID,
        ratio: Double
    ) -> (node: SplitNode<PaneID>, didSplit: Bool) {
        switch self {
        case let .leaf(id):
            if id == target {
                let clamped = min(max(ratio, 0.15), 0.85)
                return (.split(axis: axis, ratio: clamped, first: .leaf(id), second: .leaf(newPaneID)), true)
            }
            return (self, false)

        case let .split(existingAxis, existingRatio, first, second):
            let left = first.splitting(target: target, axis: axis, newPaneID: newPaneID, ratio: ratio)
            if left.didSplit {
                return (.split(axis: existingAxis, ratio: existingRatio, first: left.node, second: second), true)
            }
            let right = second.splitting(target: target, axis: axis, newPaneID: newPaneID, ratio: ratio)
            if right.didSplit {
                return (.split(axis: existingAxis, ratio: existingRatio, first: first, second: right.node), true)
            }
            return (self, false)
        }
    }

    fileprivate func removing(_ target: PaneID) -> (node: SplitNode<PaneID>?, didRemove: Bool) {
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

    /// Closes the currently focused pane. Returns `nil` when closing the last pane.
    public func closingFocused() -> SplitTree<PaneID>? {
        closing(focusedPaneID)
    }

    /// Closes the given pane. Returns `nil` when closing the last pane.
    public func closing(_ paneID: PaneID) -> SplitTree<PaneID>? {
        let previousOrder = paneIDs
        guard let removedIndex = previousOrder.firstIndex(of: paneID) else {
            return self
        }
        let result = root.removing(paneID)
        guard result.didRemove else {
            return self
        }
        guard let newRoot = result.node else {
            return nil
        }
        if paneID != focusedPaneID {
            return SplitTree(root: newRoot, focusedPaneID: focusedPaneID)
        }
        let newOrder = newRoot.paneIDs
        let fallbackIndex = min(removedIndex, newOrder.count - 1)
        return SplitTree(root: newRoot, focusedPaneID: newOrder[max(0, fallbackIndex)])
    }
}
