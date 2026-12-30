import Foundation
import Network
import Security

// MARK: - QUIC Control Stream 0 Framing (4B big-endian len prefix + JSON, 1..8192 bytes)

public enum AxonQuicError: Error, LocalizedError, Equatable, Sendable {
    case invalidAddress(String)
    case invalidControlFrameLength(Int)
    case invalidControlReply(String)
    case authenticationFailed
    case unnegotiatedCompression
    case connectTimeout
    case streamClosed
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidAddress(addr): "invalid QUIC address: \(addr)"
        case let .invalidControlFrameLength(len): "invalid QUIC control frame length: \(len)"
        case let .invalidControlReply(msg): "invalid QUIC control reply: \(msg)"
        case .authenticationFailed: "QUIC authentication failed"
        case .unnegotiatedCompression: "received unnegotiated ZSTD-compressed terminal frame"
        case .connectTimeout: "QUIC connection timed out"
        case .streamClosed: "QUIC stream closed"
        case let .protocolError(msg): "QUIC protocol error: \(msg)"
        }
    }
}

public struct AxonQuicAuthRequest: Encodable, Sendable, Equatable {
    public let mode: String = "client"
    public let token: String
    public let zstd: Bool

    public init(token: String, zstd: Bool = false) {
        self.token = token
        self.zstd = zstd
    }
}

public struct AxonQuicAuthReply: Decodable, Sendable, Equatable {
    public let ok: Bool
    public let zstd: Bool?
    public let error: String?
}

public enum AxonQuicControlFraming: Sendable {
    public static let minLength = 1
    public static let maxLength = 8192
    public static let alpn = "axon-term-quic-v1"
    public static let maxUDPPayloadSize: Int = 1200
    public static let initialMaxStreamData: Int = 256 * 1024
    public static let initialMaxData: Int = 16 * 1024 * 1024
    public static let dialTimeoutMs: UInt64 = 900
    public static let authTimeoutSeconds: TimeInterval = 5.0

    public static let admissionErrorCodes: Set<String> = [
        "duplicate_pane",
        "invalid_stream_id",
        "unexpected_frame",
    ]

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let json = try JSONEncoder().encode(value)
        guard json.count >= minLength, json.count <= maxLength else {
            throw AxonQuicError.invalidControlFrameLength(json.count)
        }
        var out = Data()
        out.reserveCapacity(4 + json.count)
        var beLen = UInt32(json.count).bigEndian
        withUnsafeBytes(of: &beLen) { out.append(contentsOf: $0) }
        out.append(json)
        return out
    }

    public static func decodeLengthPrefix(_ header: Data) throws -> Int {
        guard header.count == 4 else {
            throw AxonQuicError.invalidControlFrameLength(header.count)
        }
        let base = header.startIndex
        let len = (UInt32(header[base]) << 24)
            | (UInt32(header[base + 1]) << 16)
            | (UInt32(header[base + 2]) << 8)
            | UInt32(header[base + 3])
        let count = Int(len)
        guard count >= minLength, count <= maxLength else {
            throw AxonQuicError.invalidControlFrameLength(count)
        }
        return count
    }

    public static func parseAuthReply(_ data: Data) throws -> AxonQuicAuthReply {
        let reply: AxonQuicAuthReply
        do {
            reply = try JSONDecoder().decode(AxonQuicAuthReply.self, from: data)
        } catch {
            throw AxonQuicError.invalidControlReply(String(describing: error))
        }
        guard reply.ok else {
            throw AxonQuicError.authenticationFailed
        }
        return reply
    }

    /// Parses `host:port` or `[ipv6]:port` into `(host, port)`.
    public static func parseHostPort(_ raw: String) throws -> (host: String, port: UInt16) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AxonQuicError.invalidAddress(raw)
        }
        if trimmed.hasPrefix("["), let closeBracket = trimmed.firstIndex(of: "]") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closeBracket])
            let after = trimmed[trimmed.index(after: closeBracket)...]
            guard after.hasPrefix(":"), let port = UInt16(after.dropFirst()), port > 0, !host.isEmpty else {
                throw AxonQuicError.invalidAddress(raw)
            }
            return (host, port)
        }
        guard let lastColon = trimmed.lastIndex(of: ":") else {
            throw AxonQuicError.invalidAddress(raw)
        }
        let host = String(trimmed[..<lastColon])
        let portStr = String(trimmed[trimmed.index(after: lastColon)...])
        guard !host.isEmpty, let port = UInt16(portStr), port > 0 else {
            throw AxonQuicError.invalidAddress(raw)
        }
        return (host, port)
    }

    /// Validates an incoming raw QUIC frame header and rejects unnegotiated compression flags.
    public static func validateFrameHeader(_ header: Data, negotiatedZstd: Bool) throws -> AxonTermFrameHeader {
        guard header.count >= AxonTermFrame.headerLength else {
            throw AxonTermFrameError.truncatedHeader
        }
        let base = header.startIndex
        let flags = (UInt16(header[base + 2]) << 8) | UInt16(header[base + 3])
        if (flags & AxonTermFrame.flagZstdCompressed) != 0 && !negotiatedZstd {
            throw AxonQuicError.unnegotiatedCompression
        }
        return try AxonTermFrame.decodeHeader(header)
    }
}

