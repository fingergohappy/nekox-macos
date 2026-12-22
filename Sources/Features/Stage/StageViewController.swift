import AppKit
import Foundation
import GhosttyTerminal
import Observation
import SwiftUI

@MainActor
@Observable
public final class LocalTabItem: Identifiable {
    public let id: UUID
    public var splitTree: SplitTree<UUID>
    public var slots: [UUID: LocalTerminalSlot]
    public var customTitle: String?

    public init(id: UUID = UUID(), initialSlot: LocalTerminalSlot) {
        self.id = id
        self.splitTree = SplitTree(rootPaneID: initialSlot.id)
        self.slots = [initialSlot.id: initialSlot]
    }

    public var focusedSlot: LocalTerminalSlot? {
        slots[splitTree.focusedPaneID]
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty {
            return customTitle
        }
        return focusedSlot?.title ?? "zsh"
    }
}

@MainActor
@Observable
public final class StageState {
    public var tabs: [LocalTabItem] = []
    public var activeTabID: UUID?

    public var activeTab: LocalTabItem? {
        guard let activeTabID else { return nil }
        return tabs.first(where: { $0.id == activeTabID })
    }
}

private final class WindowDragHeaderContainer: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

private final class SplitPaneContainerView: NSView {
    let paneID: UUID
    let terminalView: TerminalView
    var onMouseDown: ((UUID) -> Void)?

    private var isFocusedPane = false
    private var showsSplitBorder = false
    private var accentColor: NSColor = .systemCyan
    private var subtleBorderColor: NSColor = .separatorColor

    init(paneID: UUID, terminalView: TerminalView) {
        self.paneID = paneID
        self.terminalView = terminalView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 0

        terminalView.removeFromSuperview()
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminalView)
        NSLayoutConstraint.activate([
            terminalView.topAnchor.constraint(equalTo: topAnchor),
            terminalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(paneID)
        super.mouseDown(with: event)
    }

    func applyStyle(
        isFocused: Bool,
        showsSplitBorder: Bool,
        accentColor: NSColor,
        subtleBorderColor: NSColor,
        backgroundColor: NSColor
    ) {
        self.isFocusedPane = isFocused
        self.showsSplitBorder = showsSplitBorder
        self.accentColor = accentColor
        self.subtleBorderColor = subtleBorderColor

        layer?.backgroundColor = backgroundColor.cgColor
        if showsSplitBorder {
            layer?.borderWidth = isFocused ? 1.5 : 0.75
            layer?.borderColor = (isFocused ? accentColor : subtleBorderColor).cgColor
        } else {
            layer?.borderWidth = 0
        }
    }
}

private final class TabStageContainerView: NSView {
    let tabID: UUID

    init(tabID: UUID) {
        self.tabID = tabID
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class ProportionalSplitView: NSSplitView {
    var dividerColorOverride: NSColor = .separatorColor {
        didSet { needsDisplay = true }
    }

    override var dividerColor: NSColor {
        dividerColorOverride
    }

    override var dividerThickness: CGFloat {
        1.0
    }
}

@MainActor
public final class StageViewController: NSViewController {
    public let state = StageState()
    public let controller: TerminalController
    public let themeRegistry: ThemeRegistry
    public var onCycleAppearance: (() -> Void)?

    private let headerContainer = WindowDragHeaderContainer()
    private var tabBarHost: NSHostingView<TabBarView>?
    private let stageHost = NSView()

    private var tabContainers: [UUID: TabStageContainerView] = [:]
    private var paneContainers: [UUID: SplitPaneContainerView] = [:]
    private nonisolated(unsafe) var clickMonitor: Any?
    private var tabSequence = 0

    public init(controller: TerminalController, themeRegistry: ThemeRegistry) {
        self.controller = controller
        self.themeRegistry = themeRegistry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override public func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1340, height: 822))
        root.wantsLayer = true
        self.view = root
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        setupLayout()
        installClickFocusMonitor()
        applyTheme()
        refreshTabBar()
    }

