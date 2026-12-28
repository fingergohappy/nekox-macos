import Foundation

/// What the user types into a new terminal before its shell reads it.
///
/// Sent at once, it would be on the screen twice: once from the system, above the prompt, and once from the shell. So it waits for
/// the shell to say that it edits a line (it asks for bracketed paste then: zsh, fish, bash 5.1). For any other program it waits
/// until that stops in the middle of a line, as after a prompt, and not for long.
///
/// Nothing is lost on the way: as long as the pane does not take keys, everything stays here, and in its order.
final class TypeAhead: @unchecked Sendable {
    typealias Send = @Sendable (Data, _ done: @escaping @Sendable (_ isSent: Bool) -> Void) -> Void
    /// Whether the shell may get a paste whose lines it would run at once. Nil if nobody can be asked now: see `askAgain`.
    typealias Ask = @Sendable (String, _ answer: @escaping @Sendable (Bool?) -> Void) -> Void

    private enum Item {
        case keys(Data)
        case paste(String, isAllowed: Bool)
    }

    private enum Step {
        case send(Data, count: Int)
        case ask(String)
    }

    private static let editsLine = Data("\u{1B}[?2004h".utf8), asksForCursor = Data("\u{1B}[6n".utf8)
    /// Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-\.
    private static let stops: Set<UInt8> = [0x03, 0x04, 0x1A, 0x1C]
    private static let quiet: DispatchTimeInterval = .milliseconds(700), limit: DispatchTimeInterval = .seconds(3), again: DispatchTimeInterval = .milliseconds(300)

    private let lock = NSLock()
    private let queue: DispatchQueue
    private let send: Send
    private let ask: Ask
    private var held: [Item] = []
    /// The first ones that go also while the shell does not read.
    private var due = 0
    /// The pane takes keys.
    private var isOpen = false
    /// The shell reads by now, or has had its time.
    private var isReading = false
    private var knowsPastes = false
    /// Something is on its way, or somebody is asked.
    private var isBusy = false
    private var isOver = false
    /// The end of the last output, in which a word can have begun.
    private var tail = Data()
    private var line = LineEnd()
    private var isCursorAskedFor = false
    private var timer: DispatchWorkItem?
    private var end: DispatchTime?

    init(queue: DispatchQueue = .main, ask: @escaping Ask = { $1(false) }, send: @escaping Send) {
        self.queue = queue
        self.ask = ask
        self.send = send
    }

    /// False if the shell has all of it by now, and for what the terminal itself answers to a program.
    func hold(_ data: Data) -> Bool {
        let isHeld = lock.withLock {
            guard !isOver, !isAnswer(data) else { return false }
            if data.count == 1, Self.stops.contains(data[data.startIndex]) {
                // It does not wait, and what was typed before goes first. A paste that could run would not be stopped by it.
                due = held.firstIndex { isRunningLines($0) } ?? held.count
                held.insert(.keys(data), at: due)
                due += 1
            } else {
                held.append(.keys(data))
            }
            return true
        }
        if isHeld { advance() }
        return isHeld
    }

    /// False if the shell has said by now whether it can tell a paste from keys.
    func hold(paste text: String) -> Bool {
        let isHeld = lock.withLock {
            guard !isOver, !text.isEmpty else { return false }
            held.append(.paste(text, isAllowed: false))
            return true
        }
        if isHeld { advance() }
        return isHeld
    }

    /// Whether the pane takes keys: it is connected, and the user may type there.
    func paneIsOpen(_ isOpen: Bool) {
        lock.withLock {
            guard !isOver, self.isOpen != isOpen else { return }
            self.isOpen = isOpen
            timer?.cancel()
            timer = nil
            end = nil
            if isOpen, !isReading { wait(until: .now() + (line.isInLine ? Self.quiet : Self.limit)) }
        }
        advance()
    }

    /// `isPicture`: this is the screen as it is, and not what the program writes just now.
    func saw(_ output: Data, isPicture: Bool = false) {
        guard !output.isEmpty else { return }
        lock.withLock {
            guard !isOver else { return }
            let text = tail + output
            if text.range(of: Self.asksForCursor) != nil { isCursorAskedFor = true }
            if text.range(of: Self.editsLine) != nil {
                knowsPastes = true
                isReading = true
            }
            tail = Data(text.suffix(Self.editsLine.count - 1))
            if isPicture || isReading { return }
            line.read(output)
            if isOpen { wait(until: .now() + (line.isInLine ? Self.quiet : Self.limit)) }
        }
        advance()
    }

    /// Somebody can be asked now.
    func askAgain() { advance() }

