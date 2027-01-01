import Foundation
import GhosttyTerminal

/// What a program writes, on its way to the terminal. Without the user the terminal shows no cursor.
///
/// Ghostty draws a hollow box in a terminal without the focus, and no setting takes it away. It draws nothing only if
/// the program hides the cursor (DECTCEM). So the terminal is told that, and what the program wants is kept for later.
final class TerminalOutput: @unchecked Sendable {
    let session: InMemoryTerminalSession
    private let input: Input
    private let lock = NSLock()
    private var cursor = CursorFilter()

    private var _pane: AgentItem?
    /// Goes up with each pane.
    private var visit = 0
    private var hasLeft = false
    /// Whoever wants to be told of light and dark in this pane.
    private var reader: Reader?
    /// The reader asked before the terminal went to another pane, and can have ended since. The hosts do not tell what it has asked for.
    private var isReaderOfBefore = false
    /// How often the program has asked which one it is, without an answer yet.
    private var questions = 0
    private var isTelling = false, isNewsOwed = false
    /// Nobody leaves the pane while an answer is on its way out.
    private let leaving = NSLock()
    /// Of the panes that were here before, by their keys. The last one comes last.
    private var readers: [(key: String, reader: Reader)] = []

    private var _lastReceived: ContinuousClock.Instant?

    /// Whether the terminal is dark. The view knows it.
    @MainActor var isDark: (() -> Bool?)?
    /// The same for any thread. Set once, before there is a terminal.
    var shade: Shade?

    /// `write` gets what the terminal has for the program, and `resize` its size.
    init(writesOnMain: Bool = false, write: @escaping @Sendable (Data) -> Void, resize: @escaping @Sendable (InMemoryTerminalViewport) -> Void) {
        let input = Input(isOnMain: writesOnMain, write)
        self.input = input
        let grid = Grid()
        self.grid = grid
        session = InMemoryTerminalSession(write: { input.send($0) }, resize: {
            grid.columns = Int($0.columns)
            resize($0)
        })
        input.output = self
    }

    /// `pane` is the one that wrote it, if the terminal goes from one to another. What comes from one before is late.
    func receive(_ data: Data, of pane: String? = nil) {
        // The order has to stay, so the terminal gets it before the lock is free.
        lock.withLock {
            if let pane, let _pane, _pane.key != pane { return }
            session.receive(cursor.filter(data))
            _lastReceived = .now
            questions += cursor.takeQuestions()
            guard let wantsScheme = cursor.takeSchemeNews() else { return }
            isReaderOfBefore = false
            reader = wantsScheme ? reader ?? Reader() : nil
            reader?.see(_pane)
        }
        tellWhoWaits(for: data)
    }

    // MARK: The first text

    private var firstText: (watch: TextWatch, tell: @Sendable () -> Void)?
    /// Nil: there has been text.
    private var anyText: TextWatch? = TextWatch()

    /// Whether the terminal has ever got something that can be read. Without that nobody has to look at it.
    var hasHadText: Bool { lock.withLock { anyText == nil } }

    /// Calls `tell` once, as soon as the terminal has got something that can be read, on the thread that brought it. Nil: nobody waits.
    func whenTextComes(_ tell: (@Sendable () -> Void)?) {
        lock.withLock { firstText = tell.map { (TextWatch(), $0) } }
    }

    /// Whether somebody still waits for it.
    var isWatchedForText: Bool { lock.withLock { firstText != nil } }

    /// The terminal has the data already, so this keeps nothing back.
    private func tellWhoWaits(for data: Data) {
        let (first, next): ((@Sendable () -> Void)?, (@Sendable () -> Void)?) = lock.withLock {
            defer { nextOutput = nil }
            if anyText?.findsText(in: data) == true { anyText = nil }
            guard firstText?.watch.findsText(in: data) == true else { return (nil, nextOutput) }
            defer { firstText = nil }
            return (firstText?.tell, nextOutput)
        }
        first?()
        next?()
    }

    private var nextOutput: (@Sendable () -> Void)?

    /// Calls `tell` once, after the terminal has got the next output, on the thread that brought it. Nil: nobody waits.
    func whenOutputComes(_ tell: (@Sendable () -> Void)?) { lock.withLock { nextOutput = tell } }

