import AppKit
import Foundation

@main
@MainActor
final class NekoxAppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var statusBarController: StatusBarController?
    private var appearanceMenuItems: [ThemeAppearanceMode: NSMenuItem] = [:]
    private var shortcutMenuItems: [ShortcutActionID: NSMenuItem] = [:]

    static func activationPolicy(for environment: [String: String]) -> NSApplication.ActivationPolicy {
        environment["XCTestConfigurationFilePath"] != nil ? .prohibited : .regular
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = NekoxAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(activationPolicy(for: ProcessInfo.processInfo.environment))
        app.run()
    }

    func applicationWillFinishLaunching(_: Notification) {
        // A letter that is held down repeats, as the keys of Vim need it, instead of offering its accents. The system asks once,
        // with the first key. Only a default, for this app: what the user has set comes first.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            NSApp.setActivationPolicy(.prohibited)
        }
    }

    func applicationDidFinishLaunching(_: Notification) {
        // Avoid spawning interactive windows, polling, or shells when hosted by XCTest.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        let config: NekoxConfig
        let configLoadError: String?
        do {
            config = try ConfigStore.load()
            configLoadError = nil
        } catch {
            config = .defaults()
            configLoadError = error.localizedDescription
        }
        let (hiddenStore, hiddenLoadError) = HiddenStore.loadOrRecover()

        let controller = MainWindowController(
            config: config,
            hiddenStore: hiddenStore,
            configLoadError: configLoadError
        )
        controller.onAppearanceModeDidChange = { [weak self] _ in
            self?.updateAppearanceMenuCheckmarks(selection: controller.themeRegistry.selection)
        }
        controller.onShortcutsDidChange = { [weak self] registry in
            self?.updateMenuShortcuts(registry)
        }
        controller.onLanguageDidChange = { [weak self] in
            guard let self else { return }
            NSApp.mainMenu = self.makeMainMenu()
            self.updateAppearanceMenuCheckmarks(selection: controller.themeRegistry.selection)
            self.updateMenuShortcuts(ShortcutRegistry(configMap: controller.appState.config.shortcuts))
            self.statusBarController?.update(
                summary: StatusBarController.makeSummary(
                    from: controller.appState.projection,
                    hiddenStore: controller.appState.hiddenStore,
                    isMuted: controller.appState.notificationsMuted,
                    hideChildAgents: !controller.appState.showChildAgents
                )
            )
        }
        self.mainWindowController = controller

        NSApp.mainMenu = makeMainMenu()
        updateAppearanceMenuCheckmarks(selection: controller.themeRegistry.selection)
        updateMenuShortcuts(ShortcutRegistry(configMap: config.shortcuts))

        let statusBar = StatusBarController(
            initialPalette: controller.themeRegistry.activePalette,
            onSelectItem: { [weak controller] key in
                controller?.activateAndSelectItem(key: key)
            },
            onShowWindow: { [weak controller] in
                controller?.bringToFront()
            },
            onOpenSearch: { [weak controller] in
                controller?.bringToFront()
                controller?.openSearchPalette()
            },
            onOpenAttentionQueue: { [weak controller] in
                controller?.bringToFront()
                controller?.toggleAttentionQueue()
            },
            onToggleMute: { [weak controller] in
                controller?.toggleNotificationsMuted()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        self.statusBarController = statusBar
        controller.onPaletteDidChange = { [weak self] palette in
            self?.statusBarController?.updatePalette(palette)
        }
        controller.onStatusSummaryChanged = { [weak self] summary in
            self?.statusBarController?.update(summary: summary)
        }
        statusBar.update(
            summary: StatusBarController.makeSummary(
                from: controller.appState.projection,
                hiddenStore: controller.appState.hiddenStore,
                isMuted: controller.appState.notificationsMuted,
                hideChildAgents: !controller.appState.showChildAgents
            )
        )

        controller.showMainWindow(startPolling: true)
        controller.registerQuickTerminalHotKey()
        controller.onVoice = { [weak statusBar] in statusBar?.setVoice($0) }
        controller.applySwitches()
        controller.watchForUpdates()

        if NSClassFromString("XCTestCase") == nil, (configLoadError != nil || hiddenLoadError != nil) {
            var details: [String] = []
            if let configLoadError {
                details.append("config.toml: \(configLoadError)")
            }
            if let hiddenLoadError {
                details.append("hidden.json: \(hiddenLoadError.localizedDescription)")
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.s(
                "配置文件解析失败（已保护原文件）",
                "Failed to parse configuration file (original file protected)"
            )
            alert.informativeText = L10n.s(
                "Nekox 已使用默认配置启动，并阻止覆盖保存损坏的文件。请修复后重新加载：\n\n\(details.joined(separator: "\n"))",
                "Nekox started with defaults and blocked saving over corrupted files. Fix them and reload:\n\n\(details.joined(separator: "\n"))"
            )
            alert.addButton(withTitle: L10n.s("知道了", "OK"))
            alert.runModal()
        }
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = mainWindowController, controller.hasUnsavedDocuments else { return .terminateNow }
        Task { if await controller.settleDocuments(), !controller.hasUnsavedDocuments { NSApp.terminate(nil) } }
        return .terminateCancel
    }

    func applicationWillTerminate(_: Notification) {
        statusBarController?.teardown()
        mainWindowController?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool {
        true
    }

    // MARK: - Menu Actions

    @objc private func newTabAction(_: Any?) {
        mainWindowController?.openNewTab()
    }

    @objc private func splitHorizontalAction(_: Any?) {
        mainWindowController?.performSplit(axis: .horizontal)
    }

    @objc private func splitVerticalAction(_: Any?) {
        mainWindowController?.performSplit(axis: .vertical)
    }

    @objc private func openDocumentAction(_: Any?) {
        mainWindowController?.bringToFront()
        mainWindowController?.openDocumentPicker()
    }

    @objc private func pullPaneAction(_: Any?) {
        mainWindowController?.openPullPaneOverlay()
    }

    @objc private func undockSplitPaneAction(_: Any?) {
        mainWindowController?.moveActivePaneOut()
    }

    @objc private func toggleSleepAction(_: Any?) { mainWindowController?.toggleSleep() }

    @objc private func closePaneOrTabAction(_: Any?) {
        if let keyWindow = NSApp.keyWindow, keyWindow !== mainWindowController?.window {
            if mainWindowController?.closeDocumentTab(in: keyWindow) != true { keyWindow.performClose(nil) }
            return
        }
        mainWindowController?.closeFocusedPaneOrTab()
    }

    @objc private func previousTabAction(_: Any?) {
        mainWindowController?.stageViewController.selectPreviousTab()
    }

    @objc private func nextTabAction(_: Any?) {
        mainWindowController?.stageViewController.selectNextTab()
    }

    @objc private func toggleSidebarAction(_: Any?) {
        mainWindowController?.toggleZenMode()
    }

    @objc private func focusSidebarAction(_: Any?) {
        mainWindowController?.focusSidebar()
    }

    @objc private func focusTerminalAction(_: Any?) {
        mainWindowController?.focusTerminal()
    }

    @objc private func openSearchPaletteAction(_: Any?) {
        mainWindowController?.openSearchPalette()
    }

    @objc private func openGlobalSearchAction(_: Any?) {
        mainWindowController?.openGlobalSearch()
    }

    @objc private func openSessionHistoryAction(_: Any?) {
        mainWindowController?.openSessionHistory()
    }

    @objc private func pickTextAction(_: Any?) {
        guard let controller = mainWindowController else { return }
        controller.pickTextFromMenu(bringToFront: controller.bringToFront)
    }

    @objc private func openAttentionQueueAction(_: Any?) {
        mainWindowController?.toggleAttentionQueue()
    }

    @objc private func openThemePickerAction(_: Any?) {
        mainWindowController?.openThemePicker()
    }

    @objc private func openSettingsAction(_: Any?) {
        mainWindowController?.openSettings()
    }

    @objc private func checkForUpdatesAction(_: Any?) {
        mainWindowController?.checkForUpdates()
    }

    @objc private func setAppearanceModeAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = ThemeAppearanceMode(rawValue: raw)
        else { return }
        mainWindowController?.applyAppearanceMode(mode)
    }

    // MARK: - Menu Construction

    func makeMainMenu() -> NSMenu {
        let appName = "Nekox"

        let appMenu = NSMenu(title: appName)
        appMenu.addItem(
            withTitle: "About \(appName)",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        let settingsItem = appMenu.addItem(
            withTitle: L10n.s("设置…", "Settings…"),
            action: #selector(openSettingsAction(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        shortcutMenuItems[.openSettings] = settingsItem
        appMenu.addItem(withTitle: L10n.s("检查更新…", "Check for Updates…"), action: #selector(checkForUpdatesAction(_:)), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Hide \(appName)",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(
            withTitle: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit \(appName)",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )

        // Edit menu (routes Cmd+Z/C/V/X/A to the active Ghostty TerminalView or text field)
        let editMenu = NSMenu(title: L10n.s("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.s("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L10n.s("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.s("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.s("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.s("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.s("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let pickText = editMenu.addItem(withTitle: L10n.s("挑选文字…", "Pick Text…"), action: #selector(pickTextAction(_:)), keyEquivalent: "e")
        pickText.keyEquivalentModifierMask = [.control, .option]
        pickText.target = self
        shortcutMenuItems[.pickText] = pickText

        // Shell menu
        let shellMenu = NSMenu(title: L10n.s("终端", "Shell"))
        let newTab = shellMenu.addItem(withTitle: L10n.s("新建标签页", "New Tab"), action: #selector(newTabAction(_:)), keyEquivalent: "t")
        newTab.target = self
        shortcutMenuItems[.newLocalTab] = newTab
        shellMenu.addItem(.separator())
        let splitH = shellMenu.addItem(
            withTitle: L10n.s("左右分屏", "Split Horizontally"),
            action: #selector(splitHorizontalAction(_:)),
            keyEquivalent: "v"
        )
        splitH.keyEquivalentModifierMask = [.control, .option]
        splitH.target = self
        shortcutMenuItems[.splitHorizontal] = splitH
        let splitV = shellMenu.addItem(
            withTitle: L10n.s("上下分屏", "Split Vertically"),
            action: #selector(splitVerticalAction(_:)),
            keyEquivalent: "s"
        )
        splitV.keyEquivalentModifierMask = [.control, .option]
        splitV.target = self
        shortcutMenuItems[.splitVertical] = splitV
        let pullPane = shellMenu.addItem(
            withTitle: L10n.s("拉入 Pane 并排…", "Pull Pane into Split…"),
            action: #selector(pullPaneAction(_:)),
            keyEquivalent: "p"
        )
        pullPane.keyEquivalentModifierMask = [.control, .option]
        pullPane.target = self
        shortcutMenuItems[.pullPane] = pullPane
        let undockPane = shellMenu.addItem(
            withTitle: L10n.s("移出分屏 Pane…", "Move Pane Out of Split…"),
            action: #selector(undockSplitPaneAction(_:)),
            keyEquivalent: "b"
        )
        undockPane.keyEquivalentModifierMask = [.control, .option]
        undockPane.target = self
        shortcutMenuItems[.undockSplitPane] = undockPane
        shellMenu.addItem(.separator())
        let sleep = shellMenu.addItem(withTitle: L10n.s("休眠 / 唤醒 Agent", "Put Agent to Sleep / Wake It"), action: #selector(toggleSleepAction(_:)), keyEquivalent: "s")
        sleep.keyEquivalentModifierMask = [.command, .shift]
        sleep.target = self
        shortcutMenuItems[.toggleSleep] = sleep
        shellMenu.addItem(.separator())
        let closeItem = shellMenu.addItem(
            withTitle: L10n.s("关闭标签页或本地分屏", "Close Tab or Local Split"),
            action: #selector(closePaneOrTabAction(_:)),
            keyEquivalent: "w"
        )
        closeItem.target = self
        shortcutMenuItems[.closeCurrentPaneOrTab] = closeItem

        // View menu (Sidebar / Zen / Focus)
        let viewMenu = NSMenu(title: L10n.s("显示", "View"))
        let toggleSidebar = viewMenu.addItem(
            withTitle: L10n.s("切换侧边栏（禅模式）", "Toggle Sidebar (Zen Mode)"),
            action: #selector(toggleSidebarAction(_:)),
            keyEquivalent: "b"
        )
        toggleSidebar.target = self
        shortcutMenuItems[.toggleZenMode] = toggleSidebar
        viewMenu.addItem(.separator())
        let focusSidebar = viewMenu.addItem(
            withTitle: L10n.s("聚焦左侧边栏", "Focus Sidebar"),
            action: #selector(focusSidebarAction(_:)),
            keyEquivalent: "e"
        )
        focusSidebar.keyEquivalentModifierMask = [.command]
        focusSidebar.target = self
        shortcutMenuItems[.focusSidebar] = focusSidebar
        let focusTerminal = viewMenu.addItem(
            withTitle: L10n.s("聚焦终端", "Focus Terminal"),
            action: #selector(focusTerminalAction(_:)),
            keyEquivalent: "l"
        )
        focusTerminal.keyEquivalentModifierMask = [.option]
        focusTerminal.target = self
        shortcutMenuItems[.focusTerminal] = focusTerminal
        viewMenu.addItem(.separator())
        let quickJump = viewMenu.addItem(
            withTitle: L10n.s("快速跳转", "Quick Jump"),
            action: #selector(openSearchPaletteAction(_:)),
            keyEquivalent: "f"
        )
        quickJump.keyEquivalentModifierMask = [.command]
        quickJump.target = self
        shortcutMenuItems[.openSearchPalette] = quickJump
        let globalSearch = viewMenu.addItem(
            withTitle: L10n.s("跨节点全局搜索", "Cluster Global Search"),
            action: #selector(openGlobalSearchAction(_:)),
            keyEquivalent: "f"
        )
        globalSearch.keyEquivalentModifierMask = [.command, .shift]
        globalSearch.target = self
        shortcutMenuItems[.openGlobalSearch] = globalSearch
        let sessionHistory = viewMenu.addItem(
            withTitle: L10n.s("历史会话与续聊", "Session History & Resume"),
            action: #selector(openSessionHistoryAction(_:)),
            keyEquivalent: "h"
        )
        sessionHistory.keyEquivalentModifierMask = [.command, .shift]
        sessionHistory.target = self
        shortcutMenuItems[.openSessionHistory] = sessionHistory
        let pendingQueue = viewMenu.addItem(
            withTitle: L10n.s("待办", "To Do"),
            action: #selector(openAttentionQueueAction(_:)),
            keyEquivalent: "j"
        )
        pendingQueue.keyEquivalentModifierMask = [.command, .shift]
        pendingQueue.target = self
        shortcutMenuItems[.openAttentionQueue] = pendingQueue
        let openDocument = viewMenu.addItem(
            withTitle: L10n.s("打开文档…", "Open Document…"),
            action: #selector(openDocumentAction(_:)),
            keyEquivalent: "o"
        )
        openDocument.target = self
        shortcutMenuItems[.openDocument] = openDocument

        // Appearance menu (Choose Theme… + Auto / Crisp Light / Crisp Dark)
        let appearanceMenu = NSMenu(title: L10n.s("外观", "Appearance"))
        let chooseTheme = appearanceMenu.addItem(
            withTitle: L10n.s("选择主题…", "Choose Theme…"),
            action: #selector(openThemePickerAction(_:)),
            keyEquivalent: ""
        )
        chooseTheme.target = self
        appearanceMenu.addItem(.separator())
        appearanceMenuItems.removeAll()
        for mode in ThemeAppearanceMode.allCases {
            let item = appearanceMenu.addItem(
                withTitle: mode.menuTitle,
                action: #selector(setAppearanceModeAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            appearanceMenuItems[mode] = item
        }

        // Window menu
        let windowMenu = NSMenu(title: L10n.s("窗口", "Window"))
        windowMenu.addItem(
            withTitle: L10n.s("最小化", "Minimize"),
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: L10n.s("缩放", "Zoom"),
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        windowMenu.addItem(.separator())
        let prevTab = windowMenu.addItem(
            withTitle: L10n.s("上一个标签页", "Previous Tab"),
            action: #selector(previousTabAction(_:)),
            keyEquivalent: "["
        )
        prevTab.keyEquivalentModifierMask = [.command, .shift]
        prevTab.target = self
        let nextTab = windowMenu.addItem(
            withTitle: L10n.s("下一个标签页", "Next Tab"),
            action: #selector(nextTabAction(_:)),
            keyEquivalent: "]"
        )
        nextTab.keyEquivalentModifierMask = [.command, .shift]
        nextTab.target = self

        let mainMenu = NSMenu()
        for menu in [appMenu, editMenu, shellMenu, viewMenu, appearanceMenu, windowMenu] {
            let container = mainMenu.addItem(withTitle: menu.title, action: nil, keyEquivalent: "")
            container.submenu = menu
        }
        NSApp.windowsMenu = windowMenu
        return mainMenu
    }

    private func updateMenuShortcuts(_ registry: ShortcutRegistry) {
        for (actionID, menuItem) in shortcutMenuItems {
            let binding = registry.binding(for: actionID)
            if let eq = binding.menuKeyEquivalent {
                menuItem.keyEquivalent = eq.key
                menuItem.keyEquivalentModifierMask = eq.modifiers
            }
        }
    }

    private func updateAppearanceMenuCheckmarks(selection: ThemeSelection) {
        let activeMode: ThemeAppearanceMode? = switch selection {
        case .auto, .adaptive, .customAdaptive: .auto
        case let .preset(id) where id == ThemePresets.crispLight.id: .crispLight
        case let .preset(id) where id == ThemePresets.crispDark.id: .crispDark
        default: nil
        }
        for (mode, item) in appearanceMenuItems {
            item.state = (mode == activeMode) ? .on : .off
        }
    }
}
