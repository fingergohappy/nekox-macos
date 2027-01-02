import AppKit
import GhosttyTerminal
import ImageIO
@testable import Nekox
import SwiftUI
import XCTest

/// The character of a tab, which is in the corner until the user puts it somewhere else.
final class CornerTests: SplitTestCase {
    private var folder = URL(filePath: "/")
    private var defaults = UserDefaults.standard
    private let suite = "nekox-corner-\(UUID().uuidString)"

    override func setUp() async throws {
        try await super.setUp()
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox-corner-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        for (name, color) in [("awake", NSColor.gray), ("work", .blue), ("ask", .orange), ("done", .green)] { try put(color, "\(name).png") }
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func put(_ color: NSColor, _ name: String, in family: String = "claude") throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        // Nothing is drawn in the quarter at the lower left.
        NSRect(x: 0, y: 100, width: 200, height: 100).fill()
        NSRect(x: 100, y: 0, width: 100, height: 200).fill()
        let place = folder.appending(path: "s/\(family)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: place.appending(path: name))
        try Data("{}".utf8).write(to: folder.appending(path: "s/skin.json"))
    }

    private func character() throws -> Skin.Character { try XCTUnwrap(SkinFolder(folder).skin("s")?.character(for: .claude)) }

    private func picture(_ file: URL) async throws -> CornerPicture {
        let found = await SkinDecoder.corner.picture(file, height: 144)
        return try XCTUnwrap(found)
    }

    private let tab = UUID()

    private func agent(_ mood: Skin.Mood, turns: [String: UInt64] = ["k": 1], key: String = "k") throws -> CornerCharacter.Agent {
        .init(tab: tab, key: key, mood: mood, turns: turns, character: try character())
    }

    private func stage(_ rig: Rig) throws -> (view: NSView, cards: [PaneCard]) {
        func all(_ view: NSView) -> [PaneCard] { (view as? PaneCard).map { [$0] } ?? view.subviews.filter { !$0.isHidden }.flatMap(all) }
        let cards = all(rig.stage.view)
        var host = try XCTUnwrap(cards.first) as NSView
        while let next = host.superview, next !== rig.stage.view { host = next }
        return (host, cards)
    }

    private let quick = CornerCharacter.Times(settle: .milliseconds(150), done: .milliseconds(400), look: .milliseconds(50), rest: .zero, clear: .milliseconds(200))

    private func make() -> CornerCharacter {
        let corner = CornerCharacter(defaults: defaults)
        corner.isSeen = { _ in true }
        corner.idleSeconds = { 0 }
        corner.times = quick
        UserActivity.forget()
        return corner
    }

    private func item(_ id: String, _ provider: AgentProvider, _ state: AgentState = .idle, started: Double? = 0, model: String = "") -> AgentItem {
        var pane = PaneInfo(hostID: "host-\(id)", hostLabel: "mac", paneID: id, session: "main", windowName: "w", cwd: "/tmp", backendKind: .native, windowID: "w-\(id)")
        pane.startedAt = started.map { Date(timeIntervalSince1970: $0) }
        var item = AgentItem(key: "host-\(id):\(id)", pane: pane, provider: provider, state: state, displayName: id)
        item.model = model
        return item
    }

    /// A tab with Claude Code and the character of the test.
    private func start(_ first: AgentItem) async throws -> Rig {
        for (family, color) in [("gpt", NSColor.cyan), ("gemini", .magenta)] { try put(color, "awake.png", in: family) }
        let rig = try Rig(plan: .init(program: .blank), item: first)
        rig.stage.cornerDefaults = defaults
        rig.main.skins = SkinFolder(folder)
        (rig.main.appState.config.skin, rig.main.appState.config.cornerCharacter) = ("s", true)
        rig.main.showCorner()
        rig.stage.corner?.times = quick
        rig.stage.corner?.idleSeconds = { 0 }
        UserActivity.forget()
        try await wait("the skin") { rig.stage.cornerLook?.skin.id == "s" }
        return rig
    }

    private func set(_ item: AgentItem, in rig: Rig) {
        rig.slot(item.displayName).updateMetadata(from: item)
        rig.stage.refreshTabBar()
    }

    func testTheStateOfAnAgentIsTheOneOfItsDot() {
        func mood(_ state: AgentState, unread: Bool = false) -> Skin.Mood {
            Skin.Mood(of: AgentItem(key: "k", pane: PaneInfo(hostID: "h", hostLabel: "h", paneID: "p", session: "s", windowName: "w", cwd: "/", backendKind: .native), provider: .pi, state: state, unreadDone: unread))
        }
        XCTAssertEqual([mood(.waiting), mood(.running, unread: true), mood(.done), mood(.idle, unread: true), mood(.idle)], [.ask, .work, .done, .done, .awake])
    }

    func testTheModelThatAxonNamesCountsBeforeTheProgram() {
        func family(_ provider: AgentProvider, _ model: String) -> ModelFamily? {
            var item = AgentItem(key: "k", pane: PaneInfo(hostID: "h", hostLabel: "h", paneID: "p", session: "s", windowName: "w", cwd: "/", backendKind: .native), provider: provider, state: .idle)
            item.model = model
            return ModelFamily(running: item)
        }
        XCTAssertEqual(family(.claude, ""), .claude)
        XCTAssertEqual(family(.codex, ""), .gpt)
        XCTAssertNil(family(.pi, ""))
        XCTAssertEqual(family(.pi, "google/gemini-4-neon"), .gemini)
        XCTAssertEqual(family(.claude, "deepseek-chat"), .deepseek)
        XCTAssertNil(family(.claude, "llama-4"))
    }

    func testTheCatIsThereWithoutASkin() throws {
        let cat = try XCTUnwrap(Skin.Character.cat)
        for mood in [Skin.Mood.awake, .work, .ask, .done] {
            let files = cat.pictures(for: mood)
            XCTAssertEqual(files.count, 1)
            XCTAssertNotEqual(files, [cat.awake])
            XCTAssertNotNil(SkinPicture(files[0])?.frame(height: 144), "\(mood)")
        }
    }

    func testWhatTheUserHasToDoComesFirst() {
        func mood(_ states: AgentState...) -> Skin.Mood { Skin.Mood(ofAll: states.map { item("p", .claude, $0) }) }
        XCTAssertEqual(mood(.idle, .done, .running, .waiting), .ask)
        XCTAssertEqual(mood(.done, .running, .idle), .work)
        XCTAssertEqual(mood(.idle, .done), .done)
        XCTAssertEqual(mood(.idle, .idle), .awake)
        XCTAssertEqual(mood(), .awake)
    }

    func testTextCountsOnlyBelowIt() {
        // Ten columns and ten rows of 10 points.
        func isText(_ rows: [String], _ x: CGFloat = 80, _ y: CGFloat = 0) -> Bool {
            CornerCharacter.isText(
                (rows + Array(repeating: "", count: 10 - rows.count)).joined(separator: "\n"), in: NSRect(x: x, y: y, width: 20, height: 20), of: NSSize(width: 100, height: 100), columns: 10
            )
        }
        XCTAssertFalse(isText([]))
        XCTAssertFalse(isText(["12345678", "12345678  "]))
        XCTAssertTrue(isText(["123456789"]))
        XCTAssertTrue(isText(["", "         x"]))
        XCTAssertFalse(isText(["", "", "1234567890"]))
        // Wide characters take two, and marks take none.
        XCTAssertFalse(isText(["中文中文"]))
        XCTAssertTrue(isText(["中文中文中"]))
        XCTAssertFalse(isText(["e\u{301}e\u{301}e\u{301}e\u{301}e\u{301}"]))
        // In the middle.
        XCTAssertTrue(isText(["", "", "", "    x"], 40, 30))
        XCTAssertFalse(isText(["1234567890", "", "", "1234  7890", "1234  7890", "1234567890"], 40, 30))
        XCTAssertFalse(CornerCharacter.isText("123", in: NSRect(x: 80, y: 0, width: 20, height: 20), of: NSSize(width: 100, height: 100), columns: 0))
    }

    func testThePlaceIsAPartOfTheWindowAndNeverOutside() {
        let area = NSRect(x: 6, y: 6, width: 1000, height: 600)
        XCTAssertEqual(CornerSpot.usual.frame(in: area), NSRect(x: 924, y: 524, width: 72, height: 72))
        let middle = CornerSpot(of: NSRect(x: 400, y: 300, width: 72, height: 72), in: area)
        XCTAssertEqual(middle.frame(in: area).origin, NSPoint(x: 400, y: 300))
        for size in [NSSize(width: 400, height: 250), NSSize(width: 2400, height: 1400), NSSize(width: 60, height: 40)] {
            let other = NSRect(origin: area.origin, size: size)
            for spot in [middle, .usual, CornerSpot(x: 0, y: 1)] {
                let frame = spot.frame(in: other)
                if size.width > 100 { XCTAssertTrue(other.contains(frame), "\(spot) \(size)") } else { XCTAssertEqual(frame.minX, other.minX + 10) }
            }
        }
        // Near an edge, and a little outside.
        XCTAssertEqual(CornerSpot(of: NSRect(x: 30, y: 20, width: 72, height: 72), in: area), CornerSpot(x: 0, y: 1))
        XCTAssertEqual(CornerSpot(of: NSRect(x: 932, y: 530, width: 72, height: 72), in: area), .usual)
        XCTAssertEqual(CornerSpot(of: NSRect(x: 30, y: 300, width: 72, height: 72), in: area).x, 0)

        CornerSpot(x: 0.25, y: 0.5).write(defaults)
        XCTAssertEqual(CornerSpot.read(defaults), CornerSpot(x: 0.25, y: 0.5))
        defaults.set([7.0, -3.0], forKey: "nekox.corner.v1")
        XCTAssertEqual(CornerSpot.read(defaults), CornerSpot(x: 1, y: 0))
        defaults.set(["x"], forKey: "nekox.corner.v1")
        XCTAssertEqual(CornerSpot.read(defaults), .usual)
    }

    func testItMovesOnceWhenTheStateChangesAndNotForAMoment() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        let (stage, cards) = try stage(rig), corner = make()
        func show(_ agent: CornerCharacter.Agent?, mayMove: Bool = true, isCovered: Bool = false) {
            corner.show(agent, over: cards, in: stage, mayMove: mayMove) { _ in isCovered }
        }
        try show(agent(.awake))
        try await wait("the first picture") { corner.shown?.mood == .awake }
        XCTAssertEqual(corner.moves, 0)
        XCTAssertEqual(corner.view.frame.size, NSSize(width: 72, height: 72))
        XCTAssertEqual(corner.view.image?.height, 72 * Int(stage.window?.backingScaleFactor ?? 2))

        // Back again at once.
        try show(agent(.work))
        try show(agent(.awake))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(corner.shown?.mood, .awake)
        XCTAssertEqual(corner.moves, 0)

        try show(agent(.work))
        try await wait("work") { corner.shown?.mood == .work }
        // The same again is nothing new.
        try show(agent(.work))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(corner.moves, 1)

        // The user looks on, so the turn that has ended counts as read at once.
        try show(agent(.awake, turns: ["k": 2]))
        try await wait("done") { corner.shown?.mood == .done }
        try show(agent(.awake, turns: ["k": 2]))
        try await wait("awake again") { corner.shown?.mood == .awake }
        // Another pane comes, and has not finished anything.
        var before = corner.moves
        try show(agent(.awake, turns: ["k": 2, "other": 9]))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(corner.moves, before)

        // It waits for the user without moving again, and nothing is left that runs.
        before = corner.moves
        try show(agent(.ask, turns: ["k": 2]))
        try await wait("asks") { corner.shown?.mood == .ask }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(corner.moves, before + 1)
        XCTAssertEqual(corner.view.layer?.sublayers?.first?.animationKeys() ?? [], [])
        try show(agent(.ask, turns: ["k": 2]), isCovered: true)
        XCTAssertTrue(corner.view.isCovered)
        XCTAssertEqual(corner.view.seen, 0)
        corner.view.setOpacity(CornerCharacter.faint, isFaded: true)
        XCTAssertEqual(corner.view.seen, 0)
        try show(agent(.work, turns: ["k": 2]), isCovered: true)
        try await wait("work") { corner.shown?.mood == .work }
        XCTAssertEqual(corner.moves, before + 1)

        // Without movement only the picture changes, and at once.
        try show(agent(.work, turns: ["k": 2]))
        corner.view.nudge()
        try show(agent(.work, turns: ["k": 2]), mayMove: false)
        XCTAssertEqual(corner.view.layer?.sublayers?.first?.animationKeys() ?? [], [])
        corner.view.setOpacity(0.5, isFaded: true)
        XCTAssertEqual(corner.view.seen, 0.5)
        XCTAssertEqual(corner.view.layer?.sublayers?.first?.animationKeys() ?? [], [])
        try show(agent(.ask, turns: ["k": 2]), mayMove: false)
        try await wait("asks") { corner.shown?.mood == .ask }
        XCTAssertEqual(corner.moves, before + 1)

        show(nil)
        XCTAssertNil(corner.view.superview)
        XCTAssertNil(corner.view.image)
    }

