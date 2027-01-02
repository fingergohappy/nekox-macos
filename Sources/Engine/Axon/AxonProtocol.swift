import Foundation

// MARK: - Shared Enums & Routing Keys

public enum AxonPaneBackend: String, Codable, Sendable, Equatable, Hashable {
    case native
    case local
}

public enum AxonSplitAxis: String, Codable, Sendable, Equatable, Hashable {
    case horizontal
    case vertical

    public var toLocalAxis: SplitAxis {
        switch self {
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }

    public static func from(_ axis: SplitAxis) -> AxonSplitAxis {
        switch axis {
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }
}

public struct AxonPaneRect: Codable, Sendable, Equatable, Hashable {
    public var paneId: String
    public var x: UInt16
    public var y: UInt16
    public var width: UInt16
    public var height: UInt16

    public init(paneId: String, x: UInt16, y: UInt16, width: UInt16, height: UInt16) {
        self.paneId = paneId
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

// MARK: - SplitTree (`kind` discriminator matching crates/axon-proto/src/layout.rs)

public indirect enum AxonSplitNode: Sendable, Equatable {
    case leaf(paneId: String)
    case split(axis: AxonSplitAxis, ratio: Double, first: AxonSplitNode, second: AxonSplitNode)

    public static func clampRatio(_ value: Double) -> Double {
        if value.isNaN { return 0.5 }
        return min(max(value, 0.15), 0.85)
    }

    public func toSplitNode() -> SplitNode<String> {
        switch self {
        case let .leaf(paneId):
            return .leaf(paneId)
        case let .split(axis, ratio, first, second):
            return .split(
                axis: axis.toLocalAxis,
                ratio: Self.clampRatio(ratio),
                first: first.toSplitNode(),
                second: second.toSplitNode()
            )
        }
    }

    public var paneIDs: [String] {
        switch self {
        case let .leaf(paneId):
            return [paneId]
        case let .split(_, _, first, second):
            return first.paneIDs + second.paneIDs
        }
    }

    /// Returns nil when nothing is left.
    func removing(_ paneIDs: Set<String>) -> AxonSplitNode? {
        switch self {
        case let .leaf(paneId):
            return paneIDs.contains(paneId) ? nil : self
        case let .split(axis, ratio, first, second):
            guard let first = first.removing(paneIDs) else { return second.removing(paneIDs) }
            guard let second = second.removing(paneIDs) else { return first }
            return .split(axis: axis, ratio: ratio, first: first, second: second)
        }
    }

    public func splitting(
        paneID targetPaneID: String,
        newPaneID: String,
        axis: AxonSplitAxis
    ) -> (node: AxonSplitNode, didSplit: Bool) {
        switch self {
        case let .leaf(paneId):
            if paneId == targetPaneID {
                return (
                    .split(
                        axis: axis,
                        ratio: 0.5,
                        first: .leaf(paneId: paneId),
                        second: .leaf(paneId: newPaneID)
                    ),
                    true
                )
            }
            return (self, false)
        case let .split(existingAxis, ratio, first, second):
            let firstResult = first.splitting(paneID: targetPaneID, newPaneID: newPaneID, axis: axis)
            if firstResult.didSplit {
                return (.split(axis: existingAxis, ratio: ratio, first: firstResult.node, second: second), true)
            }
            let secondResult = second.splitting(paneID: targetPaneID, newPaneID: newPaneID, axis: axis)
            if secondResult.didSplit {
                return (.split(axis: existingAxis, ratio: ratio, first: first, second: secondResult.node), true)
            }
            return (self, false)
        }
    }
}

extension AxonSplitNode: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind
        case paneId
        case axis
        case ratio
        case first
        case second
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "leaf":
            let paneId = try container.decode(String.self, forKey: .paneId)
            self = .leaf(paneId: paneId)
        case "split":
            let axis = try container.decode(AxonSplitAxis.self, forKey: .axis)
            let ratio = try container.decode(Double.self, forKey: .ratio)
            let first = try container.decode(AxonSplitNode.self, forKey: .first)
            let second = try container.decode(AxonSplitNode.self, forKey: .second)
            self = .split(
                axis: axis,
                ratio: Self.clampRatio(ratio),
                first: first,
                second: second
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "unknown SplitNode kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .leaf(paneId):
            try container.encode("leaf", forKey: .kind)
            try container.encode(paneId, forKey: .paneId)
        case let .split(axis, ratio, first, second):
            try container.encode("split", forKey: .kind)
            try container.encode(axis, forKey: .axis)
            try container.encode(Self.clampRatio(ratio), forKey: .ratio)
            try container.encode(first, forKey: .first)
            try container.encode(second, forKey: .second)
        }
    }
}

public struct AxonSplitTree: Codable, Sendable, Equatable {
    public var root: AxonSplitNode
    public var focusedPaneId: String

    public init(root: AxonSplitNode, focusedPaneId: String) {
        self.root = root
        self.focusedPaneId = focusedPaneId
    }

    public func toSplitTree() -> SplitTree<String> {
        SplitTree(root: root.toSplitNode(), focusedPaneID: focusedPaneId)
    }

    public var paneIDs: [String] {
        root.paneIDs
    }
}

// MARK: - Health, Cursors, Topology & Events

public struct AxonHealthResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var version: String
    public var protocolVersion: Int64
    public var latestSeq: Int64

    public init(ok: Bool, version: String, protocolVersion: Int64, latestSeq: Int64) {
        self.ok = ok
        self.version = version
        self.protocolVersion = protocolVersion
        self.latestSeq = latestSeq
    }
}

public struct AxonCursorEntry: Codable, Sendable, Equatable {
    public var logEpoch: UInt64
    public var seq: Int64

    public init(logEpoch: UInt64, seq: Int64) {
        self.logEpoch = logEpoch
        self.seq = seq
    }
}

public struct AxonHostSummary: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var os: String
    public var online: Bool
    public var snapshotComplete: Bool
    public var snapshotRev: UInt64
    public var logEpoch: UInt64
    public var latestSeq: Int64
    public var rttMs: UInt64
    public var error: String
    public var bootId: String
    public var updatedAt: String

    public init(
        id: String,
        label: String = "",
        os: String = "",
        online: Bool = false,
        snapshotComplete: Bool = false,
        snapshotRev: UInt64 = 0,
        logEpoch: UInt64 = 0,
        latestSeq: Int64 = 0,
        rttMs: UInt64 = 0,
        error: String = "",
        bootId: String = "",
        updatedAt: String = ""
    ) {
        self.id = id
        self.label = label
        self.os = os
        self.online = online
        self.snapshotComplete = snapshotComplete
        self.snapshotRev = snapshotRev
        self.logEpoch = logEpoch
        self.latestSeq = latestSeq
        self.rttMs = rttMs
        self.error = error
        self.bootId = bootId
        self.updatedAt = updatedAt
    }

    public var isTrustworthyOnline: Bool {
        online && snapshotComplete
    }
}

public struct AxonSessionSummary: Codable, Sendable, Equatable {
    public var hostId: String
    public var sessionId: String
    public var name: String
    public var windowCount: UInt32

    public init(hostId: String, sessionId: String, name: String, windowCount: UInt32 = 0) {
        self.hostId = hostId
        self.sessionId = sessionId
        self.name = name
        self.windowCount = windowCount
    }
}

public struct AxonWindowSummary: Codable, Sendable, Equatable {
    public var hostId: String
    public var sessionId: String
    public var windowId: String
    public var windowIndex: UInt32
    public var windowName: String
    public var splitTree: AxonSplitTree
    public var paneRects: [AxonPaneRect]
    public var activePaneId: String
    public var windowWidth: UInt16
    public var windowHeight: UInt16

    public init(
        hostId: String,
        sessionId: String,
        windowId: String,
        windowIndex: UInt32,
        windowName: String,
        splitTree: AxonSplitTree,
        paneRects: [AxonPaneRect] = [],
        activePaneId: String,
        windowWidth: UInt16 = 0,
        windowHeight: UInt16 = 0
    ) {
        self.hostId = hostId
        self.sessionId = sessionId
        self.windowId = windowId
        self.windowIndex = windowIndex
        self.windowName = windowName
        self.splitTree = splitTree
        self.paneRects = paneRects
        self.activePaneId = activePaneId
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
    }
}

/// The process of an agent was ended to free its memory, or is just being started again. Its pane and its conversation stay.
public struct AxonPaneSleep: Codable, Sendable, Equatable, Hashable {
    public enum State: String, Codable, Sendable {
        case ending, asleep, waking, failed
    }

    public var state: State
    /// Why it did not wake up.
    public var error: String?
    /// If that is because of this, the user can want it all the same.
    public var change: AxonEnvChange?
    /// The one that it goes on with.
    public var conversation: String?
    /// The size of the screen that a peek gives.
    public var cols: Int
    public var rows: Int

    public init(state: State, error: String? = nil, change: AxonEnvChange? = nil, conversation: String? = nil, cols: Int = 80, rows: Int = 24) {
        self.state = state
        self.error = error
        self.change = change
        self.conversation = conversation
        self.cols = cols
        self.rows = rows
    }
}

/// In what the environment of an agent would differ from the one that it had.
public struct AxonEnvChange: Codable, Sendable, Equatable, Hashable {
    /// The variables. None if it could not be read.
    public var names: [String]
    /// Stands for just this change.
    public var code: String
}

/// How it is once somebody has asked for it. `sleep` is nil if it was awake already.
public struct AxonWakeAnswer: Decodable, Sendable {
    public var sleep: AxonPaneSleep.State?
    public var change: AxonEnvChange?
}

/// `sleep` is nil: its agent is awake.
struct AxonPaneSleepEvent: Decodable {
    let paneKey: String
    let sleep: AxonPaneSleep?
}

public struct AxonPaneSummary: Codable, Sendable, Equatable {
    public var key: String
    public var backend: AxonPaneBackend
    public var paneId: String
    public var instanceId: String?
    public var session: String
    public var windowId: String
    public var windowIndex: UInt32
    public var windowName: String
    public var paneIndex: UInt32
    public var windowPaneCount: UInt32
    public var panePid: UInt32
    public var paneTty: String
    public var fgCommand: String
    /// What the user typed to start the agent, e.g. a shell alias. Empty when unknown.
    public var launchCommand: String
    /// When the agent was started, or the shell while there is none. Nil from an older Axon.
    public var startedAt: String?
    public var cwd: String
    public var title: String
    public var provider: AgentProvider
    public var state: AgentState
    public var unreadDone: Bool
    public var doneRev: UInt64
    public var readThrough: UInt64
    public var hookMsg: String
    public var displayName: String
    public var dirName: String
    public var summary: String
    public var ctxPct: Int32
    public var modelId: String
    public var modelLabel: String
    public var quotaText: String
    public var quotaPct: Int32
    public var pinned: Bool
    public var persisted: Bool
    public var attached: Bool
    public var parentPaneKey: String?
    public var sleep: AxonPaneSleep?

    enum CodingKeys: String, CodingKey {
        case key, backend, paneId, instanceId, session, windowId, windowIndex, windowName
        case paneIndex, windowPaneCount, panePid, paneTty, fgCommand, launchCommand, startedAt, cwd, title
        case provider, state, unreadDone, doneRev, readThrough, hookMsg
        case displayName, dirName, summary, ctxPct, modelId, modelLabel, quotaText, quotaPct
        case pinned, persisted, attached, parentPaneKey, sleep
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try c.decode(String.self, forKey: .key)
        self.backend = try c.decodeIfPresent(AxonPaneBackend.self, forKey: .backend) ?? .native
        self.paneId = try c.decode(String.self, forKey: .paneId)
        self.instanceId = try c.decodeIfPresent(String.self, forKey: .instanceId)
        self.session = try c.decode(String.self, forKey: .session)
        self.windowId = try c.decode(String.self, forKey: .windowId)
        self.windowIndex = try c.decodeIfPresent(UInt32.self, forKey: .windowIndex) ?? 0
        self.windowName = try c.decodeIfPresent(String.self, forKey: .windowName) ?? ""
        self.paneIndex = try c.decodeIfPresent(UInt32.self, forKey: .paneIndex) ?? 0
        self.windowPaneCount = try c.decodeIfPresent(UInt32.self, forKey: .windowPaneCount) ?? 1
        self.panePid = try c.decodeIfPresent(UInt32.self, forKey: .panePid) ?? 0
        self.paneTty = try c.decodeIfPresent(String.self, forKey: .paneTty) ?? ""
        self.fgCommand = try c.decodeIfPresent(String.self, forKey: .fgCommand) ?? ""
        self.launchCommand = try c.decodeIfPresent(String.self, forKey: .launchCommand) ?? ""
        self.startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        self.cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.provider = try c.decodeIfPresent(AgentProvider.self, forKey: .provider) ?? .shell
        self.state = try c.decodeIfPresent(AgentState.self, forKey: .state) ?? .idle
        self.unreadDone = try c.decodeIfPresent(Bool.self, forKey: .unreadDone) ?? false
        self.doneRev = try c.decodeIfPresent(UInt64.self, forKey: .doneRev) ?? 0
        self.readThrough = try c.decodeIfPresent(UInt64.self, forKey: .readThrough) ?? 0
        self.hookMsg = try c.decodeIfPresent(String.self, forKey: .hookMsg) ?? ""
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.dirName = try c.decodeIfPresent(String.self, forKey: .dirName) ?? ""
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.ctxPct = try c.decodeIfPresent(Int32.self, forKey: .ctxPct) ?? -1
        self.modelId = try c.decodeIfPresent(String.self, forKey: .modelId) ?? ""
        self.modelLabel = try c.decodeIfPresent(String.self, forKey: .modelLabel) ?? ""
        self.quotaText = try c.decodeIfPresent(String.self, forKey: .quotaText) ?? ""
        self.quotaPct = try c.decodeIfPresent(Int32.self, forKey: .quotaPct) ?? -1
        self.pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        self.persisted = try c.decodeIfPresent(Bool.self, forKey: .persisted) ?? false
        self.attached = try c.decodeIfPresent(Bool.self, forKey: .attached) ?? false
        self.parentPaneKey = try c.decodeIfPresent(String.self, forKey: .parentPaneKey)
        self.sleep = try c.decodeIfPresent(AxonPaneSleep.self, forKey: .sleep)
    }

    public init(
        key: String,
        backend: AxonPaneBackend = .native,
        paneId: String,
        instanceId: String? = nil,
        session: String,
        windowId: String,
        windowIndex: UInt32 = 0,
        windowName: String = "",
        paneIndex: UInt32 = 0,
        windowPaneCount: UInt32 = 1,
        panePid: UInt32 = 0,
        paneTty: String = "",
        fgCommand: String = "",
        launchCommand: String = "",
        startedAt: String? = nil,
        cwd: String = "",
        title: String = "",
        provider: AgentProvider = .shell,
        state: AgentState = .idle,
        unreadDone: Bool = false,
        doneRev: UInt64 = 0,
        readThrough: UInt64 = 0,
        hookMsg: String = "",
        displayName: String = "",
        dirName: String = "",
        summary: String = "",
        ctxPct: Int32 = -1,
        modelId: String = "",
        modelLabel: String = "",
        quotaText: String = "",
        quotaPct: Int32 = -1,
        pinned: Bool = false,
        persisted: Bool = false,
        attached: Bool = false,
        parentPaneKey: String? = nil
    ) {
        self.key = key
        self.backend = backend
        self.paneId = paneId
        self.instanceId = instanceId
        self.session = session
        self.windowId = windowId
        self.windowIndex = windowIndex
        self.windowName = windowName
        self.paneIndex = paneIndex
        self.windowPaneCount = windowPaneCount
        self.panePid = panePid
        self.paneTty = paneTty
        self.fgCommand = fgCommand
        self.launchCommand = launchCommand
        self.startedAt = startedAt
        self.cwd = cwd
        self.title = title
        self.provider = provider
        self.state = state
        self.unreadDone = unreadDone
        self.doneRev = doneRev
        self.readThrough = readThrough
        self.hookMsg = hookMsg
        self.displayName = displayName
        self.dirName = dirName
        self.summary = summary
        self.ctxPct = ctxPct
        self.modelId = modelId
        self.modelLabel = modelLabel
        self.quotaText = quotaText
        self.quotaPct = quotaPct
        self.pinned = pinned
        self.persisted = persisted
        self.attached = attached
        self.parentPaneKey = parentPaneKey
    }