// MARK: - Buffered Reader over NWConnection

private final class NWConnectionStreamReader: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private let lock = NSLock()

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func readExact(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        while true {
            if let ready = lock.withLock({ () -> Data? in
                guard buffer.count >= count else { return nil }
                let slice = Data(buffer.prefix(count))
                buffer.removeFirst(count)
                return slice
            }) {
                return ready
            }
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { content, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                        return
                    }
                    if let content, !content.isEmpty {
                        cont.resume(returning: content)
                        return
                    }
                    if isComplete {
                        cont.resume(throwing: AxonQuicError.streamClosed)
                        return
                    }
                    cont.resume(throwing: AxonQuicError.streamClosed)
                }
            }
            lock.withLock {
                buffer.append(chunk)
            }
        }
    }
}

// MARK: - Direct QUIC Terminal Transport (NWMultiplexGroup + NWConnectionGroup)

private final class QuicResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    func claim() -> Bool {
        lock.withLock {
            if resumed { return false }
            resumed = true
            return true
        }
    }
}

public final class AxonQuicTermTransport: AxonTermTransport, @unchecked Sendable {
    private let baseURL: URL
    private let quicAddr: String
    private let token: String
    private let authTimeoutSeconds: TimeInterval
    private let queue = DispatchQueue(label: "com.nekox.axon.quic-term", qos: .userInteractive)

    private let stateLock = NSLock()
    private var group: NWConnectionGroup?
    private var tabConnection: NWConnection?
    private var tabReader: NWConnectionStreamReader?
    private var negotiatedZstd = false
    private var closed = false

    public init(
        baseURL: URL,
        quicAddr: String,
        token: String,
        authTimeoutSeconds: TimeInterval = AxonQuicControlFraming.authTimeoutSeconds
    ) {
        self.baseURL = baseURL
        self.quicAddr = quicAddr
        self.token = token
        self.authTimeoutSeconds = max(0.1, authTimeoutSeconds)
    }

    public func connect() async throws {
        let (targetHost, targetPort) = try AxonQuicControlFraming.parseHostPort(quicAddr)
        guard let nwPort = NWEndpoint.Port(rawValue: targetPort) else {
            throw AxonQuicError.invalidAddress(quicAddr)
        }
        let tlsServerName = baseURL.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? targetHost

        let quicOptions = NWProtocolQUIC.Options(alpn: [AxonQuicControlFraming.alpn])
        quicOptions.maxUDPPayloadSize = AxonQuicControlFraming.maxUDPPayloadSize
        quicOptions.initialMaxStreamDataBidirectionalLocal = AxonQuicControlFraming.initialMaxStreamData
        quicOptions.initialMaxData = AxonQuicControlFraming.initialMaxData

        // Preserve strict TLS 1.3 verification and SNI hostname matching even when dialing a Tailscale IP.
        let secOptions = quicOptions.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(secOptions, .TLSv13)
        tlsServerName.withCString { cStr in
            sec_protocol_options_set_tls_server_name(secOptions, cStr)
        }

        let parameters = NWParameters(quic: quicOptions)
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(targetHost), port: nwPort)
        let multiplex = NWMultiplexGroup(to: endpoint)
        let connGroup = NWConnectionGroup(with: multiplex, using: parameters)

        stateLock.withLock {
            self.group = connGroup
            self.closed = false
        }

        try await waitGroupReady(connGroup)

