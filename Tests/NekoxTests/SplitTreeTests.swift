@testable import Nekox
import XCTest

final class SplitTreeTests: XCTestCase {
    func testSinglePaneTreeBasics() {
        let tree = SplitTree(rootPaneID: "a")
        XCTAssertEqual(tree.paneIDs, ["a"])
        XCTAssertEqual(tree.paneCount, 1)
        XCTAssertFalse(tree.isSplit)
        XCTAssertEqual(tree.focusedPaneID, "a")
        XCTAssertNil(tree.closingFocused())
    }

    func testHorizontalAndVerticalSplits() {
        var tree = SplitTree(rootPaneID: "a")
        tree = tree.splittingFocused(axis: .horizontal, newPaneID: "b")
        XCTAssertTrue(tree.isSplit)
        XCTAssertEqual(tree.paneIDs, ["a", "b"])
        XCTAssertEqual(tree.focusedPaneID, "b")

        tree = tree.splittingFocused(axis: .vertical, newPaneID: "c")
        XCTAssertEqual(tree.paneIDs, ["a", "b", "c"])
        XCTAssertEqual(tree.paneCount, 3)
        XCTAssertEqual(tree.focusedPaneID, "c")

        guard case let .split(rootAxis, _, first, second) = tree.root else {
            return XCTFail("Expected root split")
        }
        XCTAssertEqual(rootAxis, .horizontal)
        XCTAssertEqual(first, .leaf("a"))
        guard case let .split(nestedAxis, _, nestedFirst, nestedSecond) = second else {
            return XCTFail("Expected nested split")
        }
        XCTAssertEqual(nestedAxis, .vertical)
        XCTAssertEqual(nestedFirst, .leaf("b"))
        XCTAssertEqual(nestedSecond, .leaf("c"))
    }

    func testFocusNavigationAndDirectFocus() {
        let tree = SplitTree(rootPaneID: "a")
            .splittingFocused(axis: .horizontal, newPaneID: "b")
            .splittingFocused(axis: .vertical, newPaneID: "c")

        XCTAssertEqual(tree.focusedPaneID, "c")
        XCTAssertEqual(tree.movingFocus(.next).focusedPaneID, "a")
        XCTAssertEqual(tree.movingFocus(.previous).focusedPaneID, "b")
        XCTAssertEqual(tree.focusing("a").focusedPaneID, "a")
        // Unknown pane ID is ignored.
        XCTAssertEqual(tree.focusing("missing").focusedPaneID, "c")
    }

    func testClosingFocusedAndUnfocusedPanes() {
        let tree = SplitTree(rootPaneID: "a")
            .splittingFocused(axis: .horizontal, newPaneID: "b")
            .splittingFocused(axis: .vertical, newPaneID: "c")

        // Close unfocused pane preserves focus.
        let withoutA = tree.closing("a")
        XCTAssertEqual(withoutA?.paneIDs, ["b", "c"])
        XCTAssertEqual(withoutA?.focusedPaneID, "c")

        // Close focused pane shifts focus to neighbor.
        let withoutC = withoutA?.closingFocused()
        XCTAssertEqual(withoutC?.paneIDs, ["b"])
        XCTAssertEqual(withoutC?.focusedPaneID, "b")
        XCTAssertEqual(withoutC?.isSplit, false)

        // Closing final pane returns nil so the tab closes.
        XCTAssertNil(withoutC?.closingFocused())
    }

