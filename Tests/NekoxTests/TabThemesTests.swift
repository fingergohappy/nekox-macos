import AppKit
import GhosttyKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// A theme for one tab, and all others as before.
final class TabThemesTests: SplitTestCase {
    private let dark = ThemeSelection.preset("github-dark"), light = ThemeSelection.preset("github-light")

    private func item(_ id: String, window: String? = nil) -> AgentItem {
        AgentItem(
            key: "h:\(id)", pane: PaneInfo(hostID: "h", hostLabel: "h", paneID: id, session: "main", windowName: id, backendKind: .native, windowID: window ?? "w-\(id)"),
            provider: .shell, state: .idle, displayName: id
        )
    }

    private func rig(command: String? = nil, item: AgentItem? = nil) throws -> Rig {
        let rig = try Rig(command: command, item: item, hasTheme: true)
        addTeardownBlock { @MainActor in rig.end() }
        rig.main.applyThemeSelection(light, isPreview: false)
        return rig
    }

    private func terminals(in view: NSView?) -> [LinkTerminalView] {
        (view as? LinkTerminalView).map { [$0] } ?? view?.subviews.flatMap { terminals(in: $0) } ?? []
    }

    /// The picture is in the colours of the screen, so they are a little different.
    private func shows(_ hex: String, _ view: NSView) -> Bool {
        guard let image = picture(of: view), let bytes = image.dataProvider?.data as Data? else { return false }
        let index = image.bytesPerRow * (image.height - 12) + (image.width - 12) * 4, color = ThemeColorHex(hex)
        return zip([bytes[index + 2], bytes[index + 1], bytes[index]], [color.red, color.green, color.blue]).allSatisfy { abs(Int($0) - Int($1)) < 6 }
    }

    /// As the user does it: opens the picker, goes to the tab and takes a theme.
    private func pick(_ id: String?, in rig: Rig) throws {
        rig.main.openThemePicker()
        let model = try XCTUnwrap(rig.main.themePicker)
        if model.scope == .all { rig.main.handleFocusAction(.overlayThemeSwitchScope) }
        if let id { model.selectPreset(at: try XCTUnwrap(model.presets.firstIndex { $0.id == id })) } else { model.selectFollowsAll() }
        rig.main.handleFocusAction(.overlayConfirm)
    }

    // MARK: Which tab has which

    func testAThemeStaysWithItsTabAndIsThereAgainAfterAStart() {
        let file = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let themes = TabThemes(fileURL: file)
        let own = ManagedTab(kind: .committedTmux, title: "", item: item("p-1")), other = ManagedTab(kind: .committedTmux, title: "", item: item("p-2"))
        XCTAssertFalse(themes.isInUse)
        themes.set(dark, for: own, among: [own, other])
        XCTAssertEqual(themes.theme(of: own), dark)
        XCTAssertNil(themes.theme(of: other))

        // Nothing opens the tab again, but the user does.
        let again = TabThemes(fileURL: file), tab = ManagedTab(kind: .preview, title: "", item: item("p-1"))
        again.follow([tab])
        XCTAssertEqual(again.theme(of: tab), dark)
        // The preview goes on to another window, and back.
        tab.item = item("p-2")
        again.follow([tab])
        XCTAssertNil(again.theme(of: tab))
        tab.item = item("p-1")
        again.follow([tab])
        XCTAssertEqual(again.theme(of: tab), dark)

        again.set(nil, for: tab, among: [tab])
        XCTAssertFalse(again.isInUse)
        XCTAssertTrue(TabThemes(fileURL: file).saved.isEmpty)
    }

    func testTheWholeWindowHasItWhicheverPaneIsOpenedFirst() {
        let themes = TabThemes()
        themes.panesOfWindow = { item in [item.key] + ["h:p-1", "h:p-2"].filter { $0 != item.key } }
        let tab = ManagedTab(kind: .committedTmux, title: "", item: item("p-1", window: "w"))
        themes.set(dark, for: tab, among: [tab])
        themes.follow([])
        let second = ManagedTab(kind: .preview, title: "", item: item("p-2", window: "w"))
        themes.follow([second])
        XCTAssertEqual(themes.theme(of: second), dark)
    }

