import AppKit
import Foundation
import Observation

public struct ProjectedItem: Sendable, Equatable, Identifiable {
    /// Deeper levels are not indented any further.
    public var indentLevel: Int { min(depth, 4) }
    public var id: String { item.key }
    public let item: AgentItem
    public let hiddenReason: HiddenRuleKind?
    public let isPinned: Bool
    public let isUnread: Bool
    /// Above 0 for an agent that is listed under the one it works for.
    public let depth: Int
    /// The agent whose row this one is listed below.
    public let listedUnder: String?
    /// What that agent dispatched, and whether it is done.
    public let record: ChildRecord?
    /// How many rows are below this one while its children are shown.
    public fileprivate(set) var childCount = 0
    /// How many agents below this one wait for the user, also where more is folded.
    public fileprivate(set) var waitingBelow = 0

    public var isHidden: Bool {
        hiddenReason != nil
    }

    public var isPersisted: Bool {
        item.persisted
    }

    public init(
        item: AgentItem,
        hiddenReason: HiddenRuleKind? = nil,
        isPinned: Bool = false,
        isUnread: Bool = false,
        depth: Int = 0,
        listedUnder: String? = nil,
        record: ChildRecord? = nil
    ) {
        self.depth = depth
        self.listedUnder = listedUnder
        self.record = record
        self.item = item
        self.hiddenReason = hiddenReason
        self.isPinned = isPinned
        self.isUnread = isUnread
    }
}

/// Rows that are drawn together: a single one, or the panes of a split window with what they opened.
public struct SidebarRowBlock: Sendable, Equatable, Identifiable {
    public var id: String { rows[0].id }
    public let rows: [ProjectedItem]
    /// What is inside of the box of a split window: its panes, and splits among what they opened. Empty for a single row.
    public let parts: [SidebarRowBlock]
    public var isSplit: Bool { !parts.isEmpty }

    public static func blocks(of items: [ProjectedItem]) -> [SidebarRowBlock] {
        var result: [SidebarRowBlock] = []
        var start = 0
        while start < items.count {
            let first = items[start]
            var end = start + 1
            var parts: [SidebarRowBlock] = []
            if let window = first.item.pane.windowKey {
                func isPane(_ row: ProjectedItem) -> Bool { row.item.pane.windowKey == window }
                while end < items.count, items[end].depth > first.depth || (items[end].depth == first.depth && isPane(items[end])) {
                    end += 1
                }
                if items[start ..< end].count(where: isPane) < 2 {
                    end = start + 1
                } else {
                    var others: [ProjectedItem] = []
                    for row in items[start ..< end] {
                        if isPane(row) {
                            parts += blocks(of: others) + [SidebarRowBlock(rows: [row], parts: [])]
                            others = []
                        } else {
                            others.append(row)
                        }
                    }
                    parts += blocks(of: others)
                }
            }
            result.append(SidebarRowBlock(rows: Array(items[start ..< end]), parts: parts))
            start = end
        }
        return result
    }
}

public struct SessionGroup: Sendable, Equatable, Identifiable {
    public var id: String { isAxon ? "\(hostID):axon:\(name)" : "\(hostID):\(name)" }
    public var hostSessionKey: String { "\(hostID):\(name)" }
    public let hostID: String
    public let hostLabel: String
    public let name: String
    public let isAxon: Bool
    public let isCollapsed: Bool
    public let isHidden: Bool
    public let waitCount: Int
    public let runCount: Int
    public let doneCount: Int
    public let items: [ProjectedItem]

    public init(
        hostID: String,
        hostLabel: String,
        name: String,
        isAxon: Bool = false,
        isCollapsed: Bool,
        isHidden: Bool,
        waitCount: Int,
        runCount: Int,
        doneCount: Int,
        items: [ProjectedItem]
    ) {
        self.hostID = hostID
        self.hostLabel = hostLabel
        self.name = name
        self.isAxon = isAxon
        self.isCollapsed = isCollapsed
        self.isHidden = isHidden
        self.waitCount = waitCount
        self.runCount = runCount
        self.doneCount = doneCount
        self.items = items
    }

    public var visibleItems: [ProjectedItem] {
        isCollapsed ? [] : items
    }
}

public struct HostGroup: Sendable, Equatable, Identifiable {
    public var id: String { host.id }
    public let host: HostConfig
    public let online: Bool
    /// False on a Mac that still needs Axon. It is not offline, but there is nothing to show as fine either.
    public let isReady: Bool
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
    /// From top to bottom.
    static let order: [AgentState] = [.waiting, .done, .running, .idle]

    public var id: String { state.rawValue }
    /// `.done` stands for everything unread.
    public let state: AgentState
    public let items: [ProjectedItem]
}

public struct ChildAgentSummary: Sendable, Equatable {
    public let totalCount: Int
    public let runningCount: Int
    public let waitingCount: Int
    public let doneCount: Int

    public init(totalCount: Int, runningCount: Int, waitingCount: Int, doneCount: Int) {
        self.totalCount = totalCount
        self.runningCount = runningCount
        self.waitingCount = waitingCount
        self.doneCount = doneCount
    }
}

public struct SidebarProjection: Sendable, Equatable {
    public let allItems: [AgentItem]
    public let filteredItems: [ProjectedItem]
    public let visibleItems: [ProjectedItem]
    public let pinnedItems: [ProjectedItem]
    public let unreadItems: [ProjectedItem]
    /// The rows of the tab that is open, when it has a list of its own instead of the tree.
    public let activeItems: [ProjectedItem]
    /// What the user has to look at, and what works. Only a tab with a list of its own needs them.
    public let todoItems: [ProjectedItem]
    public let workingItems: [ProjectedItem]
    public let hostGroups: [HostGroup]
    public let statusGroups: [StatusGroup]
    public let hasWaitingUnread: Bool
    public let hiddenItemCount: Int
    public let childSummaries: [String: ChildAgentSummary]
    /// Which agent each agent works for.
    public let parentKeys: [String: String]
    /// Finished workers. `allItems` has them, but there is no row for them.
    public let finishedWorkerKeys: Set<String>

    public var attentionCount: Int {
        unreadItems.count
    }

    public init(
        allItems: [AgentItem],
        filteredItems: [ProjectedItem],
        visibleItems: [ProjectedItem],
        pinnedItems: [ProjectedItem],
        unreadItems: [ProjectedItem],
        activeItems: [ProjectedItem] = [],
        todoItems: [ProjectedItem] = [],
        workingItems: [ProjectedItem] = [],
        hostGroups: [HostGroup],
        statusGroups: [StatusGroup],
        hasWaitingUnread: Bool,
        hiddenItemCount: Int,
        childSummaries: [String: ChildAgentSummary] = [:],
        parentKeys: [String: String] = [:],
        finishedWorkerKeys: Set<String> = []
    ) {
        self.allItems = allItems
        self.filteredItems = filteredItems
        self.visibleItems = visibleItems
        self.pinnedItems = pinnedItems
        self.unreadItems = unreadItems
        self.activeItems = activeItems
        self.todoItems = todoItems
        self.workingItems = workingItems
        self.hostGroups = hostGroups
        self.statusGroups = statusGroups
        self.hasWaitingUnread = hasWaitingUnread
        self.hiddenItemCount = hiddenItemCount
        self.childSummaries = childSummaries
        self.parentKeys = parentKeys
        self.finishedWorkerKeys = finishedWorkerKeys
    }
}

@MainActor
@Observable
public final class AppState {
    public var config: NekoxConfig
    public var hiddenStore: HiddenStore
    public let discoveryEngine: DiscoveryEngine
    public var axonClient: AxonControlClient?
    /// Every time, also after a break.
    @ObservationIgnored var onAxonConnected: (() -> Void)?
    @ObservationIgnored var onAxonNoticeChanged: (() -> Void)?
    @ObservationIgnored var localAxon = LocalAxon()
    @ObservationIgnored private var axonWatch: Task<Void, Never>?
    @ObservationIgnored private var axonScreenWatch: UUID?
    /// What the last looks at this Mac found, and how many of them in a row.
    @ObservationIgnored private var axonLooks: (found: AxonNotice?, count: Int) = (nil, 0)
    /// What is missing for certain, whether the user needs Axon or not.
    private(set) var missingAxon: AxonNotice? { didSet { if missingAxon != oldValue { onAxonNoticeChanged?() } } }
    public let paneImages = PaneImagesModel()
    public let paneDocuments = PaneDocumentsModel()
    public private(set) var documentSource: DocumentSource?

