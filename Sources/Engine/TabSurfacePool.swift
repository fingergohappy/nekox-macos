import AppKit
import Foundation
import GhosttyTerminal
import Observation

public enum TabKind: String, Sendable, Equatable {
    case preview
    case committedTmux
    case localNative
}

@MainActor
public protocol TabSurfaceSlotFactory: AnyObject {
    func makeLocalSlot(workingDirectory: String?, initialTitle: String) -> any SurfaceSlotHandle
    func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle
    func makeControlModePaneSlot(item: AgentItem, deckID: String) -> TmuxCCSlot?
    func prefersControlMode(for item: AgentItem) -> Bool
}

public extension TabSurfaceSlotFactory {
    func makeControlModePaneSlot(item _: AgentItem, deckID _: String) -> TmuxCCSlot? {
        nil
    }

    func prefersControlMode(for _: AgentItem) -> Bool {
        true
    }
}

@MainActor
public final class LiveTabSurfaceSlotFactory: TabSurfaceSlotFactory {
    private let controller: TerminalController
    private let controlDir: String
    private let scriptRunner: any ScriptRunning
    private let ccSessionManager: TmuxCCSessionManager?
    private let hostConfigProvider: (@MainActor (String) -> HostConfig?)?
    private let axonEndpointProvider: (@MainActor () -> AxonEndpoint?)?
    private let initialViewportProvider: (@MainActor () -> (columns: Int, rows: Int)?)?

    public init(
        controller: TerminalController,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        scriptRunner: any ScriptRunning = ShellRunner(),
        ccSessionManager: TmuxCCSessionManager? = nil,
        hostConfigProvider: (@MainActor (String) -> HostConfig?)? = nil,
        axonEndpointProvider: (@MainActor () -> AxonEndpoint?)? = nil,
        initialViewportProvider: (@MainActor () -> (columns: Int, rows: Int)?)? = nil
    ) {
        self.controller = controller
        self.controlDir = controlDir
        self.scriptRunner = scriptRunner
        self.ccSessionManager = ccSessionManager
        self.hostConfigProvider = hostConfigProvider
        self.axonEndpointProvider = axonEndpointProvider
        self.initialViewportProvider = initialViewportProvider
    }

    public static func shouldUseControlMode(host: HostConfig, tmuxVersion: (major: Int, minor: Int)?) -> Bool {
        host.effectiveControlMode && ShellRunner.supportsControlMode(version: tmuxVersion)
    }

    public func makeLocalSlot(workingDirectory: String?, initialTitle: String) -> any SurfaceSlotHandle {
        let cwd = workingDirectory?.isEmpty == false
            ? workingDirectory!
            : FileManager.default.homeDirectoryForCurrentUser.path
        let launchConfig = PTYProcess.LaunchConfig(workingDirectory: cwd)
        return LocalTerminalSlot(
            controller: controller,
            launchConfig: launchConfig,
            initialTitle: initialTitle
        )
    }

    public func prefersControlMode(for item: AgentItem) -> Bool {
        guard ccSessionManager != nil else { return false }
        let resolvedHost = hostConfigProvider?(item.pane.hostID) ?? item.pane.hostConfig
        return resolvedHost.effectiveControlMode
    }

    public func makeControlModePaneSlot(item: AgentItem, deckID: String) -> TmuxCCSlot? {
        guard let ccSessionManager else { return nil }
        let resolvedHost = hostConfigProvider?(item.pane.hostID) ?? item.pane.hostConfig
        guard resolvedHost.effectiveControlMode else { return nil }
        return TmuxCCSlot(
            deckID: deckID,
            target: item,
            controller: controller,
            sessionManager: ccSessionManager,
            hostConfig: resolvedHost,
            controlDir: controlDir,
            scriptRunner: scriptRunner,
            initialViewport: initialViewportProvider?()
        )
    }

    public func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
        if item.isAxonBacked, let endpoint = axonEndpointProvider?() {
            return AxonTerminalSlot(
                deckID: deckID,
                target: item,
                controller: controller,
                endpoint: endpoint,
                initialViewport: initialViewportProvider?()
            )
        }
        let resolvedHost = hostConfigProvider?(item.pane.hostID) ?? item.pane.hostConfig
        if let ccSessionManager, prefersControlMode(for: item) {
            return TmuxCCSlot(
                deckID: deckID,
                target: item,
                controller: controller,
                sessionManager: ccSessionManager,
                hostConfig: resolvedHost,
                controlDir: controlDir,
                scriptRunner: scriptRunner,
                initialViewport: initialViewportProvider?()
            )
        }
        return TmuxTerminalSlot(
            deckID: deckID,
            target: item,
            controller: controller,
            controlDir: controlDir,
            scriptRunner: scriptRunner
        )
    }
}

@MainActor
@Observable
public final class ManagedTab: Identifiable {
    public let id: UUID
    public let kind: TabKind
    public var title: String
    public var lastAccessedTick: UInt64

    // `.localNative`
    public var splitTree: SplitTree<UUID>?
    public var localSlots: [UUID: any SurfaceSlotHandle] = [:]

    // `.committedTmux` and `.preview`
    public var item: AgentItem?
    // `.committedTmux` only (`nil` when LRU-evicted; metadata stays intact for transparent reconnect).
    public var tmuxSlot: (any TmuxSlotHandle)?
    // Native Ghostty split state for multi-pane `tmux -C` or `axon` windows.
    public var tmuxWindowID: String?
    public var tmuxLayout: TmuxParsedLayout?
    public var tmuxSplitTree: SplitTree<String>?
    public var tmuxPaneSlots: [String: any TmuxSlotHandle] = [:]
    public var previousFocusedTmuxPaneID: String?
    public var needsPostSplitRehydrate: Bool = false
    public var zoomedLocalPaneID: UUID?
    public var zoomedRemotePaneID: String?

    public init(
        id: UUID = UUID(),
        kind: TabKind,
        title: String,
        lastAccessedTick: UInt64 = 0,
        item: AgentItem? = nil,
        tmuxSlot: (any TmuxSlotHandle)? = nil,
        splitTree: SplitTree<UUID>? = nil,
        localSlots: [UUID: any SurfaceSlotHandle] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.lastAccessedTick = lastAccessedTick
        self.item = item
        self.tmuxSlot = tmuxSlot
        self.splitTree = splitTree
        self.localSlots = localSlots
    }

    public var paneCount: Int {
        switch kind {
        case .localNative:
            splitTree?.paneCount ?? localSlots.count
        case .preview, .committedTmux:
            max(1, tmuxSplitTree?.paneCount ?? 1)
        }
    }

    public var hostLabel: String {
        switch kind {
        case .localNative:
            "local"
        case .preview, .committedTmux:
            item?.pane.hostLabel ?? ""
        }
    }

    public var itemKey: String? {
        item?.key
    }

    public var focusedLocalSlot: (any SurfaceSlotHandle)? {
        guard kind == .localNative, let focusedID = splitTree?.focusedPaneID else { return nil }
        return localSlots[focusedID]
    }

    public var focusedTmuxSlot: (any TmuxSlotHandle)? {
        if let tree = tmuxSplitTree, let slot = tmuxPaneSlots[tree.focusedPaneID] {
            return slot
        }
        return tmuxSlot
    }
}

@MainActor
@Observable
public final class TabSurfacePool {
    public static let defaultMaxCommittedTmuxSurfaces = 12

    public let maxCommittedTmuxSurfaces: Int
    public let maxPreviewSlots: Int
    public private(set) var tabs: [ManagedTab] = []
    public private(set) var activeTabID: UUID?
    public private(set) var previewSlotsByHost: [String: any TmuxSlotHandle] = [:]

