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
    private var inFlightConnects: [CCSessionKey: (id: UUID, task: Task<TmuxCCConnection, Error>)] = [:]
    private var pendingHoldCounts: [ObjectIdentifier: Int] = [:]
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
        let key = CCSessionKey(hostID: host.id, session: session)
        while true {
            guard !isShuttingDown else {
                throw TmuxCCError.disconnected
            }
            if let existing = connections[key] {
                let id = ObjectIdentifier(existing)
                pendingHoldCounts[id, default: 0] += 1
                let existingState = await existing.state
                if !isShuttingDown,
                   connections[key] === existing,
                   (existingState == .connected || existingState == .reconnecting)
                {
                    return existing
                }
                decrementPendingHold(for: id)
                if isShuttingDown {
                    throw TmuxCCError.disconnected
                }
                // Progress guarantee: a disconnected entry is unconditionally evicted regardless of stale holds.
                if connections[key] === existing && existingState == .disconnected {
                    connections.removeValue(forKey: key)
                    pendingHoldCounts.removeValue(forKey: id)
                    await existing.disconnect()
                }
                continue
            }

            if let pending = inFlightConnects[key] {
                let conn = try await pending.task.value
                // Idempotently clear in-flight entry and register connection so whichever waiter wakes first succeeds.
                if inFlightConnects[key]?.id == pending.id {
                    inFlightConnects.removeValue(forKey: key)
                    if !isShuttingDown && connections[key] == nil {
                        connections[key] = conn
                    }
                }
                if isShuttingDown {
                    if connections[key] === conn {
                        connections.removeValue(forKey: key)
                    }
                    await conn.disconnect()
                    throw TmuxCCError.disconnected
                }
                if connections[key] === conn {
                    pendingHoldCounts[ObjectIdentifier(conn), default: 0] += 1
                    return conn
                }
                // Progress guarantee: `pending.id` has already been removed from `inFlightConnects`.
                continue
            }

            let dir = controlDir
            let structureHandler = onStructureEvent
            let taskID = UUID()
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
            inFlightConnects[key] = (id: taskID, task: task)

            do {
                let conn = try await task.value
                if inFlightConnects[key]?.id == taskID {
                    inFlightConnects.removeValue(forKey: key)
                    if !isShuttingDown && connections[key] == nil {
                        connections[key] = conn
                    }
                }
                if isShuttingDown {
                    if connections[key] === conn {
                        connections.removeValue(forKey: key)
                    }
                    await conn.disconnect()
                    throw TmuxCCError.disconnected
                }
                if connections[key] === conn {
                    pendingHoldCounts[ObjectIdentifier(conn), default: 0] += 1
                    return conn
                }
                // Progress guarantee: `taskID` has already been removed and replaced in `connections[key]`.
                continue
            } catch {
                if inFlightConnects[key]?.id == taskID {
                    inFlightConnects.removeValue(forKey: key)
                }
                throw error
            }
        }
    }

    public func retainConnection(for key: CCSessionKey, connection: TmuxCCConnection) -> Bool {
        guard !isShuttingDown, connections[key] === connection else { return false }
        pendingHoldCounts[ObjectIdentifier(connection), default: 0] += 1
        return true
    }

    private func decrementPendingHold(for id: ObjectIdentifier) {
        if let current = pendingHoldCounts[id] {
            if current <= 1 {
                pendingHoldCounts.removeValue(forKey: id)
            } else {
                pendingHoldCounts[id] = current - 1
            }
        }
    }

    public func finishAcquire(for key: CCSessionKey, connection: TmuxCCConnection, subscribed: Bool) async {
        decrementPendingHold(for: ObjectIdentifier(connection))
        if !subscribed {
            await disconnectIfIdle(for: key, connection: connection)
        }
    }

    public func releaseUnusedConnectionIfEmpty(for key: CCSessionKey, connection: TmuxCCConnection) async {
        await finishAcquire(for: key, connection: connection, subscribed: false)
    }

    public func releaseSubscriber(for key: CCSessionKey, token: PaneSubscriptionToken) async {
        guard let conn = connections[key] else { return }
        _ = await conn.unsubscribe(token)
        await disconnectIfIdle(for: key, connection: conn)
    }

    private func disconnectIfIdle(for key: CCSessionKey, connection: TmuxCCConnection) async {
        let id = ObjectIdentifier(connection)
        guard connections[key] === connection, pendingHoldCounts[id, default: 0] == 0 else { return }
        let subs = await connection.subscriberCount
        guard connections[key] === connection, pendingHoldCounts[id, default: 0] == 0, subs == 0 else { return }
        connections.removeValue(forKey: key)
        pendingHoldCounts.removeValue(forKey: id)
        await connection.disconnect()
    }

    public func shutdown() async {
        isShuttingDown = true
        let pendingTasks = Array(inFlightConnects.values.map(\.task))
        inFlightConnects.removeAll()
        pendingHoldCounts.removeAll()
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