    private final class Grid: @unchecked Sendable {
        private let lock = NSLock()
        private var _columns = 0
        var columns: Int {
            get { lock.withLock { _columns } }
            set { lock.withLock { _columns = newValue } }
        }
    }

    private let grid: Grid
    /// How many the terminal has. 0: not known yet.
    var columns: Int { grid.columns }

    var lastReceived: ContinuousClock.Instant? { lock.withLock { _lastReceived } }

    /// One line for each row, also for the empty ones.
    var viewportText: String? { session.readViewportText() }

    func showCursor(_ isShown: Bool) {
        lock.withLock {
            if let bytes = cursor.show(isShown) { session.receive(bytes) }
        }
    }

    /// A new terminal starts with a cursor. What it was told before can be lost, because only the last megabyte waits for it.
    func terminalIsNew() {
        lock.withLock {
            if let bytes = cursor.tellAgain() { session.receive(bytes) }
        }
    }

    // MARK: The pane

    /// The one that wrote what is here. The terminal of a preview goes from one to another, and that takes a moment.
    var pane: String? { lock.withLock { _pane?.key } }

    /// The first pane, or news of the one that is here.
    @MainActor
    func follow(_ item: AgentItem) {
        let isNewsForReader = lock.withLock {
            guard _pane == nil || !hasLeft && _pane?.key == item.key else { return false }
            _pane = item
            guard isReaderOfBefore else {
                reader?.see(item)
                return false
            }
            meetReader(in: item)
            guard isNewsOwed, isReaderThere else { return false }
            isNewsOwed = false
            return true
        }
        if isNewsForReader, let isDark = isDark?() { input.write(Self.news(isDark)) }
    }

    /// Nothing that the terminal says of light and dark is for this pane any more.
    func leavePane() { leaving.withLock { lock.withLock { hasLeft = _pane != nil } } }

    /// `reset` clears what the program of the pane before has set.
    func begin(_ item: AgentItem, reset: Data) {
        lock.withLock {
            if let _pane, let reader, reader.isKnown {
                readers.append((_pane.key, reader))
                // Nobody says which panes are closed.
                if readers.count > 100 { readers.removeFirst() }
            }
            _pane = item
            visit += 1
            (hasLeft, isTelling, isNewsOwed, questions) = (false, false, false, 0)
            isReaderOfBefore = true
            reader = readers.last { $0.key == item.key }?.reader
            readers.removeAll { $0.key == item.key }
            meetReader(in: item)
            session.receive(cursor.filter(CursorFilter.noScheme + reset + (reader == nil ? Data() : CursorFilter.scheme)))
            _ = cursor.takeSchemeNews()
        }
    }

    // MARK: Light and dark

    /// A program that wants to be told of light and dark. The host only tells which one is in front, and that a moment later.
    struct Reader {
        enum Place { case front, behind, ended }
        /// Longer than the host takes to tell.
        static let delay = Duration.seconds(10)

        private var programs: Set<String> = []
        private var agent: AgentProvider?
        private let start = ContinuousClock.now

        mutating func see(_ item: AgentItem?) {
            guard let item else { return }
            if item.provider.isAgent { agent = item.provider }
            if !Self.isPrompt(item) { programs.insert(item.pane.fgCommand) }
        }

        /// It asked before the host had told its name.
        mutating func learnName(_ item: AgentItem) {
            if isNameless { see(item) }
        }

        private var isNameless: Bool { programs.isEmpty && agent == nil }
        private var isNew: Bool { .now - start < Self.delay }
        /// Whether it can be found again.
        var isKnown: Bool { !isNameless || isNew }

        func place(in item: AgentItem) -> Place {
            if isNameless, item.provider.isAgent { return .front }
            if item.provider == agent || programs.contains(item.pane.fgCommand) { return .front }
            if item.pane.fgCommand.isEmpty { return .behind }
            if Self.isPrompt(item) { return isNameless && isNew ? .behind : .ended }
            return isNameless ? .front : .behind
        }

        /// Of a shell that does not want to be told itself, as fish does.
        private static func isPrompt(_ item: AgentItem) -> Bool {
            TerminalPaging.isShell(item.pane.fgCommand) && !item.pane.fgCommand.hasSuffix("fish")
        }
    }

    /// The one that asked when the pane was here before.
    private func meetReader(in item: AgentItem) {
        switch reader?.place(in: item) {
        case .front: reader?.learnName(item)
        case .ended: reader = nil
        case .behind, nil: break
        }
    }

