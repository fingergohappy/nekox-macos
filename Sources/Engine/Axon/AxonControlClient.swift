import Foundation

public actor AxonControlClient {
    public let endpoint: AxonEndpoint
    private let urlSession: URLSession
    private var projector = AxonTopologyProjector()
    private var streamTask: Task<Void, Never>?
    private var projectionCoalesceTask: Task<Void, Never>?
    private let projectionCoalesceDelay: Duration = .milliseconds(50)
    private var activeUDSStream: AxonRawFD?
    private var activeWSStream: URLSessionWebSocketTask?
    private var onUpdate: (@Sendable ([HostSnapshot], [String: AxonWindowSummary]) -> Void)?
    private var onDispatchesUpdate: (@Sendable ([AxonDispatchEdge]) -> Void)?

    public init(endpoint: AxonEndpoint, session: URLSession? = nil) {
        self.endpoint = endpoint
        if let session {
            self.urlSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 15
            cfg.connectionProxyDictionary = [:]
            self.urlSession = URLSession(configuration: cfg)
        }
    }

    // MARK: - Path Escaping

    public static func escapePathSegment(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~:")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    /// Strict RFC 3986 query value encoder so `+` is always percent-encoded as `%2B`
    /// (axum::Query treats unescaped `+` as a space).
    public static func escapeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    public static func buildSearchPathAndQuery(_ query: AxonSearchQuery) -> String {
        let clampedContext = min(max(query.context, 0), 5)
        let clampedLimit = min(max(query.limit, 1), 200)
        var pairs: [(String, String)] = [
            ("q", query.q),
            ("scope", query.scope.rawValue),
            ("regex", query.regex ? "true" : "false"),
            ("caseSensitive", query.caseSensitive ? "true" : "false"),
            ("context", String(clampedContext)),
            ("limit", String(clampedLimit)),
            ("includeClosed", query.includeClosed ? "true" : "false"),
        ]
        if let host = query.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            pairs.append(("host", host))
        }
        let encoded = pairs
            .map { "\(escapeQueryValue($0.0))=\(escapeQueryValue($0.1))" }
            .joined(separator: "&")
        return "/v1/search?\(encoded)"
    }

    public static func extractServerErrorMessage(from error: Error) -> String {
        if case let AxonTransportError.httpStatus(code, body) = error {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = (obj["error"] as? String) ?? (obj["message"] as? String),
               !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return msg.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !trimmed.isEmpty {
                return "HTTP \(code): \(trimmed)"
            }
            return "HTTP \(code)"
        }
        return error.localizedDescription
    }

    // MARK: - HTTP Transport Dispatch

    public static let pollingTimeoutSeconds: TimeInterval = 5.0
    public static let defaultRequestTimeoutSeconds: TimeInterval = 25.0

    private func request(
        method: String,
        pathAndQuery: String,
        body: Data? = nil,
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> Data {
        let (status, respBody): (Int, Data)
        switch endpoint {
        case let .unixSocket(path, token):
            var headers: [String: String] = [:]
            if !token.isEmpty {
                headers["Authorization"] = "Bearer \(token)"
            }
            let reqHeaders = headers
            let reqTimeout = timeoutSeconds
            (status, respBody) = try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result = try AxonRawFD.performUnixHTTP(
                            socketPath: path,
                            method: method,
                            pathAndQuery: pathAndQuery,
                            body: body,
                            headers: reqHeaders,
                            timeoutSeconds: reqTimeout
                        )
                        cont.resume(returning: result)
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
        case let .remote(baseURL, token, deviceID, _, _):
            let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: base + pathAndQuery) else {
                throw AxonTransportError.invalidURL(base + pathAndQuery)
            }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = timeoutSeconds
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if !deviceID.isEmpty {
                req.setValue(deviceID, forHTTPHeaderField: "X-SiliGo-Device-Id")
            }
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
            }
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw AxonTransportError.invalidHTTPResponse("missing HTTPURLResponse")
            }
            status = http.statusCode
            respBody = data
        }

        guard (200 ..< 300).contains(status) else {
            let text = String(data: respBody, encoding: .utf8) ?? ""
            throw AxonTransportError.httpStatus(code: status, body: text)
        }
        return respBody
    }

    private func getJSON<T: Decodable>(
        _ type: T.Type,
        pathAndQuery: String,
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> T {
        let data = try await request(method: "GET", pathAndQuery: pathAndQuery, timeoutSeconds: timeoutSeconds)
        return try JSONDecoder().decode(type, from: data)
    }

    private func sendJSON<Req: Encodable>(
        method: String,
        pathAndQuery: String,
        body: Req,
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> Data {
        let encoded = try JSONEncoder().encode(body)
        return try await request(method: method, pathAndQuery: pathAndQuery, body: encoded, timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Control Plane REST RPCs

    public func health() async throws -> AxonHealthResponse {
        try await getJSON(AxonHealthResponse.self, pathAndQuery: "/v1/health", timeoutSeconds: Self.pollingTimeoutSeconds)
    }

    public func fetchTopology() async throws -> AxonTopologyResponse {
        let topology = try await getJSON(AxonTopologyResponse.self, pathAndQuery: "/v1/topology", timeoutSeconds: Self.pollingTimeoutSeconds)
        projector.replace(with: topology)
        emitProjection()
        return topology
    }

    public static func buildHistorySessionsPathAndQuery(_ query: AxonHistorySessionsQuery) -> String {
        let clampedLimit = min(max(query.limit, 1), 100)
        let clampedTail = min(max(query.tail, 0), 10)
        var pairs: [(String, String)] = []
        let trimmedQ = query.q.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQ.isEmpty {
            pairs.append(("q", trimmedQ))
        }
        if let provider = query.provider {
            pairs.append(("provider", provider.rawValue))
        }
        if let host = query.host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            pairs.append(("host", host))
        }
        pairs.append(("limit", String(clampedLimit)))
        pairs.append(("tail", String(clampedTail)))
        let encoded = pairs
            .map { "\(escapeQueryValue($0.0))=\(escapeQueryValue($0.1))" }
            .joined(separator: "&")
        return "/v1/history/sessions?\(encoded)"
    }

    public func search(_ query: AxonSearchQuery) async throws -> AxonSearchResponse {
        try await getJSON(AxonSearchResponse.self, pathAndQuery: Self.buildSearchPathAndQuery(query))
    }

    public func historySessions(_ query: AxonHistorySessionsQuery = .init()) async throws -> AxonHistorySessionsResponse {
        try await getJSON(AxonHistorySessionsResponse.self, pathAndQuery: Self.buildHistorySessionsPathAndQuery(query))
    }

    public func fetchEvents(afterSeq: Int64, limit: Int = 200) async throws -> AxonEventsResponse {
        try await getJSON(
            AxonEventsResponse.self,
            pathAndQuery: "/v1/events?after_seq=\(afterSeq)&limit=\(limit)"
        )
    }

    public func createSession(
        hostID: String,
        name: String,
        windowName: String? = nil,
        command: String? = nil,
        cwd: String? = nil
    ) async throws -> AxonSpawnedPaneResponse {
        let h = Self.escapePathSegment(hostID)
        let req = AxonCreateSessionRequest(
            name: name,
            windowName: windowName,
            command: command,
            cwd: cwd
        )
        let data = try await sendJSON(method: "POST", pathAndQuery: "/v1/machines/\(h)/sessions", body: req)
        let spawned = try JSONDecoder().decode(AxonSpawnedPaneResponse.self, from: data)
        projector.insertSpawnedWindowLocal(
            hostID: hostID,
            sessionID: spawned.sessionId,
            sessionName: name,
            windowName: windowName,
            cwd: cwd,
            spawned: spawned
        )
        emitProjection()
        return spawned
    }

    public func createWindow(
        hostID: String,
        sessionID: String,
        name: String? = nil,
        command: String? = nil,
        cwd: String? = nil
    ) async throws -> AxonSpawnedPaneResponse {
        let h = Self.escapePathSegment(hostID)
        let s = Self.escapePathSegment(sessionID)
        let req = AxonCreateWindowRequest(name: name, command: command, cwd: cwd)
        let data = try await sendJSON(method: "POST", pathAndQuery: "/v1/machines/\(h)/sessions/\(s)/windows", body: req)
        let spawned = try JSONDecoder().decode(AxonSpawnedPaneResponse.self, from: data)
        projector.insertSpawnedWindowLocal(
            hostID: hostID,
            sessionID: sessionID,
            sessionName: nil,
            windowName: name,
            cwd: cwd,
            spawned: spawned
        )
        emitProjection()
        return spawned
    }

    public func renameSession(hostID: String, sessionID: String, newName: String) async throws {
        let h = Self.escapePathSegment(hostID)
        let s = Self.escapePathSegment(sessionID)
        _ = try await sendJSON(
            method: "PATCH",
            pathAndQuery: "/v1/machines/\(h)/sessions/\(s)",
            body: AxonRenameSessionRequest(name: newName)
        )
        projector.renameSessionLocal(hostID: hostID, sessionID: sessionID, newName: newName)
        emitProjection()
    }

    public func listPersistedAgents() async throws -> [AxonPersistedAgent] {
        try await getJSON(AxonPersistedAgentsResponse.self, pathAndQuery: "/v1/persisted").agents
    }

    public func fetchDispatches(activeOnly: Bool = false, limit: Int = 100) async throws -> [AxonDispatchEdge] {
        let clampedLimit = min(max(limit, 1), 500)
        let resp = try await getJSON(
            AxonDispatchesResponse.self,
            pathAndQuery: "/v1/dispatches?active=\(activeOnly ? "true" : "false")&limit=\(clampedLimit)"
        )
        projector.replaceDispatches(resp.dispatches)
        emitDispatches()
        return projector.dispatchEdges
    }

    public func updatePresence(_ req: AxonPresenceRequest) async throws -> AxonPresenceResponse {
        let data = try await sendJSON(method: "POST", pathAndQuery: "/v1/presence", body: req)
        return try JSONDecoder().decode(AxonPresenceResponse.self, from: data)
    }

    public func patchPane(
        paneKey: String,
        windowName: String? = nil,
        displayName: String? = nil,
        pinned: Bool? = nil,
        persisted: Bool? = nil
    ) async throws {
        let k = Self.escapePathSegment(paneKey)
        let data = try await sendJSON(
            method: "PATCH",
            pathAndQuery: "/v1/panes/\(k)",
            body: AxonPatchPaneRequest(
                windowName: windowName,
                displayName: displayName,
                pinned: pinned,
                persisted: persisted
            )
        )
        if let resp = try? JSONDecoder().decode(AxonPatchPaneResponse.self, from: data) {
            projector.patchPaneLocal(
                paneKey: resp.paneKey,
                windowName: resp.windowName,
                displayName: resp.displayName,
                pinned: resp.pinned,
                persisted: resp.persisted
            )
        } else {
            projector.patchPaneLocal(
                paneKey: paneKey,
                windowName: windowName,
                displayName: displayName,
                pinned: pinned,
                persisted: persisted
            )
        }
        emitProjection()
    }

    public func splitPane(
        paneKey: String,
        axis: AxonSplitAxis,
        command: String? = nil,
        cwd: String? = nil
    ) async throws -> AxonSpawnedPaneResponse {
        let k = Self.escapePathSegment(paneKey)
        let data = try await sendJSON(
            method: "POST",
            pathAndQuery: "/v1/panes/\(k)/split",
            body: AxonSplitPaneRequest(axis: axis, command: command, cwd: cwd)
        )
        let spawned = try JSONDecoder().decode(AxonSpawnedPaneResponse.self, from: data)
        projector.insertSpawnedSplitLocal(
            sourcePaneKey: paneKey,
            axis: axis,
            cwd: cwd,
            spawned: spawned
        )
        emitProjection()
        return spawned
    }

    public func closeSplitPane(paneKey: String) async throws {
        let k = Self.escapePathSegment(paneKey)
        _ = try await request(method: "DELETE", pathAndQuery: "/v1/panes/\(k)/split")
        projector.clearPendingSpawn(paneKey: paneKey)
    }

    public func killPane(paneKey: String, killTree: Bool = true) async throws {
        let k = Self.escapePathSegment(paneKey)
        _ = try await sendJSON(
            method: "DELETE",
            pathAndQuery: "/v1/panes/\(k)",
            body: AxonKillPaneRequest(killTree: killTree)
        )
        projector.clearPendingSpawn(paneKey: paneKey)
    }

    public func focusPane(paneKey: String) async throws {
        let k = Self.escapePathSegment(paneKey)
        _ = try await request(method: "POST", pathAndQuery: "/v1/panes/\(k)/focus", body: Data("{}".utf8))
    }

    public func interruptPane(paneKey: String, kind: AxonInterruptKind) async throws {
        let k = Self.escapePathSegment(paneKey)
        _ = try await sendJSON(
            method: "POST",
            pathAndQuery: "/v1/panes/\(k)/interrupt",
            body: AxonInterruptRequest(kind: kind)
        )
    }

    public func fetchPaneProcesses(paneKey: String) async throws -> AxonProcessesResponse {
        let k = Self.escapePathSegment(paneKey)
        return try await getJSON(AxonProcessesResponse.self, pathAndQuery: "/v1/panes/\(k)/processes")
    }

    public func peekPane(paneKey: String, lines: Int = 40, ansi: Bool = false) async throws -> String {
        let k = Self.escapePathSegment(paneKey)
        let clamped = min(max(lines, 1), 2000)
        let resp = try await getJSON(
            AxonPeekResponse.self,
            pathAndQuery: "/v1/panes/\(k)/peek?lines=\(clamped)&ansi=\(ansi ? 1 : 0)"
        )
        return resp.text
    }

    public func markPaneRead(paneKey: String, readThrough: UInt64? = nil) async throws {
        let k = Self.escapePathSegment(paneKey)
        _ = try await sendJSON(
            method: "POST",
            pathAndQuery: "/v1/panes/\(k)/read",
            body: AxonReadPaneRequest(readThrough: readThrough)
        )
        projector.markPaneRead(paneKey: paneKey)
        emitProjection()
    }

    // MARK: - Projection & Event Stream (/v1/ws)

    public func currentSnapshots() -> [HostSnapshot] {
        projector.makeSnapshots()
    }

    public func currentWindows() -> [String: AxonWindowSummary] {
        projector.windowsByKey
    }

    public func currentProjection() -> (snapshots: [HostSnapshot], windows: [String: AxonWindowSummary]) {
        (projector.makeSnapshots(), projector.windowsByKey)
    }

    public func currentDispatches() -> [AxonDispatchEdge] {
        projector.dispatchEdges
    }

    public func resolveSessionID(hostID: String, sessionName: String) -> String? {
        projector.sessionsByKey["\(hostID):\(sessionName)"]?.sessionId
    }

    public func resolveWindow(hostID: String, windowID: String) -> AxonWindowSummary? {
        projector.windowsByKey["\(hostID):\(windowID)"]
    }

    public func setOnUpdate(_ handler: (@Sendable ([HostSnapshot], [String: AxonWindowSummary]) -> Void)?) {
        self.onUpdate = handler
    }

    public func setOnDispatchesUpdate(_ handler: (@Sendable ([AxonDispatchEdge]) -> Void)?) {
        self.onDispatchesUpdate = handler
    }

    private func emitProjection() {
        projectionCoalesceTask?.cancel()
        projectionCoalesceTask = nil
        guard let onUpdate else { return }
        onUpdate(projector.makeSnapshots(), projector.windowsByKey)
    }

    private func scheduleProjectionEmit() {
        projectionCoalesceTask?.cancel()
        let delay = projectionCoalesceDelay
        projectionCoalesceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.flushScheduledProjectionEmit()
        }
    }

    private func flushScheduledProjectionEmit() {
        projectionCoalesceTask = nil
        emitProjection()
    }

    private func emitDispatches() {
        guard let onDispatchesUpdate else { return }
        onDispatchesUpdate(projector.dispatchEdges)
    }

    public func startEventStream() {
        stopEventStream()
        streamTask = Task { [weak self] in
            var backoffMs: UInt64 = 300
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    let topology = try await self.fetchTopology()
                    _ = try? await self.fetchDispatches(activeOnly: false, limit: 100)
                    backoffMs = 300
                    try await self.runWebSocketLoop(afterSeq: topology.latestSeq)
                } catch {
                    if Task.isCancelled { break }
                }
                do {
                    try await Task.sleep(for: .milliseconds(backoffMs))
                } catch {
                    break
                }
                backoffMs = min(backoffMs * 2, 5000)
            }
        }
    }

    public func stopEventStream() {
        streamTask?.cancel()
        streamTask = nil
        projectionCoalesceTask?.cancel()
        projectionCoalesceTask = nil
        activeUDSStream?.close()
        activeUDSStream = nil
        activeWSStream?.cancel(with: .normalClosure, reason: nil)
        activeWSStream = nil
    }

    private func runWebSocketLoop(afterSeq: Int64) async throws {
        switch endpoint {
        case let .unixSocket(path, token):
            try await runUnixEventWS(socketPath: path, token: token, afterSeq: afterSeq)
        case let .remote(baseURL, token, deviceID, _, _):
            try await runRemoteEventWS(baseURL: baseURL, token: token, deviceID: deviceID, afterSeq: afterSeq)
        }
    }

    private func runUnixEventWS(socketPath: String, token: String, afterSeq: Int64) async throws {
        var headers: [String: String] = [:]
        if !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        let hsHeaders = headers
        let fd: AxonRawFD = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let conn = try AxonRawFD.connectUnix(path: socketPath)
                    try conn.performWebSocketHandshake(
                        pathAndQuery: "/v1/ws?after_seq=\(afterSeq)",
                        headers: hsHeaders
                    )
                    cont.resume(returning: conn)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        activeUDSStream = fd
        defer {
            fd.close()
            if activeUDSStream === fd {
                activeUDSStream = nil
            }
        }

        while !Task.isCancelled {
            let textData: Data? = try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        while true {
                            let frame = try fd.readWSFrame()
                            switch frame.opcode {
                            case 0x01: // text
                                cont.resume(returning: frame.payload)
                                return
                            case 0x09: // ping -> pong
                                try? fd.sendWSFrame(opcode: 0x0A, payload: frame.payload)
                            case 0x08: // close
                                cont.resume(returning: nil)
                                return
                            default:
                                continue
                            }
                        }
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
            guard let textData else { break }
            await handleEventData(textData)
        }
    }

    private func runRemoteEventWS(
        baseURL: URL,
        token: String,
        deviceID: String,
        afterSeq: Int64
    ) async throws {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw AxonTransportError.invalidURL(baseURL.absoluteString)
        }
        if components.scheme == "https" {
            components.scheme = "wss"
        } else if components.scheme == "http" {
            components.scheme = "ws"
        }
        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = basePath.isEmpty ? "/v1/ws" : "/\(basePath)/v1/ws"
        var queryItems = [URLQueryItem(name: "after_seq", value: String(afterSeq))]
        if !deviceID.isEmpty {
            queryItems.append(URLQueryItem(name: "device_id", value: deviceID))
        }
        components.queryItems = queryItems
        guard let wsURL = components.url else {
            throw AxonTransportError.invalidURL(baseURL.absoluteString)
        }

        var request = URLRequest(url: wsURL)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if !deviceID.isEmpty {
            request.setValue(deviceID, forHTTPHeaderField: "X-SiliGo-Device-Id")
        }

        let wsTask = urlSession.webSocketTask(with: request)
        wsTask.maximumMessageSize = 2 * 1024 * 1024
        activeWSStream = wsTask
        defer {
            wsTask.cancel(with: .normalClosure, reason: nil)
            if activeWSStream === wsTask {
                activeWSStream = nil
            }
        }
        wsTask.resume()

        while !Task.isCancelled {
            let message = try await wsTask.receive()
            switch message {
            case let .string(text):
                await handleEventData(Data(text.utf8))
            case let .data(data):
                await handleEventData(data)
            @unknown default:
                continue
            }
        }
    }

    private func handleEventData(_ data: Data) async {
        guard let envelope = try? JSONDecoder().decode(AxonEventEnvelope.self, from: data) else {
            return
        }
        let needsResync = projector.apply(envelope)
        if needsResync {
            _ = try? await fetchTopology()
            _ = try? await fetchDispatches(activeOnly: false, limit: 100)
        } else if envelope.type == "dispatch.status" {
            emitDispatches()
        } else {
            scheduleProjectionEmit()
        }
    }
}
