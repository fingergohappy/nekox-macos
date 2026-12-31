import AppKit
import Foundation
import GhosttyTerminal

private final class CCSlotIOBridge: @unchecked Sendable {
    private static let maxPendingInputBytes = 4096
    private static let flushQueue = DispatchQueue(label: "com.nekox.cc-query-filter-flush", qos: .userInteractive)

    private let lock = NSLock()
    private var connection: TmuxCCConnection?
    private var paneID: String = ""
    private var epoch: UInt64 = 0
    private var lastColumns: Int = 0
    private var lastRows: Int = 0
    private var pendingInput = Data()
    private var queryFilter = TerminalQueryResponseFilter()
    private var flushWorkItem: DispatchWorkItem?
    private var flushGeneration: UInt64 = 0
    private var inputQueue: [(connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)] = []
    private var inputHead: Int = 0
    private var inputWaiter: CheckedContinuation<(connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)?, Never>?
    private var senderStopped = false
    private var senderTask: Task<Void, Never>?

    init() {
        senderTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.drainInputLoop()
        }
    }

    deinit {
        stopSender()
    }

    func isCurrentEpoch(_ expected: UInt64) -> Bool {
        lock.withLock { epoch == expected }
    }

    func beginNewTarget() -> UInt64 {
        lock.withLock {
            epoch &+= 1
            connection = nil
            paneID = ""
            pendingInput.removeAll(keepingCapacity: false)
            inputQueue.removeAll(keepingCapacity: false)
            inputHead = 0
            return epoch
        }
    }

    @discardableResult
    func bindTargetAndFlushPending(connection: TmuxCCConnection, paneID: String, expectedEpoch: UInt64) -> Bool {
        let flushToResume: (CheckedContinuation<(connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)?, Never>, (connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data))? = lock.withLock {
            guard !senderStopped, self.epoch == expectedEpoch else { return nil }
            self.connection = connection
            self.paneID = paneID
            guard !pendingInput.isEmpty else { return nil }
            let buffered = pendingInput
            pendingInput.removeAll(keepingCapacity: false)
            let item = (connection: connection, paneID: paneID, epoch: expectedEpoch, data: buffered)
            if let waiter = inputWaiter {
                inputWaiter = nil
                return (waiter, item)
            }
            inputQueue.append(item)
            return nil
        }
        if let flushToResume {
            flushToResume.0.resume(returning: flushToResume.1)
        }
        return lock.withLock { !senderStopped && self.epoch == expectedEpoch }
    }

    func submitInput(_ data: Data) {
        guard !data.isEmpty else { return }
        let delivery: (CheckedContinuation<(connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)?, Never>, (connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data))? = lock.withLock {
            guard !senderStopped else { return nil }
            if let connection, !paneID.isEmpty {
                let item = (connection: connection, paneID: paneID, epoch: epoch, data: data)
                if let waiter = inputWaiter {
                    inputWaiter = nil
                    return (waiter, item)
                }
                inputQueue.append(item)
                return nil
            }
            if pendingInput.count < Self.maxPendingInputBytes {
                let remaining = Self.maxPendingInputBytes - pendingInput.count
                pendingInput.append(data.prefix(remaining))
            }
            return nil
        }
        if let delivery {
            delivery.0.resume(returning: delivery.1)
        }
    }

    func clearTarget() {
        lock.withLock {
            connection = nil
            paneID = ""
            pendingInput.removeAll(keepingCapacity: false)
            inputQueue.removeAll(keepingCapacity: false)
            inputHead = 0
        }
    }

    func stopSender() {
        let (waiterToResume, taskToCancel) = lock.withLock {
            () -> (CheckedContinuation<(connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)?, Never>?, Task<Void, Never>?) in
            senderStopped = true
            pendingInput.removeAll(keepingCapacity: false)
            inputQueue.removeAll(keepingCapacity: false)
            inputHead = 0
            let w = inputWaiter
            inputWaiter = nil
            let t = senderTask
            senderTask = nil
            return (w, t)
        }
        waiterToResume?.resume(returning: nil)
        taskToCancel?.cancel()
    }

    private func popInputLocked() -> (connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)? {
        guard inputHead < inputQueue.count else { return nil }
        let item = inputQueue[inputHead]
        inputHead += 1
        if inputHead >= 64 && inputHead * 2 >= inputQueue.count {
            inputQueue.removeFirst(inputHead)
            inputHead = 0
        }
        return item
    }

    private func dequeueOrderedInput() async -> (connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data)? {
        enum Next {
            case item((connection: TmuxCCConnection, paneID: String, epoch: UInt64, data: Data))
            case stopped
            case wait
        }
        let initial: Next = lock.withLock {
            if let item = popInputLocked() { return .item(item) }
            return senderStopped ? .stopped : .wait
        }
        switch initial {
        case let .item(item): return item
        case .stopped: return nil
        case .wait:
            return await withCheckedContinuation { cont in
                let next: Next = lock.withLock {
                    if let item = popInputLocked() { return .item(item) }
                    if senderStopped { return .stopped }
                    inputWaiter = cont
                    return .wait
                }
                switch next {
                case let .item(item): cont.resume(returning: item)
                case .stopped: cont.resume(returning: nil)
                case .wait: break
                }
            }
        }
    }

    private func drainInputLoop() async {
        while let item = await dequeueOrderedInput() {
            let stillValid = lock.withLock { !senderStopped && epoch == item.epoch && self.paneID == item.paneID && self.connection === item.connection }
            guard stillValid else { continue }
            try? await item.connection.sendInput(paneID: item.paneID, data: item.data)
        }
    }

    func filterInput(_ data: Data, onDeferredFlush: @escaping @Sendable (Data) -> Void) -> Data {
        var scheduled: DispatchWorkItem?
        let out: Data = lock.withLock {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            flushGeneration &+= 1
            let result = queryFilter.feed(data)
            if queryFilter.hasPending {
                let gen = flushGeneration
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    let flushed: Data = self.lock.withLock {
                        guard self.flushGeneration == gen else { return Data() }
                        self.flushWorkItem = nil
                        return self.queryFilter.flushPending()
                    }
                    if !flushed.isEmpty {
                        onDeferredFlush(flushed)
                    }
                }
                flushWorkItem = item
                scheduled = item
            }
            return result
        }
        if let scheduled {
            Self.flushQueue.asyncAfter(deadline: .now() + .milliseconds(15), execute: scheduled)
        }
        return out
    }

    func resetFilter() {
        lock.withLock {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            flushGeneration &+= 1
            queryFilter.reset()
        }
    }

    func updateSize(columns: Int, rows: Int) {
        lock.withLock {
            self.lastColumns = columns
            self.lastRows = rows
        }
    }

    func snapshot() -> (connection: TmuxCCConnection?, paneID: String, columns: Int, rows: Int) {
        lock.withLock {
            (connection, paneID, lastColumns, lastRows)
        }
    }

}

