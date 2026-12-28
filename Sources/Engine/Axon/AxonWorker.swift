import Foundation

/// An agent that axon runs without a window: one process per task, for one document.
public struct AxonWorker: Decodable, Sendable, Equatable {
    public var workerKey: String
    public var name: String
    public var provider: String
    public var cwd: String
    /// `starting`, `running`, `idle_cold`, `waiting_lead`, `failed`, `stopped` or `promoted`.
    public var state: String
    public var queued: Int
    public var parentPaneKey: String?
    public var lastError: String?

    public init(
        workerKey: String, name: String = "", provider: String = "claude", cwd: String = "", state: String = "running",
        queued: Int = 0, parentPaneKey: String? = nil, lastError: String? = nil
    ) {
        self.workerKey = workerKey
        self.name = name
        self.provider = provider
        self.cwd = cwd
        self.state = state
        self.queued = queued
        self.parentPaneKey = parentPaneKey
        self.lastError = lastError
    }

    public var hostID: String { String(workerKey.prefix { $0 != ":" }) }
    public var isWorking: Bool { ["starting", "running"].contains(state) || (queued > 0 && isListed) }
    /// Its last turn ended as it should and nothing is left to do. A new dispatch wakes it.
    public var isFinished: Bool { state == "idle_cold" && !isWorking }
    /// A stopped one is like a closed window.
    public var isListed: Bool { !["stopped", "promoted"].contains(state) }

    public func toAgentItem() -> AgentItem {
        let directory = DiscoveryEngine.dirBasename(cwd)
        return AgentItem(
            key: workerKey,
            pane: PaneInfo(
                hostID: hostID,
                hostLabel: hostID,
                paneID: String(workerKey.dropFirst(hostID.count + 1)),
                session: "",
                windowIndex: 0,
                windowName: name,
                paneIndex: 0,
                cwd: cwd,
                backendKind: .native
            ),
            provider: AgentProvider(rawValue: provider) ?? .claude,
            // Its questions go to the agent that started it, so it never waits for the user.
            state: isWorking ? .running : .idle,
            displayName: name.isEmpty ? directory : name,
            dirName: directory,
            summary: lastError ?? "",
            parentPaneKey: parentPaneKey
        )
    }
}

struct AxonWorkersResponse: Decodable, Sendable {
    var workers: [AxonWorker]
    /// Hosts that did not answer in time.
    var missing: [String]?
}
