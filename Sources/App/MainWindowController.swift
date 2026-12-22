import AppKit
import Foundation
import GhosttyTerminal
import SwiftUI

private final class SidebarContainerViewController: NSViewController {
    private var hostingView: NSHostingView<SidebarView>?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: MainWindowController.defaultSidebarWidth, height: 822))
        root.wantsLayer = true
        self.view = root
    }

    func update(sidebarView: SidebarView) {
        if let hostingView {
            hostingView.rootView = sidebarView
        } else {
            let host = NSHostingView(rootView: sidebarView)
            host.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(host)
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: view.topAnchor),
                host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                host.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            hostingView = host
        }
    }
}

private final class NekoxSplitViewController: NSSplitViewController {
    var onDividerDidMove: ((CGFloat) -> Void)?
    var dividerColorOverride: NSColor = .separatorColor {
        didSet {
            splitView.needsDisplay = true
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.dividerStyle = .thin
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard let firstItem = splitViewItems.first, !firstItem.isCollapsed else { return }
        let width = firstItem.viewController.view.frame.width
        if width > 1 {
            onDividerDidMove?(width)
        }
    }
}

@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public static let defaultSidebarWidth: CGFloat = 318
    public static let minSidebarWidth: CGFloat = 220
    public static let maxSidebarWidth: CGFloat = 480
    public static let sidebarWidthStep: CGFloat = 20
    private static let sidebarWidthDefaultsKey = "nekox.sidebarWidth"

    public let appState: AppState
    public let sidebarNav: SidebarNavigationModel
    public let terminalController: TerminalController
    public let themeRegistry: ThemeRegistry
    public let ccSessionManager: TmuxCCSessionManager
    public let tabPool: TabSurfacePool
    public let stageViewController: StageViewController
    public let focusRouter: FocusRouter
    public var onAppearanceModeDidChange: ((ThemeAppearanceMode) -> Void)?

    public private(set) var focusZone: FocusZone = .sidebar
    public private(set) var sidebarWidth: CGFloat
    public private(set) var isZenMode: Bool = false

    private let splitViewController = NekoxSplitViewController()
    private let sidebarVC = SidebarContainerViewController()
    private let sidebarSplitItem: NSSplitViewItem
    private let stageSplitItem: NSSplitViewItem

    private var appearanceObservation: NSKeyValueObservation?
    private var didShutdown = false
    private var isProgrammaticResize = false

    public init(
        config: NekoxConfig = .defaults(),
        hiddenStore: HiddenStore = HiddenStore()
    ) {
        let savedWidth = UserDefaults.standard.object(forKey: Self.sidebarWidthDefaultsKey) as? Double
        let initialWidth = Self.clampSidebarWidth(savedWidth.map { CGFloat($0) } ?? Self.defaultSidebarWidth)

        let state = AppState(config: config, hiddenStore: hiddenStore)
        let nav = SidebarNavigationModel()
        let initialMode = Self.resolveThemeMode(from: config.theme)
        let registry = ThemeRegistry(mode: initialMode)

        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: registry.terminalTheme
        )
        registry.apply(to: controller)

        let ccManager = TmuxCCSessionManager(controlDir: config.sshControlDir)
        let slotFactory = LiveTabSurfaceSlotFactory(
            controller: controller,
            controlDir: config.sshControlDir,
            ccSessionManager: ccManager,
            hostConfigProvider: { [weak state] hostID in
                state?.config.hosts.first(where: { $0.id == hostID })
            }
        )
        let pool = TabSurfacePool(slotFactory: slotFactory)
        let stage = StageViewController(pool: pool, themeRegistry: registry)

        let sidebarItem = NSSplitViewItem(viewController: sidebarVC)
        sidebarItem.minimumThickness = Self.minSidebarWidth
        sidebarItem.maximumThickness = Self.maxSidebarWidth
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = .defaultLow

        let stageItem = NSSplitViewItem(viewController: stage)
        stageItem.minimumThickness = 360
        stageItem.canCollapse = false

        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(stageItem)

        let defaultSize = NSSize(width: 1340, height: 822)
        let minSize = NSSize(width: 720, height: 480)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Nekox"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.isOpaque = true
        window.backgroundColor = registry.activePalette.bgTerminal.nsColor
        window.contentMinSize = minSize
        window.contentViewController = splitViewController
        window.setContentSize(defaultSize)
        window.center()

        self.appState = state
        self.sidebarNav = nav
        self.terminalController = controller
        self.themeRegistry = registry
        self.ccSessionManager = ccManager
        self.tabPool = pool
        self.stageViewController = stage
        self.sidebarWidth = initialWidth
        self.sidebarSplitItem = sidebarItem
        self.stageSplitItem = stageItem
        self.focusRouter = FocusRouter(initialZone: .sidebar, targetWindow: window) { _ in }

