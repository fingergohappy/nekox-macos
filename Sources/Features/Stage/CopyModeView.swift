import AppKit
import Carbon.HIToolbox

/// Frozen copy of a pane's history that is drawn over the terminal and moved through by keyboard.
final class CopyModeView: NSView, NSTextFieldDelegate {
    private(set) var state: CopyModeState
    private let cell: NSSize
    /// Read on every use, so that copy mode follows theme changes.
    private let currentPalette: @MainActor () -> NekoxThemePalette
    private var palette: NekoxThemePalette { currentPalette() }
    private let padding: NSPoint
    /// Regular, bold, italic, bold italic.
    private let fonts: [NSFont]
    /// Space added after every character so that text stays on the grid. All fonts have the same advance.
    private let kern: CGFloat
    private let searchField = NSTextField()
    private var searchForward = true
    private var message: String?
    private var scrollRemainder: CGFloat = 0
    private let inputMethod: InputMethodSwitch
    private var takesKeys = false

    /// Gets the copied text, or nil when the user left without copying.
    var onFinish: ((String?) -> Void)?

    init(frame: NSRect, rows: [CopyRow], screenRows: Int, cell: NSSize, padding: NSPoint, inputSources: InputSources = .system, palette: @escaping @MainActor () -> NekoxThemePalette) {
        self.cell = cell
        self.padding = padding
        inputMethod = InputMethodSwitch(sources: inputSources)
        currentPalette = palette
        // The terminal can be zoomed, so take the font size from the cell width.
        let base = TerminalFont.faces(ofSize: 100)[0]
        let advance = ("0" as NSString).size(withAttributes: [.font: base]).width / 100
        let size = max(6, (cell.width / advance * 2).rounded() / 2)
        fonts = TerminalFont.faces(ofSize: size)
        kern = cell.width - ("0" as NSString).size(withAttributes: [.font: fonts[0]]).width
        state = CopyModeState(rows: rows, screenRows: screenRows, viewRows: Self.rowCount(height: frame.height, cell: cell, padding: padding))
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        setAccessibilityLabel(L10n.s("复制模式", "Copy mode"))

        searchField.isHidden = true
        searchField.font = fonts[0]
        searchField.delegate = self
        searchField.focusRingType = .none
        addSubview(searchField)
        refreshTheme()
    }

    func refreshTheme() {
        searchField.textColor = palette.textPrimary.nsColor
        searchField.backgroundColor = palette.bgElevated.nsColor
        needsDisplay = true
    }