    func testNeighborPaneGeometry() {
        // Single pane has no neighbors.
        let single = SplitTree(rootPaneID: "only")
        XCTAssertNil(single.neighborPane(in: .left))
        XCTAssertNil(single.neighborPane(in: .right))
        XCTAssertNil(single.neighborPane(in: .up))
        XCTAssertNil(single.neighborPane(in: .down))

        // 2-pane horizontal: [ a | b ]
        let horiz = SplitTree(rootPaneID: "a")
            .splittingFocused(axis: .horizontal, newPaneID: "b")
        XCTAssertEqual(horiz.neighborPane(in: .left), "a")
        XCTAssertNil(horiz.neighborPane(in: .right))
        XCTAssertNil(horiz.neighborPane(in: .up))
        XCTAssertNil(horiz.neighborPane(in: .down))
        XCTAssertEqual(horiz.focusing("a").neighborPane(in: .right), "b")

        // 2-pane vertical: [ a / b ]
        let vert = SplitTree(rootPaneID: "a")
            .splittingFocused(axis: .vertical, newPaneID: "b")
        XCTAssertEqual(vert.neighborPane(in: .up), "a")
        XCTAssertNil(vert.neighborPane(in: .down))
        XCTAssertEqual(vert.focusing("a").neighborPane(in: .down), "b")

        // Nested 3-pane: [ a | (b / c) ]
        let three = SplitTree(rootPaneID: "a")
            .splittingFocused(axis: .horizontal, newPaneID: "b")
            .splittingFocused(axis: .vertical, newPaneID: "c")
        XCTAssertEqual(three.focusing("c").neighborPane(in: .up), "b")
        XCTAssertEqual(three.focusing("c").neighborPane(in: .left), "a")
        XCTAssertEqual(three.focusing("b").neighborPane(in: .down), "c")
        XCTAssertEqual(three.focusing("b").neighborPane(in: .left), "a")
        XCTAssertNotNil(three.focusing("a").neighborPane(in: .right))

        // 4-pane grid: [ (a / c) | (b / d) ]
        let four = SplitTree(rootPaneID: "a")
            .splittingFocused(axis: .horizontal, newPaneID: "b")
            .splittingFocused(axis: .vertical, newPaneID: "d")
            .focusing("a")
            .splittingFocused(axis: .vertical, newPaneID: "c")
        XCTAssertEqual(four.focusing("a").neighborPane(in: .right), "b")
        XCTAssertEqual(four.focusing("a").neighborPane(in: .down), "c")
        XCTAssertEqual(four.focusing("c").neighborPane(in: .right), "d")
        XCTAssertEqual(four.focusing("c").neighborPane(in: .up), "a")
        XCTAssertEqual(four.focusing("d").neighborPane(in: .left), "c")
        XCTAssertEqual(four.focusing("d").neighborPane(in: .up), "b")
        XCTAssertEqual(four.focusing("b").neighborPane(in: .left), "a")
        XCTAssertEqual(four.focusing("b").neighborPane(in: .down), "d")
    }

    func testDirectionalDockSplitsAndMap() {
        let base = SplitTree(rootPaneID: "center")

        let left = base.splittingFocused(position: .left, newPaneID: "l")
        XCTAssertEqual(left.paneIDs, ["l", "center"])
        XCTAssertEqual(left.focusedPaneID, "l")
        XCTAssertEqual(left.neighborPane(in: .right), "center")

        let right = base.splittingFocused(position: .right, newPaneID: "r")
        XCTAssertEqual(right.paneIDs, ["center", "r"])
        XCTAssertEqual(right.focusedPaneID, "r")
        XCTAssertEqual(right.neighborPane(in: .left), "center")

        let top = base.splittingFocused(position: .top, newPaneID: "t")
        XCTAssertEqual(top.paneIDs, ["t", "center"])
        XCTAssertEqual(top.focusedPaneID, "t")
        XCTAssertEqual(top.neighborPane(in: .down), "center")

        let bottom = base.splittingFocused(position: .bottom, newPaneID: "b")
        XCTAssertEqual(bottom.paneIDs, ["center", "b"])
        XCTAssertEqual(bottom.focusedPaneID, "b")
        XCTAssertEqual(bottom.neighborPane(in: .up), "center")

        let mapped = right.root.map { id -> Int? in
            id == "center" ? 1 : (id == "r" ? 2 : nil)
        }
        XCTAssertEqual(mapped?.paneIDs, [1, 2])
    }
}
