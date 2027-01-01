import AppKit
@testable import Nekox
import SwiftUI
import XCTest

@MainActor
final class SkinTests: XCTestCase {
    private var folder = URL(filePath: "/")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nekox-skins-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    func testTheModelTellsTheFamilyAndNotTheProvider() {
        let known: [(String, ModelFamily)] = [
            ("claude-opus-5-6", .claude), ("openrouter/anthropic/claude-sonnet-5", .claude), ("us.anthropic.claude-haiku-5-5-v1:0", .claude),
            ("sonnet:high", .claude), ("opus[1m]", .claude), ("opusplan", .claude), ("Claude Opus 4.5 (Thinking)", .claude),
            ("gpt-6.3-astra", .gpt), ("openai/gpt-4o-mini", .gpt), ("xixiapi/gpt-6.3-astra", .gpt), ("o3", .gpt), ("o4-mini", .gpt), ("codex-mini-latest", .gpt), ("gpt-oss-120b", .gpt),
            ("gemini-4-neon", .gemini), ("google-ai-ultra/gemini-4-neon:low", .gemini), ("Gemini 3 Pro", .gemini),
            ("deepseek/deepseek-v4-pro", .deepseek), ("deepseek-r1-distill-qwen-32b", .deepseek), ("gemini/deepseek-flash", .deepseek),
            ("x-ai/grok-4", .grok), ("grok4", .grok), ("moonshotai/kimi-k2", .kimi), ("qwen3-coder", .qwen), ("QwQ-32B", .qwen),
        ]
        for (name, family) in known { XCTAssertEqual(ModelFamily(model: name), family, name) }
        for name in ["", "default", "auto", "llama-4", "mistral-large", "deepseek/", "openai/whisper", "deepseek/other-1", "google/gemma-3", "o", "ox", "unknown\nmodel"] {
            XCTAssertNil(ModelFamily(model: name), name)
        }
    }

    func testTheCommandTellsTheFamilyOnlyIfItIsSure() {
        let known: [(String, ModelFamily?)] = [
            ("claude", .claude), ("claude --resume", .claude), ("codex", .gpt), ("/opt/homebrew/bin/codex --search", .gpt), ("gemini", .gemini),
            ("pi", nil), ("agy", nil), ("opencode", nil), ("agy --dangerously-skip-permissions", nil),
            ("pi --model deepseek/deepseek-v4-pro", .deepseek), ("pi --provider google-ai-ultra --model gemini-4-neon", .gemini), ("pi --model=sonnet:high", .claude),
            ("opencode -m anthropic/claude-opus-5", .claude), ("agy --model 'Claude Opus 4.5'", .claude), ("claude --model deepseek-chat", .deepseek),
            ("codex -c model=\"gpt-5\"", .gpt), ("codex -c model=qwen3", .qwen), ("pi --model foo", nil), ("claude --model foo", nil), ("pi --model", nil),
            ("pi --models 'gemini-*'", nil), ("pi \"compare --model gemini\"", nil), ("pi -- --model gemini", nil),
            ("ANTHROPIC_MODEL=kimi-k2 claude", .kimi), ("env ANTHROPIC_BASE_URL=https://x.y claude", nil), ("FOO=1 claude", .claude),
            ("", nil), ("zsh", nil), ("python train.py --model qwen3", nil),
            // The short names of users.
            ("cl", .claude), ("clt --resume", .claude), ("cltt", .claude), ("~/bin/cl", .claude), ("claude-dev", .claude), ("cx", .gpt), ("cxy", .gpt),
            ("clear", nil), ("clang a.c", nil), ("clang-format", nil), ("cloc .", nil), ("click", nil), ("clojure", nil), ("clickhouse", nil), ("cxxfilt", nil),
        ]
        for (command, family) in known { XCTAssertEqual(ModelFamily(command: command), family, command) }
        for command in ["pi", "agy", "opencode", "claude", "A=b codex"] { XCTAssertTrue(ModelFamily.isAgent(command: command), command) }
        for command in ["", "zsh", "env", "python a.py", "clear", "clang", "cloc", "/usr/bin/clang++", "cls", "cxx"] { XCTAssertFalse(ModelFamily.isAgent(command: command), command) }
    }

