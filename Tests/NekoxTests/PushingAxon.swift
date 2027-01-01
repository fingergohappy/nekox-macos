import CryptoKit
import Foundation
@testable import Nekox
import os

/// An Axon with a topology and a log of events, as the real one: it answers over HTTP and sends every event to whoever listens,
/// from the number on that they ask for.
final class PushingAxon: @unchecked Sendable {
    private struct State {
        var topology = AxonTopologyResponse()
        var log: [(seq: Int64, text: String)] = []
        var listeners: [Int32] = []
        var asked = 0
        var listened = 0
        var isStopped = false
        var refusesListeners = false
        /// What each listener said is on its screen.
        var shown: [[String]] = []
        /// Answers with what there was when the request came, but this much later.
        var delay = 0.0
        /// So many of the next requests for everything get an error.
        var failures = 0
    }

    let path: String
    /// Where it listens instead, as on another machine.
    private var port: UInt16 = 0
    private let isRemote: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let isOver = DispatchSemaphore(value: 0)

    var endpoint: AxonEndpoint {
        isRemote ? .remote(baseURL: URL(string: "http://127.0.0.1:\(port)")!, token: "", deviceID: "", preferQuic: false) : .unixSocket(path: path, token: "")
    }

    init(isRemote: Bool = false) throws {
        self.isRemote = isRemote
        // The path of a socket has to be short.
        path = "/tmp/nx-\(UUID().uuidString.prefix(8)).sock"
        try open()
    }

    /// How often somebody asked for everything.
    var asked: Int { state.withLock { $0.asked } }
    /// How often somebody began to listen.
    var listened: Int { state.withLock { $0.listened } }
    var shown: [[String]] { state.withLock { $0.shown } }
    var isHeard: Bool { listeners > 0 }
    var listeners: Int { state.withLock { $0.listeners.count } }
    var refusesListeners: Bool {
        get { state.withLock { $0.refusesListeners } }
        set { state.withLock { $0.refusesListeners = newValue } }
    }
    var failures: Int {
        get { state.withLock { $0.failures } }
        set { state.withLock { $0.failures = newValue } }
    }
    var delay: Double {
        get { state.withLock { $0.delay } }
        set { state.withLock { $0.delay = newValue } }
    }

    /// Something changes. Without events nobody is told.
    func change(_ events: [(type: String, payload: [String: Any])] = [], sessionID: String? = nil, _ change: (inout AxonTopologyResponse) -> Void = { _ in }) {
        var topology = state.withLock { $0.topology }
        change(&topology)
        let next = topology
        let texts = events.map { event in
            { (seq: Int64) -> String in
                var full: [String: Any] = ["seq": seq, "ts": "2026-12-31T10:00:00Z", "type": event.type, "payload": event.payload]
                full["sessionId"] = sessionID
                return String(decoding: try! JSONSerialization.data(withJSONObject: full), as: UTF8.self)
            }
        }
        state.withLockUnchecked { state in
            state.topology = next
            for text in texts {
                state.topology.latestSeq += 1
                let entry = (state.topology.latestSeq, text(state.topology.latestSeq))
                state.log.append(entry)
                state.listeners.forEach { Self.send(entry.1, to: $0) }
            }
        }
    }

    /// Not in the log. Whoever is not there now never hears of it.
    func say(_ type: String) {
        state.withLock { state in
            state.listeners.forEach { Self.send("{\"seq\":0,\"ts\":\"\",\"type\":\"\(type)\",\"payload\":{}}", to: $0) }
        }
    }

    /// What was in the log is gone, as after a long time.
    func forgetLog() { state.withLock { $0.log = [] } }

    /// The last events once more, with the numbers they had.
    func tellAgain(_ count: Int, pause: Double = 0) {
        for entry in state.withLock({ $0.log.suffix(count) }) {
            state.withLock { state in state.listeners.forEach { Self.send(entry.text, to: $0) } }
            Thread.sleep(forTimeInterval: pause)
        }
    }

    func hangUp() {
        state.withLock { state in
            state.listeners.forEach { shutdown($0, SHUT_RDWR) }
            state.listeners = []
        }
    }

    /// Keeps the connections, but says nothing more on them.
    func fallSilent() { state.withLock { $0.listeners = [] } }

