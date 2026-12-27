import Foundation
import Observation

/// The way to the daemon on this Mac. The tests have one of their own.
protocol AxonDesktopLink: Sendable {
    /// Whether the daemon knows about capabilities. An older one would hang up.
    func isSupported() async throws -> Bool
    func connect() async throws -> any AxonDesktopConnection
}

protocol AxonDesktopConnection: AnyObject, Sendable {
    /// Ends when the connection does.
    var messages: AsyncThrowingStream<Data, any Error> { get }
    func send(_ message: Data) async throws
    func close()
}

/// Offers desktop control to the agents of Axon, as long as the user wants that. It carries messages and nothing else: what is
/// allowed is up to `DesktopControl`.
@MainActor
@Observable
final class AxonDesktopAdapter {
    enum State: Equatable, Sendable {
        case off
        /// There is a daemon, but an old one.
        case unsupported
        case connecting
        case connected
    }

    typealias Perform = @MainActor (DesktopAction, DesktopCaller, _ limit: Duration?) async throws(DesktopError) -> DesktopValue

    struct Delays: Sendable {
        var first: Duration = .seconds(1)
        var longest: Duration = .seconds(30)
        /// A connection that lasts so long was a good one. Two apps that take it from each other stay slow this way.
        var good: Duration = .seconds(30)
        var acknowledgement: Duration = .seconds(5)
    }

    private(set) var state = State.off
    @ObservationIgnored private let perform: Perform
    @ObservationIgnored private let delays: Delays
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var connection: (any AxonDesktopConnection)?
    @ObservationIgnored private var calls: [String: Task<Void, Never>] = [:]
    /// Each one is carried out once, also when it comes again over another connection.
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var seenInOrder: [String] = []
    @ObservationIgnored private var lastLease: UInt64 = 0

    init(delays: Delays = Delays(), perform: @escaping Perform) {
        self.delays = delays
        self.perform = perform
    }

    func start(_ link: any AxonDesktopLink) {
        stop()
        state = .connecting
        loop = Task { [weak self, delays] in
            var delay = delays.first
            while !Task.isCancelled {
                let start = ContinuousClock.now
                await self?.connectOnce(link)
                if Task.isCancelled { return }
                delay = ContinuousClock.now - start >= delays.good ? delays.first : delay
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, delays.longest)
            }
        }
    }

    /// Hangs up at once and cancels what is going on.
    func stop() {
        loop?.cancel()
        loop = nil
        hangUp()
        state = .off
    }

    private func hangUp() {
        connection?.close()
        connection = nil
        // The daemon counts them as cancelled too, without a word.
        for call in calls.values { call.cancel() }
        calls = [:]
    }

    private func connectOnce(_ link: any AxonDesktopLink) async {
        var opened: (any AxonDesktopConnection)?
        do {
            // Each time: the daemon can have been replaced by an older one.
            guard try await link.isSupported() else {
                if !Task.isCancelled { state = .unsupported }
                return
            }
            let connection = try await link.connect()
            opened = connection
            guard !Task.isCancelled else { return connection.close() }
            self.connection = connection
            try await serve(connection)
        } catch {}
        opened?.close()
        guard !Task.isCancelled else { return }
        hangUp()
        state = .connecting
    }

    private func serve(_ connection: any AxonDesktopConnection) async throws {
        // Higher than any before, also than those of an earlier start of Nekox.
        lastLease = max(lastLease + 1, UInt64(Date().timeIntervalSince1970 * 1000))
        let lease = lastLease
        try await connection.send(JSONEncoder().encode(AxonDesktopMessage.Registration(leaseGen: lease)))
        let late = Task { [delays] in
            try await Task.sleep(for: delays.acknowledgement)
            connection.close()
        }
        defer { late.cancel() }
        var isRegistered = false
        for try await message in connection.messages {
            try Task.checkCancellation()
            if isRegistered {
                receive(message, from: connection)
                continue
            }
            let answer = try JSONDecoder().decode(AxonDesktopMessage.Acknowledgement.self, from: message)
            guard answer.ok, answer.leaseGen == lease else { return }
            late.cancel()
            isRegistered = true
            state = .connected
        }
    }

    private func receive(_ message: Data, from connection: any AxonDesktopConnection) {
        guard let incoming = try? JSONDecoder().decode(AxonDesktopMessage.Incoming.self, from: message) else { return }
        if let id = incoming.cancel?.id { calls.removeValue(forKey: id)?.cancel() }
        guard let invoke = incoming.invoke, remember(invoke.id) else { return }

        calls[invoke.id] = Task { [weak self, weak connection, perform] in
            var result: Result<DesktopValue, DesktopError>
            do throws(DesktopError) {
                guard invoke.capability == AxonDesktopMessage.capability else { throw DesktopError(.invalid, "There is no such capability.") }
                let action = try AxonDesktopMessage.action(invoke.action, in: message)
                result = .success(try await perform(action, invoke.caller.desktop, invoke.limit))
            } catch {
                result = .failure(error)
            }
            // Nobody waits for it any more.
            guard !Task.isCancelled else { return }
            let answer = await Self.encode(invoke.id, result)
            guard !Task.isCancelled else { return }
            self?.calls[invoke.id] = nil
            // A call that takes long does not keep a connection that is gone.
            do { try await connection?.send(answer) } catch { connection?.close() }
        }
    }

    private func remember(_ id: String) -> Bool {
        guard seen.insert(id).inserted else { return false }
        seenInOrder.append(id)
        if seenInOrder.count > 1000 { seen.remove(seenInOrder.removeFirst()) }
        return true
    }

    /// A screenshot takes a while.
    @concurrent
    private nonisolated static func encode(_ id: String, _ result: Result<DesktopValue, DesktopError>) async -> Data {
        AxonDesktopMessage.result(id, result)
    }
}

