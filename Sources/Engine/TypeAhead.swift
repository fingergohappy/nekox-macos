import Foundation
import os

/// What became of something that was to go to a host.
enum Delivery: Sendable {
    case sent
    /// Certainly not. It can be sent again.
    case notSent
    /// The connection broke while it was written. Sent again, a command could run twice.
    case unknown
}

/// What the user types into a new terminal before its shell reads it.
///
/// Sent at once, it would be on the screen twice: once from the system, above the prompt, and once from the shell. So it waits for
/// the shell to say that it edits a line (it asks for bracketed paste then: zsh, fish, bash 5.1). For any other program it waits
/// until that stops in the middle of a line, as after a prompt, and not for long.
///
/// Nothing is lost on the way: as long as the pane does not take keys, everything stays here, and in its order. Only when nobody knows
/// whether some of it has arrived, that is not sent again, and the rest goes with it: the end of a command must not run without its start.
///
/// It belongs to a pane and not to a terminal. When another terminal shows the pane, it goes there; when its terminal shows another
/// pane, it does not come along.
final class TypeAhead: @unchecked Sendable {
    typealias Send = @Sendable (Data, _ done: @escaping @Sendable (Delivery) -> Void) -> Void
    /// Whether the shell may get a paste whose lines it would run at once. Nil if nobody can be asked now: see `askAgain`.
    typealias Ask = @Sendable (String, _ answer: @escaping @Sendable (Bool?) -> Void) -> Void

    private enum Content {
        case keys(Data)
        case paste(String, isAllowed: Bool)
        /// Files that are still on their way to the host. What follows waits for their paths.
        case files
    }

    private struct Item {
        /// A later one has a higher number, wherever it was typed.
        let number: Int
        var content: Content
        /// It goes also while the shell does not read, and so does all that is before it.
        var isDue = false
        /// Another terminal has sent it, or asks about it. Whether it still has to be sent is not known yet.
        var isAway = false

        private static let numbers = OSAllocatedUnfairLock(initialState: 0)
        init(_ content: Content, isDue: Bool = false) {
            number = Self.numbers.withLock { last in
                last += 1
                return last
            }
            self.content = content
            self.isDue = isDue
        }
    }

    private enum Step {
        case send(Data, Set<Int>)
        case ask(String, Int)
    }

    private enum Outcome {
        case delivery(Delivery)
        /// What the user says of a paste. Nil if nobody could be asked.
        case allowed(Bool?)
    }

    private static let editsLine = Data("\u{1B}[?2004h".utf8), asksForCursor = Data("\u{1B}[6n".utf8)
    /// Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-\.
    private static let stops: Set<UInt8> = [0x03, 0x04, 0x1A, 0x1C]
    private static let quiet: DispatchTimeInterval = .milliseconds(700), limit: DispatchTimeInterval = .seconds(3), again: DispatchTimeInterval = .milliseconds(300)
    /// So long after the failure a connection that breaks has broken.
    private static let breakLimit: DispatchTimeInterval = .seconds(2)

    private let lock = NSLock()
    private let queue: DispatchQueue
    private var send: Send
    private var ask: Ask
    /// So many characters may not have arrived. None if it was only a key such as Return.
    private var doubt: @Sendable (Int) -> Void = { _ in }
    private var _paneKey: String?
    private var _agent: AgentProvider?
    private var held: [Item] = []
    /// The pane takes keys.
    private var isOpen = false
    /// The shell reads by now, or has had its time.
    private var isReading = false
    /// Something that was typed before can still come from another terminal.
    private var isWaiting = false
    private var knowsPastes = false
    /// Something is on its way, or somebody is asked.
    private var isBusy: Bool { !underWay.isEmpty }
    /// The numbers of what is on its way, or asked about.
    private var underWay: Set<Int> = []
    /// Has all that was here. What becomes known here is for that one.
    private var successor: TypeAhead?
    private var _isSending = false
    private var _isUnanswered = false
    private var isOver = false
    /// The connection breaks, but the terminal may not have heard of it yet. What is typed until it is back has to stay here.
    private var isBreaking = false
    /// Counts the connections, of whichever terminal: what fails on an earlier one says nothing of this one.
    private var connection = 0
    /// Files that are being sent to the host of the pane. Their paths come later.
    private var files = 0
    /// Their paths go where they were put, and not to the end.
    private var keepsPlaceOfFiles = false
    /// What was around these is gone, and their paths go with it.
    private var filesInDoubt: Set<Int> = []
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

