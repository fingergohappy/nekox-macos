import AppKit
import Foundation
import os
import UniformTypeIdentifiers

/// What a terminal asks of Axon for a pane that sleeps.
public struct AxonSleepers: Sendable {
    /// The last one is the change that the user has seen and accepts.
    let wake: @Sendable (AxonEndpoint, String, AxonEnvChange?) async throws -> AxonWakeAnswer
    /// As many rows as it has, with their colours.
    let screen: @Sendable (AxonEndpoint, String, Int) async throws -> String
    /// Whether the empty input box of this launch takes what was typed for this conversation.
    let takesText: @Sendable (AxonEndpoint, String, _ instance: String, _ conversation: String) async throws -> Bool

    public init(
        wake: @escaping @Sendable (AxonEndpoint, String, AxonEnvChange?) async throws -> AxonWakeAnswer = {
            try await AxonControlClient(endpoint: $0).wake(paneKey: $1, despite: $2)
        },
        screen: @escaping @Sendable (AxonEndpoint, String, Int) async throws -> String = { try await AxonControlClient(endpoint: $0).peekPane(paneKey: $1, lines: $2, ansi: true) },
        takesText: @escaping @Sendable (AxonEndpoint, String, String, String) async throws -> Bool = {
            try await AxonControlClient(endpoint: $0).takesText(paneKey: $1, instance: $2, conversation: $3)
        }
    ) {
        (self.wake, self.screen, self.takesText) = (wake, screen, takesText)
    }
}

public typealias AxonAttachmentUploader = @Sendable (AxonEndpoint, String, [AxonAttachmentFile]) async throws -> [String]

/// A file taken from the pasteboard, to be stored on the pane's host.
public struct AxonAttachmentFile: Sendable, Equatable {
    /// Limits of axon's upload endpoint.
    static let maxBytes = 20 << 20
    static let maxCount = 10

    public var name: String
    public var mimeType: String
    public var data: Data

    enum ReadError: Error, Equatable {
        case tooLarge(String)
        case tooMany
        case notAFile(String)
    }

    private static let imageTypes: [UTType] = [.png, .jpeg, .gif, .webP, .heic, .tiff]

    /// Nil when the pasteboard holds nothing to upload. Text wins over an image on paste,
    /// because rich text often carries a rendered copy. A dragged web image carries its URL as text.
    @MainActor
    static func read(from pasteboard: NSPasteboard, preferImage: Bool, includeFileURLs: Bool) throws -> [AxonAttachmentFile]? {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            guard includeFileURLs else { return nil }
            guard urls.count <= maxCount else { throw ReadError.tooMany }
            return try urls.map { url in
                let name = url.lastPathComponent
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true else { throw ReadError.notAFile(name) }
                guard (info.fileSize ?? 0) <= maxBytes else { throw ReadError.tooLarge(name) }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                return AxonAttachmentFile(name: name, mimeType: mime, data: try Data(contentsOf: url))
            }
        }
        if !preferImage, pasteboard.string(forType: .string)?.isEmpty == false { return nil }
        for type in imageTypes {
            guard var data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)) else { continue }
            var stored = type
            if type == .tiff || type == .heic {
                guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { continue }
                data = png
                stored = .png
            }
            let name = "image." + (stored.preferredFilenameExtension ?? "png")
            guard data.count <= maxBytes else { throw ReadError.tooLarge(name) }
            return [AxonAttachmentFile(name: name, mimeType: stored.preferredMIMEType ?? "image/png", data: data)]
        }
        return nil
    }

    static func multipartBody(_ files: [AxonAttachmentFile], boundary: String) -> Data {
        var body = Data()
        for file in files {
            let name = String(file.name.map { $0 == "\"" || $0.isNewline ? "_" : $0 })
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"\(name)\"\r\nContent-Type: \(file.mimeType)\r\n\r\n".utf8))
            body.append(file.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    static func shellEscaped(_ path: String) -> String {
        let special = Set("\\ ()[]{}<>\"'`!#$&;|*?\t".unicodeScalars)
        var out = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if special.contains(scalar) { out.append("\\") }
            out.append(scalar)
        }
        return String(out)
    }

    @MainActor
    static func message(for error: Error) -> String {
        switch error {
        case let ReadError.tooLarge(name):
            L10n.s("「\(name)」超过 20 MB。", "\"\(name)\" is larger than 20 MB.")
        case ReadError.tooMany:
            L10n.s("一次最多传 10 个文件。", "You can send at most 10 files at once.")
        case let ReadError.notAFile(name):
            L10n.s("「\(name)」是文件夹，只能传文件。", "\"\(name)\" is a folder. Only files can be sent.")
        case AxonTransportError.httpStatus(404, let body) where body.isEmpty:
            L10n.s("目标机器的 axon 版本太旧，请先更新。", "The axon version on the remote host is too old. Update it first.")
        default:
            AxonControlClient.extractServerErrorMessage(from: error)
        }
    }
}

