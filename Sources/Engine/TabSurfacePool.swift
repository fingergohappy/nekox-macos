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
    private let isLocalAxonHost: @MainActor (String) -> Bool

    public init(
        controller: TerminalController,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        scriptRunner: any ScriptRunning = ShellRunner(),
        ccSessionManager: TmuxCCSessionManager? = nil,
        hostConfigProvider: (@MainActor (String) -> HostConfig?)? = nil,
        axonEndpointProvider: (@MainActor () -> AxonEndpoint?)? = nil,
        initialViewportProvider: (@MainActor () -> (columns: Int, rows: Int)?)? = nil,
        isLocalAxonHost: @escaping @MainActor (String) -> Bool = { _ in false }
    ) {
        self.isLocalAxonHost = isLocalAxonHost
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
                initialViewport: initialViewportProvider?(),
                isLocalHost: isLocalAxonHost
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

/// A pane that the user has asked Axon for. It is on the screen from the start, also before Axon tells of it.
@MainActor
final class NewAxonPane {
    /// Its name in the tab until Axon has given it one.
    private let temporaryID: String
    /// The pane that was split.
    fileprivate(set) var source: String
    let axis: SplitAxis
    let slot: AxonTerminalSlot
    fileprivate(set) var paneID: String?
    fileprivate var toldAt: ContinuousClock.Instant?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isDecided = false

    init(id: String, source: String, axis: SplitAxis, slot: AxonTerminalSlot) {
        temporaryID = id
        self.source = source
        self.axis = axis
        self.slot = slot
    }

    var id: String { paneID ?? temporaryID }

    fileprivate func decide() {
        isDecided = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Until Axon has made the pane or has refused it.
    func wait() async {
        if !isDecided { await withCheckedContinuation { waiting.append($0) } }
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
    public var splitTree: SplitTree<UUID>? { didSet { noteUse(of: splitTree?.focusedPaneID) } }
    public var localSlots: [UUID: any SurfaceSlotHandle] = [:]

    // `.committedTmux` and `.preview`
    public var item: AgentItem?
    // `.committedTmux` only (`nil` when LRU-evicted; metadata stays intact for transparent reconnect).
    public var tmuxSlot: (any TmuxSlotHandle)?
    // Native Ghostty split state for multi-pane `tmux -C` or `axon` windows.
    public var tmuxWindowID: String?
    public var tmuxLayout: TmuxParsedLayout?
    public var tmuxSplitTree: SplitTree<String>? { didSet { noteUse(of: tmuxSplitTree?.focusedPaneID) } }
    public var tmuxPaneSlots: [String: any TmuxSlotHandle] = [:]
    public var previousFocusedTmuxPaneID: String?
    public var pendingUserSplitAt: ContinuousClock.Instant?
    public var needsPostSplitRehydrate: Bool = false
    /// Until they are in the tree that Axon tells.
    var newAxonPanes: [NewAxonPane] = []
    /// Panes that are closed here already, and until when they are left out of what their host tells.
    var closingPanes: [String: ContinuousClock.Instant] = [:]
    /// The panes that had the focus, the last one first.
    @ObservationIgnored private var usedPanes: [AnyHashable] = []
    var isTmuxZoomed = false
    var tmuxLayoutUpdates = 0

    private func noteUse(of pane: (some Hashable)?) {
        guard let pane, usedPanes.first != AnyHashable(pane) else { return }
        usedPanes.removeAll { $0 == AnyHashable(pane) }
        usedPanes.insert(pane, at: 0)
        if usedPanes.count > 50 { usedPanes.removeLast() }
    }

    func recentPanes<ID: Hashable>() -> [ID] { usedPanes.compactMap { $0.base as? ID } }

    /// The same panes get other names when Axon has made one, and when the tab begins or ends to be a composite.
    fileprivate func renamePanes(_ names: [some Hashable: some Hashable]) {
        let names = Dictionary(uniqueKeysWithValues: names.map { (AnyHashable($0), AnyHashable($1)) })
        usedPanes = usedPanes.map { names[$0] ?? $0 }
    }

    public func consumePendingUserSplit(now: ContinuousClock.Instant = .now) -> Bool {
        guard let markedAt = pendingUserSplitAt else { return false }
        pendingUserSplitAt = nil
        return markedAt.duration(to: now) <= .seconds(5)
    }
    public var zoomedLocalPaneID: UUID?
    public var zoomedRemotePaneID: String?
    // Client-side docked composite splits (supports cross-host & cross-backend without mutating remote topology).
    public var dockedSplitTree: SplitTree<UUID>? { didSet { noteUse(of: dockedSplitTree?.focusedPaneID) } }
    public var dockedSlots: [UUID: any SurfaceSlotHandle] = [:]
    public var dockedPrimarySlotID: UUID?
    public var zoomedDockedPaneID: UUID?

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

    public var isDockedComposite: Bool {
        dockedSplitTree != nil && !dockedSlots.isEmpty
    }

    public var focusedDockedSlot: (any SurfaceSlotHandle)? {
        guard let tree = dockedSplitTree else { return nil }
        return dockedSlots[tree.focusedPaneID]
    }

    public var paneCount: Int {
        if let dockedSplitTree {
            return dockedSplitTree.paneCount
        }
        switch kind {
        case .localNative:
            return splitTree?.paneCount ?? localSlots.count
        case .preview, .committedTmux:
            return max(1, tmuxSplitTree?.paneCount ?? 1)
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

    public var activePaneIDInfo: (fullID: String, isAxon: Bool)? {
        if isDockedComposite, let slot = focusedDockedSlot as? any TmuxSlotHandle {
            let id = slot.target.pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : (id, slot.target.isAxonBacked)
        }
        if let tree = tmuxSplitTree {
            if let slot = tmuxPaneSlots[tree.focusedPaneID] {
                if (slot as? AxonTerminalSlot)?.isAwaitingPane == true { return nil }
                let id = slot.target.pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
                return id.isEmpty ? nil : (id, slot.target.isAxonBacked)
            }
            let id = tree.focusedPaneID.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : (id, item?.isAxonBacked ?? false)
        }
        if let item {
            let id = item.pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? nil : (id, item.isAxonBacked)
        }
        return nil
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
    static let maxOpenedItemKeys = 64

    public let maxCommittedTmuxSurfaces: Int
    public let maxPreviewSlots: Int
    public private(set) var tabs: [ManagedTab] = []
    public private(set) var activeTabID: UUID?
    public private(set) var previewSlotsByHost: [String: any TmuxSlotHandle] = [:]
    /// The agents and shells that had the focus in the terminal, the last one first. Closing its tab takes one out.
    @ObservationIgnored
    public private(set) var openedItemKeys: [String] = []

    @ObservationIgnored
    public var onChange: (() -> Void)?
    @ObservationIgnored
    public var onHoverLinkChange: ((String?) -> Void)?
    /// A path that the user clicked in the pane with this key.
    var onOpenDocument: ((_ path: String, _ paneKey: String) -> Void)?
    @ObservationIgnored
    public var onFocusAxonPane: ((String) -> Void)?

    @ObservationIgnored
    private let slotFactory: any TabSurfaceSlotFactory
    @ObservationIgnored
    private let poolInstanceTag: String
    @ObservationIgnored
    private var accessClock: UInt64 = 0
    /// Closed panes, and who got the focus then.
    @ObservationIgnored
    private var heirKeys: [String: String] = [:]
    @ObservationIgnored
    private var previewHostAccessTicks: [String: UInt64] = [:]
    @ObservationIgnored
    private var previewSwitchTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored
    private var layoutObservers: [UUID: (connection: TmuxCCConnection, observerID: UUID)] = [:]
    @ObservationIgnored
    private var pendingDockedViewportOverride: (columns: Int, rows: Int)?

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
        if let override = pendingDockedViewportOverride {
            return override
        }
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
        // A merged tab can hold the pane next to others. Show the tab with the focus on that pane.
        for tab in tabs where tab.isDockedComposite {
            guard let slotID = tab.dockedSplitTree?.paneIDs.first(where: {
                (tab.dockedSlots[$0] as? any TmuxSlotHandle)?.target.key == item.key
            }) else { continue }
            focusDockedPane(paneID: slotID, in: tab.id)
            activateTab(id: tab.id)
            return tab
        }

        // Avoid duplicating a pane (or sibling pane inside the same split window) already pinned in a committed tab.
        if let existingCommitted = tabs.first(where: { $0.kind == .committedTmux && !$0.isDockedComposite && $0.itemKey == item.key }) {
            existingCommitted.item = item
            existingCommitted.title = Self.displayTitle(for: item)
            existingCommitted.tmuxSlot?.updateMetadata(from: item)
            activateTab(id: existingCommitted.id)
            focusTmuxPane(paneID: item.pane.paneID, in: existingCommitted.id)
            return existingCommitted
        }
        if let existingSplitCommitted = tabs.first(where: {
            $0.kind == .committedTmux && !$0.isDockedComposite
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
                previewSwitchTasks.removeValue(forKey: pKey)?.cancel()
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
                previewSwitchTasks.removeValue(forKey: pKey)?.cancel()
                previewSwitchTasks[pKey] = Task { @MainActor [weak existingHostSlot, weak previewTab] in
                    // The user can be back at the first pane, or further on, before this starts.
                    guard !Task.isCancelled, previewTab?.itemKey == item.key else { return }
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
        // Focus existing docked composite split pane if the target item is already docked inside any tab.
        for existingDocked in tabs {
            guard let dockedTree = existingDocked.dockedSplitTree,
                  !existingDocked.dockedSlots.isEmpty,
                  let dockedPaneID = dockedTree.paneIDs.first(where: {
                      (existingDocked.dockedSlots[$0] as? any TmuxSlotHandle)?.target.key == item.key
                  })
            else { continue }
            if activate {
                activeTabID = existingDocked.id
                existingDocked.lastAccessedTick = nextTick()
                focusDockedPane(paneID: dockedPaneID, in: existingDocked.id)
            }
            removePreviewTabIfMatching(item: item)
            evictCommittedTmuxIfNeeded()
            syncVisibility()
            onChange?()
            return existingDocked
        }

        // Deduplicate by item.key or sibling pane inside an existing split tab.
        if let existing = tabs.first(where: { $0.kind == .committedTmux && !$0.isDockedComposite && $0.itemKey == item.key }) {
            existing.item = item
            existing.title = Self.displayTitle(for: item)
            existing.tmuxSlot?.updateMetadata(from: item)
            if existing.tmuxSlot == nil {
                hydrateCommittedTab(existing)
            }
            if activate {
                activeTabID = existing.id
                existing.lastAccessedTick = nextTick()
                // The focus can be on another pane of its split.
                focusTmuxPane(paneID: item.pane.paneID, in: existing.id)
            }
            // If preview was showing the same item/window, remove the duplicate preview tab.
            removePreviewTabIfMatching(item: item)
            evictCommittedTmuxIfNeeded()
            syncVisibility()
            onChange?()
            return existing
        }

        if let existingSplit = tabs.first(where: {
            $0.kind == .committedTmux && !$0.isDockedComposite
                && $0.item?.pane.hostID == item.pane.hostID
                && ($0.tmuxSplitTree?.root.contains(item.pane.paneID) ?? false)
        }) {
            if existingSplit.tmuxSlot == nil {
                hydrateCommittedTab(existingSplit)
            }
            if activate {
                activeTabID = existingSplit.id
                existingSplit.lastAccessedTick = nextTick()
                focusTmuxPane(paneID: item.pane.paneID, in: existingSplit.id)
            }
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
                focusTmuxPane(paneID: item.pane.paneID, in: tab.id)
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
        guard let tab = activeTab, !tab.isDockedComposite, tab.kind == .localNative, let tree = tab.splitTree else {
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

    @discardableResult
    public func splitFocusedLocalInDockedComposite(axis: SplitAxis) -> (any SurfaceSlotHandle)? {
        guard let tab = activeTab,
              tab.isDockedComposite,
              let dockedTree = tab.dockedSplitTree,
              let focusedLocal = tab.localSlots[dockedTree.focusedPaneID]
        else {
            return nil
        }
        let cwd = focusedLocal.workingDirectory
        let newSlot = slotFactory.makeLocalSlot(workingDirectory: cwd, initialTitle: "zsh")
        wireLocalSlotCallbacks(newSlot, in: tab)
        tab.localSlots[newSlot.id] = newSlot
        tab.dockedSlots[newSlot.id] = newSlot
        tab.dockedSplitTree = dockedTree.splittingFocused(axis: axis, newPaneID: newSlot.id)
        tab.zoomedDockedPaneID = nil
        if tab.kind == .localNative {
            tab.title = newSlot.title
        }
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

        guard let remainingTree = tree.closing(paneID, recent: tab.recentPanes()) else {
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

    // MARK: - Client-Side Docked Composite Splits

    public func dockedItemKeys(in tab: ManagedTab) -> Set<String> {
        var keys = Set<String>()
        if let dockedTree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            for slotID in dockedTree.paneIDs {
                if let tmuxSlot = tab.dockedSlots[slotID] as? any TmuxSlotHandle {
                    keys.insert(tmuxSlot.target.key)
                }
            }
            return keys
        }
        if let itemKey = tab.itemKey {
            keys.insert(itemKey)
        }
        if let slotKey = tab.tmuxSlot?.target.key {
            keys.insert(slotKey)
        }
        for slot in tab.tmuxPaneSlots.values {
            keys.insert(slot.target.key)
        }
        return keys
    }

    @discardableResult
    public func dockPane(
        item: AgentItem,
        position: DockSplitPosition,
        in tabID: UUID
    ) -> (any SurfaceSlotHandle)? {
        guard var tab = tabs.first(where: { $0.id == tabID }) else { return nil }

        // Promote a preview tab before composing docked splits so preview browsing won't overwrite it.
        if tab.kind == .preview, let existingItem = tab.item {
            tab = commit(item: existingItem, activate: true)
        }

        // Prevent duplicate docking of the same remote item in the same tab.
        if let dockedTree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            if let existingID = dockedTree.paneIDs.first(where: {
                (tab.dockedSlots[$0] as? any TmuxSlotHandle)?.target.key == item.key
            }) {
                focusDockedPane(paneID: existingID, in: tab.id)
                return tab.dockedSlots[existingID]
            }
        } else if tab.kind != .localNative {
            if let existingPaneID = tab.tmuxPaneSlots.first(where: { $0.value.target.key == item.key })?.key {
                focusTmuxPane(paneID: existingPaneID, in: tab.id)
                return tab.tmuxPaneSlots[existingPaneID]
            }
            if tab.itemKey == item.key || tab.tmuxSlot?.target.key == item.key {
                return activeSlot(for: tab)
            }
        }

        // Bootstrap dockedSplitTree / dockedSlots from the tab's existing panes on first pull.
        if tab.dockedSplitTree == nil || tab.dockedSlots.isEmpty {
            switch tab.kind {
            case .localNative:
                guard let localTree = tab.splitTree, !tab.localSlots.isEmpty else { return nil }
                tab.dockedSlots = tab.localSlots
                tab.dockedSplitTree = localTree
                tab.dockedPrimarySlotID = localTree.focusedPaneID
            case .committedTmux:
                if tab.tmuxSlot == nil {
                    hydrateCommittedTab(tab)
                }
                teardownLayoutObserver(for: tab.id)
                if let tmuxTree = tab.tmuxSplitTree, !tab.tmuxPaneSlots.isEmpty,
                   let mappedRoot = tmuxTree.root.map({ tab.tmuxPaneSlots[$0]?.id })
                {
                    var slots: [UUID: any SurfaceSlotHandle] = [:]
                    for slot in tab.tmuxPaneSlots.values {
                        slots[slot.id] = slot
                        if let ccSlot = slot as? TmuxCCSlot {
                            ccSlot.managesWindowSize = false
                            ccSlot.onViewportSizeChange = nil
                        }
                    }
                    let focusedUUID = tab.tmuxPaneSlots[tmuxTree.focusedPaneID]?.id ?? mappedRoot.paneIDs[0]
                    tab.renamePanes(tab.tmuxPaneSlots.mapValues(\.id))
                    tab.dockedSlots = slots
                    tab.dockedSplitTree = SplitTree(root: mappedRoot, focusedPaneID: focusedUUID)
                    tab.dockedPrimarySlotID = tab.tmuxSlot?.id ?? focusedUUID
                } else if let primary = tab.tmuxSlot {
                    if let ccSlot = primary as? TmuxCCSlot {
                        ccSlot.onViewportSizeChange = nil
                    }
                    tab.dockedSlots = [primary.id: primary]
                    tab.dockedSplitTree = SplitTree(rootPaneID: primary.id)
                    tab.dockedPrimarySlotID = primary.id
                } else {
                    return nil
                }
            case .preview:
                return nil
            }
        }

        guard let currentTree = tab.dockedSplitTree else { return nil }
        if let baseVP = lastKnownSinglePaneViewport, baseVP.columns >= 4, baseVP.rows >= 4 {
            switch position.axis {
            case .horizontal:
                pendingDockedViewportOverride = (columns: max(20, baseVP.columns / 2), rows: baseVP.rows)
            case .vertical:
                pendingDockedViewportOverride = (columns: baseVP.columns, rows: max(8, baseVP.rows / 2))
            }
        }
        defer { pendingDockedViewportOverride = nil }
        let deckID = "dock_\(tab.id.uuidString.prefix(6).lowercased())_\(UUID().uuidString.prefix(4).lowercased())"
        let pulled = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
        if let ccSlot = pulled as? TmuxCCSlot {
            ccSlot.onViewportSizeChange = nil
        }
        wireTmuxSlotCallbacks(pulled)
        startSlotSafely(pulled)

        tab.dockedSlots[pulled.id] = pulled
        tab.dockedSplitTree = currentTree.splittingFocused(position: position, newPaneID: pulled.id)
        tab.zoomedDockedPaneID = nil
        tab.lastAccessedTick = nextTick()
        syncVisibility()
        onChange?()
        return pulled
    }

    public func focusDockedPane(paneID: UUID, in tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              let tree = tab.dockedSplitTree,
              tree.root.contains(paneID)
        else { return }
        if tree.focusedPaneID != paneID {
            tab.zoomedDockedPaneID = nil
            tab.dockedSplitTree = tree.focusing(paneID)
            if let focused = tab.dockedSlots[paneID] {
                if tab.kind == .localNative && tab.localSlots[paneID] != nil {
                    tab.title = focused.title
                }
            }
            onChange?()
        }
    }

    @discardableResult
    public func undockPane(paneID: UUID, in tabID: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              let tree = tab.dockedSplitTree,
              tree.root.contains(paneID)
        else { return false }

        let removedSlot = tab.dockedSlots.removeValue(forKey: paneID)
        if let removed = removedSlot as? any TmuxSlotHandle {
            openedItemKeys.removeAll { $0 == removed.target.key }
        }
        tab.localSlots.removeValue(forKey: paneID)
        if let tmuxKey = tab.tmuxPaneSlots.first(where: { $0.value.id == paneID })?.key {
            tab.tmuxPaneSlots.removeValue(forKey: tmuxKey)
        }
        if tab.tmuxSlot?.id == paneID {
            tab.tmuxSlot = nil
        }
        removedSlot?.terminate()

        guard let remainingTree = tree.closing(paneID, recent: tab.recentPanes()) else {
            closeTab(id: tabID)
            return true
        }

        tab.dockedSplitTree = remainingTree
        if tab.zoomedDockedPaneID == paneID || remainingTree.paneCount <= 1 {
            tab.zoomedDockedPaneID = nil
        }

        // Collapse back to a normal non-docked tab when surviving panes are homogeneous.
        let survivingIDs = remainingTree.paneIDs
        let allLocal = survivingIDs.allSatisfy { tab.localSlots[$0] != nil }
        let remoteSurvivors: [any TmuxSlotHandle] = survivingIDs.compactMap { tab.dockedSlots[$0] as? any TmuxSlotHandle }
        let allRemote = (remoteSurvivors.count == survivingIDs.count)

        if allLocal && tab.kind == .localNative {
            tab.splitTree = remainingTree
            tab.zoomedLocalPaneID = nil
            if let focused = tab.dockedSlots[remainingTree.focusedPaneID] {
                tab.title = focused.title
            }
            tab.dockedSplitTree = nil
            tab.dockedSlots.removeAll()
            tab.dockedPrimarySlotID = nil
        } else if allRemote && tab.kind == .committedTmux, let firstRemote = remoteSurvivors.first {
            if remainingTree.paneCount == 1 {
                if tab.tmuxSlot?.id != firstRemote.id {
                    tab.tmuxSlot = firstRemote
                    tab.item = firstRemote.target
                    tab.title = Self.displayTitle(for: firstRemote.target)
                    wireTmuxSlotCallbacks(firstRemote)
                }
                tab.tmuxSplitTree = nil
                tab.tmuxPaneSlots.removeAll()
                tab.dockedSplitTree = nil
                tab.dockedSlots.removeAll()
                tab.dockedPrimarySlotID = nil
                if let ccSlot = firstRemote as? TmuxCCSlot {
                    ccSlot.managesWindowSize = true
                    ccSlot.onViewportSizeChange = nil
                    wireControlModeLayoutTracking(ccSlot, in: tab)
                    if let conn = ccSlot.activeCCConnection {
                        attachLayoutTracking(connection: conn, paneID: ccSlot.target.pane.paneID, to: tab)
                    }
                }
            } else {
                let targetHost = firstRemote.target.pane.hostID
                let targetWinID = firstRemote.target.pane.windowID ?? ""
                let sameWindow = !targetWinID.isEmpty && remoteSurvivors.allSatisfy {
                    $0.target.pane.hostID == targetHost && ($0.target.pane.windowID ?? "") == targetWinID
                }
                if sameWindow,
                   let mappedRoot = remainingTree.root.map({ (tab.dockedSlots[$0] as? any TmuxSlotHandle)?.target.pane.paneID })
                {
                    let focusedPaneID = (tab.dockedSlots[remainingTree.focusedPaneID] as? any TmuxSlotHandle)?.target.pane.paneID
                        ?? mappedRoot.paneIDs[0]
                    var nextPaneSlots: [String: any TmuxSlotHandle] = [:]
                    for slot in remoteSurvivors {
                        nextPaneSlots[slot.target.pane.paneID] = slot
                        wireTmuxSlotCallbacks(slot)
                    }
                    let primary = nextPaneSlots[focusedPaneID] ?? firstRemote
                    let targetTabID = tab.id
                    tab.renamePanes(Dictionary(uniqueKeysWithValues: nextPaneSlots.map { ($1.id, $0) }))
                    tab.tmuxWindowID = targetWinID
                    tab.tmuxSplitTree = SplitTree(root: mappedRoot, focusedPaneID: focusedPaneID)
                    tab.tmuxPaneSlots = nextPaneSlots
                    tab.tmuxSlot = primary
                    tab.item = primary.target
                    tab.title = Self.displayTitle(for: primary.target)
                    tab.dockedSplitTree = nil
                    tab.dockedSlots.removeAll()
                    tab.dockedPrimarySlotID = nil

                    let sharedConn = remoteSurvivors.compactMap { ($0 as? TmuxCCSlot)?.activeCCConnection }.first
                    for slot in remoteSurvivors {
                        if let ccSlot = slot as? TmuxCCSlot {
                            ccSlot.managesWindowSize = false
                            if let conn = ccSlot.activeCCConnection ?? sharedConn {
                                ccSlot.onViewportSizeChange = { [weak self] _, _, _ in
                                    self?.syncSplitSizes(forTabID: targetTabID, connection: conn)
                                }
                            }
                        }
                    }
                    if let primaryCC = primary as? TmuxCCSlot {
                        wireControlModeLayoutTracking(primaryCC, in: tab)
                        if let conn = primaryCC.activeCCConnection ?? sharedConn {
                            attachLayoutTracking(connection: conn, paneID: primaryCC.target.pane.paneID, to: tab)
                        }
                    }
                }
            }
        }

        syncVisibility()
        onChange?()
        return true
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
        let closedKeys = dockedItemKeys(in: tab)
        openedItemKeys.removeAll { closedKeys.contains($0) }
        var terminatedIDs = Set<UUID>()

        func terminateOnce(_ slot: any SurfaceSlotHandle) {
            if terminatedIDs.insert(slot.id).inserted {
                slot.terminate()
            }
        }

        for slot in tab.dockedSlots.values {
            terminateOnce(slot)
        }
        tab.dockedSlots.removeAll()
        tab.dockedSplitTree = nil
        tab.dockedPrimarySlotID = nil
        tab.zoomedDockedPaneID = nil

        switch tab.kind {
        case .localNative:
            for slot in tab.localSlots.values {
                terminateOnce(slot)
            }
            tab.localSlots.removeAll()
        case .committedTmux:
            // Only closes the local viewer and detaches `_nx_`; never kills remote processes.
            teardownTmuxSlots(in: tab, alreadyTerminated: &terminatedIDs)
        case .preview:
            teardownPreviewSplits(in: tab)
            if let item = tab.item {
                let pKey = Self.previewKey(for: item)
                previewHostAccessTicks.removeValue(forKey: pKey)
                if let slot = previewSlotsByHost.removeValue(forKey: pKey) {
                    terminateOnce(slot)
                }
            }
        }

        if activeTabID == id {
            if tabs.isEmpty {
                activeTabID = nil
            } else {
                let nextIdx = min(idx, tabs.count - 1)
                let nextTab = tabs[nextIdx]
                if nextTab.kind == .committedTmux && !nextTab.isDockedComposite && nextTab.tmuxSlot == nil {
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
        if let tree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            if let zoomed = tab.zoomedDockedPaneID, tree.paneCount > 1, let slot = tab.dockedSlots[zoomed] {
                return slot
            }
            return tab.dockedSlots[tree.focusedPaneID]
        }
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

    /// The agent or shell that has the focus in the active tab. Nil for a local terminal.
    public var focusedItemKey: String? {
        guard let tab = activeTab else { return nil }
        if let focusedDocked = tab.focusedDockedSlot as? any TmuxSlotHandle {
            return focusedDocked.target.key
        }
        guard tab.kind != .localNative else { return nil }
        if let focusedPaneID = tab.tmuxSplitTree?.focusedPaneID,
           let hostID = tab.item?.pane.hostID
        {
            // The sidebar has no row for a new pane yet.
            let new = tab.newAxonPanes.first { $0.id == focusedPaneID && $0.paneID == nil }
            return "\(hostID):\(new?.source ?? focusedPaneID)"
        }
        return tab.itemKey
    }

    public func noteOpened(key: String) {
        guard openedItemKeys.first != key else { return }
        openedItemKeys.removeAll { $0 == key }
        openedItemKeys.insert(key, at: 0)
        // Previews and windows that close by themselves have no tab to close, so they stay until then.
        if openedItemKeys.count > Self.maxOpenedItemKeys { openedItemKeys.removeLast() }
    }

    /// The agents and shells on screen: every pane of the active tab, or only the zoomed one.
    public var visibleItemKeys: Set<String> {
        // The terminal of a preview follows a moment after the tab.
        if let tab = activeTab, tab.kind == .preview, tab.tmuxPaneSlots.isEmpty {
            return tab.itemKey.map { [$0] } ?? []
        }
        return Set(activeSurfaceSlots().compactMap { ($0 as? any TmuxSlotHandle)?.target.key })
    }

    public func activeSurfaceSlots() -> [any SurfaceSlotHandle] {
        guard let tab = activeTab else { return [] }
        if let tree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            if let zoomed = tab.zoomedDockedPaneID, tree.paneCount > 1, let slot = tab.dockedSlots[zoomed] {
                return [slot]
            }
            return Array(tab.dockedSlots.values)
        }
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
            for slot in tab.dockedSlots.values where seen.insert(slot.id).inserted {
                slot.setVisible(activeIDs.contains(slot.id))
            }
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
                if snapshot.host.local {
                    let label = snapshot.host.effectiveLabel
                    onlineHostIDs.insert(label)
                    onlineHostIDs.insert(label.lowercased())
                }
            }
            for var item in snapshot.items {
                if snapshot.online {
                    onlineHostIDs.insert(item.pane.hostID)
                }
                if !item.isAxonBacked, let custom = hiddenStore.customName(for: item.key) {
                    item.displayName = custom
                }
                byKey[item.key] = item
            }
        }

        var changed = false
        var deadTabIDs: [UUID] = []
        var dockedToUndock: [(tabID: UUID, paneID: UUID)] = []

        for tab in tabs {
            if tab.isDockedComposite {
                for (slotID, slot) in tab.dockedSlots {
                    guard let tmuxSlot = slot as? any TmuxSlotHandle, (slot as? AxonTerminalSlot)?.isAwaitingPane != true else { continue }
                    let slotKey = tmuxSlot.target.key
                    if let updated = byKey[slotKey] {
                        tmuxSlot.updateMetadata(from: updated)
                        if tab.itemKey == slotKey {
                            let newTitle = Self.displayTitle(for: updated)
                            if tab.item != updated || tab.title != newTitle {
                                tab.item = updated
                                tab.title = newTitle
                                changed = true
                            }
                        }
                    } else if onlineHostIDs.contains(tmuxSlot.target.pane.hostID) || onlineHostIDs.contains(tmuxSlot.target.pane.hostID.lowercased()) {
                        dockedToUndock.append((tabID: tab.id, paneID: slotID))
                    }
                }
                continue
            }
            guard tab.kind != .localNative else { continue }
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
            } else if tab.newAxonPanes.isEmpty, onlineHostIDs.contains(hostID) || onlineHostIDs.contains(hostID.lowercased()) {
                // Target pane disappeared on an online host (e.g. `kill-pane`, `ctrl-opt-q`, or exit).
                if let tree = tab.tmuxSplitTree,
                   let survivorPaneID = tree.keeping(Set(tree.paneIDs.filter { byKey["\(hostID):\($0)"] != nil }), recent: tab.recentPanes())?.focusedPaneID,
                   let survivor = byKey["\(hostID):\(survivorPaneID)"]
                {
                    tab.item = survivor
                    tab.title = Self.displayTitle(for: survivor)
                    if tree.focusedPaneID != survivorPaneID {
                        tab.tmuxSplitTree = tree.focusing(survivorPaneID)
                    }
                    changed = true
                } else {
                    deadTabIDs.append(tab.id)
                }
            }
        }

        var closedAny = false
        for entry in dockedToUndock {
            if undockPane(paneID: entry.paneID, in: entry.tabID) {
                closedAny = true
            }
        }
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
            previewSwitchTasks.removeValue(forKey: pKey)?.cancel()
            previewHostAccessTicks.removeValue(forKey: pKey)
            if let previewSlot = previewSlotsByHost.removeValue(forKey: pKey) {
                previewSlot.terminate()
            }
        }

        for tab in tabs where tab.kind == .committedTmux && !tab.isDockedComposite && tab.item?.pane.hostID == hostID {
            teardownTmuxSlots(in: tab)
            if tab.id == activeTabID {
                hydrateCommittedTab(tab)
            }
        }
        var dockedToUndock: [(tabID: UUID, paneID: UUID)] = []
        for tab in tabs where tab.isDockedComposite {
            for (slotID, slot) in tab.dockedSlots {
                if let tmuxSlot = slot as? any TmuxSlotHandle, tmuxSlot.target.pane.hostID == hostID {
                    dockedToUndock.append((tabID: tab.id, paneID: slotID))
                }
            }
        }
        for entry in dockedToUndock {
            undockPane(paneID: entry.paneID, in: entry.tabID)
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

    public func updateAxonEndpoint(_ endpoint: AxonEndpoint) {
        for slot in previewSlotsByHost.values {
            if let axon = slot as? AxonTerminalSlot {
                axon.updateEndpoint(endpoint)
            }
        }
        for tab in tabs {
            if let axon = tab.tmuxSlot as? AxonTerminalSlot {
                axon.updateEndpoint(endpoint)
            }
            for slot in tab.tmuxPaneSlots.values {
                if let axon = slot as? AxonTerminalSlot {
                    axon.updateEndpoint(endpoint)
                }
            }
            for slot in tab.dockedSlots.values {
                if let axon = slot as? AxonTerminalSlot {
                    axon.updateEndpoint(endpoint)
                }
            }
        }
    }

    public func terminateAll() {
        for task in previewSwitchTasks.values {
            task.cancel()
        }
        previewSwitchTasks.removeAll()
        for tab in tabs {
            var terminatedIDs = Set<UUID>()
            for slot in tab.dockedSlots.values where terminatedIDs.insert(slot.id).inserted {
                slot.terminate()
            }
            tab.dockedSlots.removeAll()
            tab.dockedSplitTree = nil
            tab.dockedPrimarySlotID = nil
            tab.zoomedDockedPaneID = nil
            switch tab.kind {
            case .localNative:
                for slot in tab.localSlots.values where terminatedIDs.insert(slot.id).inserted {
                    slot.terminate()
                }
                tab.localSlots.removeAll()
            case .committedTmux:
                teardownTmuxSlots(in: tab, alreadyTerminated: &terminatedIDs)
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
            previewSwitchTasks.removeValue(forKey: evictHostID)?.cancel()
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
        let liveCommitted = tabs.filter { $0.kind == .committedTmux && !$0.isDockedComposite && $0.tmuxSlot != nil }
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
            guard var update = await conn.fetchWindowLayout(paneID: paneID) else { return }
            if update.isZoomed, update.layout.paneIDs.count > 1 {
                // It is behind a pane that is zoomed. This ends the zoom.
                await conn.runControlCommand("select-pane -t \(paneID)")
                update = await conn.fetchWindowLayout(paneID: paneID) ?? update
            }
            guard self.tabs.contains(where: { $0.id == tab.id }),
                  tab.item?.pane.paneID == paneID || update.layout.paneIDs.contains(tab.item?.pane.paneID ?? "")
            else { return }
            self.teardownLayoutObserver(for: tab.id)
            tab.isTmuxZoomed = update.isZoomed
            let number = tab.tmuxLayoutUpdates
            let obsID = await conn.addLayoutObserver(windowID: update.windowID) { [weak self, weak tab] liveUpdate in
                Task { @MainActor [weak self, weak tab] in
                    guard let self, let tab, tab.tmuxWindowID == liveUpdate.windowID else { return }
                    tab.tmuxLayoutUpdates += 1
                    // To resize a zoomed window, tmux unzooms it and zooms it again, and tells both. Taken as the end of the zoom, the
                    // first would bring the split back, whose sizes make tmux do it again, without end.
                    if tab.isTmuxZoomed, !liveUpdate.isZoomed, let paneID = liveUpdate.layout.paneIDs.first {
                        let number = tab.tmuxLayoutUpdates
                        let isStillZoomed = await conn.fetchWindowLayout(paneID: paneID)?.isZoomed ?? false
                        guard !isStillZoomed, tab.tmuxLayoutUpdates == number, tab.tmuxWindowID == liveUpdate.windowID else { return }
                    }
                    tab.isTmuxZoomed = liveUpdate.isZoomed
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
            // Something newer can have come meanwhile.
            guard tab.tmuxLayoutUpdates == number else { return }
            self.applyTmuxLayout(update, toTabID: tab.id, connection: conn)
            // Nobody heard of a change between the answer and the observer.
            guard let now = await conn.fetchWindowLayout(paneID: paneID), tab.tmuxLayoutUpdates == number, tab.tmuxWindowID == now.windowID,
                  now.layout.paneIDs != update.layout.paneIDs || now.isZoomed != update.isZoomed
            else { return }
            tab.isTmuxZoomed = now.isZoomed
            self.applyTmuxLayout(now, toTabID: tab.id, connection: conn)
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
        tab.needsPostSplitRehydrate = false
        Task {
            await connection.setSplitWindowLayoutSize(
                windowID: winID,
                columns: agg.columns,
                rows: agg.rows,
                paneResizeCommands: paneCommands
            )
        }
    }

    /// Puts a new pane beside the focused one of the active tab, at once and with the focus. `finish` tells what Axon made of it.
    func beginAxonSplit(axis: SplitAxis) -> NewAxonPane? {
        guard let tab = activeTab, tab.kind != .localNative, !tab.isDockedComposite, let item = tab.item, item.isAxonBacked,
              let focused = (tab.tmuxSplitTree.flatMap { tab.tmuxPaneSlots[$0.focusedPaneID] } ?? activeSlot(for: tab)) as? AxonTerminalSlot
        else { return nil }
        let tree = tab.tmuxSplitTree ?? SplitTree(rootPaneID: focused.target.pane.paneID)
        if tab.tmuxPaneSlots.isEmpty { tab.tmuxPaneSlots[focused.target.pane.paneID] = focused }

        var target = focused.target
        target.provider = .shell
        target.state = .idle
        let id = "new-" + UUID().uuidString
        target.pane.paneID = id
        target.key = "\(target.pane.hostID):\(id)"
        guard let slot = slotFactory.makeTmuxSlot(item: target, deckID: "ax_\(id.suffix(8))") as? AxonTerminalSlot else { return nil }
        slot.awaitPane()
        wireTmuxSlotCallbacks(slot)
        let new = NewAxonPane(id: id, source: tree.focusedPaneID, axis: axis, slot: slot)
        tab.newAxonPanes.append(new)
        tab.tmuxPaneSlots[id] = slot
        tab.zoomedRemotePaneID = nil
        tab.previousFocusedTmuxPaneID = tree.focusedPaneID
        tab.tmuxSplitTree = tree.splittingFocused(axis: axis, newPaneID: id)
        startSlotSafely(slot)
        syncVisibility()
        onChange?()
        return new
    }

    /// Nil if there is no such pane after all.
    func finish(_ new: NewAxonPane, paneID: String?) {
        defer { new.decide() }
        let old = new.id
        guard let tab = tabs.first(where: { $0.newAxonPanes.contains { $0 === new } }) else { return }
        guard let paneID else {
            tab.newAxonPanes.removeAll { $0 === new }
            new.slot.terminate()
            if tab.isDockedComposite {
                undockPane(paneID: new.slot.id, in: tab.id)
                return
            }
            tab.tmuxPaneSlots[old] = nil
            tab.tmuxSplitTree = tab.tmuxSplitTree?.closing(old, recent: tab.recentPanes())
            tab.closingPanes[old] = nil
            if tab.zoomedRemotePaneID == old { tab.zoomedRemotePaneID = nil }
            if tab.tmuxSplitTree?.paneCount ?? 0 <= 1 {
                tab.tmuxSplitTree = nil
                tab.tmuxPaneSlots.removeAll()
            }
            syncVisibility()
            onChange?()
            return
        }
        new.paneID = paneID
        new.toldAt = .now
        for other in tab.newAxonPanes where other.source == old { other.source = paneID }
        if let end = tab.closingPanes.removeValue(forKey: old) { tab.closingPanes[paneID] = end }
        tab.renamePanes([old: paneID])
        if let slot = tab.tmuxPaneSlots.removeValue(forKey: old) { tab.tmuxPaneSlots[paneID] = slot }
        tab.tmuxSplitTree = tab.tmuxSplitTree.map { tree in
            SplitTree(root: tree.root.map { $0 == old ? paneID : $0 }!, focusedPaneID: tree.focusedPaneID == old ? paneID : tree.focusedPaneID)
        }
        if tab.zoomedRemotePaneID == old { tab.zoomedRemotePaneID = paneID }
        if tab.previousFocusedTmuxPaneID == old { tab.previousFocusedTmuxPaneID = paneID }
        var item = new.slot.target
        item.pane.paneID = paneID
        let oldKey = item.key
        item.key = "\(item.pane.hostID):\(paneID)"
        new.slot.paneIsThere(item)
        if tab.itemKey == oldKey { tab.item = item }
        onChange?()
    }

    // MARK: - Closing

    /// Takes a pane out of its split before its host tells of it, so that the focus moves once, and at once. The host has `time` to
    /// tell a layout without it. False if the pane is not in a split.
    @discardableResult
    func takeOut(_ paneID: String, of tab: ManagedTab, within time: Duration = .seconds(2)) -> Bool {
        guard let tree = tab.tmuxSplitTree, tree.paneCount > 1, tree.root.contains(paneID), let rest = tree.closing(paneID, recent: tab.recentPanes()) else { return false }
        let end = ContinuousClock.now + time
        tab.closingPanes[paneID] = end
        // The layout from here is not the one of the host, and does not end it.
        defer { tab.closingPanes[paneID] = end }
        if let layout = tab.tmuxLayout?.removing(paneID), let windowID = tab.tmuxWindowID, let connection = layoutObservers[tab.id]?.connection {
            let update = TmuxWindowLayoutUpdate(windowID: windowID, layout: layout, isZoomed: false, activePaneID: rest.focusedPaneID)
            applyTmuxLayout(update, toTabID: tab.id, connection: connection, isFromHere: true)
        } else {
            let items = Dictionary(tab.tmuxPaneSlots.values.map { ($0.target.key, $0.target) }) { $1 }
            if apply(rest, windowID: tab.tmuxWindowID ?? "", to: tab, allItemsByKey: items) {
                syncVisibility()
                onChange?()
            }
        }
        return true
    }

    /// The host has closed it, or could not.
    func finishTakingOut(_ paneID: String, of tab: ManagedTab, isClosed: Bool) {
        guard tab.closingPanes[paneID] != nil else { return }
        tab.closingPanes[paneID] = isClosed ? .now + .seconds(2) : nil
    }

    /// Those of `told` that are closed here already.
    private func closing(in told: [String], of tab: ManagedTab) -> [String] {
        let isNew = Set(tab.newAxonPanes.map(\.id))
        tab.closingPanes = tab.closingPanes.filter { $1 > .now && (told.contains($0) || isNew.contains($0)) }
        return Array(tab.closingPanes.keys)
    }

    /// Where the focus went when the pane with this key closed.
    func heir(of key: String) -> String? {
        var next = heirKeys[key], seen: Set = [key]
        while let key = next, seen.insert(key).inserted, let more = heirKeys[key] { next = more }
        return next
    }

    private func noteClosed(_ panes: Set<String>, heir: String, hostID: String) {
        if heirKeys.count > 100 { heirKeys.removeAll() }
        for pane in panes { heirKeys["\(hostID):\(pane)"] = "\(hostID):\(heir)" }
        heirKeys["\(hostID):\(heir)"] = nil
    }

    /// The tree as Axon tells it, with the panes that it does not know of yet, and without those that are closed here.
    private func correcting(_ told: SplitNode<String>, in tab: ManagedTab, known: Set<String>) -> SplitNode<String> {
        let root = addingNewPanes(to: told, in: tab, known: known)
        return closing(in: told.paneIDs, of: tab).reduce(root) { $0.removing($1).node ?? $0 }
    }

    private func addingNewPanes(to told: SplitNode<String>, in tab: ManagedTab, known: Set<String>) -> SplitNode<String> {
        tab.newAxonPanes.removeAll { new in
            new.paneID.map(told.contains) == true || new.toldAt.map { $0.duration(to: .now) > .seconds(2) } == true
        }
        guard !tab.newAxonPanes.isEmpty else { return told }
        var root = told
        // One of these will be ours, but only the answer to the request says which.
        if tab.newAxonPanes.contains(where: { $0.paneID == nil }) {
            for id in told.paneIDs where !known.contains(id) { root = root.removing(id).node ?? root }
        }
        for new in tab.newAxonPanes {
            let split = root.splitting(target: new.source, axis: new.axis, newPaneID: new.id, ratio: 0.5)
            root = split.didSplit ? split.node : .split(axis: new.axis, ratio: 0.5, first: root, second: .leaf(new.id))
        }
        return root
    }

    public func expectUserSplit(in tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.pendingUserSplitAt = .now
    }

    func applyTmuxLayout(_ update: TmuxWindowLayoutUpdate, toTabID tabID: UUID, connection: TmuxCCConnection, isFromHere: Bool = false) {
        guard let tab = tabs.first(where: { $0.id == tabID }), tab.kind != .localNative, !tab.isDockedComposite else { return }
        let layout = closing(in: update.layout.paneIDs, of: tab).reduce(update.layout) { $0.removing($1) ?? $0 }
        let update = TmuxWindowLayoutUpdate(windowID: update.windowID, layout: layout, isZoomed: update.isZoomed, activePaneID: update.activePaneID)
        let leaves = update.layout.paneIDs
        let primarySlot = primaryControlModeSlot(for: tab)
        let previousRoot = tab.tmuxSplitTree?.root
        let previousFocus = tab.tmuxSplitTree?.focusedPaneID
        let previousPaneIDs = Set(tab.tmuxPaneSlots.keys)

        tab.tmuxWindowID = update.windowID
        tab.tmuxLayout = update.layout

        if leaves.count <= 1 {
            if let heir = leaves.first, let hostID = tab.item?.pane.hostID { noteClosed(previousPaneIDs.subtracting([heir]), heir: heir, hostID: hostID) }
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

        let isInitialMultiPaneLayout = previousPaneIDs.isEmpty && tab.tmuxSplitTree == nil
        let existingPaneSet: Set<String> = previousPaneIDs.isEmpty
            ? Set([primaryPaneID].compactMap { $0 })
            : previousPaneIDs
        let newlyAddedPanes = leaves.filter { !existingPaneSet.contains($0) }
        let userInitiatedSplit = !newlyAddedPanes.isEmpty && tab.consumePendingUserSplit()

        let currentFocused = previousFocus
        let chosenFocus: String
        if userInitiatedSplit {
            if let active = update.activePaneID, newlyAddedPanes.contains(active) {
                chosenFocus = active
            } else {
                chosenFocus = newlyAddedPanes.last!
            }
        } else if isInitialMultiPaneLayout {
            if let primaryPaneID, leafSet.contains(primaryPaneID) {
                chosenFocus = primaryPaneID
            } else if let currentFocused, leafSet.contains(currentFocused) {
                chosenFocus = currentFocused
            } else if let activePane = update.activePaneID, leafSet.contains(activePane) {
                chosenFocus = activePane
            } else {
                chosenFocus = leaves[0]
            }
        } else if userInitiatedSplit {
            if let activePane = update.activePaneID, newlyAddedPanes.contains(activePane) {
                chosenFocus = activePane
            } else {
                chosenFocus = newlyAddedPanes.last!
            }
        } else if let rest = tab.tmuxSplitTree?.keeping(leafSet, recent: tab.recentPanes()) {
            chosenFocus = rest.focusedPaneID
            // tmux goes to the pane that was used before, wherever that is.
            if chosenFocus != currentFocused, !isFromHere {
                Task { await connection.runControlCommand("select-pane -t \(chosenFocus)") }
            }
        } else if let activePane = update.activePaneID, leafSet.contains(activePane) {
            chosenFocus = activePane
        } else if let primaryPaneID, leafSet.contains(primaryPaneID) {
            chosenFocus = primaryPaneID
        } else {
            chosenFocus = leaves[0]
        }
        if let hostID = tab.item?.pane.hostID { noteClosed(previousPaneIDs.subtracting(leafSet), heir: chosenFocus, hostID: hostID) }

        if let primaryPaneID, !leafSet.contains(primaryPaneID), let next = nextSlots[chosenFocus] {
            replacePrimarySlot(in: tab, with: next)
            wireControlModeLayoutTracking(next, in: tab)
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

    /// The pane that identified this tab left the window (closed, or moved to another one), but other
    /// splits remain. Without this, the tab would still claim the pane it no longer shows.
    private func replacePrimarySlot(in tab: ManagedTab, with next: any TmuxSlotHandle) {
        let previous: (any TmuxSlotHandle)?
        if tab.kind == .preview, let item = tab.item {
            previous = previewSlotsByHost.updateValue(next, forKey: Self.previewKey(for: item))
        } else {
            previous = tab.tmuxSlot
            tab.tmuxSlot = next
        }
        tab.item = next.target
        tab.title = Self.displayTitle(for: next.target)
        wireTmuxSlotCallbacks(next)
        if let previous, previous.id != next.id {
            previous.terminate()
        }
    }

    /// Moves the focused pane of a local split into its own tab. The shell keeps running.
    @discardableResult
    public func moveFocusedLocalPaneToNewTab() -> ManagedTab? {
        guard let tab = activeTab, tab.kind == .localNative, !tab.isDockedComposite,
              let tree = tab.splitTree, tree.paneCount > 1,
              let slot = tab.localSlots[tree.focusedPaneID],
              let remaining = tree.closing(slot.id, recent: tab.recentPanes())
        else { return nil }
        tab.localSlots.removeValue(forKey: slot.id)
        tab.splitTree = remaining
        tab.zoomedLocalPaneID = nil
        tab.title = tab.focusedLocalSlot?.title ?? tab.title
        let moved = ManagedTab(
            kind: .localNative,
            title: slot.title,
            lastAccessedTick: nextTick(),
            splitTree: SplitTree(rootPaneID: slot.id),
            localSlots: [slot.id: slot]
        )
        wireLocalSlotCallbacks(slot, in: moved)
        insertBeforePreview(moved)
        activeTabID = moved.id
        syncVisibility()
        onChange?()
        return moved
    }

    /// Synchronizes server-pushed `AxonWindowSummary` split trees into native Ghostty splits.
    @discardableResult
    public func syncAxonWindowLayouts(
        _ windowsByKey: [String: AxonWindowSummary],
        allItemsByKey: [String: AgentItem]
    ) -> Bool {
        var didChangeAny = false

        for tab in tabs where tab.kind != .localNative && !tab.isDockedComposite {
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
            if apply(window.splitTree.toSplitTree(), windowID: window.windowId, to: tab, allItemsByKey: allItemsByKey) { didChangeAny = true }
        }

        if didChangeAny {
            syncVisibility()
            onChange?()
        }
        return didChangeAny
    }

    /// True if anything has changed.
    private func apply(_ told: SplitTree<String>, windowID: String, to tab: ManagedTab, allItemsByKey: [String: AgentItem]) -> Bool {
        guard let baseItem = tab.item else { return false }
        let hostID = baseItem.pane.hostID
        let pKey = Self.previewKey(for: baseItem)
        let primarySlot: (any TmuxSlotHandle)? = (tab.kind == .committedTmux)
            ? tab.tmuxSlot
            : previewSlotsByHost[pKey]
        let previousRoot = tab.tmuxSplitTree?.root
        let previousFocus = tab.tmuxSplitTree?.focusedPaneID
        let previousPaneIDs = Set(tab.tmuxPaneSlots.keys)

        tab.tmuxWindowID = windowID
        let known = previousPaneIDs.union([primarySlot?.target.pane.paneID ?? baseItem.pane.paneID])
        let root = correcting(told.root, in: tab, known: known)
        let targetTree = SplitTree(root: root, focusedPaneID: told.focusedPaneID)
        let leaves = targetTree.paneIDs
        let leafSet = Set(leaves)

        if leaves.count <= 1 {
            if let heir = leaves.first { noteClosed(previousPaneIDs.subtracting([heir]), heir: heir, hostID: hostID) }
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
                return true
            }
            return false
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
                siblingPane.windowID = windowID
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
                if (existing as? AxonTerminalSlot)?.isAwaitingPane != true { existing.updateMetadata(from: resolvedSibling) }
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

        let isInitialMultiPaneLayout = previousPaneIDs.isEmpty && tab.tmuxSplitTree == nil
        let existingPaneSet: Set<String> = previousPaneIDs.isEmpty
            ? Set([primaryPaneID])
            : previousPaneIDs
        let newlyAddedPanes = leaves.filter { !existingPaneSet.contains($0) }
        let userInitiatedSplit = !newlyAddedPanes.isEmpty && tab.consumePendingUserSplit()

        let chosenFocus: String
        if userInitiatedSplit {
            if newlyAddedPanes.contains(targetTree.focusedPaneID) {
                chosenFocus = targetTree.focusedPaneID
            } else {
                chosenFocus = newlyAddedPanes.last!
            }
        } else if isInitialMultiPaneLayout {
            if leafSet.contains(primaryPaneID) {
                chosenFocus = primaryPaneID
            } else if let current = previousFocus, leafSet.contains(current) {
                chosenFocus = current
            } else if leafSet.contains(targetTree.focusedPaneID) {
                chosenFocus = targetTree.focusedPaneID
            } else {
                chosenFocus = leaves[0]
            }
        } else if let rest = tab.tmuxSplitTree?.keeping(leafSet, recent: tab.recentPanes()) {
            chosenFocus = rest.focusedPaneID
            if chosenFocus != previousFocus, tab.id == activeTabID, let slot = nextSlots[chosenFocus] { onFocusAxonPane?(slot.target.key) }
        } else if leafSet.contains(targetTree.focusedPaneID) {
            chosenFocus = targetTree.focusedPaneID
        } else if leafSet.contains(primaryPaneID) {
            chosenFocus = primaryPaneID
        } else {
            chosenFocus = leaves[0]
        }
        noteClosed(previousPaneIDs.subtracting(leafSet), heir: chosenFocus, hostID: hostID)

        if !leafSet.contains(primaryPaneID), let next = nextSlots[chosenFocus] {
            replacePrimarySlot(in: tab, with: next)
        }
        tab.tmuxPaneSlots = nextSlots
        tab.tmuxSplitTree = SplitTree(root: targetTree.root, focusedPaneID: chosenFocus)
        if let zoomed = tab.zoomedRemotePaneID, !leafSet.contains(zoomed) {
            tab.zoomedRemotePaneID = nil
        }

        let sameStructure = (previousRoot?.hasSameStructure(as: targetTree.root) ?? false) && previousPaneIDs == leafSet
        let ratioChanged = previousRoot?.hasMateriallyDifferentRatios(from: targetTree.root, tolerance: 0.03) ?? true
        return !sameStructure || ratioChanged || previousFocus != chosenFocus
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
        tab.newAxonPanes.removeAll()
        tab.tmuxSplitTree = nil
        tab.zoomedRemotePaneID = nil
        tab.tmuxLayout = nil
        tab.tmuxWindowID = nil
        tab.previousFocusedTmuxPaneID = nil
        tab.needsPostSplitRehydrate = false
    }

    private func teardownTmuxSlots(in tab: ManagedTab) {
        var terminated = Set<UUID>()
        teardownTmuxSlots(in: tab, alreadyTerminated: &terminated)
    }

    private func teardownTmuxSlots(in tab: ManagedTab, alreadyTerminated: inout Set<UUID>) {
        teardownLayoutObserver(for: tab.id)
        let primaryID = tab.tmuxSlot?.id
        for (_, paneSlot) in tab.tmuxPaneSlots where paneSlot.id != primaryID {
            if alreadyTerminated.insert(paneSlot.id).inserted {
                paneSlot.terminate()
            }
        }
        tab.tmuxPaneSlots.removeAll()
        tab.newAxonPanes.removeAll()
        tab.tmuxSplitTree = nil
        tab.zoomedRemotePaneID = nil
        tab.tmuxLayout = nil
        tab.tmuxWindowID = nil
        tab.previousFocusedTmuxPaneID = nil
        tab.needsPostSplitRehydrate = false
        if let primary = tab.tmuxSlot, alreadyTerminated.insert(primary.id).inserted {
            primary.terminate()
        }
        tab.tmuxSlot = nil
    }

    private func teardownLayoutObserver(for tabID: UUID) {
        if let tab = tabs.first(where: { $0.id == tabID }) {
            // Known again with the next observer. A question to tmux that is still open has no say any more.
            tab.isTmuxZoomed = false
            tab.tmuxLayoutUpdates += 1
        }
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
            if tab.isDockedComposite {
                if tab.dockedSplitTree?.focusedPaneID == slot.id {
                    tab.title = slot.title
                    self.onChange?()
                }
            } else if tab.splitTree?.focusedPaneID == slot.id {
                tab.title = slot.title
                self.onChange?()
            }
        }
        slot.onFocusChange = { [weak self, weak tab] focused in
            guard focused, let self, let tab else { return }
            if tab.isDockedComposite {
                self.focusDockedPane(paneID: slot.id, in: tab.id)
            } else {
                self.focusLocalPane(paneID: slot.id, in: tab.id)
            }
        }
        slot.onExit = { [weak self, weak tab] _ in
            guard let self, let tab else { return }
            if tab.isDockedComposite {
                self.undockPane(paneID: slot.id, in: tab.id)
            } else {
                self.closeLocalPane(paneID: slot.id, in: tab.id)
            }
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
        if let slot = slot as? AxonTerminalSlot {
            slot.onOpenDocument = { [weak self, weak slot] path in
                guard let self, let slot else { return }
                self.onOpenDocument?(path, slot.target.key)
            }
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
        if let tab = tabs.first(where: { $0.isDockedComposite && $0.dockedSlots[slotID] != nil }) {
            undockPane(paneID: slotID, in: tab.id)
            return
        }
        // The other panes of its window stay as they are.
        for tab in tabs { if let paneID = tab.tmuxPaneSlots.first(where: { $0.value.id == slotID })?.key, takeOut(paneID, of: tab) { return } }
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
