import AppKit
import SwiftUI
@testable import Nekox
import XCTest

@MainActor
final class SelectionDropTests: XCTestCase {
    private func row(_ index: Int, height: CGFloat = 32) -> CGRect {
        CGRect(x: 14, y: CGFloat(index) * 33, width: 272, height: height)
    }

    /// The parts of a horizontal line through the path that are filled, from left to right.
    private func parts(of path: CGPath, y: CGFloat) -> [ClosedRange<CGFloat>] {
        var parts: [ClosedRange<CGFloat>] = []
        var start: CGFloat?
        for x in stride(from: CGFloat(0), through: 320, by: 0.25) {
            let isIn = path.contains(CGPoint(x: x, y: y), using: .winding)
            if isIn, start == nil { start = x }
            if !isIn, let from = start {
                parts.append(from...x)
                start = nil
            }
        }
        return parts
    }

    /// One bar without a gap. Its ends are as wide as it is, and its sides go in between them.
    private func assertIsOneBar(_ motion: SelectionDropMotion, _ message: String) {
        let path = motion.path, frame = motion.frame
        XCTAssertEqual(path.boundingBox.minX, frame.minX, accuracy: 0.1, message)
        XCTAssertEqual(path.boundingBox.maxX, frame.maxX, accuracy: 0.1, message)
        XCTAssertGreaterThanOrEqual(motion.waist, 0, message)
        XCTAssertLessThanOrEqual(motion.waist, 10, message)
        for y in stride(from: frame.minY + 1, to: frame.maxY - 1, by: 2) {
            let parts = parts(of: path, y: y)
            guard parts.count == 1, let part = parts.first else { return XCTFail("\(message): \(parts.count) parts at \(y)") }
            XCTAssertGreaterThan(part.upperBound - part.lowerBound, frame.width - 21, message)
        }
        for y in [frame.minY + 10, frame.maxY - 10] where frame.height > 20 {
            guard let part = parts(of: path, y: y).first else { return XCTFail(message) }
            XCTAssertEqual(part.upperBound - part.lowerBound, frame.width, accuracy: 1, "\(message): the end is narrower")
        }
    }

    /// The most it was stretched and its widest waist on the way.
    private func move(from start: CGRect, to end: CGRect, limit: Double = 0.45) -> (length: Double, waist: Double) {
        var motion = SelectionDropMotion(at: start)
        XCTAssertTrue(motion.isAt(start))
        var most = (length: 0.0, waist: 0.0)
        var time = 0.0
        while !motion.isAt(end), time < 1 {
            motion.advance(by: 1.0 / 120, to: end)
            time += 1.0 / 120
            most = (max(most.length, motion.frame.height), max(most.waist, motion.waist))
            assertIsOneBar(motion, "\(start.minY) to \(end.minY) after \(time)")
            XCTAssertGreaterThanOrEqual(motion.frame.height, 0.8 * min(start.height, end.height) - 0.01)
            XCTAssertLessThanOrEqual(motion.frame.height, 3.2 * 33 + 0.01)
        }
        XCTAssertLessThan(time, limit)
        return most
    }

    func testAMoveByOneRowHasNoWaistToSpeakOf() {
        for (from, to) in [(5, 6), (6, 5)] {
            let most = move(from: row(from), to: row(to))
            XCTAssertGreaterThan(most.length, 38)
            XCTAssertLessThan(most.waist, 3)
        }
    }

    func testItStretchesAndStaysInOnePieceHoweverFarItGoes() {
        for (from, to) in [(2, 6), (6, 2), (0, 12), (12, 0)] {
            let most = move(from: row(from), to: row(to))
            XCTAssertGreaterThan(most.length, 80)
            XCTAssertEqual(most.waist, 10, accuracy: 1.5)
        }
    }

    func testTheEdgeInFrontGoesFirst() {
        var down = SelectionDropMotion(at: row(4)), up = down
        for _ in 0..<4 {
            down.advance(by: 1.0 / 120, to: row(8))
            up.advance(by: 1.0 / 120, to: row(0))
        }
        XCTAssertGreaterThan(down.frame.maxY - row(4).maxY, 1.8 * (down.frame.minY - row(4).minY))
        XCTAssertGreaterThan(row(4).minY - up.frame.minY, 1.8 * (row(4).maxY - up.frame.maxY))
        XCTAssertEqual(down.head.maxY, down.frame.maxY)
        XCTAssertEqual(up.head.minY, up.frame.minY)
    }

    func testTurnsBackWithoutAJump() {
        var motion = SelectionDropMotion(at: row(2))
        for _ in 0..<8 { motion.advance(by: 1.0 / 120, to: row(6)) }
        for step in 0..<60 {
            let before = motion.frame
            motion.advance(by: 1.0 / 120, to: row(1))
            assertIsOneBar(motion, "back, step \(step)")
            XCTAssertLessThan(abs(motion.frame.minY - before.minY), 25)
            XCTAssertLessThan(abs(motion.frame.maxY - before.maxY), 25)
        }
        XCTAssertTrue(motion.isAt(row(1)))
        XCTAssertFalse(motion.goesDown)
    }

    /// The cursor went far down and one row back, and the bar is still above both.
    func testGoesOnToARowThatIsStillAhead() {
        var motion = SelectionDropMotion(at: row(0))
        motion.advance(by: 1.0 / 120, to: row(10))
        var longest = 0.0
        while !motion.isAt(row(9)), longest < 1000 {
            motion.advance(by: 1.0 / 120, to: row(9))
            if motion.frame.midY < row(8).midY { XCTAssertTrue(motion.goesDown) }
            longest = max(longest, motion.frame.height)
        }
        XCTAssertGreaterThan(longest, 80)
    }

    func testKeepsUpWithAHeldKey() {
        var motion = SelectionDropMotion(at: row(0))
        for index in 1...60 {
            for _ in 0..<2 { motion.advance(by: 0.015, to: row(index)) }
            XCTAssertLessThan(abs(motion.head.midY - row(index).midY), 2.2 * 33)
            assertIsOneBar(motion, "held key at \(index)")
        }
    }

    func testChangesItsWidthAndHeightOnTheWay() {
        let start = row(2), end = CGRect(x: 40, y: 180, width: 240, height: 24)
        var motion = SelectionDropMotion(at: start)
        var last = start
        for step in 0..<60 {
            motion.advance(by: 1.0 / 120, to: end)
            assertIsOneBar(motion, "step \(step)")
            XCTAssertLessThan(abs(motion.frame.minX - last.minX), 5)
            XCTAssertLessThan(abs(motion.frame.maxX - last.maxX), 5)
            XCTAssertGreaterThanOrEqual(motion.frame.minX, last.minX - 0.01)
            last = motion.frame
        }
        XCTAssertTrue(motion.isAt(end))
        let box = motion.path.boundingBox
        XCTAssertEqual(box.minX, 40, accuracy: 0.5)
        XCTAssertEqual(box.maxX, 280, accuracy: 0.5)
        XCTAssertEqual(box.height, 24, accuracy: 1)
    }
}
