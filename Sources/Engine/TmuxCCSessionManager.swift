import Foundation

public struct CCSessionKey: Hashable, Sendable {
    public let hostID: String
    public let session: String

    public init(hostID: String, session: String) {
        self.hostID = hostID
        self.session = session
    }
}

/// Shares one `TmuxCCConnection` per `(hostID, session)` across all subscribed panes,
/// caches per-host `tmux -V` probes, and closes idle connections cleanly.
public actor TmuxCCSessionManager {
    private let controlDir: String
    private let scriptRunner: any ScriptRunning
    private let probeTimeout: TimeInterval

    private var connections: [CCSessionKey: TmuxCCConnection] = [:]
    private var inFlightConnects: [CCSessionKey: Task<TmuxCCConnection, Error>] = [:]
    private var versionCache: [String: (major: Int, minor: Int)?] = [:]
    private var onStructureEvent: (@Sendable () -> Void)?
    private var isShuttingDown = false

    public init(
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        scriptRunner: any ScriptRunning = ShellRunner(),
        probeTimeout: TimeInterval = 3.0,
        onStructureEvent: (@Sendable () -> Void)? = nil
    ) {
        self.controlDir = controlDir
        self.scriptRunner = scriptRunner
        self.probeTimeout = max(0.5, probeTimeout)
        self.onStructureEvent = onStructureEvent
    }

    public var activeConnectionCount: Int {
        connections.count
    }

    public func connection(for key: CCSessionKey) -> TmuxCCConnection? {
        connections[key]
    }

    public func setOnStructureEvent(_ handler: (@Sendable () -> Void)?) async {
        onStructureEvent = handler
        for conn in connections.values {
            await conn.setOnStructureEvent(handler)
        }
    }

    /// Probes and caches the host's `tmux -V` version. Transient SSH/timeout errors
    /// are NOT cached so recovery on the next attempt still works.
    public func probeTmuxVersion(for host: HostConfig) async -> (major: Int, minor: Int)? {
        if let cached = versionCache[host.id] {
            return cached
        }
        let script = DiscoveryScripts.buildTmuxVersionScript(tmuxBin: host.effectiveTmuxBin)
        do {
            let result = try await scriptRunner.runScript(
                host: host,
                controlDir: controlDir,
                script: script,
                timeout: probeTimeout
            )
            let parsed = ShellRunner.parseTmuxVersion(result.stdout)
            versionCache[host.id] = parsed
            return parsed
        } catch {
            return nil
        }
    }

    public func cachedTmuxVersion(for hostID: String) -> (major: Int, minor: Int)?? {
        versionCache[hostID]
    }

    public func shouldUseControlMode(for host: HostConfig) async -> Bool {
        guard host.effectiveControlMode else { return false }
        let version = await probeTmuxVersion(for: host)
        return ShellRunner.supportsControlMode(version: version)
    }

    public func acquireConnection(host: HostConfig, session: String) async throws -> TmuxCCConnection {
        guard !isShuttingDown else {
            throw TmuxCCError.disconnected
        }
        let key = CCSessionKey(hostID: host.id, session: session)
        if let existing = connections[key] {
            let existingState = await existing.state
            if existingState == .connected || existingState == .reconnecting {
                return existing
            }
            await existing.disconnect()
            connections.removeValue(forKey: key)
        }

        if let pending = inFlightConnects[key] {
            return try await pending.value
        }

        let dir = controlDir
        let structureHandler = onStructureEvent
        let task = Task<TmuxCCConnection, Error> {
            let conn = TmuxCCConnection(
                host: host,
                session: session,
                controlDir: dir,
                onStructureEvent: structureHandler
            )
            try await conn.connect()
            return conn
        }
        inFlightConnects[key] = task

        do {
            let conn = try await task.value
            inFlightConnects.removeValue(forKey: key)
            if isShuttingDown {
                await conn.disconnect()
                throw TmuxCCError.disconnected
            }
            connections[key] = conn
            return conn
        } catch {
            inFlightConnects.removeValue(forKey: key)
            throw error
        }
    }

    public func releaseUnusedConnectionIfEmpty(for key: CCSessionKey, connection: TmuxCCConnection) async {
        guard connections[key] === connection else { return }
        if await connection.subscriberCount == 0 {
            connections.removeValue(forKey: key)
            await connection.disconnect()
        }
    }

    public func releaseSubscriber(for key: CCSessionKey, token: PaneSubscriptionToken) async {
        guard let conn = connections[key] else { return }
        let remaining = await conn.unsubscribe(token)
        if remaining == 0 {
            connections.removeValue(forKey: key)
            await conn.disconnect()
        }
    }

    public func shutdown() async {
        isShuttingDown = true
        let pendingTasks = Array(inFlightConnects.values)
        inFlightConnects.removeAll()
        for task in pendingTasks {
            task.cancel()
        }

        let activeConnections = Array(connections.values)
        connections.removeAll()
        for conn in activeConnections {
            await conn.disconnect()
        }
        isShuttingDown = false
    }
}
