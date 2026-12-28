import Foundation

/// What the user types into a new terminal before its shell reads it.
///
/// Sent at once, it would be on the screen twice: once from the system, above the prompt, and once from the shell. So it waits for
/// the shell to say that it edits a line (it asks for bracketed paste then: zsh, fish, bash 5.1). For any other program it waits
/// until nothing more is written, and not for long.
final class TypeAhead: @unchecked Sendable {
    private static let editsLine = Data("\u{1B}[?2004h".utf8)
    private static let quiet: DispatchTimeInterval = .milliseconds(300), limit: DispatchTimeInterval = .seconds(3)

    private let lock = NSLock()
    private let queue: DispatchQueue
    private let send: @Sendable (Data) -> Void
    private var held = Data()
    private var isOver = false
    /// The end of the last output, in which the word can have begun.
    private var tail = Data()
    private var timer: DispatchWorkItem?
    private var end: DispatchTime?

    init(queue: DispatchQueue = .main, send: @escaping @Sendable (Data) -> Void) {
        self.queue = queue
        self.send = send
    }

    /// False if the shell reads by now, and for what the terminal itself answers to a program.
    func hold(_ data: Data) -> Bool {
        lock.withLock {
            guard !isOver, !TmuxCCParser.stripTerminalQueryResponses(data).isEmpty else { return false }
            held.append(data)
            return true
        }
    }

    /// From now on something can be sent.
    func programRuns() {
        lock.withLock { if !isOver, end == nil { wait(until: .now() + Self.limit) } }
    }

    func saw(_ output: Data) {
        lock.withLock {
            guard !isOver else { return }
            tail.append(output)
            if tail.range(of: Self.editsLine) != nil { return finish() }
            tail = Data(tail.suffix(Self.editsLine.count - 1))
            wait(until: .now() + Self.quiet)
        }
    }

    private func wait(until time: DispatchTime) {
        // The first one after the start is the last at which it ends.
        let time = min(time, end ?? .now() + Self.limit)
        end = end ?? .now() + Self.limit
        timer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            lock.withLock { self.finish() }
        }
        timer = item
        queue.asyncAfter(deadline: time, execute: item)
    }

    /// Inside of the lock, so that nothing overtakes it.
    private func finish() {
        guard !isOver else { return }
        isOver = true
        timer?.cancel()
        timer = nil
        if !held.isEmpty { send(held) }
        held = Data()
        tail = Data()
    }
}
