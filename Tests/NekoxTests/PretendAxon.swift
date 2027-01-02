import Foundation
import GhosttyTerminal
@testable import Nekox

/// A pane of Axon with a program in it. As the real one, it answers a new size at once with the old text, cut to that size. The
/// program paints for the new size a little later. Who has given the size last is remembered, by the rules of `should_apply_resize`.
final class PretendAxon: AxonTermTransport, @unchecked Sendable {
    enum Program {
        /// A prompt, painted again after a new size.
        case shell
        /// Lines without end.
        case flood
        /// All of the screen after a new size, and something that turns all the time.
        case agent
        /// Nothing yet, as one that has only just started.
        case blank
    }

    struct Plan {
        var program = Program.shell
        /// One way, in milliseconds.
        var delay = 1.5
        /// Sizes are taken, but nothing comes back.
        var isMute = false
        /// The snapshot after a new size comes this much later, in milliseconds.
        var late = 0.0
        /// The first snapshot comes this much later, in milliseconds.
        var firstLate = 0.0
        /// So long until a frame is sent, in milliseconds.
        var sending = 0.0
        /// The size of a phone that uses the pane already.
        var phone: [Int]?
        /// What the slot takes for its size until the terminal has told.
        var estimate: [Int]?
        /// Whoever connects may look, but not type.
        var isReadOnly = false
        /// Several Macs have the pane open, and all of them may type, as with the real one.
        var isShared = false
        /// Nobody gets a connection.
        var isAway = false
        /// It says so much later that the terminal is back, in milliseconds.
        var resuming = 0.0
        /// What the program writes each time that it has painted for a new size.
        var says = ""
    }

    /// The panes as the host has them, by their keys, whichever terminal is connected to them. The last one that wants to type may,
    /// and one that only looks takes that from nobody.
    final class Host: @unchecked Sendable {
        private let lock = NSLock()
        private var _typed: [String: String] = [:]
        private var _refused: [String: String] = [:]
        private var connected: [(key: String, connection: () -> PretendAxon?)] = []

        /// What each pane has got.
        var typed: [String: String] { lock.withLock { _typed } }
        /// What came from a terminal that may not type.
        var refused: [String: String] { lock.withLock { _refused } }

        fileprivate func take(_ input: Data, for key: String, isAllowed: Bool) {
            let text = String(decoding: input, as: UTF8.self)
            lock.withLock { if isAllowed { _typed[key, default: ""] += text } else { _refused[key, default: ""] += text } }
        }

        fileprivate func connect(_ new: PretendAxon, to key: String, wantsKeys: Bool) {
            let others = lock.withLock { () -> [PretendAxon] in
                let others = connected.filter { $0.key == key }.compactMap { $0.connection() }.filter { $0 !== new }
                connected.removeAll { one in one.connection().map { $0 === new } ?? true }
                connected.append((key, { [weak new] in new }))
                return others
            }
            if wantsKeys, !new.pane.plan.isShared { others.forEach { other in other.queue.async { other.loseLease() } } }
        }

        fileprivate func leave(_ old: PretendAxon) { lock.withLock { connected.removeAll { one in one.connection().map { $0 === old } ?? true } } }

        /// The program in this pane writes this. Everyone who is connected sees it.
        func write(_ text: String, in key: String) {
            let all = lock.withLock { connected.filter { $0.key == key }.compactMap { $0.connection() } }
            all.forEach { one in one.queue.async { one.answer(.output(Data(text.utf8))) } }
        }
    }

    /// What becomes of the next size.
    enum Fate {
        case lost, failed, refused
        /// The program gets it, but its snapshot is lost.
        case unanswered
        /// The next keys arrive, or not, and that takes a while to be known.
        case lateKeys, lostKeys
        /// The next keys arrive, or not, and the connection breaks before that is known.
        case brokenAfterKeys, brokenBeforeKeys
        /// The next keys arrive, but that is known only after some seconds, or not before the connection ends.
        case slowKeys, stuckKeys
        /// Axon gets the next keys of a box, but the connection ends before the program has them. Or it has them, and nobody tells.
        case droppedKeys, unconfirmedKeys
        /// The next keys do not even leave this Mac, and nobody tells.
        case jammedKeys
    }

