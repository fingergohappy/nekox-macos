import CryptoKit
import Darwin
import Foundation

// MARK: - Endpoint Configuration

public enum AxonEndpoint: Sendable, Equatable {
    case unixSocket(path: String, token: String = "")
    case remote(baseURL: URL, token: String, deviceID: String, quicAddr: String = "", preferQuic: Bool = true)

    public static let defaultSocketRelativePath = ".local/state/axon/axon.sock"

    public static func expandTilde(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "~" || trimmed.hasPrefix("~/") else { return trimmed }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if trimmed == "~" { return home }
        return home + String(trimmed.dropFirst())
    }

    public static func fromConfig(
        _ config: NekoxConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AxonEndpoint? {
        var token = config.axonToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            token = environment["AXON_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let sock = config.axonSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sock.isEmpty {
            return .unixSocket(path: expandTilde(sock), token: token)
        }
        let rawURL = config.axonURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !rawURL.isEmpty, let url = URL(string: rawURL) {
            let deviceID = config.axonDeviceID.trimmingCharacters(in: .whitespacesAndNewlines)
            let quicAddr = config.axonQuicAddr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .remote(
                baseURL: url,
                token: token,
                deviceID: deviceID,
                quicAddr: quicAddr,
                preferQuic: config.axonPreferQuic
            )
        }
        return nil
    }
}

public enum AxonTransportError: Error, LocalizedError, Sendable {
    case invalidSocketPath(String)
    case connectFailed(errno: Int32, path: String)
    case socketClosed
    case timeout(TimeInterval)
    case ioError(errno: Int32)
    case invalidHTTPResponse(String)
    case httpStatus(code: Int, body: String)
    case invalidURL(String)
    case webSocketProtocolError(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidSocketPath(p): "invalid axon unix socket path: \(p)"
        case let .connectFailed(e, p): "failed to connect to axon socket \(p): \(String(cString: strerror(e)))"
        case .socketClosed: "axon connection closed"
        case let .timeout(s): "axon unix socket timed out after \(String(format: "%.1f", s))s"
        case let .ioError(e): "axon socket I/O error: \(String(cString: strerror(e)))"
        case let .invalidHTTPResponse(m): "invalid axon HTTP response: \(m)"
        case let .httpStatus(code, body):
            body.isEmpty ? "axon HTTP \(code)" : "axon HTTP \(code): \(body)"
        case let .invalidURL(u): "invalid axon URL: \(u)"
        case let .webSocketProtocolError(m): "axon WebSocket error: \(m)"
        }
    }
}

// MARK: - Low-level POSIX AF_UNIX Socket Stream

final class AxonRawFD: @unchecked Sendable {
    private let lock = NSLock()
    private let fd: Int32
    private var isClosed = false
    private var readBuffer = Data()
    private var timeoutSeconds: TimeInterval?

    init(fd: Int32, initialBuffer: Data = Data()) {
        self.fd = fd
        self.readBuffer = initialBuffer
    }

    /// Only now can nobody be reading or writing: before, the system could give the number to another file.
    deinit {
        close()
        if fd >= 0 { Darwin.close(fd) }
    }

    static func connectUnix(path: String) throws -> AxonRawFD {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw AxonTransportError.connectFailed(errno: errno, path: path)
        }
        // Prevent SIGPIPE when peer closes abruptly.
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < maxPathLen else {
            Darwin.close(fd)
            throw AxonTransportError.invalidSocketPath(path)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0 ..< pathBytes.count {
                raw[i] = pathBytes[i]
            }
            raw[pathBytes.count] = 0
        }

