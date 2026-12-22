import Foundation

public struct TmuxCCCommandResponse: Sendable, Equatable {
    public let timestamp: Int64
    public let number: Int
    public let flags: Int
    public let body: Data
    public let isError: Bool

    public init(timestamp: Int64, number: Int, flags: Int, body: Data, isError: Bool) {
        self.timestamp = timestamp
        self.number = number
        self.flags = flags
        self.body = body
        self.isError = isError
    }

    public var text: String {
        String(decoding: body, as: UTF8.self)
    }

    /// Per tmux control-mode protocol, bit 0 (`flags & 1`) is set iff the block
    /// corresponds to a command read from control-mode stdin (vs unsolicited startup/binding).
    public var isFromStdin: Bool {
        (flags & 1) != 0
    }
}

public enum TmuxCCEvent: Sendable, Equatable {
    case commandResponse(TmuxCCCommandResponse)
    case output(paneID: String, data: Data)
    case extendedOutput(paneID: String, ageMs: Int64, data: Data)
    case pause(paneID: String)
    case `continue`(paneID: String)
    case windowAdd(windowID: String)
    case windowClose(windowID: String)
    case windowRenamed(windowID: String, name: String)
    case unlinkedWindowAdd(windowID: String)
    case unlinkedWindowClose(windowID: String)
    case unlinkedWindowRenamed(windowID: String, name: String)
    case layoutChange(windowID: String, layout: String, visibleLayout: String, flags: String)
    case sessionChanged(sessionID: String, name: String)
    case sessionsChanged
    case exit(reason: String?)
}

/// Pure byte-level state machine for tmux control mode (`-C` / `-CC`), zero IO.
public struct TmuxCCParser: Sendable {
    private struct BlockHeader: Equatable, Sendable {
        let timestamp: Int64
        let number: Int
        let flags: Int
    }

    private struct ActiveBlock: Sendable {
        let header: BlockHeader
        var lines: [[UInt8]] = []
    }

    // DCS introducer emitted by `tmux -CC` on tty-attached sessions: ESC P 1 0 0 0 p
    private static let dcsIntroducer: [UInt8] = [0x1B, 0x50, 0x31, 0x30, 0x30, 0x30, 0x70]
    private static let extendedDelimiter: [UInt8] = [0x20, 0x3A, 0x20] // " : "

    private var lineBuffer: [UInt8] = []
    private var activeBlock: ActiveBlock?

    public init() {}

    public mutating func reset() {
        lineBuffer.removeAll(keepingCapacity: false)
        activeBlock = nil
    }

    public mutating func feed(_ data: Data) -> [TmuxCCEvent] {
        guard !data.isEmpty else { return [] }
        return feed(Array(data))
    }

    public mutating func feed(_ bytes: [UInt8]) -> [TmuxCCEvent] {
        guard !bytes.isEmpty else { return [] }
        var events: [TmuxCCEvent] = []
        var cursor = 0

        while cursor < bytes.count {
            if let newlineIdx = bytes[cursor...].firstIndex(of: 0x0A) {
                let slice = bytes[cursor..<newlineIdx]
                if lineBuffer.isEmpty {
                    if let event = processLine(slice) {
                        events.append(event)
                    }
                } else {
                    lineBuffer.append(contentsOf: slice)
                    let fullLine = lineBuffer
                    lineBuffer.removeAll(keepingCapacity: true)
                    if let event = processLine(fullLine[...]) {
                        events.append(event)
                    }
                }
                cursor = newlineIdx + 1
            } else {
                lineBuffer.append(contentsOf: bytes[cursor...])
                break
            }
        }

        return events
    }

