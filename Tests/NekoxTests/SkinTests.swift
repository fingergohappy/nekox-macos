import AppKit
@testable import Nekox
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
        ]
        for (command, family) in known { XCTAssertEqual(ModelFamily(command: command), family, command) }
        for command in ["pi", "agy", "opencode", "claude", "A=b codex"] { XCTAssertTrue(ModelFamily.isAgent(command: command), command) }
        for command in ["", "zsh", "env", "python a.py"] { XCTAssertFalse(ModelFamily.isAgent(command: command), command) }
    }

    private func write(_ json: String, to name: String, pictures: [String] = []) throws {
        let skin = folder.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: skin, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: skin.appending(path: "skin.json"))
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        for picture in pictures { try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: skin.appending(path: picture)) }
    }

    func testASkinIsAFolderAndWhatIsWrongInItDoesNotCount() async throws {
        try write(#"{"name":"Girls","author":"A","link":"https://example.com/a","license":"L","models":{"claude":{"image":"c.png","color":"D97706"},"gpt":"g.png","gemini":{"image":"../b/x.png"},"deepseek":7},"cat":"cat.png"}"#, to: "b", pictures: ["c.png", "cat.png", "x.png"])
        try write("{ not json", to: "broken")
        try write(#"{"link":"file:///etc/passwd"}"#, to: "a")
        try Data("x".utf8).write(to: folder.appending(path: "file"))
        let skins = SkinFolder(folder)
        XCTAssertEqual(skins.all().map(\.id), ["a", "b"])
        XCTAssertNil(skins.skin("a")?.link)
        for none in ["", "broken", "missing", "../\(folder.lastPathComponent)/b", ".."] { XCTAssertNil(skins.skin(none), none) }
        XCTAssertEqual(SkinFolder(folder.appending(path: "nowhere")).all(), [])

        let skin = try XCTUnwrap(skins.skin("b"))
        XCTAssertEqual([skin.name, skin.author, skin.link?.absoluteString, skin.license], ["Girls", "A", "https://example.com/a", "L"])
        func name(_ family: ModelFamily?) -> String? { skin.picture(for: family)?.file.lastPathComponent }
        XCTAssertEqual(name(.claude), "c.png")
        XCTAssertEqual(skin.picture(for: .claude)?.color, ThemeColorHex("D97706"))
        XCTAssertEqual([skin.picture(for: .claude)?.author, skin.picture(for: nil)?.author], ["A", ""])
        // Missing, outside of the folder, wrong, not listed, and not known.
        for family in [.gpt, .gemini, .deepseek, .kimi, nil] as [ModelFamily?] { XCTAssertEqual(name(family), "cat.png") }

        let image = await SkinPicture.first(of: skin.pictures(for: .claude), height: 250)?.image
        XCTAssertEqual(image.map { [$0.width, $0.height] }, [200, 250])
        // One that cannot be read.
        try Data("no picture".utf8).write(to: folder.appending(path: "b/c.png"))
        let next = await SkinPicture.first(of: skin.pictures(for: .claude), height: 250)?.picture
        XCTAssertEqual(next?.file.lastPathComponent, "cat.png")
    }

    func testTheConfigKeepsTheSkinAndSaysNothingWithoutOne() throws {
        var config = NekoxConfig.defaults()
        XCTAssertFalse(ConfigStore.serialize(config).contains("skin"))
        config.skin = "a \"b\""
        XCTAssertEqual(try ConfigStore.parse(tomlString: ConfigStore.serialize(config)).skin, config.skin)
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