public actor AxonControlClient {
    public let endpoint: AxonEndpoint
    private let urlSession: URLSession
    private let hasOwnSession: Bool
    private var patientSessions: [TimeInterval: URLSession] = [:]
    private(set) var projector = AxonTopologyProjector()
    private var streamTask: Task<Void, Never>?
    private var projectionCoalesceTask: Task<Void, Never>?
    private let projectionCoalesceDelay: Duration = .milliseconds(50)
    /// Changes one after another put off when they are told, but not any longer than this.
    private let projectionLimit: Duration = .milliseconds(200)
    /// What agents say of their work, with every step.
    private let projectionTextDelay: Duration = .seconds(1)
    private var changedSince: ContinuousClock.Instant?
    private var textIsDue: ContinuousClock.Instant?

    /// Tells of all changes from the last snapshot on.
    private(set) var isStreamOpen = false
    private var snapshotsUnderWay = 0
    /// How many were asked for, the last one of them that was taken, and the last one that can not know what was missed.
    private var snapshotRequests = (count: 0, taken: 0, late: 0)
    /// Nil when a new one is needed, whether the stream is open or not.
    private var snapshotAt: ContinuousClock.Instant?
    /// Waits to ask for the hosts that the last snapshot is without.
    private var hostsTask: Task<Void, Never>?
    private var hostsAskedAt: ContinuousClock.Instant?

    struct Pace: Sendable {
        /// With an open stream nothing should be missing, but nobody can be sure of it.
        var snapshot = Duration.seconds(60)
        /// Axon says something every 15 seconds.
        var silence: TimeInterval = 40
        var check = Duration.seconds(20)
        /// How long an answer to that can take.
        var patience: TimeInterval = 10
        /// Several hosts can come back at once, as after a sleep, and one with a bad network comes and goes.
        var gather = Duration.milliseconds(200)
        var again = Duration.seconds(5)
    }

    private(set) var pace = Pace()

    func setPace(_ pace: Pace) { self.pace = pace }
    private var activeUDSStream: AxonRawFD?
    private var activeWSStream: URLSessionWebSocketTask?
    private var onUpdate: (@Sendable ([HostSnapshot], [String: AxonWindowSummary]) -> Void)?
    private var onDispatchesUpdate: (@Sendable ([AxonDispatchEdge]) -> Void)?
    private var onWorkersUpdate: (@Sendable ([AxonWorker]) -> Void)?
    private var workers: [AxonWorker] = []
    private var hasAskedForWorkers = false
    private var workerRefreshTask: Task<Void, Never>?
    private var onImages: (@Sendable (AxonImageEvent) -> Void)?
    private var paneKeysByAgentSession: [String: String] = [:]
    private var agentSessionsByPaneKey: [String: String] = [:]

    public init(endpoint: AxonEndpoint, session: URLSession? = nil) {
        self.endpoint = endpoint
        if let session {
            self.urlSession = session
            hasOwnSession = false
        } else {
            self.urlSession = URLSession(configuration: Self.configuration(request: 10, resource: 15))
            hasOwnSession = true
        }
    }

    private static func configuration(request: TimeInterval, resource: TimeInterval) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = request
        cfg.timeoutIntervalForResource = resource
        cfg.connectionProxyDictionary = [:]
        return cfg
    }

    /// The limit for a whole request belongs to the session, so one that may take longer needs a session of its own.
    func session(for timeoutSeconds: TimeInterval) -> URLSession {
        guard hasOwnSession, timeoutSeconds > Self.defaultRequestTimeoutSeconds else { return urlSession }
        if let known = patientSessions[timeoutSeconds] { return known }
        let session = URLSession(configuration: Self.configuration(request: timeoutSeconds, resource: timeoutSeconds))
        patientSessions[timeoutSeconds] = session
        return session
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
               let msg = (obj["error"] as? String) ?? (obj["message"] as? String)
               ?? ((obj["error"] as? [String: Any])?["message"] as? String),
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

    /// Longer than Axon waits for another host.
    static let promptTimeoutSeconds: TimeInterval = 30
    public static let pollingTimeoutSeconds: TimeInterval = 5.0
    public static let defaultRequestTimeoutSeconds: TimeInterval = 25.0

    private func request(
        method: String,
        pathAndQuery: String,
        body: Data? = nil,
        contentType: String = "application/json",
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> Data {
        let (status, respBody): (Int, Data)
        switch endpoint {
        case let .unixSocket(path, token):
            let reqTimeout = timeoutSeconds
            (status, respBody) = try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result = try AxonRawFD.performUnixHTTP(
                            socketPath: path,
                            method: method,
                            pathAndQuery: pathAndQuery,
                            body: body,
                            contentType: contentType,
                            headers: LocalAxon.own.withLock { $0 }.headers(socket: path, token: token),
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
                req.setValue(contentType, forHTTPHeaderField: "Content-Type")
                req.httpBody = body
            }
            let (data, response) = try await session(for: timeoutSeconds).data(for: req)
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

    func getJSON<T: Decodable>(
        _ type: T.Type,
        pathAndQuery: String,
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> T {
        let data = try await request(method: "GET", pathAndQuery: pathAndQuery, timeoutSeconds: timeoutSeconds)
        return try JSONDecoder().decode(type, from: data)
    }

    func sendJSON<Req: Encodable>(
        method: String,
        pathAndQuery: String,
        body: Req,
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> Data {
        let encoded = try JSONEncoder().encode(body)
        return try await request(method: method, pathAndQuery: pathAndQuery, body: encoded, timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Control Plane REST RPCs

    /// The pane an agent session runs in.
    public func paneKey(ofAgentSession id: String) async throws -> String? {
        if let key = paneKeysByAgentSession[id] { return key }
        try await refreshAgentSessions()
        return paneKeysByAgentSession[id]
    }

    private func refreshAgentSessions() async throws {
        struct Reply: Decodable {
            struct Session: Decodable {
                let id: String
                let machineId, paneId: String?
                let attached: Bool?
            }
            let sessions: [Session]
        }
        let reply = try await getJSON(Reply.self, pathAndQuery: "/v1/bootstrap")
        paneKeysByAgentSession = [:]
        agentSessionsByPaneKey = [:]
        for session in reply.sessions {
            guard let machine = session.machineId, let pane = session.paneId else { continue }
            let key = "\(machine):\(pane)"
            paneKeysByAgentSession[session.id] = key
            if session.attached == true || agentSessionsByPaneKey[key] == nil { agentSessionsByPaneKey[key] = session.id }
        }
    }

    /// What the agent in this pane sent, as far as the latest part of its timeline goes.
    public func sentFiles(paneKey: String) async throws -> (images: [PaneImage], documents: [SentDocument]) {
        struct Reply: Decodable { let items: [AxonTimelineItem] }
        try await refreshAgentSessions()
        guard let session = agentSessionsByPaneKey[paneKey] else { return ([], []) }
        let path = "/v1/sessions/\(Self.escapePathSegment(session))/timeline?limit=1000"
        let items = try await getJSON(Reply.self, pathAndQuery: path).items
        return (items.flatMap(\.sentImages), items.flatMap(\.sentDocuments))
    }

    /// The conversation in each pane.
    public func agentSessions() async throws -> [String: String] {
        try await refreshAgentSessions()
        return agentSessionsByPaneKey
    }

    /// All documents that were sent in this conversation, or nil if it is too long to go through.
    public func sentDocuments(sessionID: String) async throws -> [SentDocument]? {
        struct Reply: Decodable { let items: [AxonTimelineItem]; let hasMore: Bool? }
        var found: [SentDocument] = []
        var before = ""
        for _ in 0 ..< 10 {
            let path = "/v1/sessions/\(Self.escapePathSegment(sessionID))/timeline?limit=1000" + (before.isEmpty ? "" : "&before=\(Self.escapeQueryValue(before))")
            let reply = try await getJSON(Reply.self, pathAndQuery: path)
            found += reply.items.flatMap(\.sentDocuments)
            // An empty page after "more" is what Axon gives for a place it does not know any more.
            guard let first = reply.items.first else { return before.isEmpty ? found : nil }
            guard reply.hasMore == true else { return found }
            guard let id = first.id else { return nil }
            before = id
        }
        return nil
    }

    /// The conversation of the agent that runs in this pane now.
    public func runningSession(paneKey: String) async throws -> String? {
        try await refreshAgentSessions()
        return agentSessionsByPaneKey[paneKey]
    }

    /// Gives the agent what the user wrote, the way the phone does: Axon hands it over past the input box of the terminal
    /// wherever the agent has such a way. With the same `messageID` it arrives once, however often this is called. Returns
    /// false if it waits in the queue of Axon.
    ///
    /// The origin has to be that of the phone. Axon forgets what came from a "terminal", and would deliver it again.
    public func sendPrompt(sessionID: String, text: String, messageID: String) async throws(DocumentNotesError) -> Bool {
        struct Body: Encodable { let text, delivery, origin, messageId: String }
        struct Reply: Decodable { let deliveryApplied: String }
        do {
            let data = try await sendJSON(
                method: "POST",
                pathAndQuery: "/v1/sessions/\(Self.escapePathSegment(sessionID))/prompt",
                body: Body(text: text, delivery: "auto", origin: "iphone", messageId: messageID),
                timeoutSeconds: Self.promptTimeoutSeconds
            )
            return (try? JSONDecoder().decode(Reply.self, from: data))?.deliveryApplied != "queued"
        } catch {
            throw Self.promptError(error)
        }
    }

    /// Only an answer that Axon gives before it takes the message is a no. Behind any other it can have arrived: 409 also comes
    /// after the delivery, when the agent has moved on meanwhile.
    static func promptError(_ error: any Error) -> DocumentNotesError {
        let message = extractServerErrorMessage(from: error)
        switch error {
        case let AxonTransportError.httpStatus(code, _) where [400, 401, 403, 404, 413].contains(code): return .refused(message)
        case AxonTransportError.connectFailed, AxonTransportError.invalidSocketPath, AxonTransportError.invalidURL: return .refused(message)
        case let error as URLError where [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet].contains(error.code): return .refused(message)
        default: return .unclear(message)
        }
    }

    /// The latest part of a conversation, oldest first.
    public func conversation(sessionID: String, timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds) async throws -> [AxonChatItem] {
        struct Reply: Decodable { let items: [AxonChatItem] }
        let path = "/v1/sessions/\(Self.escapePathSegment(sessionID))/timeline?limit=500"
        return try await getJSON(Reply.self, pathAndQuery: path, timeoutSeconds: timeoutSeconds).items
    }

    public func document(_ location: DocumentLocation, known: String?) async throws -> LoadedDocument {
        do {
            switch location {
            case let .file(hostID, path):
                struct Reply: Decodable { let path, version: String; let content: String?; let lossy: Bool? }
                let query = known.map { "&known=\(Self.escapeQueryValue($0))" } ?? ""
                let reply = try await getJSON(Reply.self, pathAndQuery: Self.documentPath(hostID, path) + query)
                return LoadedDocument(location: .file(hostID: hostID, path: reply.path), version: reply.version, text: reply.content, isLossy: reply.lossy ?? false)
            case let .copy(url, _):
                guard url.hasPrefix("/v1/media/") else { throw DocumentError.refused }
                if known != nil { return LoadedDocument(location: location, version: url, text: nil) }
                let data = try await request(method: "GET", pathAndQuery: url, timeoutSeconds: 65)
                guard data.count <= 4 << 20 else { throw DocumentError.tooLarge }
                return LoadedDocument(location: location, version: url, text: String(decoding: data, as: UTF8.self))
            }
        } catch {
            throw Self.documentError(error)
        }
    }

    private static func documentPath(_ hostID: String, _ path: String, _ part: String = "") -> String {
        "/v1/machines/\(escapePathSegment(hostID))/doc\(part)?path=\(escapeQueryValue(path))"
    }

    /// Writes the text to the file if that still has this version. Returns the new one.
    public func saveDocument(_ location: DocumentLocation, text: String, version: String) async throws -> String {
        struct Reply: Decodable { let version: String }
        guard case let .file(hostID, path) = location else { throw DocumentError.readOnly }
        do {
            let data = try await request(
                method: "PUT",
                pathAndQuery: Self.documentPath(hostID, path) + "&version=\(Self.escapeQueryValue(version))",
                body: Data(text.utf8),
                contentType: "text/markdown; charset=utf-8"
            )
            return try JSONDecoder().decode(Reply.self, from: data).version
        } catch {
            throw Self.documentError(error)
        }
    }

    public func documentPicture(_ location: DocumentLocation, source: String) async throws -> Data {
        guard case let .file(hostID, path) = location else { throw DocumentError.notFound }
        do {
            return try await request(method: "GET", pathAndQuery: Self.documentPath(hostID, path, "/picture") + "&src=\(Self.escapeQueryValue(source))")
        } catch {
            throw Self.documentError(error)
        }
    }

    /// Opens the document in the user's Neovim, in a new window on its host.
    public func openInNvim(_ location: DocumentLocation, sessionID: String?) async throws -> AxonSpawnedPaneResponse {
        struct Body: Encodable { let sessionId: String? }
        struct Name: Decodable { let windowName: String? }
        guard case let .file(hostID, path) = location else { throw DocumentError.notFound }
        do {
            let data = try await sendJSON(method: "POST", pathAndQuery: Self.documentPath(hostID, path, "/nvim"), body: Body(sessionId: sessionID))
            let spawned = try JSONDecoder().decode(AxonSpawnedPaneResponse.self, from: data)
            let session = spawned.sessionId ?? sessionID
            let isKnown = projector.sessionsByKey.values.contains { $0.hostId == hostID && $0.sessionId == session }
            projector.insertSpawnedWindowLocal(
                hostID: hostID,
                sessionID: session,
                sessionName: isKnown ? nil : "docs",
                windowName: (try? JSONDecoder().decode(Name.self, from: data))?.windowName ?? location.name,
                cwd: (path as NSString).deletingLastPathComponent,
                spawned: spawned
            )
            emitProjection()
            return spawned
        } catch {
            throw Self.documentError(error)
        }
    }

    public func documents(hostID: String, directory: String) async throws -> [ListedDocument] {
        struct Reply: Decodable {
            struct Entry: Decodable { let path, modifiedAt: String }
            let entries: [Entry]
        }
        do {
            let path = "/v1/machines/\(Self.escapePathSegment(hostID))/docs?dir=\(Self.escapeQueryValue(directory))"
            return try await getJSON(Reply.self, pathAndQuery: path).entries.map {
                let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                return ListedDocument(path: $0.path, date: (try? Date($0.modifiedAt, strategy: style)) ?? .distantPast)
            }
        } catch {
            throw Self.documentError(error)
        }
    }

    static func documentError(_ error: any Error) -> any Error {
        guard case let AxonTransportError.httpStatus(status, body) = error else {
            if error is DocumentError || error is CancellationError { return error }
            return DocumentError.other(error.localizedDescription)
        }
        struct Reply: Decodable {
            struct Details: Decodable { let version: String? }
            struct Body: Decodable { let code: String; let details: Details? }
            let error: Body
        }
        let reply = (try? JSONDecoder().decode(Reply.self, from: Data(body.utf8)))?.error
        let code = reply?.code
        switch (status, code) {
        case (_, "conflict"):
            // Without a version there is no file any more, and no way to replace it.
            return reply?.details?.version.flatMap { $0.isEmpty ? nil : DocumentError.conflict($0) } ?? DocumentError.notFound
        case (_, "document_not_writable"): return DocumentError.readOnly
        case (_, "disk_full"): return DocumentError.diskFull
        case (_, "editor_not_found"): return DocumentError.noEditor
        case (_, "document_not_found"), (_, "media_not_found"): return DocumentError.notFound
        case (_, "payload_too_large"): return DocumentError.tooLarge
        case (_, "machine_offline"): return DocumentError.offline
        case (404, nil), (405, _): return DocumentError.unsupported
        case (400, _): return DocumentError.refused
        default: return DocumentError.other(extractServerErrorMessage(from: AxonTransportError.httpStatus(code: status, body: body)))
        }
    }

    public func imageData(_ image: PaneImage) async throws -> Data {
        guard image.url.hasPrefix("/v1/media/") else { throw URLError(.unsupportedURL) }
        return try await request(method: "GET", pathAndQuery: image.url, timeoutSeconds: 65)
    }

    /// Stores files on the pane's host and returns their absolute paths there.
    public func uploadAttachments(paneKey: String, files: [AxonAttachmentFile]) async throws -> [String] {
        struct Reply: Decodable { let localPaths: [String] }
        let boundary = "nekox-\(UUID().uuidString)"
        let data = try await request(
            method: "POST",
            pathAndQuery: "/v1/panes/\(Self.escapePathSegment(paneKey))/attachments",
            body: AxonAttachmentFile.multipartBody(files, boundary: boundary),
            contentType: "multipart/form-data; boundary=\(boundary)",
            timeoutSeconds: 65
        )
        return try JSONDecoder().decode(Reply.self, from: data).localPaths
    }

    public func health() async throws -> AxonHealthResponse {
        try await getJSON(AxonHealthResponse.self, pathAndQuery: "/v1/health", timeoutSeconds: Self.pollingTimeoutSeconds)
    }

    // MARK: Updates

    private static func updatePath(_ hostID: String) -> String { "/v1/machines/\(escapePathSegment(hostID))/update" }

    func install(hostID: String) async throws -> AxonInstall {
        try await getJSON(AxonInstall.self, pathAndQuery: Self.updatePath(hostID))
    }

    /// Axon takes no version and no address: it installs the newest one, or nothing.
    func startUpdate(hostID: String) async throws -> AxonInstall {
        let answer = try await sendJSON(method: "POST", pathAndQuery: Self.updatePath(hostID), body: [String: String]())
        return try JSONDecoder().decode(AxonInstall.self, from: answer)
    }

    /// The last one that each machine has told, also if it is away. Older ones do not say.
    func peerVersions() async throws -> [String: String] {
        struct Peer: Decodable { var id: String; var version: String? }
        let peers = try await getJSON([Peer].self, pathAndQuery: "/v1/peers", timeoutSeconds: Self.pollingTimeoutSeconds)
        return Dictionary(peers.compactMap { peer in peer.version.map { (peer.id, $0) } }) { $1 }
    }

    /// Needs the token, unlike the health, which is for everybody. Without `local` Axon first waits for the hosts that sleep.
    static let tokenCheck = "/v1/topology?local=1"

    public func checkToken() async throws {
        _ = try await getJSON(AxonTopologyResponse.self, pathAndQuery: Self.tokenCheck, timeoutSeconds: Self.pollingTimeoutSeconds)
    }

    @discardableResult
    public func fetchTopology() async throws -> AxonTopologyResponse {
        snapshotsUnderWay += 1
        snapshotRequests.count += 1
        let number = snapshotRequests.count
        projector.beginSnapshot()
        defer {
            snapshotsUnderWay -= 1
            projector.endSnapshot()
        }
        let topology = try await getJSON(AxonTopologyResponse.self, pathAndQuery: "/v1/topology", timeoutSeconds: Self.pollingTimeoutSeconds)
        // Of two at the same time, the later one knows more.
        guard number > snapshotRequests.taken else { return topology }
        snapshotRequests.taken = number
        projector.replace(with: topology)
        snapshotAt = number > snapshotRequests.late ? .now : nil
        emitProjection()
        askForMissedHosts()
        return topology
    }

    private func askForMissedHosts() {
        // Without the events everything is asked for all the time.
        guard hostsTask == nil, isStreamOpen, !projector.isWhole else { return }
        let gathered = ContinuousClock.now + pace.gather
        let due = max(gathered, hostsAskedAt.map { $0 + pace.again } ?? gathered)
        hostsTask = Task { [weak self] in
            guard (try? await Task.sleep(until: due, clock: .continuous)) != nil else { return }
            await self?.fetchMissedHosts()
        }
    }

    private func fetchMissedHosts() async {
        guard !Task.isCancelled else { return }
        // Another snapshot can have had them meanwhile.
        if !projector.isWhole {
            let topology = try? await fetchTopology()
            guard !Task.isCancelled else { return }
            if topology == nil { projector.noteFailedSnapshot() }
            hostsAskedAt = .now
        }
        hostsTask = nil
        askForMissedHosts()
    }

    /// Asks for everything if somebody wants to know, if nothing tells of changes, or if the last time was long ago.
    func refreshTopology(isAsked: Bool) async {
        if !isAsked {
            guard snapshotsUnderWay == 0 else { return }
            if isStreamOpen, let snapshotAt, .now - snapshotAt < pace.snapshot { return }
        }
        _ = try? await fetchTopology()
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

    // MARK: Templates, kept by the host that runs them

    private static func templatesPath(_ hostID: String, _ id: String? = nil) -> String {
        let base = "/v1/machines/\(escapePathSegment(hostID))/templates"
        return id.map { "\(base)/\(escapePathSegment($0))" } ?? base
    }

    public func templates(hostID: String) async throws -> [AgentTemplate] {
        struct Reply: Decodable { let templates: [AgentTemplate] }
        return try await getJSON(Reply.self, pathAndQuery: Self.templatesPath(hostID)).templates
    }

    /// Creates a template, or replaces the one with this ID.
    public func saveTemplate(hostID: String, id: String?, input: AgentTemplateInput) async throws -> AgentTemplate {
        let data = try await sendJSON(
            method: id == nil ? "POST" : "PUT",
            pathAndQuery: Self.templatesPath(hostID, id),
            body: input
        )
        return try JSONDecoder().decode(AgentTemplate.self, from: data)
    }

    public func deleteTemplate(hostID: String, id: String) async throws {
        _ = try await request(method: "DELETE", pathAndQuery: Self.templatesPath(hostID, id))
    }

    /// Opens a template in a new window. Without a place of its own, it needs a session and a directory.
    public func startTemplate(
        hostID: String,
        template: AgentTemplate,
        params: [String: String],
        sessionID: String?,
        cwd: String?
    ) async throws -> AxonSpawnedPaneResponse {
        struct Body: Encodable {
            let params: [String: String]
            let sessionId: String?
            let cwd: String?
        }
        struct Name: Decodable { let windowName: String? }
        let data = try await sendJSON(
            method: "POST",
            pathAndQuery: Self.templatesPath(hostID, template.id) + "/start",
            body: Body(params: params, sessionId: sessionID, cwd: cwd)
        )
        let spawned = try JSONDecoder().decode(AxonSpawnedPaneResponse.self, from: data)
        let sessionID = spawned.sessionId ?? sessionID ?? template.place?.sessionId
        let isKnown = projector.sessionsByKey.values.contains { $0.hostId == hostID && $0.sessionId == sessionID }
        projector.insertSpawnedWindowLocal(
            hostID: hostID,
            sessionID: sessionID,
            sessionName: isKnown ? nil : template.place?.sessionName,
            windowName: (try? JSONDecoder().decode(Name.self, from: data))?.windowName ?? template.name,
            cwd: cwd ?? template.place?.cwd,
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
        projector.markSplitPaneClosed(paneKey: paneKey)
        emitProjection()
    }

    /// Moves a split pane into `windowID` on the same host, or into a new window. Its process keeps running.
    @discardableResult
    public func movePane(paneKey: String, toWindowID windowID: String? = nil) async throws -> AxonWindowSummary {
        let k = Self.escapePathSegment(paneKey)
        let data = try await sendJSON(
            method: "POST",
            pathAndQuery: "/v1/panes/\(k)/window",
            body: AxonMovePaneRequest(windowId: windowID)
        )
        let window = try JSONDecoder().decode(AxonWindowSummary.self, from: data)
        projector.markPaneMoved(paneKey: paneKey, to: window)
        emitProjection()
        return window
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

    /// Ends the process of an agent that nobody uses. Axon refuses it when something is under way there.
    /// Axon answers when the process has ended, or when the new one is there. That one can have to wait for the end of the other.
    private static let sleepTimeoutSeconds: TimeInterval = 30

    public func putToSleep(paneKey: String) async throws {
        let k = Self.escapePathSegment(paneKey)
        let end = ContinuousClock.now + .seconds(2)
        while true {
            do {
                _ = try await request(method: "POST", pathAndQuery: "/v1/panes/\(k)/sleep", body: Data("{}".utf8), timeoutSeconds: Self.sleepTimeoutSeconds)
                return
            } catch where Self.whyAwake(error) == "shown" && .now < end {
                // That it is not on screen here any more has another way, and can come later.
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Returns once its new process is there. That it can be typed into comes with `pane.sleep`.
    @discardableResult
    public func wake(paneKey: String, despite change: AxonEnvChange? = nil) async throws -> AxonWakeAnswer {
        let k = Self.escapePathSegment(paneKey), body = try JSONEncoder().encode(change.map { ["despite": $0.code] } ?? [:])
        let data = try await request(method: "POST", pathAndQuery: "/v1/panes/\(k)/wake", body: body, timeoutSeconds: Self.sleepTimeoutSeconds)
        return try JSONDecoder().decode(AxonWakeAnswer.self, from: data)
    }

    /// Axon keeps nothing of this, so the answer holds for the moment.
    public func takesText(paneKey: String, instance: String, conversation: String) async throws -> Bool {
        struct Answer: Decodable { let takesText: Bool }
        let k = Self.escapePathSegment(paneKey), body = try JSONEncoder().encode(["instance": instance, "conversation": conversation])
        return try await JSONDecoder().decode(Answer.self, from: request(method: "POST", pathAndQuery: "/v1/panes/\(k)/box", body: body)).takesText
    }

    /// Why an agent cannot sleep now, in the words of Nekox.
    @MainActor static func sleepRefusal(_ error: Error) -> String {
        // An Axon that knows nothing of sleep has nothing to say about it.
        if case AxonTransportError.httpStatus(code: 404, body: "") = error {
            return L10n.s("这台机器的 Axon 还不支持休眠，请先更新", "Axon on this machine knows nothing of sleep yet. Update it first")
        }
        guard let why = whyAwake(error) else { return extractServerErrorMessage(from: error) }
        return switch why {
        case "busy": L10n.s("它在干活，或者在等你回答", "It works, or it waits for your answer")
        case "child":
            if let program = refusal(error)?["program"] as? String {
                L10n.s("它启动的 \(program) 还在运行，认不准能不能结束", "\(program), which it has started, is still running and may be in use")
            } else { L10n.s("它还有后台任务在跑", "It still has something running in the background") }
        case "task": L10n.s("它还有后台任务在跑", "It still has something running in the background")
        case "request": L10n.s("它在等你确认", "It waits for your approval")
        case "queue": L10n.s("还有消息没送到", "Messages are still waiting for it")
        case "dispatch": L10n.s("它接的活还没做完", "A task that was given to it is still open")
        case "shown": L10n.s("它正在别的电脑或手机上打开着", "It is open on another computer or phone")
        case "draft": L10n.s("输入框里可能有没发的字", "Its input box may hold text that was not sent")
        case "options": L10n.s("认不准它的启动参数", "Its start options cannot be told for certain")
        case "changed": L10n.s("它刚刚有新动静", "Something has just happened there")
        case "no_agent": L10n.s("这个窗口里没有 Agent", "There is no agent in this window")
        default: L10n.s("醒来后没法接着原来的对话", "It could not go on with its conversation afterwards")
        }
    }

    private static func whyAwake(_ error: Error) -> String? { refusal(error)?["awake"] as? String }

    private static func refusal(_ error: Error) -> [String: Any]? {
        guard case let AxonTransportError.httpStatus(_, body) = error else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
    }

    private struct SleepSetting: Codable { var after: Int? }

    /// After how many seconds without use the agents of a machine go to sleep. Nil: never.
    public func sleepsAfter(hostID: String) async throws -> Int? {
        try await getJSON(SleepSetting.self, pathAndQuery: "/v1/machines/\(Self.escapePathSegment(hostID))/sleep").after
    }

    public func setSleepsAfter(_ seconds: Int?, hostID: String) async throws {
        _ = try await sendJSON(method: "POST", pathAndQuery: "/v1/machines/\(Self.escapePathSegment(hostID))/sleep", body: SleepSetting(after: seconds))
    }

    public func fetchPaneProcesses(paneKey: String) async throws -> AxonProcessesResponse {
        let k = Self.escapePathSegment(paneKey)
        return try await getJSON(AxonProcessesResponse.self, pathAndQuery: "/v1/panes/\(k)/processes")
    }

    public func peekPane(
        paneKey: String,
        lines: Int = 40,
        ansi: Bool = false,
        timeoutSeconds: TimeInterval = AxonControlClient.defaultRequestTimeoutSeconds
    ) async throws -> String {
        let k = Self.escapePathSegment(paneKey)
        let clamped = min(max(lines, 1), 2000)
        let resp = try await getJSON(
            AxonPeekResponse.self,
            pathAndQuery: "/v1/panes/\(k)/peek?lines=\(clamped)&ansi=\(ansi ? 1 : 0)",
            timeoutSeconds: timeoutSeconds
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
        // Nobody asks again soon for what came before.
        if snapshotRequests.taken > 0 { emitProjection() }
    }

    public func setOnImages(_ handler: (@Sendable (AxonImageEvent) -> Void)?) {
        onImages = handler
    }

    public func setOnDispatchesUpdate(_ handler: (@Sendable ([AxonDispatchEdge]) -> Void)?) {
        self.onDispatchesUpdate = handler
        if !projector.dispatchEdges.isEmpty { emitDispatches() }
    }

    public func setOnWorkersUpdate(_ handler: (@Sendable ([AxonWorker]) -> Void)?) {
        onWorkersUpdate = handler
        if hasAskedForWorkers { handler?(workers) }
    }

    /// Reads the workers of all hosts after `delay`. A later call replaces one that still waits.
    public func refreshWorkers(after delay: Duration = .milliseconds(400)) {
        // Not again after the stream was stopped.
        guard streamTask != nil else { return }
        workerRefreshTask?.cancel()
        workerRefreshTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.fetchWorkers()
        }
    }

    private func fetchWorkers() async {
        // An older axon has no workers and answers with an error.
        let reply = try? await getJSON(AxonWorkersResponse.self, pathAndQuery: "/v1/workers", timeoutSeconds: Self.pollingTimeoutSeconds)
        guard !Task.isCancelled else { return }
        if let reply {
            let silent = Set(reply.missing ?? [])
            let next = (reply.workers + workers.filter { silent.contains($0.hostID) }).filter(\.isListed)
                .sorted { $0.workerKey < $1.workerKey }
            if next != workers || !hasAskedForWorkers {
                hasAskedForWorkers = true
                workers = next
                onWorkersUpdate?(next)
            }
        }
        // Dispatches and reports have events. The rest has none, such as a worker that someone stopped or a host
        // that is back.
        refreshWorkers(after: workers.contains(where: \.isWorking) ? .seconds(5) : .seconds(30))
    }

    private func emitProjection() {
        projectionCoalesceTask?.cancel()
        projectionCoalesceTask = nil
        (changedSince, textIsDue) = (nil, nil)
        guard let onUpdate else { return }
        onUpdate(projector.makeSnapshots(), projector.windowsByKey)
    }

    private func scheduleProjectionEmit(isText: Bool) {
        let now = ContinuousClock.now
        if isText {
            // It comes along with whatever is told before.
            guard textIsDue == nil, changedSince == nil else { return }
            textIsDue = now + projectionTextDelay
        } else {
            changedSince = changedSince ?? now
        }
        let changeIsDue = changedSince.map { min(now + projectionCoalesceDelay, $0 + projectionLimit) }
        guard let due = [changeIsDue, textIsDue].compactMap(\.self).min() else { return }
        // One event right after the other would put off a task again and again.
        guard due > now else { return emitProjection() }
        projectionCoalesceTask?.cancel()
        projectionCoalesceTask = Task { [weak self] in
            do {
                try await Task.sleep(until: due, clock: .continuous)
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

    private func emitImages(_ event: AxonImageEvent) {
        onImages?(event)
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
                    try await self.fetchTopology()
                    _ = try? await self.fetchDispatches(activeOnly: false, limit: 100)
                    try Task.checkCancellation()
                    await self.refreshWorkers(after: .zero)
                    backoffMs = 300
                    await self.emitImages(.connected)
                    try await self.runWebSocketLoop()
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
        workerRefreshTask?.cancel()
        workerRefreshTask = nil
        projectionCoalesceTask?.cancel()
        projectionCoalesceTask = nil
        (changedSince, textIsDue) = (nil, nil)
        hostsTask?.cancel()
        hostsTask = nil
        isStreamOpen = false
        activeUDSStream?.close()
        activeUDSStream = nil
        activeWSStream?.cancel(with: .normalClosure, reason: nil)
        activeWSStream = nil
    }

    private func runWebSocketLoop() async throws {
        // Another snapshot than the one that was asked for here can have come last.
        let afterSeq = projector.latestSeq
        switch endpoint {
        case let .unixSocket(path, token):
            try await runUnixEventWS(socketPath: path, token: token, afterSeq: afterSeq)
        case let .remote(baseURL, token, deviceID, _, _):
            try await runRemoteEventWS(baseURL: baseURL, token: token, deviceID: deviceID, afterSeq: afterSeq)
        }
    }

    private func runUnixEventWS(socketPath: String, token: String, afterSeq: Int64) async throws {
        let silence = pace.silence
        let fd: AxonRawFD = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let conn = try AxonRawFD.connectUnix(path: socketPath)
                    conn.applyTimeouts(seconds: silence)
                    try conn.performWebSocketHandshake(
                        // No session is open in the sense of Axon: the terminals have their own streams, and only the images
                        // among the messages are of use here.
                        pathAndQuery: "/v1/ws?after_seq=\(afterSeq)&focus=",
                        headers: LocalAxon.own.withLock { $0 }.headers(socket: socketPath, token: token)
                    )
                    cont.resume(returning: conn)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        // Another one can have begun meanwhile.
        guard !Task.isCancelled else { return fd.close() }
        activeUDSStream = fd
        isStreamOpen = true
        askForMissedHosts()
        defer {
            fd.close()
            if activeUDSStream === fd {
                activeUDSStream = nil
                isStreamOpen = false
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

        try Task.checkCancellation()
        let wsTask = urlSession.webSocketTask(with: request)
        wsTask.maximumMessageSize = 2 * 1024 * 1024
        activeWSStream = wsTask
        let check = Task { [weak self, pace] in
            // A connection that is dead, as after a sleep, does not say so.
            while await Self.answers(wsTask, within: pace.patience) {
                guard let self else { return }
                await self.noteAnswer(on: wsTask)
                guard (try? await Task.sleep(for: pace.check)) != nil else { return }
            }
            if !Task.isCancelled { wsTask.cancel(with: .goingAway, reason: nil) }
        }
        defer {
            check.cancel()
            wsTask.cancel(with: .normalClosure, reason: nil)
            if activeWSStream === wsTask {
                activeWSStream = nil
                isStreamOpen = false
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

    private func noteAnswer(on stream: URLSessionWebSocketTask) {
        guard activeWSStream === stream else { return }
        isStreamOpen = true
        askForMissedHosts()
    }

    private static func answers(_ stream: URLSessionWebSocketTask, within patience: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            // It can be called twice when the connection fails.
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: continuation)
            @Sendable func answer(_ isThere: Bool) {
                waiting.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }?.resume(returning: isThere)
            }
            stream.sendPing { answer($0 == nil) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + patience) { answer(false) }
        }
    }

    func handleEventData(_ data: Data) async {
        guard let envelope = try? JSONDecoder().decode(AxonEventHead.self, from: data) else {
            return
        }
        // Agents add to the timeline all the time, so look before decoding again.
        if envelope.type == "timeline.append", let sessionID = envelope.sessionId, data.range(of: Data("axon_send".utf8)) != nil {
            let item = AxonTimelineItem.ofEvent(data)
            if let images = item?.sentImages, !images.isEmpty { emitImages(.sent(sessionID: sessionID, images: images)) }
            if let documents = item?.sentDocuments, !documents.isEmpty { emitImages(.sentDocuments(sessionID: sessionID, documents)) }
        }
        if ["dispatch.status", "channel.appended", "reply.status"].contains(envelope.type) { refreshWorkers() }
        guard AxonTopologyProjector.listEvents.contains(envelope.type), let event = AxonEventEnvelope(event: data) else { return }
        switch projector.take(event) {
        case .none:
            break
        case .resync:
            // Until there is one, every round of polling asks for it.
            snapshotAt = nil
            snapshotRequests.late = snapshotRequests.count
            _ = try? await fetchTopology()
            _ = try? await fetchDispatches(activeOnly: false, limit: 100)
            refreshWorkers(after: .zero)
        case .returned:
            askForMissedHosts()
        case .changed where envelope.type == "dispatch.status":
            emitDispatches()
        case .changed:
            scheduleProjectionEmit(isText: false)
        case .text:
            scheduleProjectionEmit(isText: true)
        }
    }
}