        // Stream 0: client auth handshake within `authTimeoutSeconds` (zstd=false until streaming decoder is added).
        guard let controlConn = NWConnection(from: connGroup) else {
            throw AxonQuicError.streamClosed
        }
        let reply = try await performAuthHandshake(on: controlConn, timeoutSeconds: authTimeoutSeconds)
        controlConn.cancel()

        // Dedicated bidirectional stream for this tab.
        guard let streamConn = NWConnection(from: connGroup) else {
            throw AxonQuicError.streamClosed
        }
        try await waitConnectionReady(streamConn)
        let reader = NWConnectionStreamReader(connection: streamConn, queue: queue)

        stateLock.withLock {
            self.negotiatedZstd = (reply.zstd == true) && false // client requested zstd=false
            self.tabConnection = streamConn
            self.tabReader = reader
        }
    }

    public func send(_ frame: AxonTermFrame) async throws {
        let encoded = try frame.encode()
        guard let conn = stateLock.withLock({ closed ? nil : tabConnection }) else {
            throw AxonFrameNotSent(reason: AxonQuicError.streamClosed)
        }
        switch conn.state {
        case .failed, .cancelled: throw AxonFrameNotSent(reason: AxonQuicError.streamClosed)
        default: break
        }
        try await sendRaw(encoded, on: conn, isComplete: false)
    }

    public func receive() async throws -> AxonTermFrame {
        let (reader, zstd) = stateLock.withLock { (closed ? nil : tabReader, negotiatedZstd) }
        guard let reader else {
            throw AxonQuicError.streamClosed
        }
        let headerData = try await reader.readExact(AxonTermFrame.headerLength)
        let header = try AxonQuicControlFraming.validateFrameHeader(headerData, negotiatedZstd: zstd)
        let body = header.payloadLength > 0 ? try await reader.readExact(Int(header.payloadLength)) : Data()
        var full = Data()
        full.reserveCapacity(AxonTermFrame.headerLength + body.count)
        full.append(headerData)
        full.append(body)
        return try AxonTermFrame.decode(full)
    }

    public func close() {
        let (conn, grp) = stateLock.withLock { () -> (NWConnection?, NWConnectionGroup?) in
            closed = true
            let c = tabConnection
            let g = group
            tabConnection = nil
            tabReader = nil
            group = nil
            return (c, g)
        }
        conn?.cancel()
        grp?.cancel()
    }

    // MARK: - NW Helpers

    private func performAuthHandshake(on controlConn: NWConnection, timeoutSeconds: TimeInterval) async throws -> AxonQuicAuthReply {
        let timeoutNs = UInt64(max(100, Int(timeoutSeconds * 1000))) * 1_000_000
        let tokenValue = self.token
        let queueRef = self.queue
        let once = QuicResumeOnce()
        var authTask: Task<Void, Never>?
        var timerTask: Task<Void, Never>?
        defer {
            authTask?.cancel()
            timerTask?.cancel()
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AxonQuicAuthReply, Error>) in
            authTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else {
                    if once.claim() { cont.resume(throwing: AxonQuicError.streamClosed) }
                    return
                }
                do {
                    try await self.waitConnectionReady(controlConn)
                    let authBytes = try AxonQuicControlFraming.encode(AxonQuicAuthRequest(token: tokenValue, zstd: false))
                    try await self.sendRaw(authBytes, on: controlConn, isComplete: true)
                    let controlReader = NWConnectionStreamReader(connection: controlConn, queue: queueRef)
                    let replyLenBytes = try await controlReader.readExact(4)
                    let replyLen = try AxonQuicControlFraming.decodeLengthPrefix(replyLenBytes)
                    let replyBody = try await controlReader.readExact(replyLen)
                    let reply = try AxonQuicControlFraming.parseAuthReply(replyBody)
                    if once.claim() {
                        cont.resume(returning: reply)
                    }
                } catch {
                    if once.claim() {
                        cont.resume(throwing: error)
                    }
                }
            }
            timerTask = Task.detached(priority: .userInitiated) {
                do {
                    try await Task.sleep(nanoseconds: timeoutNs)
                } catch {
                    return
                }
                if once.claim() {
                    controlConn.cancel()
                    cont.resume(throwing: AxonQuicError.connectTimeout)
                }
            }
        }
    }

    private func waitGroupReady(_ connGroup: NWConnectionGroup) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = QuicResumeOnce()
                connGroup.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.claim() { cont.resume() }
                    case let .failed(err):
                        if once.claim() { cont.resume(throwing: err) }
                    case .cancelled:
                        if once.claim() { cont.resume(throwing: AxonQuicError.streamClosed) }
                    default:
                        break
                    }
                }
                connGroup.start(queue: queue)
            }
        } onCancel: {
            connGroup.cancel()
        }
    }

    private func waitConnectionReady(_ conn: NWConnection) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = QuicResumeOnce()
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.claim() { cont.resume() }
                    case let .failed(err):
                        if once.claim() { cont.resume(throwing: err) }
                    case .cancelled:
                        if once.claim() { cont.resume(throwing: AxonQuicError.streamClosed) }
                    default:
                        break
                    }
                }
                conn.start(queue: queue)
            }
        } onCancel: {
            conn.cancel()
        }
    }

    private func sendRaw(_ data: Data, on conn: NWConnection, isComplete: Bool) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, isComplete: isComplete, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }
}

