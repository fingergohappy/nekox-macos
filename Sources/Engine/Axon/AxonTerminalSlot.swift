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
        let completion: (@Sendable (Delivery) -> Void)?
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

    /// `completion` hears what became of it.
    func enqueue(_ frame: AxonTermFrame, completion: (@Sendable (Delivery) -> Void)? = nil) {
        let entry = Entry(frame: frame, completion: completion)
        let (isAccepted, pendingWaiter): (Bool, CheckedContinuation<Entry?, Never>?) = lock.withLock {
            guard !stopped else { return (false, nil) }
            guard let w = waiter else {
                queue.append(entry)
                return (true, nil)
            }
            waiter = nil
            return (true, w)
        }
        pendingWaiter?.resume(returning: entry)
        if !isAccepted { completion?(.notSent) }
    }

    func sendAndWait(_ frame: AxonTermFrame) async -> Bool {
        await withCheckedContinuation { cont in
            enqueue(frame) { cont.resume(returning: $0 == .sent) }
        }
    }

    func discardPending(forStreamID streamID: UInt32) {
        let dropped: [@Sendable (Delivery) -> Void] = lock.withLock {
            guard head < queue.count else { return [] }
            var kept: [Entry] = []
            var removed: [@Sendable (Delivery) -> Void] = []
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
            c(.notSent)
        }
    }

    func stopAndDiscard() {
        let (pendingWaiter, dropped, toCancel): (
            CheckedContinuation<Entry?, Never>?,
            [@Sendable (Delivery) -> Void],
            Task<Void, Never>?
        ) = lock.withLock {
            stopped = true
            var removed: [@Sendable (Delivery) -> Void] = []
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
            c(.notSent)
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
                entry.completion?(.notSent)
                return
            }
            let delivery: Delivery
            do {
                try await transport.send(entry.frame)
                delivery = .sent
            } catch {
                delivery = error is AxonFrameNotSent ? .notSent : .unknown
            }
            entry.completion?(delivery)
        }
    }
}

