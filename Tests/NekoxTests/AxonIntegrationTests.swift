import Foundation
import GhosttyTerminal
@testable import Nekox
import XCTest

final class AxonIntegrationTests: XCTestCase {
    func testSplitTreeUsesKindDiscriminatorAndClampsRatio() throws {
        let json = """
        {
          "root": {
            "kind": "split",
            "axis": "horizontal",
            "ratio": 0.99,
            "first": { "kind": "leaf", "paneId": "p-1" },
            "second": { "kind": "leaf", "paneId": "p-2" }
          },
          "focusedPaneId": "p-2"
        }
        """
        let decoded = try JSONDecoder().decode(AxonSplitTree.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.focusedPaneId, "p-2")
        XCTAssertEqual(decoded.paneIDs, ["p-1", "p-2"])

        let local = decoded.toSplitTree()
        XCTAssertEqual(local.focusedPaneID, "p-2")
        if case let .split(axis, ratio, first, second) = local.root {
            XCTAssertEqual(axis, .horizontal)
            XCTAssertEqual(ratio, 0.85, accuracy: 0.0001)
            XCTAssertEqual(first, .leaf("p-1"))
            XCTAssertEqual(second, .leaf("p-2"))
        } else {
            XCTFail("expected split node")
        }

        // Re-encode must keep `"kind"`, never `"type"`
        let reencoded = try JSONEncoder().encode(decoded)
        let text = String(decoding: reencoded, as: UTF8.self)
        XCTAssertTrue(text.contains("\"kind\":\"split\""))
        XCTAssertTrue(text.contains("\"kind\":\"leaf\""))
        XCTAssertFalse(text.contains("\"type\""))
    }

