import AppKit
import Foundation
import GhosttyTerminal

/// Single off-MainActor FIFO outbound frame sender bound to one `AxonTermTransport`.
/// Guarantees strict frame ordering across input, resize, pause, resume, subscribe, and unsubscribe
/// without blocking the main thread, and drops unsent frames on stream switch or disconnect.
private final class AxonOutboundSender: @unchecked Sendable {
    private struct Entry {
        let frame: AxonTermFrame
        let completion: CheckedContinuation<Bool, Never>?
    }

    private let transport: any AxonTermTransport
    private let lock = NSLock()
    private var queue: [Entry] = []
    private var head: Int = 0
    private var waiter: CheckedContinuation<Entry?, Never>?
    private var stopped = false
    private var task: Task<Void, Never>?

    init(transport: any AxonTermTransport) {
        self.transport = transport
        self.task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.drainLoop()
        }
    }

    deinit {
        stopAndDiscard()
    }

    func enqueue(_ frame: AxonTermFrame) {
        let pendingWaiter: CheckedContinuation<Entry?, Never>? = lock.withLock {
            guard !stopped else { return nil }
            let entry = Entry(frame: frame, completion: nil)
            if let w = waiter {
                waiter = nil
                return w
            }
            queue.append(entry)
            return nil
        }
        pendingWaiter?.resume(returning: Entry(frame: frame, completion: nil))
    }

    func sendAndWait(_ frame: AxonTermFrame) async -> Bool {
        await withCheckedContinuation { cont in
            enum EnqueueResult {
                case rejected
                case delivered(CheckedContinuation<Entry?, Never>, Entry)
                case queued
            }
            let result: EnqueueResult = lock.withLock {
                guard !stopped else { return .rejected }
                let entry = Entry(frame: frame, completion: cont)
                if let w = waiter {
                    waiter = nil
                    return .delivered(w, entry)
                }
                queue.append(entry)
                return .queued
            }
            switch result {
            case .rejected:
                cont.resume(returning: false)
            case let .delivered(w, entry):
                w.resume(returning: entry)
            case .queued:
                break
            }
        }
    }

    func discardPending(forStreamID streamID: UInt32) {
        let dropped: [CheckedContinuation<Bool, Never>] = lock.withLock {
            guard head < queue.count else { return [] }
            var kept: [Entry] = []
            var removed: [CheckedContinuation<Bool, Never>] = []
            kept.reserveCapacity(queue.count - head)
            for idx in head ..< queue.count {
                let entry = queue[idx]
                if entry.frame.streamID == streamID {
                    if let c = entry.completion {
                        removed.append(c)
                    }
                } else {
                    kept.append(entry)
                }
            }
            queue = kept
            head = 0
            return removed
        }
        for c in dropped {
            c.resume(returning: false)
        }
    }

    func stopAndDiscard() {
        let (pendingWaiter, dropped, toCancel): (
            CheckedContinuation<Entry?, Never>?,
            [CheckedContinuation<Bool, Never>],
            Task<Void, Never>?
        ) = lock.withLock {
            stopped = true
            var removed: [CheckedContinuation<Bool, Never>] = []
            if head < queue.count {
                for idx in head ..< queue.count {
                    if let c = queue[idx].completion {
                        removed.append(c)
                    }
                }
            }
            queue.removeAll()
            head = 0
            let w = waiter
            waiter = nil
            let t = task
            task = nil
            return (w, removed, t)
        }
        pendingWaiter?.resume(returning: nil)
        for c in dropped {
            c.resume(returning: false)
        }
        toCancel?.cancel()
    }

    private func popNextLocked() -> Entry? {
        guard head < queue.count else { return nil }
        let entry = queue[head]
        head += 1
        if head >= 64 && head * 2 >= queue.count {
            queue.removeFirst(head)
            head = 0
        }
        return entry
    }

    private func dequeue() async -> Entry? {
        enum Next {
            case entry(Entry)
            case stopped
            case wait
        }
        let initial: Next = lock.withLock {
            if let entry = popNextLocked() {
                return .entry(entry)
            }
            return stopped ? .stopped : .wait
        }
        switch initial {
        case let .entry(entry):
            return entry
        case .stopped:
            return nil
        case .wait:
            return await withCheckedContinuation { cont in
                let next: Next = lock.withLock {
                    if let entry = popNextLocked() {
                        return .entry(entry)
                    }
                    if stopped {
                        return .stopped
                    }
                    waiter = cont
                    return .wait
                }
                switch next {
                case let .entry(entry):
                    cont.resume(returning: entry)
                case .stopped:
                    cont.resume(returning: nil)
                case .wait:
                    break
                }
            }
        }
    }

    private func drainLoop() async {
        while true {
            guard let entry = await dequeue() else { return }
            let isStopped = lock.withLock { stopped }
            if isStopped {
                entry.completion?.resume(returning: false)
                return
            }
            let ok: Bool
            do {
                try await transport.send(entry.frame)
                ok = true
            } catch {
                ok = false
            }
            entry.completion?.resume(returning: ok)
        }
    }
}

