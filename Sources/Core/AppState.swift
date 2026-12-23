import Foundation
import Observation

public struct ProjectedItem: Sendable, Equatable, Identifiable {
    public var id: String { item.key }
    public let item: AgentItem
    public let hiddenReason: HiddenRuleKind?
    public let isPinned: Bool
    public let isUnread: Bool

    public var isHidden: Bool {
        hiddenReason != nil
    }

    public init(
        item: AgentItem,
        hiddenReason: HiddenRuleKind? = nil,
        isPinned: Bool = false,
        isUnread: Bool = false
    ) {
        self.item = item
        self.hiddenReason = hiddenReason
        self.isPinned = isPinned
        self.isUnread = isUnread
    }
}

public struct SessionGroup: Sendable, Equatable, Identifiable {
    public var id: String { "\(hostID):\(name)" }
    public let hostID: String
    public let hostLabel: String
    public let name: String
    public let isCollapsed: Bool
    public let isHidden: Bool
    public let waitCount: Int
    public let runCount: Int
    public let doneCount: Int
    public let items: [ProjectedItem]

    public var visibleItems: [ProjectedItem] {
        isCollapsed ? [] : items
    }
}

public struct HostGroup: Sendable, Equatable, Identifiable {
    public var id: String { host.id }
    public let host: HostConfig
    public let online: Bool
    public let seen: Bool
    public let error: String
    public let isCollapsed: Bool
    public let isHidden: Bool
    public let waitCount: Int
    public let runCount: Int
    public let doneCount: Int
    public let totalItemCount: Int
    public let sessions: [SessionGroup]

    public var visibleItems: [ProjectedItem] {
        guard !isCollapsed else { return [] }
        return sessions.flatMap(\.visibleItems)
    }
}

public struct StatusGroup: Sendable, Equatable, Identifiable {
    public var id: String { state.rawValue }
    public let state: AgentState
    public let items: [ProjectedItem]
}

public struct SidebarProjection: Sendable, Equatable {
    public let allItems: [AgentItem]
    public let filteredItems: [ProjectedItem]
    public let visibleItems: [ProjectedItem]
    public let pinnedItems: [ProjectedItem]
    public let unreadItems: [ProjectedItem]
    public let hostGroups: [HostGroup]
    public let statusGroups: [StatusGroup]
    public let hasWaitingUnread: Bool
    public let hiddenItemCount: Int

    public var attentionCount: Int {
        unreadItems.count
    }
}

@MainActor
@Observable
public final class AppState {
    public var config: NekoxConfig
    public var hiddenStore: HiddenStore
    public let discoveryEngine: DiscoveryEngine
    public var axonClient: AxonControlClient?

    public var snapshots: [HostSnapshot] = []
    public private(set) var tmuxSnapshots: [HostSnapshot] = []
    public private(set) var axonSnapshots: [HostSnapshot] = []
    public private(set) var axonWindowsByKey: [String: AxonWindowSummary] = [:]
    public var filter: SidebarFilter = .all
    public var groupingMode: GroupingMode = .byHost
    public var hostFilter: String = ""
    public var showBareShells: Bool
    public var searchQuery: String = ""
    public var peekHidden: Bool = false
    public var notificationsMuted: Bool
    public private(set) var siligoMatches: [String: SiliGoMatchedSession] = [:]

    public var activeKey: String = ""
    public var selectedKey: String = ""
    public private(set) var previewTargetKey: String?
    public private(set) var isPolling: Bool = false
    public private(set) var lastUpdatedAt: Date?

    @ObservationIgnored
    public var onPreviewDebounced: (@MainActor (AgentItem) -> Void)?

    @ObservationIgnored
    public var onSnapshotsUpdated: (@MainActor ([HostSnapshot]) -> Void)?

    @ObservationIgnored
    private var previewTask: Task<Void, Never>?
    @ObservationIgnored
    private var pollLoopTask: Task<Void, Never>?

