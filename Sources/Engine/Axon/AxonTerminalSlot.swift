import AppKit
import Foundation
import GhosttyTerminal
import os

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

@MainActor
private final class AxonInteractiveTerminalView: LinkTerminalView {
    /// Returns true when it took files or an image from the pasteboard.
    var onPasteboard: ((NSPasteboard, _ isDrop: Bool) -> Bool)?
    /// Agents bind Ctrl+V to "paste image", which reads the clipboard of the remote host.
    var controlVPastesImage: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self,
           event.charactersIgnoringModifiers?.lowercased() == "v"
        {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == .command || (modifiers == .control && controlVPastesImage?() == true),
               onPasteboard?(.general, false) == true
            {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if onPasteboard?(.general, false) == true { return }
        super.paste(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if onPasteboard?(sender.draggingPasteboard, true) == true { return true }
        return super.performDragOperation(sender)
    }
}

@MainActor
private final class AxonViewportContainerView: NSView {
    var onBoundsChange: (() -> Void)?
    var onMouseDown: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        onBoundsChange?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onBoundsChange?()
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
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
    private let viewportContainerView: AxonViewportContainerView
    private let interactiveTerminalView: AxonInteractiveTerminalView
    public var terminalView: TerminalView { interactiveTerminalView }
    public var nsView: NSView? { viewportContainerView }
    public var isRunning: Bool { !didTerminate }

    public var onTitleChange: ((String) -> Void)?
    public var onWorkingDirectoryChange: ((String) -> Void)?
    public var onFocusChange: ((Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onLoadingChange: ((Bool) -> Void)?
    public var onHoverLinkChange: ((String?) -> Void)?
    /// Gets the path of a Markdown document the user ⌘-clicked, as it is on the screen.
    var onOpenDocument: ((String) -> Void)?
    private var scrollbar: TerminalScrollbar?
    public var onConnectionStateChange: ((CCConnectionState) -> Void)?
    public var onViewportSizeChange: ((String, Int, Int) -> Void)?

    public private(set) var lastViewportSize: (columns: Int, rows: Int) = (80, 24)
    public private(set) var serverViewportSize: (columns: Int, rows: Int)?
    private var lastRequestedServerSize: (columns: Int, rows: Int)?
    private var pendingReclaim: (server: (columns: Int, rows: Int), target: (columns: Int, rows: Int))?
    /// Grid Ghostty last reported for `terminalView`. It must match the server grid, or output is garbled.
    private(set) var reportedGrid: (columns: Int, rows: Int)?
    private static let paddingXPt = CGFloat(ThemePresets.terminalPaddingX * 2)
    private static let paddingYPt = CGFloat(ThemePresets.terminalPaddingY * 2)
    private var lastCellMetrics: (cellWidthPt: CGFloat, cellHeightPt: CGFloat)?
    /// Grid Ghostty's parser really uses. It follows `reportedGrid` a few dozen milliseconds later.
    private var appliedGrid: (columns: Int, rows: Int)?
    /// Output held back until the parser has the grid it was made for. Nil when nothing is held.
    private var heldOutput: HeldOutput?
    /// More than this is not kept for a selection. Showing it all at once would take too long.
    static let heldOutputSizeLimit = 1 << 20
    private var heldOutputTimeout: Task<Void, Never>?
    private static let heldOutputLimit: Duration = .milliseconds(400)

    private struct HeldOutput {
        private(set) var parts: [Data]
        /// Of what came after the snapshot.
        private(set) var size = 0

        init(snapshot: Data) { parts = [snapshot] }

        mutating func append(_ bytes: Data) {
            parts.append(bytes)
            size += bytes.count
        }
    }

    /// The size that the server has once it has read everything, and whether its snapshot for that is still to come.
    private var expectedSize: (columns: Int, rows: Int)?
    private var awaitsSnapshot = false
    /// While the size is sent for a split, nothing else sends it.
    private var splitSyncs = 0
    public private(set) var leaseMachine = AxonLeaseStateMachine()

    public private(set) var endpoint: AxonEndpoint
    private let transportFactory: @Sendable (AxonEndpoint) -> any AxonTermTransport
    private let isLocalHost: @MainActor (String) -> Bool
    private let uploader: AxonAttachmentUploader
    var onUploadError: ((String) -> Void)?
    private let isOwner: Bool
    private var subscribedAsOwner: Bool = false
    private var transport: (any AxonTermTransport)?
    private var outboundSender: AxonOutboundSender?
    private var memorySession: InMemoryTerminalSession?
    private var receiveTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var connectionEpoch: UInt64 = 0
    private var resizeDebounceTask: Task<Void, Never>?
    private var gridCheckTask: Task<Void, Never>?
    private(set) var copyModeView: CopyModeView?
    private static let gridLog = Logger(subsystem: "Nekox", category: "grid")
    /// Focus arrived before the server size was known. The next snapshot settles it once.
    private var reclaimOnNextSnapshot = false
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
        isLocalHost: @escaping @MainActor (String) -> Bool = { _ in false },
        uploader: @escaping AxonAttachmentUploader = { endpoint, paneKey, files in
            try await AxonControlClient(endpoint: endpoint).uploadAttachments(paneKey: paneKey, files: files)
        },
        transportFactory: @escaping @Sendable (AxonEndpoint) -> any AxonTermTransport = makeAxonTermTransport
    ) {
        self.isLocalHost = isLocalHost
        self.uploader = uploader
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
        self.viewportContainerView = AxonViewportContainerView(frame: .zero)
        self.interactiveTerminalView = AxonInteractiveTerminalView(frame: .zero)
        super.init()

        interactiveTerminalView.delegate = self
        interactiveTerminalView.controller = controller
        interactiveTerminalView.translatesAutoresizingMaskIntoConstraints = true
        interactiveTerminalView.setAccessibilityIdentifier("nekox.axon.\(id.uuidString)")
        interactiveTerminalView.setAccessibilityLabel("Axon Terminal \(self.title)")
        viewportContainerView.setAccessibilityIdentifier("nekox.axon.container.\(id.uuidString)")
        viewportContainerView.addSubview(interactiveTerminalView)

        interactiveTerminalView.onMouseUp = { [weak self] in
            guard let self else { return }
            self.showWhatCameDuringTheSelection()
            self.reclaimViewportSizeIfNeeded()
        }
        interactiveTerminalView.onPasteboard = { [weak self] pasteboard, isDrop in
            self?.uploadFiles(from: pasteboard, isDrop: isDrop) ?? false
        }
        interactiveTerminalView.controlVPastesImage = { [weak self] in
            self?.target.provider.isAgent ?? false
        }
        viewportContainerView.onMouseDown = { [weak self] in
            guard let self else { return }
            self.focus(in: self.viewportContainerView.window)
            self.reclaimViewportSizeIfNeeded()
        }
        viewportContainerView.onBoundsChange = { [weak self] in
            self?.handleContainerBoundsChanged()
        }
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
        if !sameKey { endCopyMode() }

        // Unsubscribe previous stream before allocating a fresh monotonic non-zero streamID.
        if let sender = outboundSender, leaseMachine.activeStreamID != 0 {
            let oldID = leaseMachine.activeStreamID
            leaseMachine.markDisconnected()
            sender.discardPending(forStreamID: oldID)
            _ = await sender.sendAndWait(AxonTermFrame(streamID: oldID, payload: .unsubscribe))
            guard !didTerminate, switchEpoch == myEpoch else { return }
        }
        if !sameKey {
            discardHeldOutput()
            interactiveTerminalView.output?.receive(Self.paneSwitchModeResetBytes)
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
            receiveInOrder(Self.keyboardProtocolResetBytes)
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

    /// Gives the server the size at once, and calls back when the pane can be seen with it.
    public func syncViewportNowAndWait(onSettled: (@MainActor () -> Void)? = nil) {
        guard !didTerminate else {
            onSettled?()
            return
        }
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        splitSyncs += 1
        let end = ContinuousClock.now + Repaint.limit
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.splitSyncs -= 1
                onSettled?()
            }
            try? await Task.sleep(for: .milliseconds(16))
            guard !self.didTerminate else { return }
            self.terminalView.fitToSize()
            // A new pane has its connection to make first.
            while !self.didTerminate, self.isLoading || !self.leaseMachine.canSendInteractive, .now < end {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !self.didTerminate else { return }
            self.terminalView.fitToSize()
            self.resizeDebounceTask?.cancel()
            self.resizeDebounceTask = nil
            await self.sendViewportSize()
            await Repaint.wait(until: end) { self.didTerminate || self.isDrawn }
            // If it has not come by now, the size is sent again next time.
            if .now >= end { self.awaitsSnapshot = false }
        }
    }

    private func sendViewportSize() async {
        let target = lastViewportSize
        guard leaseMachine.canSendInteractive, let sender = outboundSender, target.columns >= 2, target.rows >= 2 else { return }
        // Each size makes the program paint once more, so one that is on its way is not sent again.
        if awaitsSnapshot, let expectedSize, expectedSize == target { return }
        let streamID = leaseMachine.activeStreamID
        if let server = serverViewportSize, server != target, let requested = lastRequestedServerSize, requested == target {
            _ = await sender.sendAndWait(AxonTermFrame(streamID: streamID, payload: resize(to: server)))
        }
        lastRequestedServerSize = target
        _ = await sender.sendAndWait(AxonTermFrame(streamID: streamID, payload: resize(to: target)))
    }

    /// Everything that is sent goes through here, so that it is known which snapshot is still to come.
    private func resize(to size: (columns: Int, rows: Int)) -> AxonTermPayload {
        // The server does nothing about a size that it has already.
        if (expectedSize ?? serverViewportSize).map({ $0 == size }) != true { awaitsSnapshot = true }
        expectedSize = size
        return .resize(cols: UInt16(size.columns), rows: UInt16(size.rows))
    }

    /// The server, Ghostty and the view have the same size, and what the server sent for it is in the terminal.
    var isDrawn: Bool {
        guard !awaitsSnapshot, heldOutput == nil, let serverViewportSize, let appliedGrid, let reportedGrid else { return false }
        return serverViewportSize == lastViewportSize && appliedGrid == serverViewportSize && reportedGrid == serverViewportSize
    }

    var isInCopyMode: Bool { copyModeView != nil }

    /// Shows the pane's history over the terminal, which keeps running underneath.
    func beginCopyMode(ansi: String, palette: @escaping @MainActor () -> NekoxThemePalette) {
        guard !didTerminate, copyModeView == nil, let metrics = lastCellMetrics else { return }
        let screen = serverViewportSize ?? lastViewportSize
        var rows = CopyScreenParser.rows(ansi: ansi, columns: screen.columns)
        // The history ends at the last line with text. Add the blank ones below it, so that no line jumps.
        let blank = memorySession?.readViewportText()?.components(separatedBy: "\n").reversed()
            .prefix { $0.allSatisfy(\.isWhitespace) }.count ?? 0
        rows.append(contentsOf: Array(repeating: CopyRow(), count: min(blank, screen.rows)))
        let view = CopyModeView(
            frame: viewportContainerView.bounds,
            rows: rows,
            screenRows: screen.rows,
            cell: NSSize(width: metrics.cellWidthPt, height: metrics.cellHeightPt),
            padding: NSPoint(x: CGFloat(ThemePresets.terminalPaddingX), y: CGFloat(ThemePresets.terminalPaddingY)),
            palette: palette
        )
        view.onFinish = { [weak self] text in
            guard let self else { return }
            if let text, !text.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            self.endCopyMode()
        }
        copyModeView = view
        viewportContainerView.addSubview(view)
        view.takeFocus()
    }

    func endCopyMode() {
        guard let view = copyModeView else { return }
        let window = view.window
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: view) == true
        view.removeFromSuperview()
        copyModeView = nil
        // Without this the keys would go nowhere.
        if hadFocus, !didTerminate { focus(in: window) }
    }

    public func focus(in window: NSWindow?) {
        guard let window else { return }
        if let copyModeView {
            copyModeView.takeFocus()
            return
        }
        terminalView.fitToSize()
        if !terminalView.acquireProgrammaticFocus() {
            window.makeFirstResponder(terminalView)
        }
        reclaimOnNextSnapshot = serverViewportSize == nil
        reclaimViewportSizeAfterClick()
        if leaseMachine.isPaused || (isOwner && !subscribedAsOwner && leaseMachine.activeStreamID != 0) {
            Task { @MainActor [weak self] in
                await self?.resumeStream()
            }
        }
    }

    public func scrollPage(up: Bool) {
        if let copyModeView {
            copyModeView.perform(up ? .pageUp : .pageDown)
            return
        }
        TerminalPaging.scroll(
            terminalView,
            up: up,
            scrollbar: scrollbar,
            foreground: target.provider.isAgent ? target.provider.rawValue : target.pane.fgCommand
        )
    }

    public func sendInput(_ data: Data) {
        guard !didTerminate, !data.isEmpty else { return }
        // Never queue or replay input without an active server-granted lease.
        guard leaseMachine.canSendInteractive, let sender = outboundSender else { return }
        if !TmuxCCParser.stripTerminalQueryResponses(data).isEmpty, !Self.isFromNobody(data) {
            reclaimViewportSizeIfNeeded()
        }
        let streamID = leaseMachine.activeStreamID
        sender.enqueue(AxonTermFrame(streamID: streamID, payload: .input(data)))
    }

    /// Whether this is only the mouse passing by with no button down, or the news that the keyboard went elsewhere.
    /// Someone at another device can be using the pane, and it has their size.
    static func isFromNobody(_ data: Data) -> Bool {
        guard data.starts(with: [0x1B, 0x5B]), let text = String(data: data, encoding: .isoLatin1) else { return false }
        // The button is 3, "none", with 32 for a move and any of 4, 8 and 16 for the keys. The older ways to write it add 32.
        let sgr = "<(35|39|43|47|51|55|59|63);[0-9]+;[0-9]+M", urxvt = "(67|71|75|79|83|87|91|95);[0-9]+;[0-9]+M", x10 = "M[CGKOSW\\[_][^\\x1B]{2,4}"
        return text.range(of: "^(\\x1B\\[(\(sgr)|\(urxvt)|\(x10)|O))+$", options: .regularExpression) != nil
    }

    /// Uploads pasted files to the pane's host and pastes the remote paths.
    /// Returns false to leave the pasteboard to the terminal's normal text paste.
    func uploadFiles(from pasteboard: NSPasteboard, isDrop: Bool) -> Bool {
        let paneKey = target.key
        let files: [AxonAttachmentFile]
        do {
            guard let found = try AxonAttachmentFile.read(
                from: pasteboard,
                preferImage: isDrop,
                includeFileURLs: !isLocalHost(target.pane.hostID)
            ) else { return false }
            files = found
        } catch {
            reportUploadError(error)
            return true
        }
        let endpoint = endpoint
        let uploader = uploader
        Task { @MainActor [weak self] in
            do {
                let paths = try await uploader(endpoint, paneKey, files)
                // The tab may show another pane by now.
                guard let self, !self.didTerminate, self.target.key == paneKey else { return }
                self.pasteUploadedPaths(paths)
            } catch {
                self?.reportUploadError(error)
            }
        }
        return true
    }

    private func pasteUploadedPaths(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        terminalView.pasteWithProtection(text: paths.map(AxonAttachmentFile.shellEscaped).joined(separator: " "))
    }

    private func reportUploadError(_ error: Error) {
        let message = AxonAttachmentFile.message(for: error)
        if let onUploadError {
            onUploadError(message)
            return
        }
        guard let window = terminalView.window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.s("没能把文件传到目标机器", "Could not send the file to the remote host")
        alert.informativeText = message
        alert.beginSheetModal(for: window)
    }

    public func terminate() {
        guard !didTerminate else { return }
        didTerminate = true
        endCopyMode()
        discardHeldOutput()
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
        interactiveTerminalView.output = nil
        serverViewportSize = nil
        lastRequestedServerSize = nil
        pendingReclaim = nil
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
                let cols = min(rawCols, Int(AxonTermFrame.maxCols))
                let rows = min(rawRows, Int(AxonTermFrame.maxRows))
                Task { @MainActor [weak self] in
                    guard let self, !self.didTerminate else { return }
                    self.appliedGrid = (rawCols, rawRows)
                    self.flushHeldOutputIfReady()
                    guard rawCols >= 2, rawRows >= 2 else { return }
                    self.updateCellMetrics(from: viewport)
                    // This callback can arrive after the view has changed size again. Never trust its grid
                    // when the container tells us the current one.
                    if self.containerCanvasSize() != nil {
                        self.syncContainerCanvasIfChanged()
                        return
                    }
                    self.lastViewportSize = (cols, rows)
                    self.pendingReclaim = nil
                    self.onViewportSizeChange?(self.target.pane.paneID, cols, rows)
                    self.syncViewportToServerIfNeeded(immediate: false)
                }
            }
        )
        self.memorySession = session
        interactiveTerminalView.output = TerminalOutput(session)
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
        discardHeldOutput()
        connectTask?.cancel()
        connectTask = nil

        let previousSender = outboundSender
        outboundSender = nil
        previousSender?.stopAndDiscard()

        let previous = transport
        let oldStreamID = leaseMachine.activeStreamID
        transport = nil
        serverViewportSize = nil
        lastRequestedServerSize = nil
        pendingReclaim = nil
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
            discardHeldOutput()
            outboundSender?.stopAndDiscard()
            outboundSender = nil
            transport = nil
            serverViewportSize = nil
            lastRequestedServerSize = nil
            pendingReclaim = nil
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
        serverViewportSize = nil
        pendingReclaim = nil
        lastRequestedServerSize = (Int(cols), Int(rows))
        expectedSize = lastRequestedServerSize
        awaitsSnapshot = true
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
        serverViewportSize = nil
        pendingReclaim = nil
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

    private func updateCellMetrics(from viewport: InMemoryTerminalViewport) {
        updateCellMetrics(
            columns: Int(viewport.columns),
            rows: Int(viewport.rows),
            cellWidthPixels: viewport.cellWidthPixels,
            cellHeightPixels: viewport.cellHeightPixels
        )
    }

    private func updateCellMetrics(
        columns: Int,
        rows: Int,
        cellWidthPixels: UInt32,
        cellHeightPixels: UInt32
    ) {
        guard cellWidthPixels > 0, cellHeightPixels > 0 else { return }
        let scale = max(1.0, terminalView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let cellW = CGFloat(cellWidthPixels) / scale
        let cellH = CGFloat(cellHeightPixels) / scale
        guard cellW > 0, cellH > 0 else { return }
        lastCellMetrics = (cellWidthPt: cellW, cellHeightPt: cellH)
    }

    private func computeCanvasSize(for bounds: CGRect) -> (columns: Int, rows: Int)? {
        guard bounds.width > 0, bounds.height > 0,
              let m = lastCellMetrics,
              m.cellWidthPt > 0,
              m.cellHeightPt > 0
        else { return nil }
        // Same formula as Ghostty. The slack absorbs floating point error in whole-pixel cells.
        let cols = Int(floor((bounds.width - Self.paddingXPt) / m.cellWidthPt + 1e-6))
        let rows = Int(floor((bounds.height - Self.paddingYPt) / m.cellHeightPt + 1e-6))
        guard cols >= 2, rows >= 2 else { return nil }
        return (min(cols, Int(AxonTermFrame.maxCols)), min(rows, Int(AxonTermFrame.maxRows)))
    }

    private func containerCanvasSize() -> (columns: Int, rows: Int)? {
        guard terminalView.superview === viewportContainerView else { return nil }
        return computeCanvasSize(for: viewportContainerView.bounds)
    }

    private func handleContainerBoundsChanged() {
        let bounds = viewportContainerView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        if terminalView.superview === viewportContainerView, lastCellMetrics == nil {
            if terminalView.frame != bounds {
                terminalView.frame = bounds
            }
            terminalView.fitToSize()
            return
        }
        syncContainerCanvasIfChanged()
        applyTerminalViewportLayout()
    }

    /// Records the size that fits the container and sends it to the server.
    /// The canvas depends only on our own bounds and cell size, so this never echoes a server size.
    private func syncContainerCanvasIfChanged() {
        guard let canvas = containerCanvasSize(), canvas != lastViewportSize else { return }
        lastViewportSize = canvas
        pendingReclaim = nil
        onViewportSizeChange?(target.pane.paneID, canvas.columns, canvas.rows)
        syncViewportToServerIfNeeded(immediate: false)
    }

    private func flushHeldOutputIfReady() {
        // Without a window there is no surface that could apply a grid.
        if terminalView.window != nil, let reportedGrid {
            guard let appliedGrid, appliedGrid == reportedGrid else { return }
        }
        flushHeldOutput()
    }

    /// Waits for the grid, but not for long.
    private func flushHeldOutputSoon() {
        flushHeldOutputIfReady()
        guard heldOutput != nil else { return }
        heldOutputTimeout?.cancel()
        heldOutputTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.heldOutputLimit)
            guard !Task.isCancelled else { return }
            guard self?.waitsForSelection == true else {
                self?.flushHeldOutput()
                return
            }
            // The button can also go up without anybody telling.
            while self?.waitsForSelection == true {
                try? await Task.sleep(for: Self.heldOutputLimit)
                guard !Task.isCancelled else { return }
            }
            self?.showWhatCameDuringTheSelection()
        }
    }

    /// A snapshot replaces the text under the selection, and a new size moves it.
    private var waitsForSelection: Bool {
        interactiveTerminalView.isSelecting && (heldOutput?.size ?? 0) <= Self.heldOutputSizeLimit
    }

    private func showWhatCameDuringTheSelection() {
        applyTerminalViewportLayout()
        if heldOutput != nil { flushHeldOutputSoon() }
    }

    private func flushHeldOutput() {
        guard heldOutput == nil || !waitsForSelection else { return }
        heldOutputTimeout?.cancel()
        heldOutputTimeout = nil
        guard let held = heldOutput else { return }
        heldOutput = nil
        for bytes in held.parts {
            interactiveTerminalView.output?.receive(bytes)
        }
        setLoading(false)
    }

    /// Writes to the terminal, after anything that is still held.
    private func receiveInOrder(_ bytes: Data) {
        guard heldOutput != nil else {
            interactiveTerminalView.output?.receive(bytes)
            return
        }
        let waited = waitsForSelection
        heldOutput?.append(bytes)
        // It is too much now.
        if waited, !waitsForSelection { showWhatCameDuringTheSelection() }
    }

    /// For output of a stream that has ended. The next stream starts with its own snapshot.
    private func discardHeldOutput() {
        heldOutputTimeout?.cancel()
        heldOutputTimeout = nil
        heldOutput = nil
    }

    /// Logs the settled sizes, so a garbled screen can be traced to a grid mismatch.
    private func checkGridAfterSnapshot() {
        gridCheckTask?.cancel()
        gridCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.didTerminate, self.isVisibleNow,
                  let server = self.serverViewportSize, let grid = self.reportedGrid
            else { return }
            let bounds = self.viewportContainerView.bounds.size
            let applied = self.appliedGrid ?? (0, 0)
            let state = grid == server && applied == server ? "ok" : "MISMATCH"
            // NSLog text is redacted in the system log, so mark this as public.
            Self.gridLog.notice("""
            axon grid \(state, privacy: .public) \(self.target.key, privacy: .public): \
            server \(server.columns)x\(server.rows) grid \(grid.columns)x\(grid.rows) \
            applied \(applied.columns)x\(applied.rows) \
            canvas \(self.lastViewportSize.columns)x\(self.lastViewportSize.rows) \
            bounds \(Double(bounds.width))x\(Double(bounds.height))
            """)
        }
    }