    /// Decodes tmux `%output` / `%extended-output` octal escapes (`\ooo` and `\\`) into raw bytes.
    public static func decodeOctalEscaped(_ bytes: ArraySlice<UInt8>) -> Data {
        var out = Data()
        out.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        let end = bytes.endIndex

        while i < end {
            let b = bytes[i]
            if b == 0x5C { // '\'
                let next = bytes.index(after: i)
                if next < end && bytes[next] == 0x5C {
                    out.append(0x5C)
                    i = bytes.index(after: next)
                    continue
                }
                let idx1 = next
                if idx1 < end {
                    let idx2 = bytes.index(after: idx1)
                    if idx2 < end {
                        let idx3 = bytes.index(after: idx2)
                        if idx3 < end {
                            let d0 = bytes[idx1]
                            let d1 = bytes[idx2]
                            let d2 = bytes[idx3]
                            if d0 >= 0x30 && d0 <= 0x33 &&
                                d1 >= 0x30 && d1 <= 0x37 &&
                                d2 >= 0x30 && d2 <= 0x37
                            {
                                let value = ((d0 - 0x30) << 6) | ((d1 - 0x30) << 3) | (d2 - 0x30)
                                out.append(value)
                                i = bytes.index(after: idx3)
                                continue
                            }
                        }
                    }
                }
            }
            out.append(b)
            i = bytes.index(after: i)
        }
        return out
    }

    /// Strips Ghostty auto-generated terminal query replies in a single buffer pass.
    public static func stripTerminalQueryResponses(_ data: Data) -> Data {
        var filter = TerminalQueryResponseFilter()
        var out = filter.feed(data)
        let trailing = filter.flushPending()
        if !trailing.isEmpty {
            out.append(trailing)
        }
        return out
    }

    /// Generates chunked `send-keys -H -t %<id> <hh> ...` commands for raw input bytes.
    public static func encodeSendKeysHex(
        paneID: String,
        data: Data,
        maxChunkBytes: Int = 128
    ) throws -> [String] {
        guard DiscoveryScripts.isValidPaneID(paneID) else {
            throw DiscoveryScriptError.invalidPaneID(paneID)
        }
        guard !data.isEmpty else { return [] }

        let chunkSize = max(1, maxChunkBytes)
        let bytes = Array(data)
        var commands: [String] = []
        commands.reserveCapacity((bytes.count + chunkSize - 1) / chunkSize)

        var start = 0
        while start < bytes.count {
            let end = min(start + chunkSize, bytes.count)
            var cmd = "send-keys -H -t \(paneID)"
            cmd.reserveCapacity(cmd.count + (end - start) * 3)
            for idx in start..<end {
                let byte = bytes[idx]
                cmd.append(" ")
                cmd.append(hexDigit(byte >> 4))
                cmd.append(hexDigit(byte & 0x0F))
            }
            commands.append(cmd)
            start = end
        }
        return commands
    }