/// Single-pane terminal slot backed by a shared `TmuxCCConnection` (Control Mode),
/// with transparent fallback to `TmuxTerminalSlot` (grouped `_nx_` PTY) on the same `TerminalView`.
@MainActor
public final class TmuxCCSlot: NSObject, TerminalBackendProtocol, TmuxSlotHandle, ConnectionStateReporting {
    public let id: UUID
    public let kind: TerminalBackendKind = .remoteTmux
    public let deckID: String
    public private(set) var target: AgentItem
    public private(set) var title: String
    public private(set) var workingDirectory: String?
    public private(set) var isLoading: Bool = true
    public private(set) var connectionState: CCConnectionState = .disconnected
    public let terminalView: TerminalView
    public var nsView: NSView? { terminalView }

    public var onTitleChange: ((String) -> Void)?
    public var onWorkingDirectoryChange: ((String) -> Void)?
    public var onFocusChange: ((Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onLoadingChange: ((Bool) -> Void)?
    public var onHoverLinkChange: ((String?) -> Void)?
    private var scrollbar: TerminalScrollbar?
    public var onConnectionStateChange: ((CCConnectionState) -> Void)?
    public var onViewportSizeChange: ((_ paneID: String, _ columns: Int, _ rows: Int) -> Void)?
    var onPaneShown: (() -> Void)?
    public var onConnected: ((_ connection: TmuxCCConnection, _ windowID: String?, _ paneID: String) -> Void)?

    public var managesWindowSize: Bool = true
    public private(set) var cachedKeymap: TmuxKeymap?

    public var activeCCConnection: TmuxCCConnection? {
        activeConnection
    }

    public var lastViewportSize: (columns: Int, rows: Int) {
        let snap = ioBridge.snapshot()
        return (snap.columns, snap.rows)
    }

    private let controller: TerminalController
    private let controlDir: String
    private let scriptRunner: any ScriptRunning
    private let sessionManager: TmuxCCSessionManager
    private let hostConfigOverride: HostConfig?

    private let ioBridge = CCSlotIOBridge()
    private var memorySession: InMemoryTerminalSession?
    private var output: TerminalOutput? { (terminalView as? LinkTerminalView)?.output }
    private var activeKey: CCSessionKey?
    private var activeConnection: TmuxCCConnection?
    private var activeToken: PaneSubscriptionToken?
    private var fallbackSlot: TmuxTerminalSlot?

    private var lifecycleTask: Task<Void, Never>?
    private var resizeDebounceTask: Task<Void, Never>?
    private var switchEpoch: UInt64 = 0
    /// Counts what `syncViewportNowAndRehydrate` began. Only the last one still does something.
    private var lastSync = 0
    private var isSyncing = false
    private var paintsAfterSync = false
    private var didStart = false
    private var didTerminate = false
    private var isVisibleNow = false
    private var needsRehydrateWhenVisible = false
    private var hasCompletedInitialSubscribe = false
    private var lastObservedConnectionState: CCConnectionState = .disconnected

    public var isRunning: Bool {
        if let fallbackSlot {
            return fallbackSlot.isRunning
        }
        return activeConnection != nil && connectionState != .disconnected
    }

    public var takesInput: Bool {
        fallbackSlot?.takesInput ?? (activeConnection != nil && connectionState == .connected)
    }

    public var isUsingFallback: Bool {
        fallbackSlot != nil
    }

    public var hostConfig: HostConfig {
        hostConfigOverride ?? target.pane.hostConfig
    }

    public init(
        id: UUID = UUID(),
        deckID: String? = nil,
        target: AgentItem,
        controller: TerminalController,
        sessionManager: TmuxCCSessionManager,
        hostConfig: HostConfig? = nil,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        scriptRunner: any ScriptRunning = ShellRunner(),
        initialViewport: (columns: Int, rows: Int)? = nil
    ) {
        self.id = id
        self.deckID = deckID ?? "cc_\(id.uuidString.prefix(8).lowercased())"
        self.target = target
        self.title = target.displayName.isEmpty ? target.pane.windowName : target.displayName
        self.workingDirectory = target.pane.cwd.isEmpty ? nil : target.pane.cwd
        self.controller = controller
        self.sessionManager = sessionManager
        self.hostConfigOverride = hostConfig
        self.controlDir = controlDir
        self.scriptRunner = scriptRunner
        self.terminalView = LinkTerminalView(frame: .zero)
        super.init()

        if let vp = initialViewport, vp.columns > 1, vp.rows > 1 {
            ioBridge.updateSize(columns: vp.columns, rows: vp.rows)
        }
        terminalView.delegate = self
        terminalView.controller = controller
        terminalView.setAccessibilityIdentifier("nekox.tmuxcc.\(id.uuidString)")
        terminalView.setAccessibilityLabel("Tmux Terminal \(self.title)")
    }

    public func start() throws {
        guard !didStart, !didTerminate else { return }
        didStart = true
        let host = hostConfig
        // Before the stage hears of the pane and shows it: a surface made without this has to be made again.
        if host.effectiveControlMode { configureInMemorySession() }
        setLoading(true)
        guard host.effectiveControlMode else {
            activateFallback(for: target)
            return
        }

        let initialItem = target
        let expectedEpoch = switchEpoch
        let bridgeEpoch = ioBridge.beginNewTarget()
        lifecycleTask = Task { @MainActor [weak self] in
            guard let self, !self.didTerminate, self.switchEpoch == expectedEpoch else { return }
            let supported = await self.sessionManager.shouldUseControlMode(for: host)
            guard !self.didTerminate, self.switchEpoch == expectedEpoch else { return }
            if !supported {
                self.activateFallback(for: self.target)
                return
            }
            await self.attachControlMode(to: initialItem, expectedEpoch: expectedEpoch, bridgeEpoch: bridgeEpoch)
        }
    }

    public func switchTarget(to item: AgentItem) async {
        guard !didTerminate else { return }
        let oldPane = target.pane
        guard oldPane.hostID == item.pane.hostID else { return }

        updateMetadata(from: item)

        if let fallbackSlot {
            await fallbackSlot.switchTarget(to: item)
            return
        }

        let sameTarget = (oldPane.session == item.pane.session && oldPane.paneID == item.pane.paneID)
        if sameTarget && activeToken != nil {
            if isVisibleNow {
                await resumeIfPaused()
            }
            return
        }

        if !didStart {
            try? start()
            return
        }

        switchEpoch &+= 1
        let expectedEpoch = switchEpoch
        // From here on input waits for the next pane.
        output?.leavePane()
        let bridgeEpoch = ioBridge.beginNewTarget()
        ioBridge.resetFilter()

        // Wait for any initial attach to finish before switching so subscriptions stay consistent.
        if let task = lifecycleTask {
            await task.value
            guard !didTerminate, switchEpoch == expectedEpoch else { return }
            if let fallbackSlot {
                await fallbackSlot.switchTarget(to: item)
                return
            }
        }

        let targetKey = CCSessionKey(hostID: item.pane.hostID, session: item.pane.session)
        let oldKey = activeKey
        let oldToken = activeToken

        if let conn = activeConnection, oldKey == targetKey {
            // Same session: retain a hold across unsubscribe -> subscribe so another task can't drop the pipe.
            let retained = await sessionManager.retainConnection(for: targetKey, connection: conn)
            activeToken = nil
            ioBridge.resetFilter()
            if let oldToken {
                _ = await conn.unsubscribe(oldToken)
                guard !didTerminate, switchEpoch == expectedEpoch else {
                    if retained {
                        await sessionManager.finishAcquire(for: targetKey, connection: conn, subscribed: false)
                    }
                    return
                }
            }
            output?.begin(item, reset: AxonTerminalSlot.paneSwitchModeResetBytes)
            onPaneShown?()
            if retained {
                await subscribe(on: conn, key: targetKey, item: item, expectedEpoch: expectedEpoch, bridgeEpoch: bridgeEpoch, ownsAcquireHold: true)
            } else {
                activeConnection = nil
                activeKey = nil
                await attachControlMode(to: item, expectedEpoch: expectedEpoch, bridgeEpoch: bridgeEpoch)
            }
        } else {
            // Cross-session switch: release old subscriber and acquire target session's connection.
            activeToken = nil
            activeConnection = nil
            activeKey = nil
            ioBridge.resetFilter()
            if let oldKey, let oldToken {
                await sessionManager.releaseSubscriber(for: oldKey, token: oldToken)
                guard !didTerminate, switchEpoch == expectedEpoch else { return }
            }
            output?.begin(item, reset: AxonTerminalSlot.paneSwitchModeResetBytes)
            onPaneShown?()
            await attachControlMode(to: item, expectedEpoch: expectedEpoch, bridgeEpoch: bridgeEpoch)
        }
    }

    public func updateMetadata(from item: AgentItem) {
        let sameKey = (target.key == item.key)
        let wasAgent = target.provider.isAgent
        let newTitle = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        target = item
        if sameKey { output?.follow(item) }
        if sameKey && wasAgent && !item.provider.isAgent {
            output?.receive(AxonTerminalSlot.keyboardProtocolResetBytes)
        }
        if !newTitle.isEmpty && newTitle != title {
            title = newTitle
            terminalView.setAccessibilityLabel("Tmux Terminal \(newTitle)")
            onTitleChange?(newTitle)
        }
        let nextCwd = item.pane.cwd.isEmpty ? nil : item.pane.cwd
        if nextCwd != workingDirectory {
            workingDirectory = nextCwd
            if let nextCwd {
                onWorkingDirectoryChange?(nextCwd)
            }
        }
        fallbackSlot?.updateMetadata(from: item)
    }

    public func setVisible(_ visible: Bool) {
        isVisibleNow = visible
        if let fallbackSlot {
            fallbackSlot.setVisible(visible)
            return
        }
        terminalView.setSurfaceVisible(visible)
        if visible {
            terminalView.fitToSize()
            let shouldRehydrate = needsRehydrateWhenVisible && activeToken != nil
            if shouldRehydrate {
                needsRehydrateWhenVisible = false
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.resumeIfPaused()
                if shouldRehydrate {
                    await self.rehydrate()
                }
            }
        }
    }

    public func rehydrate() async {
        guard !didTerminate, fallbackSlot == nil,
              let conn = activeConnection,
              let token = activeToken
        else { return }
        await conn.rehydrate(token: token)
    }

    public func fitToSize() {
        if let fallbackSlot {
            fallbackSlot.fitToSize()
            return
        }
        terminalView.fitToSize()
    }

    /// Gives tmux the size at once, waits until the pane has it, and paints it again before `onSettled`. A later call ends this one.
    public func syncViewportNowAndRehydrate(isEntering: Bool = false, onSettled: (@MainActor () -> Void)? = nil) {
        guard !didTerminate, fallbackSlot == nil else {
            onSettled?()
            return
        }
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        lastSync += 1
        isSyncing = true
        paintsAfterSync = paintsAfterSync || isEntering
        let number = lastSync, end = ContinuousClock.now + Repaint.limit
        Task { @MainActor [weak self] in
            await self?.sync(number, until: end)
            onSettled?()
        }
    }

    /// While the user drags, no size goes out on the way. The end of the drag begins a new one. Whoever waits for this one hears so.
    func endSync() {
        lastSync += 1
        isSyncing = false
    }

    private func sync(_ number: Int, until end: ContinuousClock.Instant) async {
        func isOver() -> Bool { didTerminate || lastSync != number }
        // Wait 1 runloop frame, so that the size of the view is the last one.
        try? await Task.sleep(for: .milliseconds(16))
        while !isOver(), isLoading || ioBridge.snapshot().connection == nil, .now < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard !isOver() else { return }
        terminalView.fitToSize()
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        // Ghostty's parser gets the size of the view a little later, so it can still change here. In a split of tmux itself,
        // TabSurfacePool.syncSplitSizes sends the sizes, and tmux is only asked what the pane has.
        var sent = (columns: 0, rows: 0), confirmed = sent
        var start: ContinuousClock.Instant?
        let begin = ContinuousClock.now
        while !isOver() {
            let snap = ioBridge.snapshot(), size = (columns: snap.columns, rows: snap.rows)
            if sent != size, await sendSize() { sent = size }
            guard !isOver() else { return }
            if confirmed != size {
                start = nil
                if await hasInTmux(size) {
                    confirmed = size
                    start = .now
                }
            }
            if let start, start.duration(to: .now) >= Repaint.moment || (terminalView as? LinkTerminalView)?.hasAnswered(since: begin) == true { break }
            guard .now < end else { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard !isOver() else { return }
        if managesWindowSize || paintsAfterSync {
            paintsAfterSync = false
            await rehydrate()
        }
        guard !isOver() else { return }
        try? await Task.sleep(for: .milliseconds(32))
        guard !isOver() else { return }
        isSyncing = false
        let last = ioBridge.snapshot()
        if sent != (last.columns, last.rows) { _ = await sendSize() }
    }

    private func sendSize() async -> Bool {
        let snap = ioBridge.snapshot()
        guard managesWindowSize, let conn = snap.connection, !snap.paneID.isEmpty, snap.columns > 1, snap.rows > 1 else { return false }
        await conn.setPaneViewportSizeAndWait(paneID: snap.paneID, columns: snap.columns, rows: snap.rows)
        return true
    }

    private func hasInTmux(_ size: (columns: Int, rows: Int)) async -> Bool {
        let snap = ioBridge.snapshot()
        guard let conn = snap.connection, DiscoveryScripts.isValidPaneID(snap.paneID),
              let answer = try? await conn.sendCommand("display-message -p -t \(snap.paneID) \"#{pane_width}x#{pane_height}\"", timeout: 0.6)
        else { return false }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines) == "\(size.columns)x\(size.rows)"
    }

    public func focus(in window: NSWindow?) {
        guard let window else { return }
        terminalView.fitToSize()
        if !terminalView.acquireProgrammaticFocus() {
            window.makeFirstResponder(terminalView)
        }
        if fallbackSlot == nil, activeConnection != nil {
            let shouldRehydrate = needsRehydrateWhenVisible && activeToken != nil
            if shouldRehydrate {
                needsRehydrateWhenVisible = false
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.resumeIfPaused()
                if shouldRehydrate {
                    await self.rehydrate()
                }
            }
        }
    }

    public func scrollPage(up: Bool) {
        TerminalPaging.scroll(
            terminalView,
            up: up,
            scrollbar: scrollbar,
            foreground: target.provider.isAgent ? target.provider.rawValue : target.pane.fgCommand
        )
    }

    public func sendInput(_ data: Data) {
        if let fallbackSlot {
            fallbackSlot.sendInput(data)
            return
        }
        guard !data.isEmpty else { return }
        ioBridge.submitInput(data)
    }

    public func terminate() { terminate(leavingConnectionTo: nil) }

    /// The connection ends with its last terminal. When `heir` has only just begun, this one keeps it until then, also for what tmux
    /// is still to be told.
    func terminate(leavingConnectionTo heir: TmuxCCSlot?) {
        guard !didTerminate else { return }
        didTerminate = true
        switchEpoch &+= 1
        ioBridge.stopSender()
        lifecycleTask?.cancel()
        lifecycleTask = nil
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        terminalView.setSurfaceVisible(false)

        if let fallbackSlot {
            self.fallbackSlot = nil
            fallbackSlot.terminate()
            setConnectionState(.disconnected)
            return
        }

        let key = activeKey
        let token = activeToken
        activeKey = nil
        activeToken = nil
        activeConnection = nil
        memorySession = nil
        (terminalView as? LinkTerminalView)?.output = nil
        ioBridge.clearTarget()
        ioBridge.resetFilter()
        setConnectionState(.disconnected)

        if let key, let token {
            let manager = sessionManager
            Task.detached(priority: .utility) {
                let end = ContinuousClock.now + .seconds(5)
                while .now < end, await heir?.isWaitingForConnection == true { try? await Task.sleep(for: .milliseconds(20)) }
                await manager.releaseSubscriber(for: key, token: token)
            }
        }
    }

    private var isWaitingForConnection: Bool { didStart && !didTerminate && fallbackSlot == nil && activeToken == nil }

    // MARK: - Private Helpers

    private func configureInMemorySession() {
        guard memorySession == nil else { return }
        let bridge = ioBridge
        let deliverInput: @Sendable (Data) -> Void = { bytes in
            guard !bytes.isEmpty else { return }
            bridge.submitInput(bytes)
        }
        let output = TerminalOutput(
            write: { data in
                let cleaned = bridge.filterInput(data, onDeferredFlush: deliverInput)
                deliverInput(cleaned)
            },
            resize: { [weak self] viewport in
                let cols = Int(viewport.columns)
                let rows = Int(viewport.rows)
                bridge.updateSize(columns: cols, rows: rows)
                let snap = bridge.snapshot()
                Task { @MainActor [weak self] in
                    guard let self, !self.didTerminate else { return }
                    if !snap.paneID.isEmpty {
                        self.onViewportSizeChange?(snap.paneID, cols, rows)
                    }
                    guard self.managesWindowSize, !self.isSyncing, let conn = snap.connection, !snap.paneID.isEmpty else { return }
                    self.resizeDebounceTask?.cancel()
                    self.resizeDebounceTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(120))
                        guard !Task.isCancelled, let self, !self.didTerminate else { return }
                        self.resizeDebounceTask = nil
                        await conn.setPaneViewportSize(paneID: snap.paneID, columns: cols, rows: rows)
                    }
                }
            }
        )
        let session = output.session
        self.memorySession = session
        (terminalView as? LinkTerminalView)?.output = output
        terminalView.configuration = TerminalSurfaceOptions(
            backend: .inMemory(session),
            workingDirectory: nil,
            context: .split
        )
        terminalView.fitToSize()
    }

    private func attachControlMode(to item: AgentItem, expectedEpoch: UInt64, bridgeEpoch: UInt64) async {
        let key = CCSessionKey(hostID: item.pane.hostID, session: item.pane.session)
        let host = hostConfig
        do {
            let conn = try await sessionManager.acquireConnection(host: host, session: item.pane.session)
            guard !didTerminate, switchEpoch == expectedEpoch else {
                await sessionManager.finishAcquire(for: key, connection: conn, subscribed: false)
                return
            }
            activeConnection = conn
            activeKey = key
            await subscribe(on: conn, key: key, item: item, expectedEpoch: expectedEpoch, bridgeEpoch: bridgeEpoch, ownsAcquireHold: true)
        } catch {
            guard !didTerminate, switchEpoch == expectedEpoch else { return }
            NSLog("Nekox control mode failed for %@, falling back to grouped PTY: %@", item.key, String(describing: error))
            activateFallback(for: item)
        }
    }

    private func subscribe(
        on conn: TmuxCCConnection,
        key: CCSessionKey,
        item: AgentItem,
        expectedEpoch: UInt64,
        bridgeEpoch: UInt64,
        ownsAcquireHold: Bool
    ) async {
        guard !didTerminate, switchEpoch == expectedEpoch else {
            if ownsAcquireHold {
                await sessionManager.finishAcquire(for: key, connection: conn, subscribed: false)
            }
            return
        }
        let output = output
        output?.follow(item)
        let paneID = item.pane.paneID
        guard ioBridge.bindTargetAndFlushPending(connection: conn, paneID: paneID, expectedEpoch: bridgeEpoch) else {
            if ownsAcquireHold {
                await sessionManager.finishAcquire(for: key, connection: conn, subscribed: false)
            }
            return
        }
        needsRehydrateWhenVisible = false
        hasCompletedInitialSubscribe = false
        lastObservedConnectionState = .disconnected

        let snap = ioBridge.snapshot()
        let initialViewport: (columns: Int, rows: Int)? = (managesWindowSize && snap.columns > 1 && snap.rows > 1)
            ? (snap.columns, snap.rows)
            : nil

        do {
            let bridge = ioBridge
            let token = try await conn.subscribe(
                paneID: paneID,
                hydrate: true,
                initialViewport: initialViewport,
                onOutput: { [weak output, bridge] data in
                    guard bridge.isCurrentEpoch(bridgeEpoch) else { return }
                    output?.receive(data, of: item.key)
                },
                onPauseChange: { [weak self, bridge] paused in
                    guard bridge.isCurrentEpoch(bridgeEpoch) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, !self.didTerminate, self.fallbackSlot == nil, self.switchEpoch == expectedEpoch else { return }
                        if paused {
                            if self.isVisibleNow {
                                await self.resumeIfPaused()
                            } else {
                                self.needsRehydrateWhenVisible = true
                            }
                        } else {
                            if self.isVisibleNow {
                                self.needsRehydrateWhenVisible = false
                                await self.rehydrate()
                            } else {
                                self.needsRehydrateWhenVisible = true
                            }
                        }
                    }
                },
                onConnectionStateChange: { [weak self, bridge] newState in
                    guard bridge.isCurrentEpoch(bridgeEpoch) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, !self.didTerminate, self.fallbackSlot == nil, self.switchEpoch == expectedEpoch else { return }
                        let previousState = self.lastObservedConnectionState
                        self.lastObservedConnectionState = newState
                        self.setConnectionState(newState)
                        if newState == .connected,
                           (previousState == .reconnecting || previousState == .disconnected),
                           self.hasCompletedInitialSubscribe
                        {
                            if self.isVisibleNow {
                                self.needsRehydrateWhenVisible = false
                                await self.rehydrate()
                            } else {
                                self.needsRehydrateWhenVisible = true
                            }
                        }
                    }
                }
            )
            if ownsAcquireHold {
                await sessionManager.finishAcquire(for: key, connection: conn, subscribed: true)
            }
            guard !didTerminate, switchEpoch == expectedEpoch else {
                await sessionManager.releaseSubscriber(for: key, token: token)
                return
            }
            activeToken = token
            cachedKeymap = await conn.keymap
            guard !didTerminate, switchEpoch == expectedEpoch else { return }
            let connState = await conn.state
            guard !didTerminate, switchEpoch == expectedEpoch else { return }
            hasCompletedInitialSubscribe = true
            lastObservedConnectionState = connState
            setConnectionState(connState)
            setLoading(false)

            let resolvedWindowID = await conn.windowID(forPane: paneID)
            guard !didTerminate, switchEpoch == expectedEpoch else { return }
            let postSnap = ioBridge.snapshot()
            if managesWindowSize, postSnap.columns > 1 && postSnap.rows > 1 {
                await conn.setPaneViewportSize(paneID: paneID, columns: postSnap.columns, rows: postSnap.rows)
                guard !didTerminate, switchEpoch == expectedEpoch else { return }
            } else if postSnap.columns > 1, postSnap.rows > 1 {
                // Changes from before it had its pane were not told.
                onViewportSizeChange?(paneID, postSnap.columns, postSnap.rows)
            }
            if isVisibleNow {
                terminalView.fitToSize()
                await resumeIfPaused()
            }
            onConnected?(conn, resolvedWindowID, paneID)
        } catch {
            if ownsAcquireHold {
                await sessionManager.finishAcquire(for: key, connection: conn, subscribed: false)
            }
            guard !didTerminate, switchEpoch == expectedEpoch else { return }
            NSLog("Nekox failed to subscribe pane %@, falling back to grouped PTY: %@", paneID, String(describing: error))
            activateFallback(for: item)
        }
    }

    private func resumeIfPaused() async {
        guard !didTerminate, fallbackSlot == nil,
              let conn = activeConnection,
              let paneID = activeToken?.paneID
        else { return }
        if await conn.isPanePaused(paneID) {
            await conn.resumePane(paneID: paneID)
        }
    }

    private func activateFallback(for item: AgentItem) {
        guard !didTerminate, fallbackSlot == nil else { return }
        switchEpoch &+= 1
        ioBridge.stopSender()
        let oldKey = activeKey
        let oldToken = activeToken
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        activeKey = nil
        activeToken = nil
        activeConnection = nil
        memorySession = nil
        (terminalView as? LinkTerminalView)?.output = nil
        ioBridge.clearTarget()
        ioBridge.resetFilter()
        setConnectionState(.disconnected)

        if let oldKey, let oldToken {
            let manager = sessionManager
            Task.detached(priority: .utility) {
                await manager.releaseSubscriber(for: oldKey, token: oldToken)
            }
        }

        let fallback = TmuxTerminalSlot(
            id: id,
            deckID: deckID,
            target: item,
            controller: controller,
            terminalView: terminalView,
            controlDir: controlDir,
            scriptRunner: scriptRunner
        )
        fallback.onTitleChange = { [weak self] newTitle in
            guard let self else { return }
            self.title = newTitle
            self.onTitleChange?(newTitle)
        }
        fallback.onWorkingDirectoryChange = { [weak self] path in
            guard let self else { return }
            self.workingDirectory = path
            self.onWorkingDirectoryChange?(path)
        }
        fallback.onFocusChange = { [weak self] focused in
            self?.onFocusChange?(focused)
        }
        fallback.onExit = { [weak self] status in
            self?.onExit?(status)
        }
        fallback.onLoadingChange = { [weak self] loading in
            self?.setLoading(loading)
        }
        fallback.onHoverLinkChange = { [weak self] url in
            self?.onHoverLinkChange?(url)
        }

        self.fallbackSlot = fallback
        setLoading(fallback.isLoading)
        do {
            try fallback.start()
            if isVisibleNow {
                fallback.setVisible(true)
            }
            if let win = terminalView.window, win.firstResponder === terminalView {
                win.makeFirstResponder(nil)
                _ = terminalView.acquireProgrammaticFocus()
            }
        } catch {
            setLoading(false)
            NSLog("Nekox fallback tmux slot failed to start (%@): %@", item.key, String(describing: error))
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

extension TmuxCCSlot:
    TerminalSurfaceTitleDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceFocusDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalLinkDelegate,
    TerminalSurfaceScrollbarDelegate,
    TerminalSurfaceClipboardConfirmationDelegate
{
    public func terminalDidChangeTitle(_ newTitle: String) {
        guard title.isEmpty else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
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

    public func linkAction(for link: String) -> (() -> Void)? {
        NekoxURLOpener.action(for: link)
    }

    public func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar) {
        self.scrollbar = scrollbar
    }

    public func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        NekoxClipboardConfirmation.handle(request, for: terminalView)
    }
}
