import AppKit
@testable import Nekox
import XCTest

/// The cat over an agent that sleeps: when it moves, and that it costs nothing when nobody looks.
@MainActor
final class SleepCatTests: XCTestCase {
    @MainActor
    private final class Room {
        var sight = Room.open, isLocked = false, isDark = false, idle = 0.0, reduces = false
        let center = NotificationCenter(), workspace = NotificationCenter(), distributed = NotificationCenter()
        private(set) var watch: CatWatch!
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 800, height: 600), styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        private(set) var tabs: [NSView] = [], covers: [SleepCover] = []

        static var open: WindowSight { .init(isWindowVisible: true, isOcclusionVisible: true, isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false) }

        init(cats: Int = 1, isReal: Bool = false) {
            window.isReleasedWhenClosed = false
            if isReal {
                watch = CatWatch()
            } else {
                let screens = ScreenWatch(workspace: workspace, distributed: distributed, readsLocked: { [unowned self] in isLocked }, readsAsleep: { [unowned self] in isDark })
                screens.recheckDelay = .milliseconds(1)
                watch = CatWatch(center: center, workspace: workspace, screens: screens, sight: { [unowned self] _ in sight })
            }
            watch.idleSeconds = { [unowned self] in idle }
            for i in 0 ..< cats {
                let tab = NSView(frame: NSRect(x: i % 2 * 400, y: i / 2 * 300, width: 400, height: 300)), field = NSTextField(string: "")
                let cover = SleepCover(frame: tab.bounds, watch: watch)
                cover.reducesMotion = { [unowned self] in reduces }
                cover.paint(ThemePresets.crispDark)
                cover.show(.asleep)
                tab.addSubview(field)
                tab.addSubview(cover)
                window.contentView?.addSubview(tab)
                tabs.append(tab)
                covers.append(cover)
            }
        }