    private func applyTerminalViewportLayout() {
        guard terminalView.superview === viewportContainerView, !waitsForSelection else { return }
        let bounds = viewportContainerView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        if let server = serverViewportSize,
           server != lastViewportSize,
           let m = lastCellMetrics,
           m.cellWidthPt > 0,
           m.cellHeightPt > 0
        {
            let targetW = min(bounds.width, ceil(CGFloat(server.columns) * m.cellWidthPt + Self.paddingXPt) + 1)
            let targetH = min(bounds.height, ceil(CGFloat(server.rows) * m.cellHeightPt + Self.paddingYPt) + 1)
            let targetFrame = NSRect(
                x: 0,
                y: max(0, bounds.height - targetH),
                width: targetW,
                height: targetH
            )
            if terminalView.frame != targetFrame {
                terminalView.frame = targetFrame
                terminalView.fitToSize()
            }
        } else if terminalView.frame != bounds {
            terminalView.frame = bounds
            terminalView.fitToSize()
        }
    }

    /// Reclaims the canvas viewport size from another active client (e.g. tmux) on user interaction.
    /// If `axon` would ignore the unchanged canvas size per `should_apply_resize`, primes `last_size`
    /// with the current server size first (no PTY resize / SIGWINCH), then requests the canvas size once.
    ///
    /// Not while the mouse is down: the snapshot that follows would replace the text the user is selecting.
    public func reclaimViewportSizeIfNeeded() {
        guard !didTerminate, !interactiveTerminalView.isMouseDown,
              leaseMachine.canSendInteractive,
              let sender = outboundSender,
              let server = serverViewportSize,
              lastViewportSize.columns >= 2,
              lastViewportSize.rows >= 2,
              server != lastViewportSize
        else { return }

        if let pending = pendingReclaim,
           pending.server == server,
           pending.target == lastViewportSize
        {
            return
        }
        pendingReclaim = (server: server, target: lastViewportSize)
        let streamID = leaseMachine.activeStreamID
        if let requested = lastRequestedServerSize, requested == lastViewportSize {
            sender.enqueue(AxonTermFrame(
                streamID: streamID,
                payload: resize(to: server)
            ))
        }
        sender.enqueue(AxonTermFrame(
            streamID: streamID,
            payload: resize(to: lastViewportSize)
        ))
        lastRequestedServerSize = lastViewportSize
    }

