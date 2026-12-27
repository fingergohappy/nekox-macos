import AppKit
@testable import Nekox
import XCTest

@MainActor
final class SelectionDropTests: XCTestCase {
    private let step = 1.0 / 240

    private func row(_ index: Int) -> CGRect { CGRect(x: 14, y: CGFloat(index) * 33, width: 272, height: 32) }

    /// Looks at it all the time while it goes from row to row, one of them every `pause` seconds, and until it is there.
    private func go(over rows: [Int], every pause: Double = 0, look: (_ frame: CGRect, _ goal: CGRect, _ time: Double) -> Void) -> SelectionDropMotion {
        var motion = SelectionDropMotion(at: row(rows[0]), time: 0)
        for (index, next) in rows.dropFirst().enumerated() {
            let start = Double(index) * pause
            motion.move(to: row(next), at: start)
            let end = index == rows.count - 2 ? motion.arrival : start + pause
            for time in stride(from: start, through: end, by: step) { look(motion.frame(at: time), row(next), time - start) }
        }
        return motion
    }

    func testTheEdgeInFrontGoesFirstAndItArrivesInTime() {
        for (from, to) in [(5, 6), (6, 5), (2, 6), (6, 2), (0, 14), (14, 0)] {
            var longest = 0.0
            let motion = go(over: [from, to]) { frame, _, time in
                longest = max(longest, frame.height)
                XCTAssertGreaterThan(frame.height, 31, "\(from) to \(to) at \(time)")
                XCTAssertEqual(frame.width, 272, accuracy: 0.01)
                guard time > step, time < 0.05 else { return }
                let (top, bottom) = (abs(frame.minY - row(from).minY), abs(frame.maxY - row(from).maxY))
                XCTAssertGreaterThan(max(top, bottom), 1.3 * min(top, bottom), "\(from) to \(to) at \(time)")
                XCTAssertEqual(bottom > top, to > from)
            }
            let way = abs(CGFloat(to - from)) * 33
            XCTAssertGreaterThan(longest, 32 + min(way, 132) * 0.3, "\(from) to \(to)")
            XCTAssertLessThan(longest, 4 * 33, "\(from) to \(to)")
            XCTAssertLessThan(motion.arrival, 0.35)
            let end = motion.frame(at: motion.arrival)
            XCTAssertEqual(end.minY, row(to).minY, accuracy: 1.5)
            XCTAssertEqual(end.maxY, row(to).maxY, accuracy: 1.5)
        }
    }

    /// On from the place and the speed it has.
    func testTurnsWithoutAJump() {
        for (rows, pause) in [([2, 6, 1], 0.04), ([0, 1, 0, 1, 0, 1, 0], 0.05), ([4, 5, 6, 5, 4, 12, 3], 0.09), ([0, 1, 0], 0.0001)] {
            var last: CGRect?, lastStep = CGVector.zero
            _ = go(over: rows, every: pause) { frame, _, time in
                XCTAssertGreaterThan(frame.height, 25, "\(rows)")
                if let last, time > 0 {
                    let new = CGVector(dx: frame.minY - last.minY, dy: frame.maxY - last.maxY)
                    // The hardest spring on the longest way changes the step by that much.
                    XCTAssertLessThan(abs(new.dx - lastStep.dx), 9, "\(rows)")
                    XCTAssertLessThan(abs(new.dy - lastStep.dy), 9, "\(rows)")
                    lastStep = new
                } else if let last {
                    XCTAssertLessThan(abs(frame.minY - last.minY), 25, "\(rows)")
                }
                last = frame
            }
        }
        // The same moment, before and after.
        var motion = SelectionDropMotion(at: row(0), time: 0)
        motion.move(to: row(7), at: 0)
        let before = motion.frame(at: 0.07)
        motion.move(to: row(1), at: 0.07)
        XCTAssertEqual(motion.frame(at: 0.07).minY, before.minY, accuracy: 0.001)
        XCTAssertEqual(motion.frame(at: 0.07).maxY, before.maxY, accuracy: 0.001)
    }

    func testKeepsUpWithAHeldKey() {
        var lag: [Int: Double] = [:]
        _ = go(over: Array(0 ... 60), every: 0.03) { frame, goal, time in
            let index = Int(goal.minY / 33)
            lag[index] = max(lag[index] ?? 0, goal.maxY - frame.maxY)
            XCTAssertLessThan(frame.height, 3 * 33)
        }
        XCTAssertLessThan(lag.values.max()!, 2.1 * 33)
        XCTAssertEqual(lag[59]!, lag[10]!, accuracy: 1, "it falls behind no further")
    }