    public var hostID: String {
        guard let idx = key.firstIndex(of: ":") else { return key }
        return String(key[..<idx])
    }

    public func toAgentItem(hostLabel: String, sessionID: String = "") -> AgentItem {
        let resolvedHostID = hostID
        let backendKind: PaneBackendKind = backend == .local ? .local : .native
        // New windows are named "shell" by default. Show the command that started the agent instead,
        // or the agent itself when axon does not know the command.
        let isDefaultShellName = windowName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "shell"
        let label = provider.isAgent && isDefaultShellName
            ? (launchCommand.isEmpty ? provider.rawValue : launchCommand)
            : windowName
        let resolvedDisplayName = !displayName.isEmpty
            ? displayName
            : (!label.isEmpty ? label : (!dirName.isEmpty ? dirName : paneId))
        let resolvedDirName = !dirName.isEmpty ? dirName : DiscoveryEngine.dirBasename(cwd)
        let paneInfo = PaneInfo(
            hostID: resolvedHostID,
            hostLabel: hostLabel.isEmpty ? resolvedHostID : hostLabel,
            local: backend == .local,
            ssh: "",
            transport: NekoxConfig.defaultTransport,
            tmuxBin: "",
            controlMode: false,
            paneID: paneId,
            session: session,
            windowIndex: Int(windowIndex),
            windowName: windowName,
            paneIndex: Int(paneIndex),
            windowPaneCount: max(1, Int(windowPaneCount)),
            panePID: Int(panePid),
            paneTTY: paneTty,
            fgCommand: fgCommand,
            cwd: cwd,
            title: title,
            hookState: state.rawValue,
            hookStateTS: 0,
            hookMsg: hookMsg,
            backendKind: backendKind,
            windowID: windowId,
            sessionID: sessionID,
            doneRev: doneRev,
            startedAt: startedAt.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        )
        var item = AgentItem(
            key: key,
            pane: paneInfo,
            provider: provider,
            state: state,
            unreadDone: unreadDone,
            displayName: resolvedDisplayName,
            dirName: resolvedDirName,
            summary: summary,
            ctxPct: Int(ctxPct),
            screenHash: "",
            pinned: pinned,
            persisted: persisted,
            parentPaneKey: parentPaneKey
        )
        item.model = modelId
        item.sleep = sleep
        return item
    }
}

extension AxonPaneSummary {
    /// What an agent changes with every step that it takes.
    mutating func takeText(of other: AxonPaneSummary) {
        (hookMsg, summary, title) = (other.hookMsg, other.summary, other.title)
        (ctxPct, quotaText, quotaPct) = (other.ctxPct, other.quotaText, other.quotaPct)
    }
}

public struct AxonTopologyResponse: Codable, Sendable, Equatable {
    public var latestSeq: Int64
    public var cursors: [String: AxonCursorEntry]
    public var hosts: [AxonHostSummary]
    public var sessions: [AxonSessionSummary]
    public var windows: [AxonWindowSummary]
    public var panes: [AxonPaneSummary]

    public init(
        latestSeq: Int64 = 0,
        cursors: [String: AxonCursorEntry] = [:],
        hosts: [AxonHostSummary] = [],
        sessions: [AxonSessionSummary] = [],
        windows: [AxonWindowSummary] = [],
        panes: [AxonPaneSummary] = []
    ) {
        self.latestSeq = latestSeq
        self.cursors = cursors
        self.hosts = hosts
        self.sessions = sessions
        self.windows = windows
        self.panes = panes
    }
}

public struct AxonJSONValue: Codable, Sendable, Equatable {
    public let data: Data

    public init(rawData: Data) {
        self.data = rawData
    }

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = try Self.decodeAny(single: single)
        self.data = (try? JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
    }

    public func encode(to encoder: any Encoder) throws {
        var single = encoder.singleValueContainer()
        if let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            try Self.encodeAny(obj, into: &single)
        } else {
            try single.encodeNil()
        }
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        let intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }

    private static func decodeAny(single: SingleValueDecodingContainer) throws -> Any {
        if single.decodeNil() { return NSNull() }
        if let b = try? single.decode(Bool.self) { return b }
        if let i = try? single.decode(Int64.self) { return i }
        if let d = try? single.decode(Double.self) { return d }
        if let s = try? single.decode(String.self) { return s }
        if let arr = try? single.decode([AxonJSONValue].self) {
            return arr.map { (try? JSONSerialization.jsonObject(with: $0.data, options: [.fragmentsAllowed])) ?? NSNull() }
        }
        if let dict = try? single.decode([String: AxonJSONValue].self) {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                out[k] = (try? JSONSerialization.jsonObject(with: v.data, options: [.fragmentsAllowed])) ?? NSNull()
            }
            return out
        }
        return NSNull()
    }

    private static func encodeAny(_ value: Any, into single: inout SingleValueEncodingContainer) throws {
        if value is NSNull {
            try single.encodeNil()
        } else if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                try single.encode(n.boolValue)
            } else if n.doubleValue.rounded() == n.doubleValue && abs(n.doubleValue) < Double(Int64.max) {
                try single.encode(n.int64Value)
            } else {
                try single.encode(n.doubleValue)
            }
        } else if let s = value as? String {
            try single.encode(s)
        } else if let arr = value as? [Any] {
            let wrapped = arr.compactMap { elem -> AxonJSONValue? in
                guard let d = try? JSONSerialization.data(withJSONObject: elem, options: [.fragmentsAllowed]) else { return nil }
                return AxonJSONValue(rawData: d)
            }
            try single.encode(wrapped)
        } else if let dict = value as? [String: Any] {
            var wrapped: [String: AxonJSONValue] = [:]
            for (k, v) in dict {
                if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]) {
                    wrapped[k] = AxonJSONValue(rawData: d)
                }
            }
            try single.encode(wrapped)
        } else {
            try single.encodeNil()
        }
    }
}

/// The part of a timeline item that says which pictures and documents an agent sent.
struct AxonTimelineItem: Decodable {
    struct Attachment: Decodable {
        struct Source: Decodable { let hostId, path: String }
        let id, kind, name, url, createdAt: String
        let source: Source?

        var date: Date { (try? Date(createdAt, strategy: .iso8601)) ?? .distantPast }
    }
    let id: String?
    let origin: String?
    let attachments: [Attachment]?

    /// Pictures the user sent to the agent are in the timeline too.
    var sentImages: [PaneImage] {
        guard origin == "axon_send" else { return [] }
        return (attachments ?? []).filter { $0.kind == "image" }.map {
            PaneImage(id: $0.id, name: $0.name, url: $0.url, date: $0.date)
        }
    }

    var sentDocuments: [SentDocument] {
        guard origin == "axon_send" else { return [] }
        return (attachments ?? []).filter { $0.kind != "image" && DocumentPath.isMarkdown($0.name) }.map {
            SentDocument(
                id: $0.id, name: $0.name, url: $0.url, date: $0.date,
                source: $0.source.map { .file(hostID: $0.hostId, path: $0.path) }
            )
        }
    }

    static func ofEvent(_ data: Data) -> AxonTimelineItem? {
        struct Event: Decodable {
            struct Payload: Decodable { let item: AxonTimelineItem }
            let payload: Payload
        }
        return (try? JSONDecoder().decode(Event.self, from: data))?.payload.item
    }
}

/// What there is to read in a timeline item.
public struct AxonChatItem: Decodable, Sendable, Equatable {
    public struct Passage: Sendable, Equatable {
        /// What it belongs to, such as the tool with this output.
        public var title: String
        public var text: String

        public init(title: String = "", text: String) {
            self.title = title
            self.text = text
        }
    }

    public var id: String
    public var type: String
    /// What the user or the agent said. Empty for all the rest.
    public var message: String
    /// All the text, in the order in which Axon searches it: a hit is in the first one that matches.
    public var passages: [Passage]
    /// Names what the agent did.
    public var labels: [String]

    public var isMessage: Bool { !message.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case id, type, text, markdown, summary, stepText, toolName, items, approval, question, questions, attachments
    }

    public init(from decoder: any Decoder) throws {
        struct Step: Decodable { let label, detail: String? }
        struct Approval: Decodable { let summary, command: String? }
        struct Question: Decodable { let question: String? }
        struct Pending: Decodable { let questions: [Question]? }
        struct Attachment: Decodable { let name: String? }

        let c = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) throws -> String { try c.decodeIfPresent(String.self, forKey: key) ?? "" }
        id = try string(.id)
        type = try string(.type)
        let (text, markdown) = (try string(.text), try string(.markdown))
        let plain = [text, markdown, try string(.summary), try string(.stepText), try string(.toolName)]
        let steps = try c.decodeIfPresent([Step].self, forKey: .items) ?? []
        let approval = try c.decodeIfPresent(Approval.self, forKey: .approval)
        let questions = (try c.decodeIfPresent(Pending.self, forKey: .question)?.questions ?? [])
            + (try c.decodeIfPresent([Question].self, forKey: .questions) ?? [])
        let attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []

        var passages = plain.map { Passage(text: $0) }
        for step in steps {
            passages.append(Passage(text: step.label ?? ""))
            passages.append(Passage(title: step.label ?? "", text: step.detail ?? ""))
        }
        passages.append(Passage(text: approval?.summary ?? ""))
        passages.append(Passage(title: approval?.summary ?? "", text: approval?.command ?? ""))
        passages += questions.map { Passage(text: $0.question ?? "") }
        self.passages = passages.filter { !$0.text.isEmpty }

        switch type {
        case "user", "assistant":
            let said = type == "user" ? text : (markdown.isEmpty ? text : markdown)
            message = said.isEmpty ? attachments.compactMap(\.name).joined(separator: ", ") : said
        default:
            message = ""
        }
        let names = steps.isEmpty ? self.passages.prefix(1).map(\.text) : steps.compactMap(\.label)
        labels = names.filter { !$0.isEmpty }
    }
}

public struct AxonEventEnvelope: Codable, Sendable, Equatable {
    public var seq: Int64
    public var ts: String
    public var type: String
    public var sessionId: String?
    public var payload: AxonJSONValue

    public init(seq: Int64, ts: String, type: String, sessionId: String? = nil, payload: AxonJSONValue) {
        self.seq = seq
        self.ts = ts
        self.type = type
        self.sessionId = sessionId
        self.payload = payload
    }
}

/// All that has to be known of an event to tell whether it matters. Agents send many that do not.
struct AxonEventHead: Decodable {
    let seq: Int64
    let type: String
    let sessionId: String?
}

extension AxonEventEnvelope {
    /// Keeps the payload as it is until it is known what is in it. `init(from:)` takes it apart value by value.
    init?(event data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let seq = event["seq"] as? NSNumber, let type = event["type"] as? String,
              let payload = try? JSONSerialization.data(withJSONObject: event["payload"] ?? [:], options: [.fragmentsAllowed])
        else { return nil }
        self.init(
            seq: seq.int64Value, ts: event["ts"] as? String ?? "", type: type,
            sessionId: event["sessionId"] as? String, payload: AxonJSONValue(rawData: payload)
        )
    }
}

public struct AxonEventsResponse: Codable, Sendable, Equatable {
    public var events: [AxonEventEnvelope]
    public var latestSeq: Int64
    public var minRetainedSeq: Int64
    public var hasMore: Bool
    public var resyncRequired: Bool
}

// MARK: - WebSocket Event Payloads

public struct AxonHostStatusEvent: Codable, Sendable, Equatable {
    public var hostId: String
    public var online: Bool
    public var snapshotComplete: Bool
    public var rttMs: UInt64
    public var error: String
    public var bootId: String
}

public struct AxonTopologyDeltaEvent: Codable, Sendable, Equatable {
    public var upsertedPanes: [AxonPaneSummary]
    public var removedPaneKeys: [String]
    public var reason: String
}

public struct AxonPaneStateEvent: Codable, Sendable, Equatable {
    public var paneKey: String
    public var provider: AgentProvider
    public var state: AgentState
    public var unreadDone: Bool
    public var hookMsg: String
    public var updatedAt: String
    public var doneRev: UInt64?
    public var readThrough: UInt64?

    enum CodingKeys: String, CodingKey {
        case paneKey, provider, state, unreadDone, hookMsg, updatedAt, doneRev, readThrough
    }

    public init(
        paneKey: String,
        provider: AgentProvider,
        state: AgentState,
        unreadDone: Bool,
        hookMsg: String,
        updatedAt: String,
        doneRev: UInt64? = nil,
        readThrough: UInt64? = nil
    ) {
        self.paneKey = paneKey
        self.provider = provider
        self.state = state
        self.unreadDone = unreadDone
        self.hookMsg = hookMsg
        self.updatedAt = updatedAt
        self.doneRev = doneRev
        self.readThrough = readThrough
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.paneKey = try c.decode(String.self, forKey: .paneKey)
        self.provider = try c.decode(AgentProvider.self, forKey: .provider)
        self.state = try c.decode(AgentState.self, forKey: .state)
        self.unreadDone = try c.decode(Bool.self, forKey: .unreadDone)
        self.hookMsg = try c.decode(String.self, forKey: .hookMsg)
        self.updatedAt = try c.decode(String.self, forKey: .updatedAt)
        self.doneRev = try c.decodeIfPresent(UInt64.self, forKey: .doneRev)
        self.readThrough = try c.decodeIfPresent(UInt64.self, forKey: .readThrough)
    }
}

/// What a pane shows of the conversation in it.
struct AxonSessionUpsertEvent: Decodable {
    struct Session: Decodable {
        let id, machineId, paneId: String
        let provider: AgentProvider
        let status: AgentState
        let title, cwd, preview, modelId, modelLabel, quotaText: String?
        let ctxPct, quotaPct: Int32?

        var paneKey: String { "\(machineId):\(paneId)" }
    }
    let session: Session
}

struct AxonSessionRemoveEvent: Decodable { let sessionId: String }

struct AxonSessionCreatedEvent: Decodable { let sessionId, hostId, name: String }

public struct AxonPaneLayoutEvent: Codable, Sendable, Equatable {
    public var hostId: String
    public var windowId: String
    public var sessionId: String?
    public var windowIndex: UInt32?
    public var windowName: String?
    public var splitTree: AxonSplitTree
    public var paneRects: [AxonPaneRect]
    public var activePaneId: String
    public var windowWidth: UInt16
    public var windowHeight: UInt16
}

public struct AxonPaneExitedEvent: Codable, Sendable, Equatable {
    public var paneKey: String
    public var exitCode: Int32?
    public var reason: String
}

public struct AxonPaneReadEvent: Codable, Sendable, Equatable {
    public var paneKey: String
    public var unreadDone: Bool
    public var readAt: String
    public var readThrough: UInt64?
}

public struct AxonPaneMetaEvent: Codable, Sendable, Equatable {
    public var paneKey: String
    public var displayName: String
    public var pinned: Bool
    public var persisted: Bool
    public var windowName: String
    public var session: String
    public var parentPaneKey: String?

    enum CodingKeys: String, CodingKey {
        case paneKey, displayName, pinned, persisted, windowName, session, parentPaneKey
    }

