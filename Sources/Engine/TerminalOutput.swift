import Foundation
import GhosttyTerminal

/// What a program writes, on its way to the terminal. Without the user the terminal shows no cursor.
///
/// Ghostty draws a hollow box in a terminal without the focus, and no setting takes it away. It draws nothing only if
/// the program hides the cursor (DECTCEM). So the terminal is told that, and what the program wants is kept for later.
final class TerminalOutput: @unchecked Sendable {
    private let session: InMemoryTerminalSession
    private let lock = NSLock()
    private var cursor = CursorFilter()

    private var _lastReceived: ContinuousClock.Instant?

    init(_ session: InMemoryTerminalSession) { self.session = session }

    func receive(_ data: Data) {
        // The order has to stay, so the terminal gets it before the lock is free.
        lock.withLock {
            session.receive(cursor.filter(data))
            _lastReceived = .now
        }
    }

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
}

/// Follows what a program does with the cursor, and adds to it whether the cursor may be seen at all.
struct CursorFilter {
    private enum State { case text, escape, escapeIntermediate, control, deviceString, command, otherString }

    /// The numbers of a control sequence. What Ghostty does not accept is not valid here either.
    private struct Control {
        /// What comes before the numbers.
        private(set) var mark: UInt8 = 0
        private(set) var isValid = true
        private var isEmpty = true, number = 0, separators = 0, hadCursor = false

        var isCursor: Bool { hadCursor || number == 25 }

        mutating func take(_ byte: UInt8) {
            defer { isEmpty = false }
            switch byte {
            case 0x20 ... 0x2F where isEmpty, 0x3C ... 0x3F where isEmpty: mark = byte
            case _ where 0x20 ... 0x2F ~= mark: isValid = false
            case UInt8(ascii: "0") ... UInt8(ascii: "9"): number = min(number * 10 + Int(byte - UInt8(ascii: "0")), 0xFFFF)
            case UInt8(ascii: ";"):
                hadCursor = isCursor
                number = 0
                separators += 1
                if separators == 24 { isValid = false }
            default: isValid = false
            }
        }
    }

    static let on = Data("\u{1B}[?25h".utf8), off = Data("\u{1B}[?25l".utf8)

    private var state = State.text
    /// Bytes of a character that are still to come.
    private var restOfCharacter = 0
    private var sequence = Control()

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
        guard sequence.mark == UInt8(ascii: "?"), sequence.isCursor, "hlsr".utf8.contains(final) else { return false }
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

    private mutating func reset(forgetsSaved: Bool) -> Bool {
        isWanted = true
        if forgetsSaved { savedWanted = true }
        return !isShown
    }
}