    @ObservationIgnored
    public var onChange: (() -> Void)?
    @ObservationIgnored
    public var onHoverLinkChange: ((String?) -> Void)?
    @ObservationIgnored
    public var onFocusAxonPane: ((String) -> Void)?

    @ObservationIgnored
    private let slotFactory: any TabSurfaceSlotFactory
    @ObservationIgnored
    private let poolInstanceTag: String
    @ObservationIgnored
    private var accessClock: UInt64 = 0
    @ObservationIgnored
    private var previewHostAccessTicks: [String: UInt64] = [:]
    @ObservationIgnored
    private var layoutObservers: [UUID: (connection: TmuxCCConnection, observerID: UUID)] = [:]

    public init(
        slotFactory: any TabSurfaceSlotFactory,
        maxCommittedTmuxSurfaces: Int = TabSurfacePool.defaultMaxCommittedTmuxSurfaces,
        maxPreviewSlots: Int = .max,
        poolInstanceTag: String? = nil
    ) {
        self.slotFactory = slotFactory
        self.maxCommittedTmuxSurfaces = max(1, maxCommittedTmuxSurfaces)
        self.maxPreviewSlots = max(1, maxPreviewSlots)
        self.poolInstanceTag = poolInstanceTag ?? String(UUID().uuidString.prefix(6).lowercased())
    }

    public var activeTab: ManagedTab? {
        guard let activeTabID else { return nil }
        return tabs.first(where: { $0.id == activeTabID })
    }

    public var lastKnownSinglePaneViewport: (columns: Int, rows: Int)? {
        if let active = activeTab, active.paneCount == 1, let slot = activeSlot(for: active) {
            if let axon = slot as? AxonTerminalSlot, axon.lastViewportSize.columns >= 2, axon.lastViewportSize.rows >= 2 {
                return axon.lastViewportSize
            }
            if let cc = slot as? TmuxCCSlot, cc.lastViewportSize.columns >= 2, cc.lastViewportSize.rows >= 2 {
                return cc.lastViewportSize
            }
            if let local = slot as? LocalTerminalSlot, local.lastViewportSize.columns >= 2, local.lastViewportSize.rows >= 2 {
                return local.lastViewportSize
            }
        }
        for tab in tabs where tab.paneCount == 1 {
            if let axon = tab.tmuxSlot as? AxonTerminalSlot, axon.lastViewportSize.columns >= 2, axon.lastViewportSize.rows >= 2 {
                return axon.lastViewportSize
            }
            if let cc = tab.tmuxSlot as? TmuxCCSlot, cc.lastViewportSize.columns >= 2, cc.lastViewportSize.rows >= 2 {
                return cc.lastViewportSize
            }
            if let local = tab.focusedLocalSlot as? LocalTerminalSlot, local.lastViewportSize.columns >= 2, local.lastViewportSize.rows >= 2 {
                return local.lastViewportSize
            }
        }
        for slot in previewSlotsByHost.values {
            if let axon = slot as? AxonTerminalSlot, axon.lastViewportSize.columns >= 2, axon.lastViewportSize.rows >= 2 {
                return axon.lastViewportSize
            }
            if let cc = slot as? TmuxCCSlot, cc.lastViewportSize.columns >= 2, cc.lastViewportSize.rows >= 2 {
                return cc.lastViewportSize
            }
        }
        return nil
    }

    private static func previewKey(for item: AgentItem) -> String {
        item.isAxonBacked ? "\(item.pane.hostID):axon" : item.pane.hostID
    }

    public var liveCommittedTmuxSurfaceCount: Int {
        tabs.reduce(0) { count, tab in
            count + ((tab.kind == .committedTmux && tab.tmuxSlot != nil) ? 1 : 0)
        }
    }

    // MARK: - Preview Tab

    @discardableResult
    public func preview(item: AgentItem) -> ManagedTab {
        // Avoid duplicating a pane (or sibling pane inside the same split window) already pinned in a committed tab.
        if let existingCommitted = tabs.first(where: { $0.kind == .committedTmux && $0.itemKey == item.key }) {
            existingCommitted.item = item
            existingCommitted.title = Self.displayTitle(for: item)
            existingCommitted.tmuxSlot?.updateMetadata(from: item)
            activateTab(id: existingCommitted.id)
            return existingCommitted
        }
        if let existingSplitCommitted = tabs.first(where: {
            $0.kind == .committedTmux
                && $0.item?.pane.hostID == item.pane.hostID
                && ($0.tmuxSplitTree?.root.contains(item.pane.paneID) ?? false)
        }) {
            activateTab(id: existingSplitCommitted.id)
            focusTmuxPane(paneID: item.pane.paneID, in: existingSplitCommitted.id)
            return existingSplitCommitted
        }

        // Reuse the active preview split cleanly when moving between sibling panes in the same window.
        if let existingPreview = tabs.first(where: { $0.kind == .preview }),
           existingPreview.item?.pane.hostID == item.pane.hostID,
           existingPreview.tmuxSplitTree?.root.contains(item.pane.paneID) ?? false
        {
            existingPreview.item = item
            existingPreview.title = Self.displayTitle(for: item)
            existingPreview.lastAccessedTick = nextTick()
            focusTmuxPane(paneID: item.pane.paneID, in: existingPreview.id)
            activeTabID = existingPreview.id
            syncVisibility()
            onChange?()
            return existingPreview
        }

        if let existingPreview = tabs.first(where: { $0.kind == .preview }) {
            teardownPreviewSplits(in: existingPreview)
        }

        let previewTab: ManagedTab
        if let existing = tabs.first(where: { $0.kind == .preview }) {
            existing.item = item
            existing.title = Self.displayTitle(for: item)
            existing.lastAccessedTick = nextTick()
            previewTab = existing
        } else {
            previewTab = ManagedTab(
                kind: .preview,
                title: Self.displayTitle(for: item),
                lastAccessedTick: nextTick(),
                item: item
            )
            tabs.append(previewTab)
        }

        let pKey = Self.previewKey(for: item)
        previewHostAccessTicks[pKey] = nextTick()
        evictPreviewSlotsIfNeeded(keepingHostID: pKey)
        let wantsCC = slotFactory.prefersControlMode(for: item)
        if let existingHostSlot = previewSlotsByHost[pKey] {
            let transportMismatch =
                (existingHostSlot.kind == .axonNative) != item.isAxonBacked
                || (!item.isAxonBacked && ((existingHostSlot is TmuxCCSlot && !wantsCC) || (existingHostSlot is TmuxTerminalSlot && wantsCC)))
            if transportMismatch {
                existingHostSlot.terminate()
                previewSlotsByHost.removeValue(forKey: pKey)
                let sanitizedHost = DiscoveryScripts.sanitizeSessionComponent(pKey)
                let deckID = "p_\(sanitizedHost)_\(poolInstanceTag)"
                let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
                wireTmuxSlotCallbacks(slot)
                previewSlotsByHost[pKey] = slot
                if let ccSlot = slot as? TmuxCCSlot {
                    wireControlModeLayoutTracking(ccSlot, in: previewTab)
                }
                startSlotSafely(slot)
            } else if existingHostSlot.target.key != item.key {
                if let ccSlot = existingHostSlot as? TmuxCCSlot {
                    wireControlModeLayoutTracking(ccSlot, in: previewTab)
                }
                Task { @MainActor [weak existingHostSlot] in
                    await existingHostSlot?.switchTarget(to: item)
                }
            } else {
                existingHostSlot.updateMetadata(from: item)
                if let ccSlot = existingHostSlot as? TmuxCCSlot {
                    wireControlModeLayoutTracking(ccSlot, in: previewTab)
                    if let conn = ccSlot.activeCCConnection {
                        attachLayoutTracking(connection: conn, paneID: item.pane.paneID, to: previewTab)
                    }
                }
            }
        } else {
            let sanitizedHost = DiscoveryScripts.sanitizeSessionComponent(pKey)
            let deckID = "p_\(sanitizedHost)_\(poolInstanceTag)"
            let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
            wireTmuxSlotCallbacks(slot)
            previewSlotsByHost[pKey] = slot
            if let ccSlot = slot as? TmuxCCSlot {
                wireControlModeLayoutTracking(ccSlot, in: previewTab)
            }
            startSlotSafely(slot)
        }

        activeTabID = previewTab.id
        syncVisibility()
        onChange?()
        return previewTab
    }