    /// Shared by the test and the connections of one pane.
    final class Pane: @unchecked Sendable {
        private let lock = NSLock()
        private var _plan: Plan
        private var _sizes: [[Int]] = []
        private var _fate: Fate?
        private var _typed = Data(), _parts: [String] = [], _shown: [Bool] = []
        private var _instance = "i-1", _breaksAt: String?
        private var isOfPhone = false
        private var lastOfOurs: [Int] = []
        /// Of a shared one: the size that each has given it, and who was the last.
        private var lastOf: [ObjectIdentifier: [Int]] = [:]
        private var owner: ObjectIdentifier?
        private var sharing: [() -> PretendAxon?] = []
        fileprivate weak var connection: PretendAxon? { didSet { sharing.append { [weak connection] in connection } } }
        fileprivate let host: Host
        init(_ plan: Plan, host: Host = Host()) {
            _plan = plan
            self.host = host
            if let phone = plan.phone { _sizes = [phone]; isOfPhone = true }
        }
        /// What the program has now.
        var size: [Int] { sizes.last ?? [] }
        var nextFate: Fate? {
            get { lock.withLock { _fate } }
            set { lock.withLock { _fate = newValue } }
        }
        fileprivate func takeFate(_ fates: Fate...) -> Fate? {
            lock.withLock {
                guard let fate = _fate, fates.contains(fate) else { return nil }
                _fate = nil
                return fate
            }
        }

        /// Whether the program has another size now.
        fileprivate func resize(to size: [Int], isSubscription: Bool, by one: PretendAxon) -> Bool {
            lock.withLock {
                let id = ObjectIdentifier(one)
                defer { lastOfOurs = size; lastOf[id] = size }
                let isOfAnother = isOfPhone || (_plan.isShared && owner != nil && owner != id)
                if isOfAnother, isSubscription || (_plan.isShared ? lastOf[id] : lastOfOurs) == size { return false }
                isOfPhone = false
                owner = id
                guard _sizes.last != size else { return false }
                _sizes.append(size)
                return true
            }
        }

        /// Somebody uses the pane at a phone.
        func phoneTakes(_ size: [Int]) {
            let isNew = lock.withLock {
                isOfPhone = true
                guard _sizes.last != size else { return false }
                _sizes.append(size)
                return true
            }
            if isNew { tellAll() }
        }

        /// Everyone who shows the pane hears of a new size.
        fileprivate func tellAll() {
            guard plan.isShared else { connection?.sizeChanged(); return }
            sharing.compactMap { $0() }.forEach { $0.sizeChanged() }
        }

        fileprivate func leave(_ one: PretendAxon) { lock.withLock { if owner == ObjectIdentifier(one) { owner = nil } } }

        /// All that the program was sent.
        var typed: String { lock.withLock { String(decoding: _typed, as: UTF8.self) } }
        /// The same, as it came.
        var parts: [String] { lock.withLock { _parts } }
        fileprivate func take(_ input: Data) {
            lock.withLock {
                _typed.append(input)
                _parts.append(String(decoding: input, as: UTF8.self))
            }
        }
        /// Whether the terminal is on a screen, each time that it has told.
        var shown: [Bool] { lock.withLock { _shown } }
        fileprivate func hear(_ isShown: Bool) { lock.withLock { _shown.append(isShown) } }
        var instance: String { get { lock.withLock { _instance } } set { lock.withLock { _instance = newValue } } }
        /// The connection breaks while this is sent, and nobody knows whether it has arrived.
        var breaksAt: String? { get { lock.withLock { _breaksAt } } set { lock.withLock { _breaksAt = newValue } } }
        /// The program writes this.
        func write(_ text: String) { connection?.queue.async { [weak connection] in connection?.answer(.output(Data(text.utf8))) } }

        func disconnect() { connection?.close() }
        /// The program ends.
        func exit() {
            connection?.queue.async { [weak connection] in connection?.answer(.streamState(AxonStreamState(state: .exited, paneKey: nil, leaseGranted: false, leaseGen: nil))) }
        }
        /// Its agent goes to sleep. The pane stays.
        func fallAsleep() {
            connection?.queue.async { [weak connection] in connection?.answer(.error(AxonStreamError(code: "pane_asleep", message: "asleep"))) }
        }
        /// Whoever is connected may type from now on.
        func grant() {
            plan.isReadOnly = false
            connection?.queue.async { [weak connection] in connection?.grant(9) }
        }
        var plan: Plan {
            get { lock.withLock { _plan } }
            set { lock.withLock { _plan = newValue } }
        }
        /// Each size that the program was told, one after the other.
        var sizes: [[Int]] { lock.withLock { _sizes } }
    }

    private let pane: Pane
    fileprivate let queue = DispatchQueue(label: "pretend-axon")
    // All of these only on the queue.
    private var size = (cols: 0, rows: 0)
    private var painted = (cols: 0, rows: 0)
    private var stream: UInt32 = 0
    private var key = ""
    private var mayType = false
    private var line = 0
    private var timer: DispatchSourceTimer?
    private var outbox: [AxonTermFrame] = []
    private var sizeCount = 0