    public var snapshots: [HostSnapshot] = []
    public private(set) var tmuxSnapshots: [HostSnapshot] = []
    public private(set) var axonSnapshots: [HostSnapshot] = []
    public private(set) var axonWindowsByKey: [String: AxonWindowSummary] = [:]
    public var filter: SidebarFilter = .all
    public var backendFilter: BackendFilter = .all
    public var groupingMode: GroupingMode = .byHost
    public var hostFilter: String = ""
    public var showBareShells: Bool
    public var searchQuery: String = ""
    public var peekHidden: Bool = false
    public var showChildAgents: Bool = false
    public private(set) var childHistory: ChildHistory
    /// Agents whose children the user folded. The others have them right below.
    public var foldedParentKeys: Set<String> { childHistory.folded }
    public private(set) var agentTimes: AgentTimes
    @ObservationIgnored
    private var visit: AgentTimes.Visit?
    public var notificationsMuted: Bool
    public private(set) var dispatchEdges: [AxonDispatchEdge] = []
    public private(set) var axonWorkers: [AxonWorker] = []
    private var knowsWorkers = false
    /// The agent whose row has the cursor.
    @ObservationIgnored
    var cursorKey: String? {
        didSet { if cursorKey != oldValue { releaseFinishedWorkers() } }
    }
    /// Workers that finished under the cursor. Their rows stay until it is somewhere else.
    private var heldWorkerKeys: Set<String> = []
    @ObservationIgnored
    private var releaseTask: Task<Void, Never>?
    /// The rows below move up then. That must not happen between the two clicks on one of them.
    @ObservationIgnored
    var releaseDelay: Duration = .seconds(NSEvent.doubleClickInterval)
    public private(set) var siligoMatches: [String: SiliGoMatchedSession] = [:]

    public var activeKey: String = ""
    public var selectedKey: String = ""
    public private(set) var previewTargetKey: String?
    public private(set) var isPolling: Bool = false
    public private(set) var lastUpdatedAt: Date?

    @ObservationIgnored
    public var onPreviewDebounced: (@MainActor (AgentItem) -> Void)?

    /// Only when something in them is new, or after a refresh that somebody asked for.
    @ObservationIgnored
    public var onSnapshotsUpdated: (@MainActor ([HostSnapshot]) -> Void)?

    /// After every round of polling, also if nothing is new. For what waits for something else than a change of the list.
    @ObservationIgnored
    var onPolled: (@MainActor () -> Void)?

    /// The next snapshots are told even if they are the same.
    @ObservationIgnored
    private var isUpdateOwed = true
    @ObservationIgnored
    private var historyCheckedAt = ContinuousClock.now
    /// How often to look for results that were shown for long enough.
    private static let historyPause = Duration.seconds(60)

    @ObservationIgnored
    public var onDispatchesUpdated: (@MainActor ([AxonDispatchEdge]) -> Void)?

    @ObservationIgnored
    public var axonPinPatchHandler: (@Sendable (String, Bool) async throws -> Void)?

    @ObservationIgnored
    public var axonPersistPatchHandler: (@Sendable (String, Bool) async throws -> Void)?

    @ObservationIgnored
    private var previewTask: Task<Void, Never>?
    @ObservationIgnored
    private var pollLoopTask: Task<Void, Never>?
    @ObservationIgnored
    private var activePollTask: Task<Void, Never>?
    @ObservationIgnored
    private var pollRequestedSeq: UInt64 = 0
    @ObservationIgnored
    private var pollCompletedSeq: UInt64 = 0
    /// Somebody wants to know now, also about hosts that rest.
    @ObservationIgnored
    private var looksEverywhere = false
    /// Also from Axon, which otherwise tells of changes by itself.
    @ObservationIgnored
    private var asksAxon = false
    @ObservationIgnored
    private var activation: (any NSObjectProtocol)?
    /// Whether the user can be looking at Nekox.
    @ObservationIgnored
    var isInUse: () -> Bool = { NSApp?.isActive == true && ScreenWatch.shared.isOn }
    @ObservationIgnored
    private var dismissedWaitingSignatures: [String: String] = [:]

    /// Agents that worked a moment ago. Many look idle again and again in the middle of a turn, mostly for up to 14 seconds,
    /// and the list of what works would move up and down with each of them.
    private var pausedKeys: Set<String> = []
    @ObservationIgnored
    private var pauseTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored
    var pauseDelay: Duration = .seconds(15)

    private static func waitingSignature(for item: AgentItem) -> String {
        "\(item.pane.doneRev)|\(item.summary)"
    }