    /// The pane that it is for. Nil until Axon has told which one that is, and it does not change after that.
    var paneKey: String? {
        get { lock.withLock { _paneKey } }
        set { lock.withLock { if _paneKey == nil { _paneKey = newValue } } }
    }

    /// Another terminal shows the pane now.
    func move(ask: @escaping Ask, doubt: @escaping @Sendable (Int) -> Void, send: @escaping Send) {
        lock.withLock {
            self.ask = ask
            self.doubt = doubt
            self.send = send
            _isUnanswered = false
            nextConnection()
            // The last of it can have been sent just now. This terminal still has to connect.
            isOver = false
        }
    }

    /// For a pane that is there already. All stays here until `goOn`, or until one that does not wait takes it.
    static func waiting(for paneKey: String) -> TypeAhead {
        let new = TypeAhead { $1(.notSent) }
        new._paneKey = paneKey
        new.isWaiting = true
        return new
    }

    /// For an agent that has to wake up first. Axon keeps what it gets for it until then, so nothing has to wait here once there is a
    /// connection. Every agent can tell a paste from keys.
    static func agent(_ paneKey: String, _ agent: AgentProvider) -> TypeAhead {
        let new = TypeAhead { $1(.notSent) }
        new._paneKey = paneKey
        new._agent = agent
        new.isReading = true
        new.knowsPastes = true
        new.keepsPlaceOfFiles = true
        return new
    }

    var isForAgent: Bool { lock.withLock { keepsPlaceOfFiles } }
    /// Only this one may get it. Nil if it is for whatever runs there.
    var agent: AgentProvider? { lock.withLock { _agent } }

    /// Something that was typed before can still come.
    var isWaitingForMore: Bool { lock.withLock { isWaiting } }

    /// Nothing comes before it.
    func goOn() {
        lock.withLock {
            guard isWaiting else { return }
            isWaiting = false
            isReading = true
        }
        advance()
    }

    /// Takes all that the other one has for the same pane, and what it knows of the shell. That one is over then.
    ///
    /// Nothing is there twice: what the other one has sent already stays its own until it is known whether that has arrived.
    func take(over other: TypeAhead) {
        guard other !== self else { return }
        other.lock.withLock {
            guard other.successor == nil else { return }
            lock.withLock {
                var theirs = other.held.map { item in
                    var item = item
                    if other.underWay.contains(item.number) { item.isAway = true }
                    return item
                }[...]
                // As it was typed. What each of them has stays in its order, also a Control-C that went ahead of a paste.
                var all: [Item] = []
                for mine in held {
                    while let next = theirs.first, next.number < mine.number { all.append(theirs.removeFirst()) }
                    all.append(mine)
                }
                held = all + theirs
                files += other.files
                knowsPastes = knowsPastes || other.knowsPastes
                keepsPlaceOfFiles = keepsPlaceOfFiles || other.keepsPlaceOfFiles
                _agent = _agent ?? other._agent
                filesInDoubt.formUnion(other.filesInDoubt)
                isReading = isReading || other.isReading
                isWaiting = isWaiting && other.isWaiting
                if let last = held.lastIndex(where: \.isDue) {
                    for index in 0 ..< last {
                        if isRunningLines(held[index]) || isFiles(held[index]) { break }
                        held[index].isDue = true
                    }
                }
            }
            other.held = []
            other.files = 0
            other.successor = self
            other.finish()
        }
        advance()
    }

    /// Nobody can send it any more. What is lost with it. `isDoubtful`: some of it is on its way and may still arrive.
    func giveUp() -> (characters: Int, files: Int, isDoubtful: Bool) {
        lock.withLock {
            defer {
                held = []
                files = 0
                finish()
            }
            // Of what is away, only such a paste is not sent, but asked about.
            return (Self.characters(of: held), files, _isSending || held.contains { $0.isAway && !isRunningLines($0) })
        }
    }

