import AppKit
import Foundation
import GhosttyTerminal
import SwiftUI

private final class SidebarContainerViewController: NSViewController {
    private var hostingView: NSHostingView<SidebarView>?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: MainWindowController.defaultSidebarWidth, height: 822))
        root.wantsLayer = false
        self.view = root
    }

    func installIfNeeded(sidebarView: @autoclosure () -> SidebarView) {
        guard hostingView == nil else { return }
        let host = NSHostingView(rootView: sidebarView())
        host.sizingOptions = []
        host.safeAreaRegions = []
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

private final class NekoxSplitViewController: NSSplitViewController {
    var onDividerDidMove: ((CGFloat) -> Void)?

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
    public static let defaultSidebarWidth: CGFloat = 264
    public static let minSidebarWidth: CGFloat = 216
    public static let maxSidebarWidth: CGFloat = 440
    public static let sidebarWidthStep: CGFloat = 20
    private static let sidebarWidthDefaultsKey = "nekox.sidebarWidth.v2"

    public let appState: AppState
    public let sidebarNav: SidebarNavigationModel
    public let sidebarChromeState: SidebarChromeState
    public let terminalController: TerminalController
    public let themeRegistry: ThemeRegistry
    public let ccSessionManager: TmuxCCSessionManager
    public let tabPool: TabSurfacePool
    public let stageViewController: StageViewController
    public let focusRouter: FocusRouter
    public let siligoClient: SiliGoClient
    public let notificationManager = NotificationManager()
    private(set) lazy var notices = NoticeRouter(system: notificationManager)
    private var sightObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var screenObserver: UUID?
    private var sightCheck: Task<Void, Never>?
    /// The user sees the window. A test has none in view.
    lazy var canSeeWindow: () -> Bool = { [weak self] in self?.canUserSeeMainWindow ?? false }
    /// Also while the user works in another app.
    lazy var isWindowOnScreen: () -> Bool = { [weak self] in WindowSight(self?.window).isSeen }
    /// The user wants these to sleep, though they are on screen.
    private var panesToSleep: Set<String> = []
    /// Where other windows of Nekox cover it.
    lazy var coveredAreas: () -> [NSRect] = { [weak self] in
        guard let self else { return [] }
        return window?.frames(inFront: [
            settingsWindowController?.window, loadedDocuments?.window, loadedQuickTerminal?.shade, loadedQuickTerminal?.panel,
        ]) ?? []
    }
    public let desktopPresenceReporter = DesktopPresenceReporter()
    public var onAppearanceModeDidChange: ((ThemeAppearanceMode) -> Void)?
    public var onShortcutsDidChange: ((ShortcutRegistry) -> Void)?
    public var onLanguageDidChange: (() -> Void)?
    public var onPaletteDidChange: ((NekoxThemePalette) -> Void)?
    public var onStatusSummaryChanged: ((StatusBarSummary) -> Void)?
    private var lastEmittedStatusSummary: StatusBarSummary?

    public private(set) var focusZone: FocusZone = .sidebar
    public private(set) var sidebarWidth: CGFloat
    public private(set) var isZenMode: Bool = false

    private enum ActiveOverlay {
        case search(SearchPaletteModel)
        case globalSearch(GlobalSearchModel)
        case sessionHistory(SessionHistoryModel)
        case pullPane(PullPaneModel)
        case documents(DocumentPickerModel)
        case pickText(PickModel)
        case movePane(MovePaneModel)
        case attentionQueue(AttentionQueueModel)
        case dispatchGraph(DispatchGraphModel)
        case agentLauncher(AgentLauncherModel)
        case templateStart(TemplateStartModel)
        case templateForm(TemplateFormModel)
        case killConfirm(KillConfirmModel)
        case textPrompt(TextPromptModel)
        case hiddenManager(HiddenManagerModel)
        case themePicker(ThemePickerModel)
        case help
        case imageViewer(PaneImagesModel)
        case workerSteps(WorkerStepsModel)

        @MainActor var kind: OverlayKind {
            switch self {
            case .search: .search
            case .globalSearch: .globalSearch
            case .sessionHistory: .sessionHistory
            case .pullPane: .pullPane
            case .documents: .documents
            case .pickText: .pickText
            case .movePane: .movePane
            case .attentionQueue: .attentionQueue
            case .dispatchGraph: .dispatchGraph
            case .agentLauncher: .agentLauncher
            case .templateStart: .templateStart
            case let .templateForm(model): model.overlayKind
            case .killConfirm: .killConfirm
            case let .textPrompt(model): model.overlayKind
            case .hiddenManager: .hiddenManager
            case let .themePicker(model): model.isSearching ? .themePickerSearch : .themePicker
            case .help: .help
            case .imageViewer: .imageViewer
            case .workerSteps: .workerSteps
            }
        }
    }

    private let splitViewController = NekoxSplitViewController()
    private let sidebarVC = SidebarContainerViewController()
    private let sidebarSplitItem: NSSplitViewItem
    private let stageSplitItem: NSSplitViewItem

    private var activeOverlay: ActiveOverlay? {
        didSet {
            if (oldValue == nil) != (activeOverlay == nil) { (window?.firstResponder as? LinkTerminalView)?.updateCursor() }
        }
    }
    var isShowingOverlay: Bool { activeOverlay != nil }
    var agentLauncher: AgentLauncherModel? { if case let .agentLauncher(model) = activeOverlay { model } else { nil } }
    var themePicker: ThemePickerModel? { if case let .themePicker(model) = activeOverlay { model } else { nil } }
    /// Where the characters are. Tests have a folder of their own.
    var skins = SkinFolder.standard
    let skinReader = SkinReader()
    private var skinCheck: Task<Void, Never>?
    /// By host in Axon, so the launcher has its numbers at once. Every opening asks again.
    private var templatesByHost: [String: [AgentTemplate]] = [:]
    /// The latest request for the templates of a host. The answers to earlier ones do not count.
    private var templateLoads: [String: UUID] = [:]
    private(set) var settingsViewModel: SettingsViewModel?
    private var settingsWindowController: SettingsWindowController?
    private var previousFocusZone: FocusZone = .sidebar
    private var killPreviewTask: Task<Void, Never>?
    private var inFlightMarkReadKeys: Set<String> = []
    private var siligoSyncTask: Task<Void, Never>?
    private var lastSiliGoSyncAt: Date?
    private var appearanceObservation: NSKeyValueObservation?
    private var sidebarWidthPersistTask: Task<Void, Never>?
    private var didShutdown = false
    /// A window of `windowsWithSecrets` is there, or has just become one of them.
    var onSecret: (NSWindow) -> Void = { _ in }
    private var wasConfigSelected = false
    private var configLeft: ContinuousClock.Instant?
    private var loadedDocuments: DocumentWindowController?
    private var documents: DocumentWindowController {
        if let loadedDocuments { return loadedDocuments }
        let controller = DocumentWindowController(theme: themeRegistry) { [appState] in appState.documentSource }
        controller.openInNvim = { [weak self] in try await self?.openInNvim($0) }
        controller.model.command = documentOpener.command
        controller.model.isLocal = documentOpener.isLocal
        controller.openWithCommand = { [documentOpener] location async throws(OpenCommand.Problem) in try await documentOpener.start(with: location) }
        controller.onLateProblem = { [documentOpener] in documentOpener.onProblem(.init(location: $0), $1) }
        controller.agents = documentAgents
        controller.mainFrame = { [weak self] in self?.window.flatMap { $0.isVisible && !$0.isMiniaturized ? $0.frame : nil } }
        use(controller)
        return controller
    }

    private(set) lazy var documentOpener: DocumentOpener = {
        let opener = DocumentOpener(
            config: { [appState] in appState.config }, isLocal: { [appState] in appState.isLocalHost($0) }, source: { [appState] in appState.documentSource }
        )
        opener.openHere = { [weak self] in self?.documents.open($0.location, fallback: $0.fallback, loaded: $0.loaded) }
        opener.onProblem = { [weak self] document, problem in
            self?.showOpenFailure(of: document.location.name, reason: problem.message) { [weak self] in self?.documentOpener.open(document, here: true) }
        }
        return opener
    }()

    func use(_ controller: DocumentWindowController) {
        controller.onSelect = { [weak self] in self?.documentWasSelected() }
        loadedDocuments = controller
    }

    /// For the notes on documents.
    private var documentAgents: DocumentAgents {
        var agents = DocumentAgents()
        agents.all = { [appState] in
            appState.projection.allItems.filter { $0.isAxonBacked && $0.provider.isAgent && !$0.isWorker }.map { item in
                let name = [item.displayName, item.pane.windowName, item.pane.paneID].first { !$0.isEmpty } ?? item.key
                return DocumentAgent(id: item.key, name: name, hostID: item.pane.hostID, icon: .resolve(for: item))
            }
        }
        agents.senders = { [appState] in appState.paneDocuments.senders(of: $0) }
        agents.asked = { [appState] in appState.paneDocuments.asked }
        agents.ask = { [appState] in appState.askForDocuments(of: $0) }
        agents.session = { [appState] key throws(DocumentNotesError) in
            guard let client = appState.axonClient else { throw .refused(DocumentError.offline.message) }
            let session: String?
            // Nothing is sent yet.
            do { session = try await client.runningSession(paneKey: key) } catch { throw .refused(AxonControlClient.extractServerErrorMessage(from: error)) }
            guard let session else { throw .noAgent }
            return session
        }
        agents.send = { [appState] session, text, id throws(DocumentNotesError) in
            guard let client = appState.axonClient else { throw .refused(DocumentError.offline.message) }
            return try await client.sendPrompt(sessionID: session, text: text, messageID: id)
        }
        return agents
    }

    private var nvimWindows = NvimWindows()

    private var loadedQuickTerminal: QuickTerminalController?
    var quickTerminal: QuickTerminalController {
        if let loadedQuickTerminal { return loadedQuickTerminal }
        let controller = QuickTerminalController(
            theme: themeRegistry, shortcuts: ShortcutRegistry(configMap: appState.config.shortcuts)
        ) { [terminalController, weak self] host in
            LocalTerminalSlot(
                controller: terminalController,
                launchConfig: host.launchConfig(controlDir: self?.appState.config.sshControlDir ?? NekoxConfig.defaultSSHControlDir),
                isNewShell: host.remote == nil
            )
        }
        controller.currentHost = { [weak self] in self?.quickTerminalHost ?? QuickTerminalHost(id: "", name: "") }
        controller.terminalArea = { [weak self] in
            guard let self, let window = self.window else { return nil }
            let view = self.stageViewController.view
            return (
                window.convertToScreen(view.convert(view.bounds, to: nil)),
                window.isVisible && window.occlusionState.contains(.visible)
            )
        }
        controller.onCoverChange = { [weak self] in self?.notices.sightChanged() }
        loadedQuickTerminal = controller
        return controller
    }
    /// The host of the row under the cursor while the user is in the sidebar, else that of the window in view.
    /// It is this Mac when there is neither, or no way to log in there.
    var quickTerminalHost: QuickTerminalHost {
        let hostID: String? = if focusZone == .sidebar, let row = sidebarNav.selectedRow {
            switch row {
            case let .host(group): group.id
            case let .session(session): session.hostID
            case let .pinnedItem(p), let .activeItem(p), let .treeItem(p, _, _), let .statusItem(p): p.item.pane.hostID
            }
        } else {
            activeTabSelectionKey.map { String($0.prefix { $0 != ":" }) }
        }
        if let hostID, let host = appState.resolveHostConfig(hostID: hostID), !host.local, !host.ssh.isEmpty {
            return QuickTerminalHost(id: host.id, name: host.effectiveLabel, remote: host)
        }
        return QuickTerminalHost(id: "", name: appState.resolveLocalAxonHostID() ?? "")
    }
    private var quickTerminalHotKey: GlobalHotKey?
    private(set) var desktopCenter: DesktopCenter?
    /// Where the user stepped with "next" or "previous". They may only be on their way to another one.
    private var steppedKey: String?
    private var isProgrammaticResize = false
    /// Counts up with each time the sidebar comes or goes, so that only the last one ends it.
    private var sidebarMove = 0
    private var isSidebarMoving = false
    private var pendingNotificationItemKey: String?
    public private(set) var configLoadError: String?

    public init(
        config: NekoxConfig = .defaults(),
        hiddenStore: HiddenStore = HiddenStore(),
        configLoadError: String? = nil,
        slotFactoryOverride: (any TabSurfaceSlotFactory)? = nil
    ) {
        self.configLoadError = configLoadError
        let savedWidth = UserDefaults.standard.object(forKey: Self.sidebarWidthDefaultsKey) as? Double
        let initialWidth = Self.clampSidebarWidth(savedWidth.map { CGFloat($0) } ?? Self.defaultSidebarWidth)

        let state = AppState(config: config, hiddenStore: hiddenStore)
        L10n.shared.language = AppLanguage(rawValue: config.language) ?? .system
        let nav = SidebarNavigationModel()
        let registry = ThemeRegistry(themeName: config.theme, customOverrides: config.themeCustom)
        registry.tabThemes = TabThemes(fileURL: hiddenStore.fileURL?.deletingLastPathComponent().appendingPathComponent("tab-themes.json"))
        registry.tabThemes.panesOfWindow = { [weak state] item in state?.keysInWindow(of: item) ?? [item.key] }
        registry.tabThemes.isInAnotherWindow = { [weak state] in state?.isInAnotherWindow($0, than: $1) == true }
        let chromeState = SidebarChromeState(
            palette: registry.activePalette,
            focusZone: .sidebar,
            sidebarWidth: initialWidth
        )
        let siligo = SiliGoClient.fromConfig(config)

        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: registry.terminalTheme
        )
        registry.apply(to: controller)

        final class WeakPoolBox {
            weak var pool: TabSurfacePool?
        }
        let poolBox = WeakPoolBox()

        let ccManager = TmuxCCSessionManager(controlDir: config.sshControlDir)
        let slotFactory = LiveTabSurfaceSlotFactory(
            controller: controller,
            controlDir: config.sshControlDir,
            ccSessionManager: ccManager,
            hostConfigProvider: { [weak state] hostID in
                state?.config.hosts.first(where: { $0.id == hostID })
            },
            axonEndpointProvider: { [weak state] in
                guard let state else { return nil }
                return AxonEndpoint.fromConfig(state.config)
            },
            initialViewportProvider: {
                poolBox.pool?.lastKnownSinglePaneViewport
            },
            isLocalAxonHost: { [weak state] in state?.isLocalHost($0) ?? false }
        )
        let pool = TabSurfacePool(
            slotFactory: slotFactoryOverride ?? slotFactory,
            maxCommittedTmuxSurfaces: 12,
            maxPreviewSlots: 6
        )
        poolBox.pool = pool
        let stage = StageViewController(pool: pool, themeRegistry: registry)
        stage.applyTerminalGlowConfig(enabled: config.terminalFocusGlow, color: config.terminalFocusGlowColor)

        let sidebarItem = NSSplitViewItem(viewController: sidebarVC)
        sidebarItem.minimumThickness = Self.minSidebarWidth
        sidebarItem.maximumThickness = Self.maxSidebarWidth
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(260)

        let stageItem = NSSplitViewItem(viewController: stage)
        stageItem.minimumThickness = 360
        stageItem.canCollapse = false
        stageItem.titlebarSeparatorStyle = .none
        stageItem.holdingPriority = .defaultLow

        splitViewController.splitView.dividerStyle = .thin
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
        window.titlebarSeparatorStyle = .none
        let toolbar = NSToolbar(identifier: "NekoxUnifiedToolbar")
        toolbar.showsBaselineSeparator = false
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.isMovableByWindowBackground = false
        window.isOpaque = true
        window.backgroundColor = registry.activePalette.bgHeader.nsColor
        window.contentMinSize = minSize
        window.contentViewController = splitViewController
        window.setContentSize(defaultSize)
        window.center()

        self.appState = state
        self.sidebarNav = nav
        self.sidebarChromeState = chromeState
        self.terminalController = controller
        self.themeRegistry = registry
        self.ccSessionManager = ccManager
        self.tabPool = pool
        self.stageViewController = stage
        self.sidebarWidth = initialWidth
        self.sidebarSplitItem = sidebarItem
        self.stageSplitItem = stageItem
        self.siligoClient = siligo
        self.focusRouter = FocusRouter(initialZone: .sidebar, targetWindow: window) { _ in }

        super.init(window: window)
        window.delegate = self
        showCorner()

        // Replace router with full weak-self action dispatcher now that `self` is initialized.
        let activeRouter = FocusRouter(
            initialZone: focusZone,
            targetWindow: window,
            shortcutRegistry: ShortcutRegistry(configMap: config.shortcuts)
        ) { [weak self] action in
            self?.handleFocusAction(action)
        }
        activeRouter.terminalKeyInterceptor = { [weak self] snapshot in
            self?.handleTerminalKeyIntercept(snapshot) ?? false
        }
        // Rebind focus router reference via a helper wrapper.
        wireRouter(activeRouter)

        splitViewController.onDividerDidMove = { [weak self] width in
            guard let self, !self.isProgrammaticResize, !self.isSidebarMoving, !self.isZenMode else { return }
            let clamped = Self.clampSidebarWidth(width)
            if abs(clamped - self.sidebarWidth) >= 1 {
                // The mouse is not heard of while it moves an edge, here and below.
                UserActivity.note()
                self.stageViewController.beginInteractiveStageReflow(debounceMs: 140)
                let crossedHostTagBreakpoint = (self.sidebarWidth >= 245) != (clamped >= 245)
                self.sidebarWidth = clamped
                self.sidebarWidthPersistTask?.cancel()
                self.sidebarWidthPersistTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled, let self else { return }
                    UserDefaults.standard.set(Double(self.sidebarWidth), forKey: Self.sidebarWidthDefaultsKey)
                }
                if crossedHostTagBreakpoint {
                    self.refreshSidebar()
                }
            }
        }

        stage.onCycleAppearance = { [weak self] in
            self?.cycleAppearanceMode()
        }
        stage.onOpenThemePicker = { [weak self] in
            self?.openThemePicker()
        }
        stage.onFocusSidebar = { [weak self] in
            self?.focusSidebar()
        }
        stage.onFocusTerminal = { [weak self] in
            self?.focusTerminal()
        }
        stage.onOpenSearch = { [weak self] in
            self?.openSearchPalette()
        }
        stage.onActiveTabChanged = { [weak self] _ in
            guard let self else { return }
            self.syncSidebarSelectionToActiveTab()
            // Only looked at from the sidebar. Read, it would leave the to-do list between two clicks.
            if self.focusZone != .sidebar { self.markActiveTabReadIfNeeded() }
        }
        stage.onTabInFront = { [weak self] in self?.followTabInThemePicker() }
        stage.onNewTab = { [weak self] in
            self?.openNewTab()
        }

        notices.canSee = { [weak self] in
            guard let self else { return false }
            return canSeeWindow() && !isCovered(stageViewController.toastArea)
        }
        notices.keysInView = { [weak self] in
            guard let self else { return [] }
            return itemKeysInView()
        }
        notices.isMuted = { [weak self] in self?.appState.notificationsMuted ?? true }
        notices.showInApp = { [weak stage] in stage?.queueNotificationToasts($0) }
        notices.takeQueued = { [weak stage] in stage?.takeUnseenToasts() ?? [] }
        notices.dropQueued = { [weak stage] in stage?.dropToasts(of: $0) }
        notificationManager.mayPresent = { [weak self] in self?.notices.mayPresent($0) ?? true }
        stage.canUserSeeToasts = { [weak self] in self?.notices.canSee() ?? false }
        stage.onToastsUnseen = { [weak self] in self?.notices.send($0) }
        observeSight()
        tabPool.onVisibility = { [weak self] in self?.tellShownPanes() }

        stage.paneImages = appState.paneImages
        stage.paneDocuments = appState.paneDocuments
        stage.onEnlargeImage = { [weak self] in self?.enlargeImage() }

        stage.onNotificationToastClicked = { [weak self] itemKey in
            guard !itemKey.isEmpty else { return }
            self?.activateItemFromNotification(key: itemKey)
        }

        notificationManager.onSelectItemKey = { [weak self] key in
            self?.activateItemFromNotification(key: key)
        }

        appState.onPreviewDebounced = { [weak self] item in
            guard let self else { return }
            self.stageViewController.previewTmuxItem(item)
            if self.syncAxonLayoutsIfNeeded() { self.stageViewController.refreshUI() }
            if self.focusZone == .sidebar {
                self.window?.makeFirstResponder(self.window?.contentView)
            }
            self.refreshAllChrome()
            if self.looksAtPanes, !self.isCovered(self.stageViewController.stageArea) { self.notices.opened([item.key]) }
        }

        pool.onFocusAxonPane = { [weak state] paneKey in
            try? await state?.axonClient?.focusPane(paneKey: paneKey)
        }
        pool.onUnsentInput = { [weak self] count in
            self?.showNote(title: L10n.s("没有送出去", "Not sent"), body: Self.unsentNote(count))
        }
        pool.onDoubtfulInput = { [weak self] count in
            self?.showNote(title: L10n.s("可能没有送到", "May not have arrived"), body: Self.doubtfulNote(count))
        }
        pool.onUnsentFiles = { [weak self] in
            self?.showNote(title: L10n.s("没有送出去", "Not sent"), body: L10n.s("刚才放进新面板的文件没有传过去", "The files for the new pane were not sent"))
        }

        pool.onOpenDocument = { [weak self] path, paneKey in self?.openDocument(path, inPane: paneKey) }
        stageViewController.onOpenDocuments = { [weak self] in self?.openSentDocuments() }

        stageViewController.itemInFocusedSplit = { [weak self] in self?.itemInFocusedSplit() }
        stageViewController.sleepShortcut = { [weak self] in ShortcutRegistry(configMap: self?.appState.config.shortcuts ?? [:]).binding(for: .toggleSleep) }
        stageViewController.onSleepOrWake = { [weak self] in self?.itemInFocusedSplit().map { self?.sleepOrWake($0) } }

        stageViewController.onItemOpened = { [weak self] key in self?.noteOpened(key) }

        appState.onAxonNoticeChanged = { [weak self] in self?.refreshAllChrome() }
        stageViewController.onOpenAxonSettings = { [weak self] in self?.openSettings(initialTab: .hosts) }
        appState.onSnapshotsUpdated = { [weak self] snapshots in
            guard let self else { return }
            // Not if the user has gone elsewhere since.
            let inView = self.window?.isKeyWindow == true ? self.tabPool.focusedItemKey : nil
            let endedNvim = self.nvimWindows.takeEnded(in: snapshots).first { $0.paneKey == inView }
            let (closedDeadTabs, axonLayoutChanged) = self.syncTabs(with: snapshots)
            self.syncSidebarRows()
            self.syncActiveOverlayData()
            self.settingsViewModel?.noteTmux(in: self.appState.tmuxSnapshots)
            let events = self.notificationManager.processSnapshots(
                snapshots,
                hiddenStore: self.appState.hiddenStore,
                isMuted: self.appState.notificationsMuted,
                // The user sees all of the window they work in, not only the pane with the focus.
                visibleKeys: self.itemKeysInView(),
                isAppActive: self.canSeeWindow(),
                hideChildUnread: !self.appState.showChildAgents
            )
            self.notices.notify(events)
            self.showSyncedTabs(closed: closedDeadTabs, moved: axonLayoutChanged)
            self.refreshAllChrome()
            if let endedNvim { self.goBack(from: endedNvim) }
            if let pendingKey = self.pendingNotificationItemKey,
               self.appState.projection.allItems.contains(where: { $0.key == pendingKey })
            {
                self.pendingNotificationItemKey = nil
                self.activateItemFromNotification(key: pendingKey)
            }
            if self.focusZone == .terminal {
                self.markActiveTabReadIfNeeded()
            }
            self.syncSiliGoIfNeeded()
        }

        // What the snapshots say can also be news when they are the same: a new pane has had its time to show up, a layout that was
        // changed here did not hold, or the user can see the terminal again.
        appState.onPolled = { [weak self] in
            guard let self else { return }
            let snapshots = self.appState.snapshots
            let inView = self.window?.isKeyWindow == true ? self.tabPool.focusedItemKey : nil
            let endedNvim = self.nvimWindows.takeEnded(in: snapshots).first { $0.paneKey == inView }
            if !self.tabPool.tabs.isEmpty {
                let (closed, moved) = self.syncTabs(with: snapshots)
                self.showSyncedTabs(closed: closed, moved: moved)
                if closed {
                    self.syncSidebarRows()
                    self.refreshAllChrome()
                }
            }
            if let endedNvim { self.goBack(from: endedNvim) }
            if self.focusZone == .terminal { self.markActiveTabReadIfNeeded() }
            self.syncSiliGoIfNeeded()
        }

        appState.onDispatchesUpdated = { [weak self] _ in
            guard let self else { return }
            self.syncSidebarRows()
            self.syncActiveOverlayData()
            self.refreshSidebar()
        }

        Task { [weak state] in
            await ccManager.setOnStructureEvent { [weak state] in
                Task { @MainActor [weak state] in
                    await state?.refreshTmux()
                }
            }
        }

        sidebarNav.onSelect = { [weak appState] in appState?.cursorKey = $0 }
        sidebarNav.sync(with: appState.projection)
        sidebarVC.installIfNeeded(sidebarView: makeSidebarView())
        observeEffectiveAppearance(on: window)
        applyThemeSelection(registry.selection, isPreview: false)
        refreshAllChrome()
    }

    private var activeFocusRouter: FocusRouter?
    private var tmuxPrefixArmed = false
    private var tmuxPrefixTimeoutTask: Task<Void, Never>?

    private func wireRouter(_ router: FocusRouter) {
        self.activeFocusRouter = router
    }

    private func clearTmuxPrefixState() {
        tmuxPrefixArmed = false
        tmuxPrefixTimeoutTask?.cancel()
        tmuxPrefixTimeoutTask = nil
    }

    private func handleTerminalKeyIntercept(_ snapshot: KeyEventSnapshot) -> Bool {
        guard let tab = tabPool.activeTab,
              tab.kind != .localNative,
              let slot = tabPool.activeSlot(for: tab) as? TmuxCCSlot,
              let keymap = slot.cachedKeymap,
              let chord = TmuxKeyChord.from(snapshot: snapshot)
        else {
            if tmuxPrefixArmed {
                clearTmuxPrefixState()
            }
            return false
        }

        if tmuxPrefixArmed {
            clearTmuxPrefixState()
            if let binding = keymap.prefixBindings[chord] {
                performTmuxBinding(binding, chord: chord, tab: tab, slot: slot)
                return true
            }
            if keymap.isPrefix(chord) {
                return false
            }
            return true
        }

        if keymap.isPrefix(chord) {
            tmuxPrefixArmed = true
            tmuxPrefixTimeoutTask?.cancel()
            tmuxPrefixTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.tmuxPrefixArmed = false
            }
            return true
        }

        if let binding = keymap.rootBindings[chord] {
            performTmuxBinding(binding, chord: chord, tab: tab, slot: slot)
            return true
        }

        return false
    }

    private func performTmuxBinding(_ binding: TmuxKeyBinding, chord: TmuxKeyChord, tab: ManagedTab, slot: TmuxCCSlot) {
        switch binding.action {
        case .sendPrefix:
            if let bytes = chord.terminalInputBytes() {
                slot.sendInput(bytes)
            }
            return

        case let .selectPane(direction):
            if let layout = tab.tmuxLayout, let tree = tab.tmuxSplitTree {
                if let targetPane = TmuxLayoutParser.neighborPane(
                    from: tree.focusedPaneID,
                    direction: direction,
                    in: layout
                ) {
                    tabPool.focusTmuxPane(paneID: targetPane, in: tab.id)
                    stageViewController.focusActiveTerminal()
                }
                return
            }
            if let conn = slot.activeCCConnection {
                let flag: String = switch direction {
                case .left: "-L"
                case .right: "-R"
                case .up: "-U"
                case .down: "-D"
                }
                Task { await conn.runControlCommand("select-pane \(flag)") }
            }

        case .lastPane:
            if let prev = tab.previousFocusedTmuxPaneID,
               let tree = tab.tmuxSplitTree,
               tree.root.contains(prev)
            {
                tabPool.focusTmuxPane(paneID: prev, in: tab.id)
                stageViewController.focusActiveTerminal()
                return
            }
            if let conn = slot.activeCCConnection {
                Task { await conn.runControlCommand("last-pane") }
            }

        case let .rawCommand(command):
            if Self.isTmuxSplitCommand(command) {
                tabPool.expectUserSplit(in: tab.id)
            }
            let activePaneID = tab.tmuxSplitTree?.focusedPaneID ?? slot.target.pane.paneID
            let targeted = TmuxKeymap.commandWithTarget(command, paneID: activePaneID)
            if let conn = slot.activeCCConnection {
                Task { await conn.runControlCommand(targeted) }
            }
        }
    }

    public nonisolated static func isTmuxSplitCommand(_ command: String) -> Bool {
        for segment in command.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(whereSeparator: \.isWhitespace)
            guard let first = tokens.first else { continue }
            let verb = first.lowercased()
            if verb == "split-window" || verb == "splitw" {
                return true
            }
        }
        return false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showMainWindow(startPolling: Bool = true) {
        showWindow(nil)
        setSidebarWidth(sidebarWidth, persist: false)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        focusSidebar()
        activeFocusRouter?.start()
        notificationManager.start()
        syncInstalledHookScriptsIfNeeded()
        desktopPresenceReporter.configure(
            enabled: appState.config.muteMobilePushWhenDesktopActive,
            idleThresholdSec: appState.config.desktopIdleThresholdSec,
            hostID: appState.resolveLocalAxonHostID() ?? "mac",
            axonClient: appState.axonClient
        )
        desktopPresenceReporter.start()
        if startPolling {
            appState.startPollingLoop()
        }
    }

    private func syncInstalledHookScriptsIfNeeded() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let hosts = appState.config.hosts.filter { !$0.local && !$0.ssh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let controlDir = appState.config.sshControlDir
        let updateScript = DiscoveryScripts.buildUpdateInstalledHookScript()
        Task.detached(priority: .utility) {
            _ = DiscoveryScripts.syncLocalHookScriptIfInstalled()
            let runner = ShellRunner()
            for host in hosts {
                _ = try? await runner.runScript(
                    host: host,
                    controlDir: controlDir,
                    script: updateScript,
                    timeout: 5.0
                )
            }
        }
    }

    // MARK: - Focus & Zen Mode

    public func focusSidebar() {
        clearOverlayState()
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
        guard tabPool.activeTab != nil else { return }
        clearOverlayState()
        focusZone = .terminal
        activeFocusRouter?.zone = .terminal
        stageViewController.focusZone = .terminal
        refreshSidebar()
        stageViewController.refreshTabBar()
        stageViewController.focusActiveTerminal()
        markActiveTabReadIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusZone == .terminal else { return }
            self.stageViewController.focusActiveTerminal()
        }
    }

    private func markActiveTabReadIfNeeded() {
        guard let tab = tabPool.activeTab else { return }
        let targetKey: String? = {
            if let focusedSlot = tab.focusedDockedSlot as? any TmuxSlotHandle {
                return focusedSlot.target.key
            }
            guard tab.kind != .localNative, tab.kind != .preview else { return nil }
            if let focusedPaneID = tab.tmuxSplitTree?.focusedPaneID,
               let hostID = tab.item?.pane.hostID
            {
                return "\(hostID):\(focusedPaneID)"
            }
            return tab.itemKey
        }()
        guard let key = targetKey, !inFlightMarkReadKeys.contains(key) else { return }
        // If not now, then with an update after the user is back.
        guard looksAtPanes, !isCovered(stageViewController.area(ofPane: key)) else { return }
        guard let item = appState.snapshots.lazy.flatMap(\.items).first(where: { $0.key == key }),
              item.unreadDone || item.state == .done
        else { return }
        inFlightMarkReadKeys.insert(key)
        Task { @MainActor [weak self] in
            defer { self?.inFlightMarkReadKeys.remove(key) }
            await self?.appState.markRead(key: key)
        }
    }

    public func toggleSidebarTerminalFocus() {
        if focusZone == .sidebar {
            if tabPool.activeTab != nil {
                focusTerminal()
            } else if let item = sidebarNav.selectedItem {
                handleSidebarCommand(.commitAndFocus(item))
            } else if let firstItem = appState.projection.visibleItems.first?.item {
                handleSidebarCommand(.commitAndFocus(firstItem))
            }
        } else {
            focusSidebar()
        }
    }

    /// Sidebar item of the pane that has the focus in the active tab.
    private var activeTabSelectionKey: String? { tabPool.focusedItemKey }

    /// Hide rules match by name, so something just created can be hidden by an old rule. Show it, and say so.
    private func revealCreatedItem(key: String) {
        let removed = appState.unhideCreatedItem(key: key)
        guard !removed.isEmpty else { return }
        showNote(
            title: L10n.s("已取消隐藏", "No longer hidden"),
            body: removed.map(\.value).joined(separator: ", ")
        )
    }

    /// The app can be active while this window is minimized, closed, covered or on another Space.
    private var canUserSeeMainWindow: Bool {
        Self.canUserSee(isAppActive: NSApp.isActive, isScreenOn: ScreenWatch.shared.isOn, window: WindowSight(window))
    }

    static func canUserSee(isAppActive: Bool, isScreenOn: Bool, window: WindowSight) -> Bool {
        isAppActive && isScreenOn && window.isSeen
    }

    /// Axon puts no agent to sleep that is on a screen.
    func tellShownPanes() {
        let isSeen = isWindowOnScreen()
        tabPool.tellShown { isSeen && !panesToSleep.contains($0) }
    }

    private func sightChanged() {
        notices.sightChanged()
        tellShownPanes()
    }

    /// All that can bring the window into the user's view, or out of it.
    private func observeSight() {
        func on(_ center: NotificationCenter, _ names: [Notification.Name], _ handler: @escaping @MainActor (MainWindowController) -> Void) {
            for name in names {
                let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { _ = self.map(handler) }
                }
                sightObservers.append((center, observer))
            }
        }
        on(.default, [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            // Those of the other windows too: they can cover the toasts.
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
        ]) { $0.sightChanged() }
        // The user can have changed the pictures in the Finder.
        on(.default, [NSApplication.didBecomeActiveNotification]) { if $0.appState.config.cornerCharacter { $0.showCorner() } }
        // There can be one for every frame, and a window that closes is still there.
        on(.default, [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification]) { $0.checkSightSoon() }
        on(NSWorkspace.shared.notificationCenter, [NSWorkspace.activeSpaceDidChangeNotification]) { $0.sightChanged() }
        on(NSWorkspace.shared.notificationCenter, [NSWorkspace.accessibilityDisplayOptionsDidChangeNotification]) { $0.stageViewController.updateCorner() }
        screenObserver = ScreenWatch.shared.observe { [weak self] in self?.notices.sightChanged() }
    }

    /// Reads the folder of the skin again. Until that is done the corner has what it had before, or the cat.
    func showCorner() {
        let id = appState.config.skin, folder = skins
        // That of an agent that sleeps is always there, and moves as the others do.
        CatWatch.shared.mayMove = appState.config.skinMotion
        showCorner(id == SkinFolder.none ? nil : skinReader.known(id, in: folder) ?? stageViewController.cornerLook?.skin ?? .cat)
        skinCheck?.cancel()
        skinCheck = Task { [weak self, skinReader] in
            let skin = await skinReader.read(id, in: folder)
            guard !Task.isCancelled, let self, !didShutdown else { return }
            showCorner(skin)
        }
    }

    private func showCorner(_ skin: Skin?) {
        let config = appState.config, skin = config.cornerCharacter ? skin : nil
        if skin != stageViewController.cornerLook?.skin { CornerPictures.shared.forget() }
        stageViewController.cornerLook = skin.map { .init(skin: $0, moves: config.skinMotion) }
    }

    /// Always after the last one of many changes.
    private func checkSightSoon() {
        guard sightCheck == nil, !didShutdown else { return }
        sightCheck = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil, let self else { return }
            sightCheck = nil
            sightChanged()
        }
    }

    /// Makes the quick terminal available in every app.
    func registerQuickTerminalHotKey() {
        let registry = ShortcutRegistry(configMap: appState.config.shortcuts)
        let shortcut = registry.binding(for: .quickTerminal)
        loadedQuickTerminal?.shortcuts = registry
        let hotKey = quickTerminalHotKey ?? GlobalHotKey { [weak self] in self?.quickTerminal.toggle() }
        quickTerminalHotKey = hotKey
        let isNew = hotKey.shortcut != shortcut
        if hotKey.isRegistered, !isNew { return }
        // Every change of the settings gets here, but one note is enough.
        guard !hotKey.register(shortcut), isNew else { return }
        showNote(
            title: L10n.s("\(shortcut.displayString) 已被其他应用占用", "\(shortcut.displayString) is taken by another app"),
            body: L10n.s("临时终端可以在设置里换一个快捷键", "Choose another shortcut for the quick terminal in the settings")
        )
    }

    /// Nil until the user has switched it on.
    private(set) var voice: VoiceCoordinator?
    /// It has just been switched on for the first time.
    var onVoice: (VoiceCoordinator) -> Void = { _ in }

    /// Voice and desktop control, at the start and after every change of the config. As long as one of them has never been on, there
    /// is nothing of it.
    func applySwitches() {
        if let voice { voice.settingsChanged() } else if appState.config.voice { startVoice() }
        if appState.config.desktopControl { loadDesktopCenter() }
        desktopCenter?.apply(appState.config)
    }

    /// Nil in tests that do not need it.
    private(set) var updates: Updates?

    func use(_ updates: Updates) {
        self.updates = updates
        settingsViewModel?.updates = updates
        sidebarChromeState.updates = updates
    }

    func watchForUpdates() {
        let updates = Updates(parts: updateParts(), app: NekoxUpdater())
        use(updates)
        updates.start { [weak self] in self?.appState.config.checksForUpdates == true }
    }

    func updateParts() -> Updates.Parts {
        let client = { [weak self] () throws -> AxonControlClient in
            guard let client = self?.appState.axonClient else { throw UpdateFailure(.network) }
            return client
        }
        return Updates.Parts(
            machines: { [weak self] in self?.appState.axonSnapshots.map { .init(host: $0.host, isOnline: $0.online) } ?? [] },
            versions: { [weak self] in
                guard let client = try? client() else { return [:] }
                var versions = await (try? client.peerVersions()) ?? [:]
                // An Axon without updates tells its version all the same.
                if let own = self?.appState.resolveLocalAxonHostID(), let health = try? await client.health() { versions[own] = health.version }
                return versions
            },
            install: { try await client().install(hostID: $0) },
            start: { try await client().startUpdate(hostID: $0) },
            newestAxon: { try await AxonReleases.newest() }
        )
    }

    func checkForUpdates() {
        openSettings(initialTab: .updates)
        Task { [updates] in await updates?.check() }
    }

    /// Runs `command` in a new window of `host`, and leaves a shell there: it asks for a password, and its last words count.
    private func openTerminal(on host: HostConfig, running command: String) {
        guard let client = appState.axonClient else { return }
        Task { [weak self] in
            do {
                let created = try await client.createSession(hostID: host.id, name: "axon", windowName: command, command: "\(command); exec \"${SHELL:-/bin/sh}\" -l")
                guard let self else { return }
                await self.appState.syncAxonProjectionFromClient()
                self.activateAndSelectItem(key: created.paneKey)
            } catch {
                self?.settingsViewModel?.errorMessage = AxonControlClient.extractServerErrorMessage(from: error)
            }
        }
    }

    private func startVoice() {
        use(VoiceCoordinator(
            appState: appState, theme: themeRegistry,
            select: { [weak self] in self?.activateAndSelectItem(key: $0) },
            onTaken: { [weak self] shortcut, action in
                self?.showNote(
                    title: action.map { L10n.s("\(shortcut.displayString) 已被「\($0.localizedTitle)」占用", "\(shortcut.displayString) is already used by “\($0.localizedTitle)”") }
                        ?? L10n.s("\(shortcut.displayString) 已被其他应用占用", "\(shortcut.displayString) is taken by another app"),
                    body: L10n.s("语音可以在设置里换一个快捷键", "Choose another shortcut for the voice in the settings")
                )
            }
        ))
    }

    func use(_ voice: VoiceCoordinator) {
        self.voice = voice
        voice.onShow = { [weak self] in self?.onSecret($0) }
        activeFocusRouter?.isVoiceAvailable = { [weak voice] in voice?.takesShortcut ?? false }
        appState.onAxonConnected = { [weak voice] in voice?.axonConnected() }
        settingsViewModel?.voice = voice
        onVoice(voice)
        voice.start()
    }

    /// Also for its page in the settings, which shows what the system allows.
    @discardableResult
    func loadDesktopCenter() -> DesktopCenter {
        if let desktopCenter { return desktopCenter }
        let center = DesktopCenter(
            theme: themeRegistry, protected: { [weak self] in self?.windowsForTheUserAlone ?? [] }, secret: { [weak self] in self?.windowsWithSecrets ?? [] },
            shortcuts: { [weak self] in self?.voice?.shortcuts ?? [] }
        )
        desktopCenter = center
        onSecret = { [weak center] in center?.secretAppeared(in: $0) }
        settingsViewModel?.desktop = center.control
        return center
    }

    /// Whoever can operate these decides what Nekox runs, so no agent may.
    var windowsForTheUserAlone: [NSWindow] {
        let runs = switch activeOverlay {
        case .agentLauncher, .templateStart, .templateForm, .sessionHistory: true
        default: false
        }
        return windowsWithSecrets + (runs ? [window].compactMap { $0 } : [])
    }

    /// The settings and `config.toml` have tokens and the code for a phone. The voice shows what it hears, and what the user is to
    /// confirm.
    var windowsWithSecrets: [NSWindow] {
        var windows = [settingsWindowController?.window, voice?.window]
        // The page needs a moment to show the next document.
        if isConfigSelected || configLeft.map({ .now - $0 < .seconds(1) }) == true { windows.append(loadedDocuments?.window) }
        return windows.compactMap { $0 }
    }

    private var isConfigSelected: Bool {
        guard case let .file(_, path)? = loadedDocuments?.model.selected?.location else { return false }
        return DesktopNekoxWindows.isConfig(path)
    }

    private func documentWasSelected() {
        let isConfig = isConfigSelected
        if isConfig, let window = loadedDocuments?.window { onSecret(window) }
        if !isConfig, wasConfigSelected { configLeft = .now }
        wasConfigSelected = isConfig
    }

    private static func unsentNote(_ count: Int) -> String {
        L10n.s("刚才在里面打的 \(count) 个字没有送出去", "\(count) characters that were typed there were not sent")
    }

    private static func doubtfulNote(_ count: Int) -> String {
        count > 0
            ? L10n.s("发送时连接断了。刚才打的 \(count) 个字不会再发，请看一下终端", "The connection broke. The last \(count) characters are not sent again. Please check the terminal")
            : L10n.s("发送时连接断了。刚才的按键不会再发，请看一下终端", "The connection broke. The last key is not sent again. Please check the terminal")
    }

    private func showNote(title: String, body: String) {
        stageViewController.showNotificationToast(
            NotificationEvent(itemKey: "", title: title, body: body, reason: .unreadDone, paneID: ""),
            durationMs: 3500
        )
    }

    /// The command of the user did not open it.
    func showOpenFailure(of name: String, reason: String, openHere: @escaping () -> Void) {
        stageViewController.showNotificationToast(
            NotificationEvent(itemKey: "", title: L10n.s("没有打开 \(name)", "\(name) did not open"), body: reason, reason: .waiting, paneID: ""),
            durationMs: 12000,
            action: (L10n.s("用内置窗口打开", "Open in Nekox"), openHere)
        )
    }

    private func scrollActivePane(up: Bool) {
        if case .overlay = focusZone { return }
        guard let tab = tabPool.activeTab else { return }
        tabPool.activeSlot(for: tab)?.scrollPage(up: up)
    }

    private func enterCopyMode() {
        if case .overlay = focusZone { return }
        guard let tab = tabPool.activeTab,
              let slot = tabPool.activeSlot(for: tab) as? AxonTerminalSlot,
              let client = appState.axonClient
        else {
            showNote(
                title: L10n.s("无法进入复制模式", "Copy mode is not available"),
                body: L10n.s("目前只支持 Axon 窗口", "It works in Axon panes only")
            )
            return
        }
        if focusZone != .terminal { focusTerminal() }
        guard !slot.isInCopyMode, !slot.isAwaitingPane else { return }
        let key = slot.target.key
        Task { @MainActor [weak self, weak slot] in
            do {
                let text = try await client.peekPane(paneKey: key, lines: 2000, ansi: true)
                // The user may have moved on while the text was loading.
                guard let self, let slot, slot.target.key == key, self.focusZone == .terminal,
                      let tab = self.tabPool.activeTab, self.tabPool.activeSlot(for: tab)?.id == slot.id
                else { return }
                let themeRegistry = self.themeRegistry
                slot.beginCopyMode(ansi: text) { [weak tab] in themeRegistry.palette(for: tab) }
            } catch {
                self?.showNote(
                    title: L10n.s("无法进入复制模式", "Copy mode is not available"),
                    body: AxonControlClient.extractServerErrorMessage(from: error)
                )
            }
        }
    }

    /// The cursor of the sidebar does not stay on a closed pane or go to its neighbor in the list, but where the focus went.
    private func syncSidebarRows() {
        let selected = sidebarNav.selectedItem?.key, projection = appState.projection
        sidebarNav.sync(with: projection)
        if let selected, !projection.allItems.contains(where: { $0.key == selected }), let heir = tabPool.heir(of: selected) { sidebarNav.selectItem(key: heir) }
    }

    /// Works in every terminal: its text is here already, whatever runs in it.
    public func pickText() {
        if case .pickText = activeOverlay { return dismissOverlay() }
        if case .overlay = focusZone { return }
        guard let tab = tabPool.activeTab, let slot = tabPool.activeSlot(for: tab), let model = PickModel(slot: slot) else { return }
        if focusZone != .terminal { focusTerminal() }
        model.onDone = { [weak self, weak model] in
            guard let model, self?.picker === model else { return }
            self?.dismissOverlay()
        }
        model.read()
        presentOverlay(.pickText(model))
    }

    /// From the menu, which also other windows have.
    func pickTextFromMenu(bringToFront: () -> Void) {
        if let loadedQuickTerminal, loadedQuickTerminal.isShown { return loadedQuickTerminal.togglePicker() }
        if window?.isKeyWindow != true { bringToFront() }
        pickText()
    }

    var picker: PickModel? {
        if case let .pickText(model) = activeOverlay { model } else { nil }
    }

    private func performInPicker(_ action: FocusAction) {
        guard case let .pickText(model) = activeOverlay, model.perform(action) else { return }
        dismissOverlay()
    }

    private func syncSidebarSelectionToActiveTab() {
        guard let key = activeTabSelectionKey else { return }
        if sidebarNav.selectItem(key: key) {
            refreshSidebar()
        }
    }

    public func performSplit(axis: SplitAxis) {
        guard tabPool.activeTab != nil else { return }
        if focusZone != .terminal {
            focusTerminal()
        }
        if let tab = tabPool.activeTab, tab.isDockedComposite {
            if tabPool.splitFocusedLocalInDockedComposite(axis: axis) != nil {
                stageViewController.refreshUI()
                stageViewController.focusActiveTerminal()
            }
            return
        }
        if let tab = tabPool.activeTab,
           tab.kind != .localNative,
           let slot = tabPool.activeSlot(for: tab) as? AxonTerminalSlot,
           let axonClient = appState.axonClient
        {
            let cwd = slot.workingDirectory
            guard let new = tabPool.beginAxonSplit(axis: axis) else { return }
            stageViewController.focusActiveTerminal()
            tabPool.runErrand(at: slot.target.pane.hostID) { [weak self] in
                guard let self else { return }
                // The user can split a pane that is new itself. That one was refused, and they know.
                guard !slot.isAwaitingPane else { return tabPool.finish(new, paneID: nil) }
                do {
                    let spawned = try await axonClient.splitPane(
                        paneKey: slot.target.key,
                        axis: axis == .horizontal ? .horizontal : .vertical,
                        cwd: cwd
                    )
                    tabPool.finish(new, paneID: spawned.paneKey.split(separator: ":", maxSplits: 1).last.map(String.init))
                } catch {
                    let unsent = new.slot.unsentInput
                    new.slot.onUnsentInput = nil
                    new.slot.onUnsentFiles = nil
                    tabPool.finish(new, paneID: nil)
                    showNote(
                        title: L10n.s("没能分屏", "Could not split the pane"),
                        body: AxonControlClient.extractServerErrorMessage(from: error) + (unsent > 0 ? "\n" + Self.unsentNote(unsent) : "")
                    )
                }
                await appState.syncAxonProjectionFromClient()
                _ = syncAxonLayoutsIfNeeded()
                syncSidebarSelectionToActiveTab()
            }
        } else if let tab = tabPool.activeTab,
                  tab.kind != .localNative,
                  let slot = tabPool.activeSlot(for: tab) as? TmuxCCSlot,
                  let conn = slot.activeCCConnection
        {
            let activePaneID = tab.tmuxSplitTree?.focusedPaneID ?? slot.target.pane.paneID
            let flag = axis == .horizontal ? "-h" : "-v"
            tabPool.expectUserSplit(in: tab.id)
            tabPool.runErrand(at: slot.target.pane.hostID) {
                await conn.runControlCommand("split-window -t \(activePaneID) \(flag) -c \"#{pane_current_path}\"")
            }
        } else {
            stageViewController.splitFocused(axis: axis)
        }
    }

    public func focusSplit(direction: SplitCardinalDirection) {
        if focusZone == .sidebar {
            if direction == .right {
                focusTerminal()
            }
            return
        }
        guard focusZone == .terminal, let tab = tabPool.activeTab else { return }

        if let dockedTree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            guard let target = dockedTree.neighborPane(in: direction) else { return }
            tab.zoomedDockedPaneID = nil
            tabPool.focusDockedPane(paneID: target, in: tab.id)
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
            syncSidebarSelectionToActiveTab()
            return
        }

        if tab.kind == .localNative {
            guard let tree = tab.splitTree, let target = tree.neighborPane(in: direction) else { return }
            tab.zoomedLocalPaneID = nil
            tabPool.focusLocalPane(paneID: target, in: tab.id)
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
            return
        }

        let isAxon = (tab.item?.isAxonBacked == true) || (tabPool.activeSlot(for: tab) is AxonTerminalSlot)
        if isAxon {
            guard let tree = tab.tmuxSplitTree, let target = tree.neighborPane(in: direction) else { return }
            tab.zoomedRemotePaneID = nil
            tabPool.focusTmuxPane(paneID: target, in: tab.id)
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
            syncSidebarSelectionToActiveTab()
            return
        }

        let tmuxDirection: TmuxPaneDirection = switch direction {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        }
        if let layout = tab.tmuxLayout, let tree = tab.tmuxSplitTree, tree.paneCount > 1 {
            guard let target = TmuxLayoutParser.neighborPane(from: tree.focusedPaneID, direction: tmuxDirection, in: layout) else {
                return
            }
            tab.zoomedRemotePaneID = nil
            tabPool.focusTmuxPane(paneID: target, in: tab.id)
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
            syncSidebarSelectionToActiveTab()
            return
        }
        if let slot = tabPool.activeSlot(for: tab) as? TmuxCCSlot, let conn = slot.activeCCConnection {
            let flag: String = switch tmuxDirection {
            case .left: "-L"
            case .right: "-R"
            case .up: "-U"
            case .down: "-D"
            }
            Task { await conn.runControlCommand("select-pane \(flag)") }
        }
    }

    public func closeActiveSplitPane() {
        clearOverlayState()
        guard let tab = tabPool.activeTab else { return }
        if tab.isDockedComposite {
            undockActiveSplitPane()
            return
        }
        tab.zoomedLocalPaneID = nil
        tab.zoomedRemotePaneID = nil

        if tab.kind == .localNative {
            stageViewController.closeFocusedPaneOrTab()
            if tabPool.activeTab == nil && focusZone == .terminal {
                focusSidebar()
            }
            refreshAllChrome()
            return
        }

        // Also of a window that tmux shows only one pane of.
        if let tree = tab.split.wholeTree, tree.paneCount > 1 {
            let paneID = tree.focusedPaneID
            if let slot = tabPool.activeSlot(for: tab) as? AxonTerminalSlot,
               let axonClient = appState.axonClient
            {
                tabPool.takeOut(paneID, of: tab, within: .seconds(60))
                refreshAllChrome()
                tabPool.runErrand(at: slot.target.pane.hostID) { [weak self] in
                    if !slot.isAwaitingPane {
                        let isClosed: Bool
                        do {
                            try await axonClient.closeSplitPane(paneKey: slot.target.key)
                            isClosed = true
                        } catch {
                            isClosed = false
                            self?.showNote(
                                title: L10n.s("没能关闭分屏", "Could not close the pane"),
                                body: AxonControlClient.extractServerErrorMessage(from: error)
                            )
                        }
                        self?.tabPool.finishTakingOut(slot.target.pane.paneID, of: tab, isClosed: isClosed)
                    }
                    Task { await self?.appState.refreshNow() }
                }
                return
            }
            if let slot = tabPool.activeSlot(for: tab) as? TmuxCCSlot,
               let conn = slot.activeCCConnection
            {
                guard DiscoveryScripts.isValidPaneID(paneID) else { return }
                tabPool.takeOut(paneID, of: tab, within: .seconds(60))
                refreshAllChrome()
                tabPool.runErrand(at: slot.target.pane.hostID) { [weak self] in
                    guard let self, await !tabPool.close(paneID, of: tab, at: conn) else { return }
                    showNote(title: L10n.s("没能关闭分屏", "Could not close the pane"), body: L10n.s("tmux 没有关掉它", "tmux did not close it"))
                }
                return
            }
        }

        // Single remote pane: safely close the local Tab viewer without killing the remote agent/session.
        stageViewController.closeFocusedPaneOrTab()
        if tabPool.activeTab == nil && focusZone == .terminal {
            focusSidebar()
        } else {
            syncSidebarSelectionToActiveTab()
            refreshAllChrome()
        }
    }

    public func undockActiveSplitPane() {
        clearOverlayState()
        guard let tab = tabPool.activeTab, let tree = tab.dockedSplitTree else { return }
        tabPool.undockPane(paneID: tree.focusedPaneID, in: tab.id)
        stageViewController.refreshUI()
        if tabPool.activeTab == nil && focusZone == .terminal {
            focusSidebar()
        } else {
            syncSidebarSelectionToActiveTab()
            focusTerminal()
        }
        refreshAllChrome()
    }

    /// Takes the focused pane out of its split: a docked pane is undocked, a local pane gets its own tab,
    /// and an Axon or tmux pane moves to the window the user picks.
    public func moveActivePaneOut() {
        guard let tab = tabPool.activeTab else { return }
        if tab.isDockedComposite {
            undockActiveSplitPane()
            return
        }
        guard tab.paneCount > 1 else {
            showMovePaneToast(L10n.s("当前标签页没有分屏", "This tab has no splits"))
            return
        }
        if tab.kind == .localNative {
            clearOverlayState()
            tabPool.moveFocusedLocalPaneToNewTab()
            stageViewController.refreshUI()
            focusTerminal()
            refreshAllChrome()
            return
        }
        guard let slot = tab.focusedTmuxSlot else { return }
        presentOverlay(.movePane(MovePaneModel(
            source: slot.target,
            destinations: movePaneDestinations(for: slot.target)
        )))
    }

    func movePaneDestinations(for source: AgentItem) -> [MovePaneDestination] {
        let items = appState.snapshots.flatMap(\.items).filter { !appState.hiddenStore.isItemHidden($0).0 }
        return MovePaneDestination.list(for: source, among: items) { appState.resolvedDisplayName(for: $0) }
    }

    func confirmMovePane(_ destination: MovePaneDestination, source: AgentItem) {
        clearOverlayState()
        focusTerminal()
        refreshAllChrome()
        let target = destination.item
        if source.isAxonBacked {
            guard let axonClient = appState.axonClient else { return }
            Task { @MainActor [weak self] in
                do {
                    try await axonClient.movePane(paneKey: source.key, toWindowID: target?.pane.windowID)
                } catch {
                    self?.showMovePaneError(error)
                    return
                }
                guard let self else { return }
                await self.appState.syncAxonProjectionFromClient()
                _ = self.syncAxonLayoutsIfNeeded()
                self.openMovedPane(source)
            }
            return
        }

        let paneID = source.pane.paneID
        guard let tab = tabPool.activeTab,
              let slot = tab.focusedTmuxSlot as? TmuxCCSlot,
              let conn = slot.activeCCConnection,
              let command = TmuxKeymap.movePaneCommand(paneID: paneID, besidePaneID: target?.pane.paneID)
        else {
            showMovePaneToast(L10n.s("tmux 控制连接不可用", "The tmux control connection is not available"))
            return
        }
        let destinationTab = target.flatMap { target in
            tabPool.tabs.first {
                $0.kind != .localNative && !$0.isDockedComposite && $0.item?.pane.hostID == source.pane.hostID
                    && ($0.itemKey == target.key || $0.tmuxSplitTree?.root.contains(target.pane.paneID) == true)
            }
        }
        if let destinationTab {
            tabPool.expectUserSplit(in: destinationTab.id)
        }
        Task { @MainActor [weak self] in
            do {
                _ = try await conn.sendCommand(command)
            } catch {
                self?.showMovePaneError(error)
                return
            }
            // tmux reports the new layouts on its own; opening the pane earlier would find it in the old tab.
            for _ in 0 ..< 40 {
                let left = tab.tmuxSplitTree?.root.contains(paneID) != true && tab.itemKey != source.key
                let arrived = destinationTab.map { $0.tmuxSplitTree?.root.contains(paneID) == true } ?? true
                if left, arrived { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self else { return }
            await self.appState.refreshNow()
            self.openMovedPane(source)
        }
    }

    private func openMovedPane(_ source: AgentItem) {
        guard var item = appState.snapshots.lazy.flatMap(\.items).first(where: { $0.key == source.key }) else { return }
        item.displayName = appState.resolvedDisplayName(for: item)
        let tab = stageViewController.commitTmuxItem(item, activate: true, focusTerminal: false)
        if item.isAxonBacked {
            _ = syncAxonLayoutsIfNeeded()
        }
        tabPool.focusTmuxPane(paneID: item.pane.paneID, in: tab.id)
        stageViewController.refreshUI()
        syncSidebarSelectionToActiveTab()
        focusTerminal()
        refreshAllChrome()
    }

    private func showMovePaneError(_ error: Error) {
        if case AxonTransportError.httpStatus(404, "") = error {
            showMovePaneToast(L10n.s("该主机的 Axon 版本过旧，请先升级", "Axon on this host is too old; upgrade it first"))
        } else {
            showMovePaneToast(AxonControlClient.extractServerErrorMessage(from: error))
        }
    }

    private func showMovePaneToast(_ message: String) {
        stageViewController.showNotificationToast(
            NotificationEvent(
                itemKey: "",
                title: L10n.s("移出分屏 Pane", "Move Pane Out of Split"),
                body: message,
                reason: .waiting,
                paneID: ""
            ),
            durationMs: 2400
        )
    }

    // MARK: Documents

    /// The Axon pane with the focus, or the one selected in the sidebar if no tab is open.
    private var documentPane: AgentItem? {
        let key = tabPool.activeTab == nil ? sidebarNav.selectedItem?.key : tabPool.focusedItemKey
        return key.flatMap(axonItem)
    }

    private func axonItem(_ key: String) -> AgentItem? {
        appState.projection.allItems.first { $0.key == key && $0.isAxonBacked }
    }

    public func openDocumentPicker() {
        if case .documents = activeOverlay { return }
        guard let item = documentPane else {
            showNote(title: L10n.s("打开文档", "Open Document"), body: L10n.s("只支持 Axon 窗口", "Only for Axon panes"))
            return
        }
        openDocumentPicker(for: item, query: "")
    }

    private func openDocumentPicker(for item: AgentItem, query: String) {
        let model = DocumentPickerModel(
            paneKey: item.key,
            hostID: item.pane.hostID,
            directory: item.pane.cwd,
            sent: appState.paneDocuments.documents(in: item.key),
            query: query
        )
        appState.paneDocuments.markSeen(item.key)
        presentOverlay(.documents(model))
        Task { await model.load(from: documentOpener.source()) }
    }

    private func open(_ entry: DocumentPickerModel.Entry, here: Bool = false) {
        dismissOverlay()
        documentOpener.open(.init(location: entry.location, fallback: entry.fallback), here: here)
    }

    /// One opens at once. Among several, the user chooses.
    private func openSentDocuments() {
        guard let item = documentPane else { return }
        let sent = appState.paneDocuments.documents(in: item.key)
        guard sent.count == 1 else { return openDocumentPicker(for: item, query: "") }
        appState.paneDocuments.markSeen(item.key)
        documentOpener.open(.init(location: sent[0].location, fallback: sent[0].source == nil ? nil : sent[0].copy))
    }

    /// Opens a path from the terminal. If there is no such file, the picker shows what comes close.
    private func openDocument(_ path: String, inPane key: String) {
        guard let item = axonItem(key), let source = documentOpener.source() else { return }
        Task {
            for candidate in DocumentPath.candidates(for: path, in: item.pane.cwd) {
                do {
                    let document = try await source.load(.file(hostID: item.pane.hostID, path: candidate), nil)
                    documentOpener.open(.init(location: document.location, loaded: document))
                    return
                } catch DocumentError.notFound {
                    continue
                } catch DocumentError.tooLarge where documentOpener.usesCommand && candidate.hasPrefix("/") {
                    // Only for the window of Nekox.
                    documentOpener.open(.init(location: .file(hostID: item.pane.hostID, path: candidate)))
                    return
                } catch {
                    showNote(title: (path as NSString).lastPathComponent, body: (error as? DocumentError)?.message ?? error.localizedDescription)
                    return
                }
            }
            guard activeOverlay == nil else { return }
            openDocumentPicker(for: item, query: (path as NSString).lastPathComponent)
        }
    }

    var hasUnsavedDocuments: Bool { loadedDocuments?.hasUnsavedChanges == true }
    func settleDocuments() async -> Bool { await loadedDocuments?.settleAll() ?? true }

    private func openInNvim(_ location: DocumentLocation) async throws {
        guard case let .file(hostID, _) = location, let client = appState.axonClient else { throw DocumentError.offline }
        let before = tabPool.activeTab?.id
        let nearby = [documentPane].compactMap(\.self) + appState.projection.allItems.filter(\.isAxonBacked)
        let sessionID = nearby.first { $0.pane.hostID == hostID && !$0.pane.sessionID.isEmpty }?.pane.sessionID
        let started = try await client.openInNvim(location, sessionID: sessionID)
        await appState.syncAxonProjectionFromClient()
        nvimWindows.add(started.paneKey, on: hostID, before: before)
        bringToFront()
        showCreatedItem(key: started.paneKey)
        focusTerminal()
    }

    /// The user closed Neovim, and is back at the document and at the pane from before.
    private func goBack(from nvim: NvimWindows.Ended) {
        if let before = nvim.before, tabPool.tabs.contains(where: { $0.id == before }) {
            stageViewController.activateTab(id: before, focusTerminal: false)
            syncSidebarSelectionToActiveTab()
            focusTerminal()
        }
        guard let window = loadedDocuments?.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Whether this is the document window. Then its tab was closed.
    func closeDocumentTab(in window: NSWindow) -> Bool {
        guard let documents = loadedDocuments, documents.window === window else { return false }
        documents.closeSelectedTab()
        return true
    }

    public func openPullPaneOverlay() {
        if tabPool.activeTab == nil {
            guard let selected = sidebarNav.selectedItem, !selected.isWorker else { return }
            stageViewController.commitTmuxItem(selected, activate: true, focusTerminal: false)
        }
        guard let activeTab = tabPool.activeTab else { return }
        let excluded = tabPool.dockedItemKeys(in: activeTab)
        let model = PullPaneModel(items: makePullPaneCandidates(excluding: excluded))
        presentOverlay(.pullPane(model))
    }

    private func confirmPullPane(_ item: AgentItem, position: DockSplitPosition) {
        guard let activeTab = tabPool.activeTab else {
            dismissOverlay()
            return
        }
        let targetTabID = activeTab.id
        clearOverlayState()
        tabPool.dockPane(item: item, position: position, in: targetTabID)
        stageViewController.refreshUI()
        syncSidebarSelectionToActiveTab()
        focusTerminal()
        refreshAllChrome()
    }

    public func toggleActiveSplitZoom() {
        guard focusZone == .terminal, let tab = tabPool.activeTab else { return }
        if let tree = tab.dockedSplitTree, tree.paneCount > 1 {
            tab.zoomedDockedPaneID = (tab.zoomedDockedPaneID == nil) ? tree.focusedPaneID : nil
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
            return
        }
        if tab.kind == .localNative {
            guard let tree = tab.splitTree, tree.paneCount > 1 else { return }
            tab.zoomedLocalPaneID = (tab.zoomedLocalPaneID == nil) ? tree.focusedPaneID : nil
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
            return
        }
        if let slot = tabPool.activeSlot(for: tab) as? TmuxCCSlot,
           let conn = slot.activeCCConnection
        {
            let activePaneID = tab.tmuxSplitTree?.focusedPaneID ?? slot.target.pane.paneID
            guard DiscoveryScripts.isValidPaneID(activePaneID) else { return }
            Task {
                await conn.runControlCommand("resize-pane -t \(activePaneID) -Z")
            }
            return
        }
        if let tree = tab.tmuxSplitTree, tree.paneCount > 1 {
            tab.zoomedRemotePaneID = (tab.zoomedRemotePaneID == nil) ? tree.focusedPaneID : nil
            tabPool.syncVisibility()
            stageViewController.refreshUI()
            stageViewController.focusActiveTerminal()
        }
    }

    func enlargeImage() {
        guard activeOverlay == nil, !appState.paneImages.images.isEmpty else { return }
        appState.paneImages.isViewing = true
        presentOverlay(.imageViewer(appState.paneImages))
        // Otherwise Command+V would still paste into the terminal below.
        window?.makeFirstResponder(nil)
    }

    private func copyViewedImage() {
        Task { [weak self] in
            guard let self else { return }
            let name = self.appState.paneImages.selected?.name ?? ""
            let copied = await self.appState.paneImages.copySelected()
            self.showNote(
                title: copied ? L10n.s("已复制图片", "Picture copied") : L10n.s("复制失败", "Copy failed"),
                body: name
            )
        }
    }

    private func saveViewedImage() {
        let model = appState.paneImages
        guard let window, window.attachedSheet == nil, let image = model.selected else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = image.fileName
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                do {
                    try await model.data(of: image).write(to: url, options: .atomic)
                    self?.showNote(title: L10n.s("已保存图片", "Picture saved"), body: url.lastPathComponent)
                } catch {
                    self?.showNote(title: L10n.s("保存失败", "Save failed"), body: error.localizedDescription)
                }
            }
        }
    }

    /// The panes that the user looks at. One that another window of Nekox covers is not among them, if only a corner of it: better one
    /// notice too many than none.
    func itemKeysInView() -> Set<String> {
        guard focusZone == .terminal, looksAtPanes else { return [] }
        let covered = coveredAreas()
        return tabPool.visibleItemKeys.filter { key in
            covered.isEmpty || !isCovered(stageViewController.area(ofPane: key), by: covered)
        }
    }

    /// With the quick terminal open, the user looks at that one, on whichever screen it is.
    private var looksAtPanes: Bool { canSeeWindow() && loadedQuickTerminal?.isInFront != true }

    private func isCovered(_ area: NSRect?, by covered: [NSRect]? = nil) -> Bool {
        guard let area else { return false }
        return (covered ?? coveredAreas()).contains { $0.intersects(area) }
    }

    public enum CloseTabOrPaneBehavior: Equatable, Sendable {
        case undockCompositeFocusedPane
        case closeRemoteViewerTab(UUID)
        case closeLocalPaneOrTab
    }

    public static func closeFocusedBehavior(for tab: ManagedTab) -> CloseTabOrPaneBehavior {
        if tab.isDockedComposite {
            return .undockCompositeFocusedPane
        }
        if tab.kind != .localNative {
            return .closeRemoteViewerTab(tab.id)
        }
        return .closeLocalPaneOrTab
    }

    public func closeFocusedPaneOrTab() {
        if activeOverlay != nil {
            dismissOverlay()
            return
        }
        guard let tab = tabPool.activeTab else { return }
        switch Self.closeFocusedBehavior(for: tab) {
        case .undockCompositeFocusedPane:
            // Mixed composite tab: remove only the focused pane; never kill any remote pane.
            undockActiveSplitPane()
            return
        case let .closeRemoteViewerTab(tabID):
            // Remote tabs (single or multi-split, Axon or tmux): close local viewer only; keep remote panes/processes alive.
            stageViewController.closeTab(id: tabID)
        case .closeLocalPaneOrTab:
            stageViewController.closeFocusedPaneOrTab()
        }
        if tabPool.activeTab == nil && focusZone == .terminal {
            focusSidebar()
        }
        refreshAllChrome()
    }

    public func toggleZenMode() {
        clearOverlayState()
        setZenMode(!isZenMode)
    }

    public func setZenMode(_ collapsed: Bool) {
        guard isZenMode != collapsed else { return }
        isZenMode = collapsed
        isProgrammaticResize = true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            sidebarSplitItem.isCollapsed = collapsed
            if !collapsed {
                splitViewController.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
            }
            DispatchQueue.main.async { [weak self] in
                self?.isProgrammaticResize = false
            }
        } else {
            stageViewController.beginStageReflowTransition()
            sidebarMove += 1
            isSidebarMoving = true
            let move = sidebarMove
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                sidebarSplitItem.animator().isCollapsed = collapsed
                if !collapsed {
                    splitViewController.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
                }
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in self?.endSidebarMove(move) }
            })
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                self?.endSidebarMove(move)
            }
        }
        stageViewController.isZenMode = collapsed
        if collapsed {
            focusTerminal()
        } else {
            refreshAllChrome()
        }
    }

    private func endSidebarMove(_ move: Int) {
        guard isSidebarMoving, move == sidebarMove else { return }
        if sidebarSplitItem.isCollapsed != isZenMode { sidebarSplitItem.isCollapsed = isZenMode }
        if !isZenMode {
            splitViewController.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
        }
        isSidebarMoving = false
        isProgrammaticResize = false
        stageViewController.endStageReflowTransition()
    }

    public func adjustSidebarWidth(by delta: CGFloat) {
        setSidebarWidth(sidebarWidth + delta, persist: true)
    }

    public func resetSidebarWidth() {
        setSidebarWidth(Self.defaultSidebarWidth, persist: true)
    }

    public func setSidebarWidth(_ width: CGFloat, persist: Bool) {
        let clamped = Self.clampSidebarWidth(width)
        let widthChanged = abs(clamped - sidebarWidth) >= 0.5
        let crossedHostTagBreakpoint = (sidebarWidth >= 245) != (clamped >= 245)
        sidebarWidth = clamped
        if persist {
            sidebarWidthPersistTask?.cancel()
            sidebarWidthPersistTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                UserDefaults.standard.set(Double(self.sidebarWidth), forKey: Self.sidebarWidthDefaultsKey)
            }
        }
        guard !isZenMode else { return }
        if persist && widthChanged {
            stageViewController.beginInteractiveStageReflow(debounceMs: 140)
        }
        isProgrammaticResize = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        splitViewController.splitView.setPosition(clamped, ofDividerAt: 0)
        CATransaction.commit()
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticResize = false
        }
        if crossedHostTagBreakpoint {
            refreshSidebar()
        }
    }

    // MARK: - Theme

    public func applyAppearanceMode(_ mode: ThemeAppearanceMode) {
        themeRegistry.setMode(mode, applyingTo: terminalController)
        syncWindowAndChromeTheme()
    }

    public func applyThemeSelection(_ selection: ThemeSelection, isPreview: Bool) {
        themeRegistry.setSelection(selection, isPreview: isPreview, applyingTo: terminalController)
        syncWindowAndChromeTheme()
    }

    /// The theme of the tab in front, or its preview, has changed. Nothing around it has.
    private func applyTabTheme() {
        themeRegistry.apply(to: terminalController)
        stageViewController.applyTheme()
        renderActiveOverlay()
    }

    private func syncWindowAndChromeTheme() {
        window?.appearance = themeRegistry.preferredNSAppearance
        window?.backgroundColor = themeRegistry.activePalette.bgHeader.nsColor
        themeRegistry.apply(to: terminalController)
        stageViewController.applyTheme()
        loadedQuickTerminal?.applyTheme()
        loadedDocuments?.applyTheme()
        renderActiveOverlay()
        refreshSidebar()
        settingsViewModel?.sync(config: appState.config, activeSelection: themeRegistry.selection)
        settingsWindowController?.window?.appearance = themeRegistry.preferredNSAppearance
        onAppearanceModeDidChange?(themeRegistry.mode)
        onPaletteDidChange?(themeRegistry.activePalette)
    }

    public func cycleAppearanceMode() {
        let modes = ThemeAppearanceMode.allCases
        guard let idx = modes.firstIndex(of: themeRegistry.mode) else {
            applyAppearanceMode(.auto)
            return
        }
        applyAppearanceMode(modes[(idx + 1) % modes.count])
    }

    // MARK: - SiliGo Hub Sync (silent no-op when siligod_url is empty)

    private func syncSiliGoIfNeeded() {
        guard siligoClient.isConfigured, siligoSyncTask == nil else { return }
        if let last = lastSiliGoSyncAt, Date().timeIntervalSince(last) < 5.0 {
            return
        }
        lastSiliGoSyncAt = Date()
        let client = siligoClient
        let hosts = appState.config.hosts
        let items = appState.snapshots.flatMap(\.items)

        siligoSyncTask = Task { @MainActor [weak self] in
            defer { self?.siligoSyncTask = nil }
            guard let bootstrap = try? await client.fetchBootstrap() else { return }
            guard let self else { return }
            let matches = SiliGoClient.resolveMatches(hosts: hosts, items: items, bootstrap: bootstrap)
            guard matches != self.appState.siligoMatches else { return }
            self.appState.updateSiliGoMatches(matches)
            self.sidebarNav.sync(with: self.appState.projection)
            self.syncActiveOverlayData()
            self.refreshAllChrome()
        }
    }

    // MARK: - Lifecycle

    public func windowWillStartLiveResize(_: Notification) {
        stageViewController.beginStageReflowTransition()
    }

    public func windowDidEndLiveResize(_: Notification) {
        UserActivity.note()
        stageViewController.endStageReflowTransition()
    }

    public func windowWillEnterFullScreen(_: Notification) {
        stageViewController.beginStageReflowTransition()
    }

    public func windowDidEnterFullScreen(_: Notification) {
        UserActivity.note()
        stageViewController.endStageReflowTransition()
    }

    public func windowWillExitFullScreen(_: Notification) {
        stageViewController.beginStageReflowTransition()
    }

    public func windowDidExitFullScreen(_: Notification) {
        UserActivity.note()
        stageViewController.endStageReflowTransition()
    }

    public func windowShouldZoom(_: NSWindow, toFrame _: NSRect) -> Bool {
        UserActivity.note()
        stageViewController.beginInteractiveStageReflow(debounceMs: 220)
        return true
    }

    /// The app ends with this window, and the documents with it.
    public func windowShouldClose(_: NSWindow) -> Bool {
        guard !didShutdown, hasUnsavedDocuments else { return true }
        Task { if await settleDocuments(), !hasUnsavedDocuments { window?.close() } }
        return false
    }

    public func windowWillClose(_: Notification) {
        shutdown()
    }

    public func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true

        updates?.stop()
        activeFocusRouter?.stop()
        focusRouter.stop()
        killPreviewTask?.cancel()
        killPreviewTask = nil
        if case let .workerSteps(model) = activeOverlay { model.stop() }
        if case let .pickText(model) = activeOverlay { model.stop() }
        siligoSyncTask?.cancel()
        siligoSyncTask = nil
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        for (center, observer) in sightObservers { center.removeObserver(observer) }
        sightObservers = []
        sightCheck?.cancel()
        screenObserver.map(ScreenWatch.shared.stop)
        settingsWindowController?.close()
        settingsWindowController = nil
        settingsViewModel = nil

        appState.stopPollingLoop()
        appState.cancelPendingPreview()
        desktopPresenceReporter.stopAndRevoke()
        quickTerminalHotKey?.unregister()
        voice?.shutdown()
        desktopCenter?.shutdown()
        loadedQuickTerminal?.shutdown()
        loadedDocuments?.close()
        loadedDocuments?.drafts.finish()
        loadedDocuments?.finishNotes()
        quickTerminalHotKey = nil
        stageViewController.terminateAll()
        let ccManager = ccSessionManager
        Task.detached(priority: .utility) {
            await ccManager.shutdown()
        }
        try? appState.hiddenStore.saveIfDirty()
    }

    // MARK: - Overlays

    public func openSearchPalette() {
        if case let .search(model) = activeOverlay {
            model.focusTrigger &+= 1
            return
        }
        let model = SearchPaletteModel(
            items: makeSearchCandidates(),
            includeHidden: appState.peekHidden,
            showBareShells: appState.showBareShells
        )
        presentOverlay(.search(model))
    }

    public func openGlobalSearch() {
        if case let .globalSearch(model) = activeOverlay {
            model.focusTrigger &+= 1
            return
        }
        let axonClient = appState.axonClient
        let model = GlobalSearchModel(
            availableHosts: makeGlobalSearchHostOptions(),
            isAxonAvailable: axonClient != nil,
            previewLoader: axonClient.map { client in
                // Each request to the local daemon holds a thread, so none waits long for a host that doesn't answer.
                SearchPreviewLoader(
                    screen: { try await client.peekPane(paneKey: $0, lines: 2000, timeoutSeconds: 10) },
                    chat: { try await client.conversation(sessionID: $0, timeoutSeconds: 10) }
                )
            },
            searchExecutor: axonClient.map { client in
                { @Sendable query in
                    try await client.search(query)
                }
            }
        )
        presentOverlay(.globalSearch(model))
    }

    public func openSessionHistory() {
        if case let .sessionHistory(model) = activeOverlay {
            model.focusTrigger &+= 1
            return
        }
        let axonClient = appState.axonClient
        let model = SessionHistoryModel(
            availableHosts: makeGlobalSearchHostOptions(),
            livePaneKeys: makeLivePaneKeys(),
            isAxonAvailable: axonClient != nil,
            historyLoader: axonClient.map { client in
                { @Sendable query in
                    try await client.historySessions(query)
                }
            }
        )
        presentOverlay(.sessionHistory(model))
        model.loadInitial()
    }

    private func makeLivePaneKeys() -> Set<String> {
        var keys = Set<String>()
        for snap in appState.snapshots {
            for item in snap.items {
                keys.insert(item.key)
            }
        }
        return keys
    }

    private func makeGlobalSearchHostOptions() -> [GlobalSearchHostOption] {
        if !appState.axonSnapshots.isEmpty {
            return appState.axonSnapshots.map { snap in
                GlobalSearchHostOption(
                    id: snap.host.id,
                    label: snap.host.label.isEmpty ? snap.host.id : snap.host.label,
                    online: snap.online
                )
            }
        }
        return appState.config.hosts.map { host in
            GlobalSearchHostOption(
                id: host.id,
                label: host.label.isEmpty ? host.id : host.label,
                online: false
            )
        }
    }

    public func toggleAttentionQueue() {
        if case .attentionQueue = activeOverlay {
            dismissOverlay()
            return
        }
        let model = AttentionQueueModel(items: makeAttentionCandidates())
        presentOverlay(.attentionQueue(model))
    }

    public func openAgentLauncher(
        host: HostConfig? = nil,
        sessionName: String? = nil,
        cwd: String? = nil,
        isAxon: Bool? = nil
    ) {
        let resolvedHost: HostConfig?
        let resolvedSession: String
        let resolvedCwd: String
        let resolvedIsAxon: Bool
        var hasPlace = true

        if let host {
            resolvedHost = host
            resolvedSession = sessionName ?? "agents"
            resolvedCwd = cwd ?? "~"
            resolvedIsAxon = isAxon ?? appState.canCreateAxonSession(on: host)
        } else if let row = sidebarNav.selectedRow {
            switch row {
            case let .host(h):
                resolvedHost = h.host
                if let firstSession = h.sessions.first {
                    resolvedSession = firstSession.name
                    resolvedIsAxon = isAxon ?? firstSession.isAxon
                } else {
                    resolvedSession = "agents"
                    resolvedIsAxon = isAxon ?? appState.canCreateAxonSession(on: h.host)
                }
                resolvedCwd = "~"
                hasPlace = false
            case let .session(s):
                resolvedHost = appState.resolveHostConfig(hostID: s.hostID)
                resolvedSession = s.name
                resolvedCwd = "~"
                resolvedIsAxon = isAxon ?? s.isAxon
            case let .pinnedItem(p),
                 let .activeItem(p),
                 let .treeItem(p, _, _),
                 let .statusItem(p):
                resolvedHost = resolveHostConfig(for: p.item)
                resolvedSession = p.item.pane.session
                resolvedCwd = p.item.pane.cwd.isEmpty ? "~" : p.item.pane.cwd
                resolvedIsAxon = isAxon ?? p.item.isAxonBacked
            }
        } else {
            resolvedHost = appState.config.hosts.first
            resolvedSession = "agents"
            resolvedCwd = "~"
            hasPlace = false
            resolvedIsAxon = isAxon ?? (resolvedHost.map { appState.canCreateAxonSession(on: $0) } ?? false)
        }

        guard let finalHost = resolvedHost else { return }
        var axonHostID = resolvedIsAxon || !hasPlace ? appState.resolveAxonHostID(for: finalHost) : nil
        var isOnline = appState.axonSnapshots.first { $0.host.id == axonHostID }?.online ?? true
        if !resolvedIsAxon, !isOnline {
            // The presets open in tmux and do not need Axon.
            axonHostID = nil
            isOnline = true
        }
        let model = AgentLauncherModel(
            host: finalHost,
            sessionName: resolvedSession,
            cwd: resolvedCwd,
            isAxon: resolvedIsAxon,
            axonHostID: axonHostID,
            hasPlace: hasPlace,
            isOnline: isOnline,
            userPresets: appState.config.agentPresets
        )
        let skin = appState.config.skin, folder = skins
        if skin != SkinFolder.none {
            model.skin = skinReader.known(skin, in: folder) ?? .cat
            model.skinMoves = appState.config.skinMotion
            Task { [weak model, skinReader] in
                let read = await skinReader.read(skin, in: folder)
                if model?.skin != read { model?.skin = read }
            }
        }
        if let axonHostID, isOnline, let known = templatesByHost[axonHostID] {
            model.setTemplates(.loaded(known))
        }
        presentOverlay(.agentLauncher(model))
        loadTemplates(model)
    }

    // MARK: Templates

    private func loadTemplates(_ model: AgentLauncherModel, selecting id: String? = nil) {
        guard let client = appState.axonClient, let hostID = model.axonHostID, model.isOnline else { return }
        let load = UUID()
        templateLoads[hostID] = load
        Task { @MainActor [weak self] in
            model.sessionID = await client.resolveSessionID(hostID: hostID, sessionName: model.sessionName)
            do {
                let templates = try await client.templates(hostID: hostID)
                guard let self, self.templateLoads[hostID] == load else { return }
                self.templatesByHost[hostID] = templates
                model.setTemplates(.loaded(templates))
                if let id { model.select(templateID: id) }
            } catch {
                guard let self, self.templateLoads[hostID] == load else { return }
                self.templatesByHost[hostID] = nil
                model.setTemplates(.failed(Self.templateMessage(for: error)))
            }
        }
    }

    /// Shows a change at once, then reads the list again.
    private func changeTemplates(
        _ launcher: AgentLauncherModel,
        selecting id: String? = nil,
        _ change: (inout [AgentTemplate]) -> Void
    ) {
        if let hostID = launcher.axonHostID, case var .loaded(templates) = launcher.templates {
            change(&templates)
            templatesByHost[hostID] = templates
            launcher.setTemplates(.loaded(templates))
            if let id { launcher.select(templateID: id) }
            loadTemplates(launcher)
        } else {
            loadTemplates(launcher, selecting: id)
        }
    }

    private static func templateMessage(for error: any Error) -> String {
        guard case let AxonTransportError.httpStatus(code, body) = error else { return error.localizedDescription }
        struct Reply: Decodable { let error: String }
        let text = (try? JSONDecoder().decode(Reply.self, from: Data(body.utf8)))?.error ?? ""
        if code == 409 { return L10n.s("这台机器上已经有同名的模板", "This host has a template with this name already") }
        if text.contains("without templates") || (code == 404 && text.isEmpty) {
            return L10n.s("这台机器上的 Axon 版本太旧，还没有模板", "The Axon on this host is too old for templates")
        }
        if text.contains("invalid working directory") {
            return L10n.s("模板的目录在这台机器上不存在", "The directory does not exist on this host")
        }
        if code == 404 { return L10n.s("找不到了，可能已经被删除", "Not found, maybe deleted already") }
        return text.isEmpty ? error.localizedDescription : text
    }

    private func isActive(_ model: AnyObject) -> Bool {
        switch activeOverlay {
        case let .agentLauncher(current): current === model
        case let .templateStart(current): current === model
        case let .templateForm(current): current === model
        default: false
        }
    }

    /// From a dialog about a template to the list.
    private func returnToLauncher(_ launcher: AgentLauncherModel) {
        window?.makeFirstResponder(nil)
        launcher.errorMessage = nil
        launcher.restMouse()
        presentOverlay(.agentLauncher(launcher))
    }

    private func launch(_ entry: AgentLauncherModel.Entry, from launcher: AgentLauncherModel) {
        guard !launcher.isSubmitting, launcher.isEnabled(entry) else { return }
        launcher.deletingID = nil
        switch entry {
        case let .preset(preset):
            executeAgentLauncher(launcher, preset: preset)
        case let .template(template) where template.params.isEmpty:
            startTemplate(template, params: [:], launcher: launcher, dialog: nil)
        case let .template(template):
            presentOverlay(.templateStart(TemplateStartModel(template: template, launcher: launcher)))
        }
    }

    private func confirmTemplateStart(_ model: TemplateStartModel) {
        guard let params = model.filled else {
            model.focusFirstMissing()
            return
        }
        startTemplate(model.template, params: params, launcher: model.launcher, dialog: model)
    }

    private func startTemplate(
        _ template: AgentTemplate,
        params: [String: String],
        launcher: AgentLauncherModel,
        dialog: TemplateStartModel?
    ) {
        guard let client = appState.axonClient, let hostID = launcher.axonHostID,
              !launcher.isSubmitting, dialog?.isSubmitting != true
        else { return }
        launcher.isSubmitting = true
        dialog?.isSubmitting = true
        launcher.errorMessage = nil
        dialog?.errorMessage = nil
        let source: AnyObject = dialog ?? launcher
        Task { @MainActor [weak self] in
            defer {
                launcher.isSubmitting = false
                dialog?.isSubmitting = false
            }
            do {
                var sessionID: String?
                if template.place == nil {
                    sessionID = await client.resolveSessionID(hostID: hostID, sessionName: launcher.sessionName)
                }
                let started = try await client.startTemplate(
                    hostID: hostID,
                    template: template,
                    params: params,
                    sessionID: sessionID,
                    cwd: template.place == nil ? launcher.cwd : nil
                )
                guard let self else { return }
                await self.appState.syncAxonProjectionFromClient()
                // Not if the user has left in the meantime.
                guard self.isActive(source) else { return }
                self.clearOverlayState()
                self.showCreatedItem(key: started.paneKey, start: AgentStart(command: template.command, name: template.name, skin: launcher.skin))
            } catch {
                let message = Self.templateMessage(for: error)
                if let dialog, self?.isActive(dialog) == true {
                    dialog.errorMessage = message
                    dialog.requestFocus()
                } else {
                    launcher.errorMessage = message
                }
            }
        }
    }

    private func openTemplateForm(_ template: AgentTemplate?, launcher: AgentLauncherModel) {
        guard launcher.canEditTemplates, !launcher.isSubmitting else { return }
        launcher.deletingID = nil
        presentOverlay(.templateForm(TemplateFormModel(editing: template, launcher: launcher)))
    }

    private func formFieldChanged(_ model: TemplateFormModel) {
        // Without this the last text field would go on taking the keys.
        if model.field == .place { window?.makeFirstResponder(nil) }
        syncOverlayFocusZone()
    }

    private func saveTemplate(_ model: TemplateFormModel) {
        guard !model.isSubmitting, let input = model.checkedInput(),
              let client = appState.axonClient, let hostID = model.launcher.axonHostID
        else { return }
        let launcher = model.launcher
        model.isSubmitting = true
        launcher.isSubmitting = true
        Task { @MainActor [weak self] in
            defer {
                model.isSubmitting = false
                launcher.isSubmitting = false
            }
            do {
                let saved = try await client.saveTemplate(hostID: hostID, id: model.original?.id, input: input)
                guard let self else { return }
                self.changeTemplates(launcher, selecting: saved.id) { templates in
                    if let index = templates.firstIndex(where: { $0.id == saved.id }) {
                        templates[index] = saved
                    } else {
                        templates.append(saved)
                    }
                }
                if self.isActive(model) { self.returnToLauncher(launcher) }
            } catch {
                let message = Self.templateMessage(for: error)
                if self?.isActive(model) == true {
                    model.errorMessage = message
                    model.requestFocus()
                } else {
                    launcher.errorMessage = message
                }
            }
        }
    }

    /// The first press asks, the second one deletes.
    private func deleteTemplate(_ template: AgentTemplate, launcher: AgentLauncherModel, isConfirmed: Bool) {
        guard !launcher.isSubmitting else { return }
        guard isConfirmed || launcher.deletingID == template.id else {
            launcher.deletingID = template.id
            return
        }
        guard let client = appState.axonClient, let hostID = launcher.axonHostID else { return }
        launcher.deletingID = nil
        // After a click in the context menu, the mouse rests on another row.
        launcher.restMouse()
        launcher.isSubmitting = true
        launcher.errorMessage = nil
        Task { @MainActor [weak self] in
            defer { launcher.isSubmitting = false }
            do {
                try await client.deleteTemplate(hostID: hostID, id: template.id)
                self?.changeTemplates(launcher) { $0.removeAll { $0.id == template.id } }
            } catch {
                launcher.errorMessage = Self.templateMessage(for: error)
                self?.loadTemplates(launcher)
            }
        }
    }

    /// The same agents as on the tab To Do of the sidebar.
    private func makeAttentionCandidates() -> [ProjectedItem] {
        let items = appState.snapshots.flatMap(\.items)
        let rows = items.filter { $0.provider.isAgent }.map { item in
            var item = item
            item.displayName = appState.resolvedDisplayName(for: item)
            return ProjectedItem(item: item, hiddenReason: appState.hiddenState(of: item).reason)
        }
        return AppState.todoItems(in: rows, parents: AppState.openers(of: items), known: Set(items.map(\.key)))
    }

    private func executeAgentLauncher(_ model: AgentLauncherModel, preset: AgentPreset) {
        guard !model.isSubmitting else { return }
        model.isSubmitting = true
        model.errorMessage = nil
        let targetHost = model.host
        let targetSession = model.sessionName
        let targetCwd = preset.cwd.isEmpty ? model.cwd : preset.cwd
        let winName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "agent"
            : preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let skin = appState.config.skin, folder = skins

        Task { @MainActor [weak self, weak model] in
            guard let self else { return }
            do {
                let createdKey: String
                let usedAxon = (model?.isAxon == true && self.appState.axonClient != nil)
                if usedAxon, let axonClient = self.appState.axonClient {
                    let axonHostID = self.appState.resolveAxonHostID(for: targetHost) ?? targetHost.id
                    if let sessionID = await axonClient.resolveSessionID(hostID: axonHostID, sessionName: targetSession) {
                        let created = try await axonClient.createWindow(
                            hostID: axonHostID,
                            sessionID: sessionID,
                            name: winName,
                            command: preset.launchCommand,
                            cwd: targetCwd.isEmpty ? nil : targetCwd
                        )
                        createdKey = created.paneKey
                    } else {
                        let created = try await axonClient.createSession(
                            hostID: axonHostID,
                            name: targetSession,
                            windowName: winName,
                            command: preset.launchCommand,
                            cwd: targetCwd.isEmpty ? nil : targetCwd
                        )
                        createdKey = created.paneKey
                    }
                } else {
                    let createdPane = try await self.appState.discoveryEngine.createWindow(
                        host: targetHost,
                        sessionName: targetSession,
                        windowName: winName,
                        cwd: targetCwd,
                        command: preset.command,
                        optionalFlag: preset.optionalFlag
                    )
                    createdKey = "\(targetHost.id):\(createdPane.paneID)"
                }
                let stillActive: Bool = {
                    if case let .agentLauncher(current) = self.activeOverlay, let model {
                        return current === model
                    }
                    return false
                }()
                if stillActive {
                    self.clearOverlayState()
                }
                if usedAxon {
                    await self.appState.syncAxonProjectionFromClient()
                } else {
                    await self.appState.refreshNow()
                }
                // The launcher can have had the cat only until the skin was read. One that is still not read by now has no picture.
                let start = AgentStart(command: preset.command, name: preset.name, skin: self.skinReader.known(skin, in: folder))
                if stillActive { self.showCreatedItem(key: createdKey, start: start) }
            } catch {
                model?.isSubmitting = false
                model?.errorMessage = error.localizedDescription
            }
        }
    }

    func showCreatedItem(key: String, start: AgentStart? = nil) {
        revealCreatedItem(key: key)
        if let item = sidebarNav.selectItem(key: key, appState: appState, persist: true)
            ?? appState.projection.allItems.first(where: { $0.key == key })
        {
            handleSidebarCommand(.commitAndFocus(item))
            if let start { stageViewController.show(start, in: item) }
        } else {
            focusSidebar()
        }
    }

    public func openThemePicker() {
        if case let .themePicker(model) = activeOverlay {
            if model.isSearching {
                model.exitSearchMode()
                syncOverlayFocusZone()
                renderActiveOverlay()
                refreshSidebar()
            }
            return
        }
        let model = ThemePickerModel(
            originalSelection: themeRegistry.selection,
            tab: tabInFrontForThemePicker,
            systemIsDark: themeRegistry.systemIsDark
        )
        model.onPreviewSelection = { [weak self] selection in
            self?.applyThemeSelection(selection, isPreview: true)
        }
        model.onPreviewTab = { [weak self] theme in
            guard let self, let tab = tabPool.activeTab else { return }
            themeRegistry.tabThemes.showPreview(theme, for: tab)
            applyTabTheme()
        }
        model.onRestore = { [weak self, weak model] in
            guard let self, let model else { return }
            model.cancel(restoring: themeRegistry, controller: terminalController)
            syncWindowAndChromeTheme()
        }
        presentOverlay(.themePicker(model))
    }

    private var tabInFrontForThemePicker: ThemePickerModel.Tab? {
        guard let tab = tabPool.activeTab else { return nil }
        // The preview shows one window after another in the same tab.
        let window = tab.kind == .preview ? tab.item.map { $0.pane.windowKey ?? $0.key } : nil
        return .init(id: tab.id, window: window, theme: themeRegistry.tabThemes.theme(of: tab))
    }

    /// The picker stays about the tab in front. What was tried in another one is taken back.
    private func followTabInThemePicker() {
        guard case let .themePicker(model) = activeOverlay else { return }
        let tab = tabInFrontForThemePicker
        guard tab?.id != model.tab?.id || tab?.window != model.tab?.window else { return }
        themeRegistry.tabThemes.follow(tabPool.tabs)
        model.follow(tabInFrontForThemePicker)
        syncOverlayFocusZone()
    }

    public func openSettings(initialTab: SettingsTab = .appearance) {
        loadSettings(initialTab: initialTab)
        settingsWindowController?.present(relativeTo: window, appearance: themeRegistry.preferredNSAppearance)
    }

    func loadSettings(initialTab: SettingsTab) {
        if settingsWindowController == nil {
            let model = SettingsViewModel(
                initialTab: initialTab,
                config: appState.config,
                activeSelection: themeRegistry.selection
            )
            model.skins = skins
            model.skinReader = skinReader
            model.voice = voice
            if appState.axonClient != nil {
                let state = appState
                model.sleep = SleepSetting(
                    hosts: { state.axonSnapshots.filter(\.online).map(\.host.id) },
                    read: { try await state.axonClient?.sleepsAfter(hostID: $0) },
                    write: { try await state.axonClient?.setSleepsAfter($0, hostID: $1) }
                )
            }
            model.desktop = desktopCenter?.control
            model.onDesktopPage = { [weak self] in self?.loadDesktopCenter() }
            model.updates = updates
            model.markdown.tryOut = { [appState, documentOpener] command async throws(OpenCommand.Problem) in
                try await documentOpener.tryOut(command, host: appState.resolveLocalAxonHostID() ?? NekoxConfig.shortHostname())
            }
            model.onOpenTerminal = { [weak self] in self?.openTerminal(on: $0, running: $1) }
            let controller = SettingsWindowController(
                model: model,
                onSelectTheme: { [weak self, weak model] selection in
                    guard let self else { return }
                    if let loadError = self.configLoadError {
                        model?.errorMessage = ConfigStoreError.blockedSaveDueToParseFailure(loadError).localizedDescription
                        self.applyThemeSelection(selection, isPreview: false)
                        return
                    }
                    do {
                        try ConfigStore.updateTheme(selection.configValue, config: &self.appState.config)
                        model?.errorMessage = nil
                    } catch {
                        model?.errorMessage = error.localizedDescription
                    }
                    self.applyThemeSelection(selection, isPreview: false)
                },
                onUpdateConfig: { [weak self, weak model] mutate in
                    guard let self else { return }
                    if let loadError = self.configLoadError {
                        model?.configLoadError = loadError
                        model?.errorMessage = ConfigStoreError.blockedSaveDueToParseFailure(loadError).localizedDescription
                        return
                    }
                    let previous = self.appState.config
                    do {
                        let updated = try ConfigStore.update(mutate: mutate)
                        model?.errorMessage = nil
                        self.applyConfigChange(previous: previous, current: updated, model: model)
                    } catch {
                        model?.errorMessage = error.localizedDescription
                        return
                    }
                },
                onOpenConfigFile: { [weak self] in
                    guard let self else { return }
                    let url = ConfigStore.defaultConfigPath()
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try? ConfigStore.save(self.appState.config, to: url)
                    }
                    NSWorkspace.shared.open(url)
                },
                onRevealConfigFile: { [weak self] in
                    guard let self else { return }
                    let url = ConfigStore.defaultConfigPath()
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try? ConfigStore.save(self.appState.config, to: url)
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                },
                onReloadConfig: { [weak self, weak model] in
                    guard let self else { return }
                    let previous = self.appState.config
                    do {
                        let reloaded = try ConfigStore.load()
                        self.configLoadError = nil
                        model?.configLoadError = nil
                        model?.errorMessage = nil
                        model?.statusMessage = L10n.s("已重新加载 config.toml", "Reloaded config.toml")
                        self.applyConfigChange(previous: previous, current: reloaded, model: model)
                        model?.readAxon(from: reloaded)
                    } catch {
                        self.configLoadError = error.localizedDescription
                        model?.configLoadError = error.localizedDescription
                        model?.errorMessage = error.localizedDescription
                    }
                },
                onFetchNotificationStatus: { [weak self] in
                    guard let self else { return .unavailable }
                    return await self.notificationManager.fetchAuthorizationStatus()
                },
                onSendTestNotification: { [weak self] in
                    guard let self else { return (false, .unavailable) }
                    let currentKey = self.tabPool.activeTab?.itemKey ?? self.appState.activeKey
                    let candidates = self.appState.projection.allItems.filter { $0.provider.isAgent && !$0.isWorker }
                    let target = candidates.first(where: { $0.key != currentKey }) ?? candidates.first
                    let result = await self.notificationManager.sendTestNotification(
                        targetItemKey: target?.key ?? "",
                        targetPaneID: target?.pane.paneID ?? ""
                    )
                    self.stageViewController.showNotificationToast(result.event)
                    return (result.systemDelivered, result.status)
                },
                onOpenHelp: { [weak self] in
                    guard let self else { return }
                    self.bringToFront()
                    self.clearOverlayState()
                    self.presentOverlay(.help)
                }
            )
            self.settingsViewModel = model
            self.settingsWindowController = controller
        }

        if let model = settingsViewModel {
            model.configLoadError = configLoadError
            model.sync(config: appState.config, activeSelection: themeRegistry.selection)
            model.noteTmux(in: appState.tmuxSnapshots)
            appState.refreshSoon()
            model.selectedTab = initialTab
            model.statusMessage = nil
            model.errorMessage = nil
        }
        if let window = settingsWindowController?.window { onSecret(window) }
    }

    @discardableResult
    public static func applyReloadableConfigEffects(
        previous: NekoxConfig,
        current: NekoxConfig,
        appState: AppState,
        tabPool: TabSurfacePool
    ) -> (reboundHostIDs: [String], updatedAxonEndpoint: AxonEndpoint?) {
        let beforeModes = Dictionary(
            previous.hosts.map { ($0.id, $0.effectiveControlMode) },
            uniquingKeysWith: { first, _ in first }
        )
        let prevAxonEndpoint = AxonEndpoint.fromConfig(previous)
        appState.config = current
        appState.showBareShells = current.showBareShells

        var updatedEndpoint: AxonEndpoint?
        let nextAxonEndpoint = AxonEndpoint.fromConfig(current)
        if prevAxonEndpoint != nextAxonEndpoint {
            appState.reconfigureAxon()
            if let nextAxonEndpoint {
                tabPool.updateAxonEndpoint(nextAxonEndpoint)
                updatedEndpoint = nextAxonEndpoint
            }
        }

        var reboundHostIDs: [String] = []
        for host in current.hosts where beforeModes[host.id] != host.effectiveControlMode {
            tabPool.rebindHost(hostID: host.id)
            reboundHostIDs.append(host.id)
        }
        return (reboundHostIDs, updatedEndpoint)
    }

    func applyConfigChange(previous: NekoxConfig, current: NekoxConfig, model: SettingsViewModel?) {
        let effects = Self.applyReloadableConfigEffects(
            previous: previous,
            current: current,
            appState: appState,
            tabPool: tabPool
        )
        if previous.theme != current.theme || previous.themeCustom != current.themeCustom {
            let selection = ThemeRegistry.resolveSelection(from: current.theme)
            applyThemeSelection(selection, isPreview: false)
        }
        L10n.shared.language = AppLanguage(rawValue: current.language) ?? .system
        if previous.language != current.language {
            settingsWindowController?.window?.title = L10n.s("Nekox 设置", "Nekox Settings")
            onLanguageDidChange?()
        }
        stageViewController.applyTerminalGlowConfig(
            enabled: current.terminalFocusGlow,
            color: current.terminalFocusGlowColor
        )
        if appState.notificationsMuted != current.disableNotifications {
            appState.notificationsMuted = current.disableNotifications
        }
        desktopPresenceReporter.configure(
            enabled: current.muteMobilePushWhenDesktopActive,
            idleThresholdSec: current.desktopIdleThresholdSec,
            hostID: appState.resolveLocalAxonHostID() ?? "mac",
            axonClient: appState.axonClient
        )
        let shortcutRegistry = ShortcutRegistry(configMap: current.shortcuts)
        activeFocusRouter?.shortcutRegistry = shortcutRegistry
        onShortcutsDidChange?(shortcutRegistry)
        if quickTerminalHotKey != nil { registerQuickTerminalHotKey() }
        showCorner()
        applySwitches()
        model?.sync(config: current, activeSelection: themeRegistry.selection)
        loadedDocuments?.model.command = documentOpener.command
        sidebarNav.sync(with: appState.projection)
        if AxonEndpoint.fromConfig(previous) != AxonEndpoint.fromConfig(current) {
            templatesByHost.removeAll()
            templateLoads.removeAll()
        }
        if !effects.reboundHostIDs.isEmpty {
            stageViewController.refreshUI()
        }
        refreshAllChrome()
    }

    public func dismissOverlay() {
        guard activeOverlay != nil else { return }
        let restoreZone = previousFocusZone
        clearOverlayState()
        switch restoreZone {
        case .terminal:
            focusTerminal()
        case .sidebar, .overlay:
            focusSidebar()
        }
    }

    private func syncOverlayFocusZone() {
        guard let activeOverlay else { return }
        let zone: FocusZone = .overlay(activeOverlay.kind)
        focusZone = zone
        activeFocusRouter?.zone = zone
        stageViewController.focusZone = zone
    }

    private func presentOverlay(_ overlay: ActiveOverlay) {
        if activeOverlay == nil {
            previousFocusZone = (focusZone == .terminal) ? .terminal : .sidebar
        }
        killPreviewTask?.cancel()
        killPreviewTask = nil
        if case let .workerSteps(model) = activeOverlay { model.stop() }
        if case let .pickText(model) = activeOverlay { model.stop() }
        if case let .imageViewer(model) = activeOverlay { model.isViewing = false }
        let replaced = activeOverlay
        activeOverlay = overlay
        if case let .themePicker(model) = replaced {
            model.stop()
            model.cancel(restoring: themeRegistry, controller: terminalController)
            syncWindowAndChromeTheme()
        }

        let zone: FocusZone = .overlay(overlay.kind)
        focusZone = zone
        activeFocusRouter?.zone = zone
        stageViewController.focusZone = zone
        renderActiveOverlay()
        refreshSidebar()
    }

    private func clearOverlayState(restoreThemePreview: Bool = true) {
        if case let .themePicker(model) = activeOverlay { model.stop() }
        if restoreThemePreview, case let .themePicker(model) = activeOverlay {
            model.cancel(restoring: themeRegistry, controller: terminalController)
            activeOverlay = nil
            syncWindowAndChromeTheme()
        }
        if case let .globalSearch(model) = activeOverlay {
            model.cancel()
        }
        if case let .sessionHistory(model) = activeOverlay {
            model.cancel()
        }
        killPreviewTask?.cancel()
        killPreviewTask = nil
        if case let .imageViewer(model) = activeOverlay {
            model.isViewing = false
        }
        if case let .workerSteps(model) = activeOverlay {
            model.stop()
        }
        if case let .pickText(model) = activeOverlay {
            model.stop()
        }
        activeOverlay = nil
        stageViewController.setOverlayView(nil)
        if case .overlay = focusZone {
            let restored: FocusZone = (previousFocusZone == .terminal && tabPool.activeTab != nil) ? .terminal : .sidebar
            focusZone = restored
            activeFocusRouter?.zone = restored
            stageViewController.focusZone = restored
        }
    }

    private func makeSearchCandidates() -> [ProjectedItem] {
        var out: [ProjectedItem] = []
        let showBare = appState.showBareShells
        let includeHidden = appState.peekHidden
        for snap in appState.snapshots {
            for var item in snap.items {
                if !showBare && !item.provider.isAgent {
                    continue
                }
                item.displayName = appState.resolvedDisplayName(for: item)
                let (isHidden, reason) = appState.hiddenStore.isItemHidden(item)
                if isHidden && !includeHidden {
                    continue
                }
                out.append(ProjectedItem(
                    item: item,
                    hiddenReason: reason,
                    isPinned: appState.isPinned(item),
                    isUnread: item.needsAttention
                ))
            }
        }
        return out
    }

    private func makePullPaneCandidates(excluding excludedKeys: Set<String>) -> [ProjectedItem] {
        var out: [ProjectedItem] = []
        for snap in appState.snapshots {
            for var item in snap.items {
                if excludedKeys.contains(item.key) {
                    continue
                }
                item.displayName = appState.resolvedDisplayName(for: item)
                let (isHidden, reason) = appState.hiddenStore.isItemHidden(item)
                if isHidden {
                    continue
                }
                out.append(ProjectedItem(
                    item: item,
                    hiddenReason: reason,
                    isPinned: appState.isPinned(item),
                    isUnread: item.needsAttention
                ))
            }
        }
        return out
    }

    private func syncActiveOverlayData() {
        guard let activeOverlay else { return }
        switch activeOverlay {
        case let .search(model):
            model.updateCandidates(
                makeSearchCandidates(),
                includeHidden: appState.peekHidden,
                showBareShells: appState.showBareShells
            )
        case let .globalSearch(model):
            model.updateAvailableHosts(makeGlobalSearchHostOptions())
        case let .sessionHistory(model):
            model.updateTopology(hosts: makeGlobalSearchHostOptions(), livePaneKeys: makeLivePaneKeys())
        case let .pullPane(model):
            let excluded = tabPool.activeTab.map { tabPool.dockedItemKeys(in: $0) } ?? []
            model.updateCandidates(makePullPaneCandidates(excluding: excluded))
        case .documents, .pickText:
            break
        case let .movePane(model):
            model.updateDestinations(movePaneDestinations(for: model.source))
        case let .attentionQueue(model):
            model.updateItems(makeAttentionCandidates())
        case let .dispatchGraph(model):
            model.update(items: appState.projection.allItems, dispatches: appState.dispatchEdges)
        case let .hiddenManager(model):
            model.sync(from: appState.hiddenStore)
        case let .workerSteps(model):
            if let item = appState.projection.allItems.first(where: { $0.key == model.item.key }) {
                model.item = item
            } else if model.item.state == .running {
                model.item.state = .idle
            }
        case .agentLauncher, .templateStart, .templateForm, .killConfirm, .textPrompt, .themePicker, .help, .imageViewer:
            break
        }
    }

    private func renderActiveOverlay() {
        guard let activeOverlay else {
            stageViewController.setOverlayView(nil)
            return
        }
        let palette = themeRegistry.activePalette
        let onAction: (FocusAction) -> Void = { [weak self] in self?.handleFocusAction($0) }
        func copyKey(_ kind: OverlayKind) -> String? { FocusRouter.copyIDKey(in: kind, shortcuts: activeFocusRouter?.shortcutRegistry ?? .empty) }
        switch activeOverlay {
        case let .search(model):
            stageViewController.setOverlayView(AnyView(SearchPaletteView(model: model, palette: palette, copyKey: copyKey(.search), hasAxon: appState.axonClient != nil, onAction: onAction)))
        case let .globalSearch(model):
            stageViewController.setOverlayView(AnyView(GlobalSearchOverlayView(model: model, palette: palette, copyKey: copyKey(.globalSearch), onAction: onAction)))
        case let .sessionHistory(model):
            stageViewController.setOverlayView(AnyView(SessionHistoryOverlayView(model: model, palette: palette, onAction: onAction)))
        case let .pullPane(model):
            stageViewController.setOverlayView(AnyView(PullPaneOverlayView(model: model, palette: palette, onAction: onAction)))
        case let .documents(model):
            stageViewController.setOverlayView(AnyView(DocumentPickerView(model: model, palette: palette, usesCommand: documentOpener.usesCommand, onAction: onAction)))
        case let .pickText(model):
            stageViewController.setOverlayView(AnyView(
                PickView(
                    model: model,
                    palette: palette,
                    pane: { [weak stageViewController, weak model] in model?.terminal.flatMap { stageViewController?.placeInOverlay(of: $0) } },
                    onAction: { [weak self] in self?.performInPicker($0) }
                )
            ))
        case let .movePane(model):
            stageViewController.setOverlayView(AnyView(MovePaneOverlayView(model: model, palette: palette, onAction: onAction)))
        case let .attentionQueue(model):
            stageViewController.setOverlayView(AnyView(
                AttentionQueueView(
                    model: model,
                    palette: palette,
                    onSelectItem: { [weak self] item in
                        self?.commitSearchItem(item)
                    },
                    onDismiss: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .dispatchGraph(model):
            stageViewController.setOverlayView(AnyView(
                DispatchGraphOverlayView(
                    model: model,
                    palette: palette,
                    onJump: { [weak self] key in
                        self?.jumpFromDispatchGraph(key: key)
                    },
                    onPullSplit: { [weak self] key in
                        self?.pullSplitFromDispatchGraph(key: key)
                    },
                    onRefresh: { [weak self] in
                        self?.refreshDispatchGraph(model: model)
                    },
                    onDismiss: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .agentLauncher(model):
            stageViewController.setOverlayView(AnyView(
                AgentLauncherView(
                    model: model,
                    palette: palette,
                    onLaunch: { [weak self] entry in
                        self?.launch(entry, from: model)
                    },
                    onNewTemplate: { [weak self] in
                        self?.openTemplateForm(nil, launcher: model)
                    },
                    onEditTemplate: { [weak self] template in
                        self?.openTemplateForm(template, launcher: model)
                    },
                    onDeleteTemplate: { [weak self] template in
                        self?.deleteTemplate(template, launcher: model, isConfirmed: true)
                    },
                    onOpenPresetSettings: { [weak self] in
                        self?.dismissOverlay()
                        self?.openSettings(initialTab: .presets)
                    },
                    onDismiss: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .templateStart(model):
            stageViewController.setOverlayView(AnyView(
                TemplateStartView(
                    model: model,
                    palette: palette,
                    onStart: { [weak self] in
                        // Takes over what an input method has not finished yet.
                        self?.window?.makeFirstResponder(nil)
                        self?.confirmTemplateStart(model)
                    },
                    onBack: { [weak self] in self?.returnToLauncher(model.launcher) },
                    onDismiss: { [weak self] in self?.dismissOverlay() }
                )
            ))
        case let .templateForm(model):
            stageViewController.setOverlayView(AnyView(
                TemplateFormView(
                    model: model,
                    palette: palette,
                    onFieldChange: { [weak self] in self?.formFieldChanged(model) },
                    onSave: { [weak self] in
                        // Takes over what an input method has not finished yet.
                        self?.window?.makeFirstResponder(nil)
                        self?.saveTemplate(model)
                    },
                    onBack: { [weak self] in self?.returnToLauncher(model.launcher) },
                    onDismiss: { [weak self] in self?.dismissOverlay() }
                )
            ))
        case let .killConfirm(model):
            stageViewController.setOverlayView(AnyView(
                KillConfirmView(
                    model: model,
                    palette: palette,
                    onConfirm: { [weak self] in
                        self?.executeKillConfirm(model)
                    },
                    onCancel: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .textPrompt(model):
            stageViewController.setOverlayView(AnyView(
                TextPromptOverlayView(
                    model: model,
                    palette: palette,
                    onConfirm: { [weak self] in
                        self?.executeTextPrompt(model)
                    },
                    onCancel: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .hiddenManager(model):
            stageViewController.setOverlayView(AnyView(
                HiddenManagerView(
                    model: model,
                    palette: palette,
                    onQuickAdd: { [weak self] kind in
                        guard let self else { return }
                        if model.quickAdd(kind, in: self.appState, persist: true) {
                            self.sidebarNav.sync(with: self.appState.projection)
                            self.refreshAllChrome()
                        }
                    },
                    onDeleteRule: { [weak self] rule in
                        guard let self else { return }
                        if model.delete(rule: rule, in: self.appState, persist: true) {
                            self.sidebarNav.sync(with: self.appState.projection)
                            self.refreshAllChrome()
                        }
                    },
                    onClearAll: { [weak self] in
                        guard let self else { return }
                        model.clearAll(in: self.appState, persist: true)
                        self.sidebarNav.sync(with: self.appState.projection)
                        self.refreshAllChrome()
                    },
                    onDismiss: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .themePicker(model):
            stageViewController.setOverlayView(AnyView(
                ThemePickerView(
                    model: model,
                    palette: palette,
                    onSwitchScope: { [weak self] in self?.switchThemeScope(model) },
                    onSelectFollowsAll: { model.selectFollowsAll() },
                    onSelectPreset: { index in
                        model.selectPreset(at: index)
                    },
                    onSelectCommunity: { index in
                        model.selectCommunity(at: index)
                    },
                    onToggleSearch: { [weak self] in
                        self?.toggleThemePickerSearch(model)
                    },
                    onApply: { [weak self] in
                        self?.applyThemePicker(model)
                    },
                    onCancel: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case .help:
            stageViewController.setOverlayView(AnyView(
                HelpOverlayView(
                    palette: palette,
                    shortcuts: activeFocusRouter?.shortcutRegistry ?? .empty,
                    showsVoice: voice?.isAvailable ?? false,
                    onDismiss: { [weak self] in
                        self?.dismissOverlay()
                    }
                )
            ))
        case let .imageViewer(model):
            stageViewController.setOverlayView(AnyView(
                ImageViewerOverlay(
                    model: model,
                    onCopy: { [weak self] in self?.copyViewedImage() },
                    onSave: { [weak self] in self?.saveViewedImage() },
                    onDismiss: { [weak self] in self?.dismissOverlay() }
                )
            ))
        case let .workerSteps(model):
            stageViewController.setOverlayView(AnyView(
                WorkerStepsOverlay(model: model, palette: palette, onDismiss: { [weak self] in self?.dismissOverlay() })
            ))
        }
    }

    /// There is no terminal behind a worker, so its steps open over the one on screen.
    func openWorkerSteps(_ item: AgentItem) {
        guard let client = appState.axonClient else { return }
        appState.cancelPendingPreview()
        appState.selectedKey = item.key
        let key = item.key
        notices.opened([key])
        presentOverlay(.workerSteps(WorkerStepsModel(item: item) {
            try await client.peekPane(paneKey: key, lines: WorkerStepsModel.limit)
        }))
    }

    private func toggleThemePickerSearch(_ model: ThemePickerModel) {
        if model.isSearching {
            model.exitSearchMode()
        } else {
            model.enterSearchMode()
        }
        syncOverlayFocusZone()
        renderActiveOverlay()
        refreshSidebar()
    }

    private func switchThemeScope(_ model: ThemePickerModel) {
        model.switchScope()
        syncOverlayFocusZone()
        renderActiveOverlay()
        refreshSidebar()
    }

    private func applyThemePicker(_ model: ThemePickerModel) {
        do {
            if model.scope == .tab {
                if let tab = tabPool.activeTab, tab.id == model.tab?.id {
                    themeRegistry.tabThemes.set(model.followsAll ? nil : model.currentSelection, for: tab, among: tabPool.tabs)
                } else {
                    themeRegistry.tabThemes.endPreview()
                }
            } else {
                _ = try model.apply(
                    to: themeRegistry,
                    config: &appState.config,
                    controller: terminalController,
                    persist: true
                )
            }
            let restoreZone = previousFocusZone
            clearOverlayState(restoreThemePreview: false)
            syncWindowAndChromeTheme()
            switch restoreZone {
            case .terminal:
                focusTerminal()
            case .sidebar, .overlay:
                focusSidebar()
            }
        } catch {
            model.errorMessage = error.localizedDescription
            renderActiveOverlay()
        }
    }

    private func commitSearchItem(_ item: AgentItem) {
        clearOverlayState()
        _ = sidebarNav.selectItem(key: item.key, appState: appState, persist: true)
        handleSidebarCommand(.commitAndFocus(item))
    }

    // MARK: The ID of an agent, without going there

    private var isInSearch: Bool {
        switch activeOverlay {
        case .search, .globalSearch: true
        default: false
        }
    }

    private var itemInSearch: AgentItem? {
        switch activeOverlay {
        case let .search(model): model.itemForKey()
        case let .globalSearch(model): model.hitForKey().flatMap(item(of:))
        default: nil
        }
    }

    /// Nil if the pane is closed.
    private func item(of hit: AxonSearchHit) -> AgentItem? {
        guard hit.active, let key = hit.paneKey, !key.isEmpty else { return nil }
        return appState.snapshots.lazy.flatMap(\.items).first { $0.key == key }
    }

    /// Into the terminal that is on the stage, also if it is only a preview from the sidebar. The user goes on typing there.
    private func insertIDInSearch() {
        guard let item = itemInSearch else { return }
        let slot = tabPool.activeTab.flatMap { tabPool.activeSlot(for: $0) }
        guard let slot, LinkTerminalView.insert(item.fullPaneID, into: slot) else {
            let notice = slot == nil ? L10n.s("没有打开的终端", "No terminal is open") : LinkTerminalView.notInserted
            switch activeOverlay {
            case let .search(model): model.noticeMessage = notice
            case let .globalSearch(model): model.noticeMessage = notice
            default: break
            }
            return
        }
        focusTerminal()
    }

    private func copyIDInSearch() {
        guard let item = itemInSearch else { return }
        copyIDToPasteboard(id: item.fullPaneID, label: appState.resolvedDisplayName(for: item))
        dismissOverlay()
    }

    private func commitGlobalSearchHit(_ hit: AxonSearchHit, model: GlobalSearchModel) {
        if let item = item(of: hit) { return commitSearchItem(item) }
        if hit.active, let paneKey = hit.paneKey, !paneKey.isEmpty {
            model.noticeMessage = L10n.s(
                "该 Pane（\(paneKey)）当前不在在线拓扑中",
                "Pane \(paneKey) is no longer in the live topology"
            )
            return
        }
        if !hit.active {
            model.noticeMessage = L10n.s(
                "这是已关闭的历史会话，暂不支持直接跳转到终端",
                "This hit belongs to a closed historical session and cannot be focused"
            )
        } else {
            model.noticeMessage = L10n.s(
                "该结果没有关联的活跃 Pane，无法直接跳转",
                "This result has no live pane to jump to"
            )
        }
    }

    private func jumpToLiveHistorySession(_ session: AxonHistorySession, model: SessionHistoryModel) {
        guard let paneKey = session.activePaneKey, !paneKey.isEmpty else {
            model.noticeMessage = L10n.s(
                "该历史会话当前没有活跃 Pane，请按 ↵ 新建窗口继续对话",
                "No live pane is attached — press ↵ to resume in a new window"
            )
            return
        }
        for snap in appState.snapshots {
            if let item = snap.items.first(where: { $0.key == paneKey }) {
                commitSearchItem(item)
                return
            }
        }
        model.noticeMessage = L10n.s(
            "关联的 Pane（\(paneKey)）已不在线，请按 ↵ 新建窗口续聊",
            "Pane \(paneKey) is no longer live — press ↵ to resume in a new window"
        )
    }

    private func resumeHistorySession(_ session: AxonHistorySession, model: SessionHistoryModel) {
        guard AxonHistoryResumeValidator.isValidResumeCommand(for: session) else {
            model.errorMessage = L10n.s(
                "恢复命令未通过安全校验，已拒绝执行",
                "Resume command failed client safety validation and was blocked"
            )
            return
        }
        guard !model.isResuming else { return }
        guard let axonClient = appState.axonClient else {
            model.errorMessage = L10n.s("未连接 Axon 后台服务", "Axon daemon is not connected")
            return
        }

        model.isResuming = true
        model.errorMessage = nil
        model.noticeMessage = nil

        let hostID = session.hostId
        let trimmedCwd = session.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetCwd: String? = trimmedCwd.isEmpty ? nil : trimmedCwd
        let cleanedTitle = String(
            session.displayTitle
                .unicodeScalars
                .filter { !CharacterSet.controlCharacters.contains($0) }
                .prefix(24)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let winName = cleanedTitle.isEmpty ? session.provider.rawValue : cleanedTitle
        let command = session.resumeCommand

        Task { @MainActor [weak self, weak model] in
            guard let self else { return }
            do {
                let candidateSessionNames: [String] = {
                    let axonSessions = self.appState.axonSnapshots
                        .first(where: { $0.host.id == hostID })?
                        .items
                        .map(\.pane.session) ?? []
                    var unique: [String] = []
                    if axonSessions.contains("agents") {
                        unique.append("agents")
                    }
                    for name in axonSessions where !unique.contains(name) && !name.isEmpty {
                        unique.append(name)
                    }
                    if unique.isEmpty {
                        unique.append("agents")
                    }
                    return unique
                }()

                let created: AxonSpawnedPaneResponse
                var resolvedSessionID: String?
                for name in candidateSessionNames {
                    if let sid = await axonClient.resolveSessionID(hostID: hostID, sessionName: name) {
                        resolvedSessionID = sid
                        break
                    }
                }

                if let sid = resolvedSessionID {
                    created = try await axonClient.createWindow(
                        hostID: hostID,
                        sessionID: sid,
                        name: winName,
                        command: command,
                        cwd: targetCwd
                    )
                } else {
                    created = try await axonClient.createSession(
                        hostID: hostID,
                        name: "agents",
                        windowName: winName,
                        command: command,
                        cwd: targetCwd
                    )
                }

                let stillActive: Bool = {
                    if case let .sessionHistory(current) = self.activeOverlay, let model {
                        return current === model
                    }
                    return false
                }()
                model?.isResuming = false
                if stillActive {
                    self.clearOverlayState()
                }

                await self.appState.syncAxonProjectionFromClient()
                if stillActive {
                    if let item = self.sidebarNav.selectItem(key: created.paneKey, appState: self.appState, persist: true)
                        ?? self.appState.projection.allItems.first(where: { $0.key == created.paneKey })
                    {
                        self.handleSidebarCommand(.commitAndFocus(item))
                    } else {
                        self.refreshAllChrome()
                    }
                } else {
                    self.refreshAllChrome()
                }
            } catch {
                model?.isResuming = false
                model?.errorMessage = AxonControlClient.extractServerErrorMessage(from: error)
            }
        }
    }

    private func openKillConfirmForSelection() {
        guard let item = targetItemForOps() else { return }
        openKillConfirm(for: item)
    }

    private func openKillConfirm(for item: AgentItem) {
        killPreviewTask?.cancel()
        let host = resolveHostConfig(for: item)
        let model = KillConfirmModel(item: item, host: host)
        presentOverlay(.killConfirm(model))

        killPreviewTask = Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            do {
                if item.isAxonBacked, let axonClient = self.appState.axonClient {
                    let resp = try await axonClient.fetchPaneProcesses(paneKey: item.key)
                    guard !Task.isCancelled else { return }
                    let nodes = resp.processes.map { $0.toProcNode(tty: resp.paneTty) }
                    model.preview = ProcessTreePreview.build(
                        panePID: Int(resp.panePid),
                        paneTTY: resp.paneTty,
                        nodes: nodes,
                        fallbackCommand: item.pane.fgCommand
                    )
                } else {
                    let snap = try await self.appState.discoveryEngine.fetchPaneProcessSnapshot(
                        host: host,
                        paneID: item.pane.paneID
                    )
                    guard !Task.isCancelled else { return }
                    let resolvedPID = snap.panePID > 0 ? snap.panePID : item.pane.panePID
                    let resolvedTTY = snap.paneTTY.isEmpty ? item.pane.paneTTY : snap.paneTTY
                    model.preview = ProcessTreePreview.build(
                        panePID: resolvedPID,
                        paneTTY: resolvedTTY,
                        nodes: snap.processTree,
                        fallbackCommand: item.pane.fgCommand
                    )
                }
            } catch {
                guard !Task.isCancelled else { return }
                if item.pane.panePID > 0 {
                    model.preview = ProcessTreePreview.build(
                        panePID: item.pane.panePID,
                        paneTTY: item.pane.paneTTY,
                        nodes: [],
                        fallbackCommand: item.pane.fgCommand
                    )
                }
            }
            model.isLoadingPreview = false
        }
    }

    private func executeKillConfirm(_ model: KillConfirmModel) {
        guard !model.isExecuting else { return }
        model.isExecuting = true
        model.errorMessage = nil
        let targetItem = model.item
        let targetKey = model.item.key
        let paneID = model.item.pane.paneID
        let host = model.host

        Task { @MainActor [weak self, weak model] in
            guard let self else { return }
            do {
                if targetItem.isAxonBacked, let axonClient = self.appState.axonClient {
                    try await axonClient.killPane(paneKey: targetKey, killTree: true)
                    if targetItem.isWorker { await axonClient.refreshWorkers(after: .zero) }
                } else {
                    try await self.appState.discoveryEngine.killPane(host: host, paneID: paneID)
                }
                self.stageViewController.closeTabs(matchingItemKey: targetKey)
                self.clearOverlayState()
                self.focusSidebar()
                await self.appState.refreshNow()
            } catch {
                model?.isExecuting = false
                model?.errorMessage = error.localizedDescription
            }
        }
    }

    private func openRenameDisplayNamePrompt() {
        guard let row = sidebarNav.selectedRow else { return }
        switch row {
        case let .pinnedItem(p),
             let .activeItem(p),
             let .treeItem(p, _, _),
             let .statusItem(p):
            guard !p.item.isWorker else { return }
            presentOverlay(.textPrompt(TextPromptModel(kind: .renameAgent(item: p.item))))
        case let .session(session):
            guard let host = appState.resolveHostConfig(hostID: session.hostID) else { return }
            presentOverlay(.textPrompt(TextPromptModel(kind: .renameSession(host: host, oldName: session.name, isAxon: session.isAxon))))
        case .host:
            break
        }
    }

    private func openRenameWindowPrompt() {
        guard let item = targetItemForOps(), !item.isWorker else { return }
        let host = resolveHostConfig(for: item)
        presentOverlay(.textPrompt(TextPromptModel(kind: .renameWindow(item: item, host: host))))
    }

    private func makeNewSessionPromptModel(for host: HostConfig) -> TextPromptModel {
        let canAxon = appState.canCreateAxonSession(on: host)
        let canTmux = appState.canCreateTmuxSession(on: host)
        var backends: [SessionCreationBackend] = []
        if canAxon { backends.append(.axon) }
        if canTmux { backends.append(.tmux) }
        if backends.isEmpty { backends = [.tmux] }
        let defaultBackend: SessionCreationBackend = {
            if appState.backendFilter == .tmux && canTmux { return .tmux }
            if appState.backendFilter == .axon && canAxon { return .axon }
            return canAxon ? .axon : .tmux
        }()
        return TextPromptModel(kind: .newSession(
            host: host,
            availableBackends: backends,
            defaultBackend: defaultBackend
        ))
    }

    private func openNewWindowPrompt() {
        guard let row = sidebarNav.selectedRow else {
            if let host = appState.config.hosts.first {
                presentOverlay(.textPrompt(makeNewSessionPromptModel(for: host)))
            }
            return
        }
        switch row {
        case let .host(hostGroup):
            presentOverlay(.textPrompt(makeNewSessionPromptModel(for: hostGroup.host)))
        case let .session(session):
            if let host = appState.resolveHostConfig(hostID: session.hostID) {
                presentOverlay(.textPrompt(TextPromptModel(
                    kind: .newWindow(host: host, sessionName: session.name, cwd: "~", isAxon: session.isAxon)
                )))
            }
        case let .pinnedItem(p),
             let .activeItem(p),
             let .treeItem(p, _, _),
             let .statusItem(p):
            let host = resolveHostConfig(for: p.item)
            presentOverlay(.textPrompt(TextPromptModel(
                kind: .newWindow(
                    host: host,
                    sessionName: p.item.pane.session,
                    cwd: p.item.pane.cwd.isEmpty ? "~" : p.item.pane.cwd,
                    isAxon: p.item.isAxonBacked
                )
            )))
        }
    }

    private func openNewSessionPrompt() {
        let host: HostConfig? = {
            if let row = sidebarNav.selectedRow {
                switch row {
                case let .host(h): return h.host
                case let .session(s): return appState.resolveHostConfig(hostID: s.hostID)
                case let .pinnedItem(p),
                     let .activeItem(p),
                     let .treeItem(p, _, _),
                     let .statusItem(p):
                    return resolveHostConfig(for: p.item)
                }
            }
            return appState.config.hosts.first
        }()
        guard let host else { return }
        presentOverlay(.textPrompt(makeNewSessionPromptModel(for: host)))
    }

    private func executeTextPrompt(_ model: TextPromptModel) {
        guard !model.isSubmitting else { return }
        let trimmed = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        model.errorMessage = nil

        switch model.kind {
        case let .renameAgent(item):
            if item.isAxonBacked {
                guard let axonClient = appState.axonClient else {
                    model.errorMessage = L10n.s("Axon 客户端未连接", "Axon client is not connected")
                    return
                }
                let syncedWindowName: String? = (item.pane.windowPaneCount <= 1 && !trimmed.isEmpty) ? trimmed : nil
                model.isSubmitting = true
                Task { @MainActor [weak self, weak model] in
                    guard let self else { return }
                    do {
                        try await axonClient.patchPane(
                            paneKey: item.key,
                            windowName: syncedWindowName,
                            displayName: trimmed
                        )
                        if self.appState.hiddenStore.customName(for: item.key) != nil {
                            try? self.appState.setCustomName(nil, for: item.key, persist: true)
                        }
                        self.sidebarNav.sync(with: self.appState.projection)
                        self.tabPool.syncSnapshots(self.appState.snapshots, hiddenStore: self.appState.hiddenStore)
                        self.dismissOverlay()
                        self.refreshAllChrome()
                    } catch {
                        model?.isSubmitting = false
                        model?.errorMessage = AxonControlClient.extractServerErrorMessage(from: error)
                    }
                }
            } else if trimmed.isEmpty {
                do {
                    try appState.setCustomName(nil, for: item.key, persist: true)
                    sidebarNav.sync(with: appState.projection)
                    tabPool.syncSnapshots(appState.snapshots, hiddenStore: appState.hiddenStore)
                    dismissOverlay()
                    refreshAllChrome()
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            } else {
                let host = resolveHostConfig(for: item)
                model.isSubmitting = true
                Task { @MainActor [weak self, weak model] in
                    guard let self else { return }
                    do {
                        try await self.appState.discoveryEngine.renameWindow(
                            host: host,
                            paneID: item.pane.paneID,
                            newName: trimmed
                        )
                        if self.appState.hiddenStore.customName(for: item.key) != nil {
                            try? self.appState.setCustomName(nil, for: item.key, persist: true)
                        }
                        if self.siligoClient.isConfigured, let match = self.appState.siligoMatches[item.key] {
                            var updatedMatch = match
                            updatedMatch.shortTitle = trimmed
                            var matches = self.appState.siligoMatches
                            matches[item.key] = updatedMatch
                            self.appState.updateSiliGoMatches(matches)
                            let client = self.siligoClient
                            let sessionID = match.sessionID
                            Task.detached(priority: .utility) {
                                try? await client.renameSession(sessionID: sessionID, newName: trimmed)
                            }
                        }
                        self.sidebarNav.sync(with: self.appState.projection)
                        self.tabPool.syncSnapshots(self.appState.snapshots, hiddenStore: self.appState.hiddenStore)
                        self.dismissOverlay()
                        self.refreshAllChrome()
                        await self.appState.refreshNow()
                    } catch {
                        model?.isSubmitting = false
                        model?.errorMessage = error.localizedDescription
                    }
                }
            }

        case let .renameSession(host, oldName, isAxon):
            guard !trimmed.isEmpty else {
                model.errorMessage = L10n.s("名称不能为空", "Enter a name")
                return
            }
            model.isSubmitting = true
            Task { @MainActor [weak self, weak model] in
                guard let self else { return }
                do {
                    if isAxon, let axonClient = self.appState.axonClient {
                        let axonHostID = self.appState.resolveAxonHostID(for: host) ?? host.id
                        var resolvedSessionID = await axonClient.resolveSessionID(hostID: axonHostID, sessionName: oldName)
                        if resolvedSessionID == nil {
                            for snap in self.appState.axonSnapshots where snap.host.id == axonHostID {
                                if let item = snap.items.first(where: { $0.pane.session == oldName && !$0.pane.sessionID.isEmpty }) {
                                    resolvedSessionID = item.pane.sessionID
                                    break
                                }
                            }
                        }
                        guard let sessionID = resolvedSessionID else {
                            throw AxonTransportError.httpStatus(code: 404, body: "Axon session not found: \(oldName)")
                        }
                        try await axonClient.renameSession(hostID: axonHostID, sessionID: sessionID, newName: trimmed)
                    } else {
                        try await self.appState.discoveryEngine.renameSession(
                            host: host,
                            oldName: oldName,
                            newName: trimmed
                        )
                    }
                    self.sidebarNav.sync(with: self.appState.projection)
                    self.tabPool.syncSnapshots(self.appState.snapshots, hiddenStore: self.appState.hiddenStore)
                    self.dismissOverlay()
                    self.refreshAllChrome()
                    await self.appState.refreshNow()
                } catch {
                    model?.isSubmitting = false
                    model?.errorMessage = isAxon
                        ? AxonControlClient.extractServerErrorMessage(from: error)
                        : error.localizedDescription
                }
            }

        case let .renameWindow(item, host):
            guard !trimmed.isEmpty else {
                model.errorMessage = L10n.s("名称不能为空", "Enter a name")
                return
            }
            model.isSubmitting = true
            Task { @MainActor [weak self, weak model] in
                guard let self else { return }
                do {
                    if item.isAxonBacked, let axonClient = self.appState.axonClient {
                        try await axonClient.patchPane(paneKey: item.key, windowName: trimmed)
                    } else {
                        try await self.appState.discoveryEngine.renameWindow(
                            host: host,
                            paneID: item.pane.paneID,
                            newName: trimmed
                        )
                    }
                    self.dismissOverlay()
                    await self.appState.refreshNow()
                } catch {
                    model?.isSubmitting = false
                    model?.errorMessage = item.isAxonBacked
                        ? AxonControlClient.extractServerErrorMessage(from: error)
                        : error.localizedDescription
                }
            }

        case let .newWindow(host, sessionName, cwd, isAxon):
            let finalWindow = trimmed.isEmpty ? "shell" : trimmed
            model.isSubmitting = true
            Task { @MainActor [weak self, weak model] in
                guard let self else { return }
                do {
                    let createdKey: String
                    if isAxon, let axonClient = self.appState.axonClient {
                        let axonHostID = self.appState.resolveAxonHostID(for: host) ?? host.id
                        guard let sessionID = await axonClient.resolveSessionID(hostID: axonHostID, sessionName: sessionName) else {
                            throw AxonTransportError.httpStatus(code: 404, body: "Axon session not found: \(sessionName)")
                        }
                        let created = try await axonClient.createWindow(
                            hostID: axonHostID,
                            sessionID: sessionID,
                            name: finalWindow,
                            cwd: cwd.isEmpty ? nil : cwd
                        )
                        createdKey = created.paneKey
                    } else {
                        let createdPane = try await self.appState.discoveryEngine.createWindow(
                            host: host,
                            sessionName: sessionName,
                            windowName: finalWindow,
                            cwd: cwd
                        )
                        createdKey = "\(host.id):\(createdPane.paneID)"
                    }
                    self.clearOverlayState()
                    if isAxon {
                        await self.appState.syncAxonProjectionFromClient()
                    } else {
                        await self.appState.refreshNow()
                    }
                    self.revealCreatedItem(key: createdKey)
                    if let createdItem = self.sidebarNav.selectItem(key: createdKey, appState: self.appState, persist: true)
                        ?? self.appState.projection.allItems.first(where: { $0.key == createdKey })
                    {
                        self.handleSidebarCommand(.commitAndFocus(createdItem))
                    } else {
                        self.focusSidebar()
                    }
                } catch {
                    model?.isSubmitting = false
                    model?.errorMessage = isAxon
                        ? AxonControlClient.extractServerErrorMessage(from: error)
                        : error.localizedDescription
                }
            }

        case let .newSession(host, _, _):
            let finalSession = trimmed.isEmpty ? "work" : trimmed
            let useAxon = model.selectedBackend == .axon
            model.isSubmitting = true
            Task { @MainActor [weak self, weak model] in
                guard let self else { return }
                do {
                    let createdKey: String
                    if useAxon, let axonClient = self.appState.axonClient {
                        let axonHostID = self.appState.resolveAxonHostID(for: host) ?? host.id
                        let created = try await axonClient.createSession(
                            hostID: axonHostID,
                            name: finalSession,
                            windowName: "shell"
                        )
                        createdKey = created.paneKey
                    } else {
                        let createdPane = try await self.appState.discoveryEngine.createSession(
                            host: host,
                            sessionName: finalSession,
                            windowName: "shell"
                        )
                        createdKey = "\(host.id):\(createdPane.paneID)"
                    }
                    self.clearOverlayState()
                    if useAxon {
                        await self.appState.syncAxonProjectionFromClient()
                    } else {
                        await self.appState.refreshNow()
                    }
                    self.revealCreatedItem(key: createdKey)
                    if let createdItem = self.sidebarNav.selectItem(key: createdKey, appState: self.appState, persist: true)
                        ?? self.appState.projection.allItems.first(where: { $0.key == createdKey })
                    {
                        self.handleSidebarCommand(.commitAndFocus(createdItem))
                    } else {
                        self.focusSidebar()
                    }
                } catch {
                    model?.isSubmitting = false
                    model?.errorMessage = useAxon
                        ? AxonControlClient.extractServerErrorMessage(from: error)
                        : error.localizedDescription
                }
            }
        }
    }

    public func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        window?.makeKeyAndOrderFront(nil)
    }

    public func activateAndSelectItem(key: String) {
        activateItemFromNotification(key: key)
    }

    public func openNewTab() {
        clearOverlayState()
        guard let axonClient = appState.axonClient,
              let localHostID = appState.resolveLocalAxonHostID()
        else {
            stageViewController.newLocalTab()
            focusTerminal()
            return
        }
        Task { @MainActor [weak self, axonClient] in
            guard let self else { return }
            do {
                let created: AxonSpawnedPaneResponse
                if let sessionID = await axonClient.resolveSessionID(
                    hostID: localHostID,
                    sessionName: AppState.defaultAxonTabSessionName
                ) {
                    created = try await axonClient.createWindow(
                        hostID: localHostID,
                        sessionID: sessionID,
                        name: nil,
                        command: nil,
                        cwd: nil
                    )
                } else {
                    created = try await axonClient.createSession(
                        hostID: localHostID,
                        name: AppState.defaultAxonTabSessionName,
                        windowName: nil,
                        command: nil,
                        cwd: nil
                    )
                }
                await self.appState.syncAxonProjectionFromClient()
                if let createdItem = self.sidebarNav.selectItem(key: created.paneKey, appState: self.appState, persist: true)
                    ?? self.appState.projection.allItems.first(where: { $0.key == created.paneKey })
                {
                    self.handleSidebarCommand(.commitAndFocus(createdItem))
                } else {
                    self.focusSidebar()
                }
            } catch {
                self.stageViewController.newLocalTab()
                self.focusTerminal()
            }
        }
    }

    func markItemReadFromSidebar(_ item: AgentItem) {
        guard item.needsAttention || item.unreadDone else { return }
        if focusZone == .sidebar { handleSidebarCommand(sidebarNav.moveOffReadItem(key: item.key)) }
        appState.endPause(of: item.key)
        notices.opened([item.key])
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.appState.markRead(key: item.key)
            self.sidebarNav.sync(with: self.appState.projection)
            self.refreshAllChrome()
        }
    }

    public func toggleNotificationsMuted() {
        appState.toggleNotificationsMuted()
        refreshAllChrome()
    }

    public func openDispatchGraph(rootKey: String? = nil) {
        if case .dispatchGraph = activeOverlay, rootKey == nil {
            dismissOverlay()
            return
        }
        let model = DispatchGraphModel(
            allItems: appState.projection.allItems,
            dispatches: appState.dispatchEdges,
            focusKey: rootKey ?? tabPool.focusedItemKey,
            scopeToFocus: rootKey != nil
        )
        presentOverlay(.dispatchGraph(model))
        refreshDispatchGraph(model: model)
    }

    private func refreshDispatchGraph(model: DispatchGraphModel) {
        guard let axonClient = appState.axonClient else { return }
        model.isLoading = true
        model.errorMessage = nil
        Task { @MainActor [weak self, weak model] in
            do {
                let edges = try await axonClient.fetchDispatches(activeOnly: false, limit: 200)
                guard let self, let model else { return }
                self.appState.applyAxonDispatches(edges)
                model.update(items: self.appState.projection.allItems, dispatches: edges)
                model.isLoading = false
            } catch {
                guard let model else { return }
                model.isLoading = false
                model.errorMessage = AxonControlClient.extractServerErrorMessage(from: error)
            }
        }
    }

    private func jumpFromDispatchGraph(key: String) {
        clearOverlayState()
        if let item = sidebarNav.selectItem(key: key, appState: appState, persist: true) {
            handleSidebarCommand(.commitAndFocus(item))
        }
    }

    private func pullSplitFromDispatchGraph(key: String) {
        guard let item = appState.projection.allItems.first(where: { $0.key == key }) else {
            return
        }
        if tabPool.activeTab != nil, !item.isWorker {
            confirmPullPane(item, position: .right)
        } else {
            jumpFromDispatchGraph(key: key)
        }
    }

    private func activateItemFromNotification(key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        clearOverlayState()

        if let found = sidebarNav.selectItem(key: trimmed, appState: appState, persist: true) {
            if sidebarNav.selectedItem?.key != found.key {
                if !appState.hostFilter.isEmpty {
                    appState.hostFilter = ""
                }
                if appState.filter != .all {
                    appState.filter = .all
                }
                if found.isChild(in: appState.projection.parentKeys) && !found.isWaitingForConfirmation {
                    appState.showChildAgents = true
                }
                _ = sidebarNav.selectItem(key: found.key, appState: appState, persist: true)
            }
            handleSidebarCommand(.commitAndFocus(found))
            refreshAllChrome()
            return
        }

        if appState.projection.allItems.isEmpty {
            pendingNotificationItemKey = trimmed
        }
    }

    private func targetItemForOps() -> AgentItem? {
        if focusZone == .sidebar {
            return sidebarNav.selectedItem
        }
        if let selected = sidebarNav.selectedItem {
            return selected
        }
        return tabPool.activeTab?.item
    }

    private func resolveHostConfig(for item: AgentItem) -> HostConfig {
        appState.resolveHostConfig(hostID: appState.canonicalHostID(for: item.pane.hostID)) ?? item.pane.hostConfig
    }

    // MARK: - Action Dispatch

    func handleFocusAction(_ action: FocusAction) {
        switch action {
        // Global hotkeys
        case .focusSidebar:
            focusSidebar()
        case .toggleSidebarTerminalFocus:
            toggleSidebarTerminalFocus()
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
            openNewTab()
        case .closeCurrentPaneOrTab:
            if activeOverlay != nil {
                dismissOverlay()
                break
            }
            clearOverlayState()
            closeFocusedPaneOrTab()
        case .previousTab:
            clearOverlayState()
            stageViewController.selectPreviousTab()
            syncSidebarSelectionToActiveTab()
            refreshAllChrome()
        case .nextTab:
            clearOverlayState()
            stageViewController.selectNextTab()
            syncSidebarSelectionToActiveTab()
            refreshAllChrome()
        case let .selectTab(index):
            guard index >= 0, index < tabPool.tabs.count else { break }
            clearOverlayState()
            stageViewController.selectTab(at: index, focusTerminal: false)
            syncSidebarSelectionToActiveTab()
            focusTerminal()
        case .splitHorizontal:
            performSplit(axis: .horizontal)
        case .splitVertical:
            performSplit(axis: .vertical)
        case .focusSplitLeft:
            focusSplit(direction: .left)
        case .focusSplitDown:
            focusSplit(direction: .down)
        case .focusSplitUp:
            focusSplit(direction: .up)
        case .focusSplitRight:
            focusSplit(direction: .right)
        case .closeSplitPane:
            closeActiveSplitPane()
        case .toggleSplitZoom:
            toggleActiveSplitZoom()
        case .pullPane:
            openPullPaneOverlay()
        case .undockSplitPane:
            moveActivePaneOut()
        case .nextAgent:
            moveToAgent(forward: true)
        case .previousAgent:
            moveToAgent(forward: false)
        case .lastAgent:
            openLastAgent()
        case .openSearchPalette:
            openSearchPalette()
        case .openGlobalSearch:
            openGlobalSearch()
        case .openSessionHistory:
            openSessionHistory()
        case .openAttentionQueue:
            toggleAttentionQueue()
        case .openDispatchGraph:
            openDispatchGraph(rootKey: nil)
        case .openDocument:
            openDocumentPicker()
        case .openSettings:
            openSettings()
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
        case .sidebarMarkReadOrToggleCollapse:
            if let row = sidebarNav.selectedRow {
                switch row {
                case .host, .session:
                    handleSidebarCommand(sidebarNav.handleToggleCollapse(appState: appState))
                case let .pinnedItem(p),
                     let .activeItem(p),
                     let .treeItem(p, _, _),
                     let .statusItem(p):
                    markItemReadFromSidebar(p.item)
                }
            }
        case .sidebarLeft:
            handleSidebarCommand(sidebarNav.handleLeftArrow(appState: appState))
        case .sidebarToggleCollapseAll:
            handleSidebarCommand(sidebarNav.handleToggleCollapseAll(appState: appState))
        case .sidebarToggleChildren:
            handleSidebarCommand(sidebarNav.handleToggleChildren(appState: appState))
        case .sidebarTogglePin:
            handleSidebarCommand(sidebarNav.handleTogglePin(appState: appState))
        case .sidebarTogglePersist:
            if let item = sidebarNav.selectedItem {
                togglePersist(for: item)
            }
        case .toggleActivePersist:
            if let item = resolveActiveItemForPersist() {
                togglePersist(for: item)
            }
        case .toggleActiveSleep:
            toggleSleep()
        case .copyActivePaneID:
            copyActiveOrSelectedPaneID()
        case .enterCopyMode:
            enterCopyMode()
        case .pickText:
            pickText()
        case .toggleQuickTerminal:
            quickTerminal.toggle()
        case .toggleVoice:
            voice?.toggle(byKey: true)
        case .pageUp:
            scrollActivePane(up: true)
        case .pageDown:
            scrollActivePane(up: false)
        case .sidebarCopyPaneID:
            copySelectedSidebarID()
        case .sidebarOpenDispatchGraph:
            openDispatchGraph(rootKey: sidebarNav.selectedItem?.key)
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
        case .sidebarFilterTodo:
            handleSidebarCommand(sidebarNav.applyFilter(.todo, appState: appState))
        case .sidebarFilterWorking:
            handleSidebarCommand(sidebarNav.applyFilter(.working, appState: appState))
        case .sidebarCycleHostFilter:
            handleSidebarCommand(sidebarNav.cycleHostFilter(appState: appState))
        case .sidebarToggleGrouping:
            handleSidebarCommand(sidebarNav.toggleGrouping(appState: appState))
        case .sidebarOpenSearch:
            openSearchPalette()
        case .sidebarHideOrUnhide:
            let before = Set(appState.hiddenStore.listRules())
            handleSidebarCommand(sidebarNav.handleHideOrUnhide(appState: appState))
            let added = appState.hiddenStore.listRules().filter { !before.contains($0) }
            if !added.isEmpty {
                showNote(
                    title: L10n.s("已隐藏，按 u 撤销", "Hidden. Press u to undo"),
                    body: added.map(\.value).joined(separator: ", ")
                )
            }
        case .sidebarUndoHide:
            handleSidebarCommand(sidebarNav.handleUndoHide(appState: appState))
        case .sidebarTogglePeekHidden:
            handleSidebarCommand(sidebarNav.handleTogglePeekHidden(appState: appState))
        case .sidebarOpenHiddenManager:
            let ctx = HiddenQuickAddContext.from(row: sidebarNav.selectedRow)
            presentOverlay(.hiddenManager(HiddenManagerModel(store: appState.hiddenStore, quickAddContext: ctx)))
        case .sidebarRenameDisplayName:
            openRenameDisplayNamePrompt()
        case .sidebarRenameWindow:
            openRenameWindowPrompt()
        case .sidebarNewWindow:
            openNewWindowPrompt()
        case .sidebarNewSession:
            openNewSessionPrompt()
        case .sidebarNewAgent:
            openAgentLauncher()
        case .sidebarSendEscape:
            if let item = targetItemForOps() {
                if item.isAxonBacked, let axonClient = appState.axonClient {
                    let paneKey = item.key
                    Task {
                        try? await axonClient.interruptPane(paneKey: paneKey, kind: .esc)
                    }
                } else {
                    let host = resolveHostConfig(for: item)
                    let paneID = item.pane.paneID
                    Task { @MainActor [weak self] in
                        try? await self?.appState.discoveryEngine.sendEscape(host: host, paneID: paneID)
                    }
                }
            }
        case .sidebarKillPane:
            openKillConfirmForSelection()
        case .sidebarToggleMute:
            appState.toggleNotificationsMuted()
            refreshSidebar()
        case .sidebarToggleHelp:
            if case .help = activeOverlay {
                dismissOverlay()
            } else {
                presentOverlay(.help)
            }
        case .sidebarOpenThemePicker:
            openThemePicker()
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

        // Overlay actions
        case .overlayDismiss:
            switch activeOverlay {
            case let .agentLauncher(model) where model.deletingID != nil: model.deletingID = nil
            case let .templateStart(model): returnToLauncher(model.launcher)
            case let .templateForm(model): returnToLauncher(model.launcher)
            default: dismissOverlay()
            }
        case .overlayAlternative:
            switch activeOverlay {
            case .search, .globalSearch: insertIDInSearch()
            case .pickText: performInPicker(action)
            case let .documents(model):
                if let entry = model.selected { open(entry, here: true) }
            case let .sessionHistory(model):
                if let session = model.sessionForKey() { jumpToLiveHistorySession(session, model: model) }
            default: break
            }
        case .overlayNextChoice, .overlayPreviousChoice:
            let offset = action == .overlayNextChoice ? 1 : -1
            switch activeOverlay {
            case let .search(model): model.moveFilter(by: offset)
            case let .globalSearch(model): model.moveScope(by: offset)
            case let .sessionHistory(model): model.moveProvider(by: offset)
            case let .pullPane(model): model.movePosition(by: offset)
            case .pickText: performInPicker(action)
            default: break
            }
        case .overlayConfirm:
            guard let activeOverlay else { break }
            switch activeOverlay {
            case let .search(model):
                if let item = model.itemForKey() {
                    commitSearchItem(item)
                }
            case let .globalSearch(model):
                if let hit = model.hitForKey() {
                    commitGlobalSearchHit(hit, model: model)
                }
            case let .sessionHistory(model):
                if let session = model.sessionForKey() {
                    resumeHistorySession(session, model: model)
                }
            case let .pullPane(model):
                if let item = model.itemForKey() {
                    confirmPullPane(item, position: model.position)
                }
            case let .documents(model):
                if let entry = model.selected { open(entry) }
            case .pickText:
                performInPicker(action)
            case let .movePane(model):
                if let destination = model.selectedDestination() {
                    confirmMovePane(destination, source: model.source)
                }
            case let .attentionQueue(model):
                if let item = model.selectedItem() {
                    commitSearchItem(item)
                }
            case let .dispatchGraph(model):
                if let node = model.selectedNode, node.isLive {
                    jumpFromDispatchGraph(key: node.id)
                }
            case let .agentLauncher(model):
                if model.deletingID != nil {
                    model.deletingID = nil
                } else if let entry = model.entry(at: model.selectedIndex) {
                    launch(entry, from: model)
                }
            case let .templateStart(model):
                confirmTemplateStart(model)
            case let .templateForm(model):
                saveTemplate(model)
            case let .killConfirm(model):
                executeKillConfirm(model)
            case let .textPrompt(model):
                executeTextPrompt(model)
            case let .themePicker(model):
                applyThemePicker(model)
            case .hiddenManager, .help, .imageViewer, .workerSteps:
                break
            }
        case let .overlaySelectIndex(index):
            guard let activeOverlay else { break }
            switch activeOverlay {
            case let .attentionQueue(model):
                if let item = model.item(at: index) {
                    commitSearchItem(item)
                }
            case let .agentLauncher(model):
                if let entry = model.entry(at: index) {
                    launch(entry, from: model)
                }
            default:
                break
            }
        case .overlayNewTemplate:
            if case let .agentLauncher(model) = activeOverlay { openTemplateForm(nil, launcher: model) }
        case .overlayEditTemplate:
            if case let .agentLauncher(model) = activeOverlay, let template = model.selectedTemplate {
                openTemplateForm(template, launcher: model)
            }
        case .overlayDeleteTemplate:
            if case let .agentLauncher(model) = activeOverlay, let template = model.selectedTemplate {
                deleteTemplate(template, launcher: model, isConfirmed: false)
            }
        case .overlayNextField, .overlayPreviousField:
            let offset = action == .overlayNextField ? 1 : -1
            if case let .templateStart(model) = activeOverlay {
                model.moveFocus(by: offset)
            } else if case let .templateForm(model) = activeOverlay {
                model.moveFocus(by: offset)
                // At once, as the next key can come before the view has changed.
                formFieldChanged(model)
            }
        case .overlayMoveUp:
            guard let activeOverlay else { break }
            switch activeOverlay {
            case let .search(model):
                model.moveUp()
            case let .globalSearch(model):
                model.moveUp()
            case let .sessionHistory(model):
                model.moveUp()
            case let .pullPane(model):
                model.moveUp()
            case let .documents(model):
                model.move(by: -1)
            case .pickText:
                performInPicker(action)
            case let .movePane(model):
                model.moveUp()
            case let .attentionQueue(model):
                model.moveUp()
            case let .dispatchGraph(model):
                model.moveSelection(dx: 0, dy: -1)
            case let .agentLauncher(model):
                model.moveUp()
            case let .hiddenManager(model):
                model.moveUp()
            case let .themePicker(model):
                model.moveUp()
            case let .workerSteps(model):
                model.move(by: -3)
            case let .imageViewer(model):
                if model.viewer?.scroll(-1) != true { model.move(by: -1) }
            case .killConfirm, .textPrompt, .templateStart, .templateForm, .help:
                break
            }
        case .overlayMoveDown:
            guard let activeOverlay else { break }
            switch activeOverlay {
            case let .search(model):
                model.moveDown()
            case let .globalSearch(model):
                model.moveDown()
            case let .sessionHistory(model):
                model.moveDown()
            case let .pullPane(model):
                model.moveDown()
            case let .documents(model):
                model.move(by: 1)
            case .pickText:
                performInPicker(action)
            case let .movePane(model):
                model.moveDown()
            case let .attentionQueue(model):
                model.moveDown()
            case let .dispatchGraph(model):
                model.moveSelection(dx: 0, dy: 1)
            case let .agentLauncher(model):
                model.moveDown()
            case let .hiddenManager(model):
                model.moveDown()
            case let .themePicker(model):
                model.moveDown()
            case let .workerSteps(model):
                model.move(by: 3)
            case let .imageViewer(model):
                if model.viewer?.scroll(1) != true { model.move(by: 1) }
            case .killConfirm, .textPrompt, .templateStart, .templateForm, .help:
                break
            }
        case .overlayPreviewDown, .overlayPreviewUp:
            if case let .globalSearch(model) = activeOverlay {
                model.preview.scroller.moveHalfPage(action == .overlayPreviewDown ? 1 : -1)
            }
        case .overlayMoveLeft:
            if case let .themePicker(model) = activeOverlay {
                model.moveLeft()
            } else if case let .templateForm(model) = activeOverlay {
                model.movePlace(by: -1)
            } else if case let .dispatchGraph(model) = activeOverlay {
                model.moveSelection(dx: -1, dy: 0)
            } else if case let .imageViewer(model) = activeOverlay {
                model.move(by: -1)
            }
        case .overlayMoveRight:
            if case let .themePicker(model) = activeOverlay {
                model.moveRight()
            } else if case let .templateForm(model) = activeOverlay {
                model.movePlace(by: 1)
            } else if case let .dispatchGraph(model) = activeOverlay {
                model.moveSelection(dx: 1, dy: 0)
            } else if case let .imageViewer(model) = activeOverlay {
                model.move(by: 1)
            }
        case .overlayCopyImage:
            copyViewedImage()
        case .overlaySaveImage:
            saveViewedImage()
        case let .overlayZoomImage(step):
            appState.paneImages.viewer?.zoom(step)
        case .overlayPullSplit:
            if case let .dispatchGraph(model) = activeOverlay,
               let node = model.selectedNode,
               node.isLive
            {
                pullSplitFromDispatchGraph(key: node.id)
            }
        case .overlayRefresh:
            if case let .dispatchGraph(model) = activeOverlay {
                refreshDispatchGraph(model: model)
            }
        case .overlayThemeSearch:
            if case let .themePicker(model) = activeOverlay {
                model.enterSearchMode()
                syncOverlayFocusZone()
                renderActiveOverlay()
                refreshSidebar()
            }
        case .overlayThemeToggleSearch:
            if case let .themePicker(model) = activeOverlay {
                toggleThemePickerSearch(model)
            }
        case .overlayThemeSwitchScope:
            if case let .themePicker(model) = activeOverlay { switchThemeScope(model) }
        case .overlayToggleProcesses:
            if case let .killConfirm(model) = activeOverlay { model.toggleProcesses() }
        case .overlayToggleSessionBackend:
            if case let .textPrompt(model) = activeOverlay {
                model.toggleBackend()
            }
        case let .overlayDockDirection(position):
            if case let .pullPane(model) = activeOverlay,
               let item = model.itemForKey()
            {
                confirmPullPane(item, position: position)
            }
        case .overlayHiddenDelete:
            if case let .hiddenManager(model) = activeOverlay {
                if model.deleteSelected(in: appState, persist: true) {
                    sidebarNav.sync(with: appState.projection)
                    refreshAllChrome()
                }
            }
        case let .overlayHiddenAddRule(kind):
            if case let .hiddenManager(model) = activeOverlay {
                if model.quickAdd(kind, in: appState, persist: true) {
                    sidebarNav.sync(with: appState.projection)
                    refreshAllChrome()
                }
            }
        case .overlayHiddenClearAll:
            if case let .hiddenManager(model) = activeOverlay {
                model.clearAll(in: appState, persist: true)
                sidebarNav.sync(with: appState.projection)
                refreshAllChrome()
            }
        }
    }

    /// Works from everywhere: the terminal keeps the focus and shows the next window, an open list moves on.
    func moveToAgent(forward: Bool) {
        if case .overlay = focusZone {
            handleFocusAction(forward ? .overlayMoveDown : .overlayMoveUp)
            return
        }
        let command = sidebarNav.moveToAgent(forward: forward)
        guard focusZone == .terminal, case let .preview(item) = command else {
            handleSidebarCommand(command)
            return
        }
        steppedKey = item.key
        // At once: until the window is shown, the sidebar would go back to the one that is.
        appState.cancelPendingPreview()
        appState.selectedKey = item.key
        stageViewController.previewTmuxItem(item)
        if syncAxonLayoutsIfNeeded() {
            stageViewController.refreshUI()
        }
        focusTerminal()
        refreshAllChrome()
    }

    private func noteOpened(_ key: String?) {
        notices.opened(notices.keysInView())
        if let key, key != steppedKey { steppedKey = nil }
        guard appState.noteOpened(key, inPassing: key == steppedKey), appState.groupingMode == .byStatus else { return }
        sidebarNav.sync(with: appState.projection)
        refreshSidebar()
    }

    /// Opens the agent that was open before the one on screen, so that the next time leads back.
    func openLastAgent() {
        // Someone is typing. That would be lost, and so would what the input method has not committed yet.
        if case let .overlay(kind) = focusZone, kind.isTextInput { return }
        if focusZone == .terminal { stageViewController.noteOpenedItem() }
        for key in tabPool.openedItemKeys where key != activeTabSelectionKey {
            guard var item = appState.snapshots.lazy.filter(\.online).flatMap(\.items).first(where: { $0.key == key }),
                  !appState.hiddenState(of: item).hidden
            else { continue }
            item.displayName = appState.resolvedDisplayName(for: item)
            clearOverlayState()
            handleSidebarCommand(.commitAndFocus(item))
            refreshAllChrome()
            return
        }
    }

    /// Selects the row first: an agent can have another one, and the cursor would go there.
    func openFromRow(_ item: AgentItem, rowID: String) {
        sidebarNav.selectRow(id: rowID, clicked: true)
        handleSidebarCommand(.commitAndFocus(item))
    }

    /// Shows the agent at once. Only the cursor keys pass by rows that nobody wants to see.
    func selectClickedRow(_ rowID: String) {
        if focusZone != .sidebar {
            focusSidebar()
        }
        handleSidebarCommand(sidebarNav.selectRow(id: rowID, clicked: true), previewDelayMs: 0)
    }

    private func handleSidebarCommand(_ command: SidebarNavigationCommand, previewDelayMs: Int? = nil) {
        switch command {
        case .none:
            break
        case let .preview(item) where item.isWorker:
            appState.cancelPendingPreview()
            appState.selectedKey = item.key
            refreshSidebar()
        case let .commitAndFocus(item) where item.isWorker, let .openInBackground(item) where item.isWorker:
            openWorkerSteps(item)
        case let .preview(item):
            appState.schedulePreview(for: item, debounceOverrideMs: previewDelayMs)
            refreshSidebar()
        case let .commitAndFocus(item):
            steppedKey = nil
            appState.cancelPendingPreview()
            appState.activeKey = item.key
            appState.selectedKey = item.key
            Task { @MainActor [weak self] in
                await self?.appState.markRead(key: item.key)
            }
            stageViewController.commitTmuxItem(item, activate: true, focusTerminal: false)
            if syncAxonLayoutsIfNeeded() {
                stageViewController.refreshUI()
            }
            stageViewController.attentionCount = appState.projection.attentionCount
            focusTerminal()
            tabPool.wake(item.key)
        case let .openInBackground(item):
            stageViewController.commitTmuxItem(item, activate: false, focusTerminal: false)
            if syncAxonLayoutsIfNeeded() {
                stageViewController.refreshUI()
            }
            refreshAllChrome()
        case .selected:
            appState.cancelPendingPreview()
            refreshSidebar()
        case .stateChanged:
            appState.cancelPendingPreview()
            refreshAllChrome()
        }
    }

    private func syncTabs(with snapshots: [HostSnapshot]) -> (closed: Bool, moved: Bool) {
        let closed = tabPool.syncSnapshots(snapshots, hiddenStore: appState.hiddenStore)
        themeRegistry.tabThemes.forget(where: appState.isClosed)
        return (closed, syncAxonLayoutsIfNeeded())
    }

    private func showSyncedTabs(closed: Bool, moved: Bool) {
        if closed || moved { stageViewController.refreshUI() }
        guard closed, focusZone == .terminal else { return }
        if tabPool.activeTab == nil { focusSidebar() } else { stageViewController.focusActiveTerminal() }
    }

    @discardableResult
    private func syncAxonLayoutsIfNeeded() -> Bool {
        guard !appState.axonWindowsByKey.isEmpty else { return false }
        var byKey: [String: AgentItem] = [:]
        for snap in appState.snapshots {
            for item in snap.items {
                byKey[item.key] = item
            }
        }
        return tabPool.syncAxonWindowLayouts(appState.axonWindowsByKey, allItemsByKey: byKey)
    }

    // MARK: - Chrome Refresh

    private func refreshAllChrome() {
        tellShownPanes()
        stageViewController.axonNotice = appState.axonNotice
        let projection = appState.projection
        stageViewController.attentionCount = projection.attentionCount
        stageViewController.refreshTabBar()
        refreshSidebar()
        let statusSummary = StatusBarController.makeSummary(
            from: projection,
            hiddenStore: appState.hiddenStore,
            isMuted: appState.notificationsMuted,
            hideChildAgents: !appState.showChildAgents
        )
        if statusSummary != lastEmittedStatusSummary {
            lastEmittedStatusSummary = statusSummary
            onStatusSummaryChanged?(statusSummary)
        }
    }

    private func refreshSidebar() {
        // Splitting moves the focus without selecting a row, and the row of a new pane can appear later.
        // So follow the focused pane on every refresh, not only when the user switches panes.
        if focusZone == .terminal, let key = activeTabSelectionKey {
            sidebarNav.selectItem(key: key)
        }
        if focusZone == .sidebar { sidebarNav.settleOnSelection() }
        let nextPalette = themeRegistry.activePalette
        if sidebarChromeState.palette != nextPalette {
            sidebarChromeState.palette = nextPalette
        }
        if sidebarChromeState.focusZone != focusZone {
            sidebarChromeState.focusZone = focusZone
        }
        if (sidebarChromeState.sidebarWidth >= 245) != (sidebarWidth >= 245) {
            sidebarChromeState.sidebarWidth = sidebarWidth
        }
        sidebarVC.installIfNeeded(sidebarView: makeSidebarView())
    }

    private func makeSidebarView() -> SidebarView {
        SidebarView(
            appState: appState,
            navModel: sidebarNav,
            chromeState: sidebarChromeState,
            onSelectRow: { [weak self] rowID in self?.selectClickedRow(rowID) },
            onCommitItem: { [weak self] item, rowID in self?.openFromRow(item, rowID: rowID) },
            onToggleHost: { [weak self] hostID in
                guard let self else { return }
                if self.focusZone != .sidebar {
                    self.focusSidebar()
                }
                _ = try? self.appState.toggleHostCollapsed(hostID: hostID)
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
            },
            onToggleSession: { [weak self] sessionID in
                guard let self else { return }
                if self.focusZone != .sidebar {
                    self.focusSidebar()
                }
                _ = try? self.appState.toggleSessionCollapsed(hostSession: sessionID)
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
            },
            onFocusSidebar: { [weak self] in
                self?.focusSidebar()
            },
            onFilterChange: { [weak self] filter in
                guard let self else { return }
                if self.focusZone != .sidebar {
                    self.focusSidebar()
                }
                self.handleSidebarCommand(self.sidebarNav.applyFilter(filter, appState: self.appState))
            },
            onBackendFilterChange: { [weak self] backend in
                guard let self else { return }
                if self.focusZone != .sidebar {
                    self.focusSidebar()
                }
                self.appState.backendFilter = backend
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
            },
            onToggleBareShells: { [weak self] in
                guard let self else { return }
                if self.focusZone != .sidebar {
                    self.focusSidebar()
                }
                self.handleSidebarCommand(self.sidebarNav.toggleBareShells(appState: self.appState))
            },
            onCycleHostFilter: { [weak self] in
                guard let self else { return }
                if self.focusZone != .sidebar {
                    self.focusSidebar()
                }
                self.handleSidebarCommand(self.sidebarNav.cycleHostFilter(appState: self.appState))
            },
            onTogglePeekHidden: { [weak self] in
                guard let self else { return }
                self.handleSidebarCommand(self.sidebarNav.handleTogglePeekHidden(appState: self.appState))
            },
            onToggleMute: { [weak self] in
                guard let self else { return }
                self.appState.toggleNotificationsMuted()
                self.refreshSidebar()
            },
            onOpenUpdates: { [weak self] in self?.openSettings(initialTab: .updates) },
            onOpenHelp: { [weak self] in
                guard let self else { return }
                self.presentOverlay(.help)
            },
            onOpenSearch: { [weak self] in
                self?.openSearchPalette()
            },
            onNewSessionForHost: { [weak self] host in
                guard let self else { return }
                self.presentOverlay(.textPrompt(self.makeNewSessionPromptModel(for: host)))
            },
            onNewWindowForSession: { [weak self] session in
                guard let self,
                      let host = self.appState.resolveHostConfig(hostID: session.hostID)
                else { return }
                self.openAgentLauncher(host: host, sessionName: session.name, cwd: "~", isAxon: session.isAxon)
            },
            onOpenAttentionQueue: { [weak self] in
                self?.toggleAttentionQueue()
            },
            onToggleShowChildAgents: { [weak self] in
                guard let self else { return }
                self.appState.showChildAgents.toggle()
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
            },
            onToggleChildren: { [weak self] key in
                guard let self else { return }
                self.handleSidebarCommand(self.sidebarNav.handleToggleChildren(appState: self.appState, key: key))
            },
            onOpenDispatchGraph: { [weak self] rootKey in
                self?.openDispatchGraph(rootKey: rootKey)
            },
            contextActions: SidebarContextActions(
                onOpenItemInBackground: { [weak self] item in
                    guard let self else { return }
                    self.handleSidebarCommand(.openInBackground(item))
                },
                onMarkItemRead: { [weak self] item in
                    self?.markItemReadFromSidebar(item)
                },
                onTogglePinItem: { [weak self] item in
                    guard let self else { return }
                    _ = try? self.appState.togglePinned(key: item.key, persist: true)
                    self.sidebarNav.sync(with: self.appState.projection)
                    self.refreshAllChrome()
                },
                onTogglePersistItem: { [weak self] item in
                    self?.togglePersist(for: item)
                },
                onSleepItem: { [weak self] item in
                    self?.sleepOrWake(item)
                },
                onRenameItem: { [weak self] item in
                    self?.presentOverlay(.textPrompt(TextPromptModel(kind: .renameAgent(item: item))))
                },
                onCopyItemID: { [weak self] item in
                    guard let self else { return }
                    let id = item.fullPaneID
                    let label = item.displayName.isEmpty ? item.pane.windowName : item.displayName
                    self.copyIDToPasteboard(id: id, label: label)
                },
                onToggleHideItem: { [weak self] item in
                    guard let self else { return }
                    if self.appState.hiddenStore.isItemHidden(item).0 {
                        if let rule = self.appState.hiddenStore.matchingRule(for: item) {
                            _ = try? self.appState.removeHiddenRule(rule, persist: true)
                        }
                    } else {
                        _ = try? self.appState.hidePane(key: item.key, persist: true)
                    }
                    self.sidebarNav.sync(with: self.appState.projection)
                    self.refreshAllChrome()
                },
                onKillItem: { [weak self] item in
                    self?.openKillConfirm(for: item)
                },
                onOpenDispatchGraph: { [weak self] item in
                    self?.openDispatchGraph(rootKey: item.key)
                },
                onRenameSession: { [weak self] session in
                    guard let self,
                          let host = self.appState.resolveHostConfig(hostID: session.hostID)
                    else { return }
                    self.presentOverlay(.textPrompt(TextPromptModel(
                        kind: .renameSession(host: host, oldName: session.name, isAxon: session.isAxon)
                    )))
                },
                onCopySessionID: { [weak self] session in
                    guard let self else { return }
                    let sid = session.items.first?.item.pane.sessionID.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let id = sid.isEmpty ? session.name : sid
                    self.copyIDToPasteboard(id: id, label: session.name)
                }
            )
        )
    }

    // MARK: - Helpers

    private func copyIDToPasteboard(id: String, label: String) {
        guard !id.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
        stageViewController.showNotificationToast(
            NotificationEvent(
                itemKey: "",
                title: L10n.s("已复制 ID", "Copied ID"),
                body: "\(label) · \(id)",
                reason: .unreadDone,
                paneID: id
            ),
            durationMs: 2200
        )
    }

    private func resolveActiveItemForPersist() -> AgentItem? {
        if focusZone == .sidebar {
            return sidebarNav.selectedItem
        }
        let candidateKey: String? = {
            guard let tab = tabPool.activeTab else { return nil }
            if tab.isDockedComposite, let slot = tab.focusedDockedSlot as? any TmuxSlotHandle {
                return slot.target.key
            }
            if let tree = tab.tmuxSplitTree, let slot = tab.tmuxPaneSlots[tree.focusedPaneID] {
                return slot.target.key
            }
            return tab.item?.key
        }()
        if let candidateKey {
            for snap in appState.snapshots {
                if let latest = snap.items.first(where: { $0.key == candidateKey }) {
                    return latest
                }
            }
        }
        return sidebarNav.selectedItem
    }

    private func latest(_ key: String) -> AgentItem? {
        appState.snapshots.lazy.compactMap { $0.items.first { $0.key == key } }.first
    }

    /// Nil where the split has only a plain shell, or none that Axon knows yet.
    private func itemInFocusedSplit() -> AgentItem? {
        guard let tab = tabPool.activeTab else { return nil }
        let slot = if tab.isDockedComposite { tab.focusedDockedSlot as? any TmuxSlotHandle }
        else if let tree = tab.tmuxSplitTree { tab.tmuxPaneSlots[tree.focusedPaneID] as (any TmuxSlotHandle)? }
        else { tabPool.activeSlot(for: tab) as? any TmuxSlotHandle }
        return (slot?.target.key).flatMap(latest)
    }

    func toggleSleep() {
        if let item = focusZone == .sidebar ? sidebarNav.selectedItem : itemInFocusedSplit() { sleepOrWake(item) }
    }

    /// For the menu, the button and the key.
    private func sleepOrWake(_ item: AgentItem) {
        guard let client = appState.axonClient, let item = latest(item.key), let change = SleepSwitch(item), change.isReady else { return }
        let wakes = change.wakes
        // The list tells a moment later than the answer how it is now.
        sleepRequests.run(item.key, until: { [weak self] in self?.latest(item.key)?.sleep != item.sleep }) { [weak self] in
            do {
                if wakes {
                    try await client.wake(paneKey: item.key)
                    return {}
                }
                self?.panesToSleep.insert(item.key)
                // The cat comes first, so that no key goes to a process that ends.
                self?.tabPool.cover(item.key, true)
                self?.tellShownPanes()
                defer {
                    self?.panesToSleep.remove(item.key)
                    self?.tellShownPanes()
                }
                try await client.putToSleep(paneKey: item.key)
                // Something else can have woken it at once. Then nobody would take the cat away.
                return { self?.tabPool.cover(item.key, false) }
            } catch {
                if !wakes { self?.tabPool.cover(item.key, false) }
                self?.stageViewController.showNotificationToast(
                    NotificationEvent(
                        itemKey: item.key,
                        title: wakes ? L10n.s("无法唤醒", "Cannot Wake Up") : L10n.s("现在不能休眠", "Cannot Sleep Now"),
                        body: AxonControlClient.sleepRefusal(error),
                        reason: .waiting,
                        paneID: item.pane.paneID
                    ),
                    durationMs: 3200
                )
                return nil
            }
        }
    }

    private let sleepRequests = SleepRequests()

    private func togglePersist(for item: AgentItem) {
        guard item.canPersist else {
            stageViewController.showNotificationToast(
                NotificationEvent(
                    itemKey: item.key,
                    title: L10n.s("不支持持久化", "Persistence Unavailable"),
                    body: L10n.s("仅 Axon Agent 窗格支持重启自动恢复", "Only Axon agent panes support reboot persistence"),
                    reason: .waiting,
                    paneID: item.pane.paneID
                ),
                durationMs: 2400
            )
            return
        }
        let label = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        let result = appState.togglePersisted(
            key: item.key,
            onSuccess: { [weak self] persisted in
                guard let self else { return }
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
                self.stageViewController.showNotificationToast(
                    NotificationEvent(
                        itemKey: item.key,
                        title: persisted
                            ? L10n.s("已开启持久化", "Persistence Enabled")
                            : L10n.s("已取消持久化", "Persistence Disabled"),
                        body: persisted
                            ? L10n.s("\(label) · 重启后自动恢复", "\(label) · auto-restores after reboot")
                            : label,
                        reason: .unreadDone,
                        paneID: item.pane.paneID
                    ),
                    durationMs: 2200
                )
            },
            onError: { [weak self] message in
                guard let self else { return }
                self.sidebarNav.sync(with: self.appState.projection)
                self.refreshAllChrome()
                self.stageViewController.showNotificationToast(
                    NotificationEvent(
                        itemKey: item.key,
                        title: L10n.s("持久化切换失败", "Failed to Update Persistence"),
                        body: message,
                        reason: .waiting,
                        paneID: item.pane.paneID
                    ),
                    durationMs: 3600
                )
            }
        )
        if result != nil {
            sidebarNav.sync(with: appState.projection)
            refreshAllChrome()
        }
    }

    private func copyActiveOrSelectedPaneID() {
        if isInSearch { return copyIDInSearch() }
        if focusZone == .sidebar {
            copySelectedSidebarID()
            return
        }
        if let info = tabPool.activeTab?.activePaneIDInfo {
            let label = tabPool.activeTab?.title ?? info.fullID
            copyIDToPasteboard(id: info.fullID, label: label)
            return
        }
        // Not while the pane in front has no ID yet: the user would get that of another one.
        if tabPool.activeTab.map({ $0.kind == .localNative && !$0.isDockedComposite }) ?? true, sidebarNav.selectedItem != nil {
            copySelectedSidebarID()
        }
    }

    private func copySelectedSidebarID() {
        let id: String
        let label: String
        if let item = sidebarNav.selectedItem {
            id = item.fullPaneID
            label = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        } else if case let .session(group) = sidebarNav.selectedRow {
            let sid = group.items.first?.item.pane.sessionID.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            id = sid.isEmpty ? group.name : sid
            label = group.name
        } else if case let .host(group) = sidebarNav.selectedRow {
            id = group.id
            label = group.host.effectiveLabel
        } else {
            return
        }
        copyIDToPasteboard(id: id, label: label)
    }

    private static func clampSidebarWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, minSidebarWidth), maxSidebarWidth)
    }

    private func observeEffectiveAppearance(on window: NSWindow) {
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self, weak window] _, _ in
            Task { @MainActor [weak self, weak window] in
                guard let self, self.themeRegistry.selection.isAdaptive || self.themeRegistry.tabThemes.isInUse else { return }
                // A window with a fixed theme does not follow the system, but a tab in it can.
                let appearance = (self.themeRegistry.selection.isAdaptive ? window?.effectiveAppearance : nil) ?? NSApp.effectiveAppearance
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                self.themeRegistry.updateSystemIsDark(isDark, applyingTo: self.terminalController)
                window?.backgroundColor = self.themeRegistry.activePalette.bgHeader.nsColor
                self.stageViewController.applyTheme()
                self.loadedQuickTerminal?.applyTheme()
                self.loadedDocuments?.applyTheme()
                self.renderActiveOverlay()
                self.refreshSidebar()
                self.onPaletteDidChange?(self.themeRegistry.activePalette)
            }
        }
    }
}