    public init(
        config: NekoxConfig = .defaults(),
        hiddenStore: HiddenStore = HiddenStore(),
        discoveryEngine: DiscoveryEngine? = nil,
        axonClient: AxonControlClient? = nil
    ) {
        self.config = config
        self.hiddenStore = hiddenStore
        self.showBareShells = config.showBareShells
        self.notificationsMuted = config.disableNotifications
        self.discoveryEngine = discoveryEngine ?? DiscoveryEngine(controlDir: config.sshControlDir)
        if let axonClient {
            self.axonClient = axonClient
        } else if let endpoint = AxonEndpoint.fromConfig(config) {
            self.axonClient = AxonControlClient(endpoint: endpoint)
        } else {
            self.axonClient = nil
        }
        if let client = self.axonClient {
            Task { @MainActor [weak self, client] in
                await client.setOnUpdate { [weak self] nextSnapshots, nextWindows in
                    Task { @MainActor [weak self] in
                        self?.applyAxonUpdate(snapshots: nextSnapshots, windows: nextWindows)
                    }
                }
            }
        }
    }

    public func applyAxonUpdate(snapshots nextAxon: [HostSnapshot], windows: [String: AxonWindowSummary]) {
        axonSnapshots = nextAxon
        axonWindowsByKey = windows
        rebuildMergedSnapshots()
    }

    public func reconfigureAxon() {
        let oldClient = axonClient
        if let oldClient {
            Task {
                await oldClient.stopEventStream()
            }
        }
        guard let endpoint = AxonEndpoint.fromConfig(config) else {
            axonClient = nil
            if !axonSnapshots.isEmpty || !axonWindowsByKey.isEmpty {
                axonSnapshots = []
                axonWindowsByKey = [:]
                rebuildMergedSnapshots()
            }
            return
        }
        let client = AxonControlClient(endpoint: endpoint)
        axonClient = client
        Task { @MainActor [weak self, client] in
            await client.setOnUpdate { [weak self] nextSnapshots, nextWindows in
                Task { @MainActor [weak self] in
                    self?.applyAxonUpdate(snapshots: nextSnapshots, windows: nextWindows)
                }
            }
            await client.startEventStream()
        }
    }

    public func isAxonHost(_ hostID: String) -> Bool {
        axonSnapshots.contains(where: { $0.host.id == hostID })
    }

    public func applyTmuxSnapshotsForTesting(_ nextTmux: [HostSnapshot]) {
        tmuxSnapshots = nextTmux
        rebuildMergedSnapshots()
    }

    private func rebuildMergedSnapshots() {
        var merged: [HostSnapshot] = []
        var axonByHost: [String: HostSnapshot] = [:]
        for snap in axonSnapshots {
            axonByHost[snap.host.id] = snap
        }
        var consumedAxonHosts = Set<String>()

        for tmuxSnap in tmuxSnapshots {
            if let axonSnap = axonByHost[tmuxSnap.host.id] {
                consumedAxonHosts.insert(tmuxSnap.host.id)
                var combinedItems = axonSnap.items
                let axonKeys = Set(axonSnap.items.map(\.key))
                for item in tmuxSnap.items where !axonKeys.contains(item.key) {
                    combinedItems.append(item)
                }
                let isOnline = tmuxSnap.online || axonSnap.online
                merged.append(HostSnapshot(
                    host: tmuxSnap.host,
                    online: isOnline,
                    error: isOnline ? "" : (axonSnap.error.isEmpty ? tmuxSnap.error : axonSnap.error),
                    items: combinedItems
                ))
            } else {
                merged.append(tmuxSnap)
            }
        }
        for axonSnap in axonSnapshots where !consumedAxonHosts.contains(axonSnap.host.id) {
            merged.append(axonSnap)
        }
        snapshots = merged
        lastUpdatedAt = Date()
        onSnapshotsUpdated?(merged)
    }

    public func updateSiliGoMatches(_ matches: [String: SiliGoMatchedSession]) {
        siligoMatches = matches
    }

    public func resolvedDisplayName(for item: AgentItem) -> String {
        if let custom = hiddenStore.customName(for: item.key) {
            return custom
        }
        if let match = siligoMatches[item.key], SiliGoClient.shouldUseSyncedName(match, for: item) {
            return match.shortTitle
        }
        return item.displayName
    }

    // MARK: - Projection