    // The theme may have changed while another tab was shown.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTheme()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            guard let window else { continue }
            NotificationCenter.default.addObserver(self, selector: #selector(updateInputMethod), name: name, object: window)
        }
        if window == nil { takesKeys = false }
        updateInputMethod()
    }

    override func becomeFirstResponder() -> Bool {
        takesKeys = true
        updateInputMethod()
        return true
    }

    /// Also when the search field takes over: what the user looks for may be Chinese.
    override func resignFirstResponder() -> Bool {
        takesKeys = false
        updateInputMethod()
        return true
    }

    @objc private func updateInputMethod() {
        inputMethod.update(takesCommands: takesKeys && window?.isKeyWindow == true)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private static func rowCount(height: CGFloat, cell: NSSize, padding: NSPoint) -> Int {
        max(1, Int((height - padding.y * 2) / cell.height + 0.001))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        state.setViewRows(Self.rowCount(height: newSize.height, cell: cell, padding: padding))
        layoutSearchField()
        needsDisplay = true
    }

    /// Goes to the search field while a search is open, without disturbing one that is being typed.
    func takeFocus() {
        guard let window else { return }
        if searchField.isHidden {
            if window.firstResponder !== self { window.makeFirstResponder(self) }
        } else if searchField.currentEditor() == nil || window.firstResponder !== searchField.currentEditor() {
            window.makeFirstResponder(searchField)
        }
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        guard let key = Self.key(for: event) else {
            super.keyDown(with: event)
            return
        }
        perform(key)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if window?.firstResponder === self, mods == [.command], Int(event.keyCode) == kVK_ANSI_C {
            if state.selection != nil { perform(.character("y")) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func key(for event: NSEvent) -> CopyKey? {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        switch Int(event.keyCode) {
        case kVK_LeftArrow where mods.isEmpty: return .left
        case kVK_RightArrow where mods.isEmpty: return .right
        case kVK_UpArrow where mods.isEmpty: return .up
        case kVK_DownArrow where mods.isEmpty: return .down
        case kVK_PageUp: return .pageUp
        case kVK_PageDown: return .pageDown
        case kVK_Home: return .home
        case kVK_End: return .end
        case kVK_Return, kVK_ANSI_KeypadEnter: return .enter
        case kVK_Escape: return .escape
        default: break
        }
        guard var character = event.charactersIgnoringModifiers?.first else { return nil }
        // With a Chinese input method the key of "$" gives "¥", and that of "?" gives "？".
        if !character.isASCII {
            switch (Int(event.keyCode), event.modifierFlags.contains(.shift)) {
            case (kVK_ANSI_4, true): character = "$"
            case (kVK_ANSI_6, true): character = "^"
            case (kVK_ANSI_Slash, true): character = "?"
            case (kVK_ANSI_Slash, false): character = "/"
            case (kVK_ANSI_LeftBracket, false): character = "["
            default: break
            }
        }
        if mods == [.control] { return .control(Character(character.lowercased())) }
        return mods.isEmpty ? .character(character) : nil
    }

    func perform(_ key: CopyKey) {
        message = nil
        switch state.handle(key) {
        case .ignored: break
        case .changed: break
        case let .askSearch(forward): openSearch(forward: forward)
        case let .copy(text): onFinish?(text)
        case .exit: onFinish?(nil)
        }
        needsDisplay = true
    }

    // MARK: - Search field

    private func openSearch(forward: Bool) {
        searchForward = forward
        searchField.stringValue = ""
        searchField.placeholderString = forward ? L10n.s("向下搜索", "Search down") : L10n.s("向上搜索", "Search up")
        searchField.isHidden = false
        layoutSearchField()
        window?.makeFirstResponder(searchField)
    }

    private func layoutSearchField() {
        let height = ceil(cell.height) + 8
        searchField.frame = NSRect(x: padding.x, y: bounds.height - height - 6, width: max(80, min(420, bounds.width - padding.x * 2)), height: height)
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): finishSearch(searchField.stringValue)
        case #selector(NSResponder.cancelOperation(_:)): finishSearch(nil)
        default: return false
        }
        return true
    }

    func finishSearch(_ query: String?) {
        searchField.isHidden = true
        takeFocus()
        if let query, !query.isEmpty, !state.search(query, forward: searchForward) {
            message = L10n.s("没找到：", "Not found: ") + query
        }
        needsDisplay = true
    }

    // MARK: - Pointer

    private func gridPoint(_ event: NSEvent) -> (row: Int, column: Int) {
        let p = convert(event.locationInWindow, from: nil)
        return (state.top + Int(floor((p.y - padding.y) / cell.height)), Int(floor((p.x - padding.x) / cell.width)))
    }

    override func mouseDown(with event: NSEvent) {
        if !searchField.isHidden { finishSearch(nil) }
        takeFocus()
        let p = gridPoint(event)
        state.click(row: p.row, column: p.column)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = gridPoint(event)
        state.drag(row: p.row, column: p.column)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        scrollRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cell.height : event.scrollingDeltaY * 3
        let lines = Int(scrollRemainder)
        guard lines != 0 else { return }
        scrollRemainder -= CGFloat(lines)
        state.scroll(by: -lines)
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        palette.bgTerminal.nsColor.setFill()
        bounds.fill()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let last = min(state.top + state.viewRows, state.rows.count)
        let hits = Dictionary(grouping: state.matches.filter { (state.top ..< last).contains($0.row) }, by: \.row)
        for row in state.top ..< last {
            draw(row: row, hits: hits[row]?.map(\.cells) ?? [], in: context)
        }
        drawBadge()
    }

    private struct Look: Equatable {
        var foreground: NSColor
        var background: NSColor?
        var style: CopyStyle
    }

    private func look(of item: CopyCell, selected: Bool, hit: Bool, cursor: Bool) -> Look {
        var foreground = color(item.style.foreground) ?? palette.textPrimary.nsColor
        var background = color(item.style.background)
        if item.style.inverse { (foreground, background) = (background ?? palette.bgTerminal.nsColor, foreground) }
        if item.style.dim { foreground = foreground.withAlphaComponent(0.6) }
        if hit { background = palette.stateWaiting.nsColor.withAlphaComponent(0.4) }
        if selected { (foreground, background) = (palette.selectionForeground.nsColor, palette.selectionBackground.nsColor) }
        if cursor { (foreground, background) = (palette.cursorText.nsColor, palette.cursorColor.nsColor) }
        return Look(foreground: foreground, background: background, style: item.style)
    }

    private func draw(row: Int, hits: [Range<Int>], in context: CGContext) {
        let line = state.rows[row]
        let y = padding.y + CGFloat(row - state.top) * cell.height
        let selected = state.selectedCells(inRow: row)
        func rect(_ column: Int, _ width: Int) -> NSRect {
            NSRect(x: padding.x + CGFloat(column) * cell.width, y: y, width: CGFloat(width) * cell.width, height: cell.height)
        }
        if line.cells.isEmpty {
            if row == state.cursor.row {
                palette.cursorColor.nsColor.setFill()
                rect(0, 1).fill()
            } else if selected != nil {
                palette.selectionBackground.nsColor.setFill()
                rect(0, 1).fill()
            }
            return
        }
        // Cells with one look are drawn together. A double-width cell is drawn alone, to stay on its columns.
        var i = 0
        while i < line.cells.count {
            func lookAt(_ n: Int) -> Look {
                look(
                    of: line.cells[n],
                    selected: selected?.contains(n) == true,
                    hit: hits.contains { $0.contains(n) },
                    cursor: row == state.cursor.row && n == state.cursor.cell
                )
            }
            let first = lookAt(i)
            var end = i + 1
            if isPlain(line.cells[i]) {
                while end < line.cells.count, isPlain(line.cells[end]), lookAt(end) == first { end += 1 }
            }
            let width = line.cells[i ..< end].reduce(0) { $0 + $1.width }
            let area = rect(line.starts[i], width)
            if let background = first.background {
                background.setFill()
                area.fill()
            }
            let text = line.cells[i ..< end].map(\.text).joined()
            if !text.allSatisfy({ $0 == " " }) || first.style.underline || first.style.strikethrough {
                draw(text, look: first, in: area, context: context)
            }
            i = end
        }
    }

    private func isPlain(_ item: CopyCell) -> Bool {
        guard item.width == 1, let scalar = item.text.unicodeScalars.first, item.text.unicodeScalars.count == 1 else { return false }
        return scalar.value < 0x7F || (0x2500 ... 0x257F).contains(scalar.value)
    }

    private func draw(_ text: String, look: Look, in area: NSRect, context: CGContext) {
        let font = fonts[(look.style.bold ? 1 : 0) + (look.style.italic ? 2 : 0)]
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: look.foreground, .kern: kern]
        if look.style.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let baseline = area.minY + (cell.height - font.ascender + font.descender) / 2 + font.ascender
        // Smoothing makes strokes bolder than those of the terminal.
        context.saveGState()
        context.setShouldSmoothFonts(false)
        context.textPosition = CGPoint(x: area.minX, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
        if look.style.strikethrough {
            look.foreground.setFill()
            NSRect(x: area.minX, y: baseline - font.xHeight / 2, width: area.width, height: 1).fill()
        }
    }

    private func color(_ value: CopyColor) -> NSColor? {
        switch value {
        case .standard: return nil
        case let .rgb(r, g, b): return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        case let .palette(n) where Int(n) < palette.ansiPalette.count: return palette.ansiPalette[Int(n)].nsColor
        case let .palette(n) where n >= 232:
            return NSColor(srgbRed: CGFloat(8 + (Int(n) - 232) * 10) / 255, green: CGFloat(8 + (Int(n) - 232) * 10) / 255, blue: CGFloat(8 + (Int(n) - 232) * 10) / 255, alpha: 1)
        case let .palette(n):
            let levels: [CGFloat] = [0, 95, 135, 175, 215, 255]
            let cube = max(0, Int(n) - 16)
            return NSColor(srgbRed: levels[cube / 36] / 255, green: levels[cube / 6 % 6] / 255, blue: levels[cube % 6] / 255, alpha: 1)
        }
    }

    private func drawBadge() {
        let position = "\(state.cursor.row + 1)/\(state.rows.count)"
        let text = (message ?? L10n.s("复制模式", "Copy mode")) + "  " + position
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: palette.cursorText.nsColor,
        ])
        let size = label.size()
        let area = NSRect(x: bounds.width - size.width - 26, y: 6, width: size.width + 16, height: size.height + 6)
        palette.cursorColor.nsColor.setFill()
        NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5).fill()
        label.draw(at: NSPoint(x: area.minX + 8, y: area.minY + 3))
    }
}