    func testStrictWriteRequestWireEncoding() throws {
        let interruptEsc = String(decoding: try JSONEncoder().encode(AxonInterruptRequest(kind: .esc)), as: UTF8.self)
        XCTAssertEqual(interruptEsc, "{\"kind\":\"esc\"}")

        let interruptCtrlC = String(decoding: try JSONEncoder().encode(AxonInterruptRequest(kind: .ctrlC)), as: UTF8.self)
        XCTAssertEqual(interruptCtrlC, "{\"kind\":\"ctrl_c\"}")

        let killReq = String(decoding: try JSONEncoder().encode(AxonKillPaneRequest(killTree: true)), as: UTF8.self)
        XCTAssertEqual(killReq, "{\"killTree\":true}")

        let createSession = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(AxonCreateSessionRequest(name: "dev"))
        ) as? [String: Any]
        XCTAssertEqual(Set(createSession.map { Array($0.keys) } ?? []), ["name"])
    }

    func testTermFrameRoundTripAndValidation() throws {
        let snapshotBytes = Data("\u{1B}[?2026h\u{1B}[2Jhello\u{1B}[?2026l".utf8)
        let frames: [AxonTermFrame] = [
            AxonTermFrame(streamID: 1, payload: .subscribe(AxonSubscribePayload(paneKey: "node:p-1", cols: 80, rows: 24, isOwner: true))),
            AxonTermFrame(streamID: 2, payload: .unsubscribe),
            AxonTermFrame(streamID: 3, payload: .pause),
            AxonTermFrame(streamID: 4, payload: .resume),
            AxonTermFrame(streamID: 5, payload: .resize(cols: 120, rows: 40)),
            AxonTermFrame(streamID: 6, payload: .input(Data([0x1B]))), // standalone Esc preserved
            AxonTermFrame(
                flags: AxonTermFrame.flagSyncFrame | AxonTermFrame.flagCursorVisible,
                streamID: 7,
                payload: .hydrateSnapshot(cursorX: 5, cursorY: 0, cols: 80, rows: 24, rawBytes: snapshotBytes)
            ),
            AxonTermFrame(streamID: 8, payload: .output(Data("\u{1B}_Ga=T,f=100;AAAA\u{1B}\\".utf8))),
            AxonTermFrame(streamID: 9, payload: .streamState(AxonStreamState(state: .connected, paneKey: "node:p-1", instanceId: "i-1", leaseGranted: true, leaseGen: 3))),
            AxonTermFrame(streamID: 10, payload: .error(AxonStreamError(code: "lease_required", message: "lease lost"))),
            AxonTermFrame(streamID: 11, payload: .confirmedInput(number: 258, Data("hi".utf8))),
            AxonTermFrame(streamID: 12, payload: .inputWritten(258)),
        ]

        for frame in frames {
            let encoded = try frame.encode()
            XCTAssertEqual(encoded[0], 1)
            let decoded = try AxonTermFrame.decode(encoded)
            XCTAssertEqual(decoded, frame)
        }

        // Validation guards
        XCTAssertThrowsError(try AxonTermFrame(streamID: 0, payload: .pause).encode())
        XCTAssertThrowsError(try AxonTermFrame(flags: AxonTermFrame.flagAltScreen, streamID: 1, payload: .output(Data("x".utf8))).encode())
        XCTAssertThrowsError(try AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: 1,
            payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: Data("no-dec-2026".utf8))
        ).encode())
        XCTAssertThrowsError(try AxonTermFrame(
            flags: 0,
            streamID: 1,
            payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: snapshotBytes)
        ).encode())
        XCTAssertThrowsError(try AxonTermFrame.decodeHeader(Data([1, 0x03, 0, 0])))
    }

    func testLeaseStateMachineInvariants() {
        var lease = AxonLeaseStateMachine()
        XCTAssertFalse(lease.canSendInteractive)

        lease.beginSubscription(streamID: 1)
        XCTAssertFalse(lease.canSendInteractive)

        // Connected without leaseGranted must not allow writes
        lease.apply(state: AxonStreamState(state: .connected, leaseGranted: false, leaseGen: 0), streamID: 1)
        XCTAssertFalse(lease.canSendInteractive)

        // Stale streamID must be ignored
        lease.apply(state: AxonStreamState(state: .connected, leaseGranted: true, leaseGen: 2), streamID: 99)
        XCTAssertFalse(lease.canSendInteractive)

        // Matching streamID with grant enables interactive writes
        lease.apply(state: AxonStreamState(state: .connected, leaseGranted: true, leaseGen: 2), streamID: 1)
        XCTAssertTrue(lease.canSendInteractive)

        // Pause immediately revokes write permission
        lease.markPaused()
        XCTAssertFalse(lease.canSendInteractive)

        // Resume keeps permission revoked until server sends a fresh grant
        lease.markResumed()
        XCTAssertFalse(lease.canSendInteractive)

        lease.apply(state: AxonStreamState(state: .connected, leaseGranted: true, leaseGen: 3), streamID: 1)
        XCTAssertTrue(lease.canSendInteractive)

        // lease_required error immediately revokes
        lease.applyError(AxonStreamError(code: "lease_required", message: "revoked"), streamID: 1)
        XCTAssertFalse(lease.canSendInteractive)
    }

    func testTopologyProjectorPreservesOfflineAndIncompleteHosts() throws {
        var projector = AxonTopologyProjector()
        let hostA = AxonHostSummary(id: "alpha", label: "Alpha", os: "macos", online: true, snapshotComplete: true)
        let hostB = AxonHostSummary(id: "beta", label: "Beta", os: "linux", online: true, snapshotComplete: false)
        let paneA = AxonPaneSummary(
            key: "alpha:p-1",
            backend: .native,
            paneId: "p-1",
            session: "work",
            windowId: "w-1",
            provider: .claude,
            state: .done,
            unreadDone: true,
            doneRev: 2,
            readThrough: 1,
            displayName: "lead"
        )
        let paneB = AxonPaneSummary(
            key: "beta:p-9",
            backend: .native,
            paneId: "p-9",
            session: "ops",
            windowId: "w-9",
            provider: .codex,
            state: .running
        )
        projector.replace(with: AxonTopologyResponse(
            latestSeq: 5,
            cursors: ["alpha": AxonCursorEntry(logEpoch: 1, seq: 5)],
            hosts: [hostA, hostB],
            sessions: [AxonSessionSummary(hostId: "alpha", sessionId: "s-1", name: "work", windowCount: 1)],
            windows: [AxonWindowSummary(
                hostId: "alpha",
                sessionId: "s-1",
                windowId: "w-1",
                windowIndex: 0,
                windowName: "lead",
                splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
                activePaneId: "p-1"
            )],
            panes: [paneA, paneB]
        ))

        let initialSnaps = projector.makeSnapshots()
        XCTAssertEqual(initialSnaps.count, 2)
        XCTAssertTrue(initialSnaps[0].online)
        // Incomplete snapshot MUST project as offline so tabs are preserved.
        XCTAssertFalse(initialSnaps[1].online)

        // Trying to remove paneB while hostB is incomplete must be ignored.
        let removeDeltaPayload = Data("{\"upsertedPanes\":[],\"removedPaneKeys\":[\"beta:p-9\"],\"reason\":\"test\"}".utf8)
        projector.apply(AxonEventEnvelope(seq: 6, ts: "2026-12-22T00:00:00Z", type: "topology.delta", payload: AxonJSONValue(rawData: removeDeltaPayload)))
        XCTAssertNotNil(projector.panesByKey["beta:p-9"])

        // Marking alpha:p-1 read flips unreadDone and transitions done -> idle
        let readPayload = Data("{\"paneKey\":\"alpha:p-1\",\"unreadDone\":false,\"readAt\":\"2026-12-22T00:00:01Z\"}".utf8)
        projector.apply(AxonEventEnvelope(seq: 7, ts: "2026-12-22T00:00:01Z", type: "pane.read", payload: AxonJSONValue(rawData: readPayload)))
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.unreadDone, false)
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.state, .idle)

        // Meta update applies displayName and pinned
        let metaPayload = Data("{\"paneKey\":\"alpha:p-1\",\"displayName\":\"renamed\",\"pinned\":true,\"windowName\":\"lead2\",\"session\":\"work\"}".utf8)
        projector.apply(AxonEventEnvelope(seq: 8, ts: "2026-12-22T00:00:02Z", type: "pane.meta", payload: AxonJSONValue(rawData: metaPayload)))
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.displayName, "renamed")
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.pinned, true)
        XCTAssertEqual(projector.latestSeq, 8)
    }

    func testConfigStoreAxonFieldsRoundTripAndStayOptional() throws {
        var base = NekoxConfig.defaults(hostname: "mac")
        let baseTOML = ConfigStore.serialize(base, hostname: "mac")
        XCTAssertTrue(baseTOML.contains("axon_socket_path = \"\""), "without the line Axon would be on again")
        XCTAssertFalse(baseTOML.contains("axon_url"))
        let parsedBase = try ConfigStore.parse(tomlString: baseTOML, hostname: "mac")
        XCTAssertFalse(parsedBase.isAxonConfigured)

        base.axonSocketPath = "~/.local/state/axon/axon.sock"
        base.axonURL = "https://example.test:7420"
        base.axonToken = "tok-test"
        base.axonDeviceID = "mac-1"
        base.axonQuicAddr = "100.64.0.10:7421"
        base.axonPreferQuic = false
        let axonTOML = ConfigStore.serialize(base, hostname: "mac")
        let parsedAxon = try ConfigStore.parse(tomlString: axonTOML, hostname: "mac")
        XCTAssertTrue(parsedAxon.isAxonConfigured)
        XCTAssertEqual(parsedAxon.axonSocketPath, "~/.local/state/axon/axon.sock")
        XCTAssertEqual(parsedAxon.axonURL, "https://example.test:7420")
        XCTAssertEqual(parsedAxon.axonToken, "tok-test")
        XCTAssertEqual(parsedAxon.axonDeviceID, "mac-1")
        XCTAssertEqual(parsedAxon.axonQuicAddr, "100.64.0.10:7421")
        XCTAssertFalse(parsedAxon.axonPreferQuic)
    }

    func testQuicControlFramingAndHeaderValidation() throws {
        let encoded = try AxonQuicControlFraming.encode(AxonQuicAuthRequest(token: "secret-tok", zstd: false))
        let len = try AxonQuicControlFraming.decodeLengthPrefix(Data(encoded.prefix(4)))
        XCTAssertEqual(len, encoded.count - 4)
        let bodyText = String(decoding: encoded.dropFirst(4), as: UTF8.self)
        XCTAssertTrue(bodyText.contains("\"mode\":\"client\""))
        XCTAssertTrue(bodyText.contains("\"zstd\":false"))

        // Length prefix bounds
        XCTAssertThrowsError(try AxonQuicControlFraming.decodeLengthPrefix(Data([0, 0, 0, 0])))
        XCTAssertThrowsError(try AxonQuicControlFraming.decodeLengthPrefix(Data([0, 0, 0x20, 0x01]))) // 8193

        // Auth reply validation
        let okReply = try AxonQuicControlFraming.parseAuthReply(Data("{\"ok\":true,\"zstd\":false}".utf8))
        XCTAssertTrue(okReply.ok)
        XCTAssertThrowsError(try AxonQuicControlFraming.parseAuthReply(Data("{\"ok\":false}".utf8)))

        // Unnegotiated ZSTD flag (0x08) must be rejected
        let zstdHeader = Data([1, AxonTermFrame.typeOutput, 0x00, 0x08, 0, 0, 0, 1, 0, 0, 0, 4])
        XCTAssertThrowsError(try AxonQuicControlFraming.validateFrameHeader(zstdHeader, negotiatedZstd: false)) { err in
            XCTAssertEqual(err as? AxonQuicError, .unnegotiatedCompression)
        }

        // Host:port parsing including IPv6
        let v4 = try AxonQuicControlFraming.parseHostPort("100.64.0.10:7421")
        XCTAssertEqual(v4.host, "100.64.0.10")
        XCTAssertEqual(v4.port, 7421)
        let v6 = try AxonQuicControlFraming.parseHostPort("[::1]:7421")
        XCTAssertEqual(v6.host, "::1")
        XCTAssertEqual(v6.port, 7421)
        XCTAssertThrowsError(try AxonQuicControlFraming.parseHostPort("missing-port"))
    }

    func testMakeAxonTermTransportSelectsQuicFallbackAndFallsBackOnTimeout() async throws {
        let remoteURL = try XCTUnwrap(URL(string: "https://example.test:7420"))

        let uds = makeAxonTermTransport(for: .unixSocket(path: "/tmp/test.sock"))
        XCTAssertTrue(uds is AxonUnixTermTransport)

        let wsOnly = makeAxonTermTransport(for: .remote(baseURL: remoteURL, token: "t", deviceID: "d"))
        XCTAssertTrue(wsOnly is AxonWebSocketTermTransport)

        let quicDisabled = makeAxonTermTransport(
            for: .remote(baseURL: remoteURL, token: "t", deviceID: "d", quicAddr: "100.64.0.10:7421", preferQuic: false)
        )
        XCTAssertTrue(quicDisabled is AxonWebSocketTermTransport)

        let preferQuic = makeAxonTermTransport(
            for: .remote(baseURL: remoteURL, token: "t", deviceID: "d", quicAddr: "100.64.0.10:7421", preferQuic: true)
        )
        XCTAssertTrue(preferQuic is AxonPreferQuicTermTransport)

        // Verify timeout falls back cleanly to WSS transport
        final class StubTransport: AxonTermTransport, @unchecked Sendable {
            let sleepMs: UInt64
            let shouldFail: Bool
            var connected = false
            var closed = false
            init(sleepMs: UInt64 = 0, shouldFail: Bool = false) {
                self.sleepMs = sleepMs
                self.shouldFail = shouldFail
            }
            func connect() async throws {
                if sleepMs > 0 { try await Task.sleep(for: .milliseconds(sleepMs)) }
                if shouldFail { throw AxonQuicError.connectTimeout }
                connected = true
            }
            func send(_: AxonTermFrame) async throws {}
            func receive() async throws -> AxonTermFrame { throw AxonQuicError.streamClosed }
            func close() { closed = true }
        }

        let slowQuic = StubTransport(sleepMs: 500)
        let fastWS = StubTransport()
        let racing = AxonPreferQuicTermTransport(
            dialTimeoutMs: 60,
            quicFactory: { slowQuic },
            fallbackFactory: { fastWS }
        )
        try await racing.connect()
        XCTAssertFalse(racing.isUsingQuic)
        XCTAssertTrue(slowQuic.closed)
        XCTAssertTrue(fastWS.connected)
        racing.close()
    }

    @MainActor
    func testLiveFactoryRoutesNativeToAxonAndTmuxToControlMode() {
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let ccManager = TmuxCCSessionManager()
        let endpoint = AxonEndpoint.unixSocket(path: "/tmp/nonexistent-axon.sock")
        let factory = LiveTabSurfaceSlotFactory(
            controller: controller,
            ccSessionManager: ccManager,
            axonEndpointProvider: { endpoint }
        )

        let axonItem = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "work", backendKind: .native),
            provider: .claude,
            state: .running,
            displayName: "axon-pane"
        )
        let tmuxItem = AgentItem(
            key: "alpha:%1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%1", session: "work", backendKind: .tmux),
            provider: .claude,
            state: .running,
            displayName: "tmux-pane"
        )

        let axonSlot = factory.makeTmuxSlot(item: axonItem, deckID: "d1")
        XCTAssertTrue(axonSlot is AxonTerminalSlot)
        XCTAssertEqual(axonSlot.kind, .axonNative)
        axonSlot.terminate()

        let tmuxSlot = factory.makeTmuxSlot(item: tmuxItem, deckID: "d2")
        XCTAssertTrue(tmuxSlot is TmuxCCSlot)
        XCTAssertEqual(tmuxSlot.kind, .remoteTmux)
        tmuxSlot.terminate()
    }

    @MainActor
    func testAppStateMergesSameHostTmuxAndAxonPanes() {
        let host = HostConfig(id: "alpha", label: "alpha", ssh: "alpha")
        let state = AppState(config: NekoxConfig(hosts: [host]))

        let tmuxItem = AgentItem(
            key: "alpha:%1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%1", session: "legacy", backendKind: .tmux),
            provider: .claude,
            state: .running,
            displayName: "tmux-agent"
        )
        let axonItem = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "demo", backendKind: .native),
            provider: .shell,
            state: .idle,
            displayName: "axon-shell"
        )

        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: host, online: true, items: [tmuxItem])])
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: true, items: [axonItem])], windows: [:])

        XCTAssertEqual(state.snapshots.count, 1)
        XCTAssertTrue(state.snapshots[0].online)
        XCTAssertEqual(Set(state.snapshots[0].items.map(\.key)), ["alpha:p-1", "alpha:%1"])
    }

    @MainActor
    func testAxonSlotSendsResizeAfterLeaseGrantAndSnapshotMismatch() async throws {
        final class RecordingTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if let w = waiter {
                        waiter = nil
                        return w
                    }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }

            func connect() async throws {}
            func send(_ frame: AxonTermFrame) async throws {
                lock.withLock { sentFrames.append(frame) }
            }
            func receive() async throws -> AxonTermFrame {
                if let next = lock.withLock({ incomingQueue.isEmpty ? nil : incomingQueue.removeFirst() }) {
                    return next
                }
                return try await withCheckedThrowingContinuation { cont in
                    lock.withLock { waiter = cont }
                }
            }
            func close() {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    let w = waiter
                    waiter = nil
                    return w
                }
                pending?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        let recording = RecordingTransport()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let item = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "demo", backendKind: .native),
            provider: .shell,
            state: .idle,
            displayName: "hello"
        )
        let slot = AxonTerminalSlot(
            target: item,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in recording }
        )
        // Simulate real stage viewport already larger than initial 80x24 snapshot.
        slot.updateViewportSizeForTesting(columns: 140, rows: 42)
        try slot.start()
        defer { slot.terminate() }

        // Wait for Subscribe frame.
        var streamID: UInt32 = 0
        for _ in 0 ..< 40 {
            if let sub = recording.sent().first(where: {
                if case .subscribe = $0.payload { return true }
                return false
            }) {
                streamID = sub.streamID
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(streamID, 0)

        // Deliver HydrateSnapshot at smaller 80x24 BEFORE lease grant, then grant lease.
        let snapData = Data("\u{1B}[?2026h\u{1B}[2J\u{1B}[?2026l".utf8)
        recording.enqueue(AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: streamID,
            payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: snapData)
        ))
        recording.enqueue(AxonTermFrame(
            streamID: streamID,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, instanceId: "i-1", leaseGranted: true, leaseGen: 1))
        ))

        try await Task.sleep(for: .milliseconds(120))
        let echoedResizes = recording.sent().filter {
            if case .resize = $0.payload { return true }
            return false
        }
        XCTAssertTrue(echoedResizes.isEmpty, "must NOT automatically echo Resize(140, 42) on HydrateSnapshot(80, 24)")
        XCTAssertEqual(slot.serverViewportSize?.columns, 80)
        XCTAssertEqual(slot.serverViewportSize?.rows, 24)

        // User interaction reclaims canvas size (140, 42).
        slot.userActs()
        slot.sendInput(Data("x".utf8))
        var gotResize = false
        for _ in 0 ..< 50 {
            if recording.sent().contains(where: {
                if case let .resize(cols, rows) = $0.payload {
                    return cols == 140 && rows == 42
                }
                return false
            }) {
                gotResize = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(gotResize, "expected Resize(140, 42) when user interacts with mismatched pane")
    }

    @MainActor
    func testTabSurfacePoolAppliesAxonSplitLayoutAndCollapsesPromotingSurvivor() async throws {
        final class AxonMockSlot: TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind
            let deckID: String
            private(set) var target: AgentItem
            private(set) var title: String
            private(set) var workingDirectory: String?
            private(set) var isRunning = false
            private(set) var isLoading = false
            let nsView: NSView? = nil

            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?

            private(set) var terminateCount = 0

            init(kind: TerminalBackendKind, target: AgentItem, deckID: String = "") {
                self.kind = kind
                self.target = target
                self.title = target.displayName
                self.workingDirectory = target.pane.cwd.isEmpty ? nil : target.pane.cwd
                self.deckID = deckID
            }

            func start() throws { isRunning = true }
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { terminateCount += 1; isRunning = false }
            func switchTarget(to item: AgentItem) async { target = item; title = item.displayName }
            func updateMetadata(from item: AgentItem) { target = item; title = item.displayName }
        }

        final class AxonMockFactory: TabSurfaceSlotFactory {
            var created: [AxonMockSlot] = []
            func makeLocalSlot(workingDirectory: String?, initialTitle: String) -> any SurfaceSlotHandle {
                let placeholder = AgentItem(key: "local:%0", pane: PaneInfo(hostID: "local", local: true, paneID: "%0"), provider: .shell, state: .idle, displayName: initialTitle)
                let slot = AxonMockSlot(kind: .localNative, target: placeholder)
                created.append(slot)
                return slot
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                let slot = AxonMockSlot(kind: item.isAxonBacked ? .axonNative : .remoteTmux, target: item, deckID: deckID)
                created.append(slot)
                return slot
            }
        }

        let factory = AxonMockFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        var focusedKeys: [String] = []
        pool.onFocusAxonPane = { focusedKeys.append($0) }

        let p1 = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "demo", windowName: "hello", backendKind: .native, windowID: "w-1"),
            provider: .shell,
            state: .idle,
            displayName: "hello"
        )
        let p2 = AgentItem(
            key: "alpha:p-2",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-2", session: "demo", windowName: "hello", backendKind: .native, windowID: "w-1"),
            provider: .shell,
            state: .idle,
            displayName: "sibling"
        )

        let tab = pool.commit(item: p1, activate: true)
        let slot1 = tab.tmuxSlot as? AxonMockSlot

        // 1 -> 2 split layout
        let splitWin = AxonWindowSummary(
            hostId: "alpha",
            sessionId: "s-1",
            windowId: "w-1",
            windowIndex: 0,
            windowName: "hello",
            splitTree: AxonSplitTree(
                root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-1"), second: .leaf(paneId: "p-2")),
                focusedPaneId: "p-1"
            ),
            activePaneId: "p-1"
        )
        pool.expectUserSplit(in: tab.id)
        let changed = pool.syncAxonWindowLayouts(["alpha:w-1": splitWin], allItemsByKey: [p1.key: p1, p2.key: p2])
        XCTAssertTrue(changed)
        XCTAssertEqual(tab.paneCount, 2)
        XCTAssertEqual(tab.tmuxPaneSlots.count, 2)
        let slot2 = tab.tmuxPaneSlots["p-2"] as? AxonMockSlot
        XCTAssertNotNil(slot2)
        // Newly split pane p-2 is auto-focused.
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p-2")

        // Focus switch invokes onFocusAxonPane
        pool.focusTmuxPane(paneID: "p-1", in: tab.id)
        for _ in 0 ..< 100 where focusedKeys.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(focusedKeys, ["alpha:p-1"])

        // 2 -> 1 collapse when original primary p-1 closes promotes surviving slot2 & terminates dead slot1
        let collapsedWin = AxonWindowSummary(
            hostId: "alpha",
            sessionId: "s-1",
            windowId: "w-1",
            windowIndex: 0,
            windowName: "hello",
            splitTree: AxonSplitTree(root: .leaf(paneId: "p-2"), focusedPaneId: "p-2"),
            activePaneId: "p-2"
        )
        let collapsed = pool.syncAxonWindowLayouts(["alpha:w-1": collapsedWin], allItemsByKey: [p2.key: p2])
        XCTAssertTrue(collapsed)
        XCTAssertEqual(tab.paneCount, 1)
        XCTAssertTrue(tab.tmuxPaneSlots.isEmpty)
        XCTAssertTrue(tab.tmuxSlot === slot2)
        XCTAssertEqual(slot1?.terminateCount, 1)
        XCTAssertEqual(slot2?.terminateCount, 0)
    }

    @MainActor
    func testHowLongAnAgentHasBeenOpen() throws {
        let json = #"{"key":"a:p-1","paneId":"p-1","session":"s","windowId":"w-1","startedAt":"2026-12-24T10:00:00Z"}"#
        let pane = try JSONDecoder().decode(AxonPaneSummary.self, from: Data(json.utf8))
        let started = try XCTUnwrap(pane.toAgentItem(hostLabel: "a").pane.startedAt)
        func after(_ minutes: Double) -> String { AgentRowView.openFor(since: started, now: started.addingTimeInterval(minutes * 60)) }
        XCTAssertEqual([-5, 0, 59.9, 60, 1439, 1440, 14500].map(after), ["1m", "1m", "59m", "1h", "23h", "1d", "10d"])
        XCTAssertEqual(try JSONDecoder().decode(AxonPaneSummary.self, from: JSONEncoder().encode(pane)), pane)
    }

    @MainActor
    func testBackendTagsDistinguishAxonAndTmux() {
        let axonItem = AgentItem(
            key: "alpha:p-238287dac5984357",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-238287dac5984357", session: "demo", backendKind: .native),
            provider: .shell,
            state: .idle,
            displayName: "hello"
        )
        let tmuxItem = AgentItem(
            key: "alpha:%42",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%42", session: "work", backendKind: .tmux),
            provider: .claude,
            state: .running,
            displayName: "lead"
        )

        XCTAssertEqual(AgentRowView.displayPaneID(for: axonItem.pane.paneID), "238287")
        XCTAssertEqual(AgentRowView.displayPaneID(for: "p-1"), "1")
        XCTAssertEqual(axonItem.fullPaneID, "alpha:p-238287dac5984357")
        XCTAssertEqual(tmuxItem.fullPaneID, "%42")
        XCTAssertEqual(AgentRowView.displayPaneID(for: tmuxItem.pane.paneID), "%42")

        let axonTab = TabBarItemModel(id: UUID(), kind: .committedTmux, title: "hello", isActive: true, backendKind: .native)
        let tmuxTab = TabBarItemModel(id: UUID(), kind: .committedTmux, title: "lead", isActive: false, backendKind: .tmux)
        XCTAssertEqual(axonTab.backendKind, .native)
        XCTAssertEqual(tmuxTab.backendKind, .tmux)
    }

    @MainActor
    func testLastKnownViewportPrefersActiveSinglePaneSlot() {
        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: ThemeRegistry().terminalTheme
        )
        let endpoint = AxonEndpoint.unixSocket(path: "/tmp/unused-axon.sock")
        final class ViewportFactory: TabSurfaceSlotFactory {
            let controller: TerminalController
            let endpoint: AxonEndpoint
            init(controller: TerminalController, endpoint: AxonEndpoint) {
                self.controller = controller
                self.endpoint = endpoint
            }
            func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
                LocalTerminalSlot(controller: controller, initialTitle: initialTitle)
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                AxonTerminalSlot(
                    deckID: deckID,
                    target: item,
                    controller: controller,
                    endpoint: endpoint,
                    initialViewport: (columns: 152, rows: 44)
                )
            }
        }
        let pool = TabSurfacePool(slotFactory: ViewportFactory(controller: controller, endpoint: endpoint))
        let localTab = pool.newLocalTab()
        defer { pool.terminateAll() }
        XCTAssertEqual(localTab.focusedLocalSlot is LocalTerminalSlot, true)
        XCTAssertNil(pool.lastKnownSinglePaneViewport)

        let axonItem = AgentItem(
            key: "alpha:p-vp2",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-vp2", session: "demo", backendKind: .native),
            provider: .agy,
            state: .idle,
            displayName: "vp"
        )
        _ = pool.commit(item: axonItem, activate: true)
        let vp = pool.lastKnownSinglePaneViewport
        XCTAssertEqual(vp?.columns, 152)
        XCTAssertEqual(vp?.rows, 44)
    }

    @MainActor
    func testAxonUnreadProjectionAndMarkReadWithZeroDoneRev() async throws {
        // Test AxonTopologyProjector optimistic markPaneRead clears unreadDone and .done -> .idle
        var projector = AxonTopologyProjector()
        let topo = AxonTopologyResponse(
            latestSeq: 1,
            hosts: [AxonHostSummary(id: "alpha", label: "alpha", online: true, snapshotComplete: true)],
            sessions: [AxonSessionSummary(hostId: "alpha", sessionId: "s-1", name: "demo")],
            windows: [
                AxonWindowSummary(
                    hostId: "alpha",
                    sessionId: "s-1",
                    windowId: "w-1",
                    windowIndex: 0,
                    windowName: "main",
                    splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
                    activePaneId: "p-1"
                ),
            ],
            panes: [
                AxonPaneSummary(
                    key: "alpha:p-1",
                    paneId: "p-1",
                    session: "demo",
                    windowId: "w-1",
                    windowName: "main",
                    provider: .agy,
                    state: .idle,
                    unreadDone: true,
                    doneRev: 0,
                    readThrough: 0
                ),
            ]
        )
        projector.replace(with: topo)
        let beforeItem = try XCTUnwrap(projector.makeSnapshots().first?.items.first)
        XCTAssertTrue(beforeItem.unreadDone)

        let state = AppState(config: NekoxConfig(hosts: [HostConfig(id: "alpha", label: "alpha", local: false, ssh: "alpha")]))
        state.applyAxonUpdate(snapshots: projector.makeSnapshots(), windows: projector.windowsByKey)

        // Even when state == .idle, unreadDone == true must hoist into UNREAD and be on the to-do list.
        XCTAssertEqual(state.projection.unreadItems.map(\.id), ["alpha:p-1"])
        state.filter = .todo
        XCTAssertEqual(state.projection.activeItems.map(\.id), ["alpha:p-1"])

        projector.markPaneRead(paneKey: "alpha:p-1")
        let afterItem = try XCTUnwrap(projector.makeSnapshots().first?.items.first)
        XCTAssertFalse(afterItem.unreadDone)
        XCTAssertEqual(afterItem.state, .idle)

        // Verify AxonReadPaneRequest encodes {} when readThrough is nil (so server uses authoritative done_rev).
        let encoded = try JSONEncoder().encode(AxonReadPaneRequest(readThrough: nil))
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "{}")
    }

    @MainActor
    func testBackendFilterAndSameNameSessionSeparation() {
        let host = HostConfig(id: "alpha", label: "alpha", local: false, ssh: "alpha")
        let state = AppState(config: NekoxConfig(hosts: [host]))

        let axonItem = AgentItem(
            key: "alpha:p-10",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-10", session: "work", backendKind: .native),
            provider: .claude,
            state: .idle,
            displayName: "axon-lead"
        )
        let tmuxItem = AgentItem(
            key: "alpha:%10",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%10", session: "work", backendKind: .tmux),
            provider: .claude,
            state: .idle,
            displayName: "tmux-lead"
        )

        state.applyTmuxSnapshotsForTesting([HostSnapshot(host: host, online: true, items: [tmuxItem])])
        state.applyAxonUpdate(snapshots: [HostSnapshot(host: host, online: true, items: [axonItem])], windows: [:])

        let allGroups = state.projection.hostGroups.first?.sessions ?? []
        XCTAssertEqual(allGroups.count, 2)
        XCTAssertTrue(allGroups[0].isAxon)
        XCTAssertFalse(allGroups[1].isAxon)
        XCTAssertNotEqual(allGroups[0].id, allGroups[1].id)
        XCTAssertEqual(allGroups[0].hostSessionKey, "alpha:work")
        XCTAssertEqual(allGroups[1].hostSessionKey, "alpha:work")

        state.backendFilter = .axon
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["alpha:p-10"])

        state.backendFilter = .tmux
        XCTAssertEqual(state.projection.filteredItems.map(\.id), ["alpha:%10"])

        state.backendFilter = .all
        XCTAssertEqual(state.projection.filteredItems.count, 2)
    }

    @MainActor
    func testTextPromptBackendPickerAndTabShortcut() {
        let host = HostConfig(id: "alpha", label: "alpha", local: false, ssh: "alpha")
        let model = TextPromptModel(kind: .newSession(
            host: host,
            availableBackends: [.axon, .tmux],
            defaultBackend: .axon
        ))
        XCTAssertEqual(model.selectedBackend, .axon)
        XCTAssertTrue(model.title.contains("Axon"))

        model.toggleBackend()
        XCTAssertEqual(model.selectedBackend, .tmux)
        XCTAssertTrue(model.title.contains("tmux"))

        model.toggleBackend()
        XCTAssertEqual(model.selectedBackend, .axon)

        let tabEvent = KeyEventSnapshot(keyCode: 48, modifierFlags: [], charactersIgnoringModifiers: "\t")
        XCTAssertEqual(FocusRouter.route(tabEvent, zone: .overlay(.newSession)), .overlayToggleSessionBackend)
    }

    @MainActor
    func testAxonSlotPreSeedsViewportAndSkipsWarmPauseResume() {
        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: ThemeRegistry().terminalTheme
        )
        let item = AgentItem(
            key: "alpha:p-vp",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-vp", session: "demo", backendKind: .native),
            provider: .agy,
            state: .idle,
            displayName: "hello"
        )
        let slot = AxonTerminalSlot(
            target: item,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            initialViewport: (columns: 144, rows: 39)
        )
        XCTAssertEqual(slot.lastViewportSize.columns, 144)
        XCTAssertEqual(slot.lastViewportSize.rows, 39)

        slot.setVisible(false)
        XCTAssertFalse(slot.leaseMachine.isPaused)
        slot.setVisible(true)
        XCTAssertFalse(slot.leaseMachine.isPaused)
        slot.terminate()
    }

    @MainActor
    func testPreviewPoolSeparatesAxonAndTmuxOnSameHost() {
        final class MockSlot: TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind
            let deckID: String
            var target: AgentItem
            var title: String
            var workingDirectory: String?
            var isLoading = false
            var isRunning = true
            var nsView: NSView?
            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?
            var terminateCount = 0

            init(kind: TerminalBackendKind, target: AgentItem, deckID: String) {
                self.kind = kind
                self.target = target
                self.deckID = deckID
                self.title = target.displayName
            }
            func start() throws {}
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { terminateCount += 1; isRunning = false }
            func switchTarget(to item: AgentItem) async { target = item }
            func updateMetadata(from item: AgentItem) { target = item }
        }

        final class MockFactory: TabSurfaceSlotFactory {
            func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
                let p = AgentItem(key: "local:%0", pane: PaneInfo(hostID: "local", local: true, paneID: "%0"), provider: .shell, state: .idle, displayName: initialTitle)
                return MockSlot(kind: .localNative, target: p, deckID: "l")
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                MockSlot(kind: item.isAxonBacked ? .axonNative : .remoteTmux, target: item, deckID: deckID)
            }
        }

        let pool = TabSurfacePool(slotFactory: MockFactory(), maxCommittedTmuxSurfaces: 12, maxPreviewSlots: 6)
        let tmuxItem = AgentItem(
            key: "alpha:%1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%1", session: "work", backendKind: .tmux),
            provider: .claude,
            state: .idle,
            displayName: "tmux-pane"
        )
        let axonItem = AgentItem(
            key: "alpha:p-1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-1", session: "demo", backendKind: .native),
            provider: .agy,
            state: .idle,
            displayName: "axon-pane"
        )

        _ = pool.preview(item: tmuxItem)
        let tmuxSlot = pool.previewSlotsByHost["alpha"] as? MockSlot
        XCTAssertNotNil(tmuxSlot)

        _ = pool.preview(item: axonItem)
        let axonSlot = pool.previewSlotsByHost["alpha:axon"] as? MockSlot
        XCTAssertNotNil(axonSlot)
        XCTAssertEqual(pool.previewSlotsByHost.count, 2)
        XCTAssertEqual(tmuxSlot?.terminateCount, 0)
        XCTAssertEqual(axonSlot?.terminateCount, 0)
    }

    func testRealAxonDaemonEndToEndOverUDS() async throws {
        guard let binPath = ProcessInfo.processInfo.environment["AXON_TEST_BIN"],
              !binPath.isEmpty,
              FileManager.default.isExecutableFile(atPath: binPath)
        else {
            throw XCTSkip("AXON_TEST_BIN not set")
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("nx-axon-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempDir) }

        let sockPath = tempDir.appendingPathComponent("axon.sock").path
        let dbPath = tempDir.appendingPathComponent("axon.db").path
        let cfgPath = tempDir.appendingPathComponent("config.toml")
        let cfg = """
        node_id = "mac-e2e"
        listen = "127.0.0.1:0"
        unix_socket = "\(sockPath)"
        db_path = "\(dbPath)"
        auth_token = ""
        cluster_secret = ""
        hook_secret = ""
        """
        try cfg.write(to: cfgPath, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cfgPath.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binPath)
        proc.arguments = ["daemon", "--config", cfgPath.path]
        proc.environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("XCTest")
        }
        let logURL = tempDir.appendingPathComponent("daemon.log")
        fm.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        proc.standardOutput = logHandle
        proc.standardError = logHandle
        try proc.run()
        defer {
            proc.stop()
            try? logHandle.close()
        }

        let endpoint = AxonEndpoint.unixSocket(path: sockPath)
        let client = AxonControlClient(endpoint: endpoint)

        // Wait for daemon socket to come up.
        var ready = false
        for _ in 0 ..< 100 {
            if fm.fileExists(atPath: sockPath), (try? await client.health().ok) == true {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let daemonLog = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        XCTAssertTrue(ready, "isolated axon daemon failed to become ready (log: \(daemonLog))")

        let created = try await client.createSession(hostID: "mac-e2e", name: "e2e", windowName: "main", command: "/bin/sh -i")
        XCTAssertTrue(created.paneKey.hasPrefix("mac-e2e:"))

        let topo = try await client.fetchTopology()
        XCTAssertTrue(topo.panes.contains(where: { $0.key == created.paneKey }))

        let procs = try await client.fetchPaneProcesses(paneKey: created.paneKey)
        XCTAssertGreaterThan(procs.panePid, 0)

        try await client.patchPane(paneKey: created.paneKey, displayName: "e2e-renamed", pinned: true)
        try await client.markPaneRead(paneKey: created.paneKey)
        try await client.interruptPane(paneKey: created.paneKey, kind: .esc)

        // Exercise split + closeSplit
        let splitPane = try await client.splitPane(paneKey: created.paneKey, axis: .horizontal, command: "/bin/sh -i")
        try await client.closeSplitPane(paneKey: splitPane.paneKey)

        // Exercise binary Data Plane over UDS Upgrade: axon-term
        let transport = AxonUnixTermTransport(socketPath: sockPath)
        try await transport.connect()
        defer { transport.close() }

        let streamID: UInt32 = 1
        try await transport.send(AxonTermFrame(
            streamID: streamID,
            payload: .subscribe(AxonSubscribePayload(paneKey: created.paneKey, cols: 80, rows: 24, isOwner: true))
        ))

        var gotLease = false
        var gotSnapshot = false
        for _ in 0 ..< 10 {
            let frame = try await transport.receive()
            switch frame.payload {
            case let .streamState(state):
                if state.state == .connected && state.leaseGranted == true && (state.leaseGen ?? 0) > 0 {
                    gotLease = true
                }
            case .hydrateSnapshot:
                gotSnapshot = true
            default:
                break
            }
            if gotLease && gotSnapshot { break }
        }
        XCTAssertTrue(gotLease, "did not receive lease grant on Subscribe")
        XCTAssertTrue(gotSnapshot, "did not receive DEC 2026 HydrateSnapshot on Subscribe")

        // Send marker command + standalone Esc byte
        let marker = "NEKOX_AXON_E2E_OK"
        try await transport.send(AxonTermFrame(streamID: streamID, payload: .input(Data("echo \(marker)\n".utf8))))
        try await transport.send(AxonTermFrame(streamID: streamID, payload: .input(Data([0x1B]))))

        var captured = Data()
        for _ in 0 ..< 25 {
            let frame = try await transport.receive()
            if case let .output(bytes) = frame.payload {
                captured.append(bytes)
                if String(decoding: captured, as: UTF8.self).contains(marker) {
                    break
                }
            }
        }
        XCTAssertTrue(String(decoding: captured, as: UTF8.self).contains(marker), "missing E2E echo marker in Output stream")

        // Verify Pause -> Resume yields a fresh HydrateSnapshot
        try await transport.send(AxonTermFrame(streamID: streamID, payload: .pause))
        try await transport.send(AxonTermFrame(streamID: streamID, payload: .resume))
        var gotResumeSnapshot = false
        for _ in 0 ..< 12 {
            let frame = try await transport.receive()
            if case .hydrateSnapshot = frame.payload {
                gotResumeSnapshot = true
                break
            }
        }
        XCTAssertTrue(gotResumeSnapshot, "did not receive fresh HydrateSnapshot after Resume")

        let peekText = try await client.peekPane(paneKey: created.paneKey, lines: 20, ansi: false)
        XCTAssertTrue(peekText.contains(marker))

        try await transport.send(AxonTermFrame(streamID: streamID, payload: .unsubscribe))
        try await client.killPane(paneKey: created.paneKey, killTree: true)
    }

    @MainActor
    func testSyncAxonWindowLayoutsAutoFocusesNewlySplitPane() {
        final class MockSlot: TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind
            let deckID: String
            var target: AgentItem
            var title: String
            var workingDirectory: String?
            var isLoading = false
            var isRunning = true
            var nsView: NSView?
            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?

            init(kind: TerminalBackendKind, target: AgentItem, deckID: String) {
                self.kind = kind
                self.target = target
                self.deckID = deckID
                self.title = target.displayName
            }
            func start() throws {}
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { isRunning = false }
            func switchTarget(to item: AgentItem) async { target = item }
            func updateMetadata(from item: AgentItem) { target = item }
        }

        final class MockFactory: TabSurfaceSlotFactory {
            func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
                let p = AgentItem(key: "local:%0", pane: PaneInfo(hostID: "local", local: true, paneID: "%0"), provider: .shell, state: .idle, displayName: initialTitle)
                return MockSlot(kind: .localNative, target: p, deckID: "l")
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                MockSlot(kind: item.isAxonBacked ? .axonNative : .remoteTmux, target: item, deckID: deckID)
            }
        }

        let pool = TabSurfacePool(slotFactory: MockFactory())
        let p1Item = makeTestAxonItem(hostID: "h1", paneID: "p1", windowID: "w1")
        let p2Item = makeTestAxonItem(hostID: "h1", paneID: "p2", windowID: "w1")
        let p3Item = makeTestAxonItem(hostID: "h1", paneID: "p3", windowID: "w1")

        let p4Item = makeTestAxonItem(hostID: "h1", paneID: "p4", windowID: "w1")
        let tab = pool.commit(item: p1Item, activate: true)
        let allItems: [String: AgentItem] = [
            p1Item.key: p1Item,
            p2Item.key: p2Item,
            p3Item.key: p3Item,
            p4Item.key: p4Item,
        ]

        // Initial 2-pane open with p1 selected must keep focus on p1 (not jump to p2).
        let twoPaneTree = AxonSplitTree(
            root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p1"), second: .leaf(paneId: "p2")),
            focusedPaneId: "p2"
        )
        let w2 = AxonWindowSummary(
            hostId: "h1",
            sessionId: "s1",
            windowId: "w1",
            windowIndex: 0,
            windowName: "win",
            splitTree: twoPaneTree,
            activePaneId: "p2"
        )
        XCTAssertTrue(pool.syncAxonWindowLayouts(["h1:w1": w2], allItemsByKey: allItems))
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p1")

        // Background/external split adding p3 must NOT steal focus from p1.
        let threePaneTree = AxonSplitTree(
            root: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .leaf(paneId: "p1"),
                second: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneId: "p2"), second: .leaf(paneId: "p3"))
            ),
            focusedPaneId: "p3"
        )
        let w3 = AxonWindowSummary(
            hostId: "h1",
            sessionId: "s1",
            windowId: "w1",
            windowIndex: 0,
            windowName: "win",
            splitTree: threePaneTree,
            activePaneId: "p3"
        )
        XCTAssertTrue(pool.syncAxonWindowLayouts(["h1:w1": w3], allItemsByKey: allItems))
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p1")

        // User-initiated split adding p4 MUST focus new pane p4.
        pool.expectUserSplit(in: tab.id)
        let fourPaneTree = AxonSplitTree(
            root: .split(
                axis: .horizontal,
                ratio: 0.5,
                first: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneId: "p1"), second: .leaf(paneId: "p4")),
                second: .split(axis: .vertical, ratio: 0.5, first: .leaf(paneId: "p2"), second: .leaf(paneId: "p3"))
            ),
            focusedPaneId: "p1"
        )
        let w4 = AxonWindowSummary(
            hostId: "h1",
            sessionId: "s1",
            windowId: "w1",
            windowIndex: 0,
            windowName: "win",
            splitTree: fourPaneTree,
            activePaneId: "p1"
        )
        XCTAssertTrue(pool.syncAxonWindowLayouts(["h1:w1": w4], allItemsByKey: allItems))
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p4")
    }

    func testMovedPaneStaysInItsNewWindowWhileSnapshotsAreStale() throws {
        let t0 = Date(timeIntervalSince1970: 5_000)
        func window(_ id: String, _ ids: [String], index: UInt32 = 0) -> AxonWindowSummary {
            let root = ids.dropFirst().reduce(AxonSplitNode.leaf(paneId: ids[0])) {
                .split(axis: .horizontal, ratio: 0.5, first: $0, second: .leaf(paneId: $1))
            }
            return AxonWindowSummary(
                hostId: "ffl", sessionId: "s-1", windowId: id, windowIndex: index, windowName: id,
                splitTree: AxonSplitTree(root: root, focusedPaneId: ids[0]), activePaneId: ids[0]
            )
        }
        func topology(_ windows: [AxonWindowSummary]) -> AxonTopologyResponse {
            AxonTopologyResponse(
                latestSeq: 20,
                hosts: [AxonHostSummary(id: "ffl", label: "ffl", online: true, snapshotComplete: true)],
                sessions: [AxonSessionSummary(hostId: "ffl", sessionId: "s-1", name: "work", windowCount: UInt32(windows.count))],
                windows: windows,
                panes: windows.flatMap { w in
                    w.splitTree.paneIDs.enumerated().map { index, id in
                        AxonPaneSummary(key: "ffl:\(id)", paneId: id, session: "work", windowId: w.windowId, windowIndex: w.windowIndex, windowName: w.windowName, paneIndex: UInt32(index), windowPaneCount: UInt32(w.splitTree.paneIDs.count), cwd: "/tmp")
                    }
                }
            )
        }
        func check(_ p: AxonTopologyProjector, _ expected: [String: [String]], line: UInt = #line) {
            XCTAssertEqual(p.windowsByKey.mapValues(\.splitTree.paneIDs), expected, line: line)
            for (key, ids) in expected {
                for id in ids {
                    let pane = p.panesByKey["ffl:\(id)"]
                    XCTAssertEqual(pane.map { "ffl:\($0.windowId)" }, key, line: line)
                    XCTAssertEqual(pane?.windowPaneCount, UInt32(ids.count), line: line)
                }
            }
        }
        let before = topology([window("w-1", ["a", "b", "c"]), window("w-2", ["d"], index: 1)])

        // The daemon's reply, with fields the app does not know.
        let reply = """
        {"revision":2,"paneKey":"ffl:a","hostId":"ffl","sessionId":"s-1","windowId":"w-3","windowIndex":2,"windowName":"a","splitTree":{"root":{"kind":"leaf","paneId":"a"},"focusedPaneId":"a"},"paneRects":[],"activePaneId":"a","windowWidth":80,"windowHeight":24}
        """
        let created = try JSONDecoder().decode(AxonWindowSummary.self, from: Data(reply.utf8))
        var projector = AxonTopologyProjector()
        projector.replace(with: before, now: t0)
        projector.markPaneMoved(paneKey: "ffl:a", to: created, now: t0)
        let moved = ["ffl:w-1": ["b", "c"], "ffl:w-2": ["d"], "ffl:w-3": ["a"]]
        check(projector, moved)
        projector.replace(with: before, now: t0.addingTimeInterval(0.5))
        check(projector, moved)
        projector.replace(with: topology([window("w-1", ["b", "c"]), window("w-2", ["d"], index: 1), created]), now: t0.addingTimeInterval(1))
        check(projector, moved)

        // Into an existing window, then back within the retention time.
        projector.markPaneMoved(paneKey: "ffl:b", to: window("w-2", ["d", "b"], index: 1), now: t0.addingTimeInterval(2))
        check(projector, ["ffl:w-1": ["c"], "ffl:w-2": ["d", "b"], "ffl:w-3": ["a"]])
        projector.markPaneMoved(paneKey: "ffl:b", to: window("w-1", ["c", "b"]), now: t0.addingTimeInterval(3))
        check(projector, ["ffl:w-1": ["c", "b"], "ffl:w-2": ["d"], "ffl:w-3": ["a"]])

        // Closing it wins over the move.
        projector.markSplitPaneClosed(paneKey: "ffl:b", now: t0.addingTimeInterval(4))
        XCTAssertNil(projector.panesByKey["ffl:b"])
        XCTAssertEqual(projector.windowsByKey["ffl:w-1"]?.splitTree.paneIDs, ["c"])
    }

    @MainActor
    func testMovePaneModelListsWindowsOnTheSameHost() {
        func item(_ id: String, window: String, session: String = "main", host: String = "h1") -> AgentItem {
            var item = makeTestAxonItem(hostID: host, paneID: id, windowID: window)
            item.pane.session = session
            item.pane.windowName = "name-\(window)"
            return item
        }
        let source = item("p1", window: "w1")
        let tmux = AgentItem(key: "h1:%1", pane: PaneInfo(hostID: "h1", paneID: "%1", session: "main"), provider: .shell, state: .idle, displayName: "tmux")
        let items = [
            source, item("p2", window: "w1"), item("p3", window: "w2", session: "other"),
            item("p4", window: "w3"), item("p5", window: "w3"), item("p6", window: "w4", host: "h2"), tmux,
        ]
        let destinations = MovePaneDestination.list(for: source, among: items) { $0.displayName }
        XCTAssertEqual(destinations.map(\.id), ["new", "w3", "w2"])
        XCTAssertEqual(destinations[1].item?.key, "h1:p4")
        XCTAssertEqual(destinations[1].detail, "main · p4, p5")

        let model = MovePaneModel(source: source, destinations: destinations)
        XCTAssertEqual(model.selectedDestination(), .newWindow)
        model.updateQuery("other")
        XCTAssertEqual(model.results.map(\.id), ["w2"])
        model.updateQuery("新建")
        XCTAssertEqual(model.results.map(\.id), ["new"])
        model.updateQuery("")
        model.moveUp()
        XCTAssertEqual(model.selectedDestination()?.id, "w2")
        model.updateDestinations([.newWindow, destinations[2], destinations[1]])
        XCTAssertEqual(model.selectedDestination()?.id, "w2")
    }

    func testSearchResponseDecodingIncludingOmittedOptionalFields() throws {
        let json = """
        {
          "query": "中文",
          "hits": [
            {
              "kind": "screen",
              "hostId": "node-a",
              "paneKey": "node-a:p-1",
              "workspaceSession": "demo",
              "windowName": "win1",
              "displayName": "agent-one",
              "cwd": "/tmp/demo",
              "active": true,
              "lineNumber": 42,
              "snippet": "找中文",
              "matchStart": 3,
              "matchEnd": 9,
              "before": ["prev line"],
              "after": ["next line"]
            },
            {
              "kind": "timeline",
              "hostId": "node-b",
              "sessionId": "node-b:s-9",
              "workspaceSession": "chat",
              "windowName": "claude",
              "displayName": "reviewer",
              "cwd": "/tmp/chat",
              "active": false,
              "lineNumber": 0,
              "snippet": "历史中文消息",
              "matchStart": 6,
              "matchEnd": 12,
              "itemId": "item-1",
              "itemType": "message",
              "timestamp": "2026-12-23T16:50:00Z"
            },
            {
              "kind": "meta",
              "hostId": "node-a",
              "workspaceSession": "ops",
              "windowName": "logs",
              "displayName": "ops-pane",
              "cwd": "/tmp",
              "active": true,
              "lineNumber": 0,
              "snippet": "title: 中文",
              "matchStart": 7,
              "matchEnd": 13
            }
          ],
          "truncated": true,
          "hosts": [
            { "hostId": "node-a", "online": true, "truncated": true, "error": "" },
            { "hostId": "node-b", "online": false, "truncated": false, "error": "offline" }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(AxonSearchResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.query, "中文")
        XCTAssertTrue(decoded.truncated)
        XCTAssertEqual(decoded.hits.count, 3)
        XCTAssertEqual(decoded.hosts.count, 2)
        XCTAssertFalse(decoded.hosts[1].online)
        XCTAssertEqual(decoded.hosts[1].error, "offline")

        let screen = decoded.hits[0]
        XCTAssertEqual(screen.kind, .screen)
        XCTAssertEqual(screen.paneKey, "node-a:p-1")
        XCTAssertEqual(screen.sessionId, "")
        XCTAssertEqual(screen.before, ["prev line"])
        XCTAssertEqual(screen.after, ["next line"])
        XCTAssertNil(screen.timestamp)

        let timeline = decoded.hits[1]
        XCTAssertEqual(timeline.kind, .timeline)
        XCTAssertNil(timeline.paneKey)
        XCTAssertFalse(timeline.active)
        XCTAssertEqual(timeline.itemId, "item-1")
        XCTAssertEqual(timeline.itemType, "message")
        XCTAssertEqual(timeline.timestamp, "2026-12-23T16:50:00Z")
        XCTAssertEqual(timeline.before, [])
        XCTAssertEqual(timeline.after, [])

        let meta = decoded.hits[2]
        XCTAssertEqual(meta.kind, .meta)
        XCTAssertNil(meta.paneKey)
        XCTAssertEqual(meta.sessionId, "")
        XCTAssertEqual(meta.itemId, "")
        XCTAssertEqual(meta.before, [])
        XCTAssertEqual(meta.after, [])
    }

    func testSearchSnippetUTF8ByteOffsetHighlighting() {
        // ASCII
        let ascii = AxonSearchHighlighter.splitUTF8ByteRange(in: "hello world", matchStart: 6, matchEnd: 11)
        XCTAssertEqual(ascii, AxonSnippetParts(prefix: "hello ", match: "world", suffix: ""))

        // Chinese multibyte ("找" = 3 bytes, "中文" = 6 bytes)
        let zh = AxonSearchHighlighter.splitUTF8ByteRange(in: "找中文", matchStart: 3, matchEnd: 9)
        XCTAssertEqual(zh, AxonSnippetParts(prefix: "找", match: "中文", suffix: ""))

        // Emoji + Chinese ("🚀" = 4 bytes, "你好" = 6 bytes, "!" = 1 byte)
        let emoji = AxonSearchHighlighter.splitUTF8ByteRange(in: "🚀你好!", matchStart: 4, matchEnd: 10)
        XCTAssertEqual(emoji, AxonSnippetParts(prefix: "🚀", match: "你好", suffix: "!"))

        // Empty range must not highlight anything
        let empty = AxonSearchHighlighter.splitUTF8ByteRange(in: "abc", matchStart: 2, matchEnd: 2)
        XCTAssertEqual(empty, AxonSnippetParts(prefix: "abc", match: "", suffix: ""))

        // Inverted or out-of-bounds offsets must stay safe
        let inverted = AxonSearchHighlighter.splitUTF8ByteRange(in: "abc", matchStart: 3, matchEnd: 1)
        XCTAssertEqual(inverted, AxonSnippetParts(prefix: "abc", match: "", suffix: ""))
        let clamped = AxonSearchHighlighter.splitUTF8ByteRange(in: "abc", matchStart: -5, matchEnd: 99)
        XCTAssertEqual(clamped, AxonSnippetParts(prefix: "", match: "abc", suffix: ""))

        // Mid-UTF-8-codepoint offset must safely expand without crashing
        let mid = AxonSearchHighlighter.splitUTF8ByteRange(in: "🚀你好", matchStart: 2, matchEnd: 5)
        XCTAssertEqual(mid.prefix + mid.match + mid.suffix, "🚀你好")
        XCTAssertFalse(mid.match.isEmpty)
    }

    func testSearchQueryEncodingEscapesPlusAndClampsParameters() {
        let plusQuery = AxonControlClient.buildSearchPathAndQuery(
            AxonSearchQuery(q: "C++", scope: .screen, host: "node-a", regex: true, caseSensitive: true, context: 9, limit: 500, includeClosed: true)
        )
        XCTAssertTrue(plusQuery.hasPrefix("/v1/search?"))
        XCTAssertTrue(plusQuery.contains("q=C%2B%2B"))
        XCTAssertFalse(plusQuery.contains("q=C++"))
        XCTAssertTrue(plusQuery.contains("scope=screen"))
        XCTAssertTrue(plusQuery.contains("host=node-a"))
        XCTAssertTrue(plusQuery.contains("regex=true"))
        XCTAssertTrue(plusQuery.contains("caseSensitive=true"))
        XCTAssertTrue(plusQuery.contains("context=5"))
        XCTAssertTrue(plusQuery.contains("limit=200"))
        XCTAssertTrue(plusQuery.contains("includeClosed=true"))

        let regexPlus = AxonControlClient.buildSearchPathAndQuery(
            AxonSearchQuery(q: "a+b & 中文", context: -3, limit: 0)
        )
        XCTAssertTrue(regexPlus.contains("q=a%2Bb%20%26%20%E4%B8%AD%E6%96%87"))
        XCTAssertTrue(regexPlus.contains("context=0"))
        XCTAssertTrue(regexPlus.contains("limit=1"))
        XCTAssertFalse(regexPlus.contains("host="))

        let extracted = AxonControlClient.extractServerErrorMessage(
            from: AxonTransportError.httpStatus(code: 400, body: "{\"error\":\"invalid or oversized regex\"}")
        )
        XCTAssertEqual(extracted, "invalid or oversized regex")
    }

    @MainActor
    func testGlobalSearchModelDebouncesAndCancelsStaleRequests() async throws {
        let model = GlobalSearchModel(
            availableHosts: [GlobalSearchHostOption(id: "node-a", label: "node-a", online: true)],
            isAxonAvailable: true,
            debounceNanoseconds: 25_000_000
        ) { req in
            if req.q == "slow" {
                try await Task.sleep(for: .milliseconds(160))
                return AxonSearchResponse(
                    query: "slow",
                    hits: [AxonSearchHit(kind: .meta, hostId: "node-a", snippet: "stale")],
                    truncated: false,
                    hosts: [AxonSearchHostStatus(hostId: "node-a", online: true)]
                )
            }
            return AxonSearchResponse(
                query: req.q,
                hits: [AxonSearchHit(kind: .screen, hostId: "node-a", paneKey: "node-a:p-1", snippet: "fresh")],
                truncated: false,
                hosts: [AxonSearchHostStatus(hostId: "node-a", online: true)]
            )
        }

        model.updateQuery("slow")
        try await Task.sleep(for: .milliseconds(55))
        model.updateQuery("fast")
        try await Task.sleep(for: .milliseconds(260))

        XCTAssertEqual(model.hits.count, 1)
        XCTAssertEqual(model.hits[0].snippet, "fresh")
        XCTAssertFalse(model.isSearching)
        XCTAssertTrue(model.hasSearched)
    }

    func testHistorySessionsResponseDecodingIncludingOmittedOptionalFields() throws {
        let json = """
        {
          "query": "中文",
          "sessions": [
            {
              "hostId": "node-a",
              "provider": "claude",
              "nativeSessionId": "42ad9bf8-77ba-40db-9ad1-2f4e16b0bd65",
              "cwd": "/tmp/demo",
              "title": "修一下 QUIC",
              "updatedAt": "2026-12-23T20:45:00Z",
              "resumeCommand": "claude --resume 42ad9bf8-77ba-40db-9ad1-2f4e16b0bd65",
              "activePaneKey": "node-a:p-1",
              "lastMessages": [
                { "role": "user", "text": "帮我看下", "timestamp": "2026-12-23T20:44:10Z" },
                { "role": "assistant", "text": "好的" }
              ],
              "matchSnippet": "找中文问题",
              "matchStart": 3,
              "matchEnd": 9
            },
            {
              "hostId": "node-b",
              "provider": "AGY",
              "nativeSessionId": "abc-123",
              "cwd": "",
              "title": "",
              "updatedAt": "2026-12-23T18:00:00Z",
              "resumeCommand": "agy --resume abc-123",
              "lastMessages": []
            }
          ],
          "truncated": true,
          "hosts": [
            { "hostId": "node-a", "online": true, "truncated": false, "error": "" },
            { "hostId": "node-b", "online": false, "truncated": false, "error": "offline" }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(AxonHistorySessionsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.query, "中文")
        XCTAssertTrue(decoded.truncated)
        XCTAssertEqual(decoded.sessions.count, 2)

        let first = decoded.sessions[0]
        XCTAssertEqual(first.provider, .claude)
        XCTAssertEqual(first.activePaneKey, "node-a:p-1")
        XCTAssertEqual(first.lastMessages.count, 2)
        XCTAssertNil(first.lastMessages[1].timestamp)
        let parts = AxonSearchHighlighter.splitUTF8ByteRange(
            in: first.matchSnippet,
            matchStart: first.matchStart,
            matchEnd: first.matchEnd
        )
        XCTAssertEqual(parts, AxonSnippetParts(prefix: "找", match: "中文", suffix: "问题"))

        let second = decoded.sessions[1]
        XCTAssertEqual(second.provider, .agy)
        XCTAssertNil(second.activePaneKey)
        XCTAssertEqual(second.matchSnippet, "")
        XCTAssertEqual(second.matchStart, 0)
        XCTAssertEqual(second.matchEnd, 0)
        XCTAssertEqual(second.displayTitle, "abc-123")
    }

    func testHistorySessionsQueryEncodingEscapesPlusAndClampsParameters() {
        let encoded = AxonControlClient.buildHistorySessionsPathAndQuery(
            AxonHistorySessionsQuery(q: "C++ 中文", provider: .claude, host: "node-a", limit: 999, tail: 99)
        )
        XCTAssertTrue(encoded.hasPrefix("/v1/history/sessions?"))
        XCTAssertTrue(encoded.contains("q=C%2B%2B%20%E4%B8%AD%E6%96%87"))
        XCTAssertFalse(encoded.contains("C++"))
        XCTAssertTrue(encoded.contains("provider=claude"))
        XCTAssertTrue(encoded.contains("host=node-a"))
        XCTAssertTrue(encoded.contains("limit=100"))
        XCTAssertTrue(encoded.contains("tail=10"))

        let minimal = AxonControlClient.buildHistorySessionsPathAndQuery(
            AxonHistorySessionsQuery(q: "   ", provider: nil, host: "", limit: 0, tail: -2)
        )
        XCTAssertFalse(minimal.contains("q="))
        XCTAssertFalse(minimal.contains("provider="))
        XCTAssertFalse(minimal.contains("host="))
        XCTAssertTrue(minimal.contains("limit=1"))
        XCTAssertTrue(minimal.contains("tail=0"))
    }

    func testHistoryResumeCommandSecurityValidation() {
        let validClaude = AxonHistorySession(
            hostId: "node-a",
            provider: .claude,
            nativeSessionId: "42ad9bf8-77ba-40db-9ad1-2f4e16b0bd65",
            resumeCommand: "claude --resume 42ad9bf8-77ba-40db-9ad1-2f4e16b0bd65"
        )
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: validClaude))

        let injectedFlag = AxonHistorySession(
            hostId: "node-a",
            provider: .claude,
            nativeSessionId: "42ad9bf8-77ba-40db-9ad1-2f4e16b0bd65",
            resumeCommand: "claude --dangerously-skip-permissions --resume 42ad9bf8-77ba-40db-9ad1-2f4e16b0bd65"
        )
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: injectedFlag))

        let shellInjection = AxonHistorySession(
            hostId: "node-a",
            provider: .codex,
            nativeSessionId: "abc;id",
            resumeCommand: "codex resume abc;id"
        )
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: shellInjection))

        let traversal = AxonHistorySession(
            hostId: "node-a",
            provider: .agy,
            nativeSessionId: "a..b",
            resumeCommand: "agy --resume a..b"
        )
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: traversal))

        let jsonlSuffix = AxonHistorySession(
            hostId: "node-a",
            provider: .pi,
            nativeSessionId: "sess123.jsonl",
            resumeCommand: "pi --session sess123.jsonl"
        )
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: jsonlSuffix))

        let leadingDash = AxonHistorySession(
            hostId: "node-a",
            provider: .opencode,
            nativeSessionId: "-evil",
            resumeCommand: "opencode --session -evil"
        )
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: leadingDash))
    }

    func testHistoryResumeCommandConfigDirPrefixValidation() {
        func session(_ provider: AxonHistoryProvider, _ id: String, _ cmd: String) -> AxonHistorySession {
            AxonHistorySession(hostId: "node-a", provider: provider, nativeSessionId: id, resumeCommand: cmd)
        }

        // Accepted: bare commands without prefixes.
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "claude --resume sess-1")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.codex, "sess-2", "codex resume sess-2")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.pi, "sess-3", "pi --session sess-3")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.opencode, "sess-4", "opencode --session sess-4")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.agy, "sess-5", "agy --resume sess-5")))

        // Accepted: whitelisted bare absolute config-dir prefixes.
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/.claude-alt claude --resume sess-1")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.codex, "sess-2", "CODEX_HOME=/Users/me/.codex-alt codex resume sess-2")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.pi, "sess-3", "PI_CODING_AGENT_DIR=/Users/me/.pi-alt pi --session sess-3")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.pi, "sess-3", "PI_CODING_AGENT_SESSION_DIR=/Users/me/.pi-sessions pi --session sess-3")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.pi, "sess-3", "PI_CODING_AGENT_DIR=/Users/me/.pi-alt PI_CODING_AGENT_SESSION_DIR=/Users/me/.pi-sessions pi --session sess-3")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.opencode, "sess-4", "XDG_CONFIG_HOME=/Users/me/.xdg-alt opencode --session sess-4")))

        // Accepted: single-quoted absolute paths with spaces and escaped single quotes.
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/my claude' claude --resume sess-1")))
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/o'\\''clock/claude dir' claude --resume sess-1")))

        // Rejected: other provider's env key.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CODEX_HOME=/Users/me/.codex claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.codex, "sess-2", "CLAUDE_CONFIG_DIR=/Users/me/.claude codex resume sess-2")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.agy, "sess-5", "CLAUDE_CONFIG_DIR=/Users/me/.claude agy --resume sess-5")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.pi, "sess-3", "XDG_CONFIG_HOME=/Users/me/.xdg pi --session sess-3")))

        // Rejected: unknown env key.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "FOO=/Users/me/.foo claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "PATH=/usr/bin claude --resume sess-1")))

        // Rejected: relative or tilde path.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=rel/.claude claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=~/.claude claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='rel/my dir' claude --resume sess-1")))

        // Rejected: unquoted shell metacharacters or spaces.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/$(id) claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/a;id claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/my dir claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/`id` claude --resume sess-1")))

        // Rejected: duplicate env var.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/a CLAUDE_CONFIG_DIR=/Users/me/b claude --resume sess-1")))

        // Rejected: extra content after command.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/.claude-alt claude --resume sess-1 --extra")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/.claude-alt claude --resume sess-1; id")))

        // Rejected: session ID mismatch.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/.claude-alt claude --resume sess-2")))

        // Rejected: control characters and paths > 4096 bytes.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/a\nb' claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/a\u{07}b' claude --resume sess-1")))
        let tooLong = "/" + String(repeating: "a", count: 4096)
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=\(tooLong) claude --resume sess-1")))

        // Rejected: malformed single quotes, non-canonical quoting of bare-safe path, and unsorted Pi vars.
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/my dir claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/o'clock' claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/.claude-alt' claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.pi, "sess-3", "PI_CODING_AGENT_SESSION_DIR=/Users/me/.pi-sessions PI_CODING_AGENT_DIR=/Users/me/.pi-alt pi --session sess-3")))

        // Accepted: normal UTF-8 Chinese directory path (single-quoted).
        XCTAssertTrue(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/中文目录/.claude' claude --resume sess-1")))

        // Rejected: grapheme-cluster quote bypass attempts (combining marks / ZWJ / variation selector after quote).
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/tmp/a'\u{0308};touch /tmp/x/pwned #' claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/a'\u{0301};id #' claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/a'\u{200D};id #' claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR='/Users/me/a'\u{FE0F};id #' claude --resume sess-1")))

        // Rejected: Unicode-equivalent / homoglyph spoofing (Kelvin sign U+212A for 'K', Greek question mark U+037E for ';').
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "K-1", "claude --resume \u{212A}-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "K-1", "CLAUDE_CONFIG_DIR=/Users/me/.claude-alt claude --resume \u{212A}-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "CLAUDE_CONFIG_DIR=/Users/me/a\u{037E}id claude --resume sess-1")))
        XCTAssertFalse(AxonHistoryResumeValidator.isValidResumeCommand(for: session(.claude, "sess-1", "claude --resume sess-1\u{037E}id")))
    }

    @MainActor
    func testSessionHistoryModelLoadsInitiallyDebouncesAndCancelsStaleRequests() async throws {
        let model = SessionHistoryModel(
            availableHosts: [GlobalSearchHostOption(id: "node-a", label: "node-a", online: true)],
            livePaneKeys: ["node-a:p-live"],
            isAxonAvailable: true,
            debounceNanoseconds: 25_000_000
        ) { req in
            if req.q == "slow" {
                try await Task.sleep(for: .milliseconds(160))
                return AxonHistorySessionsResponse(
                    query: "slow",
                    sessions: [AxonHistorySession(hostId: "node-a", provider: .claude, nativeSessionId: "s-stale", title: "stale")],
                    hosts: [AxonSearchHostStatus(hostId: "node-a", online: true)]
                )
            }
            return AxonHistorySessionsResponse(
                query: req.q,
                sessions: [AxonHistorySession(hostId: "node-a", provider: .claude, nativeSessionId: "s-\(req.q.isEmpty ? "latest" : req.q)", title: req.q.isEmpty ? "latest" : req.q, activePaneKey: "node-a:p-live")],
                hosts: [AxonSearchHostStatus(hostId: "node-a", online: true)]
            )
        }

        // Empty-query initial browse works immediately.
        model.loadInitial()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.sessions.first?.title, "latest")
        XCTAssertTrue(model.isLive(model.sessions[0]))

        // Stale slow query must not overwrite faster newer query.
        model.updateQuery("slow")
        try await Task.sleep(for: .milliseconds(55))
        model.updateQuery("fast")
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(model.sessions.count, 1)
        XCTAssertEqual(model.sessions[0].title, "fast")
        XCTAssertFalse(model.isLoading)
    }

    @MainActor
    func testProjectorAppliesWindowRenamedAndPaneMetaAndRefreshesOpenTabTitle() {
        final class MockTitleSlot: TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind
            let deckID: String
            private(set) var target: AgentItem
            private(set) var title: String
            var workingDirectory: String?
            var isLoading = false
            var nsView: NSView?
            var isRunning = true
            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?

            init(kind: TerminalBackendKind, target: AgentItem, deckID: String) {
                self.kind = kind
                self.target = target
                self.deckID = deckID
                self.title = target.displayName.isEmpty ? target.pane.windowName : target.displayName
            }
            func start() throws {}
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { isRunning = false }
            func switchTarget(to item: AgentItem) async { target = item }
            func updateMetadata(from item: AgentItem) {
                target = item
                let next = item.displayName.isEmpty ? item.pane.windowName : item.displayName
                if next != title {
                    title = next
                    onTitleChange?(next)
                }
            }
        }

        final class MockTitleFactory: TabSurfaceSlotFactory {
            func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
                let p = AgentItem(key: "local:%0", pane: PaneInfo(hostID: "local", local: true, paneID: "%0"), provider: .shell, state: .idle, displayName: initialTitle)
                return MockTitleSlot(kind: .localNative, target: p, deckID: "l")
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                MockTitleSlot(kind: item.isAxonBacked ? .axonNative : .remoteTmux, target: item, deckID: deckID)
            }
        }

        var projector = AxonTopologyProjector()
        let host = AxonHostSummary(id: "alpha", label: "alpha", online: true, snapshotComplete: true)
        let w1 = AxonWindowSummary(
            hostId: "alpha",
            sessionId: "s-1",
            windowId: "w-1",
            windowIndex: 0,
            windowName: "old-win",
            splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
            activePaneId: "p-1"
        )
        let w2 = AxonWindowSummary(
            hostId: "alpha",
            sessionId: "s-1",
            windowId: "w-2",
            windowIndex: 1,
            windowName: "split-old",
            splitTree: AxonSplitTree(
                root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p-2"), second: .leaf(paneId: "p-3")),
                focusedPaneId: "p-2"
            ),
            activePaneId: "p-2"
        )
        let p1 = AxonPaneSummary(key: "alpha:p-1", backend: .native, paneId: "p-1", session: "work", windowId: "w-1", windowIndex: 0, windowName: "old-win", displayName: "", pinned: false)
        let p2 = AxonPaneSummary(key: "alpha:p-2", backend: .native, paneId: "p-2", session: "work", windowId: "w-2", windowIndex: 1, windowName: "split-old", displayName: "pane-a", pinned: false)
        let p3 = AxonPaneSummary(key: "alpha:p-3", backend: .native, paneId: "p-3", session: "work", windowId: "w-2", windowIndex: 1, windowName: "split-old", displayName: "", pinned: false)

        projector.replace(with: AxonTopologyResponse(
            latestSeq: 1,
            hosts: [host],
            sessions: [AxonSessionSummary(hostId: "alpha", sessionId: "s-1", name: "work", windowCount: 2)],
            windows: [w1, w2],
            panes: [p1, p2, p3]
        ))

        let pool = TabSurfacePool(slotFactory: MockTitleFactory())
        var staleHidden = HiddenStore()
        staleHidden.setCustomName("stale-local-name", for: "alpha:p-1")
        let initialItems = projector.makeSnapshots()[0].items
        let p1Initial = initialItems.first(where: { $0.key == "alpha:p-1" })!
        let tab = pool.commit(item: p1Initial, activate: true)
        XCTAssertEqual(tab.title, "old-win")

        // Apply window.renamed on the 2-pane window: preserves p-2 custom displayName, updates windowName for both.
        let winRenamedPayload = Data("{\"hostId\":\"alpha\",\"windowId\":\"w-2\",\"windowName\":\"split-new\",\"revision\":3}".utf8)
        projector.apply(AxonEventEnvelope(seq: 2, ts: "2026-12-24T03:40:00Z", type: "window.renamed", payload: AxonJSONValue(rawData: winRenamedPayload)))
        XCTAssertEqual(projector.windowsByKey["alpha:w-2"]?.windowName, "split-new")
        XCTAssertEqual(projector.panesByKey["alpha:p-2"]?.windowName, "split-new")
        XCTAssertEqual(projector.panesByKey["alpha:p-3"]?.windowName, "split-new")
        XCTAssertEqual(projector.panesByKey["alpha:p-2"]?.toAgentItem(hostLabel: "alpha").displayName, "pane-a")
        XCTAssertEqual(projector.panesByKey["alpha:p-3"]?.toAgentItem(hostLabel: "alpha").displayName, "split-new")

        // Apply pane.meta on p-1: updates displayName, windowName, pinned, and open tab title despite stale HiddenStore.
        let metaPayload = Data("{\"paneKey\":\"alpha:p-1\",\"displayName\":\"ios-renamed\",\"pinned\":true,\"windowName\":\"ios-renamed\",\"session\":\"work\"}".utf8)
        projector.apply(AxonEventEnvelope(seq: 3, ts: "2026-12-24T03:40:01Z", type: "pane.meta", payload: AxonJSONValue(rawData: metaPayload)))
        XCTAssertEqual(projector.windowsByKey["alpha:w-1"]?.windowName, "ios-renamed")
        let updatedSnaps = projector.makeSnapshots()
        let p1Updated = updatedSnaps[0].items.first(where: { $0.key == "alpha:p-1" })!
        XCTAssertEqual(p1Updated.displayName, "ios-renamed")
        XCTAssertEqual(p1Updated.pane.windowName, "ios-renamed")
        XCTAssertTrue(p1Updated.pinned)

        pool.syncSnapshots(updatedSnaps, hiddenStore: staleHidden)
        XCTAssertEqual(tab.title, "ios-renamed")
        XCTAssertEqual(tab.tmuxSlot?.title, "ios-renamed")
    }

    func testAxonSessionRenamedEventAndLocalProjectionUpdatesSessionsAndPanes() throws {
        var projector = AxonTopologyProjector()
        let topology = AxonTopologyResponse(
            latestSeq: 10,
            hosts: [
                AxonHostSummary(id: "alpha", label: "alpha", online: true, snapshotComplete: true),
            ],
            sessions: [
                AxonSessionSummary(hostId: "alpha", sessionId: "s-1", name: "work", windowCount: 1),
            ],
            windows: [],
            panes: [
                AxonPaneSummary(
                    key: "alpha:p-1",
                    backend: .local,
                    paneId: "p-1",
                    session: "work",
                    windowId: "w-1",
                    windowName: "main",
                    provider: .claude,
                    state: .running
                ),
            ]
        )
        projector.replace(with: topology)
        XCTAssertEqual(projector.sessionsByKey["alpha:work"]?.sessionId, "s-1")
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.session, "work")

        // 1) Optimistic local rename updates both sessionsByKey and panesByKey.
        projector.renameSessionLocal(hostID: "alpha", sessionID: "s-1", newName: "dev")
        XCTAssertNil(projector.sessionsByKey["alpha:work"])
        XCTAssertEqual(projector.sessionsByKey["alpha:dev"]?.sessionId, "s-1")
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.session, "dev")

        // 2) Incoming WS `session.renamed` event (without hostId, matching Axon daemon payload) also syncs cleanly.
        let eventJSON = """
        {"seq":11,"ts":"2026-12-24T00:00:00Z","type":"session.renamed","payload":{"sessionId":"s-1","name":"release"}}
        """
        let envelope = try JSONDecoder().decode(AxonEventEnvelope.self, from: Data(eventJSON.utf8))
        let needsResync = projector.apply(envelope)
        XCTAssertFalse(needsResync)
        XCTAssertNil(projector.sessionsByKey["alpha:dev"])
        XCTAssertEqual(projector.sessionsByKey["alpha:release"]?.name, "release")
        XCTAssertEqual(projector.panesByKey["alpha:p-1"]?.session, "release")
    }

    func testAxonPersistenceDecodingEncodingAndMetaSync() throws {
        // 1) Old node omitting `persisted` decodes safely to `false`.
        let legacyPaneJSON = """
        {"key":"alpha:p-old","backend":"native","paneId":"p-old","session":"work","windowId":"w-1","provider":"claude","state":"idle"}
        """
        let legacyPane = try JSONDecoder().decode(AxonPaneSummary.self, from: Data(legacyPaneJSON.utf8))
        XCTAssertFalse(legacyPane.persisted)

        // 2) Modern node with `persisted: true` decodes cleanly and maps to AgentItem.
        let persistedPaneJSON = """
        {"key":"alpha:p-pers","backend":"native","paneId":"p-pers","session":"work","windowId":"w-2","provider":"agy","state":"running","persisted":true}
        """
        let persistedPane = try JSONDecoder().decode(AxonPaneSummary.self, from: Data(persistedPaneJSON.utf8))
        XCTAssertTrue(persistedPane.persisted)
        XCTAssertTrue(persistedPane.toAgentItem(hostLabel: "alpha").persisted)
        XCTAssertTrue(persistedPane.toAgentItem(hostLabel: "alpha").canPersist)

        // 3) AxonPaneMetaEvent defaults `persisted` to `false` when omitted and decodes `true` when present.
        let legacyMeta = try JSONDecoder().decode(
            AxonPaneMetaEvent.self,
            from: Data(#"{"paneKey":"alpha:p-old","displayName":"a","pinned":false,"windowName":"a","session":"work"}"#.utf8)
        )
        XCTAssertFalse(legacyMeta.persisted)

        let activeMeta = try JSONDecoder().decode(
            AxonPaneMetaEvent.self,
            from: Data(#"{"paneKey":"alpha:p-old","displayName":"a","pinned":false,"persisted":true,"windowName":"a","session":"work"}"#.utf8)
        )
        XCTAssertTrue(activeMeta.persisted)

        // 4) PATCH request encodes `persisted` and response defaults cleanly when omitted.
        let patchData = try JSONEncoder().encode(AxonPatchPaneRequest(persisted: true))
        let patchObj = try XCTUnwrap(JSONSerialization.jsonObject(with: patchData) as? [String: Any])
        XCTAssertEqual(patchObj["persisted"] as? Bool, true)
        XCTAssertEqual(patchObj.count, 1)

        let patchResp = try JSONDecoder().decode(
            AxonPatchPaneResponse.self,
            from: Data(#"{"paneKey":"alpha:p-old","windowName":"a","displayName":"a","pinned":false,"persisted":true}"#.utf8)
        )
        XCTAssertTrue(patchResp.persisted)

        let legacyPatchResp = try JSONDecoder().decode(
            AxonPatchPaneResponse.self,
            from: Data(#"{"paneKey":"alpha:p-old","windowName":"a","displayName":"a","pinned":false}"#.utf8)
        )
        XCTAssertFalse(legacyPatchResp.persisted)

        // 5) WS `pane.meta` event updates projector state and propagates into snapshots.
        var projector = AxonTopologyProjector()
        projector.replace(with: AxonTopologyResponse(
            latestSeq: 1,
            hosts: [AxonHostSummary(id: "alpha", label: "alpha", online: true, snapshotComplete: true)],
            sessions: [],
            windows: [],
            panes: [legacyPane]
        ))
        let metaEnvelope = try JSONDecoder().decode(
            AxonEventEnvelope.self,
            from: Data(#"{"seq":2,"ts":"2026-12-24T15:40:00Z","type":"pane.meta","payload":{"paneKey":"alpha:p-old","displayName":"alpha-claude","pinned":false,"persisted":true,"windowName":"alpha-claude","session":"work"}}"#.utf8)
        )
        projector.apply(metaEnvelope)
        XCTAssertEqual(projector.panesByKey["alpha:p-old"]?.persisted, true)
        let snapItem = try XCTUnwrap(projector.makeSnapshots().first?.items.first)
        XCTAssertTrue(snapItem.persisted)

        // 6) Optimistic local patch clears persisted cleanly.
        projector.patchPaneLocal(paneKey: "alpha:p-old", persisted: false)
        XCTAssertEqual(projector.panesByKey["alpha:p-old"]?.persisted, false)
    }

    @MainActor
    func testAgentPersistenceEligibilityAndOptimisticRollback() async {
        let axonAgent = AgentItem(
            key: "alpha:p-agent",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-agent", session: "work", backendKind: .native),
            provider: .claude,
            state: .running,
            displayName: "claude-agent",
            persisted: false
        )
        let axonShell = AgentItem(
            key: "alpha:p-shell",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-shell", session: "work", backendKind: .native),
            provider: .shell,
            state: .idle,
            displayName: "zsh",
            persisted: false
        )
        let tmuxAgent = AgentItem(
            key: "alpha:%1",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "%1", session: "work", backendKind: .tmux),
            provider: .codex,
            state: .idle,
            displayName: "tmux-codex",
            persisted: false
        )

        XCTAssertTrue(axonAgent.canPersist)
        XCTAssertFalse(axonShell.canPersist)
        XCTAssertFalse(tmuxAgent.canPersist)

        let state = AppState(config: .defaults())
        let hostCfg = HostConfig(id: "alpha", label: "alpha", local: false, ssh: "")
        state.snapshots = [HostSnapshot(host: hostCfg, online: true, items: [axonAgent, axonShell, tmuxAgent])]

        // Shell and tmux panes are rejected synchronously.
        XCTAssertNil(state.togglePersisted(key: axonShell.key))
        XCTAssertNil(state.togglePersisted(key: tmuxAgent.key))

        // Optimistic toggle succeeds immediately and rolls back cleanly on server 409 error.
        let errorExpectation = expectation(description: "error callback fired on 409")
        var capturedError: String?
        state.axonPersistPatchHandler = { _, _ in
            throw AxonTransportError.httpStatus(code: 409, body: #"{"error":"conflict: only agent panes can be persisted"}"#)
        }

        let optimistic = state.togglePersisted(
            key: axonAgent.key,
            onError: { msg in
                capturedError = msg
                errorExpectation.fulfill()
            }
        )
        XCTAssertEqual(optimistic, true)
        XCTAssertEqual(state.snapshots.first?.items.first(where: { $0.key == axonAgent.key })?.persisted, true)

        await fulfillment(of: [errorExpectation], timeout: 2.0)
        XCTAssertEqual(state.snapshots.first?.items.first(where: { $0.key == axonAgent.key })?.persisted, false)
        XCTAssertTrue(capturedError?.contains("only agent panes can be persisted") ?? false)
    }

    @MainActor
    func testOptimisticCreateSessionAndCreateWindowProjection() throws {
        var projector = AxonTopologyProjector()
        let t0 = Date(timeIntervalSince1970: 1_000)

        let firstSpawn = AxonSpawnedPaneResponse(
            paneKey: "mac:p-1",
            instanceId: "inst-1",
            sessionId: "s-1",
            windowId: "w-1",
            childPid: 1001
        )
        let firstPane = try XCTUnwrap(projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            sessionName: "default",
            windowName: "shell",
            cwd: "/tmp/project",
            spawned: firstSpawn,
            now: t0
        ))
        XCTAssertEqual(firstPane.key, "mac:p-1")
        XCTAssertEqual(firstPane.session, "default")
        XCTAssertEqual(firstPane.windowIndex, 0)
        XCTAssertEqual(firstPane.dirName, "project")
        XCTAssertEqual(projector.hostsByID["mac"]?.snapshotComplete, false)
        XCTAssertEqual(projector.sessionsByKey["mac:default"]?.sessionId, "s-1")
        XCTAssertEqual(projector.sessionsByKey["mac:default"]?.windowCount, 1)
        XCTAssertEqual(projector.windowsByKey["mac:w-1"]?.splitTree.paneIDs, ["p-1"])
        XCTAssertEqual(projector.makeSnapshots().first?.items.map(\.key), ["mac:p-1"])
        XCTAssertEqual(projector.makeSnapshots().first?.online, false)

        // Second window by sessionID resolves the existing session name and increments windowIndex.
        let secondSpawn = AxonSpawnedPaneResponse(
            paneKey: "mac:p-2",
            instanceId: "inst-2",
            sessionId: "s-1",
            windowId: "w-2",
            childPid: 1002
        )
        let secondPane = try XCTUnwrap(projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            sessionName: nil,
            windowName: "logs",
            cwd: "/tmp/logs",
            spawned: secondSpawn,
            now: t0
        ))
        XCTAssertEqual(secondPane.session, "default")
        XCTAssertEqual(secondPane.windowIndex, 1)
        XCTAssertEqual(projector.sessionsByKey["mac:default"]?.windowCount, 2)
        XCTAssertEqual(projector.windowsByKey["mac:w-2"]?.splitTree.paneIDs, ["p-2"])

        // WS-before-HTTP race: existing authoritative pane must not be overwritten.
        let authoritative = AxonPaneSummary(
            key: "mac:p-3",
            paneId: "p-3",
            session: "default",
            windowId: "w-3",
            windowIndex: 2,
            windowName: "agent-ws",
            fgCommand: "claude",
            cwd: "/tmp/repo",
            provider: .claude,
            state: .running,
            displayName: "ws-lead"
        )
        projector.replace(with: AxonTopologyResponse(
            latestSeq: 5,
            hosts: [AxonHostSummary(id: "mac", label: "mac", online: true, snapshotComplete: true)],
            sessions: [AxonSessionSummary(hostId: "mac", sessionId: "s-1", name: "default", windowCount: 3)],
            windows: [],
            panes: [authoritative]
        ), now: t0)
        let returned = try XCTUnwrap(projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            sessionName: "default",
            windowName: "shell",
            cwd: "/tmp/other",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-3", sessionId: "s-1", windowId: "w-3"),
            now: t0
        ))
        XCTAssertEqual(returned.displayName, "ws-lead")
        XCTAssertEqual(returned.provider, .claude)
        XCTAssertEqual(returned.fgCommand, "claude")
        XCTAssertEqual(projector.panesByKey["mac:p-3"]?.displayName, "ws-lead")
    }

    @MainActor
    func testOptimisticSpawnSurvivesStaleTopologyAndClearsOnConfirmExitOrExpiry() throws {
        var projector = AxonTopologyProjector()
        let t0 = Date(timeIntervalSince1970: 2_000)

        let baseTopology = AxonTopologyResponse(
            latestSeq: 10,
            hosts: [AxonHostSummary(id: "mac", label: "mac", online: true, snapshotComplete: true)],
            sessions: [AxonSessionSummary(hostId: "mac", sessionId: "s-1", name: "default", windowCount: 1)],
            windows: [
                AxonWindowSummary(
                    hostId: "mac",
                    sessionId: "s-1",
                    windowId: "w-1",
                    windowIndex: 0,
                    windowName: "main",
                    splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
                    activePaneId: "p-1"
                ),
            ],
            panes: [
                AxonPaneSummary(
                    key: "mac:p-1",
                    paneId: "p-1",
                    session: "default",
                    windowId: "w-1",
                    windowIndex: 0,
                    windowName: "main"
                ),
            ]
        )
        projector.replace(with: baseTopology, now: t0)
        projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            windowName: "new-tab",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-new", sessionId: "s-1", windowId: "w-new"),
            now: t0
        )

        // Stale topology missing `mac:p-new` within grace window preserves pane and window.
        projector.replace(with: baseTopology, now: t0.addingTimeInterval(1.0))
        XCTAssertNotNil(projector.panesByKey["mac:p-new"])
        XCTAssertNotNil(projector.windowsByKey["mac:w-new"])

        // Confirm TabSurfacePool does not prune the brand-new tab on stale topology snapshots.
        final class MockSlot: TmuxSlotHandle {
            let id = UUID()
            let kind: TerminalBackendKind
            let deckID: String
            var target: AgentItem
            var title: String
            var workingDirectory: String?
            var isLoading = false
            var isRunning = true
            var nsView: NSView?
            var onTitleChange: ((String) -> Void)?
            var onWorkingDirectoryChange: ((String) -> Void)?
            var onFocusChange: ((Bool) -> Void)?
            var onExit: ((Int32) -> Void)?
            var onLoadingChange: ((Bool) -> Void)?
            var onHoverLinkChange: ((String?) -> Void)?

            init(kind: TerminalBackendKind, target: AgentItem, deckID: String) {
                self.kind = kind
                self.target = target
                self.deckID = deckID
                self.title = target.displayName
            }
            func start() throws {}
            func setVisible(_: Bool) {}
            func fitToSize() {}
            func focus(in _: NSWindow?) {}
            func sendInput(_: Data) {}
            func terminate() { isRunning = false }
            func switchTarget(to item: AgentItem) async { target = item }
            func updateMetadata(from item: AgentItem) { target = item }
        }
        final class MockFactory: TabSurfaceSlotFactory {
            func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
                let p = AgentItem(key: "local:%0", pane: PaneInfo(hostID: "local", local: true, paneID: "%0"), provider: .shell, state: .idle, displayName: initialTitle)
                return MockSlot(kind: .localNative, target: p, deckID: "l")
            }
            func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
                MockSlot(kind: item.isAxonBacked ? .axonNative : .remoteTmux, target: item, deckID: deckID)
            }
        }
        let pool = TabSurfacePool(
            slotFactory: MockFactory(),
            maxCommittedTmuxSurfaces: 4
        )
        let newItem = try XCTUnwrap(projector.makeSnapshots().first?.items.first(where: { $0.key == "mac:p-new" }))
        let tab = pool.commit(item: newItem, activate: true)
        let closed = pool.syncSnapshots(projector.makeSnapshots(), hiddenStore: HiddenStore())
        XCTAssertFalse(closed)
        XCTAssertTrue(pool.tabs.contains(where: { $0.id == tab.id }))

        // Fresh authoritative topology confirms the pane and clears pending status.
        var freshTopology = baseTopology
        freshTopology.latestSeq = 11
        freshTopology.panes.append(AxonPaneSummary(
            key: "mac:p-new",
            paneId: "p-new",
            session: "default",
            windowId: "w-new",
            windowIndex: 1,
            windowName: "authoritative",
            displayName: "server-name"
        ))
        projector.replace(with: freshTopology, now: t0.addingTimeInterval(2.0))
        XCTAssertEqual(projector.panesByKey["mac:p-new"]?.displayName, "server-name")

        // Once confirmed, a later topology omitting it removes it normally.
        projector.replace(with: baseTopology, now: t0.addingTimeInterval(2.5))
        XCTAssertNil(projector.panesByKey["mac:p-new"])

        // pane.exited removes a pending spawn immediately even within grace window.
        projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            windowName: "ephemeral",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-exit", sessionId: "s-1", windowId: "w-exit"),
            now: t0
        )
        let exitEvent = AxonEventEnvelope(
            seq: 12,
            ts: "2026-12-24T00:00:00Z",
            type: "pane.exited",
            payload: AxonJSONValue(rawData: try JSONEncoder().encode(AxonPaneExitedEvent(paneKey: "mac:p-exit", exitCode: 0, reason: "eof")))
        )
        _ = projector.apply(exitEvent)
        projector.replace(with: baseTopology, now: t0.addingTimeInterval(1.0))
        XCTAssertNil(projector.panesByKey["mac:p-exit"])

        // clearPendingSpawn clears pending status immediately.
        projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            windowName: "cleared",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-clear", sessionId: "s-1", windowId: "w-clear"),
            now: t0
        )
        projector.clearPendingSpawn(paneKey: "mac:p-clear")
        projector.replace(with: baseTopology, now: t0.addingTimeInterval(1.0))
        XCTAssertNil(projector.panesByKey["mac:p-clear"])

        // After optimisticSpawnGraceInterval, an unconfirmed spawn expires on next replace.
        projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            windowName: "expired",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-exp", sessionId: "s-1", windowId: "w-exp"),
            now: t0
        )
        projector.replace(with: baseTopology, now: t0.addingTimeInterval(AxonTopologyProjector.optimisticSpawnGraceInterval + 1.0))
        XCTAssertNil(projector.panesByKey["mac:p-exp"])
    }

    @MainActor
    func testOptimisticSplitPaneUpdatesWindowLayoutAndSurvivesStaleTopology() throws {
        var projector = AxonTopologyProjector()
        let t0 = Date(timeIntervalSince1970: 3_000)

        let baseTopology = AxonTopologyResponse(
            latestSeq: 20,
            hosts: [AxonHostSummary(id: "mac", label: "mac", online: true, snapshotComplete: true)],
            sessions: [AxonSessionSummary(hostId: "mac", sessionId: "s-1", name: "default", windowCount: 1)],
            windows: [
                AxonWindowSummary(
                    hostId: "mac",
                    sessionId: "s-1",
                    windowId: "w-1",
                    windowIndex: 0,
                    windowName: "main",
                    splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
                    activePaneId: "p-1"
                ),
            ],
            panes: [
                AxonPaneSummary(
                    key: "mac:p-1",
                    paneId: "p-1",
                    session: "default",
                    windowId: "w-1",
                    windowIndex: 0,
                    windowName: "main",
                    paneIndex: 0,
                    windowPaneCount: 1,
                    cwd: "/tmp/work"
                ),
            ]
        )
        projector.replace(with: baseTopology, now: t0)

        let splitPane = try XCTUnwrap(projector.insertSpawnedSplitLocal(
            sourcePaneKey: "mac:p-1",
            axis: .horizontal,
            cwd: "/tmp/split",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-2", sessionId: "s-1", windowId: "w-1"),
            now: t0
        ))
        XCTAssertEqual(splitPane.key, "mac:p-2")
        XCTAssertEqual(splitPane.windowPaneCount, 2)
        XCTAssertEqual(projector.panesByKey["mac:p-1"]?.windowPaneCount, 2)
        XCTAssertEqual(projector.windowsByKey["mac:w-1"]?.activePaneId, "p-2")
        XCTAssertEqual(projector.windowsByKey["mac:w-1"]?.splitTree.focusedPaneId, "p-2")
        XCTAssertEqual(projector.windowsByKey["mac:w-1"]?.splitTree.paneIDs, ["p-1", "p-2"])

        // Stale topology without p-2 preserves both the split pane and the split window tree.
        projector.replace(with: baseTopology, now: t0.addingTimeInterval(1.0))
        XCTAssertNotNil(projector.panesByKey["mac:p-2"])
        XCTAssertEqual(projector.panesByKey["mac:p-1"]?.windowPaneCount, 2)
        XCTAssertEqual(projector.windowsByKey["mac:w-1"]?.splitTree.paneIDs, ["p-1", "p-2"])
    }

    // Axon keeps listing a remote split for most of a second after it closed. The split must not come back.
    func testClosedSplitDoesNotReappearFromStaleTopology() throws {
        let t0 = Date(timeIntervalSince1970: 4_000)
        func tree(_ ids: [String]) -> AxonSplitTree {
            let root = ids.dropFirst().reduce(AxonSplitNode.leaf(paneId: ids[0])) {
                .split(axis: .horizontal, ratio: 0.5, first: $0, second: .leaf(paneId: $1))
            }
            return AxonSplitTree(root: root, focusedPaneId: ids.last!)
        }
        func topology(_ ids: [String]) -> AxonTopologyResponse {
            AxonTopologyResponse(
                latestSeq: 20,
                hosts: [AxonHostSummary(id: "ffl", label: "ffl", online: true, snapshotComplete: true)],
                sessions: [AxonSessionSummary(hostId: "ffl", sessionId: "s-1", name: "work", windowCount: 1)],
                windows: [AxonWindowSummary(hostId: "ffl", sessionId: "s-1", windowId: "w-1", windowIndex: 0, windowName: "main", splitTree: tree(ids), activePaneId: ids.last!)],
                panes: ids.enumerated().map { index, id in
                    AxonPaneSummary(key: "ffl:\(id)", paneId: id, session: "work", windowId: "w-1", windowIndex: 0, windowName: "main", paneIndex: UInt32(index), windowPaneCount: UInt32(ids.count), cwd: "/tmp")
                }
            )
        }
        func layoutEvent(_ ids: [String], seq: Int) throws -> AxonEventEnvelope {
            let encodedTree = String(decoding: try JSONEncoder().encode(tree(ids)), as: UTF8.self)
            let json = """
            {"seq":\(seq),"type":"pane.layout","ts":"2026-12-25T00:00:00Z","payload":{"hostId":"ffl","sessionId":"s-1","windowId":"w-1","windowIndex":0,"windowName":"main","splitTree":\(encodedTree),"paneRects":[],"activePaneId":"\(ids.last!)","windowWidth":80,"windowHeight":24}}
            """
            return try JSONDecoder().decode(AxonEventEnvelope.self, from: Data(json.utf8))
        }
        func panes(_ p: AxonTopologyProjector) -> [String]? { p.windowsByKey["ffl:w-1"]?.splitTree.paneIDs }

        // The layout event arrives first, then a stale snapshot, then the final one.
        var projector = AxonTopologyProjector()
        projector.replace(with: topology(["p-1", "p-2"]), now: t0)
        projector.apply(try layoutEvent(["p-1"], seq: 21), now: t0.addingTimeInterval(0.05))
        XCTAssertEqual(panes(projector), ["p-1"])
        projector.replace(with: topology(["p-1", "p-2"]), now: t0.addingTimeInterval(0.6))
        XCTAssertEqual(panes(projector), ["p-1"])
        XCTAssertEqual(projector.windowsByKey["ffl:w-1"]?.activePaneId, "p-1")
        XCTAssertNil(projector.panesByKey["ffl:p-2"])
        XCTAssertEqual(projector.panesByKey["ffl:p-1"]?.windowPaneCount, 1)
        projector.replace(with: topology(["p-1"]), now: t0.addingTimeInterval(2))
        XCTAssertEqual(panes(projector), ["p-1"])

        // No event arrived: the close request alone is enough. Other splits stay.
        projector = AxonTopologyProjector()
        projector.replace(with: topology(["p-1", "p-2", "p-3"]), now: t0)
        projector.markSplitPaneClosed(paneKey: "ffl:p-2", now: t0)
        XCTAssertEqual(panes(projector), ["p-1", "p-3"])
        projector.replace(with: topology(["p-1", "p-2", "p-3"]), now: t0.addingTimeInterval(0.5))
        XCTAssertEqual(panes(projector), ["p-1", "p-3"])

        // A later layout that contains the pane wins, and the record expires.
        projector.apply(try layoutEvent(["p-1", "p-2", "p-3"], seq: 22), now: t0.addingTimeInterval(1))
        projector.replace(with: topology(["p-1", "p-2", "p-3"]), now: t0.addingTimeInterval(1.5))
        XCTAssertEqual(panes(projector), ["p-1", "p-2", "p-3"])
        projector.markSplitPaneClosed(paneKey: "ffl:p-3", now: t0.addingTimeInterval(2))
        projector.replace(with: topology(["p-1", "p-2", "p-3"]), now: t0.addingTimeInterval(30))
        XCTAssertEqual(panes(projector), ["p-1", "p-2", "p-3"])
    }

    @MainActor
    func testSyncAxonProjectionFromClientBypassesIsPolling() async throws {
        let serverScript = """
        import json, os, socket, sys

        sock_path = sys.argv[1]
        if os.path.exists(sock_path):
            os.unlink(sock_path)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        srv.listen(4)

        conn, _ = srv.accept()
        buf = b""
        while b"\\r\\n\\r\\n" not in buf:
            chunk = conn.recv(4096)
            if not chunk:
                break
            buf += chunk
        header, _, rest = buf.partition(b"\\r\\n\\r\\n")
        content_len = 0
        for line in header.split(b"\\r\\n"):
            if line.lower().startswith(b"content-length:"):
                content_len = int(line.split(b":", 1)[1].strip())
        while len(rest) < content_len:
            chunk = conn.recv(4096)
            if not chunk:
                break
            rest += chunk

        body = json.dumps({
            "paneKey": "mac:p-opt",
            "instanceId": "inst-opt",
            "sessionId": "s-opt",
            "windowId": "w-opt",
            "childPid": 4242,
        }).encode("utf-8")
        resp = (
            b"HTTP/1.1 200 OK\\r\\n"
            b"Content-Type: application/json\\r\\n"
            + f"Content-Length: {len(body)}\\r\\n".encode("ascii")
            + b"Connection: close\\r\\n\\r\\n"
            + body
        )
        conn.sendall(resp)
        conn.close()
        srv.close()
        """

        let tmpDir = URL(fileURLWithPath: "/tmp/nx-opt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("a.sock").path
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", serverScript, sockPath]
        try proc.run()
        defer {
            proc.stop()
        }

        for _ in 0 ..< 50 {
            if FileManager.default.fileExists(atPath: sockPath) { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        let client = AxonControlClient(endpoint: .unixSocket(path: sockPath))
        let state = AppState(
            config: NekoxConfig(hosts: [HostConfig(id: "mac", label: "mac", local: true)]),
            axonClient: client
        )

        let created = try await client.createSession(hostID: "mac", name: "default", windowName: "shell")
        XCTAssertEqual(created.paneKey, "mac:p-opt")

        // Synchronous in-memory pull immediately makes the pane visible & selectable without refreshNow().
        await state.syncAxonProjectionFromClient()
        XCTAssertTrue(state.projection.allItems.contains(where: { $0.key == "mac:p-opt" }))
        let nav = SidebarNavigationModel()
        let selected = nav.selectItem(key: "mac:p-opt", appState: state, persist: false)
        XCTAssertEqual(selected?.key, "mac:p-opt")
    }

    @MainActor
    func testAxonTerminalSlotResetsKittyKeyboardModeOnPaneSwitchAndAgentExit() async throws {
        final class RecordingTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if let w = waiter {
                        waiter = nil
                        return w
                    }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }

            func clearSent() {
                lock.withLock { sentFrames.removeAll() }
            }

            func inputBytes(forStreamID streamID: UInt32) -> Data {
                let frames = lock.withLock { sentFrames }
                var out = Data()
                for frame in frames where frame.streamID == streamID {
                    if case let .input(data) = frame.payload {
                        out.append(data)
                    }
                }
                return out
            }

            func connect() async throws {}
            func send(_ frame: AxonTermFrame) async throws {
                lock.withLock { sentFrames.append(frame) }
            }
            func receive() async throws -> AxonTermFrame {
                if let next = lock.withLock({ incomingQueue.isEmpty ? nil : incomingQueue.removeFirst() }) {
                    return next
                }
                return try await withCheckedThrowingContinuation { cont in
                    lock.withLock { waiter = cont }
                }
            }
            func close() {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    let w = waiter
                    waiter = nil
                    return w
                }
                pending?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        let recording = RecordingTransport()
        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: ThemeRegistry().terminalTheme
        )
        let agyItem = AgentItem(
            key: "alpha:p-agy",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-agy", session: "agents", backendKind: .native),
            provider: .agy,
            state: .running,
            displayName: "agy"
        )
        let shellItem = AgentItem(
            key: "alpha:p-shell",
            pane: PaneInfo(hostID: "alpha", hostLabel: "alpha", paneID: "p-shell", session: "default", backendKind: .native),
            provider: .shell,
            state: .idle,
            displayName: "zsh"
        )
        let slot = AxonTerminalSlot(
            target: agyItem,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in recording }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = slot.terminalView
        window.makeFirstResponder(slot.terminalView)
        defer {
            window.contentView = nil
            slot.terminate()
        }

        func waitForSubscribe(afterCount prevCount: Int) async throws -> UInt32 {
            for _ in 0 ..< 100 {
                let frames = recording.sent()
                if frames.count > prevCount {
                    for frame in frames[prevCount...] {
                        if case .subscribe = frame.payload {
                            return frame.streamID
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("timed out waiting for subscribe frame")
            return 0
        }

        func waitForParsedOutput(streamID: UInt32) async throws {
            let before = recording.inputBytes(forStreamID: streamID).count
            recording.enqueue(AxonTermFrame(streamID: streamID, payload: .output(Data("\u{1B}[c".utf8))))
            for _ in 0 ..< 150 {
                let bytes = recording.inputBytes(forStreamID: streamID)
                if bytes.count > before, bytes.range(of: Data("\u{1B}[?".utf8)) != nil {
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("timed out waiting for Ghostty DA reply on stream \(streamID)")
        }

        func pressCtrlKey(_ letter: String, keyCode: UInt16, controlByte: String) {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: controlByte,
                charactersIgnoringModifiers: letter,
                isARepeat: false,
                keyCode: keyCode
            )!
            NSApp.setValue(event, forKey: "currentEvent")
            defer { NSApp.setValue(nil, forKey: "currentEvent") }
            slot.terminalView.keyDown(with: event)
        }

        func waitForInputBytes(streamID: UInt32, expected: Data) async throws {
            for _ in 0 ..< 100 {
                let got = recording.inputBytes(forStreamID: streamID)
                if got == expected { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(recording.inputBytes(forStreamID: streamID), expected)
        }

        try slot.start()
        let stream1 = try await waitForSubscribe(afterCount: 0)
        recording.enqueue(AxonTermFrame(
            streamID: stream1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: agyItem.key, leaseGranted: true, leaseGen: 1))
        ))
        // Simulate agy enabling Kitty keyboard protocol (CSI > 5 u) + xterm modifyOtherKeys.
        recording.enqueue(AxonTermFrame(streamID: stream1, payload: .output(Data("\u{1B}[>5u\u{1B}[>4;2m".utf8))))
        try await waitForParsedOutput(streamID: stream1)

        // Confirm Kitty mode is active: Ctrl+L and Ctrl+C encode as CSI u.
        recording.clearSent()
        pressCtrlKey("l", keyCode: 37, controlByte: "\u{0C}")
        pressCtrlKey("c", keyCode: 8, controlByte: "\u{03}")
        try await waitForInputBytes(streamID: stream1, expected: Data("\u{1B}[108;5u\u{1B}[99;5u".utf8))

        // Switch the reused slot to a bare zsh pane whose vt100 snapshot lacks Kitty reset sequences.
        let countBeforeSwitch = recording.sent().count
        await slot.switchTarget(to: shellItem)
        let stream2 = try await waitForSubscribe(afterCount: countBeforeSwitch)
        recording.enqueue(AxonTermFrame(
            streamID: stream2,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: shellItem.key, leaseGranted: true, leaseGen: 2))
        ))
        let plainSnapshot = Data("\u{1B}[?2026h\u{1B}[?1049l\u{1B}[2J\u{1B}[Hzsh%\u{1B}[?2026l".utf8)
        recording.enqueue(AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: stream2,
            payload: .hydrateSnapshot(cursorX: 4, cursorY: 0, cols: 80, rows: 24, rawBytes: plainSnapshot)
        ))
        try await waitForParsedOutput(streamID: stream2)

        // All Ctrl+* chords must now emit raw C0 bytes, NOT CSI u.
        recording.clearSent()
        pressCtrlKey("l", keyCode: 37, controlByte: "\u{0C}")
        pressCtrlKey("c", keyCode: 8, controlByte: "\u{03}")
        pressCtrlKey("a", keyCode: 0, controlByte: "\u{01}")
        try await waitForInputBytes(streamID: stream2, expected: Data([0x0C, 0x03, 0x01]))

        // Re-enable Kitty mode as an agent on stream2, then simulate agent exit back to bare shell.
        slot.updateMetadata(from: AgentItem(
            key: shellItem.key,
            pane: shellItem.pane,
            provider: .agy,
            state: .running,
            displayName: "agy-inline"
        ))
        recording.enqueue(AxonTermFrame(streamID: stream2, payload: .output(Data("\u{1B}[>5u".utf8))))
        try await waitForParsedOutput(streamID: stream2)
        recording.clearSent()
        pressCtrlKey("l", keyCode: 37, controlByte: "\u{0C}")
        try await waitForInputBytes(streamID: stream2, expected: Data("\u{1B}[108;5u".utf8))

        // Agent exits to shell on the same pane -> updateMetadata resets Kitty keyboard protocol.
        slot.updateMetadata(from: shellItem)
        try await waitForParsedOutput(streamID: stream2)
        recording.clearSent()
        pressCtrlKey("l", keyCode: 37, controlByte: "\u{0C}")
        pressCtrlKey("c", keyCode: 8, controlByte: "\u{03}")
        try await waitForInputBytes(streamID: stream2, expected: Data([0x0C, 0x03]))
    }

    @MainActor
    func testHiddenReconnectThenVisibleResumeKeepsSingleConnectionAndNoDuplicateOutput() async throws {
        final class ControlledTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            private var closed = false

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if closed { return nil }
                    if let w = waiter {
                        waiter = nil
                        return w
                    }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }

            func connect() async throws {}

            func send(_ frame: AxonTermFrame) async throws {
                let isClosed = lock.withLock { () -> Bool in
                    if closed { return true }
                    sentFrames.append(frame)
                    return false
                }
                if isClosed {
                    throw AxonQuicError.streamClosed
                }
            }

            func receive() async throws -> AxonTermFrame {
                enum Next {
                    case frame(AxonTermFrame)
                    case closed
                    case wait
                }
                let next = lock.withLock { () -> Next in
                    if !incomingQueue.isEmpty {
                        return .frame(incomingQueue.removeFirst())
                    }
                    if closed {
                        return .closed
                    }
                    return .wait
                }
                switch next {
                case let .frame(frame):
                    return frame
                case .closed:
                    throw AxonQuicError.streamClosed
                case .wait:
                    return try await withCheckedThrowingContinuation { cont in
                        let immediateClose = lock.withLock { () -> Bool in
                            if closed { return true }
                            waiter = cont
                            return false
                        }
                        if immediateClose {
                            cont.resume(throwing: AxonQuicError.streamClosed)
                        }
                    }
                }
            }

            func close() {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    closed = true
                    let w = waiter
                    waiter = nil
                    return w
                }
                pending?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        final class TransportBox: @unchecked Sendable {
            private let lock = NSLock()
            var created: [ControlledTransport] = []
            func make() -> ControlledTransport {
                let t = ControlledTransport()
                lock.withLock { created.append(t) }
                return t
            }
            func all() -> [ControlledTransport] {
                lock.withLock { created }
            }
        }

        let box = TransportBox()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let item = makeTestAxonItem(hostID: "alpha", paneID: "p-1", windowID: "w-1")
        let slot = AxonTerminalSlot(
            target: item,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in box.make() }
        )
        try slot.start()
        defer { slot.terminate() }

        func waitForConnections(_ count: Int) async -> [ControlledTransport] {
            for _ in 0 ..< 150 {
                let all = box.all()
                if all.count >= count { return all }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return box.all()
        }

        func waitForSubscribe(_ transport: ControlledTransport) async -> AxonSubscribePayload? {
            for _ in 0 ..< 150 {
                for frame in transport.sent() {
                    if case let .subscribe(sub) = frame.payload {
                        return sub
                    }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return nil
        }

        func waitForPause(_ transport: ControlledTransport) async -> Bool {
            for _ in 0 ..< 150 {
                if transport.sent().contains(where: {
                    if case .pause = $0.payload { return true }
                    return false
                }) {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        let conns0 = await waitForConnections(1)
        XCTAssertEqual(conns0.count, 1)
        let sub0 = await waitForSubscribe(conns0[0])
        XCTAssertEqual(sub0?.isOwner, true)
        conns0[0].enqueue(AxonTermFrame(
            streamID: 1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: true, leaseGen: 1))
        ))
        try? await Task.sleep(for: .milliseconds(20))

        // Hide the tab and drop conn[0].
        slot.setVisible(false)
        conns0[0].close()

        let conns1 = await waitForConnections(2)
        XCTAssertEqual(conns1.count, 2)
        let sub1 = await waitForSubscribe(conns1[1])
        XCTAssertEqual(sub1?.isOwner, false)
        let paused1 = await waitForPause(conns1[1])
        XCTAssertTrue(paused1, "hidden reconnect should pause observer stream")
        conns1[1].enqueue(AxonTermFrame(
            streamID: 1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: false, leaseGen: 1))
        ))
        try? await Task.sleep(for: .milliseconds(20))

        // Become visible: must reopen a single owner connection (conn[2]) without leaking conn[1]'s loop.
        slot.setVisible(true)
        let conns2 = await waitForConnections(3)
        XCTAssertEqual(conns2.count, 3)
        let sub2 = await waitForSubscribe(conns2[2])
        XCTAssertEqual(sub2?.isOwner, true)
        conns2[2].enqueue(AxonTermFrame(
            streamID: 1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: true, leaseGen: 2))
        ))

        // Wait longer than the 250ms reconnect backoff so a leaked loop would fire conn[3].
        try await Task.sleep(for: .milliseconds(450))
        let finalConns = box.all()
        XCTAssertEqual(finalConns.count, 3, "leaked reconnect loop opened extra connections")
        XCTAssertTrue(slot.leaseMachine.canSendInteractive)

        slot.sendInput(Data("hi".utf8))
        try await Task.sleep(for: .milliseconds(50))
        let conn2Inputs = conns2[2].sent().compactMap { frame -> Data? in
            if case let .input(data) = frame.payload { return data }
            return nil
        }
        XCTAssertEqual(conn2Inputs, [Data("hi".utf8)])
        let otherInputs = finalConns.enumerated().filter { $0.offset != 2 }.flatMap { _, t in
            t.sent().compactMap { frame -> Data? in
                if case let .input(data) = frame.payload { return data }
                return nil
            }
        }
        XCTAssertTrue(otherInputs.isEmpty, "unexpected input sent on non-active connection")
    }

    @MainActor
    func testBecomingVisibleDuringObserverSubscribeUpgradesToOwnerWithoutStuckPause() async throws {
        final class GatedTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            private var closed = false
            private let blockFirstSubscribe: Bool
            private var didBlockSubscribe = false
            private var subscribeEntered: CheckedContinuation<Void, Never>?
            private var subscribeRelease: CheckedContinuation<Void, Never>?
            private var subscribeHasEntered = false
            private var subscribeIsReleased = false

            init(blockFirstSubscribe: Bool) {
                self.blockFirstSubscribe = blockFirstSubscribe
            }

            func waitForSubscribeEntry() async {
                let alreadyEntered = lock.withLock { subscribeHasEntered }
                if alreadyEntered { return }
                await withCheckedContinuation { cont in
                    let done = lock.withLock { () -> Bool in
                        if subscribeHasEntered { return true }
                        subscribeEntered = cont
                        return false
                    }
                    if done { cont.resume() }
                }
            }

            func releaseSubscribe() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    subscribeIsReleased = true
                    let c = subscribeRelease
                    subscribeRelease = nil
                    return c
                }
                cont?.resume()
            }

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if closed { return nil }
                    if let w = waiter {
                        waiter = nil
                        return w
                    }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }

            func connect() async throws {}

            func send(_ frame: AxonTermFrame) async throws {
                let shouldBlock = lock.withLock { () -> Bool in
                    if blockFirstSubscribe, !didBlockSubscribe, case .subscribe = frame.payload {
                        didBlockSubscribe = true
                        return true
                    }
                    return false
                }
                if shouldBlock {
                    let enteredCont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                        subscribeHasEntered = true
                        let c = subscribeEntered
                        subscribeEntered = nil
                        return c
                    }
                    enteredCont?.resume()
                    await withCheckedContinuation { cont in
                        let released = lock.withLock { () -> Bool in
                            if subscribeIsReleased { return true }
                            subscribeRelease = cont
                            return false
                        }
                        if released { cont.resume() }
                    }
                }
                let isClosed = lock.withLock { () -> Bool in
                    if closed { return true }
                    sentFrames.append(frame)
                    return false
                }
                if isClosed {
                    throw AxonQuicError.streamClosed
                }
            }

            func receive() async throws -> AxonTermFrame {
                enum Next {
                    case frame(AxonTermFrame)
                    case closed
                    case wait
                }
                let next = lock.withLock { () -> Next in
                    if !incomingQueue.isEmpty {
                        return .frame(incomingQueue.removeFirst())
                    }
                    if closed {
                        return .closed
                    }
                    return .wait
                }
                switch next {
                case let .frame(frame):
                    return frame
                case .closed:
                    throw AxonQuicError.streamClosed
                case .wait:
                    return try await withCheckedThrowingContinuation { cont in
                        let immediateClose = lock.withLock { () -> Bool in
                            if closed { return true }
                            waiter = cont
                            return false
                        }
                        if immediateClose {
                            cont.resume(throwing: AxonQuicError.streamClosed)
                        }
                    }
                }
            }

            func close() {
                let (pendingWaiter, pendingRelease) = lock.withLock {
                    () -> (CheckedContinuation<AxonTermFrame, Error>?, CheckedContinuation<Void, Never>?) in
                    closed = true
                    subscribeIsReleased = true
                    let w = waiter
                    waiter = nil
                    let r = subscribeRelease
                    subscribeRelease = nil
                    return (w, r)
                }
                pendingWaiter?.resume(throwing: AxonQuicError.streamClosed)
                pendingRelease?.resume()
            }
        }

        final class GatedBox: @unchecked Sendable {
            private let lock = NSLock()
            var created: [GatedTransport] = []
            func make() -> GatedTransport {
                let idx = lock.withLock { created.count }
                let t = GatedTransport(blockFirstSubscribe: idx == 1)
                lock.withLock { created.append(t) }
                return t
            }
            func all() -> [GatedTransport] {
                lock.withLock { created }
            }
        }

        let box = GatedBox()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let item = makeTestAxonItem(hostID: "alpha", paneID: "p-1", windowID: "w-1")
        let slot = AxonTerminalSlot(
            target: item,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in box.make() }
        )
        try slot.start()
        defer { slot.terminate() }

        func waitForConnections(_ count: Int) async -> [GatedTransport] {
            for _ in 0 ..< 150 {
                let all = box.all()
                if all.count >= count { return all }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return box.all()
        }

        let conns0 = await waitForConnections(1)
        XCTAssertEqual(conns0.count, 1)
        conns0[0].enqueue(AxonTermFrame(
            streamID: 1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: true, leaseGen: 1))
        ))
        try? await Task.sleep(for: .milliseconds(20))

        // Hide the tab and drop conn[0]. conn[1] will block mid-send(.subscribe).
        slot.setVisible(false)
        conns0[0].close()

        let conns1 = await waitForConnections(2)
        XCTAssertEqual(conns1.count, 2)
        await conns1[1].waitForSubscribeEntry()

        // Become visible right while observer subscribe is in flight.
        slot.setVisible(true)
        conns1[1].releaseSubscribe()

        // Expect upgrade to a fresh owner subscribe on conn[2].
        let conns2 = await waitForConnections(3)
        XCTAssertGreaterThanOrEqual(conns2.count, 3, "slot stayed stuck paused as observer instead of upgrading to owner")
        if conns2.count >= 3 {
            var ownerSub = false
            for _ in 0 ..< 100 {
                if conns2[2].sent().contains(where: {
                    if case let .subscribe(sub) = $0.payload { return sub.isOwner }
                    return false
                }) {
                    ownerSub = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(ownerSub, "upgraded connection must subscribe with isOwner: true")
            conns2[2].enqueue(AxonTermFrame(
                streamID: 1,
                payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: true, leaseGen: 2))
            ))
            for _ in 0 ..< 50 {
                if slot.leaseMachine.canSendInteractive { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        XCTAssertFalse(slot.leaseMachine.isPaused)
        XCTAssertTrue(slot.leaseMachine.canSendInteractive)
    }

    @MainActor
    func testSendInputPreservesStrictOrderWithControlFramesAndDiscardsOnDisconnect() async throws {
        final class JitteryTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            private var closed = false
            private var inFlight = 0
            private var peakConcurrent = 0
            private var inputSendCount = 0

            private var blockedInputPayload: Data?
            private var blockEntered: CheckedContinuation<Void, Never>?
            private var blockRelease: CheckedContinuation<Void, Never>?
            private var blockHasEntered = false
            private var blockIsReleased = false

            func setBlockedInput(_ data: Data?) {
                lock.withLock {
                    blockedInputPayload = data
                    blockEntered = nil
                    blockRelease = nil
                    blockHasEntered = false
                    blockIsReleased = false
                }
            }

            func waitForBlockedEntry() async {
                let already = lock.withLock { blockHasEntered }
                if already { return }
                await withCheckedContinuation { cont in
                    let done = lock.withLock { () -> Bool in
                        if blockHasEntered { return true }
                        blockEntered = cont
                        return false
                    }
                    if done { cont.resume() }
                }
            }

            func releaseBlocked() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    blockIsReleased = true
                    let c = blockRelease
                    blockRelease = nil
                    return c
                }
                cont?.resume()
            }

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if closed { return nil }
                    if let w = waiter {
                        waiter = nil
                        return w
                    }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }

            func clearSent() {
                lock.withLock { sentFrames.removeAll() }
            }

            func maxConcurrentSends() -> Int {
                lock.withLock { peakConcurrent }
            }

            func resetConcurrencyCounter() {
                lock.withLock { peakConcurrent = inFlight }
            }

            func connect() async throws {}

            func send(_ frame: AxonTermFrame) async throws {
                let (shouldBlock, delayMs) = lock.withLock { () -> (Bool, UInt64) in
                    inFlight += 1
                    if inFlight > peakConcurrent { peakConcurrent = inFlight }
                    var block = false
                    var delay: UInt64 = 0
                    if case let .input(data) = frame.payload {
                        inputSendCount += 1
                        if let target = blockedInputPayload, data == target {
                            block = true
                        } else if inputSendCount % 5 == 0 {
                            delay = 2
                        }
                    }
                    return (block, delay)
                }
                defer {
                    lock.withLock { inFlight -= 1 }
                }

                if shouldBlock {
                    let entered = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                        blockHasEntered = true
                        let c = blockEntered
                        blockEntered = nil
                        return c
                    }
                    entered?.resume()
                    await withCheckedContinuation { cont in
                        let released = lock.withLock { () -> Bool in
                            if blockIsReleased { return true }
                            blockRelease = cont
                            return false
                        }
                        if released { cont.resume() }
                    }
                } else if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                } else {
                    await Task.yield()
                }

                let isClosed = lock.withLock { () -> Bool in
                    if closed { return true }
                    sentFrames.append(frame)
                    return false
                }
                if isClosed {
                    throw AxonQuicError.streamClosed
                }
            }

            func receive() async throws -> AxonTermFrame {
                enum Next {
                    case frame(AxonTermFrame)
                    case closed
                    case wait
                }
                let next = lock.withLock { () -> Next in
                    if !incomingQueue.isEmpty {
                        return .frame(incomingQueue.removeFirst())
                    }
                    if closed { return .closed }
                    return .wait
                }
                switch next {
                case let .frame(frame):
                    return frame
                case .closed:
                    throw AxonQuicError.streamClosed
                case .wait:
                    return try await withCheckedThrowingContinuation { cont in
                        let immediateClose = lock.withLock { () -> Bool in
                            if closed { return true }
                            waiter = cont
                            return false
                        }
                        if immediateClose {
                            cont.resume(throwing: AxonQuicError.streamClosed)
                        }
                    }
                }
            }

            func close() {
                let (pendingWaiter, pendingRelease) = lock.withLock {
                    () -> (CheckedContinuation<AxonTermFrame, Error>?, CheckedContinuation<Void, Never>?) in
                    closed = true
                    blockIsReleased = true
                    let w = waiter
                    waiter = nil
                    let r = blockRelease
                    blockRelease = nil
                    return (w, r)
                }
                pendingWaiter?.resume(throwing: AxonQuicError.streamClosed)
                pendingRelease?.resume()
            }
        }

        final class TransportBox: @unchecked Sendable {
            private let lock = NSLock()
            var created: [JitteryTransport] = []
            func make() -> JitteryTransport {
                let t = JitteryTransport()
                lock.withLock { created.append(t) }
                return t
            }
            func all() -> [JitteryTransport] {
                lock.withLock { created }
            }
        }

        let box = TransportBox()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let paneA = makeTestAxonItem(hostID: "alpha", paneID: "p-1", windowID: "w-1")
        let paneB = makeTestAxonItem(hostID: "alpha", paneID: "p-2", windowID: "w-2")
        let slot = AxonTerminalSlot(
            target: paneA,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in box.make() }
        )
        slot.updateViewportSizeForTesting(columns: 80, rows: 24)
        try slot.start()
        slot.setVisible(true)
        defer { slot.terminate() }

        func waitForConnections(_ count: Int) async -> [JitteryTransport] {
            for _ in 0 ..< 200 {
                let all = box.all()
                if all.count >= count { return all }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return box.all()
        }

        func waitForSubscribe(_ transport: JitteryTransport, after index: Int = 0) async -> UInt32 {
            for _ in 0 ..< 200 {
                let frames = transport.sent()
                if frames.count > index {
                    for f in frames[index...] {
                        if case .subscribe = f.payload { return f.streamID }
                    }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return 0
        }

        func waitForInputs(_ transport: JitteryTransport, count: Int) async -> [AxonTermFrame] {
            for _ in 0 ..< 400 {
                let frames = transport.sent()
                let inputs = frames.filter {
                    if case .input = $0.payload { return true }
                    return false
                }
                if inputs.count >= count { return frames }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return transport.sent()
        }

        func inputStrings(_ frames: [AxonTermFrame]) -> [String] {
            frames.compactMap { frame in
                if case let .input(data) = frame.payload {
                    return String(data: data, encoding: .utf8)
                }
                return nil
            }
        }

        let conns0 = await waitForConnections(1)
        XCTAssertEqual(conns0.count, 1)
        let conn0 = conns0[0]
        let s1 = await waitForSubscribe(conn0)
        XCTAssertGreaterThan(s1, 0)
        conn0.enqueue(AxonTermFrame(
            streamID: s1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: paneA.key, leaseGranted: true, leaseGen: 1))
        ))
        for _ in 0 ..< 50 {
            if slot.leaseMachine.canSendInteractive { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(slot.leaseMachine.canSendInteractive)
        // As from the real one. No size is sent before it.
        conn0.enqueue(AxonTermFrame(streamID: s1, payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: Data())))
        // Wait for initial resize from lease grant to flush, then clear for Sub-test A.
        try? await Task.sleep(for: .milliseconds(50))
        conn0.clearSent()
        conn0.resetConcurrencyCounter()

        // Sub-test A: 300 ordered chunks interleaved with resize, pause, and resume.
        for i in 0 ..< 100 {
            slot.sendInput(Data(String(format: "%03d", i).utf8))
        }
        slot.updateViewportSizeForTesting(columns: 120, rows: 40)
        slot.syncViewportToServerIfNeeded(immediate: true)
        for i in 100 ..< 200 {
            slot.sendInput(Data(String(format: "%03d", i).utf8))
        }
        await slot.pauseStream()
        await slot.resumeStream()
        conn0.enqueue(AxonTermFrame(
            streamID: s1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: paneA.key, leaseGranted: true, leaseGen: 2))
        ))
        for _ in 0 ..< 50 {
            if slot.leaseMachine.canSendInteractive { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        for i in 200 ..< 300 {
            slot.sendInput(Data(String(format: "%03d", i).utf8))
        }

        let framesA = await waitForInputs(conn0, count: 300)
        XCTAssertEqual(conn0.maxConcurrentSends(), 1, "expected strictly single sender")
        let expectedA = (0 ..< 300).map { String(format: "%03d", $0) }
        XCTAssertEqual(inputStrings(framesA), expectedA, "input frames reordered")

        let idx099 = framesA.firstIndex(where: { if case .input(Data("099".utf8)) = $0.payload { return true }; return false })
        let idx100 = framesA.firstIndex(where: { if case .input(Data("100".utf8)) = $0.payload { return true }; return false })
        let idxResize = framesA.firstIndex(where: {
            if case .resize(cols: 120, rows: 40) = $0.payload { return true }
            return false
        })
        let idx199 = framesA.firstIndex(where: { if case .input(Data("199".utf8)) = $0.payload { return true }; return false })
        let idxPause = framesA.firstIndex(where: { if case .pause = $0.payload { return true }; return false })
        let idxResume = framesA.firstIndex(where: { if case .resume = $0.payload { return true }; return false })
        let idx200 = framesA.firstIndex(where: { if case .input(Data("200".utf8)) = $0.payload { return true }; return false })
        XCTAssertNotNil(idxResize)
        XCTAssertNotNil(idxPause)
        XCTAssertNotNil(idxResume)
        if let i99 = idx099, let iRsz = idxResize, let i100 = idx100 {
            XCTAssertLessThan(i99, iRsz)
            XCTAssertLessThan(iRsz, i100)
        }
        if let i199 = idx199, let iP = idxPause, let iR = idxResume, let i200 = idx200 {
            XCTAssertLessThan(i199, iP)
            XCTAssertLessThan(iP, iR)
            XCTAssertLessThan(iR, i200)
        }

        // Repeat 5 consecutive rounds of 100 rapid small chunks.
        for round in 0 ..< 5 {
            conn0.clearSent()
            conn0.resetConcurrencyCounter()
            let expectedRound = (0 ..< 100).map { "r\(round)-\($0)" }
            for chunk in expectedRound {
                slot.sendInput(Data(chunk.utf8))
            }
            let roundFrames = await waitForInputs(conn0, count: 100)
            XCTAssertEqual(conn0.maxConcurrentSends(), 1, "round \(round) had concurrent sends")
            XCTAssertEqual(inputStrings(roundFrames), expectedRound, "round \(round) reordered")
        }

        // Sub-test B: discard unsent input on disconnect / epoch bump.
        conn0.clearSent()
        conn0.setBlockedInput(Data("block-0".utf8))
        slot.sendInput(Data("block-0".utf8))
        for i in 1 ... 50 {
            slot.sendInput(Data("drop-\(i)".utf8))
        }
        await conn0.waitForBlockedEntry()
        conn0.close()
        conn0.releaseBlocked()

        let conns1 = await waitForConnections(2)
        XCTAssertEqual(conns1.count, 2)
        let conn1 = conns1[1]
        let s2 = await waitForSubscribe(conn1)
        XCTAssertGreaterThan(s2, 0)
        conn1.enqueue(AxonTermFrame(
            streamID: s2,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: paneA.key, leaseGranted: true, leaseGen: 3))
        ))
        for _ in 0 ..< 50 {
            if slot.leaseMachine.canSendInteractive { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        slot.sendInput(Data("fresh".utf8))
        var gotFresh = false
        for _ in 0 ..< 100 {
            if inputStrings(conn1.sent()).contains("fresh") {
                gotFresh = true
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(gotFresh)
        let conn0Dropped = inputStrings(conn0.sent()).filter { $0.hasPrefix("drop-") }
        let conn1Dropped = inputStrings(conn1.sent()).filter { $0.hasPrefix("drop-") }
        XCTAssertTrue(conn0Dropped.isEmpty, "unsent inputs leaked onto closed conn0: \(conn0Dropped)")
        XCTAssertTrue(conn1Dropped.isEmpty, "stale inputs replayed onto new conn1: \(conn1Dropped)")

        // Sub-test C: discard unsent input on switchTarget over the same connection.
        conn1.clearSent()
        conn1.resetConcurrencyCounter()
        conn1.setBlockedInput(Data("old-0".utf8))
        slot.sendInput(Data("old-0".utf8))
        for i in 1 ... 20 {
            slot.sendInput(Data("old-\(i)".utf8))
        }
        await conn1.waitForBlockedEntry()
        let switchTask = Task { @MainActor in
            await slot.switchTarget(to: paneB)
        }
        try? await Task.sleep(for: .milliseconds(30))
        conn1.releaseBlocked()
        await switchTask.value
        let framesC = conn1.sent()
        let oldLeaked = inputStrings(framesC).filter { $0.hasPrefix("old-") && $0 != "old-0" }
        XCTAssertTrue(oldLeaked.isEmpty, "unsent inputs leaked after switchTarget: \(oldLeaked)")
        let unsubIdx = framesC.firstIndex(where: {
            if case .unsubscribe = $0.payload { return $0.streamID == s2 }
            return false
        })
        let subBIdx = framesC.firstIndex(where: {
            if case let .subscribe(sub) = $0.payload { return sub.paneKey == paneB.key }
            return false
        })
        XCTAssertNotNil(unsubIdx)
        XCTAssertNotNil(subBIdx)
        if let u = unsubIdx, let b = subBIdx {
            XCTAssertLessThan(u, b, "unsubscribe must precede subscribe on pane switch")
        }
        XCTAssertEqual(conn1.maxConcurrentSends(), 1)
    }

    @MainActor
    func testClipboardConfirmationAllowsOrCancelsMultiLinePasteAndDeniesOSC52() async throws {
        // 1. All 4 terminal slot types must conform to TerminalSurfaceClipboardConfirmationDelegate.
        func requireConformance<T: TerminalSurfaceClipboardConfirmationDelegate>(_: T.Type) {}
        requireConformance(AxonTerminalSlot.self)
        requireConformance(TmuxCCSlot.self)
        requireConformance(TmuxTerminalSlot.self)
        requireConformance(LocalTerminalSlot.self)

        // 2. Bilingual prompt and preview truncation.
        let prevLang = L10n.shared.language
        defer {
            L10n.shared.language = prevLang
            NekoxClipboardConfirmation.pastePresenterForTesting = nil
        }
        L10n.shared.language = .zhHans
        let zhPrompt = NekoxClipboardConfirmation.localizedPastePrompt(for: "line1\nline2")
        XCTAssertTrue(zhPrompt.title.contains("粘贴"))
        XCTAssertEqual(zhPrompt.pasteButtonTitle, "粘贴")
        XCTAssertEqual(zhPrompt.cancelButtonTitle, "取消")
        XCTAssertEqual(zhPrompt.preview, "line1\nline2")
        let zhTruncated = NekoxClipboardConfirmation.formattedPreview(String(repeating: "a", count: 25), maxChars: 10)
        XCTAssertTrue(zhTruncated.hasPrefix("aaaaaaaaaa"))
        XCTAssertTrue(zhTruncated.contains("15"))
        XCTAssertTrue(zhTruncated.contains("省略"))

        L10n.shared.language = .en
        let enPrompt = NekoxClipboardConfirmation.localizedPastePrompt(for: "line1\nline2")
        XCTAssertTrue(enPrompt.title.contains("Paste"))
        XCTAssertEqual(enPrompt.pasteButtonTitle, "Paste")
        XCTAssertEqual(enPrompt.cancelButtonTitle, "Cancel")
        let enTruncated = NekoxClipboardConfirmation.formattedPreview(String(repeating: "b", count: 25), maxChars: 10)
        XCTAssertTrue(enTruncated.hasPrefix("bbbbbbbbbb"))
        XCTAssertTrue(enTruncated.contains("15"))
        XCTAssertTrue(enTruncated.contains("omitted"))

        // 3. Drive real AxonTerminalSlot paste confirmation without touching system clipboard.
        final class RecordingTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if let w = waiter {
                        waiter = nil
                        return w
                    }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func inputBytes() -> Data {
                lock.withLock {
                    var out = Data()
                    for f in sentFrames {
                        if case let .input(d) = f.payload { out.append(d) }
                    }
                    return out
                }
            }

            func clearSent() {
                lock.withLock { sentFrames.removeAll() }
            }

            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }

            func connect() async throws {}
            func send(_ frame: AxonTermFrame) async throws {
                lock.withLock { sentFrames.append(frame) }
            }
            func receive() async throws -> AxonTermFrame {
                if let next = lock.withLock({ incomingQueue.isEmpty ? nil : incomingQueue.removeFirst() }) {
                    return next
                }
                return try await withCheckedThrowingContinuation { cont in
                    lock.withLock { waiter = cont }
                }
            }
            func close() {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    let w = waiter
                    waiter = nil
                    return w
                }
                pending?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        let recording = RecordingTransport()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let item = makeTestAxonItem(hostID: "alpha", paneID: "p-1", windowID: "w-1")
        let slot = AxonTerminalSlot(
            target: item,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in recording }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = slot.terminalView
        window.makeFirstResponder(slot.terminalView)
        slot.setVisible(true)
        defer {
            slot.setVisible(false)
            window.contentView = nil
            slot.terminate()
        }

        try slot.start()
        var streamID: UInt32 = 0
        for _ in 0 ..< 100 {
            if let sub = recording.sent().first(where: {
                if case .subscribe = $0.payload { return true }
                return false
            }) {
                streamID = sub.streamID
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(streamID, 0)
        recording.enqueue(AxonTermFrame(
            streamID: streamID,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, leaseGranted: true, leaseGen: 1))
        ))
        for _ in 0 ..< 50 {
            if slot.leaseMachine.canSendInteractive { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // Wait for Ghostty VT ready using DA probe.
        func syncDA() async throws {
            let before = recording.inputBytes().count
            recording.enqueue(AxonTermFrame(streamID: streamID, payload: .output(Data("\u{1B}[c".utf8))))
            for _ in 0 ..< 150 {
                let bytes = recording.inputBytes()
                if bytes.count > before, bytes.subdata(in: before ..< bytes.count).range(of: Data("\u{1B}[?".utf8)) != nil {
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("timed out waiting for Ghostty DA reply")
        }

        try await syncDA()
        var promptedContents: [String] = []
        var nextAllow = true
        NekoxClipboardConfirmation.pastePresenterForTesting = { contents, _, completion in
            promptedContents.append(contents)
            completion(nextAllow)
        }

        // Multi-line paste allowed -> sends CR-converted text.
        recording.clearSent()
        nextAllow = true
        XCTAssertTrue(slot.terminalView.pasteWithProtection(text: "echo 1\necho 2\n"))
        for _ in 0 ..< 100 {
            if recording.inputBytes() == Data("echo 1\recho 2\r".utf8) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(promptedContents, ["echo 1\necho 2\n"])
        XCTAssertEqual(recording.inputBytes(), Data("echo 1\recho 2\r".utf8))

        // Multi-line paste denied -> sends 0 bytes.
        recording.clearSent()
        promptedContents.removeAll()
        nextAllow = false
        XCTAssertTrue(slot.terminalView.pasteWithProtection(text: "echo 1\necho 2\n"))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(promptedContents, ["echo 1\necho 2\n"])
        XCTAssertEqual(recording.inputBytes(), Data())

        // Safe single-line paste bypasses confirmation.
        recording.clearSent()
        promptedContents.removeAll()
        XCTAssertTrue(slot.terminalView.pasteWithProtection(text: "echo ok"))
        for _ in 0 ..< 100 {
            if recording.inputBytes() == Data("echo ok".utf8) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(promptedContents.isEmpty)
        XCTAssertEqual(recording.inputBytes(), Data("echo ok".utf8))

        // OSC 52 read & write must NEVER invoke paste presenter and read must return no clipboard payload.
        recording.clearSent()
        promptedContents.removeAll()
        recording.enqueue(AxonTermFrame(streamID: streamID, payload: .output(Data("\u{1B}]52;c;?\u{07}\u{1B}]52;c;aGVsbG8=\u{07}".utf8))))
        let beforeOSC = recording.inputBytes().count
        try await syncDA()
        XCTAssertTrue(promptedContents.isEmpty, "OSC 52 must never trigger paste confirmation dialog")
        let oscSlice = recording.inputBytes().subdata(in: beforeOSC ..< recording.inputBytes().count)
        let osc52PayloadCount: Int = {
            let marker = Data("\u{1B}]52;c;".utf8)
            guard let start = oscSlice.range(of: marker)?.upperBound else { return -1 }
            let rest = oscSlice.subdata(in: start ..< oscSlice.count)
            if let bel = rest.firstIndex(of: 0x07) { return bel }
            if let st = rest.range(of: Data([0x1B, 0x5C]))?.lowerBound { return st }
            return rest.count
        }()
        XCTAssertTrue(osc52PayloadCount <= 0, "OSC 52 read must remain denied (got payload length \(osc52PayloadCount))")
    }

    func testOptimisticSpawnSkipsInsertWhenPaneExitedArrivedFirst() throws {
        var projector = AxonTopologyProjector()
        let t0 = Date(timeIntervalSince1970: 5_000)
        projector.replace(with: AxonTopologyResponse(
            latestSeq: 1,
            hosts: [AxonHostSummary(id: "mac", label: "mac", online: true, snapshotComplete: true)],
            sessions: [AxonSessionSummary(hostId: "mac", sessionId: "s-1", name: "default", windowCount: 1)],
            windows: [AxonWindowSummary(
                hostId: "mac",
                sessionId: "s-1",
                windowId: "w-1",
                windowIndex: 0,
                windowName: "win1",
                splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
                paneRects: [],
                activePaneId: "p-1"
            )],
            panes: [AxonPaneSummary(
                key: "mac:p-1",
                paneId: "p-1",
                session: "default",
                windowId: "w-1",
                windowIndex: 0,
                windowName: "win1"
            )]
        ), now: t0)

        let winEventJSON = """
        {"seq":2,"type":"pane.exited","ts":"2026-12-24T00:00:00Z","payload":{"paneKey":"mac:p-fast","exitCode":0,"reason":"eof"}}
        """
        projector.apply(try JSONDecoder().decode(AxonEventEnvelope.self, from: Data(winEventJSON.utf8)), now: t0)
        let insertedWin = projector.insertSpawnedWindowLocal(
            hostID: "mac",
            sessionID: "s-1",
            sessionName: "default",
            windowName: "fast",
            cwd: "/tmp",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-fast", instanceId: "inst-fast", sessionId: "s-1", windowId: "w-fast"),
            now: t0
        )
        XCTAssertNil(insertedWin)
        XCTAssertNil(projector.panesByKey["mac:p-fast"], "already-exited window must not be reinserted")
        XCTAssertNil(projector.windowsByKey["mac:w-fast"], "window summary for already-exited window must not be created")
        XCTAssertEqual(projector.sessionsByKey["mac:default"]?.windowCount, 1)

        let splitEventJSON = """
        {"seq":3,"type":"pane.exited","ts":"2026-12-24T00:00:01Z","payload":{"paneKey":"mac:p-split-fast","exitCode":0,"reason":"eof"}}
        """
        projector.apply(try JSONDecoder().decode(AxonEventEnvelope.self, from: Data(splitEventJSON.utf8)), now: t0)
        let insertedSplit = projector.insertSpawnedSplitLocal(
            sourcePaneKey: "mac:p-1",
            axis: .horizontal,
            cwd: "/tmp",
            spawned: AxonSpawnedPaneResponse(paneKey: "mac:p-split-fast", instanceId: "inst-sf", sessionId: "s-1", windowId: "w-1"),
            now: t0
        )
        XCTAssertNil(insertedSplit)
        XCTAssertNil(projector.panesByKey["mac:p-split-fast"], "already-exited split pane must not be reinserted")
        XCTAssertEqual(projector.windowsByKey["mac:w-1"]?.splitTree.paneIDs, ["p-1"])
    }

    @MainActor
    func testSwitchTargetReentrancyDropsStaleSubscriptionAndKeepsLatestTarget() async throws {
        final class GatedSwitchTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var sentFrames: [AxonTermFrame] = []
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            private var closed = false
            private var blockFirstUnsubscribe = true
            private var unsubEntered: CheckedContinuation<Void, Never>?
            private var unsubRelease: CheckedContinuation<Void, Never>?
            private var unsubHasEntered = false
            private var unsubReleased = false

            func waitForUnsubEntry() async {
                if lock.withLock({ unsubHasEntered }) { return }
                await withCheckedContinuation { cont in
                    let done = lock.withLock { () -> Bool in
                        if unsubHasEntered { return true }
                        unsubEntered = cont
                        return false
                    }
                    if done { cont.resume() }
                }
            }

            func releaseUnsub() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    unsubReleased = true
                    let c = unsubRelease
                    unsubRelease = nil
                    return c
                }
                cont?.resume()
            }

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if closed { return nil }
                    if let w = waiter { waiter = nil; return w }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func sent() -> [AxonTermFrame] { lock.withLock { sentFrames } }
            func connect() async throws {}

            func send(_ frame: AxonTermFrame) async throws {
                let shouldBlock = lock.withLock { () -> Bool in
                    if blockFirstUnsubscribe, case .unsubscribe = frame.payload {
                        blockFirstUnsubscribe = false
                        return true
                    }
                    return false
                }
                if shouldBlock {
                    let e = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                        unsubHasEntered = true
                        let c = unsubEntered
                        unsubEntered = nil
                        return c
                    }
                    e?.resume()
                    await withCheckedContinuation { cont in
                        let released = lock.withLock { () -> Bool in
                            if unsubReleased { return true }
                            unsubRelease = cont
                            return false
                        }
                        if released { cont.resume() }
                    }
                }
                let isClosed = lock.withLock { () -> Bool in
                    if closed { return true }
                    sentFrames.append(frame)
                    return false
                }
                if isClosed { throw AxonQuicError.streamClosed }
            }

            func receive() async throws -> AxonTermFrame {
                enum Next { case frame(AxonTermFrame), closed, wait }
                let next = lock.withLock { () -> Next in
                    if !incomingQueue.isEmpty { return .frame(incomingQueue.removeFirst()) }
                    return closed ? .closed : .wait
                }
                switch next {
                case let .frame(f): return f
                case .closed: throw AxonQuicError.streamClosed
                case .wait:
                    return try await withCheckedThrowingContinuation { cont in
                        let imm = lock.withLock { () -> Bool in
                            if closed { return true }
                            waiter = cont
                            return false
                        }
                        if imm { cont.resume(throwing: AxonQuicError.streamClosed) }
                    }
                }
            }

            func close() {
                let (w, r) = lock.withLock { () -> (CheckedContinuation<AxonTermFrame, Error>?, CheckedContinuation<Void, Never>?) in
                    closed = true
                    unsubReleased = true
                    let ww = waiter; waiter = nil
                    let rr = unsubRelease; unsubRelease = nil
                    return (ww, rr)
                }
                w?.resume(throwing: AxonQuicError.streamClosed)
                r?.resume()
            }
        }

        let transport = GatedSwitchTransport()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let paneA = makeTestAxonItem(hostID: "alpha", paneID: "p-a", windowID: "w-a")
        let paneX = makeTestAxonItem(hostID: "alpha", paneID: "p-x", windowID: "w-x")
        let paneY = makeTestAxonItem(hostID: "alpha", paneID: "p-y", windowID: "w-y")
        let slot = AxonTerminalSlot(
            target: paneA,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in transport }
        )
        try slot.start()
        defer { slot.terminate() }

        for _ in 0 ..< 100 {
            if transport.sent().contains(where: { if case .subscribe = $0.payload { return true }; return false }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        transport.enqueue(AxonTermFrame(
            streamID: 1,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: paneA.key, leaseGranted: true, leaseGen: 1))
        ))
        for _ in 0 ..< 50 {
            if slot.leaseMachine.canSendInteractive { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        // First switch to X blocks inside unsubscribe; second switch to Y runs concurrently.
        let tX = Task { @MainActor in await slot.switchTarget(to: paneX) }
        await transport.waitForUnsubEntry()
        let tY = Task { @MainActor in await slot.switchTarget(to: paneY) }
        try? await Task.sleep(for: .milliseconds(30))
        transport.releaseUnsub()
        await tX.value
        await tY.value

        let subs = transport.sent().compactMap { frame -> String? in
            if case let .subscribe(sub) = frame.payload { return sub.paneKey }
            return nil
        }
        XCTAssertEqual(subs.last, paneY.key, "latest switch target Y must be the active subscription, got: \(subs)")
        XCTAssertFalse(subs.contains(paneX.key), "superseded switch target X must never be subscribed, got: \(subs)")
        XCTAssertEqual(slot.target.key, paneY.key)
    }

    @MainActor
    func testAxonSlotReconnectsOnStreamReconnectingAndTransientErrorAndExitsOnPaneNotFound() async throws {
        final class ScriptedTransport: AxonTermTransport, @unchecked Sendable {
            let id: Int
            private let lock = NSLock()
            private var incomingQueue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            private var sentFrames: [AxonTermFrame] = []
            private var closed = false
            private let onSubscribe: @Sendable (Int, AxonTermFrame, ScriptedTransport) -> Void

            init(id: Int, onSubscribe: @escaping @Sendable (Int, AxonTermFrame, ScriptedTransport) -> Void) {
                self.id = id
                self.onSubscribe = onSubscribe
            }

            func enqueue(_ frame: AxonTermFrame) {
                let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if closed { return nil }
                    if let w = waiter { waiter = nil; return w }
                    incomingQueue.append(frame)
                    return nil
                }
                pending?.resume(returning: frame)
            }

            func isClosed() -> Bool { lock.withLock { closed } }
            func sent() -> [AxonTermFrame] { lock.withLock { sentFrames } }
            func connect() async throws {}

            func send(_ frame: AxonTermFrame) async throws {
                let isClosed = lock.withLock { () -> Bool in
                    if closed { return true }
                    sentFrames.append(frame)
                    return false
                }
                if isClosed { throw AxonQuicError.streamClosed }
                if case .subscribe = frame.payload {
                    onSubscribe(id, frame, self)
                }
            }

            func receive() async throws -> AxonTermFrame {
                enum Next { case frame(AxonTermFrame), closed, wait }
                let next = lock.withLock { () -> Next in
                    if !incomingQueue.isEmpty { return .frame(incomingQueue.removeFirst()) }
                    return closed ? .closed : .wait
                }
                switch next {
                case let .frame(f): return f
                case .closed: throw AxonQuicError.streamClosed
                case .wait:
                    return try await withCheckedThrowingContinuation { cont in
                        let imm = lock.withLock { () -> Bool in
                            if closed { return true }
                            waiter = cont
                            return false
                        }
                        if imm { cont.resume(throwing: AxonQuicError.streamClosed) }
                    }
                }
            }

            func close() {
                let w = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    closed = true
                    let ww = waiter
                    waiter = nil
                    return ww
                }
                w?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            var exitCount = 0
            var lastExitCode: Int32?
            func nextID() -> Int { lock.withLock { count += 1; return count } }
            func currentCount() -> Int { lock.withLock { count } }
            func recordExit(_ code: Int32) { lock.withLock { exitCount += 1; lastExitCode = code } }
            func exits() -> (Int, Int32?) { lock.withLock { (exitCount, lastExitCode) } }
        }

        let box = Box()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let pane = makeTestAxonItem(hostID: "alpha", paneID: "p-rec", windowID: "w-rec")
        let slot = AxonTerminalSlot(
            target: pane,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-axon.sock"),
            transportFactory: { _ in
                let id = box.nextID()
                return ScriptedTransport(id: id) { connID, frame, tr in
                    tr.enqueue(AxonTermFrame(
                        streamID: frame.streamID,
                        payload: .streamState(AxonStreamState(state: .connected, paneKey: pane.key, leaseGranted: true, leaseGen: UInt64(connID)))
                    ))
                    switch connID {
                    case 1:
                        // Case 1: open stream receives .streamState(.reconnecting) -> must reconnect to conn 2.
                        tr.enqueue(AxonTermFrame(
                            streamID: frame.streamID,
                            payload: .streamState(AxonStreamState(state: .reconnecting, paneKey: pane.key, leaseGranted: false, leaseGen: nil))
                        ))
                    case 2:
                        // Case 2: transient .error(stream_unavailable) -> must reconnect to conn 3.
                        tr.enqueue(AxonTermFrame(
                            streamID: frame.streamID,
                            payload: .error(AxonStreamError(code: "stream_unavailable", message: "temp"))
                        ))
                    case 3:
                        // Case 3: fatal .error(pane_not_found) -> must fire onExit without reconnecting.
                        tr.enqueue(AxonTermFrame(
                            streamID: frame.streamID,
                            payload: .error(AxonStreamError(code: "pane_not_found", message: "gone"))
                        ))
                    default:
                        break
                    }
                }
            }
        )
        slot.onExit = { code in box.recordExit(code) }
        try slot.start()
        defer { slot.terminate() }

        for _ in 0 ..< 200 {
            if box.exits().0 >= 1 && box.currentCount() >= 3 { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(box.currentCount(), 3, "expected exactly 3 connections (reconnecting -> transient error -> pane_not_found)")
        XCTAssertEqual(box.exits().0, 1, "expected pane_not_found to invoke onExit once")
        XCTAssertEqual(box.exits().1, 0)
        XCTAssertEqual(slot.leaseMachine.streamStatus, .exited)
    }

    func testPreferQuicFallsBackPromptlyWhenQuicConnectIgnoresCancellation() async throws {
        final class HangingQuicTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var closedFlag = false
            private var leakedCont: CheckedContinuation<Void, Error>?
            var isClosed: Bool { lock.withLock { closedFlag } }

            func connect() async throws {
                // Intentionally ignores task cancellation and never resumes until test cleanup.
                try await withCheckedThrowingContinuation { cont in
                    let alreadyClosed = lock.withLock { () -> Bool in
                        if closedFlag { return true }
                        leakedCont = cont
                        return false
                    }
                    if alreadyClosed { cont.resume(throwing: AxonQuicError.streamClosed) }
                }
            }
            func send(_: AxonTermFrame) async throws {}
            func receive() async throws -> AxonTermFrame { throw AxonQuicError.streamClosed }
            func close() {
                let c = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                    closedFlag = true
                    let prev = leakedCont
                    leakedCont = nil
                    return prev
                }
                c?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        final class FastWSTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var didConnect = false
            var connected: Bool { lock.withLock { didConnect } }
            func connect() async throws { lock.withLock { didConnect = true } }
            func send(_: AxonTermFrame) async throws {}
            func receive() async throws -> AxonTermFrame { throw AxonQuicError.streamClosed }
            func close() {}
        }

        let hangingQuic = HangingQuicTransport()
        let fastWS = FastWSTransport()
        let racing = AxonPreferQuicTermTransport(
            dialTimeoutMs: 80,
            quicFactory: { hangingQuic },
            fallbackFactory: { fastWS }
        )

        let start = ContinuousClock.now
        try await racing.connect()
        let elapsed = start.duration(to: .now)
        defer { racing.close() }

        XCTAssertFalse(racing.isUsingQuic)
        XCTAssertTrue(hangingQuic.isClosed, "timed-out QUIC transport must be closed immediately")
        XCTAssertTrue(fastWS.connected, "fallback WSS transport must connect on timeout")
        XCTAssertLessThan(elapsed, .milliseconds(500), "fallback must not wait for uncancellable QUIC connect, took \(elapsed)")
    }

    @MainActor
    func testAxonSlotUpdateEndpointReconnectsOnNewEndpoint() async throws {
        final class EndpointRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var endpoints: [AxonEndpoint] = []
            func record(_ ep: AxonEndpoint) { lock.withLock { endpoints.append(ep) } }
            func all() -> [AxonEndpoint] { lock.withLock { endpoints } }
        }
        final class IdleTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var closed = false
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            func connect() async throws {}
            func send(_: AxonTermFrame) async throws {}
            func receive() async throws -> AxonTermFrame {
                try await withCheckedThrowingContinuation { cont in
                    let imm = lock.withLock { () -> Bool in
                        if closed { return true }
                        waiter = cont
                        return false
                    }
                    if imm { cont.resume(throwing: AxonQuicError.streamClosed) }
                }
            }
            func close() {
                let w = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    closed = true
                    let prev = waiter; waiter = nil; return prev
                }
                w?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        let recorder = EndpointRecorder()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let ep1 = AxonEndpoint.unixSocket(path: "/tmp/axon-ep-1.sock")
        let ep2 = AxonEndpoint.unixSocket(path: "/tmp/axon-ep-2.sock")
        let pane = makeTestAxonItem(hostID: "alpha", paneID: "p-ep", windowID: "w-ep")
        let slot = AxonTerminalSlot(
            target: pane,
            controller: controller,
            endpoint: ep1,
            transportFactory: { ep in
                recorder.record(ep)
                return IdleTransport()
            }
        )
        try slot.start()
        defer { slot.terminate() }

        for _ in 0 ..< 50 {
            if recorder.all().contains(ep1) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(recorder.all().first, ep1)
        XCTAssertEqual(slot.endpoint, ep1)

        slot.updateEndpoint(ep2)
        for _ in 0 ..< 50 {
            if recorder.all().contains(ep2) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(slot.endpoint, ep2)
        XCTAssertEqual(recorder.all().last, ep2)
    }

    func testPerformUnixHTTPTimesOutOnSilentPeer() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nx-uds-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sockPath = dir.appendingPathComponent("s").path
        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        defer { Darwin.close(listenFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0 ..< bytes.count { raw[i] = bytes[i] }
            raw[bytes.count] = 0
        }
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)
        XCTAssertEqual(Darwin.listen(listenFD, 1), 0)

        let serverQueue = DispatchQueue(label: "test.silent.uds")
        var acceptedFD: Int32 = -1
        serverQueue.async {
            acceptedFD = Darwin.accept(listenFD, nil, nil)
        }
        defer {
            if acceptedFD >= 0 { Darwin.close(acceptedFD) }
        }

        let start = ContinuousClock.now
        XCTAssertThrowsError(
            try AxonRawFD.performUnixHTTP(
                socketPath: sockPath,
                method: "GET",
                pathAndQuery: "/v1/topology",
                timeoutSeconds: 0.25
            )
        ) { error in
            guard case AxonTransportError.timeout = error else {
                XCTFail("expected AxonTransportError.timeout, got \(error)")
                return
            }
        }
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .seconds(2))
    }

    // R5: non-polling Unix HTTP calls (like /v1/search) must allow >5s while polling (/v1/topology) times out at ~5s.
    func testUnixControlClientAllowsSlowSearchBeyondFiveSecondsWhilePollingTimesOut() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nx-r5-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sockPath = dir.appendingPathComponent("s").path
        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0 ..< bytes.count { raw[i] = bytes[i] }
            raw[bytes.count] = 0
        }
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)
        XCTAssertEqual(Darwin.listen(listenFD, 4), 0)

        final class ServerFlag: @unchecked Sendable {
            private let lock = NSLock()
            var stopped = false
            func stop() { lock.withLock { stopped = true } }
            func isStopped() -> Bool { lock.withLock { stopped } }
        }
        let flag = ServerFlag()
        let serverThread = DispatchQueue(label: "test.r5.uds", attributes: .concurrent)
        serverThread.async {
            while !flag.isStopped() {
                let cfd = Darwin.accept(listenFD, nil, nil)
                if cfd < 0 { break }
                serverThread.async {
                    defer { Darwin.close(cfd) }
                    var buf = [UInt8](repeating: 0, count: 4096)
                    let n = Darwin.recv(cfd, &buf, buf.count, 0)
                    guard n > 0 else { return }
                    let req = String(decoding: buf[0 ..< n], as: UTF8.self)
                    if req.contains("GET /v1/search") {
                        Thread.sleep(forTimeInterval: 5.25)
                        let body = "{\"query\":\"hi\",\"hits\":[],\"truncated\":false,\"hosts\":[]}"
                        let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                        resp.withCString { ptr in
                            _ = Darwin.send(cfd, ptr, strlen(ptr), 0)
                        }
                    } else if req.contains("GET /v1/topology") {
                        Thread.sleep(forTimeInterval: 8.0)
                    }
                }
            }
        }
        defer {
            flag.stop()
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }

        let client = AxonControlClient(endpoint: .unixSocket(path: sockPath))
        let searchResp = try await client.search(AxonSearchQuery(q: "hi"))
        XCTAssertEqual(searchResp.query, "hi")

        let pollStart = ContinuousClock.now
        do {
            _ = try await client.fetchTopology()
            XCTFail("expected fetchTopology to time out around 5s")
        } catch let err as AxonTransportError {
            guard case .timeout = err else {
                XCTFail("expected AxonTransportError.timeout, got \(err)")
                return
            }
        }
        XCTAssertLessThan(pollStart.duration(to: .now), .seconds(7))
    }

    // R6: backoff must NOT reset to 250ms until .connected or .hydrateSnapshot is received.
    @MainActor
    func testAxonSlotBacksOffWhenServerRepliesReconnectingAndResetsAfterConnected() async throws {
        final class TimingBox: @unchecked Sendable {
            private let lock = NSLock()
            var connectTimes: [ContinuousClock.Instant] = []
            var count = 0
            func recordConnect() -> Int {
                lock.withLock {
                    connectTimes.append(.now)
                    count += 1
                    return count
                }
            }
            func times() -> [ContinuousClock.Instant] {
                lock.withLock { connectTimes }
            }
        }

        final class ReconnectingStub: AxonTermTransport, @unchecked Sendable {
            let attempt: Int
            private let lock = NSLock()
            private var queue: [AxonTermFrame] = []
            private var waiter: CheckedContinuation<AxonTermFrame, Error>?
            private var closed = false
            private let paneKey: String
            init(attempt: Int, paneKey: String) {
                self.attempt = attempt
                self.paneKey = paneKey
            }
            func enqueue(_ f: AxonTermFrame) {
                let w = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    if closed { return nil }
                    if let pending = waiter { waiter = nil; return pending }
                    queue.append(f)
                    return nil
                }
                w?.resume(returning: f)
            }
            func connect() async throws {}
            func send(_ frame: AxonTermFrame) async throws {
                guard case .subscribe = frame.payload else { return }
                if attempt == 4 {
                    enqueue(AxonTermFrame(streamID: frame.streamID, payload: .streamState(AxonStreamState(state: .connected, paneKey: paneKey, leaseGranted: true, leaseGen: 1))))
                }
                enqueue(AxonTermFrame(streamID: frame.streamID, payload: .streamState(AxonStreamState(state: .reconnecting, paneKey: paneKey, leaseGranted: false, leaseGen: nil))))
            }
            func receive() async throws -> AxonTermFrame {
                enum Next { case f(AxonTermFrame), closed, wait }
                let next = lock.withLock { () -> Next in
                    if !queue.isEmpty { return .f(queue.removeFirst()) }
                    return closed ? .closed : .wait
                }
                switch next {
                case let .f(f): return f
                case .closed: throw AxonQuicError.streamClosed
                case .wait:
                    return try await withCheckedThrowingContinuation { cont in
                        let imm = lock.withLock { () -> Bool in
                            if closed { return true }
                            waiter = cont
                            return false
                        }
                        if imm { cont.resume(throwing: AxonQuicError.streamClosed) }
                    }
                }
            }
            func close() {
                let w = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                    closed = true
                    let prev = waiter; waiter = nil; return prev
                }
                w?.resume(throwing: AxonQuicError.streamClosed)
            }
        }

        let box = TimingBox()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let pane = makeTestAxonItem(hostID: "alpha", paneID: "p-r6", windowID: "w-r6")
        let slot = AxonTerminalSlot(
            target: pane,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-r6.sock"),
            transportFactory: { _ in
                let attempt = box.recordConnect()
                return ReconnectingStub(attempt: attempt, paneKey: pane.key)
            }
        )
        try slot.start()
        defer { slot.terminate() }

        // Wait until 3rd attempt has fired (~250ms + ~500ms = ~750ms). Wait up to 1.05s; with broken 250ms reset there would be >= 4-5 attempts.
        try? await Task.sleep(for: .milliseconds(1050))
        let timesAt1s = box.times()
        XCTAssertEqual(timesAt1s.count, 3, "expected exponential backoff (250ms, 500ms, next at ~1000ms) = 3 attempts in 1.05s, got \(timesAt1s.count)")
        if timesAt1s.count >= 3 {
            let gap1 = timesAt1s[0].duration(to: timesAt1s[1])
            let gap2 = timesAt1s[1].duration(to: timesAt1s[2])
            XCTAssertGreaterThanOrEqual(gap2, .milliseconds(400), "second backoff gap must be >= 400ms, got \(gap2)")
            XCTAssertGreaterThan(gap2, gap1 * 1.4, "backoff must grow exponentially (gap1=\(gap1), gap2=\(gap2))")
        }

        // Wait for attempt 4 (sends .connected then .reconnecting), then verify attempt 5 arrives within <450ms (backoff reset!).
        for _ in 0 ..< 100 {
            if box.times().count >= 4 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        for _ in 0 ..< 60 {
            if box.times().count >= 5 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let timesFinal = box.times()
        XCTAssertGreaterThanOrEqual(timesFinal.count, 5)
        if timesFinal.count >= 5 {
            let gapAfterConnected = timesFinal[3].duration(to: timesFinal[4])
            XCTAssertLessThan(gapAfterConnected, .milliseconds(450), "backoff must reset to 250ms after .connected, got \(gapAfterConnected)")
        }
    }

    // R16: Mismatched HydrateSnapshot must NOT echo Resize; terminal renders at server size inside nsView
    // and reclaims canvas size only on user click, focus, or non-query typing (passing axon's should_apply_resize).
    @MainActor
    func testAxonMismatchedSnapshotRendersAtServerSizeWithoutEchoAndReclaimsOnInteraction() async throws {
        final class ControlledTransport: AxonTermTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var inbox: [AxonTermFrame] = []
            private var waiters: [CheckedContinuation<AxonTermFrame, Error>] = []
            private var sentFrames: [AxonTermFrame] = []
            private var closed = false

            func connect() async throws {}
            func send(_ frame: AxonTermFrame) async throws {
                lock.withLock { sentFrames.append(frame) }
            }
            func receive() async throws -> AxonTermFrame {
                try await withCheckedThrowingContinuation { cont in
                    let immediate: Result<AxonTermFrame, Error>? = lock.withLock {
                        if !inbox.isEmpty {
                            return .success(inbox.removeFirst())
                        }
                        if closed {
                            return .failure(AxonTransportError.socketClosed)
                        }
                        waiters.append(cont)
                        return nil
                    }
                    if let immediate {
                        cont.resume(with: immediate)
                    }
                }
            }
            func close() {
                let toResume: [CheckedContinuation<AxonTermFrame, Error>] = lock.withLock {
                    closed = true
                    let w = waiters
                    waiters.removeAll()
                    return w
                }
                for w in toResume {
                    w.resume(throwing: AxonTransportError.socketClosed)
                }
            }
            func enqueue(_ frame: AxonTermFrame) {
                let waiter: CheckedContinuation<AxonTermFrame, Error>? = lock.withLock {
                    if !waiters.isEmpty {
                        return waiters.removeFirst()
                    }
                    inbox.append(frame)
                    return nil
                }
                waiter?.resume(returning: frame)
            }
            func sent() -> [AxonTermFrame] {
                lock.withLock { sentFrames }
            }
            func clearSent() {
                lock.withLock { sentFrames.removeAll() }
            }
        }

        // Exact mirror of axon-mux/src/shim/streams.rs Clients::should_apply_resize.
        final class SimulatedAxonServer {
            var resizeOwner: String = "nekox"
            var nekoxLastSize: (cols: UInt16, rows: UInt16)
            var ptySize: (cols: UInt16, rows: UInt16)
            var ptyResizeCount = 0

            init(initial: (UInt16, UInt16)) {
                self.nekoxLastSize = initial
                self.ptySize = initial
            }

            func tmuxTakesOver(cols: UInt16, rows: UInt16) {
                resizeOwner = "tmux"
                ptySize = (cols, rows)
                ptyResizeCount += 1
            }

            func applyNekoxResize(cols: UInt16, rows: UInt16) -> Bool {
                if resizeOwner != "nekox" && nekoxLastSize == (cols, rows) {
                    return false
                }
                resizeOwner = "nekox"
                nekoxLastSize = (cols, rows)
                if ptySize != (cols, rows) {
                    ptySize = (cols, rows)
                    ptyResizeCount += 1
                }
                return true
            }
        }

        let transport = ControlledTransport()
        let controller = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration)
        let item = makeTestAxonItem(hostID: "alpha", paneID: "p-r16", windowID: "w-r16")
        let slot = AxonTerminalSlot(
            target: item,
            controller: controller,
            endpoint: .unixSocket(path: "/tmp/unused-r16.sock"),
            transportFactory: { _ in transport }
        )
        let containerView = try XCTUnwrap(slot.nsView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = containerView
        containerView.frame = NSRect(x: 0, y: 0, width: 1200, height: 700)
        containerView.layoutSubtreeIfNeeded()
        defer {
            slot.terminate()
            window.contentView = nil
            window.close()
        }

        try slot.start()
        slot.setVisible(true)

        // Wait for real Ghostty canvas size (>80x24) AND Subscribe streamID.
        var streamID: UInt32 = 0
        var canvasCols: UInt16 = 0
        var canvasRows: UInt16 = 0
        for _ in 0 ..< 100 {
            if let sub = transport.sent().first(where: {
                if case .subscribe = $0.payload { return true }
                return false
            }) {
                streamID = sub.streamID
            }
            if streamID > 0 && slot.lastViewportSize.columns > 80 && slot.lastViewportSize.rows > 24 {
                canvasCols = UInt16(slot.lastViewportSize.columns)
                canvasRows = UInt16(slot.lastViewportSize.rows)
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertGreaterThan(streamID, 0)
        XCTAssertGreaterThan(canvasCols, 80, "expected real canvas wider than 80 cols")
        XCTAssertGreaterThan(canvasRows, 24, "expected real canvas taller than 24 rows")

        let server = SimulatedAxonServer(initial: (canvasCols, canvasRows))
        let snapData = Data("\u{1B}[?2026h\u{1B}[2J\u{1B}[Hhello\u{1B}[?2026l".utf8)
        transport.enqueue(AxonTermFrame(
            streamID: streamID,
            payload: .streamState(AxonStreamState(state: .connected, paneKey: item.key, instanceId: "i-16", leaseGranted: true, leaseGen: 1))
        ))
        // Allow post-connect sync (if canvas grew after Subscribe) to settle, then mirror into server.
        try await Task.sleep(for: .milliseconds(60))
        for frame in transport.sent() {
            if case let .resize(c, r) = frame.payload {
                _ = server.applyNekoxResize(cols: c, rows: r)
            }
        }
        transport.enqueue(AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: streamID,
            payload: .hydrateSnapshot(cursorX: 5, cursorY: 0, cols: canvasCols, rows: canvasRows, rawBytes: snapData)
        ))
        try await Task.sleep(for: .milliseconds(150))
        transport.clearSent()

        // tmux takes over at 80x24 -> server sends HydrateSnapshot(80, 24).
        server.tmuxTakesOver(cols: 80, rows: 24)
        let beforePassiveCount = server.ptyResizeCount
        transport.enqueue(AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: streamID,
            payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: snapData)
        ))
        try await Task.sleep(for: .milliseconds(250))

        // 1. Zero echo Resize frames on mismatched HydrateSnapshot (no ping-pong!).
        let echoedResizes = transport.sent().filter {
            if case .resize = $0.payload { return true }
            return false
        }
        XCTAssertTrue(echoedResizes.isEmpty, "must NOT echo Resize on mismatched HydrateSnapshot, got \(echoedResizes)")
        XCTAssertEqual(server.ptyResizeCount, beforePassiveCount)

        // 2. terminalView shrinks strictly inside containerView to match server 80x24 while preserving canvas size.
        XCTAssertLessThan(slot.terminalView.frame.width, containerView.bounds.width - 10, "terminalView width must shrink to leave blank margin for 80x24")
        XCTAssertLessThan(slot.terminalView.frame.height, containerView.bounds.height - 10, "terminalView height must shrink to leave blank margin for 80x24")
        XCTAssertEqual(slot.lastViewportSize.columns, Int(canvasCols))
        XCTAssertEqual(slot.lastViewportSize.rows, Int(canvasRows))

        // 3. Automatic terminal query replies must NOT trigger reclaim.
        slot.sendInput(Data("\u{1B}[1;2R\u{1B}[?62;22c".utf8))
        try await Task.sleep(for: .milliseconds(120))
        let afterQueryResizes = transport.sent().filter {
            if case .resize = $0.payload { return true }
            return false
        }
        XCTAssertTrue(afterQueryResizes.isEmpty, "terminal query replies must NOT trigger size reclaim")

        // 4. User interaction (real typing) triggers reclaim through axon's should_apply_resize ONCE.
        let beforeReclaimCount = server.ptyResizeCount
        slot.userActs()
        slot.sendInput(Data("a".utf8))
        var reclaimFrames: [(UInt16, UInt16)] = []
        for _ in 0 ..< 50 {
            reclaimFrames = transport.sent().compactMap {
                if case let .resize(c, r) = $0.payload { return (c, r) }
                return nil
            }
            if reclaimFrames.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(reclaimFrames.count, 2, "user typing must prime server size then request canvas size, got \(reclaimFrames)")
        for (c, r) in reclaimFrames {
            _ = server.applyNekoxResize(cols: c, rows: r)
        }
        XCTAssertEqual(server.resizeOwner, "nekox", "reclaim must win resize_owner even when axon ignores unchanged size")
        XCTAssertEqual(server.ptySize.cols, canvasCols)
        XCTAssertEqual(server.ptySize.rows, canvasRows)
        XCTAssertEqual(server.ptyResizeCount - beforeReclaimCount, 1, "reclaim must trigger exactly ONE PTY resize (no spurious SIGWINCH)")

        // 5. Server replies with HydrateSnapshot(canvas) -> terminalView expands back to fill containerView.
        transport.enqueue(AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: streamID,
            payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: canvasCols, rows: canvasRows, rawBytes: snapData)
        ))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(slot.terminalView.frame.width, containerView.bounds.width, accuracy: 2.0)
        XCTAssertEqual(slot.terminalView.frame.height, containerView.bounds.height, accuracy: 2.0)

        // 6. Second takeover by tmux at 80x24 -> click/focus reclaims size cleanly with 1 PTY resize.
        transport.clearSent()
        server.tmuxTakesOver(cols: 80, rows: 24)
        let beforeFocusReclaim = server.ptyResizeCount
        transport.enqueue(AxonTermFrame(
            flags: AxonTermFrame.flagSyncFrame,
            streamID: streamID,
            payload: .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: snapData)
        ))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(transport.sent().filter { if case .resize = $0.payload { return true }; return false }.isEmpty)

        window.makeFirstResponder(nil)
        UserActivity.note()
        slot.focus(in: window)
        var focusReclaimFrames: [(UInt16, UInt16)] = []
        for _ in 0 ..< 50 {
            focusReclaimFrames = transport.sent().compactMap {
                if case let .resize(c, r) = $0.payload { return (c, r) }
                return nil
            }
            if focusReclaimFrames.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(focusReclaimFrames.count, 2, "must prime with server size (80x24) then send canvas size when last_size == canvas")
        for (c, r) in focusReclaimFrames {
            _ = server.applyNekoxResize(cols: c, rows: r)
        }
        XCTAssertEqual(server.resizeOwner, "nekox")
        XCTAssertEqual(server.ptySize.cols, canvasCols)
        XCTAssertEqual(server.ptySize.rows, canvasRows)
        XCTAssertEqual(server.ptyResizeCount - beforeFocusReclaim, 1)
    }

    func testAxonDefaultShellNameFollowsRunningAgent() throws {
        func label(window: String, display: String = "", provider: AgentProvider) -> String {
            AxonPaneSummary(
                key: "alpha:p-1", backend: .native, paneId: "p-1", session: "work",
                windowId: "w-1", windowIndex: 0, windowName: window, provider: provider, displayName: display
            ).toAgentItem(hostLabel: "alpha").displayName
        }
        XCTAssertEqual(label(window: "shell", provider: .shell), "shell")
        XCTAssertEqual(label(window: "shell", provider: .agy), "agy")
        XCTAssertEqual(label(window: "Shell", provider: .claude), "claude")
        XCTAssertEqual(label(window: "deploy", provider: .agy), "deploy")
        XCTAssertEqual(label(window: "shell", display: "mine", provider: .agy), "mine")
    }

    func testAxonLabelUpdatesWhenAgentStartsAndExits() throws {
        var projector = AxonTopologyProjector()
        projector.replace(with: AxonTopologyResponse(
            latestSeq: 1,
            hosts: [AxonHostSummary(id: "alpha", label: "alpha", online: true)],
            sessions: [AxonSessionSummary(hostId: "alpha", sessionId: "s-1", name: "work", windowCount: 1)],
            windows: [],
            panes: [AxonPaneSummary(key: "alpha:p-1", backend: .native, paneId: "p-1", session: "work", windowId: "w-1", windowIndex: 0, windowName: "shell")]
        ))
        func apply(_ seq: Int64, provider: String, state: String) {
            let raw = Data("{\"paneKey\":\"alpha:p-1\",\"provider\":\"\(provider)\",\"state\":\"\(state)\",\"unreadDone\":false,\"hookMsg\":\"\",\"updatedAt\":\"2026-12-25T10:00:0\(seq)Z\"}".utf8)
            projector.apply(AxonEventEnvelope(seq: seq, ts: "2026-12-25T10:00:0\(seq)Z", type: "pane.state", payload: AxonJSONValue(rawData: raw)))
        }
        func label() -> String? { projector.makeSnapshots().first?.items.first?.displayName }
        XCTAssertEqual(label(), "shell")
        apply(2, provider: "agy", state: "running")
        XCTAssertEqual(label(), "agy")
        apply(3, provider: "shell", state: "idle")
        XCTAssertEqual(label(), "shell")
    }

    func testBlankPresetCommandLaunchesDefaultShell() throws {
        XCTAssertNil(AgentPreset(name: "Shell", command: "").launchCommand)
        XCTAssertNil(AgentPreset(name: "Shell", command: "  ").launchCommand)
        XCTAssertEqual(AgentPreset(name: "Agy", command: "agy").launchCommand, "agy")
        let body = try JSONEncoder().encode(AxonCreateWindowRequest(name: "Shell", command: AgentPreset(name: "Shell", command: "").launchCommand))
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("command"))
    }

    private final class SizingTransport: AxonTermTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var inbox: [AxonTermFrame] = []
        private var waiter: CheckedContinuation<AxonTermFrame, Error>?
        private var frames: [AxonTermFrame] = []
        private var closed = false

        func connect() async throws {}
        func send(_ frame: AxonTermFrame) async throws {
            lock.withLock { frames.append(frame) }
        }
        func receive() async throws -> AxonTermFrame {
            try await withCheckedThrowingContinuation { cont in
                let ready: Result<AxonTermFrame, Error>? = lock.withLock {
                    if !inbox.isEmpty { return .success(inbox.removeFirst()) }
                    if closed { return .failure(AxonTransportError.socketClosed) }
                    waiter = cont
                    return nil
                }
                if let ready { cont.resume(with: ready) }
            }
        }
        func close() {
            let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                closed = true
                defer { waiter = nil }
                return waiter
            }
            pending?.resume(throwing: AxonTransportError.socketClosed)
        }
        func deliver(_ payload: AxonTermPayload, streamID: UInt32) {
            let frame = AxonTermFrame(streamID: streamID, payload: payload)
            let pending = lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                guard let w = waiter else {
                    inbox.append(frame)
                    return nil
                }
                waiter = nil
                return w
            }
            pending?.resume(returning: frame)
        }
        func inputs() -> [Data] {
            lock.withLock { frames.compactMap { if case let .input(data) = $0.payload { return data }; return nil } }
        }
        func subscribedStreamID() -> UInt32? {
            lock.withLock {
                frames.first { if case .subscribe = $0.payload { return true }; return false }?.streamID
            }
        }
        func resizes() -> [[UInt16]] {
            lock.withLock {
                frames.compactMap { if case let .resize(c, r) = $0.payload { return [c, r] }; return nil }
            }
        }
        func clear() {
            lock.withLock { frames.removeAll() }
        }
        func inputText() -> String {
            lock.withLock {
                frames.compactMap { if case let .input(d) = $0.payload { return String(decoding: d, as: UTF8.self) }; return nil }
                    .filter { $0.contains("200~") || $0.contains("/remote") || $0.contains("201~") }.joined()
            }
        }
    }

    /// Slot with no window, so the only cell metrics are the ones the test reports.
    @MainActor
    private func makeSizingSlot(paneID: String) async throws -> (slot: AxonTerminalSlot, transport: SizingTransport, streamID: UInt32) {
        let transport = SizingTransport()
        let slot = AxonTerminalSlot(
            target: makeTestAxonItem(hostID: "alpha", paneID: paneID, windowID: "w-\(paneID)"),
            controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            endpoint: .unixSocket(path: "/tmp/unused-\(paneID).sock"),
            transportFactory: { _ in transport }
        )
        let container = try XCTUnwrap(slot.nsView)
        container.frame = NSRect(x: 0, y: 0, width: 1200, height: 700)
        slot.terminalDidResize(sizingMetrics(cellPoints: 10, by: 20))
        XCTAssertEqual(slot.lastViewportSize.columns, 116)
        XCTAssertEqual(slot.lastViewportSize.rows, 33)
        try slot.start()
        for _ in 0 ..< 100 {
            if let id = transport.subscribedStreamID() {
                return (slot, transport, id)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        slot.terminate()
        XCTFail("slot never subscribed")
        throw AxonTransportError.socketClosed
    }

    @MainActor
    private func sizingMetrics(cellPoints width: Int, by height: Int) -> TerminalGridMetrics {
        let scale = Int(NSScreen.main?.backingScaleFactor ?? 2.0)
        return TerminalGridMetrics(
            columns: UInt16((1200 - ThemePresets.terminalPaddingX * 2) / width),
            rows: UInt16((700 - ThemePresets.terminalPaddingY * 2) / height),
            widthPixels: UInt32(1200 * scale),
            heightPixels: UInt32(700 * scale),
            cellWidthPixels: UInt32(width * scale),
            cellHeightPixels: UInt32(height * scale)
        )
    }

    private func sizingLease() -> AxonTermPayload {
        .streamState(AxonStreamState(state: .connected, instanceId: "i-size", leaseGranted: true, leaseGen: 1))
    }

    private func sizingSnapshot(cols: UInt16, rows: UInt16) -> AxonTermPayload {
        .hydrateSnapshot(cursorX: 0, cursorY: 0, cols: cols, rows: rows, rawBytes: Data("hi".utf8))
    }

    // Output held for a new grid belongs to the old pane and must not reach the next one.
    @MainActor
    func testAxonHeldOutputIsDroppedWhenThePaneChanges() async throws {
        let transport = SizingTransport()
        let slot = AxonTerminalSlot(
            target: makeTestAxonItem(hostID: "alpha", paneID: "p-old", windowID: "w-old"),
            controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            endpoint: .unixSocket(path: "/tmp/unused-held.sock"),
            transportFactory: { _ in transport }
        )
        let container = try XCTUnwrap(slot.nsView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer {
            slot.terminate()
            window.contentView = nil
            window.close()
        }
        try slot.start()
        slot.setVisible(true)
        for _ in 0 ..< 100 where transport.subscribedStreamID() == nil { try await Task.sleep(for: .milliseconds(10)) }
        let id = try XCTUnwrap(transport.subscribedStreamID())
        transport.deliver(sizingLease(), streamID: id)
        transport.deliver(sizingSnapshot(cols: 80, rows: 24), streamID: id)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(slot.isHoldingOutputForTesting)
        XCTAssertEqual(slot.visibleTextForTesting?.contains("hi"), true)

        transport.deliver(.hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 120, rows: 40, rawBytes: Data("\u{1B}[H\u{1B}[JOLDPANE".utf8)), streamID: id)
        for _ in 0 ..< 20000 where !slot.isHoldingOutputForTesting { await Task.yield() }
        XCTAssertTrue(slot.isHoldingOutputForTesting, "the new grid is not applied yet")
        await slot.switchTarget(to: makeTestAxonItem(hostID: "alpha", paneID: "p-new", windowID: "w-new"))
        XCTAssertFalse(slot.isHoldingOutputForTesting)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(slot.visibleTextForTesting?.contains("OLDPANE"), false)
    }

    func testAxonUnnamedWindowShowsTheTypedCommand() throws {
        func name(_ fields: String) throws -> String {
            let json = #"{"key":"m:p-1","paneId":"p-1","session":"s","windowId":"w","provider":"claude","# + fields + "}"
            return try JSONDecoder().decode(AxonPaneSummary.self, from: Data(json.utf8)).toAgentItem(hostLabel: "m").displayName
        }
        XCTAssertEqual(try name(#""windowName":"shell","launchCommand":"clt""#), "clt")
        XCTAssertEqual(try name(#""windowName":"shell""#), "claude")
        XCTAssertEqual(try name(#""windowName":"api","launchCommand":"clt""#), "api")
        XCTAssertEqual(try name(#""windowName":"shell","launchCommand":"clt","displayName":"mine""#), "mine")
    }

    func testPagingTarget() {
        XCTAssertEqual(TerminalPaging.target(hasHistory: true, foreground: "zsh"), .history)
        XCTAssertEqual(TerminalPaging.target(hasHistory: false, foreground: "claude"), .program)
        XCTAssertEqual(TerminalPaging.target(hasHistory: false, foreground: "-zsh"), .nothing)
    }

    // Page keys scroll the terminal's own history, and reach a program that fills the whole screen.
    @MainActor
    func testAxonPageKeysScrollHistoryOrReachTheProgram() async throws {
        let (slot, transport, streamID) = try await makeSizingSlot(paneID: "p-page")
        let container = try XCTUnwrap(slot.nsView)
        let window = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.orderFrontRegardless()
        defer {
            slot.terminate()
            window.contentView = nil
            window.close()
        }
        slot.setVisible(true)
        transport.deliver(sizingLease(), streamID: streamID)
        try await Task.sleep(for: .milliseconds(400))
        let size = slot.lastViewportSize
        let lines = (1 ... 200).map { "line\($0)." }.joined(separator: "\r\n")
        transport.deliver(.hydrateSnapshot(cursorX: 0, cursorY: 0, cols: UInt16(size.columns), rows: UInt16(size.rows), rawBytes: Data(lines.utf8)), streamID: streamID)
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0 ..< 200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done(), "\(what): \(slot.visibleTextForTesting ?? "nil")")
        }
        func shows(_ line: Int) -> Bool { slot.visibleTextForTesting?.contains("line\(line).") == true }
        try await wait("output") { shows(200) }
        try await Task.sleep(for: .milliseconds(200))
        slot.scrollPage(up: true)
        try await wait("page up") { !shows(200) && shows(200 - size.rows) }
        slot.scrollPage(up: false)
        try await wait("page down") { shows(200) }

        var sent: [Data] { transport.inputs() }
        XCTAssertEqual(sent, [])
        var item = makeTestAxonItem(hostID: "alpha", paneID: "p-page", windowID: "w-p-page")
        item.provider = .claude
        slot.updateMetadata(from: item)
        transport.deliver(.output(Data("\u{1B}[?1049h\u{1B}[H\u{1B}[2Jfull".utf8)), streamID: streamID)
        try await wait("full screen") { slot.visibleTextForTesting?.contains("full") == true }
        try await Task.sleep(for: .milliseconds(200))
        slot.scrollPage(up: true)
        slot.scrollPage(up: false)
        try await wait("keys") { sent.count == 2 }
        XCTAssertEqual(sent, [Data("\u{1B}[5~".utf8), Data("\u{1B}[6~".utf8)])
    }

    @MainActor
    func testAxonCopyModeKeepsFocusAndEndsWithThePane() async throws {
        let (slot, transport, streamID) = try await makeSizingSlot(paneID: "p-copy")
        defer { slot.terminate() }
        transport.deliver(sizingLease(), streamID: streamID)
        let container = try XCTUnwrap(slot.nsView)
        let window = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer {
            window.contentView = nil
            window.close()
        }
        let palette = ThemePresets.crispDark
        slot.beginCopyMode(ansi: "one two") { palette }
        let view = try XCTUnwrap(slot.copyModeView)
        slot.focus(in: window)
        XCTAssertTrue(window.firstResponder === view)
        container.setFrameSize(NSSize(width: 900, height: 500))
        XCTAssertEqual(view.frame.size, NSSize(width: 900, height: 500))
        view.perform(.escape)
        XCTAssertFalse(slot.isInCopyMode)
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: slot.terminalView) == true)

        // Another pane in the same terminal ends it too, and the keys go to that pane.
        slot.beginCopyMode(ansi: "one two") { palette }
        XCTAssertTrue(window.firstResponder === slot.copyModeView)
        await slot.switchTarget(to: makeTestAxonItem(hostID: "alpha", paneID: "p-next", windowID: "w-next"))
        XCTAssertFalse(slot.isInCopyMode)
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: slot.terminalView) == true)

        slot.beginCopyMode(ansi: "one two") { palette }
        XCTAssertTrue(slot.isInCopyMode)
        slot.terminate()
        XCTAssertFalse(slot.isInCopyMode)
    }

    // A cell size change (font, display scale) while the server holds another size must still reach the server.
    @MainActor
    func testAxonCellSizeChangeWhileServerSizeDiffersSendsNewCanvas() async throws {
        let (slot, transport, streamID) = try await makeSizingSlot(paneID: "p-cell")
        defer { slot.terminate() }
        transport.deliver(sizingLease(), streamID: streamID)
        transport.deliver(sizingSnapshot(cols: 80, rows: 24), streamID: streamID)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(transport.resizes(), [], "a mismatched snapshot alone must not send Resize")

        slot.terminalDidResize(sizingMetrics(cellPoints: 20, by: 40))
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(transport.resizes(), [], "the size is that of another device until the user does something here")
        slot.userActs()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(transport.resizes(), [[58, 16]])
        XCTAssertEqual(slot.lastViewportSize.columns, 58)
        XCTAssertEqual(slot.lastViewportSize.rows, 16)
    }

    // The real terminal grid must equal the server grid after every window resize. One row or column off
    // garbles the screen and pushes the last lines out of view.
    @MainActor
    func testAxonRealGridMatchesServerAcrossWindowSizes() async throws {
        let transport = SizingTransport()
        let slot = AxonTerminalSlot(
            target: makeTestAxonItem(hostID: "alpha", paneID: "p-sweep", windowID: "w-sweep"),
            controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            endpoint: .unixSocket(path: "/tmp/unused-sweep.sock"),
            transportFactory: { _ in transport }
        )
        let container = try XCTUnwrap(slot.nsView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 780), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer {
            slot.terminate()
            window.contentView = nil
            window.close()
        }
        try slot.start()
        slot.setVisible(true)
        var streamID: UInt32?
        for _ in 0 ..< 100 where streamID == nil {
            streamID = transport.subscribedStreamID()
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = try XCTUnwrap(streamID)
        transport.deliver(sizingLease(), streamID: id)

        // Like axon: keep a PTY size, and answer each change with a snapshot.
        var server: [UInt16] = [80, 24]
        transport.deliver(sizingSnapshot(cols: 80, rows: 24), streamID: id)
        var seen = 0
        for step in 0 ..< 24 {
            UserActivity.note()
            // Change the size in quick succession, as a live drag or launch layout does, so that late
            // callbacks for an old size meet the new bounds. Odd steps cover every remainder of the cell size.
            for (dx, dy, pause) in [(-173, 91, 0), (88, -64, 4), (-31, 45, 0), (0, 0, 0)] {
                window.setContentSize(NSSize(width: 700 + (step * 37) % 420 + dx, height: 500 + (step * 23) % 330 + dy))
                container.layoutSubtreeIfNeeded()
                if pause > 0 { try await Task.sleep(for: .milliseconds(pause)) }
            }
            if step == 0 { slot.focus(in: window) }
            var quiet = 0
            while quiet < 9 {
                try await Task.sleep(for: .milliseconds(20))
                let all = transport.resizes()
                if all.count > seen {
                    seen = all.count
                    quiet = 0
                    if let last = all.last, last != server {
                        server = last
                        transport.deliver(sizingSnapshot(cols: last[0], rows: last[1]), streamID: id)
                    }
                } else {
                    quiet += 1
                }
            }
            let grid = try XCTUnwrap(slot.reportedGrid)
            XCTAssertEqual([UInt16(grid.columns), UInt16(grid.rows)], server, "step \(step) size \(container.bounds.size)")
            XCTAssertEqual(slot.terminalView.frame.size, container.bounds.size, "step \(step)")
        }
        XCTAssertLessThan(seen, 24 * 2 + 4, "sizes must settle, not ping-pong")
    }

    // Ghostty applies a new grid size a little later than it reports it. A snapshot written before that
    // lands in the old grid and garbles the screen, for example after zooming the window.
    @MainActor
    func testAxonScreenTextIsIntactAfterWindowZoom() async throws {
        let transport = SizingTransport()
        let slot = AxonTerminalSlot(
            target: makeTestAxonItem(hostID: "alpha", paneID: "p-zoom", windowID: "w-zoom"),
            controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            endpoint: .unixSocket(path: "/tmp/unused-zoom.sock"),
            transportFactory: { _ in transport }
        )
        let container = try XCTUnwrap(slot.nsView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer {
            slot.terminate()
            window.contentView = nil
            window.close()
        }
        try slot.start()
        slot.setVisible(true)
        var streamID: UInt32?
        for _ in 0 ..< 100 where streamID == nil {
            streamID = transport.subscribedStreamID()
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = try XCTUnwrap(streamID)
        transport.deliver(sizingLease(), streamID: id)

        func rows(_ size: [UInt16]) -> [String] {
            (0 ..< Int(size[1])).map { row in
                let label = "r\(row)-"
                return label + String(repeating: "x", count: Int(size[0]) - label.count - 1) + "|"
            }
        }
        // Full screen content, as axon sends it, then a program that redraws one line in place.
        func paint(_ size: [UInt16]) {
            let raw = "\u{1B}[m\u{1B}[H\u{1B}[J" + rows(size).joined(separator: "\r\n")
            transport.deliver(.hydrateSnapshot(cursorX: 0, cursorY: 0, cols: size[0], rows: size[1], rawBytes: Data(raw.utf8)), streamID: id)
            transport.deliver(.output(Data("\u{1B}[\(size[1]);1Hlast".utf8)), streamID: id)
        }
        paint([80, 24])
        var server: [UInt16] = [80, 24]
        var seen = 0
        for (step, size) in [(700, 500), (1500, 900), (640, 420), (1320, 860), (900, 900), (1500, 500)].enumerated() {
            UserActivity.note()
            window.setContentSize(NSSize(width: size.0, height: size.1))
            container.layoutSubtreeIfNeeded()
            if step == 0 { slot.focus(in: window) }
            var quiet = 0
            while quiet < 25 {
                try await Task.sleep(for: .milliseconds(10))
                let all = transport.resizes()
                quiet += 1
                if all.count > seen {
                    seen = all.count
                    quiet = 0
                    if let last = all.last, last != server {
                        server = last
                        paint(server)
                    }
                }
            }
            var expected = rows(server)
            expected[expected.count - 1] = "last" + expected[expected.count - 1].dropFirst(4)
            let actual = try XCTUnwrap(slot.visibleTextForTesting).components(separatedBy: "\n")
            let wrong = zip(expected, actual).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
            XCTAssertEqual(actual.count, expected.count, "step \(step) server \(server)")
            XCTAssertTrue(wrong.isEmpty, "step \(step) server \(server): \(wrong.count) wrong rows, first \(wrong.first ?? -1): \(actual[wrong.first ?? 0].prefix(60))")
        }
    }

    @MainActor
    func testAxonAttachmentsReadImagesAndFilesFromPasteboard() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("nekox-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let tiff = try XCTUnwrap(rep.tiffRepresentation)

        // Screenshots may offer only TIFF. They are sent as PNG.
        pasteboard.clearContents()
        pasteboard.setData(tiff, forType: .tiff)
        let image = try XCTUnwrap(AxonAttachmentFile.read(from: pasteboard, preferImage: false, includeFileURLs: true))
        XCTAssertEqual(image.map(\.name), ["image.png"])
        XCTAssertEqual(image[0].mimeType, "image/png")
        XCTAssertEqual(Array(image[0].data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        // Text wins on paste, the image wins on drop.
        pasteboard.setString("cell text", forType: .string)
        XCTAssertNil(try AxonAttachmentFile.read(from: pasteboard, preferImage: false, includeFileURLs: true))
        XCTAssertNotNil(try AxonAttachmentFile.read(from: pasteboard, preferImage: true, includeFileURLs: true))

        // Files go to remote hosts only. Local panes keep pasting the original path.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-att-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("my shot.jpg")
        try Data("jpeg".utf8).write(to: file)
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        XCTAssertEqual(
            try AxonAttachmentFile.read(from: pasteboard, preferImage: false, includeFileURLs: true),
            [AxonAttachmentFile(name: "my shot.jpg", mimeType: "image/jpeg", data: Data("jpeg".utf8))]
        )
        XCTAssertNil(try AxonAttachmentFile.read(from: pasteboard, preferImage: false, includeFileURLs: false))
        pasteboard.clearContents()
        pasteboard.writeObjects([dir as NSURL])
        XCTAssertThrowsError(try AxonAttachmentFile.read(from: pasteboard, preferImage: false, includeFileURLs: true))

        XCTAssertEqual(AxonAttachmentFile.shellEscaped("/a/my shot(1).png"), "/a/my\\ shot\\(1\\).png")
        let body = String(decoding: AxonAttachmentFile.multipartBody([AxonAttachmentFile(name: "a\"b.txt", mimeType: "text/plain", data: Data("hi".utf8))], boundary: "B"), as: UTF8.self)
        XCTAssertEqual(body, "--B\r\nContent-Disposition: form-data; name=\"files\"; filename=\"a_b.txt\"\r\nContent-Type: text/plain\r\n\r\nhi\r\n--B--\r\n")
    }

    @MainActor
    func testAxonPastedImageUploadsToPaneAndPastesRemotePath() async throws {
        final class Calls: @unchecked Sendable {
            let lock = NSLock()
            var keys: [String] = []
        }
        let calls = Calls()
        let transport = SizingTransport()
        let slot = AxonTerminalSlot(
            target: makeTestAxonItem(hostID: "beta", paneID: "p-img", windowID: "w-img"),
            controller: TerminalController(configuration: ThemePresets.baseGhosttyConfiguration),
            endpoint: .unixSocket(path: "/tmp/unused-img.sock"),
            uploader: { _, key, files in
                calls.lock.withLock { calls.keys.append(key) }
                if files[0].data.count < 60 { throw AxonTransportError.httpStatus(code: 404, body: "") }
                return ["/remote/media/x_image.png"]
            },
            transportFactory: { _ in transport }
        )
        let container = try XCTUnwrap(slot.nsView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer {
            slot.terminate()
            window.contentView = nil
            window.close()
        }
        try slot.start()
        slot.setVisible(true)
        var streamID: UInt32?
        for _ in 0 ..< 100 where streamID == nil {
            streamID = transport.subscribedStreamID()
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = try XCTUnwrap(streamID)
        transport.deliver(sizingLease(), streamID: id)
        // The remote program enables bracketed paste, as agents do.
        transport.deliver(.hydrateSnapshot(cursorX: 0, cursorY: 0, cols: 80, rows: 24, rawBytes: Data("\u{1B}[?2004h".utf8)), streamID: id)
        try await Task.sleep(for: .milliseconds(250))

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("nekox-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        pasteboard.clearContents()
        pasteboard.setData(try XCTUnwrap(rep.representation(using: .png, properties: [:])), forType: .png)
        XCTAssertTrue(slot.uploadFiles(from: pasteboard, isDrop: false))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(calls.lock.withLock { calls.keys }, ["beta:p-img"])
        XCTAssertEqual(transport.inputText(), "\u{1B}[200~/remote/media/x_image.png\u{1B}[201~")

        // An old remote axon has no such route. Say so instead of failing silently.
        var message: String?
        slot.onUploadError = { message = $0 }
        pasteboard.clearContents()
        pasteboard.setData(Data("tiny".utf8), forType: .png)
        XCTAssertTrue(slot.uploadFiles(from: pasteboard, isDrop: false))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(message, L10n.s("目标机器的 axon 版本太旧，请先更新。", "The axon version on the remote host is too old. Update it first."))
    }

    // Focusing a pane before its first snapshot must reclaim the canvas size once that snapshot shows another size.
    @MainActor
    func testAxonFocusBeforeFirstSnapshotReclaimsOnce() async throws {
        let (slot, transport, streamID) = try await makeSizingSlot(paneID: "p-focus")
        defer { slot.terminate() }
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        UserActivity.note()
        slot.focus(in: window)
        transport.deliver(sizingLease(), streamID: streamID)
        transport.deliver(sizingSnapshot(cols: 80, rows: 24), streamID: streamID)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(transport.resizes(), [[80, 24], [116, 33]])

        // Another client takes the size back: no ping-pong without a new interaction.
        transport.deliver(sizingSnapshot(cols: 116, rows: 33), streamID: streamID)
        transport.clear()
        transport.deliver(sizingSnapshot(cols: 80, rows: 24), streamID: streamID)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(transport.resizes(), [])
    }

    private func makeTestAxonItem(hostID: String, paneID: String, windowID: String) -> AgentItem {
        AgentItem(
            key: "\(hostID):\(paneID)",
            pane: PaneInfo(
                hostID: hostID,
                hostLabel: hostID,
                paneID: paneID,
                session: "main",
                windowIndex: 0,
                windowName: "win",
                paneIndex: 0,
                cwd: "/tmp",
                backendKind: .native,
                windowID: windowID
            ),
            provider: .shell,
            state: .idle,
            displayName: paneID
        )
    }
}
