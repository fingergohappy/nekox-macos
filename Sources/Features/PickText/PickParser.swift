import Foundation

/// Finds what can be picked in the text of a terminal, the newest first.
struct PickParser {
    private let text: PickText
    /// What comes before is still to be read.
    private var end: Int
    /// By the hash of the text, the kinds it has been listed as.
    private var seen: [UInt64: UInt8] = [:]

    private static let shortestWord = 4
    private static let shortestLine = 5
    private static let anything: UInt8 = 0x80

    init(_ text: PickText) {
        self.text = text
        end = text.bytes.count
    }

    var isDone: Bool { end == 0 }

    /// Goes back by whole lines until it has read that many bytes.
    mutating func next(_ size: Int) -> [PickItem] {
        var items: [PickItem] = []
        text.bytes.withUnsafeBufferPointer { bytes in
            let stop = end - size
            while end > 0, end > stop {
                // The end is behind the line break, or the end of the text.
                let last = bytes[end - 1] == 0x0A ? end - 1 : end
                var start = last
                while start > 0, bytes[start - 1] != 0x0A { start -= 1 }
                read(start ..< last, of: bytes, into: &items)
                end = start
            }
        }
        return items
    }

    private mutating func read(_ line: Range<Int>, of bytes: UnsafeBufferPointer<UInt8>, into items: inout [PickItem]) {
        var scanner = PickLineScanner(bytes: bytes)
        guard let line = scanner.trimmed(line) else { return }
        scanner.scan(line)
        for range in scanner.urls.reversed() { add(range, .url, bytes, &items) }
        for range in scanner.paths.reversed() { add(range, .path, bytes, &items) }
        for range in scanner.words.reversed() where scanner.length(range, isAtLeast: Self.shortestWord) {
            add(range, PickLineScanner.isHash(bytes, range) ? .hash : .word, bytes, &items)
        }
        if scanner.length(line, isAtLeast: Self.shortestLine), scanner.hasText(line) { add(line, .line, bytes, &items) }
    }

    private mutating func add(_ range: Range<Int>, _ kind: PickKind, _ bytes: UnsafeBufferPointer<UInt8>, _ items: inout [PickItem]) {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for index in range { hash = (hash ^ UInt64(bytes[index])) &* 0x100_0000_01B3 }
        // A hash is a word with another label.
        let mark: UInt8 = kind == .hash ? 1 << PickKind.word.rawValue : 1 << kind.rawValue
        let before = seen[hash, default: 0]
        guard before & mark == 0 else { return }
        seen[hash] = before | mark | Self.anything
        items.append(PickItem(start: UInt32(range.lowerBound), length: UInt32(range.count), kind: kind, isRepeated: before != 0))
    }
}

/// One line, as it was before the terminal wrapped it.
///
/// A token is what stands between spaces, lines and arrows drawn with characters, punctuation of Chinese and Chinese text.
struct PickLineScanner {
    private enum Kind { case plain, chinese, separator, ellipsis }

    let bytes: UnsafeBufferPointer<UInt8>
    private(set) var urls: [Range<Int>] = []
    private(set) var paths: [Range<Int>] = []
    private(set) var words: [Range<Int>] = []
    /// Paths that go on where a token ends: with Chinese or with spaces. Those that have been cut off are none, nor are their parts.
    private var whole: [(range: Range<Int>, isCut: Bool)] = []
    private var nextWhole = 0

    init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    // MARK: Characters

    private func character(at index: Int) -> (kind: Kind, length: Int) {
        let first = bytes[index]
        if first < 0x80 { return (first == 0x20 ? .separator : .plain, 1) }
        let length = first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
        guard index + length <= bytes.count else { return (.separator, bytes.count - index) }
        var value = UInt32(first) & (0x7F >> UInt32(length))
        for next in 1 ..< length { value = value << 6 | UInt32(bytes[index + next] & 0x3F) }
        let kind: Kind = switch value {
        case 0x2026: .ellipsis
        // Punctuation, arrows, mathematics, boxes, symbols, icons, wide punctuation, emoji.
        case ...0xA0, 0xAB, 0xB7, 0xBB, 0x2000 ... 0x2BFF, 0x3000 ... 0x303F, 0xE000 ... 0xF8FF, 0xFE00 ... 0xFE4F, 0xFF00 ... 0xFFEF, 0x1F000 ... 0x1FAFF: .separator
        case 0x2E80 ... 0x9FFF, 0xAC00 ... 0xD7AF, 0xF900 ... 0xFAFF, 0x20000 ... 0x3FFFF: .chinese
        default: .plain
        }
        return (kind, length)
    }