        var moving: [Int] { covers.indices.filter { covers[$0].isMoving } }
        func focus(_ i: Int) { window.makeFirstResponder(tabs[i].subviews[0]) }
    }

    private func wait(_ what: String, seconds: Double = 8, line: UInt = #line, _ isDone: () -> Bool) async throws {
        let end = Date.now + seconds
        while !isDone() {
            guard Date.now < end else { return XCTFail("timeout: " + what, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func room(cats: Int = 1, isReal: Bool = false) -> Room {
        let room = Room(cats: cats, isReal: isReal)
        addTeardownBlock { @MainActor in
            room.window.contentView?.subviews.forEach { $0.removeFromSuperview() }
            room.window.orderOut(nil)
        }
        return room
    }

    /// One picture, and none of a movement.
    private func assertRests(_ cover: SleepCover, _ what: String, line: UInt = #line) {
        XCTAssertFalse(cover.isMoving, what, line: line)
        XCTAssertEqual(cover.cat.act, .lies, what, line: line)
        XCTAssertFalse(cover.cat.isAnimated, what, line: line)
        XCTAssertLessThan(cover.cat.bytes, 1_000_000, what, line: line)
        XCTAssertGreaterThan(cover.cat.bytes, 0, what + ": or there is nothing for a moment when it comes back", line: line)
    }

    // MARK: - Nobody looks

    func testItRestsWhenItsWindowCannotBeSeen() async throws {
        let ways: [(String, Notification.Name, Notification.Name, (inout WindowSight) -> Void)] = [
            ("covered", NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeOcclusionStateNotification, { $0.isOcclusionVisible = false }),
            ("minimized", NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, { $0.isMiniaturized = true }),
            ("another Space", NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.activeSpaceDidChangeNotification, { $0.isOnActiveSpace = false }),
            ("app hidden", NSApplication.didHideNotification, NSApplication.didUnhideNotification, { $0.isAppHidden = true }),
        ]
        for (what, name, back, change) in ways {
            let room = room(), cover = room.covers[0]
            func tell(_ name: Notification.Name) { (name == NSWorkspace.activeSpaceDidChangeNotification ? room.workspace : room.center).post(name: name, object: nil) }
            XCTAssertTrue(cover.isMoving, what)
            try await wait("it breathes") { cover.cat.isAnimated }
            change(&room.sight)
            tell(name)
            assertRests(cover, what)
            room.sight = Room.open
            tell(back)
            XCTAssertTrue(cover.isMoving, what)
        }
    }

    func testItRestsWhenTheScreenIsLockedOrOff() async throws {
        let room = room(), cover = room.covers[0]
        try await wait("it breathes") { cover.cat.isAnimated }
        room.isLocked = true
        room.distributed.post(name: .init("com.apple.screenIsLocked"), object: nil)
        assertRests(cover, "locked")
        room.isLocked = false
        room.distributed.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        XCTAssertTrue(cover.isMoving)
        room.isDark = true
        room.workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        assertRests(cover, "off")
        room.isDark = false
        room.workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertTrue(cover.isMoving)
    }

    func testInAnotherTabNoPictureIsLeftAndItIsThereAtOnceWhenTheTabComesBack() async throws {
        let room = room(), cover = room.covers[0]
        try await wait("it breathes") { cover.cat.isAnimated }
        room.tabs[0].isHidden = true
        XCTAssertFalse(cover.isMoving)
        XCTAssertFalse(cover.cat.isAnimated)
        XCTAssertEqual(cover.cat.bytes, 0)
        room.tabs[0].isHidden = false
        XCTAssertGreaterThan(cover.cat.bytes, 0, "before anything is drawn")
        XCTAssertTrue(cover.isMoving)

        room.tabs[0].removeFromSuperview()
        XCTAssertEqual(cover.cat.bytes, 0)
        XCTAssertFalse(cover.isMoving)
        room.window.contentView?.addSubview(room.tabs[0])
        XCTAssertGreaterThan(cover.cat.bytes, 0)
        XCTAssertTrue(cover.isMoving)
    }

    func testItRestsWhileTheUserIsAwayAndGoesOnWithTheFirstKey() async throws {
        let room = room(), cover = room.covers[0]
        room.watch.askAgain = 0.02
        room.idle = 299.9
        room.watch.update()
        XCTAssertTrue(cover.isMoving)
        room.idle = 300
        try await wait("five minutes are over") { !cover.isMoving }
        assertRests(cover, "away")
        room.idle = 0
        try await wait("the user is back") { cover.isMoving }
    }

    /// With a window of the system, and what it says itself. It does not tell a test that another window of the same test covers one.
    func testARealWindowThatIsMinimized() async throws {
        try XCTSkipUnless(ScreenWatch.shared.isOn, "needs a screen")
        let room = room(isReal: true), cover = room.covers[0], window = room.window
        window.level = .floating
        window.orderFrontRegardless()
        try await wait("it is seen") { cover.isMoving }
        XCTAssertFalse(window.isKeyWindow, "the user can work somewhere else meanwhile")
        window.miniaturize(nil)
        try await wait("it is minimized") { !cover.isMoving }
        assertRests(cover, "minimized")
        window.deminiaturize(nil)
        try await wait("it is back") { cover.isMoving }
    }

    // MARK: - One at a time

    func testOnlyTheCatWithTheFocusMoves() {
        let room = room(cats: 4)
        XCTAssertEqual(room.moving.count, 1)
        for i in [2, 0, 3] {
            room.focus(i)
            XCTAssertEqual(room.moving, [i])
        }
        room.window.makeFirstResponder(nil)
        XCTAssertEqual(room.moving, [3], "none has it, so nothing changes")
        for i in 0 ..< 3 { assertRests(room.covers[i], "\(i)") }
        room.tabs[3].isHidden = true
        XCTAssertEqual(room.moving.count, 1)
        room.covers[1].show(.waking)
        XCTAssertEqual(room.moving, [1], "it gets up, and the user waits for that")
        room.focus(2)
        XCTAssertEqual(room.moving, [1], "also when another one has the focus")
        room.covers[2].show(.waking)
        XCTAssertEqual(room.moving, [2])
    }

    func testNothingMovesWhereTheUserWantsThat() {
        let room = room(), cover = room.covers[0]
        for reduces in [true, false] {
            room.reduces = reduces
            for (stage, moves) in [(SleepCover.Stage.asleep, !reduces), (.waking, !reduces), (.cannot, false)] {
                cover.show(stage)
                room.workspace.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
                XCTAssertEqual(cover.isMoving, moves, "\(stage) \(reduces)")
                XCTAssertGreaterThan(cover.cat.bytes, 0)
            }
        }
    }

    // MARK: - What it does

    func testItBreathesAndMakesASmallMovementNowAndThen() async throws {
        let cat = SleepCat()
        var waits: [Double] = [], gestures: [SleepCat.Gesture] = []
        cat.pause = { [unowned cat] seconds in
            waits.append(seconds)
            if let last = cat.lastGesture, waits.count.isMultiple(of: 2) { gestures.append(last) }
            try await Task.sleep(for: .milliseconds(1))
        }
        cat.play(.sleeps, isDark: true)
        try await wait("some of them") { gestures.count >= 40 }
        cat.play(.nothing, isDark: true)
        for (a, b) in zip(gestures, gestures.dropFirst()) { XCTAssertNotEqual(a, b) }
        XCTAssertEqual(Set(gestures).count, SleepCat.Gesture.allCases.count)
        for breath in stride(from: 0, to: waits.count, by: 2) { XCTAssertGreaterThan(waits[breath], 3.5, "no timer that comes often") }
        XCTAssertEqual(cat.bytes, 0)
    }

    func testItGetsUpOnceAndThenWaits() async throws {
        let room = room(), cover = room.covers[0]
        cover.show(.waking)
        XCTAssertEqual(cover.cat.act, .wakes(isUp: false))
        try await wait("it gets up") { cover.cat.isAnimated(as: "nekox.cat.up") }
        room.sight.isOcclusionVisible = false
        room.watch.update()
        XCTAssertEqual(cover.cat.act, .stands)
        XCTAssertFalse(cover.cat.isAnimated)
        room.sight = Room.open
        room.watch.update()
        XCTAssertEqual(cover.cat.act, .wakes(isUp: true), "what was missed is not played later")
        try await wait("it waits") { cover.cat.isAnimated(as: "nekox.cat.loop") }
        XCTAssertFalse(cover.cat.isAnimated(as: "nekox.cat.up"))
    }

    func testWokenInTheMiddleOfAMovementItGetsUp() async throws {
        let room = room(), cover = room.covers[0], cat = cover.cat
        // Without a pause, a breath is followed by a movement at once. After that it waits.
        cat.pause = { [unowned cat] _ in try await Task.sleep(for: cat.lastGesture == nil ? .milliseconds(1) : .seconds(20)) }
        cover.show(.waking)
        cover.show(.asleep)
        try await wait("a small movement") { cat.isAnimated(as: "nekox.cat.gesture") }
        cover.show(.waking)
        try await wait("it gets up") { cat.isAnimated(as: "nekox.cat.up") }
        for key in ["gesture", "rest", "breath"] { XCTAssertFalse(cat.isAnimated(as: "nekox.cat." + key), key) }
    }

    func testCoveredBeforeItsPicturesAreThereItStaysStill() async throws {
        for isHidden in [false, true] {
            let room = room(), cover = room.covers[0]
            cover.show(.waking)
            if isHidden { room.tabs[0].isHidden = true } else {
                room.sight.isOcclusionVisible = false
                room.watch.update()
            }
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertFalse(cover.cat.isAnimated)
            XCTAssertEqual(cover.cat.bytes == 0, isHidden)
        }
    }

    func testInAnotherThemeItMovesOn() async throws {
        let room = room(), cover = room.covers[0]
        try await wait("it breathes") { cover.cat.isAnimated }
        XCTAssertTrue(cover.cat.isDark)
        cover.paint(ThemePresets.crispLight)
        XCTAssertFalse(cover.cat.isDark)
        try await wait("it breathes again") { cover.cat.isAnimated(as: "nekox.cat.breath") }
        cover.show(.waking)
        try await wait("it gets up") { cover.cat.isAnimated(as: "nekox.cat.up") }
        cover.paint(ThemePresets.crispDark)
        XCTAssertTrue(cover.cat.isDark)
        try await wait("it moves again") { cover.cat.isAnimated }
    }

    func testReadyAtOnceNothingComesToTheCatThatLeaves() async throws {
        let room = room(), cover = room.covers[0]
        cover.show(.waking)
        cover.leave()
        XCTAssertFalse(cover.isMoving)
        let end = Date.now + 8
        while cover.superview != nil, .now < end {
            XCTAssertFalse(cover.cat.isAnimated(as: "nekox.cat.up"))
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(cover.superview)

        let hidden = self.room()
        hidden.covers[0].leave()
        hidden.tabs[0].isHidden = true
        XCTAssertEqual(hidden.covers[0].cat.bytes, 0)
        let calm = self.room()
        calm.reduces = true
        calm.covers[0].leave()
        XCTAssertNil(calm.covers[0].superview, "nothing moves there")
    }

    func testNobodyWaitsForTheCatThatLeaves() async throws {
        let room = room(), cover = room.covers[0]
        cover.show(.waking)
        let start = Date.now
        cover.leave()
        XCTAssertNil(cover.hitTest(NSPoint(x: 200, y: 150)), "a click goes to the terminal already")
        try await wait("it is gone") { cover.superview == nil }
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 0.6)
        XCTAssertEqual(cover.cat.bytes, 0)
    }

    func testACatThatNobodyHasIsNotKept() async throws {
        weak var lost: SleepCat?
        do {
            let cat = SleepCat()
            var waits = false
            cat.pause = { _ in
                waits = true
                try await Task.sleep(for: .seconds(20))
            }
            cat.play(.sleeps, isDark: true)
            try await wait("it breathes") { waits }
            lost = cat
        }
        try await wait("it is gone") { lost == nil }
    }

    // MARK: - Pictures

    func testThePicturesAreThere() throws {
        var bytes = 0
        for tone in ["light", "dark"] {
            XCTAssertGreaterThan(try XCTUnwrap(SleepCover.picture("cannot-\(tone)")).width, 400)
            for name in ["sleep", "loop"] + SleepCat.Gesture.allCases.map(\.rawValue) + SleepCat.wakings {
                let film = try XCTUnwrap(CatFilm.load("\(name)-\(tone)"), "\(name)-\(tone)")
                for (track, frames) in film.tracks {
                    XCTAssertEqual(frames.map(\.start), frames.map(\.start).sorted(), "\(name) \(track)")
                    XCTAssertLessThanOrEqual(try XCTUnwrap(frames.last).start, film.lasts)
                    for frame in frames { XCTAssertEqual(CGSize(width: frame.image.width, height: frame.image.height), frame.place.size) }
                }
                let url = try XCTUnwrap(Bundle.main.url(forResource: "\(name)-\(tone)", withExtension: "cat", subdirectory: "Sleep"))
                bytes += try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            }
        }
        XCTAssertLessThan(bytes, 3_000_000)
    }
}
