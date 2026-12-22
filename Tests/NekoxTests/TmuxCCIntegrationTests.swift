import Darwin
import Foundation
@testable import Nekox
import XCTest

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.withLock {
            data.append(chunk)
        }
    }

    func string() -> String {
        lock.withLock {
            String(decoding: data, as: UTF8.self)
        }
    }
}

private final class LockedEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [TmuxCCEvent] = []
    private var structureHits = 0

    func append(_ event: TmuxCCEvent) {
        lock.withLock {
            events.append(event)
        }
    }

    func recordStructureHit() {
        lock.withLock {
            structureHits += 1
        }
    }

    func snapshot() -> (events: [TmuxCCEvent], structureHits: Int) {
        lock.withLock {
            (events, structureHits)
        }
    }
}

final class TmuxCCIntegrationTests: XCTestCase {
    private static func findTmuxBinary() -> String? {
        if let found = ShellRunner.findExecutable(named: "tmux") {
            return found
        }
        let userLocal = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/tmux").path
        if FileManager.default.isExecutableFile(atPath: userLocal) {
            return userLocal
        }
        return nil
    }

    private func makeIsolatedTmuxWrapper(tmuxPath: String) throws -> (wrapperPath: String, tempDir: URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-cc-it-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let shortID = String(UUID().uuidString.prefix(8))
        let socketName = "nekox_cc_test_\(getpid())_\(shortID)"
        let wrapperURL = tempDir.appendingPathComponent("tmux-cc-isolated")
        let body = """
        #!/bin/sh
        exec \(ShellRunner.shellQuote(tmuxPath)) -L \(ShellRunner.shellQuote(socketName)) -f /dev/null "$@"
        """
        try Data(body.utf8).write(to: wrapperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

        addTeardownBlock {
            let killProc = Process()
            killProc.executableURL = wrapperURL
            killProc.arguments = ["kill-server"]
            killProc.standardOutput = Pipe()
            killProc.standardError = Pipe()
            try? killProc.run()
            killProc.waitUntilExit()
            try? FileManager.default.removeItem(at: tempDir)
        }

        return (wrapperURL.path, tempDir)
    }

    private func runTmux(wrapperPath: String, args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: wrapperPath)
        process.arguments = args
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.environment = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
        try process.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(
                domain: "NekoxCCTest",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: String(decoding: errData, as: UTF8.self)]
            )
        }
        return String(decoding: outData, as: UTF8.self)
    }

    func testLiveControlModeHandshakeHydrationInputAndWindowEvents() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-local", local: true, tmuxBin: wrapperPath)

        // Pre-create isolated session and print a marker BEFORE attaching control mode.
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "ccwork", "-n", "main", "/bin/sh"])
        let paneList = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "ccwork", "-F", "#{pane_id} #{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
        let paneID = String(paneList[0])
        let windowID = String(paneList[1])

        let hydrationMarker = "NEKOX_HYDRATE_OK_77"
        _ = try runTmux(wrapperPath: wrapperPath, args: ["send-keys", "-t", paneID, "echo \(hydrationMarker)", "C-m"])
        try await Task.sleep(for: .milliseconds(250))

        let eventBox = LockedEventBox()
        let conn = TmuxCCConnection(
            host: host,
            session: "ccwork",
            controlDir: tempDir.path,
            structureEventDebounceMs: 50,
            resizeThrottleMs: 10,
            onStructureEvent: {
                eventBox.recordStructureHit()
            },
            onRawEvent: { event in
                eventBox.append(event)
            }
        )
        defer {
            Task {
                await conn.disconnect()
            }
        }

        // 1. Connect and verify handshake succeeded (initial flags==0 block must NOT desync FIFO).
        try await conn.connect()
        let connState = await conn.state
        XCTAssertEqual(connState, .connected)

        // 2. FIFO sendCommand round-trip.
        let reply = try await conn.sendCommand("display-message -p -t \(paneID) \"#{pane_id} #{window_id}\"")
        XCTAssertEqual(reply.trimmingCharacters(in: .whitespacesAndNewlines), "\(paneID) \(windowID)")

        // 3. Cold hydration via subscribe delivers pre-written history.
        let outputBuffer = LockedDataBuffer()
        let token = try await conn.subscribe(
            paneID: paneID,
            hydrate: true,
            onOutput: { chunk in
                outputBuffer.append(chunk)
            }
        )
        XCTAssertTrue(
            outputBuffer.string().contains(hydrationMarker),
            "Expected cold hydration to contain \(hydrationMarker), got:\n\(outputBuffer.string())"
        )

        // 4. send-keys -H echo arrives live via %output / %extended-output.
        let liveMarker = "NEKOX_LIVE_ECHO_99"
        try await conn.sendInput(paneID: paneID, data: Data("echo \(liveMarker)\r".utf8))

        let echoDeadline = Date().addingTimeInterval(3.0)
        while Date() < echoDeadline {
            let text = outputBuffer.string()
            if text.contains("\n\(liveMarker)") || text.components(separatedBy: liveMarker).count >= 3 {
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(
            outputBuffer.string().components(separatedBy: liveMarker).count >= 2,
            "Expected live echo of \(liveMarker), got:\n\(outputBuffer.string())"
        )

        // 5. Resize command runs cleanly without desyncing FIFO.
        await conn.setPaneViewportSize(paneID: paneID, columns: 100, rows: 30)
        let afterResize = try await conn.sendCommand("display-message -p -t \(paneID) \"OK_FIFO\"")
        XCTAssertEqual(afterResize.trimmingCharacters(in: .whitespacesAndNewlines), "OK_FIFO")

        // 6. Creating & renaming a window triggers real-time %window-add / %window-renamed events.
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-d", "-t", "ccwork", "-n", "second", "/bin/sh"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["rename-window", "-t", "ccwork:second", "second-renamed"])

        let eventDeadline = Date().addingTimeInterval(3.0)
        var sawAdd = false
        var sawRenamed = false
        var sawStructureCallback = false
        while Date() < eventDeadline {
            let snap = eventBox.snapshot()
            sawAdd = snap.events.contains {
                if case .windowAdd = $0 { return true }
                return false
            }
            sawRenamed = snap.events.contains {
                if case let .windowRenamed(_, name) = $0 { return name == "second-renamed" }
                return false
            }
            sawStructureCallback = snap.structureHits > 0
            if sawAdd && sawRenamed && sawStructureCallback {
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(sawAdd, "Expected %window-add event")
        XCTAssertTrue(sawRenamed, "Expected %window-renamed event with name second-renamed")
        XCTAssertTrue(sawStructureCallback, "Expected debounced structure event callback")

        let remaining = await conn.unsubscribe(token)
        XCTAssertEqual(remaining, 0)
        await conn.disconnect()
        let disconnectedState = await conn.state
        XCTAssertEqual(disconnectedState, .disconnected)
    }

    func testSessionManagerSharesSingleConnectionAcrossPanesAndClosesWhenEmpty() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-local", local: true, tmuxBin: wrapperPath)

        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "shared", "-n", "w1", "/bin/sh"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-d", "-t", "shared", "-n", "w2", "/bin/sh"])
        let panes = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-s", "-t", "shared", "-F", "#{pane_id}"])
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertEqual(panes.count, 2)
        guard panes.count == 2 else { return }

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        let conn1 = try await manager.acquireConnection(host: host, session: "shared")
        let conn2 = try await manager.acquireConnection(host: host, session: "shared")
        let activeCount = await manager.activeConnectionCount
        XCTAssertEqual(activeCount, 1)
        XCTAssertTrue(conn1 === conn2)

        let t1 = try await conn1.subscribe(paneID: panes[0], hydrate: false, onOutput: { _ in })
        let t2 = try await conn2.subscribe(paneID: panes[1], hydrate: false, onOutput: { _ in })

        let key = CCSessionKey(hostID: host.id, session: "shared")
        await manager.releaseSubscriber(for: key, token: t1)
        let countAfterOne = await manager.activeConnectionCount
        XCTAssertEqual(countAfterOne, 1)

        await manager.releaseSubscriber(for: key, token: t2)
        let countAfterBoth = await manager.activeConnectionCount
        XCTAssertEqual(countAfterBoth, 0)
        let connStateAfterClose = await conn1.state
        XCTAssertEqual(connStateAfterClose, .disconnected)

        await manager.shutdown()
    }
}
