import Darwin
import Foundation

public enum CCConnectionState: String, Sendable, Equatable {
    case connected
    case reconnecting
    case disconnected
}

public enum TmuxCCError: Error, LocalizedError, Sendable, Equatable {
    case notConnected
    case invalidPaneID(String)
    case commandTimedOut(command: String, timeout: TimeInterval)
    case commandFailed(command: String, message: String)
    case handshakeFailed(String)
    case processExited(status: Int32, stderr: String)
    case disconnected

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "tmux control mode is not connected"
        case let .invalidPaneID(id):
            return "invalid pane id: \"\(id)\""
        case let .commandTimedOut(command, timeout):
            return "tmux control command timed out after \(String(format: "%.2f", timeout))s: \(command)"
        case let .commandFailed(command, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "tmux control command failed: \(command)" : trimmed
        case let .handshakeFailed(message):
            return "tmux control mode handshake failed: \(message)"
        case let .processExited(status, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "tmux control process exited with status \(status)"
            }
            return "tmux control process exited (\(status)): \(trimmed)"
        case .disconnected:
            return "tmux control mode disconnected"
        }
    }
}

public struct PaneSubscriptionToken: Sendable, Hashable {
    public let id: UUID
    public let paneID: String

    public init(id: UUID = UUID(), paneID: String) {
        self.id = id
        self.paneID = paneID
    }
}

public struct TmuxWindowLayoutUpdate: Sendable, Equatable {
    public let windowID: String
    public let layout: TmuxParsedLayout
    public let isZoomed: Bool
    public let activePaneID: String?
    /// All panes, where `layout` is only the zoomed one.
    let layoutBehindZoom: TmuxParsedLayout?

    public init(windowID: String, layout: TmuxParsedLayout, isZoomed: Bool, activePaneID: String?) {
        self.init(windowID: windowID, layout: layout, isZoomed: isZoomed, activePaneID: activePaneID, layoutBehindZoom: nil)
    }

    init(windowID: String, layout: TmuxParsedLayout, isZoomed: Bool, activePaneID: String?, layoutBehindZoom: TmuxParsedLayout?) {
        self.layoutBehindZoom = layoutBehindZoom
        self.windowID = windowID
        self.layout = layout
        self.isZoomed = isZoomed
        self.activePaneID = activePaneID
    }
}

private enum CCTransportEvent: Sendable {
    case stdout(Data)
    case stderr(Data)
    case exited(Int32, String)
}

/// Long-lived non-blocking subprocess transport reusing `ShellRunner`'s
/// `DispatchSourceRead` + dedicated `stdinQueue` + exit-drain pattern.
private final class CCProcessTransport: @unchecked Sendable {
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.nekox.tmuxcc.io", qos: .userInteractive)
    private let stdinQueue = DispatchQueue(label: "com.nekox.tmuxcc.stdin", qos: .userInteractive)

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    private var drainTimer: DispatchSourceTimer?
    private var streamContinuation: AsyncStream<CCTransportEvent>.Continuation?

    private var stderrTail = Data()
    private var stdoutEOF = false
    private var stderrEOF = false
    private var processExited = false
    private var exitStatus: Int32 = 0
    private var didClose = false
    private var didFinishStream = false

    let events: AsyncStream<CCTransportEvent>

    init(
        executable: String,
        arguments: [String],
        environment: [String: String]
    ) throws {
        var capturedContinuation: AsyncStream<CCTransportEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.streamContinuation = capturedContinuation

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let inWrite = stdinPipe.fileHandleForWriting
        let outRead = stdoutPipe.fileHandleForReading
        let errRead = stderrPipe.fileHandleForReading

        proc.terminationHandler = { [weak self] terminated in
            guard let transport = self else { return }
            let status = terminated.terminationStatus
            transport.ioQueue.async {
                transport.handleProcessExit(status: status)
            }
        }

        lock.withLock {
            self.process = proc
            self.stdinHandle = inWrite
            self.stdoutHandle = outRead
            self.stderrHandle = errRead
        }

        do {
            try proc.run()
        } catch {
            try? inWrite.close()
            try? stdinPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? outRead.close()
            try? errRead.close()
            lock.withLock {
                self.process = nil
                self.stdinHandle = nil
                self.stdoutHandle = nil
                self.stderrHandle = nil
                self.didFinishStream = true
                let c = self.streamContinuation
                self.streamContinuation = nil
                c?.finish()
            }
            throw ShellRunnerError.launchFailed(error.localizedDescription)
        }

        // Close parent copies of child-facing ends immediately so EOF arrives promptly.
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        installReader(handle: outRead, isStdout: true)
        installReader(handle: errRead, isStdout: false)
    }

    deinit {
        close()
    }

    func write(_ data: Data) {
        guard !data.isEmpty else { return }
        stdinQueue.async { [weak self] in
            guard let self else { return }
            let handle = self.lock.withLock { self.didClose ? nil : self.stdinHandle }
            guard let handle else { return }
            do {
                try handle.write(contentsOf: data)
            } catch {
                // Broken pipe will be observed via EOF / terminationHandler.
            }
        }
    }

    func close(sendingFinalData finalData: Data? = nil) {
        let (proc, sources, inHandle) = lock.withLock { () -> (Process?, [DispatchSourceProtocol], FileHandle?) in
            guard !didClose else { return (nil, [], nil) }
            didClose = true
            let pending: [DispatchSourceProtocol] = [
                drainTimer,
                stdoutSource,
                stderrSource,
            ].compactMap { $0 }
            drainTimer = nil
            stdoutSource = nil
            stderrSource = nil
            let stdin = stdinHandle
            stdinHandle = nil
            return (process, pending, stdin)
        }

        for source in sources {
            source.cancel()
        }

        if let inHandle {
            if let finalData, !finalData.isEmpty {
                stdinQueue.sync {
                    try? inHandle.write(contentsOf: finalData)
                    try? inHandle.close()
                }
            } else {
                stdinQueue.async {
                    try? inHandle.close()
                }
            }
        }

        if let proc, proc.isRunning {
            let pid = proc.processIdentifier
            if let finalData, !finalData.isEmpty {
                // Give tmux a brief window to execute final restore/detach commands before terminating.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.12) {
                    if proc.isRunning {
                        proc.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) {
                            if proc.isRunning, pid > 1 {
                                kill(pid, SIGKILL)
                            }
                        }
                    }
                }
            } else {
                proc.terminate()
                if pid > 1 {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) {
                        if proc.isRunning {
                            kill(pid, SIGKILL)
                        }
                    }
                }
            }
        }

        finishStreamIfNeeded(emitExit: false)
    }

    // MARK: - Serial ioQueue Handlers

    private func installReader(handle: FileHandle, isStdout: Bool) {
        let fd = handle.fileDescriptor
        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.drainStream(fd: fd, isStdout: isStdout)
        }
        source.setCancelHandler { [weak self] in
            try? handle.close()
            self?.lock.withLock {
                if isStdout {
                    self?.stdoutHandle = nil
                } else {
                    self?.stderrHandle = nil
                }
            }
        }

        let shouldResume = lock.withLock { () -> Bool in
            if didClose || didFinishStream { return false }
            if isStdout {
                stdoutSource = source
            } else {
                stderrSource = source
            }
            return true
        }
        if shouldResume {
            source.resume()
        } else {
            source.cancel()
        }
    }

    private func drainStream(fd: Int32, isStdout: Bool) {
        let bufferSize = 32 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var reachedEOF = false

        while true {
            let count = Darwin.read(fd, &buffer, bufferSize)
            if count > 0 {
                let chunk = Data(buffer[..<count])
                let continuation = lock.withLock { () -> AsyncStream<CCTransportEvent>.Continuation? in
                    if !isStdout {
                        stderrTail.append(chunk)
                        if stderrTail.count > 4096 {
                            stderrTail.removeFirst(stderrTail.count - 4096)
                        }
                    }
                    return didFinishStream ? nil : streamContinuation
                }
                if isStdout {
                    continuation?.yield(.stdout(chunk))
                } else {
                    continuation?.yield(.stderr(chunk))
                }
            } else if count == 0 {
                reachedEOF = true
                break
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                reachedEOF = true
                break
            }
        }

        if reachedEOF {
            let (source, shouldFinalize) = lock.withLock { () -> (DispatchSourceRead?, Bool) in
                let src: DispatchSourceRead?
                if isStdout {
                    stdoutEOF = true
                    src = stdoutSource
                    stdoutSource = nil
                } else {
                    stderrEOF = true
                    src = stderrSource
                    stderrSource = nil
                }
                return (src, !didFinishStream && processExited && stdoutEOF && stderrEOF)
            }
            source?.cancel()
            if shouldFinalize {
                finishStreamIfNeeded(emitExit: true)
            }
        }
    }

    private func handleProcessExit(status: Int32) {
        let (shouldFinalizeNow, shouldScheduleDrain) = lock.withLock { () -> (Bool, Bool) in
            if didFinishStream { return (false, false) }
            processExited = true
            exitStatus = status
            if stdoutEOF && stderrEOF {
                return (true, false)
            }
            return (false, drainTimer == nil)
        }

        if shouldFinalizeNow {
            finishStreamIfNeeded(emitExit: true)
            return
        }

        if shouldScheduleDrain {
            let timer = DispatchSource.makeTimerSource(queue: ioQueue)
            timer.schedule(deadline: .now() + 0.2)
            timer.setEventHandler { [weak self] in
                self?.forceDrainAndFinalize()
            }
            let shouldResume = lock.withLock { () -> Bool in
                if didFinishStream || (stdoutEOF && stderrEOF) {
                    return false
                }
                drainTimer = timer
                return true
            }
            if shouldResume {
                timer.resume()
            } else {
                timer.cancel()
            }
        }
    }

    private func forceDrainAndFinalize() {
        let (outHandle, errHandle) = lock.withLock { () -> (FileHandle?, FileHandle?) in
            guard !didFinishStream else { return (nil, nil) }
            return (stdoutEOF ? nil : stdoutHandle, stderrEOF ? nil : stderrHandle)
        }
        if let outHandle {
            drainStream(fd: outHandle.fileDescriptor, isStdout: true)
        }
        if let errHandle {
            drainStream(fd: errHandle.fileDescriptor, isStdout: false)
        }
        finishStreamIfNeeded(emitExit: true)
    }

    private func finishStreamIfNeeded(emitExit: Bool) {
        let payload = lock.withLock { () -> (AsyncStream<CCTransportEvent>.Continuation?, Int32, String, [DispatchSourceProtocol])? in
            guard !didFinishStream else { return nil }
            didFinishStream = true
            let sources: [DispatchSourceProtocol] = [
                drainTimer,
                stdoutSource,
                stderrSource,
            ].compactMap { $0 }
            drainTimer = nil
            stdoutSource = nil
            stderrSource = nil
            let cont = streamContinuation
            streamContinuation = nil
            let errText = String(decoding: stderrTail, as: UTF8.self)
            return (cont, exitStatus, errText, sources)
        }
        guard let payload else { return }

        for source in payload.3 {
            source.cancel()
        }
        if emitExit {
            payload.0?.yield(.exited(payload.1, payload.2))
        }
        payload.0?.finish()
    }
}