    public init(
        paneKey: String,
        displayName: String = "",
        pinned: Bool = false,
        persisted: Bool = false,
        windowName: String = "",
        session: String = "",
        parentPaneKey: String? = nil
    ) {
        self.paneKey = paneKey
        self.displayName = displayName
        self.pinned = pinned
        self.persisted = persisted
        self.windowName = windowName
        self.session = session
        self.parentPaneKey = parentPaneKey
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.paneKey = try c.decode(String.self, forKey: .paneKey)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        self.persisted = try c.decodeIfPresent(Bool.self, forKey: .persisted) ?? false
        self.windowName = try c.decodeIfPresent(String.self, forKey: .windowName) ?? ""
        self.session = try c.decodeIfPresent(String.self, forKey: .session) ?? ""
        self.parentPaneKey = try c.decodeIfPresent(String.self, forKey: .parentPaneKey)
    }
}

public struct AxonDispatchEdge: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { dispatchId }
    public var dispatchId: String
    public var senderNodeId: String
    public var senderPaneKey: String
    public var targetPaneKey: String
    public var headline: String
    public var channelId: String
    public var round: Int
    public var status: String
    public var watchClosed: Bool
    public var createdAt: String
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case dispatchId, senderNodeId, senderPaneKey, targetPaneKey
        case headline, channelId, round, status, watchClosed, createdAt, updatedAt
    }

    public init(
        dispatchId: String,
        senderNodeId: String = "",
        senderPaneKey: String = "",
        targetPaneKey: String = "",
        headline: String = "",
        channelId: String = "",
        round: Int = 0,
        status: String = "",
        watchClosed: Bool = false,
        createdAt: String = "",
        updatedAt: String = ""
    ) {
        self.dispatchId = dispatchId
        self.senderNodeId = senderNodeId
        self.senderPaneKey = senderPaneKey
        self.targetPaneKey = targetPaneKey
        self.headline = headline
        self.channelId = channelId
        self.round = round
        self.status = status
        self.watchClosed = watchClosed
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dispatchId = try c.decode(String.self, forKey: .dispatchId)
        self.senderNodeId = try c.decodeIfPresent(String.self, forKey: .senderNodeId) ?? ""
        self.senderPaneKey = try c.decodeIfPresent(String.self, forKey: .senderPaneKey) ?? ""
        self.targetPaneKey = try c.decodeIfPresent(String.self, forKey: .targetPaneKey) ?? ""
        self.headline = try c.decodeIfPresent(String.self, forKey: .headline) ?? ""
        self.channelId = try c.decodeIfPresent(String.self, forKey: .channelId) ?? ""
        self.round = try c.decodeIfPresent(Int.self, forKey: .round) ?? 0
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        self.watchClosed = try c.decodeIfPresent(Bool.self, forKey: .watchClosed) ?? false
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }

    public var isInternalReply: Bool {
        dispatchId.hasPrefix("reply-")
    }

    public var isActive: Bool {
        if watchClosed { return false }
        let lowered = status.lowercased()
        return lowered != "failed" && lowered != "cancelled" && lowered != "expired"
    }

    public func merged(with incoming: AxonDispatchEdge) -> AxonDispatchEdge {
        AxonDispatchEdge(
            dispatchId: dispatchId,
            senderNodeId: !incoming.senderNodeId.isEmpty ? incoming.senderNodeId : senderNodeId,
            senderPaneKey: !incoming.senderPaneKey.isEmpty ? incoming.senderPaneKey : senderPaneKey,
            targetPaneKey: !incoming.targetPaneKey.isEmpty ? incoming.targetPaneKey : targetPaneKey,
            headline: !incoming.headline.isEmpty ? incoming.headline : headline,
            channelId: !incoming.channelId.isEmpty ? incoming.channelId : channelId,
            round: max(round, incoming.round),
            status: !incoming.status.isEmpty ? incoming.status : status,
            watchClosed: watchClosed || incoming.watchClosed,
            createdAt: {
                if createdAt.isEmpty { return incoming.createdAt }
                if incoming.createdAt.isEmpty { return createdAt }
                return min(createdAt, incoming.createdAt)
            }(),
            updatedAt: {
                if updatedAt.isEmpty { return incoming.updatedAt }
                if incoming.updatedAt.isEmpty { return updatedAt }
                return max(updatedAt, incoming.updatedAt)
            }()
        )
    }
}

public struct AxonDispatchesResponse: Codable, Sendable, Equatable {
    public var dispatches: [AxonDispatchEdge]

    public init(dispatches: [AxonDispatchEdge] = []) {
        self.dispatches = dispatches
    }
}

public struct AxonWindowRenamedEvent: Codable, Sendable, Equatable {
    public var hostId: String
    public var windowId: String
    public var windowName: String
    public var revision: Int64?

    public init(hostId: String, windowId: String, windowName: String, revision: Int64? = nil) {
        self.hostId = hostId
        self.windowId = windowId
        self.windowName = windowName
        self.revision = revision
    }
}

public struct AxonSessionRenamedEvent: Codable, Sendable, Equatable {
    public var sessionId: String
    public var name: String
    public var hostId: String?

    public init(sessionId: String, name: String, hostId: String? = nil) {
        self.sessionId = sessionId
        self.name = name
        self.hostId = hostId
    }
}

// MARK: - Strict Control RPC Requests (matching serde deny_unknown_fields)

public struct AxonCreateSessionRequest: Encodable, Sendable, Equatable {
    public var name: String
    public var command: String?
    public var cwd: String?
    public var windowName: String?

    public init(name: String, windowName: String? = nil, command: String? = nil, cwd: String? = nil) {
        self.name = name
        self.windowName = windowName
        self.command = command
        self.cwd = cwd
    }
}

public struct AxonCreateWindowRequest: Encodable, Sendable, Equatable {
    public var name: String?
    public var command: String?
    public var cwd: String?

    public init(name: String? = nil, command: String? = nil, cwd: String? = nil) {
        self.name = name
        self.command = command
        self.cwd = cwd
    }
}

public struct AxonRenameSessionRequest: Encodable, Sendable, Equatable {
    public var name: String

    public init(name: String) {
        self.name = name
    }
}

public struct AxonPatchPaneRequest: Encodable, Sendable, Equatable {
    public var windowName: String?
    public var displayName: String?
    public var pinned: Bool?
    public var persisted: Bool?

    public init(
        windowName: String? = nil,
        displayName: String? = nil,
        pinned: Bool? = nil,
        persisted: Bool? = nil
    ) {
        self.windowName = windowName
        self.displayName = displayName
        self.pinned = pinned
        self.persisted = persisted
    }
}

public struct AxonPatchPaneResponse: Codable, Sendable, Equatable {
    public var paneKey: String
    public var windowName: String
    public var displayName: String
    public var pinned: Bool
    public var persisted: Bool

    enum CodingKeys: String, CodingKey {
        case paneKey, windowName, displayName, pinned, persisted
    }

    public init(
        paneKey: String,
        windowName: String = "",
        displayName: String = "",
        pinned: Bool = false,
        persisted: Bool = false
    ) {
        self.paneKey = paneKey
        self.windowName = windowName
        self.displayName = displayName
        self.pinned = pinned
        self.persisted = persisted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.paneKey = try c.decode(String.self, forKey: .paneKey)
        self.windowName = try c.decodeIfPresent(String.self, forKey: .windowName) ?? ""
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        self.persisted = try c.decodeIfPresent(Bool.self, forKey: .persisted) ?? false
    }
}

public struct AxonPersistedAgent: Codable, Sendable, Equatable, Identifiable {
    public var id: String { paneKey }
    public var paneKey: String
    public var hostId: String
    public var sessionName: String
    public var windowId: String
    public var windowName: String
    public var windowIndex: UInt32
    public var displayName: String
    public var pinned: Bool
    public var provider: String
    public var nativeSessionId: String
    public var cwd: String
    public var resumeCommand: String
    public var state: String
    public var updatedAt: String
}

public struct AxonPersistedAgentsResponse: Codable, Sendable, Equatable {
    public var agents: [AxonPersistedAgent]

    public init(agents: [AxonPersistedAgent] = []) {
        self.agents = agents
    }
}

/// Without `windowId` the pane gets a new window.
public struct AxonMovePaneRequest: Encodable, Sendable, Equatable {
    public var windowId: String?

    public init(windowId: String? = nil) {
        self.windowId = windowId
    }
}

public struct AxonSplitPaneRequest: Encodable, Sendable, Equatable {
    public var axis: AxonSplitAxis
    public var command: String?
    public var cwd: String?

    public init(axis: AxonSplitAxis, command: String? = nil, cwd: String? = nil) {
        self.axis = axis
        self.command = command
        self.cwd = cwd
    }
}

public enum AxonInterruptKind: String, Codable, Sendable, Equatable {
    case esc = "esc"
    case ctrlC = "ctrl_c"
}

public struct AxonInterruptRequest: Codable, Sendable, Equatable {
    public var kind: AxonInterruptKind

    public init(kind: AxonInterruptKind) {
        self.kind = kind
    }
}

public struct AxonKillPaneRequest: Codable, Sendable, Equatable {
    public var killTree: Bool

    public init(killTree: Bool = true) {
        self.killTree = killTree
    }
}

public struct AxonReadPaneRequest: Encodable, Sendable, Equatable {
    public var readThrough: UInt64?

    public init(readThrough: UInt64? = nil) {
        self.readThrough = readThrough
    }
}

public struct AxonPeekResponse: Codable, Sendable, Equatable {
    public var text: String
}

public struct AxonPaneProcess: Codable, Sendable, Equatable {
    public var pid: UInt32
    public var ppid: UInt32
    public var stat: String
    public var comm: String
    public var args: String

    public func toProcNode(tty: String) -> ProcNode {
        ProcNode(pid: Int(pid), ppid: Int(ppid), stat: stat, tty: tty, comm: comm, args: args)
    }
}

public struct AxonProcessesResponse: Codable, Sendable, Equatable {
    public var panePid: UInt32
    public var paneTty: String
    public var processes: [AxonPaneProcess]
}

public struct AxonSpawnedPaneResponse: Codable, Sendable, Equatable {
    public var paneKey: String
    public var instanceId: String?
    public var sessionId: String?
    public var windowId: String?
    public var childPid: UInt32?
    public var lifecycleState: String?

    public init(
        paneKey: String,
        instanceId: String? = nil,
        sessionId: String? = nil,
        windowId: String? = nil,
        childPid: UInt32? = nil,
        lifecycleState: String? = nil
    ) {
        self.paneKey = paneKey
        self.instanceId = instanceId
        self.sessionId = sessionId
        self.windowId = windowId
        self.childPid = childPid
        self.lifecycleState = lifecycleState
    }
}

// MARK: - 12-byte Big-Endian Binary Terminal Frame Codec (/v1/ws/term)

public enum AxonTermFrameError: Error, LocalizedError, Equatable, Sendable {
    case truncatedHeader
    case unsupportedVersion(UInt8)
    case unknownType(UInt8)
    case invalidStreamID
    case unsupportedFlags(UInt16)
    case payloadTooLarge
    case lengthMismatch(declared: UInt32, actual: Int)
    case invalidLength(UInt8)
    case invalidDimensions(cols: UInt16, rows: UInt16)
    case invalidCursor
    case invalidSnapshot
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .truncatedHeader: "truncated terminal frame header"
        case let .unsupportedVersion(v): "unsupported terminal frame version \(v)"
        case let .unknownType(t): String(format: "unknown terminal frame type 0x%02x", t)
        case .invalidStreamID: "terminal stream ID must be nonzero"
        case let .unsupportedFlags(f): String(format: "unsupported terminal frame flags 0x%04x", f)
        case .payloadTooLarge: "terminal payload exceeds 4 MiB"
        case let .lengthMismatch(d, a): "declared payload length \(d) differs from actual \(a)"
        case let .invalidLength(t): String(format: "invalid payload length for frame type 0x%02x", t)
        case let .invalidDimensions(c, r): "invalid terminal dimensions \(c)x\(r)"
        case .invalidCursor: "snapshot cursor is outside terminal dimensions"
        case .invalidSnapshot: "snapshot requires a single DEC 2026 synchronized output interval"
        case let .invalidJSON(msg): "invalid terminal control frame JSON: \(msg)"
        }
    }
}

public enum AxonStreamStatus: String, Codable, Sendable, Equatable {
    case connected
    case reconnecting
    case exited
}

public struct AxonSubscribePayload: Codable, Sendable, Equatable {
    public var paneKey: String
    public var cols: UInt16
    public var rows: UInt16
    public var isOwner: Bool
    /// The terminal is not on a screen. A frame tells when that changes.
    public var hidden = false

    public init(paneKey: String, cols: UInt16, rows: UInt16, isOwner: Bool) {
        self.paneKey = paneKey
        self.cols = cols
        self.rows = rows
        self.isOwner = isOwner
    }
}

public struct AxonStreamState: Codable, Sendable, Equatable {
    public var state: AxonStreamStatus
    public var paneKey: String?
    public var instanceId: String?
    public var leaseGranted: Bool?
    public var leaseGen: UInt64?
    /// It takes the news whether the terminal is on a screen.
    public var hearsShown: Bool?
    /// It tells when the input that asks for that is written.
    public var confirmsInput: Bool?
    public var reason: String?

    public init(
        state: AxonStreamStatus,
        paneKey: String? = nil,
        instanceId: String? = nil,
        leaseGranted: Bool? = nil,
        leaseGen: UInt64? = nil,
        hearsShown: Bool? = nil,
        confirmsInput: Bool? = nil,
        reason: String? = nil
    ) {
        self.state = state
        self.paneKey = paneKey
        self.instanceId = instanceId
        self.leaseGranted = leaseGranted
        self.leaseGen = leaseGen
        self.hearsShown = hearsShown
        self.confirmsInput = confirmsInput
        self.reason = reason
    }
}

public struct AxonStreamError: Codable, Sendable, Equatable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct AxonTermFrameHeader: Sendable, Equatable {
    public let version: UInt8
    public let frameType: UInt8
    public let flags: UInt16
    public let streamID: UInt32
    public let payloadLength: UInt32
}

public enum AxonTermPayload: Sendable, Equatable {
    case subscribe(AxonSubscribePayload)
    case unsubscribe
    case pause
    case resume
    case resize(cols: UInt16, rows: UInt16)
    case input(Data)
    /// Whether the terminal is on a screen now.
    case shown(Bool)
    /// Input that `inputWritten` answers with the same number once the program has it.
    case confirmedInput(number: UInt32, Data)
    case hydrateSnapshot(cursorX: UInt16, cursorY: UInt16, cols: UInt16, rows: UInt16, rawBytes: Data)
    case output(Data)
    case streamState(AxonStreamState)
    case error(AxonStreamError)
    case inputWritten(UInt32)
}

public struct AxonTermFrame: Sendable, Equatable {
    public static let version: UInt8 = 1
    public static let headerLength = 12
    public static let maxPayloadLength = 4 * 1024 * 1024
    public static let maxCols: UInt16 = 512
    public static let maxRows: UInt16 = 512
    public static let maxCells = 262_144

    public static let flagSyncFrame: UInt16 = 0x01
    public static let flagAltScreen: UInt16 = 0x02
    public static let flagCursorVisible: UInt16 = 0x04
    public static let flagZstdCompressed: UInt16 = 0x08

    public static let typeSubscribe: UInt8 = 0x01
    public static let typeUnsubscribe: UInt8 = 0x02
    public static let typePause: UInt8 = 0x03
    public static let typeResume: UInt8 = 0x04
    public static let typeResize: UInt8 = 0x05
    public static let typeInput: UInt8 = 0x06
    public static let typeShown: UInt8 = 0x07
    public static let typeConfirmedInput: UInt8 = 0x08
    public static let typeHydrateSnapshot: UInt8 = 0x10
    public static let typeOutput: UInt8 = 0x11
    public static let typeStreamState: UInt8 = 0x12
    public static let typeError: UInt8 = 0x13
    public static let typeInputWritten: UInt8 = 0x14