    private func picture(_ color: NSColor = .orange, width: Int = 400, height: Int = 500) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func put(_ data: Data, _ path: String) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    private func put(_ text: String, _ path: String) throws { try put(Data(text.utf8), path) }

    func testASkinIsAFolderAndWhatIsWrongInItDoesNotCount() async throws {
        try put(#"{"name":"Girls","author":"A","link":"https://example.com/a","license":"L"}"#, "b/skin.json")
        try put("{ not json", "broken/skin.json")
        try put(#"{"name":7,"author":"B","link":"file:///etc/passwd"}"#, "a/skin.json")
        try put("x", "file")
        let skins = SkinFolder(folder)
        XCTAssertEqual(skins.all().map(\.id), ["a", "b"])
        XCTAssertEqual([skins.skin("a")?.name, skins.skin("a")?.author, skins.skin("a")?.link?.absoluteString], ["a", "B", nil])
        for none in ["", "broken", "missing", "../\(folder.lastPathComponent)/b", ".."] { XCTAssertNil(skins.skin(none), none) }
        XCTAssertEqual(SkinFolder(folder.appending(path: "nowhere")).all(), [])

        // Without a choice, and for a skin that is gone, it is the cat.
        for id in ["", "broken", "missing"] { XCTAssertEqual(skins.chosen(id), .cat, id) }
        XCTAssertEqual(skins.chosen("b")?.id, "b")
        try put("{}", "none/skin.json")
        XCTAssertNil(skins.chosen(SkinFolder.none))
        XCTAssertEqual(skins.all().map(\.id), ["a", "b"])

        for name in ["claude/awake.png", "default/awake.png", "gpt/sleep.png"] { try put(try picture(), "b/\(name)") }
        let skin = try XCTUnwrap(skins.skin("b"))
        XCTAssertEqual([skin.name, skin.author, skin.link?.absoluteString, skin.license], ["Girls", "A", "https://example.com/a", "L"])
        XCTAssertEqual(skin.character(for: .claude)?.author, "A")
        // Not awake anywhere, no folder, and not known.
        for family in [.gpt, .kimi, nil] as [ModelFamily?] {
            XCTAssertEqual(skin.character(for: family)?.awake.deletingLastPathComponent().lastPathComponent, "default")
            XCTAssertEqual(skin.character(for: family)?.author, "")
        }

        let first = await SkinPicture.first(of: skin.pictures(for: .claude), height: 250)
        XCTAssertEqual(first.map { [$0.image.width, $0.image.height] }, [200, 250])
        // One that cannot be read.
        try put("no picture", "b/claude/awake.png")
        let next = await SkinPicture.first(of: skin.pictures(for: .claude), height: 250)
        XCTAssertEqual(next?.picture.author, "")
        // What is changed counts the next time.
        try put(try picture(), "b/kimi/awake.png")
        XCTAssertEqual(skins.skin("b")?.character(for: .kimi)?.author, "A")
    }

    func testTheCatStepsInWhereASkinHasNoPicture() async throws {
        try put("{}", "s/skin.json")
        try put(try picture(), "s/claude/awake.png")
        let skin = try XCTUnwrap(SkinFolder(folder).skin("s")), cat = try XCTUnwrap(Skin.Character.cat)
        XCTAssertEqual(skin.character(for: .gpt), cat)
        XCTAssertEqual(skin.character(for: nil), cat)
        XCTAssertNotEqual(skin.character(for: .claude), cat)
        try put("no picture", "s/claude/awake.png")
        let shown = await SkinPicture.first(of: skin.pictures(for: .claude), height: 250)
        XCTAssertEqual(shown?.picture.file, cat.awake)
        XCTAssertEqual(shown?.picture.author, "")
    }

    func testTheCatIsThereForEveryModelAndHasNoAuthor() async throws {
        for family in ModelFamily.allCases.map(Optional.some) + [nil] { XCTAssertEqual(Skin.cat.character(for: family), Skin.Character.cat) }
        XCTAssertEqual(AgentStart(command: "pi", name: "Pi", skin: .cat)?.pictures.map(\.author), [""])
        XCTAssertNil(AgentStart(command: "zsh", name: "Shell", skin: .cat))
        XCTAssertNil(AgentStart(command: "pi", name: "Pi", skin: nil))
        let shown = await SkinPicture.first(of: Skin.cat.pictures(for: nil), height: 480)
        XCTAssertEqual(shown?.image.height, 480)
    }

    func testTheNamesOfThePicturesSayWhatTheyAreFor() throws {
        try put("{}", "s/skin.json")
        let numbers = Array(1 ... 14)
        for name in ["awake.jpg", "awake.gif", "awake.png", "Sleep.PNG", "sleep-0.png", "sleep-x.png", "sleep-10.png", "sleep-2.png", "sleep-2.webp", "half.txt", "notes.md", ".wake-1.png", "work-3.png", "work.gif", "ask-1.webp"] + numbers.map({ "wake-\($0).png" }) {
            try put("x", "s/claude/\(name)")
        }
        let character = try XCTUnwrap(SkinFolder(folder).skin("s")?.character(for: .claude))
        XCTAssertEqual(character.awake.lastPathComponent, "awake.png")
        XCTAssertEqual(character.sleep?.lastPathComponent, "Sleep.PNG")
        XCTAssertEqual(character.gestures.map(\.lastPathComponent), ["sleep-2.webp", "sleep-10.png"])
        XCTAssertNil(character.half)
        XCTAssertEqual(character.work.map(\.lastPathComponent), ["work.gif", "work-3.png"])
        XCTAssertEqual(character.ask.map(\.lastPathComponent), ["ask-1.webp"])
        XCTAssertEqual(character.done, [])
        XCTAssertEqual(character.wakings.map(\.lastPathComponent), numbers.prefix(Skin.limit).map { "wake-\($0).png" })
    }

    func testPosesThatBelongTogetherAreOneAction() throws {
        try put("{}", "s/skin.json")
        for name in ["awake", "work", "work-2", "work-type-1", "work-type-2", "work-type-5", "work-type-x", "work-type-01", "work-3-1", "ask", "ask-wave-2", "ask-wave-1", "awake-blink-1", "awake-tail-1", "awake-tail-2", "sleep-a-1", "idle-2", "idle-yawn-1"] {
            try put("x", "s/claude/\(name).png")
        }
        let character = try XCTUnwrap(SkinFolder(folder).skin("s")?.character(for: .claude))
        func names(_ state: String) -> [[String]]? { character.actions[state]?.map { $0.poses.map { $0.deletingPathExtension().lastPathComponent } } }
        XCTAssertEqual(names("work"), [["work-type-1", "work-type-2"]])
        XCTAssertEqual(names("ask"), [["ask-wave-1", "ask-wave-2"]])
        XCTAssertEqual(names("awake"), [["awake-blink-1"], ["awake-tail-1", "awake-tail-2"]])
        XCTAssertEqual(names("done"), [])
        XCTAssertNil(names("sleep"))
        // Not with the one that has a number, nor with the one awake that steps in.
        XCTAssertEqual(names("idle"), [])
        // They are no pictures of their own.
        XCTAssertEqual(character.work.map(\.lastPathComponent), ["work.png", "work-2.png"])
        for state in ["idle", "work", "ask", "done", "awake"] {
            for count in 1 ... Skin.Action.most {
                let steps = Skin.Action(state, Array(repeating: character.awake, count: count)).steps
                XCTAssertLessThan(steps.map(\.seconds).reduce(0, +), 1.5)
                XCTAssertTrue(steps.allSatisfy { (0 ..< count).contains($0.pose) })
            }
        }
    }

    /// Each can be taken out by itself, so this counts none of them.
    func testThePosesOfTheCatFitItsPictures() throws {
        let cat = try XCTUnwrap(Skin.Character.cat)
        for (state, actions) in cat.actions where !actions.isEmpty {
            let still = try XCTUnwrap(SkinPicture(cat.awake.deletingLastPathComponent().appending(path: "\(state).webp")))
            for file in actions.flatMap(\.poses) {
                let pose = try XCTUnwrap(SkinPicture(file), file.lastPathComponent)
                XCTAssertEqual(pose.width, pose.height, file.lastPathComponent)
                XCTAssertTrue((1 ... 1.5).contains(Double(pose.height) / Double(still.height)), file.lastPathComponent)
            }
        }
    }

    func testTheCatMovesOnceWhenTheLauncherOpens() async throws {
        let store = SkinPictures(), cat = Skin.cat.pictures(for: nil)
        XCTAssertFalse(cat[0].actions.isEmpty)
        UserActivity.forget()
        let begun = ContinuousClock.now
        await store.show(cat, height: 300, mayMove: true)
        XCTAssertGreaterThan(store.beats, 0)
        XCTAssertNil(store.pose)
        XCTAssertGreaterThan(ContinuousClock.now - begun, SkinPictures.pause)
        // Not again for the next one in the list.
        let beats = store.beats
        await store.show(cat, height: 200, mayMove: true)
        XCTAssertEqual(store.beats, beats)
        // Nor for somebody who goes on with a key, or who wants none of it.
        let other = SkinPictures()
        async let shown: Void = other.show(cat, height: 300, mayMove: true)
        try await Task.sleep(for: .milliseconds(200))
        UserActivity.noteKey()
        await shown
        XCTAssertEqual(other.beats, 0)
        UserActivity.forget()
        let still = SkinPictures()
        await still.show(cat, height: 300)
        XCTAssertEqual(still.beats, 0)
    }

    func testTheRhythmStaysWithinItsLimits() throws {
        func rhythm(_ json: String) throws -> Skin.Rhythm? {
            try put(#"{"rhythm":"# + json + "}", "s/skin.json")
            return SkinFolder(folder).skin("s")?.rhythm
        }
        for json in ["null", "7", "{}", #"{"shortest":"a","longest":null}"#] { XCTAssertEqual(try rhythm(json), Skin.Rhythm(), json) }
        XCTAssertEqual(try rhythm(#"{"shortest":20,"longest":40,"half":1.5}"#), Skin.Rhythm(pause: 20 ... 40, half: 1.5))
        XCTAssertEqual(try rhythm(#"{"shortest":-1,"longest":1e9,"half":0}"#), Skin.Rhythm(pause: 2 ... 600, half: 0.1))
        XCTAssertEqual(try rhythm(#"{"shortest":30,"longest":3,"half":99}"#), Skin.Rhythm(pause: 30 ... 30, half: 5))
    }

    func testAFolderWithAnyNumberOfFilesKeepsNobodyWaiting() async throws {
        let many = folder.appending(path: "s/claude")
        try put("{}", "s/skin.json")
        try put(try picture(), "s/claude/awake.png")
        try put(try picture(), "s/gpt/awake.png")
        for (number, family) in (Array(repeating: "claude", count: 20000) + Array(repeating: "gpt", count: 3000)).enumerated() {
            XCTAssertEqual(close(open(folder.appending(path: "s/\(family)/\(number).png").path, O_CREAT | O_WRONLY, 0o600)), 0)
        }
        XCTAssertEqual(SkinFolder(folder).skin("s")?.character(for: .gpt)?.awake.deletingLastPathComponent().lastPathComponent, "gpt")
        XCTAssertTrue((SkinFile.mostNames - 2 ... SkinFile.mostNames).contains(SkinFile.names(in: many).count))

        var config = NekoxConfig.defaults()
        (config.hosts, config.skin, config.cornerCharacter, config.axonSocketPath, config.axonURL) = ([], "s", false, "", "")
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { main.shutdown() }
        main.skins = SkinFolder(folder)
        let begun = ContinuousClock.now
        main.appState.config.cornerCharacter = true
        main.showCorner()
        let taken = ContinuousClock.now - begun
        XCTAssertLessThan(taken, .milliseconds(20))
        // The cat is there until then.
        XCTAssertEqual(main.stageViewController.cornerLook?.skin, .cat)
        main.openAgentLauncher(host: HostConfig(id: "mac", label: "mac", local: true), sessionName: "s", cwd: "~", isAxon: true)
        let launcher = try XCTUnwrap(main.agentLauncher)
        XCTAssertEqual(launcher.skin, .cat)
        for _ in 0 ..< 200 where launcher.skin == .cat { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(launcher.skin?.id, "s")
        XCTAssertEqual(main.stageViewController.cornerLook?.skin.id, "s")
        // The next time it is known at once.
        main.openAgentLauncher(host: HostConfig(id: "mac", label: "mac", local: true), sessionName: "s", cwd: "~", isAxon: true)
        XCTAssertEqual(main.agentLauncher?.skin?.id, "s")
        main.appState.config.skin = SkinFolder.none
        main.openAgentLauncher(host: HostConfig(id: "mac", label: "mac", local: true), sessionName: "s", cwd: "~", isAxon: true)
        XCTAssertNil(main.agentLauncher?.skin)
    }

    func testWhatTheUserHasPassedIsNotOpened() async throws {
        for number in 0 ..< 12 { try put(try picture(width: 2000, height: 2000), "\(number).png") }
        let store = SkinPictures(), before = await SkinDecoder.windows.count
        var last: Task<Void, Never>?
        for number in 0 ..< 12 {
            last?.cancel()
            let file = folder.appending(path: "\(number).png")
            last = Task { await store.show([.init(file: file, author: ""), .init(file: file, author: "")], height: 400) }
            // It has begun before the next one comes, on a Mac of any speed.
            for _ in 0 ..< 3 { await Task.yield() }
        }
        await last?.value
        XCTAssertEqual(store.shown?.picture.file.lastPathComponent, "11.png")
        let count = await SkinDecoder.windows.count - before
        XCTAssertLessThan(count, 6)
    }

    func testTheLauncherHasRoomForEverythingAtAnyWidth() async throws {
        let store = SkinPictures(), name = String(repeating: "a long name ", count: 12)
        try put(try picture(.orange), "a.png")
        let pictures = [Skin.Picture(file: folder.appending(path: "a.png"), author: name)]
        await store.show(pictures, height: 300)
        /// The columns in which something is drawn over the card, and how dark the light is at the very edge.
        func columns(_ width: CGFloat, _ height: CGFloat = 700) throws -> ClosedRange<Int>? {
            let view = NSHostingView(rootView: LauncherWithSkin(pictures: pictures, store: store, width: 460, palette: ThemePresets.crispDark) { Color.clear.frame(height: 200) }.frame(width: width, height: height))
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / width
            func alpha(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
            for x in stride(from: 0, to: rep.pixelsWide, by: 8) { XCTAssertLessThan(alpha(x, 0), 0.02, "the light is cut off at the top, \(width) wide") }
            let found = (0 ..< rep.pixelsWide).filter { x in (0 ..< Int(190 * scale)).contains { alpha(x, $0) > 0.6 } }
            return found.first.map { Int(CGFloat($0) / scale) ... Int(CGFloat(found.last ?? 0) / scale) }
        }
        for width in [1000, 460, 340, 290] as [CGFloat] {
            let found = try XCTUnwrap(columns(width), "\(width)"), card = (width - min(460, width - 48)) / 2
            XCTAssertGreaterThanOrEqual(CGFloat(found.lowerBound), card, "\(width)")
            XCTAssertLessThanOrEqual(CGFloat(found.upperBound), width - card, "\(width)")
        }
        XCTAssertNil(try columns(220))
        XCTAssertNil(try columns(1000, 560))
    }

    func testAChangeDuringAReadIsSeenByWhoeverAsksAfterIt() async throws {
        try put("{}", "s/skin.json")
        try put(try picture(), "s/claude/awake.png")
        let reader = SkinReader(), skins = SkinFolder(folder)
        let first = Task { await reader.read("s", in: skins) }
        for _ in 0 ..< 3 { await Task.yield() }
        // It has read all, and has not come back with it.
        func hold() { Thread.sleep(forTimeInterval: 0.3) }
        hold()
        try put(try picture(), "s/gpt/awake.png")
        let second = await reader.read("s", in: skins), before = await first.value
        XCTAssertEqual(before?.character(for: .gpt), Skin.Character.cat)
        XCTAssertEqual(second?.character(for: .gpt)?.awake.lastPathComponent, "awake.png")
        XCTAssertNotEqual(second?.character(for: .gpt), Skin.Character.cat)
        XCTAssertEqual(reader.known("s", in: skins), second)
    }

    func testHoweverOftenSomebodyAsksNoMoreThanOneReadWaits() async throws {
        try put("{}", "s/skin.json")
        try put(try picture(), "s/claude/awake.png")
        let reader = SkinReader(), skins = SkinFolder(folder)
        let all = (0 ..< 20).map { _ in Task { await reader.all(in: skins).map(\.id) } }
        for task in all {
            let found = await task.value
            XCTAssertEqual(found, ["s"])
        }
        XCTAssertLessThanOrEqual(reader.reads, 2)
    }

    func testTheNumberOfAFileCanBeOfAnySize() {
        var hasher = Hasher(), about = stat()
        about.st_ino = .max
        SkinFile.add(about, to: &hasher)
        about.st_ino = 1
        var other = Hasher()
        SkinFile.add(about, to: &other)
        XCTAssertNotEqual(hasher.finalize(), other.finalize())
    }

    func testNothingOutsideOfTheSkinIsOpened() throws {
        let files = FileManager.default
        try put("{}", "s/skin.json")
        try put(try picture(), "secret.png")
        try put(try picture(), "other/awake.png")
        try put(try picture(), "s/default/real.png")
        func link(_ path: String, to target: String) throws { try files.createSymbolicLink(atPath: folder.appending(path: path).path, withDestinationPath: target) }
        try link("s/default/awake.png", to: "real.png")
        try link("s/default/sleep.png", to: folder.appending(path: "secret.png").path)
        try link("s/default/half.png", to: "../../secret.png")
        try link("s/default/wake-1.png", to: "nowhere.png")
        try files.createDirectory(at: folder.appending(path: "s/default/wake-2.png"), withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(folder.appending(path: "s/default/wake-3.png").path, 0o600), 0)
        try link("s/claude", to: folder.appending(path: "other").path)
        try files.createDirectory(at: folder.appending(path: "t"), withIntermediateDirectories: true)
        try link("t/skin.json", to: folder.appending(path: "s/skin.json").path)

        let skin = try XCTUnwrap(SkinFolder(folder).skin("s")), character = try XCTUnwrap(skin.character(for: .claude))
        XCTAssertEqual(character.awake.lastPathComponent, "real.png")
        XCTAssertEqual([character.sleep, character.half], [nil, nil])
        XCTAssertEqual(character.wakings, [])
        XCTAssertNil(SkinFolder(folder).skin("t"))
        // It was an ordinary file when it was found.
        try files.removeItem(at: character.awake)
        try files.createSymbolicLink(at: character.awake, withDestinationURL: folder.appending(path: "secret.png"))
        XCTAssertNil(SkinPicture(character.awake))
    }

    func testAPictureThatIsTooLargeOrOfAnotherKindIsNotRead() throws {
        func read(_ data: Data) throws -> SkinPicture? {
            try put(data, "a.png")
            return SkinPicture(folder.appending(path: "a.png"))
        }
        XCTAssertNotNil(try read(picture(width: SkinPicture.largest, height: 10)))
        XCTAssertNil(try read(picture(width: SkinPicture.largest + 1, height: 10)))
        let tiff = try XCTUnwrap(NSBitmapImageRep(data: picture(width: 20, height: 20))?.tiffRepresentation)
        XCTAssertNil(try read(tiff))
        XCTAssertNil(try read(Data(count: SkinFile.largest + 1)))
        XCTAssertNil(try read(Data()))
    }

    func testTheLightHasTheColourOfThePicture() async throws {
        func color(_ of: NSColor) async throws -> ThemeColorHex? {
            try put(try picture(of), "a.png")
            return await SkinPicture.first(of: [.init(file: folder.appending(path: "a.png"), author: "")], height: 100)?.color
        }
        let orange = try await color(NSColor(srgbRed: 0.6, green: 0.3, blue: 0.1, alpha: 1))
        let parts = try XCTUnwrap(orange)
        XCTAssertGreaterThan(parts.red, 220)
        XCTAssertGreaterThan(parts.green, parts.blue)
        for none in [NSColor(white: 0.2, alpha: 1), .clear] {
            let found = try await color(none)
            XCTAssertNil(found)
        }
    }

    // MARK: Pictures that move

    /// Red on the left for 0.1 s. The second frame, for 0.25 s, is only the blue part that is new on the right.
    private static let moving = [
        "webp": "UklGRoQAAABXRUJQVlA4WAoAAAASAAAAJwAAMQAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAA8AADEAAGQAAAJWUDhMDwAAAC8PQAwABxD9j/4HIqL/AQBBTk1GKAAAAAwAAAoAAA8AAAkAAPoAAABWUDhMDwAAAC8PQAIABxDR//4HIqL/AQA=",
        "png": "iVBORw0KGgoAAAANSUhEUgAAACgAAAAyCAYAAAAus5mQAAAACGFjVEwAAAACAAAAAPONk3AAAAAaZmNUTAAAAAAAAAAoAAAAMgAAAAAAAAAAAAEACgABCGUgJwAAAFZJREFUeJztzrERwDAMAzEp++/sjJACTvfoyfs9M2fAzqzsvzx/nt9QoCpQFagKVAWqAlWBqkBVoCpQFagKVAWqAlWBqkBVoCpQFagKVAWqAlWBqkD1AiZBAmTxYdF6AAAAGmZjVEwAAAABAAAAEAAAAAoAAAAYAAAAFAABAAQAASFlR2cAAAAdZmRBVAAAAAJ4nGNkYPj/n4ECwESJ5lEDRg2AAQAkLAISzIrNVgAAAABJRU5ErkJggg==",
        "gif": "R0lGODlhKAAyAIEAAAAAAP8AAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQFCgAAACwAAAAAKAAyAAAInQADCBxIsGAAAAgTKlzIMKHBhwMbSpwIEeLEiwsrPsTIEYBGgx0xfiwY8uJIgiUpnhSYUuJKli0ZvjwYM+PLmjZX4lQ4c6fDmz49AvXZM2hRokN3HlWaFOdSp01rPpUaNeZUq1VbXtWaNeVWr11LfhUbNuRYs2U7nlWbluNat21FxjU5V6VOo3Vd5m34Vu5dpH+ZBoY6mGphrIdbBgQAIfkEBRkAAAAsGAAUABAACgCBAAAA/wAAAAD/AAAACBcABQgcSLCgwYMIEypcyLChw4cQIx4MCAA7",
    ]

    func testAPictureThatMovesTellsItsFramesAndTimes() throws {
        for (kind, text) in Self.moving {
            try put(try XCTUnwrap(Data(base64Encoded: text)), "a.\(kind)")
            let picture = try XCTUnwrap(SkinPicture(folder.appending(path: "a.\(kind)")), kind)
            XCTAssertEqual(picture.delays.count, 2, kind)
            for (delay, right) in zip(picture.delays, [0.1, 0.25]) { XCTAssertEqual(delay, right, accuracy: 0.001, kind) }
            // Each frame is whole, in any order, and as large as it is shown.
            for (index, isBlue) in [(1, true), (0, false), (1, true), (0, false), (0, false)] {
                let image = try XCTUnwrap(picture.frame(index, height: 25), kind), rep = NSBitmapImageRep(cgImage: image)
                XCTAssertEqual([image.width, image.height], [20, 25], kind)
                XCTAssertGreaterThan(rep.colorAt(x: 3, y: 12)?.redComponent ?? 0, 0.8, kind)
                XCTAssertEqual((rep.colorAt(x: 16, y: 12)?.alphaComponent ?? 0) > 0.9, isBlue, "\(kind) \(index)")
            }
        }
    }

    func testOneThatGoesBeyondTheLimitsStandsStill() throws {
        func delays(_ count: Int, _ seconds: Double, width: Int = 20) throws -> Int? {
            let data = NSMutableData()
            let image = try XCTUnwrap(NSBitmapImageRep(data: picture(width: width, height: 20))?.cgImage)
            let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, count, nil))
            for _ in 0 ..< count { CGImageDestinationAddImage(target, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds]] as CFDictionary) }
            XCTAssertTrue(CGImageDestinationFinalize(target))
            try put(data as Data, "a.gif")
            let picture = SkinPicture(folder.appending(path: "a.gif"))
            XCTAssertNotNil(picture?.frame(height: 20))
            return picture?.delays.count
        }
        XCTAssertEqual(try delays(3, 0.1), 3)
        XCTAssertEqual(try delays(1, 0.1), 0)
        XCTAssertEqual(try delays(SkinPicture.mostFrames + 1, 0.05), 0)
        XCTAssertEqual(try delays(3, 9), 0)
        XCTAssertEqual(try delays(3, 0.02), 0)
        XCTAssertEqual(try delays(3, 0.1, width: SkinPicture.largestMoving + 1), 0)
    }

    func testTheConfigKeepsTheSkinAndSaysNothingWithoutOne() throws {
        var config = NekoxConfig.defaults()
        XCTAssertFalse(ConfigStore.serialize(config).contains("skin"))
        (config.skin, config.skinMotion) = ("a \"b\"", false)
        let read = try ConfigStore.parse(tomlString: ConfigStore.serialize(config))
        XCTAssertEqual(read.skin, config.skin)
        XCTAssertFalse(read.skinMotion)
    }

    func testOnlyTextThatCanBeReadCountsAsTheStart() {
        func finds(_ parts: String...) -> Bool {
            var watch = TextWatch()
            return parts.contains { watch.findsText(in: Data($0.utf8)) }
        }
        XCTAssertFalse(finds("\u{1B}[?2026h\u{1B}[2J\u{1B}[H  \r\n\u{1B}[?25l", "\u{1B}]0;claude\u{07}", "\u{1B}]11;?\u{1B}\\", "\u{1B}[>4;", "1m\u{1B}(B\u{1B}=\u{1B}P+q544e\u{1B}\\"))
        XCTAssertTrue(finds("\u{1B}[", "31m", "a"))
        XCTAssertTrue(finds("\u{1B}]0;t\u{07}─"))
    }

    func testTheTerminalHasTheTextBeforeAnybodyIsTold() async throws {
        let output = TerminalOutput(write: { _ in }, resize: { _ in })
        nonisolated(unsafe) var told: [Bool] = []
        output.whenTextComes { told.append(output.lastReceived != nil) }
        output.receive(Data("\u{1B}[2J".utf8))
        XCTAssertEqual(told, [])
        output.receive(Data("a".utf8))
        output.receive(Data("b".utf8))
        XCTAssertEqual(told, [true])
    }
}