        super.init(window: window)
        window.delegate = self

        // Replace router with full weak-self action dispatcher now that `self` is initialized.
        let activeRouter = FocusRouter(initialZone: focusZone, targetWindow: window) { [weak self] action in
            self?.handleFocusAction(action)
        }
        // Rebind focus router reference via a helper wrapper.
        wireRouter(activeRouter)

        splitViewController.onDividerDidMove = { [weak self] width in
            guard let self, !self.isProgrammaticResize, !self.isZenMode else { return }
            let clamped = Self.clampSidebarWidth(width)
            if abs(clamped - self.sidebarWidth) >= 1 {
                self.sidebarWidth = clamped
                UserDefaults.standard.set(Double(clamped), forKey: Self.sidebarWidthDefaultsKey)
                self.refreshSidebar()
            }
        }

        stage.onCycleAppearance = { [weak self] in
            self?.cycleAppearanceMode()
        }
        stage.onFocusSidebar = { [weak self] in
            self?.focusSidebar()
        }
        stage.onFocusTerminal = { [weak self] in
            self?.focusTerminal()
        }

        appState.onPreviewDebounced = { [weak self] item in
            guard let self else { return }
            self.stageViewController.previewTmuxItem(item)
            if self.focusZone == .sidebar {
                self.window?.makeFirstResponder(self.window?.contentView)
            }
            self.refreshAllChrome()
        }

        appState.onSnapshotsUpdated = { [weak self] snapshots in
            guard let self else { return }
            self.tabPool.syncSnapshots(snapshots, hiddenStore: self.appState.hiddenStore)
            self.sidebarNav.sync(with: self.appState.projection)
            self.refreshAllChrome()
        }

        Task {
            await ccManager.setOnStructureEvent { [weak state] in
                Task { @MainActor [weak state] in
                    await state?.refreshNow()
                }
            }
        }