    private static let dec2026Start = Data("\u{1B}[?2026h".utf8)
    private static let dec2026End = Data("\u{1B}[?2026l".utf8)

    public var flags: UInt16
    public var streamID: UInt32
    public var payload: AxonTermPayload

    public init(flags: UInt16 = 0, streamID: UInt32, payload: AxonTermPayload) {
        self.flags = flags
        self.streamID = streamID
        self.payload = payload
    }

    public func encode() throws -> Data {
        let isSnapshot: Bool = {
            if case .hydrateSnapshot = payload { return true }
            return false
        }()
        try Self.validateHeader(streamID: streamID, flags: flags, isSnapshot: isSnapshot)

        let frameType: UInt8
        var body = Data()

        switch payload {
        case let .subscribe(sub):
            try Self.validateDimensions(cols: sub.cols, rows: sub.rows)
            frameType = Self.typeSubscribe
            body = try JSONEncoder().encode(sub)
        case .unsubscribe:
            frameType = Self.typeUnsubscribe
        case .pause:
            frameType = Self.typePause
        case .resume:
            frameType = Self.typeResume
        case let .resize(cols, rows):
            try Self.validateDimensions(cols: cols, rows: rows)
            frameType = Self.typeResize
            body.reserveCapacity(4)
            Self.appendBE(cols, to: &body)
            Self.appendBE(rows, to: &body)
        case let .input(data):
            frameType = Self.typeInput
            body = data
        case let .shown(isShown):
            frameType = Self.typeShown
            body = Data([isShown ? 1 : 0])
        case let .confirmedInput(number, data):
            frameType = Self.typeConfirmedInput
            Self.appendBE(number, to: &body)
            body.append(data)
        case let .hydrateSnapshot(cursorX, cursorY, cols, rows, rawBytes):
            try Self.validateSnapshot(cursorX: cursorX, cursorY: cursorY, cols: cols, rows: rows, rawBytes: rawBytes)
            frameType = Self.typeHydrateSnapshot
            body.reserveCapacity(8 + rawBytes.count)
            Self.appendBE(cursorX, to: &body)
            Self.appendBE(cursorY, to: &body)
            Self.appendBE(cols, to: &body)
            Self.appendBE(rows, to: &body)
            body.append(rawBytes)
        case let .output(data):
            frameType = Self.typeOutput
            body = data
        case let .streamState(state):
            frameType = Self.typeStreamState
            body = try JSONEncoder().encode(state)
        case let .error(err):
            frameType = Self.typeError
            body = try JSONEncoder().encode(err)
        case let .inputWritten(number):
            frameType = Self.typeInputWritten
            Self.appendBE(number, to: &body)
        }

        guard body.count <= Self.maxPayloadLength else {
            throw AxonTermFrameError.payloadTooLarge
        }

        var out = Data()
        out.reserveCapacity(Self.headerLength + body.count)
        out.append(Self.version)
        out.append(frameType)
        Self.appendBE(flags, to: &out)
        Self.appendBE(streamID, to: &out)
        Self.appendBE(UInt32(body.count), to: &out)
        out.append(body)
        return out
    }

    public static func decodeHeader(_ header: Data) throws -> AxonTermFrameHeader {
        guard header.count >= headerLength else {
            throw AxonTermFrameError.truncatedHeader
        }
        let base = header.startIndex
        let ver = header[base]
        guard ver == version else {
            throw AxonTermFrameError.unsupportedVersion(ver)
        }
        let frameType = header[base + 1]
        let flags = readUInt16BE(header, at: base + 2)
        let streamID = readUInt32BE(header, at: base + 4)
        let payloadLen = readUInt32BE(header, at: base + 8)
        try validateHeader(streamID: streamID, flags: flags, isSnapshot: frameType == typeHydrateSnapshot)
        guard Int(payloadLen) <= maxPayloadLength else {
            throw AxonTermFrameError.payloadTooLarge
        }

        let validLength: Bool
        switch frameType {
        case typeUnsubscribe, typePause, typeResume:
            validLength = payloadLen == 0
        case typeResize, typeInputWritten:
            validLength = payloadLen == 4
        case typeConfirmedInput:
            validLength = payloadLen >= 4
        case typeShown:
            validLength = payloadLen == 1
        case typeHydrateSnapshot:
            validLength = payloadLen >= 8
        case typeSubscribe, typeStreamState, typeError, typeInput, typeOutput:
            validLength = true
        default:
            throw AxonTermFrameError.unknownType(frameType)
        }
        guard validLength else {
            throw AxonTermFrameError.invalidLength(frameType)
        }
        return AxonTermFrameHeader(
            version: ver,
            frameType: frameType,
            flags: flags,
            streamID: streamID,
            payloadLength: payloadLen
        )
    }

    public static func decode(_ data: Data) throws -> AxonTermFrame {
        guard data.count >= headerLength else {
            throw AxonTermFrameError.truncatedHeader
        }
        let headerSlice = data.prefix(headerLength)
        let header = try decodeHeader(headerSlice)
        let body = data.dropFirst(headerLength)
        guard body.count == Int(header.payloadLength) else {
            throw AxonTermFrameError.lengthMismatch(declared: header.payloadLength, actual: body.count)
        }

        let base = body.startIndex
        let payload: AxonTermPayload
        switch header.frameType {
        case typeSubscribe:
            let sub = try decodeJSON(AxonSubscribePayload.self, from: Data(body))
            try validateDimensions(cols: sub.cols, rows: sub.rows)
            payload = .subscribe(sub)
        case typeUnsubscribe:
            payload = .unsubscribe
        case typePause:
            payload = .pause
        case typeResume:
            payload = .resume
        case typeResize:
            let cols = readUInt16BE(body, at: base)
            let rows = readUInt16BE(body, at: base + 2)
            try validateDimensions(cols: cols, rows: rows)
            payload = .resize(cols: cols, rows: rows)
        case typeInput:
            payload = .input(Data(body))
        case typeShown:
            payload = .shown(body[base] != 0)
        case typeConfirmedInput:
            payload = .confirmedInput(number: readUInt32BE(body, at: base), Data(body.dropFirst(4)))
        case typeHydrateSnapshot:
            let cx = readUInt16BE(body, at: base)
            let cy = readUInt16BE(body, at: base + 2)
            let cols = readUInt16BE(body, at: base + 4)
            let rows = readUInt16BE(body, at: base + 6)
            let raw = Data(body.dropFirst(8))
            try validateSnapshot(cursorX: cx, cursorY: cy, cols: cols, rows: rows, rawBytes: raw)
            payload = .hydrateSnapshot(cursorX: cx, cursorY: cy, cols: cols, rows: rows, rawBytes: raw)
        case typeOutput:
            payload = .output(Data(body))
        case typeStreamState:
            payload = .streamState(try decodeJSON(AxonStreamState.self, from: Data(body)))
        case typeError:
            payload = .error(try decodeJSON(AxonStreamError.self, from: Data(body)))
        case typeInputWritten:
            payload = .inputWritten(readUInt32BE(body, at: base))
        default:
            throw AxonTermFrameError.unknownType(header.frameType)
        }

        return AxonTermFrame(flags: header.flags, streamID: header.streamID, payload: payload)
    }

    private static func validateHeader(streamID: UInt32, flags: UInt16, isSnapshot: Bool) throws {
        guard streamID != 0 else {
            throw AxonTermFrameError.invalidStreamID
        }
        let allowedSnapshotFlags = flagSyncFrame | flagAltScreen | flagCursorVisible
        if isSnapshot {
            guard (flags & flagSyncFrame) != 0, (flags & ~allowedSnapshotFlags) == 0 else {
                throw AxonTermFrameError.unsupportedFlags(flags)
            }
        } else {
            guard flags == 0 else {
                throw AxonTermFrameError.unsupportedFlags(flags)
            }
        }
    }

    private static func validateDimensions(cols: UInt16, rows: UInt16) throws {
        guard (1 ... maxCols).contains(cols),
              (1 ... maxRows).contains(rows),
              Int(cols) * Int(rows) <= maxCells
        else {
            throw AxonTermFrameError.invalidDimensions(cols: cols, rows: rows)
        }
    }