    // MARK: - Committed tmux Tabs

    @discardableResult
    public func commit(item: AgentItem, activate: Bool = true) -> ManagedTab {
        // Deduplicate by item.key or sibling pane inside an existing split tab.
        if let existing = tabs.first(where: { $0.kind == .committedTmux && $0.itemKey == item.key }) {
            existing.item = item
            existing.title = Self.displayTitle(for: item)
            existing.tmuxSlot?.updateMetadata(from: item)
            if existing.tmuxSlot == nil {
                hydrateCommittedTab(existing)
            }
            if activate {
                activeTabID = existing.id
                existing.lastAccessedTick = nextTick()
            }
            // If preview was showing the same item/window, remove the duplicate preview tab.
            removePreviewTabIfMatching(item: item)
            evictCommittedTmuxIfNeeded()
            syncVisibility()
            onChange?()
            return existing
        }

        if let existingSplit = tabs.first(where: {
            $0.kind == .committedTmux
                && $0.item?.pane.hostID == item.pane.hostID
                && ($0.tmuxSplitTree?.root.contains(item.pane.paneID) ?? false)
        }) {
            if existingSplit.tmuxSlot == nil {
                hydrateCommittedTab(existingSplit)
            }
            if activate {
                activeTabID = existingSplit.id
                existingSplit.lastAccessedTick = nextTick()
            }
            focusTmuxPane(paneID: item.pane.paneID, in: existingSplit.id)
            removePreviewTabIfMatching(item: item)
            evictCommittedTmuxIfNeeded()
            syncVisibility()
            onChange?()
            return existingSplit
        }

        // Zero-flash promotion: if the active preview tab and its warm slot are already showing
        // this exact item, transfer the live slot(s) directly into the committed tab without tearing down.
        let exactPreview = tabs.first(where: { $0.kind == .preview && $0.itemKey == item.key })
        let commitPreviewKey = Self.previewKey(for: item)
        if let exactPreview,
           let hostSlot = previewSlotsByHost[commitPreviewKey],
           hostSlot.target.key == item.key
        {
            let wasPreviewActive = (exactPreview.id == activeTabID)
            let promotedWindowID = exactPreview.tmuxWindowID
            let promotedLayout = exactPreview.tmuxLayout
            let promotedSplitTree = exactPreview.tmuxSplitTree
            let promotedPaneSlots = exactPreview.tmuxPaneSlots
            let promotedPrevFocus = exactPreview.previousFocusedTmuxPaneID

            previewSlotsByHost.removeValue(forKey: commitPreviewKey)
            previewHostAccessTicks.removeValue(forKey: commitPreviewKey)
            teardownLayoutObserver(for: exactPreview.id)
            exactPreview.tmuxPaneSlots.removeAll()
            exactPreview.tmuxSplitTree = nil
            exactPreview.tmuxLayout = nil
            exactPreview.tmuxWindowID = nil
            exactPreview.previousFocusedTmuxPaneID = nil
            tabs.removeAll(where: { $0.id == exactPreview.id })

            let tab = ManagedTab(
                id: UUID(),
                kind: .committedTmux,
                title: Self.displayTitle(for: item),
                lastAccessedTick: nextTick(),
                item: item,
                tmuxSlot: hostSlot
            )
            tab.tmuxWindowID = promotedWindowID
            tab.tmuxLayout = promotedLayout
            tab.tmuxSplitTree = promotedSplitTree
            tab.tmuxPaneSlots = promotedPaneSlots
            tab.previousFocusedTmuxPaneID = promotedPrevFocus
            wireTmuxSlotCallbacks(hostSlot)
            hostSlot.updateMetadata(from: item)
            insertBeforePreview(tab)
            for paneSlot in tab.tmuxPaneSlots.values {
                wireTmuxSlotCallbacks(paneSlot)
                if let ccPane = paneSlot as? TmuxCCSlot,
                   let conn = ccPane.activeCCConnection ?? (hostSlot as? TmuxCCSlot)?.activeCCConnection
                {
                    let targetTabID = tab.id
                    ccPane.onViewportSizeChange = { [weak self] _, _, _ in
                        self?.syncSplitSizes(forTabID: targetTabID, connection: conn)
                    }
                }
            }
            if let ccSlot = hostSlot as? TmuxCCSlot {
                wireControlModeLayoutTracking(ccSlot, in: tab)
                if let conn = ccSlot.activeCCConnection {
                    attachLayoutTracking(connection: conn, paneID: item.pane.paneID, to: tab)
                }
            }
            if activate || wasPreviewActive || activeTabID == nil {
                activeTabID = tab.id
                tab.lastAccessedTick = nextTick()
            }
            evictCommittedTmuxIfNeeded()
            syncVisibility()
            onChange?()
            return tab
        }

        let tabID = UUID()
        let deckID = "c_\(tabID.uuidString.prefix(8).lowercased())"
        let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
        wireTmuxSlotCallbacks(slot)

        let tab = ManagedTab(
            id: tabID,
            kind: .committedTmux,
            title: Self.displayTitle(for: item),
            lastAccessedTick: nextTick(),
            item: item,
            tmuxSlot: slot
        )

        let previewWasActiveAndMatched = removePreviewTabIfMatching(item: item)
        insertBeforePreview(tab)
        if let ccSlot = slot as? TmuxCCSlot {
            wireControlModeLayoutTracking(ccSlot, in: tab)
        }
        startSlotSafely(slot)

        if activate || previewWasActiveAndMatched || activeTabID == nil {
            activeTabID = tab.id
            tab.lastAccessedTick = nextTick()
        }

        evictCommittedTmuxIfNeeded()
        syncVisibility()
        onChange?()
        return tab
    }

    // MARK: - Local Native Tabs & Splits

    @discardableResult
    public func newLocalTab(workingDirectory: String? = nil, activate: Bool = true) -> ManagedTab {
        let cwd = workingDirectory ?? activeTab?.focusedLocalSlot?.workingDirectory
        let slot = slotFactory.makeLocalSlot(workingDirectory: cwd, initialTitle: "zsh")
        let tab = ManagedTab(
            kind: .localNative,
            title: slot.title,
            lastAccessedTick: nextTick(),
            splitTree: SplitTree(rootPaneID: slot.id),
            localSlots: [slot.id: slot]
        )
        wireLocalSlotCallbacks(slot, in: tab)

        insertBeforePreview(tab)
        startSlotSafely(slot)

        if activate || activeTabID == nil {
            activeTabID = tab.id
            tab.lastAccessedTick = nextTick()
        }
        syncVisibility()
        onChange?()
        return tab
    }