    private var isReaderThere: Bool {
        guard let reader, !hasLeft else { return false }
        guard isReaderOfBefore, let _pane else { return true }
        return reader.place(in: _pane) == .front
    }

    private static func news(_ isDark: Bool) -> Data { isDark ? dark : light }
    private static let light = Data("\u{1B}[?997;2n".utf8), dark = Data("\u{1B}[?997;1n".utf8)

    /// What the terminal says of itself. Ghostty writes this always alone. Within other text it is from the user, and nil here.
    static func isDark(saidBy data: Data) -> Bool? {
        guard data.count == dark.count else { return nil }
        return data == dark ? true : data == light ? false : nil
    }

    /// Ghostty has said that the terminal is light or dark.
    ///
    /// If a program has asked, the answer keeps its place among all that Ghostty writes: programs ask something else right after it, and
    /// do not wait for this one once they have that answer. Only the value can be another. Ghostty knows it only for terminals with their
    /// own colours, and says "light" for all others.
    ///
    /// Otherwise its colours have changed. It says so a little later, when another pane can be here, and for one change it says first
    /// what was. So that is only the sign to look what is now.
    fileprivate func ghosttySays(_ isDark: Bool) {
        let next: (visit: Int, isAnswer: Bool)? = lock.withLock {
            if !hasLeft, questions > 0 {
                questions -= 1
                return (visit, true)
            }
            guard !isTelling, !hasLeft, reader != nil else { return nil }
            isTelling = true
            return (visit, false)
        }
        guard let next else { return }
        if next.isAnswer {
            let answer = Self.news(shade?.isDark ?? isDark)
            return input.inOrder { write in
                self.leaving.withLock {
                    if self.isHere(next.visit) { write(answer) }
                }
            }
        }
        // All changes of colours are made on the main thread, so this one is complete then.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.tell(self.isDark?() ?? isDark, on: next.visit) }
        }
    }

    private func isHere(_ visit: Int) -> Bool { lock.withLock { visit == self.visit && !hasLeft } }

    @MainActor
    private func tell(_ isDark: Bool, on visit: Int) {
        let isWanted = lock.withLock {
            guard visit == self.visit, !hasLeft else { return false }
            isTelling = false
            isNewsOwed = !isReaderThere
            return !isNewsOwed
        }
        if isWanted { input.write(Self.news(isDark)) }
    }

    /// What Ghostty writes for the program: keys, text, and answers.
    private final class Input: @unchecked Sendable {
        let write: @Sendable (Data) -> Void
        private let isOnMain: Bool
        /// Set once, before there is a terminal.
        weak var output: TerminalOutput?

        init(isOnMain: Bool, _ write: @escaping @Sendable (Data) -> Void) {
            self.isOnMain = isOnMain
            self.write = write
        }

        /// `body` writes, on the main thread if that is needed. What comes first is written first.
        func inOrder(_ body: @escaping @Sendable (@Sendable (Data) -> Void) -> Void) {
            if isOnMain, !Thread.isMainThread { DispatchQueue.main.async { body(self.write) } } else { body(write) }
        }

        func send(_ data: Data) {
            if let output, let isDark = TerminalOutput.isDark(saidBy: data) { output.ghosttySays(isDark) } else { inOrder { $0(data) } }
        }
    }
}

/// Whether a program has written something that can be read, and not only told the terminal how to behave.
struct TextWatch {
    private enum State { case text, escape, control, string, endOfString }
    private var state = State.text

    mutating func findsText(in data: Data) -> Bool {
        for byte in data {
            switch state {
            case .text:
                if byte == 0x1B { state = .escape } else if byte > 0x20, byte != 0x7F { return true }
            case .escape, .endOfString:
                switch byte {
                case UInt8(ascii: "["): state = .control
                case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): state = .string
                // With more to come.
                case 0x1B, 0x20 ... 0x2F: state = .escape
                default: state = .text
                }
            case .control: if 0x40 ... 0x7E ~= byte { state = .text }
            case .string: if byte == 0x07 { state = .text } else if byte == 0x1B { state = .endOfString }
            }
        }
        return false
    }
}

/// Light or dark, for threads that cannot ask a view.
final class Shade: @unchecked Sendable {
    private let lock = NSLock()
    private var own: Bool?
    private let other: Shade?