    private static func validateSnapshot(
        cursorX: UInt16,
        cursorY: UInt16,
        cols: UInt16,
        rows: UInt16,
        rawBytes: Data
    ) throws {
        try validateDimensions(cols: cols, rows: rows)
        guard cursorX <= cols, cursorY < rows else {
            throw AxonTermFrameError.invalidCursor
        }
        guard rawBytes.count <= maxPayloadLength - 8 else {
            throw AxonTermFrameError.payloadTooLarge
        }
        guard rawBytes.starts(with: dec2026Start),
              rawBytes.count >= dec2026Start.count + dec2026End.count,
              rawBytes.suffix(dec2026End.count) == dec2026End
        else {
            throw AxonTermFrameError.invalidSnapshot
        }
        let middle = rawBytes.dropFirst(dec2026Start.count).dropLast(dec2026End.count)
        if middle.range(of: dec2026Start) != nil || middle.range(of: dec2026End) != nil {
            throw AxonTermFrameError.invalidSnapshot
        }
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let trimmed = data.drop(while: { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
        guard trimmed.first == UInt8(ascii: "{") else {
            throw AxonTermFrameError.invalidJSON("expected JSON object")
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AxonTermFrameError.invalidJSON(String(describing: error))
        }
    }

    private static func appendBE(_ value: UInt16, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendBE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt16BE(_ data: Data, at index: Data.Index) -> UInt16 {
        (UInt16(data[index]) << 8) | UInt16(data[index + 1])
    }

    private static func readUInt32BE(_ data: Data, at index: Data.Index) -> UInt32 {
        (UInt32(data[index]) << 24)
            | (UInt32(data[index + 1]) << 16)
            | (UInt32(data[index + 2]) << 8)
            | UInt32(data[index + 3])
    }
}

// MARK: - Lease State Machine (No writes before grant; zero replay)

public struct AxonLeaseStateMachine: Sendable, Equatable {
    public private(set) var streamStatus: AxonStreamStatus = .reconnecting
    public private(set) var leaseGranted: Bool = false
    public private(set) var leaseGen: UInt64 = 0
    public private(set) var activeStreamID: UInt32 = 0
    public private(set) var isPaused: Bool = false

    public init() {}

    public var canSendInteractive: Bool {
        !isPaused && activeStreamID != 0 && streamStatus == .connected && leaseGranted && leaseGen > 0
    }

    public mutating func beginSubscription(streamID: UInt32) {
        activeStreamID = streamID
        streamStatus = .reconnecting
        leaseGranted = false
        leaseGen = 0
        isPaused = false
    }

    public mutating func apply(state: AxonStreamState, streamID: UInt32) {
        guard streamID == activeStreamID else { return }
        streamStatus = state.state
        if state.state == .connected, state.leaseGranted == true, let gen = state.leaseGen, gen > 0 {
            leaseGranted = true
            leaseGen = gen
        } else {
            leaseGranted = false
            leaseGen = 0
        }
    }

    public mutating func applyError(_ error: AxonStreamError, streamID: UInt32) {
        guard streamID == activeStreamID else { return }
        if error.code == "lease_required" {
            leaseGranted = false
            leaseGen = 0
        }
    }

    public mutating func markPaused() {
        isPaused = true
        leaseGranted = false
        leaseGen = 0
    }

    public mutating func markResumed() {
        isPaused = false
        leaseGranted = false
        leaseGen = 0
        streamStatus = .reconnecting
    }

    public mutating func markDisconnected() {
        streamStatus = .reconnecting
        leaseGranted = false
        leaseGen = 0
        activeStreamID = 0
    }

    public mutating func markExited() {
        streamStatus = .exited
        leaseGranted = false
        leaseGen = 0
        activeStreamID = 0
    }
}

// MARK: - Topology Snapshot & Delta Projector

public struct AxonTopologyProjector: Sendable {
    public static let optimisticSpawnGraceInterval: TimeInterval = 5.0

    private struct PendingOptimisticSpawn: Sendable {
        var pane: AxonPaneSummary
        var session: AxonSessionSummary?
        var window: AxonWindowSummary?
        var insertedAt: Date
    }

    public static let recentlyExitedRetentionInterval: TimeInterval = 15.0

    public private(set) var latestSeq: Int64 = 0
    public private(set) var hostsByID: [String: AxonHostSummary] = [:]
    public private(set) var hostOrder: [String] = []
    public private(set) var sessionsByKey: [String: AxonSessionSummary] = [:]
    public private(set) var windowsByKey: [String: AxonWindowSummary] = [:]
    public private(set) var panesByKey: [String: AxonPaneSummary] = [:]
    public private(set) var dispatchesByID: [String: AxonDispatchEdge] = [:]
    private var paneStateUpdatedAt: [String: Date] = [:]
    /// The conversations that were told of since the last snapshot, by pane.
    private var agentSessions: [String: AxonSessionUpsertEvent.Session] = [:]
    /// Everything up to this event is in the last snapshot.
    private var snapshotSeq: Int64 = 0
    /// They should be there, but the last snapshot was made without them: they came back since, or did not answer in time. With how
    /// many more snapshots it is worth a try.
    private var missedHosts: [String: Int] = [:]
    private static let triesForMissedHosts = 5, triesAtTheStart = 3
    /// While a snapshot was on its way.
    private var saidToBeAway: Set<String> = []
    private var snapshotsUnderWay = 0
    /// What was told while a snapshot is on its way. It can be older than that.
    private var eventsSinceRequest: [AxonEventEnvelope] = []
    private var pendingSpawnsByPaneKey: [String: PendingOptimisticSpawn] = [:]
    private var recentlyExitedPaneKeys: [String: Date] = [:]
    /// Split panes that left their window, as window key -> pane ID -> time. While a remote host is still
    /// closing a pane, axon answers topology requests with the older layout. Without this record the
    /// closed split would come back for one poll.
    private var closedSplitPanes: [String: [String: Date]] = [:]
    /// Panes we moved to another window, by pane key. An older snapshot does not have them there yet.
    private var movedPanes: [String: (pane: AxonPaneSummary, window: AxonWindowSummary, at: Date)] = [:]

    /// Records that a split was closed and removes it from the current layout.
    public mutating func markSplitPaneClosed(paneKey: String, now: Date = Date()) {
        pendingSpawnsByPaneKey.removeValue(forKey: paneKey)
        movedPanes.removeValue(forKey: paneKey)
        let (hostID, paneID) = Self.splitPaneKey(paneKey, fallbackHostID: "")
        guard let winKey = windowsByKey.first(where: {
            $0.value.hostId == hostID && $0.value.splitTree.paneIDs.contains(paneID)
        })?.key else { return }
        closedSplitPanes[winKey, default: [:]][paneID] = now
        dropClosedSplitPanes(now: now)
    }

    /// Records that a pane now belongs to `window`, as the daemon returned it, and updates both layouts.
    public mutating func markPaneMoved(paneKey: String, to window: AxonWindowSummary, now: Date = Date()) {
        let (hostID, paneID) = Self.splitPaneKey(paneKey, fallbackHostID: window.hostId)
        guard var pane = panesByKey[paneKey], let index = window.splitTree.paneIDs.firstIndex(of: paneID) else { return }
        pendingSpawnsByPaneKey.removeValue(forKey: paneKey)
        for (winKey, other) in windowsByKey
            where other.hostId == hostID && other.windowId != window.windowId && other.splitTree.paneIDs.contains(paneID)
        {
            closedSplitPanes[winKey, default: [:]][paneID] = now
        }
        let destination = "\(hostID):\(window.windowId)"
        closedSplitPanes[destination]?.removeValue(forKey: paneID)
        if let session = sessionsByKey.values.first(where: { $0.hostId == hostID && $0.sessionId == window.sessionId }) {
            pane.session = session.name
        }
        pane.windowId = window.windowId
        pane.windowIndex = window.windowIndex
        pane.windowName = window.windowName
        pane.paneIndex = UInt32(index)
        movedPanes[paneKey] = (pane, window, now)
        windowsByKey[destination] = window
        dropClosedSplitPanes(now: now)
        placeMovedPane(paneKey)
    }

    private mutating func placeMovedPane(_ paneKey: String) {
        guard let moved = movedPanes[paneKey] else { return }
        panesByKey[paneKey] = moved.pane
        let hostID = moved.window.hostId
        let count = UInt32(windowsByKey["\(hostID):\(moved.window.windowId)"]?.splitTree.paneIDs.count ?? 1)
        for (key, var pane) in panesByKey where pane.hostID == hostID && pane.windowId == moved.window.windowId {
            pane.windowPaneCount = count
            panesByKey[key] = pane
        }
    }

    private mutating func restoreMovedPanes(now: Date) {
        movedPanes = movedPanes.filter { key, moved in
            now.timeIntervalSince(moved.at) < Self.recentlyExitedRetentionInterval && !isRecentlyExited(key, now: now)
        }
        for (key, moved) in movedPanes {
            let hostID = moved.window.hostId
            let (_, paneID) = Self.splitPaneKey(key, fallbackHostID: hostID)
            let isPlaced = windowsByKey.values.contains { $0.hostId == hostID && $0.splitTree.paneIDs.contains(paneID) }
            if !isPlaced {
                windowsByKey["\(hostID):\(moved.window.windowId)"] = moved.window
            } else if panesByKey[key] != nil {
                continue
            }
            placeMovedPane(key)
        }
    }

    private mutating func dropClosedSplitPanes(now: Date) {
        defer { restoreMovedPanes(now: now) }
        guard !closedSplitPanes.isEmpty else { return }
        closedSplitPanes = closedSplitPanes
            .mapValues { $0.filter { now.timeIntervalSince($0.value) < Self.recentlyExitedRetentionInterval } }
            .filter { !$0.value.isEmpty }
        for (winKey, closed) in closedSplitPanes {
            let closedIDs = Set(closed.keys)
            guard var window = windowsByKey[winKey],
                  !closedIDs.isDisjoint(with: window.splitTree.paneIDs),
                  let root = window.splitTree.root.removing(closedIDs)
            else { continue }
            let remaining = root.paneIDs
            window.splitTree.root = root
            if closedIDs.contains(window.splitTree.focusedPaneId) {
                window.splitTree.focusedPaneId = remaining[0]
            }
            if closedIDs.contains(window.activePaneId) {
                window.activePaneId = window.splitTree.focusedPaneId
            }
            window.paneRects.removeAll { closedIDs.contains($0.paneId) }
            windowsByKey[winKey] = window
            for paneID in closedIDs {
                panesByKey.removeValue(forKey: "\(window.hostId):\(paneID)")
            }
            for (key, var pane) in panesByKey where pane.hostID == window.hostId && pane.windowId == window.windowId {
                pane.windowPaneCount = UInt32(remaining.count)
                panesByKey[key] = pane
            }
        }
    }

    private mutating func pruneRecentlyExited(now: Date) {
        guard !recentlyExitedPaneKeys.isEmpty else { return }
        recentlyExitedPaneKeys = recentlyExitedPaneKeys.filter { _, exitedAt in
            now.timeIntervalSince(exitedAt) < Self.recentlyExitedRetentionInterval
        }
    }

    private func isRecentlyExited(_ paneKey: String, now: Date) -> Bool {
        guard let exitedAt = recentlyExitedPaneKeys[paneKey] else { return false }
        return now.timeIntervalSince(exitedAt) < Self.recentlyExitedRetentionInterval
    }

    private static func splitPaneKey(_ paneKey: String, fallbackHostID: String) -> (hostID: String, paneID: String) {
        if let idx = paneKey.firstIndex(of: ":") {
            let host = String(paneKey[..<idx])
            let pane = String(paneKey[paneKey.index(after: idx)...])
            return (host.isEmpty ? fallbackHostID : host, pane)
        }
        return (fallbackHostID, paneKey)
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }

    public var dispatchEdges: [AxonDispatchEdge] {
        dispatchesByID.values
            .filter { !$0.isInternalReply }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.dispatchId > rhs.dispatchId
            }
    }

    public mutating func replaceDispatches(_ edges: [AxonDispatchEdge]) {
        dispatchesByID.removeAll(keepingCapacity: true)
        for edge in edges where !edge.isInternalReply {
            dispatchesByID[edge.dispatchId] = edge
        }
    }

    public init() {}

    /// Everything that is told from now on is applied again to the snapshot, if that does not have it.
    mutating func beginSnapshot() { snapshotsUnderWay += 1 }

    mutating func endSnapshot() {
        snapshotsUnderWay -= 1
        if snapshotsUnderWay == 0 { eventsSinceRequest.removeAll() }
    }

    public mutating func replace(with topology: AxonTopologyResponse, now: Date = Date()) {
        let isFirst = hostsByID.isEmpty
        let wereThere = hostsByID.values.filter(\.isTrustworthyOnline).map(\.id)
        takeSnapshot(topology, now: now)
        agentSessions.removeAll()
        snapshotSeq = topology.latestSeq
        saidToBeAway.removeAll()
        for event in eventsSinceRequest where isNews(event) { _ = change(with: event, now: now) }
        missedHosts = missedHosts.mapValues { $0 - 1 }
        for host in wereThere where missedHosts[host] == nil && !saidToBeAway.contains(host) { missedHosts[host] = Self.triesForMissedHosts }
        // Nobody knows yet whether they are away or only late.
        if isFirst { missedHosts = Dictionary(hostsByID.keys.map { ($0, Self.triesAtTheStart) }) { $1 } }
        missedHosts = missedHosts.filter { hostsByID[$0]?.isTrustworthyOnline != true && $1 > 0 }
        saidToBeAway.removeAll()
    }

    /// Nothing came, so that was a try as well.
    mutating func noteFailedSnapshot() { missedHosts = missedHosts.mapValues { $0 - 1 }.filter { $1 > 0 } }

    /// False if a host should be there that is not in the last snapshot.
    var isWhole: Bool { missedHosts.isEmpty }

    private mutating func takeSnapshot(_ topology: AxonTopologyResponse, now: Date) {
        var preservedHosts: [String: AxonHostSummary] = [:]
        var preservedSessions: [String: AxonSessionSummary] = [:]
        var preservedWindows: [String: AxonWindowSummary] = [:]
        var preservedPanes: [String: AxonPaneSummary] = [:]
        if !pendingSpawnsByPaneKey.isEmpty {
            for (key, pending) in pendingSpawnsByPaneKey {
                let pane = panesByKey[key] ?? pending.pane
                preservedPanes[key] = pane
                if let host = hostsByID[pane.hostID] {
                    preservedHosts[pane.hostID] = host
                }
                if !pane.session.isEmpty {
                    let sKey = "\(pane.hostID):\(pane.session)"
                    if let session = sessionsByKey[sKey] ?? pending.session {
                        preservedSessions[sKey] = session
                    }
                }
                if !pane.windowId.isEmpty {
                    let wKey = "\(pane.hostID):\(pane.windowId)"
                    if let window = windowsByKey[wKey] ?? pending.window {
                        preservedWindows[wKey] = window
                    }
                }
            }
        }

        latestSeq = topology.latestSeq
        hostsByID.removeAll(keepingCapacity: true)
        hostOrder.removeAll(keepingCapacity: true)
        for host in topology.hosts {
            if hostsByID[host.id] == nil {
                hostOrder.append(host.id)
            }
            hostsByID[host.id] = host
        }
        sessionsByKey.removeAll(keepingCapacity: true)
        for session in topology.sessions {
            sessionsByKey["\(session.hostId):\(session.name)"] = session
        }
        windowsByKey.removeAll(keepingCapacity: true)
        for window in topology.windows {
            windowsByKey["\(window.hostId):\(window.windowId)"] = window
        }
        panesByKey.removeAll(keepingCapacity: true)
        paneStateUpdatedAt.removeAll(keepingCapacity: true)
        pruneRecentlyExited(now: now)
        for pane in topology.panes {
            panesByKey[pane.key] = pane
            recentlyExitedPaneKeys.removeValue(forKey: pane.key)
        }
        dropClosedSplitPanes(now: now)

        guard !pendingSpawnsByPaneKey.isEmpty else { return }
        var remainingPending: [String: PendingOptimisticSpawn] = [:]
        for (key, pending) in pendingSpawnsByPaneKey {
            if panesByKey[key] != nil {
                continue
            }
            guard now.timeIntervalSince(pending.insertedAt) < Self.optimisticSpawnGraceInterval else {
                continue
            }
            let pane = preservedPanes[key] ?? pending.pane
            panesByKey[key] = pane
            remainingPending[key] = pending

            if hostsByID[pane.hostID] == nil, let preservedHost = preservedHosts[pane.hostID] {
                hostOrder.append(pane.hostID)
                hostsByID[pane.hostID] = preservedHost
            }
            if !pane.session.isEmpty {
                let sKey = "\(pane.hostID):\(pane.session)"
                if sessionsByKey[sKey] == nil, let preservedSession = preservedSessions[sKey] {
                    sessionsByKey[sKey] = preservedSession
                }
            }
            if !pane.windowId.isEmpty {
                let wKey = "\(pane.hostID):\(pane.windowId)"
                if windowsByKey[wKey] == nil, let preservedWindow = preservedWindows[wKey] {
                    windowsByKey[wKey] = preservedWindow
                } else if let serverWindow = windowsByKey[wKey],
                          !serverWindow.splitTree.paneIDs.contains(pane.paneId),
                          let preservedWindow = preservedWindows[wKey],
                          preservedWindow.splitTree.paneIDs.contains(pane.paneId)
                {
                    windowsByKey[wKey] = preservedWindow
                    let count = UInt32(max(1, preservedWindow.splitTree.paneIDs.count))
                    for (k, var sibling) in panesByKey where sibling.hostID == pane.hostID && sibling.windowId == pane.windowId {
                        sibling.windowPaneCount = count
                        panesByKey[k] = sibling
                    }
                }
            }
        }
        pendingSpawnsByPaneKey = remainingPending
    }

    /// Applies an ordered event envelope. Returns `true` if a full topology resync is required.
    @discardableResult
    public mutating func apply(_ event: AxonEventEnvelope, now: Date = Date()) -> Bool {
        [.resync, .returned].contains(take(event, now: now))
    }

    /// What an event does to the lists.
    enum Effect {
        case none, text, changed, resync
        /// A host is back, and only a snapshot has what is there now.
        case returned
    }

    /// All others are about what is said in a conversation.
    static let listEvents: Set<String> = [
        "resync.required", "host.status", "topology.delta", "pane.state", "pane.layout", "pane.exited", "pane.read", "pane.meta", "pane.sleep",
        "dispatch.status", "window.renamed", "session.renamed", "session.created", "session.upsert", "session.remove",
    ]

    @discardableResult
    mutating func take(_ event: AxonEventEnvelope, now: Date = Date()) -> Effect {
        if event.seq > latestSeq {
            latestSeq = event.seq
        }
        if snapshotsUnderWay > 0, event.seq > 0, Self.listEvents.contains(event.type) { eventsSinceRequest.append(event) }
        return isNews(event) ? change(with: event, now: now) : .none
    }

    /// A snapshot has everything up to its number, and maybe something newer.
    private func isNews(_ event: AxonEventEnvelope) -> Bool {
        event.seq <= 0 || event.seq > snapshotSeq || event.type == "dispatch.status"
    }

    /// A turn that ended is unread until the user has seen it. Both numbers only grow, so an event that comes late changes nothing.
    private static func settleRead(_ pane: inout AxonPaneSummary) {
        pane.unreadDone = pane.doneRev > pane.readThrough
        if !pane.unreadDone, pane.state == .done { pane.state = .idle }
    }

    private mutating func put(_ pane: AxonPaneSummary) -> Effect {
        let old = panesByKey.updateValue(pane, forKey: pane.key)
        if old == pane { return .none }
        guard var old else { return .changed }
        old.takeText(of: pane)
        return old == pane ? .text : .changed
    }

    /// The state of a pane does not say what the conversation is called, and a conversation does not say whether it was read.
    private func filled(_ pane: AxonPaneSummary) -> AxonPaneSummary {
        guard let session = agentSessions[pane.key], session.provider == pane.provider else { return pane }
        var pane = pane
        pane.title = session.title ?? pane.title
        if let cwd = session.cwd, !cwd.isEmpty { (pane.cwd, pane.dirName) = (cwd, cwd == "/" ? "" : (cwd as NSString).lastPathComponent) }
        if let preview = session.preview { (pane.hookMsg, pane.summary) = (preview, preview) }
        pane.modelId = session.modelId ?? pane.modelId
        pane.modelLabel = session.modelLabel ?? pane.modelLabel
        pane.ctxPct = session.ctxPct ?? pane.ctxPct
        pane.quotaText = session.quotaText ?? pane.quotaText
        pane.quotaPct = session.quotaPct ?? pane.quotaPct
        return pane
    }

    /// Of another host nothing tells of a new session, nor of another name for one. Its windows say which session they are in,
    /// and its panes what that is called.
    private mutating func nameSessions(of panes: [AxonPaneSummary]) {
        for pane in panes where !pane.session.isEmpty {
            let key = "\(pane.hostID):\(pane.session)"
            guard let id = windowsByKey["\(pane.hostID):\(pane.windowId)"]?.sessionId, !id.isEmpty, sessionsByKey[key]?.sessionId != id else { continue }
            var session = AxonSessionSummary(hostId: pane.hostID, sessionId: id, name: pane.session, windowCount: 1)
            if let old = sessionsByKey.first(where: { $0.value.hostId == pane.hostID && $0.value.sessionId == id }) {
                let keepsName = panesByKey.values.contains {
                    $0.hostID == pane.hostID && $0.session == old.value.name && windowsByKey["\($0.hostID):\($0.windowId)"]?.sessionId == id
                }
                guard !keepsName else { continue }
                sessionsByKey.removeValue(forKey: old.key)
                session.windowCount = old.value.windowCount
            }
            sessionsByKey[key] = session
        }
    }

    /// Events tell of windows, but not how many a session has.
    private mutating func countWindows() {
        let counts = Dictionary(windowsByKey.values.map { ("\($0.hostId):\($0.sessionId)", UInt32(1)) }, uniquingKeysWith: +)
        for (key, session) in sessionsByKey {
            let count = counts["\(session.hostId):\(session.sessionId)"] ?? 0
            if session.windowCount != count { sessionsByKey[key]?.windowCount = count }
        }
    }

    /// Only a window with several panes has a layout of its own that is told.
    private mutating func addMissingWindow(of pane: AxonPaneSummary) {
        let key = "\(pane.hostID):\(pane.windowId)"
        guard !pane.windowId.isEmpty, pane.windowPaneCount <= 1, windowsByKey[key] == nil else { return }
        windowsByKey[key] = AxonWindowSummary(
            hostId: pane.hostID, sessionId: sessionsByKey["\(pane.hostID):\(pane.session)"]?.sessionId ?? "",
            windowId: pane.windowId, windowIndex: pane.windowIndex, windowName: pane.windowName,
            splitTree: AxonSplitTree(root: .leaf(paneId: pane.paneId), focusedPaneId: pane.paneId), activePaneId: pane.paneId
        )
    }

    /// Takes out a pane that is gone, with its window and its session if it was the last one there.
    private mutating func remove(_ key: String, now: Date) {
        let (hostID, paneID) = Self.splitPaneKey(key, fallbackHostID: "")
        let pane = panesByKey.removeValue(forKey: key)
        paneStateUpdatedAt.removeValue(forKey: key)
        pendingSpawnsByPaneKey.removeValue(forKey: key)
        agentSessions.removeValue(forKey: key)
        recentlyExitedPaneKeys[key] = now
        guard let window = pane.flatMap({ windowsByKey["\(hostID):\($0.windowId)"] }), 
              window.splitTree.paneIDs.contains(paneID), window.splitTree.paneIDs.allSatisfy({ panesByKey["\(hostID):\($0)"] == nil })
        else { return }
        windowsByKey.removeValue(forKey: "\(hostID):\(window.windowId)")
        guard !windowsByKey.values.contains(where: { $0.hostId == hostID && $0.sessionId == window.sessionId }) else { return }
        sessionsByKey = sessionsByKey.filter { $0.value.hostId != hostID || $0.value.sessionId != window.sessionId }
    }

    private mutating func change(with event: AxonEventEnvelope, now: Date) -> Effect {
        switch event.type {
        case "resync.required":
            return .resync
        case "session.upsert":
            guard let session = try? event.payload.decode(AxonSessionUpsertEvent.self).session else { return .none }
            // The agent of a new one is told right after it.
            agentSessions[session.paneKey] = session
            guard var pane = panesByKey[session.paneKey], pane.provider == session.provider else { return .none }
            pane = filled(pane)
            pane.state = session.status == .idle && pane.unreadDone ? .done : session.status
            return put(pane)
        case "session.remove":
            guard let id = try? event.payload.decode(AxonSessionRemoveEvent.self).sessionId else { return .none }
            agentSessions = agentSessions.filter { $0.value.id != id }
            return .none
        case "session.created":
            guard let payload = try? event.payload.decode(AxonSessionCreatedEvent.self) else { return .none }
            let key = "\(payload.hostId):\(payload.name)"
            guard sessionsByKey[key]?.sessionId != payload.sessionId else { return .none }
            sessionsByKey[key] = AxonSessionSummary(hostId: payload.hostId, sessionId: payload.sessionId, name: payload.name)
        case "host.status":
            guard let payload = try? event.payload.decode(AxonHostStatusEvent.self) else { return .none }
            if payload.online, payload.snapshotComplete, hostsByID[payload.hostId]?.isTrustworthyOnline != true {
                // Not everything that happened there meanwhile is told. Until there is a snapshot it stays away: without its panes
                // it would look as if they all were new.
                missedHosts[payload.hostId] = Self.triesForMissedHosts
                return .returned
            }
            missedHosts.removeValue(forKey: payload.hostId)
            if !payload.online { saidToBeAway.insert(payload.hostId) }
            if var host = hostsByID[payload.hostId] {
                host.online = payload.online
                host.snapshotComplete = payload.snapshotComplete
                host.rttMs = payload.rttMs
                host.error = payload.error
                host.bootId = payload.bootId
                host.updatedAt = event.ts
                hostsByID[payload.hostId] = host
            } else {
                hostOrder.append(payload.hostId)
                hostsByID[payload.hostId] = AxonHostSummary(
                    id: payload.hostId,
                    label: payload.hostId,
                    online: payload.online,
                    snapshotComplete: payload.snapshotComplete,
                    rttMs: payload.rttMs,
                    error: payload.error,
                    bootId: payload.bootId,
                    updatedAt: event.ts
                )
            }
        case "topology.delta":
            guard let payload = try? event.payload.decode(AxonTopologyDeltaEvent.self) else { return .none }
            pruneRecentlyExited(now: now)
            for pane in payload.upsertedPanes {
                panesByKey[pane.key] = pane
                addMissingWindow(of: pane)
                pendingSpawnsByPaneKey.removeValue(forKey: pane.key)
                recentlyExitedPaneKeys.removeValue(forKey: pane.key)
            }
            for removedKey in payload.removedPaneKeys {
                let hostID = removedKey.firstIndex(of: ":").map { String(removedKey[..<$0]) } ?? removedKey
                // Never drop panes for an offline or incomplete host snapshot.
                if let host = hostsByID[hostID], host.isTrustworthyOnline { remove(removedKey, now: now) }
            }
            nameSessions(of: payload.upsertedPanes)
            countWindows()
        case "pane.state":
            guard let payload = try? event.payload.decode(AxonPaneStateEvent.self),
                  var pane = panesByKey[payload.paneKey]
            else { return .none }
            // The snapshot can be newer, and has another turn already.
            if let rev = payload.doneRev, rev < pane.doneRev { return .none }
            if let incomingDate = Self.parseISO8601Date(payload.updatedAt) {
                if let prevDate = paneStateUpdatedAt[payload.paneKey], incomingDate < prevDate {
                    return .none
                }
                paneStateUpdatedAt[payload.paneKey] = incomingDate
            }
            pane.provider = payload.provider
            pane.state = payload.state
            pane.unreadDone = payload.unreadDone
            pane.hookMsg = payload.hookMsg
            pane.summary = payload.hookMsg
            if payload.doneRev != nil || payload.readThrough != nil {
                pane.doneRev = payload.doneRev ?? pane.doneRev
                pane.readThrough = max(pane.readThrough, payload.readThrough ?? 0)
                Self.settleRead(&pane)
            }
            if !payload.provider.isAgent {
                // Of the agent that was there.
                (pane.title, pane.modelId, pane.modelLabel, pane.quotaText, pane.ctxPct, pane.quotaPct) = ("", "", "", "", 0, 0)
                agentSessions.removeValue(forKey: pane.key)
            }
            return put(filled(pane))
        case "pane.sleep":
            guard let payload = try? event.payload.decode(AxonPaneSleepEvent.self), var pane = panesByKey[payload.paneKey] else { return .none }
            pane.sleep = payload.sleep
            return put(pane)
        case "pane.layout":
            guard let payload = try? event.payload.decode(AxonPaneLayoutEvent.self) else { return .none }
            let winKey = "\(payload.hostId):\(payload.windowId)"
            let existing = windowsByKey[winKey]
            let paneIDs = Set(payload.splitTree.paneIDs)
            for paneID in paneIDs {
                closedSplitPanes[winKey]?.removeValue(forKey: paneID)
            }
            // A split we just requested may be newer than this event.
            for paneID in existing?.splitTree.paneIDs ?? [] where !paneIDs.contains(paneID)
                && pendingSpawnsByPaneKey["\(payload.hostId):\(paneID)"] == nil
            {
                closedSplitPanes[winKey, default: [:]][paneID] = now
                let key = "\(payload.hostId):\(paneID)"
                if movedPanes[key]?.window.windowId == payload.windowId {
                    movedPanes.removeValue(forKey: key)
                }
            }
            windowsByKey[winKey] = AxonWindowSummary(
                hostId: payload.hostId,
                // Another one than before if the window was moved.
                sessionId: payload.sessionId ?? existing?.sessionId ?? "",
                windowId: payload.windowId,
                windowIndex: payload.windowIndex ?? existing?.windowIndex ?? 0,
                windowName: existing?.windowName ?? payload.windowName ?? "",
                splitTree: payload.splitTree,
                paneRects: payload.paneRects,
                activePaneId: payload.activePaneId,
                windowWidth: payload.windowWidth,
                windowHeight: payload.windowHeight
            )
            let count = UInt32(max(1, payload.splitTree.paneIDs.count))
            for (k, var pane) in panesByKey where pane.hostID == payload.hostId && pane.windowId == payload.windowId {
                pane.windowPaneCount = count
                panesByKey[k] = pane
            }
            nameSessions(of: panesByKey.values.filter { $0.hostID == payload.hostId && $0.windowId == payload.windowId })
            countWindows()
        case "pane.exited":
            guard let payload = try? event.payload.decode(AxonPaneExitedEvent.self) else { return .none }
            pruneRecentlyExited(now: now)
            remove(payload.paneKey, now: now)
            countWindows()
        case "pane.read":
            guard let payload = try? event.payload.decode(AxonPaneReadEvent.self),
                  var pane = panesByKey[payload.paneKey]
            else { return .none }
            if let read = payload.readThrough {
                // Maybe another turn has ended since.
                pane.readThrough = max(pane.readThrough, read)
                Self.settleRead(&pane)
                return put(pane)
            }
            pane.unreadDone = payload.unreadDone
            if !payload.unreadDone {
                pane.readThrough = pane.doneRev
                if pane.state == .done {
                    pane.state = .idle
                }
            }
            return put(pane)
        case "pane.meta":
            guard let payload = try? event.payload.decode(AxonPaneMetaEvent.self),
                  var pane = panesByKey[payload.paneKey]
            else { return .none }
            pane.displayName = payload.displayName
            pane.pinned = payload.pinned
            pane.persisted = payload.persisted
            // Not known of a pane that is not from Axon.
            if !payload.windowName.isEmpty { pane.windowName = payload.windowName }
            if !payload.session.isEmpty { pane.session = payload.session }
            if let parent = payload.parentPaneKey {
                pane.parentPaneKey = parent.isEmpty ? nil : parent
            }
            panesByKey[payload.paneKey] = pane
            if !payload.windowName.isEmpty {
                let winKey = "\(pane.hostID):\(pane.windowId)"
                windowsByKey[winKey]?.windowName = payload.windowName
            }
        case "dispatch.status":
            guard let edge = try? event.payload.decode(AxonDispatchEdge.self),
                  !edge.isInternalReply
            else { return .none }
            if let existing = dispatchesByID[edge.dispatchId] {
                dispatchesByID[edge.dispatchId] = existing.merged(with: edge)
            } else {
                dispatchesByID[edge.dispatchId] = edge
            }
        case "window.renamed":
            guard let payload = try? event.payload.decode(AxonWindowRenamedEvent.self) else { return .none }
            let winKey = "\(payload.hostId):\(payload.windowId)"
            windowsByKey[winKey]?.windowName = payload.windowName
            for (k, var pane) in panesByKey where pane.hostID == payload.hostId && pane.windowId == payload.windowId {
                pane.windowName = payload.windowName
                panesByKey[k] = pane
            }
        case "session.renamed":
            guard let payload = try? event.payload.decode(AxonSessionRenamedEvent.self) else { return .none }
            renameSessionLocal(hostID: payload.hostId, sessionID: payload.sessionId, newName: payload.name)
        default:
            return .none
        }
        return .changed
    }

    /// Optimistically or reactively updates a session's display name across `sessionsByKey` and `panesByKey`.
    public mutating func renameSessionLocal(
        hostID: String? = nil,
        sessionID: String,
        newName: String
    ) {
        let match: (key: String, value: AxonSessionSummary)? = {
            if let hostID, !hostID.isEmpty,
               let exact = sessionsByKey.first(where: { $0.value.hostId == hostID && $0.value.sessionId == sessionID })
            {
                return exact
            }
            return sessionsByKey.first(where: { $0.value.sessionId == sessionID })
        }()
        guard let match else { return }
        var updated = match.value
        let oldName = updated.name
        let targetHostID = updated.hostId
        guard oldName != newName else { return }
        sessionsByKey.removeValue(forKey: match.key)
        updated.name = newName
        sessionsByKey["\(targetHostID):\(newName)"] = updated
        for (k, var pane) in panesByKey where pane.hostID == targetHostID && pane.session == oldName {
            pane.session = newName
            panesByKey[k] = pane
        }
    }

    /// Optimistically applies a successful PATCH `/v1/panes/{key}` update locally before WS events arrive.
    public mutating func patchPaneLocal(
        paneKey: String,
        windowName: String? = nil,
        displayName: String? = nil,
        pinned: Bool? = nil,
        persisted: Bool? = nil
    ) {
        guard var pane = panesByKey[paneKey] else { return }
        if let displayName {
            pane.displayName = displayName
        }
        if let windowName {
            pane.windowName = windowName
            let winKey = "\(pane.hostID):\(pane.windowId)"
            windowsByKey[winKey]?.windowName = windowName
            for (k, var sibling) in panesByKey where k != paneKey && sibling.hostID == pane.hostID && sibling.windowId == pane.windowId {
                sibling.windowName = windowName
                panesByKey[k] = sibling
            }
        }
        if let pinned {
            pane.pinned = pinned
        }
        if let persisted {
            pane.persisted = persisted
        }
        panesByKey[paneKey] = pane
    }

    /// Optimistically marks a pane read locally before the WS `pane.read` event arrives.
    public mutating func markPaneRead(paneKey: String) {
        guard var pane = panesByKey[paneKey] else { return }
        pane.unreadDone = false
        pane.readThrough = pane.doneRev
        if pane.state == .done {
            pane.state = .idle
        }
        panesByKey[paneKey] = pane
    }

    public mutating func clearPendingSpawn(paneKey: String) {
        pendingSpawnsByPaneKey.removeValue(forKey: paneKey)
    }

    /// Optimistically inserts a newly created window/session pane returned by HTTP POST.
    /// Does not overwrite an already-present authoritative pane (e.g., WS-before-HTTP race).
    @discardableResult
    public mutating func insertSpawnedWindowLocal(
        hostID: String,
        sessionID: String? = nil,
        sessionName: String? = nil,
        windowName: String? = nil,
        cwd: String? = nil,
        spawned: AxonSpawnedPaneResponse,
        now: Date = Date()
    ) -> AxonPaneSummary? {
        pruneRecentlyExited(now: now)
        if isRecentlyExited(spawned.paneKey, now: now) {
            return nil
        }
        let (resolvedHostID, resolvedPaneID) = Self.splitPaneKey(spawned.paneKey, fallbackHostID: hostID)
        if hostsByID[resolvedHostID] == nil {
            hostOrder.append(resolvedHostID)
            // Keep snapshotComplete false so placeholder host never triggers dead-tab pruning.
            hostsByID[resolvedHostID] = AxonHostSummary(
                id: resolvedHostID,
                label: resolvedHostID,
                online: true,
                snapshotComplete: false
            )
        }

        let trimmedSpawnedSessionID = spawned.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedArgSessionID = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveSessionID = !trimmedSpawnedSessionID.isEmpty ? trimmedSpawnedSessionID : trimmedArgSessionID
        let trimmedArgSessionName = sessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let existingSession: AxonSessionSummary? = {
            if !trimmedArgSessionName.isEmpty, let byName = sessionsByKey["\(resolvedHostID):\(trimmedArgSessionName)"] {
                return byName
            }
            if !effectiveSessionID.isEmpty {
                return sessionsByKey.values.first {
                    $0.hostId == resolvedHostID && $0.sessionId == effectiveSessionID
                }
            }
            return nil
        }()

        let resolvedSessionName = !trimmedArgSessionName.isEmpty ? trimmedArgSessionName : (existingSession?.name ?? "")
        let finalSessionID = !effectiveSessionID.isEmpty ? effectiveSessionID : (existingSession?.sessionId ?? "")

        var sessionSummary: AxonSessionSummary?
        if !resolvedSessionName.isEmpty && !finalSessionID.isEmpty {
            let sKey = "\(resolvedHostID):\(resolvedSessionName)"
            if var updated = existingSession {
                if panesByKey[spawned.paneKey] == nil {
                    updated.windowCount += 1
                }
                updated.sessionId = finalSessionID
                updated.name = resolvedSessionName
                sessionsByKey[sKey] = updated
                sessionSummary = updated
            } else {
                let created = AxonSessionSummary(
                    hostId: resolvedHostID,
                    sessionId: finalSessionID,
                    name: resolvedSessionName,
                    windowCount: 1
                )
                sessionsByKey[sKey] = created
                sessionSummary = created
            }
        }

        if let existing = panesByKey[spawned.paneKey] {
            return existing
        }

        let resolvedWindowID = spawned.windowId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedWindowIndex = panesByKey.values
            .filter { $0.hostID == resolvedHostID && $0.session == resolvedSessionName }
            .map(\.windowIndex)
            .max()
            .map { $0 + 1 } ?? 0
        let trimmedWindowName = windowName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedWindowName = trimmedWindowName.isEmpty ? "shell" : trimmedWindowName
        let resolvedCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedDirName = DiscoveryEngine.dirBasename(resolvedCwd)

        var windowSummary: AxonWindowSummary?
        if !resolvedWindowID.isEmpty {
            let win = AxonWindowSummary(
                hostId: resolvedHostID,
                sessionId: finalSessionID,
                windowId: resolvedWindowID,
                windowIndex: resolvedWindowIndex,
                windowName: resolvedWindowName,
                splitTree: AxonSplitTree(root: .leaf(paneId: resolvedPaneID), focusedPaneId: resolvedPaneID),
                paneRects: [],
                activePaneId: resolvedPaneID
            )
            windowsByKey["\(resolvedHostID):\(resolvedWindowID)"] = win
            windowSummary = win
        }

        let pane = AxonPaneSummary(
            key: spawned.paneKey,
            backend: .native,
            paneId: resolvedPaneID,
            instanceId: spawned.instanceId,
            session: resolvedSessionName,
            windowId: resolvedWindowID,
            windowIndex: resolvedWindowIndex,
            windowName: resolvedWindowName,
            paneIndex: 0,
            windowPaneCount: 1,
            panePid: spawned.childPid ?? 0,
            cwd: resolvedCwd,
            provider: .shell,
            state: .idle,
            displayName: trimmedWindowName,
            dirName: resolvedDirName
        )
        panesByKey[spawned.paneKey] = pane
        pendingSpawnsByPaneKey[spawned.paneKey] = PendingOptimisticSpawn(
            pane: pane,
            session: sessionSummary,
            window: windowSummary,
            insertedAt: now
        )
        return pane
    }

    /// Optimistically inserts a newly split pane returned by HTTP POST and updates the window split tree.
    @discardableResult
    public mutating func insertSpawnedSplitLocal(
        sourcePaneKey: String,
        axis: AxonSplitAxis,
        cwd: String? = nil,
        spawned: AxonSpawnedPaneResponse,
        now: Date = Date()
    ) -> AxonPaneSummary? {
        pruneRecentlyExited(now: now)
        if isRecentlyExited(spawned.paneKey, now: now) {
            return nil
        }
        if let existing = panesByKey[spawned.paneKey] {
            return existing
        }
        let sourcePane = panesByKey[sourcePaneKey]
        let (resolvedHostID, resolvedPaneID) = Self.splitPaneKey(
            spawned.paneKey,
            fallbackHostID: sourcePane?.hostID ?? ""
        )
        guard !resolvedHostID.isEmpty else { return nil }

        if hostsByID[resolvedHostID] == nil {
            hostOrder.append(resolvedHostID)
            hostsByID[resolvedHostID] = AxonHostSummary(
                id: resolvedHostID,
                label: resolvedHostID,
                online: true,
                snapshotComplete: false
            )
        }

        let spawnedWindowID = spawned.windowId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedWindowID = !spawnedWindowID.isEmpty ? spawnedWindowID : (sourcePane?.windowId ?? "")
        let resolvedSessionName = sourcePane?.session ?? ""
        let spawnedSessionID = spawned.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedSessionID = !spawnedSessionID.isEmpty
            ? spawnedSessionID
            : (sessionsByKey["\(resolvedHostID):\(resolvedSessionName)"]?.sessionId
                ?? windowsByKey["\(resolvedHostID):\(resolvedWindowID)"]?.sessionId
                ?? "")
        let resolvedWindowIndex = sourcePane?.windowIndex ?? 0
        let resolvedWindowName = sourcePane?.windowName ?? "shell"
        let trimmedCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedCwd = !trimmedCwd.isEmpty ? trimmedCwd : (sourcePane?.cwd ?? "")
        let resolvedDirName = DiscoveryEngine.dirBasename(resolvedCwd)

        var windowSummary: AxonWindowSummary?
        if !resolvedWindowID.isEmpty {
            let winKey = "\(resolvedHostID):\(resolvedWindowID)"
            var window = windowsByKey[winKey] ?? AxonWindowSummary(
                hostId: resolvedHostID,
                sessionId: resolvedSessionID,
                windowId: resolvedWindowID,
                windowIndex: resolvedWindowIndex,
                windowName: resolvedWindowName,
                splitTree: AxonSplitTree(
                    root: .leaf(paneId: sourcePane?.paneId ?? resolvedPaneID),
                    focusedPaneId: sourcePane?.paneId ?? resolvedPaneID
                ),
                paneRects: [],
                activePaneId: sourcePane?.paneId ?? resolvedPaneID
            )
            if !window.splitTree.paneIDs.contains(resolvedPaneID) {
                let targetLeaf = sourcePane?.paneId ?? window.activePaneId
                let result = window.splitTree.root.splitting(
                    paneID: targetLeaf,
                    newPaneID: resolvedPaneID,
                    axis: axis
                )
                if result.didSplit {
                    window.splitTree = AxonSplitTree(root: result.node, focusedPaneId: resolvedPaneID)
                    window.activePaneId = resolvedPaneID
                }
            }
            windowsByKey[winKey] = window
            windowSummary = window
        }

        let paneCount = UInt32(max(2, windowSummary?.splitTree.paneIDs.count ?? 2))
        if !resolvedWindowID.isEmpty {
            for (k, var sibling) in panesByKey where sibling.hostID == resolvedHostID && sibling.windowId == resolvedWindowID {
                sibling.windowPaneCount = paneCount
                panesByKey[k] = sibling
            }
        }

        let pane = AxonPaneSummary(
            key: spawned.paneKey,
            backend: .native,
            paneId: resolvedPaneID,
            instanceId: spawned.instanceId,
            session: resolvedSessionName,
            windowId: resolvedWindowID,
            windowIndex: resolvedWindowIndex,
            windowName: resolvedWindowName,
            paneIndex: paneCount - 1,
            windowPaneCount: paneCount,
            panePid: spawned.childPid ?? 0,
            cwd: resolvedCwd,
            provider: .shell,
            state: .idle,
            displayName: "",
            dirName: resolvedDirName
        )
        panesByKey[spawned.paneKey] = pane
        pendingSpawnsByPaneKey[spawned.paneKey] = PendingOptimisticSpawn(
            pane: pane,
            session: sessionsByKey["\(resolvedHostID):\(resolvedSessionName)"],
            window: windowSummary,
            insertedAt: now
        )
        return pane
    }

    public func makeSnapshots() -> [HostSnapshot] {
        var panesByHost: [String: [AxonPaneSummary]] = [:]
        for pane in panesByKey.values {
            panesByHost[pane.hostID, default: []].append(pane)
        }

        var result: [HostSnapshot] = []
        result.reserveCapacity(hostOrder.count)

        for hostID in hostOrder {
            guard let host = hostsByID[hostID] else { continue }
            let hostLabel = host.label.isEmpty ? host.id : host.label
            let hostConfig = HostConfig(
                id: host.id,
                label: hostLabel,
                local: false,
                ssh: "",
                transport: NekoxConfig.defaultTransport,
                tmuxBin: "",
                controlMode: false
            )
            let items = (panesByHost[hostID] ?? [])
                .sorted { lhs, rhs in
                    if lhs.session != rhs.session { return lhs.session < rhs.session }
                    if lhs.windowIndex != rhs.windowIndex { return lhs.windowIndex < rhs.windowIndex }
                    if lhs.paneIndex != rhs.paneIndex { return lhs.paneIndex < rhs.paneIndex }
                    return lhs.paneId < rhs.paneId
                }
                .map { pane in
                    // Two sessions can have the same name, so the window knows better.
                    let window = windowsByKey["\(host.id):\(pane.windowId)"]?.sessionId ?? ""
                    let sessionID = window.isEmpty ? sessionsByKey["\(host.id):\(pane.session)"]?.sessionId ?? "" : window
                    return pane.toAgentItem(hostLabel: hostLabel, sessionID: sessionID)
                }

            // Treat incomplete snapshots identically to offline so tabs are preserved.
            result.append(HostSnapshot(
                host: hostConfig,
                online: host.isTrustworthyOnline,
                error: host.error,
                items: items
            ))
        }
        return result
    }
}

// MARK: - Cross-Node Global Search (/v1/search)

public enum AxonSearchScope: String, CaseIterable, Identifiable, Codable, Sendable, Equatable, Hashable {
    case all
    case screen
    case timeline
    case meta

    public var id: String { rawValue }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .all: L10n.s("全部", "All")
        case .screen: L10n.s("屏幕", "Screen")
        case .timeline: L10n.s("对话", "Chat")
        case .meta: L10n.s("元数据", "Meta")
        }
    }
}