    /// Converts LF-only `capture-pane -e -p -J -S -2000` output to CRLF without trailing blank padding rows.
    public static func formatHydrationOutput(_ raw: String) -> Data {
        guard !raw.isEmpty else { return Data() }
        var lines = raw.components(separatedBy: "\n").map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : line
        }
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return Data() }
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    /// Converts LF-only `capture-pane` output to CRLF and restores the remote pane's cursor position
    /// and visibility (`DECTCEM`), avoiding placing the caret on the wrong row after trailing blanks are trimmed.
    public static func formatHydrationOutput(
        _ raw: String,
        cursorX: Int,
        cursorY: Int,
        paneHeight: Int,
        cursorVisible: Bool = true
    ) -> Data {
        guard !raw.isEmpty else { return Data() }
        let rawLines = raw.components(separatedBy: "\n").map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : line
        }
        var trimmedLines = rawLines
        while let last = trimmedLines.last, last.isEmpty {
            trimmedLines.removeLast()
        }
        let dropped = rawLines.count - trimmedLines.count
        var output = trimmedLines.joined(separator: "\r\n")

        if paneHeight > 0 && rawLines.count >= paneHeight && cursorY >= 0 && cursorY < paneHeight && cursorX >= 0 {
            if trimmedLines.isEmpty {
                output += String(repeating: "\r\n", count: cursorY)
                output += "\u{1B}[\(cursorX + 1)G"
            } else {
                let lastRow = max(0, (paneHeight - 1) - dropped)
                if cursorY < lastRow {
                    output += "\u{1B}[\(lastRow - cursorY)A\u{1B}[\(cursorX + 1)G"
                } else if cursorY > lastRow {
                    output += String(repeating: "\r\n", count: cursorY - lastRow)
                    output += "\u{1B}[\(cursorX + 1)G"
                } else {
                    output += "\u{1B}[\(cursorX + 1)G"
                }
            }
            output += cursorVisible ? "\u{1B}[?25h" : "\u{1B}[?25l"
        }

        return Data(output.utf8)
    }

    /// Formats a visible-screen `capture-pane -e -p -t %pane` snapshot for `alternate_on = 1`
    /// fullscreen TUIs (Neovim, Claude Code, less, etc.) inside the alternate screen buffer
    /// without scrolling row 1 off the top.
    public static func formatAlternateScreenHydrationOutput(
        _ raw: String,
        cursorX: Int,
        cursorY: Int,
        paneHeight: Int,
        cursorVisible: Bool = true
    ) -> Data {
        let normalizedLines = raw.components(separatedBy: "\n").map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : line
        }
        let visibleLines: ArraySlice<String>
        if paneHeight > 0, normalizedLines.count > paneHeight {
            visibleLines = normalizedLines.prefix(paneHeight)
        } else {
            visibleLines = normalizedLines[...]
        }

        var output = "\u{1B}[?1049h\u{1B}[0m\u{1B}[2J\u{1B}[H"
        output += visibleLines.joined(separator: "\r\n")
        output += "\u{1B}[0m"

        let maxRow = max(0, paneHeight - 1)
        let clampedY = paneHeight > 0 ? max(0, min(maxRow, cursorY)) : max(0, cursorY)
        let clampedX = max(0, cursorX)
        output += "\u{1B}[\(clampedY + 1);\(clampedX + 1)H"
        output += cursorVisible ? "\u{1B}[?25h" : "\u{1B}[?25l"

        return Data(output.utf8)
    }

    // MARK: - Line State Machine

    private mutating func processLine(_ rawSlice: ArraySlice<UInt8>) -> TmuxCCEvent? {
        var line = stripTrailingCR(rawSlice)

        if var block = activeBlock {
            if let (isError, header) = parseBlockEnd(line), header == block.header {
                activeBlock = nil
                var body = Data()
                if !block.lines.isEmpty {
                    var totalBytes = block.lines.count - 1
                    for part in block.lines {
                        totalBytes += part.count
                    }
                    body.reserveCapacity(totalBytes)
                    for (idx, part) in block.lines.enumerated() {
                        if idx > 0 {
                            body.append(0x0A)
                        }
                        body.append(contentsOf: part)
                    }
                }
                return .commandResponse(TmuxCCCommandResponse(
                    timestamp: header.timestamp,
                    number: header.number,
                    flags: header.flags,
                    body: body,
                    isError: isError
                ))
            }
            block.lines.append(Array(line))
            activeBlock = block
            return nil
        }

        // Defensively strip optional DCS introducer emitted by `tmux -CC` when attached to a PTY.
        if line.count >= Self.dcsIntroducer.count,
           line.prefix(Self.dcsIntroducer.count).elementsEqual(Self.dcsIntroducer)
        {
            line = line.dropFirst(Self.dcsIntroducer.count)
        }

        guard let first = line.first, first == 0x25 else { // '%'
            return nil
        }

        if let header = parseBlockBegin(line) {
            activeBlock = ActiveBlock(header: header)
            return nil
        }

        let (directiveSlice, restSlice) = splitFirstSpace(line)
        let directive = String(decoding: directiveSlice, as: UTF8.self)

        switch directive {
        case "%output":
            let (paneSlice, payloadSlice) = splitFirstSpace(restSlice)
            let paneID = String(decoding: paneSlice, as: UTF8.self)
            guard !paneID.isEmpty else { return nil }
            return .output(paneID: paneID, data: Self.decodeOctalEscaped(payloadSlice))

        case "%extended-output":
            return parseExtendedOutput(restSlice)

        case "%pause":
            let paneID = trimmedString(restSlice)
            guard !paneID.isEmpty else { return nil }
            return .pause(paneID: paneID)

        case "%continue":
            let paneID = trimmedString(restSlice)
            guard !paneID.isEmpty else { return nil }
            return .continue(paneID: paneID)

        case "%window-add":
            let windowID = trimmedString(restSlice)
            guard !windowID.isEmpty else { return nil }
            return .windowAdd(windowID: windowID)

        case "%window-close":
            let windowID = trimmedString(restSlice)
            guard !windowID.isEmpty else { return nil }
            return .windowClose(windowID: windowID)

        case "%window-renamed":
            let (winSlice, nameSlice) = splitFirstSpace(restSlice)
            let windowID = String(decoding: winSlice, as: UTF8.self)
            guard !windowID.isEmpty else { return nil }
            return .windowRenamed(windowID: windowID, name: String(decoding: nameSlice, as: UTF8.self))

        case "%unlinked-window-add":
            let windowID = trimmedString(restSlice)
            guard !windowID.isEmpty else { return nil }
            return .unlinkedWindowAdd(windowID: windowID)

        case "%unlinked-window-close":
            let windowID = trimmedString(restSlice)
            guard !windowID.isEmpty else { return nil }
            return .unlinkedWindowClose(windowID: windowID)

        case "%unlinked-window-renamed":
            let (winSlice, nameSlice) = splitFirstSpace(restSlice)
            let windowID = String(decoding: winSlice, as: UTF8.self)
            guard !windowID.isEmpty else { return nil }
            return .unlinkedWindowRenamed(windowID: windowID, name: String(decoding: nameSlice, as: UTF8.self))

        case "%layout-change":
            return parseLayoutChange(restSlice)

        case "%session-changed":
            let (idSlice, nameSlice) = splitFirstSpace(restSlice)
            let sessionID = String(decoding: idSlice, as: UTF8.self)
            guard !sessionID.isEmpty else { return nil }
            return .sessionChanged(sessionID: sessionID, name: String(decoding: nameSlice, as: UTF8.self))

        case "%sessions-changed":
            return .sessionsChanged

        case "%exit":
            let reason = trimmedString(restSlice)
            return .exit(reason: reason.isEmpty ? nil : reason)

        default:
            return nil
        }
    }

    private func parseExtendedOutput(_ rest: ArraySlice<UInt8>) -> TmuxCCEvent? {
        // Format: %<paneID> <age> [reserved...] : <octal-escaped>
        guard let delimRange = findSubsequence(Self.extendedDelimiter, in: rest) else {
            return nil
        }
        let headerSlice = rest[rest.startIndex..<delimRange.lowerBound]
        let payloadSlice = rest[delimRange.upperBound..<rest.endIndex]

        let (paneSlice, afterPane) = splitFirstSpace(headerSlice)
        let paneID = String(decoding: paneSlice, as: UTF8.self)
        guard !paneID.isEmpty else { return nil }

        let (ageSlice, _) = splitFirstSpace(afterPane)
        let ageMs = Int64(String(decoding: ageSlice, as: UTF8.self)) ?? 0
        return .extendedOutput(paneID: paneID, ageMs: ageMs, data: Self.decodeOctalEscaped(payloadSlice))
    }

    private func parseLayoutChange(_ rest: ArraySlice<UInt8>) -> TmuxCCEvent? {
        let (winSlice, r1) = splitFirstSpace(rest)
        let windowID = String(decoding: winSlice, as: UTF8.self)
        guard !windowID.isEmpty else { return nil }
        let (layoutSlice, r2) = splitFirstSpace(r1)
        let (visibleSlice, flagsSlice) = splitFirstSpace(r2)
        return .layoutChange(
            windowID: windowID,
            layout: String(decoding: layoutSlice, as: UTF8.self),
            visibleLayout: String(decoding: visibleSlice, as: UTF8.self),
            flags: String(decoding: flagsSlice, as: UTF8.self)
        )
    }

    private func parseBlockBegin(_ line: ArraySlice<UInt8>) -> BlockHeader? {
        parseBlockDirective(line, expectedPrefix: "%begin")
    }

    private func parseBlockEnd(_ line: ArraySlice<UInt8>) -> (isError: Bool, header: BlockHeader)? {
        if let header = parseBlockDirective(line, expectedPrefix: "%end") {
            return (false, header)
        }
        if let header = parseBlockDirective(line, expectedPrefix: "%error") {
            return (true, header)
        }
        return nil
    }

    private func parseBlockDirective(_ line: ArraySlice<UInt8>, expectedPrefix: String) -> BlockHeader? {
        let (prefixSlice, rest1) = splitFirstSpace(line)
        guard prefixSlice.elementsEqual(expectedPrefix.utf8) else { return nil }

        let (tsSlice, rest2) = splitFirstSpace(rest1)
        let (numSlice, rest3) = splitFirstSpace(rest2)
        let (flagsSlice, extra) = splitFirstSpace(rest3)
        guard extra.isEmpty,
              let ts = parseInt64ASCII(tsSlice),
              let num = parseIntASCII(numSlice),
              let flags = parseIntASCII(flagsSlice)
        else {
            return nil
        }
        return BlockHeader(timestamp: ts, number: num, flags: flags)
    }

    // MARK: - Byte Slice Helpers

    private func stripTrailingCR(_ slice: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        if let last = slice.last, last == 0x0D {
            return slice.dropLast()
        }
        return slice
    }

    private func splitFirstSpace(_ slice: ArraySlice<UInt8>) -> (ArraySlice<UInt8>, ArraySlice<UInt8>) {
        if let spaceIdx = slice.firstIndex(of: 0x20) {
            return (slice[slice.startIndex..<spaceIdx], slice[slice.index(after: spaceIdx)..<slice.endIndex])
        }
        return (slice, slice[slice.endIndex..<slice.endIndex])
    }

    private func trimmedString(_ slice: ArraySlice<UInt8>) -> String {
        String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func findSubsequence(_ needle: [UInt8], in haystack: ArraySlice<UInt8>) -> Range<Int>? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        let lastStart = haystack.endIndex - needle.count
        var i = haystack.startIndex
        while i <= lastStart {
            if haystack[i..<(i + needle.count)].elementsEqual(needle) {
                return i..<(i + needle.count)
            }
            i += 1
        }
        return nil
    }

    private func parseInt64ASCII(_ slice: ArraySlice<UInt8>) -> Int64? {
        guard !slice.isEmpty else { return nil }
        var isNegative = false
        var idx = slice.startIndex
        if slice[idx] == 0x2D {
            isNegative = true
            idx = slice.index(after: idx)
            guard idx < slice.endIndex else { return nil }
        }
        var value: Int64 = 0
        while idx < slice.endIndex {
            let b = slice[idx]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            let digit = Int64(b - 0x30)
            let (mul, o1) = value.multipliedReportingOverflow(by: 10)
            let (add, o2) = mul.addingReportingOverflow(digit)
            guard !o1 && !o2 else { return nil }
            value = add
            idx = slice.index(after: idx)
        }
        return isNegative ? -value : value
    }

    private func parseIntASCII(_ slice: ArraySlice<UInt8>) -> Int? {
        guard let v = parseInt64ASCII(slice), v >= Int64(Int.min), v <= Int64(Int.max) else {
            return nil
        }
        return Int(v)
    }

    private static func hexDigit(_ nibble: UInt8) -> Character {
        let lookup: [Character] = [
            "0", "1", "2", "3", "4", "5", "6", "7",
            "8", "9", "a", "b", "c", "d", "e", "f",
        ]
        return lookup[Int(nibble & 0x0F)]
    }
}