    // MARK: Actions

    func testItWorksOnlyWhileItsAgentDoesAndSomebodyLooksOn() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer {
            UserActivity.forget()
            rig.end()
        }
        for (name, color) in [("work-type-1", NSColor.red), ("work-type-2", .yellow)] { try put(color, "\(name).png") }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        var isSeen = true, idle = 0.0, mayMove = true, isCovered = false
        (corner.isSeen, corner.idleSeconds, corner.times.beat) = ({ _ in isSeen }, { idle }, .milliseconds(50))
        func show(_ mood: Skin.Mood) throws { corner.show(try agent(mood), over: cards, in: stage, mayMove: mayMove) { _ in isCovered } }
        func rests(_ why: String) async throws {
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertNil(corner.view.pose, why)
            let before = corner.beats
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(corner.beats, before, why)
        }
        func works(_ why: String) async throws {
            let before = corner.beats
            try await wait(why) { corner.beats > before + 4 }
        }
        UserActivity.forget()
        try show(.awake)
        try await wait("the first picture") { corner.shown?.mood == .awake }
        try await rests("nothing to do")
        try show(.work)
        try await works("works")
        // All of it is there already, and nothing runs between two poses.
        let decodes = CornerPictures.shared.decodes
        try await works("goes on")
        XCTAssertEqual(CornerPictures.shared.decodes, decodes)
        XCTAssertEqual(corner.view.layer?.sublayers?.count, 3)
        XCTAssertEqual(corner.view.layer?.sublayers?.flatMap { $0.animationKeys() ?? [] }, [])
        XCTAssertEqual(corner.view.layer?.sublayers?.filter { !$0.isHidden }.count, 1)