public enum AxonSearchHitKind: String, Codable, Sendable, Equatable, Hashable {
    case meta
    case screen
    case timeline

    @MainActor
    public var badgeTitle: String {
        switch self {
        case .meta: L10n.s("元数据", "Meta")
        case .screen: L10n.s("屏幕", "Screen")
        case .timeline: L10n.s("对话", "Chat")
        }
    }
}

public struct AxonSearchQuery: Sendable, Equatable {
    public var q: String
    public var scope: AxonSearchScope
    public var host: String?
    public var regex: Bool
    public var caseSensitive: Bool
    public var context: Int
    public var limit: Int
    public var includeClosed: Bool

    public init(
        q: String,
        scope: AxonSearchScope = .all,
        host: String? = nil,
        regex: Bool = false,
        caseSensitive: Bool = false,
        context: Int = 1,
        limit: Int = 50,
        includeClosed: Bool = false
    ) {
        self.q = q
        self.scope = scope
        self.host = host
        self.regex = regex
        self.caseSensitive = caseSensitive
        self.context = context
        self.limit = limit
        self.includeClosed = includeClosed
    }
}

public struct AxonSearchHit: Codable, Sendable, Equatable, Identifiable {
    public var kind: AxonSearchHitKind
    public var hostId: String
    public var paneKey: String?
    public var sessionId: String
    public var workspaceSession: String
    public var windowName: String
    public var displayName: String
    public var cwd: String
    public var active: Bool
    public var lineNumber: Int
    public var snippet: String
    /// Half-open UTF-8 byte range `[matchStart, matchEnd)` inside `snippet`.
    public var matchStart: Int
    public var matchEnd: Int
    public var before: [String]
    public var after: [String]
    public var itemId: String
    public var itemType: String
    public var timestamp: String?