// MARK: - Prefer-QUIC Transport with 900ms Automatic WSS Fallback

public final class AxonPreferQuicTermTransport: AxonTermTransport, @unchecked Sendable {
    public let dialTimeoutMs: UInt64
    private let quicFactory: @Sendable () -> any AxonTermTransport
    private let fallbackFactory: @Sendable () -> any AxonTermTransport
    private let lock = NSLock()
    private var active: (any AxonTermTransport)?
    public private(set) var isUsingQuic: Bool = false

    public init(
        baseURL: URL,
        quicAddr: String,
        token: String,
        deviceID: String,
        dialTimeoutMs: UInt64 = AxonQuicControlFraming.dialTimeoutMs,
        fallback: AxonWebSocketTermTransport? = nil
    ) {
        self.dialTimeoutMs = dialTimeoutMs
        self.quicFactory = {
            AxonQuicTermTransport(baseURL: baseURL, quicAddr: quicAddr, token: token)
        }
        let capturedFallback = fallback
        self.fallbackFactory = {
            capturedFallback ?? AxonWebSocketTermTransport(baseURL: baseURL, token: token, deviceID: deviceID)
        }
    }

    public init(
        dialTimeoutMs: UInt64 = AxonQuicControlFraming.dialTimeoutMs,
        quicFactory: @escaping @Sendable () -> any AxonTermTransport,
        fallbackFactory: @escaping @Sendable () -> any AxonTermTransport
    ) {
        self.dialTimeoutMs = dialTimeoutMs
        self.quicFactory = quicFactory
        self.fallbackFactory = fallbackFactory
    }

    public func connect() async throws {
        let quic = quicFactory()
        let timeoutMs = dialTimeoutMs
        let once = QuicResumeOnce()
        var dialTask: Task<Void, Never>?
        var timerTask: Task<Void, Never>?
        let quicSucceeded: Bool
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                dialTask = Task.detached(priority: .userInitiated) {
                    do {
                        try await quic.connect()
                        if once.claim() {
                            cont.resume()
                        } else {
                            quic.close()
                        }
                    } catch {
                        if once.claim() {
                            cont.resume(throwing: error)
                        }
                    }
                }
                timerTask = Task.detached(priority: .userInitiated) {
                    do {
                        try await Task.sleep(for: .milliseconds(timeoutMs))
                    } catch {
                        return
                    }
                    if once.claim() {
                        quic.close()
                        cont.resume(throwing: AxonQuicError.connectTimeout)
                    }
                }
            }
            dialTask?.cancel()
            timerTask?.cancel()
            quicSucceeded = true
        } catch {
            dialTask?.cancel()
            timerTask?.cancel()
            quic.close()
            quicSucceeded = false
        }

        if quicSucceeded {
            lock.withLock {
                active = quic
                isUsingQuic = true
            }
            return
        }

        let ws = fallbackFactory()
        try await ws.connect()
        lock.withLock {
            active = ws
            isUsingQuic = false
        }
    }

    public func send(_ frame: AxonTermFrame) async throws {
        guard let current = lock.withLock({ active }) else {
            throw AxonFrameNotSent(reason: AxonQuicError.streamClosed)
        }
        try await current.send(frame)
    }

    public func receive() async throws -> AxonTermFrame {
        guard let current = lock.withLock({ active }) else {
            throw AxonQuicError.streamClosed
        }
        return try await current.receive()
    }

    public func close() {
        let current = lock.withLock { () -> (any AxonTermTransport)? in
            let prev = active
            active = nil
            isUsingQuic = false
            return prev
        }
        current?.close()
    }
}
