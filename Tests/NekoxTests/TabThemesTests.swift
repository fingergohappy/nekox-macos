import AppKit
import GhosttyKit
import GhosttyTerminal
@testable import Nekox
import XCTest

/// A theme for one tab, and all others as before.
final class TabThemesTests: SplitTestCase {
    private let dark = ThemeSelection.preset("github-dark"), light = ThemeSelection.preset("github-light")

    private func item(_ id: String, host: String = "h", window: String? = nil, command: String = "", provider: AgentProvider = .shell) -> AgentItem {
        AgentItem(
            key: "\(host):\(id)",
            pane: PaneInfo(
                hostID: host, hostLabel: host, paneID: id, session: "main", windowName: id, fgCommand: command,
                backendKind: id.hasPrefix("%") ? .tmux : .native, windowID: window ?? "w-\(id)"
            ),
            provider: provider, state: .idle, displayName: id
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

    /// Axon names the panes of tmux after its own name of the host, and a tmux of this machine is "local".
    func testAHostAnswersOnlyForThePanesThatItKnows() {
        var config = NekoxConfig.defaults()
        let local = HostConfig(id: "local", label: "mac-box", local: true), axon = HostConfig(id: "mac-box", label: "mac-box")
        config.hosts = [local]
        let state = AppState(config: config, hiddenStore: HiddenStore(fileURL: nil))
        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: local, online: true, items: [item("%5", host: "local")])])
        XCTAssertFalse(state.isClosed("mac-box:%6"), "Axon has not said anything yet")
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: axon, online: true, items: [item("%6", host: "mac-box")])], windows: [:])
        XCTAssertFalse(state.isClosed("mac-box:%6"))
        XCTAssertFalse(state.isClosed("local:%5"))
        XCTAssertTrue(state.isClosed("mac-box:%7"))
        XCTAssertTrue(state.isClosed("local:%7"))
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: axon, online: false, items: [])], windows: [:])
        XCTAssertFalse(state.isClosed("mac-box:%7"))
    }

    /// The command that lists the panes can fail, and then the host seems to have none.
    func testAHostWithoutAnyPaneSaysNothing() {
        let state = AppState(config: .defaults(), hiddenStore: HiddenStore(fileURL: nil)), host = HostConfig(id: "h", label: "h")
        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: host, online: true, items: [])])
        XCTAssertFalse(state.isClosed("h:%1"))
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: true, items: [])], windows: [:])
        XCTAssertFalse(state.isClosed("h:p-1"))
    }

    func testTheRestOfTheWindowKeepsItsThemeWhenTheHostIsAway() {
        let themes = TabThemes(), tab = ManagedTab(kind: .committedTmux, title: "", item: item("%1", window: "w"))
        themes.panesOfWindow = { [$0.key, "h:%2"] }
        themes.set(dark, for: tab, among: [tab])
        XCTAssertEqual(themes.saved.keys.sorted(), ["h:%1", "h:%2"])
        themes.panesOfWindow = { [$0.key] }
        themes.follow([tab])
        XCTAssertEqual(themes.saved.keys.sorted(), ["h:%1", "h:%2"])
        themes.set(nil, for: tab, among: [tab])
        XCTAssertFalse(themes.isInUse, "and it goes with the others")

        themes.set(dark, for: tab, among: [tab])
        themes.isInAnotherWindow = { pane, _ in pane == "h:%2" }
        themes.follow([tab])
        XCTAssertEqual(themes.saved.keys.sorted(), ["h:%1"], "its host says that it has moved")
    }

    func testAPaneThatMovesIsKnownOnlyFromItsHost() {
        let state = AppState(config: .defaults(), hiddenStore: HiddenStore(fileURL: nil)), host = HostConfig(id: "h", label: "h"), first = item("%1", window: "w")
        XCTAssertFalse(state.isInAnotherWindow("h:%2", than: first))
        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: host, online: true, items: [first, item("%2", window: "w")])])
        XCTAssertFalse(state.isInAnotherWindow("h:%2", than: first))
        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: host, online: true, items: [first, item("%2", window: "v")])])
        XCTAssertTrue(state.isInAnotherWindow("h:%2", than: first))
    }

    func testAPaneOfTheTmuxOfThisMachineIsNoShellOfNekox() {
        let file = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let themes = TabThemes(fileURL: file), tab = ManagedTab(kind: .committedTmux, title: "", item: item("%6", host: "local"))
        themes.set(dark, for: tab, among: [tab])
        XCTAssertEqual(TabThemes(fileURL: file).saved, ["local:%6": "github-dark"])
        themes.follow([])
        XCTAssertEqual(themes.saved, ["local:%6": "github-dark"])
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

        let follows = ThemePickerModel(originalSelection: light, tab: .init(id: UUID(), theme: nil), systemIsDark: false)
        XCTAssertEqual(follows.scope, .all)
        follows.switchScope()
        XCTAssertTrue(follows.followsAll)

        let own = ThemePickerModel(originalSelection: light, tab: .init(id: UUID(), theme: dark), systemIsDark: false)
        XCTAssertEqual(own.scope, .tab)
        XCTAssertEqual(own.currentSelection, dark)
        XCTAssertEqual(own.present, dark)

        let listed = own.communityThemes[7].name
        let long = ThemePickerModel(originalSelection: light, tab: .init(id: UUID(), theme: .ghostty(listed)), systemIsDark: false)
        XCTAssertTrue(long.isSearching, "its theme is only in the long list")
        XCTAssertEqual(long.currentSelection, .ghostty(listed))
        long.switchScope()
        XCTAssertFalse(long.isSearching)
        XCTAssertEqual(long.currentSelection, light)
    }

    func testTheKeysReachTheRowAboveTheThemes() {
        let model = ThemePickerModel(originalSelection: light, tab: .init(id: UUID(), theme: nil), systemIsDark: false)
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

    /// The preview belongs to the tab in front, for as long as the picker is there.
    private func previewDark(in rig: Rig) throws -> TabThemes {
        rig.main.openThemePicker()
        let model = try XCTUnwrap(rig.main.themePicker), themes = rig.main.themeRegistry.tabThemes
        rig.main.handleFocusAction(.overlayThemeSwitchScope)
        model.selectPreset(at: try XCTUnwrap(model.presets.firstIndex { $0.id == "github-dark" }))
        XCTAssertNotNil(themes.preview)
        return themes
    }

    func testThePreviewEndsWhenItsTabIsClosed() throws {
        let rig = try rig(command: "sleep 300"), first = try XCTUnwrap(rig.main.tabPool.activeTab)
        rig.main.openNewTab()
        let themes = try previewDark(in: rig)
        rig.stage.closeTab(id: try XCTUnwrap(rig.main.tabPool.activeTab).id)
        XCTAssertEqual(rig.main.tabPool.activeTab?.id, first.id)
        XCTAssertNil(themes.preview)
        rig.main.handleFocusAction(.overlayConfirm)
        XCTAssertFalse(themes.isInUse, "the other tab gets nothing by it")
        XCTAssertNil(rig.main.themePicker)
    }

    func testThePreviewEndsWhenTheLastTabIsClosed() throws {
        let rig = try rig(command: "sleep 300"), themes = try previewDark(in: rig)
        rig.stage.closeTab(id: try XCTUnwrap(rig.main.tabPool.activeTab).id)
        XCTAssertNil(rig.main.tabPool.activeTab)
        XCTAssertNil(themes.preview)
        rig.main.handleFocusAction(.overlayConfirm)
        XCTAssertFalse(themes.isInUse)
        XCTAssertEqual(rig.main.themeRegistry.selection, light)
    }

    func testThePreviewEndsWhenAnotherTabComesToTheFront() throws {
        let rig = try rig(command: "sleep 300"), first = try XCTUnwrap(rig.main.tabPool.activeTab)
        rig.main.openNewTab()
        let second = try XCTUnwrap(rig.main.tabPool.activeTab), themes = try previewDark(in: rig)
        rig.stage.selectPreviousTab()
        XCTAssertEqual(rig.main.tabPool.activeTab?.id, first.id)
        XCTAssertNil(themes.preview)
        XCTAssertTrue(rig.main.tabPool.activeSlot(for: second)?.nsView.map { self.terminals(in: $0) }?.allSatisfy { $0.ownPalette == nil } == true)
        // From here on the picker is about the tab in front.
        rig.main.handleFocusAction(.overlayConfirm)
        XCTAssertFalse(themes.isInUse)
    }

    func testThePreviewEndsWhenTheTabShowsAnotherPane() throws {
        let rig = try rig(item: item("p-0"))
        rig.stage.previewTmuxItem(item("p-1"))
        let themes = try previewDark(in: rig)
        rig.stage.previewTmuxItem(item("p-2"))
        XCTAssertNil(themes.preview)
        rig.main.handleFocusAction(.overlayConfirm)
        XCTAssertFalse(themes.isInUse)
    }

    func testThePreviewEndsWhenSomethingElseIsOpened() throws {
        let rig = try rig(command: "sleep 300"), themes = try previewDark(in: rig)
        rig.main.toggleAttentionQueue()
        XCTAssertNil(rig.main.themePicker)
        XCTAssertNil(themes.preview)
        XCTAssertTrue(terminals(in: rig.main.window?.contentView).allSatisfy { $0.ownPalette == nil })
        rig.main.dismissOverlay()

        rig.main.openThemePicker()
        let model = try XCTUnwrap(rig.main.themePicker)
        model.selectPreset(at: try XCTUnwrap(model.presets.firstIndex { $0.id == "github-dark" }))
        rig.main.toggleAttentionQueue()
        XCTAssertFalse(rig.main.themeRegistry.isPreviewing, "also one for all tabs")
        XCTAssertEqual(rig.main.themeRegistry.selection, light)
    }

    /// The field of the search tells its text once more when it loses the focus, and that is after the picker has gone.
    func testTheSearchPreviewsNothingOnceThePickerHasGone() async throws {
        for scope in [ThemePickerModel.Scope.all, .tab] {
            for (action, isComposing) in [(FocusAction.overlayDismiss, false), (.overlayDismiss, true), (.overlayConfirm, false)] {
                // That would be written into the config of whoever runs this. `ThemePresetsTests` has it, with a file of its own.
                if scope == .all, action == .overlayConfirm { continue }
                let what = "\(scope) \(action) \(isComposing)"
                let rig = try rig(command: "sleep 300"), registry = rig.main.themeRegistry, tab = try XCTUnwrap(rig.main.tabPool.activeTab)
                try await Task.sleep(for: .milliseconds(300))
                rig.main.openThemePicker()
                let model = try XCTUnwrap(rig.main.themePicker)
                if scope == .tab { rig.main.handleFocusAction(.overlayThemeSwitchScope) }
                XCTAssertEqual(model.scope, scope)
                rig.main.handleFocusAction(.overlayThemeToggleSearch)
                try await wait("field") { (rig.main.window?.firstResponder as? NSTextView)?.isFieldEditor == true }
                let editor = try XCTUnwrap(rig.main.window?.firstResponder as? NSTextView)
                editor.insertText("tokyo", replacementRange: NSRange(location: NSNotFound, length: 0))
                XCTAssertEqual(model.searchQuery, "tokyo", what)
                XCTAssertGreaterThan(model.filteredCommunity.count, 1)
                rig.main.handleFocusAction(.overlayMoveDown)
                let chosen = model.currentSelection
                XCTAssertNotEqual(chosen, .ghostty(model.filteredCommunity[0].name))
                if isComposing { editor.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
                rig.main.handleFocusAction(action)
                XCTAssertNil(rig.main.themePicker, what)
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertEqual(registry.selection, light, what)
                XCTAssertFalse(registry.isPreviewing, what)
                XCTAssertNil(registry.tabThemes.preview, what)
                XCTAssertEqual(registry.tabThemes.theme(of: tab), action == .overlayConfirm ? chosen : nil, what)
            }
        }
    }

    func testThePreviewIsTakenBackOnce() throws {
        let rig = try rig(command: "sleep 300")
        _ = try previewDark(in: rig)
        var count = 0
        rig.main.onPaletteDidChange = { _ in count += 1 }
        rig.main.handleFocusAction(.overlayDismiss)
        XCTAssertEqual(count, 1)
        XCTAssertNil(rig.main.themePicker)
    }

    // MARK: A preview goes from pane to pane with the same terminal

    private static let subscribe = "\u{1B}[?2031h", told = "\u{1B}[?997;"

    /// Returns once the program in the pane can be typed to.
    private func preview(_ item: AgentItem, in rig: Rig) async throws -> LinkTerminalView {
        rig.stage.previewTmuxItem(item)
        let slot = try XCTUnwrap(rig.main.tabPool.previewSlotsByHost["\(item.pane.hostID):axon"] as? AxonTerminalSlot)
        try await wait("\(item.key) is there") { slot.target.key == item.key && !slot.isLoading && slot.leaseMachine.canSendInteractive }
        try await Task.sleep(for: .milliseconds(150))
        return try XCTUnwrap(slot.terminalView as? LinkTerminalView)
    }

    private func give(_ theme: ThemeSelection?, to tab: ManagedTab?, in rig: Rig) throws {
        rig.main.themeRegistry.tabThemes.set(theme, for: try XCTUnwrap(tab), among: rig.main.tabPool.tabs)
        rig.main.applyThemeSelection(rig.main.themeRegistry.selection, isPreview: false)
    }

    func testTheNextPaneIsNotToldOfColoursThatItDidNotAskFor() async throws {
        let rig = try rig(item: item("p-0")), hosts = rig.factory.hosts
        _ = try await preview(item("p-1", command: "nvim"), in: rig)
        hosts.write(Self.subscribe, in: "h:p-1")
        try await Task.sleep(for: .milliseconds(200))
        rig.main.applyThemeSelection(dark, isPreview: false)
        try await wait("the first is told") { hosts.typed["h:p-1"]?.contains(Self.told) == true }
        _ = try await preview(item("p-2", command: "zsh"), in: rig)
        rig.main.applyThemeSelection(light, isPreview: false)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(hosts.typed["h:p-2"] ?? "", "")

        // It is still told when it is there again.
        _ = try await preview(item("p-1", command: "nvim"), in: rig)
        let before = hosts.typed["h:p-1"]?.count ?? 0
        rig.main.applyThemeSelection(dark, isPreview: false)
        try await wait("the first is told again") { hosts.typed["h:p-1"]?.count ?? 0 > before }
        XCTAssertEqual(hosts.typed["h:p-2"] ?? "", "")
    }

    func testThePaneThatIsLeftIsNotToldOfTheColoursOfTheNext() async throws {
        let rig = try rig(item: item("p-0")), hosts = rig.factory.hosts
        let view = try await preview(item("p-1", command: "nvim"), in: rig)
        hosts.write(Self.subscribe, in: "h:p-1")
        try await Task.sleep(for: .milliseconds(200))
        try give(dark, to: rig.main.tabPool.activeTab, in: rig)
        try await wait("told") { hosts.typed["h:p-1"]?.hasSuffix("\(Self.told)1n") == true }
        try await wait("dark") { self.shows("0D1117", view) }
        let before = hosts.typed["h:p-1"]
        let same = try await preview(item("p-2", command: "zsh"), in: rig)
        XCTAssertTrue(same === view)
        try await wait("as all others") { self.shows("FFFFFF", view) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(hosts.typed["h:p-1"], before)
        XCTAssertEqual(hosts.typed["h:p-2"] ?? "", "")
        _ = try await preview(item("p-1", command: "nvim"), in: rig)
        try await wait("dark again") { self.shows("0D1117", view) }
    }

    /// The longest time that the main thread did nothing else.
    private func longestStop(while body: () async throws -> Void) async rethrows -> Duration {
        let watch = Task.detached {
            var longest = Duration.zero
            while !Task.isCancelled {
                let start = ContinuousClock.now
                await MainActor.run {}
                longest = max(longest, .now - start)
                try? await Task.sleep(for: .milliseconds(2))
            }
            return longest
        }
        defer { watch.cancel() }
        try await body()
        watch.cancel()
        return await watch.value
    }

    /// The terminal has many megabytes of the first pane to read still. Nothing waits for that.
    func testAPaneThatWritesALotIsLeftAtOnce() async throws {
        let rig = try rig(item: item("p-0")), hosts = rig.factory.hosts
        let view = try await preview(item("p-1", command: "yes"), in: rig)
        try give(dark, to: rig.main.tabPool.activeTab, in: rig)
        let much = String(repeating: "x\r\n", count: 1 << 17)
        for _ in 0 ..< 200 { hosts.write(much, in: "h:p-1") }
        try await Task.sleep(for: .milliseconds(700))
        let longest = try await longestStop {
            _ = try await preview(item("p-2", command: "zsh"), in: rig)
            XCTAssertNil(view.ownPalette)
        }
        XCTAssertLessThan(longest, .milliseconds(700))

        // Also a theme for a pane that writes all the time.
        for _ in 0 ..< 200 { hosts.write(much, in: "h:p-2") }
        try await Task.sleep(for: .milliseconds(700))
        let next = try await longestStop {
            try give(dark, to: rig.main.tabPool.activeTab, in: rig)
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertLessThan(next, .milliseconds(700))
    }

    /// Goes away and comes back, with what the host says is in front there at that time.
    private func comeBack(_ rig: Rig, left: AgentItem, back: AgentItem) async throws -> AxonTerminalSlot {
        _ = try await preview(left, in: rig)
        rig.factory.hosts.write(Self.subscribe, in: left.key)
        try await Task.sleep(for: .milliseconds(200))
        _ = try await preview(item("p-9", command: "zsh"), in: rig)
        _ = try await preview(back, in: rig)
        return try XCTUnwrap(rig.main.tabPool.previewSlotsByHost["h:axon"] as? AxonTerminalSlot)
    }

    private func isTold(_ key: String, in rig: Rig) async throws -> Bool {
        let before = rig.factory.hosts.typed[key]?.count ?? 0
        rig.main.applyThemeSelection(rig.main.themeRegistry.activePalette.isDark ? light : dark, isPreview: false)
        try await Task.sleep(for: .milliseconds(500))
        return rig.factory.hosts.typed[key]?.count ?? 0 > before
    }

    /// An agent runs a command, and an editor does. Neither has ended.
    func testAProgramThatRunsAnotherIsStillTold() async throws {
        let rig = try rig(item: item("p-0"))
        _ = try await comeBack(rig, left: item("p-1", command: "zsh", provider: .claude), back: item("p-1", command: "bash", provider: .claude))
        var wasTold = try await self.isTold("h:p-1", in: rig)
        XCTAssertTrue(wasTold, "the agent")

        let editor = try await comeBack(rig, left: item("p-2", command: "nvim"), back: item("p-2", command: "make"))
        editor.updateMetadata(from: item("p-2", command: "nvim"))
        wasTold = try await self.isTold("h:p-2", in: rig)
        XCTAssertTrue(wasTold, "the editor")

        // The host has not looked yet.
        let new = try await comeBack(rig, left: item("p-3", command: "zsh"), back: item("p-3", command: "zsh"))
        new.updateMetadata(from: item("p-3", command: "nvim"))
        wasTold = try await self.isTold("h:p-3", in: rig)
        XCTAssertTrue(wasTold, "one that had just begun")
    }

    func testAProgramThatHasEndedMeanwhileIsNotTold() async throws {
        let rig = try rig(item: item("p-0"))
        _ = try await comeBack(rig, left: item("p-1", command: "nvim"), back: item("p-1", command: "zsh"))
        var wasTold = try await self.isTold("h:p-1", in: rig)
        XCTAssertFalse(wasTold, "the shell")
        // It had ended already, but the host had not looked yet.
        let slot = try await comeBack(rig, left: item("p-2", command: "nvim"), back: item("p-2", command: "nvim"))
        slot.updateMetadata(from: item("p-2", command: "zsh"))
        wasTold = try await self.isTold("h:p-2", in: rig)
        XCTAssertFalse(wasTold, "the shell after that")
        slot.updateMetadata(from: item("p-2", command: "less"))
        wasTold = try await self.isTold("h:p-2", in: rig)
        XCTAssertFalse(wasTold, "another program")
    }

    /// A program can also ask once, without asking to be told later.
    func testAQuestionForLightOrDarkGetsItsAnswer() async throws {
        let rig = try rig(item: item("p-0")), hosts = rig.factory.hosts
        _ = try await preview(item("p-1", command: "delta"), in: rig)
        hosts.write("\u{1B}[?996n", in: "h:p-1")
        try await wait("answer") { hosts.typed["h:p-1"] == "\(Self.told)2n" }
        try give(dark, to: rig.main.tabPool.activeTab, in: rig)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(hosts.typed["h:p-1"], "\(Self.told)2n")
        hosts.write("\u{1B}[?996n\u{1B}[?996n", in: "h:p-1")
        try await wait("two more") { hosts.typed["h:p-1"] == "\(Self.told)2n\(Self.told)1n\(Self.told)1n" }
        // The next pane does not get the answer.
        hosts.write("\u{1B}[?996n", in: "h:p-1")
        _ = try await preview(item("p-2", command: "zsh"), in: rig)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(hosts.typed["h:p-2"] ?? "", "")
    }

    /// Editors and shells ask for light or dark, then for the attributes of the terminal, and read no further than the answer to that.
    func testTheAnswerComesBeforeThatOfTheNextQuestion() async throws {
        let answer = FileManager.default.temporaryDirectory.appending(path: "nx-\(UUID().uuidString.prefix(8))"), go = answer.appendingPathExtension("go")
        defer { [answer, go].forEach { try? FileManager.default.removeItem(at: $0) } }
        // Of this machine: it writes from another thread than the main one.
        let local = try rig(command: "stty raw -echo; (while :; do if [ -e '\(go.path)' ]; then rm '\(go.path)'; printf '\\033[?996n\\033[c'; fi; sleep 0.05; done) & exec cat > '\(answer.path)'")
        func isAnswered(_ text: String, _ side: Int, _ note: String) throws {
            let start = "\(Self.told)\(side)n\u{1B}[?"
            XCTAssertTrue(text.hasPrefix(start) && text.hasSuffix("c"), "\(note): \(text.debugDescription)")
            XCTAssertFalse(text.dropFirst(start.count).contains("\u{1B}"), "\(note): \(text.debugDescription)")
        }
        func ask(_ side: Int, _ note: String) async throws {
            try Data().write(to: answer)
            try Data().write(to: go)
            func got() throws -> String { try String(contentsOf: answer, encoding: .utf8).filter { $0 != "\0" } }
            try await wait("\(note): the second answer") { (try? got())?.hasSuffix("c") == true }
            try await Task.sleep(for: .milliseconds(200))
            try isAnswered(try got(), side, note)
        }
        try await wait("it runs") { FileManager.default.fileExists(atPath: answer.path) }
        for _ in 0 ..< 5 { try await ask(2, "all are light") }
        local.main.applyThemeSelection(dark, isPreview: false)
        for _ in 0 ..< 5 { try await ask(1, "all are dark") }
        try pick("github-light", in: local)
        for _ in 0 ..< 5 { try await ask(2, "its own is light") }
        try pick(nil, in: local)
        try await ask(1, "as all others")

        // Of another machine.
        let remote = try rig(item: item("p-0")), hosts = remote.factory.hosts
        _ = try await preview(item("p-1", command: "nvim"), in: remote)
        for (side, theme) in [(2, nil), (1, dark), (2, nil)] as [(Int, ThemeSelection?)] {
            try give(theme, to: remote.main.tabPool.activeTab, in: remote)
            let before = hosts.typed["h:p-1"]?.count ?? 0
            hosts.write("\u{1B}[?996n\u{1B}[c", in: "h:p-1")
            try await wait("both answers") { hosts.typed["h:p-1"]?.count ?? 0 > before && hosts.typed["h:p-1"]?.hasSuffix("c") == true }
            try await Task.sleep(for: .milliseconds(200))
            try isAnswered(String((hosts.typed["h:p-1"] ?? "").dropFirst(before)), side, "another machine")
        }
    }

    func testToTellOfColoursIsNoUseOfThePane() async throws {
        let rig = try rig(item: item("p-0")), pane = try XCTUnwrap(rig.factory.panes["h:p-0"]), hosts = rig.factory.hosts
        let slot = try XCTUnwrap(rig.main.tabPool.activeTab?.tmuxSlot as? AxonTerminalSlot)
        try await wait("there") { !slot.isLoading && slot.leaseMachine.canSendInteractive }
        hosts.write(Self.subscribe, in: "h:p-0")
        try await Task.sleep(for: .milliseconds(300))
        pane.phoneTakes([50, 20])
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(pane.size, [50, 20])
        // Only the colours. The window also gives the keyboard to its terminal once more, which takes the size back in any case.
        rig.main.terminalController.setTheme(ThemeRegistry(themeName: "github-dark").terminalTheme)
        try await wait("told") { hosts.typed["h:p-0"]?.contains(Self.told) == true }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(pane.size, [50, 20], "the phone still has its size")
    }

    /// The terminal of another host waits behind the preview, with the colours of a pane that has none of its own any more.
    func testATerminalThatWaitsDoesNotKeepOldColours() async throws {
        let rig = try rig(item: item("p-0")), registry = rig.main.themeRegistry, controller = rig.main.terminalController
        rig.main.applyThemeSelection(.auto, isPreview: false)
        let other = registry.activePalette.isDark ? light : dark
        let view = try await preview(item("p-1"), in: rig)
        try give(other, to: rig.main.tabPool.activeTab, in: rig)
        XCTAssertEqual(view.ownPalette?.isDark, !registry.activePalette.isDark)
        _ = try await preview(item("p-9", host: "k"), in: rig)
        registry.tabThemes.forget { $0 == "h:p-1" }
        XCTAssertFalse(registry.tabThemes.isInUse)
        rig.main.applyThemeSelection(.auto, isPreview: false)
        let again = try await preview(item("p-2"), in: rig)
        XCTAssertTrue(again === view)
        XCTAssertNil(view.ownPalette)
        XCTAssertNil(view.appearance)
        XCTAssertEqual(controller.effectiveColorScheme, registry.effectiveColorScheme, "all others would have turned with it")
        try await wait("as all others") { self.shows(registry.activePalette.bgTerminal.rawValue, view) }
    }

    // MARK: The terminals

    /// The system empties the folder for temporary files now and then.
    func testTheColoursStillChangeWhenTheTemporaryFilesAreGone() async throws {
        let rig = try rig(command: "sleep 300"), view = try XCTUnwrap(terminals(in: rig.main.window?.contentView).first)
        try pick("github-dark", in: rig)
        try await wait("dark") { self.shows("0D1117", view) }
        try pick(nil, in: rig)
        try FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "nekox-themes-\(ProcessInfo.processInfo.processIdentifier)"))
        try pick("nord", in: rig)
        try await wait("nord") { self.shows("2E3440", view) }
    }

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