    public var id: String {
        "\(kind.rawValue)|\(hostId)|\(paneKey ?? "")|\(sessionId)|\(lineNumber)|\(itemId)|\(matchStart)-\(matchEnd)|\(snippet)"
    }

    public var primaryTitle: String {
        if !displayName.isEmpty { return displayName }
        if !windowName.isEmpty { return windowName }
        if !workspaceSession.isEmpty { return workspaceSession }
        if let paneKey, !paneKey.isEmpty { return paneKey }
        return hostId
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case hostId
        case paneKey
        case sessionId
        case workspaceSession
        case windowName
        case displayName
        case cwd
        case active
        case lineNumber
        case snippet
        case matchStart
        case matchEnd
        case before
        case after
        case itemId
        case itemType
        case timestamp
    }

    public init(
        kind: AxonSearchHitKind,
        hostId: String,
        paneKey: String? = nil,
        sessionId: String = "",
        workspaceSession: String = "",
        windowName: String = "",
        displayName: String = "",
        cwd: String = "",
        active: Bool = true,
        lineNumber: Int = 0,
        snippet: String = "",
        matchStart: Int = 0,
        matchEnd: Int = 0,
        before: [String] = [],
        after: [String] = [],
        itemId: String = "",
        itemType: String = "",
        timestamp: String? = nil
    ) {
        self.kind = kind
        self.hostId = hostId
        self.paneKey = paneKey
        self.sessionId = sessionId
        self.workspaceSession = workspaceSession
        self.windowName = windowName
        self.displayName = displayName
        self.cwd = cwd
        self.active = active
        self.lineNumber = lineNumber
        self.snippet = snippet
        self.matchStart = matchStart
        self.matchEnd = matchEnd
        self.before = before
        self.after = after
        self.itemId = itemId
        self.itemType = itemType
        self.timestamp = timestamp
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try c.decodeIfPresent(AxonSearchHitKind.self, forKey: .kind) ?? .meta
        self.hostId = try c.decodeIfPresent(String.self, forKey: .hostId) ?? ""
        self.paneKey = try c.decodeIfPresent(String.self, forKey: .paneKey)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.workspaceSession = try c.decodeIfPresent(String.self, forKey: .workspaceSession) ?? ""
        self.windowName = try c.decodeIfPresent(String.self, forKey: .windowName) ?? ""
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        self.active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        self.lineNumber = try c.decodeIfPresent(Int.self, forKey: .lineNumber) ?? 0
        self.snippet = try c.decodeIfPresent(String.self, forKey: .snippet) ?? ""
        self.matchStart = try c.decodeIfPresent(Int.self, forKey: .matchStart) ?? 0
        self.matchEnd = try c.decodeIfPresent(Int.self, forKey: .matchEnd) ?? 0
        self.before = try c.decodeIfPresent([String].self, forKey: .before) ?? []
        self.after = try c.decodeIfPresent([String].self, forKey: .after) ?? []
        self.itemId = try c.decodeIfPresent(String.self, forKey: .itemId) ?? ""
        self.itemType = try c.decodeIfPresent(String.self, forKey: .itemType) ?? ""
        self.timestamp = try c.decodeIfPresent(String.self, forKey: .timestamp)
    }
}

