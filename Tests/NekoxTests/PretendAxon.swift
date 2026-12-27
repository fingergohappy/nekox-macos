import Foundation
import GhosttyTerminal
@testable import Nekox

/// A pane of Axon with a program in it. As the real one, it answers a new size at once with the old text, cut to that size. The
/// program paints for the new size a little later.
final class PretendAxon: AxonTermTransport, @unchecked Sendable {
    enum Program {
        /// A prompt, painted again after a new size.
        case shell
        /// Lines without end.
        case flood
        /// All of the screen after a new size, and something that turns all the time.
        case agent
    }

    struct Plan {
        var program = Program.shell
        /// One way, in milliseconds.
        var delay = 1.5
        /// Sizes are taken, but nothing comes back.
        var isMute = false
        /// The snapshot after a new size comes this much later, in milliseconds.
        var late = 0.0
    }

    /// Shared by the test and the connections of one pane.
    final class Pane: @unchecked Sendable {
        private let lock = NSLock()
        private var _plan: Plan
        private var _sizes: [[Int]] = []
        init(_ plan: Plan) { _plan = plan }
        var plan: Plan {
            get { lock.withLock { _plan } }
            set { lock.withLock { _plan = newValue } }
        }
        /// Each size that the program was told, one after the other.
        var sizes: [[Int]] { lock.withLock { _sizes } }
        fileprivate func add(_ size: [Int]) { lock.withLock { _sizes.append(size) } }
    }

    private let pane: Pane
    private let queue = DispatchQueue(label: "pretend-axon")
    // All of these only on the queue.
    private var size = (cols: 0, rows: 0)
    private var painted = (cols: 0, rows: 0)
    private var stream: UInt32 = 0
    private var line = 0
    private var timer: DispatchSourceTimer?
    private var outbox: [AxonTermFrame] = []
    private var sizeCount = 0

    private let lock = NSLock()
    private var inbox: [AxonTermFrame] = []
    private var waiter: CheckedContinuation<AxonTermFrame, Error>?
    private var isClosed = false

    init(_ pane: Pane) { self.pane = pane }

    private func after(_ ms: Double, _ body: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + ms / 1000, execute: body)
    }

    func connect() async throws {}

    func send(_ frame: AxonTermFrame) async throws {
        after(pane.plan.delay) { [weak self] in self?.take(frame) }
    }

    private func take(_ frame: AxonTermFrame) {
        switch frame.payload {
        case let .subscribe(wanted):
            stream = frame.streamID
            size = (Int(wanted.cols), Int(wanted.rows))
            painted = size
            pane.add([size.cols, size.rows])
            answer(.streamState(AxonStreamState(state: .connected, paneKey: wanted.paneKey, leaseGranted: true, leaseGen: 1)))
            answer(snapshot())
            start()
        case let .resize(cols, rows):
            guard size != (Int(cols), Int(rows)) else { return }
            size = (Int(cols), Int(rows))
            pane.add([size.cols, size.rows])
            sizeCount += 1
            let count = sizeCount
            after(pane.plan.late) { [weak self] in
                guard let self, count == sizeCount else { return }
                answer(snapshot())
                switch pane.plan.program {
                // As zsh was measured, and an agent that takes its time.
                case .shell, .flood: after(100) { [weak self] in self?.repaint(count) }
                case .agent: after(40) { [weak self] in self?.repaint(count) }
                }
            }
        case .unsubscribe:
            timer?.cancel()
        default: break
        }
    }

    private func repaint(_ count: Int) {
        guard count == sizeCount else { return }
        painted = size
        answer(.output(Data(("\u{1B}[H\u{1B}[J" + screen()).utf8)))
    }

    /// The first row is a rule from edge to edge, so that it shows for which width it was painted.
    private func screen() -> String {
        let cols = min(painted.cols, size.cols)
        return String(repeating: "=", count: cols) + "\r\nfor \(painted.cols)x\(painted.rows)\r\n$ "
    }

    private func snapshot() -> AxonTermPayload {
        let text = "\u{1B}[?2026h\u{1B}[H\u{1B}[J" + screen() + "\u{1B}[?2026l"
        return .hydrateSnapshot(cursorX: 2, cursorY: 2, cols: UInt16(size.cols), rows: UInt16(size.rows), rawBytes: Data(text.utf8))
    }

    private func start() {
        let every: Int
        switch pane.plan.program {
        case .shell: return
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
    private func answer(_ payload: AxonTermPayload) {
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