    private let lock = NSLock()
    private var inbox: [AxonTermFrame] = []
    private var waiter: CheckedContinuation<AxonTermFrame, Error>?
    private var isClosed = false
    /// Some keys do not get through, and nothing that is sent after them does.
    private var isStuck = false

    init(_ pane: Pane) {
        self.pane = pane
        pane.connection = self
    }

    private func after(_ ms: Double, _ body: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + ms / 1000, execute: body)
    }

    func connect() async throws { if pane.plan.isAway { throw AxonQuicError.streamClosed } }

    func send(_ frame: AxonTermFrame) async throws {
        if pane.plan.sending > 0 { try await Task.sleep(for: .milliseconds(Int(pane.plan.sending))) }
        if lock.withLock({ isStuck }) { try await waitUntilClosed() }
        if case .resize = frame.payload, pane.takeFate(.failed) != nil { throw AxonQuicError.streamClosed }
        if let data = keys(in: frame), pane.breaksAt == String(decoding: data, as: UTF8.self) {
            pane.breaksAt = nil
            close()
            throw AxonQuicError.streamClosed
        }
        if keys(in: frame) != nil, let fate = pane.takeFate(.lateKeys, .lostKeys, .brokenAfterKeys, .brokenBeforeKeys, .slowKeys, .stuckKeys, .jammedKeys) {
            if ![.lostKeys, .brokenBeforeKeys, .jammedKeys].contains(fate) { after(0) { [weak self] in self?.take(frame) } }
            if fate == .stuckKeys || fate == .jammedKeys { lock.withLock { isStuck = true } }
            // Also when the terminal has ended meanwhile.
            await withCheckedContinuation { told in DispatchQueue.global().asyncAfter(deadline: .now() + (fate == .slowKeys ? 4 : 0.4)) { told.resume() } }
            switch fate {
            case .lostKeys: throw AxonFrameNotSent(reason: AxonQuicError.streamClosed)
            case .brokenAfterKeys, .brokenBeforeKeys:
                close()
                throw AxonQuicError.streamClosed
            case .stuckKeys, .jammedKeys: try await waitUntilClosed()
            default: return
            }
        }
        // What was sent arrives, also if the terminal ends right after it.
        after(pane.plan.delay) { self.take(frame) }
    }

    private func keys(in frame: AxonTermFrame) -> Data? {
        switch frame.payload {
        case let .input(data), let .confirmedInput(_, data): data
        default: nil
        }
    }

    private func waitUntilClosed() async throws {
        while !lock.withLock({ isClosed }) { await withCheckedContinuation { told in DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { told.resume() } } }
        throw AxonQuicError.streamClosed
    }

    fileprivate func sizeChanged() {
        queue.async { [weak self] in self?.tellSize() }
    }

    private func tellSize() {
        size = (pane.size[0], pane.size[1])
        sizeCount += 1
        let count = sizeCount
        after(pane.plan.late) { [weak self] in
            guard let self, count == sizeCount else { return }
            answer(snapshot())
            switch pane.plan.program {
            // As zsh was measured, and an agent that takes its time.
            case .shell, .flood: after(100) { [weak self] in self?.repaint(count) }
            case .agent: after(40) { [weak self] in self?.repaint(count) }
            case .blank: break
            }
        }
    }

    fileprivate func loseLease() {
        mayType = false
        answer(.streamState(AxonStreamState(state: .connected, paneKey: nil, instanceId: pane.instance, leaseGranted: false, leaseGen: nil, hearsShown: true, confirmsInput: true)))
    }

    fileprivate func grant(_ number: UInt64) {
        let isGranted = !pane.plan.isReadOnly
        mayType = isGranted
        answer(.streamState(AxonStreamState(state: .connected, paneKey: nil, instanceId: pane.instance, leaseGranted: isGranted, leaseGen: isGranted ? number : nil, hearsShown: true, confirmsInput: true)))
    }

    private func take(_ frame: AxonTermFrame) {
        switch frame.payload {
        case let .subscribe(wanted):
            stream = frame.streamID
            key = wanted.paneKey
            pane.hear(!wanted.hidden)
            pane.host.connect(self, to: key, wantsKeys: wanted.isOwner)
            // The size is that of whoever types.
            if wanted.isOwner || pane.sizes.isEmpty { _ = pane.resize(to: [Int(wanted.cols), Int(wanted.rows)], isSubscription: true, by: self) }
            size = (pane.size[0], pane.size[1])
            painted = size
            if wanted.isOwner { grant(1) } else { loseLease() }
            guard pane.plan.firstLate == 0 else { return after(pane.plan.firstLate) { [weak self] in self?.begin() } }
            begin()
        case let .resize(cols, rows):
            switch pane.takeFate(.lost, .refused, .unanswered) {
            case .refused?:
                answer(.error(AxonStreamError(code: "lease_required", message: "refused")))
                after(30) { [weak self] in self?.grant(2) }
            case nil: if pane.resize(to: [Int(cols), Int(rows)], isSubscription: false, by: self) { if pane.plan.isShared { pane.tellAll() } else { tellSize() } }
            case .unanswered?: _ = pane.resize(to: [Int(cols), Int(rows)], isSubscription: false, by: self); size = (pane.size[0], pane.size[1])
            default: break
            }
        case let .shown(isShown): pane.hear(isShown)
        case .pause: loseLease()
        case .resume:
            guard pane.plan.resuming == 0 else { return after(pane.plan.resuming) { [weak self] in self?.resume() } }
            resume()
        case .unsubscribe:
            timer?.cancel()
            pane.host.leave(self)
            pane.leave(self)
        case let .input(data):
            pane.host.take(data, for: key, isAllowed: mayType)
            if mayType { pane.take(data) }
        case let .confirmedInput(number, data):
            guard mayType else { return answer(.error(AxonStreamError(code: "lease_required", message: "refused"))) }
            let fate = pane.takeFate(.droppedKeys, .unconfirmedKeys)
            if fate == .droppedKeys { return close() }
            pane.host.take(data, for: key, isAllowed: true)
            pane.take(data)
            if fate == nil { answer(.inputWritten(number)) }
        default: break
        }
    }

    private func resume() {
        size = (pane.size[0], pane.size[1])
        grant(3)
        answer(snapshot())
    }

    private func repaint(_ count: Int) {
        guard count == sizeCount else { return }
        painted = size
        answer(.output(Data(("\u{1B}[H\u{1B}[J" + screen() + pane.plan.says).utf8)))
    }

    /// The first row is a rule from edge to edge, so that it shows for which width it was painted.
    private func screen() -> String {
        if pane.plan.program == .blank { return "" }
        let cols = min(painted.cols, size.cols)
        return String(repeating: "=", count: cols) + "\r\nfor \(painted.cols)x\(painted.rows)\r\n$ "
    }

    private func snapshot() -> AxonTermPayload {
        let text = "\u{1B}[?2026h\u{1B}[H\u{1B}[J" + screen() + "\u{1B}[?2026l"
        return .hydrateSnapshot(cursorX: 2, cursorY: 2, cols: UInt16(size.cols), rows: UInt16(size.rows), rawBytes: Data(text.utf8))
    }

    private func begin() {
        answer(snapshot())
        start()
    }

    private func start() {
        let every: Int
        switch pane.plan.program {
        case .shell, .blank: return
        case .flood: every = 4
        case .agent: every = 80
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(every))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            line += 1
            let text = pane.plan.program == .flood
                ? "\u{1B}[5;1Hline \(line) " + String(repeating: "x", count: 40) : "\u{1B}[5;1H\("|/-\\".map(String.init)[line % 4]) working \(line)"
            answer(.output(Data(text.utf8)))
        }
        timer.resume()
        self.timer = timer
    }

    /// In the order in which they were said.
    fileprivate func answer(_ payload: AxonTermPayload) {
        guard !pane.plan.isMute else { return }
        outbox.append(AxonTermFrame(streamID: stream, payload: payload))
        after(pane.plan.delay) { [weak self] in
            guard let self, !outbox.isEmpty else { return }
            let frame = outbox.removeFirst()
            lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
                if waiter == nil { inbox.append(frame) }
                defer { waiter = nil }
                return waiter
            }?.resume(returning: frame)
        }
    }

    func close() {
        pane.leave(self)
        queue.async { [weak self] in self?.timer?.cancel() }
        lock.withLock { () -> CheckedContinuation<AxonTermFrame, Error>? in
            isClosed = true
            defer { waiter = nil }
            return waiter
        }?.resume(throwing: AxonQuicError.streamClosed)
    }

    func receive() async throws -> AxonTermFrame {
        try await withCheckedThrowingContinuation { continuation in
            let next: Result<AxonTermFrame, Error>? = lock.withLock {
                if isClosed { return .failure(AxonQuicError.streamClosed) }
                if inbox.isEmpty { waiter = continuation; return nil }
                return .success(inbox.removeFirst())
            }
            if let next { continuation.resume(with: next) }
        }
    }
}