/// Pure streaming byte-level state machine that unwraps tmux DCS passthrough sequences
/// (`ESC P tmux ; ... ESC \`) emitted raw by `tmux -C` `%output` / `%extended-output`.
public struct TmuxPassthroughUnwrapper: Sendable {
    private enum State: Sendable {
        case ground
        case matchingPrefix(Int)
        case inPassthrough
        case inPassthroughEsc
    }

    private static let prefix: [UInt8] = [0x1B, 0x50, 0x74, 0x6D, 0x75, 0x78, 0x3B] // "\x1bPtmux;"
    private var state: State = .ground

    public init() {}

    public mutating func reset() {
        state = .ground
    }

    public mutating func feed(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        var out = Data()
        out.reserveCapacity(data.count)

        for byte in data {
            var reprocess = true
            while reprocess {
                reprocess = false
                switch state {
                case .ground:
                    if byte == Self.prefix[0] {
                        state = .matchingPrefix(1)
                    } else {
                        out.append(byte)
                    }

                case let .matchingPrefix(matched):
                    if byte == Self.prefix[matched] {
                        if matched + 1 == Self.prefix.count {
                            state = .inPassthrough
                        } else {
                            state = .matchingPrefix(matched + 1)
                        }
                    } else {
                        out.append(contentsOf: Self.prefix[0..<matched])
                        state = .ground
                        reprocess = true
                    }

                case .inPassthrough:
                    if byte == 0x1B {
                        state = .inPassthroughEsc
                    } else {
                        out.append(byte)
                    }

                case .inPassthroughEsc:
                    if byte == 0x1B {
                        // Doubled ESC inside tmux passthrough collapses to a single ESC.
                        out.append(0x1B)
                        state = .inPassthrough
                    } else if byte == 0x5C { // '\'
                        // ST (ESC \) terminates the outer tmux DCS passthrough envelope.
                        state = .ground
                    } else {
                        out.append(0x1B)
                        out.append(byte)
                        state = .inPassthrough
                    }
                }
            }
        }

        return out
    }
}

