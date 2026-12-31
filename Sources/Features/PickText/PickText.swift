import Foundation

/// What something in a terminal is. The first one that fits counts.
enum PickKind: UInt8, CaseIterable, Sendable {
    case url, path, hash, word, line

    var isKnownByItsEnd: Bool { self == .url || self == .path }
}

enum PickCategory: Int, CaseIterable, Sendable {
    case url, path, all, word, line
}

/// A place in the text, so that a hundred thousand of them cost little.
struct PickItem: Sendable, Equatable {
    let start: UInt32
    let length: UInt32
    let kind: PickKind
    /// Listed among all already, as something else or further down. Its own category still has it.
    let isRepeated: Bool

    func belongs(to category: PickCategory) -> Bool {
        switch category {
        case .url: kind == .url
        case .path: kind == .path
        case .all: !isRepeated
        case .word: kind == .word || kind == .hash
        case .line: kind == .line
        }
    }
}

/// The text of a terminal without anything that could do something in another one.
final class PickText: Sendable {
    let bytes: [UInt8]
    /// The same with small letters. Every byte keeps its place.
    let folded: [UInt8]

    init(_ text: String) {
        var bytes = Array(text.utf8)
        bytes.withUnsafeMutableBufferPointer(Self.clean)
        self.bytes = bytes
        bytes.withUnsafeMutableBufferPointer { bytes in
            for index in bytes.indices where bytes[index] &- 0x41 < 26 { bytes[index] |= 0x20 }
        }
        folded = bytes
    }

    subscript(item: PickItem) -> String {
        String(decoding: bytes[Int(item.start) ..< Int(item.start + item.length)], as: UTF8.self)
    }

    /// For the screen: of a line of a megabyte nobody sees more than the start, and of an address the end too.
    func short(_ item: PickItem, limit: Int = 400) -> String {
        guard item.length > limit else { return self[item] }
        let start = Int(item.start), end = start + Int(item.length)
        func string(_ from: Int, _ to: Int) -> String { String(decoding: bytes[from ..< to], as: UTF8.self) }
        /// The first place from there on, by such steps, where a letter begins.
        func letter(at place: Int, by step: Int = -1) -> Int {
            var place = place
            while place > start, place < end, bytes[place] & 0xC0 == 0x80 { place += step }
            return place
        }
        guard item.kind.isKnownByItsEnd else { return string(start, letter(at: start + limit)) + "…" }
        return string(start, letter(at: start + limit / 2)) + "…" + string(letter(at: end - limit / 2, by: 1), end)
    }

    /// Control characters, and those that turn the direction of the text or cannot be seen, become spaces.
    private static func clean(_ bytes: inout UnsafeMutableBufferPointer<UInt8>) {
        var index = 0
        let count = bytes.count
        func blank(_ length: Int) {
            for place in index ..< index + length { bytes[place] = 0x20 }
        }
        while index < count {
            let byte = bytes[index]
            if byte < 0x20 ? byte != 0x0A : byte == 0x7F {
                bytes[index] = 0x20
            } else if byte == 0xC2, index + 1 < count, bytes[index + 1] < 0xA0 {
                blank(2)
            } else if byte == 0xE2, index + 2 < count {
                switch (bytes[index + 1], bytes[index + 2]) {
                case (0x80, 0x8B), (0x80, 0x8E ... 0x8F), (0x80, 0xA8 ... 0xAE), (0x81, 0xA6 ... 0xA9): blank(3)
                default: break
                }
            } else if byte == 0xEF, index + 2 < count, bytes[index + 1] == 0xBB, bytes[index + 2] == 0xBF {
                blank(3)
            }
            index += 1
        }
    }
}

// MARK: - Search

/// All words have to be there, in any order and in small or capital letters.
struct PickQuery: Sendable, Equatable {
    private let words: [[UInt8]]
    /// Letters such as É, which need more than the bytes.
    private let others: [String]

    var isEmpty: Bool { words.isEmpty && others.isEmpty }

    init(_ query: String) {
        let all = query.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        let isPlain = { (word: String) in word.unicodeScalars.allSatisfy { $0.isASCII || !($0.properties.isCased) } }
        words = all.filter(isPlain).map { Array($0.utf8) }
        others = all.filter { !isPlain($0) }
    }

    func matches(_ item: PickItem, in text: PickText) -> Bool {
        text.folded.withUnsafeBufferPointer { matches(item, in: text, $0) }
    }

    fileprivate func matches(_ item: PickItem, in text: PickText, _ folded: UnsafeBufferPointer<UInt8>) -> Bool {
        for word in words where memmem(folded.baseAddress! + Int(item.start), Int(item.length), word, word.count) == nil { return false }
        guard !others.isEmpty else { return true }
        let whole = text[item]
        return others.allSatisfy { whole.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// The places of those that fit, in the same order. Nil if nobody waits for them any more.
    func filter(_ items: ArraySlice<PickItem>, of category: PickCategory, in text: PickText) -> [UInt32]? {
        var found: [UInt32] = []
        let isStopped = text.folded.withUnsafeBufferPointer { folded in
            for index in items.indices {
                if index & 0x3FF == 0, Task.isCancelled { return true }
                let item = items[index]
                if item.belongs(to: category), isEmpty || matches(item, in: text, folded) { found.append(UInt32(index)) }
            }
            return false
        }
        return isStopped ? nil : found
    }

    /// Where the words are in something on the screen.
    func ranges(in text: String) -> [Range<String.Index>] {
        (words.map { String(decoding: $0, as: UTF8.self) } + others).compactMap { text.range(of: $0, options: .caseInsensitive) }
    }
}
