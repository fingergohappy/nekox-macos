import AppKit
import Darwin
import Foundation
import GhosttyTerminal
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

    func clear() {
        lock.withLock {
            data.removeAll(keepingCapacity: true)
        }
    }

    func rawData() -> Data {
        lock.withLock { data }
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
            let socketPath = "/private/tmp/tmux-\(getuid())/\(socketName)"
            try? FileManager.default.removeItem(atPath: socketPath)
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

        let key = CCSessionKey(hostID: host.id, session: "shared")
        let t1 = try await conn1.subscribe(paneID: panes[0], hydrate: false, onOutput: { _ in })
        await manager.finishAcquire(for: key, connection: conn1, subscribed: true)
        let t2 = try await conn2.subscribe(paneID: panes[1], hydrate: false, onOutput: { _ in })
        await manager.finishAcquire(for: key, connection: conn2, subscribed: true)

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

    func testAtomicHydrationDropsPreCaptureOutputAndIgnoresStaleGeneration() async {
        let host = HostConfig(id: "local", label: "mock", local: true, tmuxBin: "tmux")
        let conn = TmuxCCConnection(host: host, session: "mock", controlDir: "/tmp")
        let out = LockedDataBuffer()

        let token = await conn.testRegisterHydratingSubscriber(paneID: "%9", generation: 2) { data in
            out.append(data)
        }
        await conn.testEnqueuePendingCommand("capture-pane -e -p -S -300 -t %9")
        await conn.testEnqueuePendingCommand(
            "display-message -p -t %9 meta",
            clearHydrationBufferFor: (tokenID: token.id, generation: 2)
        )

        // 1. Pre-capture %output arrives before capture/meta %end -> MUST be dropped.
        await conn.testFeedEvent(.output(paneID: "%9", data: Data("STALE_PRE_CAPTURE".utf8)))

        // 2. capture-pane %end finishes (first command in pair).
        await conn.testFeedEvent(.commandResponse(TmuxCCCommandResponse(
            timestamp: 1, number: 1, flags: 1, body: Data("SNAP_BODY".utf8), isError: false
        )))

        // 3. Another %output arriving before the second command's %end -> still dropped.
        await conn.testFeedEvent(.output(paneID: "%9", data: Data("STALE_BETWEEN_PAIR".utf8)))

        // 4. display-message %end finishes -> synchronously clears bufferedChunks.
        await conn.testFeedEvent(.commandResponse(TmuxCCCommandResponse(
            timestamp: 1, number: 2, flags: 1, body: Data("@1 2 4 10 1 0 80 80 10 2".utf8), isError: false
        )))

        // 5. Post-capture %output (even before flushHydration runs) -> MUST be preserved!
        await conn.testFeedEvent(.output(paneID: "%9", data: Data("LIVE_AFTER_END".utf8)))

        // 6. Stale generation flush must be completely ignored.
        await conn.testFlushHydration(tokenID: token.id, generation: 1, snapshot: Data("WRONG_GEN".utf8))
        XCTAssertEqual(out.string(), "")

        // 7. Matching generation flush emits snapshot followed strictly by LIVE_AFTER_END.
        await conn.testFlushHydration(tokenID: token.id, generation: 2, snapshot: Data("SNAPSHOT|".utf8))
        XCTAssertEqual(out.string(), "SNAPSHOT|LIVE_AFTER_END")
    }

    func testSinglePaneResizeClearsStaleSplitSpec() async {
        let host = HostConfig(id: "local", label: "mock", local: true, tmuxBin: "tmux")
        let conn = TmuxCCConnection(host: host, session: "mock", controlDir: "/tmp")

        await conn.setSplitWindowLayoutSize(
            windowID: "@4",
            columns: 126,
            rows: 39,
            paneResizeCommands: ["resize-pane -t %1 -x 62 -y 39"]
        )
        let hasAfterSplit = await conn.testHasSplitSpec(windowID: "@4")
        XCTAssertTrue(hasAfterSplit)

        await conn.setWindowSize(windowID: "@4", columns: 130, rows: 39)
        let hasAfterCollapse = await conn.testHasSplitSpec(windowID: "@4")
        XCTAssertFalse(hasAfterCollapse)

        await conn.setSplitWindowLayoutSize(
            windowID: "@4",
            columns: 126,
            rows: 39,
            paneResizeCommands: ["resize-pane -t %1 -x 62 -y 39"]
        )
        let hasAfterSplitAgain = await conn.testHasSplitSpec(windowID: "@4")
        XCTAssertTrue(hasAfterSplitAgain)

        await conn.setPaneViewportSizeAndWait(paneID: "%999", columns: 130, rows: 39)
        let hasClientAfterWait = await conn.testHasSplitSpec(windowID: "__client__")
        XCTAssertFalse(hasClientAfterWait)
    }

    @MainActor
    func testTmuxSwitchRestoresPasteProtectionAndClearsMouseBleed() async throws {
        let written = LockedDataBuffer()
        let session = InMemoryTerminalSession(
            write: { data in
                written.append(data)
            },
            resize: { _ in }
        )
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(
            backend: .inMemory(session),
            workingDirectory: nil,
            context: .split
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        window.makeFirstResponder(view)
        view.setSurfaceVisible(true)
        view.fitToSize()
        defer {
            view.setSurfaceVisible(false)
            window.contentView = nil
        }

        func syncDA() async throws {
            let before = written.rawData().count
            session.receive(Data("\u{1B}[c".utf8))
            for _ in 0 ..< 150 {
                let bytes = written.rawData()
                if bytes.count > before,
                   bytes.subdata(in: before ..< bytes.count).range(of: Data("\u{1B}[?".utf8)) != nil
                {
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("timed out waiting for Ghostty DA probe response")
        }

        func waitForOutput(containing expected: String, timeoutMs: Int = 500) async -> String {
            let steps = max(1, timeoutMs / 10)
            for _ in 0 ..< steps {
                let str = written.string()
                if str.contains(expected) {
                    return str
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return written.string()
        }

        func sendLeftClick() {
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )!
            view.mouseDown(with: event)
        }

        // Step A: Pane A (agent with bracketed paste + SGR mouse + app cursor + ext2).
        session.receive(Data("\u{1B}[?2004h\u{1B}[?1000;1006h\u{1B}[?1h\u{1B}[>4;2m".utf8))
        try await syncDA()
        written.clear()
        XCTAssertTrue(view.pasteWithProtection(text: "line1\nline2"))
        let paneAPaste = await waitForOutput(containing: "\u{1B}[200~line1\nline2\u{1B}[201~")
        XCTAssertEqual(paneAPaste, "\u{1B}[200~line1\nline2\u{1B}[201~")

        written.clear()
        sendLeftClick()
        let paneAMouse = await waitForOutput(containing: "\u{1B}[<0;")
        XCTAssertTrue(paneAMouse.contains("\u{1B}[<0;"), "expected SGR mouse report on pane A, got: \(paneAMouse.debugDescription)")

        // Step B: Switch Pane A -> Pane C (bare shell, all modes off).
        session.receive(AxonTerminalSlot.paneSwitchModeResetBytes)
        let metaC = TmuxCCConnection.parseHydrationMeta("@2|4|0|24|1|0|80|80|24|1|0|0|0|0|0|0|0|VT10x")
        let snapC = TmuxCCConnection.formatSnapshotPayload(rawSnapshot: "zsh%", meta: metaC, alternateOn: false)
        session.receive(snapC)
        try await syncDA()
        written.clear()
        sendLeftClick()
        let paneCMouse = await waitForOutput(containing: "\u{1B}[<", timeoutMs: 120)
        XCTAssertFalse(paneCMouse.contains("\u{1B}[<"), "mouse tracking bled from agent pane into bare shell: \(paneCMouse.debugDescription)")

        // Step C: Switch Pane C -> Pane B (agent with bracketed paste + app cursor + ext2, no mouse).
        session.receive(AxonTerminalSlot.paneSwitchModeResetBytes)
        let metaB = TmuxCCConnection.parseHydrationMeta("@3|7|0|24|1|0|80|80|24|1|1|1|0|0|0|0|0|Ext 2")
        let snapB = TmuxCCConnection.formatSnapshotPayload(rawSnapshot: "claude>", meta: metaB, alternateOn: false)
        session.receive(snapB)
        try await syncDA()
        written.clear()
        XCTAssertTrue(view.pasteWithProtection(text: "line1\nline2"))
        let paneBPaste = await waitForOutput(containing: "\u{1B}[200~line1\nline2\u{1B}[201~")
        XCTAssertEqual(paneBPaste, "\u{1B}[200~line1\nline2\u{1B}[201~", "bracketed paste mode was not restored after switching to agent pane")
    }

    func testParseHydrationMetaHandlesPipeDelimiterSpacesAndLegacyMissingVars() throws {
        let metaExt1 = try XCTUnwrap(TmuxCCConnection.parseHydrationMeta("@1|4|12|24|1|0|80|80|24|1|1|1|1|1|0|0|1|Ext 1"))
        XCTAssertEqual(metaExt1.windowID, "@1")
        XCTAssertEqual(metaExt1.cursorX, 4)
        XCTAssertEqual(metaExt1.cursorY, 12)
        XCTAssertEqual(metaExt1.paneHeight, 24)
        XCTAssertTrue(metaExt1.cursorVisible)
        XCTAssertFalse(metaExt1.alternateOn)
        let snapExt1 = String(decoding: TmuxCCConnection.formatSnapshotPayload(rawSnapshot: "hi", meta: metaExt1, alternateOn: false), as: UTF8.self)
        for seq in ["\u{1B}[?2004h", "\u{1B}[?1h", "\u{1B}=", "\u{1B}[?1000h", "\u{1B}[?1006h", "\u{1B}[>4;1m"] {
            XCTAssertTrue(snapExt1.contains(seq), "expected \(seq.debugDescription) in snapExt1")
        }

        let metaExt2 = try XCTUnwrap(TmuxCCConnection.parseHydrationMeta("@1|4|12|24|1|1|80|80|24|1|1|0|0|0|1|0|1|Ext 2"))
        XCTAssertTrue(metaExt2.alternateOn)
        let snapExt2 = String(decoding: TmuxCCConnection.formatSnapshotPayload(rawSnapshot: "tui", meta: metaExt2, alternateOn: true), as: UTF8.self)
        for seq in ["\u{1B}[?2004h", "\u{1B}[?1002h", "\u{1B}[?1006h", "\u{1B}[>4;2m"] {
            XCTAssertTrue(snapExt2.contains(seq), "expected \(seq.debugDescription) in alternate snapExt2")
        }

        // Legacy tmux missing variables (empty fields after |) must still parse cleanly with modes turned off.
        let legacyPipe = try XCTUnwrap(TmuxCCConnection.parseHydrationMeta("@1|4|12|24|1|0|80|80|24|1||||||||"))
        let snapLegacyPipe = String(decoding: TmuxCCConnection.formatSnapshotPayload(rawSnapshot: "old", meta: legacyPipe, alternateOn: false), as: UTF8.self)
        for seq in ["\u{1B}[?2004l", "\u{1B}[?1l", "\u{1B}>", "\u{1B}[?9;1000;1002;1003;1005;1006l", "\u{1B}[>4;0m"] {
            XCTAssertTrue(snapLegacyPipe.contains(seq), "expected \(seq.debugDescription) in legacyPipe")
        }

        // Old 10-field space-delimited format must also remain parseable with defaults off.
        let legacySpace = try XCTUnwrap(TmuxCCConnection.parseHydrationMeta("@1 4 12 24 1 0 80 80 24 1"))
        let snapLegacySpace = String(decoding: TmuxCCConnection.formatSnapshotPayload(rawSnapshot: "old", meta: legacySpace, alternateOn: false), as: UTF8.self)
        for seq in ["\u{1B}[?2004l", "\u{1B}[?1l", "\u{1B}>", "\u{1B}[?9;1000;1002;1003;1005;1006l", "\u{1B}[>4;0m"] {
            XCTAssertTrue(snapLegacySpace.contains(seq), "expected \(seq.debugDescription) in legacySpace")
        }
    }

    @MainActor
    func testLiveTmuxSwitchHydratesModesBetweenAgentAndShell() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-modes", local: true, tmuxBin: wrapperPath)

        _ = try runTmux(wrapperPath: wrapperPath, args: [
            "new-session", "-d", "-s", "modes", "-n", "agent",
            "/bin/sh -c \"printf '\\033[?2004h\\033[?1h\\033=\\033[?1000h\\033[?1006h\\033[>4;2mAGENT_READY\\n'; exec /bin/cat\""
        ])
        _ = try? runTmux(wrapperPath: wrapperPath, args: ["set", "-g", "extended-keys", "on"])
        _ = try runTmux(wrapperPath: wrapperPath, args: [
            "new-window", "-t", "modes", "-n", "plain",
            "/bin/sh -c \"printf 'PLAIN_READY\\n'; exec /bin/cat\""
        ])

        let agentPaneID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "modes:agent", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let plainPaneID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "modes:plain", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(agentPaneID.hasPrefix("%"))
        XCTAssertTrue(plainPaneID.hasPrefix("%"))

        for _ in 0 ..< 50 {
            let capA = (try? runTmux(wrapperPath: wrapperPath, args: ["capture-pane", "-p", "-t", agentPaneID])) ?? ""
            let capP = (try? runTmux(wrapperPath: wrapperPath, args: ["capture-pane", "-p", "-t", plainPaneID])) ?? ""
            if capA.contains("AGENT_READY") && capP.contains("PLAIN_READY") { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        let conn = TmuxCCConnection(host: host, session: "modes", controlDir: tempDir.path)
        try await conn.connect()
        defer { Task { await conn.disconnect() } }

        let received = LockedDataBuffer()
        let written = LockedDataBuffer()
        let session = InMemoryTerminalSession(
            write: { data in written.append(data) },
            resize: { _ in }
        )
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(
            backend: .inMemory(session),
            workingDirectory: nil,
            context: .split
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        window.makeFirstResponder(view)
        view.setSurfaceVisible(true)
        view.fitToSize()
        defer {
            view.setSurfaceVisible(false)
            window.contentView = nil
        }

        func waitForMarker(_ marker: String) async {
            for _ in 0 ..< 100 {
                if received.string().contains(marker) { return }
                try? await Task.sleep(for: .milliseconds(25))
            }
            XCTFail("timed out waiting for marker \(marker), got: \(received.string())")
        }

        func syncDA() async throws {
            let before = written.rawData().count
            session.receive(Data("\u{1B}[c".utf8))
            for _ in 0 ..< 150 {
                let bytes = written.rawData()
                if bytes.count > before,
                   bytes.subdata(in: before ..< bytes.count).range(of: Data("\u{1B}[?".utf8)) != nil
                {
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("timed out waiting for Ghostty DA probe response")
        }

        func waitForOutput(containing expected: String, timeoutMs: Int = 500) async -> String {
            let steps = max(1, timeoutMs / 10)
            for _ in 0 ..< steps {
                let str = written.string()
                if str.contains(expected) { return str }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return written.string()
        }

        func sendLeftClick() {
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )!
            view.mouseDown(with: event)
        }

        // 1. Subscribe to agent window.
        let tok1 = try await conn.subscribe(paneID: agentPaneID, hydrate: true, onOutput: { data in
            received.append(data)
            session.receive(data)
        })
        await waitForMarker("AGENT_READY")
        try await syncDA()
        written.clear()
        XCTAssertTrue(view.pasteWithProtection(text: "a\nb"))
        let agentPaste1 = await waitForOutput(containing: "\u{1B}[200~a\nb\u{1B}[201~")
        XCTAssertEqual(agentPaste1, "\u{1B}[200~a\nb\u{1B}[201~")

        // 2. Switch to plain window.
        await conn.unsubscribe(tok1)
        received.clear()
        session.receive(AxonTerminalSlot.paneSwitchModeResetBytes)
        let tok2 = try await conn.subscribe(paneID: plainPaneID, hydrate: true, onOutput: { data in
            received.append(data)
            session.receive(data)
        })
        await waitForMarker("PLAIN_READY")
        try await syncDA()
        written.clear()
        sendLeftClick()
        let plainMouse = await waitForOutput(containing: "\u{1B}[<", timeoutMs: 120)
        XCTAssertFalse(plainMouse.contains("\u{1B}[<"), "mouse bled into plain tmux window: \(plainMouse.debugDescription)")

        written.clear()
        XCTAssertTrue(view.pasteWithProtection(text: "a\nb"))
        let plainPaste = await waitForOutput(containing: "\u{1B}[200~", timeoutMs: 120)
        XCTAssertFalse(plainPaste.contains("\u{1B}[200~"), "plain tmux window must not get bracketed paste markers")

        // 3. Switch back to agent window -> bracketed paste must be restored again.
        await conn.unsubscribe(tok2)
        received.clear()
        session.receive(AxonTerminalSlot.paneSwitchModeResetBytes)
        let tok3 = try await conn.subscribe(paneID: agentPaneID, hydrate: true, onOutput: { data in
            received.append(data)
            session.receive(data)
        })
        await waitForMarker("AGENT_READY")
        try await syncDA()
        written.clear()
        XCTAssertTrue(view.pasteWithProtection(text: "a\nb"))
        let agentPaste2 = await waitForOutput(containing: "\u{1B}[200~a\nb\u{1B}[201~")
        XCTAssertEqual(agentPaste2, "\u{1B}[200~a\nb\u{1B}[201~")
        await conn.unsubscribe(tok3)
    }

    // R8 / Item 9: real production-path test where disconnect happens during establishConnection's post-handshake tail (list-panes).
    func testReconnectLoopResumesWhenDisconnectOccursDuringPostHandshakeTail() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-r8-tail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let countFile = tempDir.appendingPathComponent("attempts").path
        let triggerFile = tempDir.appendingPathComponent("drop1").path
        let scriptURL = tempDir.appendingPathComponent("fake-cc-tmux.sh")
        let script = """
        #!/bin/sh
        c=0
        if [ -f "\(countFile)" ]; then c=$(cat "\(countFile)"); fi
        c=$((c + 1))
        echo "$c" > "\(countFile)"
        num=1
        while IFS= read -r line; do
          case "$line" in
            detach-client*)
              exit 0
              ;;
            list-panes*)
              if [ "$c" -eq 2 ]; then
                # Simulate abrupt disconnect during post-handshake tail (after refresh-client succeeded).
                exit 1
              fi
              printf '%%begin 1000 %d 1\\n%%end 1000 %d 1\\n' "$num" "$num"
              num=$((num + 1))
              if [ "$c" -eq 1 ]; then
                while [ ! -f "\(triggerFile)" ]; do sleep 0.02; done
                exit 1
              fi
              ;;
            *)
              printf '%%begin 1000 %d 1\\n%%end 1000 %d 1\\n' "$num" "$num"
              num=$((num + 1))
              ;;
          esac
        done
        """
        try Data(script.utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let host = HostConfig(id: "local", label: "cc-tail", local: true, tmuxBin: scriptURL.path)
        let conn = TmuxCCConnection(
            host: host,
            session: "tail",
            controlDir: tempDir.path,
            reconnectBackoffSchedule: [0.1, 0.1]
        )
        try await conn.connect()
        _ = await conn.testRegisterHydratingSubscriber(paneID: "%1", generation: 1, onOutput: { _ in })

        // Trigger disconnect on attempt 1 -> attempt 2 completes handshake then exits in list-panes -> attempt 3 must connect.
        try Data("1".utf8).write(to: URL(fileURLWithPath: triggerFile))

        var attempts = 0
        var finalState: CCConnectionState = .disconnected
        for _ in 0 ..< 100 {
            attempts = (try? String(contentsOfFile: countFile, encoding: .utf8))
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
            finalState = await conn.state
            if attempts >= 3 && finalState == .connected {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        await conn.disconnect()
        XCTAssertEqual(attempts, 3, "reconnect loop must retry after post-handshake tail disconnect on attempt 2")
        XCTAssertEqual(finalState, .connected, "connection must reach .connected on attempt 3")
    }

    // Item 10: unsubscribing the last subscriber of a paused pane sends refresh-client -A '<pane>:continue'.
    func testUnsubscribePausedLastSubscriberSendsContinue() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-unsub", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: [
            "new-session", "-d", "-s", "unsub", "-n", "main", "/bin/cat"
        ])
        let paneID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "unsub:main", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let conn = TmuxCCConnection(host: host, session: "unsub", controlDir: tempDir.path)
        try await conn.connect()
        defer { Task { await conn.disconnect() } }

        let tok1 = try await conn.subscribe(paneID: paneID, hydrate: false, onOutput: { _ in })
        let tok2 = try await conn.subscribe(paneID: paneID, hydrate: false, onOutput: { _ in })
        await conn.testRegisterPausedPaneForTest(paneID)

        // First unsubscribe keeps paneID subscribed -> must NOT send continue yet.
        _ = await conn.unsubscribe(tok1)
        let pausedAfterFirst = await conn.isPanePaused(paneID)
        XCTAssertTrue(pausedAfterFirst)
        let cmdsAfterFirst = await conn.testContinueCommands()
        XCTAssertFalse(cmdsAfterFirst.contains("refresh-client -A '\(paneID):continue'"))

        // Last unsubscribe removes paneID from pausedPanes and sends continue.
        _ = await conn.unsubscribe(tok2)
        let pausedAfterLast = await conn.isPanePaused(paneID)
        XCTAssertFalse(pausedAfterLast)
        let cmdsAfterLast = await conn.testContinueCommands()
        XCTAssertTrue(cmdsAfterLast.contains("refresh-client -A '\(paneID):continue'"), "expected continue command, got: \(cmdsAfterLast)")
    }

    // Item 11: visible TmuxCCSlot rehydrates on reconnect/%continue; hidden slot defers until setVisible(true).
    @MainActor
    func testCCSlotRehydratesWhenVisibleAndDefersWhenHidden() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-rehy", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: [
            "new-session", "-d", "-s", "rehy", "-n", "main",
            "/bin/sh -c \"printf 'REHY_MARKER_1\\n'; exec /bin/cat\""
        ])
        let paneID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "rehy:main", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }

        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let item = AgentItem(
            key: "local:\(paneID)",
            pane: PaneInfo(
                hostID: "local",
                hostLabel: "cc-rehy",
                local: true,
                tmuxBin: wrapperPath,
                paneID: paneID,
                session: "rehy",
                windowIndex: 0,
                windowName: "main",
                paneIndex: 0,
                cwd: "/tmp"
            ),
            provider: .shell,
            state: .idle,
            displayName: "main"
        )

        let slot = TmuxCCSlot(
            target: item,
            controller: controller,
            sessionManager: manager,
            hostConfig: host,
            controlDir: tempDir.path
        )
        try slot.start()
        defer { slot.terminate() }

        for _ in 0 ..< 100 {
            if slot.activeCCConnection != nil && !slot.isLoading { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let conn = try XCTUnwrap(slot.activeCCConnection)

        // Hidden slot receiving %continue must NOT immediately rehydrate; becoming visible triggers it.
        slot.setVisible(false)
        let beforeHidden = await conn.testHydrationCounter()
        await conn.testFeedEvent(.continue(paneID: paneID))
        try? await Task.sleep(for: .milliseconds(150))
        let afterHidden = await conn.testHydrationCounter()
        XCTAssertEqual(afterHidden, beforeHidden, "hidden slot must defer rehydrate until visible")

        slot.setVisible(true)
        for _ in 0 ..< 60 {
            let count = await conn.testHydrationCounter()
            if count > beforeHidden { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let afterVisible = await conn.testHydrationCounter()
        XCTAssertGreaterThan(afterVisible, beforeHidden, "becoming visible must flush deferred rehydrate")

        // Visible slot receiving %continue must rehydrate immediately.
        let beforeVisibleContinue = afterVisible
        await conn.testFeedEvent(.continue(paneID: paneID))
        for _ in 0 ..< 60 {
            let count = await conn.testHydrationCounter()
            if count > beforeVisibleContinue { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let afterVisibleContinue = await conn.testHydrationCounter()
        XCTAssertGreaterThan(afterVisibleContinue, beforeVisibleContinue, "visible slot must rehydrate on %continue")
    }

    // Item 12: stale PTYProcess exit after reattach must not invoke onExit.
    @MainActor
    func testTmuxTerminalSlotIgnoresStalePTYExitAfterReattach() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-stale-pty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let counterPath = tempDir.appendingPathComponent("count").path
        let wrapperURL = tempDir.appendingPathComponent("fake-tmux.sh")
        let script = """
        #!/bin/sh
        c=0
        if [ -f "\(counterPath)" ]; then c=$(cat "\(counterPath)"); fi
        c=$((c + 1))
        echo "$c" > "\(counterPath)"
        if [ "$c" -eq 1 ]; then
          echo "FIRST_RUN"
          sleep 0.35
          exit 7
        else
          echo "SECOND_RUN"
          sleep 5
          exit 0
        fi
        """
        try Data(script.utf8).write(to: wrapperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)

        struct FailingRunner: ScriptRunning {
            func runScript(host _: HostConfig, controlDir _: String, script _: String, timeout _: TimeInterval) async throws -> ShellRunResult {
                throw NSError(domain: "test", code: 1)
            }
        }

        let pane1 = AgentItem(
            key: "local:%1",
            pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, tmuxBin: wrapperURL.path, paneID: "%1", session: "s1", windowIndex: 0, windowName: "w1", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "w1"
        )
        let pane2 = AgentItem(
            key: "local:%2",
            pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, tmuxBin: wrapperURL.path, paneID: "%2", session: "s2", windowIndex: 0, windowName: "w2", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "w2"
        )

        final class ExitCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func inc() { lock.withLock { count += 1 } }
            func get() -> Int { lock.withLock { count } }
        }
        let exits = ExitCounter()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let slot = TmuxTerminalSlot(
            target: pane1,
            controller: controller,
            controlDir: tempDir.path,
            scriptRunner: FailingRunner(),
            loadingFallbackSeconds: 0.2
        )
        slot.onExit = { _ in exits.inc() }
        try slot.start()
        defer { slot.terminate() }

        // Wait until fake tmux invocation #1 has started.
        for _ in 0 ..< 50 {
            if let text = try? String(contentsOfFile: counterPath, encoding: .utf8),
               text.trimmingCharacters(in: .whitespacesAndNewlines) == "1" { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        // Trigger reattach before run #1 exits.
        await slot.switchTarget(to: pane2)

        // Wait past run #1's 0.35s exit deadline.
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(exits.get(), 0, "stale PTYProcess exit from before reattach must not fire onExit")
    }

    // Item 28: acquiring a connection and releasing it unused without subscribing disconnects & removes it.
    func testSessionManagerReleaseUnusedConnectionIfEmptyDisconnectsAndRemoves() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-unused", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: [
            "new-session", "-d", "-s", "unused", "-n", "main", "/bin/cat"
        ])

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }

        let key = CCSessionKey(hostID: "local", session: "unused")
        let conn = try await manager.acquireConnection(host: host, session: "unused")
        let countBefore = await manager.activeConnectionCount
        XCTAssertEqual(countBefore, 1)

        await manager.releaseUnusedConnectionIfEmpty(for: key, connection: conn)
        let countAfter = await manager.activeConnectionCount
        XCTAssertEqual(countAfter, 0, "unused control-mode connection must be removed")
        let state = await conn.state
        XCTAssertEqual(state, .disconnected, "unused control-mode connection must be disconnected")
    }

    // R2: input typed while connecting or switching target must be preserved and delivered in order.
    @MainActor
    func testCCSlotPreservesPreConnectAndSwitchInputInOrder() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r2", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r2", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-t", "r2", "-n", "w2", "/bin/cat"])
        let pane1ID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r2:w1", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let pane2ID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r2:w2", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)

        let item1 = AgentItem(
            key: "local:\(pane1ID)",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r2", local: true, tmuxBin: wrapperPath, paneID: pane1ID, session: "r2", windowIndex: 0, windowName: "w1", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "w1"
        )
        let item2 = AgentItem(
            key: "local:\(pane2ID)",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r2", local: true, tmuxBin: wrapperPath, paneID: pane2ID, session: "r2", windowIndex: 1, windowName: "w2", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "w2"
        )

        let slot = TmuxCCSlot(target: item1, controller: controller, sessionManager: manager, hostConfig: host, controlDir: tempDir.path)
        try slot.start()
        defer { slot.terminate() }

        // Type immediately before control-mode connection finishes attaching.
        slot.sendInput(Data("PRE1_".utf8))
        for _ in 0 ..< 100 {
            if slot.activeCCConnection != nil && !slot.isLoading { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        slot.sendInput(Data("POST1\n".utf8))

        var cap1 = ""
        for _ in 0 ..< 60 {
            cap1 = (try? runTmux(wrapperPath: wrapperPath, args: ["capture-pane", "-p", "-t", pane1ID])) ?? ""
            if cap1.contains("PRE1_POST1") { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(cap1.contains("PRE1_POST1"), "expected pre-connect input preserved in order, got: \(cap1)")

        // Type immediately during switchTarget after beginNewTarget() executes and before subscribe finishes.
        let swTask = Task { @MainActor in await slot.switchTarget(to: item2) }
        await Task.yield()
        slot.sendInput(Data("PRE2_".utf8))
        await swTask.value
        slot.sendInput(Data("POST2\n".utf8))

        var cap2 = ""
        for _ in 0 ..< 60 {
            cap2 = (try? runTmux(wrapperPath: wrapperPath, args: ["capture-pane", "-p", "-t", pane2ID])) ?? ""
            if cap2.contains("PRE2_POST2") { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let cap1After = (try? runTmux(wrapperPath: wrapperPath, args: ["capture-pane", "-p", "-t", pane1ID])) ?? ""
        XCTAssertTrue(cap2.contains("PRE2_POST2"), "expected switch pre-subscribe input preserved in order, got: \(cap2)")
        XCTAssertFalse(cap1After.contains("PRE2_"), "input for pane2 must not leak to pane1, got: \(cap1After)")
    }

    // R3: applyTmuxLayout must honor user-initiated 1->2 split focus and consume pendingUserSplitAt.
    @MainActor
    func testApplyTmuxLayoutHonorsUserSplitOn1To2AndDoesNotStealOnExternalSplit() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r3", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r3", "-n", "main", "/bin/cat"])
        let p1 = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r3:main", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let factory = LiveTabSurfaceSlotFactory(
            controller: controller,
            controlDir: tempDir.path,
            ccSessionManager: manager,
            hostConfigProvider: { _ in host }
        )
        let pool = TabSurfacePool(slotFactory: factory)
        let item = AgentItem(
            key: "local:\(p1)",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r3", local: true, tmuxBin: wrapperPath, paneID: p1, session: "r3", windowIndex: 0, windowName: "main", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "main"
        )
        let tab = pool.commit(item: item, activate: true)
        defer { pool.terminateAll() }

        var liveConn: TmuxCCConnection?
        for _ in 0 ..< 100 {
            if let cc = tab.tmuxSlot as? TmuxCCSlot, let c = cc.activeCCConnection {
                liveConn = c
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        let conn = try XCTUnwrap(liveConn)

        func makeLayout(_ ids: [String], active: String) -> TmuxWindowLayoutUpdate {
            var root: SplitNode<String> = .leaf(ids[0])
            for id in ids.dropFirst() {
                root = .split(axis: .horizontal, ratio: 0.5, first: root, second: .leaf(id))
            }
            return TmuxWindowLayoutUpdate(
                windowID: "@1",
                layout: TmuxParsedLayout(root: root, paneRects: [:], activePaneID: active, windowWidth: 120, windowHeight: 40),
                isZoomed: false,
                activePaneID: active
            )
        }

        // User-initiated 1 -> 2 split must focus %2 and consume pendingUserSplitAt.
        pool.expectUserSplit(in: tab.id)
        pool.applyTmuxLayout(makeLayout([p1, "%201"], active: "%201"), toTabID: tab.id, connection: conn)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "%201", "user-initiated 1->2 tmux split must focus new pane")
        XCTAssertFalse(tab.consumePendingUserSplit(), "pendingUserSplitAt must be consumed on 1->2 split")

        // External 2 -> 3 split without expectUserSplit must NOT steal focus.
        pool.applyTmuxLayout(makeLayout([p1, "%201", "%202"], active: "%202"), toTabID: tab.id, connection: conn)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "%201", "external 2->3 tmux split must not steal focus")

        // User-initiated 3 -> 4 split focuses %203.
        pool.expectUserSplit(in: tab.id)
        pool.applyTmuxLayout(makeLayout([p1, "%201", "%202", "%203"], active: "%203"), toTabID: tab.id, connection: conn)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "%203", "user-initiated 3->4 tmux split must focus new pane")

        // Initial 1 -> 2 layout WITHOUT expectUserSplit keeps focus on primary pane.
        let tab2 = pool.commit(item: AgentItem(
            key: "local:%99",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r3", local: true, tmuxBin: wrapperPath, paneID: "%99", session: "r3", windowIndex: 0, windowName: "main", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "main"
        ), activate: false)
        pool.applyTmuxLayout(makeLayout(["%99", "%100"], active: "%100"), toTabID: tab2.id, connection: conn)
        XCTAssertEqual(tab2.tmuxSplitTree?.focusedPaneID, "%99", "non-user initial 1->2 layout must keep focus on primary pane")
    }

    // R4: concurrent acquireConnection callers share a hold; first caller abandoning must not disconnect second caller.
    func testConcurrentAcquireSurvivesFirstCallerAbandonment() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r4", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r4", "-n", "main", "/bin/cat"])
        let paneID = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r4:main", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let key = CCSessionKey(hostID: "local", session: "r4")

        async let c1 = manager.acquireConnection(host: host, session: "r4")
        async let c2 = manager.acquireConnection(host: host, session: "r4")
        let (conn1, conn2) = try await (c1, c2)
        XCTAssertTrue(conn1 === conn2, "concurrent acquires must share one connection")

        // Caller 1 abandons before caller 2 subscribes.
        await manager.releaseUnusedConnectionIfEmpty(for: key, connection: conn1)
        let stateAfterFirstRelease = await conn2.state
        let activeCountAfterFirstRelease = await manager.activeConnectionCount
        XCTAssertEqual(stateAfterFirstRelease, .connected, "abandoning first acquire must not disconnect second holder")
        XCTAssertEqual(activeCountAfterFirstRelease, 1)

        // Caller 2 subscribes, completes its acquire hold, and receives live output.
        let output = LockedDataBuffer()
        let token = try await conn2.subscribe(paneID: paneID, hydrate: false, onOutput: { data in
            output.append(data)
        })
        await manager.finishAcquire(for: key, connection: conn2, subscribed: true)
        try await conn2.sendInput(paneID: paneID, data: Data("R4_ALIVE\n".utf8))
        for _ in 0 ..< 60 {
            if output.string().contains("R4_ALIVE") { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(output.string().contains("R4_ALIVE"), "second holder must subscribe and receive output, got: \(output.string())")

        await manager.releaseSubscriber(for: key, token: token)
        let finalCount = await manager.activeConnectionCount
        let finalState = await conn2.state
        XCTAssertEqual(finalCount, 0)
        XCTAssertEqual(finalState, .disconnected)
    }

    // R4b: a disconnected connection must be replaced immediately even while another caller still holds a pending acquire.
    func testAcquireReplacesDisconnectedConnectionEvenWhenAnotherCallerHoldsPendingAcquire() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r4b", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r4b", "-n", "main", "/bin/cat"])

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let key = CCSessionKey(hostID: "local", session: "r4b")

        let conn1 = try await manager.acquireConnection(host: host, session: "r4b")
        // Intentionally do NOT release conn1's hold, and force conn1 to disconnect.
        await conn1.disconnect()

        let start = ContinuousClock.now
        let conn2 = try await manager.acquireConnection(host: host, session: "r4b")
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .seconds(2), "acquire must not spin on disconnected held connection")
        XCTAssertFalse(conn1 === conn2, "expected fresh connection after prior connection disconnected")
        let state2 = await conn2.state
        XCTAssertEqual(state2, .connected)

        // Late release of stale conn1 must not affect conn2.
        await manager.releaseUnusedConnectionIfEmpty(for: key, connection: conn1)
        let state2After = await conn2.state
        let countAfter = await manager.activeConnectionCount
        XCTAssertEqual(state2After, .connected)
        XCTAssertEqual(countAfter, 1)

        await manager.releaseUnusedConnectionIfEmpty(for: key, connection: conn2)
    }

    // R7: undocking back to single-pane or same-window multi-pane remote split must reattach layout tracking and viewport sync.
    @MainActor
    func testUndockPaneRestoresLiveLayoutTrackingAndSplitViewportSync() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r7", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r7", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-t", "r7", "-n", "w2", "/bin/cat"])
        let p1 = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r7:w1", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let w1 = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r7:w1", "-F", "#{window_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let p2 = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r7:w2", "-F", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let w2 = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r7:w2", "-F", "#{window_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let factory = LiveTabSurfaceSlotFactory(
            controller: controller,
            controlDir: tempDir.path,
            ccSessionManager: manager,
            hostConfigProvider: { _ in host }
        )
        let pool = TabSurfacePool(slotFactory: factory)
        defer { pool.terminateAll() }

        let item1 = AgentItem(
            key: "local:\(p1)",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r7", local: true, tmuxBin: wrapperPath, paneID: p1, session: "r7", windowIndex: 0, windowName: "w1", paneIndex: 0, cwd: "/tmp", windowID: w1),
            provider: .shell,
            state: .idle,
            displayName: "w1"
        )
        let item2 = AgentItem(
            key: "local:\(p2)",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r7", local: true, tmuxBin: wrapperPath, paneID: p2, session: "r7", windowIndex: 1, windowName: "w2", paneIndex: 0, cwd: "/tmp", windowID: w2),
            provider: .shell,
            state: .idle,
            displayName: "w2"
        )

        let tab = pool.commit(item: item1, activate: true)
        for _ in 0 ..< 100 {
            if let cc = tab.tmuxSlot as? TmuxCCSlot, cc.activeCCConnection != nil, !cc.isLoading { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await Task.sleep(for: .milliseconds(150))

        // Dock w2, then undock w2 -> collapses back to single-pane w1; live split must still be tracked!
        let docked1 = try XCTUnwrap(pool.dockPane(item: item2, position: .right, in: tab.id))
        XCTAssertTrue(tab.isDockedComposite)
        pool.undockPane(paneID: docked1.id, in: tab.id)
        XCTAssertFalse(tab.isDockedComposite)
        try? await Task.sleep(for: .milliseconds(200))

        _ = try runTmux(wrapperPath: wrapperPath, args: ["split-window", "-h", "-t", p1, "/bin/cat"])
        for _ in 0 ..< 80 {
            if tab.paneCount == 2 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(tab.paneCount, 2, "single-pane undock must restore live layout tracking")

        // Dock w2 into the 2-pane tab, then undock w2 -> collapses back to 2-pane same-window split.
        let docked2 = try XCTUnwrap(pool.dockPane(item: item2, position: .bottom, in: tab.id))
        XCTAssertTrue(tab.isDockedComposite)
        pool.undockPane(paneID: docked2.id, in: tab.id)
        XCTAssertFalse(tab.isDockedComposite)
        XCTAssertEqual(tab.tmuxSplitTree?.paneCount, 2)
        for slot in tab.tmuxPaneSlots.values {
            let cc = try XCTUnwrap(slot as? TmuxCCSlot)
            XCTAssertNotNil(cc.onViewportSizeChange, "surviving control-mode split panes must restore viewport size sync")
        }
        try? await Task.sleep(for: .milliseconds(200))

        _ = try runTmux(wrapperPath: wrapperPath, args: ["split-window", "-v", "-t", p1, "/bin/cat"])
        for _ in 0 ..< 80 {
            if tab.paneCount == 3 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(tab.paneCount, 3, "multi-pane undock must restore live layout tracking")
    }

    // R11: Cmd+W closes viewer tab only on remote single/multi-split tabs without killing remote panes.
    @MainActor
    func testCmdWClosesRemoteMultiSplitViewerOnlyWithoutKillingPanes() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r11", local: true, tmuxBin: wrapperPath)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r11", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["split-window", "-h", "-t", "r11:w1", "/bin/cat"])
        let panesBefore = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r11:w1", "-F", "#{pane_id}"])
            .split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(panesBefore.count, 2)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let factory = LiveTabSurfaceSlotFactory(
            controller: controller,
            controlDir: tempDir.path,
            ccSessionManager: manager,
            hostConfigProvider: { _ in host }
        )
        var config = NekoxConfig.defaults()
        config.hosts = [host]
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let wc = MainWindowController(
            config: config,
            hiddenStore: HiddenStore(fileURL: nil),
            slotFactoryOverride: factory
        )
        defer { wc.shutdown() }
        let pool = wc.tabPool

        let item = AgentItem(
            key: "local:\(panesBefore[0])",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r11", local: true, tmuxBin: wrapperPath, paneID: panesBefore[0], session: "r11", windowIndex: 0, windowName: "w1", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "w1"
        )
        let tmuxTab = pool.commit(item: item, activate: true)
        for _ in 0 ..< 100 {
            if tmuxTab.paneCount == 2 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(tmuxTab.paneCount, 2)

        // 1. Remote multi-split tmux tab -> closes viewer tab, both live tmux panes survive!
        XCTAssertEqual(MainWindowController.closeFocusedBehavior(for: tmuxTab), .closeRemoteViewerTab(tmuxTab.id))
        wc.closeFocusedPaneOrTab()
        XCTAssertTrue(pool.tabs.isEmpty)
        try? await Task.sleep(for: .milliseconds(200))
        let panesAfter = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-t", "r11:w1", "-F", "#{pane_id}"])
            .split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(panesAfter.count, 2, "Cmd+W on remote multi-split tmux tab must NOT kill any remote pane")

        // 2. Remote multi-split Axon tab -> closes viewer tab cleanly.
        let axon1 = AgentItem(
            key: "ax:p1",
            pane: PaneInfo(hostID: "ax", hostLabel: "ax", paneID: "p1", session: "s", windowIndex: 0, windowName: "w", paneIndex: 0, cwd: "/tmp", backendKind: .native, windowID: "w1"),
            provider: .shell,
            state: .idle,
            displayName: "p1"
        )
        let axonTab = pool.commit(item: axon1, activate: true)
        axonTab.tmuxSplitTree = SplitTree(
            root: .split(axis: .horizontal, ratio: 0.5, first: .leaf("p1"), second: .leaf("p2")),
            focusedPaneID: "p1"
        )
        axonTab.tmuxPaneSlots = [:]
        XCTAssertEqual(MainWindowController.closeFocusedBehavior(for: axonTab), .closeRemoteViewerTab(axonTab.id))
        wc.closeFocusedPaneOrTab()
        XCTAssertTrue(pool.tabs.isEmpty)

        // 3. Local 2-pane split tab -> closes only focused local pane, 1 remains.
        let localTab = pool.newLocalTab()
        _ = pool.splitFocusedLocal(axis: .horizontal)
        XCTAssertEqual(localTab.paneCount, 2)
        XCTAssertEqual(MainWindowController.closeFocusedBehavior(for: localTab), .closeLocalPaneOrTab)
        wc.closeFocusedPaneOrTab()
        XCTAssertEqual(localTab.paneCount, 1)

        // 4. Composite mixed tab -> undocks only focused pane.
        let remoteOverlay = AgentItem(
            key: "local:\(panesBefore[0])",
            pane: PaneInfo(hostID: "local", hostLabel: "cc-r11", local: true, tmuxBin: wrapperPath, paneID: panesBefore[0], session: "r11", windowIndex: 0, windowName: "w1", paneIndex: 0, cwd: "/tmp"),
            provider: .shell,
            state: .idle,
            displayName: "w1"
        )
        _ = pool.dockPane(item: remoteOverlay, position: .right, in: localTab.id)
        XCTAssertTrue(localTab.isDockedComposite)
        XCTAssertEqual(MainWindowController.closeFocusedBehavior(for: localTab), .undockCompositeFocusedPane)
        wc.closeFocusedPaneOrTab()
        XCTAssertFalse(localTab.isDockedComposite)
        XCTAssertEqual(localTab.paneCount, 1)
    }

    @MainActor
    func testMovePaneOutOfTmuxSplitToNewAndExistingWindow() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-mv", local: true, tmuxBin: wrapperPath)
        func panes() throws -> [String: [String]] {
            let lines = try runTmux(wrapperPath: wrapperPath, args: ["list-panes", "-s", "-t", "mv", "-F", "#{window_index} #{pane_id}"])
            return Dictionary(grouping: lines.split(whereSeparator: \.isNewline).map { $0.split(separator: " ").map(String.init) }) { $0[0] }
                .mapValues { $0.map { $0[1] } }
        }
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "mv", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["split-window", "-h", "-t", "mv:w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["split-window", "-v", "-t", "mv:w1", "/bin/cat"])
        let ids = try XCTUnwrap(try panes().values.first)
        XCTAssertEqual(ids.count, 3)

        let manager = TmuxCCSessionManager(controlDir: tempDir.path)
        defer { Task { await manager.shutdown() } }
        let factory = LiveTabSurfaceSlotFactory(
            controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            controlDir: tempDir.path,
            ccSessionManager: manager,
            hostConfigProvider: { _ in host }
        )
        var config = NekoxConfig.defaults()
        config.hosts = [host]
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let wc = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil), slotFactoryOverride: factory)
        defer { wc.shutdown() }
        let pool = wc.tabPool
        func wait(_ condition: @MainActor () -> Bool) async {
            for _ in 0 ..< 200 where !condition() {
                try? await Task.sleep(for: .milliseconds(25))
            }
        }

        await wc.appState.refreshNow()
        let item = try XCTUnwrap(wc.appState.snapshots.flatMap(\.items).first { $0.pane.paneID == ids[0] })
        let old = pool.commit(item: item, activate: true)
        await wait { old.paneCount == 3 && old.focusedTmuxSlot.flatMap { $0 as? TmuxCCSlot }?.activeCCConnection != nil }
        XCTAssertEqual(old.paneCount, 3)

        // The pane that identifies the tab moves to a new window and opens in its own tab.
        wc.confirmMovePane(.newWindow, source: item)
        await wait { pool.activeTabID != old.id }
        let moved = try XCTUnwrap(pool.activeTab)
        XCTAssertNotEqual(moved.id, old.id)
        XCTAssertEqual(moved.itemKey, item.key)
        XCTAssertEqual(old.itemKey, "local:\(ids[1])")
        XCTAssertEqual(old.tmuxSplitTree.map { Set($0.paneIDs) }, [ids[1], ids[2]])
        XCTAssertEqual(try panes().values.map { Set($0) }.sorted { $0.count < $1.count }, [[ids[0]], [ids[1], ids[2]]])

        // Back beside the others: the open tab of that window shows it, and no tab is added.
        pool.activateTab(id: old.id)
        pool.focusTmuxPane(paneID: ids[2], in: old.id)
        await wait { moved.focusedTmuxSlot.flatMap { $0 as? TmuxCCSlot }?.activeCCConnection != nil }
        let second = try XCTUnwrap(wc.appState.snapshots.flatMap(\.items).first { $0.pane.paneID == ids[2] })
        let target = try XCTUnwrap(wc.movePaneDestinations(for: second).first { $0.item?.key == item.key })
        wc.confirmMovePane(target, source: second)
        await wait { pool.activeTabID == moved.id && moved.paneCount == 2 }
        XCTAssertEqual(pool.activeTabID, moved.id)
        XCTAssertEqual(moved.tmuxSplitTree?.focusedPaneID, ids[2])
        XCTAssertEqual(old.paneCount, 1)
        XCTAssertEqual(pool.tabs.count, 2)
        XCTAssertEqual(try panes().values.map { Set($0) }.sorted { $0.count < $1.count }, [[ids[1]], [ids[0], ids[2]]])
    }

    // R15: Control mode must not crush unshown or newly created tmux windows, and must hand windows back.
    func testControlModePreservesUnshownWindowSizesAndRestoresOnSwitchAndDisconnect() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r15", local: true, tmuxBin: wrapperPath)

        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r15", "-n", "w0", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-t", "r15", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["select-window", "-t", "r15:w0"])

        func windowInfo(_ windowID: String) throws -> (width: Int, height: Int) {
            let out = try runTmux(
                wrapperPath: wrapperPath,
                args: ["display-message", "-p", "-t", windowID, "#{window_width}x#{window_height}"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = out.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else {
                throw NSError(domain: "r15", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad size: \(out)"])
            }
            return (w, h)
        }

        let w0ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15:w0", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let w1ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15:w1", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p1ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15:w1", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Start a real normal tmux client on a 212x50 PTY with a proper controlling tty via python3
        // (Swift 6 marks fork() unavailable, and PTYProcess uses posix_spawn without TIOCSCTTY).
        let ptyHelper = Process()
        ptyHelper.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        ptyHelper.arguments = [
            "-c",
            """
            import fcntl, os, pty, select, signal, struct, subprocess, sys, termios
            wrapper, session = sys.argv[1], sys.argv[2]
            master, slave = pty.openpty()
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 50, 212, 0, 0))
            env = os.environ.copy()
            env['TERM'] = 'xterm-256color'
            env.pop('TMUX', None)
            env.pop('TMUX_PANE', None)
            def setup():
                os.setsid()
                fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            proc = subprocess.Popen([wrapper, 'attach-session', '-t', session], stdin=slave, stdout=slave, stderr=slave, env=env, preexec_fn=setup, close_fds=True)
            os.close(slave)
            def handle_term(*_):
                proc.terminate()
                sys.exit(0)
            signal.signal(signal.SIGTERM, handle_term)
            while True:
                r, _, _ = select.select([master, sys.stdin.fileno()], [], [], 0.2)
                if master in r:
                    try:
                        if not os.read(master, 4096):
                            break
                    except OSError:
                        break
                if sys.stdin.fileno() in r:
                    line = sys.stdin.readline()
                    if not line:
                        break
                    parts = line.strip().split()
                    if len(parts) == 2:
                        cols, rows = int(parts[0]), int(parts[1])
                        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
                if proc.poll() is not None:
                    break
            proc.terminate()
            os.close(master)
            """,
            wrapperPath,
            "r15",
        ]
        let ptyCmdPipe = Pipe()
        ptyHelper.standardInput = ptyCmdPipe
        ptyHelper.standardOutput = Pipe()
        ptyHelper.standardError = Pipe()
        try ptyHelper.run()
        defer {
            try? ptyCmdPipe.fileHandleForWriting.close()
            if ptyHelper.isRunning {
                ptyHelper.terminate()
            }
            ptyHelper.waitUntilExit()
        }

        // Wait for normal client to size w0 to 212 wide.
        var normalReady = false
        for _ in 0 ..< 80 {
            if (try? windowInfo(w0ID).width) == 212 {
                normalReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(normalReady, "normal PTY client did not size w0 to 212")

        // 1. CC connects and subscribes to w1 at 195x47 -> w1 becomes 195x47, w0 MUST stay 212 wide!
        let conn = TmuxCCConnection(host: host, session: "r15", controlDir: tempDir.path, resizeThrottleMs: 0)
        try await conn.connect()
        defer { Task { await conn.disconnect() } }

        let token1 = try await conn.subscribe(
            paneID: p1ID,
            hydrate: true,
            initialViewport: (columns: 195, rows: 47),
            onOutput: { _ in }
        )
        try? await Task.sleep(for: .milliseconds(200))
        let w1AfterSub = try windowInfo(w1ID)
        let w0AfterSub = try windowInfo(w0ID)
        XCTAssertEqual(w1AfterSub.width, 195)
        XCTAssertEqual(w1AfterSub.height, 47)
        XCTAssertEqual(w0AfterSub.width, 212, "unshown active window w0 must NOT be crushed to 80x24")

        // 2. New window w2 created while CC is connected -> MUST take normal client's 212 width (NOT 80x24)!
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-t", "r15", "-n", "w2", "/bin/cat"])
        let w2ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15:w2", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p2ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15:w2", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try? await Task.sleep(for: .milliseconds(200))
        let w2Initial = try windowInfo(w2ID)
        XCTAssertEqual(w2Initial.width, 212, "new window created during CC session must NOT be crushed to 80x24")

        // 3. Normal client resizes to 160x40 and switches between w2 and w0 -> neither may be pinned at 212!
        try ptyCmdPipe.fileHandleForWriting.write(contentsOf: Data("160 40\n".utf8))
        var w2Resized = false
        for _ in 0 ..< 40 {
            if (try? windowInfo(w2ID).width) == 160 {
                w2Resized = true
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(w2Resized, "w2 must follow normal client resize to 160 (got \(String(describing: try? windowInfo(w2ID).width)))")

        _ = try runTmux(wrapperPath: wrapperPath, args: ["select-window", "-t", "r15:\(w0ID)"])
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try windowInfo(w0ID).width, 160, "w0 must follow normal client resize to 160")
        XCTAssertEqual(try windowInfo(w1ID).width, 195, "CC-managed w1 stays 195 while Nekox displays it")

        // 4. CC switches from w1 to w2 -> w1 must be handed back to normal client sizing!
        _ = await conn.unsubscribe(token1)
        let _ = try await conn.subscribe(
            paneID: p2ID,
            hydrate: true,
            initialViewport: (columns: 195, rows: 47),
            onOutput: { _ in }
        )
        _ = try runTmux(wrapperPath: wrapperPath, args: ["select-window", "-t", "r15:\(w1ID)"])
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(try windowInfo(w1ID).width, 160, "released window w1 must return to normal client width 160")
        XCTAssertEqual(try windowInfo(w2ID).width, 195, "newly shown window w2 takes CC viewport width 195")

        // 5. CC disconnects -> w2 must be handed back to normal client sizing!
        await conn.disconnect()
        _ = try runTmux(wrapperPath: wrapperPath, args: ["select-window", "-t", "r15:\(w2ID)"])
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(try windowInfo(w2ID).width, 160, "w2 must return to normal client width 160 after CC disconnect")
    }

    // R15b: Force-killing the control-mode client must still restore window-size via per-connection client-detached hook.
    func testControlModeRestoresWindowSizeViaDetachHookOnForceKillAndPreservesUserHooks() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r15b", local: true, tmuxBin: wrapperPath)

        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r15b", "-n", "w0", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-d", "-t", "r15b", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-d", "-t", "r15b", "-n", "w2", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["select-window", "-t", "r15b:w0"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-hook", "-t", "r15b", "client-detached[0]", "display-message user-keep"])

        func windowSizeValue(_ windowID: String) throws -> String {
            try runTmux(
                wrapperPath: wrapperPath,
                args: ["show-window-options", "-v", "-t", windowID, "window-size"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func windowDims(_ windowID: String) throws -> (width: Int, height: Int) {
            let out = try runTmux(
                wrapperPath: wrapperPath,
                args: ["display-message", "-p", "-t", windowID, "#{window_width}x#{window_height}"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = out.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else {
                throw NSError(domain: "r15b", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad size: \(out)"])
            }
            return (w, h)
        }

        func startNormalClient(cols: Int, rows: Int) throws -> (proc: Process, pipe: Pipe) {
            let ptyHelper = Process()
            ptyHelper.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            ptyHelper.arguments = [
                "-c",
                """
                import fcntl, os, pty, select, signal, struct, subprocess, sys, termios
                wrapper, session, cols, rows = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
                master, slave = pty.openpty()
                fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
                env = os.environ.copy()
                env['TERM'] = 'xterm-256color'
                env.pop('TMUX', None)
                env.pop('TMUX_PANE', None)
                def setup():
                    os.setsid()
                    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
                proc = subprocess.Popen([wrapper, 'attach-session', '-t', session], stdin=slave, stdout=slave, stderr=slave, env=env, preexec_fn=setup, close_fds=True)
                os.close(slave)
                def handle_term(*_):
                    proc.terminate()
                    sys.exit(0)
                signal.signal(signal.SIGTERM, handle_term)
                while True:
                    r, _, _ = select.select([master, sys.stdin.fileno()], [], [], 0.2)
                    if master in r:
                        try:
                            if not os.read(master, 4096):
                                break
                        except OSError:
                            break
                    if sys.stdin.fileno() in r:
                        line = sys.stdin.readline()
                        if not line:
                            break
                        parts = line.strip().split()
                        if len(parts) == 2:
                            c, rw = int(parts[0]), int(parts[1])
                            fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', rw, c, 0, 0))
                    if proc.poll() is not None:
                        break
                proc.terminate()
                os.close(master)
                """,
                wrapperPath,
                "r15b",
                "\(cols)",
                "\(rows)",
            ]
            let cmdPipe = Pipe()
            ptyHelper.standardInput = cmdPipe
            ptyHelper.standardOutput = Pipe()
            ptyHelper.standardError = Pipe()
            try ptyHelper.run()
            return (ptyHelper, cmdPipe)
        }

        func controlClientPIDs() throws -> [pid_t] {
            let out = try runTmux(wrapperPath: wrapperPath, args: ["list-clients", "-F", "#{client_pid} #{client_control_mode}"])
            return out.split(whereSeparator: \.isNewline).compactMap { line in
                let parts = line.split(separator: " ")
                guard parts.count == 2, parts[1] == "1", let pid = Int32(parts[0]) else { return nil }
                return pid
            }
        }

        func killAllControlClients() throws {
            for pid in try controlClientPIDs() where pid > 1 {
                kill(pid, SIGKILL)
            }
        }

        func userHooks() throws -> String {
            try runTmux(wrapperPath: wrapperPath, args: ["show-hooks", "-t", "r15b"])
        }

        let w0ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b:w0", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p0ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b:w0", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let w1ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b:w1", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p1ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b:w1", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        func stopNormalClient(_ proc: Process, pipe: Pipe) async {
            try? pipe.fileHandleForWriting.close()
            if proc.isRunning {
                proc.terminate()
                for _ in 0 ..< 20 {
                    if !proc.isRunning { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if proc.isRunning, proc.processIdentifier > 1 {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }

        let mainClient = try startNormalClient(cols: 200, rows: 50)
        defer {
            try? mainClient.pipe.fileHandleForWriting.close()
            if mainClient.proc.isRunning, mainClient.proc.processIdentifier > 1 {
                kill(mainClient.proc.processIdentifier, SIGKILL)
            }
        }

        var normalReady = false
        for _ in 0 ..< 80 {
            if (try? windowDims(w0ID).width) == 200 {
                normalReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(normalReady, "normal PTY client did not size w0 to 200")

        // Round 1 and Round 2: consecutive SIGKILLs on w0 must both restore window-size to unset and width to 200.
        for round in 1 ... 2 {
            let conn = TmuxCCConnection(
                host: host,
                session: "r15b",
                controlDir: tempDir.path,
                resizeThrottleMs: 0,
                reconnectBackoffSchedule: [60.0]
            )
            try await conn.connect()
            let _ = try await conn.subscribe(
                paneID: p0ID,
                hydrate: true,
                initialViewport: (columns: 100, rows: 30),
                onOutput: { _ in }
            )

            var resized = false
            for _ in 0 ..< 80 {
                if let d = try? windowDims(w0ID), d.width == 100, d.height == 30 {
                    resized = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(resized, "round \(round): w0 did not resize to 100x30")
            XCTAssertEqual(try windowSizeValue(w0ID), "manual", "round \(round): tmux sets window-size to manual on resize-window")

            // Unrelated normal client attaching and getting SIGKILLed must NOT trigger restore.
            let otherClient = try startNormalClient(cols: 150, rows: 40)
            try? await Task.sleep(for: .milliseconds(250))
            await stopNormalClient(otherClient.proc, pipe: otherClient.pipe)
            try? await Task.sleep(for: .milliseconds(300))
            let dimsAfterOther = try windowDims(w0ID)
            XCTAssertEqual(dimsAfterOther.width, 100, "round \(round): unrelated client detach must not restore w0")

            // SIGKILL control client directly without graceful disconnect().
            let ccPIDs = try controlClientPIDs()
            XCTAssertFalse(ccPIDs.isEmpty, "round \(round): expected active control client")
            try killAllControlClients()

            var restored = false
            for _ in 0 ..< 80 {
                if (try? windowSizeValue(w0ID)) == "", (try? windowDims(w0ID).width) == 200 {
                    restored = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            let hooksAfter = try userHooks()
            XCTAssertTrue(restored, "round \(round): w0 should restore after SIGKILL (got size=\(String(describing: try? windowSizeValue(w0ID))), dims=\(String(describing: try? windowDims(w0ID))))")
            XCTAssertTrue(hooksAfter.contains("user-keep"), "round \(round): user client-detached[0] hook must remain, got: \(hooksAfter)")
            XCTAssertFalse(hooksAfter.contains("nx_prior_window_size"), "round \(round): Nekox detach hook should clean itself up, got: \(hooksAfter)")

            await conn.disconnect()
        }

        // After round 2, user resizing their terminal to 220x60 must resize w0 to 220.
        try mainClient.pipe.fileHandleForWriting.write(contentsOf: Data("220 60\n".utf8))
        var followedUserResize = false
        for _ in 0 ..< 60 {
            if (try? windowDims(w0ID).width) == 220 {
                followedUserResize = true
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(followedUserResize, "w0 must follow user resize to 220 after two SIGKILL rounds (got \(String(describing: try? windowDims(w0ID))))")

        // User originally had `window-size largest` on w1, resized via setWindowSize (non-subscribe path).
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-window-option", "-t", w1ID, "window-size", "largest"])
        let connLargest = TmuxCCConnection(
            host: host,
            session: "r15b",
            controlDir: tempDir.path,
            resizeThrottleMs: 0,
            reconnectBackoffSchedule: [60.0]
        )
        try await connLargest.connect()
        let _ = try await connLargest.subscribe(paneID: p1ID, hydrate: false, onOutput: { _ in })
        await connLargest.setWindowSize(windowID: w1ID, columns: 110, rows: 32)

        var w1Resized = false
        for _ in 0 ..< 80 {
            if let d = try? windowDims(w1ID), d.width == 110, d.height == 32, (try? windowSizeValue(w1ID)) == "manual" {
                w1Resized = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(w1Resized, "w1 did not resize to 110x32 via setWindowSize")

        try killAllControlClients()
        var w1Restored = false
        for _ in 0 ..< 80 {
            if (try? windowSizeValue(w1ID)) == "largest" {
                w1Restored = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(w1Restored, "w1 must restore prior window-size 'largest' after SIGKILL (got \(String(describing: try? windowSizeValue(w1ID))))")
        let w1Marker = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", w1ID, "#{@nx_prior_window_size}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(w1Marker, "", "@nx_prior_window_size marker should be cleared after hook restore")
        await connLargest.disconnect()
        await stopNormalClient(mainClient.proc, pipe: mainClient.pipe)
    }

    // R15b Req 1, 3, 5, 6: overlapping connections share original prior option, closed window does not block restore, and unsupported hooks avoid manual sizing.
    func testControlModeDetachHookMultiConnectionClosedWindowAndUnsupportedFallback() async throws {
        guard let tmuxPath = Self.findTmuxBinary() else {
            throw XCTSkip("tmux not installed")
        }
        let (wrapperPath, tempDir) = try makeIsolatedTmuxWrapper(tmuxPath: tmuxPath)
        let host = HostConfig(id: "local", label: "cc-r15b2", local: true, tmuxBin: wrapperPath)

        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-session", "-d", "-s", "r15b2", "-n", "w0", "-x", "200", "-y", "50", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-d", "-t", "r15b2", "-n", "w1", "/bin/cat"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["new-window", "-d", "-t", "r15b2", "-n", "w2", "/bin/cat"])

        let w0ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2:w0", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p0ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2:w0", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let w1ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2:w1", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p1ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2:w1", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let w2ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2:w2", "#{window_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let p2ID = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2:w2", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        func windowSizeValue(_ windowID: String) throws -> String {
            try runTmux(
                wrapperPath: wrapperPath,
                args: ["show-window-options", "-v", "-t", windowID, "window-size"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func windowWidth(_ windowID: String) throws -> Int {
            let out = try runTmux(
                wrapperPath: wrapperPath,
                args: ["display-message", "-p", "-t", windowID, "#{window_width}"]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            return Int(out) ?? -1
        }

        func controlClientPIDs() throws -> [pid_t] {
            let out = try runTmux(wrapperPath: wrapperPath, args: ["list-clients", "-F", "#{client_pid} #{client_control_mode}"])
            return out.split(whereSeparator: \.isNewline).compactMap { line in
                let parts = line.split(separator: " ")
                guard parts.count == 2, parts[1] == "1", let pid = Int32(parts[0]) else { return nil }
                return pid
            }
        }

        // 1. Two overlapping connections on w0 (originally `largest`) must use distinct hooks and both remember `largest`.
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-window-option", "-t", w0ID, "window-size", "largest"])

        let connA = TmuxCCConnection(host: host, session: "r15b2", controlDir: tempDir.path, resizeThrottleMs: 0, reconnectBackoffSchedule: [60.0])
        try await connA.connect()
        let pidsAfterA = Set(try controlClientPIDs())
        let _ = try await connA.subscribe(paneID: p0ID, hydrate: false, onOutput: { _ in })
        await connA.setWindowSize(windowID: w0ID, columns: 100, rows: 30)
        for _ in 0 ..< 80 {
            if (try? windowWidth(w0ID)) == 100, (try? windowSizeValue(w0ID)) == "manual" { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(try windowWidth(w0ID), 100)
        XCTAssertEqual(try windowSizeValue(w0ID), "manual")

        let connB = TmuxCCConnection(host: host, session: "r15b2", controlDir: tempDir.path, resizeThrottleMs: 0, reconnectBackoffSchedule: [60.0])
        try await connB.connect()
        let pidsAfterB = Set(try controlClientPIDs())
        let pidB = try XCTUnwrap(pidsAfterB.subtracting(pidsAfterA).first)
        let pidA = try XCTUnwrap(pidsAfterA.first)

        let idxA = await connA.testDetachHookIndex()
        let idxB = await connB.testDetachHookIndex()
        XCTAssertNotNil(idxA)
        XCTAssertNotNil(idxB)
        XCTAssertNotEqual(idxA, idxB, "overlapping connections must allocate distinct client-detached hook indices")

        let _ = try await connB.subscribe(paneID: p0ID, hydrate: false, onOutput: { _ in })
        await connB.setWindowSize(windowID: w0ID, columns: 110, rows: 32)
        for _ in 0 ..< 80 {
            if (try? windowWidth(w0ID)) == 110 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(try windowWidth(w0ID), 110)

        let hooksBoth = try runTmux(wrapperPath: wrapperPath, args: ["show-hooks", "-t", "r15b2"])
        XCTAssertTrue(hooksBoth.contains("client-detached[\(idxA!)]"))
        XCTAssertTrue(hooksBoth.contains("client-detached[\(idxB!)]"))

        // SIGKILL A first, then SIGKILL B -> B's hook must restore `largest` (not `manual`)!
        kill(pidA, SIGKILL)
        try? await Task.sleep(for: .milliseconds(300))
        kill(pidB, SIGKILL)
        var w0Restored = false
        for _ in 0 ..< 80 {
            if (try? windowSizeValue(w0ID)) == "largest" {
                w0Restored = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(w0Restored, "second connection must restore original 'largest' rather than first connection's 'manual', got: \(String(describing: try? windowSizeValue(w0ID)))")
        let hooksAfterBoth = try runTmux(wrapperPath: wrapperPath, args: ["show-hooks", "-t", "r15b2"])
        XCTAssertFalse(hooksAfterBoth.contains("client-detached[\(idxA!)]"))
        XCTAssertFalse(hooksAfterBoth.contains("client-detached[\(idxB!)]"))
        let w0Marker = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", w0ID, "#{@nx_prior_window_size}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(w0Marker, "")
        await connA.disconnect()
        await connB.disconnect()

        // 2. Closed window before detach hook fires must NOT prevent restoring remaining windows or cleaning up the hook.
        let connClosed = TmuxCCConnection(host: host, session: "r15b2", controlDir: tempDir.path, resizeThrottleMs: 0, reconnectBackoffSchedule: [60.0])
        try await connClosed.connect()
        let _ = try await connClosed.subscribe(paneID: p1ID, hydrate: false, onOutput: { _ in })
        let _ = try await connClosed.subscribe(paneID: p2ID, hydrate: false, onOutput: { _ in })
        await connClosed.setWindowSize(windowID: w1ID, columns: 105, rows: 30)
        await connClosed.setWindowSize(windowID: w2ID, columns: 106, rows: 30)
        for _ in 0 ..< 80 {
            if (try? windowWidth(w1ID)) == 105, (try? windowWidth(w2ID)) == 106 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(try windowSizeValue(w1ID), "manual")
        XCTAssertEqual(try windowSizeValue(w2ID), "manual")
        let closedIdxRaw = await connClosed.testDetachHookIndex()
        let closedIdx = try XCTUnwrap(closedIdxRaw)

        // Kill w1 AND immediately SIGKILL control client so hook fires while w1 may still be referenced.
        let closedPIDs = try controlClientPIDs()
        _ = try runTmux(wrapperPath: wrapperPath, args: ["kill-window", "-t", w1ID])
        for pid in closedPIDs where pid > 1 {
            kill(pid, SIGKILL)
        }
        var w2Restored = false
        for _ in 0 ..< 80 {
            if (try? windowSizeValue(w2ID)) == "" {
                w2Restored = true
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(w2Restored, "w2 must restore even after w1 was closed before detach hook fired")
        let hooksAfterClosed = try runTmux(wrapperPath: wrapperPath, args: ["show-hooks", "-t", "r15b2"])
        XCTAssertFalse(hooksAfterClosed.contains("client-detached[\(closedIdx)]"), "hook must self-clean even when a window disappeared")
        await connClosed.disconnect()

        // Also directly test buildDetachHookCommand when a nonexistent window precedes a live window.
        let sid = try runTmux(wrapperPath: wrapperPath, args: ["display-message", "-p", "-t", "r15b2", "#{session_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try runTmux(wrapperPath: wrapperPath, args: ["resize-window", "-t", w2ID, "-x", "101", "-y", "31"])
        XCTAssertEqual(try windowSizeValue(w2ID), "manual")
        let directHook = TmuxCCConnection.buildDetachHookCommand(
            sessionID: sid,
            clientName: "direct-test-client",
            hookIndex: 99_123,
            managedWindows: [w1ID: "", w2ID: ""]
        )
        // Execute the exact inner restore command chain directly through tmux (mirroring hook firing with dead w1ID).
        let restoreChain = [
            TmuxCCConnection.buildRestoreWindowCommands(windowID: w1ID, priorOption: ""),
            TmuxCCConnection.buildRestoreWindowCommands(windowID: w2ID, priorOption: ""),
        ].joined(separator: " ; ")
        XCTAssertTrue(directHook.contains("-q -u -t \(w1ID) window-size"))
        _ = try runTmux(wrapperPath: wrapperPath, args: ["run-shell", "true"])
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: wrapperPath)
        proc.arguments = ["if-shell", "-F", "1", restoreChain]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        proc.environment = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(try windowSizeValue(w2ID), "", "dead window before live window in restore chain must not abort restoring w2")

        // 3. Unsupported hook fallback: do NOT send resize-window or leave window-size = manual.
        _ = try runTmux(wrapperPath: wrapperPath, args: ["resize-window", "-t", w2ID, "-x", "200", "-y", "50"])
        _ = try runTmux(wrapperPath: wrapperPath, args: ["set-window-option", "-u", "-t", w2ID, "window-size"])
        let connFallback = TmuxCCConnection(host: host, session: "r15b2", controlDir: tempDir.path, resizeThrottleMs: 0, reconnectBackoffSchedule: [60.0])
        await connFallback.testSetForceHookUnsupported(true)
        try await connFallback.connect()
        let supported = await connFallback.testWindowSizeHookSupported()
        XCTAssertFalse(supported)
        let _ = try await connFallback.subscribe(
            paneID: p2ID,
            hydrate: true,
            initialViewport: (columns: 90, rows: 25),
            onOutput: { _ in }
        )
        await connFallback.setWindowSize(windowID: w2ID, columns: 90, rows: 25)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(try windowSizeValue(w2ID), "", "unsupported hook fallback must not set window-size to manual")
        XCTAssertNotEqual(try windowWidth(w2ID), 90, "unsupported hook fallback must not resize window")
        await connFallback.disconnect()
    }
}