    /// `other` counts as long as there is no own one.
    init(_ isDark: Bool?, else other: Shade? = nil) { (own, self.other) = (isDark, other) }

    var isDark: Bool? {
        get { lock.withLock { own } ?? other?.isDark }
        set { lock.withLock { own = newValue } }
    }
}

/// Follows what a program does with the cursor, and adds to it whether the cursor may be seen at all. Also notes whether it wants to be
/// told of light and dark, and whether it asks which one it is.
struct CursorFilter {
    private enum State { case text, escape, escapeIntermediate, control, deviceString, command, otherString }

    /// The numbers of a control sequence. What Ghostty does not accept is not valid here either.
    private struct Control {
        /// What comes before the numbers.
        private(set) var mark: UInt8 = 0
        private(set) var isValid = true
        private var isEmpty = true, number = 0, separators = 0, hadCursor = false, hadScheme = false

        var isCursor: Bool { hadCursor || number == 25 }
        var isScheme: Bool { hadScheme || number == 2031 }
        /// "Light or dark?"
        var isQuestion: Bool { separators == 0 && number == 996 }

        mutating func take(_ byte: UInt8) {
            defer { isEmpty = false }
            switch byte {
            case 0x20 ... 0x2F where isEmpty, 0x3C ... 0x3F where isEmpty: mark = byte
            case _ where 0x20 ... 0x2F ~= mark: isValid = false
            case UInt8(ascii: "0") ... UInt8(ascii: "9"): number = min(number * 10 + Int(byte - UInt8(ascii: "0")), 0xFFFF)
            case UInt8(ascii: ";"):
                hadCursor = isCursor
                hadScheme = isScheme
                number = 0
                separators += 1
                if separators == 24 { isValid = false }
            default: isValid = false
            }
        }
    }

    static let on = Data("\u{1B}[?25h".utf8), off = Data("\u{1B}[?25l".utf8)
    static let scheme = Data("\u{1B}[?2031h".utf8), noScheme = Data("\u{1B}[?2031l".utf8)

    private var state = State.text
    /// Bytes of a character that are still to come.
    private var restOfCharacter = 0
    private var sequence = Control()

    private var wantsScheme = false, savedWantsScheme = false
    private var schemeNews: Bool?
    private var questions = 0

    /// What the program has said since the last time of being told of light and dark. Nil: nothing.
    mutating func takeSchemeNews() -> Bool? {
        defer { schemeNews = nil }
        return schemeNews
    }

    mutating func takeQuestions() -> Int {
        defer { questions = 0 }
        return questions
    }

    private var isShown = true
    /// What the program wants, and what it saved with XTSAVE.
    private var isWanted = true, savedWanted = true
    /// The terminal has to be told, but it was in the middle of something.
    private var isOwed = false

    private var effective: Data { isWanted && isShown ? Self.on : Self.off }

    /// Returns what the terminal has to be told now. In the middle of something it comes with the next output.
    mutating func show(_ isShown: Bool) -> Data? {
        guard isShown != self.isShown else { return nil }
        self.isShown = isShown
        return isWanted ? tellAgain() : nil
    }

    mutating func tellAgain() -> Data? {
        guard state == .text, restOfCharacter == 0 else {
            isOwed = true
            return nil
        }
        return effective
    }

