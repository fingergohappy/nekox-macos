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
            initialTitle: initialTitle,
            isNewShell: true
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

    init(id: String, source: String, axis: SplitAxis, slot: AxonTerminalSlot) {
        temporaryID = id
        self.source = source
        self.axis = axis
        self.slot = slot
    }

    var id: String { paneID ?? temporaryID }

    /// What Axon tells is still from before it had the pane, for so long.
    fileprivate var isKnown: Bool { toldAt.map { $0.duration(to: .now) > .seconds(2) } == true }
}

/// All that Nekox knows of the split of one window at a host. When another tab takes the window over, it gets this as a whole.
struct WindowSplit {
    var windowID: String?
    var layout: TmuxParsedLayout?
    /// While tmux shows only one pane of the window: all of them. `layout` and `tree` have only what is seen.
    var layoutBehindZoom: TmuxParsedLayout?
    var tree: SplitTree<String>? { didSet { noteUse(of: tree?.focusedPaneID) } }
    var slots: [String: any TmuxSlotHandle] = [:]
    var previousFocus: String?
    var pendingUserSplitAt: ContinuousClock.Instant?
    var needsPostSplitRehydrate = false
    var zoomedPaneID: String?
    /// Until they are in the tree that Axon tells.
    var newPanes: [NewAxonPane] = []
    var isZoomedInTmux = false
    var tmuxUpdates = 0
    /// The panes that had the focus, the last one first. Also those that are only side by side here.
    private(set) var usedPanes: [AnyHashable] = []

    mutating func noteUse(of pane: (some Hashable)?) {
        guard let pane, usedPanes.first != AnyHashable(pane) else { return }
        usedPanes.removeAll { $0 == AnyHashable(pane) }
        usedPanes.insert(pane, at: 0)
        if usedPanes.count > 50 { usedPanes.removeLast() }
    }

    /// The same panes get other names when Axon has made one, and when the tab begins or ends to be a composite.
    mutating func renamePanes(_ names: [some Hashable: some Hashable]) {
        let names = Dictionary(uniqueKeysWithValues: names.map { (AnyHashable($0), AnyHashable($1)) })
        usedPanes = usedPanes.map { names[$0] ?? $0 }
    }

    /// With all panes, also with those behind a zoomed one. That has the focus then.
    var wholeTree: SplitTree<String>? {
        if let layoutBehindZoom, let seen = layout?.paneIDs.first { return SplitTree(root: layoutBehindZoom.root, focusedPaneID: seen) }
        return tree
    }

    /// Nothing is left of the terminals. The rest is still true of the window.
    mutating func end() {
        self = WindowSplit(tmuxUpdates: tmuxUpdates, usedPanes: usedPanes)
    }

