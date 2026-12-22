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

    public init(
        controller: TerminalController,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        scriptRunner: any ScriptRunning = ShellRunner(),
        ccSessionManager: TmuxCCSessionManager? = nil,
        hostConfigProvider: (@MainActor (String) -> HostConfig?)? = nil
    ) {
        self.controller = controller
        self.controlDir = controlDir
        self.scriptRunner = scriptRunner
        self.ccSessionManager = ccSessionManager
        self.hostConfigProvider = hostConfigProvider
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
            scriptRunner: scriptRunner
        )
    }

    public func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
        let resolvedHost = hostConfigProvider?(item.pane.hostID) ?? item.pane.hostConfig
        if let ccSessionManager, prefersControlMode(for: item) {
            return TmuxCCSlot(
                deckID: deckID,
                target: item,
                controller: controller,
                sessionManager: ccSessionManager,
                hostConfig: resolvedHost,
                controlDir: controlDir,
                scriptRunner: scriptRunner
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
    // Native Ghostty split state for multi-pane `tmux -C` windows.
    public var tmuxWindowID: String?
    public var tmuxLayout: TmuxParsedLayout?
    public var tmuxSplitTree: SplitTree<String>?
    public var tmuxPaneSlots: [String: TmuxCCSlot] = [:]
    public var previousFocusedTmuxPaneID: String?
    public var needsPostSplitRehydrate: Bool = false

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
    public private(set) var tabs: [ManagedTab] = []
    public private(set) var activeTabID: UUID?
    public private(set) var previewSlotsByHost: [String: any TmuxSlotHandle] = [:]

    @ObservationIgnored
    public var onChange: (() -> Void)?

    @ObservationIgnored
    private let slotFactory: any TabSurfaceSlotFactory
    @ObservationIgnored
    private let poolInstanceTag: String
    @ObservationIgnored
    private var accessClock: UInt64 = 0
    @ObservationIgnored
    private var layoutObservers: [UUID: (connection: TmuxCCConnection, observerID: UUID)] = [:]

    public init(
        slotFactory: any TabSurfaceSlotFactory,
        maxCommittedTmuxSurfaces: Int = TabSurfacePool.defaultMaxCommittedTmuxSurfaces,
        poolInstanceTag: String? = nil
    ) {
        self.slotFactory = slotFactory
        self.maxCommittedTmuxSurfaces = max(1, maxCommittedTmuxSurfaces)
        self.poolInstanceTag = poolInstanceTag ?? String(UUID().uuidString.prefix(6).lowercased())
    }

    public var activeTab: ManagedTab? {
        guard let activeTabID else { return nil }
        return tabs.first(where: { $0.id == activeTabID })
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

        let hostID = item.pane.hostID
        let wantsCC = slotFactory.prefersControlMode(for: item)
        if let existingHostSlot = previewSlotsByHost[hostID] {
            let transportMismatch =
                (existingHostSlot is TmuxCCSlot && !wantsCC)
                || (existingHostSlot is TmuxTerminalSlot && wantsCC)
            if transportMismatch {
                existingHostSlot.terminate()
                previewSlotsByHost.removeValue(forKey: hostID)
                let sanitizedHost = DiscoveryScripts.sanitizeSessionComponent(hostID)
                let deckID = "p_\(sanitizedHost)_\(poolInstanceTag)"
                let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
                wireTmuxSlotCallbacks(slot)
                previewSlotsByHost[hostID] = slot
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
            let sanitizedHost = DiscoveryScripts.sanitizeSessionComponent(hostID)
            let deckID = "p_\(sanitizedHost)_\(poolInstanceTag)"
            let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
            wireTmuxSlotCallbacks(slot)
            previewSlotsByHost[hostID] = slot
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
            if let hostID = tab.item?.pane.hostID,
               let slot = previewSlotsByHost.removeValue(forKey: hostID)
            {
                slot.terminate()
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
            return tab.focusedLocalSlot
        case .committedTmux:
            return tab.focusedTmuxSlot
        case .preview:
            if let tree = tab.tmuxSplitTree, let slot = tab.tmuxPaneSlots[tree.focusedPaneID] {
                return slot
            }
            guard let hostID = tab.item?.pane.hostID else { return nil }
            return previewSlotsByHost[hostID]
        }
    }

    public func activeSurfaceSlots() -> [any SurfaceSlotHandle] {
        guard let tab = activeTab else { return [] }
        switch tab.kind {
        case .localNative:
            return Array(tab.localSlots.values)
        case .committedTmux:
            if !tab.tmuxPaneSlots.isEmpty {
                return Array(tab.tmuxPaneSlots.values)
            }
            return tab.tmuxSlot.map { [$0] } ?? []
        case .preview:
            if !tab.tmuxPaneSlots.isEmpty {
                return Array(tab.tmuxPaneSlots.values)
            }
            guard let hostID = tab.item?.pane.hostID,
                  let slot = previewSlotsByHost[hostID]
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

    public func syncSnapshots(_ snapshots: [HostSnapshot], hiddenStore: HiddenStore) {
        var byKey: [String: AgentItem] = [:]
        for snapshot in snapshots {
            for var item in snapshot.items {
                if let custom = hiddenStore.customName(for: item.key) {
                    item.displayName = custom
                }
                byKey[item.key] = item
            }
        }

        var changed = false
        for tab in tabs where tab.kind != .localNative {
            guard let key = tab.itemKey, let updated = byKey[key] else { continue }
            let newTitle = Self.displayTitle(for: updated)
            if tab.item != updated || tab.title != newTitle {
                tab.item = updated
                tab.title = newTitle
                changed = true
            }
            tab.tmuxSlot?.updateMetadata(from: updated)
            if let hostID = tab.item?.pane.hostID {
                for (paneID, paneSlot) in tab.tmuxPaneSlots {
                    if let siblingUpdated = byKey["\(hostID):\(paneID)"] {
                        paneSlot.updateMetadata(from: siblingUpdated)
                    }
                }
            }
            if tab.kind == .preview,
               let hostSlot = previewSlotsByHost[updated.pane.hostID],
               hostSlot.target.key == updated.key
            {
                hostSlot.updateMetadata(from: updated)
            }
        }
        if changed {
            onChange?()
        }
    }

    /// Terminates all open tmux slots for `hostID` and immediately rehydrates the active tab if it belongs to that host.
    public func rebindHost(hostID: String) {
        for tab in tabs where tab.kind == .preview && tab.item?.pane.hostID == hostID {
            teardownPreviewSplits(in: tab)
        }
        if let previewSlot = previewSlotsByHost.removeValue(forKey: hostID) {
            previewSlot.terminate()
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
            let sanitizedHost = DiscoveryScripts.sanitizeSessionComponent(hostID)
            let deckID = "p_\(sanitizedHost)_\(poolInstanceTag)"
            let slot = slotFactory.makeTmuxSlot(item: item, deckID: deckID)
            wireTmuxSlotCallbacks(slot)
            previewSlotsByHost[hostID] = slot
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
        tabs.removeAll()
        activeTabID = nil
        onChange?()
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
            tab.previousFocusedTmuxPaneID = tree.focusedPaneID
            tab.tmuxSplitTree = tree.focusing(paneID)
            if let slot = tab.tmuxPaneSlots[paneID], let conn = slot.activeCCConnection {
                Task {
                    await conn.runControlCommand("select-pane -t \(paneID)")
                }
            }
            onChange?()
        }
    }

    private func primaryControlModeSlot(for tab: ManagedTab) -> TmuxCCSlot? {
        switch tab.kind {
        case .committedTmux:
            return tab.tmuxSlot as? TmuxCCSlot
        case .preview:
            guard let hostID = tab.item?.pane.hostID else { return nil }
            return previewSlotsByHost[hostID] as? TmuxCCSlot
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
            self.layoutObservers[tab.id] = (connection: conn, observerID: obsID)
            self.applyTmuxLayout(update, toTabID: tab.id, connection: conn)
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
            // Collapse back to single-pane rendering cleanly.
            let primaryID = primarySlot?.id
            for (_, extraSlot) in tab.tmuxPaneSlots where extraSlot.id != primaryID {
                extraSlot.terminate()
            }
            tab.tmuxPaneSlots.removeAll()
            tab.tmuxSplitTree = nil
            tab.needsPostSplitRehydrate = false
            primarySlot?.managesWindowSize = true
            primarySlot?.onViewportSizeChange = nil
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

        let syncSplitSizesIfReady: @MainActor () -> Void = { [weak self, weak tab] in
            guard let self, let tab, let layout = tab.tmuxLayout, let winID = tab.tmuxWindowID else { return }
            let _ = self
            var leafSizes: [String: (columns: Int, rows: Int)] = [:]
            for (pid, paneSlot) in tab.tmuxPaneSlots {
                let vp = paneSlot.lastViewportSize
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
            let slotsToRehydrate = shouldRehydrate ? Array(tab.tmuxPaneSlots.values) : []
            Task { @MainActor [weak tab] in
                await connection.setSplitWindowLayoutSize(
                    windowID: winID,
                    columns: agg.columns,
                    rows: agg.rows,
                    paneResizeCommands: paneCommands
                )
                guard !slotsToRehydrate.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(180))
                guard let tab else { return }
                let liveIDs = Set(tab.tmuxPaneSlots.values.map(\.id))
                for paneSlot in slotsToRehydrate where liveIDs.contains(paneSlot.id) {
                    await paneSlot.rehydrate()
                }
            }
        }

        guard let baseItem = tab.item else { return }
        for paneID in leaves {
            let slot: TmuxCCSlot
            if let existing = tab.tmuxPaneSlots[paneID] {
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
            slot.onViewportSizeChange = { _, _, _ in
                syncSplitSizesIfReady()
            }
            nextSlots[paneID] = slot
        }

        let currentFocused = previousFocus
        let chosenFocus: String
        if let currentFocused, leafSet.contains(currentFocused) {
            chosenFocus = currentFocused
        } else if let primaryPaneID, leafSet.contains(primaryPaneID) {
            chosenFocus = primaryPaneID
        } else if let activePane = update.activePaneID, leafSet.contains(activePane) {
            chosenFocus = activePane
        } else {
            chosenFocus = leaves[0]
        }

        tab.tmuxPaneSlots = nextSlots
        tab.tmuxSplitTree = SplitTree(root: update.layout.root, focusedPaneID: chosenFocus)

        let sameStructure = (previousRoot?.hasSameStructure(as: update.layout.root) ?? false) && previousPaneIDs == leafSet
        let ratioChanged = previousRoot?.hasMateriallyDifferentRatios(from: update.layout.root, tolerance: 0.03) ?? true
        if !sameStructure || ratioChanged || previousFocus != chosenFocus {
            syncVisibility()
            onChange?()
        }
    }

    private func teardownPreviewSplits(in tab: ManagedTab) {
        teardownLayoutObserver(for: tab.id)
        let warmIDs = Set(previewSlotsByHost.values.map(\.id))
        for paneSlot in tab.tmuxPaneSlots.values {
            if warmIDs.contains(paneSlot.id) {
                paneSlot.managesWindowSize = true
                paneSlot.onViewportSizeChange = nil
            } else {
                paneSlot.terminate()
            }
        }
        tab.tmuxPaneSlots.removeAll()
        tab.tmuxSplitTree = nil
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
    }

    private func wireTmuxSlotCallbacks(_ slot: any TmuxSlotHandle) {
        slot.onTitleChange = { [weak self] _ in
            self?.onChange?()
        }
        slot.onLoadingChange = { [weak self] _ in
            self?.onChange?()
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
            tab.tmuxSlot = nil
            onChange?()
            return
        }
        if let entry = previewSlotsByHost.first(where: { $0.value.id == slotID }) {
            previewSlotsByHost.removeValue(forKey: entry.key)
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