    @discardableResult
    public func splitFocusedLocal(axis: SplitAxis) -> (any SurfaceSlotHandle)? {
        guard let tab = activeTab, tab.kind == .localNative, let tree = tab.splitTree else {
            return nil
        }
        let cwd = tab.focusedLocalSlot?.workingDirectory
        let newSlot = slotFactory.makeLocalSlot(workingDirectory: cwd, initialTitle: "zsh")
        wireLocalSlotCallbacks(newSlot, in: tab)
        tab.localSlots[newSlot.id] = newSlot
        tab.splitTree = tree.splittingFocused(axis: axis, newPaneID: newSlot.id)
        tab.zoomedLocalPaneID = nil
        tab.title = tab.focusedLocalSlot?.title ?? tab.title
        tab.lastAccessedTick = nextTick()

        startSlotSafely(newSlot)
        syncVisibility()
        onChange?()
        return newSlot
    }

    public func focusLocalPane(paneID: UUID, in tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              tab.kind == .localNative,
              let tree = tab.splitTree,
              tree.root.contains(paneID)
        else { return }
        if tree.focusedPaneID != paneID {
            tab.zoomedLocalPaneID = nil
            tab.splitTree = tree.focusing(paneID)
            tab.title = tab.focusedLocalSlot?.title ?? tab.title
            onChange?()
        }
    }

    public func closeLocalPane(paneID: UUID, in tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              tab.kind == .localNative,
              let tree = tab.splitTree
        else { return }

        guard let slot = tab.localSlots.removeValue(forKey: paneID) else { return }
        slot.terminate()

        guard let remainingTree = tree.closing(paneID) else {
            closeTab(id: tabID)
            return
        }

        tab.splitTree = remainingTree
        if tab.zoomedLocalPaneID == paneID || remainingTree.paneCount <= 1 {
            tab.zoomedLocalPaneID = nil
        }
        tab.title = tab.focusedLocalSlot?.title ?? tab.title
        syncVisibility()
        onChange?()
    }

    // MARK: - Selection & Closing

