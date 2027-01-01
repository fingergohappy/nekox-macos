import AppKit
@testable import Nekox
import XCTest

/// Pictures for the eye, and how soon a terminal has its text below a character.
/// TEST_RUNNER_NEKOX_SHOTS names the folder for the pictures, and TEST_RUNNER_NEKOX_SKINS the one of the skins, which are in no repository.
final class SkinShots: SplitTestCase {
    private static let script = """
    printf '\\033[2J\\033[H\\033[34m~/code/shop\\033[m \\033[35mmain\\033[m\\n\\033[32m❯\\033[m git log --oneline -5\\n';
    printf '\\033[33m4f1c2ab\\033[m fix(cart): keep the coupon after a reload\\n\\033[33m91d07e3\\033[m feat(search): sort by price\\n\\033[33mb6a5520\\033[m test: cover the empty cart\\n\\033[33m0e7fd18\\033[m refactor: one place for prices\\n';
    printf '\\033[34m~/code/shop\\033[m \\033[35mmain\\033[m\\n\\033[32m❯\\033[m npm test\\n\\033[32m✓\\033[m cart.test.ts\\n\\033[32m✓\\033[m search.test.ts\\n\\033[32m✓\\033[m price.test.ts\\n\\n\\033[32m❯\\033[m ';
    sleep 300
    """
    private static let presets = [
        AgentPreset(id: "1", name: "Claude Code", command: "claude"),
        AgentPreset(id: "2", name: "Codex", command: "codex"),
        AgentPreset(id: "3", name: "Agy", command: "agy --model gemini-3.5-pro"),
        AgentPreset(id: "4", name: "Pi", command: "pi --model deepseek/deepseek-v4-pro"),
    ]
    private static let pi = [
        AgentPreset(id: "1", name: "Pi", command: "pi"),
        AgentPreset(id: "2", name: "Pi · Gemini", command: "pi --model google-ai-ultra/gemini-4-neon"),
        AgentPreset(id: "3", name: "Pi · DeepSeek", command: "pi --model deepseek/deepseek-v4-pro"),
    ]

    private func folders() throws -> (shots: String, skins: SkinFolder, skin: Skin) {
        let environment = ProcessInfo.processInfo.environment
        guard let shots = environment["NEKOX_SHOTS"], let path = environment["NEKOX_SKINS"] else { throw XCTSkip("no folder for the pictures") }
        let skins = SkinFolder(URL(filePath: path, directoryHint: .isDirectory))
        return (shots, skins, try XCTUnwrap(skins.all().first))
    }

    private func terminals(in view: NSView) -> [LinkTerminalView] {
        (view as? LinkTerminalView).map { [$0] } ?? view.subviews.filter { !$0.isHidden }.flatMap { terminals(in: $0) }
    }

    private func views<T: NSView>(_ kind: T.Type, in view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { views(kind, in: $0) } }

    /// The window with what Ghostty has drawn, and above that the character of a start and the overlay.
    private func shoot(_ name: String, _ window: NSWindow?, _ main: MainWindowController? = nil) throws {
        let shots = try folders().shots
        let view = try XCTUnwrap(window?.contentView)
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        picture.size = size
        let overlay = main.flatMap { Mirror(reflecting: $0.stageViewController).descendant("overlayHostView") as? NSView }
        let above = (views(AgentStartView.self, in: view) as [NSView] + [overlay].compactMap { $0 }).filter { !$0.isHidden }
        above.forEach { $0.isHidden = true }
        view.cacheDisplay(in: view.bounds, to: picture)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        func place(_ part: NSView) -> NSRect {
            var place = part.convert(part.bounds, to: view)
            if view.isFlipped { place.origin.y = size.height - place.maxY }
            return place
        }
        for terminal in terminals(in: view) {
            if let drawn = self.picture(of: terminal) { NSGraphicsContext.current?.cgContext.draw(drawn, in: place(terminal)) }
        }
        for part in above {
            part.isHidden = false
            part.layoutSubtreeIfNeeded()
            guard let drawn = part.bitmapImageRepForCachingDisplay(in: part.bounds) else { continue }
            part.cacheDisplay(in: part.bounds, to: drawn)
            drawn.draw(in: place(part), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: "\(shots)/\(name).png"))
    }