    /// Nobody can connect until it opens again.
    func stop() {
        guard state.withLock({ state in
            defer { state.isStopped = true }
            return !state.isStopped
        }) else { return }
        hangUp()
        isOver.wait()
        if !isRemote { unlink(path) }
    }

    func open() throws {
        let fd = isRemote ? try openPort() : try openSocket()
        guard listen(fd, 16) == 0 else { throw POSIXError(.EIO) }
        state.withLock { $0.isStopped = false }
        Thread.detachNewThread { [self] in
            // Looks up every time, because closing a socket does not wake up who waits for it.
            while !state.withLock({ $0.isStopped }) {
                var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&waiting, 1, 20) > 0 else { continue }
                let one = accept(fd, nil, nil)
                guard one >= 0 else { continue }
                var on: Int32 = 1
                setsockopt(one, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self.answer(one) }
            }
            close(fd)
            isOver.signal()
        }
    }

    private func openPort() throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0 }
        }
        guard fd >= 0, isBound else { throw POSIXError(.EIO) }
        port = UInt16(bigEndian: address.sin_port)
        return fd
    }

    private func openSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard fd >= 0, isBound == 0 else { throw POSIXError(.EIO) }
        return fd
    }

    private func answer(_ one: Int32) {
        var bytes = [UInt8](repeating: 0, count: 8192)
        let count = read(one, &bytes, bytes.count)
        guard count > 0 else { close(one); return }
        let request = String(decoding: bytes[..<count], as: UTF8.self)
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        if path.hasPrefix("/v1/ws") {
            let after = path.split(separator: "after_seq=").dropFirst().first.flatMap { Int64($0.prefix { $0.isNumber }) } ?? 0
            let isIn = state.withLock { state in
                guard !state.refusesListeners, !state.isStopped else { return false }
                let key = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
                    .drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces) ?? ""
                let proof = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
                Self.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(proof)\r\n\r\n", to: one)
                state.log.filter { $0.seq > after }.forEach { Self.send($0.text, to: one) }
                state.listeners.append(one)
                state.listened += 1
                return true
            }
            // Until the other side is gone. All that it sends is short: whether somebody is there, and that it leaves.
            while isIn {
                let count = read(one, &bytes, bytes.count)
                guard count > 0 else { break }
                var frame = bytes[..<count]
                while frame.count >= 6 {
                    let start = frame.startIndex, size = Int(frame[start + 1] & 0x7F), mask = Array(frame[start + 2 ..< start + 6])
                    let payload = frame.dropFirst(6).prefix(size).enumerated().map { $1 ^ mask[$0 % 4] }
                    if frame[start] == 0x81, let said = try? JSONSerialization.jsonObject(with: Data(payload)) as? [String: Any],
                       said["type"] as? String == "client.state", said["state"] == nil, let keys = said["paneKeys"] as? [String] {
                        state.withLock { $0.shown.append(keys) }
                    }
                    if frame[start] == 0x89 {
                        state.withLock { if $0.listeners.contains(one) { Self.write(Data([0x8A, UInt8(size)] + payload), to: one) } }
                    }
                    frame = frame.dropFirst(6 + size)
                }
            }
            state.withLock { $0.listeners.removeAll { $0 == one } }
        } else if path.hasPrefix("/v1/topology") {
            let (topology, delay, fails) = state.withLock { state in
                state.asked += 1
                defer { state.failures = max(state.failures - 1, 0) }
                return (state.topology, state.delay, state.failures > 0)
            }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            if fails {
                Self.write("HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", to: one)
                close(one)
                return
            }
            let body = String(decoding: try! JSONEncoder().encode(topology), as: UTF8.self)
            Self.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)", to: one)
        } else {
            Self.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", to: one)
        }
        close(one)
    }

    private static func send(_ text: String, to one: Int32) {
        let count = text.utf8.count
        var frame = Data([0x81])
        if count < 126 { frame.append(UInt8(count)) } else { frame.append(contentsOf: [126, UInt8(count >> 8), UInt8(count & 0xFF)]) }
        write(frame + Data(text.utf8), to: one)
    }

    private static func write(_ text: String, to one: Int32) { write(Data(text.utf8), to: one) }

    private static func write(_ data: Data, to one: Int32) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(one, bytes.baseAddress! + sent, bytes.count - sent)
                guard count > 0 else { return }
                sent += count
            }
        }
    }
}