    public func activateTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if tab.kind == .committedTmux && tab.tmuxSlot == nil {
            hydrateCommittedTab(tab)
        }
        activeTabID = id
        tab.lastAccessedTick = nextTick()
        evictCommittedTmuxIfNeeded()
        syncVisibility()
        onChange?()
    }

    public func selectTab(at index: Int) {
        guard index >= 0, index < tabs.count else { return }
        activateTab(id: tabs[index].id)
    }

    public func selectPreviousTab() {
        guard tabs.count > 1,
              let activeTabID,
              let idx = tabs.firstIndex(where: { $0.id == activeTabID })
        else { return }
        let prev = (idx - 1 + tabs.count) % tabs.count
        activateTab(id: tabs[prev].id)
    }

    public func selectNextTab() {
        guard tabs.count > 1,
              let activeTabID,
              let idx = tabs.firstIndex(where: { $0.id == activeTabID })
        else { return }
        let next = (idx + 1) % tabs.count
        activateTab(id: tabs[next].id)
    }

    public func closeFocusedPaneOrTab() {
        guard let tab = activeTab else { return }
        if tab.kind == .localNative, let tree = tab.splitTree, tree.paneCount > 1 {
            closeLocalPane(paneID: tree.focusedPaneID, in: tab.id)
        } else {
            closeTab(id: tab.id)
        }
    }

    public func closeTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: idx)

        switch tab.kind {
        case .localNative:
            for slot in tab.localSlots.values {
                slot.terminate()
            }
            tab.localSlots.removeAll()
        case .committedTmux:
            // Only closes the local viewer and detaches `_nx_`; never kills remote processes.
            teardownTmuxSlots(in: tab)
        case .preview:
            teardownPreviewSplits(in: tab)
            if let item = tab.item {
                let pKey = Self.previewKey(for: item)
                previewHostAccessTicks.removeValue(forKey: pKey)
                if let slot = previewSlotsByHost.removeValue(forKey: pKey) {
                    slot.terminate()
                }
            }
        }

        if activeTabID == id {
            if tabs.isEmpty {
                activeTabID = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                let nextTab = tabs[nextIdx]
                if nextTab.kind == .committedTmux && nextTab.tmuxSlot == nil {
                    hydrateCommittedTab(nextTab)
                }
                activeTabID = nextTab.id
                nextTab.lastAccessedTick = nextTick()
            }
        }

        evictCommittedTmuxIfNeeded()
        syncVisibility()
        onChange?()
    }

    public func closeTabs(matchingItemKey key: String) {
        let matchingIDs = tabs
            .filter { $0.itemKey == key }
            .map(\.id)
        for id in matchingIDs {
            closeTab(id: id)
        }
    }

    // MARK: - Slot Lookup & Sync

    public func activeSlot(for tab: ManagedTab) -> (any SurfaceSlotHandle)? {
        switch tab.kind {
        case .localNative:
            if let zoomed = tab.zoomedLocalPaneID, tab.paneCount > 1, let slot = tab.localSlots[zoomed] {
                return slot
            }
            return tab.focusedLocalSlot
        case .committedTmux:
            if let zoomed = tab.zoomedRemotePaneID, tab.paneCount > 1, let slot = tab.tmuxPaneSlots[zoomed] {
                return slot
            }
            return tab.focusedTmuxSlot
        case .preview:
            if let zoomed = tab.zoomedRemotePaneID, tab.paneCount > 1, let slot = tab.tmuxPaneSlots[zoomed] {
                return slot
            }
            if let tree = tab.tmuxSplitTree, let slot = tab.tmuxPaneSlots[tree.focusedPaneID] {
                return slot
            }
            guard let item = tab.item else { return nil }
            return previewSlotsByHost[Self.previewKey(for: item)]
        }
    }

    public func activeSurfaceSlots() -> [any SurfaceSlotHandle] {
        guard let tab = activeTab else { return [] }
        switch tab.kind {
        case .localNative:
            if let zoomed = tab.zoomedLocalPaneID, tab.paneCount > 1, let slot = tab.localSlots[zoomed] {
                return [slot]
            }
            return Array(tab.localSlots.values)
        case .committedTmux:
            if let zoomed = tab.zoomedRemotePaneID, tab.paneCount > 1, let slot = tab.tmuxPaneSlots[zoomed] {
                return [slot]
            }
            if !tab.tmuxPaneSlots.isEmpty {
                return Array(tab.tmuxPaneSlots.values)
            }
            return tab.tmuxSlot.map { [$0] } ?? []
        case .preview:
            if let zoomed = tab.zoomedRemotePaneID, tab.paneCount > 1, let slot = tab.tmuxPaneSlots[zoomed] {
                return [slot]
            }
            if !tab.tmuxPaneSlots.isEmpty {
                return Array(tab.tmuxPaneSlots.values)
            }
            guard let item = tab.item,
                  let slot = previewSlotsByHost[Self.previewKey(for: item)]
            else { return [] }
            return [slot]
        }
    }

    public func syncVisibility() {
        let activeIDs = Set(activeSurfaceSlots().map(\.id))
        var seen = Set<UUID>()

        for tab in tabs {
            switch tab.kind {
            case .localNative:
                for slot in tab.localSlots.values where seen.insert(slot.id).inserted {
                    slot.setVisible(activeIDs.contains(slot.id))
                }
            case .committedTmux:
                for slot in tab.tmuxPaneSlots.values where seen.insert(slot.id).inserted {
                    slot.setVisible(activeIDs.contains(slot.id))
                }
                if let slot = tab.tmuxSlot, seen.insert(slot.id).inserted {
                    slot.setVisible(activeIDs.contains(slot.id))
                }
            case .preview:
                for slot in tab.tmuxPaneSlots.values where seen.insert(slot.id).inserted {
                    slot.setVisible(activeIDs.contains(slot.id))
                }
            }
        }

        for slot in previewSlotsByHost.values where seen.insert(slot.id).inserted {
            slot.setVisible(activeIDs.contains(slot.id))
        }
    }

    @discardableResult
    public func syncSnapshots(_ snapshots: [HostSnapshot], hiddenStore: HiddenStore) -> Bool {
        var byKey: [String: AgentItem] = [:]
        var onlineHostIDs = Set<String>()
        for snapshot in snapshots {
            if snapshot.online {
                onlineHostIDs.insert(snapshot.host.id)
            }
            for var item in snapshot.items {
                if let custom = hiddenStore.customName(for: item.key) {
                    item.displayName = custom
                }
                byKey[item.key] = item
            }
        }

        var changed = false
        var deadTabIDs: [UUID] = []

        for tab in tabs where tab.kind != .localNative {
            guard let key = tab.itemKey, let hostID = tab.item?.pane.hostID else { continue }
            if let updated = byKey[key] {
                let newTitle = Self.displayTitle(for: updated)
                if tab.item != updated || tab.title != newTitle {
                    tab.item = updated
                    tab.title = newTitle
                    changed = true
                }
                tab.tmuxSlot?.updateMetadata(from: updated)
                for (paneID, paneSlot) in tab.tmuxPaneSlots {
                    if let siblingUpdated = byKey["\(hostID):\(paneID)"] {
                        paneSlot.updateMetadata(from: siblingUpdated)
                    }
                }
                if tab.kind == .preview,
                   let hostSlot = previewSlotsByHost[Self.previewKey(for: updated)],
                   hostSlot.target.key == updated.key
                {
                    hostSlot.updateMetadata(from: updated)
                }
            } else if onlineHostIDs.contains(hostID) {
                // Target pane disappeared on an online host (e.g. `kill-pane`, `ctrl-opt-q`, or exit).
                if let tree = tab.tmuxSplitTree,
                   let survivorPaneID = tree.root.paneIDs.first(where: { byKey["\(hostID):\($0)"] != nil }),
                   let survivor = byKey["\(hostID):\(survivorPaneID)"]
                {
                    tab.item = survivor
                    tab.title = Self.displayTitle(for: survivor)
                    if byKey["\(hostID):\(tree.focusedPaneID)"] == nil {
                        tab.tmuxSplitTree = tree.focusing(survivorPaneID)
                    }
                    changed = true
                } else {
                    deadTabIDs.append(tab.id)
                }
            }
        }

        var closedAny = false
        for deadID in deadTabIDs {
            closeTab(id: deadID)
            closedAny = true
        }
        if changed && !closedAny {
            onChange?()
        }
        return closedAny
    }

    /// Terminates all open tmux slots for `hostID` and immediately rehydrates the active tab if it belongs to that host.
    public func rebindHost(hostID: String) {
        for tab in tabs where tab.kind == .preview && tab.item?.pane.hostID == hostID {
            teardownPreviewSplits(in: tab)
        }
        for pKey in [hostID, "\(hostID):axon"] {
            previewHostAccessTicks.removeValue(forKey: pKey)
            if let previewSlot = previewSlotsByHost.removeValue(forKey: pKey) {
                previewSlot.terminate()
            }
        }

        for tab in tabs where tab.kind == .committedTmux && tab.item?.pane.hostID == hostID {
            teardownTmuxSlots(in: tab)
            if tab.id == activeTabID {
                hydrateCommittedTab(tab)
            }
        }

        if let active = activeTab, active.kind == .preview,
           let item = active.item, item.pane.hostID == hostID
        {
            teardownPreviewSplits(in: active)
            let pKey = Self.previewKey(for: item)
            let sanitizedHost = DiscoveryScripts.sanitizeSessionComponent(pKey)
            let deckID = "p_\(sanitizedHost)_\(poolInstanceTag)"
            let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
            wireTmuxSlotCallbacks(slot)
            previewSlotsByHost[pKey] = slot
            if let ccSlot = slot as? TmuxCCSlot {
                wireControlModeLayoutTracking(ccSlot, in: active)
            }
            startSlotSafely(slot)
        }

        syncVisibility()
        onChange?()
    }

    public func terminateAll() {
        for tab in tabs {
            switch tab.kind {
            case .localNative:
                for slot in tab.localSlots.values {
                    slot.terminate()
                }
                tab.localSlots.removeAll()
            case .committedTmux:
                teardownTmuxSlots(in: tab)
            case .preview:
                teardownPreviewSplits(in: tab)
            }
        }
        for slot in previewSlotsByHost.values {
            slot.terminate()
        }
        previewSlotsByHost.removeAll()
        previewHostAccessTicks.removeAll()
        tabs.removeAll()
        activeTabID = nil
        onHoverLinkChange?(nil)
        onChange?()
    }

    private func evictPreviewSlotsIfNeeded(keepingHostID: String) {
        guard maxPreviewSlots < Int.max else { return }
        let reserve = previewSlotsByHost[keepingHostID] == nil ? 1 : 0
        while previewSlotsByHost.count + reserve > maxPreviewSlots {
            let candidate = previewSlotsByHost.keys
                .filter { $0 != keepingHostID }
                .min { (previewHostAccessTicks[$0] ?? 0) < (previewHostAccessTicks[$1] ?? 0) }
            guard let evictHostID = candidate,
                  let evicted = previewSlotsByHost.removeValue(forKey: evictHostID)
            else {
                break
            }
            previewHostAccessTicks.removeValue(forKey: evictHostID)
            evicted.terminate()
        }
    }

    // MARK: - Private Helpers

    private func nextTick() -> UInt64 {
        accessClock &+= 1
        return accessClock
    }

    private func insertBeforePreview(_ tab: ManagedTab) {
        if let previewIdx = tabs.firstIndex(where: { $0.kind == .preview }) {
            tabs.insert(tab, at: previewIdx)
        } else {
            tabs.append(tab)
        }
    }

    @discardableResult
    private func removePreviewTabIfMatching(item: AgentItem) -> Bool {
        guard let idx = tabs.firstIndex(where: {
            $0.kind == .preview
                && ($0.itemKey == item.key
                    || ($0.item?.pane.hostID == item.pane.hostID
                        && ($0.tmuxSplitTree?.root.contains(item.pane.paneID) ?? false)))
        }) else {
            return false
        }
        let removed = tabs.remove(at: idx)
        teardownPreviewSplits(in: removed)
        return removed.id == activeTabID
    }

    private func hydrateCommittedTab(_ tab: ManagedTab) {
        guard tab.kind == .committedTmux, tab.tmuxSlot == nil, let item = tab.item else { return }
        let deckID = "c_\(tab.id.uuidString.prefix(8).lowercased())"
        let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
        wireTmuxSlotCallbacks(slot)
        tab.tmuxSlot = slot
        if let ccSlot = slot as? TmuxCCSlot {
            wireControlModeLayoutTracking(ccSlot, in: tab)
        }
        startSlotSafely(slot)
    }

    private func evictCommittedTmuxIfNeeded() {
        let liveCommitted = tabs.filter { $0.kind == .committedTmux && $0.tmuxSlot != nil }
        let overflow = liveCommitted.count - maxCommittedTmuxSurfaces
        guard overflow > 0 else { return }

        // Never evict the currently active tab; never touch `.localNative` or `.preview`.
        let candidates = liveCommitted
            .filter { $0.id != activeTabID }
            .sorted { $0.lastAccessedTick < $1.lastAccessedTick }

        for tab in candidates.prefix(overflow) {
            teardownTmuxSlots(in: tab)
        }
    }

    public func focusTmuxPane(paneID: String, in tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              tab.kind != .localNative,
              let tree = tab.tmuxSplitTree,
              tree.root.contains(paneID)
        else { return }
        if tree.focusedPaneID != paneID {
            tab.zoomedRemotePaneID = nil
            tab.previousFocusedTmuxPaneID = tree.focusedPaneID
            tab.tmuxSplitTree = tree.focusing(paneID)
            if let ccSlot = tab.tmuxPaneSlots[paneID] as? TmuxCCSlot,
               let conn = ccSlot.activeCCConnection
            {
                Task {
                    await conn.runControlCommand("select-pane -t \(paneID)")
                }
            } else if let axonSlot = tab.tmuxPaneSlots[paneID] as? AxonTerminalSlot {
                onFocusAxonPane?(axonSlot.target.key)
            } else if let slot = tab.tmuxPaneSlots[paneID], slot.kind == .axonNative {
                onFocusAxonPane?(slot.target.key)
            }
            onChange?()
        }
    }

    private func primaryControlModeSlot(for tab: ManagedTab) -> TmuxCCSlot? {
        switch tab.kind {
        case .committedTmux:
            return tab.tmuxSlot as? TmuxCCSlot
        case .preview:
            guard let item = tab.item else { return nil }
            return previewSlotsByHost[Self.previewKey(for: item)] as? TmuxCCSlot
        case .localNative:
            return nil
        }
    }

    private func wireControlModeLayoutTracking(_ slot: TmuxCCSlot, in tab: ManagedTab) {
        slot.onConnected = { [weak self, weak tab] conn, _, paneID in
            guard let self, let tab else { return }
            self.attachLayoutTracking(connection: conn, paneID: paneID, to: tab)
        }
    }

    private func attachLayoutTracking(connection conn: TmuxCCConnection, paneID: String, to tab: ManagedTab) {
        Task { @MainActor [weak self, weak tab] in
            guard let self, let tab else { return }
            guard self.tabs.contains(where: { $0.id == tab.id }),
                  tab.item?.pane.paneID == paneID || (tab.tmuxSplitTree?.root.contains(paneID) ?? false)
            else { return }
            guard let update = await conn.fetchWindowLayout(paneID: paneID) else { return }
            guard self.tabs.contains(where: { $0.id == tab.id }),
                  tab.item?.pane.paneID == paneID || update.layout.paneIDs.contains(tab.item?.pane.paneID ?? "")
            else { return }
            self.teardownLayoutObserver(for: tab.id)
            let obsID = await conn.addLayoutObserver(windowID: update.windowID) { [weak self, weak tab] liveUpdate in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab, tab.tmuxWindowID == liveUpdate.windowID else { return }
                    self.applyTmuxLayout(liveUpdate, toTabID: tab.id, connection: conn)
                }
            }
            guard self.tabs.contains(where: { $0.id == tab.id }) else {
                await conn.removeLayoutObserver(obsID)
                return
            }
            if let prev = self.layoutObservers.updateValue((connection: conn, observerID: obsID), forKey: tab.id) {
                let oldConn = prev.connection
                let oldID = prev.observerID
                Task.detached(priority: .utility) {
                    await oldConn.removeLayoutObserver(oldID)
                }
            }
            self.applyTmuxLayout(update, toTabID: tab.id, connection: conn)
        }
    }

    private func syncSplitSizes(forTabID tabID: UUID, connection: TmuxCCConnection) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              let layout = tab.tmuxLayout,
              let winID = tab.tmuxWindowID
        else { return }
        var leafSizes: [String: (columns: Int, rows: Int)] = [:]
        for (pid, paneSlot) in tab.tmuxPaneSlots {
            guard let ccPane = paneSlot as? TmuxCCSlot else { continue }
            let vp = ccPane.lastViewportSize
            if vp.columns > 1 && vp.rows > 1 {
                leafSizes[pid] = vp
            }
        }
        guard let agg = TmuxLayoutParser.aggregateWindowSize(root: layout.root, leafSizes: leafSizes) else {
            return
        }
        let paneCommands = TmuxLayoutParser.paneResizeCommands(root: layout.root, leafSizes: leafSizes)
        let shouldRehydrate = tab.needsPostSplitRehydrate
        if shouldRehydrate {
            tab.needsPostSplitRehydrate = false
        }
        let slotsToRehydrate = shouldRehydrate ? tab.tmuxPaneSlots.values.compactMap { $0 as? TmuxCCSlot } : []
        Task { @MainActor [weak self] in
            await connection.setSplitWindowLayoutSize(
                windowID: winID,
                columns: agg.columns,
                rows: agg.rows,
                paneResizeCommands: paneCommands
            )
            guard !slotsToRehydrate.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, let tab = self.tabs.first(where: { $0.id == tabID }) else { return }
            let liveIDs = Set(tab.tmuxPaneSlots.values.map(\.id))
            for paneSlot in slotsToRehydrate where liveIDs.contains(paneSlot.id) {
                await paneSlot.rehydrate()
            }
        }
    }

    func applyTmuxLayout(_ update: TmuxWindowLayoutUpdate, toTabID tabID: UUID, connection: TmuxCCConnection) {
        guard let tab = tabs.first(where: { $0.id == tabID }), tab.kind != .localNative else { return }
        let leaves = update.layout.paneIDs
        let primarySlot = primaryControlModeSlot(for: tab)
        let previousRoot = tab.tmuxSplitTree?.root
        let previousFocus = tab.tmuxSplitTree?.focusedPaneID
        let previousPaneIDs = Set(tab.tmuxPaneSlots.keys)

        tab.tmuxWindowID = update.windowID
        tab.tmuxLayout = update.layout

        if leaves.count <= 1 {
            // Collapse back to single-pane rendering; if the old primary pane was killed,
            // promote the surviving pane slot so we never kill the live view.
            let survivingPaneID = leaves.first
            let survivingSlot = survivingPaneID.flatMap { tab.tmuxPaneSlots[$0] as? TmuxCCSlot }
            if let survivingSlot, survivingSlot.id != primarySlot?.id {
                if tab.kind == .committedTmux {
                    tab.tmuxSlot = survivingSlot
                } else if tab.kind == .preview, let item = tab.item {
                    previewSlotsByHost[Self.previewKey(for: item)] = survivingSlot
                }
                tab.item = survivingSlot.target
                tab.title = Self.displayTitle(for: survivingSlot.target)
                wireTmuxSlotCallbacks(survivingSlot)
                wireControlModeLayoutTracking(survivingSlot, in: tab)
                for (_, extraSlot) in tab.tmuxPaneSlots where extraSlot.id != survivingSlot.id {
                    extraSlot.terminate()
                }
                if let oldPrimary = primarySlot, oldPrimary.id != survivingSlot.id {
                    oldPrimary.terminate()
                }
                survivingSlot.managesWindowSize = true
                survivingSlot.onViewportSizeChange = nil
            } else {
                let primaryID = primarySlot?.id
                for (_, extraSlot) in tab.tmuxPaneSlots where extraSlot.id != primaryID {
                    extraSlot.terminate()
                }
                primarySlot?.managesWindowSize = true
                primarySlot?.onViewportSizeChange = nil
            }
            tab.tmuxPaneSlots.removeAll()
            tab.tmuxSplitTree = nil
            tab.zoomedRemotePaneID = nil
            tab.needsPostSplitRehydrate = false
            syncVisibility()
            onChange?()
            return
        }

        let leafSet = Set(leaves)
        let enteredOrChangedSplit = !(previousRoot?.hasSameStructure(as: update.layout.root) ?? false) || previousPaneIDs != leafSet
        if enteredOrChangedSplit {
            tab.needsPostSplitRehydrate = true
        }

        var nextSlots: [String: TmuxCCSlot] = [:]
        let primaryPaneID: String? = (tab.kind == .preview)
            ? (primarySlot?.target.pane.paneID ?? tab.item?.pane.paneID)
            : primarySlot?.target.pane.paneID

        // Terminate any slots whose paneID disappeared from the layout.
        for (existingPaneID, existingSlot) in tab.tmuxPaneSlots where !leafSet.contains(existingPaneID) {
            if existingSlot.id != primarySlot?.id {
                existingSlot.terminate()
            }
        }

        guard let baseItem = tab.item else { return }
        for paneID in leaves {
            let slot: TmuxCCSlot
            if let existing = tab.tmuxPaneSlots[paneID] as? TmuxCCSlot {
                slot = existing
            } else if paneID == primaryPaneID, let primarySlot {
                slot = primarySlot
            } else {
                var siblingPane = baseItem.pane
                siblingPane.paneID = paneID
                siblingPane.windowPaneCount = leaves.count
                let siblingItem = AgentItem(
                    key: "\(baseItem.pane.hostID):\(paneID)",
                    pane: siblingPane,
                    provider: .shell,
                    state: .idle,
                    displayName: baseItem.displayName,
                    dirName: baseItem.dirName
                )
                let deckID = "p_\(tab.id.uuidString.prefix(6).lowercased())_\(paneID.replacingOccurrences(of: "%", with: ""))"
                guard let created = slotFactory.makeControlModePaneSlot(item: siblingItem, deckID: deckID) else {
                    continue
                }
                created.managesWindowSize = false
                wireTmuxSlotCallbacks(created)
                startSlotSafely(created)
                slot = created
            }

            slot.managesWindowSize = false
            slot.onViewportSizeChange = { [weak self] _, _, _ in
                self?.syncSplitSizes(forTabID: tabID, connection: connection)
            }
            nextSlots[paneID] = slot
        }

        let existingPaneSet: Set<String> = previousPaneIDs.isEmpty
            ? Set([primaryPaneID].compactMap { $0 })
            : previousPaneIDs
        let newlyAddedPanes = leaves.filter { !existingPaneSet.contains($0) }

        let currentFocused = previousFocus
        let chosenFocus: String
        if !newlyAddedPanes.isEmpty {
            if let activePane = update.activePaneID, newlyAddedPanes.contains(activePane) {
                chosenFocus = activePane
            } else {
                chosenFocus = newlyAddedPanes.last!
            }
        } else if let currentFocused, leafSet.contains(currentFocused) {
            chosenFocus = currentFocused
        } else if let activePane = update.activePaneID, leafSet.contains(activePane) {
            chosenFocus = activePane
        } else if let primaryPaneID, leafSet.contains(primaryPaneID) {
            chosenFocus = primaryPaneID
        } else {
            chosenFocus = leaves[0]
        }

        tab.tmuxPaneSlots = nextSlots
        tab.tmuxSplitTree = SplitTree(root: update.layout.root, focusedPaneID: chosenFocus)
        if let zoomed = tab.zoomedRemotePaneID, !leafSet.contains(zoomed) {
            tab.zoomedRemotePaneID = nil
        }

        let sameStructure = (previousRoot?.hasSameStructure(as: update.layout.root) ?? false) && previousPaneIDs == leafSet
        let ratioChanged = previousRoot?.hasMateriallyDifferentRatios(from: update.layout.root, tolerance: 0.03) ?? true
        if !sameStructure || ratioChanged || previousFocus != chosenFocus {
            syncVisibility()
            onChange?()
        }
    }

    /// Synchronizes server-pushed `AxonWindowSummary` split trees into native Ghostty splits.
    @discardableResult
    public func syncAxonWindowLayouts(
        _ windowsByKey: [String: AxonWindowSummary],
        allItemsByKey: [String: AgentItem]
    ) -> Bool {
        var didChangeAny = false

        for tab in tabs where tab.kind != .localNative {
            guard let baseItem = tab.item, baseItem.isAxonBacked else { continue }
            let hostID = baseItem.pane.hostID
            let resolvedWindow: AxonWindowSummary? = {
                let winID = tab.tmuxWindowID ?? baseItem.pane.windowID
                if !winID.isEmpty, let direct = windowsByKey["\(hostID):\(winID)"] {
                    return direct
                }
                return windowsByKey.values.first {
                    $0.hostId == hostID && $0.splitTree.paneIDs.contains(baseItem.pane.paneID)
                }
            }()
            guard let window = resolvedWindow else { continue }

            let leaves = window.splitTree.paneIDs
            let leafSet = Set(leaves)
            let pKey = Self.previewKey(for: baseItem)
            let primarySlot: (any TmuxSlotHandle)? = (tab.kind == .committedTmux)
                ? tab.tmuxSlot
                : previewSlotsByHost[pKey]
            let previousRoot = tab.tmuxSplitTree?.root
            let previousFocus = tab.tmuxSplitTree?.focusedPaneID
            let previousPaneIDs = Set(tab.tmuxPaneSlots.keys)

            tab.tmuxWindowID = window.windowId
            let targetTree = window.splitTree.toSplitTree()

            if leaves.count <= 1 {
                if !tab.tmuxPaneSlots.isEmpty || tab.tmuxSplitTree != nil {
                    let survivingPaneID = leaves.first
                    let survivingSlot = survivingPaneID.flatMap { tab.tmuxPaneSlots[$0] }
                    if let survivingSlot, survivingSlot.id != primarySlot?.id {
                        if tab.kind == .committedTmux {
                            tab.tmuxSlot = survivingSlot
                        } else if tab.kind == .preview {
                            previewSlotsByHost[pKey] = survivingSlot
                        }
                        tab.item = survivingSlot.target
                        tab.title = Self.displayTitle(for: survivingSlot.target)
                        wireTmuxSlotCallbacks(survivingSlot)
                        var terminatedIDs = Set<UUID>()
                        for (_, extraSlot) in tab.tmuxPaneSlots where extraSlot.id != survivingSlot.id {
                            if terminatedIDs.insert(extraSlot.id).inserted {
                                extraSlot.terminate()
                            }
                        }
                        if let oldPrimary = primarySlot,
                           oldPrimary.id != survivingSlot.id,
                           terminatedIDs.insert(oldPrimary.id).inserted
                        {
                            oldPrimary.terminate()
                        }
                    } else {
                        let primaryID = primarySlot?.id
                        for (_, extraSlot) in tab.tmuxPaneSlots where extraSlot.id != primaryID {
                            extraSlot.terminate()
                        }
                    }
                    tab.tmuxPaneSlots.removeAll()
                    tab.tmuxSplitTree = nil
                    tab.zoomedRemotePaneID = nil
                    didChangeAny = true
                }
                continue
            }

            // Terminate slots whose pane vanished from the split tree.
            for (existingPaneID, existingSlot) in tab.tmuxPaneSlots where !leafSet.contains(existingPaneID) {
                if existingSlot.id != primarySlot?.id {
                    existingSlot.terminate()
                }
            }

            var nextSlots: [String: any TmuxSlotHandle] = [:]
            let primaryPaneID = primarySlot?.target.pane.paneID ?? baseItem.pane.paneID

            for paneID in leaves {
                let siblingKey = "\(hostID):\(paneID)"
                let resolvedSibling: AgentItem = {
                    if let known = allItemsByKey[siblingKey] {
                        return known
                    }
                    var siblingPane = baseItem.pane
                    siblingPane.paneID = paneID
                    siblingPane.windowID = window.windowId
                    siblingPane.windowPaneCount = leaves.count
                    return AgentItem(
                        key: siblingKey,
                        pane: siblingPane,
                        provider: .shell,
                        state: .idle,
                        displayName: baseItem.displayName,
                        dirName: baseItem.dirName
                    )
                }()

                if let existing = tab.tmuxPaneSlots[paneID] {
                    existing.updateMetadata(from: resolvedSibling)
                    nextSlots[paneID] = existing
                } else if paneID == primaryPaneID, let primarySlot {
                    primarySlot.updateMetadata(from: resolvedSibling)
                    nextSlots[paneID] = primarySlot
                } else {
                    let deckID = "ax_\(tab.id.uuidString.prefix(6).lowercased())_\(paneID.prefix(8))"
                    let created = slotFactory.makeTmuxSlot(item: resolvedSibling, deckID: deckID)
                    wireTmuxSlotCallbacks(created)
                    startSlotSafely(created)
                    nextSlots[paneID] = created
                }
            }

            let existingPaneSet: Set<String> = previousPaneIDs.isEmpty
                ? Set([primaryPaneID])
                : previousPaneIDs
            let newlyAddedPanes = leaves.filter { !existingPaneSet.contains($0) }

            let chosenFocus: String
            if !newlyAddedPanes.isEmpty {
                if newlyAddedPanes.contains(targetTree.focusedPaneID) {
                    chosenFocus = targetTree.focusedPaneID
                } else {
                    chosenFocus = newlyAddedPanes.last!
                }
            } else if let current = previousFocus, leafSet.contains(current) {
                chosenFocus = current
            } else if leafSet.contains(targetTree.focusedPaneID) {
                chosenFocus = targetTree.focusedPaneID
            } else if leafSet.contains(primaryPaneID) {
                chosenFocus = primaryPaneID
            } else {
                chosenFocus = leaves[0]
            }

            tab.tmuxPaneSlots = nextSlots
            tab.tmuxSplitTree = SplitTree(root: targetTree.root, focusedPaneID: chosenFocus)
            if let zoomed = tab.zoomedRemotePaneID, !leafSet.contains(zoomed) {
                tab.zoomedRemotePaneID = nil
            }

            let sameStructure = (previousRoot?.hasSameStructure(as: targetTree.root) ?? false) && previousPaneIDs == leafSet
            let ratioChanged = previousRoot?.hasMateriallyDifferentRatios(from: targetTree.root, tolerance: 0.03) ?? true
            if !sameStructure || ratioChanged || previousFocus != chosenFocus {
                didChangeAny = true
            }
        }

        if didChangeAny {
            syncVisibility()
            onChange?()
        }
        return didChangeAny
    }

    private func teardownPreviewSplits(in tab: ManagedTab) {
        teardownLayoutObserver(for: tab.id)
        let warmIDs = Set(previewSlotsByHost.values.map(\.id))
        for paneSlot in tab.tmuxPaneSlots.values {
            if warmIDs.contains(paneSlot.id) {
                if let ccPane = paneSlot as? TmuxCCSlot {
                    ccPane.managesWindowSize = true
                    ccPane.onViewportSizeChange = nil
                }
            } else {
                paneSlot.terminate()
            }
        }
        tab.tmuxPaneSlots.removeAll()
        tab.tmuxSplitTree = nil
        tab.zoomedRemotePaneID = nil
        tab.tmuxLayout = nil
        tab.tmuxWindowID = nil
        tab.previousFocusedTmuxPaneID = nil
        tab.needsPostSplitRehydrate = false
    }

    private func teardownTmuxSlots(in tab: ManagedTab) {
        teardownLayoutObserver(for: tab.id)
        let primaryID = tab.tmuxSlot?.id
        for (_, paneSlot) in tab.tmuxPaneSlots where paneSlot.id != primaryID {
            paneSlot.terminate()
        }
        tab.tmuxPaneSlots.removeAll()
        tab.tmuxSplitTree = nil
        tab.zoomedRemotePaneID = nil
        tab.tmuxLayout = nil
        tab.tmuxWindowID = nil
        tab.previousFocusedTmuxPaneID = nil
        tab.needsPostSplitRehydrate = false
        tab.tmuxSlot?.terminate()
        tab.tmuxSlot = nil
    }

    private func teardownLayoutObserver(for tabID: UUID) {
        guard let entry = layoutObservers.removeValue(forKey: tabID) else { return }
        let conn = entry.connection
        let obsID = entry.observerID
        Task.detached(priority: .utility) {
            await conn.removeLayoutObserver(obsID)
        }
    }

    private func startSlotSafely(_ slot: any SurfaceSlotHandle) {
        do {
            try slot.start()
        } catch {
            NSLog("Nekox failed to start terminal slot (%@): %@", slot.id.uuidString, String(describing: error))
        }
    }

    private func wireLocalSlotCallbacks(_ slot: any SurfaceSlotHandle, in tab: ManagedTab) {
        slot.onTitleChange = { [weak self, weak tab] _ in
            guard let self, let tab else { return }
            if tab.splitTree?.focusedPaneID == slot.id {
                tab.title = slot.title
                self.onChange?()
            }
        }
        slot.onFocusChange = { [weak self, weak tab] focused in
            guard focused, let self, let tab else { return }
            self.focusLocalPane(paneID: slot.id, in: tab.id)
        }
        slot.onExit = { [weak self, weak tab] _ in
            guard let self, let tab else { return }
            self.closeLocalPane(paneID: slot.id, in: tab.id)
        }
        slot.onHoverLinkChange = { [weak self, weak slot] url in
            guard let self, let slot, let active = self.activeTab, self.activeSlot(for: active)?.id == slot.id else {
                return
            }
            self.onHoverLinkChange?(url)
        }
    }

    private func wireTmuxSlotCallbacks(_ slot: any TmuxSlotHandle) {
        slot.onTitleChange = { [weak self] _ in
            self?.onChange?()
        }
        slot.onLoadingChange = { [weak self] _ in
            self?.onChange?()
        }
        slot.onHoverLinkChange = { [weak self, weak slot] url in
            guard let self, let slot else { return }
            guard self.activeSurfaceSlots().contains(where: { $0.id == slot.id }) else { return }
            self.onHoverLinkChange?(url)
        }
        if let reporter = slot as? any ConnectionStateReporting {
            reporter.onConnectionStateChange = { [weak self] _ in
                self?.onChange?()
            }
        }
        slot.onExit = { [weak self, weak slot] _ in
            guard let self, let slot else { return }
            self.handleTmuxSlotExit(slotID: slot.id)
        }
    }

    private func handleTmuxSlotExit(slotID: UUID) {
        if let tab = tabs.first(where: { $0.kind == .committedTmux && $0.tmuxSlot?.id == slotID }) {
            teardownTmuxSlots(in: tab)
            onChange?()
            return
        }
        if let entry = previewSlotsByHost.first(where: { $0.value.id == slotID }) {
            previewSlotsByHost.removeValue(forKey: entry.key)
            previewHostAccessTicks.removeValue(forKey: entry.key)
            onChange?()
        }
    }

    private static func displayTitle(for item: AgentItem) -> String {
        let name = item.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let win = item.pane.windowName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !win.isEmpty { return win }
        return item.pane.paneID
    }
}