// MARK: - Unix socket

struct AxonDesktopSocket: AxonDesktopLink, Equatable {
    let path: String
    let token: String

    /// The daemon on this Mac, also when Nekox shows the agents by way of another one.
    init(config: NekoxConfig) {
        if case let .unixSocket(path, token) = AxonEndpoint.fromConfig(config) {
            (self.path, self.token) = (path, token)
        } else {
            (path, token) = (NSHomeDirectory() + "/" + AxonEndpoint.defaultSocketRelativePath, "")
        }
    }

    init(path: String) {
        (self.path, token) = (path, "")
    }

    private var headers: [String: String] { token.isEmpty ? [:] : ["Authorization": "Bearer \(token)"] }

    func isSupported() async throws -> Bool {
        struct Health: Decodable {
            var adapterCapabilities: [String]?
        }
        return try await background { [path, headers] in
            let (status, body) = try AxonRawFD.performUnixHTTP(
                socketPath: path, method: "GET", pathAndQuery: "/v1/health", headers: headers, timeoutSeconds: 5
            )
            guard status == 200 else { throw AxonTransportError.httpStatus(code: status, body: "") }
            return try JSONDecoder().decode(Health.self, from: body).adapterCapabilities?.contains(AxonDesktopMessage.capability) == true
        }
    }

    func connect() async throws -> any AxonDesktopConnection {
        try await background { [path, headers] in
            let socket = try AxonRawFD.connectUnix(path: path)
            do {
                socket.applyTimeouts(seconds: 5)
                try socket.performWebSocketHandshake(pathAndQuery: "/internal/adapter", headers: headers)
            } catch {
                socket.close()
                throw error
            }
            socket.waitForever()
            return AxonDesktopSocketConnection(socket)
        }
    }

    private func background<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(with: Result(catching: body)) }
        }
    }
}

private final class AxonDesktopSocketConnection: AxonDesktopConnection {
    let messages: AsyncThrowingStream<Data, any Error>
    private let socket: AxonRawFD
    /// One message after the other. Reading has a thread of its own, for it waits most of the time.
    private let writing = DispatchQueue(label: "com.nekox.desktop.socket", qos: .userInitiated)

    init(_ socket: AxonRawFD) {
        self.socket = socket
        let (messages, received) = AsyncThrowingStream<Data, any Error>.makeStream()
        self.messages = messages
        let writing = writing
        Thread.detachNewThread {
            do {
                var message = Data()
                while true {
                    // The parts of a message count together.
                    let frame = try socket.readWSFrame(maxPayload: AxonDesktopMessage.maxBytes - message.count)
                    switch frame.opcode {
                    case 0x0, 0x1:
                        message += frame.payload
                        guard frame.fin else { continue }
                        received.yield(message)
                        message = Data()
                    case 0x8: throw AxonTransportError.socketClosed
                    case 0x9: writing.async { try? socket.sendWSFrame(opcode: 0xA, payload: frame.payload) }
                    default: continue
                    }
                }
            } catch {
                socket.close()
                received.finish()
            }
        }
    }

    func send(_ message: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            writing.async { [socket] in
                done.resume(with: Result { try socket.sendWSFrame(opcode: 0x1, payload: message) })
            }
        }
    }

    func close() { socket.close() }
}

private extension AxonRawFD {
    /// For the next message, that is. Sending keeps its limit.
    func waitForever() {
        var never = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(currentFD(), SOL_SOCKET, SO_RCVTIMEO, &never, socklen_t(MemoryLayout<timeval>.size))
    }
}