    public init(
        config: NekoxConfig = .defaults(),
        hiddenStore: HiddenStore = HiddenStore(),
        discoveryEngine: DiscoveryEngine? = nil,
        axonClient: AxonControlClient? = nil
    ) {
        self.config = config
        self.hiddenStore = hiddenStore
        self.childHistory = ChildHistory(
            fileURL: hiddenStore.fileURL?.deletingLastPathComponent().appendingPathComponent("children.json")
        )
        self.agentTimes = AgentTimes(
            fileURL: hiddenStore.fileURL?.deletingLastPathComponent().appendingPathComponent("recent.json")
        )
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
                await self?.connectUpdates(client)
                await self?.connectWorkers(client)
                await self?.connectImages(client)
            }
        }
    }

    private func connectUpdates(_ client: AxonControlClient) async {
        await client.setOnUpdate { [weak self, weak client] snapshots, windows in
            Task { @MainActor [weak self, weak client] in
                guard let self, let client, self.axonClient === client else { return }
                self.applyAxonUpdate(snapshots: snapshots, windows: windows)
            }
        }
        await client.setOnDispatchesUpdate { [weak self, weak client] edges in
            Task { @MainActor [weak self, weak client] in
                guard let self, let client, self.axonClient === client else { return }
                self.applyAxonDispatches(edges)
            }
        }
    }

    private func connectWorkers(_ client: AxonControlClient) async {
        await client.setOnWorkersUpdate { [weak self, weak client] workers in
            Task { @MainActor [weak self, weak client] in
                guard let self, let client, self.axonClient === client else { return }
                self.applyAxonWorkers(workers)
            }
        }
    }

    /// The user can have changed to another server while the answer was on its way.
    private func addDocuments(_ documents: [SentDocument], to key: String, from client: AxonControlClient) {
        if axonClient === client { paneDocuments.add(documents, to: key) }
    }

    /// Finds out in the background what the agents in these panes have sent.
    public func askForDocuments(of paneKeys: Set<String>) {
        guard let client = axonClient else { return }
        paneDocuments.ask(paneKeys, prepare: { try await client.agentSessions() }, load: { sessions, key in
            guard let session = sessions[key] else { return [] }
            return try await client.sentDocuments(sessionID: session)
        })
    }

    private func connectImages(_ client: AxonControlClient) async {
        guard axonClient === client else { return }
        paneDocuments.reset()
        documentSource = DocumentSource(
            load: { try await client.document($0, known: $1) },
            list: { try await client.documents(hostID: $0, directory: $1) },
            save: { try await client.saveDocument($0, text: $1, version: $2) },
            picture: { try await client.documentPicture($0, source: $1) }
        )
        paneImages.connect(to: PaneImagesModel.Source(
            // One request brings both.
            images: { [weak self] key in
                let files = try await client.sentFiles(paneKey: key)
                await self?.addDocuments(files.documents, to: key, from: client)
                return files.images
            },
            paneKey: { try await client.paneKey(ofAgentSession: $0) },
            data: { try await client.imageData($0) }
        ))
        await client.setOnImages { [weak self, weak client] event in
            Task { @MainActor [weak self, weak client] in
                guard let self, let client, self.axonClient === client else { return }
                self.paneImages.handle(event)
                if case .connected = event {
                    self.paneDocuments.forgetAsked()
                    self.onAxonConnected?()
                }
                guard case let .sentDocuments(sessionID, documents) = event else { return }
                let key = try? await client.paneKey(ofAgentSession: sessionID)
                guard self.axonClient === client else { return }
                if let key { self.paneDocuments.add(documents, to: key) } else { self.paneDocuments.forgetAsked() }
            }
        }
    }

    public func applyAxonUpdate(snapshots nextAxon: [HostSnapshot], windows: [String: AxonWindowSummary]) {
        if !dismissedWaitingSignatures.isEmpty {
            var incomingByKey: [String: AgentItem] = [:]
            for snap in nextAxon {
                for item in snap.items {
                    incomingByKey[item.key] = item
                }
            }
            dismissedWaitingSignatures = dismissedWaitingSignatures.filter { key, _ in
                guard let incoming = incomingByKey[key] else { return false }
                return incoming.state == .waiting
            }
        }
        let isGone = nextAxon.isEmpty && !axonSnapshots.isEmpty
        let isNew = nextAxon != axonSnapshots || windows != axonWindowsByKey
        if isNew { (axonSnapshots, axonWindowsByKey, isUpdateOwed) = (nextAxon, windows, true) }
        if !nextAxon.isEmpty {
            missingAxon = nil
            axonWatch?.cancel()
        } else if isGone {
            watchForAxon()
        }
        guard isNew || isUpdateOwed else { return }
        // First, because the sidebar is rebuilt from both as soon as the snapshots change.
        updateChildHistory()
        rebuildMergedSnapshots()
    }

    private func updateChildHistory() {
        // Without a snapshot yet, every window would look closed.
        guard !axonSnapshots.isEmpty else { return }
        let items = withWorkers(axonSnapshots.flatMap(\.items))
        let onlineHosts = Set(axonSnapshots.filter(\.online).map { canonicalHostID(for: $0.host.id) })
        var next = childHistory
        let isChanged = next.update(
            items: items,
            openers: Self.openers(of: items),
            edges: dispatchEdges,
            isOnline: { key in
                // Not asked yet is not the same as gone.
                if !self.knowsWorkers, key.contains(":w-") { return false }
                return onlineHosts.contains(self.canonicalHostID(for: String(key.prefix { $0 != ":" })))
            },
            unlisted: Set(axonWorkers.filter(\.isFinished).map(\.workerKey)).subtracting(heldWorkerKeys)
        )
        guard isChanged else { return }
        childHistory = next
        childHistory.save()
    }

    public func applyAxonDispatches(_ edges: [AxonDispatchEdge]) {
        dispatchEdges = edges
        updateChildHistory()
        onDispatchesUpdated?(edges)
    }

    public func applyAxonWorkers(_ workers: [AxonWorker]) {
        guard workers != axonWorkers || !knowsWorkers else { return }
        knowsWorkers = true
        var held = heldWorkerKeys
        if let cursorKey, axonWorkers.contains(where: { $0.workerKey == cursorKey && !$0.isFinished }) { held.insert(cursorKey) }
        held.formIntersection(workers.filter(\.isFinished).map(\.workerKey))
        if held != heldWorkerKeys { heldWorkerKeys = held }
        axonWorkers = workers
        updateChildHistory()
        onDispatchesUpdated?(dispatchEdges)
    }

    private func releaseFinishedWorkers() {
        guard heldWorkerKeys.contains(where: { $0 != cursorKey }) else { return }
        releaseTask?.cancel()
        releaseTask = Task { [weak self, releaseDelay] in
            try? await Task.sleep(for: releaseDelay)
            guard !Task.isCancelled, let self else { return }
            let held = heldWorkerKeys.filter { $0 == self.cursorKey }
            guard held != heldWorkerKeys else { return }
            heldWorkerKeys = held
            updateChildHistory()
            onDispatchesUpdated?(dispatchEdges)
        }
    }

    /// `items` and the agents without a window that work for one of them. They are not in `snapshots`:
    /// everything there has a terminal to open, and its owner is told already when they finish.
    private func withWorkers(_ items: [AgentItem]) -> [AgentItem] {
        guard !axonWorkers.isEmpty else { return items }
        let workers = axonWorkers.map { $0.toAgentItem() }
        let openers = Self.openers(of: items + workers)
        let known = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return items + workers.compactMap { worker in
            guard let opener = openers[worker.key].flatMap({ known[$0] }) else { return nil }
            // It has no session of its own. Where the opener has no row, it takes that place.
            var worker = worker
            worker.pane.hostID = opener.pane.hostID
            worker.pane.session = opener.pane.session
            worker.pane.windowIndex = opener.pane.windowIndex
            worker.pane.paneIndex = opener.pane.paneIndex
            worker.pane.cwd = opener.pane.cwd
            return worker
        }
    }

    /// Folds the children of `key`, or lists them below it again. Returns false when it has none.
    @discardableResult
    public func toggleChildren(of key: String) -> Bool {
        // Only where the list has something to fold, also when it is folded in another one.
        guard projection.childSummaries[key] != nil else { return false }
        if childHistory.folded.remove(key) == nil {
            childHistory.folded.insert(key)
        }
        childHistory.save()
        return true
    }

    /// Lists `key` below the agents it works for, so that it has a row. Returns true if any was folded.
    @discardableResult
    public func expandParents(of key: String, persist: Bool = true) -> Bool {
        let parents = projection.parentKeys
        var folded = childHistory.folded
        var seen: Set<String> = [key]
        var current = key
        while let up = parents[current], seen.insert(up).inserted {
            folded.remove(up)
            current = up
        }
        guard folded != childHistory.folded else { return false }
        childHistory.folded = folded
        if persist { childHistory.save() }
        return true
    }

    /// Whether the user hid the item. Panes of this Mac carry its own name, while its row, which can be hidden, has the configured ID.
    public func hiddenState(of item: AgentItem) -> (hidden: Bool, reason: HiddenRuleKind?) {
        let state = hiddenStore.isItemHidden(item)
        guard !state.hidden, hiddenStore.isHostHidden(canonicalHostID(for: item.pane.hostID)) else { return state }
        return (true, .host)
    }

    /// Which agent opened each agent. Shells are neither parents nor children: one in between is skipped,
    /// and what was opened from a shell of the user is on its own.
    nonisolated static func openers(of items: [AgentItem]) -> [String: String] {
        let byKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: String] = [:]
        for item in items where item.provider.isAgent {
            guard var parent = item.parentKey else { continue }
            var seen: Set<String> = [item.key]
            while seen.insert(parent).inserted, let shell = byKey[parent], !shell.provider.isAgent, let next = shell.parentKey {
                parent = next
            }
            // An opener that isn't known now may be on a host that is offline.
            if parent != item.key, byKey[parent]?.provider.isAgent != false { result[item.key] = parent }
        }
        return result
    }

    /// The keys without a row of their own: a row further up leads to them. An agent that isn't shown breaks the way.
    static func foldedKeys(
        of keys: [String], rows: Set<String>, parents: [String: String], shown: Set<String>
    ) -> Set<String> {
        Set(keys.filter { key in
            var path = [key]
            while let up = parents[path[path.count - 1]], shown.contains(up) {
                if path.contains(up) {
                    // In a loop one of them has to stay.
                    if up == key, path.filter(rows.contains).min() == key { return false }
                    break
                }
                path.append(up)
            }
            return path.dropFirst().contains(where: rows.contains)
        })
    }

    /// The children of each parent in `listed`, and theirs, folded or not. A child has one place only,
    /// also when parents form a cycle.
    static func nestedChildren(
        of listed: [AgentItem], candidates: [AgentItem], parents: [String: String]
    ) -> [String: [AgentItem]] {
        let byParent = Dictionary(grouping: candidates.filter { parents[$0.key] != nil }, by: { parents[$0.key] ?? "" })
        let listedKeys = Set(listed.map(\.key))
        let candidateKeys = Set(candidates.map(\.key))
        var placed = Set<String>()
        var result: [String: [AgentItem]] = [:]
        func place(_ key: String) {
            guard placed.insert(key).inserted else { return }
            for child in byParent[key] ?? [] where !placed.contains(child.key) {
                result[key, default: []].append(child)
                place(child.key)
            }
        }
        // Items that may end up below a listed one, however far, wait until that one had its turn.
        let waits: (AgentItem) -> Bool = { item in
            var key = item.key
            var seen: Set<String> = [key]
            while let up = parents[key], seen.insert(up).inserted {
                if listedKeys.contains(up) { return true }
                // Without that one there is no way down from the others above it.
                guard candidateKeys.contains(up) else { return false }
                key = up
            }
            return false
        }
        for item in listed where !waits(item) { place(item.key) }
        for item in listed where waits(item) { place(item.key) }
        return result
    }

    /// The agents in `rows` that wait for the user, then those that are unread, also when they went on working.
    /// What an agent opened is its business, as long as that agent is among `known`.
    static func todoItems(in rows: [ProjectedItem], parents: [String: String], known: Set<String>) -> [ProjectedItem] {
        let own = rows.filter { row in
            !row.isHidden && row.item.provider.isAgent && !row.item.isWorker && SidebarFilter.todo.matches(row.item)
                && parents[row.item.key].map(known.contains) != true
        }
        return (own.filter(\.item.isWaitingForConfirmation) + own.filter { !$0.item.isWaitingForConfirmation }).map {
            ProjectedItem(item: $0.item, isUnread: true, record: $0.record)
        }
    }

    /// The agents in `rows` that work. One in `paused` still does.
    static func workingItems(in rows: [ProjectedItem], paused: Set<String> = []) -> [ProjectedItem] {
        rows.filter {
            !$0.isHidden && $0.item.provider.isAgent && !$0.item.isWorker
                && ($0.item.state == .running || paused.contains($0.item.key))
        }.map {
            ProjectedItem(item: $0.item, isUnread: $0.isUnread, record: $0.record)
        }
    }

    /// Counts the agents that work for each agent, children of children included.
    public static func buildChildSummaries(
        from items: [AgentItem], parents: [String: String]? = nil
    ) -> [String: ChildAgentSummary] {
        let parents = parents ?? openers(of: items)
        var childrenByParent: [String: [AgentItem]] = [:]
        for item in items {
            guard let parent = parents[item.key] else { continue }
            childrenByParent[parent, default: []].append(item)
        }
        guard !childrenByParent.isEmpty else { return [:] }

        var summaries: [String: ChildAgentSummary] = [:]
        summaries.reserveCapacity(childrenByParent.count)

        for parentKey in childrenByParent.keys {
            var visited = Set<String>([parentKey])
            var queue = childrenByParent[parentKey] ?? []
            var total = 0
            var running = 0
            var waiting = 0
            var done = 0
            var idx = 0
            while idx < queue.count {
                let child = queue[idx]
                idx += 1
                guard visited.insert(child.key).inserted else { continue }
                total += 1
                if child.isWaitingForConfirmation {
                    waiting += 1
                } else if child.state == .running {
                    running += 1
                } else if child.isUnreadCompletion {
                    done += 1
                }
                if let grandChildren = childrenByParent[child.key] {
                    queue.append(contentsOf: grandChildren)
                }
            }
            if total > 0 {
                summaries[parentKey] = ChildAgentSummary(
                    totalCount: total,
                    runningCount: running,
                    waitingCount: waiting,
                    doneCount: done
                )
            }
        }
        return summaries
    }

    /// What the user has to do before Axon works here, if they have a use for it.
    var axonNotice: AxonNotice? {
        guard axonSnapshots.isEmpty, watchedSocket != nil, let missingAxon else { return nil }
        guard missingAxon == .notInstalled else { return missingAxon }
        // The first answer about this Mac says whether they work in tmux here.
        return worksWithoutAxon || tmuxSnapshots.isEmpty ? nil : missingAxon
    }

    /// In tmux, here or over SSH.
    private var worksWithoutAxon: Bool { snapshots.contains { !$0.items.isEmpty } || config.hosts.contains { !$0.local } }

    /// The socket of the Axon of this Mac. Any other address leads to one that is not here, and an empty one means that Axon is off.
    private var watchedSocket: (path: String, token: String)? {
        guard case let .unixSocket(path, token) = AxonEndpoint.fromConfig(config),
              path == AxonEndpoint.expandTilde(NekoxConfig.defaultAxonSocketPath) || path == testedSocket
        else { return nil }
        return (path, token)
    }

    /// Set by tests, which must not look for the Axon of the user.
    @ObservationIgnored var testedSocket: String?

    func lookForAxon() async {
        guard axonSnapshots.isEmpty, let watched = watchedSocket else { return }
        let local = localAxon
        let found = await Task.detached(priority: .utility) { local.notice(socket: watched.path, token: watched.token) }.value
        // Meanwhile Axon can have answered, or the user can have changed the address.
        guard !Task.isCancelled, axonSnapshots.isEmpty, let now = watchedSocket, now == watched else { return }
        axonLooks = (found, found == axonLooks.found ? axonLooks.count + 1 : 1)
        // Axon takes some seconds to start or to restart. After 8 of them it is not on its way.
        let isCertain = axonLooks.count >= (found == .notInstalled || found == .refused ? 2 : 5)
        // What the user reads already stays while it is counted anew.
        if isCertain || found != missingAxon { missingAxon = isCertain ? found : nil }
    }

    /// Until the next look for Axon. Nil while there is nothing to look for.
    var axonPause: Duration? {
        guard axonSnapshots.isEmpty, watchedSocket != nil else { return nil }
        guard isInUse() else { return .seconds(15) }
        return switch axonLooks.found {
        case nil: .seconds(axonLooks.count == 0 ? 2 : 5)
        case .notInstalled where axonLooks.count > 1 && worksWithoutAxon: .seconds(60)
        default: .seconds(2)
        }
    }

    /// Starts to count anew: after a break Axon needs its time again.
    private func watchForAxon() {
        axonWatch?.cancel()
        axonWatch = nil
        axonLooks = (nil, 0)
        guard pollLoopTask != nil, axonPause != nil else { return }
        axonWatch = Task { [weak self] in
            while !Task.isCancelled {
                if self?.isInUse() == true { await self?.lookForAxon() } else { self?.axonLooks = (nil, 0) }
                guard let pause = self?.axonPause else { return }
                try? await Task.sleep(for: pause)
            }
        }
    }

    public func reconfigureAxon() {
        let oldClient = axonClient
        if let oldClient {
            Task {
                await oldClient.stopEventStream()
            }
        }
        axonWorkers = []
        heldWorkerKeys = []
        knowsWorkers = false
        missingAxon = nil
        defer { watchForAxon() }
        guard let endpoint = AxonEndpoint.fromConfig(config) else {
            axonClient = nil
            paneImages.connect(to: nil)
            paneDocuments.reset()
            documentSource = nil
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
            await self?.connectUpdates(client)
            await self?.connectWorkers(client)
            await self?.connectImages(client)
            await client.startEventStream()
        }
    }

    public func canonicalHostID(for rawHostID: String) -> String {
        if config.hosts.contains(where: { $0.id == rawHostID }) {
            return rawHostID
        }
        let lowered = rawHostID.lowercased()
        if let localMatch = config.hosts.first(where: { $0.local && $0.effectiveLabel.lowercased() == lowered }) {
            return localMatch.id
        }
        return rawHostID
    }

    /// Whether this is the Mac that Nekox runs on.
    func isLocalHost(_ hostID: String) -> Bool { resolveHostConfig(hostID: canonicalHostID(for: hostID))?.local ?? false }

    /// The keys of all panes that share the window of this one, itself first.
    func keysInWindow(of item: AgentItem) -> [String] {
        guard let window = item.pane.windowKey else { return [item.key] }
        return [item.key] + snapshots.lazy.flatMap(\.items).filter { $0.pane.windowKey == window && $0.key != item.key }.map(\.key)
    }

    /// Only if its host says so. One that is offline, or was not asked yet, says nothing.
    func isClosed(_ paneKey: String) -> Bool {
        let hostID = String(paneKey.prefix { $0 != ":" }), isTmux = paneKey.contains(":%")
        // Axon can have the panes of tmux too, with its own name for this machine.
        let tmux = isTmux ? tmuxSnapshots.filter { $0.host.id == hostID } : [], axon = axonSnapshots.filter { $0.host.id == hostID }
        /// A list without any such pane says nothing either: the command for it may have failed, and Axon does not always have tmux.
        func isList(_ host: HostSnapshot) -> Bool { host.items.contains { $0.key.contains(":%") == isTmux } }
        guard (tmux + axon).allSatisfy(\.online), tmux.allSatisfy(isList), (tmux + axon).contains(where: isList) else { return false }
        return !(tmux + axon).contains { $0.items.contains { $0.key == paneKey } }
    }

    func isInAnotherWindow(_ paneKey: String, than item: AgentItem) -> Bool {
        snapshots.lazy.flatMap(\.items).first { $0.key == paneKey }.map { $0.pane.windowKey != item.pane.windowKey } ?? false
    }

    public func isAxonHost(_ hostID: String) -> Bool {
        axonSnapshots.contains(where: { $0.host.id == hostID || canonicalHostID(for: $0.host.id) == hostID })
    }

    public static let defaultAxonTabSessionName = "default"

    public func resolveAxonHostID(for host: HostConfig) -> String? {
        if let match = axonSnapshots.first(where: { $0.host.id == host.id }) {
            return match.host.id
        }
        if host.local {
            let label = host.effectiveLabel.lowercased()
            if let match = axonSnapshots.first(where: { $0.host.id.lowercased() == label }) {
                return match.host.id
            }
        }
        return nil
    }

    public func resolveLocalAxonHostID() -> String? {
        if let localHost = config.hosts.first(where: { $0.local }) {
            if let resolved = resolveAxonHostID(for: localHost) {
                return resolved
            }
            if axonSnapshots.isEmpty, axonClient != nil {
                let label = localHost.effectiveLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                return label.isEmpty ? localHost.id : label
            }
        }
        if let onlineLocal = axonSnapshots.first(where: { $0.online && $0.host.local }) {
            return onlineLocal.host.id
        }
        return nil
    }

    public func canCreateAxonSession(on host: HostConfig) -> Bool {
        axonClient != nil && resolveAxonHostID(for: host) != nil
    }

    public func canCreateTmuxSession(on host: HostConfig) -> Bool {
        config.hosts.contains(where: { $0.id == host.id }) || host.local || !host.ssh.isEmpty
    }

    public func resolveHostConfig(hostID: String) -> HostConfig? {
        if let configured = config.hosts.first(where: { $0.id == hostID }) {
            return configured
        }
        return axonSnapshots.first(where: { $0.host.id == hostID })?.host
    }

    public func applyTmuxSnapshotsForTesting(_ nextTmux: [HostSnapshot]) {
        takeTmux(nextTmux)
        rebuildMergedSnapshots()
    }

    private func takeTmux(_ next: [HostSnapshot]) {
        if next != tmuxSnapshots { (tmuxSnapshots, isUpdateOwed) = (next, true) }
    }

    private func rebuildMergedSnapshots() {
        var merged: [HostSnapshot] = []
        var axonByCanonicalHost: [String: HostSnapshot] = [:]
        for snap in axonSnapshots {
            let canonical = canonicalHostID(for: snap.host.id)
            var adjustedSnap = snap
            if !dismissedWaitingSignatures.isEmpty {
                for idx in adjustedSnap.items.indices {
                    let item = adjustedSnap.items[idx]
                    if item.state == .waiting,
                       dismissedWaitingSignatures[item.key] == Self.waitingSignature(for: item)
                    {
                        adjustedSnap.items[idx].state = .idle
                        adjustedSnap.items[idx].unreadDone = false
                    }
                }
            }
            if var existing = axonByCanonicalHost[canonical] {
                let seenKeys = Set(existing.items.map(\.key))
                for item in adjustedSnap.items where !seenKeys.contains(item.key) {
                    existing.items.append(item)
                }
                existing.online = existing.online || adjustedSnap.online
                if existing.online {
                    existing.error = ""
                } else if existing.error.isEmpty {
                    existing.error = adjustedSnap.error
                }
                axonByCanonicalHost[canonical] = existing
            } else {
                axonByCanonicalHost[canonical] = adjustedSnap
            }
        }
        var consumedCanonicalHosts = Set<String>()

        for tmuxSnap in tmuxSnapshots {
            let canonical = canonicalHostID(for: tmuxSnap.host.id)
            if let axonSnap = axonByCanonicalHost[canonical] {
                consumedCanonicalHosts.insert(canonical)
                var combinedItems = axonSnap.items
                let axonKeys = Set(axonSnap.items.map(\.key))
                let axonPaneIDs = Set(axonSnap.items.map(\.pane.paneID))
                for item in tmuxSnap.items {
                    if axonKeys.contains(item.key) {
                        continue
                    }
                    if !item.pane.wrappedAxonKey.isEmpty && axonKeys.contains(item.pane.wrappedAxonKey) {
                        continue
                    }
                    if !item.pane.paneID.isEmpty && axonPaneIDs.contains(item.pane.paneID) {
                        continue
                    }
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
        for axonSnap in axonSnapshots {
            let canonical = canonicalHostID(for: axonSnap.host.id)
            guard !consumedCanonicalHosts.contains(canonical) else { continue }
            consumedCanonicalHosts.insert(canonical)
            let groupedAxon = axonByCanonicalHost[canonical] ?? axonSnap
            if let configuredHost = config.hosts.first(where: { $0.id == canonical }) {
                merged.append(HostSnapshot(
                    host: configuredHost,
                    online: groupedAxon.online,
                    error: groupedAxon.error,
                    items: groupedAxon.items
                ))
            } else {
                merged.append(groupedAxon)
            }
        }
        notePauses(in: merged)
        var times = agentTimes
        if times.update(items: merged.flatMap(\.items)) {
            agentTimes = times
            agentTimes.save()
        }
        guard isUpdateOwed || merged != snapshots else { return }
        isUpdateOwed = false
        if merged != snapshots { snapshots = merged }
        lastUpdatedAt = Date()
        onSnapshotsUpdated?(merged)
    }

    /// Time alone changes the history: a result is shown for a day.
    private func checkHistory() {
        guard ContinuousClock.now - historyCheckedAt >= Self.historyPause else { return }
        historyCheckedAt = .now
        let before = childHistory
        updateChildHistory()
        if childHistory != before { onDispatchesUpdated?(dispatchEdges) }
    }

    /// Notes that the terminal of `key` has the focus, or that none has. Returns true when the list by status changed its order.
    public func noteOpened(_ key: String?, inPassing: Bool) -> Bool {
        guard let key else {
            AgentTimes.leave(&visit)
            return false
        }
        var times = agentTimes
        guard times.open(key, inPassing: inPassing, visit: &visit) else { return false }
        agentTimes = times
        agentTimes.save()
        return true
    }

    private func notePauses(in next: [HostSnapshot]) {
        let working = Set(snapshots.lazy.flatMap(\.items).filter { $0.state == .running }.map(\.key))
        for item in next.lazy.flatMap(\.items) {
            if item.state == .running {
                endPause(of: item.key)
            } else if working.contains(item.key) {
                let key = item.key
                pausedKeys.insert(key)
                pauseTasks[key]?.cancel()
                pauseTasks[key] = Task { [weak self, pauseDelay] in
                    try? await Task.sleep(for: pauseDelay)
                    guard !Task.isCancelled, let self else { return }
                    self.endPause(of: key)
                    self.onSnapshotsUpdated?(self.snapshots)
                }
            }
        }
        // Closed, or a shell again. Another agent can get the same pane.
        let agents = Set(next.lazy.flatMap(\.items).filter(\.provider.isAgent).map(\.key))
        for key in pausedKeys.subtracting(agents) { endPause(of: key) }
    }

    func endPause(of key: String) {
        guard pausedKeys.remove(key) != nil else { return }
        pauseTasks.removeValue(forKey: key)?.cancel()
    }

    public func updateSiliGoMatches(_ matches: [String: SiliGoMatchedSession]) {
        siligoMatches = matches
    }

    public func resolvedDisplayName(for item: AgentItem) -> String {
        if item.isAxonBacked {
            return item.displayName.isEmpty ? item.pane.windowName : item.displayName
        }
        if let custom = hiddenStore.customName(for: item.key) {
            return custom
        }
        if let match = siligoMatches[item.key], SiliGoClient.shouldUseSyncedName(match, for: item) {
            return match.shortTitle
        }
        return item.displayName
    }

    public func isPinned(_ item: AgentItem) -> Bool {
        item.isAxonBacked ? item.pinned : hiddenStore.isPinned(item.key)
    }

    private func item(forKey key: String) -> AgentItem? {
        for snap in snapshots {
            if let found = snap.items.first(where: { $0.key == key }) {
                return found
            }
        }
        return nil
    }

    private func setLocalAxonPersisted(key: String, persisted: Bool) {
        var foundInAxon = false
        for sIdx in axonSnapshots.indices {
            for iIdx in axonSnapshots[sIdx].items.indices where axonSnapshots[sIdx].items[iIdx].key == key {
                axonSnapshots[sIdx].items[iIdx].persisted = persisted
                foundInAxon = true
            }
        }
        if foundInAxon {
            rebuildMergedSnapshots()
            return
        }
        var updatedDirect = false
        for sIdx in snapshots.indices {
            for iIdx in snapshots[sIdx].items.indices where snapshots[sIdx].items[iIdx].key == key {
                snapshots[sIdx].items[iIdx].persisted = persisted
                updatedDirect = true
            }
        }
        if updatedDirect {
            onSnapshotsUpdated?(snapshots)
        }
    }

    private func setLocalAxonPinned(key: String, pinned: Bool) {
        var foundInAxon = false
        for sIdx in axonSnapshots.indices {
            for iIdx in axonSnapshots[sIdx].items.indices where axonSnapshots[sIdx].items[iIdx].key == key {
                axonSnapshots[sIdx].items[iIdx].pinned = pinned
                foundInAxon = true
            }
        }
        if foundInAxon {
            rebuildMergedSnapshots()
            return
        }
        var updatedDirect = false
        for sIdx in snapshots.indices {
            for iIdx in snapshots[sIdx].items.indices where snapshots[sIdx].items[iIdx].key == key {
                snapshots[sIdx].items[iIdx].pinned = pinned
                updatedDirect = true
            }
        }
        if updatedDirect {
            lastUpdatedAt = Date()
            onSnapshotsUpdated?(snapshots)
        }
    }

    // MARK: - Projection

    private static let nameLocale = Locale(identifier: "zh_Hans_CN")

    /// Who waits longest comes first, then who finished last. The others are in the order in which the user was last in them,
    /// and those they never opened follow by name.
    private static func sortedByStatus(
        _ entries: [(item: AgentItem, hiddenReason: HiddenRuleKind?)],
        times: AgentTimes,
        state: ((item: AgentItem, hiddenReason: HiddenRuleKind?)) -> AgentState
    ) -> [(item: AgentItem, hiddenReason: HiddenRuleKind?)] {
        entries.map { entry in
            (
                entry: entry,
                state: state(entry),
                since: times.news[entry.item.key]?.date,
                opened: times.opened[entry.item.key] ?? .distantPast
            )
        }
        .sorted { lhs, rhs in
            if lhs.state != rhs.state {
                return StatusGroup.order.firstIndex(of: lhs.state) ?? 0 < StatusGroup.order.firstIndex(of: rhs.state) ?? 0
            }
            if lhs.state == .waiting, lhs.since != rhs.since { return lhs.since ?? .distantFuture < rhs.since ?? .distantFuture }
            if lhs.state == .done, lhs.since != rhs.since { return lhs.since ?? .distantPast > rhs.since ?? .distantPast }
            if lhs.opened != rhs.opened { return lhs.opened > rhs.opened }
            let a = lhs.entry.item
            let b = rhs.entry.item
            // Pinyin for Chinese, and 2 before 10.
            let byName = a.displayName.compare(b.displayName, options: [.caseInsensitive, .numeric], range: nil, locale: nameLocale)
            if byName != .orderedSame { return byName == .orderedAscending }
            if a.pane.hostLabel != b.pane.hostLabel { return a.pane.hostLabel < b.pane.hostLabel }
            if a.pane.session != b.pane.session { return a.pane.session < b.pane.session }
            return a.pane.paneID < b.pane.paneID
        }
        .map(\.entry)
    }

    public var projection: SidebarProjection { lists(.open).projection }

    /// What the other two tabs list, whatever tab is open now.
    var tabItems: TabItems { lists(.open).tabs ?? lists(.tabs).tabs ?? ([], []) }

    typealias TabItems = (todo: [ProjectedItem], working: [ProjectedItem])

    private struct Lists {
        var projection: SidebarProjection
        /// Nil when what is open is not made of the same rows.
        var tabs: TabItems?
    }

    private enum ListsKind { case open, tabs }

    @ObservationIgnored
    private var madeLists: [ListsKind: (id: Int, lists: Lists)] = [:]
    /// How often the lists were made.
    @ObservationIgnored
    private(set) var listsCount = 0
    /// Whoever got lists that were there already does not touch what they are made of. This tells them of a change.
    private var listsRevision = 0

    /// Made once for all who ask, until something that they are made of changes.
    private func lists(_ kind: ListsKind) -> Lists {
        _ = listsRevision
        if let made = madeLists[kind] { return made.lists }
        listsCount += 1
        let id = listsCount
        let lists = withObservationTracking {
            kind == .open ? makeLists(filter: filter, searchQuery: searchQuery) : makeLists(filter: .todo, searchQuery: "")
        } onChange: { [weak self] in
            MainActor.assumeIsolated { self?.forgetLists(kind, id: id) }
        }
        madeLists[kind] = (id, lists)
        return lists
    }

    private func forgetLists(_ kind: ListsKind, id: Int) {
        guard madeLists[kind]?.id == id else { return }
        madeLists[kind] = nil
        listsRevision += 1
    }

    /// The projection as it would be made now, for tests.
    var freshProjection: SidebarProjection { makeLists(filter: filter, searchQuery: searchQuery).projection }
    var freshTabItems: TabItems { makeLists(filter: .todo, searchQuery: "").tabs ?? ([], []) }

    private func makeLists(filter: SidebarFilter, searchQuery: String) -> Lists {
        var allItems: [AgentItem] = []
        for snapshot in snapshots {
            for var item in snapshot.items {
                item.displayName = resolvedDisplayName(for: item)
                allItems.append(item)
            }
        }
        allItems = withWorkers(allItems)

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isSearching = !trimmedQuery.isEmpty
        // It is made of the rows of the tree, so it needs all of them first.
        let hasOwnList = [.todo, .working].contains(filter) && !isSearching
        let listedFilter = hasOwnList ? .all : filter
        let grouping = hasOwnList ? .byHost : groupingMode

        let hostOrder: [String: Int] = Dictionary(
            config.hosts.enumerated().map { ($1.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // The lists are sorted by it, so each host is looked up only once.
        let canonicalHostIDs = Dictionary(
            Set(allItems.map(\.pane.hostID)).map { ($0, self.canonicalHostID(for: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        func canonicalHostID(for id: String) -> String { canonicalHostIDs[id] ?? self.canonicalHostID(for: id) }

        var parentKeys = Self.openers(of: allItems)
        // The graph and the search still have them.
        let finishedWorkerKeys = isSearching ? [] : Set(axonWorkers.filter(\.isFinished).map(\.workerKey)).subtracting(heldWorkerKeys)
        for (key, parent) in parentKeys where finishedWorkerKeys.contains(parent) { parentKeys[key] = parentKeys[parent] }
        let isAttentionFilter = [.waiting, .unread, .attention].contains(filter)
        // These lists show every match, so there is nothing to fold in them.
        let canFold = !isSearching && !showChildAgents && !peekHidden && !isAttentionFilter
        let foldedParents = canFold ? foldedParentKeys : []

        var decorated: [(item: AgentItem, hiddenReason: HiddenRuleKind?)] = []
        decorated.reserveCapacity(allItems.count)
        var hiddenItemCount = 0

        for item in allItems {
            if finishedWorkerKeys.contains(item.key) { continue }
            if filter != .shells && !showBareShells && !item.provider.isAgent {
                continue
            }
            if !backendFilter.matches(item) {
                continue
            }
            if !hostFilter.isEmpty && canonicalHostID(for: item.pane.hostID) != hostFilter {
                continue
            }
            let (isHidden, reason) = hiddenState(of: item)
            if isHidden {
                hiddenItemCount += 1
            }
            if isHidden && !peekHidden {
                continue
            }
            // Agents fold further down, where it is known which rows there are to unfold them from.
            let isFoldedChild = item.isChild(in: parentKeys) && !showChildAgents && !peekHidden
                && (isAttentionFilter || !item.provider.isAgent)
            if isFoldedChild {
                // Always surface spawned children waiting for user confirmation in the Confirm tab.
                let surfaceForConfirmation = [.waiting, .attention].contains(filter) && item.isWaitingForConfirmation
                if !surfaceForConfirmation {
                    continue
                }
            }
            if !listedFilter.matches(item) {
                continue
            }
            if isSearching && !Self.matchesQuery(item, query: trimmedQuery) {
                continue
            }
            decorated.append((item, reason))
        }

        // A parent lists the ones that match, and an agent the user hid is no way to reach the ones it opened.
        let listedItems = decorated.map(\.item)
        let childSummaries = canFold ? Self.buildChildSummaries(from: listedItems, parents: parentKeys) : [:]
        let listedKeys = Set(listedItems.map(\.key))
        let foldedKeys = canFold
            ? Self.foldedKeys(of: listedItems.map(\.key), rows: listedKeys, parents: parentKeys, shown: listedKeys)
            : []
        // The ones their parent opened itself have no row of their own, unless the user pinned them.
        let isBelowParent: (AgentItem) -> Bool = { [self] in
            foldedKeys.contains($0.key) && !isPinned($0)
        }
        let foldedWaiting = decorated.filter { isBelowParent($0.item) && $0.item.isWaitingForConfirmation }
        decorated.removeAll { isBelowParent($0.item) }

        let showChildren = self.showChildAgents
        let isUnreadEntry: ((item: AgentItem, hiddenReason: HiddenRuleKind?)) -> Bool = { entry in
            guard entry.hiddenReason == nil, entry.item.needsAttention else { return false }
            if entry.item.isChild(in: parentKeys) && !showChildren && !entry.item.isWaitingForConfirmation {
                return false
            }
            return true
        }

        // Where the list by status has it. An agent that finished stays unread until the user has seen it,
        // and one that pauses still works.
        let paused = listedFilter == .all ? pausedKeys : []
        let listedState: ((item: AgentItem, hiddenReason: HiddenRuleKind?)) -> AgentState = { entry in
            if entry.item.isWaitingForConfirmation { return .waiting }
            if isUnreadEntry(entry) { return .done }
            return entry.item.state == .running || paused.contains(entry.item.key) ? .running : .idle
        }

        if grouping == .byStatus {
            decorated = Self.sortedByStatus(decorated, times: agentTimes, state: listedState)
        } else {
            decorated.sort { lhs, rhs in
                let a = lhs.item
                let b = rhs.item
                let ha = hostOrder[canonicalHostID(for: a.pane.hostID)] ?? Int.max
                let hb = hostOrder[canonicalHostID(for: b.pane.hostID)] ?? Int.max
                if ha != hb { return ha < hb }
                if a.pane.session != b.pane.session { return a.pane.session < b.pane.session }
                if a.isAxonBacked != b.isAxonBacked { return a.isAxonBacked && !b.isAxonBacked }
                if a.pane.windowIndex != b.pane.windowIndex { return a.pane.windowIndex < b.pane.windowIndex }
                if a.pane.paneIndex != b.pane.paneIndex { return a.pane.paneIndex < b.pane.paneIndex }
                return a.pane.paneID < b.pane.paneID
            }
        }

        var pinnedItems: [ProjectedItem] = []
        var pinnedKeys = Set<String>()
        var unreadRaw: [(item: AgentItem, hiddenReason: HiddenRuleKind?)] = []
        var hasWaitingUnread = !foldedWaiting.isEmpty
        for entry in decorated {
            let isPinned = isPinned(entry.item)
            let isUnread = isUnreadEntry(entry)
            if isPinned {
                pinnedKeys.insert(entry.item.key)
                pinnedItems.append(ProjectedItem(
                    item: entry.item,
                    hiddenReason: entry.hiddenReason,
                    isPinned: true,
                    isUnread: isUnread
                ))
            }
            if isUnread {
                unreadRaw.append(entry)
                if entry.item.state == .waiting {
                    hasWaitingUnread = true
                }
            }
        }
        unreadRaw += foldedWaiting
        unreadRaw.sort { $0.item.state.priority < $1.item.state.priority }
        let unreadItems = unreadRaw.map {
            ProjectedItem(
                item: $0.item,
                hiddenReason: $0.hiddenReason,
                isPinned: pinnedKeys.contains($0.item.key),
                isUnread: true
            )
        }

        let allFiltered = decorated.map { entry in
            ProjectedItem(
                item: entry.item,
                hiddenReason: entry.hiddenReason,
                isPinned: pinnedKeys.contains(entry.item.key),
                isUnread: isUnreadEntry(entry)
            )
        }

        // From here on, a child listed under its parent no longer has a row of its own.
        let children: [String: [AgentItem]] = isSearching ? [:] : Self.nestedChildren(
            of: decorated.map(\.item).filter {
                !foldedKeys.contains($0.key) || pinnedKeys.contains($0.key)
            },
            candidates: listedItems,
            parents: parentKeys
        )
        let nested = children.filter { !foldedParents.contains($0.key) }
        let nestedKeys = Set(nested.values.joined().map(\.key))
        decorated.removeAll { nestedKeys.contains($0.item.key) || foldedKeys.contains($0.item.key) }
        /// The rows that are there when `key` is unfolded, and all that wait below it, however far.
        func below(_ key: String, leavingOut skipped: Set<String>) -> (rows: Int, waiting: Int) {
            (children[key] ?? []).filter { !skipped.contains($0.key) }.reduce((0, 0)) { sum, child in
                let more = below(child.key, leavingOut: skipped)
                return (
                    sum.0 + 1 + (foldedParents.contains(child.key) ? 0 : more.rows),
                    sum.1 + (child.isWaitingForConfirmation ? 1 : 0) + more.waiting
                )
            }
        }
        func withChildren(_ parent: ProjectedItem, leavingOut skipped: Set<String> = []) -> [ProjectedItem] {
            let opened = (nested[parent.item.key] ?? []).filter { !skipped.contains($0.key) }.flatMap { child in
                let reason = hiddenState(of: child).reason
                return withChildren(ProjectedItem(
                    item: child,
                    hiddenReason: reason,
                    isPinned: isPinned(child),
                    isUnread: isUnreadEntry((child, reason)),
                    depth: parent.depth + 1,
                    listedUnder: parent.item.key,
                    record: childHistory.records[child.key]
                ), leavingOut: skipped)
            }
            var parent = parent
            (parent.childCount, parent.waitingBelow) = below(parent.item.key, leavingOut: skipped)
            return [parent] + opened
        }
        // A pinned child already has its own row in that section, with its own children below it.
        pinnedItems = pinnedItems.flatMap { withChildren($0, leavingOut: pinnedKeys) }

        if grouping == .byStatus {
            var groups: [StatusGroup] = []
            var visible: [ProjectedItem] = pinnedItems
            var currentState: AgentState?
            var currentItems: [ProjectedItem] = []

            for entry in decorated {
                let listed = listedState(entry)
                if currentState != listed {
                    if let state = currentState, !currentItems.isEmpty {
                        groups.append(StatusGroup(state: state, items: currentItems))
                    }
                    currentState = listed
                    currentItems = []
                }
                let projected = ProjectedItem(
                    item: entry.item,
                    hiddenReason: entry.hiddenReason,
                    isPinned: pinnedKeys.contains(entry.item.key),
                    isUnread: isUnreadEntry(entry)
                )
                let rows = withChildren(projected)
                currentItems.append(contentsOf: rows)
                visible.append(contentsOf: rows)
            }
            if let state = currentState, !currentItems.isEmpty {
                groups.append(StatusGroup(state: state, items: currentItems))
            }

            return Lists(projection: SidebarProjection(
                allItems: allItems,
                filteredItems: allFiltered,
                visibleItems: visible,
                pinnedItems: pinnedItems,
                unreadItems: unreadItems,
                hostGroups: [],
                statusGroups: groups,
                hasWaitingUnread: hasWaitingUnread,
                hiddenItemCount: hiddenItemCount,
                childSummaries: childSummaries,
                parentKeys: parentKeys,
                finishedWorkerKeys: finishedWorkerKeys
            ))
        }

        // GroupingMode.byHost: keep pinned and unread items in place inside WORKSPACES so the tree never jumps.
        var byHost: [String: [(item: AgentItem, hiddenReason: HiddenRuleKind?)]] = [:]
        for entry in decorated {
            byHost[canonicalHostID(for: entry.item.pane.hostID), default: []].append(entry)
        }

        var snapshotByHost: [String: HostSnapshot] = [:]
        for snap in snapshots {
            snapshotByHost[snap.host.id] = snap
        }

        var hostGroups: [HostGroup] = []
        var visible: [ProjectedItem] = pinnedItems
        var visibleIDs = Set(pinnedItems.map(\.id))

        var orderedHosts = config.hosts
        var knownHostIDs = Set(config.hosts.map(\.id))
        for snap in axonSnapshots {
            let canonical = canonicalHostID(for: snap.host.id)
            if !knownHostIDs.contains(canonical) {
                orderedHosts.append(snap.host)
                knownHostIDs.insert(canonical)
            }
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
            // With the children listed below them, so that every count is about the rows there are.
            let hostEntries = (byHost[host.id] ?? []).map { entry in
                (item: entry.item, rows: withChildren(ProjectedItem(
                    item: entry.item,
                    hiddenReason: entry.hiddenReason,
                    isPinned: pinnedKeys.contains(entry.item.key),
                    isUnread: isUnreadEntry(entry)
                )))
            }
            let hostRows = hostEntries.flatMap(\.rows)
            let hostHasHidden = hostRows.contains { $0.hiddenReason != nil }

            let hostCollapsed = !isSearching
                && !(peekHidden && (hostHidden || hostHasHidden))
                && hiddenStore.isHostCollapsed(host.id)

            // Bucket host entries by (session, backend) preserving sorted order so same-name Axon & tmux sessions stay distinct.
            var sessionBuckets: [(name: String, isAxon: Bool, entries: [(item: AgentItem, rows: [ProjectedItem])])] = []
            for entry in hostEntries {
                let sname = entry.item.pane.session
                let isAxon = entry.item.isAxonBacked
                if let lastIndex = sessionBuckets.indices.last,
                   sessionBuckets[lastIndex].name == sname,
                   sessionBuckets[lastIndex].isAxon == isAxon
                {
                    sessionBuckets[lastIndex].entries.append(entry)
                } else {
                    sessionBuckets.append((name: sname, isAxon: isAxon, entries: [entry]))
                }
            }

            var sessionGroups: [SessionGroup] = []
            sessionGroups.reserveCapacity(sessionBuckets.count)
            for bucket in sessionBuckets {
                let projectedItems = bucket.entries.flatMap(\.rows)
                let sessHasHidden = projectedItems.contains { $0.hiddenReason != nil }
                let sessionID = bucket.isAxon ? "\(host.id):axon:\(bucket.name)" : "\(host.id):\(bucket.name)"
                let hostSession = "\(host.id):\(bucket.name)"
                let sessHidden = hiddenStore.isSessionHidden(hostSession)
                let sessCollapsed = !isSearching
                    && !(peekHidden && (sessHidden || sessHasHidden))
                    && hiddenStore.isSessionCollapsed(sessionID)

                let group = SessionGroup(
                    hostID: host.id,
                    hostLabel: host.effectiveLabel,
                    name: bucket.name,
                    isAxon: bucket.isAxon,
                    isCollapsed: sessCollapsed,
                    isHidden: sessHidden,
                    waitCount: projectedItems.count { $0.item.state == .waiting },
                    runCount: projectedItems.count { $0.item.state == .running },
                    doneCount: projectedItems.count { $0.item.state == .done },
                    items: projectedItems
                )
                sessionGroups.append(group)
                if !hostCollapsed && !sessCollapsed {
                    for projected in projectedItems where visibleIDs.insert(projected.id).inserted {
                        visible.append(projected)
                    }
                }
            }

            hostGroups.append(HostGroup(
                host: host,
                online: online,
                isReady: !host.local || axonNotice == nil,
                seen: seen,
                error: snap?.error ?? "",
                isCollapsed: hostCollapsed,
                isHidden: hostHidden,
                waitCount: hostRows.count { $0.item.state == .waiting },
                runCount: hostRows.count { $0.item.state == .running },
                doneCount: hostRows.count { $0.item.state == .done },
                totalItemCount: hostRows.count,
                sessions: sessionGroups
            ))
        }

        var tabs: TabItems?
        if listedFilter == .all, !isSearching {
            let treeItems = hostGroups.flatMap(\.sessions).flatMap(\.items)
            tabs = (
                Self.todoItems(in: treeItems, parents: parentKeys, known: Set(allItems.map(\.key))),
                Self.workingItems(in: treeItems, paused: pausedKeys)
            )
        }
        if hasOwnList, let tabs {
            pinnedItems = []
            visible = filter == .todo ? tabs.todo : tabs.working
            hostGroups = []
        }

        return Lists(projection: SidebarProjection(
            allItems: allItems,
            filteredItems: allFiltered,
            visibleItems: visible,
            pinnedItems: pinnedItems,
            unreadItems: unreadItems,
            activeItems: hasOwnList ? visible : [],
            todoItems: hasOwnList ? tabs?.todo ?? [] : [],
            workingItems: hasOwnList ? tabs?.working ?? [] : [],
            hostGroups: hostGroups,
            statusGroups: [],
            hasWaitingUnread: hasWaitingUnread,
            hiddenItemCount: hiddenItemCount,
            childSummaries: childSummaries,
            parentKeys: parentKeys,
            finishedWorkerKeys: finishedWorkerKeys
        ), tabs: tabs)
    }

    /// Pulls the latest in-memory Axon projection onto `@MainActor` without any network/SSH I/O
    /// or `isPolling` gating (used immediately after optimistic local mutations).
    public func syncAxonProjectionFromClient() async {
        guard let axonClient else { return }
        let (nextSnapshots, nextWindows) = await axonClient.currentProjection()
        if nextSnapshots != axonSnapshots || nextWindows != axonWindowsByKey {
            applyAxonUpdate(snapshots: nextSnapshots, windows: nextWindows)
        }
    }

    // MARK: - Polling

    public func refreshNow() async {
        asksAxon = true
        isUpdateOwed = true
        await refreshTmux()
    }

    func refreshTmux() async {
        looksEverywhere = true
        await poll()
    }

    /// If the polling goes on at all.
    func refreshSoon() {
        guard pollLoopTask != nil else { return }
        Task { await refreshNow() }
    }

    /// Hosts that need no look at tmux in every round as long as they have none, and the seconds between two looks.
    var restingHosts: [String: TimeInterval] {
        let rest: TimeInterval = isInUse() ? 15 : 60
        var result: [String: TimeInterval] = [:]
        for host in config.hosts {
            let seen = axonSnapshots.filter { canonicalHostID(for: $0.host.id) == host.id }
            // For any other host these looks are what tells that it is offline.
            guard host.local || seen.contains(where: \.online) else { continue }
            // Somebody has just started tmux there.
            if seen.contains(where: { $0.items.contains { $0.pane.fgCommand.hasPrefix("tmux") } }) { continue }
            result[host.id] = rest
        }
        return result
    }

    private func poll() async {
        pollRequestedSeq &+= 1
        let targetSeq = pollRequestedSeq
        if let existing = activePollTask {
            await existing.value
            if pollCompletedSeq >= targetSeq {
                return
            }
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runPollCycle()
        }
        activePollTask = task
        await task.value
    }

    private func runPollCycle() async {
        isPolling = true
        defer {
            isPolling = false
            activePollTask = nil
        }

        while pollCompletedSeq < pollRequestedSeq {
            let cycleTarget = pollRequestedSeq
            let client = axonClient
            let hosts = config.hosts
            let currentActiveKey = activeKey
            let isAsked = asksAxon
            asksAxon = false
            async let axonRefresh: Void = { await client?.refreshTopology(isAsked: isAsked) }()
            let resting = looksEverywhere ? [:] : restingHosts
            looksEverywhere = false
            async let tmuxResult = discoveryEngine.pollAll(hosts: hosts, activeKey: currentActiveKey, resting: resting)
            let result = await tmuxResult
            takeTmux(result)
            rebuildMergedSnapshots()
            _ = await axonRefresh
            checkHistory()
            onPolled?()
            pollCompletedSeq = cycleTarget
        }
    }

    public func startPollingLoop() {
        stopPollingLoop()
        if let axonClient {
            Task {
                await axonClient.startEventStream()
            }
        }
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSoon()
                self?.watchForAxon()
            }
        }
        axonScreenWatch = ScreenWatch.shared.observe { [weak self] in self?.watchForAxon() }
        pollLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.poll()
                let intervalMs = max(NekoxConfig.minPollIntervalMs, self.config.pollIntervalMs)
                do {
                    try await Task.sleep(for: .milliseconds(intervalMs))
                } catch {
                    break
                }
            }
        }
        watchForAxon()
    }

    public func stopPollingLoop() {
        pollLoopTask?.cancel()
        pollLoopTask = nil
        axonWatch?.cancel()
        axonWatch = nil
        if let axonScreenWatch { ScreenWatch.shared.stop(axonScreenWatch) }
        axonScreenWatch = nil
        if let activation { NotificationCenter.default.removeObserver(activation) }
        activation = nil
        for key in pausedKeys { endPause(of: key) }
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
        if isAxonItem {
            for sIdx in axonSnapshots.indices {
                for iIdx in axonSnapshots[sIdx].items.indices where axonSnapshots[sIdx].items[iIdx].key == key {
                    if axonSnapshots[sIdx].items[iIdx].state == .waiting {
                        dismissedWaitingSignatures[key] = Self.waitingSignature(for: axonSnapshots[sIdx].items[iIdx])
                    }
                    axonSnapshots[sIdx].items[iIdx].unreadDone = false
                    if axonSnapshots[sIdx].items[iIdx].state == .done || axonSnapshots[sIdx].items[iIdx].state == .waiting {
                        axonSnapshots[sIdx].items[iIdx].state = .idle
                    }
                }
            }
            rebuildMergedSnapshots()
            if let axonClient {
                // Pass nil so the server defaults to its authoritative done_rev instead of clamping to stale 0.
                try? await axonClient.markPaneRead(paneKey: key, readThrough: nil)
                for sIdx in axonSnapshots.indices {
                    for iIdx in axonSnapshots[sIdx].items.indices where axonSnapshots[sIdx].items[iIdx].key == key {
                        axonSnapshots[sIdx].items[iIdx].unreadDone = false
                        if axonSnapshots[sIdx].items[iIdx].state == .done || axonSnapshots[sIdx].items[iIdx].state == .waiting {
                            axonSnapshots[sIdx].items[iIdx].state = .idle
                        }
                    }
                }
                rebuildMergedSnapshots()
            }
            return
        }
        await discoveryEngine.markRead(key: key)
        for sIdx in tmuxSnapshots.indices {
            for iIdx in tmuxSnapshots[sIdx].items.indices where tmuxSnapshots[sIdx].items[iIdx].key == key {
                tmuxSnapshots[sIdx].items[iIdx].unreadDone = false
                if tmuxSnapshots[sIdx].items[iIdx].state == .done || tmuxSnapshots[sIdx].items[iIdx].state == .waiting {
                    tmuxSnapshots[sIdx].items[iIdx].state = .idle
                }
            }
        }
        for sIdx in snapshots.indices {
            for iIdx in snapshots[sIdx].items.indices where snapshots[sIdx].items[iIdx].key == key {
                snapshots[sIdx].items[iIdx].unreadDone = false
                if snapshots[sIdx].items[iIdx].state == .done || snapshots[sIdx].items[iIdx].state == .waiting {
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
    public func togglePersisted(
        key: String,
        onSuccess: (@MainActor (Bool) -> Void)? = nil,
        onError: (@MainActor (String) -> Void)? = nil
    ) -> Bool? {
        guard let existing = item(forKey: key), existing.canPersist else {
            return nil
        }
        let nextPersisted = !existing.persisted
        setLocalAxonPersisted(key: key, persisted: nextPersisted)
        if let patchHandler = axonPersistPatchHandler {
            Task { @MainActor [weak self] in
                do {
                    try await patchHandler(key, nextPersisted)
                    onSuccess?(nextPersisted)
                } catch {
                    self?.setLocalAxonPersisted(key: key, persisted: !nextPersisted)
                    onError?(AxonControlClient.extractServerErrorMessage(from: error))
                }
            }
        } else if let axonClient {
            Task { @MainActor [weak self, axonClient] in
                do {
                    try await axonClient.patchPane(paneKey: key, persisted: nextPersisted)
                    onSuccess?(nextPersisted)
                } catch {
                    self?.setLocalAxonPersisted(key: key, persisted: !nextPersisted)
                    onError?(AxonControlClient.extractServerErrorMessage(from: error))
                }
            }
        } else {
            onSuccess?(nextPersisted)
        }
        return nextPersisted
    }

    @discardableResult
    public func togglePinned(key: String, persist: Bool = true) throws -> Bool {
        if let existing = item(forKey: key), existing.isAxonBacked {
            let nextPinned = !existing.pinned
            setLocalAxonPinned(key: key, pinned: nextPinned)
            if let patchHandler = axonPinPatchHandler {
                Task { @MainActor [weak self] in
                    do {
                        try await patchHandler(key, nextPinned)
                    } catch {
                        self?.setLocalAxonPinned(key: key, pinned: !nextPinned)
                    }
                }
            } else if let axonClient {
                Task { @MainActor [weak self, axonClient] in
                    do {
                        try await axonClient.patchPane(paneKey: key, pinned: nextPinned)
                    } catch {
                        self?.setLocalAxonPinned(key: key, pinned: !nextPinned)
                    }
                }
            }
            return nextPinned
        }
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

    /// Removes the pane, session and host rules that hide `key`. Provider rules stay: they cover far more than one item.
    @discardableResult
    public func unhideCreatedItem(key: String, persist: Bool = true) -> [HiddenRule] {
        guard let item = snapshots.lazy.flatMap(\.items).first(where: { $0.key == key }) else { return [] }
        var removed: [HiddenRule] = []
        // The sidebar writes rules with the configured host ID, which can differ from the one Axon reports.
        let hostID = canonicalHostID(for: item.pane.hostID)
        for rule in [
            HiddenRule(kind: .session, value: "\(hostID):\(item.pane.session)"),
            HiddenRule(kind: .host, value: hostID),
        ] where hiddenStore.removeRule(rule.kind, value: rule.value) {
            removed.append(rule)
        }
        while let rule = hiddenStore.matchingRule(for: item), rule.kind != .provider,
              hiddenStore.removeRule(rule.kind, value: rule.value)
        {
            removed.append(rule)
        }
        if !removed.isEmpty && persist {
            try? hiddenStore.save()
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