    public var projection: SidebarProjection {
        var allItems: [AgentItem] = []
        for snapshot in snapshots {
            for var item in snapshot.items {
                item.displayName = resolvedDisplayName(for: item)
                allItems.append(item)
            }
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isSearching = !trimmedQuery.isEmpty

        let hostOrder: [String: Int] = Dictionary(
            uniqueKeysWithValues: config.hosts.enumerated().map { ($1.id, $0) }
        )

        var decorated: [(item: AgentItem, hiddenReason: HiddenRuleKind?)] = []
        decorated.reserveCapacity(allItems.count)
        var hiddenItemCount = 0

        for item in allItems {
            if !showBareShells && !item.provider.isAgent {
                continue
            }
            if !hostFilter.isEmpty && item.pane.hostID != hostFilter {
                continue
            }
            let (isHidden, reason) = hiddenStore.isItemHidden(item)
            if isHidden {
                hiddenItemCount += 1
            }
            if isHidden && !peekHidden {
                continue
            }
            if !filter.matches(item.state) {
                continue
            }
            if isSearching && !Self.matchesQuery(item, query: trimmedQuery) {
                continue
            }
            decorated.append((item, reason))
        }

        decorated.sort { lhs, rhs in
            let a = lhs.item
            let b = rhs.item
            if groupingMode == .byHost {
                let ha = hostOrder[a.pane.hostID] ?? Int.max
                let hb = hostOrder[b.pane.hostID] ?? Int.max
                if ha != hb { return ha < hb }
                if a.pane.session != b.pane.session { return a.pane.session < b.pane.session }
                if a.pane.windowIndex != b.pane.windowIndex { return a.pane.windowIndex < b.pane.windowIndex }
                if a.pane.paneIndex != b.pane.paneIndex { return a.pane.paneIndex < b.pane.paneIndex }
                return a.pane.paneID < b.pane.paneID
            } else {
                let pa = a.state.priority
                let pb = b.state.priority
                if pa != pb { return pa < pb }
                if a.pane.hostLabel != b.pane.hostLabel { return a.pane.hostLabel < b.pane.hostLabel }
                if a.displayName != b.displayName { return a.displayName < b.displayName }
                if a.pane.session != b.pane.session { return a.pane.session < b.pane.session }
                return a.pane.paneID < b.pane.paneID
            }
        }

        var pinnedItems: [ProjectedItem] = []
        var unpinned: [(item: AgentItem, hiddenReason: HiddenRuleKind?)] = []
        for entry in decorated {
            if hiddenStore.isPinned(entry.item.key) {
                pinnedItems.append(ProjectedItem(
                    item: entry.item,
                    hiddenReason: entry.hiddenReason,
                    isPinned: true,
                    isUnread: false
                ))
            } else {
                unpinned.append(entry)
            }
        }

        if groupingMode == .byStatus {
            var groups: [StatusGroup] = []
            var visible: [ProjectedItem] = pinnedItems
            var currentState: AgentState?
            var currentItems: [ProjectedItem] = []

            for entry in unpinned {
                if currentState != entry.item.state {
                    if let state = currentState, !currentItems.isEmpty {
                        groups.append(StatusGroup(state: state, items: currentItems))
                    }
                    currentState = entry.item.state
                    currentItems = []
                }
                let projected = ProjectedItem(
                    item: entry.item,
                    hiddenReason: entry.hiddenReason,
                    isPinned: false,
                    isUnread: false
                )
                currentItems.append(projected)
                visible.append(projected)
            }
            if let state = currentState, !currentItems.isEmpty {
                groups.append(StatusGroup(state: state, items: currentItems))
            }

            return SidebarProjection(
                allItems: allItems,
                filteredItems: visible,
                visibleItems: visible,
                pinnedItems: pinnedItems,
                unreadItems: [],
                hostGroups: [],
                statusGroups: groups,
                hasWaitingUnread: false,
                hiddenItemCount: hiddenItemCount
            )
        }

        // GroupingMode.byHost: hoist non-hidden waiting/done items into UNREAD above the tree.
        var unreadRaw: [(item: AgentItem, hiddenReason: HiddenRuleKind?)] = []
        var treeRaw: [(item: AgentItem, hiddenReason: HiddenRuleKind?)] = []
        var hasWaitingUnread = false
        for entry in unpinned {
            if entry.hiddenReason == nil && (entry.item.state == .waiting || entry.item.state == .done) {
                unreadRaw.append(entry)
                if entry.item.state == .waiting {
                    hasWaitingUnread = true
                }
            } else {
                treeRaw.append(entry)
            }
        }
        unreadRaw.sort { $0.item.state.priority < $1.item.state.priority }

        let unreadItems = unreadRaw.map {
            ProjectedItem(item: $0.item, hiddenReason: $0.hiddenReason, isPinned: false, isUnread: true)
        }

        var byHost: [String: [(item: AgentItem, hiddenReason: HiddenRuleKind?)]] = [:]
        for entry in treeRaw {
            byHost[entry.item.pane.hostID, default: []].append(entry)
        }

        var snapshotByHost: [String: HostSnapshot] = [:]
        for snap in snapshots {
            snapshotByHost[snap.host.id] = snap
        }

        var hostGroups: [HostGroup] = []
        var visible: [ProjectedItem] = []
        visible.append(contentsOf: pinnedItems)
        visible.append(contentsOf: unreadItems)

        var orderedHosts = config.hosts
        var knownHostIDs = Set(config.hosts.map(\.id))
        for snap in axonSnapshots where !knownHostIDs.contains(snap.host.id) {
            orderedHosts.append(snap.host)
            knownHostIDs.insert(snap.host.id)
        }

        for host in orderedHosts {
            if !hostFilter.isEmpty && host.id != hostFilter {
                continue
            }
            let hostHidden = hiddenStore.isHostHidden(host.id)
            if hostHidden && !peekHidden {
                continue
            }

            let snap = snapshotByHost[host.id]
            let seen = snap != nil
            let online = snap?.online ?? false
            let hostEntries = byHost[host.id] ?? []

            var hWait = 0
            var hRun = 0
            var hDone = 0
            var hostHasHidden = false
            for entry in hostEntries {
                if entry.hiddenReason != nil { hostHasHidden = true }
                switch entry.item.state {
                case .waiting: hWait += 1
                case .running: hRun += 1
                case .done: hDone += 1
                case .idle: break
                }
            }

            let hostCollapsed = !isSearching
                && !(peekHidden && (hostHidden || hostHasHidden))
                && hiddenStore.isHostCollapsed(host.id)

            // Bucket host entries by session preserving sorted order.
            var sessionBuckets: [(name: String, entries: [(item: AgentItem, hiddenReason: HiddenRuleKind?)])] = []
            for entry in hostEntries {
                let sname = entry.item.pane.session
                if let lastIndex = sessionBuckets.indices.last, sessionBuckets[lastIndex].name == sname {
                    sessionBuckets[lastIndex].entries.append(entry)
                } else {
                    sessionBuckets.append((name: sname, entries: [entry]))
                }
            }

            var sessionGroups: [SessionGroup] = []
            sessionGroups.reserveCapacity(sessionBuckets.count)
            for bucket in sessionBuckets {
                var sWait = 0
                var sRun = 0
                var sDone = 0
                var sessHasHidden = false
                for entry in bucket.entries {
                    if entry.hiddenReason != nil { sessHasHidden = true }
                    switch entry.item.state {
                    case .waiting: sWait += 1
                    case .running: sRun += 1
                    case .done: sDone += 1
                    case .idle: break
                    }
                }
                let hostSession = "\(host.id):\(bucket.name)"
                let sessHidden = hiddenStore.isSessionHidden(hostSession)
                let sessCollapsed = !isSearching
                    && !(peekHidden && (sessHidden || sessHasHidden))
                    && hiddenStore.isSessionCollapsed(hostSession)

                let projectedItems = bucket.entries.map {
                    ProjectedItem(item: $0.item, hiddenReason: $0.hiddenReason, isPinned: false, isUnread: false)
                }
                let group = SessionGroup(
                    hostID: host.id,
                    hostLabel: host.effectiveLabel,
                    name: bucket.name,
                    isCollapsed: sessCollapsed,
                    isHidden: sessHidden,
                    waitCount: sWait,
                    runCount: sRun,
                    doneCount: sDone,
                    items: projectedItems
                )
                sessionGroups.append(group)
                if !hostCollapsed && !sessCollapsed {
                    visible.append(contentsOf: projectedItems)
                }
            }

            hostGroups.append(HostGroup(
                host: host,
                online: online,
                seen: seen,
                error: snap?.error ?? "",
                isCollapsed: hostCollapsed,
                isHidden: hostHidden,
                waitCount: hWait,
                runCount: hRun,
                doneCount: hDone,
                totalItemCount: hostEntries.count,
                sessions: sessionGroups
            ))
        }

        var filteredOrdered: [ProjectedItem] = []
        filteredOrdered.reserveCapacity(decorated.count)
        filteredOrdered.append(contentsOf: pinnedItems)
        filteredOrdered.append(contentsOf: unreadItems)
        filteredOrdered.append(contentsOf: treeRaw.map {
            ProjectedItem(item: $0.item, hiddenReason: $0.hiddenReason, isPinned: false, isUnread: false)
        })

        return SidebarProjection(
            allItems: allItems,
            filteredItems: filteredOrdered,
            visibleItems: visible,
            pinnedItems: pinnedItems,
            unreadItems: unreadItems,
            hostGroups: hostGroups,
            statusGroups: [],
            hasWaitingUnread: hasWaitingUnread,
            hiddenItemCount: hiddenItemCount
        )
    }

    // MARK: - Polling

    public func refreshNow() async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }

        if let axonClient {
            _ = try? await axonClient.fetchTopology()
        }
        let result = await discoveryEngine.pollAll(hosts: config.hosts, activeKey: activeKey)
        tmuxSnapshots = result
        rebuildMergedSnapshots()
    }

    public func startPollingLoop() {
        stopPollingLoop()
        if let axonClient {
            Task {
                await axonClient.startEventStream()
            }
        }
        pollLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.refreshNow()
                let intervalMs = max(NekoxConfig.minPollIntervalMs, self.config.pollIntervalMs)
                do {
                    try await Task.sleep(for: .milliseconds(intervalMs))
                } catch {
                    break
                }
            }
        }
    }

    public func stopPollingLoop() {
        pollLoopTask?.cancel()
        pollLoopTask = nil
        if let axonClient {
            Task {
                await axonClient.stopEventStream()
            }
        }
    }

    public func markRead(key: String) async {
        let isAxonItem = axonSnapshots.contains { snap in
            snap.items.contains(where: { $0.key == key })
        }
        if isAxonItem, let axonClient {
            let doneRev = axonSnapshots
                .flatMap(\.items)
                .first(where: { $0.key == key })?.pane.doneRev
            try? await axonClient.markPaneRead(paneKey: key, readThrough: doneRev)
            for sIdx in axonSnapshots.indices {
                for iIdx in axonSnapshots[sIdx].items.indices where axonSnapshots[sIdx].items[iIdx].key == key {
                    axonSnapshots[sIdx].items[iIdx].unreadDone = false
                    if axonSnapshots[sIdx].items[iIdx].state == .done {
                        axonSnapshots[sIdx].items[iIdx].state = .idle
                    }
                }
            }
            rebuildMergedSnapshots()
            return
        }
        await discoveryEngine.markRead(key: key)
        for sIdx in tmuxSnapshots.indices {
            for iIdx in tmuxSnapshots[sIdx].items.indices where tmuxSnapshots[sIdx].items[iIdx].key == key {
                tmuxSnapshots[sIdx].items[iIdx].unreadDone = false
                if tmuxSnapshots[sIdx].items[iIdx].state == .done {
                    tmuxSnapshots[sIdx].items[iIdx].state = .idle
                }
            }
        }
        for sIdx in snapshots.indices {
            for iIdx in snapshots[sIdx].items.indices where snapshots[sIdx].items[iIdx].key == key {
                snapshots[sIdx].items[iIdx].unreadDone = false
                if snapshots[sIdx].items[iIdx].state == .done {
                    snapshots[sIdx].items[iIdx].state = .idle
                }
            }
        }
        onSnapshotsUpdated?(snapshots)
    }

    // MARK: - Debounced Preview

    public func schedulePreview(for item: AgentItem, debounceOverrideMs: Int? = nil) {
        previewTask?.cancel()
        selectedKey = item.key
        let delayMs = max(0, debounceOverrideMs ?? config.followDebounceMs)
        previewTask = Task { [weak self] in
            do {
                if delayMs > 0 {
                    try await Task.sleep(for: .milliseconds(delayMs))
                }
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.previewTargetKey = item.key
            self.onPreviewDebounced?(item)
        }
    }

    public func cancelPendingPreview() {
        previewTask?.cancel()
        previewTask = nil
    }

    // MARK: - State Mutations

    @discardableResult
    public func togglePinned(key: String, persist: Bool = true) throws -> Bool {
        let pinned = hiddenStore.togglePinned(key)
        if persist { try hiddenStore.save() }
        return pinned
    }

    @discardableResult
    public func hidePane(key: String, persist: Bool = true) throws -> Bool {
        let added = hiddenStore.addRule(.pane, value: key)
        if persist { try hiddenStore.save() }
        return added
    }

    @discardableResult
    public func hideSession(hostSession: String, persist: Bool = true) throws -> Bool {
        let added = hiddenStore.addRule(.session, value: hostSession)
        if persist { try hiddenStore.save() }
        return added
    }

    @discardableResult
    public func hideHost(hostID: String, persist: Bool = true) throws -> Bool {
        let added = hiddenStore.addRule(.host, value: hostID)
        if persist { try hiddenStore.save() }
        return added
    }

    @discardableResult
    public func hideProvider(_ provider: AgentProvider, persist: Bool = true) throws -> Bool {
        let added = hiddenStore.addRule(.provider, value: provider.rawValue)
        if persist { try hiddenStore.save() }
        return added
    }

    @discardableResult
    public func undoHide(persist: Bool = true) throws -> HiddenRule? {
        let restored = hiddenStore.undo()
        if restored != nil && persist {
            try hiddenStore.save()
        }
        return restored
    }

    @discardableResult
    public func removeHiddenRule(_ rule: HiddenRule, persist: Bool = true) throws -> Bool {
        let removed = hiddenStore.removeRule(rule.kind, value: rule.value)
        if removed && persist {
            try hiddenStore.save()
        }
        return removed
    }

    public func clearAllHiddenRules(persist: Bool = true) throws {
        hiddenStore.clearAll()
        if persist {
            try hiddenStore.save()
        }
    }

    public func toggleNotificationsMuted() {
        notificationsMuted.toggle()
    }

    @discardableResult
    public func toggleHostCollapsed(hostID: String, persist: Bool = true) throws -> Bool {
        let collapsed = hiddenStore.toggleHostCollapsed(hostID)
        if persist { try hiddenStore.save() }
        return collapsed
    }

    @discardableResult
    public func toggleSessionCollapsed(hostSession: String, persist: Bool = true) throws -> Bool {
        let collapsed = hiddenStore.toggleSessionCollapsed(hostSession)
        if persist { try hiddenStore.save() }
        return collapsed
    }

    public func setCustomName(_ name: String?, for key: String, persist: Bool = true) throws {
        hiddenStore.setCustomName(name, for: key)
        if persist { try hiddenStore.save() }
    }

    public func cycleHostFilter() {
        let ids = [""] + config.hosts.map(\.id)
        guard ids.count > 1 else {
            hostFilter = ""
            return
        }
        if let idx = ids.firstIndex(of: hostFilter) {
            hostFilter = ids[(idx + 1) % ids.count]
        } else {
            hostFilter = ""
        }
    }

    // MARK: - Search Matching

    private static func matchesQuery(_ item: AgentItem, query: String) -> Bool {
        let haystack = [
            item.displayName,
            item.dirName,
            item.provider.rawValue,
            item.provider.short,
            item.pane.hostLabel,
            item.pane.hostID,
            item.pane.session,
            item.pane.windowName,
            item.pane.cwd,
            item.summary,
        ].joined(separator: " ").lowercased()
        return haystack.contains(query)
    }
}
