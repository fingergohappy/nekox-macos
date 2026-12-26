import AppKit
import SwiftUI
@testable import Nekox
import XCTest

@MainActor
final class SelectionDropTests: XCTestCase {
    private func row(_ index: Int, height: CGFloat = 32) -> CGRect {
        CGRect(x: 14, y: CGFloat(index) * 33, width: 272, height: height)
    }

    /// Whether two points are in the same connected part of the path, going straight down between them.
    private func isFilled(_ path: CGPath, x: CGFloat, from top: CGFloat, to bottom: CGFloat) -> Bool {
        stride(from: min(top, bottom), through: max(top, bottom), by: 1).allSatisfy { path.contains(CGPoint(x: x, y: $0), using: .winding) }
    }

    func testTheTailFollowsOnANeck() {
        for (from, to) in [(5, 6), (6, 5), (2, 5), (5, 2)] {
            var motion = SelectionDropMotion(at: row(from))
            XCTAssertTrue(motion.isAt(row(from)))
            var stretched = 0.0
            var time = 0.0
            while !motion.isAt(row(to)), time < 1 {
                motion.advance(by: 1.0 / 120, to: row(to))
                time += 1.0 / 120
                stretched = max(stretched, abs(motion.headY - motion.tailY))
                XCTAssertFalse(motion.isTorn)
                // No hole where the parts overlap, and no gap between them.
                XCTAssertTrue(isFilled(motion.path, x: 150, from: motion.headY, to: motion.tailY), "\(from) \(to) \(time)")
                XCTAssertFalse(motion.path.boundingBox.isNull)
            }
            XCTAssertGreaterThan(stretched, 8)
            XCTAssertLessThan(time, 0.45)
        }
    }

    func testTearsWhenItGoesFar() {
        var motion = SelectionDropMotion(at: row(0))
        var torn = 0
        for _ in 0..<20 {
            motion.advance(by: 1.0 / 60, to: row(12))
            guard motion.isTorn else { continue }
            torn += 1
            XCTAssertFalse(isFilled(motion.path, x: 150, from: motion.headY, to: 16))
        }
        XCTAssertGreaterThan(torn, 5)
        for _ in 0..<40 { motion.advance(by: 1.0 / 60, to: row(12)) }
        XCTAssertTrue(motion.isAt(row(12)))
        XCTAssertFalse(motion.isTorn)
    }

    func testKeepsUpWithAHeldKey() {
        var motion = SelectionDropMotion(at: row(0))
        for index in 1...60 {
            for _ in 0..<2 { motion.advance(by: 0.015, to: row(index)) }
            XCTAssertLessThan(abs(motion.headY - row(index).midY), 2.2 * 33)
        }
        // A row of another height and indent.
        let last = CGRect(x: 40, y: 2100, width: 240, height: 24)
        for _ in 0..<60 { motion.advance(by: 0.015, to: last) }
        XCTAssertEqual(motion.path.boundingBox.minX, 40, accuracy: 1.5)
        XCTAssertEqual(motion.path.boundingBox.height, 24, accuracy: 2)
    }
}
