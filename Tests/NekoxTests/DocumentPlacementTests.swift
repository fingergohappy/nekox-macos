@testable import Nekox
import XCTest

final class DocumentPlacementTests: XCTestCase {
    private let left = NSRect(x: 0, y: 64, width: 1920, height: 986)
    private let right = NSRect(x: 1920, y: -72, width: 2048, height: 1152)
    private let main = NSRect(x: 290, y: 187, width: 1340, height: 822)
    private let centred = NSRect(x: 510, y: 109, width: 900, height: 926)

    func testItGoesToTheScreenWithoutTheMainWindow() {
        let frame = DocumentPlacement.frame(wanted: centred, main: main, screens: [left, right])
        XCTAssertTrue(right.contains(frame))
        XCTAssertEqual(frame.size, NSSize(width: 900, height: 1000))
        XCTAssertEqual(frame.midX, right.midX, accuracy: 1)
    }

    func testItStaysWhereTheUserPutItIfItCoversNothing() {
        let own = NSRect(x: 2000, y: 0, width: 700, height: 800)
        XCTAssertEqual(DocumentPlacement.frame(wanted: own, main: main, screens: [left, right]), own)
        let beside = NSRect(x: main.maxX, y: 187, width: 420, height: 800)
        XCTAssertEqual(DocumentPlacement.frame(wanted: beside, main: main, screens: [left]), beside)
    }

    func testOnOneScreenItTakesTheWiderSide() {
        let atLeft = NSRect(x: 0, y: 64, width: 1200, height: 986), atRight = NSRect(x: 700, y: 300, width: 1220, height: 700)
        for main in [atLeft, atRight] {
            let frame = DocumentPlacement.frame(wanted: centred, main: main, screens: [left])
            XCTAssertTrue(left.contains(frame), "\(frame)")
            XCTAssertTrue(frame.intersection(main).isEmpty, "\(frame)")
            XCTAssertGreaterThan(frame.width, 600)
        }
    }

    func testWithoutRoomItStays() {
        XCTAssertEqual(DocumentPlacement.frame(wanted: centred, main: main, screens: [left]), centred)
        XCTAssertEqual(DocumentPlacement.frame(wanted: centred, main: left, screens: [left]), centred)
    }
}