/// Bounded streaming filter stripping Ghostty auto-generated terminal query replies
/// (DA1/DA2/DA3/XTVERSION/DSR/DECRQM/Kitty-kb/OSC 4,10,11,12) across chunk boundaries
/// while preserving all user keystrokes.
public struct TerminalQueryResponseFilter: Sendable {
    private static let maxPendingBytes = 256
    private var pending: [UInt8] = []

    public init() {}

    public var hasPending: Bool {
        !pending.isEmpty
    }

    public mutating func flushPending() -> Data {
        guard !pending.isEmpty else { return Data() }
        let flushed = Data(pending)
        pending.removeAll(keepingCapacity: true)
        return flushed
    }

    public mutating func reset() {
        pending.removeAll(keepingCapacity: false)
    }

    public mutating func feed(_ data: Data) -> Data {
        if pending.isEmpty && (data.isEmpty || !data.contains(0x1B)) {
            return data
        }
        var bytes: [UInt8]
        if pending.isEmpty {
            bytes = Array(data)
        } else {
            bytes = pending
            bytes.append(contentsOf: data)
            pending.removeAll(keepingCapacity: true)
        }

        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        let count = bytes.count

        while i < count {
            if bytes[i] == 0x1B {
                switch Self.matchProbe(bytes, at: i) {
                case let .matched(end):
                    i = end
                    continue
                case .incomplete:
                    let remaining = count - i
                    if remaining <= Self.maxPendingBytes {
                        pending.append(contentsOf: bytes[i..<count])
                        return Data(out)
                    }
                    // Exceeded bounded buffer without closing; flush literally.
                    out.append(bytes[i])
                    i += 1
                    continue
                case .noMatch:
                    out.append(bytes[i])
                    i += 1
                    continue
                }
            }
            out.append(bytes[i])
            i += 1
        }

        return Data(out)
    }