    mutating func filter(_ data: Data) -> Data {
        var result = Data()
        var taken = 0
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func insert(_ sequence: Data, at index: Int) {
                result.append(contentsOf: bytes[taken ..< index])
                result.append(sequence)
                taken = index
            }
            var index = 0
            while index < bytes.count {
                if state == .text {
                    index = skipCharacter(in: bytes, from: index)
                    if isOwed, restOfCharacter == 0 {
                        insert(effective, at: index)
                        isOwed = false
                    }
                    guard index < bytes.count else { break }
                    guard let escape = Self.escape(in: bytes, from: index) else {
                        restOfCharacter = Self.restOfCharacter(in: bytes, from: index)
                        break
                    }
                    state = .escape
                    index = escape + 1
                    continue
                }
                let changesCursor = take(bytes[index])
                index += 1
                if changesCursor {
                    insert(effective, at: index)
                    isOwed = false
                }
            }
            if isOwed, state == .text, restOfCharacter == 0 {
                insert(effective, at: bytes.count)
                isOwed = false
            }
            if !result.isEmpty { result.append(contentsOf: bytes[taken...]) }
        }
        return result.isEmpty ? data : result
    }

    // MARK: Text

    private static func escape(in bytes: UnsafeRawBufferPointer, from index: Int) -> Int? {
        guard let start = bytes.baseAddress, let found = memchr(start + index, 0x1B, bytes.count - index) else { return nil }
        return UnsafeRawPointer(found) - start
    }

    private mutating func skipCharacter(in bytes: UnsafeRawBufferPointer, from start: Int) -> Int {
        var index = start
        while restOfCharacter > 0, index < bytes.count {
            guard bytes[index] & 0xC0 == 0x80 else {
                restOfCharacter = 0
                break
            }
            restOfCharacter -= 1
            index += 1
        }
        return index
    }

    private static func restOfCharacter(in bytes: UnsafeRawBufferPointer, from start: Int) -> Int {
        for length in 1 ... 3 where bytes.count - length >= start {
            let byte = bytes[bytes.count - length]
            if byte & 0xC0 == 0x80 { continue }
            let whole = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return max(0, whole - length)
        }
        return 0
    }

    // MARK: Sequences

    /// A control with 8 bits. In text and in some strings it is a part of a character.
    private mutating func takeEightBits(_ byte: UInt8) {
        switch byte {
        case 0x90: state = .deviceString
        case 0x98, 0x9E, 0x9F: state = .otherString
        case 0x9B:
            state = .control
            sequence = Control()
        case 0x9D: state = .command
        default: state = .text
        }
    }

    /// Returns whether the terminal has to be told again what holds.
    private mutating func take(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x1B:
            state = .escape
            return false
        case 0x18, 0x1A:
            state = .text
            return false
        case 0x80 ... 0x9F where state != .deviceString && state != .command:
            takeEightBits(byte)
            return false
        default: break
        }
        switch state {
        case .text, .deviceString, .otherString: break
        case .command: if byte == 0x07 { state = .text }
        case .escape:
            switch byte {
            case UInt8(ascii: "["):
                state = .control
                sequence = Control()
            case UInt8(ascii: "]"): state = .command
            case UInt8(ascii: "P"): state = .deviceString
            case UInt8(ascii: "X"), UInt8(ascii: "^"), UInt8(ascii: "_"): state = .otherString
            case 0x20 ... 0x2F: state = .escapeIntermediate
            case 0x30 ... 0x7E:
                state = .text
                // RIS
                if byte == UInt8(ascii: "c") { return reset(forgetsSaved: true) }
            default: break
            }
        case .escapeIntermediate: if 0x30 ... 0x7E ~= byte { state = .text }
        case .control:
            switch byte {
            case 0x20 ... 0x3F: sequence.take(byte)
            case 0x40 ... 0x7E:
                state = .text
                return control(byte)
            default: break
            }
        }
        return false
    }

    private mutating func control(_ final: UInt8) -> Bool {
        guard sequence.isValid else { return false }
        // DECSTR
        if final == UInt8(ascii: "p"), sequence.mark == UInt8(ascii: "!") { return reset(forgetsSaved: false) }
        if final == UInt8(ascii: "n"), sequence.mark == UInt8(ascii: "?"), sequence.isQuestion { questions += 1 }
        guard sequence.mark == UInt8(ascii: "?"), "hlsr".utf8.contains(final) else { return false }
        if sequence.isScheme { scheme(final) }
        guard sequence.isCursor else { return false }
        switch final {
        case UInt8(ascii: "h"): isWanted = true
        case UInt8(ascii: "l"): isWanted = false
        case UInt8(ascii: "s"):
            savedWanted = isWanted
            return false
        default:
            // The terminal has saved what it was told.
            isWanted = savedWanted
            return true
        }
        return isWanted && !isShown
    }

    private mutating func scheme(_ final: UInt8) {
        switch final {
        case UInt8(ascii: "s"): savedWantsScheme = wantsScheme
        case UInt8(ascii: "r"): wantsScheme = savedWantsScheme
        default: wantsScheme = final == UInt8(ascii: "h")
        }
        if final != UInt8(ascii: "s") { schemeNews = wantsScheme }
    }

    private mutating func reset(forgetsSaved: Bool) -> Bool {
        isWanted = true
        if forgetsSaved {
            savedWanted = true
            (wantsScheme, savedWantsScheme, schemeNews) = (false, false, false)
        }
        return !isShown
    }
}