        sidebarNav.sync(with: appState.projection)
        observeEffectiveAppearance(on: window)
        applyAppearanceMode(registry.mode)
        refreshAllChrome()
    }

    private var activeFocusRouter: FocusRouter?

    private func wireRouter(_ router: FocusRouter) {
        self.activeFocusRouter = router
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showMainWindow(startPolling: Bool = true) {
        showWindow(nil)
        setSidebarWidth(sidebarWidth, persist: false)
        stageViewController.ensureInitialTab()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        focusSidebar()
        activeFocusRouter?.start()
        if startPolling {
            appState.startPollingLoop()
        }
    }

    // MARK: - Focus & Zen Mode

    public func focusSidebar() {
        if isZenMode {
            setZenMode(false)
        }
        focusZone = .sidebar
        activeFocusRouter?.zone = .sidebar
        stageViewController.focusZone = .sidebar
        window?.makeFirstResponder(window?.contentView)
        refreshSidebar()
    }

    public func focusTerminal() {
        focusZone = .terminal
        activeFocusRouter?.zone = .terminal
        stageViewController.focusZone = .terminal
        stageViewController.focusActiveTerminal()
        refreshSidebar()
    }

    public func toggleZenMode() {
        setZenMode(!isZenMode)
    }

    public func setZenMode(_ collapsed: Bool) {
        guard isZenMode != collapsed else { return }
        isZenMode = collapsed
        isProgrammaticResize = true
        sidebarSplitItem.isCollapsed = collapsed
        if !collapsed {
            splitViewController.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
        }
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticResize = false
        }
        stageViewController.isZenMode = collapsed
        if collapsed {
            focusTerminal()
        } else {
            refreshAllChrome()
        }
    }

    public func adjustSidebarWidth(by delta: CGFloat) {
        setSidebarWidth(sidebarWidth + delta, persist: true)
    }

    public func resetSidebarWidth() {
        setSidebarWidth(Self.defaultSidebarWidth, persist: true)
    }

    public func setSidebarWidth(_ width: CGFloat, persist: Bool) {
        let clamped = Self.clampSidebarWidth(width)
        sidebarWidth = clamped
        if persist {
            UserDefaults.standard.set(Double(clamped), forKey: Self.sidebarWidthDefaultsKey)
        }
        guard !isZenMode else { return }
        isProgrammaticResize = true
        splitViewController.splitView.setPosition(clamped, ofDividerAt: 0)
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticResize = false
        }
        refreshSidebar()
    }

    // MARK: - Theme

    public func applyAppearanceMode(_ mode: ThemeAppearanceMode) {
        themeRegistry.setMode(mode, applyingTo: terminalController)
        window?.appearance = themeRegistry.preferredNSAppearance
        window?.backgroundColor = themeRegistry.activePalette.bgTerminal.nsColor
        terminalController.setTheme(themeRegistry.terminalTheme)
        terminalController.setColorScheme(themeRegistry.effectiveColorScheme)
        stageViewController.applyTheme()
        refreshSidebar()
        onAppearanceModeDidChange?(mode)
    }

    public func cycleAppearanceMode() {
        let modes = ThemeAppearanceMode.allCases
        guard let idx = modes.firstIndex(of: themeRegistry.mode) else {
            applyAppearanceMode(.auto)
            return
        }
        applyAppearanceMode(modes[(idx + 1) % modes.count])
    }

    // MARK: - Lifecycle

    public func windowWillClose(_: Notification) {
        shutdown()
    }

    public func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true

        activeFocusRouter?.stop()
        focusRouter.stop()
        appearanceObservation?.invalidate()
        appearanceObservation = nil

        appState.stopPollingLoop()
        appState.cancelPendingPreview()
        stageViewController.terminateAll()
        let ccManager = ccSessionManager
        Task.detached(priority: .utility) {
            await ccManager.shutdown()
        }
        try? appState.hiddenStore.save()
    }

    // MARK: - Action Dispatch

    private func handleFocusAction(_ action: FocusAction) {
        switch action {
        // Global hotkeys
        case .focusSidebar:
            focusSidebar()
        case .focusTerminal:
            focusTerminal()
        case .toggleZenMode:
            toggleZenMode()
        case .shrinkSidebar:
            adjustSidebarWidth(by: -Self.sidebarWidthStep)
        case .widenSidebar:
            adjustSidebarWidth(by: Self.sidebarWidthStep)
        case .resetSidebarWidth:
            resetSidebarWidth()
        case .newLocalTab:
            stageViewController.newLocalTab()
            focusTerminal()
        case .closeCurrentPaneOrTab:
            stageViewController.closeFocusedPaneOrTab()
            refreshAllChrome()
        case .previousTab:
            stageViewController.selectPreviousTab()
            refreshAllChrome()
        case .nextTab:
            stageViewController.selectNextTab()
            refreshAllChrome()
        case let .selectTab(index):
            stageViewController.selectTab(at: index, focusTerminal: true)
            focusTerminal()
        case .splitHorizontal:
            stageViewController.splitFocused(axis: .horizontal)
        case .splitVertical:
            stageViewController.splitFocused(axis: .vertical)
        case .quitApp:
            NSApp.terminate(nil)

        // Sidebar actions (IME-immune)
        case .sidebarMoveDown:
            handleSidebarCommand(sidebarNav.moveDown())
        case .sidebarMoveUp:
            handleSidebarCommand(sidebarNav.moveUp())
        case .sidebarJumpTop:
            handleSidebarCommand(sidebarNav.jumpTop())
        case .sidebarJumpBottom:
            handleSidebarCommand(sidebarNav.jumpBottom())
        case .sidebarOpenOrToggle:
            handleSidebarCommand(sidebarNav.handleEnter(appState: appState))
        case .sidebarCommitAndFocus:
            handleSidebarCommand(sidebarNav.handleCommitL())
        case .sidebarOpenInBackground:
            handleSidebarCommand(sidebarNav.handleOpenBackground())
        case .sidebarRight:
            handleSidebarCommand(sidebarNav.handleRightArrow(appState: appState))
        case .sidebarToggleCollapse:
            handleSidebarCommand(sidebarNav.handleToggleCollapse(appState: appState))
        case .sidebarLeft:
            handleSidebarCommand(sidebarNav.handleLeftArrow(appState: appState))
        case .sidebarToggleCollapseAll:
            handleSidebarCommand(sidebarNav.handleToggleCollapseAll(appState: appState))
        case .sidebarTogglePin:
            handleSidebarCommand(sidebarNav.handleTogglePin(appState: appState))
        case .sidebarForceRefresh:
            Task { @MainActor [weak self] in
                await self?.appState.refreshNow()
            }
        case let .sidebarDirectSelect(index):
            handleSidebarCommand(sidebarNav.handleDirectSelect(index: index))
        case .sidebarNextAttention:
            handleSidebarCommand(sidebarNav.handleJumpNextAttention(appState: appState))
        case .sidebarFilterAll:
            handleSidebarCommand(sidebarNav.applyFilter(.all, appState: appState))
        case .sidebarToggleBareShells:
            handleSidebarCommand(sidebarNav.toggleBareShells(appState: appState))
        case .sidebarFilterWaiting:
            handleSidebarCommand(sidebarNav.applyFilter(.waiting, appState: appState))
        case .sidebarFilterRunning:
            handleSidebarCommand(sidebarNav.applyFilter(.running, appState: appState))
        case .sidebarFilterIdle:
            handleSidebarCommand(sidebarNav.applyFilter(.idle, appState: appState))
        case .sidebarCycleHostFilter:
            handleSidebarCommand(sidebarNav.cycleHostFilter(appState: appState))
        case .sidebarToggleGrouping:
            handleSidebarCommand(sidebarNav.toggleGrouping(appState: appState))
        case .sidebarShrinkWidth:
            adjustSidebarWidth(by: -Self.sidebarWidthStep)
        case .sidebarWidenWidth:
            adjustSidebarWidth(by: Self.sidebarWidthStep)
        case .sidebarResetWidth:
            resetSidebarWidth()
        case .sidebarCollapseZen:
            setZenMode(true)
        case .sidebarQuit:
            NSApp.terminate(nil)
        }
    }

    private func handleSidebarCommand(_ command: SidebarNavigationCommand) {
        switch command {
        case .none:
            break
        case let .preview(item):
            appState.schedulePreview(for: item)
            refreshSidebar()
        case let .commitAndFocus(item):
            appState.cancelPendingPreview()
            appState.activeKey = item.key
            appState.selectedKey = item.key
            Task { @MainActor [weak self] in
                await self?.appState.markRead(key: item.key)
            }
            stageViewController.commitTmuxItem(item, activate: true, focusTerminal: true)
            focusTerminal()
            refreshAllChrome()
        case let .openInBackground(item):
            stageViewController.commitTmuxItem(item, activate: false, focusTerminal: false)
            refreshAllChrome()
        case .stateChanged:
            refreshAllChrome()
        }
    }

    // MARK: - Chrome Refresh

    private func refreshAllChrome() {
        stageViewController.attentionCount = appState.projection.attentionCount
        stageViewController.refreshTabBar()
        refreshSidebar()
    }

    private func refreshSidebar() {
        let view = SidebarView(
            appState: appState,
            navModel: sidebarNav,
            palette: themeRegistry.activePalette,
            focusZone: focusZone,
            sidebarWidth: sidebarWidth,
            onSelectRow: { [weak self] rowID in
                guard let self else { return }
                let cmd = self.sidebarNav.selectRow(id: rowID)
                self.handleSidebarCommand(cmd)
            },
            onCommitItem: { [weak self] item in
                self?.handleSidebarCommand(.commitAndFocus(item))
            },
            onToggleHost: { [weak self] hostID in
                guard let self else { return }
                _ = try? self.appState.toggleHostCollapsed(hostID: hostID)
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
            },
            onToggleSession: { [weak self] sessionID in
                guard let self else { return }
                _ = try? self.appState.toggleSessionCollapsed(hostSession: sessionID)
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
            },
            onFocusSidebar: { [weak self] in
                self?.focusSidebar()
            },
            onFilterChange: { [weak self] filter in
                guard let self else { return }
                self.handleSidebarCommand(self.sidebarNav.applyFilter(filter, appState: self.appState))
            },
            onToggleBareShells: { [weak self] in
                guard let self else { return }
                self.handleSidebarCommand(self.sidebarNav.toggleBareShells(appState: self.appState))
            },
            onCycleHostFilter: { [weak self] in
                guard let self else { return }
                self.handleSidebarCommand(self.sidebarNav.cycleHostFilter(appState: self.appState))
            }
        )
        sidebarVC.update(sidebarView: view)
    }

    // MARK: - Helpers

    private static func clampSidebarWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, minSidebarWidth), maxSidebarWidth)
    }

    private static func resolveThemeMode(from themeName: String) -> ThemeAppearanceMode {
        switch themeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "crisp-light", "light":
            .crispLight
        case "crisp-dark", "dark":
            .crispDark
        default:
            .auto
        }
    }

    private func observeEffectiveAppearance(on window: NSWindow) {
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self, weak window] _, _ in
            Task { @MainActor [weak self, weak window] in
                guard let self, self.themeRegistry.mode == .auto else { return }
                let appearance = window?.effectiveAppearance ?? NSApp.effectiveAppearance
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                self.themeRegistry.updateSystemIsDark(isDark, applyingTo: self.terminalController)
                window?.backgroundColor = self.themeRegistry.activePalette.bgTerminal.nsColor
                self.stageViewController.applyTheme()
                self.refreshSidebar()
            }
        }
    }
}
