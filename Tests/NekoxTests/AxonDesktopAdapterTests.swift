import Foundation
@testable import Nekox
import XCTest

@MainActor
final class AxonDesktopAdapterTests: XCTestCase {
    private final class Connection: AxonDesktopConnection, @unchecked Sendable {
        let messages: AsyncThrowingStream<Data, any Error>
        private let incoming: AsyncThrowingStream<Data, any Error>.Continuation
        private let lock = NSLock()
        private var all: [Data] = []
        private var closed = false

        init() { (messages, incoming) = AsyncThrowingStream.makeStream() }

        var sent: [[String: Any]] {
            lock.withLock { all }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        var isClosed: Bool { lock.withLock { closed } }
        func results() -> [[String: Any]] { sent.compactMap { $0["result"] as? [String: Any] } }

        func send(_ message: Data) async throws {
            lock.withLock { all.append(message) }
            guard let lease = (try? JSONDecoder().decode(AxonDesktopMessage.Registration.self, from: message))?.leaseGen else { return }
            receive("{\"leaseGen\":\(lease),\"ok\":true}")
        }

        func receive(_ text: String) { incoming.yield(Data(text.utf8)) }

        func close() {
            lock.withLock { closed = true }
            incoming.finish()
        }
    }

    private final class Link: AxonDesktopLink, @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Connection] = []
        private var isNew: Bool
        init(isNew: Bool = true) { self.isNew = isNew }
        var connections: [Connection] { lock.withLock { all } }
        func update() { lock.withLock { isNew = true } }
        func forget() { lock.withLock { all = [] } }
        func isSupported() async throws -> Bool { lock.withLock { isNew } }
        func connect() async throws -> any AxonDesktopConnection {
            let connection = Connection()
            lock.withLock { all.append(connection) }
            return connection
        }
    }

    private var performed: [(action: DesktopAction, caller: DesktopCaller)] = []
    private var limits: [Duration?] = []
    private var cancelled = 0
    private let delays = AxonDesktopAdapter.Delays(first: .milliseconds(5), longest: .milliseconds(20))

    /// Scripts take for ever, everything else is done at once.
    private func makeAdapter() -> AxonDesktopAdapter {
        AxonDesktopAdapter(delays: delays) { [unowned self] action, caller, limit throws(DesktopError) in
            performed.append((action, caller))
            limits.append(limit)
            if case .script = action {
                do { try await Task.sleep(for: .seconds(60)) } catch {
                    cancelled += 1
                    throw .cancelled
                }
            }
            if case .click = action { throw DesktopError(.denied, "no") }
            return action == .windows ? .windows([]) : .done
        }
    }

    private func invoke(_ id: String, _ action: String, _ params: String = "{}") -> String {
        """
        {"invoke":{"id":"\(id)","capability":"desktop","action":"\(action)","params":\(params),
        "caller":{"node":"ffl","paneKey":"ffl:p-1","name":"docs","provider":"claude"},"timeoutMs":60000}}
        """
    }

    private func wait(_ what: String = "", file: StaticString = #filePath, line: UInt = #line, until isDone: () -> Bool) async {
        for _ in 0 ..< 400 {
            if isDone() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out \(what)", file: file, line: line)
    }

    private func connected(_ adapter: AxonDesktopAdapter, _ link: Link) async throws -> Connection {
        adapter.start(link)
        await wait("to connect") { adapter.state == .connected }
        return try XCTUnwrap(link.connections.last)
    }

    func testItRegistersItsCapabilityAndAnswersCalls() async throws {
        let adapter = makeAdapter(), link = Link()
        defer { adapter.stop() }
        let connection = try await connected(adapter, link)
        let registration = try XCTUnwrap(connection.sent.first)
        XCTAssertEqual(registration["adapterId"] as? String, "nekox-desktop")
        XCTAssertEqual(registration["capabilities"] as? [String], ["desktop"])
        XCTAssertEqual((registration["surfaces"] as? [Any])?.count, 0)

        connection.receive(invoke("a", "windows"))
        connection.receive(invoke("b", "click", #"{"x":1,"y":2}"#))
        connection.receive(invoke("c", "click", #"{"x":"left"}"#))
        connection.receive(invoke("d", "fly"))
        await wait { connection.results().count == 4 }
        let results = Dictionary(uniqueKeysWithValues: connection.results().map { ($0["id"] as? String ?? "", $0) })
        XCTAssertEqual((results["a"]?["value"] as? [Any])?.count, 0)
        XCTAssertNil(results["a"]?["error"])
        XCTAssertEqual(results["b"]?["error"] as? [String: String], ["code": "denied", "message": "no"])
        XCTAssertEqual((results["c"]?["error"] as? [String: String])?["code"], "invalid")
        XCTAssertEqual((results["d"]?["error"] as? [String: String])?["code"], "invalid")
        XCTAssertEqual(limits, [.seconds(60), .seconds(60)])
        XCTAssertEqual(performed.first?.caller, DesktopCaller(id: "ffl:p-1", name: "docs", machine: "ffl", provider: "claude"))
    }

    func testTheSameCallIsCarriedOutOnceAlsoAfterAReconnect() async throws {
        let adapter = makeAdapter(), link = Link()
        defer { adapter.stop() }
        let first = try await connected(adapter, link)
        first.receive(invoke("a", "windows"))
        first.receive(invoke("a", "windows"))
        first.receive(invoke("b", "windows"))
        await wait { first.results().count == 2 }
        first.close()
        await wait("to connect again") { link.connections.count == 2 && adapter.state == .connected }
        let second = link.connections[1]
        second.receive(invoke("a", "windows"))
        second.receive(invoke("c", "windows"))
        await wait { second.results().count == 1 }
        XCTAssertEqual(second.results().first?["id"] as? String, "c")
        XCTAssertEqual(performed.count, 3)
        let leases = link.connections.compactMap { $0.sent.first?["leaseGen"] as? UInt64 }
        XCTAssertEqual(leases.count, 2)
        XCTAssertGreaterThan(leases[1], leases[0])
    }

    func testACancelledCallStopsAndSaysNothing() async throws {
        let adapter = makeAdapter(), link = Link()
        defer { adapter.stop() }
        let connection = try await connected(adapter, link)
        connection.receive(invoke("a", "script", #"{"source":"x"}"#))
        await wait { self.performed.count == 1 }
        connection.receive(#"{"cancel":{"id":"a"}}"#)
        connection.receive(#"{"cancel":{"id":"unknown"}}"#)
        await wait { self.cancelled == 1 }
        connection.receive(invoke("b", "windows"))
        await wait { !connection.results().isEmpty }
        XCTAssertEqual(connection.results().map { $0["id"] as? String }, ["b"])
    }

    func testALostConnectionAndTheSwitchCancelWhatIsGoingOn() async throws {
        let adapter = makeAdapter(), link = Link()
        let first = try await connected(adapter, link)
        first.receive(invoke("a", "script", #"{"source":"x"}"#))
        await wait { self.performed.count == 1 }
        first.close()
        await wait { self.cancelled == 1 }
        await wait { link.connections.count == 2 && adapter.state == .connected }
        let second = link.connections[1]
        second.receive(invoke("b", "script", #"{"source":"x"}"#))
        await wait { self.performed.count == 2 }
        adapter.stop()
        XCTAssertTrue(second.isClosed)
        XCTAssertEqual(adapter.state, .off)
        await wait { self.cancelled == 2 }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(link.connections.count, 2, "it stays away")
    }

    func testAnOldDaemonIsLeftAloneUntilItIsReplaced() async throws {
        let adapter = makeAdapter(), link = Link(isNew: false)
        defer { adapter.stop() }
        adapter.start(link)
        await wait { adapter.state == .unsupported }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(link.connections.isEmpty)
        link.update()
        await wait { adapter.state == .connected }
    }

    func testParameters() throws {
        func action(_ name: String, _ params: String = "{}") throws -> DesktopAction {
            try AxonDesktopMessage.action(name, in: Data(invoke("a", name, params).utf8))
        }
        XCTAssertEqual(try action("status", "null"), .status)
        XCTAssertEqual(try action("screenshot"), .screenshot(.frontWindow))
        XCTAssertEqual(try action("screenshot", #"{"windowId":7}"#), .screenshot(.window(7)))
        XCTAssertEqual(try action("screenshot", #"{"display":2}"#), .screenshot(.display(2)))
        XCTAssertEqual(try action("tree", #"{"depth":3}"#), .tree(windowID: nil, depth: 3))
        XCTAssertEqual(try action("press", #"{"snapshot":"s","id":"4"}"#), .press(.init(snapshot: "s", id: "4"), action: nil))
        XCTAssertEqual(try action("click", #"{"x":1.5,"y":2,"button":"right","count":2}"#), .click(CGPoint(x: 1.5, y: 2), button: .right, count: 2))
        XCTAssertEqual(try action("scroll", #"{"x":1,"y":2,"dy":30}"#), .scroll(CGPoint(x: 1, y: 2), dx: 0, dy: 30))
        XCTAssertEqual(try action("key", #"{"keys":"enter"}"#), .key(DesktopKey(parsing: "enter")!))
        XCTAssertEqual(try action("open", #"{"app":"Safari"}"#), .open(.app("Safari")))
        XCTAssertEqual(try action("shortcut", #"{"name":"a","input":"b"}"#), .shortcut(name: "a", input: "b"))
        for (name, params) in [
            ("screenshot", #"{"windowId":7,"display":1}"#), ("press", #"{"id":"4"}"#), ("click", #"{"x":1}"#), ("click", #"{"x":1,"y":2,"count":9}"#),
            ("click", #"{"x":1,"y":2,"button":"thumb"}"#), ("key", #"{"keys":"cmd+"}"#), ("open", "{}"), ("open", #"{"app":"a","url":"b:c"}"#),
            ("open", #"{"url":"no scheme"}"#), ("type", #"{"text":"\u001b[A"}"#), ("tree", #"{"depth":-1}"#), ("script", "{}"),
        ] {
            XCTAssertThrowsError(try action(name, params), "\(name) \(params)") { XCTAssertEqual(($0 as? DesktopError)?.code, .invalid) }
        }
    }

    func testAResultThatIsTooLargeIsAnError() throws {
        func result(_ bytes: Int) throws -> [String: Any]? {
            let image = DesktopImage(data: Data(count: bytes), width: 1, height: 1, scale: 2)
            let data = AxonDesktopMessage.result("a", .success(.image(image)))
            XCTAssertLessThanOrEqual(data.count, AxonDesktopMessage.maxBytes)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["result"] as? [String: Any]
        }
        let biggest = try result(DesktopScreenshots.maxBytes)
        XCTAssertNil(biggest?["error"])
        XCTAssertEqual((biggest?["value"] as? [String: Any])?["mimeType"] as? String, "image/png")
        XCTAssertNotNil(try result(10 * 1024 * 1024)?["error"])
    }

    func testACallThatGoesOnDoesNotKeepTheConnection() async throws {
        let release = AsyncStream<Void>.makeStream()
        let adapter = AxonDesktopAdapter(delays: delays) { _, _, _ throws(DesktopError) in
            // Like an app that does not answer: it does not listen to a stop.
            await Task.detached { for await _ in release.stream {} }.value
            return .done
        }
        let link = Link()
        weak var gone: Connection?
        try await {
            let connection = try await connected(adapter, link)
            gone = connection
            connection.receive(invoke("a", "windows"))
        }()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNotNil(gone)
        adapter.stop()
        link.forget()
        await wait("to be let go") { gone == nil }
        release.continuation.finish()
    }

    /// The number of a file that is closed can go to another one, which a thread that still reads would then read from.
    func testAClosedSocketKeepsItsNumberUntilNobodyUsesIt() throws {
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer { Darwin.close(pair[1]) }
        var socket: AxonRawFD? = AxonRawFD(fd: pair[0])
        let ended = expectation(description: "the reader comes back")
        Thread.detachNewThread { [socket] in
            do {
                _ = try socket?.readExact(1)
                XCTFail("Expected the end")
            } catch {}
            ended.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.05)
        socket?.close()
        XCTAssertNotEqual(fcntl(pair[0], F_GETFD), -1)
        XCTAssertEqual(socket?.currentFD(), -1)
        var byte: UInt8 = 0
        XCTAssertEqual(recv(pair[1], &byte, 1, 0), 0, "the other side sees the end at once")
        wait(for: [ended], timeout: 2)
        socket = nil
        for _ in 0 ..< 100 where fcntl(pair[0], F_GETFD) != -1 { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(fcntl(pair[0], F_GETFD), -1)
    }

    /// With a real socket, against a small daemon that speaks the protocol.
    func testOverAUnixSocket() async throws {
        let server = """
        import base64, hashlib, json, os, socket, struct, sys
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); srv.bind(sys.argv[1]); srv.listen(4)
        def head(c):
            data = b""
            while b"\\r\\n\\r\\n" not in data: data += c.recv(1)
            return data.decode()
        def exact(c, n):
            data = b""
            while len(data) < n:
                part = c.recv(n - len(data))
                if not part: sys.exit(3)
                data += part
            return data
        def read(c):
            a, b = exact(c, 2); n = b & 127
            if n == 126: n = struct.unpack(">H", exact(c, 2))[0]
            elif n == 127: n = struct.unpack(">Q", exact(c, 8))[0]
            mask = exact(c, 4); data = exact(c, n)
            key = (mask * (n // 4 + 1))[:n]
            return a & 15, (int.from_bytes(data, "big") ^ int.from_bytes(key, "big")).to_bytes(n, "big")
        def send(c, op, data):
            n = len(data)
            c.sendall(bytes([op]) + (bytes([n]) if n < 126 else b"\\x7e" + struct.pack(">H", n) if n < 65536 else b"\\x7f" + struct.pack(">Q", n)) + data)
        c, _ = srv.accept(); assert head(c).startswith("GET /v1/health ")
        body = json.dumps({"ok": True, "adapterCapabilities": ["desktop"]}).encode()
        c.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: %d\\r\\n\\r\\n" % len(body) + body); c.close()
        c, _ = srv.accept(); request = head(c); assert request.startswith("GET /internal/adapter ")
        key = [l.split(": ")[1] for l in request.split("\\r\\n") if l.lower().startswith("sec-websocket-key")][0]
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        c.sendall(("HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: " + accept + "\\r\\n\\r\\n").encode())
        op, data = read(c); register = json.loads(data); assert register["capabilities"] == ["desktop"]
        send(c, 0x81, json.dumps({"leaseGen": register["leaseGen"], "ok": True}).encode())
        send(c, 0x89, b"ping"); op, data = read(c); assert (op, data) == (10, b"ping")
        call = json.dumps({"invoke": {"id": "big", "capability": "desktop", "action": "screenshot", "params": {}, "timeoutMs": 60000,
            "caller": {"node": "ffl", "paneKey": "ffl:p-1", "name": "docs", "provider": "claude"}}}).encode()
        send(c, 0x01, call[:50]); send(c, 0x80, call[50:])
        op, data = read(c); result = json.loads(data)["result"]
        print(result["id"], len(base64.b64decode(result["value"]["data"])), flush=True)
        send(c, 0x81, call.replace(b"big", b"second") + b" " * (6 << 20))
        op, data = read(c); print(json.loads(data)["result"]["id"], flush=True)
        try:
            for i in range(4): send(c, 0x01 if i == 0 else 0x00, b" " * (4 << 20))
            left = c.recv(1)
        except OSError: left = b""
        print("closed" if left == b"" else "open", flush=True)
        c.close()
        """
        let folder = URL(fileURLWithPath: "/tmp/nx-desk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("a.sock").path
        let daemon = Process(), output = Pipe()
        daemon.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        daemon.arguments = ["-c", server, path]
        daemon.standardOutput = output
        try daemon.run()
        defer { if daemon.isRunning { daemon.terminate() } }
        for _ in 0 ..< 200 where !FileManager.default.fileExists(atPath: path) { try await Task.sleep(for: .milliseconds(20)) }

        let adapter = AxonDesktopAdapter { _, _, _ throws(DesktopError) in
            .image(DesktopImage(data: Data(count: 3_000_000), width: 1, height: 1, scale: 1))
        }
        adapter.start(AxonDesktopSocket(path: path))
        for _ in 0 ..< 1000 where daemon.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        adapter.stop()
        XCTAssertFalse(daemon.isRunning)
        XCTAssertEqual(daemon.terminationStatus, 0)
        XCTAssertEqual(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self), "big 3000000\nsecond\nclosed\n")
    }
}