public struct AxonSearchHostStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: String { hostId }
    public var hostId: String
    public var online: Bool
    public var truncated: Bool
    public var error: String

    private enum CodingKeys: String, CodingKey {
        case hostId
        case online
        case truncated
        case error
    }

    public init(hostId: String, online: Bool, truncated: Bool = false, error: String = "") {
        self.hostId = hostId
        self.online = online
        self.truncated = truncated
        self.error = error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hostId = try c.decodeIfPresent(String.self, forKey: .hostId) ?? ""
        self.online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        self.truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        self.error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

public struct AxonSearchResponse: Codable, Sendable, Equatable {
    public var query: String
    public var hits: [AxonSearchHit]
    public var truncated: Bool
    public var hosts: [AxonSearchHostStatus]

    private enum CodingKeys: String, CodingKey {
        case query
        case hits
        case truncated
        case hosts
    }

    public init(
        query: String = "",
        hits: [AxonSearchHit] = [],
        truncated: Bool = false,
        hosts: [AxonSearchHostStatus] = []
    ) {
        self.query = query
        self.hits = hits
        self.truncated = truncated
        self.hosts = hosts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        self.hits = try c.decodeIfPresent([AxonSearchHit].self, forKey: .hits) ?? []
        self.truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        self.hosts = try c.decodeIfPresent([AxonSearchHostStatus].self, forKey: .hosts) ?? []
    }
}

public struct AxonSnippetParts: Sendable, Equatable {
    public let prefix: String
    public let match: String
    public let suffix: String

    public init(prefix: String, match: String, suffix: String) {
        self.prefix = prefix
        self.match = match
        self.suffix = suffix
    }
}

public enum AxonSearchHighlighter: Sendable {
    /// Splits `snippet` using a half-open UTF-8 byte range `[matchStart, matchEnd)`.
    /// Safely clamps out-of-bounds or mid-codepoint offsets and leaves empty ranges unhighlighted.
    public static func splitUTF8ByteRange(
        in snippet: String,
        matchStart: Int,
        matchEnd: Int
    ) -> AxonSnippetParts {
        let utf8 = snippet.utf8
        let total = utf8.count
        let clampedStart = min(max(matchStart, 0), total)
        let clampedEnd = min(max(matchEnd, 0), total)
        guard clampedStart < clampedEnd else {
            return AxonSnippetParts(prefix: snippet, match: "", suffix: "")
        }

        let rawStart = utf8.index(utf8.startIndex, offsetBy: clampedStart)
        let rawEnd = utf8.index(utf8.startIndex, offsetBy: clampedEnd)
        if let startIdx = String.Index(rawStart, within: snippet),
           let endIdx = String.Index(rawEnd, within: snippet),
           startIdx < endIdx
        {
            return AxonSnippetParts(
                prefix: String(snippet[..<startIdx]),
                match: String(snippet[startIdx..<endIdx]),
                suffix: String(snippet[endIdx...])
            )
        }

        // Defensive fallback for malformed mid-UTF-8-sequence byte offsets.
        var byteOffset = 0
        var startIdx = snippet.startIndex
        var endIdx = snippet.endIndex
        var foundStart = false
        for idx in snippet.indices {
            let nextIdx = snippet.index(after: idx)
            let charByteCount = snippet[idx..<nextIdx].utf8.count
            let charEndOffset = byteOffset + charByteCount
            if !foundStart && charEndOffset > clampedStart {
                startIdx = idx
                foundStart = true
            }
            if charEndOffset >= clampedEnd {
                endIdx = nextIdx
                break
            }
            byteOffset = charEndOffset
        }
        guard foundStart, startIdx < endIdx else {
            return AxonSnippetParts(prefix: snippet, match: "", suffix: "")
        }
        return AxonSnippetParts(
            prefix: String(snippet[..<startIdx]),
            match: String(snippet[startIdx..<endIdx]),
            suffix: String(snippet[endIdx...])
        )
    }
}

// MARK: - Cross-Node Session History & One-Click Resume (/v1/history/sessions)

public enum AxonHistoryProvider: String, CaseIterable, Identifiable, Codable, Sendable, Equatable, Hashable {
    case claude
    case codex
    case agy
    case pi
    case opencode

    public var id: String { rawValue }

    public static var filterCases: [AxonHistoryProvider] {
        [.claude, .codex, .agy, .pi]
    }

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "Agy"
        case .pi: "Pi"
        case .opencode: "OpenCode"
        }
    }

    public var resumePrefix: String {
        switch self {
        case .claude: "claude --resume"
        case .codex: "codex resume"
        case .agy: "agy --resume"
        case .pi: "pi --session"
        case .opencode: "opencode --session"
        }
    }

    public init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try single.decode(String.self)).lowercased()
        guard let matched = AxonHistoryProvider(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: single,
                debugDescription: "unknown history provider: \(raw)"
            )
        }
        self = matched
    }
}

public struct AxonHistoryMessage: Codable, Sendable, Equatable {
    public var role: String
    public var text: String
    public var timestamp: String?

    private enum CodingKeys: String, CodingKey {
        case role
        case text
        case timestamp
    }

    public init(role: String, text: String, timestamp: String? = nil) {
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try c.decodeIfPresent(String.self, forKey: .role) ?? "assistant"
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.timestamp = try c.decodeIfPresent(String.self, forKey: .timestamp)
    }
}

public struct AxonHistorySession: Codable, Sendable, Equatable, Identifiable {
    public var hostId: String
    public var provider: AxonHistoryProvider
    public var nativeSessionId: String
    public var cwd: String
    public var title: String
    public var updatedAt: String
    public var resumeCommand: String
    public var activePaneKey: String?
    public var lastMessages: [AxonHistoryMessage]
    public var matchSnippet: String
    /// Half-open UTF-8 byte range `[matchStart, matchEnd)` inside `matchSnippet`.
    public var matchStart: Int
    public var matchEnd: Int

    public var id: String {
        "\(hostId):\(provider.rawValue):\(nativeSessionId)"
    }

    public var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let base = DiscoveryEngine.dirBasename(cwd)
        if !base.isEmpty { return base }
        return nativeSessionId
    }

    private enum CodingKeys: String, CodingKey {
        case hostId
        case provider
        case nativeSessionId
        case cwd
        case title
        case updatedAt
        case resumeCommand
        case activePaneKey
        case lastMessages
        case matchSnippet
        case matchStart
        case matchEnd
    }

    public init(
        hostId: String,
        provider: AxonHistoryProvider,
        nativeSessionId: String,
        cwd: String = "",
        title: String = "",
        updatedAt: String = "",
        resumeCommand: String = "",
        activePaneKey: String? = nil,
        lastMessages: [AxonHistoryMessage] = [],
        matchSnippet: String = "",
        matchStart: Int = 0,
        matchEnd: Int = 0
    ) {
        self.hostId = hostId
        self.provider = provider
        self.nativeSessionId = nativeSessionId
        self.cwd = cwd
        self.title = title
        self.updatedAt = updatedAt
        self.resumeCommand = resumeCommand
        self.activePaneKey = activePaneKey
        self.lastMessages = lastMessages
        self.matchSnippet = matchSnippet
        self.matchStart = matchStart
        self.matchEnd = matchEnd
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hostId = try c.decodeIfPresent(String.self, forKey: .hostId) ?? ""
        self.provider = try c.decode(AxonHistoryProvider.self, forKey: .provider)
        self.nativeSessionId = try c.decodeIfPresent(String.self, forKey: .nativeSessionId) ?? ""
        self.cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        self.resumeCommand = try c.decodeIfPresent(String.self, forKey: .resumeCommand) ?? ""
        self.activePaneKey = try c.decodeIfPresent(String.self, forKey: .activePaneKey)
        self.lastMessages = try c.decodeIfPresent([AxonHistoryMessage].self, forKey: .lastMessages) ?? []
        self.matchSnippet = try c.decodeIfPresent(String.self, forKey: .matchSnippet) ?? ""
        self.matchStart = try c.decodeIfPresent(Int.self, forKey: .matchStart) ?? 0
        self.matchEnd = try c.decodeIfPresent(Int.self, forKey: .matchEnd) ?? 0
    }
}

public struct AxonHistorySessionsQuery: Sendable, Equatable {
    public var q: String
    public var provider: AxonHistoryProvider?
    public var host: String?
    public var limit: Int
    public var tail: Int

    public init(
        q: String = "",
        provider: AxonHistoryProvider? = nil,
        host: String? = nil,
        limit: Int = 20,
        tail: Int = 4
    ) {
        self.q = q
        self.provider = provider
        self.host = host
        self.limit = limit
        self.tail = tail
    }
}

public struct AxonHistorySessionsResponse: Codable, Sendable, Equatable {
    public var query: String
    public var sessions: [AxonHistorySession]
    public var truncated: Bool
    public var hosts: [AxonSearchHostStatus]

    private enum CodingKeys: String, CodingKey {
        case query
        case sessions
        case truncated
        case hosts
    }

    public init(
        query: String = "",
        sessions: [AxonHistorySession] = [],
        truncated: Bool = false,
        hosts: [AxonSearchHostStatus] = []
    ) {
        self.query = query
        self.sessions = sessions
        self.truncated = truncated
        self.hosts = hosts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        self.sessions = try c.decodeIfPresent([AxonHistorySession].self, forKey: .sessions) ?? []
        self.truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        self.hosts = try c.decodeIfPresent([AxonSearchHostStatus].self, forKey: .hosts) ?? []
    }
}

public enum AxonHistoryResumeValidator: Sendable {
    private static let maxEnvPathBytes = 4096

    public static func configDirEnvKeys(for provider: AxonHistoryProvider) -> [String] {
        switch provider {
        case .claude: ["CLAUDE_CONFIG_DIR"]
        case .codex: ["CODEX_HOME"]
        case .pi: ["PI_CODING_AGENT_DIR", "PI_CODING_AGENT_SESSION_DIR"]
        case .opencode: ["XDG_CONFIG_HOME"]
        case .agy: []
        }
    }

    public static func isValidNativeSessionID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard (1 ... 128).contains(bytes.count) else { return false }
        guard isASCIIAlphanumeric(bytes[0]) else { return false }
        // Check for ".." strictly on UTF-8 bytes.
        if bytes.count >= 2 {
            for i in 0 ..< (bytes.count - 1) where bytes[i] == 0x2E && bytes[i + 1] == 0x2E {
                return false
            }
        }
        // Check for case-insensitive ".jsonl" suffix strictly on ASCII bytes.
        if bytes.count >= 6 {
            let tail = bytes[(bytes.count - 6)...].map(asciiLower)
            if tail == [0x2E, 0x6A, 0x73, 0x6F, 0x6E, 0x6C] {
                return false
            }
        }
        for b in bytes {
            let allowed = isASCIIAlphanumeric(b) || b == 0x2E || b == 0x5F || b == 0x2D // '.', '_', '-'
            if !allowed { return false }
        }
        return true
    }

    public static func expectedResumeCommand(
        provider: AxonHistoryProvider,
        nativeSessionId: String
    ) -> String? {
        guard isValidNativeSessionID(nativeSessionId) else { return nil }
        return "\(provider.resumePrefix) \(nativeSessionId)"
    }

    /// Validates a history `resumeCommand` strictly at the UTF-8 byte level
    /// (avoiding `Character` grapheme-cluster coalescing and Unicode-equivalent `String ==`).
    public static func isValidResumeCommand(for session: AxonHistorySession) -> Bool {
        guard let baseStr = expectedResumeCommand(
            provider: session.provider,
            nativeSessionId: session.nativeSessionId
        ) else {
            return false
        }
        let cmdBytes = Array(session.resumeCommand.utf8)
        let baseBytes = Array(baseStr.utf8)
        if cmdBytes == baseBytes {
            return true
        }
        let allowedKeys = configDirEnvKeys(for: session.provider).map { Array($0.utf8) }
        guard !allowedKeys.isEmpty else {
            return false
        }

        var pos = 0
        var seenKeys: Set<[UInt8]> = []
        var envPairs: [([UInt8], [UInt8])] = []

        while pos < cmdBytes.count {
            if cmdBytes[pos...].elementsEqual(baseBytes) {
                break
            }
            guard let eqIdx = cmdBytes[pos...].firstIndex(of: 0x3D) else { // '='
                return false
            }
            let keyBytes = Array(cmdBytes[pos ..< eqIdx])
            guard allowedKeys.contains(keyBytes), !seenKeys.contains(keyBytes) else {
                return false
            }

            var valPos = eqIdx + 1
            guard valPos < cmdBytes.count else { return false }
            let decoded: [UInt8]

            if cmdBytes[valPos] == 0x27 { // '\''
                valPos += 1
                var buf: [UInt8] = []
                var closed = false
                while let closeIdx = cmdBytes[valPos...].firstIndex(of: 0x27) {
                    buf.append(contentsOf: cmdBytes[valPos ..< closeIdx])
                    if closeIdx + 3 < cmdBytes.count,
                       cmdBytes[closeIdx + 1] == 0x5C, // '\\'
                       cmdBytes[closeIdx + 2] == 0x27, // '\''
                       cmdBytes[closeIdx + 3] == 0x27  // '\''
                    {
                        buf.append(0x27)
                        valPos = closeIdx + 4
                    } else {
                        valPos = closeIdx + 1
                        closed = true
                        break
                    }
                }
                guard closed else { return false }
                decoded = buf
            } else {
                let endIdx = cmdBytes[valPos...].firstIndex(of: 0x20) ?? cmdBytes.count // ' '
                let bare = Array(cmdBytes[valPos ..< endIdx])
                guard isBareSafePathBytes(bare) else { return false }
                decoded = bare
                valPos = endIdx
            }

            guard isValidAbsEnvPathBytes(decoded) else { return false }
            seenKeys.insert(keyBytes)
            envPairs.append((keyBytes, decoded))

            guard valPos < cmdBytes.count, cmdBytes[valPos] == 0x20 else { return false } // ' '
            pos = valPos + 1
        }

        guard !envPairs.isEmpty, cmdBytes[pos...].elementsEqual(baseBytes) else {
            return false
        }
        guard let canonical = formatResumeCommandBytes(
            provider: session.provider,
            nativeSessionId: session.nativeSessionId,
            env: envPairs
        ) else {
            return false
        }
        return canonical == cmdBytes
    }

    private static func formatResumeCommandBytes(
        provider: AxonHistoryProvider,
        nativeSessionId: String,
        env: [([UInt8], [UInt8])]
    ) -> [UInt8]? {
        guard let baseStr = expectedResumeCommand(
            provider: provider,
            nativeSessionId: nativeSessionId
        ) else {
            return nil
        }
        let allowedKeys = configDirEnvKeys(for: provider).map { Array($0.utf8) }
        var seen: Set<[UInt8]> = []
        for (k, v) in env {
            guard allowedKeys.contains(k), !seen.contains(k), isValidAbsEnvPathBytes(v) else {
                return nil
            }
            seen.insert(k)
        }
        let sorted = env.sorted { $0.0.lexicographicallyPrecedes($1.0) }
        var out: [UInt8] = []
        for (k, v) in sorted {
            out.append(contentsOf: k)
            out.append(0x3D) // '='
            out.append(contentsOf: shellQuoteEnvValueBytes(v))
            out.append(0x20) // ' '
        }
        out.append(contentsOf: baseStr.utf8)
        return out
    }

    private static func isBareSafePathBytes(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty, bytes[0] == 0x2F else { return false } // '/'
        for b in bytes {
            let safe = isASCIIAlphanumeric(b)
                || b == 0x2F // '/'
                || b == 0x5F // '_'
                || b == 0x2D // '-'
                || b == 0x2E // '.'
                || b == 0x2B // '+'
                || b == 0x40 // '@'
                || b == 0x3A // ':'
            if !safe { return false }
        }
        return true
    }

    private static func isValidAbsEnvPathBytes(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty, bytes.count <= maxEnvPathBytes, bytes[0] == 0x2F else {
            return false
        }
        guard let decoded = String(bytes: bytes, encoding: .utf8) else {
            return false
        }
        return !decoded.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func shellQuoteEnvValueBytes(_ value: [UInt8]) -> [UInt8] {
        if isBareSafePathBytes(value) {
            return value
        }
        var out: [UInt8] = []
        out.reserveCapacity(value.count + 2)
        out.append(0x27) // '\''
        for b in value {
            if b == 0x27 {
                out.append(contentsOf: [0x27, 0x5C, 0x27, 0x27]) // '\''
            } else {
                out.append(b)
            }
        }
        out.append(0x27) // '\''
        return out
    }

    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b + 0x20) : b
    }

    private static func isASCIIAlphanumeric(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39)
            || (b >= 0x41 && b <= 0x5A)
            || (b >= 0x61 && b <= 0x7A)
    }
}

// MARK: - Desktop Presence Lease (POST/GET /v1/presence)

public struct AxonPresenceRequest: Codable, Sendable, Equatable {
    public var clientId: String
    public var client: String
    public var hostId: String
    public var active: Bool
    public var idleSec: Int
    public var ttlSec: Int

    public init(
        clientId: String,
        client: String = "nekox-macos",
        hostId: String,
        active: Bool,
        idleSec: Int,
        ttlSec: Int = 45
    ) {
        self.clientId = clientId
        self.client = client
        self.hostId = hostId
        self.active = active
        self.idleSec = max(0, idleSec)
        self.ttlSec = min(max(ttlSec, 10), 120)
    }
}

public struct AxonPresenceResponse: Codable, Sendable, Equatable {
    public var desktopActive: Bool
    public var activeClients: Int
    public var expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case desktopActive, activeClients, expiresAt
    }

    public init(desktopActive: Bool, activeClients: Int = 0, expiresAt: String? = nil) {
        self.desktopActive = desktopActive
        self.activeClients = activeClients
        self.expiresAt = expiresAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.desktopActive = try c.decodeIfPresent(Bool.self, forKey: .desktopActive) ?? false
        self.activeClients = try c.decodeIfPresent(Int.self, forKey: .activeClients) ?? 0
        self.expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
    }
}