    private func dress(_ main: MainWindowController, _ mode: String) {
        main.applyThemeSelection(.preset("crisp-\(mode)"), isPreview: false)
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 1180, height: 720), display: true)
        func item(_ id: String, _ name: String, _ provider: AgentProvider, _ state: AgentState) -> AgentItem {
            AgentItem(key: "mac:\(id)", pane: PaneInfo(hostID: "mac", hostLabel: "mac", paneID: id, session: "shop", windowName: name, cwd: "/tmp", backendKind: .native, windowID: "w-\(id)"), provider: provider, state: state, displayName: name)
        }
        main.appState.applyAxonUpdate(snapshots: [HostSnapshot(host: HostConfig(id: "mac", label: "mac", local: true), online: true, items: [
            item("p-7", "购物车优惠", .claude, .running), item("p-8", "搜索排序", .codex, .idle), item("p-9", "日志", .shell, .idle),
        ])], windows: [:])
    }

    func testLauncherPictures() async throws {
        executionTimeAllowance = 240
        let (_, skins, skin) = try folders()
        let was = L10n.shared.language
        defer { L10n.shared.language = was; SkinPlace.chosen = .beside }
        for mode in ["dark", "light"] {
            let rig = try Rig(command: Self.script, hasTheme: true), main = rig.main
            defer { rig.end() }
            L10n.shared.language = .zhHans
            dress(main, mode)
            main.skins = skins
            try await Task.sleep(for: .seconds(2))

            func open(_ presets: [AgentPreset], skin: String) throws -> AgentLauncherModel {
                main.dismissOverlay()
                main.appState.config.agentPresets = presets
                main.appState.config.skin = skin
                main.openAgentLauncher(host: HostConfig(id: "mac", label: "mac", local: true), sessionName: "shop", cwd: "~/code/shop", isAxon: true)
                let model = try XCTUnwrap(main.agentLauncher)
                model.setTemplates(.loaded([]))
                return model
            }
            _ = try open(Self.presets, skin: "")
            try await Task.sleep(for: .milliseconds(700))
            try shoot("off-\(mode)", main.window, main)
            for place in [SkinPlace.beside, .inside] {
                SkinPlace.chosen = place
                let model = try open(Self.presets, skin: skin.id)
                for (index, name) in ["claude", "codex", "agy", "pi"].enumerated() {
                    model.select(index)
                    try await Task.sleep(for: .milliseconds(700))
                    try shoot("launcher-\(place)-\(name)-\(mode)", main.window, main)
                }
                let other = try open(Self.pi, skin: skin.id)
                for (index, name) in ["unknown", "gemini", "deepseek"].enumerated() {
                    other.select(index)
                    try await Task.sleep(for: .milliseconds(700))
                    try shoot("pi-\(place)-\(name)-\(mode)", main.window, main)
                }
                // With templates it is as high as it gets.
                let full = try open(Self.presets, skin: skin.id)
                full.setTemplates(.loaded((1 ... 7).map { AgentTemplate(id: "\($0)", name: "审查 PR \($0)", command: "pi --model deepseek/deepseek-v4-pro", place: AgentTemplatePlace(sessionId: "s", sessionName: "shop", cwd: "/Users/a/code/shop")) }))
                try await Task.sleep(for: .milliseconds(700))
                try shoot("launcher-\(place)-templates-\(mode)", main.window, main)
            }
            // A window that is too narrow for both.
            SkinPlace.chosen = .beside
            main.window?.setFrame(NSRect(x: 0, y: 0, width: 860, height: 560), display: true)
            _ = try open(Self.presets, skin: skin.id)
            try await Task.sleep(for: .milliseconds(700))
            try shoot("launcher-narrow-\(mode)", main.window, main)
        }
    }

    func testStartPictures() async throws {
        let (_, _, skin) = try folders()
        let was = L10n.shared.language
        defer { L10n.shared.language = was }
        for mode in ["dark", "light"] {
            for preset in [Self.presets[0], Self.presets[3], Self.pi[0]] {
                let rig = try Rig(plan: .init(program: .blank), hasTheme: true)
                defer { rig.end() }
                L10n.shared.language = .zhHans
                dress(rig.main, mode)
                rig.stage.show(try XCTUnwrap(AgentStart(command: preset.command, name: preset.name, skin: skin)), in: rig.item("p-1"))
                try await Task.sleep(for: .seconds(2))
                XCTAssertEqual(views(AgentStartView.self, in: rig.stage.view).count, 1)
                try shoot("start-\(preset.name.replacingOccurrences(of: " ", with: "-"))-\(preset.command.contains("model") ? "known" : "own")-\(mode)", rig.main.window)
                // The first text takes it away.
                rig.pane("p-1").write("\u{1B}[?25l")
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertEqual(views(AgentStartView.self, in: rig.stage.view).count, 1)
                rig.pane("p-1").write("Welcome")
                try await wait("the character goes") { self.views(AgentStartView.self, in: rig.stage.view).isEmpty }
                try await wait("the text is there") { rig.slot("p-1").visibleTextForTesting?.contains("Welcome") == true }
            }
        }
    }

    /// From when the host sends the first text to when the terminal has it, with a character and without one.
    func testTheTerminalGetsItsTextAsSoonAsWithout() async throws {
        let (_, _, skin) = try folders()
        var times: [Bool: [Double]] = [:]
        for round in 0 ..< 24 {
            let hasSkin = round % 2 == 0
            let rig = try Rig(plan: .init(program: .blank))
            if hasSkin { rig.stage.show(try XCTUnwrap(AgentStart(command: "claude", name: "Claude", skin: skin)), in: rig.item("p-1")) }
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(views(AgentStartView.self, in: rig.stage.view).count, hasSkin ? 1 : 0)
            let output = try XCTUnwrap(terminals(in: rig.stage.view).first?.output)
            let start = ContinuousClock.now
            rig.pane("p-1").write("Welcome")
            while output.lastReceived.map({ $0 < start }) != false { try await Task.sleep(for: .microseconds(200)) }
            let time = start.duration(to: try XCTUnwrap(output.lastReceived))
            times[hasSkin, default: []].append(Double(time.components.attoseconds) / 1e15)
            rig.end()
        }
        for (hasSkin, all) in times {
            let sorted = all.sorted()
            print(String(format: "SKINTIME %@ median %.2f ms, min %.2f, max %.2f, n %d", hasSkin ? "with" : "without", sorted[sorted.count / 2], sorted[0], sorted.last!, sorted.count))
        }
    }

    func testSettingsPictures() async throws {
        let (_, skins, skin) = try folders()
        let was = L10n.shared.language, appearance = NSApp.appearance
        defer { L10n.shared.language = was; NSApp.appearance = appearance }
        L10n.shared.language = .zhHans
        for mode in ["dark", "light"] {
            let look = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            NSApp.appearance = look
            for id in ["", skin.id] {
                var config = NekoxConfig.defaults()
                config.skin = id
                let model = SettingsViewModel(initialTab: .appearance, config: config, activeSelection: .preset("crisp-\(mode)"))
                model.skins = skins
                let settings = SettingsWindowController(model: model, onSelectTheme: { _ in }, onUpdateConfig: { _ in }, onOpenConfigFile: {}, onRevealConfigFile: {})
                settings.present(relativeTo: nil, appearance: look)
                settings.window?.setContentSize(NSSize(width: 760, height: 820))
                try await Task.sleep(for: .milliseconds(900))
                try shoot("settings-\(id.isEmpty ? "none" : "chosen")-\(mode)", settings.window)
                settings.close()
            }
        }
    }
}