    private static let digits = UInt8(ascii: "0") ... UInt8(ascii: "9")
    private static func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) &- 0x61 < 26 }
    private static func isDigit(_ byte: UInt8) -> Bool { digits ~= byte }
    private static func isWordy(_ byte: UInt8) -> Bool { isLetter(byte) || isDigit(byte) || byte >= 0x80 }
    private static func isAny(_ byte: UInt8, of set: StaticString) -> Bool {
        for index in 0 ..< set.utf8CodeUnitCount where set.utf8Start[index] == byte { return true }
        return false
    }

    /// Without what surrounds the line: spaces, and the frame that a program draws.
    func trimmed(_ line: Range<Int>) -> Range<Int>? {
        func isFrame(_ index: Int) -> Bool {
            index + 3 <= line.upperBound && bytes[index] == 0xE2 && (0x94 ... 0x96).contains(bytes[index + 1])
        }
        var (start, end) = (line.lowerBound, line.upperBound)
        while start < end {
            if bytes[start] == 0x20 { start += 1 } else if isFrame(start) { start += 3 } else { break }
        }
        while start < end {
            if bytes[end - 1] == 0x20 { end -= 1 } else if end - 3 >= start, isFrame(end - 3) { end -= 3 } else { break }
        }
        return start < end ? start ..< end : nil
    }

    func length(_ range: Range<Int>, isAtLeast count: Int) -> Bool {
        var found = 0
        for index in range where bytes[index] & 0xC0 != 0x80 {
            found += 1
            if found == count { return true }
        }
        return false
    }

    /// Whether there is more than punctuation and frames.
    func hasText(_ range: Range<Int>) -> Bool {
        var index = range.lowerBound
        while index < range.upperBound {
            if Self.isLetter(bytes[index]) || Self.isDigit(bytes[index]) { return true }
            let (kind, length) = character(at: index)
            if length > 1, kind == .plain || kind == .chinese { return true }
            index += length
        }
        return false
    }

    /// Such as a commit: 7 to 64 small hexadecimal digits, with both letters and numbers.
    static func isHash(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
        guard 7 ... 64 ~= range.count else { return false }
        var (hasLetter, hasDigit) = (false, false)
        for index in range {
            if isDigit(bytes[index]) { hasDigit = true } else if bytes[index] &- 0x61 < 6 { hasLetter = true } else { return false }
        }
        return hasLetter && hasDigit
    }

    // MARK: Tokens

    /// Something that a program has cut off with "…" is neither an address nor a path.
    private struct Token {
        let range: Range<Int>
        let isCutBefore: Bool
        let isCutAfter: Bool
    }

    mutating func scan(_ line: Range<Int>) {
        if line.contains(where: { bytes[$0] >= 0x80 || Self.isAny(bytes[$0], of: "\"'`\\") }) { findWhole(in: line) }
        var index = line.lowerBound
        var isCutBefore = false
        while index < line.upperBound {
            let (kind, length) = character(at: index)
            guard kind == .plain || kind == .chinese else {
                isCutBefore = kind == .ellipsis
                index += length
                continue
            }
            let start = index
            var next = kind
            repeat {
                index += character(at: index).length
                next = index < line.upperBound ? character(at: index).kind : .separator
            } while next == kind
            let range = start ..< min(index, line.upperBound)
            if kind == .chinese { words.append(range) } else { read(Token(range: range, isCutBefore: isCutBefore, isCutAfter: next == .ellipsis)) }
            isCutBefore = false
        }
        addWhole()
    }

    private mutating func read(_ token: Token) {
        var rest = token.range.lowerBound
        var index = rest
        let end = token.range.upperBound
        while index < end {
            guard let url = url(at: index, from: rest, in: token) else {
                index += 1
                continue
            }
            readPieces(Token(range: rest ..< url.lowerBound, isCutBefore: token.isCutBefore && rest == token.range.lowerBound, isCutAfter: false))
            if !(token.isCutAfter && url.upperBound == end) { urls.append(url) }
            (rest, index) = (url.upperBound, url.upperBound)
        }
        readPieces(Token(range: rest ..< end, isCutBefore: token.isCutBefore && rest == token.range.lowerBound, isCutAfter: token.isCutAfter))
    }

    // MARK: Addresses

    /// The address whose colon is here.
    private func url(at colon: Int, from start: Int, in token: Token) -> Range<Int>? {
        guard bytes[colon] == UInt8(ascii: ":") else { return nil }
        let end = token.range.upperBound
        if colon + 3 < end, bytes[colon + 1] == UInt8(ascii: "/"), bytes[colon + 2] == UInt8(ascii: "/") {
            var scheme = colon
            while scheme > start, Self.isLetter(bytes[scheme - 1]) || Self.isDigit(bytes[scheme - 1]) || Self.isAny(bytes[scheme - 1], of: "+-") { scheme -= 1 }
            while scheme < colon, !Self.isLetter(bytes[scheme]) { scheme += 1 }
            guard colon - scheme >= 2 else { return nil }
            let last = endOfURL(from: colon + 3, to: end, isQuoted: scheme > start && bytes[scheme - 1] == UInt8(ascii: "'"))
            return (colon + 3 ..< last).contains { Self.isWordy(bytes[$0]) } ? scheme ..< last : nil
        }
        // git@github.com:owner/repo.git
        var host = colon
        while host > start, Self.isWordy(bytes[host - 1]) || Self.isAny(bytes[host - 1], of: ".-") { host -= 1 }
        guard host < colon, host - 4 >= start, bytes[host - 1] == UInt8(ascii: "@") else { return nil }
        guard bytes[host - 4] == UInt8(ascii: "g"), bytes[host - 3] == UInt8(ascii: "i"), bytes[host - 2] == UInt8(ascii: "t") else { return nil }
        guard host - 4 == start || !Self.isWordy(bytes[host - 5]) else { return nil }
        let last = endOfURL(from: colon + 1, to: end, isQuoted: false)
        return (colon + 1 ..< last).contains { bytes[$0] == UInt8(ascii: "/") } ? host - 4 ..< last : nil
    }

    private func endOfURL(from start: Int, to end: Int, isQuoted: Bool) -> Int {
        var (round, square, curly) = (0, 0, 0)
        var last = start
        search: while last < end {
            switch bytes[last] {
            case UInt8(ascii: "\""), UInt8(ascii: "`"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "\\"), UInt8(ascii: "|"), UInt8(ascii: "^"): break search
            case UInt8(ascii: "'") where isQuoted: break search
            case UInt8(ascii: "("): round += 1
            case UInt8(ascii: "["): square += 1
            case UInt8(ascii: "{"): curly += 1
            // One that was opened before the address closes behind it.
            case UInt8(ascii: ")"): if round == 0 { break search } else { round -= 1 }
            case UInt8(ascii: "]"): if square == 0 { break search } else { square -= 1 }
            case UInt8(ascii: "}"): if curly == 0 { break search } else { curly -= 1 }
            case UInt8(ascii: ","), UInt8(ascii: ";"): if beginsURL(at: last + 1, to: end) { break search }
            default: break
            }
            last += 1
        }
        while last > start, Self.isAny(bytes[last - 1], of: ".,;:!?'*([{") { last -= 1 }
        return last
    }

    private func beginsURL(at start: Int, to end: Int) -> Bool {
        var index = start
        while index < end, index - start < 12, Self.isLetter(bytes[index]) { index += 1 }
        return index > start && index + 2 < end && bytes[index] == UInt8(ascii: ":") && bytes[index + 1] == UInt8(ascii: "/") && bytes[index + 2] == UInt8(ascii: "/")
    }

    // MARK: Words and paths

    private mutating func readPieces(_ token: Token) {
        guard !token.range.isEmpty else { return }
        readWords(token.range)
        readPaths(token)
    }

    private mutating func readWords(_ range: Range<Int>) {
        var start = range.lowerBound
        for index in range.lowerBound ... range.upperBound where index == range.upperBound || Self.isAny(bytes[index], of: "[](){}<>=$\"`|") {
            var word = start ..< index
            while let first = word.first, Self.isAny(bytes[first], of: ",:;'!?*") { word = word.dropFirst() }
            while let last = word.last, Self.isAny(bytes[last], of: ",:;'!?*.") { word = word.dropLast() }
            if word.contains(where: { Self.isWordy(bytes[$0]) }) { words.append(word) }
            start = index + 1
        }
    }

    private static func isPathByte(_ byte: UInt8) -> Bool { isWordy(byte) || isAny(byte, of: "/._-+@~%") }

    /// Behind something like the "[id]" in app/[id]/page.tsx. Nil if this is no such name.
    private func endOfBracket(at index: Int, in range: Range<Int>) -> Int? {
        guard index > range.lowerBound, bytes[index - 1] == UInt8(ascii: "/") else { return nil }
        let close: UInt8
        switch bytes[index] {
        case UInt8(ascii: "("): close = UInt8(ascii: ")")
        case UInt8(ascii: "["): close = UInt8(ascii: "]")
        default: return nil
        }
        var next = index + 1
        while next < range.upperBound, Self.isPathByte(bytes[next]), bytes[next] != UInt8(ascii: "/") { next += 1 }
        guard next > index + 1, next + 1 < range.upperBound, bytes[next] == close, Self.isAny(bytes[next + 1], of: "/.") else { return nil }
        return next + 1
    }

    private mutating func readPaths(_ token: Token) {
        let range = token.range
        var index = range.lowerBound
        while index < range.upperBound {
            guard Self.isPathByte(bytes[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < range.upperBound {
                if Self.isPathByte(bytes[index]) { index += 1 } else if let next = endOfBracket(at: index, in: start ..< range.upperBound) { index = next } else { break }
            }
            while nextWhole < whole.count, whole[nextWhole].range.upperBound <= start { nextWhole += 1 }
            if nextWhole < whole.count, whole[nextWhole].range.lowerBound < index { continue }
            if token.isCutBefore && start == range.lowerBound || token.isCutAfter && index == range.upperBound { continue }
            if let path = path(start ..< index, in: range) { paths.append(path) }
        }
    }

    private func path(_ range: Range<Int>, in token: Range<Int>) -> Range<Int>? {
        let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
        var (start, end) = (range.lowerBound, range.upperBound)
        let before = start > token.lowerBound ? bytes[start - 1] : 0
        // A line that has been added, or a flag such as -I/usr/include.
        if bytes[start] == UInt8(ascii: "+") { start += 1 }
        if end - start > 2, bytes[start] == UInt8(ascii: "-"), Self.isLetter(bytes[start + 1]), bytes[start + 2] == slash { start += 2 }
        while end > start, Self.isAny(bytes[end - 1], of: "@%+-") { end -= 1 }
        while end - start > 1, bytes[end - 1] == dot, !(bytes[end - 2] == dot && (end - start == 2 || bytes[end - 3] == slash)) { end -= 1 }
        guard end - start > 1, bytes[start] != UInt8(ascii: "-") else { return nil }

        let slashes = (start ..< end).lazy.filter { bytes[$0] == slash }
        guard let firstSlash = slashes.first else {
            // A name with a known ending. With a bracket behind it, it is a call.
            guard Self.isWordy(bytes[start]) || bytes[start] == UInt8(ascii: "_") || bytes[start] == dot, before != UInt8(ascii: "@"), isFileName(start ..< end) else { return nil }
            if end < token.upperBound, bytes[end] == UInt8(ascii: "("), end + 1 == token.upperBound || !Self.isDigit(bytes[end + 1]) { return nil }
            return start ..< behindLine(at: end, in: token)
        }
        // A mention such as @src/main.ts, while @scope/package is a name.
        if bytes[start] == UInt8(ascii: "@"), firstSlash > start + 1, isFileName(start + 1 ..< end) { start += 1 }
        guard (start ..< end).contains(where: { Self.isWordy(bytes[$0]) }) || (start ..< end).allSatisfy({ bytes[$0] == slash || bytes[$0] == dot }) else { return nil }
        if firstSlash == start {
            // Neither the end of an element such as </div> nor a comment.
            guard before != UInt8(ascii: "<"), kind(before: start) != .chinese || isRoot(at: start), bytes[start + 1] != slash, Self.isWordy(bytes[start + 1]) || Self.isAny(bytes[start + 1], of: "._@[(") else { return nil }
        } else if !isRelative(start ..< end, firstSlash: firstSlash, before: before) {
            return nil
        }
        return start ..< behindLine(at: end, in: token)
    }

    /// Whether something like src/main.rs is meant, and not and/or, 3/4 or example.com/page.
    private func isRelative(_ range: Range<Int>, firstSlash: Int, before: UInt8) -> Bool {
        let first = range.lowerBound ..< firstSlash
        if bytes[first.lowerBound] == UInt8(ascii: "~") { return true }
        if first.allSatisfy({ bytes[$0] == UInt8(ascii: ".") }) { return first.count < 3 }
        let rest = firstSlash + 1 ..< range.upperBound
        guard range.count > 3, bytes[firstSlash + 1 < range.upperBound ? firstSlash + 1 : firstSlash] != UInt8(ascii: "/") || rest.isEmpty else { return false }
        // Numbers, dates and speeds such as 10.5MB/s.
        if range.allSatisfy({ !Self.isWordy(bytes[$0]) || Self.isDigit(bytes[$0]) }) { return false }
        if Self.isDigit(bytes[first.lowerBound]), rest.count < 4, !rest.contains(where: { bytes[$0] == UInt8(ascii: "/") || bytes[$0] == UInt8(ascii: ".") }) { return false }
        // A port.
        if before == UInt8(ascii: ":"), first.allSatisfy({ Self.isDigit(bytes[$0]) }) { return false }
        if let ending = ending(of: first), Self.domains.contains(ending) { return false }
        return string(range) != "and/or"
    }

    // MARK: Paths with Chinese or spaces

    private func kind(before index: Int) -> Kind {
        guard index > 0 else { return .separator }
        var start = index - 1
        while start > 0, bytes[start] & 0xC0 == 0x80 { start -= 1 }
        return character(at: start).kind
    }

    /// Whether a path from "/" begins here, and not one more folder. Only behind Chinese this has to be asked.
    private func isRoot(at slash: Int) -> Bool {
        var end = slash + 1
        while end < bytes.count, end - slash < 14, Self.isLetter(bytes[end]) { end += 1 }
        guard end == bytes.count || !Self.isDigit(bytes[end]) && !Self.isAny(bytes[end], of: "._-+@~%") else { return false }
        return Self.roots.contains(String(decoding: UnsafeBufferPointer(rebasing: bytes[slash + 1 ..< end]), as: UTF8.self))
    }

    private static let roots: Set<String> = [
        "Users", "Volumes", "Applications", "Library", "System", "private", "tmp", "home", "root", "usr", "etc", "var", "opt", "mnt", "srv", "nix", "dev", "proc", "bin", "sbin",
    ]

    /// "~/", "./" or "../".
    private func beginsHere(at start: Int, to end: Int) -> Bool {
        var index = start
        if index < end, bytes[index] == UInt8(ascii: "~") { index += 1 } else { while index < end, index - start < 2, bytes[index] == UInt8(ascii: ".") { index += 1 } }
        return index > start && index < end && bytes[index] == UInt8(ascii: "/")
    }

    private func isAbsolute(at start: Int, to end: Int) -> Bool {
        start + 1 < end && bytes[start] == UInt8(ascii: "/") && (Self.isWordy(bytes[start + 1]) || Self.isAny(bytes[start + 1], of: "._@[("))
            && (kind(before: start) != .chinese || isRoot(at: start))
    }

    private mutating func findWhole(in line: Range<Int>) {
        let end = line.upperBound
        var index = line.lowerBound
        while index < end {
            if let path = quoted(at: index, to: end) {
                whole.append((path, false))
                index = path.upperBound
                continue
            }
            let (kind, length) = character(at: index)
            let before = index > line.lowerBound ? bytes[index - 1] : 0x20, kindBefore = index > line.lowerBound ? self.kind(before: index) : .separator
            // In the middle of a name.
            if kind != .plain && kind != .chinese || kindBefore == .plain && Self.isPathByte(before) || Self.isAny(before, of: "<)]}*$") {
                index += length
                continue
            }
            var start = index
            if kind == .chinese {
                while start < end, case let next = character(at: start), next.kind == .chinese { start += next.length }
                // Chinese in front of a path is the sentence that it stands in.
                guard start < end, bytes[start] == UInt8(ascii: "/") || bytes[start] == UInt8(ascii: "."), !beginsHere(at: start, to: end), !isAbsolute(at: start, to: end) else {
                    index = start
                    if start < end, character(at: start).kind == .plain, Self.isPathByte(bytes[start]) { index = add(from: start, to: end) }
                    continue
                }
                index = add(from: index, to: end)
            } else if Self.isPathByte(bytes[index]) {
                index = add(from: index, to: end)
            } else {
                index += length
            }
        }
    }

    /// Returns where to go on.
    private mutating func add(from start: Int, to limit: Int) -> Int {
        let isRooted = beginsHere(at: start, to: limit) || isAbsolute(at: start, to: limit)
        // Such as a flag, or a folder behind Chinese.
        if !isRooted, !Self.isWordy(bytes[start]), !Self.isAny(bytes[start], of: "_.") { return start + 1 }
        var walk = walk(from: start, to: limit, isRooted: isRooted)
        let next = max(walk.end, start + 1), isInSentence = kind(before: start) == .chinese
        guard let firstWide = walk.firstWide, firstWide < walk.end else { return next }
        let isCut = kind(before: start) == .ellipsis || walk.end < limit && character(at: walk.end).kind == .ellipsis
        while Self.isAny(bytes[walk.end - 1], of: "@%+-.") { walk.end -= 1 }
        let hasEnding = isFileName(walk.name ..< max(walk.name, walk.end))
        if !isRooted {
            guard walk.shorter == nil else { return next }
            if firstWide == start {
                // Such as "all .md files" in Chinese.
                guard hasEnding, walk.name > start || walk.end == limit || character(at: walk.end).kind != .chinese else { return next }
            } else {
                guard let slash = (start ..< firstWide).first(where: { bytes[$0] == UInt8(ascii: "/") }), hasEnding || !isInSentence && !walk.isMixed else { return next }
                guard isRelative(start ..< walk.end, firstSlash: slash, before: start > 0 ? bytes[start - 1] : 0) else { return next }
            }
        }
        if let shorter = walk.shorter {
            whole.append((start ..< shorter, isCut))
            if isInSentence { return next }
        }
        var token = walk.end
        while token < limit, token - walk.end < 24, character(at: token).kind == .plain { token += character(at: token).length }
        whole.append((start ..< behindLine(at: walk.end, in: start ..< token), isCut))
        return next
    }

    private struct Walk {
        var end: Int
        /// Where the last name begins.
        var name: Int
        var firstWide: Int?
        /// Before the Chinese at the very end, which may belong to the path or not.
        var shorter: Int?
        /// A name begins with other letters and goes on with Chinese.
        var isMixed = false
    }

    /// Goes on through Chinese, escaped spaces and names such as "报告（终稿）.pdf".
    private func walk(from start: Int, to limit: Int, isRooted: Bool) -> Walk {
        let slash = UInt8(ascii: "/")
        var walk = Walk(end: start, name: start), index = start
        /// The Chinese that ends here.
        var run: Int?
        func isMixed() -> Bool { run.map { $0 > walk.name && character(at: walk.name).kind == .plain } ?? false }
        /// Without the Chinese that leads to another path, such as "to" and "and".
        func endBeforeJoint() -> Int? {
            guard let run, case let joint = joint(run ..< index), joint > 0 else { return nil }
            return isMixed() ? run : max(index - joint, walk.name)
        }
        while index < limit {
            let (kind, length) = character(at: index)
            if kind == .chinese {
                if run == nil {
                    if index > walk.name, isFileName(walk.name ..< index) { break }
                    run = index
                }
                walk.firstWide = walk.firstWide ?? index
                index += length
            } else if kind == .plain, Self.isPathByte(bytes[index]) {
                if run != nil, index > start, beginsHere(at: index, to: limit) {
                    walk.end = endBeforeJoint() ?? index
                    return walk
                }
                if bytes[index] == slash {
                    if isMixed() || run != nil && isRoot(at: index), let end = endBeforeJoint() {
                        walk.end = end
                        return walk
                    }
                    walk.isMixed = walk.isMixed || isMixed()
                    walk.name = index + 1
                }
                run = nil
                index += length
            } else if let next = endOfBracket(at: index, in: start ..< limit) {
                (run, index) = (nil, next)
            } else if isRooted, let next = endOfEscape(at: index, to: limit) ?? endOfWideBracket(at: index, to: limit) {
                walk.firstWide = walk.firstWide ?? index
                (run, index) = (nil, next)
            } else {
                break
            }
        }
        walk.end = index
        if isMixed() { walk.shorter = run }
        return walk
    }

    private static let joints: [[UInt8]] = ["和", "到", "与", "或", "及", "至", "从", "在", "是", "把", "改为", "变为", "名为", "成为"].map { Array($0.utf8) }

    private func joint(_ range: Range<Int>) -> Int {
        Self.joints.first { $0.count <= range.count && $0.elementsEqual(bytes[range.upperBound - $0.count ..< range.upperBound]) }?.count ?? 0
    }

    private func endOfEscape(at index: Int, to limit: Int) -> Int? {
        bytes[index] == UInt8(ascii: "\\") && index + 1 < limit && Self.isAny(bytes[index + 1], of: " ()[]{}<>&'\"`!$*?;|#,=") ? index + 2 : nil
    }

    /// The bracket has to close within the name, and the name has to go on behind it.
    private func endOfWideBracket(at index: Int, to limit: Int) -> Int? {
        guard index + 3 < limit else { return nil }
        let close: (UInt8, UInt8, UInt8)
        switch (bytes[index], bytes[index + 1], bytes[index + 2]) {
        case (0xEF, 0xBC, 0x88): close = (0xEF, 0xBC, 0x89)
        case (0xE3, 0x80, 0x90): close = (0xE3, 0x80, 0x91)
        case (0xE3, 0x80, 0x8A): close = (0xE3, 0x80, 0x8B)
        case (0xE3, 0x80, 0x8C): close = (0xE3, 0x80, 0x8D)
        default: return nil
        }
        var next = index + 3
        while next + 3 < limit, next - index < 120, bytes[next] != UInt8(ascii: "/"), bytes[next] != 0x20 {
            if (bytes[next], bytes[next + 1], bytes[next + 2]) == close {
                next += 3
                return bytes[next] == UInt8(ascii: "/") || bytes[next] == UInt8(ascii: ".") && next + 1 < limit && Self.isLetter(bytes[next + 1]) ? next : nil
            }
            next += character(at: next).length
        }
        return nil
    }

    /// Between quotes a path may have anything, but a command or a sentence is none.
    private func quoted(at index: Int, to limit: Int) -> Range<Int>? {
        let start: Int, close: [UInt8]
        switch bytes[index] {
        case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "`"): (start, close) = (index + 1, [bytes[index]])
        case 0xE2 where index + 2 < limit && bytes[index + 1] == 0x80 && bytes[index + 2] == 0x9C: (start, close) = (index + 3, [0xE2, 0x80, 0x9D])
        case 0xE3 where index + 2 < limit && bytes[index + 1] == 0x80 && bytes[index + 2] == 0x8C: (start, close) = (index + 3, [0xE3, 0x80, 0x8D])
        default: return nil
        }
        guard beginsHere(at: start, to: limit) || isAbsolute(at: start, to: limit) else { return nil }
        var end = start, name = start, isWide = false, firstEnd: Int?
        while true {
            guard end + close.count <= limit, end - start < 1024 else { return nil }
            if close.elementsEqual(bytes[end ..< end + close.count]) { break }
            switch bytes[end] {
            case 0x20:
                isWide = true
                guard end + 1 < limit, bytes[end + 1] != UInt8(ascii: "/"), !beginsHere(at: end + 1, to: limit) else { return nil }
                if bytes[end + 1] == UInt8(ascii: "-"), end + 2 < limit, bytes[end + 2] != 0x20 { return nil }
                if firstEnd == nil {
                    firstEnd = end
                    if isFileName(name ..< end) || isProgram(start ..< name) { return nil }
                }
            case UInt8(ascii: "/"): name = end + 1
            case UInt8(ascii: ":") where end + 1 < limit && bytes[end + 1] == UInt8(ascii: "/"): return nil
            case UInt8(ascii: "\\"), UInt8(ascii: "\""), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "|"), UInt8(ascii: ";"), UInt8(ascii: "$"), UInt8(ascii: "*"): return nil
            case 0x80...: isWide = true
            default: break
            }
            end += 1
        }
        return isWide && bytes[end - 1] != 0x20 ? start ..< end : nil
    }

    /// Such as /usr/bin/.
    private func isProgram(_ folder: Range<Int>) -> Bool { folder.count > 4 && "bin/".utf8.elementsEqual(bytes[folder.upperBound - 4 ..< folder.upperBound]) }

    private mutating func addWhole() {
        guard !whole.isEmpty else { return }
        var next = 0
        for (range, isCut) in whole where !isCut {
            while next < urls.count, urls[next].upperBound <= range.lowerBound { next += 1 }
            if next == urls.count || urls[next].lowerBound >= range.upperBound { paths.append(range) }
        }
        paths.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
    }

    /// With the line, and the column, that a compiler puts behind it.
    private func behindLine(at end: Int, in token: Range<Int>) -> Int {
        var end = end
        for _ in 0 ..< 2 {
            guard end < token.upperBound, bytes[end] == UInt8(ascii: ":") else { break }
            var next = end + 1
            while next < token.upperBound, Self.isDigit(bytes[next]) { next += 1 }
            guard next > end + 1, next == token.upperBound || !Self.isWordy(bytes[next]) else { break }
            end = next
        }
        return end
    }

    private func string(_ range: Range<Int>) -> String { String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self).lowercased() }

    private func ending(of range: Range<Int>) -> String? {
        var start = range.upperBound
        while start > range.lowerBound, bytes[start - 1] != UInt8(ascii: "."), range.upperBound - start < 12 { start -= 1 }
        guard start > range.lowerBound + 1, bytes[start - 1] == UInt8(ascii: "."), start < range.upperBound else { return nil }
        return string(start ..< range.upperBound)
    }

    private func isFileName(_ range: Range<Int>) -> Bool { ending(of: range).map(Self.endings.contains) ?? false }

    private static let domains: Set<String> = ["com", "org", "net", "io", "dev", "cn", "ai", "app", "co", "edu", "gov", "me", "xyz", "cc", "tv", "info", "site", "cloud"]

    /// Those that are also members in code, such as map or key, are not here.
    private static let endings = Set("""
    swift rs ts tsx js jsx mjs cjs mts cts py pyi rb go java kt kts c h cc cpp cxx hpp hh mm cs fs php pl lua vim sh bash zsh fish ps1 bat cmd \
    sql jl dart scala clj ex exs erl hs ml nix zig metal proto graphql gql vue svelte astro html htm css scss sass less xml xsd svg json jsonl \
    json5 jsonc yaml yml toml ini cfg conf lock md mdx markdown rst txt log csv tsv pdf doc docx xls xlsx ppt pptx png jpg jpeg gif \
    webp avif ico icns bmp tiff heic psd fig sketch mp3 wav m4a aac flac ogg mp4 mov mkv webm avi srt zip tar gz tgz bz2 xz zst 7z rar dmg iso deb \
    rpm apk ipa exe dll so dylib wasm jar plist entitlements xcconfig pbxproj xcodeproj xcworkspace storyboard xib strings diff patch bak tmp sock \
    db sqlite sqlite3 pem crt cer pub service timer desktop tf tfvars gradle properties cmake mk ipynb tex bib snap ttf otf woff woff2 pid
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}