/// Single-pane terminal slot backed by `axon`'s binary `/v1/ws/term` data plane
/// (Unix domain socket `Upgrade: axon-term` locally, WSS remotely).
@MainActor
public final class AxonTerminalSlot: NSObject, TmuxSlotHandle, ConnectionStateReporting {
    /// Emitted inside a DEC 2026 synchronized frame when switching a reused slot to a different
    /// pane so leaked Kitty keyboard stacks, xterm `modifyOtherKeys`, focus reporting, bracketed
    /// paste, and DECCKM from the previous pane cannot bleed into the next pane.
    public static let paneSwitchModeResetBytes = Data(
        "\u{1B}[?2026h\u{1B}[?1049h\u{1B}[<99u\u{1B}[=0;1u\u{1B}[>4;0m\u{1B}[?1049l\u{1B}[<99u\u{1B}[=0;1u\u{1B}[>4;0m\u{1B}[?9;1000;1002;1003;1005;1006l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?1l\u{1B}>\u{1B}[?2026l".utf8
    )

    /// Emitted in-place when an agent exits back to a bare shell on the same pane without popping
    /// its Kitty keyboard stack or disabling `modifyOtherKeys`.
    public static let keyboardProtocolResetBytes = Data(
        "\u{1B}[<99u\u{1B}[=0;1u\u{1B}[>4;0m".utf8
    )

    public let id: UUID
    public let kind: TerminalBackendKind = .axonNative
    public let deckID: String
    public private(set) var target: AgentItem
    public private(set) var title: String
    public private(set) var workingDirectory: String?
    public private(set) var isLoading: Bool = true
    public private(set) var connectionState: CCConnectionState = .disconnected
    public let terminalView: TerminalView
    public var nsView: NSView? { terminalView }
    public var isRunning: Bool { !didTerminate }

