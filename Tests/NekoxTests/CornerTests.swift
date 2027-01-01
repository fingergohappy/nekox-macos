import AppKit
@testable import Nekox
import XCTest

/// The character in the corner of a terminal.
final class CornerTests: SplitTestCase {
    private var folder = URL(filePath: "/")

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox-corner-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        for (name, color) in [("awake", NSColor.gray), ("work", .blue), ("ask", .orange), ("done", .green)] { try put(color, "\(name).png") }
    }

    override func tearDown() async throws {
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
        NSRect(x: 0, y: 0, width: 200, height: 200).fill()
        let place = folder.appending(path: "s/\(family)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: place.appending(path: name))
        try Data("{}".utf8).write(to: folder.appending(path: "s/skin.json"))
    }

    private func character() throws -> Skin.Character { try XCTUnwrap(SkinFolder(folder).skin("s")?.character(for: .claude)) }

    private func agent(_ mood: Skin.Mood, turns: UInt64 = 1, key: String = "k") throws -> CornerCharacter.Agent {
        .init(key: key, mood: mood, turns: turns, character: try character())
    }

    private func card(_ rig: Rig) throws -> PaneCard {
        func all(_ view: NSView) -> [PaneCard] { (view as? PaneCard).map { [$0] } ?? view.subviews.filter { !$0.isHidden }.flatMap(all) }
        return try XCTUnwrap(all(rig.stage.view).first)
    }

    private func make() -> CornerCharacter {
        let corner = CornerCharacter()
        corner.isSeen = { _ in true }
        corner.times = .init(settle: .milliseconds(150), done: .milliseconds(400), look: .milliseconds(50), clear: .milliseconds(200))
        return corner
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

    func testTextCountsOnlyInTheCorner() {
        // Ten columns and ten rows of 10 points. The corner is two of each.
        func isText(_ rows: [String]) -> Bool {
            CornerCharacter.isText((rows + Array(repeating: "", count: 10 - rows.count)).joined(separator: "\n"), below: 20, of: NSSize(width: 100, height: 100), columns: 10)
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
        XCTAssertFalse(CornerCharacter.isText("123", below: 20, of: NSSize(width: 100, height: 100), columns: 0))
    }

    func testItMovesOnceWhenTheStateChangesAndNotForAMoment() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        let card = try card(rig), corner = make()
        func show(_ agent: CornerCharacter.Agent?, mayMove: Bool = true, isCovered: Bool = false) { corner.show(agent, on: card, isCovered: isCovered, mayMove: mayMove) }
        try show(agent(.awake))
        try await wait("the first picture") { corner.shown?.mood == .awake }
        XCTAssertEqual(corner.moves, 0)
        XCTAssertEqual(corner.view.frame.size, NSSize(width: 72, height: 72))
        XCTAssertNil(corner.view.hitTest(NSPoint(x: corner.view.frame.midX, y: corner.view.frame.midY)))
        XCTAssertEqual(corner.view.image?.height, 72 * Int(card.window?.backingScaleFactor ?? 2))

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
        try show(agent(.awake, turns: 2))
        try await wait("done") { corner.shown?.mood == .done }
        try show(agent(.awake, turns: 2))
        try await wait("awake again") { corner.shown?.mood == .awake }

        // It waits for the user without moving again, and nothing is left that runs.
        let before = corner.moves
        try show(agent(.ask, turns: 2))
        try await wait("asks") { corner.shown?.mood == .ask }
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(corner.moves, before + 1)
        XCTAssertEqual(corner.view.layer?.sublayers?.first?.animationKeys() ?? [], [])
        try show(agent(.ask, turns: 2), isCovered: true)
        let covered = corner.moves
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(corner.moves, covered)
        XCTAssertTrue(corner.view.isCovered)

        // Without movement only the picture changes.
        try show(agent(.work, turns: 2), mayMove: false)
        try await wait("work") { corner.shown?.mood == .work }
        XCTAssertEqual(corner.moves, covered)

        show(nil)
        XCTAssertNil(corner.view.superview)
        XCTAssertNil(corner.view.image)
    }

    func testAPictureThatIsMissingIsTheOneAwake() async throws {
        try FileManager.default.removeItem(at: folder.appending(path: "s/claude/work.png"))
        try Data("broken".utf8).write(to: folder.appending(path: "s/claude/ask.png"))
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        let card = try card(rig), corner = make()
        XCTAssertEqual(try character().pictures(for: .awake).map(\.lastPathComponent), ["awake.png"])
        try put(.gray, "idle.png")
        XCTAssertEqual(try character().pictures(for: .awake).map(\.lastPathComponent), ["idle.png"])
        for mood in [Skin.Mood.work, .ask] {
            corner.show(try agent(mood, key: "\(mood)"), on: card, isCovered: false, mayMove: true)
            try await wait("\(mood)") { corner.shown?.mood == mood }
            XCTAssertEqual(corner.shown?.file.lastPathComponent, "awake.png")
        }
        corner.show(nil, on: nil, isCovered: false, mayMove: false)
    }

    func testItIsFaintWhileThereIsTextBelow() async throws {
        let rig = try Rig(plan: .init(program: .blank))
        defer { rig.end() }
        try await wait("a size") { rig.pane("p-1").size.count == 2 }
        let card = try card(rig), corner = make(), columns = rig.pane("p-1").size[0]
        try await wait("the columns") { card.terminalOutput?.columns == columns }
        corner.show(try agent(.awake), on: card, isCovered: false, mayMove: true)
        rig.pane("p-1").write("\u{1B}[2J\u{1B}[Hshort")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(corner.isFaint)
        rig.pane("p-1").write("\u{1B}[2;1H" + String(repeating: "x", count: columns))
        try await wait("faint") { corner.isFaint }
        XCTAssertEqual(corner.view.opacity, CornerCharacter.faint)
        rig.pane("p-1").write("\u{1B}[2J")
        try await wait("clear again") { !corner.isFaint }
        corner.show(nil, on: nil, isCovered: false, mayMove: false)
    }

    func testTheStageShowsItOnlyIfItIsWantedAndMakesRoom() async throws {
        let first = AgentItem(
            key: "host-p-1:p-1", pane: PaneInfo(hostID: "host-p-1", hostLabel: "mac", paneID: "p-1", session: "main", windowName: "w", cwd: "/tmp", backendKind: .native, windowID: "w-p-1"),
            provider: .claude, state: .running, displayName: "w"
        )
        let rig = try Rig(plan: .init(program: .blank), item: first), stage = rig.stage
        defer { rig.end() }
        XCTAssertNil(stage.corner)
        stage.refreshTabBar()
        XCTAssertNil(stage.corner)

        rig.main.skins = SkinFolder(folder)
        (rig.main.appState.config.skin, rig.main.appState.config.cornerCharacter) = ("s", true)
        rig.main.showCorner()
        try await wait("the character") { stage.corner?.shown?.mood == .work }
        XCTAssertTrue(try stage.corner?.view.isDescendant(of: card(rig)) == true)

        stage.showNotificationToast(NotificationEvent(itemKey: "", title: "t", body: "b", reason: .unreadDone, paneID: ""), durationMs: 60000)
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        stage.dismissToastForTesting()
        try await wait("it is back") { stage.corner?.view.isCovered == false }

        // It waits behind the picture of an agent that starts.
        stage.show(try XCTUnwrap(AgentStart(command: "claude", name: "Claude", skin: SkinFolder(folder).skin("s"))), in: first)
        XCTAssertEqual(stage.corner?.view.isCovered, true)
        rig.pane("p-1").write("Welcome")
        try await wait("the agent is there") { stage.corner?.view.isCovered == false }

        // The other pane is a shell.
        rig.take(.split)
        try await wait("none for a shell") { stage.corner?.view.superview == nil }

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

    func testTheConfigKeepsIt() throws {
        var config = NekoxConfig.defaults()
        XCTAssertFalse(config.cornerCharacter)
        XCTAssertFalse(ConfigStore.serialize(config).contains("corner"))
        config.cornerCharacter = true
        XCTAssertTrue(try ConfigStore.parse(tomlString: ConfigStore.serialize(config)).cornerCharacter)
    }
}