    /// A click brings the focus before the terminal hears of the click itself, so this lets it go first.
    private func reclaimViewportSizeAfterClick() {
        Task { @MainActor [weak self] in self?.reclaimViewportSizeIfNeeded() }
    }

    func syncViewportToServerIfNeeded(immediate: Bool = true) {
        guard !didTerminate,
              leaseMachine.canSendInteractive,
              let sender = outboundSender,
              lastViewportSize.columns >= 2,
              lastViewportSize.rows >= 2
        else { return }
        if let requested = lastRequestedServerSize,
           requested.columns == lastViewportSize.columns,
           requested.rows == lastViewportSize.rows
        {
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            return
        }
        if immediate || lastRequestedServerSize == nil {
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            let targetSize = lastViewportSize
            lastRequestedServerSize = targetSize
            // This Resize already takes the size over.
            reclaimOnNextSnapshot = false
            let streamID = leaseMachine.activeStreamID
            sender.enqueue(AxonTermFrame(
                streamID: streamID,
                payload: resize(to: targetSize)
            ))
            return
        }
        if splitSyncs > 0 {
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

    var isHoldingOutputForTesting: Bool { heldOutput != nil }

    var visibleTextForTesting: String? {
        memorySession?.readViewportText()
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
                    let matchesRequested = lastRequestedServerSize.map {
                        $0.columns == lastViewportSize.columns && $0.rows == lastViewportSize.rows
                    } ?? false
                    if !matchesRequested {
                        syncViewportToServerIfNeeded(immediate: true)
                    }
                }
                return (.continue, true)
            case .reconnecting:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                lastRequestedServerSize = nil
                pendingReclaim = nil
                setConnectionState(.reconnecting)
                return (.reconnect, false)
            case .exited:
                flushHeldOutput()
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                lastRequestedServerSize = nil
                pendingReclaim = nil
                setLoading(false)
                setConnectionState(.disconnected)
                leaseMachine.markExited()
                onExit?(0)
                return (.exited, false)
            }
        case let .hydrateSnapshot(_, _, cols, rows, rawBytes):
            // Render strictly at server dimensions (leaving blank margin on mismatch) and NEVER echo Resize,
            // except once for a focus that came before this snapshot.
            serverViewportSize = (Int(cols), Int(rows))
            if let expectedSize, expectedSize == (Int(cols), Int(rows)) { awaitsSnapshot = false }
            // Somebody else has changed it.
            if !awaitsSnapshot { expectedSize = serverViewportSize }
            pendingReclaim = nil
            applyTerminalViewportLayout()
            checkGridAfterSnapshot()
            if reclaimOnNextSnapshot, leaseMachine.canSendInteractive {
                reclaimOnNextSnapshot = false
                reclaimViewportSizeIfNeeded()
            }
            // A snapshot repaints everything, so it replaces whatever is still held.
            heldOutput = HeldOutput(snapshot: rawBytes)
            flushHeldOutputSoon()
            // While output is held, `flushHeldOutput` ends the loading state.
            if heldOutput == nil { setLoading(false) }
            return (.continue, true)
        case let .output(bytes):
            receiveInOrder(bytes)
            if isLoading, heldOutput == nil {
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
                serverViewportSize = nil
                lastRequestedServerSize = nil
                pendingReclaim = nil
                setConnectionState(.disconnected)
                leaseMachine.markExited()
                onExit?(0)
                return (.exited, false)
            default:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                lastRequestedServerSize = nil
                pendingReclaim = nil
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
    TerminalLinkDelegate,
    TerminalSurfaceScrollbarDelegate,
    TerminalSurfaceClipboardConfirmationDelegate,
    TerminalSurfaceGridResizeDelegate
{
    public func terminalDidResize(_ size: TerminalGridMetrics) {
        reportedGrid = (Int(size.columns), Int(size.rows))
        updateCellMetrics(
            columns: Int(size.columns),
            rows: Int(size.rows),
            cellWidthPixels: size.cellWidthPixels,
            cellHeightPixels: size.cellHeightPixels
        )
        if containerCanvasSize() != nil {
            syncContainerCanvasIfChanged()
        } else if size.columns >= 2, size.rows >= 2 {
            let clamped = (
                columns: min(Int(size.columns), Int(AxonTermFrame.maxCols)),
                rows: min(Int(size.rows), Int(AxonTermFrame.maxRows))
            )
            if clamped != lastViewportSize {
                lastViewportSize = clamped
                pendingReclaim = nil
                onViewportSizeChange?(target.pane.paneID, clamped.columns, clamped.rows)
                syncViewportToServerIfNeeded(immediate: false)
            }
        }
        if serverViewportSize != nil {
            applyTerminalViewportLayout()
        }
    }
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
        if focused {
            reclaimViewportSizeAfterClick()
        }
        onFocusChange?(focused)
    }

    public func terminalDidClose(processAlive _: Bool) {
        guard !didTerminate else { return }
        onExit?(0)
    }

    public func linkAction(for link: String) -> (() -> Void)? {
        if let onOpenDocument, let path = DocumentPath.markdown(inLink: link) { return { onOpenDocument(path) } }
        return NekoxURLOpener.action(for: link, allowLocalFileReveal: target.pane.backendKind == .local)
    }

    /// For a plain name such as "README.md". What the terminal takes for a link comes through `linkAction(for:)`.
    public func linkAction(at point: NSPoint) -> (() -> Void)? {
        guard let onOpenDocument, let metrics = lastCellMetrics, let text = memorySession?.readViewportText() else { return nil }
        let column = Int(((point.x - CGFloat(ThemePresets.terminalPaddingX)) / metrics.cellWidthPt).rounded(.down))
        let row = Int(((point.y - CGFloat(ThemePresets.terminalPaddingY)) / metrics.cellHeightPt).rounded(.down))
        let rows = CopyScreenParser.rows(ansi: text, columns: (serverViewportSize ?? lastViewportSize).columns)
        guard let path = DocumentPath.markdown(in: rows, row: row, column: column) else { return nil }
        return { onOpenDocument(path) }
    }

    public func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar) {
        self.scrollbar = scrollbar
    }

    public func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        NekoxClipboardConfirmation.handle(request, for: terminalView)
    }
}