    init() {}
    private init(tmuxUpdates: Int, usedPanes: [AnyHashable]) {
        self.tmuxUpdates = tmuxUpdates
        self.usedPanes = usedPanes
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
    public var splitTree: SplitTree<UUID>? { didSet { split.noteUse(of: splitTree?.focusedPaneID) } }
    public var localSlots: [UUID: any SurfaceSlotHandle] = [:]

    // `.committedTmux` and `.preview`
    public var item: AgentItem?
    // `.committedTmux` only (`nil` when LRU-evicted; metadata stays intact for transparent reconnect).
    public var tmuxSlot: (any TmuxSlotHandle)?
    /// Of the window at the host, for `tmux -C` and `axon`.
    var split = WindowSplit()
    public var tmuxWindowID: String? { get { split.windowID } set { split.windowID = newValue } }
    public var tmuxLayout: TmuxParsedLayout? { get { split.layout } set { split.layout = newValue } }
    public var tmuxSplitTree: SplitTree<String>? { get { split.tree } set { split.tree = newValue } }
    public var tmuxPaneSlots: [String: any TmuxSlotHandle] { get { split.slots } set { split.slots = newValue } }
    public var previousFocusedTmuxPaneID: String? { get { split.previousFocus } set { split.previousFocus = newValue } }
    public var pendingUserSplitAt: ContinuousClock.Instant? { get { split.pendingUserSplitAt } set { split.pendingUserSplitAt = newValue } }
    public var needsPostSplitRehydrate: Bool { get { split.needsPostSplitRehydrate } set { split.needsPostSplitRehydrate = newValue } }
    public var zoomedRemotePaneID: String? { get { split.zoomedPaneID } set { split.zoomedPaneID = newValue } }
    var newAxonPanes: [NewAxonPane] { get { split.newPanes } set { split.newPanes = newValue } }
    var isTmuxZoomed: Bool { get { split.isZoomedInTmux } set { split.isZoomedInTmux = newValue } }
    var tmuxLayoutUpdates: Int { get { split.tmuxUpdates } set { split.tmuxUpdates = newValue } }

    func recentPanes<ID: Hashable>() -> [ID] { split.usedPanes.compactMap { $0.base as? ID } }

    public func consumePendingUserSplit(now: ContinuousClock.Instant = .now) -> Bool {
        guard let markedAt = pendingUserSplitAt else { return false }
        pendingUserSplitAt = nil
        return markedAt.duration(to: now) <= .seconds(5)
    }
    public var zoomedLocalPaneID: UUID?
    // Client-side docked composite splits (supports cross-host & cross-backend without mutating remote topology).
    public var dockedSplitTree: SplitTree<UUID>? { didSet { split.noteUse(of: dockedSplitTree?.focusedPaneID) } }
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

    /// The pane that the user works in, which is the zoomed one if there is one. Nil if its terminal is not here: the pool has that of a
    /// single pane in a preview.
    var slotInFront: (any SurfaceSlotHandle)? {
        if let tree = dockedSplitTree, !dockedSlots.isEmpty {
            if let zoomedDockedPaneID, tree.paneCount > 1, let slot = dockedSlots[zoomedDockedPaneID] { return slot }
            return dockedSlots[tree.focusedPaneID]
        }
        if kind == .localNative {
            if let zoomedLocalPaneID, paneCount > 1, let slot = localSlots[zoomedLocalPaneID] { return slot }
            return focusedLocalSlot
        }
        if let zoomedRemotePaneID, paneCount > 1, let slot = tmuxPaneSlots[zoomedRemotePaneID] { return slot }
        if let tree = tmuxSplitTree, let slot = tmuxPaneSlots[tree.focusedPaneID] { return slot }
        return kind == .preview ? nil : tmuxSlot
    }

    /// Of the pane in front. `id` is only for the screen. Nil for a local terminal, and as long as Axon has not made the pane.
    public var activePaneIDInfo: (id: String, fullID: String, isAxon: Bool)? {
        func info(_ item: AgentItem) -> (id: String, fullID: String, isAxon: Bool)? {
            let id = item.pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !newAxonPanes.contains(where: { $0.id == id && $0.slot.isAwaitingPane }) else { return nil }
            return (id, item.fullPaneID, item.isAxonBacked)
        }
        var infoInFront: (id: String, fullID: String, isAxon: Bool)? {
            guard let slot = slotInFront as? any TmuxSlotHandle, (slot as? AxonTerminalSlot)?.isAwaitingPane != true else { return nil }
            return info(slot.target)
        }
        if isDockedComposite || kind == .localNative { return infoInFront }
        // The terminals of a tab that is put away are gone, and its split is not.
        if let tree = tmuxSplitTree, tmuxPaneSlots[tree.focusedPaneID] == nil, tmuxPaneSlots[zoomedRemotePaneID ?? ""] == nil {
            guard var item, !item.pane.hostID.isEmpty else { return nil }
            item.pane.paneID = tree.focusedPaneID
            item.key = "\(item.pane.hostID):\(tree.focusedPaneID)"
            return info(item)
        }
        return tmuxSplitTree == nil ? item.flatMap(info) : infoInFront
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
    /// A program has set another title. Programs do that many times a second, and nothing else has changed.
    var onTitleChange: (() -> Void)?
    @ObservationIgnored
    public var onHoverLinkChange: ((String?) -> Void)?
    /// A path that the user clicked in the pane with this key.
    var onOpenDocument: ((_ path: String, _ paneKey: String) -> Void)?
    @ObservationIgnored
    public var onFocusAxonPane: ((String) async -> Void)?
    /// A terminal ends, and so many characters were typed there that nobody has got.
    var onUnsentInput: ((Int) -> Void)?
    /// So many characters may not have arrived: the connection broke while they were sent.
    var onDoubtfulInput: ((Int) -> Void)?
    /// Files for a pane did not get there.
    var onUnsentFiles: (() -> Void)?
    /// The terminal of a preview has left one pane for another.
    var onPaneShown: (() -> Void)?
    /// Other terminals can be on screen now.
    var onVisibility: (() -> Void)?

    @ObservationIgnored
    private let slotFactory: any TabSurfaceSlotFactory
    @ObservationIgnored
    private let poolInstanceTag: String
    @ObservationIgnored
    private var accessClock: UInt64 = 0
    /// Closed panes, and who got the focus then.
    @ObservationIgnored
    private var heirKeys: [String: String] = [:]
    /// Panes that are closed here already, by their keys, and until when they are left out of what their host tells.
    @ObservationIgnored
    private var closingPanes: [String: ContinuousClock.Instant] = [:]
    /// What each host is told and asked about its panes. One after the other: a pane is split, gets the focus and is closed in this order.
    @ObservationIgnored
    private var errands: [String: (number: Int, last: Task<Void, Never>)] = [:]
    @ObservationIgnored
    private var focusToTell: [String: UUID] = [:]
    /// Terminals that nobody sees any more, until what was typed there has arrived.
    @ObservationIgnored
    private var leaving: [UUID: AxonTerminalSlot] = [:]
    /// Holds what is typed until it is known whether something comes before it, whichever terminal has it by then.
    @ObservationIgnored
    private var waiting: [(hostID: String, input: TypeAhead)] = []
    @ObservationIgnored
    private var isEnding = false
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
            goBy(item, in: existingPreview)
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
        let pKey = Self.previewKey(for: item)
        // One that does not know its pane yet is no use for later.
        for (key, slot) in previewSlotsByHost where key != pKey && (slot as? AxonTerminalSlot)?.isAwaitingPane == true {
            previewSwitchTasks.removeValue(forKey: key)?.cancel()
            previewSlotsByHost[key] = nil
            previewHostAccessTicks[key] = nil
            leave(slot)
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

        previewHostAccessTicks[pKey] = nextTick()
        evictPreviewSlotsIfNeeded(keepingHostID: pKey)
        let wantsCC = slotFactory.prefersControlMode(for: item)
        if let existingHostSlot = previewSlotsByHost[pKey] {
            let transportMismatch =
                (existingHostSlot.kind == .axonNative) != item.isAxonBacked
                || (!item.isAxonBacked && ((existingHostSlot is TmuxCCSlot && !wantsCC) || (existingHostSlot is TmuxTerminalSlot && wantsCC)))
            // What is typed for the pane that it shows is still to be sent there.
            let isBound = (existingHostSlot as? AxonTerminalSlot).map { $0.target.key != item.key && ($0.isAwaitingPane || $0.isHoldingInput) } == true
            if transportMismatch || isBound {
                previewSwitchTasks.removeValue(forKey: pKey)?.cancel()
                leave(existingHostSlot)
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

    /// The preview goes by this pane of its split from now on.
    private func goBy(_ item: AgentItem, in preview: ManagedTab) {
        preview.item = item
        preview.title = Self.displayTitle(for: item)
        let pKey = Self.previewKey(for: item)
        guard let slot = preview.tmuxPaneSlots[item.pane.paneID], slot.target.key == item.key, previewSlotsByHost[pKey]?.id != slot.id else { return }
        previewSwitchTasks.removeValue(forKey: pKey)?.cancel()
        previewSlotsByHost[pKey] = slot
        if let slot = slot as? TmuxCCSlot { wireControlModeLayoutTracking(slot, in: preview) }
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
        if let preview = tabs.first(where: {
            $0.kind == .preview && $0.item?.pane.hostID == item.pane.hostID && $0.tmuxPaneSlots[item.pane.paneID]?.target.key == item.key
        }) {
            goBy(item, in: preview)
        }
        let exactPreview = tabs.first(where: { $0.kind == .preview && $0.itemKey == item.key })
        let commitPreviewKey = Self.previewKey(for: item)
        if let exactPreview,
           let hostSlot = previewSlotsByHost[commitPreviewKey],
           hostSlot.target.key == item.key
        {
            let wasPreviewActive = (exactPreview.id == activeTabID)
            previewSlotsByHost.removeValue(forKey: commitPreviewKey)
            previewHostAccessTicks.removeValue(forKey: commitPreviewKey)
            teardownLayoutObserver(for: exactPreview.id)
            let split = exactPreview.split
            exactPreview.split = WindowSplit()
            tabs.removeAll(where: { $0.id == exactPreview.id })

            let tab = ManagedTab(
                id: UUID(),
                kind: .committedTmux,
                title: Self.displayTitle(for: item),
                lastAccessedTick: nextTick(),
                item: item,
                tmuxSlot: hostSlot
            )
            tab.split = split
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
                tab.zoomedRemotePaneID = nil
                tab.split.layoutBehindZoom = nil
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
                    tab.split.renamePanes(tab.tmuxPaneSlots.mapValues(\.id))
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

    /// `isGone`: the pane itself is closed, and not only its place here.
    @discardableResult
    public func undockPane(paneID: UUID, in tabID: UUID, isGone: Bool = false) -> Bool {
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
        if let removedSlot { if isGone { removedSlot.terminate() } else { leave(removedSlot) } }

        guard let remainingTree = tree.closing(paneID, recent: tab.recentPanes()) else {
            closeTab(id: tabID)
            return true
        }
        if isGone, let removed = removedSlot as? any TmuxSlotHandle, let heir = tab.dockedSlots[remainingTree.focusedPaneID] as? any TmuxSlotHandle {
            noteClosed([removed.target.key], heir: heir.target.key)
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
                    tab.split.renamePanes(Dictionary(uniqueKeysWithValues: nextPaneSlots.map { ($1.id, $0) }))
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
            if terminatedIDs.insert(slot.id).inserted { leave(slot) }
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
        for tab in tabs where dockedItemKeys(in: tab).contains(key) {
            // The other panes of its tab stay, whichever way it is closed.
            if tab.isDockedComposite {
                if let slotID = tab.dockedSlots.first(where: { ($0.value as? any TmuxSlotHandle)?.target.key == key })?.key { undockPane(paneID: slotID, in: tab.id, isGone: true) }
            } else if let hostID = tab.item?.pane.hostID, let paneID = tab.split.wholeTree?.paneIDs.first(where: { "\(hostID):\($0)" == key }), takeOut(paneID, of: tab) {
                continue
            } else if tab.itemKey == key {
                closeTab(id: tab.id)
            }
        }
    }

    // MARK: - Slot Lookup & Sync

    public func activeSlot(for tab: ManagedTab) -> (any SurfaceSlotHandle)? {
        if let slot = tab.slotInFront { return slot }
        guard tab.kind == .preview, !tab.isDockedComposite, let item = tab.item else { return nil }
        return previewSlotsByHost[Self.previewKey(for: item)]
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

    /// What is known of the panes of a tab, also of those behind a zoomed one. None for a local terminal.
    func items(of tab: ManagedTab) -> [AgentItem] {
        let slots: [(any SurfaceSlotHandle)?] = if let tree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            tree.root.paneIDs.map { tab.dockedSlots[$0] }
        } else if tab.tmuxPaneSlots.isEmpty {
            [activeSlot(for: tab)]
        } else {
            tab.tmuxPaneSlots.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map(\.value)
        }
        let items = slots.compactMap { ($0 as? any TmuxSlotHandle)?.target }
        // The terminal of a preview follows a moment after the tab.
        return items.isEmpty ? [tab.item].compactMap { $0 } : items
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
        onVisibility?()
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
            if tab.newAxonPanes.contains(where: \.isKnown) { tab.newAxonPanes.removeAll(where: \.isKnown) }
            if tab.isDockedComposite {
                for (slotID, slot) in tab.dockedSlots {
                    // What is told can be from before the pane was there.
                    guard let tmuxSlot = slot as? any TmuxSlotHandle, !tab.newAxonPanes.contains(where: { $0.slot === slot && !$0.isKnown }) else { continue }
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
                // The others stay, as when the terminal itself hears of the end.
                while let gone = tab.item?.pane.paneID, byKey["\(hostID):\(gone)"] == nil,
                      tab.split.wholeTree?.paneIDs.contains(where: { byKey["\(hostID):\($0)"] != nil }) == true, takeOut(gone, of: tab)
                {}
                if let key = tab.itemKey, let survivor = byKey[key] {
                    tab.item = survivor
                    tab.title = Self.displayTitle(for: survivor)
                    changed = true
                } else {
                    deadTabIDs.append(tab.id)
                }
            }
        }

        var closedAny = false
        for entry in dockedToUndock {
            if undockPane(paneID: entry.paneID, in: entry.tabID, isGone: true) {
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
                leave(previewSlot)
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
        // Nobody is there any more to hear of it.
        isEnding = true
        defer { isEnding = false }
        leaving.values.forEach { $0.terminate() }
        leaving.removeAll()
        waiting.removeAll()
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
            leave(evicted)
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
                runErrand(at: ccSlot.target.pane.hostID) { await conn.runControlCommand("select-pane -t \(paneID)") }
            } else if let slot = tab.tmuxPaneSlots[paneID], slot.kind == .axonNative {
                tellFocus(slot)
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
        let old = new.id, hostID = new.slot.target.pane.hostID
        let tab = tabs.first { $0.newAxonPanes.contains { $0 === new } }
        guard let paneID else {
            new.slot.terminate()
            leaving[new.slot.id] = nil
            endWaiting(at: hostID)
            guard let tab else { return }
            tab.newAxonPanes.removeAll { $0 === new }
            closingPanes["\(hostID):\(old)"] = nil
            if tab.isDockedComposite {
                undockPane(paneID: new.slot.id, in: tab.id)
            } else if !takeOut(old, of: tab), tab.itemKey == "\(hostID):\(old)" {
                // The others are gone, so the tab goes by this one.
                closeTab(id: tab.id)
            }
            return
        }
        defer {
            var item = new.slot.target
            let oldKey = item.key
            item.pane.paneID = paneID
            item.key = "\(hostID):\(paneID)"
            new.slot.paneIsThere(item)
            if let tab {
                if tab.itemKey == oldKey { tab.item = item }
                onChange?()
            }
            // The user has opened the pane somewhere else already.
            for other in slots(showing: item.key) where other !== new.slot {
                if leaving[new.slot.id] != nil || tab?.id != activeTabID { handOver(from: new.slot, to: other) } else { handOver(from: other, to: new.slot) }
            }
            endWaiting(at: hostID)
        }
        if let end = closingPanes.removeValue(forKey: "\(hostID):\(old)") { closingPanes["\(hostID):\(paneID)"] = end }
        new.paneID = paneID
        new.toldAt = .now
        guard let tab else { return }
        for other in tab.newAxonPanes where other.source == old { other.source = paneID }
        tab.split.renamePanes([old: paneID])
        if let slot = tab.tmuxPaneSlots.removeValue(forKey: old) { tab.tmuxPaneSlots[paneID] = slot }
        tab.tmuxSplitTree = tab.tmuxSplitTree.map { tree in
            SplitTree(root: tree.root.map { $0 == old ? paneID : $0 }!, focusedPaneID: tree.focusedPaneID == old ? paneID : tree.focusedPaneID)
        }
        if tab.zoomedRemotePaneID == old { tab.zoomedRemotePaneID = paneID }
        if tab.previousFocusedTmuxPaneID == old { tab.previousFocusedTmuxPaneID = paneID }
    }

    // MARK: - Closing

    /// Takes a pane out of its split before its host tells of it, so that the focus moves once, and at once. The host has `time` to
    /// tell a layout without it. False if the pane is not in a split.
    @discardableResult
    func takeOut(_ paneID: String, of tab: ManagedTab, within time: Duration = .seconds(2)) -> Bool {
        guard let hostID = tab.item?.pane.hostID, let tree = tab.split.wholeTree, tree.paneCount > 1, tree.root.contains(paneID),
              let rest = tree.closing(paneID, recent: tab.recentPanes()) else { return false }
        closingPanes = closingPanes.filter { $1 > .now }
        closingPanes["\(hostID):\(paneID)"] = .now + time
        if let layout = (tab.split.layoutBehindZoom ?? tab.tmuxLayout)?.removing(paneID), let windowID = tab.tmuxWindowID, let connection = layoutObservers[tab.id]?.connection {
            // What tmux closes while it is zoomed ends the zoom.
            tab.isTmuxZoomed = false
            applyTmuxLayout(TmuxWindowLayoutUpdate(windowID: windowID, layout: layout, isZoomed: false, activePaneID: rest.focusedPaneID), toTabID: tab.id, connection: connection)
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
        guard let hostID = tab.item?.pane.hostID, closingPanes["\(hostID):\(paneID)"] != nil else { return }
        closingPanes["\(hostID):\(paneID)"] = isClosed ? .now + .seconds(2) : nil
    }

    /// Closes a pane that is taken out here already. When tmux refuses, the pane comes back. False then.
    func close(_ paneID: String, of tab: ManagedTab, at connection: TmuxCCConnection) async -> Bool {
        do {
            _ = try await connection.sendCommand("kill-pane -t \(paneID)")
            finishTakingOut(paneID, of: tab, isClosed: true)
            return true
        } catch {
            finishTakingOut(paneID, of: tab, isClosed: false)
            // By now another tab can have the window.
            guard let now = await connection.fetchWindowLayout(paneID: paneID), let tab = tabs.first(where: { $0.tmuxWindowID == now.windowID && layoutObservers[$0.id]?.connection === connection }) else { return true }
            tab.isTmuxZoomed = now.isZoomed
            applyTmuxLayout(now, toTabID: tab.id, connection: connection)
            return false
        }
    }

    /// Those of `told` that are closed here already. IDs of panes are not used again, so it does not matter that the host may know it too.
    private func closing(in told: [String], hostID: String) -> [String] {
        told.filter { closingPanes["\(hostID):\($0)"].map { $0 > .now } == true }
    }

    // MARK: - What the hosts are told

    /// After everything that this host was told and asked before.
    func runErrand(at hostID: String, _ errand: @escaping @MainActor () async -> Void) {
        let before = errands[hostID], number = (before?.number ?? 0) + 1
        errands[hostID] = (number, Task { @MainActor [weak self] in
            await before?.last.value
            await errand()
            if let self, errands[hostID]?.number == number { errands[hostID] = nil }
        })
    }

    private func tellFocus(_ slot: any TmuxSlotHandle) {
        let hostID = slot.target.pane.hostID
        focusToTell[hostID] = slot.id
        runErrand(at: hostID) { [weak self] in
            // Only the last one, and by the name that Axon has given it meanwhile.
            guard let self, focusToTell[hostID] == slot.id else { return }
            focusToTell[hostID] = nil
            if (slot as? AxonTerminalSlot)?.isAwaitingPane != true { await onFocusAxonPane?(slot.target.key) }
        }
    }

    /// Ends a terminal whose pane lives on. If the user has typed something there that its shell does not read yet, that arrives first.
    private func leave(_ slot: any SurfaceSlotHandle) {
        guard !isEnding, let axon = slot as? AxonTerminalSlot, axon.isHoldingInput || axon.isSendingInput else { return slot.terminate() }
        axon.setVisible(false)
        axon.onExit = nil
        axon.onSwitch = nil
        leaving[axon.id] = axon
        Task { @MainActor [weak self] in
            await axon.sendTheRest(within: .seconds(30))
            self?.leaving[axon.id] = nil
            axon.terminate()
            self?.endWaiting(at: axon.target.pane.hostID)
        }
    }

    /// What was typed for this pane in another terminal goes on in this one, which gets the keys of the pane from now on.
    private func takeUnsentInput(for slot: AxonTerminalSlot) {
        guard !slot.isAwaitingPane else { return }
        for old in slots(showing: slot.target.key) where old !== slot { handOver(from: old, to: slot) }
        // What comes is another pane if this one has been made here before.
        if !slot.isHoldingInput, isPaneComing(at: slot.target.pane.hostID) {
            waiting.append((slot.target.pane.hostID, slot.waitForUnsentInput()))
        }
    }

    /// Axon still has to tell which pane it has made, and the user has typed something for it already.
    private func isPaneComing(at hostID: String) -> Bool {
        (Array(leaving.values) + tabs.flatMap { $0.newAxonPanes.map(\.slot) }).contains { $0.isAwaitingPane && $0.isHoldingInput && $0.target.pane.hostID == hostID }
    }

    private func endWaiting(at hostID: String) {
        guard !isPaneComing(at: hostID) else { return }
        for one in waiting where one.hostID == hostID { one.input.goOn() }
        waiting.removeAll { $0.hostID == hostID }
    }

    private func handOver(from old: AxonTerminalSlot, to new: AxonTerminalSlot) {
        guard let input = old.giveUnsentInput() else { return }
        new.takeUnsentInput(input)
        // Otherwise it ends as soon as it is known whether that has arrived.
        guard leaving[old.id] != nil, !old.isSendingInput else { return }
        leaving[old.id] = nil
        old.terminate()
    }

    /// Also those that nobody sees any more.
    private var axonSlots: [AxonTerminalSlot] {
        let all = tabs.flatMap { tab in Array(tab.dockedSlots.values) + Array(tab.tmuxPaneSlots.values) + [tab.tmuxSlot].compactMap { $0 } } + Array(previewSlotsByHost.values) + Array(leaving.values)
        var seen: Set<UUID> = []
        return all.compactMap { $0 as? AxonTerminalSlot }.filter { seen.insert($0.id).inserted }
    }

    private func slots(showing key: String) -> [AxonTerminalSlot] { axonSlots.filter { !$0.isAwaitingPane && $0.target.key == key } }

    /// Which terminals the user can see. Axon puts no agent to sleep that is on a screen.
    func tellShown(inSight isInSight: (String) -> Bool) {
        for slot in axonSlots { slot.isInSight = isInSight(slot.target.key) }
    }

    /// The user wants this one to sleep, or that was refused.
    func cover(_ key: String, _ isCovered: Bool) {
        for slot in slots(showing: key) { if isCovered { slot.goesToSleep() } else { slot.staysAwake() } }
    }

    /// The user has opened this pane, also if the keyboard was there already.
    func wake(_ key: String) {
        for slot in slots(showing: key) { slot.wakeForUser() }
    }

    /// Where the focus went when the pane with this key closed.
    func heir(of key: String) -> String? {
        var next = heirKeys[key], seen: Set = [key]
        while let key = next, seen.insert(key).inserted, let more = heirKeys[key] { next = more }
        return next
    }

    private func noteClosed(_ keys: [String], heir: String) {
        if heirKeys.count > 100 { heirKeys.removeAll() }
        for key in keys { heirKeys[key] = heir }
        heirKeys[heir] = nil
    }

    private func noteClosed(_ panes: Set<String>, heir: String, hostID: String) { noteClosed(panes.map { "\(hostID):\($0)" }, heir: "\(hostID):\(heir)") }

    /// The tree as Axon tells it, with the panes that it does not know of yet, and without those that are closed here.
    private func correcting(_ told: SplitNode<String>, in tab: ManagedTab, known: Set<String>) -> SplitNode<String> {
        let root = addingNewPanes(to: told, in: tab, known: known)
        return closing(in: root.paneIDs, hostID: tab.item?.pane.hostID ?? "").reduce(root) { $0.removing($1).node ?? $0 }
    }

    private func addingNewPanes(to told: SplitNode<String>, in tab: ManagedTab, known: Set<String>) -> SplitNode<String> {
        tab.newAxonPanes.removeAll { new in
            new.paneID.map(told.contains) == true || new.isKnown
        }
        guard !tab.newAxonPanes.isEmpty else { return told }
        var root = told
        // One of these will be ours, but only the answer to the request says which.
        if tab.newAxonPanes.contains(where: { $0.paneID == nil }) {
            for id in told.paneIDs where !known.contains(id) { root = root.removing(id).node ?? root }
        }
        // What is told is from here after a pane was closed, and has them already.
        for new in tab.newAxonPanes where !root.contains(new.id) {
            let split = root.splitting(target: new.source, axis: new.axis, newPaneID: new.id, ratio: 0.5)
            root = split.didSplit ? split.node : .split(axis: new.axis, ratio: 0.5, first: root, second: .leaf(new.id))
        }
        return root
    }

    public func expectUserSplit(in tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.pendingUserSplitAt = .now
    }

    func applyTmuxLayout(_ update: TmuxWindowLayoutUpdate, toTabID tabID: UUID, connection: TmuxCCConnection) {
        guard let tab = tabs.first(where: { $0.id == tabID }), tab.kind != .localNative, !tab.isDockedComposite else { return }
        let hostID = tab.item?.pane.hostID ?? ""
        func open(_ layout: TmuxParsedLayout) -> TmuxParsedLayout { closing(in: layout.paneIDs, hostID: hostID).reduce(layout) { $0.removing($1) ?? $0 } }
        // The zoomed one is closed here, and what is behind it was shown at once then.
        let hidden = update.layoutBehindZoom.map(open), isZoomed = update.isZoomed && hidden.map { $0.root.contains(update.layout.paneIDs[0]) } != false
        let update = TmuxWindowLayoutUpdate(
            windowID: update.windowID, layout: open(isZoomed ? update.layout : hidden ?? update.layout), isZoomed: isZoomed,
            activePaneID: update.activePaneID, layoutBehindZoom: isZoomed ? hidden : nil
        )
        let leaves = update.layout.paneIDs
        let primarySlot = primaryControlModeSlot(for: tab)
        let previousTree = tab.split.wholeTree
        let previousRoot = tab.tmuxSplitTree?.root
        let previousFocus = previousTree?.focusedPaneID
        let previousPaneIDs = Set(tab.tmuxPaneSlots.keys)
        let closed = Set(previousTree?.paneIDs ?? []).subtracting((update.layoutBehindZoom ?? update.layout).paneIDs)

        tab.tmuxWindowID = update.windowID
        tab.tmuxLayout = update.layout
        tab.split.layoutBehindZoom = update.layoutBehindZoom.flatMap { $0.paneIDs.count > 1 && leaves.count == 1 ? $0 : nil }

        if leaves.count <= 1 {
            if let heir = leaves.first { noteClosed(closed, heir: heir, hostID: hostID) }
            // Collapse back to single-pane rendering; if the old primary pane was killed,
            // promote the surviving pane slot so we never kill the live view.
            let survivingPaneID = leaves.first
            let survivingSlot = survivingPaneID.flatMap { paneID -> TmuxCCSlot? in
                if let slot = tab.tmuxPaneSlots[paneID] as? TmuxCCSlot { return slot }
                // It was behind the zoomed one, which is closed. Or it is the zoomed one now, and another was before.
                guard let shown = primarySlot?.target.pane.paneID, shown != paneID else { return nil }
                return makePaneSlot(paneID, in: tab, count: 1)
            }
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
                    oldPrimary.terminate(leavingConnectionTo: survivingSlot)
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

        for paneID in leaves {
            let slot: TmuxCCSlot
            if let existing = tab.tmuxPaneSlots[paneID] as? TmuxCCSlot {
                slot = existing
            } else if paneID == primaryPaneID, let primarySlot {
                slot = primarySlot
            } else {
                guard let created = makePaneSlot(paneID, in: tab, count: leaves.count) else { continue }
                slot = created
            }

            slot.managesWindowSize = false
            slot.onViewportSizeChange = { [weak self] _, _, _ in
                self?.syncSplitSizes(forTabID: tabID, connection: connection)
            }
            nextSlots[paneID] = slot
        }

        let isInitialMultiPaneLayout = previousPaneIDs.isEmpty && previousTree == nil
        let existingPaneSet = previousTree.map { Set($0.paneIDs) } ?? Set([primaryPaneID].compactMap { $0 })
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
        } else if let rest = previousTree?.keeping(leafSet, recent: tab.recentPanes()) {
            chosenFocus = rest.focusedPaneID
            // tmux goes to the pane that was used before, wherever that is.
            if chosenFocus != currentFocused { runErrand(at: hostID) { await connection.runControlCommand("select-pane -t \(chosenFocus)") } }
        } else if let activePane = update.activePaneID, leafSet.contains(activePane) {
            chosenFocus = activePane
        } else if let primaryPaneID, leafSet.contains(primaryPaneID) {
            chosenFocus = primaryPaneID
        } else {
            chosenFocus = leaves[0]
        }
        noteClosed(closed, heir: chosenFocus, hostID: hostID)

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

    /// The terminal of another pane in the tmux window of this tab.
    private func makePaneSlot(_ paneID: String, in tab: ManagedTab, count: Int) -> TmuxCCSlot? {
        guard let item = tab.item else { return nil }
        var pane = item.pane
        pane.paneID = paneID
        pane.windowPaneCount = count
        let sibling = AgentItem(key: "\(pane.hostID):\(paneID)", pane: pane, provider: .shell, state: .idle, displayName: item.displayName, dirName: item.dirName)
        let deckID = "p_\(tab.id.uuidString.prefix(6).lowercased())_\(paneID.replacingOccurrences(of: "%", with: ""))"
        guard let slot = slotFactory.makeControlModePaneSlot(item: sibling, deckID: deckID) else { return nil }
        slot.managesWindowSize = false
        wireTmuxSlotCallbacks(slot)
        startSlotSafely(slot)
        return slot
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
            if let previous = previous as? TmuxCCSlot, let next = next as? TmuxCCSlot { previous.terminate(leavingConnectionTo: next) } else { previous.terminate() }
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
            if chosenFocus != previousFocus, tab.id == activeTabID, let slot = nextSlots[chosenFocus] { tellFocus(slot) }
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
                leave(paneSlot)
            }
        }
        tab.split.end()
    }

    private func teardownTmuxSlots(in tab: ManagedTab) {
        var terminated = Set<UUID>()
        teardownTmuxSlots(in: tab, alreadyTerminated: &terminated)
    }

    private func teardownTmuxSlots(in tab: ManagedTab, alreadyTerminated: inout Set<UUID>) {
        teardownLayoutObserver(for: tab.id)
        let primaryID = tab.tmuxSlot?.id
        for (_, paneSlot) in tab.tmuxPaneSlots where paneSlot.id != primaryID {
            if alreadyTerminated.insert(paneSlot.id).inserted { leave(paneSlot) }
        }
        tab.split.end()
        if let primary = tab.tmuxSlot, alreadyTerminated.insert(primary.id).inserted { leave(primary) }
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
        if let slot = slot as? AxonTerminalSlot { takeUnsentInput(for: slot) }
        do {
            try slot.start()
        } catch {
            NSLog("Nekox failed to start terminal slot (%@): %@", slot.id.uuidString, String(describing: error))
        }
    }

    /// The terminal has these, so none of them may hold it. Otherwise it is never released.
    private func wireLocalSlotCallbacks(_ slot: any SurfaceSlotHandle, in tab: ManagedTab) {
        (slot as? LocalTerminalSlot)?.onUnsentInput = { [weak self] count in if let self, !isEnding { onUnsentInput?(count) } }
        slot.onTitleChange = { [weak self, weak tab, weak slot] _ in
            guard let self, let tab, let slot else { return }
            if tab.isDockedComposite {
                if tab.dockedSplitTree?.focusedPaneID == slot.id {
                    tab.title = slot.title
                    self.onTitleChange?()
                }
            } else if tab.splitTree?.focusedPaneID == slot.id {
                tab.title = slot.title
                self.onTitleChange?()
            }
        }
        slot.onFocusChange = { [weak self, weak tab, weak slot] focused in
            guard focused, let self, let tab, let slot else { return }
            if tab.isDockedComposite {
                self.focusDockedPane(paneID: slot.id, in: tab.id)
            } else {
                self.focusLocalPane(paneID: slot.id, in: tab.id)
            }
        }
        slot.onExit = { [weak self, weak tab, weak slot] _ in
            guard let self, let tab, let slot else { return }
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
            self?.onTitleChange?()
        }
        slot.onLoadingChange = { [weak self] _ in
            self?.onChange?()
        }
        slot.onHoverLinkChange = { [weak self, weak slot] url in
            guard let self, let slot else { return }
            guard self.activeSurfaceSlots().contains(where: { $0.id == slot.id }) else { return }
            self.onHoverLinkChange?(url)
        }
        (slot as? TmuxCCSlot)?.onPaneShown = { [weak self] in self?.onPaneShown?() }
        if let slot = slot as? AxonTerminalSlot {
            slot.onPaneShown = { [weak self] in self?.onPaneShown?() }
            slot.onUnsentInput = { [weak self] count in if let self, !isEnding { onUnsentInput?(count) } }
            slot.onDoubtfulInput = { [weak self] count in if let self, !isEnding { onDoubtfulInput?(count) } }
            slot.onUnsentFiles = { [weak self] in if let self, !isEnding { onUnsentFiles?() } }
            slot.onSwitch = { [weak self, weak slot] in if let self, let slot { takeUnsentInput(for: slot) } }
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
            undockPane(paneID: slotID, in: tab.id, isGone: true)
            return
        }
        // The other panes of its window stay as they are. Of a zoomed one, tmux shows only the terminal that the tab goes by.
        for tab in tabs {
            let primary = tab.kind == .preview ? tab.item.flatMap { previewSlotsByHost[Self.previewKey(for: $0)] } : tab.tmuxSlot
            let paneID = tab.tmuxPaneSlots.first { $0.value.id == slotID }?.key ?? (primary?.id == slotID ? primary?.target.pane.paneID : nil)
            if let paneID, takeOut(paneID, of: tab) { return }
        }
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
