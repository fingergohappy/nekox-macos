import Foundation

enum CopyColor: Equatable, Sendable {
    case standard
    case palette(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

struct CopyStyle: Equatable, Sendable {
    var foreground = CopyColor.standard
    var background = CopyColor.standard
    var bold = false
    var dim = false
    var italic = false
    var underline = false
    var inverse = false
    var strikethrough = false
}

struct CopyCell: Equatable, Sendable {
    var text: String
    let width: Int
    let style: CopyStyle

    var isBlank: Bool { text == " " || text == "\u{A0}" }
}

struct CopyRow: Equatable, Sendable {
    private(set) var cells: [CopyCell] = []
    /// Column where each cell starts. A double-width character takes two columns.
    private(set) var starts: [Int] = []
    private(set) var width = 0
    /// The terminal broke the line here because it was full, so the next row belongs to the same line.
    var wraps = false

    mutating func append(_ cell: CopyCell) {
        starts.append(width)
        cells.append(cell)
        width += cell.width
    }

    mutating func attach(_ scalar: Unicode.Scalar) {
        guard !cells.isEmpty else { return }
        cells[cells.count - 1].text.unicodeScalars.append(scalar)
    }

    /// Last cell with visible text, or nil for a blank row.
    var lastTextIndex: Int? { cells.lastIndex { !$0.isBlank } }

    func index(atColumn column: Int) -> Int {
        guard column < width else { return max(0, cells.count - 1) }
        return max(0, (starts.firstIndex { $0 > column } ?? cells.count) - 1)
    }

    func text(_ range: Range<Int>, trimmed: Bool) -> String {
        var slice = cells[range.clamped(to: 0 ..< cells.count)]
        if trimmed {
            while let last = slice.last, last.isBlank { slice.removeLast() }
        }
        return slice.map(\.text).joined()
    }
}

/// Turns the ANSI text of `axon peek` into rows of cells.
enum CopyScreenParser {
    static func rows(ansi: String, columns: Int) -> [CopyRow] {
        var rows = [CopyRow()]
        var style = CopyStyle()
        let input = Array(ansi.unicodeScalars)
        var i = 0
        while i < input.count {
            let scalar = input[i]
            i += 1
            switch scalar.value {
            case 0x0A:
                rows.append(CopyRow())
            case 0x1B:
                guard i < input.count else { break }
                let kind = input[i]
                i += 1
                if kind == "[" {
                    var params = ""
                    while i < input.count, !(0x40 ... 0x7E).contains(input[i].value) {
                        params.unicodeScalars.append(input[i])
                        i += 1
                    }
                    guard i < input.count else { break }
                    let final = input[i]
                    i += 1
                    if final == "m" {
                        apply(sgr: params, to: &style)
                    } else if final == "C" {
                        let limit = max(0, max(columns, 1) - rows[rows.count - 1].width)
                        for _ in 0 ..< min(max(1, Int(params) ?? 1), limit) {
                            rows[rows.count - 1].append(CopyCell(text: " ", width: 1, style: CopyStyle()))
                        }
                    }
                } else if kind == "]" {
                    // OSC, for example a link: skip up to BEL or ESC \.
                    while i < input.count {
                        let c = input[i]
                        i += 1
                        if c.value == 0x07 { break }
                        if c.value == 0x1B {
                            i += 1
                            break
                        }
                    }
                }
            case 0 ..< 0x20, 0x7F ..< 0xA0:
                break
            default:
                let width = width(of: scalar)
                if width == 0 {
                    rows[rows.count - 1].attach(scalar)
                } else {
                    rows[rows.count - 1].append(CopyCell(text: String(scalar), width: width, style: style))
                }
            }
        }
        if rows.count > 1, rows.last?.cells.isEmpty == true {
            rows.removeLast()
        }
        for r in rows.indices.dropLast() {
            rows[r].wraps = isWrapped(rows[r], next: rows[r + 1], columns: columns)
        }
        return rows
    }

    /// The text has no wrap marks, so a row that reaches the last column counts as wrapped.
    /// Rules and boxes fill the width too, but they are complete lines.
    private static func isWrapped(_ row: CopyRow, next: CopyRow, columns: Int) -> Bool {
        guard columns > 1, let last = row.cells.last, let first = next.cells.first, !last.isBlank else { return false }
        // One blank is the space between two words. More than one is the indent of a new line.
        if first.isBlank, next.cells.count < 2 || next.cells[1].isBlank { return false }
        if let scalar = last.text.unicodeScalars.first, (0x2500 ... 0x259F).contains(scalar.value) { return false }
        // A double-width character that doesn't fit leaves the last column empty.
        return row.width >= columns || (row.width == columns - 1 && first.width == 2)
    }

    /// Same rule as the terminal: every scalar gets its own cell, except the ones without a width.
    static func width(of scalar: Unicode.Scalar) -> Int {
        let v = scalar.value
        if v < 0x300 { return v == 0xAD ? 0 : 1 }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        switch v {
        case 0x1160 ... 0x11FF: return 0
        case 0x1100 ... 0x115F, 0x2E80 ... 0x303E, 0x3041 ... 0x33FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0xA4CF,
             0xA960 ... 0xA97C, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE6F, 0xFF01 ... 0xFF60,
             0xFFE0 ... 0xFFE6, 0x20000 ... 0x3FFFD:
            return 2
        default:
            // Regional indicators count as emoji but take one column each.
            return scalar.properties.isEmojiPresentation && !(0x1F1E6 ... 0x1F1FF).contains(v) ? 2 : 1
        }
    }

    private static func apply(sgr params: String, to style: inout CopyStyle) {
        let tokens = params.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < tokens.count {
            let parts = tokens[i].split(separator: ":").map { Int($0) ?? 0 }
            let code = parts.first ?? 0
            i += 1
            switch code {
            case 0: style = CopyStyle()
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4: style.underline = parts.count < 2 || parts[1] != 0
            case 7: style.inverse = true
            case 9: style.strikethrough = true
            case 22: (style.bold, style.dim) = (false, false)
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 29: style.strikethrough = false
            case 30 ... 37: style.foreground = .palette(UInt8(code - 30))
            case 39: style.foreground = .standard
            case 40 ... 47: style.background = .palette(UInt8(code - 40))
            case 49: style.background = .standard
            case 90 ... 97: style.foreground = .palette(UInt8(code - 82))
            case 100 ... 107: style.background = .palette(UInt8(code - 92))
            case 38, 48:
                var color: CopyColor?
                func byte(_ n: Int) -> UInt8 { UInt8(clamping: n) }
                if parts.count > 1 {
                    if parts[1] == 5, parts.count > 2 { color = .palette(byte(parts[2])) }
                    if parts[1] == 2, parts.count > 4 {
                        let rgb = parts.suffix(3).map(byte)
                        color = .rgb(rgb[0], rgb[1], rgb[2])
                    }
                } else if i < tokens.count, tokens[i] == "5" {
                    if i + 1 < tokens.count { color = .palette(byte(Int(tokens[i + 1]) ?? 0)) }
                    i += 2
                } else if i < tokens.count, tokens[i] == "2" {
                    if i + 3 < tokens.count {
                        let rgb = tokens[(i + 1) ... (i + 3)].map { byte(Int($0) ?? 0) }
                        color = .rgb(rgb[0], rgb[1], rgb[2])
                    }
                    i += 4
                }
                if let color {
                    if code == 38 { style.foreground = color } else { style.background = color }
                }
            default: break
            }
        }
    }
}

enum CopyKey: Equatable, Sendable {
    case character(Character)
    case control(Character)
    case left, right, up, down, pageUp, pageDown, home, end, enter, escape
}

enum CopyOutcome: Equatable, Sendable {
    case ignored
    case changed
    case askSearch(forward: Bool)
    case copy(String)
    case exit
}

/// Cursor, selection and search of copy mode. Has no view, so it can be tested alone.
struct CopyModeState {
    struct Position: Equatable, Comparable, Sendable {
        var row: Int
        var cell: Int
        static func < (a: Position, b: Position) -> Bool { (a.row, a.cell) < (b.row, b.cell) }
    }

    enum Selection: Equatable, Sendable { case characters, lines, block }

    let rows: [CopyRow]
    private(set) var cursor: Position
    private(set) var top: Int
    private(set) var viewRows: Int
    private(set) var selection: Selection?
    private(set) var anchor = Position(row: 0, cell: 0)
    private(set) var matches: [(row: Int, cells: Range<Int>)] = []
    private(set) var query = ""
    private var searchForward = true
    /// Column that up and down try to keep. `Int.max` follows the line ends after `$`.
    private var goalColumn = 0
    private let screenRows: Int

    /// `screenRows` is the height of the live screen, so that copy mode opens on the same lines.
    init(rows: [CopyRow], screenRows: Int, viewRows: Int) {
        self.rows = rows.isEmpty ? [CopyRow()] : rows
        self.screenRows = max(1, screenRows)
        self.viewRows = max(1, viewRows)
        let last = self.rows.lastIndex { $0.lastTextIndex != nil } ?? 0
        cursor = Position(row: last, cell: 0)
        top = 0
        top = maxTop
        keepCursorVisible()
    }

    private var maxTop: Int { max(0, rows.count - min(viewRows, screenRows)) }

    mutating func setViewRows(_ count: Int) {
        guard max(1, count) != viewRows else { return }
        viewRows = max(1, count)
        top = min(top, maxTop)
        keepCursorVisible()
    }

    mutating func handle(_ key: CopyKey) -> CopyOutcome {
        switch key {
        case .escape, .character("q"), .control("c"), .control("["): return .exit
        case .enter, .character("y"):
            guard selection != nil else { return .exit }
            return .copy(selectedText)
        case .left, .character("h"): moveTo(cell: cursor.cell - 1)
        case .right, .character("l"): moveTo(cell: cursor.cell + 1)
        case .down, .character("j"): moveRows(1)
        case .up, .character("k"): moveRows(-1)
        case .home, .character("0"): moveTo(cell: 0)
        case .character("^"): moveTo(cell: rows[cursor.row].cells.firstIndex { !$0.isBlank } ?? 0)
        case .end, .character("$"):
            moveTo(cell: rows[cursor.row].lastTextIndex ?? 0)
            goalColumn = .max
        case .character("w"): jump(to: nextWordStart())
        case .character("b"): jump(to: previousWordStart())
        case .character("e"): jump(to: nextWordEnd())
        case .character("g"): jump(to: Position(row: 0, cell: 0))
        case .character("G"): jump(to: Position(row: rows.lastIndex { $0.lastTextIndex != nil } ?? 0, cell: 0))
        case .control("d"): scrollPage(max(1, viewRows / 2))
        case .control("u"): scrollPage(-max(1, viewRows / 2))
        case .control("f"), .pageDown: scrollPage(viewRows)
        case .control("b"), .pageUp: scrollPage(-viewRows)
        case .character("v"), .character(" "): toggle(.characters)
        case .character("V"): toggle(.lines)
        case .control("v"): toggle(.block)
        case .character("o"):
            guard selection != nil else { return .ignored }
            let old = cursor
            jump(to: anchor)
            anchor = old
        case .character("/"): return .askSearch(forward: true)
        case .character("?"): return .askSearch(forward: false)
        case .character("n"): repeatSearch(forward: searchForward)
        case .character("N"): repeatSearch(forward: !searchForward)
        default: return .ignored
        }
        return .changed
    }

    // MARK: - Pointer

    mutating func click(row: Int, column: Int) {
        selection = nil
        point(row: row, column: column)
        anchor = cursor
    }

    mutating func drag(row: Int, column: Int) {
        if selection == nil {
            anchor = cursor
            selection = .characters
        }
        point(row: row, column: column)
    }

    private mutating func point(row: Int, column: Int) {
        let row = min(max(row, 0), rows.count - 1)
        jump(to: Position(row: row, cell: rows[row].index(atColumn: max(0, column))))
    }

    mutating func scroll(by lines: Int) {
        top = min(max(top + lines, 0), maxTop)
        let row = min(max(cursor.row, top), min(top + viewRows, rows.count) - 1)
        if row != cursor.row { moveRows(row - cursor.row) }
    }

    // MARK: - Movement

    private mutating func jump(to position: Position) {
        cursor = position
        goalColumn = column(of: position)
        keepCursorVisible()
    }

    private mutating func moveTo(cell: Int) {
        jump(to: Position(row: cursor.row, cell: min(max(cell, 0), max(0, rows[cursor.row].cells.count - 1))))
    }

    private mutating func moveRows(_ delta: Int) {
        let row = min(max(cursor.row + delta, 0), rows.count - 1)
        let cell = goalColumn == .max ? rows[row].lastTextIndex ?? 0 : rows[row].index(atColumn: goalColumn)
        cursor = Position(row: row, cell: cell)
        keepCursorVisible()
    }

    private mutating func scrollPage(_ delta: Int) {
        top = min(max(top + delta, 0), maxTop)
        moveRows(delta)
    }

    private mutating func keepCursorVisible() {
        if cursor.row < top { top = cursor.row }
        if cursor.row >= top + viewRows { top = cursor.row - viewRows + 1 }
    }

    func column(of position: Position) -> Int {
        let starts = rows[position.row].starts
        return starts.indices.contains(position.cell) ? starts[position.cell] : 0
    }

    private enum WordClass { case blank, word, wide, symbol }

    private func wordClass(_ p: Position) -> WordClass {
        let cells = rows[p.row].cells
        guard cells.indices.contains(p.cell), !cells[p.cell].isBlank, let scalar = cells[p.cell].text.unicodeScalars.first else { return .blank }
        if scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
            return cells[p.cell].width == 2 ? .wide : .word
        }
        return .symbol
    }

    /// `newLine` is true when the step leaves the logical line, which always ends a word.
    private func step(_ p: Position, _ delta: Int) -> (position: Position, newLine: Bool)? {
        let cell = p.cell + delta
        if cell >= 0, cell < rows[p.row].cells.count { return (Position(row: p.row, cell: cell), false) }
        let row = p.row + delta
        guard rows.indices.contains(row) else { return nil }
        let wrapped = rows[min(row, p.row)].wraps
        return (Position(row: row, cell: delta > 0 ? 0 : max(0, rows[row].cells.count - 1)), !wrapped)
    }

    private func nextWordStart() -> Position {
        var p = cursor
        let start = wordClass(p)
        var inWord = start != .blank
        while let next = step(p, 1) {
            p = next.position
            if inWord, !next.newLine, wordClass(p) == start { continue }
            inWord = false
            if wordClass(p) != .blank { return p }
        }
        return p
    }

    private func nextWordEnd() -> Position {
        guard var p = step(cursor, 1)?.position else { return cursor }
        while wordClass(p) == .blank {
            guard let next = step(p, 1) else { return p }
            p = next.position
        }
        while let next = step(p, 1), !next.newLine, wordClass(next.position) == wordClass(p) { p = next.position }
        return p
    }

    private func previousWordStart() -> Position {
        guard var p = step(cursor, -1)?.position else { return cursor }
        while wordClass(p) == .blank {
            guard let next = step(p, -1) else { return p }
            p = next.position
        }
        while let next = step(p, -1), !next.newLine, wordClass(next.position) == wordClass(p) { p = next.position }
        return p
    }

    // MARK: - Selection

    private mutating func toggle(_ kind: Selection) {
        if selection == kind {
            selection = nil
        } else {
            if selection == nil { anchor = cursor }
            selection = kind
        }
    }

    /// Selected cells of a row, or nil. Can be empty for a blank row inside the selection.
    func selectedCells(inRow row: Int) -> Range<Int>? {
        guard let selection else { return nil }
        let (from, to) = (min(anchor, cursor), max(anchor, cursor))
        guard (from.row ... to.row).contains(row) else { return nil }
        let cells = rows[row].cells
        switch selection {
        case .lines:
            return 0 ..< cells.count
        case .characters:
            let lower = row == from.row ? from.cell : 0
            let upper = row == to.row ? min(to.cell + 1, cells.count) : cells.count
            return min(lower, upper) ..< upper
        case .block:
            let left = min(column(of: anchor), column(of: cursor))
            let right = max(lastColumn(of: anchor), lastColumn(of: cursor))
            let hit = cells.indices.filter { rows[row].starts[$0] <= right && rows[row].starts[$0] + cells[$0].width > left }
            guard let first = hit.first, let last = hit.last else { return 0 ..< 0 }
            return first ..< last + 1
        }
    }

    private func lastColumn(of p: Position) -> Int {
        let cells = rows[p.row].cells
        return column(of: p) + (cells.indices.contains(p.cell) ? cells[p.cell].width : 1) - 1
    }

    var selectedText: String {
        guard selection != nil else { return "" }
        var text = ""
        let last = max(anchor, cursor).row
        for row in min(anchor, cursor).row ... last {
            let joins = selection != .block && rows[row].wraps && row < last
            text += rows[row].text(selectedCells(inRow: row) ?? 0 ..< 0, trimmed: !joins)
            if row < last && !joins { text += "\n" }
        }
        return text
    }

    // MARK: - Search

    /// Ignores case unless the query has a capital letter. Returns false when nothing matches.
    mutating func search(_ text: String, forward: Bool) -> Bool {
        query = text
        searchForward = forward
        matches = []
        guard !text.isEmpty else { return false }
        let options: String.CompareOptions = text.contains(where: \.isUppercase) ? [.literal] : [.literal, .caseInsensitive]
        for (r, row) in rows.enumerated() {
            let line = row.cells.map(\.text).joined() as NSString
            var offsets: [Int] = []
            var offset = 0
            for cell in row.cells {
                offsets.append(offset)
                offset += cell.text.utf16.count
            }
            var from = 0
            while from < line.length {
                let hit = line.range(of: text, options: options, range: NSRange(location: from, length: line.length - from))
                guard hit.location != NSNotFound, hit.length > 0 else { break }
                let first = (offsets.firstIndex { $0 > hit.location } ?? offsets.count) - 1
                let end = offsets.firstIndex { $0 >= hit.location + hit.length } ?? offsets.count
                matches.append((r, first ..< end))
                from = hit.location + hit.length
            }
        }
        repeatSearch(forward: forward)
        return !matches.isEmpty
    }

    private mutating func repeatSearch(forward: Bool) {
        let positions = matches.map { Position(row: $0.row, cell: $0.cells.lowerBound) }
        let target = forward
            ? positions.first { $0 > cursor } ?? positions.first
            : positions.last { $0 < cursor } ?? positions.last
        if let target { jump(to: target) }
    }
}