    private enum ProbeMatch {
        case matched(Int)
        case incomplete
        case noMatch
    }

    private static func matchProbe(_ bytes: [UInt8], at start: Int) -> ProbeMatch {
        let count = bytes.count
        let i = start
        guard i + 1 < count else { return .incomplete }
        let intro = bytes[i + 1]

        // CSI replies: DA1, DA2, DSR/CPR, DECRQM, Kitty keyboard query
        if intro == 0x5B { // '['
            guard i + 2 < count else { return .incomplete }
            let marker = bytes[i + 2]

            if marker == 0x3F || marker == 0x3E { // '?' or '>'
                var j = i + 3
                var hasDigit = false
                while j < count {
                    let b = bytes[j]
                    if b >= 0x30 && b <= 0x39 {
                        hasDigit = true
                        j += 1
                    } else if b == 0x3B {
                        j += 1
                    } else {
                        break
                    }
                }
                guard j < count else { return .incomplete }
                let term = bytes[j]
                if hasDigit && term == 0x63 { // DA1 / DA2: ...c
                    return .matched(j + 1)
                }
                if marker == 0x3F && hasDigit && term == 0x75 { // Kitty query: ESC [ ? flags u
                    return .matched(j + 1)
                }
                if marker == 0x3F && hasDigit && term == 0x24 { // DECRQM: ESC [ ? mode ; val $ y
                    guard j + 1 < count else { return .incomplete }
                    if bytes[j + 1] == 0x79 { // 'y'
                        return .matched(j + 2)
                    }
                    return .noMatch
                }
                return .noMatch
            }

            // DSR / CPR: ESC [ <digits;>+ R or ESC [ <digits;>+ n
            if marker >= 0x30 && marker <= 0x39 {
                var j = i + 2
                var hasSemi = false
                while j < count {
                    let b = bytes[j]
                    if b >= 0x30 && b <= 0x39 {
                        j += 1
                    } else if b == 0x3B {
                        hasSemi = true
                        j += 1
                    } else {
                        break
                    }
                }
                guard j < count else { return .incomplete }
                let term = bytes[j]
                if (hasSemi && term == 0x52) || (!hasSemi && term == 0x6E) { // CPR 'R' or DSR 'n'
                    return .matched(j + 1)
                }
                return .noMatch
            }
            return .noMatch
        }

        // DCS replies: DA3 (`ESC P ! | ... ST`) or XTVERSION (`ESC P > | ... ST`)
        if intro == 0x50 { // 'P'
            guard i + 2 < count else { return .incomplete }
            if bytes[i + 2] != 0x21 && bytes[i + 2] != 0x3E { return .noMatch }
            guard i + 3 < count else { return .incomplete }
            if bytes[i + 3] != 0x7C { return .noMatch }
            return matchTerminated(bytes, from: i + 4)
        }

        // OSC color replies: `ESC ] (4|10|11|12) ; ... (BEL | ST)`
        if intro == 0x5D { // ']'
            guard i + 2 < count else { return .incomplete }
            let d0 = bytes[i + 2]
            if d0 == 0x34 { // '4'
                guard i + 3 < count else { return .incomplete }
                guard bytes[i + 3] == 0x3B else { return .noMatch }
                return matchTerminated(bytes, from: i + 4)
            }
            if d0 == 0x31 { // '1'
                guard i + 3 < count else { return .incomplete }
                let d1 = bytes[i + 3]
                guard d1 == 0x30 || d1 == 0x31 || d1 == 0x32 else { return .noMatch }
                guard i + 4 < count else { return .incomplete }
                guard bytes[i + 4] == 0x3B else { return .noMatch }
                return matchTerminated(bytes, from: i + 5)
            }
            return .noMatch
        }

        return .noMatch
    }

    private static func matchTerminated(_ bytes: [UInt8], from start: Int) -> ProbeMatch {
        var j = start
        let count = bytes.count
        while j < count {
            if bytes[j] == 0x07 { // BEL
                return .matched(j + 1)
            }
            if bytes[j] == 0x1B {
                guard j + 1 < count else { return .incomplete }
                if bytes[j + 1] == 0x5C { // ST
                    return .matched(j + 2)
                }
            }
            j += 1
        }
        return .incomplete
    }
}