/// Manages a single long-lived tmux Control Mode (`-C`) connection for `(host, session)`.
public actor TmuxCCConnection {
    private final class PendingCommand {
        let id = UUID()
        let command: String
        var clearHydrationBufferFor: (tokenID: UUID, generation: UInt64)?
        var onComplete: ((Result<String, Error>) -> Void)?
        var timeoutTask: Task<Void, Never>?
        var timedOut = false

        init(
            command: String,
            clearHydrationBufferFor: (tokenID: UUID, generation: UInt64)? = nil,
            onComplete: ((Result<String, Error>) -> Void)?
        ) {
            self.command = command
            self.clearHydrationBufferFor = clearHydrationBufferFor
            self.onComplete = onComplete
        }
    }

    private struct PaneSubscriber {
        let token: PaneSubscriptionToken
        let onOutput: @Sendable (Data) -> Void
        let onPauseChange: (@Sendable (Bool) -> Void)?
        let onConnectionStateChange: (@Sendable (CCConnectionState) -> Void)?
        var isHydrating: Bool
        var hydrationGeneration: UInt64 = 0
        var bufferedChunks: [Data]
        var passthroughUnwrapper = TmuxPassthroughUnwrapper()
    }

    public let host: HostConfig
    public let session: String
    public let controlDir: String
    public let handshakeTimeout: TimeInterval
    public let structureEventDebounceMs: Int
    public let resizeThrottleMs: Int
    public let reconnectBackoffSchedule: [TimeInterval]

    public private(set) var state: CCConnectionState = .disconnected
    public private(set) var keymap: TmuxKeymap?

    private var onStructureEvent: (@Sendable () -> Void)?
    private var onRawEvent: (@Sendable (TmuxCCEvent) -> Void)?
    private var onStateChange: (@Sendable (CCConnectionState) -> Void)?

    private var transport: CCProcessTransport?
    private var parser = TmuxCCParser()
    private var readLoopTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var structureDebounceTask: Task<Void, Never>?
    private var pendingCommands: [PendingCommand] = []
    private var stderrRecent = ""

    private var subscribers: [UUID: PaneSubscriber] = [:]
    private var layoutObservers: [UUID: (windowID: String, handler: @Sendable (TmuxWindowLayoutUpdate) -> Void)] = [:]
    private var pausedPanes = Set<String>()
    private struct SplitResizeSpec: Equatable {
        let columns: Int
        let rows: Int
        let paneCommands: [String]
    }

    private static let priorWindowSizeOptionName = "@nx_prior_window_size"
    private static let unsetPriorSentinel = "__unset__"

    private var paneToWindowID: [String: String] = [:]
    private var managedWindowPriorSizeOption: [String: String] = [:]
    private var controlClientName: String?
    private var controlSessionID: String?
    private var detachHookIndex: Int?
    private var windowSizeHookSupported = false
    private var detachHookInstalled = false
    private var hookConfirmedWindows: Set<String> = []
    private var pendingHookWindows: [String: String] = [:]
    private var prepareWindowTasks: [String: Task<Bool, Never>] = [:]
    private var lastWindowSizes: [String: (columns: Int, rows: Int)] = [:]
    private var lastSentWindowSizes: [String: (columns: Int, rows: Int)] = [:]
    private var lastSplitSpecs: [String: SplitResizeSpec] = [:]
    private var lastSentSplitSpecs: [String: SplitResizeSpec] = [:]
    private var lastResizeSentAt: [String: ContinuousClock.Instant] = [:]
    private var pendingResizeTasks: [String: Task<Void, Never>] = [:]
    private var isManualDisconnect = false
    private var generation: UInt64 = 0
    #if DEBUG
    private var testHydrationCount: Int = 0
    private var testContinueCommandsSent: [String] = []
    private var testForceHookUnsupported = false
    #endif

    public init(
        host: HostConfig,
        session: String,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        handshakeTimeout: TimeInterval = 5.0,
        structureEventDebounceMs: Int = 150,
        resizeThrottleMs: Int = 50,
        reconnectBackoffSchedule: [TimeInterval] = [1.0, 2.0, 4.0, 8.0, 15.0],
        onStructureEvent: (@Sendable () -> Void)? = nil,
        onRawEvent: (@Sendable (TmuxCCEvent) -> Void)? = nil,
        onStateChange: (@Sendable (CCConnectionState) -> Void)? = nil
    ) {
        self.host = host
        self.session = session
        self.controlDir = controlDir
        self.handshakeTimeout = max(0.5, handshakeTimeout)
        self.structureEventDebounceMs = max(0, structureEventDebounceMs)
        self.resizeThrottleMs = max(0, resizeThrottleMs)
        self.reconnectBackoffSchedule = reconnectBackoffSchedule.isEmpty ? [1.0, 2.0, 4.0, 15.0] : reconnectBackoffSchedule
        self.onStructureEvent = onStructureEvent
        self.onRawEvent = onRawEvent
        self.onStateChange = onStateChange
    }

    public var subscriberCount: Int {
        subscribers.count
    }

    public func setOnStructureEvent(_ handler: (@Sendable () -> Void)?) {
        onStructureEvent = handler
    }

    public func setOnRawEvent(_ handler: (@Sendable (TmuxCCEvent) -> Void)?) {
        onRawEvent = handler
    }

    public func setOnStateChange(_ handler: (@Sendable (CCConnectionState) -> Void)?) {
        onStateChange = handler
    }

    // MARK: - Lifecycle

    public func connect() async throws {
        if state == .connected, transport != nil {
            return
        }
        isManualDisconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        try await establishConnection()
    }

    public func disconnect() {
        isManualDisconnect = true
        generation &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
        structureDebounceTask?.cancel()
        structureDebounceTask = nil
        for task in pendingResizeTasks.values {
            task.cancel()
        }
        pendingResizeTasks.removeAll()
        readLoopTask?.cancel()
        readLoopTask = nil

        if let currentTransport = transport {
            var finalScript = ""
            for (winID, prior) in managedWindowPriorSizeOption.sorted(by: { $0.key < $1.key })
                where DiscoveryScripts.isValidWindowID(winID)
            {
                finalScript += Self.buildRestoreWindowSizeCommand(windowID: winID, priorOption: prior) + "\n"
                finalScript += Self.buildUnsetPriorMarkerCommand(windowID: winID) + "\n"
            }
            if detachHookInstalled,
               let sessionID = controlSessionID,
               let hookIndex = detachHookIndex
            {
                finalScript += Self.buildUnsetDetachHookCommand(sessionID: sessionID, hookIndex: hookIndex) + "\n"
            }
            finalScript += "detach-client\n"
            currentTransport.close(sendingFinalData: Data(finalScript.utf8))
            transport = nil
        }

        failAllPendingCommands(with: TmuxCCError.disconnected)
        parser.reset()
        pausedPanes.removeAll()
        resetWindowSizingState(clearDesiredSizes: true)
        setState(.disconnected)
    }

    // MARK: - Commands & Input

    @discardableResult
    public func sendCommand(_ command: String, timeout: TimeInterval = 5.0) async throws -> String {
        let cleanCmd = command.trimmingCharacters(in: .newlines)
        guard let currentTransport = transport else {
            throw TmuxCCError.notConnected
        }

        return try await withCheckedThrowingContinuation { continuation in
            let entry = PendingCommand(command: cleanCmd) { result in
                continuation.resume(with: result)
            }
            let entryID = entry.id
            if timeout > 0 {
                entry.timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(max(1, Int(timeout * 1000))))
                    } catch {
                        return
                    }
                    await self?.expirePendingCommand(id: entryID, timeout: timeout)
                }
            }
            pendingCommands.append(entry)
            currentTransport.write(Data((cleanCmd + "\n").utf8))
        }
    }

    /// Writes two commands in a single buffer so `tmux -C` executes them back-to-back on its
    /// single-threaded event loop with zero interleaved PTY output between snapshot and cursor query.
    private func sendCommandPair(
        _ first: String,
        _ second: String,
        clearBufferOnSecond: (tokenID: UUID, generation: UInt64)? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> (String, String) {
        let cleanFirst = first.trimmingCharacters(in: .newlines)
        let cleanSecond = second.trimmingCharacters(in: .newlines)
        guard let currentTransport = transport else {
            throw TmuxCCError.notConnected
        }

        return try await withCheckedThrowingContinuation { continuation in
            var firstValue: String?
            var secondValue: String?
            var finished = false
            var firstEntryRef: PendingCommand?
            var secondEntryRef: PendingCommand?

            func cancelTimeouts() {
                firstEntryRef?.timeoutTask?.cancel()
                firstEntryRef?.timeoutTask = nil
                secondEntryRef?.timeoutTask?.cancel()
                secondEntryRef?.timeoutTask = nil
            }

            func finishFailure(_ error: Error) {
                guard !finished else { return }
                finished = true
                cancelTimeouts()
                continuation.resume(throwing: error)
            }

            func finishIfReady() {
                guard !finished, let a = firstValue, let b = secondValue else { return }
                finished = true
                cancelTimeouts()
                continuation.resume(returning: (a, b))
            }

            let firstEntry = PendingCommand(command: cleanFirst) { result in
                switch result {
                case let .success(text):
                    firstValue = text
                    finishIfReady()
                case let .failure(error):
                    finishFailure(error)
                }
            }
            let secondEntry = PendingCommand(
                command: cleanSecond,
                clearHydrationBufferFor: clearBufferOnSecond
            ) { result in
                switch result {
                case let .success(text):
                    secondValue = text
                    finishIfReady()
                case let .failure(error):
                    finishFailure(error)
                }
            }
            firstEntryRef = firstEntry
            secondEntryRef = secondEntry

            if timeout > 0 {
                let firstID = firstEntry.id
                let secondID = secondEntry.id
                firstEntry.timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(max(1, Int(timeout * 1000))))
                    } catch {
                        return
                    }
                    await self?.expirePendingCommand(id: firstID, timeout: timeout)
                }
                secondEntry.timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(max(1, Int(timeout * 1000))))
                    } catch {
                        return
                    }
                    await self?.expirePendingCommand(id: secondID, timeout: timeout)
                }
            }

            pendingCommands.append(firstEntry)
            pendingCommands.append(secondEntry)
            currentTransport.write(Data((cleanFirst + "\n" + cleanSecond + "\n").utf8))
        }
    }

    public func sendInput(paneID: String, data: Data) throws {
        guard transport != nil else {
            throw TmuxCCError.notConnected
        }
        let commands = try TmuxCCParser.encodeSendKeysHex(paneID: paneID, data: data, maxChunkBytes: 128)
        for cmd in commands {
            enqueueFireAndForget(cmd)
        }
    }

    // MARK: - Pane Subscriptions & Cold Hydration

    public func subscribe(
        paneID: String,
        hydrate: Bool = true,
        initialViewport: (columns: Int, rows: Int)? = nil,
        onOutput: @escaping @Sendable (Data) -> Void,
        onPauseChange: (@Sendable (Bool) -> Void)? = nil,
        onConnectionStateChange: (@Sendable (CCConnectionState) -> Void)? = nil
    ) async throws -> PaneSubscriptionToken {
        guard DiscoveryScripts.isValidPaneID(paneID) else {
            throw TmuxCCError.invalidPaneID(paneID)
        }

        let token = PaneSubscriptionToken(paneID: paneID)
        let initialGeneration: UInt64 = hydrate ? 1 : 0
        subscribers[token.id] = PaneSubscriber(
            token: token,
            onOutput: onOutput,
            onPauseChange: onPauseChange,
            onConnectionStateChange: onConnectionStateChange,
            isHydrating: hydrate,
            hydrationGeneration: initialGeneration,
            bufferedChunks: []
        )

        onConnectionStateChange?(state)
        if pausedPanes.contains(paneID) {
            onPauseChange?(true)
        }

        if hydrate {
            await hydrateSubscriber(
                tokenID: token.id,
                paneID: paneID,
                initialViewport: initialViewport,
                generation: initialGeneration
            )
        } else if state == .connected {
            if let metaRaw = try? await sendCommand(
                "display-message -p -t \(paneID) \"#{window_id}\"",
                timeout: 2.0
            ) {
                let winID = metaRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                if DiscoveryScripts.isValidWindowID(winID) {
                    paneToWindowID[paneID] = winID
                }
            }
        }

        return token
    }

    public func rehydrate(token: PaneSubscriptionToken) async {
        guard state == .connected, var sub = subscribers[token.id] else { return }
        #if DEBUG
        testHydrationCount &+= 1
        #endif
        sub.hydrationGeneration &+= 1
        let gen = sub.hydrationGeneration
        sub.isHydrating = true
        sub.bufferedChunks.removeAll(keepingCapacity: false)
        subscribers[token.id] = sub
        await hydrateSubscriber(tokenID: token.id, paneID: token.paneID, initialViewport: nil, generation: gen)
    }

    enum PaneKeyMode: Sendable, Equatable {
        case none
        case ext1
        case ext2
    }

    struct PaneHydrationMeta {
        var windowID: String?
        var cursorX: Int
        var cursorY: Int
        var paneWidth: Int
        var paneHeight: Int
        var windowWidth: Int
        var windowHeight: Int
        var windowPanes: Int
        var cursorVisible: Bool
        var alternateOn: Bool
        var bracketPaste: Bool = false
        var keypadCursor: Bool = false
        var keypadApplication: Bool = false
        var mouseStandard: Bool = false
        var mouseButton: Bool = false
        var mouseAll: Bool = false
        var mouseSGR: Bool = false
        var keyMode: PaneKeyMode = .none

        func modeRestorationBytes() -> Data {
            var seq = "\u{1B}[?9;1000;1002;1003;1005;1006l"
            if mouseStandard { seq += "\u{1B}[?1000h" }
            if mouseButton { seq += "\u{1B}[?1002h" }
            if mouseAll { seq += "\u{1B}[?1003h" }
            if mouseSGR { seq += "\u{1B}[?1006h" }
            seq += bracketPaste ? "\u{1B}[?2004h" : "\u{1B}[?2004l"
            seq += keypadCursor ? "\u{1B}[?1h" : "\u{1B}[?1l"
            seq += keypadApplication ? "\u{1B}=" : "\u{1B}>"
            seq += "\u{1B}[<99u\u{1B}[=0;1u"
            switch keyMode {
            case .none:
                seq += "\u{1B}[>4;0m"
            case .ext1:
                seq += "\u{1B}[>4;1m"
            case .ext2:
                seq += "\u{1B}[>4;2m"
            }
            return Data(seq.utf8)
        }
    }

    static func hydrationMetaCommand(for paneID: String) -> String {
        "display-message -p -t \(paneID) \"#{window_id}|#{cursor_x}|#{cursor_y}|#{pane_height}|#{cursor_flag}|#{alternate_on}|#{pane_width}|#{window_width}|#{window_height}|#{window_panes}|#{bracket_paste_flag}|#{keypad_cursor_flag}|#{keypad_flag}|#{mouse_standard_flag}|#{mouse_button_flag}|#{mouse_all_flag}|#{mouse_sgr_flag}|#{pane_key_mode}\""
    }

    static func parseHydrationMeta(_ metaRaw: String) -> PaneHydrationMeta? {
        let trimmed = metaRaw.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        let parts: [String]
        if trimmed.contains("|") {
            parts = trimmed
                .split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            parts = trimmed
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map { String($0) }
        }
        guard let first = parts.first, !first.isEmpty else { return nil }
        let validWinID = DiscoveryScripts.isValidWindowID(first) ? first : nil
        guard parts.count >= 5,
              let cx = Int(parts[1]),
              let cy = Int(parts[2]),
              let ph = Int(parts[3]),
              let cf = Int(parts[4])
        else {
            return nil
        }
        let altOn = parts.count >= 6 ? (parts[5] == "1") : false
        let pw = parts.count >= 7 ? (Int(parts[6]) ?? 0) : 0
        let ww = parts.count >= 8 ? (Int(parts[7]) ?? pw) : pw
        let wh = parts.count >= 9 ? (Int(parts[8]) ?? ph) : ph
        let wp = parts.count >= 10 ? (Int(parts[9]) ?? 1) : 1
        let bracketPaste = parts.count >= 11 ? (parts[10] == "1") : false
        let keypadCursor = parts.count >= 12 ? (parts[11] == "1") : false
        let keypadApplication = parts.count >= 13 ? (parts[12] == "1") : false
        let mouseStandard = parts.count >= 14 ? (parts[13] == "1") : false
        let mouseButton = parts.count >= 15 ? (parts[14] == "1") : false
        let mouseAll = parts.count >= 16 ? (parts[15] == "1") : false
        let mouseSGR = parts.count >= 17 ? (parts[16] == "1") : false
        let keyMode: PaneKeyMode = {
            guard parts.count >= 18 else { return .none }
            switch parts[17].lowercased() {
            case "ext 1": return .ext1
            case "ext 2": return .ext2
            default: return .none
            }
        }()
        return PaneHydrationMeta(
            windowID: validWinID,
            cursorX: cx,
            cursorY: cy,
            paneWidth: pw,
            paneHeight: ph,
            windowWidth: ww,
            windowHeight: wh,
            windowPanes: wp,
            cursorVisible: cf != 0,
            alternateOn: altOn,
            bracketPaste: bracketPaste,
            keypadCursor: keypadCursor,
            keypadApplication: keypadApplication,
            mouseStandard: mouseStandard,
            mouseButton: mouseButton,
            mouseAll: mouseAll,
            mouseSGR: mouseSGR,
            keyMode: keyMode
        )
    }

    private func fetchHydrationMeta(paneID: String) async -> PaneHydrationMeta? {
        guard state == .connected else { return nil }
        guard let metaRaw = try? await sendCommand(
            Self.hydrationMetaCommand(for: paneID),
            timeout: 2.0
        ) else {
            return nil
        }
        let parsed = Self.parseHydrationMeta(metaRaw)
        if let validWinID = parsed?.windowID {
            paneToWindowID[paneID] = validWinID
        }
        return parsed
    }

    private func wrapSynchronizedFrame(_ payload: Data) -> Data {
        guard !payload.isEmpty else { return payload }
        let begin = Data("\u{1B}[?2026h".utf8)
        let end = Data("\u{1B}[?2026l".utf8)
        var wrapped = Data(capacity: begin.count + payload.count + end.count)
        wrapped.append(begin)
        wrapped.append(payload)
        wrapped.append(end)
        return wrapped
    }

    static func formatSnapshotPayload(
        rawSnapshot: String,
        meta: PaneHydrationMeta?,
        alternateOn: Bool
    ) -> Data {
        if alternateOn, let meta {
            var buffer = TmuxCCParser.formatAlternateScreenHydrationOutput(
                rawSnapshot,
                cursorX: meta.cursorX,
                cursorY: meta.cursorY,
                paneHeight: meta.paneHeight,
                cursorVisible: meta.cursorVisible
            )
            buffer.append(meta.modeRestorationBytes())
            return buffer
        }
        var buffer = Data("\u{1B}[?1049l\u{1B}[0m\u{1B}[3J\u{1B}[2J\u{1B}[H".utf8)
        if let meta {
            buffer.append(TmuxCCParser.formatHydrationOutput(
                rawSnapshot,
                cursorX: meta.cursorX,
                cursorY: meta.cursorY,
                paneHeight: meta.paneHeight,
                cursorVisible: meta.cursorVisible
            ))
            buffer.append(meta.modeRestorationBytes())
        } else {
            buffer.append(TmuxCCParser.formatHydrationOutput(rawSnapshot))
        }
        return buffer
    }

    private func hydrateSubscriber(
        tokenID: UUID,
        paneID: String,
        initialViewport: (columns: Int, rows: Int)?,
        generation: UInt64
    ) async {
        var meta = await fetchHydrationMeta(paneID: paneID)

        // Resize single-pane tmux windows immediately BEFORE capturing so TUIs (`agy`, `nvim`)
        // don't get wiped by SIGWINCH immediately after initial hydration.
        if let vp = initialViewport,
           vp.columns > 1,
           vp.rows > 1,
           let current = meta,
           current.windowPanes <= 1,
           let winID = current.windowID
        {
            if current.windowWidth != vp.columns || current.windowHeight != vp.rows {
                if await prepareWindowForManagedResize(windowID: winID) {
                    sendResizeCommand(windowID: winID, columns: vp.columns, rows: vp.rows, key: winID)
                    try? await Task.sleep(for: .milliseconds(160))
                    if let refreshed = await fetchHydrationMeta(paneID: paneID) {
                        meta = refreshed
                    }
                    if var sub = subscribers[tokenID], sub.hydrationGeneration == generation {
                        sub.bufferedChunks.removeAll(keepingCapacity: true)
                        subscribers[tokenID] = sub
                    }
                }
            } else {
                // Record confirmed matching size so immediate post-subscribe setPaneViewportSize deduplicates.
                lastSentWindowSizes[winID] = (current.windowWidth, current.windowHeight)
            }
        }

        let assumedAlternateOn = meta?.alternateOn ?? false
        let metaCmd = Self.hydrationMetaCommand(for: paneID)

        do {
            var captureCmd = assumedAlternateOn
                ? "capture-pane -e -p -t \(paneID)"
                : "capture-pane -e -p -S -300 -t \(paneID)"
            var (rawSnapshot, metaRaw) = try await sendCommandPair(
                captureCmd,
                metaCmd,
                clearBufferOnSecond: (tokenID: tokenID, generation: generation),
                timeout: handshakeTimeout
            )
            var postMeta = Self.parseHydrationMeta(metaRaw)
            if let validWinID = postMeta?.windowID {
                paneToWindowID[paneID] = validWinID
            }

            // If the pane switched between main/alternate screen during the split race, recapture once atomically.
            if let resolvedAlt = postMeta?.alternateOn, resolvedAlt != assumedAlternateOn {
                captureCmd = resolvedAlt
                    ? "capture-pane -e -p -t \(paneID)"
                    : "capture-pane -e -p -S -300 -t \(paneID)"
                (rawSnapshot, metaRaw) = try await sendCommandPair(
                    captureCmd,
                    metaCmd,
                    clearBufferOnSecond: (tokenID: tokenID, generation: generation),
                    timeout: handshakeTimeout
                )
                postMeta = Self.parseHydrationMeta(metaRaw)
                if let validWinID = postMeta?.windowID {
                    paneToWindowID[paneID] = validWinID
                }
            }

            let resolvedMeta = postMeta ?? meta
            let resolvedAlt = resolvedMeta?.alternateOn ?? assumedAlternateOn
            let hydratedData = Self.formatSnapshotPayload(
                rawSnapshot: rawSnapshot,
                meta: resolvedMeta,
                alternateOn: resolvedAlt
            )
            flushHydration(tokenID: tokenID, generation: generation, snapshot: wrapSynchronizedFrame(hydratedData))
        } catch {
            // Retry once with a lightweight visible-only atomic capture so a slow scrollback capture
            // never leaves a blank screen with only the statusline.
            if let (fallbackRaw, fallbackMetaRaw) = try? await sendCommandPair(
                "capture-pane -e -p -t \(paneID)",
                metaCmd,
                clearBufferOnSecond: (tokenID: tokenID, generation: generation),
                timeout: 3.0
            ) {
                let fallbackMeta = Self.parseHydrationMeta(fallbackMetaRaw) ?? meta
                if let validWinID = fallbackMeta?.windowID {
                    paneToWindowID[paneID] = validWinID
                }
                let buffer = Self.formatSnapshotPayload(
                    rawSnapshot: fallbackRaw,
                    meta: fallbackMeta,
                    alternateOn: fallbackMeta?.alternateOn ?? false
                )
                flushHydration(tokenID: tokenID, generation: generation, snapshot: wrapSynchronizedFrame(buffer))
            } else {
                flushHydration(tokenID: tokenID, generation: generation, snapshot: Data())
            }
        }
    }

    @discardableResult
    public func unsubscribe(_ token: PaneSubscriptionToken) -> Int {
        subscribers.removeValue(forKey: token.id)
        if !subscribers.values.contains(where: { $0.token.paneID == token.paneID }) {
            if pausedPanes.remove(token.paneID) != nil,
               transport != nil,
               DiscoveryScripts.isValidPaneID(token.paneID)
            {
                enqueueFireAndForget("refresh-client -A '\(token.paneID):continue'")
            }
        }
        if let winID = paneToWindowID[token.paneID] {
            releaseWindowSizeIfUnused(winID)
        }
        return subscribers.count
    }

    public func isPanePaused(_ paneID: String) -> Bool {
        pausedPanes.contains(paneID)
    }

    public func resumePane(paneID: String) {
        guard DiscoveryScripts.isValidPaneID(paneID), transport != nil else { return }
        pausedPanes.remove(paneID)
        enqueueFireAndForget("refresh-client -A '\(paneID):continue'")
    }

    public func windowID(forPane paneID: String) -> String? {
        paneToWindowID[paneID]
    }

    public func addLayoutObserver(
        windowID: String,
        handler: @escaping @Sendable (TmuxWindowLayoutUpdate) -> Void
    ) -> UUID {
        let id = UUID()
        layoutObservers[id] = (windowID: windowID, handler: handler)
        return id
    }

    public func removeLayoutObserver(_ id: UUID) {
        layoutObservers.removeValue(forKey: id)
    }

    /// The layout that is seen: of a zoomed window only the zoomed pane, if it is this one.
    public func fetchWindowLayout(paneID: String) async -> TmuxWindowLayoutUpdate? {
        guard state == .connected, DiscoveryScripts.isValidPaneID(paneID) else { return nil }
        let sep = DiscoveryScripts.paneFieldSep
        let cmd = "display-message -p -t \(paneID) \"#{window_id}\(sep)#{window_zoomed_flag}\(sep)#{window_visible_layout}\(sep)#{window_layout}\""
        guard let raw = try? await sendCommand(cmd, timeout: 2.5) else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = line.components(separatedBy: sep)
        guard parts.count >= 4 else { return nil }
        let winID = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let isZoomed = parts[1].trimmingCharacters(in: .whitespacesAndNewlines) == "1"
        let visible = TmuxLayoutParser.parse(parts[2])
        let layoutRaw = parts[3...].joined(separator: sep)
        guard DiscoveryScripts.isValidWindowID(winID),
              let parsed = TmuxLayoutParser.parse(layoutRaw)
        else { return nil }
        for leaf in parsed.paneIDs {
            paneToWindowID[leaf] = winID
        }
        let zoomed = visible.flatMap { isZoomed && $0.paneIDs == [paneID] ? $0 : nil }
        return TmuxWindowLayoutUpdate(
            windowID: winID,
            layout: zoomed ?? parsed,
            isZoomed: isZoomed,
            activePaneID: parsed.activePaneID ?? paneID,
            layoutBehindZoom: zoomed == nil ? nil : parsed
        )
    }

    public func runControlCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, transport != nil else { return }
        enqueueFireAndForget(trimmed)
    }

    // MARK: - Throttled Window Sizing

    public func setPaneViewportSize(paneID: String, columns: Int, rows: Int) {
        let winID = paneToWindowID[paneID]
        setWindowSize(windowID: winID, columns: columns, rows: rows)
    }

    /// Sends `resize-window` and awaits tmux's `%begin ... %end` acknowledgment.
    public func setPaneViewportSizeAndWait(paneID: String, columns: Int, rows: Int) async {
        let cols = max(2, columns)
        let rws = max(2, rows)
        guard transport != nil, state == .connected else { return }

        var resolvedWinID = paneToWindowID[paneID].flatMap { DiscoveryScripts.isValidWindowID($0) ? $0 : nil }
        if resolvedWinID == nil, DiscoveryScripts.isValidPaneID(paneID),
           let metaRaw = try? await sendCommand("display-message -p -t \(paneID) \"#{window_id}\"", timeout: 1.5)
        {
            let candidate = metaRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if DiscoveryScripts.isValidWindowID(candidate) {
                paneToWindowID[paneID] = candidate
                resolvedWinID = candidate
            }
        }
        guard let validWinID = resolvedWinID else { return }

        pendingResizeTasks[validWinID]?.cancel()
        pendingResizeTasks.removeValue(forKey: validWinID)
        lastWindowSizes[validWinID] = (cols, rws)
        lastSplitSpecs.removeValue(forKey: validWinID)
        lastSentSplitSpecs.removeValue(forKey: validWinID)

        guard await prepareWindowForManagedResize(windowID: validWinID) else { return }
        guard transport != nil, state == .connected, let prior = managedWindowPriorSizeOption[validWinID] else { return }

        lastResizeSentAt[validWinID] = .now
        lastSentWindowSizes[validWinID] = (cols, rws)

        let marker = Self.encodePriorWindowSizeMarker(prior)
        enqueueFireAndForget("set-window-option -q -t \(validWinID) \(Self.priorWindowSizeOptionName) \(marker)")
        _ = try? await sendCommand(
            "resize-window -t \(validWinID) -x \(cols) -y \(rws)",
            timeout: 1.0
        )
    }

    public func setWindowSize(windowID: String?, columns: Int, rows: Int) {
        guard let validWinID = windowID.flatMap({ DiscoveryScripts.isValidWindowID($0) ? $0 : nil }) else {
            return
        }
        let cols = max(2, columns)
        let rws = max(2, rows)
        lastWindowSizes[validWinID] = (cols, rws)
        lastSplitSpecs.removeValue(forKey: validWinID)
        lastSentSplitSpecs.removeValue(forKey: validWinID)

        guard transport != nil, state == .connected else { return }

        if pendingResizeTasks[validWinID] == nil,
           let sent = lastSentWindowSizes[validWinID],
           sent.columns == cols && sent.rows == rws
        {
            return
        }

        if resizeThrottleMs <= 0 {
            sendResizeCommand(windowID: validWinID, columns: cols, rows: rws, key: validWinID)
            return
        }

        let now = ContinuousClock.now
        let minInterval = Duration.milliseconds(resizeThrottleMs)
        if let lastSent = lastResizeSentAt[validWinID] {
            let elapsed = lastSent.duration(to: now)
            if elapsed < minInterval {
                if pendingResizeTasks[validWinID] == nil {
                    let remaining = minInterval - elapsed
                    pendingResizeTasks[validWinID] = Task { [weak self] in
                        do {
                            try await Task.sleep(for: remaining)
                        } catch {
                            return
                        }
                        await self?.flushPendingResize(key: validWinID, windowID: validWinID)
                    }
                }
                return
            }
        }

        sendResizeCommand(windowID: validWinID, columns: cols, rows: rws, key: validWinID)
    }

    public func setSplitWindowLayoutSize(
        windowID: String,
        columns: Int,
        rows: Int,
        paneResizeCommands: [String]
    ) {
        guard DiscoveryScripts.isValidWindowID(windowID) else { return }
        let cols = max(2, columns)
        let rws = max(2, rows)
        let spec = SplitResizeSpec(columns: cols, rows: rws, paneCommands: paneResizeCommands)
        lastWindowSizes[windowID] = (cols, rws)
        lastSplitSpecs[windowID] = spec

        guard transport != nil, state == .connected else { return }

        if pendingResizeTasks[windowID] == nil,
           lastSentSplitSpecs[windowID] == spec
        {
            return
        }

        if resizeThrottleMs <= 0 {
            sendSplitResizeCommand(windowID: windowID, spec: spec)
            return
        }

        let now = ContinuousClock.now
        let minInterval = Duration.milliseconds(resizeThrottleMs)
        if let lastSent = lastResizeSentAt[windowID] {
            let elapsed = lastSent.duration(to: now)
            if elapsed < minInterval {
                if pendingResizeTasks[windowID] == nil {
                    let remaining = minInterval - elapsed
                    pendingResizeTasks[windowID] = Task { [weak self] in
                        do {
                            try await Task.sleep(for: remaining)
                        } catch {
                            return
                        }
                        await self?.flushPendingResize(key: windowID, windowID: windowID)
                    }
                }
                return
            }
        }

        sendSplitResizeCommand(windowID: windowID, spec: spec)
    }

    // MARK: - Internal Connection Logic

    private func establishConnection() async throws {
        generation &+= 1
        let activeGen = generation

        readLoopTask?.cancel()
        readLoopTask = nil
        if let old = transport {
            old.close()
            transport = nil
        }
        failAllPendingCommands(with: TmuxCCError.disconnected)
        parser.reset()
        stderrRecent = ""
        resetWindowSizingState(clearDesiredSizes: false)
        lastSentWindowSizes.removeAll()
        lastSentSplitSpecs.removeAll()

        let invocation = ShellRunner.buildControlModeInvocation(
            host: host,
            controlDir: controlDir,
            tmuxBin: host.effectiveTmuxBin,
            session: session
        )
        let newTransport = try CCProcessTransport(
            executable: invocation.executable,
            arguments: invocation.arguments,
            environment: invocation.environment
        )
        self.transport = newTransport

        let stream = newTransport.events
        readLoopTask = Task { [weak self] in
            for await event in stream {
                await self?.handleTransportEvent(event, generation: activeGen)
            }
        }

        // Flow-control handshake with ignore-size so Nekox's control-mode client never crushes
        // unshown or newly created windows in the user's tmux session to 80x24.
        do {
            _ = try await sendCommand(
                "refresh-client -f ignore-size,pause-after=5,read-size=65536",
                timeout: handshakeTimeout
            )
        } catch let error as TmuxCCError {
            switch error {
            case .commandFailed:
                // Older tmux rejected one of the flags; fall back quietly without read-size.
                _ = try? await sendCommand("refresh-client -f ignore-size,pause-after=5", timeout: 2.0)
            default:
                cleanupFailedConnection(generation: activeGen)
                throw TmuxCCError.handshakeFailed(error.localizedDescription)
            }
        } catch {
            cleanupFailedConnection(generation: activeGen)
            throw TmuxCCError.handshakeFailed(error.localizedDescription)
        }

        guard generation == activeGen, transport != nil else {
            throw TmuxCCError.handshakeFailed(stderrRecent.isEmpty ? "connection closed during handshake" : stderrRecent)
        }

        setState(.connected)
        await initializeDetachHookSupport()
        await refreshPaneWindowMap()
        await loadKeymap()
        replayLastWindowSizes()
        guard generation == activeGen, transport != nil, state == .connected else {
            throw TmuxCCError.disconnected
        }
    }

    private func loadKeymap() async {
        guard transport != nil, state == .connected else { return }
        let prefixRaw = (try? await sendCommand("show-options -gv prefix", timeout: 2.0)) ?? ""
        let prefix2Raw = (try? await sendCommand("show-options -gv prefix2", timeout: 2.0)) ?? ""
        let prefixKeysRaw = (try? await sendCommand("list-keys -T prefix", timeout: 2.5)) ?? ""
        let rootKeysRaw = (try? await sendCommand("list-keys -T root", timeout: 2.5)) ?? ""
        guard !prefixRaw.isEmpty || !prefixKeysRaw.isEmpty || !rootKeysRaw.isEmpty else { return }
        keymap = TmuxKeymap.parse(
            prefixRaw: prefixRaw,
            prefix2Raw: prefix2Raw,
            prefixKeysRaw: prefixKeysRaw,
            rootKeysRaw: rootKeysRaw
        )
    }

    private func cleanupFailedConnection(generation activeGen: UInt64) {
        guard generation == activeGen else { return }
        readLoopTask?.cancel()
        readLoopTask = nil
        if let current = transport {
            current.close()
            transport = nil
        }
        failAllPendingCommands(with: TmuxCCError.disconnected)
        parser.reset()
    }

    private func refreshPaneWindowMap() async {
        guard transport != nil, state == .connected else { return }
        let cmd = "list-panes -s -t \(Self.tmuxQuote(session)) -F \"#{pane_id} #{window_id}\""
        guard let output = try? await sendCommand(cmd, timeout: 2.5) else { return }
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let paneID = String(parts[0])
            let winID = String(parts[1])
            if DiscoveryScripts.isValidPaneID(paneID), DiscoveryScripts.isValidWindowID(winID) {
                paneToWindowID[paneID] = winID
            }
        }
    }

    private func resetWindowSizingState(clearDesiredSizes: Bool) {
        for task in prepareWindowTasks.values {
            task.cancel()
        }
        prepareWindowTasks.removeAll()
        controlClientName = nil
        controlSessionID = nil
        detachHookIndex = nil
        windowSizeHookSupported = false
        detachHookInstalled = false
        hookConfirmedWindows.removeAll()
        pendingHookWindows.removeAll()
        managedWindowPriorSizeOption.removeAll()
        if clearDesiredSizes {
            lastWindowSizes.removeAll()
            lastSentWindowSizes.removeAll()
            lastSplitSpecs.removeAll()
            lastSentSplitSpecs.removeAll()
        }
    }

    static func isValidSessionID(_ value: String) -> Bool {
        guard value.hasPrefix("$"), value.count >= 2 else { return false }
        return value.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func isSafeControlClientName(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        if value.contains("#{") { return false }
        for scalar in value.unicodeScalars {
            switch scalar {
            case "'", "\"", "\n", "\r", "}", ";", "\\":
                return false
            default:
                if scalar.properties.isWhitespace {
                    return false
                }
            }
        }
        return true
    }

    static func sanitizeWindowSizeOption(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let isValid = trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x2D // -
                || v == 0x5F // _
        }
        return isValid ? trimmed : ""
    }

    static func encodePriorWindowSizeMarker(_ prior: String) -> String {
        let sanitized = sanitizeWindowSizeOption(prior)
        return sanitized.isEmpty ? unsetPriorSentinel : sanitized
    }

    static func decodePriorWindowSizeMarker(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == unsetPriorSentinel {
            return ""
        }
        let sanitized = sanitizeWindowSizeOption(trimmed)
        return sanitized.isEmpty ? nil : sanitized
    }

    static func parseClientDetachedHookIndices(from output: String) -> Set<Int> {
        var indices: Set<Int> = []
        let prefix = "client-detached["
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(prefix),
                  let closeBracket = line.firstIndex(of: "]")
            else { continue }
            let start = line.index(line.startIndex, offsetBy: prefix.count)
            let numberStr = line[start ..< closeBracket]
            if let value = Int(numberStr), !numberStr.isEmpty, numberStr.allSatisfy(\.isASCII) {
                indices.insert(value)
            }
        }
        return indices
    }

    static func allocateDetachHookIndex(avoiding existing: Set<Int>) -> Int {
        for _ in 0 ..< 64 {
            let candidate = Int.random(in: 90_000 ... 999_999)
            if !existing.contains(candidate) {
                return candidate
            }
        }
        var fallback = 90_000
        while existing.contains(fallback) {
            fallback += 1
        }
        return fallback
    }

    static func buildRestoreWindowSizeCommand(windowID: String, priorOption: String) -> String {
        let sanitized = sanitizeWindowSizeOption(priorOption)
        if sanitized.isEmpty {
            return "set-window-option -q -u -t \(windowID) window-size"
        }
        return "set-window-option -q -t \(windowID) window-size \(sanitized)"
    }

    static func buildUnsetPriorMarkerCommand(windowID: String) -> String {
        "set-window-option -q -u -t \(windowID) \(priorWindowSizeOptionName)"
    }

    /// Combined restore clause for use INSIDE a quoted `set-hook "..."` body only.
    /// Direct control-mode stdin commands must be sent one per line so `%begin/%end` stays FIFO-aligned.
    static func buildRestoreWindowCommands(windowID: String, priorOption: String) -> String {
        "\(buildRestoreWindowSizeCommand(windowID: windowID, priorOption: priorOption)) ; \(buildUnsetPriorMarkerCommand(windowID: windowID))"
    }

    static func buildUnsetDetachHookCommand(sessionID: String, hookIndex: Int) -> String {
        "set-hook -u -t \(sessionID) client-detached[\(hookIndex)]"
    }

    static func buildDetachHookCommand(
        sessionID: String,
        clientName: String,
        hookIndex: Int,
        managedWindows: [String: String]
    ) -> String {
        var clauses = managedWindows
            .filter { DiscoveryScripts.isValidWindowID($0.key) }
            .sorted { $0.key < $1.key }
            .map { buildRestoreWindowCommands(windowID: $0.key, priorOption: $0.value) }
        clauses.append(buildUnsetDetachHookCommand(sessionID: sessionID, hookIndex: hookIndex))
        let body = clauses.joined(separator: " ; ")
        return "set-hook -t \(sessionID) client-detached[\(hookIndex)] \"if-shell -F '#{==:#{hook_client},\(clientName)}' '\(body)'\""
    }

    private func initializeDetachHookSupport() async {
        guard transport != nil, state == .connected else { return }
        #if DEBUG
        if testForceHookUnsupported {
            windowSizeHookSupported = false
            return
        }
        #endif

        guard let identityRaw = try? await sendCommand("display-message -p \"#{client_name}|#{session_id}\"", timeout: 2.0) else {
            windowSizeHookSupported = false
            return
        }
        let parts = identityRaw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            windowSizeHookSupported = false
            return
        }
        let clientName = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let sessionID = String(parts[1]).trimmingCharacters(in: .whitespaces)
        guard Self.isSafeControlClientName(clientName), Self.isValidSessionID(sessionID) else {
            windowSizeHookSupported = false
            return
        }

        let hooksOutput: String
        do {
            hooksOutput = try await sendCommand("show-hooks -t \(sessionID)", timeout: 2.0)
        } catch {
            windowSizeHookSupported = false
            return
        }
        guard transport != nil, state == .connected else { return }

        let existing = Self.parseClientDetachedHookIndices(from: hooksOutput)
        let chosen = Self.allocateDetachHookIndex(avoiding: existing)
        controlClientName = clientName
        controlSessionID = sessionID
        detachHookIndex = chosen
        windowSizeHookSupported = true
    }

    private func syncDetachHookFireAndForget() {
        guard transport != nil,
              state == .connected,
              let sessionID = controlSessionID,
              let hookIndex = detachHookIndex,
              let clientName = controlClientName
        else { return }

        let combined = managedWindowPriorSizeOption.merging(pendingHookWindows) { _, new in new }
        if combined.isEmpty {
            if detachHookInstalled {
                enqueueFireAndForget(Self.buildUnsetDetachHookCommand(sessionID: sessionID, hookIndex: hookIndex))
                detachHookInstalled = false
            }
        } else {
            enqueueFireAndForget(Self.buildDetachHookCommand(
                sessionID: sessionID,
                clientName: clientName,
                hookIndex: hookIndex,
                managedWindows: combined
            ))
            detachHookInstalled = true
        }
    }

    private func prepareWindowForManagedResize(windowID: String) async -> Bool {
        guard DiscoveryScripts.isValidWindowID(windowID),
              transport != nil,
              state == .connected,
              windowSizeHookSupported,
              let clientName = controlClientName,
              let sessionID = controlSessionID,
              let hookIndex = detachHookIndex
        else { return false }

        if hookConfirmedWindows.contains(windowID), managedWindowPriorSizeOption[windowID] != nil {
            return true
        }
        if let existingTask = prepareWindowTasks[windowID] {
            return await existingTask.value
        }

        let activeGen = generation
        let taskID = UUID()
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await self.performPrepareWindow(
                windowID: windowID,
                activeGen: activeGen,
                clientName: clientName,
                sessionID: sessionID,
                hookIndex: hookIndex,
                taskID: taskID
            )
        }
        prepareWindowTasks[windowID] = task
        let ok = await task.value
        if prepareWindowTasks[windowID] == task {
            prepareWindowTasks.removeValue(forKey: windowID)
        }
        return ok
    }

    private func performPrepareWindow(
        windowID: String,
        activeGen: UInt64,
        clientName: String,
        sessionID: String,
        hookIndex: Int,
        taskID _: UUID
    ) async -> Bool {
        guard !Task.isCancelled,
              generation == activeGen,
              transport != nil,
              state == .connected,
              windowSizeHookSupported
        else { return false }

        if hookConfirmedWindows.contains(windowID), managedWindowPriorSizeOption[windowID] != nil {
            return true
        }

        let prior: String
        var didWriteMarker = false

        if let existingPrior = managedWindowPriorSizeOption[windowID] {
            prior = existingPrior
        } else {
            let markerRaw: String
            do {
                markerRaw = try await sendCommand(
                    "display-message -p -t \(windowID) \"#{\(Self.priorWindowSizeOptionName)}\"",
                    timeout: 1.5
                )
            } catch {
                return false
            }
            guard !Task.isCancelled,
                  generation == activeGen,
                  transport != nil,
                  state == .connected,
                  windowSizeHookSupported
            else { return false }

            if let decoded = Self.decodePriorWindowSizeMarker(markerRaw) {
                prior = decoded
            } else {
                let rawSize: String
                do {
                    rawSize = try await sendCommand("show-window-options -v -t \(windowID) window-size", timeout: 1.5)
                } catch {
                    return false
                }
                guard !Task.isCancelled,
                      generation == activeGen,
                      transport != nil,
                      state == .connected,
                      windowSizeHookSupported
                else { return false }

                prior = Self.sanitizeWindowSizeOption(rawSize)
                let encoded = Self.encodePriorWindowSizeMarker(prior)
                do {
                    _ = try await sendCommand(
                        "set-window-option -q -t \(windowID) \(Self.priorWindowSizeOptionName) \(encoded)",
                        timeout: 1.5
                    )
                    didWriteMarker = true
                } catch {
                    return false
                }
                guard !Task.isCancelled,
                      generation == activeGen,
                      transport != nil,
                      state == .connected,
                      windowSizeHookSupported
                else {
                    if didWriteMarker, transport != nil, state == .connected {
                        enqueueFireAndForget("set-window-option -q -u -t \(windowID) \(Self.priorWindowSizeOptionName)")
                    }
                    return false
                }
            }
        }

        pendingHookWindows[windowID] = prior
        let hookSnapshot = managedWindowPriorSizeOption.merging(pendingHookWindows) { _, new in new }
        let hookCmd = Self.buildDetachHookCommand(
            sessionID: sessionID,
            clientName: clientName,
            hookIndex: hookIndex,
            managedWindows: hookSnapshot
        )

        do {
            _ = try await sendCommand(hookCmd, timeout: 2.0)
        } catch let error as TmuxCCError {
            pendingHookWindows.removeValue(forKey: windowID)
            if case .commandFailed = error {
                windowSizeHookSupported = false
            }
            if didWriteMarker, transport != nil, state == .connected {
                enqueueFireAndForget("set-window-option -q -u -t \(windowID) \(Self.priorWindowSizeOptionName)")
            }
            return false
        } catch {
            pendingHookWindows.removeValue(forKey: windowID)
            if didWriteMarker, transport != nil, state == .connected {
                enqueueFireAndForget("set-window-option -q -u -t \(windowID) \(Self.priorWindowSizeOptionName)")
            }
            return false
        }

        pendingHookWindows.removeValue(forKey: windowID)

        guard !Task.isCancelled,
              generation == activeGen,
              transport != nil,
              state == .connected,
              windowSizeHookSupported
        else {
            if transport != nil, state == .connected {
                syncDetachHookFireAndForget()
                if didWriteMarker {
                    enqueueFireAndForget("set-window-option -q -u -t \(windowID) \(Self.priorWindowSizeOptionName)")
                }
            }
            return false
        }

        managedWindowPriorSizeOption[windowID] = prior
        hookConfirmedWindows.insert(windowID)
        detachHookInstalled = true

        let currentDesired = managedWindowPriorSizeOption.merging(pendingHookWindows) { _, new in new }
        if Set(hookSnapshot.keys) != Set(currentDesired.keys) {
            syncDetachHookFireAndForget()
        }
        return true
    }

    private func schedulePrepareAndFlushResize(windowID: String) {
        guard DiscoveryScripts.isValidWindowID(windowID),
              windowSizeHookSupported,
              transport != nil,
              state == .connected
        else { return }
        guard prepareWindowTasks[windowID] == nil else { return }
        Task { [weak self] in
            await self?.prepareAndFlushResize(windowID: windowID)
        }
    }

    private func prepareAndFlushResize(windowID: String) async {
        guard await prepareWindowForManagedResize(windowID: windowID) else { return }
        guard transport != nil, state == .connected else { return }
        if let spec = lastSplitSpecs[windowID] {
            if lastSentSplitSpecs[windowID] == spec { return }
            sendSplitResizeCommand(windowID: windowID, spec: spec)
            return
        }
        guard let size = lastWindowSizes[windowID] else { return }
        if let sent = lastSentWindowSizes[windowID],
           sent.columns == size.columns && sent.rows == size.rows
        {
            return
        }
        sendResizeCommand(windowID: windowID, columns: size.columns, rows: size.rows, key: windowID)
    }

    private func releaseWindowSizeIfUnused(_ windowID: String) {
        guard DiscoveryScripts.isValidWindowID(windowID) else { return }
        let stillSubscribed = subscribers.values.contains { paneToWindowID[$0.token.paneID] == windowID }
        guard !stillSubscribed else { return }

        pendingResizeTasks[windowID]?.cancel()
        pendingResizeTasks.removeValue(forKey: windowID)
        prepareWindowTasks[windowID]?.cancel()
        prepareWindowTasks.removeValue(forKey: windowID)
        hookConfirmedWindows.remove(windowID)
        pendingHookWindows.removeValue(forKey: windowID)
        lastWindowSizes.removeValue(forKey: windowID)
        lastSentWindowSizes.removeValue(forKey: windowID)
        lastSplitSpecs.removeValue(forKey: windowID)
        lastSentSplitSpecs.removeValue(forKey: windowID)

        guard let prior = managedWindowPriorSizeOption.removeValue(forKey: windowID) else { return }
        guard transport != nil, state == .connected else { return }
        enqueueFireAndForget(Self.buildRestoreWindowSizeCommand(windowID: windowID, priorOption: prior))
        enqueueFireAndForget(Self.buildUnsetPriorMarkerCommand(windowID: windowID))
        syncDetachHookFireAndForget()
    }

    private func replayLastWindowSizes() {
        let activeWindowIDs = Set(subscribers.values.compactMap { paneToWindowID[$0.token.paneID] })
        for (key, size) in lastWindowSizes where activeWindowIDs.contains(key) {
            if let spec = lastSplitSpecs[key] {
                sendSplitResizeCommand(windowID: key, spec: spec)
            } else {
                sendResizeCommand(windowID: key, columns: size.columns, rows: size.rows, key: key)
            }
        }
    }

    private func enqueueFireAndForget(_ command: String) {
        #if DEBUG
        if command.hasPrefix("refresh-client -A ") {
            if testContinueCommandsSent.count >= 64 {
                testContinueCommandsSent.removeFirst()
            }
            testContinueCommandsSent.append(command)
        }
        #endif
        guard let currentTransport = transport else { return }
        pendingCommands.append(PendingCommand(command: command, onComplete: nil))
        currentTransport.write(Data((command + "\n").utf8))
    }

    private func flushPendingResize(key: String, windowID: String?) {
        pendingResizeTasks.removeValue(forKey: key)
        guard transport != nil, state == .connected else { return }
        if let spec = lastSplitSpecs[key], let validWinID = windowID {
            if lastSentSplitSpecs[key] == spec { return }
            sendSplitResizeCommand(windowID: validWinID, spec: spec)
            return
        }
        guard let size = lastWindowSizes[key] else { return }
        if let sent = lastSentWindowSizes[key], sent.columns == size.columns && sent.rows == size.rows {
            return
        }
        sendResizeCommand(windowID: windowID, columns: size.columns, rows: size.rows, key: key)
    }

    private func sendResizeCommand(windowID: String?, columns: Int, rows: Int, key: String) {
        guard transport != nil,
              let windowID,
              DiscoveryScripts.isValidWindowID(windowID)
        else { return }
        guard hookConfirmedWindows.contains(windowID),
              let prior = managedWindowPriorSizeOption[windowID]
        else {
            schedulePrepareAndFlushResize(windowID: windowID)
            return
        }
        lastResizeSentAt[key] = .now
        lastSentWindowSizes[key] = (columns, rows)
        lastSplitSpecs.removeValue(forKey: key)
        lastSentSplitSpecs.removeValue(forKey: key)
        let marker = Self.encodePriorWindowSizeMarker(prior)
        enqueueFireAndForget("set-window-option -q -t \(windowID) \(Self.priorWindowSizeOptionName) \(marker)")
        enqueueFireAndForget("resize-window -t \(windowID) -x \(columns) -y \(rows)")
    }

    private func sendSplitResizeCommand(windowID: String, spec: SplitResizeSpec) {
        guard transport != nil, DiscoveryScripts.isValidWindowID(windowID) else { return }
        guard hookConfirmedWindows.contains(windowID),
              let prior = managedWindowPriorSizeOption[windowID]
        else {
            schedulePrepareAndFlushResize(windowID: windowID)
            return
        }
        lastResizeSentAt[windowID] = .now
        lastSentWindowSizes[windowID] = (spec.columns, spec.rows)
        lastSentSplitSpecs[windowID] = spec
        let marker = Self.encodePriorWindowSizeMarker(prior)
        enqueueFireAndForget("set-window-option -q -t \(windowID) \(Self.priorWindowSizeOptionName) \(marker)")
        enqueueFireAndForget("resize-window -t \(windowID) -x \(spec.columns) -y \(spec.rows)")
        for cmd in spec.paneCommands {
            enqueueFireAndForget(cmd)
        }
    }

    private func handleTransportEvent(_ event: CCTransportEvent, generation activeGen: UInt64) {
        guard generation == activeGen else { return }
        switch event {
        case let .stdout(data):
            let parsed = parser.feed(data)
            for ccEvent in parsed {
                handleParsedEvent(ccEvent, generation: activeGen)
            }
        case let .stderr(data):
            let chunk = String(decoding: data, as: UTF8.self)
            stderrRecent += chunk
            if stderrRecent.count > 2048 {
                stderrRecent = String(stderrRecent.suffix(2048))
            }
        case let .exited(status, stderr):
            if !stderr.isEmpty {
                stderrRecent = stderr
            }
            handleUnexpectedDisconnect(
                error: TmuxCCError.processExited(status: status, stderr: stderrRecent),
                generation: activeGen
            )
        }
    }

    private func handleParsedEvent(_ event: TmuxCCEvent, generation activeGen: UInt64) {
        onRawEvent?(event)

        switch event {
        case let .commandResponse(response):
            // Ignore unsolicited startup/binding blocks (flags bit 0 == 0).
            guard response.isFromStdin else { return }
            guard !pendingCommands.isEmpty else { return }
            let entry = pendingCommands.removeFirst()
            entry.timeoutTask?.cancel()
            entry.timeoutTask = nil
            // Clear pre-capture buffered %output synchronously on the parser loop right at the
            // atomic capture/meta boundary so chunks arriving AFTER %end (even in the same read)
            // are preserved while pre-capture output already baked into the snapshot is dropped.
            if !response.isError,
               let target = entry.clearHydrationBufferFor,
               var sub = subscribers[target.tokenID],
               sub.hydrationGeneration == target.generation
            {
                sub.bufferedChunks.removeAll(keepingCapacity: true)
                subscribers[target.tokenID] = sub
            }
            guard !entry.timedOut, let onComplete = entry.onComplete else { return }
            entry.onComplete = nil
            if response.isError {
                onComplete(.failure(TmuxCCError.commandFailed(
                    command: entry.command,
                    message: response.text
                )))
            } else {
                onComplete(.success(response.text))
            }

        case let .output(paneID, data):
            deliverOutput(paneID: paneID, data: data)

        case let .extendedOutput(paneID, _, data):
            deliverOutput(paneID: paneID, data: data)

        case let .pause(paneID):
            pausedPanes.insert(paneID)
            notifyPauseChange(paneID: paneID, paused: true)

        case let .continue(paneID):
            pausedPanes.remove(paneID)
            notifyPauseChange(paneID: paneID, paused: false)

        case let .layoutChange(windowID, layoutStr, visibleLayoutStr, flags):
            let isZoomed = flags.contains("Z")
            let primaryRaw = isZoomed ? visibleLayoutStr : layoutStr
            let secondaryRaw = isZoomed ? layoutStr : visibleLayoutStr
            if let parsed = TmuxLayoutParser.parse(primaryRaw) ?? TmuxLayoutParser.parse(secondaryRaw) {
                for leaf in parsed.paneIDs {
                    paneToWindowID[leaf] = windowID
                }
                let update = TmuxWindowLayoutUpdate(
                    windowID: windowID,
                    layout: parsed,
                    isZoomed: isZoomed,
                    activePaneID: parsed.activePaneID,
                    layoutBehindZoom: isZoomed && parsed.paneIDs.count == 1 ? TmuxLayoutParser.parse(layoutStr) : nil
                )
                for observer in layoutObservers.values where observer.windowID == windowID {
                    observer.handler(update)
                }
            }
            scheduleStructureEvent()

        case let .windowClose(windowID), let .unlinkedWindowClose(windowID):
            pendingResizeTasks[windowID]?.cancel()
            pendingResizeTasks.removeValue(forKey: windowID)
            prepareWindowTasks[windowID]?.cancel()
            prepareWindowTasks.removeValue(forKey: windowID)
            hookConfirmedWindows.remove(windowID)
            pendingHookWindows.removeValue(forKey: windowID)
            let wasManaged = managedWindowPriorSizeOption.removeValue(forKey: windowID) != nil
            lastWindowSizes.removeValue(forKey: windowID)
            lastSentWindowSizes.removeValue(forKey: windowID)
            lastSplitSpecs.removeValue(forKey: windowID)
            lastSentSplitSpecs.removeValue(forKey: windowID)
            if wasManaged {
                syncDetachHookFireAndForget()
            }
            scheduleStructureEvent()

        case .windowAdd, .windowRenamed,
             .unlinkedWindowAdd, .unlinkedWindowRenamed,
             .sessionChanged, .sessionsChanged:
            scheduleStructureEvent()

        case let .exit(reason):
            scheduleStructureEvent()
            let lowered = (reason ?? "").lowercased()
            let confirmedSessionEnd = reason != nil && (
                lowered.contains("session")
                    || lowered.contains("server exited")
                    || lowered.contains("no sessions")
            )
            if confirmedSessionEnd {
                if let dead = transport {
                    dead.close()
                    transport = nil
                }
                failAllPendingCommands(with: TmuxCCError.disconnected)
                parser.reset()
                pausedPanes.removeAll()
                resetWindowSizingState(clearDesiredSizes: false)
                lastSentWindowSizes.removeAll()
                lastSentSplitSpecs.removeAll()
                setState(.disconnected)
                return
            }
            let msg = reason ?? "tmux control mode detached"
            handleUnexpectedDisconnect(
                error: TmuxCCError.processExited(status: 0, stderr: msg),
                generation: activeGen
            )
        }
    }

    private func deliverOutput(paneID: String, data: Data) {
        guard !data.isEmpty else { return }
        for id in Array(subscribers.keys) {
            guard var sub = subscribers[id], sub.token.paneID == paneID else { continue }
            let unwrapped = sub.passthroughUnwrapper.feed(data)
            if sub.isHydrating {
                if !unwrapped.isEmpty {
                    sub.bufferedChunks.append(unwrapped)
                }
                subscribers[id] = sub
            } else {
                subscribers[id] = sub
                if !unwrapped.isEmpty {
                    sub.onOutput(unwrapped)
                }
            }
        }
    }

    private func flushHydration(tokenID: UUID, generation: UInt64, snapshot: Data) {
        guard var sub = subscribers[tokenID], sub.hydrationGeneration == generation else { return }
        let pending = sub.bufferedChunks
        sub.bufferedChunks.removeAll(keepingCapacity: false)
        sub.isHydrating = false
        subscribers[tokenID] = sub

        if !snapshot.isEmpty {
            sub.onOutput(snapshot)
        }
        for chunk in pending where !chunk.isEmpty {
            sub.onOutput(chunk)
        }
    }

    private func notifyPauseChange(paneID: String, paused: Bool) {
        for sub in subscribers.values where sub.token.paneID == paneID {
            sub.onPauseChange?(paused)
        }
    }

    private func scheduleStructureEvent() {
        structureDebounceTask?.cancel()
        let delayMs = structureEventDebounceMs
        if delayMs == 0 {
            onStructureEvent?()
            return
        }
        structureDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(delayMs))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.fireStructureEvent()
        }
    }

    private func fireStructureEvent() {
        onStructureEvent?()
    }

    private func expirePendingCommand(id: UUID, timeout: TimeInterval) {
        guard let idx = pendingCommands.firstIndex(where: { $0.id == id }) else { return }
        let entry = pendingCommands[idx]
        guard !entry.timedOut, let onComplete = entry.onComplete else { return }
        // Keep a tombstone in `pendingCommands` so later `%end` frames stay FIFO-aligned.
        entry.timedOut = true
        entry.timeoutTask = nil
        entry.onComplete = nil
        onComplete(.failure(TmuxCCError.commandTimedOut(command: entry.command, timeout: timeout)))
    }

    private func failAllPendingCommands(with error: Error) {
        let pending = pendingCommands
        pendingCommands.removeAll()
        for entry in pending {
            entry.timeoutTask?.cancel()
            entry.timeoutTask = nil
            if !entry.timedOut, let onComplete = entry.onComplete {
                entry.onComplete = nil
                onComplete(.failure(error))
            }
        }
    }

    // MARK: - Internal Test Hooks

    func testRegisterHydratingSubscriber(
        paneID: String,
        generation: UInt64,
        onOutput: @escaping @Sendable (Data) -> Void
    ) -> PaneSubscriptionToken {
        let token = PaneSubscriptionToken(paneID: paneID)
        subscribers[token.id] = PaneSubscriber(
            token: token,
            onOutput: onOutput,
            onPauseChange: nil,
            onConnectionStateChange: nil,
            isHydrating: true,
            hydrationGeneration: generation,
            bufferedChunks: []
        )
        return token
    }

    func testEnqueuePendingCommand(
        _ command: String,
        clearHydrationBufferFor target: (tokenID: UUID, generation: UInt64)? = nil
    ) {
        pendingCommands.append(PendingCommand(
            command: command,
            clearHydrationBufferFor: target,
            onComplete: nil
        ))
    }

    func testFeedEvent(_ event: TmuxCCEvent) {
        handleParsedEvent(event, generation: generation)
    }

    func testFlushHydration(tokenID: UUID, generation: UInt64, snapshot: Data) {
        flushHydration(tokenID: tokenID, generation: generation, snapshot: snapshot)
    }

    func testHasSplitSpec(windowID: String) -> Bool {
        lastSplitSpecs[windowID] != nil || lastSentSplitSpecs[windowID] != nil
    }

    func testRegisterPausedPaneForTest(_ paneID: String) {
        pausedPanes.insert(paneID)
    }

    func testSentCommandsSnapshot() -> [String] {
        pendingCommands.map(\.command)
    }

    #if DEBUG
    func testHydrationCounter() -> Int {
        testHydrationCount
    }

    func testContinueCommands() -> [String] {
        testContinueCommandsSent
    }

    func testSetForceHookUnsupported(_ value: Bool) {
        testForceHookUnsupported = value
    }

    func testDetachHookIndex() -> Int? {
        detachHookIndex
    }

    func testWindowSizeHookSupported() -> Bool {
        windowSizeHookSupported
    }
    #endif

    private func handleUnexpectedDisconnect(error: Error, generation activeGen: UInt64) {
        guard generation == activeGen else { return }
        if let dead = transport {
            dead.close()
            transport = nil
        }
        failAllPendingCommands(with: error)
        parser.reset()
        pausedPanes.removeAll()
        resetWindowSizingState(clearDesiredSizes: false)
        lastSentWindowSizes.removeAll()
        lastSentSplitSpecs.removeAll()

        // If disconnected manually or nobody is subscribed, stay disconnected cleanly.
        guard !isManualDisconnect, !subscribers.isEmpty else {
            setState(.disconnected)
            return
        }

        // Keep subscribers alive with their existing InMemoryTerminalSession buffers while reconnecting.
        setState(.reconnecting)
        startReconnectLoopIfNeeded()
    }

    private func startReconnectLoopIfNeeded() {
        guard reconnectTask == nil, !isManualDisconnect, !subscribers.isEmpty else { return }
        reconnectTask = Task { [weak self] in
            await self?.runReconnectLoop()
        }
    }

    private func runReconnectLoop() async {
        defer {
            reconnectTask = nil
            if !Task.isCancelled && !isManualDisconnect && !subscribers.isEmpty && state != .connected {
                startReconnectLoopIfNeeded()
            }
        }
        var attempt = 0

        while !Task.isCancelled {
            guard !isManualDisconnect, !subscribers.isEmpty else {
                setState(.disconnected)
                return
            }
            let delayIndex = min(attempt, reconnectBackoffSchedule.count - 1)
            let delaySeconds = max(0.05, reconnectBackoffSchedule[delayIndex])
            attempt += 1

            do {
                try await Task.sleep(for: .milliseconds(Int(delaySeconds * 1000)))
            } catch {
                return
            }

            guard !Task.isCancelled, !isManualDisconnect, !subscribers.isEmpty else {
                return
            }

            do {
                try await establishConnection()
                scheduleStructureEvent()
                return
            } catch {
                setState(.reconnecting)
            }
        }
    }

    private func setState(_ newState: CCConnectionState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
        for sub in subscribers.values {
            sub.onConnectionStateChange?(newState)
        }
    }

    private static func tmuxQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
        return "\"\(escaped)\""
    }
}