    func testAClosedPaneIsForgottenAndAnOfflineHostSaysNothing() {
        let state = AppState(config: .defaults(), hiddenStore: HiddenStore(fileURL: nil))
        XCTAssertFalse(state.isClosed("h:p-1"), "nobody has been asked yet")
        let host = HostConfig(id: "h", label: "h")
        func told(online: Bool, _ items: [AgentItem]) { state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: online, items: items)], windows: [:]) }
        told(online: true, [item("p-1")])
        XCTAssertFalse(state.isClosed("h:p-1"))
        XCTAssertTrue(state.isClosed("h:p-2"))
        XCTAssertFalse(state.isClosed("h:%2"), "tmux has not been asked")
        told(online: false, [])
        XCTAssertFalse(state.isClosed("h:p-1"))

        let themes = TabThemes(), tab = ManagedTab(kind: .committedTmux, title: "", item: item("p-1"))
        themes.set(dark, for: tab, among: [tab])
        themes.forget { _ in true }
        XCTAssertEqual(themes.saved, ["h:p-1": "github-dark"], "it is still in its tab")
        themes.follow([])
        themes.forget { _ in false }
        XCTAssertTrue(themes.isInUse)
        themes.forget { $0 == "h:p-1" }
        XCTAssertFalse(themes.isInUse)
    }

    func testAPaneTakesTheThemeOfItsTab() async throws {
        let rig = try rig(item: item("p-1")), pool = rig.main.tabPool, themes = rig.main.themeRegistry.tabThemes
        let first = try XCTUnwrap(pool.activeTab)
        try pick("github-dark", in: rig)
        XCTAssertEqual(themes.theme(of: first), dark)

        let slot = try XCTUnwrap(pool.dockPane(item: item("p-2"), position: .right, in: first.id))
        rig.stage.refreshUI()
        XCTAssertEqual(themes.saved["h:p-2"], "github-dark")
        try await wait("both panes are dark") { self.terminals(in: rig.main.window?.contentView).compactMap(\.ownPalette?.id) == ["github-dark", "github-dark"] }

        XCTAssertTrue(pool.undockPane(paneID: slot.id, in: first.id))
        rig.stage.refreshUI()
        XCTAssertNil(themes.saved["h:p-2"])
        let taken = try XCTUnwrap(pool.tabs.first { $0.id != first.id } ?? rig.stage.commitTmuxItem(item("p-2")))
        rig.stage.refreshUI()
        XCTAssertNil(themes.theme(of: taken), "a tab of its own looks like all others")
        XCTAssertEqual(themes.theme(of: first), dark)
    }

    // MARK: The picker

    func testThePickerStartsWithWhatTheTabHas() {
        let plain = ThemePickerModel(originalSelection: light, systemIsDark: false)
        plain.switchScope()
        XCTAssertEqual(plain.scope, .all, "without a tab there is no choice")

        let follows = ThemePickerModel(originalSelection: light, tab: (UUID(), nil), systemIsDark: false)
        XCTAssertEqual(follows.scope, .all)
        follows.switchScope()
        XCTAssertTrue(follows.followsAll)

        let own = ThemePickerModel(originalSelection: light, tab: (UUID(), dark), systemIsDark: false)
        XCTAssertEqual(own.scope, .tab)
        XCTAssertEqual(own.currentSelection, dark)
        XCTAssertEqual(own.present, dark)

        let listed = own.communityThemes[7].name
        let long = ThemePickerModel(originalSelection: light, tab: (UUID(), .ghostty(listed)), systemIsDark: false)
        XCTAssertTrue(long.isSearching, "its theme is only in the long list")
        XCTAssertEqual(long.currentSelection, .ghostty(listed))
        long.switchScope()
        XCTAssertFalse(long.isSearching)
        XCTAssertEqual(long.currentSelection, light)
    }

    func testTheKeysReachTheRowAboveTheThemes() {
        let model = ThemePickerModel(originalSelection: light, tab: (UUID(), nil), systemIsDark: false)
        var shown: [ThemeSelection?] = []
        model.onPreviewTab = { shown.append($0) }
        model.onPreviewSelection = { _ in XCTFail("nothing for all tabs") }
        model.switchScope()
        model.moveLeft()
        XCTAssertTrue(shown.isEmpty)
        model.moveDown()
        XCTAssertEqual(model.selectedPresetIndex, 0)
        model.moveUp()
        XCTAssertTrue(model.followsAll)
        model.moveUp()
        XCTAssertGreaterThanOrEqual(model.selectedPresetIndex, model.presets.count - 2)
        model.moveDown()
        XCTAssertTrue(model.followsAll)
        model.moveRight()
        XCTAssertEqual(model.selectedPresetIndex, 0)
        XCTAssertEqual(shown, [.preset(model.presets[0].id), nil, .preset(model.presets[model.presets.count - (model.presets.count % 2 == 0 ? 2 : 1)].id), nil, .preset(model.presets[0].id)])
    }

    func testAPreviewIsOnlyWhereItIsMeantAndIsTakenBack() throws {
        let rig = try rig(command: "sleep 300"), registry = rig.main.themeRegistry, tab = try XCTUnwrap(rig.main.tabPool.activeTab)
        rig.main.openThemePicker()
        let model = try XCTUnwrap(rig.main.themePicker)
        let index = try XCTUnwrap(model.presets.firstIndex { $0.id == "github-dark" })
        model.selectPreset(at: index)
        XCTAssertEqual(registry.activePalette.id, "github-dark")
        rig.main.handleFocusAction(.overlayThemeSwitchScope)
        XCTAssertEqual(registry.selection, light, "what was tried for all is taken back")
        XCTAssertFalse(registry.isPreviewing)
        XCTAssertEqual(registry.palette(for: tab).id, "github-dark", "and goes along")
        rig.main.handleFocusAction(.overlayThemeSwitchScope)
        XCTAssertEqual(registry.activePalette.id, "github-dark")
        XCTAssertNil(registry.tabThemes.preview)
        rig.main.handleFocusAction(.overlayThemeSwitchScope)
        rig.main.handleFocusAction(.overlayDismiss)
        XCTAssertEqual(registry.selection, light)
        XCTAssertEqual(registry.palette(for: tab).id, "github-light")
        XCTAssertFalse(registry.tabThemes.isInUse)
        XCTAssertTrue(terminals(in: rig.main.window?.contentView).allSatisfy { $0.ownPalette == nil })
    }

    // MARK: The terminals

    func testOnlyTheTerminalsOfTheTabChangeAndTheRestIsAsBefore() async throws {
        let rig = try rig(command: "sleep 300"), registry = rig.main.themeRegistry, pool = rig.main.tabPool
        let own = try XCTUnwrap(pool.activeTab)
        let first = try XCTUnwrap(terminals(in: rig.main.window?.contentView).first)
        try await wait("light") { self.shows("FFFFFF", first) }
        try pick("github-dark", in: rig)
        try await wait("dark") { self.shows("0D1117", first) }
        XCTAssertEqual(registry.selection, light)
        XCTAssertEqual(rig.main.window?.backgroundColor, registry.activePalette.bgHeader.nsColor)

        rig.main.openNewTab()
        let second = try XCTUnwrap(pool.activeTab.flatMap(pool.activeSlot)?.nsView.map { self.terminals(in: $0) }?.first)
        try await wait("a new tab is as all others") { self.shows("FFFFFF", second) }
        rig.main.applyThemeSelection(.preset("nord"), isPreview: false)
        let nord = "2E3440"
        try await wait("the new tab follows") { self.shows(nord, second) }
        rig.stage.activateTab(id: own.id, focusTerminal: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(shows("0D1117", first), "the other keeps its own")

        try pick(nil, in: rig)
        try await wait("back with all others") { self.shows(nord, first) }
        XCTAssertNil(first.ownPalette)
        XCTAssertNil(first.appearance)
    }

    func testATabWithItsOwnThemeDoesNotFollowTheSystem() throws {
        let registry = ThemeRegistry(themeName: "auto", systemIsDark: false), tab = ManagedTab(kind: .committedTmux, title: "", item: item("p-1"))
        registry.tabThemes.set(light, for: tab, among: [tab])
        registry.updateSystemIsDark(true)
        XCTAssertTrue(registry.activePalette.isDark)
        XCTAssertFalse(registry.palette(for: tab).isDark)
        registry.tabThemes.set(.adaptive("github"), for: tab, among: [tab])
        XCTAssertTrue(registry.palette(for: tab).isDark, "one that is a pair does")
        registry.updateSystemIsDark(false)
        XCTAssertFalse(registry.palette(for: tab).isDark)
    }

    /// Nothing says so when the package calls its property by another name: the terminals would just keep the colours of the app.
    func testThePackageStillHasTheSurfaceWhereItIsLookedFor() async throws {
        let rig = try rig(command: "sleep 300")
        let view = try XCTUnwrap(terminals(in: rig.main.window?.contentView).first)
        try await wait("it has a terminal") { view.surface != nil }
        XCTAssertNotNil(TerminalColors.surface(of: try XCTUnwrap(view.surface)))
    }

    /// The text, the place in the history, and what the program is told.
    func testNothingElseChangesInTheTerminal() async throws {
        let answer = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: answer) }
        // 2004: it takes input now. Until then a new shell gets nothing.
        let rig = try rig(command: "i=0; while [ $i -lt 600 ]; do printf '\\033[3%dmline %d\\033[m plain\\n' $((i % 8)) $i; i=$((i+1)); done; printf '\\033[?2031h\\033[?2004h'; stty raw -echo; exec cat > '\(answer.path)'")
        let view = try XCTUnwrap(terminals(in: rig.main.window?.contentView).first)
        try await wait("all is written") { view.surface?.readScreenText()?.contains("line 599") == true }
        try await Task.sleep(for: .milliseconds(500))
        for _ in 0 ..< 8 { _ = view.surface?.performBindingAction("scroll_page_up") }
        try await Task.sleep(for: .milliseconds(500))
        let text = view.surface?.readScreenText(), before = pixels(of: view)
        for id in ["github-dark", nil] {
            try Data().write(to: answer)
            try pick(id, in: rig)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(view.surface?.readScreenText(), text)
            let told = try String(contentsOf: answer, encoding: .utf8).filter { $0 != "\0" }
            XCTAssertTrue(told.hasSuffix(id == nil ? "\u{1B}[?997;2n" : "\u{1B}[?997;1n"), "\(id ?? "none"): told \(told.debugDescription)")
        }
        XCTAssertEqual(pixels(of: view), before, "the same place in the history and the same picture")
    }
}