    /// False if the shell has all of it by now, and for what the terminal itself answers to a program.
    func hold(_ data: Data) -> Bool {
        let isHeld = lock.withLock {
            guard !isOver, !isAnswer(data) else { return false }
            // An agent that wakes up has nothing yet that could be stopped. All goes in its order there.
            if !keepsPlaceOfFiles, data.count == 1, Self.stops.contains(data[data.startIndex]) {
                // It does not wait, and what was typed before goes first. A paste that could run would not be stopped by it.
                let end = held.firstIndex { isRunningLines($0) } ?? held.count
                for index in 0 ..< end { held[index].isDue = true }
                held.insert(Item(.keys(data), isDue: true), at: end)
            } else {
                held.append(Item(.keys(data)))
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
            held.append(Item(.paste(text, isAllowed: false)))
            return true
        }
        if isHeld { advance() }
        return isHeld
    }

    /// Files are sent to the pane's host. As long as that takes, this does not end. The number is for `filesCame`. Nil if it has ended
    /// before.
    func expectFiles() -> Int? {
        lock.withLock {
            guard !isOver else { return nil }
            files += 1
            let item = Item(.files)
            if keepsPlaceOfFiles { held.append(item) }
            return item.number
        }
    }

    /// They are there, or not. Nobody gets the paths if `giveUp` was before.
    func filesCame(_ paths: String?, for number: Int) {
        let successor = lock.withLock {
            if !isOver {
                files -= 1
                let place = held.firstIndex { $0.number == number }
                switch (paths.flatMap { $0.isEmpty ? nil : Content.paste($0, isAllowed: false) }, place) {
                case let (content?, place?): held[place].content = content
                case let (content?, nil): if filesInDoubt.remove(number) == nil { held.append(Item(content)) }
                case let (nil, place?): held.remove(at: place)
                case (nil, nil): break
                }
            }
            return self.successor
        }
        if let successor { successor.filesCame(paths, for: number) } else { advance() }
    }

    /// Whether the pane takes keys: it is connected, and the user may type there.
    func paneIsOpen(_ isOpen: Bool) {
        lock.withLock {
            guard !isOver, self.isOpen != isOpen else { return }
            self.isOpen = isOpen
            nextConnection()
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
    func askAgain() {
        lock.withLock { _isUnanswered = false }
        advance()
    }

    /// What is typed now stays here until the shell can have it.
    var takesInput: Bool { lock.withLock { !isOver } }
    /// Something is still here, also if it is only a key that is no character.
    var isHolding: Bool { lock.withLock { !held.isEmpty || files > 0 } }
    /// It goes no further before the user has said whether a paste may run, and nobody could be asked.
    var isUnanswered: Bool { lock.withLock { _isUnanswered } }

    /// How many characters are still here.
    var unsent: Int { lock.withLock { Self.characters(of: held) } }

    /// The same as text that the user can read and copy. Return is a new line, and other keys are left out.
    var unsentText: String {
        lock.withLock {
            held.reduce(into: "") { text, item in
                switch item.content {
                case let .paste(pasted, _): text += pasted
                case let .keys(data) where data.first == 0x1B: break
                case let .keys(data):
                    for character in String(decoding: data, as: UTF8.self) {
                        switch character {
                        case "\r", "\n", "\r\n": text += "\n"
                        case "\t": text += "\t"
                        case "\u{7F}", "\u{8}": _ = text.popLast()
                        case let other where other.unicodeScalars.contains { $0.value < 0x20 }: break
                        case let other: text.append(other)
                        }
                    }
                case .files: break
                }
            }
        }
    }

    private static func characters(of items: [Item]) -> Int {
        items.reduce(0) { sum, item in
            switch item.content {
            // An arrow key is no text.
            case let .keys(data): sum + (data.first == 0x1B ? 0 : String(decoding: data, as: UTF8.self).unicodeScalars.count { $0.value >= 0x20 && $0.value != 0x7F })
            case let .paste(text, _): sum + text.count
            case .files: sum
            }
        }
    }

    /// A prompt that asks where the cursor is gets "row 1, column 2" in the same words as Shift and F3.
    private func isAnswer(_ data: Data) -> Bool {
        guard TerminalOutput.isDark(saidBy: data) == nil else { return true }
        guard TmuxCCParser.stripTerminalQueryResponses(data).isEmpty else { return false }
        guard data.count > 5, data.starts(with: Data("\u{1B}[1;".utf8)), data.last == UInt8(ascii: "R") else { return true }
        defer { isCursorAskedFor = false }
        return isCursorAskedFor
    }

    private func isRunningLines(_ item: Item) -> Bool {
        guard !knowsPastes, case let .paste(text, isAllowed: false) = item.content else { return false }
        return text.contains { $0.isNewline }
    }

    private func isFiles(_ item: Item) -> Bool {
        if case .files = item.content { true } else { false }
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
    ///
    /// The terminal connects on the main thread, and there this sends as well. So it goes to the connection that is counted here.
    private func advance() {
        if !Thread.isMainThread { return DispatchQueue.main.async { self.advance() } }
        let (step, send, ask, connection) = lock.withLock { (nextStep(), send, ask, connection) }
        // The answers hold this one, as it can have a successor by then that has to know.
        switch step {
        case nil: break
        case let .send(data, numbers): send(data) { self.settle(numbers, .delivery($0), of: connection) }
        case let .ask(text, number): ask(text) { self.settle([number], .allowed($0)) }
        }
    }

    private func nextConnection() {
        connection += 1
        isBreaking = false
    }

    /// It is known now what became of these. `connection`: the one that they were sent on, if that was here.
    private func settle(_ numbers: Set<Int>, _ outcome: Outcome, of connection: Int? = nil) {
        let (successor, tell): (TypeAhead?, (() -> Void)?) = lock.withLock {
            if underWay == numbers {
                underWay = []
                _isSending = false
            }
            if let successor { return (successor, nil) }
            for index in held.indices where numbers.contains(held[index].number) { held[index].isAway = false }
            switch outcome {
            case .delivery(.sent), .allowed(false): held.removeAll { numbers.contains($0.number) }
            case .delivery(.notSent): break
            // Nothing is there if it was given up meanwhile. The user has heard of it then.
            case .delivery(.unknown) where held.contains { numbers.contains($0.number) }:
                let count = Self.characters(of: held)
                filesInDoubt.formUnion(held.filter(isFiles).map(\.number))
                held = []
                if isOpen, connection == self.connection {
                    isBreaking = true
                    // It has not broken after all.
                    queue.asyncAfter(deadline: .now() + Self.breakLimit) { [weak self] in
                        guard let self else { return }
                        lock.withLock { if self.connection == connection { self.isBreaking = false } }
                        advance()
                    }
                }
                return (nil, { [doubt] in doubt(count) })
            case .delivery(.unknown): break
            case .allowed(true):
                for index in held.indices where numbers.contains(held[index].number) {
                    if case let .paste(text, _) = held[index].content { held[index].content = .paste(text, isAllowed: true) }
                }
            case .allowed(nil): _isUnanswered = true
            }
            return (nil, nil)
        }
        tell?()
        if let successor { return successor.settle(numbers, outcome) }
        switch outcome {
        case .delivery(.sent), .delivery(.unknown), .allowed(.some): advance()
        case .delivery(.notSent): queue.asyncAfter(deadline: .now() + Self.again) { [weak self] in self?.advance() }
        case .allowed(nil): break
        }
    }

    private func nextStep() -> Step? {
        guard isOpen, !isBreaking, !isBusy, !isWaiting, !isOver else { return nil }
        var data = Data()
        for item in held {
            guard isReading || item.isDue, !item.isAway, !isFiles(item) else { break }
            if isRunningLines(item) {
                if !underWay.isEmpty { break }
                guard case let .paste(text, _) = item.content else { break }
                underWay = [item.number]
                return .ask(text, item.number)
            }
            switch item.content {
            case let .keys(keys): data.append(keys)
            case let .paste(text, _): data.append(Self.bytes(ofPaste: text, isMarked: knowsPastes))
            case .files: break
            }
            underWay.insert(item.number)
        }
        if underWay.isEmpty {
            if isReading, held.isEmpty, files == 0 { finish() }
            return nil
        }
        _isSending = true
        return .send(data, underWay)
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