@MainActor
private final class AxonInteractiveTerminalView: LinkTerminalView {
    /// Returns true when it took files or an image from the pasteboard.
    var onPasteboard: ((NSPasteboard, _ isDrop: Bool) -> Bool)?
    /// Agents bind Ctrl+V to "paste image", which reads the clipboard of the remote host.
    var controlVPastesImage: (() -> Bool)?
    /// Shift and Return while the program that would tell how it wants to hear of that is not there. True if somebody took it.
    var onLineBreak: (() -> Bool)?
    /// What the input method has not settled yet has changed.
    var onComposition: ((String) -> Void)?
    /// Where the text goes while something lies over the terminal, in the window.
    var placeOfText: (() -> NSRect?)?

    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift,
           !hasMarkedText(), onLineBreak?() == true
        {
            onAct?()
            return
        }
        super.keyDown(with: event)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onComposition?((string as? NSAttributedString)?.string ?? string as? String ?? "")
    }

    override func unmarkText() {
        super.unmarkText()
        onComposition?("")
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onComposition?("")
    }

    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        if let window, let place = placeOfText?() { return window.convertToScreen(place) }
        return super.firstRect(forCharacterRange: range, actualRange: actualRange)
    }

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
    public var takesInput: Bool {
        guard !didTerminate, leaseMachine.streamStatus != .exited else { return false }
        // One that sleeps wakes up for it.
        return cover != nil || typeAhead?.takesInput == true || leaseMachine.canSendInteractive && outboundSender != nil
    }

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

    /// The sizes that were sent and whose snapshots are still to come, in this order.
    private var sizesOnTheirWay: [(columns: Int, rows: Int)] = []
    private var lastSizeSentAt = ContinuousClock.now
    /// The last one. When there is no answer for this long, it does not count any more and can be sent again.
    private var sizeOnItsWay: (columns: Int, rows: Int)? {
        lastSizeSentAt.duration(to: .now) < Repaint.limit ? sizesOnTheirWay.last : nil
    }
    /// Counts what `syncViewportNowAndWait` began. Only the last one still does something.
    private var lastSync = 0
    private var isSyncing = false
    public private(set) var leaseMachine = AxonLeaseStateMachine() {
        didSet {
            if oldValue.canSendInteractive != leaseMachine.canSendInteractive { typeAhead?.paneIsOpen(leaseMachine.canSendInteractive) }
        }
    }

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
    private(set) var copyModeView: CopyModeView? { didSet { onCopyMode?() } }
    /// It comes or goes.
    var onCopyMode: (() -> Void)?
    private static let gridLog = Logger(subsystem: "Nekox", category: "grid")
    /// Somebody at another device has given the pane its size, and nobody has done anything here since.
    private var isSizeOfAnother = false
    /// The sizes that this terminal has given the pane and whose snapshots can still come, however late. There can be fewer snapshots than
    /// sizes, so this is not for anything that waits.
    private var sizesFromHere: [(columns: Int, rows: Int)] = []
    /// The user did something here before the size of the pane was known. The next snapshot settles it once.
    private var actedBeforeSize: ContinuousClock.Instant?
    /// After more than this the user can be at another device by now.
    private static let actCounts: Duration = .seconds(10)
    /// The terminal has the keyboard, in a window that has it.
    private var hasKeys = false
    /// The user brought the pane back, and nobody seemed to have its size. If somebody took it just before, their snapshot comes until then.
    private var takesSizeBackUntil: ContinuousClock.Instant?
    static let newsOfAnotherDevice: Duration = .milliseconds(500)
    private var switchEpoch: UInt64 = 0
    private var nextStreamID: UInt32 = 0
    private var didStart = false
    private var didTerminate = false
    private var isVisibleNow = false
    /// For a pane that the user has just asked for, until its shell reads.
    private var typeAhead: TypeAhead?
    /// It ends, and so many characters were typed that it has not got.
    var onUnsentInput: ((Int) -> Void)?
    /// So many characters may not have arrived: the connection broke while they were sent. They are not sent again.
    var onDoubtfulInput: ((Int) -> Void)?
    /// How much of `typeAhead`, or of the one before it, this connection sends just now.
    private let inputUnderWay = OSAllocatedUnfairLock(initialState: 0)
    /// Axon has not told yet which pane this is. The connection is made meanwhile.
    private(set) var isAwaitingPane = false
    private var paneWaiters: [CheckedContinuation<Void, Never>] = []
    /// The pane that the stream is of. `target` can be further already.
    private var streamPaneKey: String?
    /// It shows another pane from now on.
    var onSwitch: (() -> Void)?
    var onPaneShown: (() -> Void)?
    /// Files for a pane that Axon had not told of yet did not get there.
    var onUnsentFiles: (() -> Void)?
    /// Nobody sees it any more, so nobody can be asked there.
    private var isLeft = false

    /// Its process is not there, as far as is known here. Whoever connects to it as the owner wakes it, so nothing may do that by itself.
    private(set) var sleep: AxonPaneSleep? { didSet { conversation = sleep?.conversation ?? conversation } }
    /// The list has told of it, too, and not only the stream.
    private var isSleepListed = false
    private var waking: Task<Void, Never>?
    /// The number of the last try. An earlier one can still answer, for the same pane as well.
    private var lastWake = 0
    /// Its connection has been left out because it sleeps.
    private var isLeftOut = false
    /// It is up, and the next snapshot is its new screen.
    private var awaitsScreen = false
    private var hasLastScreen = false
    private(set) var cover: SleepCover?
    private weak var leavingCover: SleepCover?
    /// Until the eye sees no more of it.
    var isUnderCat: Bool { cover != nil || leavingCover?.superview != nil }
    /// The cat has come, or is gone.
    var onCat: (() -> Void)?
    private var box = SleepBox()
    /// The agent is up, and what is in the box goes there, through this stream.
    private var delivery: (epoch: UInt64, stream: UInt32)?
    /// A part of it is on its way.
    private var isWriting = false
    /// How often the user has got the rest back, or has gone to another pane.
    private var givenBack = 0
    /// The one of the box that it goes on with.
    private var conversation: String?
    /// The launch that the stream is of.
    private var instance: String?
    private var hearsShown = false, confirmsInput = false
    /// The last piece of the box that was sent, and the last that Axon has written.
    private var sentNumber: UInt32 = 0, writtenNumber: UInt32 = 0
    /// One that certainly or perhaps has not left this Mac.
    private var notSent: (number: UInt32, fate: Delivery)?
    /// The stream has sent its first one.
    private var hasPicture = false
    /// What Axon was told last.
    private var toldShown = false
    /// The window is on a screen, and the user does not want the agent to sleep just now.
    var isInSight = true { didSet { tellShown() } }
    private var composed = ""
    /// The colours of what lies over the terminal.
    var palette: NekoxThemePalette? {
        didSet {
            if let palette { cover?.paint(palette) }
            showUnsent()
        }
    }

    private(set) var unsentBar: UnsentBar?
    /// Typed for an agent that slept, and not sent, as nobody knows whether it would be right there. By pane: another terminal can show that next.
    private static var leftovers: [String: (text: String, isDoubtful: Bool)] = [:]
    static func forgetLeftoversForTesting() { leftovers = [:] }
    private let sleepers: AxonSleepers
    /// The user looks at it, and wants it to sleep. So the focus alone does not wake it, only a click or a key.
    private var isPutToSleep = false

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
        sleepers: AxonSleepers = .init(),
        transportFactory: @escaping @Sendable (AxonEndpoint) -> any AxonTermTransport = makeAxonTermTransport
    ) {
        self.sleepers = sleepers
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

        UserActivity.watch()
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
            self.userActs()
        }
        interactiveTerminalView.onAct = { [weak self] in self?.userActs() }
        interactiveTerminalView.onPasteboard = { [weak self] pasteboard, isDrop in
            self?.userActs()
            return self?.uploadFiles(from: pasteboard, isDrop: isDrop) ?? false
        }
        interactiveTerminalView.controlVPastesImage = { [weak self] in
            self?.target.provider.isAgent ?? false
        }
        viewportContainerView.onMouseDown = { [weak self] in
            guard let self else { return }
            self.focus(in: self.viewportContainerView.window)
            self.userActs()
        }
        viewportContainerView.onBoundsChange = { [weak self] in
            self?.handleContainerBoundsChanged()
        }
        interactiveTerminalView.onLineBreak = { [weak self] in self?.holdPaste("\n") == true }
        interactiveTerminalView.onComposition = { [weak self] text in
            guard let self else { return }
            composed = text
            cover?.show(box, composed: composed)
        }
        interactiveTerminalView.placeOfText = { [weak self] in self?.cover.map { $0.convert($0.place, to: nil) } }
    }

    // MARK: - Lifecycle

    public func start() throws {
        guard !didStart, !didTerminate else { return }
        didStart = true
        // First of all: the stage shows the pane as soon as it hears of it, and a surface made without this has to be made again.
        configureInMemorySession()
        setLoading(true)
        setConnectionState(.reconnecting)
        sleep = target.sleep
        isSleepListed = sleep != nil
        if sleep != nil { present() }
        showUnsent()

        restartConnectionLoop(isReconnect: false)
    }

    /// Before `start`: `paneIsThere` tells later which pane it is. What the user types until then goes to its shell.
    func awaitPane() {
        isAwaitingPane = true
        takeUnsentInput(TypeAhead { $1(.notSent) })
    }

    /// What the user has typed for the pane that is shown here.
    func takeUnsentInput(_ typeAhead: TypeAhead) {
        if let own = self.typeAhead {
            // One that only waits knows nothing of the shell.
            if own.isHolding, !own.isWaitingForMore { return own.take(over: typeAhead) }
            typeAhead.take(over: own)
        }
        self.typeAhead = typeAhead
        typeAhead.move(ask: { [weak self] text, answer in
            DispatchQueue.main.async {
                guard let self, !self.isLeft else { return answer(nil) }
                NekoxClipboardConfirmation.ask(aboutPaste: text, into: self.terminalView, answer)
            }
        }, doubt: { [weak self] count in
            DispatchQueue.main.async { self?.onDoubtfulInput?(count) }
        }, send: { [weak self, weak typeAhead] data, done in
            // At once, and so in order also with what goes past it.
            MainActor.assumeIsolated { Self.transmit(data, of: typeAhead, through: self, done) }
        })
        settlePastes()
        typeAhead.paneIsOpen(leaseMachine.canSendInteractive)
    }

    /// It is for one pane. Whatever this terminal is connected to, no other pane gets it.
    private static func transmit(_ data: Data, of typeAhead: TypeAhead?, through slot: AxonTerminalSlot?, _ done: @escaping @Sendable (Delivery) -> Void) {
        guard let slot, let typeAhead, slot.typeAhead === typeAhead, let paneKey = typeAhead.paneKey, paneKey == slot.streamPaneKey, paneKey == slot.target.key else { return done(.notSent) }
        let underWay = slot.inputUnderWay
        underWay.withLock { $0 += 1 }
        slot.transmit(data) { delivery in
            done(delivery)
            underWay.withLock { $0 -= 1 }
        }
    }

    /// For the terminal that shows the pane from now on.
    func giveUnsentInput() -> TypeAhead? {
        guard let typeAhead, typeAhead.isHolding, typeAhead.paneKey != nil else { return nil }
        self.typeAhead = nil
        settlePastes()
        return typeAhead
    }

    /// Axon makes a pane into which the user has typed already, and it can be this one. That comes first then.
    /// `goOn` tells the result that it is not this one.
    func waitForUnsentInput() -> TypeAhead {
        let new = TypeAhead.waiting(for: target.key)
        takeUnsentInput(new)
        return new
    }

    /// How many characters the user has typed that the shell has not got yet.
    var unsentInput: Int { typeAhead?.unsent ?? 0 }
    /// Something is here for this pane that it has not got yet, if only a key that is no character, or a file.
    var isHoldingInput: Bool { typeAhead?.isHolding == true }
    /// Some of it is on its way here, also if another terminal has the rest. If this one ends now, nobody hears whether it arrives.
    var isSendingInput: Bool { inputUnderWay.withLock { $0 > 0 } }

    /// Nobody sees it any more, but its pane lives on. What the user has typed there still has to arrive.
    func sendTheRest(within time: Duration) async {
        isLeft = true
        typeAhead?.askAgain()
        let end = ContinuousClock.now + time
        while isHoldingInput, typeAhead?.isUnanswered != true, !didTerminate, leaseMachine.streamStatus != .exited, .now < end {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Another terminal can have the rest by now. What is on its way here is in doubt as soon as this connection ends.
        let last = ContinuousClock.now + .seconds(10)
        while isSendingInput, !didTerminate, leaseMachine.streamStatus != .exited, .now < last {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func paneIsThere(_ item: AgentItem) {
        guard isAwaitingPane else { return }
        isAwaitingPane = false
        adopt(item)
        typeAhead?.paneKey = item.key
        resumePaneWaiters()
    }

    /// Another pane is shown here, or none. The user hears of what was not sent.
    private func dropUnsentInput() {
        let lost = typeAhead?.giveUp() ?? (characters: 0, files: 0, isDoubtful: false)
        typeAhead = nil
        settlePastes()
        if lost.isDoubtful { onDoubtfulInput?(lost.characters) } else if lost.characters > 0 { onUnsentInput?(lost.characters) }
        if lost.files > 0 { onUnsentFiles?() }
    }

    /// Those who still have to wait see so and wait again.
    private func resumePaneWaiters() {
        let waiters = paneWaiters
        paneWaiters = []
        waiters.forEach { $0.resume() }
    }

    public func switchTarget(to item: AgentItem) async {
        guard !didTerminate else { return }
        let sameKey = (target.key == item.key), wasAwaitingPane = isAwaitingPane
        if !sameKey { giveBack() }
        // The picture of one that sleeps has no cursor.
        let cursor = cover == nil ? Data() : Self.cursorOn
        adopt(item)
        if !sameKey {
            dropUnsentInput()
            isAwaitingPane = false
            // The keyboard stays where it is, but now it is for this pane.
            if isFirstResponder, UserActivity.isRecent { actedBeforeSize = .now }
            onSwitch?()
        }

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
        if sameKey, isAsleep { return leaveOut() }

        switchEpoch &+= 1
        let myEpoch = switchEpoch
        if !sameKey { endCopyMode() }
        // The connection still waits for the name of the pane.
        if wasAwaitingPane { return restartConnectionLoop(isReconnect: false) }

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
            interactiveTerminalView.output?.begin(item, reset: Self.paneSwitchModeResetBytes + cursor)
            onPaneShown?()
        }
        if isAsleep { return leaveOut() }
        if sleep != nil { present() } else { setLoading(true) }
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

    /// The news of the pane that is shown here. Those of another one do not make it another one: that is up to `switchTarget`.
    public func updateMetadata(from item: AgentItem) {
        if item.key == target.key { adopt(item) }
    }

    private func adopt(_ item: AgentItem) {
        let sameKey = (target.key == item.key)
        let wasAgent = target.provider.isAgent
        target = item
        if sameKey { interactiveTerminalView.output?.follow(item) }
        follow(item.sleep, isOtherPane: !sameKey)
        showUnsent()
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
        tellShown()
        if visible {
            typeAhead?.askAgain()
            terminalView.fitToSize()
            if isLeftOut, !isAsleep {
                connect()
            } else if leaseMachine.isPaused || (isOwner && !subscribedAsOwner && leaseMachine.activeStreamID != 0) {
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

    /// Gives the server the size at once, and calls back when the pane can be seen with it. A later call ends this one.
    public func syncViewportNowAndWait(onSettled: (@MainActor () -> Void)? = nil) {
        guard !didTerminate, cover == nil else {
            onSettled?()
            return
        }
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        lastSync += 1
        isSyncing = true
        // The layout can also be new because of somebody else.
        let number = lastSync, end = ContinuousClock.now + Repaint.limit, isOfUser = UserActivity.isRecent
        Task { @MainActor [weak self] in
            await self?.sync(number, until: end, takingOver: isOfUser)
            onSettled?()
        }
    }

    /// While the user drags, no size goes out on the way. The end of the drag begins a new one. Whoever waits for this one hears so.
    func endSync() {
        lastSync += 1
        isSyncing = false
    }

    private func sync(_ number: Int, until end: ContinuousClock.Instant, takingOver: Bool) async {
        try? await Task.sleep(for: .milliseconds(16))
        var sent: (columns: Int, rows: Int)?
        await Repaint.wait(until: end, in: self.terminalView, unless: { self.didTerminate || self.lastSync != number }) {
            // A new pane has its connection to make first.
            guard !self.isLoading, self.leaseMachine.canSendInteractive else { return false }
            if sent == nil { self.terminalView.fitToSize() }
            // The size can still change, as with a new pane that began with an estimate.
            if sent.map({ $0 == self.lastViewportSize }) != true {
                sent = self.lastViewportSize
                self.sendSize(takingOver: takingOver)
            }
            return self.isDrawn
        }
        guard lastSync == number else { return }
        isSyncing = false
        syncViewportToServerIfNeeded()
    }

    /// Everything that gives the server the size of the view goes through here. When somebody at another device has given it theirs
    /// since, it stays with that, unless the user here does something: `takingOver`. Before the first snapshot nobody knows, so that
    /// comes first.
    private func sendSize(takingOver: Bool) {
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        let size = lastViewportSize
        guard !didTerminate, leaseMachine.canSendInteractive, let sender = outboundSender, size.columns >= 2, size.rows >= 2,
              takingOver || (serverViewportSize != nil && !isSizeOfAnother) else { return }
        // Each size makes the program paint once more, so one that is on its way is not sent again.
        if let sizeOnItsWay, sizeOnItsWay == size { return }
        if let requested = lastRequestedServerSize, requested == size {
            guard takingOver, let server = serverViewportSize, server != size else { return }
            // The server ignores a size that we have given it before (`should_apply_resize`), so it gets its own first. That changes
            // nothing for the program.
            send(server, on: sender)
        }
        send(size, on: sender)
        sizesFromHere.append(size)
        // This takes the size over already.
        isSizeOfAnother = false
        actedBeforeSize = nil
        takesSizeBackUntil = nil
    }

    private func send(_ size: (columns: Int, rows: Int), on sender: AxonOutboundSender) {
        // There is no snapshot for a size that the server has already.
        if (sizeOnItsWay ?? serverViewportSize).map({ $0 == size }) != true {
            if sizeOnItsWay == nil { sizesOnTheirWay = [] }
            sizesOnTheirWay.append(size)
            lastSizeSentAt = .now
        }
        lastRequestedServerSize = size
        let streamID = leaseMachine.activeStreamID
        sender.enqueue(AxonTermFrame(streamID: streamID, payload: .resize(cols: UInt16(size.columns), rows: UInt16(size.rows)))) { [weak self, weak sender] delivery in
            guard delivery != .sent else { return }
            Task { @MainActor [weak self] in
                // Not when it was the connection before this one.
                guard let self, let sender, sender === outboundSender else { return }
                forgetSentSizes()
            }
        }
    }

    /// The server may not have them, so the next one is sent in any case.
    private func forgetSentSizes() {
        sizesOnTheirWay = []
        lastRequestedServerSize = nil
    }

    /// The server, Ghostty and the view have the same size, and what the server sent for it is in the terminal. When somebody else has
    /// taken the size over, it is theirs.
    var isDrawn: Bool {
        guard sizeOnItsWay == nil, heldOutput == nil, let serverViewportSize, let appliedGrid, let reportedGrid,
              isSizeOfAnother || lastRequestedServerSize.map({ $0 == lastViewportSize }) == true else { return false }
        return appliedGrid == serverViewportSize && reportedGrid == serverViewportSize
    }

    var isInCopyMode: Bool { copyModeView != nil }

    /// Shows the pane's history over the terminal, which keeps running underneath.
    func beginCopyMode(ansi: String, palette: @escaping @MainActor () -> NekoxThemePalette) {
        guard !didTerminate, copyModeView == nil, let metrics = lastCellMetrics else { return }
        interactiveTerminalView.onUse?()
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
        let hadFocus = isFirstResponder
        terminalView.fitToSize()
        if !terminalView.acquireProgrammaticFocus() {
            window.makeFirstResponder(terminalView)
        }
        // The stage also gives the focus where it is already, as after each new title.
        if !hadFocus {
            userCame()
            // It is really opened now, and not only passed by in the list.
            if !isPutToSleep { wakeForUser() }
        }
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
        userActs()
        TerminalPaging.scroll(
            terminalView,
            up: up,
            scrollbar: scrollbar,
            foreground: target.provider.isAgent ? target.provider.rawValue : target.pane.fgCommand
        )
    }

    public func sendInput(_ data: Data) {
        guard !didTerminate, !data.isEmpty else { return }
        if cover != nil { return holdKeys(data) }
        if let typeAhead, !Self.isFromNobody(data), typeAhead.hold(data) { return }
        transmit(data)
    }

    private func transmit(_ data: Data, _ done: (@Sendable (Delivery) -> Void)? = nil) {
        // Never queue or replay input without an active server-granted lease.
        guard leaseMachine.canSendInteractive, let sender = outboundSender else {
            done?(.notSent)
            return
        }
        let streamID = leaseMachine.activeStreamID
        sender.enqueue(AxonTermFrame(streamID: streamID, payload: .input(data)), completion: done)
    }

    /// Whether this is only the mouse passing by with no button down, or the news that the keyboard went elsewhere, or that the colours
    /// are light or dark now.
    /// Someone at another device can be using the pane, and it has their size.
    static func isFromNobody(_ data: Data) -> Bool {
        guard data.starts(with: [0x1B, 0x5B]), let text = String(data: data, encoding: .isoLatin1) else { return false }
        // The button is 3, "none", with 32 for a move and any of 4, 8 and 16 for the keys. The older ways to write it add 32.
        let sgr = "<(35|39|43|47|51|55|59|63);[0-9]+;[0-9]+M", urxvt = "(67|71|75|79|83|87|91|95);[0-9]+;[0-9]+M", x10 = "M[CGKOSW\\[_][^\\x1B]{2,4}"
        return text.range(of: "^(\\x1B\\[(\(sgr)|\(urxvt)|\(x10)|O|\\?997;[12]n))+$", options: .regularExpression) != nil
    }

    /// Uploads pasted files to the pane's host and pastes the remote paths.
    /// Returns false to leave the pasteboard to the terminal's normal text paste.
    func uploadFiles(from pasteboard: NSPasteboard, isDrop: Bool) -> Bool {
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
        if cover != nil { wakeForUser() }
        let waking = waking
        // Of the pane that is here now, also when Axon has not made it yet.
        if let typeAhead, typeAhead.expectFiles() {
            Task {
                while typeAhead.paneKey == nil, self.typeAhead === typeAhead, !didTerminate { await withCheckedContinuation { paneWaiters.append($0) } }
                guard let paneKey = typeAhead.paneKey else { return }
                do {
                    let paths = try await uploader(endpoint, paneKey, files).map(AxonAttachmentFile.shellEscaped).joined(separator: " ")
                    // After what was typed meanwhile, whichever terminal has that now.
                    typeAhead.filesCame(paths)
                } catch {
                    typeAhead.filesCame(nil)
                    reportUploadError(error)
                }
            }
            return true
        }
        let paneKey = target.key
        Task { @MainActor [weak self] in
            await waking?.value
            guard let self, !didTerminate else { return }
            do {
                let paths = try await uploader(endpoint, paneKey, files)
                // The tab may show another pane by now.
                guard !didTerminate, self.target.key == paneKey else { return }
                pasteUploadedPaths(paths)
            } catch {
                reportUploadError(error)
            }
        }
        return true
    }

    private func pasteUploadedPaths(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let text = paths.map(AxonAttachmentFile.shellEscaped).joined(separator: " ")
        if !holdPaste(text) { terminalView.pasteWithProtection(text: text) }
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
        giveBack()
        didTerminate = true
        dropUnsentInput()
        uncover(slowly: false)
        resumePaneWaiters()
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
        let streamID = streamToLeave
        transport = nil
        memorySession = nil
        interactiveTerminalView.output = nil
        serverViewportSize = nil
        forgetSentSizes()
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

    // MARK: - Sleep

    /// Nothing may connect to it by itself.
    private var isAsleep: Bool { sleep.map { $0.state != .waking } ?? false }

    /// What the list says of the pane now.
    private func follow(_ next: AxonPaneSleep?, isOtherPane: Bool) {
        guard didStart, !didTerminate else { return }
        if isOtherPane {
            uncover(slowly: false)
            isPutToSleep = false
            lastWake += 1
            conversation = nil
            sleep = next
            isSleepListed = next != nil
            (waking, isLeftOut, hasLastScreen) = (nil, false, false)
            // The box and the cover are for this pane now.
            delivery = nil
            givenBack += 1
            return
        }
        if next != nil { isSleepListed = true } else if !isSleepListed { return }
        guard next != sleep else { return }
        sleep = next
        guard let next else {
            isSleepListed = false
            return wokeUp()
        }
        present()
        // Something else has woken it, such as a message.
        if next.state == .waking, isVisibleNow || !box.isEmpty { connect() }
        // The user has typed something while it still ended.
        if next.state == .asleep, !box.isEmpty { wake() }
    }

    /// The user wants that, so the cat comes before Axon has heard of it.
    func goesToSleep() {
        guard didStart, !didTerminate, sleep == nil else { return }
        isPutToSleep = true
        sleep = AxonPaneSleep(state: .ending, cols: 0, rows: 0)
        present()
    }

    /// Axon has refused it, and the list has never told of it.
    func staysAwake() {
        guard !isSleepListed, sleep?.state == .ending, waking == nil else { return }
        sleep = nil
        wokeUp()
    }

    private func leaveOut() {
        isLeftOut = true
        present()
        setLoading(false)
        setConnectionState(.disconnected)
    }

    /// Shows how it is, over its last screen.
    private func present() {
        guard let sleep, !didTerminate else { return }
        let cover = self.cover ?? {
            endCopyMode()
            let new = SleepCover(frame: viewportContainerView.bounds)
            new.onRetry = { [weak self] in
                guard let self else { return }
                self.wake(despite: self.cover?.change)
                self.focus(in: self.viewportContainerView.window)
            }
            new.onMouseDown = { [weak self] in
                guard let self else { return }
                self.focus(in: self.viewportContainerView.window)
                self.wakeForUser()
            }
            viewportContainerView.addSubview(new, positioned: .above, relativeTo: terminalView)
            new.takeDrops(for: terminalView)
            new.show(box, composed: composed)
            if let palette { new.paint(palette) }
            new.onGone = { [weak self] in self?.onCat?() }
            self.cover = new
            settlePastes()
            onCat?()
            return new
        }()
        awaitsScreen = false
        if sleep.state == .failed { giveBack() }
        cover.show(waking != nil || sleep.state == .waking ? .waking : sleep.state == .failed ? .cannot : .asleep, because: sleep.change)
        setLoading(false)
        showLastScreen(of: sleep)
    }

    private func showLastScreen(of sleep: AxonPaneSleep) {
        guard !hasLastScreen, sleep.cols > 1, sleep.rows > 1, sleep.state != .ending else { return }
        hasLastScreen = true
        let key = target.key, endpoint = endpoint, sleepers = sleepers
        Task { @MainActor [weak self] in
            guard let text = try? await sleepers.screen(endpoint, key, sleep.rows) else {
                if self?.target.key == key { self?.hasLastScreen = false }
                return
            }
            guard let self, target.key == key, cover != nil, !awaitsScreen, !didTerminate else { return }
            serverViewportSize = (sleep.cols, sleep.rows)
            applyTerminalViewportLayout()
            let lines = text.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false).prefix(sleep.rows)
            heldOutput = HeldOutput(snapshot: Self.paneSwitchModeResetBytes + Data(("\u{1B}[?25l\u{1B}[0m\u{1B}[H\u{1B}[2J" + lines.joined(separator: "\r\n")).utf8))
            flushHeldOutputSoon()
        }
    }

    private static let cursorOn = Data("\u{1B}[?25h".utf8)

    /// The user has really opened it, or does something there. If it could not wake up, only the button tries that again.
    func wakeForUser() {
        if sleep?.state == .asleep || sleep?.state == .ending { wake() }
    }

    /// The user wants it back. Its terminal is shown when Axon says that it can be typed into.
    /// `despite`: the user has just read that its environment has changed in this way.
    func wake(despite change: AxonEnvChange? = nil) {
        guard !didTerminate, waking == nil, isAsleep else { return }
        let key = target.key, endpoint = endpoint, sleepers = sleepers
        lastWake += 1
        let number = lastWake
        waking = Task { @MainActor [weak self] in
            let answer: AxonWakeAnswer
            do { answer = try await sleepers.wake(endpoint, key, change) } catch {
                NSLog("Nekox axon cannot wake %@: %@", key, "\(error)")
                answer = AxonWakeAnswer(sleep: .failed, change: nil)
            }
            guard let self, number == lastWake, !didTerminate else { return }
            waking = nil
            // The list can be faster.
            guard sleep != nil else { return }
            guard let state = answer.sleep else {
                sleep = nil
                return wokeUp()
            }
            sleep?.state = state
            sleep?.change = answer.change
            present()
            if state == .waking { connect() }
        }
        present()
    }

    /// What is left in the box does not go anywhere by itself any more. The user has it to look at.
    private func giveBack(isDoubtful: Bool? = nil) {
        guard !box.isEmpty else { return }
        let text = box.readable, isDoubtful = isDoubtful ?? (box.underWay > 0)
        givenBack += 1
        box = SleepBox()
        cover?.show(box, composed: composed)
        if !text.isEmpty {
            let before = Self.leftovers[target.key]
            Self.leftovers[target.key] = ((before?.text ?? "") + text, isDoubtful || before?.isDoubtful == true)
        }
        showUnsent()
    }

    private func showUnsent() {
        let key = target.key
        guard didStart, !didTerminate, let leftover = Self.leftovers[key] else {
            unsentBar?.removeFromSuperview()
            unsentBar = nil
            return
        }
        let bar = unsentBar ?? UnsentBar()
        bar.show(leftover.text, isDoubtful: leftover.isDoubtful, in: palette)
        bar.onClose = { [weak self] in
            Self.leftovers[key] = nil
            self?.showUnsent()
        }
        guard unsentBar == nil else { return }
        bar.attach(to: viewportContainerView)
        unsentBar = bar
    }

    private func wokeUp() {
        waking = nil
        isPutToSleep = false
        guard cover != nil else { return }
        discardHeldOutput()
        hasLastScreen = false
        if leaseMachine.activeStreamID != 0 {
            awaitsScreen = true
            // The first picture is still on its way, and has all of it.
            guard hasPicture else { return }
            // For a picture of all that is there now.
            Task { @MainActor [weak self] in
                await self?.pauseStream()
                await self?.resumeStream()
            }
        } else if isVisibleNow || !box.isEmpty {
            awaitsScreen = true
            connect()
        } else {
            // Nobody has seen the new screen yet, and the old one is not to come back until then.
            uncover(slowly: false)
            isLeftOut = true
            receiveInOrder(Self.paneSwitchModeResetBytes + Self.cursorOn + Data("\u{1B}[0m\u{1B}[H\u{1B}[2J".utf8))
            setLoading(true)
        }
    }

    private func uncover(slowly: Bool = true) {
        guard let cover else { return }
        self.cover = nil
        awaitsScreen = false
        box = SleepBox()
        leavingCover = cover
        if slowly { cover.leave() } else { cover.removeFromSuperview() }
        settlePastes()
    }

    private func connect() {
        guard didStart, !didTerminate, leaseMachine.activeStreamID == 0 else { return }
        isLeftOut = false
        guard let sender = outboundSender else { return restartConnectionLoop(isReconnect: false) }
        switchEpoch &+= 1
        let mine = switchEpoch, epoch = connectionEpoch, item = target
        Task { @MainActor [weak self] in
            await self?.sendSubscribe(for: item, on: sender, epoch: epoch, switchEpoch: mine)
        }
    }

    // MARK: What is typed meanwhile

    /// Shift and Return, in the two ways to write them. Not every agent knows both, and a line end that is pasted is the same to all.
    private static let lineBreaks: Set<Data> = [Data("\u{1B}[27;2;13~".utf8), Data("\u{1B}[13;2u".utf8)]

    private func holdKeys(_ data: Data) {
        guard !Self.isFromNobody(data) else { return }
        if Self.lineBreaks.contains(data) {
            _ = holdPaste("\n")
            return
        }
        typed { $0.type(data) }
    }

    /// The terminal knows nothing of the agent yet, and would write a paste as keys: each line end would send it.
    private func holdPaste(_ text: String) -> Bool {
        guard cover != nil else { return false }
        typed { $0.paste(text) }
        return true
    }

    private func typed(_ put: (inout SleepBox) -> Bool) {
        // If it cannot wake up, only the button tries that again, and nothing is taken for it until then.
        if sleep?.state == .failed && waking == nil || !put(&box) { NSSound.beep() }
        cover?.show(box, composed: composed)
        wakeForUser()
    }

    private static let betweenKeys = Duration.milliseconds(50)
    /// An agent takes a Return that comes right after text for a part of that.
    private static let beforeReturn = Duration.milliseconds(300)

    /// Its new screen is there. What is in the box goes first, and only if it is certain that it is for this input box.
    private func deliver() {
        guard !box.isEmpty else { return uncover() }
        let mine = (epoch: connectionEpoch, stream: leaseMachine.activeStreamID)
        if let delivery, delivery == mine { return }
        delivery = mine
        let key = target.key, agent = target.provider, endpoint = endpoint, sleepers = sleepers
        let instance = instance, conversation = conversation, number = givenBack
        /// Everything is still as it was when this began, and the box is still for this launch.
        func isSame() -> Bool {
            !didTerminate && sleep == nil && target.key == key && target.provider == agent && givenBack == number
                && delivery.map { $0 == mine } == true && connectionEpoch == mine.epoch && self.instance == instance && leaseMachine.canSendInteractive
        }
        Task { @MainActor in
            var isKnown = false, hasText = false
            while !box.isEmpty {
                if !isKnown {
                    guard confirmsInput, let instance, let conversation, (try? await sleepers.takesText(endpoint, key, instance, conversation)) == true else { break }
                    isKnown = true
                }
                let next = box.next, isKey = if case .key? = next.first { true } else { false }
                if isKey, hasText { try? await Task.sleep(for: Self.beforeReturn) }
                guard isSame() else { break }
                isWriting = true
                box.underWay = next.count
                let fate = await write(next.reduce(into: Data()) { $0 += $1.bytes }, to: mine)
                isWriting = false
                guard givenBack == number else { break }
                if fate == .sent { box.arrived() } else {
                    giveBack(isDoubtful: fate == .unknown)
                    break
                }
                hasText = !isKey
                // It can have opened something, and what follows is no answer to that.
                if isKey {
                    isKnown = false
                    try? await Task.sleep(for: Self.betweenKeys)
                }
            }
            if givenBack == number { giveBack() }
            guard let delivery, delivery == mine else { return }
            self.delivery = nil
            // It can sleep again by now.
            if sleep == nil { uncover() }
        }
    }

    private static let writtenWithin = Duration.seconds(10)

    /// It has arrived only when Axon tells that. Before, Axon can still drop what has left this Mac.
    private func write(_ data: Data, to mine: (epoch: UInt64, stream: UInt32)) async -> Delivery {
        guard let sender = outboundSender else { return .notSent }
        sentNumber &+= 1
        let number = sentNumber, end = ContinuousClock.now + Self.writtenWithin
        let frame = AxonTermFrame(streamID: mine.stream, payload: .confirmedInput(number: number, data))
        // That can take as long as it likes, too.
        sender.enqueue(frame) { [weak self] fate in
            Task { @MainActor in if fate != .sent { self?.notSent = (number, fate) } }
        }
        while writtenNumber != number {
            if let notSent, notSent.number == number { return notSent.fate }
            guard !didTerminate, connectionEpoch == mine.epoch, leaseMachine.activeStreamID == mine.stream, .now < end else { return .unknown }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return .sent
    }

    /// Axon puts no agent to sleep whose terminal is on a screen.
    private func tellShown() {
        let isShown = isVisibleNow && isInSight
        guard hearsShown, isShown != toldShown, leaseMachine.activeStreamID != 0, let sender = outboundSender else { return }
        toldShown = isShown
        sender.enqueue(AxonTermFrame(streamID: leaseMachine.activeStreamID, payload: .shown(isShown)))
    }

    private func settlePastes() {
        if cover != nil {
            interactiveTerminalView.holdsPaste = { [weak self] in self?.holdPaste($0) == true }
        } else {
            interactiveTerminalView.holdsPaste = typeAhead.map { ahead in { [weak ahead] in ahead?.hold(paste: $0) == true } }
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
        let output = TerminalOutput(
            writesOnMain: true,
            write: { [weak self] data in
                MainActor.assumeIsolated { self?.sendInput(data) }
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
                    self.onViewportSizeChange?(self.target.pane.paneID, cols, rows)
                    self.syncViewportToServerIfNeeded(immediate: false)
                }
            }
        )
        let session = output.session
        self.memorySession = session
        interactiveTerminalView.output = output
        terminalView.configuration = TerminalSurfaceOptions(
            backend: .inMemory(session),
            workingDirectory: nil,
            context: .split
        )
        terminalView.fitToSize()
    }

    /// None while keys are on their way: that they do not get through can be why this connection ends, and it would wait for them.
    private var streamToLeave: UInt32 { isSendingInput || isWriting ? 0 : leaseMachine.activeStreamID }

    private func restartConnectionLoop(isReconnect: Bool = false) {
        guard !didTerminate else { return }
        connectionEpoch &+= 1
        resumePaneWaiters()
        let epoch = connectionEpoch
        discardHeldOutput()
        connectTask?.cancel()
        connectTask = nil

        let previousSender = outboundSender
        outboundSender = nil
        previousSender?.stopAndDiscard()

        let previous = transport
        let oldStreamID = streamToLeave
        transport = nil
        serverViewportSize = nil
        forgetSentSizes()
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
            if isAsleep { return leaveOut() }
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
                var isLate = false
                while isAwaitingPane {
                    isLate = true
                    await withCheckedContinuation { paneWaiters.append($0) }
                    guard !didTerminate, !Task.isCancelled, connectionEpoch == epoch else {
                        sender.stopAndDiscard()
                        conn.close()
                        return
                    }
                }
                // Only force observer+pause on reconnect while hidden so background reconnects never steal leases,
                // and a pane that the user has left before Axon named it does not either,
                // while initial open (before Stage mounts and calls setVisible(true)) subscribes cleanly as owner.
                let subscribeOK = await sendSubscribe(
                    for: target,
                    on: sender,
                    epoch: epoch,
                    forceObserver: (isReconnect || isLate) && !isVisibleNow && !isHoldingInput && box.isEmpty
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
            forgetSentSizes()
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
        isSizeOfAnother = false
        let size = (columns: Int(cols), rows: Int(rows))
        lastRequestedServerSize = size
        sizesOnTheirWay = [size]
        sizesFromHere = [size]
        lastSizeSentAt = .now
        streamPaneKey = item.key
        interactiveTerminalView.output?.follow(item)
        leaseMachine.beginSubscription(streamID: streamID)
        var sub = AxonSubscribePayload(
            paneKey: item.key,
            cols: cols,
            rows: rows,
            isOwner: wantOwner
        )
        (hearsShown, toldShown, instance, hasPicture) = (false, isVisibleNow && isInSight, nil, false)
        sub.hidden = !toldShown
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
        sizesOnTheirWay = []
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
        if awaitsScreen { deliver() }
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
            // Also when that is more than there is room for: in a smaller grid the text would break. The end of it, with the prompt, is seen.
            let targetW = ceil(CGFloat(server.columns) * m.cellWidthPt + Self.paddingXPt) + 1
            let targetH = ceil(CGFloat(server.rows) * m.cellHeightPt + Self.paddingYPt) + 1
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

    /// Somebody at another device has given the pane another size than it has room for here.
    var isTakenOver: Bool { serverViewportSize.map { $0 != lastViewportSize } ?? false }

    /// The pane is on the screen again with the size it had, so there is nothing to send. Somebody else may have it all the same.
    func takeSizeBackIfNewsComes() {
        if UserActivity.isRecent { takesSizeBackUntil = .now + Self.newsOfAnotherDevice }
    }

    /// The user does something here, so the pane gets the size it has room for here. This is never asked for by what the terminal
    /// writes: it answers programs by itself, on every device, and the devices would take the size from each other without end.
    func userActs() {
        UserActivity.note()
        takeSize()
    }

    /// Whether this snapshot is for a size that this terminal has given the pane. They come in the order of the sizes.
    private func isFromHere(_ size: (columns: Int, rows: Int)) -> Bool {
        if let first = sizesFromHere.firstIndex(where: { $0 == size }) {
            sizesFromHere.removeFirst(first + 1)
            return true
        }
        if let lastRequestedServerSize, lastRequestedServerSize == size { return true }
        sizesFromHere = []
        return false
    }

    /// Not while the mouse is down: the snapshot that follows would replace the text the user is selecting.
    private func takeSize() {
        guard let server = serverViewportSize else {
            actedBeforeSize = .now
            return
        }
        // Also when it is the same by chance: from now on it changes with the room here.
        guard !interactiveTerminalView.isMouseDown, server != lastViewportSize || isSizeOfAnother else { return }
        sendSize(takingOver: true)
    }

    /// The terminal has the focus now, and it did not have it before. A click brings the focus before the terminal hears of the click
    /// itself, so this lets it go first.
    private func userCame() {
        Task { @MainActor [weak self] in
            if UserActivity.isRecent { self?.takeSize() }
        }
    }

    private var isFirstResponder: Bool { (terminalView.window?.firstResponder as? NSView)?.isDescendant(of: terminalView) == true }

    func syncViewportToServerIfNeeded(immediate: Bool = true) {
        guard !didTerminate, leaseMachine.canSendInteractive else { return }
        if immediate || lastRequestedServerSize.map({ $0 == lastViewportSize }) != false {
            sendSize(takingOver: false)
            return
        }
        // It sends the size itself.
        if isSyncing { return }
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
                (instance, hearsShown, confirmsInput) = (state.instanceId, state.hearsShown == true, state.confirmsInput == true)
                tellShown()
                setConnectionState(.connected)
                syncViewportToServerIfNeeded()
                return (.continue, true)
            case .reconnecting:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                forgetSentSizes()
                setConnectionState(.reconnecting)
                return (.reconnect, false)
            case .exited:
                flushHeldOutput()
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                forgetSentSizes()
                setLoading(false)
                endWithPane()
                return (.exited, false)
            }
        case let .hydrateSnapshot(_, _, cols, rows, rawBytes):
            // Render strictly at server dimensions (leaving blank margin on mismatch) and NEVER echo Resize,
            // except once for a focus that came before this snapshot.
            let size = (columns: Int(cols), rows: Int(rows))
            let isFirst = serverViewportSize == nil
            hasPicture = true
            // The same picture can come twice. That says nothing new about the size.
            if serverViewportSize.map({ $0 == size }) != true { isSizeOfAnother = !isFromHere(size) }
            serverViewportSize = size
            // Several sizes can have one snapshot, for the last of them. If this one is not ours, somebody else has the size now, and none
            // is on its way any more.
            if let last = sizesOnTheirWay.lastIndex(where: { $0 == size }) { sizesOnTheirWay.removeFirst(last + 1) } else if isSizeOfAnother { sizesOnTheirWay = [] }
            applyTerminalViewportLayout()
            checkGridAfterSnapshot()
            let hasActed = actedBeforeSize.map { $0.duration(to: .now) < Self.actCounts } == true
            if hasActed || (isTakenOver && takesSizeBackUntil.map { .now < $0 } == true), leaseMachine.canSendInteractive {
                actedBeforeSize = nil
                takeSize()
            }
            // The room can have changed since the subscription.
            if isFirst { syncViewportToServerIfNeeded() }
            // It only starts. The last screen stays until the new one is there.
            if cover != nil, !awaitsScreen { return (.continue, true) }
            // A snapshot repaints everything, so it replaces whatever is still held.
            heldOutput = HeldOutput(snapshot: awaitsScreen ? Self.cursorOn + rawBytes : rawBytes)
            flushHeldOutputSoon()
            typeAhead?.saw(rawBytes, isPicture: true)
            // While output is held, `flushHeldOutput` ends the loading state.
            if heldOutput == nil { setLoading(false) }
            return (.continue, true)
        case let .output(bytes):
            if cover != nil, delivery == nil, heldOutput == nil || !awaitsScreen { return (.continue, false) }
            receiveInOrder(bytes)
            typeAhead?.saw(bytes)
            if isLoading, heldOutput == nil {
                setLoading(false)
            }
            return (.continue, false)
        case let .inputWritten(number):
            writtenNumber = number
            return (.continue, false)
        case let .error(err):
            leaseMachine.applyError(err, streamID: frame.streamID)
            setLoading(false)
            NSLog("Nekox axon stream error (%@): %@ - %@", target.key, err.code, err.message)
            switch err.code {
            case "lease_required":
                forgetSentSizes()
                return (.continue, false)
            case "pane_not_found", "pane_exited":
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                forgetSentSizes()
                endWithPane()
                return (.exited, false)
            case "pane_asleep":
                // The pane is still there, and so is this connection.
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                forgetSentSizes()
                subscribedAsOwner = false
                leaseMachine.markDisconnected()
                // The list tells what it really is.
                if sleep == nil || sleep?.state == .ending && !isSleepListed { sleep = AxonPaneSleep(state: .asleep, cols: 0, rows: 0) }
                leaveOut()
                // The user has come back and typed before this was known.
                if !box.isEmpty { wakeForUser() }
                return (.continue, true)
            default:
                outboundSender?.discardPending(forStreamID: frame.streamID)
                serverViewportSize = nil
                forgetSentSizes()
                setConnectionState(.reconnecting)
                return (.reconnect, false)
            }
        default:
            return (.continue, false)
        }
    }

    /// Not everyone who hears of the end also ends this terminal. What was typed has no pane any more in any case.
    private func endWithPane() {
        setConnectionState(.disconnected)
        leaseMachine.markExited()
        dropUnsentInput()
        onExit?(0)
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
        // It is told again and again, also when nothing has changed.
        let hadKeys = hasKeys
        hasKeys = focused && terminalView.window?.isKeyWindow == true
        if hasKeys, !hadKeys { userCame() }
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