    public var onTitleChange: ((String) -> Void)?
    public var onWorkingDirectoryChange: ((String) -> Void)?
    public var onFocusChange: ((Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onLoadingChange: ((Bool) -> Void)?
    public var onHoverLinkChange: ((String?) -> Void)?
    public var onConnectionStateChange: ((CCConnectionState) -> Void)?
    public var onViewportSizeChange: ((String, Int, Int) -> Void)?

    public private(set) var lastViewportSize: (columns: Int, rows: Int) = (80, 24)
    private var serverConfirmedSize: (columns: Int, rows: Int)?
    private var outputSequence: UInt64 = 0
    private var lastOutputAt: ContinuousClock.Instant?
    private var isSyncingSplitViewport = false
    public private(set) var leaseMachine = AxonLeaseStateMachine()

    public private(set) var endpoint: AxonEndpoint
    private let transportFactory: @Sendable (AxonEndpoint) -> any AxonTermTransport
    private let isOwner: Bool
    private var subscribedAsOwner: Bool = false
    private var transport: (any AxonTermTransport)?
    private var outboundSender: AxonOutboundSender?
    private var memorySession: InMemoryTerminalSession?
    private var receiveTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var connectionEpoch: UInt64 = 0
    private var resizeDebounceTask: Task<Void, Never>?
    private var switchEpoch: UInt64 = 0
    private var nextStreamID: UInt32 = 0
    private var didStart = false
    private var didTerminate = false
    private var isVisibleNow = false

    public init(
        id: UUID = UUID(),
        deckID: String = "",
        target: AgentItem,
        controller: TerminalController,
        endpoint: AxonEndpoint,
        isOwner: Bool = true,
        initialViewport: (columns: Int, rows: Int)? = nil,
        transportFactory: @escaping @Sendable (AxonEndpoint) -> any AxonTermTransport = makeAxonTermTransport
    ) {
        self.id = id
        self.deckID = deckID
        self.target = target
        let initialTitle = target.displayName.isEmpty ? target.pane.windowName : target.displayName
        self.title = initialTitle.isEmpty ? target.pane.paneID : initialTitle
        self.workingDirectory = target.pane.cwd.isEmpty ? nil : target.pane.cwd
        self.endpoint = endpoint
        self.isOwner = isOwner
        self.transportFactory = transportFactory
        if let vp = initialViewport, vp.columns >= 2, vp.rows >= 2 {
            self.lastViewportSize = (
                min(vp.columns, Int(AxonTermFrame.maxCols)),
                min(vp.rows, Int(AxonTermFrame.maxRows))
            )
        }
        self.terminalView = TerminalView(frame: .zero)
        super.init()

        terminalView.delegate = self
        terminalView.controller = controller
        terminalView.setAccessibilityIdentifier("nekox.axon.\(id.uuidString)")
        terminalView.setAccessibilityLabel("Axon Terminal \(self.title)")
    }

    // MARK: - Lifecycle

    public func start() throws {
        guard !didStart, !didTerminate else { return }
        didStart = true
        setLoading(true)
        setConnectionState(.reconnecting)
        configureInMemorySession()

        restartConnectionLoop(isReconnect: false)
    }

    public func switchTarget(to item: AgentItem) async {
        guard !didTerminate else { return }
        let sameKey = (target.key == item.key)
        updateMetadata(from: item)

        if !didStart {
            try? start()
            return
        }
        if sameKey && leaseMachine.activeStreamID != 0 {
            if isVisibleNow && (leaseMachine.isPaused || (isOwner && !subscribedAsOwner)) {
                await resumeStream()
            }
            return
        }

        switchEpoch &+= 1
        let myEpoch = switchEpoch

        // Unsubscribe previous stream before allocating a fresh monotonic non-zero streamID.
        if let sender = outboundSender, leaseMachine.activeStreamID != 0 {
            let oldID = leaseMachine.activeStreamID
            leaseMachine.markDisconnected()
            sender.discardPending(forStreamID: oldID)
            _ = await sender.sendAndWait(AxonTermFrame(streamID: oldID, payload: .unsubscribe))
            guard !didTerminate, switchEpoch == myEpoch else { return }
        }
        if !sameKey {
            memorySession?.receive(Self.paneSwitchModeResetBytes)
        }

        setLoading(true)
        if let sender = outboundSender {
            _ = await sendSubscribe(for: item, on: sender, epoch: connectionEpoch, switchEpoch: myEpoch, forceObserver: false)
        } else {
            restartConnectionLoop(isReconnect: false)
        }
    }

    public func updateEndpoint(_ newEndpoint: AxonEndpoint) {
        guard endpoint != newEndpoint else { return }
        endpoint = newEndpoint
        guard !didTerminate, didStart else { return }
        restartConnectionLoop(isReconnect: false)
    }

    public func updateMetadata(from item: AgentItem) {
        let sameKey = (target.key == item.key)
        let wasAgent = target.provider.isAgent
        target = item
        if sameKey && wasAgent && !item.provider.isAgent {
            memorySession?.receive(Self.keyboardProtocolResetBytes)
        }
        let nextTitle = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        if !nextTitle.isEmpty && nextTitle != title {
            title = nextTitle
            terminalView.setAccessibilityLabel("Axon Terminal \(nextTitle)")
            onTitleChange?(nextTitle)
        }
        let nextCwd = item.pane.cwd.isEmpty ? nil : item.pane.cwd
        if nextCwd != workingDirectory {
            workingDirectory = nextCwd
            if let nextCwd {
                onWorkingDirectoryChange?(nextCwd)
            }
        }
    }

    public func setVisible(_ visible: Bool) {
        isVisibleNow = visible
        terminalView.setSurfaceVisible(visible)
        if visible {
            terminalView.fitToSize()
            if leaseMachine.isPaused || (isOwner && !subscribedAsOwner && leaseMachine.activeStreamID != 0) {
                Task { @MainActor [weak self] in
                    await self?.resumeStream()
                }
            } else {
                syncViewportToServerIfNeeded()
            }
        }
        // Keep warm live tabs subscribed (zero-flash, zero spurious HydrateSnapshot/SIGWINCH on tab switch);
        // terminalView.setSurfaceVisible(false) already pauses GPU rendering.
    }

    public func fitToSize() {
        terminalView.fitToSize()
        syncViewportToServerIfNeeded()
    }

    public func syncViewportNow() {
        terminalView.fitToSize()
        syncViewportToServerIfNeeded(immediate: true)
    }

    public func syncViewportNowAndWait(isEntering: Bool = false, onSettled: (@MainActor () -> Void)? = nil) {
        guard !didTerminate else {
            onSettled?()
            return
        }
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        isSyncingSplitViewport = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isSyncingSplitViewport = false
                onSettled?()
            }
            try? await Task.sleep(for: .milliseconds(16))
            if self.isLoading || !self.leaseMachine.canSendInteractive {
                for _ in 0 ..< 18 {
                    if self.didTerminate { return }
                    if !self.isLoading && self.leaseMachine.canSendInteractive {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            guard !self.didTerminate else { return }
            let beforeSeq = self.outputSequence
            self.terminalView.fitToSize()
            self.resizeDebounceTask?.cancel()
            self.resizeDebounceTask = nil
            if self.leaseMachine.canSendInteractive,
               let sender = self.outboundSender,
               self.lastViewportSize.columns >= 2,
               self.lastViewportSize.rows >= 2
            {
                let targetSize = self.lastViewportSize
                self.serverConfirmedSize = targetSize
                let streamID = self.leaseMachine.activeStreamID
                _ = await sender.sendAndWait(AxonTermFrame(
                    streamID: streamID,
                    payload: .resize(cols: UInt16(targetSize.columns), rows: UInt16(targetSize.rows))
                ))
                let waitStart = ContinuousClock.now
                let maxWaitMs = isEntering ? 1050 : 950
                let noOutputTimeoutMs = isEntering ? 450 : 300
                while !self.didTerminate {
                    let now = ContinuousClock.now
                    if waitStart.duration(to: now) >= .milliseconds(maxWaitMs) {
                        break
                    }
                    if self.outputSequence > beforeSeq || (isEntering && self.outputSequence > 0) {
                        if let last = self.lastOutputAt, last.duration(to: now) >= .milliseconds(150) {
                            break
                        }
                    } else if waitStart.duration(to: now) >= .milliseconds(noOutputTimeoutMs) {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                if !self.didTerminate {
                    try? await Task.sleep(for: .milliseconds(32))
                }
            }
        }
    }

    public func focus(in window: NSWindow?) {
        guard let window else { return }
        terminalView.fitToSize()
        if !terminalView.acquireProgrammaticFocus() {
            window.makeFirstResponder(terminalView)
        }
        if leaseMachine.isPaused || (isOwner && !subscribedAsOwner && leaseMachine.activeStreamID != 0) {
            Task { @MainActor [weak self] in
                await self?.resumeStream()
            }
        }
    }

    public func sendInput(_ data: Data) {
        guard !didTerminate, !data.isEmpty else { return }
        // Never queue or replay input without an active server-granted lease.
        guard leaseMachine.canSendInteractive, let sender = outboundSender else { return }
        let streamID = leaseMachine.activeStreamID
        sender.enqueue(AxonTermFrame(streamID: streamID, payload: .input(data)))
    }

    public func terminate() {
        guard !didTerminate else { return }
        didTerminate = true
        switchEpoch &+= 1
        connectionEpoch &+= 1
        connectTask?.cancel()
        connectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        terminalView.setSurfaceVisible(false)

        let previousSender = outboundSender
        outboundSender = nil
        previousSender?.stopAndDiscard()

        let active = transport
        let streamID = leaseMachine.activeStreamID
        transport = nil
        memorySession = nil
        serverConfirmedSize = nil
        leaseMachine.markDisconnected()
        setConnectionState(.disconnected)

        if let active {
            Task.detached(priority: .utility) {
                if streamID != 0 {
                    try? await active.send(AxonTermFrame(streamID: streamID, payload: .unsubscribe))
                }
                active.close()
            }
        }
    }

    // MARK: - Private Helpers

    private func allocateStreamID() -> UInt32 {
        nextStreamID &+= 1
        if nextStreamID == 0 {
            nextStreamID = 1
        }
        return nextStreamID
    }

    private func configureInMemorySession() {
        guard memorySession == nil else { return }
        let session = InMemoryTerminalSession(
            write: { [weak self] data in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.sendInput(data)
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            self?.sendInput(data)
                        }
                    }
                }
            },
            resize: { [weak self] viewport in
                let rawCols = Int(viewport.columns)
                let rawRows = Int(viewport.rows)
                guard rawCols >= 2, rawRows >= 2 else { return }
                let cols = min(rawCols, Int(AxonTermFrame.maxCols))
                let rows = min(rawRows, Int(AxonTermFrame.maxRows))
                Task { @MainActor [weak self] in
                    guard let self, !self.didTerminate else { return }
                    self.lastViewportSize = (cols, rows)
                    self.onViewportSizeChange?(self.target.pane.paneID, cols, rows)
                    self.syncViewportToServerIfNeeded(immediate: false)
                }
            }
        )
        self.memorySession = session
        terminalView.configuration = TerminalSurfaceOptions(
            backend: .inMemory(session),
            workingDirectory: nil,
            context: .split
        )
        terminalView.fitToSize()
    }

    private func restartConnectionLoop(isReconnect: Bool = false) {
        guard !didTerminate else { return }
        connectionEpoch &+= 1
        let epoch = connectionEpoch
        connectTask?.cancel()
        connectTask = nil

        let previousSender = outboundSender
        outboundSender = nil
        previousSender?.stopAndDiscard()

        let previous = transport
        let oldStreamID = leaseMachine.activeStreamID
        transport = nil
        serverConfirmedSize = nil
        subscribedAsOwner = false
        leaseMachine.markDisconnected()
        setConnectionState(.reconnecting)

        if let previous {
            Task.detached(priority: .utility) {
                if oldStreamID != 0 {
                    try? await previous.send(AxonTermFrame(streamID: oldStreamID, payload: .unsubscribe))
                }
                previous.close()
            }
        }

        connectTask = Task { @MainActor [weak self] in
            await self?.runConnectionLoop(epoch: epoch, initialIsReconnect: isReconnect)
        }
    }

    private func runConnectionLoop(epoch: UInt64, initialIsReconnect: Bool) async {
        var backoffMs: UInt64 = 250
        var isReconnect = initialIsReconnect
        while !didTerminate && !Task.isCancelled && connectionEpoch == epoch {
            let conn = transportFactory(endpoint)
            var currentSender: AxonOutboundSender?
            do {
                try await conn.connect()
                guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else {
                    conn.close()
                    return
                }
                let sender = AxonOutboundSender(transport: conn)
                currentSender = sender
                outboundSender = sender
                transport = conn
                nextStreamID = 0
                // Only force observer+pause on reconnect while hidden so background reconnects never steal leases,
                // while initial open (before Stage mounts and calls setVisible(true)) subscribes cleanly as owner.
                let subscribeOK = await sendSubscribe(
                    for: target,
                    on: sender,
                    epoch: epoch,
                    forceObserver: isReconnect && !isVisibleNow
                )
                guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else {
                    sender.stopAndDiscard()
                    conn.close()
                    return
                }
                if !subscribeOK {
                    throw AxonTransportError.socketClosed
                }
                if isOwner && !subscribedAsOwner && isVisibleNow {
                    restartConnectionLoop(isReconnect: false)
                    return
                }
                isReconnect = true
                let (outcome, established) = await runReceiveLoop(on: conn, epoch: epoch)
                if established {
                    backoffMs = 250
                }
                sender.stopAndDiscard()
                currentSender = nil
                guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else {
                    return
                }
                if outcome == .exited || leaseMachine.streamStatus == .exited {
                    outboundSender = nil
                    transport = nil
                    return
                }
            } catch {
                currentSender?.stopAndDiscard()
                conn.close()
                guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else {
                    return
                }
                isReconnect = true
            }
            outboundSender?.stopAndDiscard()
            outboundSender = nil
            transport = nil
            serverConfirmedSize = nil
            subscribedAsOwner = false
            leaseMachine.markDisconnected()
            setConnectionState(.reconnecting)
            do {
                try await Task.sleep(for: .milliseconds(backoffMs))
            } catch {
                return
            }
            guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else {
                return
            }
            backoffMs = min(backoffMs * 2, 4000)
        }
    }

    @discardableResult
    private func sendSubscribe(
        for item: AgentItem,
        on sender: AxonOutboundSender,
        epoch: UInt64,
        switchEpoch expectedSwitchEpoch: UInt64? = nil,
        forceObserver: Bool = false
    ) async -> Bool {
        guard !didTerminate, connectionEpoch == epoch else { return false }
        if let expectedSwitchEpoch, switchEpoch != expectedSwitchEpoch { return false }
        let streamID = allocateStreamID()
        let cols = UInt16(min(max(lastViewportSize.columns, 1), Int(AxonTermFrame.maxCols)))
        let rows = UInt16(min(max(lastViewportSize.rows, 1), Int(AxonTermFrame.maxRows)))
        let wantOwner = forceObserver ? false : isOwner
        subscribedAsOwner = wantOwner
        serverConfirmedSize = nil
        leaseMachine.beginSubscription(streamID: streamID)
        let sub = AxonSubscribePayload(
            paneKey: item.key,
            cols: cols,
            rows: rows,
            isOwner: wantOwner
        )
        let ok = await sender.sendAndWait(AxonTermFrame(streamID: streamID, payload: .subscribe(sub)))
        guard !didTerminate, connectionEpoch == epoch else { return false }
        if let expectedSwitchEpoch, switchEpoch != expectedSwitchEpoch {
            if ok {
                sender.enqueue(AxonTermFrame(streamID: streamID, payload: .unsubscribe))
            }
            return false
        }
        guard ok else {
            leaseMachine.markDisconnected()
            setConnectionState(.reconnecting)
            return false
        }
        if forceObserver && !isVisibleNow {
            leaseMachine.markPaused()
            _ = await sender.sendAndWait(AxonTermFrame(streamID: streamID, payload: .pause))
            guard !didTerminate, connectionEpoch == epoch else { return false }
        }
        return true
    }

    func pauseStream() async {
        guard let sender = outboundSender, leaseMachine.activeStreamID != 0, !leaseMachine.isPaused else { return }
        let streamID = leaseMachine.activeStreamID
        serverConfirmedSize = nil
        leaseMachine.markPaused()
        _ = await sender.sendAndWait(AxonTermFrame(streamID: streamID, payload: .pause))
    }

    func resumeStream() async {
        guard let sender = outboundSender, leaseMachine.activeStreamID != 0 else { return }
        // If this tab originally wanted ownership but reconnected as an observer while hidden,
        // restart a fresh owner connection loop instead of resuming the observer stream.
        if isOwner && !subscribedAsOwner {
            restartConnectionLoop(isReconnect: false)
            return
        }
        guard leaseMachine.isPaused else { return }
        let streamID = leaseMachine.activeStreamID
        leaseMachine.markResumed()
        _ = await sender.sendAndWait(AxonTermFrame(streamID: streamID, payload: .resume))
    }

    private enum FrameHandlingOutcome {
        case `continue`
        case reconnect
        case exited
    }

    private func runReceiveLoop(on conn: any AxonTermTransport, epoch: UInt64) async -> (outcome: FrameHandlingOutcome, established: Bool) {
        var established = false
        while !didTerminate && !Task.isCancelled && connectionEpoch == epoch {
            do {
                let frame = try await conn.receive()
                guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else { return (.exited, established) }
                let (outcome, frameEstablished) = handleIncomingFrame(frame)
                if frameEstablished {
                    established = true
                }
                switch outcome {
                case .continue:
                    continue
                case .reconnect:
                    conn.close()
                    if connectionEpoch == epoch {
                        transport = nil
                    }
                    return (.reconnect, established)
                case .exited:
                    conn.close()
                    if connectionEpoch == epoch {
                        transport = nil
                    }
                    return (.exited, established)
                }
            } catch {
                conn.close()
                if !didTerminate && !Task.isCancelled && connectionEpoch == epoch {
                    leaseMachine.markDisconnected()
                    setConnectionState(.reconnecting)
                }
                return (.reconnect, established)
            }
        }
        return (.reconnect, established)
    }

    func syncViewportToServerIfNeeded(immediate: Bool = true) {
        guard !didTerminate,
              leaseMachine.canSendInteractive,
              let sender = outboundSender,
              lastViewportSize.columns >= 2,
              lastViewportSize.rows >= 2
        else { return }
        if let confirmed = serverConfirmedSize,
           confirmed.columns == lastViewportSize.columns,
           confirmed.rows == lastViewportSize.rows
        {
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            return
        }
        if immediate || serverConfirmedSize == nil {
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            let targetSize = lastViewportSize
            serverConfirmedSize = targetSize
            let streamID = leaseMachine.activeStreamID
            sender.enqueue(AxonTermFrame(
                streamID: streamID,
                payload: .resize(cols: UInt16(targetSize.columns), rows: UInt16(targetSize.rows))
            ))
            return
        }
        if isSyncingSplitViewport {
            return
        }
        resizeDebounceTask?.cancel()
        resizeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            self.resizeDebounceTask = nil
            self.syncViewportToServerIfNeeded(immediate: true)
        }
    }

    func updateViewportSizeForTesting(columns: Int, rows: Int) {
        lastViewportSize = (columns, rows)
    }

    private func handleIncomingFrame(_ frame: AxonTermFrame) -> (outcome: FrameHandlingOutcome, established: Bool) {
        guard frame.streamID == leaseMachine.activeStreamID else { return (.continue, false) }
        switch frame.payload {
        case let .streamState(state):
            leaseMachine.apply(state: state, streamID: frame.streamID)
            switch state.state {
            case .connected:
                setConnectionState(.connected)
                if leaseMachine.canSendInteractive {
                    terminalView.fitToSize()
                    syncViewportToServerIfNeeded()
                }
                return (.continue, true)
            case .reconnecting:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverConfirmedSize = nil
                setConnectionState(.reconnecting)
                return (.reconnect, false)
            case .exited:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverConfirmedSize = nil
                setLoading(false)
                setConnectionState(.disconnected)
                leaseMachine.markExited()
                onExit?(0)
                return (.exited, false)
            }
        case let .hydrateSnapshot(_, _, cols, rows, rawBytes):
            // Feed the entire DEC 2026 synchronized snapshot atomically; never replay stale buffers.
            outputSequence &+= 1
            lastOutputAt = .now
            memorySession?.receive(rawBytes)
            serverConfirmedSize = (Int(cols), Int(rows))
            setLoading(false)
            terminalView.fitToSize()
            syncViewportToServerIfNeeded()
            return (.continue, true)
        case let .output(bytes):
            outputSequence &+= 1
            lastOutputAt = .now
            memorySession?.receive(bytes)
            if isLoading {
                setLoading(false)
            }
            return (.continue, false)
        case let .error(err):
            leaseMachine.applyError(err, streamID: frame.streamID)
            setLoading(false)
            NSLog("Nekox axon stream error (%@): %@ - %@", target.key, err.code, err.message)
            switch err.code {
            case "lease_required":
                return (.continue, false)
            case "pane_not_found", "pane_exited":
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverConfirmedSize = nil
                setConnectionState(.disconnected)
                leaseMachine.markExited()
                onExit?(0)
                return (.exited, false)
            default:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverConfirmedSize = nil
                setConnectionState(.reconnecting)
                return (.reconnect, false)
            }
        default:
            return (.continue, false)
        }
    }

    private func setLoading(_ loading: Bool) {
        guard isLoading != loading else { return }
        isLoading = loading
        onLoadingChange?(loading)
    }

    private func setConnectionState(_ newState: CCConnectionState) {
        guard connectionState != newState else { return }
        connectionState = newState
        onConnectionStateChange?(newState)
    }
}

// MARK: - TerminalSurfaceViewDelegate

extension AxonTerminalSlot:
    TerminalSurfaceTitleDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceFocusDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceOpenURLDelegate,
    TerminalSurfaceHoverLinkDelegate,
    TerminalSurfaceClipboardConfirmationDelegate
{
    public func terminalDidChangeTitle(_ newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != title else { return }
        title = trimmed
        onTitleChange?(trimmed)
    }

    public func terminalDidChangeWorkingDirectory(_ path: String) {
        guard !path.isEmpty, path != workingDirectory else { return }
        workingDirectory = path
        onWorkingDirectoryChange?(path)
    }

    public func terminalDidChangeFocus(_ focused: Bool) {
        onFocusChange?(focused)
    }

    public func terminalDidClose(processAlive _: Bool) {
        guard !didTerminate else { return }
        onExit?(0)
    }

    public func terminalDidRequestOpenURL(_ url: String, kind _: TerminalOpenURLKind) {
        NekoxURLOpener.openIfSupported(url, allowLocalFileReveal: target.pane.backendKind == .local)
    }

    public func terminalDidUpdateHoverLink(_ url: String?) {
        onHoverLinkChange?(url)
    }

    public func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        NekoxClipboardConfirmation.handle(request, in: terminalView.window)
    }
}