    private func makeView() -> SelectionDropView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = SelectionDropView(frame: NSRect(x: 0, y: 0, width: 300, height: 700))
        view.isEnabled = { true }
        view.movesUnseen = true
        window.contentView = view
        window.orderFront(nil)
        addTeardownBlock { @MainActor in window.close() }
        CATransaction.flush()
        return view
    }

    /// The system plays it: the layer is where the motion says, also right after a turn and while the main thread does nothing for it.
    func testTheSystemPlaysTheSameWay() throws {
        let view = makeView()
        var place = row(2), last = CGRect.zero
        for (next, pause) in [(8, 0.06), (3, 0.05), (4, 0.03), (3, 0.021), (12, 0.2), (0, 0.045), (1, 0.4)] {
            XCTAssertTrue(view.move(from: place, to: row(next), scrollingAbove: nil))
            CATransaction.flush()
            place = row(next)
            let end = CACurrentMediaTime() + pause
            while CACurrentMediaTime() < end {
                // No run loop, so nothing of this app moves it.
                usleep(2000)
                // Its time stands still within a transaction.
                CATransaction.flush()
                let motion = try XCTUnwrap(view.motion)
                let before = motion.frame(at: CACurrentMediaTime())
                let shown = try XCTUnwrap(view.bar.presentation())
                let after = motion.frame(at: CACurrentMediaTime())
                let frame = CGRect(origin: shown.position, size: shown.bounds.size)
                for edge in [\CGRect.minY, \.maxY, \.minX, \.maxX] {
                    XCTAssertGreaterThan(frame[keyPath: edge], min(before[keyPath: edge], after[keyPath: edge]) - 2, "to \(next)")
                    XCTAssertLessThan(frame[keyPath: edge], max(before[keyPath: edge], after[keyPath: edge]) + 2, "to \(next)")
                }
                if CACurrentMediaTime() < motion.arrival { XCTAssertNotEqual(frame, last, "to \(next)") }
                last = frame
            }
        }
        XCTAssertTrue(view.bar.animationKeys()?.allSatisfy { view.bar.animation(forKey: $0) is CASpringAnimation } ?? true)
        XCTAssertLessThanOrEqual(view.bar.animationKeys()?.count ?? 0, 6, "the old ones are gone")
    }

    /// It was on its way with great speed just where it has to go now.
    func testGoesOnThroughItsGoal() throws {
        let view = makeView()
        XCTAssertTrue(view.move(from: row(0), to: row(9), scrollingAbove: nil))
        CATransaction.flush()
        usleep(40000)
        let place = try XCTUnwrap(view.motion).frame(at: CACurrentMediaTime())
        XCTAssertTrue(view.move(from: place, to: CGRect(x: 14, y: place.minY, width: 272, height: 32), scrollingAbove: nil))
        CATransaction.flush()
        for _ in 0 ..< 20 {
            usleep(5000)
            CATransaction.flush()
            let frame = try XCTUnwrap(view.motion).frame(at: CACurrentMediaTime())
            let shown = try XCTUnwrap(view.bar.presentation())
            XCTAssertEqual(shown.position.y, frame.minY, accuracy: 6)
            XCTAssertEqual(shown.bounds.height, frame.height, accuracy: 6)
        }
    }

    func testChangesItsWidthAndHeightOnTheWay() {
        let end = CGRect(x: 40, y: 180, width: 240, height: 24)
        var motion = SelectionDropMotion(at: row(2), time: 0)
        motion.move(to: end, at: 0)
        XCTAssertEqual(motion.frame(at: 0), row(2))
        for time in stride(from: 0, to: 0.4, by: step) {
            let frame = motion.frame(at: time)
            XCTAssertGreaterThan(frame.minX, 13.9)
            XCTAssertLessThan(frame.minX, 40.5)
            XCTAssertLessThan(frame.maxX, 286.1)
        }
        // The list gets wider meanwhile: what is left of the way stays the same.
        let before = motion.frame(at: 0.05)
        motion.follow(to: CGRect(x: 40, y: 180, width: 300, height: 24))
        XCTAssertEqual(motion.frame(at: 0.05).maxX, before.maxX + 60, accuracy: 0.001)
        XCTAssertEqual(motion.frame(at: 0.05).minY, before.minY, accuracy: 0.001)
        XCTAssertEqual(motion.frame(at: 0.6).maxX, 340, accuracy: 0.5)
    }
}