        let connectRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRC == 0 else {
            let err = errno
            Darwin.close(fd)
            throw AxonTransportError.connectFailed(errno: err, path: path)
        }
        return AxonRawFD(fd: fd)
    }

    /// Ends the connection for both sides, and whoever waits for it.
    func close() {
        lock.withLock {
            guard !isClosed, fd >= 0 else { return }
            isClosed = true
            Darwin.shutdown(fd, SHUT_RDWR)
        }
    }

    func currentFD() -> Int32 {
        lock.withLock { isClosed ? -1 : fd }
    }

    func applyTimeouts(seconds: TimeInterval) {
        let clamped = max(0.05, seconds)
        let sock = currentFD()
        guard sock >= 0 else { return }
        let whole = Int(clamped)
        let usec = Int32((clamped - TimeInterval(whole)) * 1_000_000)
        var tv = timeval(tv_sec: whole, tv_usec: usec)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, size)
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, size)
        lock.withLock {
            timeoutSeconds = clamped
        }
    }

    private func mapIOError(_ err: Int32) -> AxonTransportError {
        if err == EAGAIN || err == EWOULDBLOCK, let secs = lock.withLock({ timeoutSeconds }) {
            return .timeout(secs)
        }
        return .ioError(errno: err)
    }

    func writeAll(_ data: Data) throws {
        var hasBegun = false
        try writeAll(data, hasBegun: &hasBegun)
    }

    /// `hasBegun`: some of it can be out. An error says nothing of that: the system gives the same one if it has taken a part before.
    func writeAll(_ data: Data, hasBegun: inout Bool) throws {
        guard !data.isEmpty else { return }
        let sock = currentFD()
        guard sock >= 0 else { throw AxonTransportError.socketClosed }
        var peer = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        if poll(&peer, 1, 0) > 0, peer.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { throw AxonTransportError.socketClosed }
        hasBegun = true
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.send(sock, base.advanced(by: offset), raw.count - offset, 0)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw mapIOError(errno)
                }
                if written == 0 {
                    throw AxonTransportError.socketClosed
                }
                offset += written
            }
        }
    }

    func readExact(_ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        if readBuffer.count >= count {
            let slice = Data(readBuffer.prefix(count))
            readBuffer.removeFirst(count)
            return slice
        }
        var out = Data()
        out.reserveCapacity(count)
        if !readBuffer.isEmpty {
            out.append(readBuffer)
            readBuffer.removeAll(keepingCapacity: true)
        }
        let sock = currentFD()
        guard sock >= 0 else { throw AxonTransportError.socketClosed }
        var temp = [UInt8](repeating: 0, count: min(65_536, max(4096, count - out.count)))
        while out.count < count {
            let remaining = count - out.count
            let toRead = min(temp.count, remaining)
            let n = Darwin.recv(sock, &temp, toRead, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw mapIOError(errno)
            }
            if n == 0 {
                throw AxonTransportError.socketClosed
            }
            out.append(contentsOf: temp[0 ..< n])
        }
        return out
    }

    func readUntil(_ delimiter: Data, maxBytes: Int = 65_536) throws -> Data {
        let sock = currentFD()
        guard sock >= 0 else { throw AxonTransportError.socketClosed }
        var temp = [UInt8](repeating: 0, count: 4096)
        while true {
            if let range = readBuffer.range(of: delimiter) {
                let head = Data(readBuffer[..<range.upperBound])
                readBuffer.removeSubrange(..<range.upperBound)
                return head
            }
            if readBuffer.count > maxBytes {
                throw AxonTransportError.invalidHTTPResponse("header exceeds limit")
            }
            let n = Darwin.recv(sock, &temp, temp.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw mapIOError(errno)
            }
            if n == 0 {
                throw AxonTransportError.socketClosed
            }
            readBuffer.append(contentsOf: temp[0 ..< n])
        }
    }

    func readRemaining() throws -> Data {
        var out = readBuffer
        readBuffer.removeAll(keepingCapacity: false)
        let sock = currentFD()
        guard sock >= 0 else { return out }
        var temp = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.recv(sock, &temp, temp.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw mapIOError(errno)
            }
            if n == 0 { break }
            out.append(contentsOf: temp[0 ..< n])
        }
        return out
    }

    func drainBuffered() -> Data {
        let data = readBuffer
        readBuffer.removeAll(keepingCapacity: false)
        return data
    }

    // MARK: - HTTP/1.1 Helpers over UDS

    struct HTTPResponseHead: Sendable {
        let statusCode: Int
        let headers: [String: String]
    }

    func readHTTPResponseHead() throws -> HTTPResponseHead {
        let rawHead = try readUntil(Data("\r\n\r\n".utf8))
        guard let headText = String(data: rawHead, encoding: .utf8) else {
            throw AxonTransportError.invalidHTTPResponse("non-UTF8 header")
        }
        let lines = headText.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        guard let statusLine = lines.first else {
            throw AxonTransportError.invalidHTTPResponse("missing status line")
        }
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let code = Int(parts[1]) else {
            throw AxonTransportError.invalidHTTPResponse("bad status line: \(statusLine)")
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        return HTTPResponseHead(statusCode: code, headers: headers)
    }

    func readHTTPBody(head: HTTPResponseHead) throws -> Data {
        if let te = head.headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
            var body = Data()
            while true {
                let sizeLineData = try readUntil(Data("\r\n".utf8))
                guard let sizeLine = String(data: sizeLineData, encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    let chunkSize = Int(sizeLine.split(separator: ";").first.map(String.init) ?? "", radix: 16)
                else {
                    throw AxonTransportError.invalidHTTPResponse("bad chunk size")
                }
                if chunkSize == 0 {
                    _ = try readExact(2) // trailing CRLF
                    break
                }
                body.append(try readExact(chunkSize))
                _ = try readExact(2) // chunk CRLF
            }
            return body
        }
        if let lenStr = head.headers["content-length"], let contentLen = Int(lenStr) {
            return try readExact(contentLen)
        }
        if head.statusCode == 204 || head.statusCode == 304 {
            return Data()
        }
        return try readRemaining()
    }

    static func performUnixHTTP(
        socketPath: String,
        method: String,
        pathAndQuery: String,
        body: Data? = nil,
        contentType: String = "application/json",
        headers: [String: String] = [:],
        timeoutSeconds: TimeInterval = 25.0
    ) throws -> (statusCode: Int, body: Data) {
        let conn = try connectUnix(path: socketPath)
        defer { conn.close() }
        conn.applyTimeouts(seconds: timeoutSeconds)

        var req = "\(method) \(pathAndQuery) HTTP/1.1\r\n"
        req += "Host: localhost\r\n"
        req += "Connection: close\r\n"
        for (k, v) in headers {
            req += "\(k): \(v)\r\n"
        }
        if let body {
            req += "Content-Type: \(contentType)\r\n"
            req += "Content-Length: \(body.count)\r\n"
        }
        req += "\r\n"

        var wire = Data(req.utf8)
        if let body {
            wire.append(body)
        }
        try conn.writeAll(wire)

        let head = try conn.readHTTPResponseHead()
        let respBody = try conn.readHTTPBody(head: head)
        return (head.statusCode, respBody)
    }

    // MARK: - Minimal RFC 6455 Client over UDS (for /v1/ws event stream)

    func sendWSFrame(opcode: UInt8, payload: Data) throws {
        var mask = [UInt8](repeating: 0, count: 4)
        for i in 0 ..< 4 { mask[i] = UInt8.random(in: 0 ... 255) }

        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))
        let len = payload.count
        if len < 126 {
            frame.append(0x80 | UInt8(len))
        } else if len <= 65_535 {
            frame.append(0x80 | 126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(0x80 | 127)
            var be = UInt64(len).bigEndian
            withUnsafeBytes(of: &be) { frame.append(contentsOf: $0) }
        }
        frame.append(contentsOf: mask)
        var masked = [UInt8](repeating: 0, count: len)
        payload.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0 ..< len {
                masked[i] = raw[i] ^ mask[i & 3]
            }
        }
        frame.append(contentsOf: masked)
        try writeAll(frame)
    }

    func readWSFrame(
        maxPayload: Int = AxonTermFrame.maxPayloadLength + AxonTermFrame.headerLength
    ) throws -> (fin: Bool, opcode: UInt8, payload: Data) {
        let header = try readExact(2)
        let fin = (header[0] & 0x80) != 0
        let opcode = header[0] & 0x0F
        let isMasked = (header[1] & 0x80) != 0
        var payloadLen = UInt64(header[1] & 0x7F)
        if payloadLen == 126 {
            let ext = try readExact(2)
            payloadLen = (UInt64(ext[0]) << 8) | UInt64(ext[1])
        } else if payloadLen == 127 {
            let ext = try readExact(8)
            payloadLen = 0
            for i in 0 ..< 8 {
                payloadLen = (payloadLen << 8) | UInt64(ext[i])
            }
        }
        guard payloadLen <= UInt64(max(0, maxPayload)) else {
            throw AxonTransportError.webSocketProtocolError("frame exceeds max size")
        }
        let maskKey: Data? = isMasked ? try readExact(4) : nil
        var payload = payloadLen > 0 ? try readExact(Int(payloadLen)) : Data()
        if let maskKey {
            var unmasked = [UInt8](repeating: 0, count: payload.count)
            payload.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for i in 0 ..< raw.count {
                    unmasked[i] = raw[i] ^ maskKey[i & 3]
                }
            }
            payload = Data(unmasked)
        }
        return (fin, opcode, payload)
    }

    func performWebSocketHandshake(pathAndQuery: String, headers: [String: String] = [:]) throws {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        for i in 0 ..< 16 { keyBytes[i] = UInt8.random(in: 0 ... 255) }
        let wsKey = Data(keyBytes).base64EncodedString()

        var req = "GET \(pathAndQuery) HTTP/1.1\r\n"
        req += "Host: localhost\r\n"
        req += "Upgrade: websocket\r\n"
        req += "Connection: Upgrade\r\n"
        req += "Sec-WebSocket-Version: 13\r\n"
        req += "Sec-WebSocket-Key: \(wsKey)\r\n"
        for (k, v) in headers {
            req += "\(k): \(v)\r\n"
        }
        req += "\r\n"
        try writeAll(Data(req.utf8))

        let head = try readHTTPResponseHead()
        guard head.statusCode == 101 else {
            let body = (try? readHTTPBody(head: head)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            throw AxonTransportError.httpStatus(code: head.statusCode, body: body)
        }
        let expectedHash = Insecure.SHA1.hash(data: Data((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        let expectedAccept = Data(expectedHash).base64EncodedString()
        if let actualAccept = head.headers["sec-websocket-accept"], actualAccept != expectedAccept {
            throw AxonTransportError.webSocketProtocolError("mismatched Sec-WebSocket-Accept")
        }
    }
}

// MARK: - Terminal Stream Transport Abstraction (/v1/ws/term)

/// Nothing of the frame went out, so it can be sent again. After any other error of `send` nobody knows whether it has arrived.
struct AxonFrameNotSent: Error {
    let reason: any Error
}

public protocol AxonTermTransport: AnyObject, Sendable {
    func connect() async throws
    /// Throws `AxonFrameNotSent` only if that is certain.
    func send(_ frame: AxonTermFrame) async throws
    func receive() async throws -> AxonTermFrame
    func close()
}

/// Raw binary `Upgrade: axon-term` stream over local Unix domain socket.
public final class AxonUnixTermTransport: AxonTermTransport, @unchecked Sendable {
    private let socketPath: String
    private let stateLock = NSLock()
    private var conn: AxonRawFD?
    private let writeQueue = DispatchQueue(label: "com.nekox.axon.uds-term-write", qos: .userInteractive)
    private let readQueue = DispatchQueue(label: "com.nekox.axon.uds-term-read", qos: .userInteractive)

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    public func connect() async throws {
        let path = socketPath
        let opened: AxonRawFD = try await withCheckedThrowingContinuation { cont in
            readQueue.async {
                do {
                    let fd = try AxonRawFD.connectUnix(path: path)
                    let req = [
                        "GET /v1/ws/term HTTP/1.1",
                        "Host: localhost",
                        "Connection: Upgrade",
                        "Upgrade: axon-term",
                        "",
                        "",
                    ].joined(separator: "\r\n")
                    try fd.writeAll(Data(req.utf8))
                    let head = try fd.readHTTPResponseHead()
                    guard head.statusCode == 101 else {
                        let body = (try? fd.readHTTPBody(head: head)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        fd.close()
                        throw AxonTransportError.httpStatus(code: head.statusCode, body: body)
                    }
                    cont.resume(returning: fd)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        stateLock.withLock {
            self.conn?.close()
            self.conn = opened
        }
    }

    public func send(_ frame: AxonTermFrame) async throws {
        let encoded = try frame.encode()
        guard let active = stateLock.withLock({ conn }) else {
            throw AxonFrameNotSent(reason: AxonTransportError.socketClosed)
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                var hasBegun = false
                do {
                    try active.writeAll(encoded, hasBegun: &hasBegun)
                    cont.resume()
                } catch {
                    // After half a frame the host would take the next one for the rest of it.
                    if hasBegun { active.close() }
                    cont.resume(throwing: hasBegun ? error : AxonFrameNotSent(reason: error))
                }
            }
        }
    }

    public func receive() async throws -> AxonTermFrame {
        guard let active = stateLock.withLock({ conn }) else {
            throw AxonTransportError.socketClosed
        }
        return try await withCheckedThrowingContinuation { cont in
            readQueue.async {
                do {
                    let headerData = try active.readExact(AxonTermFrame.headerLength)
                    let header = try AxonTermFrame.decodeHeader(headerData)
                    let body = header.payloadLength > 0 ? try active.readExact(Int(header.payloadLength)) : Data()
                    var full = Data()
                    full.reserveCapacity(AxonTermFrame.headerLength + body.count)
                    full.append(headerData)
                    full.append(body)
                    let frame = try AxonTermFrame.decode(full)
                    cont.resume(returning: frame)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func close() {
        let toClose = stateLock.withLock { () -> AxonRawFD? in
            let current = conn
            conn = nil
            return current
        }
        toClose?.close()
    }
}

/// Binary WebSocket stream over remote HTTPS/WSS `/v1/ws/term`.
public final class AxonWebSocketTermTransport: AxonTermTransport, @unchecked Sendable {
    private let baseURL: URL
    private let token: String
    private let deviceID: String
    private let session: URLSession
    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?

    public init(baseURL: URL, token: String, deviceID: String, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.token = token
        self.deviceID = deviceID
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: cfg)
        }
    }

    public func connect() async throws {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw AxonTransportError.invalidURL(baseURL.absoluteString)
        }
        if components.scheme == "https" {
            components.scheme = "wss"
        } else if components.scheme == "http" {
            components.scheme = "ws"
        }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .isEmpty ? "/v1/ws/term" : components.path + "/v1/ws/term"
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
        let wsTask = session.webSocketTask(with: request)
        wsTask.maximumMessageSize = AxonTermFrame.headerLength + AxonTermFrame.maxPayloadLength
        lock.withLock {
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = wsTask
        }
        wsTask.resume()
    }

    public func send(_ frame: AxonTermFrame) async throws {
        let encoded = try frame.encode()
        guard let wsTask = lock.withLock({ task }), wsTask.state == .running, wsTask.closeCode == .invalid else {
            throw AxonFrameNotSent(reason: AxonTransportError.socketClosed)
        }
        try await wsTask.send(.data(encoded))
    }

    public func receive() async throws -> AxonTermFrame {
        guard let wsTask = lock.withLock({ task }) else {
            throw AxonTransportError.socketClosed
        }
        while true {
            let message = try await wsTask.receive()
            switch message {
            case let .data(data):
                return try AxonTermFrame.decode(data)
            case .string:
                throw AxonTransportError.webSocketProtocolError("unexpected text frame on /v1/ws/term")
            @unknown default:
                continue
            }
        }
    }

    public func close() {
        let toCancel = lock.withLock { () -> URLSessionWebSocketTask? in
            let current = task
            task = nil
            return current
        }
        toCancel?.cancel(with: .normalClosure, reason: nil)
    }
}

public func makeAxonTermTransport(for endpoint: AxonEndpoint) -> any AxonTermTransport {
    switch endpoint {
    case let .unixSocket(path, _):
        return AxonUnixTermTransport(socketPath: path)
    case let .remote(baseURL, token, deviceID, quicAddr, preferQuic):
        let ws = AxonWebSocketTermTransport(baseURL: baseURL, token: token, deviceID: deviceID)
        let trimmedQuic = quicAddr.trimmingCharacters(in: .whitespacesAndNewlines)
        if preferQuic, !trimmedQuic.isEmpty {
            return AxonPreferQuicTermTransport(
                baseURL: baseURL,
                quicAddr: trimmedQuic,
                token: token,
                deviceID: deviceID,
                fallback: ws
            )
        }
        return ws
    }
}