        for (why, stop, go) in [
            ("nobody sees it", { isSeen = false }, { isSeen = true }),
            ("the user is away", { idle = 61 }, { idle = 0 }),
            ("something else is there", { isCovered = true; try? show(.work) }, { isCovered = false; try? show(.work) }),
            ("without movement", { mayMove = false; try? show(.work) }, { mayMove = true; try? show(.work) }),
        ] as [(String, () -> Void, () -> Void)] {
            stop()
            try await rests(why)
            go()
            try await works("again after: \(why)")
        }
        // At once with the first key.
        try await wait("a pose") { corner.view.pose != nil }
        try press("x", in: rig)
        XCTAssertNil(corner.view.pose)
        try await rests("somebody types")
        try await works("nobody types any more")
        try show(.ask)
        try await wait("asks") { corner.shown?.mood == .ask }
        try await rests("waits for the user")
        try show(.work)
        try await works("works again")
    }

    func testItCheersOnceAndWavesAgain() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer {
            UserActivity.forget()
            rig.end()
        }
        for name in ["idle", "done-cheer-1", "done-cheer-2", "ask-wave-1", "ask-wave-2", "idle-yawn-1"] { try put(.red, "\(name).png") }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        var isSeen = true
        (corner.isSeen, corner.idleSeconds) = ({ _ in isSeen }, { 0 })
        (corner.times.done, corner.times.again, corner.times.idle) = (.seconds(2), .seconds(2), 3 ... 3)
        func show(_ mood: Skin.Mood, _ turn: UInt64) throws { corner.show(try agent(mood, turns: ["k": turn]), over: cards, in: stage, mayMove: true) { _ in false } }
        UserActivity.forget()
        try show(.work, 1)
        try await wait("works") { corner.shown?.mood == .work }
        try show(.awake, 2)
        try await wait("cheers") { corner.view.pose == 1 }
        try await wait("done") { corner.view.pose == nil }
        XCTAssertEqual(corner.beats, 2)
        try await wait("nothing to do") { corner.shown?.mood == .awake }
        XCTAssertEqual(corner.beats, 2)
        try await wait("yawns") { corner.beats == 3 }
        let asked = ContinuousClock.now
        try show(.ask, 2)
        try await wait("waves") { corner.beats > 3 }
        XCTAssertLessThan(ContinuousClock.now - asked, .milliseconds(1500), "at once, and not only after the first pause")
        try await wait("waves") { corner.beats == 7 }
        try await wait("and again") { corner.beats == 11 }
        try await wait("and again") { corner.beats > 11 }

        // What nobody could see is not made up for.
        try show(.work, 2)
        try await wait("works") { corner.shown?.mood == .work }
        isSeen = false
        try show(.awake, 3)
        try await wait("done") { corner.shown?.mood == .done }
        isSeen = true
        let before = corner.beats
        try await wait("nothing to do") { corner.shown?.mood == .awake }
        XCTAssertEqual(corner.beats, before)
    }

    func testAnActionGoesOnlyWithItsOwnPicture() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        for name in ["work-2", "work-type-1", "work-type-2"] { try put(.red, "\(name).png") }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        (corner.idleSeconds, corner.times.beat) = ({ 0 }, .milliseconds(50))
        UserActivity.forget()
        var seen: Set<String> = []
        for turn in 0 ..< 20 where seen.count < 2 {
            corner.show(try agent(.ask), over: cards, in: stage, mayMove: true) { _ in false }
            try await wait("asks") { corner.shown?.mood == .ask }
            corner.show(try agent(.work), over: cards, in: stage, mayMove: true) { _ in false }
            try await wait("works") { corner.shown?.mood == .work }
            let name = try XCTUnwrap(corner.shown?.file.lastPathComponent), before = corner.beats
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(corner.beats > before, name == "work.png", "\(turn) \(name)")
            seen.insert(name)
        }
        XCTAssertEqual(seen, ["work.png", "work-2.png"])
    }

    /// As it was before there were actions.
    func testWithoutAWholeActionThePictureStaysStill() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        try put(.red, "work-type-1.png")
        for name in ["work-type-2", "ask-wave-1"] { try Data("broken".utf8).write(to: folder.appending(path: "s/claude/\(name).png")) }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        (corner.idleSeconds, corner.times.beat, corner.times.again) = ({ 0 }, .milliseconds(50), .milliseconds(100))
        UserActivity.forget()
        for mood in [Skin.Mood.work, .ask] {
            corner.show(try agent(mood), over: cards, in: stage, mayMove: true) { _ in false }
            try await wait("\(mood)") { corner.shown?.mood == mood }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(corner.beats, 0)
            XCTAssertNil(corner.view.pose)
            XCTAssertNotNil(corner.view.image)
            // Nor is it read again and again.
            let decodes = CornerPictures.shared.decodes
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(CornerPictures.shared.decodes, decodes)
        }
    }

    func testAPoseThatIsNoSquareKeepsItsShapeInTheLauncher() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let store = SkinPictures(), view = NSHostingView(rootView: SkinFigure(pictures: [Skin.Picture(file: try character().awake, author: "")], size: 100, store: store))
        let window = show(view)
        defer { window.orderOut(nil) }
        try await wait("the picture") { store.shown != nil }
        store.pose = .init(image: try XCTUnwrap(context.makeImage()), part: 1)
        try await Task.sleep(for: .milliseconds(300))
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        func isRed(_ part: Double) -> Bool {
            // It is in the middle of the window.
            let y = (view.bounds.midY - 50 + part * 100) / view.bounds.height
            let color = picture.colorAt(x: picture.pixelsWide / 2, y: Int(Double(picture.pixelsHigh) * y))?.usingColorSpace(.deviceRGB)
            return (color?.redComponent ?? 0) > 0.8 && (color?.greenComponent ?? 1) < 0.4 && (color?.alphaComponent ?? 0) > 0.9
        }
        XCTAssertEqual([isRed(0.25), isRed(0.75)], [false, true], "only the lower half")
    }

    func testOnlyWhatIsShownNowIsOpened() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        for name in ["work-a-1", "work-a-2", "work-b-1", "work-b-2", "ask-wave-1"] { try put(.red, "\(name).png") }
        let (stage, cards) = try stage(rig), corner = make(), pictures = CornerPictures.shared
        defer { corner.end() }
        corner.times.beat = .milliseconds(50)
        pictures.forget()
        let before = pictures.decodes
        corner.show(try agent(.work), over: cards, in: stage, mayMove: true) { _ in false }
        try await wait("works") { corner.beats > 4 }
        XCTAssertEqual(pictures.decodes - before, 3)
        // Whoever goes on leaves no pose behind while the next picture is read.
        try await wait("a pose") { corner.view.pose != nil }
        corner.show(try agent(.ask, key: "other"), over: cards, in: stage, mayMove: true) { _ in false }
        XCTAssertNil(corner.view.pose)

        let still = try await picture(character().awake)
        let files = (1 ... 4).map { folder.appending(path: "s/claude/work-\($0 < 3 ? "a" : "b")-\(($0 - 1) % 2 + 1).png") }
        pictures.forget()
        let old = pictures.decodes, task = Task { await pictures.poses(files, like: still) }
        task.cancel()
        _ = await task.value
        XCTAssertEqual(pictures.decodes, old)
    }

    func testAPoseOfAnotherShapeIsNotShown() async throws {
        let still = try await picture(character().awake)
        for (width, height, fits) in [(200, 200, true), (240, 240, true), (300, 200, false), (200, 300, false), (400, 400, false)] {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let file = folder.appending(path: "\(width)x\(height).png")
            try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:])).write(to: file)
            let pose = await SkinDecoder.corner.pose(file, like: still)
            XCTAssertEqual(pose != nil, fits, file.lastPathComponent)
        }
    }

    /// Also where no terminal has asked for the keys yet.
    func testTheFirstKeyEndsTheMovementInTheLauncherAtOnce() async throws {
        let rig = try Rig(plan: .init(program: .blank)), store = SkinPictures()
        defer {
            UserActivity.forget()
            rig.end()
        }
        UserActivity.forget()
        UserActivity.unwatch()
        let shown = Task { await store.show(Skin.cat.pictures(for: nil), height: 300, mayMove: true) }
        try await wait("a pose") { store.pose != nil }
        try press("j", in: rig)
        XCTAssertNil(store.pose)
        let beats = store.beats
        await shown.value
        XCTAssertEqual(store.beats, beats)
    }

    func testWhatCannotMoveNowTakesNoTurn() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer {
            UserActivity.forget()
            rig.end()
        }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        var idle = 0.0
        (corner.idleSeconds, corner.times.rest) = ({ idle }, .seconds(60))
        func show(_ mood: Skin.Mood) async throws {
            corner.show(try agent(mood), over: cards, in: stage, mayMove: true) { _ in false }
            try await wait("\(mood)") { corner.shown?.mood == mood }
        }
        try await show(.awake)
        let before = corner.moves
        UserActivity.noteKey()
        try await show(.ask)
        XCTAssertEqual(corner.moves, before, "somebody types")
        UserActivity.forget()
        idle = 61
        try await show(.work)
        XCTAssertEqual(corner.moves, before, "nobody is there")
        idle = 0
        try await show(.ask)
        XCTAssertEqual(corner.moves, before + 1)
    }

    func testAPoseWithMoreRoomShowsItAsLarge() async throws {
        func picture(_ side: Int, pixels: Int) throws -> CornerPicture {
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return CornerPicture(file: folder, image: try XCTUnwrap(context.makeImage()), isFilm: false, pixels: pixels)
        }
        let still = try picture(20, pixels: 200), view = CornerView(frame: NSRect(x: 0, y: 0, width: 72, height: 72))
        view.set(still.image)
        view.setPoses([try picture(22, pixels: 220)], like: still)
        let frame = try XCTUnwrap(view.layer?.sublayers?.last?.frame)
        XCTAssertEqual(frame.minX, -3.6, accuracy: 0.01)
        XCTAssertEqual(frame.minY, 0, accuracy: 0.01)
        XCTAssertEqual(frame.width, 79.2, accuracy: 0.01)
    }

    func testItWorksWithTheNewsOfTheTerminal() async throws {
        for name in ["work-type-1", "work-type-2"] { try put(.red, "\(name).png") }
        let rig = try await start(item("p-1", .claude, .running))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner)
        (corner.isSeen, corner.idleSeconds, corner.times.beat) = ({ _ in true }, { 0 }, .milliseconds(250))
        UserActivity.forget()
        try await wait("works") { corner.beats > 1 }
        // It has nothing new.
        let (beats, shared) = (corner.beats, corner.sharedBeats)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(corner.sharedBeats, shared)
        XCTAssertTrue((6 ... 9).contains(corner.beats - beats), "\(corner.beats - beats)")
        for _ in 0 ..< 40 {
            rig.pane("p-1").write("\u{1B}[3;1Hx")
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(corner.sharedBeats - shared, 4)
    }

    func testAPictureThatIsMissingIsTheOneAwake() async throws {
        try FileManager.default.removeItem(at: folder.appending(path: "s/claude/work.png"))
        try Data("broken".utf8).write(to: folder.appending(path: "s/claude/ask.png"))
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        let (stage, cards) = try stage(rig), corner = make()
        XCTAssertEqual(try character().pictures(for: .awake).map(\.lastPathComponent), ["awake.png"])
        try put(.gray, "idle.png")
        XCTAssertEqual(try character().pictures(for: .awake).map(\.lastPathComponent), ["idle.png"])
        for mood in [Skin.Mood.work, .ask] {
            corner.show(try agent(mood, key: "\(mood)"), over: cards, in: stage, mayMove: true) { _ in false }
            try await wait("\(mood)") { corner.shown?.mood == mood }
            XCTAssertEqual(corner.shown?.file.lastPathComponent, "awake.png")
        }
        corner.end()
    }

    func testItIsFaintWhileThereIsTextBelowWhereverItIs() async throws {
        let rig = try await start(item("p-1", .claude))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner)
        try await wait("a size") { rig.pane("p-1").size.count == 2 }
        let size = rig.pane("p-1").size
        try await wait("the picture") { corner.view.image != nil }
        rig.pane("p-1").write("\u{1B}[2J\u{1B}[Hshort")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(corner.isFaint)
        rig.pane("p-1").write("\u{1B}[2;1H" + String(repeating: "x", count: size[0]))
        try await wait("faint") { corner.isFaint }
        XCTAssertEqual(corner.view.opacity, CornerCharacter.faint)

        // The mouse makes it clear.
        corner.view.mouseEntered(with: try mouse(.mouseMoved, .zero, in: rig))
        XCTAssertEqual(corner.view.opacity, 1)
        corner.view.mouseExited(with: try mouse(.mouseMoved, .zero, in: rig))
        XCTAssertEqual(corner.view.opacity, CornerCharacter.faint)

        // At the lower left there is no text, and while it is dragged it is clear.
        try drag(corner, to: NSPoint(x: 20, y: 20), in: rig) { XCTAssertEqual(corner.view.opacity, 1) }
        try await wait("clear there") { !corner.isFaint }
        rig.pane("p-1").write("\u{1B}[\(size[1] - 1);1Htext")
        try await wait("faint there") { corner.isFaint }
    }

    /// As it comes from the keyboard.
    private func press(_ text: String, _ flags: NSEvent.ModifierFlags = [], in rig: Rig) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.main.window?.windowNumber ?? 0,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 7
        )))
    }

    func testTheKeysCountInATerminalOfAnyKind() throws {
        let rig = try Rig(command: "sleep 300")
        defer {
            UserActivity.forget()
            rig.end()
        }
        // As in an app that has had no terminal of Axon yet.
        UserActivity.unwatch()
        let corner = make()
        defer { corner.end() }
        UserActivity.forget()
        try press("x", in: rig)
        XCTAssertTrue(UserActivity.isTyping)
        // A command is no text.
        UserActivity.forget()
        try press("\u{F716}", .command, in: rig)
        XCTAssertFalse(UserActivity.isTyping)
        XCTAssertTrue(UserActivity.isRecent)
    }

    func testWhoeverTypesIsNotKeptWaiting() async throws {
        let rig = try await start(item("p-1", .claude))
        defer {
            UserActivity.forget()
            rig.end()
        }
        let corner = try XCTUnwrap(rig.stage.corner), pane = rig.pane("p-1")
        try await wait("a size") { pane.size.count == 2 }
        UserActivity.forget()
        try await Task.sleep(for: .seconds(2))

        // Each key gives some output, up to the edge.
        var before = corner.looks
        for _ in 0 ..< 30 {
            try press("x", in: rig)
            pane.write("\u{1B}[2;1H" + String(repeating: "x", count: pane.size[0]))
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(corner.looks, before)
        XCTAssertFalse(corner.isFaint)
        try await wait("faint after the last key") { corner.isFaint }

        // Without news there is nothing to look for.
        try await Task.sleep(for: .seconds(1))
        before = corner.looks
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(corner.looks, before)

        // A program that writes all the time does not keep it from looking, but is seldom looked at.
        for _ in 0 ..< 70 {
            pane.write("\u{1B}[3;1Hx")
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue((2 ... 4).contains(corner.looks - before), "\(corner.looks - before)")

        // The text goes, and somebody types just before it is clear again.
        try await Task.sleep(for: .seconds(4))
        corner.times.clear = .seconds(1)
        before = corner.looks
        pane.write("\u{1B}[2J")
        try await wait("has seen that it is empty") { corner.looks == before + 1 }
        for _ in 0 ..< 25 {
            try press("x", in: rig)
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(corner.looks, before + 1)
        XCTAssertTrue(corner.isFaint)
        try await wait("clear after the last key") { !corner.isFaint }
    }

    func testItStartsFaintWhileSomebodyTypes() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer {
            UserActivity.forget()
            rig.end()
        }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        try press("x", in: rig)
        corner.show(try agent(.awake), over: cards, in: stage, mayMove: true) { _ in false }
        XCTAssertEqual(corner.looks, 0)
        XCTAssertTrue(corner.isFaint)
        try await wait("clear") { !corner.isFaint }
    }

    func testOthersThatFinishDoNotKeepItFromAsking() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        let (stage, cards) = try stage(rig), corner = make()
        defer { corner.end() }
        func show(_ mood: Skin.Mood, _ turn: UInt64) throws {
            corner.show(try agent(mood, turns: ["k": 1, "b": turn]), over: cards, in: stage, mayMove: true) { _ in false }
        }
        try show(.work, 1)
        try await wait("works") { corner.shown?.mood == .work }
        for turn in 2 ..< 22 {
            try show(.ask, UInt64(turn))
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(corner.shown?.mood, .ask)
        // And one after the other that finishes is done.
        try show(.work, 22)
        try await wait("works") { corner.shown?.mood == .work }
        for turn in 23 ..< 33 {
            try show(.awake, UInt64(turn))
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(corner.shown?.mood, .done)
        try await wait("awake") { corner.shown?.mood == .awake }
    }

    func testATerminalThatGoesOnInAnotherWayIsStillWatched() async throws {
        let first = item("p-1", .claude), rig = try await start(first)
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner), card = try XCTUnwrap(stage(rig).cards.first), terminal = try XCTUnwrap(card.terminalView as? LinkTerminalView)
        try await wait("the picture") { corner.view.image != nil }
        // The window comes up with a narrow one first.
        let most = Int(card.bounds.width / 12)
        try await wait("its whole width") { (card.terminalOutput?.columns ?? 0) > most }
        let columns = try XCTUnwrap(card.terminalOutput?.columns), before = try XCTUnwrap(card.terminalOutput)
        rig.stage.show(try XCTUnwrap(AgentStart(command: "claude", name: "Claude", skin: .cat)), in: first)
        XCTAssertTrue(card.isStarting)
        XCTAssertTrue(before.isWatchedForText)
        // As TmuxTerminalSlot does it.
        let output = TerminalOutput(write: { _ in }, resize: { _ in })
        terminal.output = output
        terminal.configuration = TerminalSurfaceOptions(backend: .inMemory(output.session), workingDirectory: nil, context: .split)
        try await wait("a size") { output.columns == columns }
        XCTAssertFalse(before.isWatchedForText)
        XCTAssertTrue(card.isStarting)
        output.receive(Data("\u{1B}[2;1H\(String(repeating: "x", count: columns))".utf8))
        try await wait("the agent is there") { !card.isStarting }
        try await wait("faint") { corner.isFaint }
    }

    func testWhatNobodyWaitsForAnyMoreIsNotLookedFor() async throws {
        let first = item("p-1", .claude), rig = try await start(first)
        defer { rig.end() }
        let card = try XCTUnwrap(stage(rig).cards.first), output = try XCTUnwrap(card.terminalOutput)
        rig.stage.show(try XCTUnwrap(AgentStart(command: "claude", name: "Claude", skin: .cat)), in: first)
        output.receive(Data("\u{1B}[2J".utf8))
        XCTAssertTrue(card.isStarting)
        XCTAssertTrue(output.isWatchedForText)
        // The user clicks.
        (card.terminalView as? LinkTerminalView)?.onUse?()
        XCTAssertFalse(card.isStarting)
        XCTAssertFalse(output.isWatchedForText)
    }

    func testWhoeverTypesIsNotKeptWaitingByAnAgentThatStarts() async throws {
        let first = item("p-1", .claude), rig = try await start(first)
        defer { rig.end() }
        let card = try XCTUnwrap(stage(rig).cards.first), output = try XCTUnwrap(card.terminalOutput), start = try XCTUnwrap(AgentStart(command: "claude", name: "Claude", skin: .cat))
        func shows() -> Bool {
            (card.terminalView as? LinkTerminalView)?.onUse?()
            rig.stage.show(start, in: first)
            return card.isStarting
        }
        defer { UserActivity.forget() }
        // Nothing was there yet, so nobody has to look. The key that has started it counts as typing too.
        XCTAssertFalse(output.hasHadText)
        UserActivity.noteKey()
        XCTAssertTrue(shows())
        func isEmpty() -> Bool { output.viewportText?.allSatisfy(\.isWhitespace) != false }
        output.receive(Data("text".utf8))
        XCTAssertTrue(output.hasHadText)
        XCTAssertFalse(card.isStarting)
        try await wait("the text") { !isEmpty() }
        output.receive(Data("\u{1B}[2J\u{1B}[H".utf8))
        try await wait("it is empty") { isEmpty() }
        // Nobody knows that without looking, and that has to wait.
        UserActivity.noteKey()
        XCTAssertFalse(shows())
        UserActivity.forget()
        XCTAssertTrue(shows())
    }

    func testTextCountsWhereATerminalOfAnotherSizeShowsIt() async throws {
        let rig = try await start(item("p-1", .claude))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner), pane = rig.pane("p-1"), card = try XCTUnwrap(stage(rig).cards.first)
        try await wait("the picture") { corner.view.image != nil }
        try await wait("a size") { pane.size.count == 2 }
        // A phone has it now, so here it is small and at the top left.
        let size = [pane.size[0] / 2, pane.size[1] / 2]
        // Whoever has just been here would get the size back.
        UserActivity.forget()
        pane.phoneTakes(size)
        try await wait("small") { card.terminalOutput?.columns == size[0] && (card.terminalView?.frame.width ?? .infinity) < card.bounds.width * 0.7 }
        let before = corner.looks
        pane.write("\u{1B}[2J\u{1B}[2;1H" + String(repeating: "x", count: size[0]))
        try await wait("has looked") { corner.looks > before }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(corner.isFaint)
        XCTAssertEqual(pane.size, size)
        // On the text it is faint.
        try drag(corner, to: NSPoint(x: corner.view.frame.minX - card.bounds.width * 0.6, y: corner.view.frame.minY), in: rig)
        try await wait("faint") { corner.isFaint }
        XCTAssertEqual(pane.size, size)
    }

    // MARK: Files that change

    func testAnotherPictureUnderTheSameNameIsShown() async throws {
        let rig = try await start(item("p-1", .claude))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner)
        func red() -> CGFloat? {
            guard let image = corner.view.image else { return nil }
            return NSBitmapImageRep(cgImage: image).colorAt(x: image.width - 10, y: image.height / 2)?.usingColorSpace(.deviceRGB)?.redComponent
        }
        try await wait("grey") { (red() ?? 1) < 0.7 }
        // As when the user comes back from the Finder, with the same files.
        let loads = corner.loads
        rig.main.showCorner()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(corner.loads, loads)
        try put(.red, "awake.png")
        rig.main.showCorner()
        try await wait("red") { (red() ?? 0) > 0.9 }
        XCTAssertEqual(corner.moves, 0)
    }

    func testALongFilmInPlaceOfAShortOneIsNotPlayed() async throws {
        func film(_ seconds: Double) throws {
            let data = NSMutableData(), target = try XCTUnwrap(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 4, nil))
            for shade in [0.2, 0.4, 0.6, 0.8] {
                let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(gray: shade, alpha: 1))
                context.fill([CGRect(x: 0, y: 0, width: 60, height: 60)])
                CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds / 4]] as CFDictionary)
            }
            XCTAssertTrue(CGImageDestinationFinalize(target))
            try (data as Data).write(to: folder.appending(path: "s/claude/a.gif"))
        }
        let view = CornerView(frame: NSRect(x: 0, y: 0, width: 72, height: 72)), file = folder.appending(path: "s/claude/a.gif")
        try film(0.8)
        let short = try XCTUnwrap(SkinPicture(file)), still = try XCTUnwrap(short.frame(height: 60))
        XCTAssertTrue(short.isShort)
        view.set(still)
        view.play(file, height: 60, then: still)
        try await wait("it plays") { view.image !== still }
        try await wait("it is over") { view.image === still }
        // Without movement it is over at once, and does not go on.
        view.play(file, height: 60, then: still)
        try await wait("it plays again") { view.image !== still }
        view.isAnimated = false
        for _ in 0 ..< 20 {
            XCTAssertTrue(view.image === still)
            try await Task.sleep(for: .milliseconds(20))
        }
        view.isAnimated = true
        try film(16)
        view.play(file, height: 60, then: still)
        for _ in 0 ..< 20 {
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(view.image === still)
        }
    }

    func testItRestsBetweenTwoMovements() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        let (stage, cards) = try stage(rig), corner = make(), other = UUID()
        corner.times.rest = .seconds(3)
        func show(_ mood: Skin.Mood, _ tab: UUID) async throws {
            corner.show(.init(tab: tab, key: "k", mood: mood, turns: [:], character: try character()), over: cards, in: stage, mayMove: true) { _ in false }
            try await wait("\(mood)") { corner.shown?.mood == mood }
        }
        try await show(.awake, tab)
        try await show(.work, tab)
        XCTAssertEqual(corner.moves, 1)
        // The picture changes all the same.
        try await show(.ask, tab)
        XCTAssertEqual(corner.moves, 1)
        // Another tab has its own, and this one is not forgotten meanwhile.
        try await show(.awake, other)
        try await show(.work, other)
        XCTAssertEqual(corner.moves, 2)
        try await show(.ask, tab)
        try await show(.work, tab)
        XCTAssertEqual(corner.moves, 2)
        try await Task.sleep(for: .seconds(3))
        try await show(.ask, tab)
        XCTAssertEqual(corner.moves, 3)
        corner.end()
    }

    // MARK: The mouse

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in rig: Rig, count: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: rig.stage.view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: rig.main.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1
        ))
    }

    /// By its middle, which is drawn. `point` is where its lower left would come to lie.
    private func drag(_ corner: CornerCharacter, to point: NSPoint, in rig: Rig, meanwhile: () throws -> Void = {}) throws {
        let start = NSPoint(x: corner.view.frame.midX + 10, y: corner.view.frame.midY + 10), by = NSPoint(x: point.x - corner.view.frame.minX, y: point.y - corner.view.frame.minY)
        XCTAssertTrue(rig.stage.view.hitTest(rig.stage.view.convert(start, to: rig.stage.view.superview)) === corner.view)
        corner.view.mouseDown(with: try mouse(.leftMouseDown, start, in: rig))
        for part in [0.3, 0.7, 1] { corner.view.mouseDragged(with: try mouse(.leftMouseDragged, NSPoint(x: start.x + by.x * part, y: start.y + by.y * part), in: rig)) }
        XCTAssertTrue(corner.view.isDragging)
        try meanwhile()
        corner.view.mouseUp(with: try mouse(.leftMouseUp, NSPoint(x: start.x + by.x, y: start.y + by.y), in: rig))
        XCTAssertFalse(corner.view.isDragging)
    }

    func testItStaysWhereTheUserPutsIt() async throws {
        let rig = try await start(item("p-1", .claude))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner), view = corner.view, area = try stage(rig).view.frame, usual = view.frame
        try await wait("the picture") { view.image != nil }
        XCTAssertEqual(usual, CornerSpot.usual.frame(in: area))

        // A hand that shakes does not drag it.
        let middle = NSPoint(x: usual.midX + 10, y: usual.midY + 10)
        view.mouseDown(with: try mouse(.leftMouseDown, middle, in: rig))
        view.mouseDragged(with: try mouse(.leftMouseDragged, NSPoint(x: middle.x - 2, y: middle.y), in: rig))
        view.mouseUp(with: try mouse(.leftMouseUp, middle, in: rig))
        XCTAssertEqual(view.frame, usual)

        // Somebody types meanwhile.
        let terminal = try XCTUnwrap(rig.slot("p-1").nsView?.window?.firstResponder as? NSTextInputClient)
        try drag(corner, to: NSPoint(x: 300, y: 200), in: rig) { terminal.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        XCTAssertTrue(rig.main.window?.firstResponder === terminal as AnyObject)
        try await wait("what was typed") { rig.pane("p-1").typed.contains("typed") }
        XCTAssertEqual(view.frame.origin, NSPoint(x: 300, y: 200))

        // It is the same part of a smaller window.
        let part = CornerSpot.read(defaults)
        rig.main.window?.setContentSize(NSSize(width: 800, height: 420))
        rig.main.window?.layoutIfNeeded()
        let small = try stage(rig).view.frame
        XCTAssertNotEqual(small, area)
        XCTAssertEqual(view.frame, part.frame(in: small))
        XCTAssertTrue(small.contains(view.frame))

        // Far outside is the corner there.
        try drag(corner, to: NSPoint(x: -500, y: -500), in: rig)
        XCTAssertEqual(CornerSpot.read(defaults), CornerSpot(x: 0, y: 1))
        // Another start of the app.
        let next = make(), (host, cards) = try stage(rig)
        next.show(try agent(.awake), over: cards, in: host, mayMove: true) { _ in false }
        XCTAssertEqual(next.view.frame, view.frame)
        next.end()

        view.mouseDown(with: try mouse(.leftMouseDown, NSPoint(x: view.frame.midX, y: view.frame.midY), in: rig, count: 2))
        XCTAssertEqual(view.frame, CornerSpot.usual.frame(in: small))
        XCTAssertEqual(CornerSpot.read(defaults), .usual)
    }

    func testTheTerminalGetsTheMouseWhereNothingIsDrawn() async throws {
        let rig = try await start(item("p-1", .claude))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner), view = corner.view, root = rig.stage.view
        // Until the skin is read the cat is there, which fills other parts.
        try await wait("the picture") { view.image != nil && corner.shown?.file.path.hasPrefix(self.folder.path) == true }
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? { root.hitTest(root.convert(NSPoint(x: view.frame.minX + x, y: view.frame.minY + y), to: root.superview)) }
        XCTAssertTrue(hit(18, 54) === view)
        XCTAssertTrue(hit(54, 18) === view)
        let through = try XCTUnwrap(hit(18, 18))
        XCTAssertTrue(through.isDescendant(of: try XCTUnwrap(stage(rig).cards.first)))
        XCTAssertFalse(view.acceptsFirstResponder)
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        // For a moment it looks different than it is, and all goes through.
        view.nudge()
        XCTAssertFalse(hit(54, 18) === view)
        try await wait("it stands still") { hit(54, 18) === view }
        try drag(corner, to: NSPoint(x: 40, y: 40), in: rig)
        try await wait("it is there") { hit(54, 18) === view }
        view.mouseDown(with: try mouse(.leftMouseDown, NSPoint(x: view.frame.midX, y: view.frame.midY), in: rig, count: 2))
        XCTAssertFalse(hit(54, 18) === view)
        try await wait("it is back") { hit(54, 18) === view }
        // While something else is there it is not in the way.
        view.setCovered(true)
        XCTAssertFalse(hit(54, 54) === view)
    }

    // MARK: One for a tab

    func testAnotherPaneWithTheFocusChangesNothing() async throws {
        let first = item("p-1", .claude, started: 1), rig = try await start(first), stage = rig.stage
        defer { rig.end() }
        let corner = try XCTUnwrap(stage.corner)
        rig.take(.split)
        // Axon tells of the older one later.
        set(item("p-2", .codex, started: 0), in: rig)
        try await wait("the older one") { corner.shown?.file.deletingLastPathComponent().lastPathComponent == "gpt" }
        try await Task.sleep(for: .milliseconds(300))
        let (loads, moves, decodes, image, frame) = (corner.loads, corner.moves, CornerPictures.shared.decodes, corner.view.image, corner.view.frame)
        let tab = try XCTUnwrap(rig.main.tabPool.activeTab), ids = tab.dockedSlots.keys.sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(ids.count, 2)
        for round in 0 ..< 100 {
            rig.main.tabPool.focusDockedPane(paneID: ids[round % 2], in: tab.id)
            stage.refreshUI()
            stage.refreshTabBar()
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual([corner.loads, corner.moves, CornerPictures.shared.decodes], [loads, moves, decodes])
        XCTAssertTrue(corner.view.image === image)
        XCTAssertEqual(corner.view.frame, frame)
        XCTAssertEqual(corner.shown?.file.deletingLastPathComponent().lastPathComponent, "gpt")
        func all(_ view: NSView) -> Int { (view is CornerView ? 1 : 0) + view.subviews.map(all).reduce(0, +) }
        XCTAssertEqual(all(stage.view), 1)
    }

    func testTheTabHasTheStateOfAllItsPanesAndAnotherCharacterOnlyWhenTheFirstAgentIsGone() async throws {
        let rig = try await start(item("p-1", .claude, started: 1)), stage = rig.stage
        defer { rig.end() }
        let corner = try XCTUnwrap(stage.corner)
        func family() -> String? { corner.shown?.file.deletingLastPathComponent().lastPathComponent }
        rig.take(.split)
        XCTAssertEqual(family() ?? "claude", "claude")
        set(item("p-2", .codex, .running, started: 2), in: rig)
        try await wait("the other one works") { corner.shown?.mood == .work }
        set(item("p-1", .claude, .waiting, started: 1), in: rig)
        try await wait("this one asks") { corner.shown?.mood == .ask }
        XCTAssertEqual(family(), "claude")
        set(item("p-1", .claude, started: 1), in: rig)
        try await wait("the other one still works") { corner.shown?.mood == .work }

        // Another model. That it is not told for a moment is nothing new.
        set(item("p-1", .claude, started: 1, model: "google/gemini-4-neon"), in: rig)
        try await wait("Gemini") { family() == "gemini" }
        set(item("p-1", .claude, started: 1), in: rig)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(family(), "gemini")

        // Only a shell is left there.
        set(item("p-1", .shell, started: 3), in: rig)
        try await wait("the next one") { family() == "gpt" }
        // And a new agent there is not the first one any more.
        set(item("p-1", .claude, started: 4), in: rig)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(family(), "gpt")
        rig.take(.close)
        stage.refreshTabBar()
        try await wait("the last one") { family() == "claude" }
        set(item("p-1", .shell, started: 5), in: rig)
        XCTAssertNil(corner.view.superview)
    }

    func testTheOneThatWasStartedFirstStandsForTheTab() async throws {
        let rig = try await start(item("p-1", .claude, started: 5))
        defer { rig.end() }
        let corner = try XCTUnwrap(rig.stage.corner)
        func family() -> String? { corner.shown?.file.deletingLastPathComponent().lastPathComponent }
        rig.take(.split)
        func tell(_ first: AgentItem, _ second: AgentItem, _ right: String, line: UInt = #line) async throws {
            set(first, in: rig)
            set(second, in: rig)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(family(), right, line: line)
        }
        // It is not told yet when the other one was started, or that was in the same moment.
        try await tell(item("p-1", .claude, started: 5), item("p-2", .codex, started: nil), "claude")
        try await tell(item("p-1", .claude, started: 5), item("p-2", .codex, started: 5), "claude")
        try await tell(item("p-1", .claude, started: 5), item("p-2", .codex, started: 4), "gpt")
        try await tell(item("p-1", .claude, started: nil), item("p-2", .codex, started: 4), "gpt")
        try await tell(item("p-1", .claude, started: 4), item("p-2", .codex, started: 4), "gpt")
        try await tell(item("p-1", .claude, started: 3, model: "google/gemini-4-neon"), item("p-2", .shell, started: 4), "gemini")
        // Another Claude Code in the same pane, whose model is not told yet.
        try await tell(item("p-1", .claude, started: nil), item("p-2", .shell, started: 4), "gemini")
        try await tell(item("p-1", .claude, started: 7), item("p-2", .shell, started: 4), "claude")
    }

    func testTheFigureOfAnotherLauncherIsReadToo() async throws {
        let first = SkinPictures(), second = SkinPictures(), pictures = [Skin.Picture(file: try character().awake, author: "")]
        let view = NSHostingView(rootView: SkinFigure(pictures: pictures, size: 100, store: first))
        let window = show(view)
        defer { window.orderOut(nil) }
        try await wait("the first") { first.shown != nil }
        view.rootView = SkinFigure(pictures: pictures, size: 100, store: second)
        try await wait("the second") { second.shown != nil }
    }

    func testTheSamePictureIsReadOnce() async throws {
        let pictures = CornerPictures(), file = try character().awake
        async let a = pictures.first(of: [file], height: 144)
        async let b = pictures.first(of: [file], height: 144)
        let both = await [a, b]
        XCTAssertTrue(both[0] != nil && both[0] === both[1])
        let again = await pictures.first(of: [file], height: 144)
        XCTAssertTrue(again === both[0])
        XCTAssertEqual(pictures.decodes, 1)
        pictures.forget()
        _ = await pictures.first(of: [file], height: 144)
        XCTAssertEqual(pictures.decodes, 2)

        // Who still waits gets it nevertheless.
        pictures.forget()
        let waits = Task { await pictures.first(of: [file], height: 144) }
        for _ in 0 ..< 3 { await Task.yield() }
        pictures.forget()
        let late = await waits.value
        XCTAssertNotNil(late)
    }

    func testWhatIsForgottenIsNotOpened() async throws {
        let pictures = CornerPictures(), last = try character().awake
        var files: [URL] = []
        for number in 0 ..< 12 {
            let data = NSMutableData(), target = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            let context = try XCTUnwrap(CGContext(data: nil, width: 2000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: CGFloat(number) / 12, alpha: 1))
            context.fill([CGRect(x: 0, y: 0, width: 2000, height: 2000)])
            CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(target))
            files.append(folder.appending(path: "\(number).png"))
            try (data as Data).write(to: files[number])
        }
        let before = await SkinDecoder.corner.count
        let passed = files.map { file in Task { await pictures.first(of: [file, last], height: 144) } }
        for _ in 0 ..< 3 { await Task.yield() }
        passed.forEach { $0.cancel() }
        pictures.forget()
        for task in passed { _ = await task.value }
        let count = await SkinDecoder.corner.count - before
        XCTAssertLessThan(count, 4)
    }

    func testTheStageShowsItOnlyIfItIsWantedAndMakesRoom() async throws {
        let first = item("p-1", .claude, .running), off = try Rig(plan: .init(program: .blank), item: first)
        off.stage.refreshTabBar()
        XCTAssertNil(off.stage.corner)
        off.end()

        let rig = try await start(first), stage = rig.stage
        defer { rig.end() }
        try await wait("the character") { stage.corner?.shown?.mood == .work }
        func notify() { stage.showNotificationToast(NotificationEvent(itemKey: "", title: "t", body: "b", reason: .unreadDone, paneID: ""), durationMs: 60000) }
        notify()
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        stage.dismissToastForTesting()
        try await wait("it is back") { stage.corner?.view.isCovered == false }

        // It waits behind the picture of an agent that starts.
        stage.show(try XCTUnwrap(AgentStart(command: "claude", name: "Claude", skin: SkinFolder(folder).skin("s"))), in: first)
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        rig.pane("p-1").write("Welcome")
        try await wait("the agent is there") { stage.corner?.view.isCovered == false }

        // And behind all that the user opens over the terminals.
        stage.setOverlayView(AnyView(Color.red))
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        stage.setOverlayView(nil)
        try await wait("the overlay is gone") { stage.corner?.view.isCovered == false }
        // And in copy mode, but not beside that.
        let slot = try XCTUnwrap(rig.slots.first)
        try await wait("a size") { stage.corner != nil && rig.pane("p-1").size.count == 2 }
        slot.beginCopyMode(ansi: "text") { ThemePresets.crispDark }
        XCTAssertTrue(slot.isInCopyMode)
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        XCTAssertFalse(try XCTUnwrap(stage.corner?.view).isDrawn(at: NSPoint(x: 54, y: 54)))
        slot.endCopyMode()
        XCTAssertEqual(stage.corner?.view.isCovered, false)

        // At the lower left it is in nobody's way.
        try drag(XCTUnwrap(stage.corner), to: NSPoint(x: 20, y: 20), in: rig)
        notify()
        XCTAssertEqual(stage.corner?.view.isCovered, false)
        stage.dismissToastForTesting()

        rig.main.appState.config.skin = SkinFolder.none
        rig.main.showCorner()
        XCTAssertNil(stage.corner)
        rig.main.appState.config.skin = ""
        rig.main.showCorner()
        XCTAssertNotNil(stage.corner)
        rig.main.appState.config.cornerCharacter = false
        rig.main.showCorner()
        XCTAssertNil(stage.corner)
    }

    private func asleep(_ item: AgentItem, _ state: AxonPaneSleep.State = .asleep) -> AgentItem {
        var item = item
        item.sleep = AxonPaneSleep(state: state)
        return item
    }

    func testItLeavesForTheCatOfAnAgentThatSleeps() async throws {
        for (name, color) in [("work-type-1", NSColor.red), ("work-type-2", .yellow)] { try put(color, "\(name).png") }
        let first = item("p-1", .claude, .running, started: 1), rig = try await start(first), stage = rig.stage
        defer { rig.end() }
        let corner = try XCTUnwrap(stage.corner), slot = rig.slot("p-1")
        func isGone() -> Bool { corner.view.superview == nil && !corner.isWaiting }
        try await wait("it works") { corner.shown?.mood == .work && rig.pane("p-1").size.count == 2 }
        // The user wants it to sleep, and the list does not say so yet.
        slot.goesToSleep()
        XCTAssertNotNil(slot.cover)
        XCTAssertTrue(isGone())
        for state in [AxonPaneSleep.State.ending, .asleep, .failed, .waking] {
            set(asleep(first, state), in: rig)
            stage.view.needsLayout = true
            stage.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(isGone(), "\(state)")
        }
        // It is up, but its screen is not there yet.
        set(item("p-1", .claude, .waiting, started: 1), in: rig)
        if slot.isUnderCat { XCTAssertTrue(isGone()) }
        try await wait("the cat is gone") { !slot.isUnderCat }
        try await wait("it has the state of now") { corner.view.superview != nil && corner.shown?.mood == .ask }
    }

    func testBesideAnAgentThatSleepsItStandsForTheOthers() async throws {
        let first = item("p-1", .claude, .waiting, started: 1), rig = try await start(first), stage = rig.stage
        defer { rig.end() }
        let corner = try XCTUnwrap(stage.corner), second = item("p-2", .codex, .running, started: 2)
        func family() -> String? { corner.shown?.file.deletingLastPathComponent().lastPathComponent }
        func isGone() -> Bool { corner.view.superview == nil && !corner.isWaiting }
        rig.take(.split)
        set(second, in: rig)
        try await wait("the first one asks") { corner.shown?.mood == .ask && family() == "claude" }
        set(asleep(first), in: rig)
        try await wait("the other one works") { corner.shown?.mood == .work && family() == "gpt" }
        XCTAssertFalse(corner.view.isCovered)
        // It would lie on the cat.
        try drag(corner, to: NSPoint(x: 20, y: 20), in: rig)
        try await wait("no room there") { isGone() }
        set(first, in: rig)
        try await wait("the first one is back") { corner.view.superview != nil && family() == "claude" }
        set(asleep(second), in: rig)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(corner.view.superview, "that cat is somewhere else")
        set(asleep(first), in: rig)
        XCTAssertTrue(isGone(), "nobody is left")
    }

    func testOnlyWhatIsOpenInItsOwnTabCountsForIt() async throws {
        let rig = try await start(item("p-1", .claude, .running)), stage = rig.stage, pool = rig.main.tabPool
        defer { rig.end() }
        try await wait("the character") { stage.corner?.view.image != nil && rig.pane("p-1").size.count == 2 }
        let first = try XCTUnwrap(pool.activeTab?.id)
        stage.commitTmuxItem(item("p-2", .codex, .running))
        try await wait("the other tab") { pool.activeTab?.id != first && rig.factory.panes["host-p-2:p-2"]?.size.count == 2 }
        let second = try XCTUnwrap(pool.activeTab?.id)
        stage.activateTab(id: first)
        rig.slot("p-1").beginCopyMode(ansi: "text") { ThemePresets.crispDark }
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        // The one before is still there for a moment.
        stage.activateTab(id: second)
        stage.refreshTabBar()
        XCTAssertEqual(stage.corner?.view.isCovered, false)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(stage.corner?.view.isCovered, false)
        stage.activateTab(id: first)
        XCTAssertEqual(stage.corner?.view.isCovered, true)
    }

    func testTheConfigKeepsIt() throws {
        var config = NekoxConfig.defaults()
        XCTAssertFalse(config.cornerCharacter)
        XCTAssertFalse(ConfigStore.serialize(config).contains("corner"))
        config.cornerCharacter = true
        XCTAssertTrue(try ConfigStore.parse(tomlString: ConfigStore.serialize(config)).cornerCharacter)
    }
}
