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
}