    /// How many characters are still here.
    var unsent: Int {
        lock.withLock {
            held.reduce(0) { sum, item in
                switch item {
                // An arrow key is no text.
                case let .keys(data): sum + (data.first == 0x1B ? 0 : String(decoding: data, as: UTF8.self).unicodeScalars.count { $0.value >= 0x20 && $0.value != 0x7F })
                case let .paste(text, _): sum + text.count
                }
            }
        }
    }

    /// A prompt that asks where the cursor is gets "row 1, column 2" in the same words as Shift and F3.
    private func isAnswer(_ data: Data) -> Bool {
        guard TmuxCCParser.stripTerminalQueryResponses(data).isEmpty else { return false }
        guard data.count > 5, data.starts(with: Data("\u{1B}[1;".utf8)), data.last == UInt8(ascii: "R") else { return true }
        defer { isCursorAskedFor = false }
        return isCursorAskedFor
    }

    private func isRunningLines(_ item: Item) -> Bool {
        guard !knowsPastes, case let .paste(text, isAllowed: false) = item else { return false }
        return text.contains { $0.isNewline }
    }

    private func wait(until time: DispatchTime) {
        // The first one after the start is the last at which it ends.
        let last = end ?? .now() + Self.limit
        end = last
        timer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            lock.withLock { self.isReading = true }
            advance()
        }
        timer = item
        queue.asyncAfter(deadline: min(time, last), execute: item)
    }

    /// Sends what can go. The next part goes when this one is sent, so nothing overtakes it.
    private func advance() {
        let step = lock.withLock { () -> Step? in
            guard isOpen, !isBusy, !isOver else { return nil }
            var data = Data(), count = 0
            for item in held.prefix(isReading ? held.count : due) {
                if isRunningLines(item) {
                    if count > 0 { break }
                    guard case let .paste(text, _) = item else { break }
                    isBusy = true
                    return .ask(text)
                }
                switch item {
                case let .keys(keys): data.append(keys)
                case let .paste(text, _): data.append(Self.bytes(ofPaste: text, isMarked: knowsPastes))
                }
                count += 1
            }
            if count == 0 {
                if isReading, held.isEmpty { finish() }
                return nil
            }
            isBusy = true
            return .send(data, count: count)
        }
        switch step {
        case nil: break
        case let .send(data, count):
            send(data) { [weak self] isSent in
                guard let self else { return }
                lock.withLock {
                    self.isBusy = false
                    guard isSent else { return }
                    self.held.removeFirst(count)
                    self.due = max(0, self.due - count)
                }
                if isSent { advance() } else { queue.asyncAfter(deadline: .now() + Self.again) { [weak self] in self?.advance() } }
            }
        case let .ask(text):
            ask(text) { [weak self] isAllowed in
                guard let self else { return }
                lock.withLock {
                    self.isBusy = false
                    guard let isAllowed, let index = self.held.firstIndex(where: { if case .paste(text, isAllowed: false) = $0 { true } else { false } }) else { return }
                    if isAllowed { self.held[index] = .paste(text, isAllowed: true) } else { self.held.remove(at: index) }
                }
                if isAllowed != nil { advance() }
            }
        }
    }

    private func finish() {
        isOver = true
        timer?.cancel()
        timer = nil
        tail = Data()
    }

    /// As Ghostty writes it: a paste has no control characters but tabs and line ends, so that it cannot end itself.
    static func bytes(ofPaste text: String, isMarked: Bool) -> Data {
        let clean = String(String.UnicodeScalarView(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.map {
            ($0.value < 0x20 && ![0x09, 0x0A, 0x0D].contains($0.value)) || $0.value == 0x7F ? " " : $0
        }))
        return Data((isMarked ? "\u{1B}[200~\(clean)\u{1B}[201~" : clean.replacingOccurrences(of: "\n", with: "\r")).utf8)
    }
}

/// Whether what a program writes ends in the middle of a line, as a prompt does. More follows after the end of one.
struct LineEnd {
    private enum Part { case text, escape, control, title, titleEscape }
    private var part = Part.text
    private(set) var isInLine = false

    mutating func read(_ output: Data) {
        for byte in output {
            switch part {
            case .text:
                if byte == 0x1B { part = .escape } else if byte == 0x0A || byte == 0x0D { isInLine = false } else if byte >= 0x20 { isInLine = true }
            // Those from 0x20 to 0x2F have one more after them.
            case .escape: part = byte == UInt8(ascii: "[") ? .control : byte == UInt8(ascii: "]") ? .title : (0x20 ... 0x2F).contains(byte) ? .escape : .text
            case .control: if (0x40 ... 0x7E).contains(byte) { part = .text }
            case .title: if byte == 0x07 { part = .text } else if byte == 0x1B { part = .titleEscape }
            case .titleEscape: part = byte == UInt8(ascii: "\\") ? .text : .title
            }
        }
    }
}
