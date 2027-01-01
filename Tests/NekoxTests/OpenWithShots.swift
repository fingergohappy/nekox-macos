import AppKit
@testable import Nekox
import SwiftUI
import XCTest

/// Only for the eye: TEST_RUNNER_NEKOX_SHOTS names the folder.
@MainActor
final class OpenWithShots: XCTestCase {
    private var folder = ""
    private let markPad = "/Applications/MarkPad.app/Contents/Resources/markpad {host}:{path}"

    override func setUp() async throws {
        guard let folder = ProcessInfo.processInfo.environment["NEKOX_SHOTS"] else { throw XCTSkip("no folder for the pictures") }
        self.folder = folder
        executionTimeAllowance = 240
        let language = L10n.shared.language
        addTeardownBlock { @MainActor in L10n.shared.language = language }
    }

    private func each(_ body: (_ theme: String, _ language: AppLanguage, _ name: String) async throws -> Void) async throws {
        for (theme, name) in [("crisp-dark", "dark"), ("crisp-light", "light")] {
            for (language, code) in [(AppLanguage.zhHans, ""), (.en, "-en")] {
                L10n.shared.language = language
                try await body(theme, language, name + code)
            }
        }
    }

    private func main(_ theme: String, _ language: AppLanguage) -> MainWindowController {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.theme = theme
        config.language = language.rawValue
        config.muteMobilePushWhenDesktopActive = false
        (config.axonSocketPath, config.axonURL) = ("", "")
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        addTeardownBlock { @MainActor in main.shutdown() }
        return main
    }

    func testSettings() async throws {
        try await each { theme, language, name in
            let main = main(theme, language)
            main.loadSettings(initialTab: .general)
            let window = try XCTUnwrap(main.windowsWithSecrets.first), model = try XCTUnwrap(main.settingsViewModel)
            defer { window.close() }
            window.appearance = NSAppearance(named: theme == "crisp-dark" ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: 740, height: 620))
            window.orderFrontRegardless()
            model.markdown.hasMarkPad = { true }
            let back = model.activePreviewPalette.bgSidebar.nsColor
            try await shoot(window, "1-settings-built-in-\(name)", on: back)

            var config = model.config
            (config.markdownCommand, config.opensMarkdownWithCommand) = (markPad, true)
            model.sync(config: config, activeSelection: model.activeSelection)
            model.markdown.test = .handedOver("MarkPad")
            try await shoot(window, "2-settings-command-\(name)", on: back)

            model.markdown.command = "markpad {host}"
            try await shoot(window, "3-settings-wrong-\(name)", on: back)
        }
    }

    func testDocument() async throws {
        let text = """
        # 发布清单

        每次发布前走一遍，**不要跳步**。

        ## 准备

        - [x] 更新版本号
        - [x] 写好更新说明
        - [ ] 在两台机器上各装一次

        ## 命令

        ```sh
        make release VERSION=1.4.0
        ```

        | 平台 | 状态 |
        |---|---|
        | macOS | 完成 |
        | Linux | 等待测试 |

        > 出了问题先回退，再查原因。
        """
        try await each { theme, _, name in
            let documents = DocumentWindowController(
                theme: ThemeRegistry(themeName: theme), autosaveName: nil, refreshInterval: .seconds(3600),
                source: { DocumentSource(load: { at, _ in LoadedDocument(location: at, version: "1", text: text) }, list: { _, _ in [] }) }
            )
            documents.takesKeyboard = false
            documents.model.command = try OpenCommand(markPad)
            defer { documents.close() }
            documents.open(.file(hostID: "studio", path: "/home/me/notes/发布清单.md"))
            let window = try XCTUnwrap(documents.window)
            window.setContentSize(NSSize(width: 820, height: 560))
            for _ in 0 ..< 200 where documents.model.selected?.hasContent != true { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(500))
            let web = try XCTUnwrap(documents.page?.webView)
            let page = try await web.takeSnapshot(configuration: nil)
            try await shoot(window, "4-document-\(name)", on: documents.model.palette.bgTerminal.nsColor, over: (page, web))
        }
    }

    func testListAndFailure() async throws {
        try await each { theme, language, name in
            let main = main(theme, language)
            let window = try XCTUnwrap(main.window), stage = main.stageViewController
            window.setContentSize(NSSize(width: 1000, height: 600))
            window.orderFrontRegardless()
            let back = main.themeRegistry.activePalette.bgTerminal.nsColor

            let files = [("发布清单.md", 300), ("设计/列表窗口.md", 4000), ("README.md", 90000), ("会议/12-30 周会.md", 120_000)]
            let model = DocumentPickerModel(paneKey: "p", hostID: "studio", directory: "/home/me/notes", sent: [
                SentDocument(id: "1", name: "对比报告.md", url: "/v1/media/1", date: .now - 60, source: .file(hostID: "studio", path: "/home/me/notes/对比报告.md")),
            ])
            await model.load(from: DocumentSource(load: { _, _ in throw DocumentError.notFound }, list: { _, _ in
                files.map { ListedDocument(path: $0.0, date: .now - TimeInterval($0.1)) }
            }))
            stage.setOverlayView(AnyView(DocumentPickerView(model: model, palette: main.themeRegistry.activePalette, usesCommand: true, onAction: { _ in })))
            try await shoot(window, "6-list-\(name)", on: back)
            stage.setOverlayView(nil)
            try await Task.sleep(for: .milliseconds(500))

            main.showOpenFailure(of: "发布清单.md", reason: L10n.s("MarkPad 退出，代码 1：连不上 studio", "MarkPad exited with code 1: cannot reach studio")) {}
            try await shoot(window, "5-failure-\(name)", on: back)
        }
    }

    /// What is behind the window would be behind its glass. A web view draws itself only.
    private func shoot(_ window: NSWindow, _ name: String, on back: NSColor, over web: (picture: NSImage, view: NSView)? = nil) async throws {
        try await Task.sleep(for: .milliseconds(900))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        let drawn = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        drawn.size = size
        view.cacheDisplay(in: view.bounds, to: drawn)
        let whole = try XCTUnwrap(drawn.copy() as? NSBitmapImageRep)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: whole)
        back.setFill()
        NSRect(origin: .zero, size: size).fill()
        drawn.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        if let web {
            var place = web.view.convert(web.view.bounds, to: view)
            if view.isFlipped { place.origin.y = size.height - place.maxY }
            web.picture.draw(in: place)
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(whole.representation(using: .png, properties: [:])).write(to: URL(filePath: "\(folder)/\(name).png"))
    }
}