    override public func viewDidLayout() {
        super.viewDidLayout()
        state.activeTab?.slots.values.forEach { $0.fitToSize() }
    }

    public func ensureInitialTab() {
        guard state.tabs.isEmpty else { return }
        newLocalTab()
    }

    // MARK: - Actions

    @discardableResult
    public func newLocalTab() -> LocalTabItem {
        tabSequence += 1
        let slot = makeLocalSlot(initialTitle: "zsh")
        let tab = LocalTabItem(initialSlot: slot)
        state.tabs.append(tab)

        let container = TabStageContainerView(tabID: tab.id)
        container.translatesAutoresizingMaskIntoConstraints = false
        stageHost.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: stageHost.topAnchor),
            container.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
        ])
        tabContainers[tab.id] = container

        startSlot(slot, in: tab)
        rebuildTabHierarchy(tab)
        activateTab(id: tab.id)
        refreshTabBar()
        return tab
    }

    public func activateTab(id: UUID) {
        guard let nextTab = state.tabs.first(where: { $0.id == id }) else { return }
        state.activeTabID = id

        for tab in state.tabs {
            let isActive = tab.id == id
            tabContainers[tab.id]?.isHidden = !isActive
            for slot in tab.slots.values {
                slot.setVisible(isActive)
            }
        }

        if let focused = nextTab.focusedSlot {
            focused.focus(in: view.window)
            focused.fitToSize()
        }
        updatePaneStyles(for: nextTab)
        refreshTabBar()
    }

    public func selectTab(at index: Int) {
        guard index >= 0, index < state.tabs.count else { return }
        activateTab(id: state.tabs[index].id)
    }

    public func selectPreviousTab() {
        guard state.tabs.count > 1,
              let activeID = state.activeTabID,
              let idx = state.tabs.firstIndex(where: { $0.id == activeID })
        else { return }
        let prev = (idx - 1 + state.tabs.count) % state.tabs.count
        activateTab(id: state.tabs[prev].id)
    }

    public func selectNextTab() {
        guard state.tabs.count > 1,
              let activeID = state.activeTabID,
              let idx = state.tabs.firstIndex(where: { $0.id == activeID })
        else { return }
        let next = (idx + 1) % state.tabs.count
        activateTab(id: state.tabs[next].id)
    }

    public func splitFocused(axis: SplitAxis) {
        guard let tab = state.activeTab else { return }
        let newSlot = makeLocalSlot(initialTitle: "zsh")
        tab.slots[newSlot.id] = newSlot
        tab.splitTree = tab.splitTree.splittingFocused(axis: axis, newPaneID: newSlot.id)

        startSlot(newSlot, in: tab)
        rebuildTabHierarchy(tab)
        newSlot.setVisible(true)
        newSlot.focus(in: view.window)
        tab.slots.values.forEach { $0.fitToSize() }
        updatePaneStyles(for: tab)
        refreshTabBar()
    }

    public func closeFocusedPaneOrTab() {
        guard let tab = state.activeTab else { return }
        let closingPaneID = tab.splitTree.focusedPaneID
        closePane(paneID: closingPaneID, in: tab)
    }

    public func closeTab(id: UUID) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = state.tabs.remove(at: idx)

        for (paneID, slot) in tab.slots {
            slot.terminate()
            paneContainers[paneID]?.removeFromSuperview()
            paneContainers.removeValue(forKey: paneID)
        }
        tabContainers[tab.id]?.removeFromSuperview()
        tabContainers.removeValue(forKey: tab.id)

        if state.tabs.isEmpty {
            newLocalTab()
            return
        }

        if state.activeTabID == id {
            let nextIndex = min(idx, state.tabs.count - 1)
            activateTab(id: state.tabs[nextIndex].id)
        } else {
            refreshTabBar()
        }
    }

    public func terminateAll() {
        for tab in state.tabs {
            for slot in tab.slots.values {
                slot.terminate()
            }
        }
    }

    public func applyTheme() {
        let palette = themeRegistry.activePalette
        view.layer?.backgroundColor = palette.bgTerminal.nsColor.cgColor
        headerContainer.layer?.backgroundColor = palette.bgHeader.nsColor.cgColor
        stageHost.layer?.backgroundColor = palette.bgTerminal.nsColor.cgColor

        for tab in state.tabs {
            tabContainers[tab.id]?.layer?.backgroundColor = palette.bgTerminal.nsColor.cgColor
            if let container = tabContainers[tab.id] {
                updateDividerColors(in: container, color: palette.borderSubtle.nsColor)
            }
            updatePaneStyles(for: tab)
        }
        refreshTabBar()
    }

    public func refreshTabBar() {
        let palette = themeRegistry.activePalette
        let models = state.tabs.map { tab in
            TabBarItemModel(
                id: tab.id,
                title: tab.displayTitle,
                isActive: tab.id == state.activeTabID,
                paneCount: tab.splitTree.paneCount
            )
        }
        let tabBar = TabBarView(
            tabs: models,
            palette: palette,
            appearanceMode: themeRegistry.mode,
            onSelectTab: { [weak self] id in self?.activateTab(id: id) },
            onCloseTab: { [weak self] id in self?.closeTab(id: id) },
            onNewTab: { [weak self] in self?.newLocalTab() },
            onCycleAppearance: { [weak self] in self?.onCycleAppearance?() }
        )

        if let host = tabBarHost {
            host.rootView = tabBar
        } else {
            let host = NSHostingView(rootView: tabBar)
            host.translatesAutoresizingMaskIntoConstraints = false
            headerContainer.addSubview(host)
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: headerContainer.topAnchor),
                host.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
                host.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            ])
            tabBarHost = host
        }
    }

    // MARK: - Private Setup & Split Construction

    private func setupLayout() {
        headerContainer.wantsLayer = true
        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        stageHost.wantsLayer = true
        stageHost.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerContainer)
        view.addSubview(stageHost)

        NSLayoutConstraint.activate([
            headerContainer.topAnchor.constraint(equalTo: view.topAnchor),
            headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerContainer.heightAnchor.constraint(equalToConstant: 44),

            stageHost.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            stageHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stageHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stageHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func makeLocalSlot(initialTitle: String) -> LocalTerminalSlot {
        let cwd = state.activeTab?.focusedSlot?.workingDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let launchConfig = PTYProcess.LaunchConfig(workingDirectory: cwd)
        return LocalTerminalSlot(
            controller: controller,
            launchConfig: launchConfig,
            initialTitle: initialTitle
        )
    }

    private func startSlot(_ slot: LocalTerminalSlot, in tab: LocalTabItem) {
        let paneContainer = SplitPaneContainerView(paneID: slot.id, terminalView: slot.terminalView)
        paneContainer.onMouseDown = { [weak self, weak tab] paneID in
            guard let self, let tab else { return }
            self.focusPane(paneID: paneID, in: tab)
        }
        paneContainers[slot.id] = paneContainer

        slot.onTitleChange = { [weak self] _ in
            self?.refreshTabBar()
        }
        slot.onFocusChange = { [weak self, weak tab] focused in
            guard focused, let self, let tab else { return }
            if tab.splitTree.focusedPaneID != slot.id {
                tab.splitTree = tab.splitTree.focusing(slot.id)
                self.updatePaneStyles(for: tab)
                self.refreshTabBar()
            }
        }
        slot.onExit = { [weak self, weak tab] _ in
            guard let self, let tab else { return }
            self.closePane(paneID: slot.id, in: tab)
        }

        do {
            try slot.start()
        } catch {
            NSLog("Nekox failed to start local shell: %@", String(describing: error))
        }
    }

    private func closePane(paneID: UUID, in tab: LocalTabItem) {
        guard let slot = tab.slots.removeValue(forKey: paneID) else { return }
        slot.terminate()
        paneContainers[paneID]?.removeFromSuperview()
        paneContainers.removeValue(forKey: paneID)

        guard let remainingTree = tab.splitTree.closing(paneID) else {
            closeTab(id: tab.id)
            return
        }

        tab.splitTree = remainingTree
        rebuildTabHierarchy(tab)
        if state.activeTabID == tab.id, let focused = tab.focusedSlot {
            focused.focus(in: view.window)
        }
        tab.slots.values.forEach { $0.fitToSize() }
        updatePaneStyles(for: tab)
        refreshTabBar()
    }

    private func focusPane(paneID: UUID, in tab: LocalTabItem) {
        tab.splitTree = tab.splitTree.focusing(paneID)
        tab.slots[paneID]?.focus(in: view.window)
        updatePaneStyles(for: tab)
        refreshTabBar()
    }

    private func rebuildTabHierarchy(_ tab: LocalTabItem) {
        guard let container = tabContainers[tab.id] else { return }
        container.subviews.forEach { $0.removeFromSuperview() }

        guard let rootView = buildSplitView(from: tab.splitTree.root) else { return }
        rootView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rootView)
        NSLayoutConstraint.activate([
            rootView.topAnchor.constraint(equalTo: container.topAnchor),
            rootView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rootView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rootView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        container.layoutSubtreeIfNeeded()
        updatePaneStyles(for: tab)
    }

    private func buildSplitView(from node: SplitNode<UUID>) -> NSView? {
        switch node {
        case let .leaf(paneID):
            guard let pane = paneContainers[paneID] else { return nil }
            pane.removeFromSuperview()
            pane.translatesAutoresizingMaskIntoConstraints = true
            return pane

        case let .split(axis, ratio, first, second):
            guard let firstView = buildSplitView(from: first),
                  let secondView = buildSplitView(from: second)
            else {
                return buildSplitView(from: first) ?? buildSplitView(from: second)
            }
            let splitView = ProportionalSplitView()
            // AppKit: isVertical = true places panes side-by-side (vertical divider).
            splitView.isVertical = (axis == .horizontal)
            splitView.dividerStyle = .thin
            splitView.dividerColorOverride = themeRegistry.activePalette.borderSubtle.nsColor
            splitView.addArrangedSubview(firstView)
            splitView.addArrangedSubview(secondView)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)

            // Schedule initial proportional divider placement once laid out.
            DispatchQueue.main.async { [weak splitView] in
                guard let splitView else { return }
                let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
                guard total > 10 else { return }
                splitView.setPosition(total * CGFloat(ratio), ofDividerAt: 0)
            }
            return splitView
        }
    }

    private func updatePaneStyles(for tab: LocalTabItem) {
        let palette = themeRegistry.activePalette
        let showsSplitBorder = tab.splitTree.paneCount > 1
        let focusedID = tab.splitTree.focusedPaneID
        for paneID in tab.slots.keys {
            paneContainers[paneID]?.applyStyle(
                isFocused: paneID == focusedID,
                showsSplitBorder: showsSplitBorder,
                accentColor: palette.borderFocusTerminal.nsColor,
                subtleBorderColor: palette.borderSubtle.nsColor,
                backgroundColor: palette.bgTerminal.nsColor
            )
        }
    }

    private func updateDividerColors(in view: NSView, color: NSColor) {
        if let split = view as? ProportionalSplitView {
            split.dividerColorOverride = color
        }
        for subview in view.subviews {
            updateDividerColors(in: subview, color: color)
        }
    }

    private func installClickFocusMonitor() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self,
                  let window = self.view.window,
                  event.window === window,
                  let tab = self.state.activeTab
            else { return event }

            let location = event.locationInWindow
            for (paneID, container) in self.paneContainers where tab.slots[paneID] != nil {
                let point = container.convert(location, from: nil)
                if container.bounds.contains(point) {
                    if tab.splitTree.focusedPaneID != paneID {
                        tab.splitTree = tab.splitTree.focusing(paneID)
                        self.updatePaneStyles(for: tab)
                        self.refreshTabBar()
                    }
                    break
                }
            }
            return event
        }
    }
}
