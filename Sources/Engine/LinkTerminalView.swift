import AppKit
import GhosttyTerminal

/// What the slots do about links and new terminals. All of them do it the same way.
@MainActor
public protocol TerminalLinkDelegate: TerminalSurfaceOpenURLDelegate, TerminalSurfaceHoverLinkDelegate, TerminalSurfaceLifecycleDelegate {
    var terminalView: TerminalView { get }
    var onHoverLinkChange: ((String?) -> Void)? { get }
    /// What a ⌘-click on the link does, or nil if it is not for Nekox to open.
    func linkAction(for link: String) -> (() -> Void)?
    /// The same for a place where Ghostty finds no link, from the top left.
    func linkAction(at point: NSPoint) -> (() -> Void)?
}

public extension TerminalLinkDelegate {
    func linkAction(at _: NSPoint) -> (() -> Void)? { nil }

    func terminalDidRequestOpenURL(_ url: String, kind _: TerminalOpenURLKind) {
        linkAction(for: url)?()
    }

    func terminalDidUpdateHoverLink(_ url: String?) {
        if let view = terminalView as? LinkTerminalView { view.show(url) } else { onHoverLinkChange?(url) }
    }

    func terminalDidAttachSurface(_ surface: TerminalSurface) {
        guard let view = terminalView as? LinkTerminalView else { return }
        view.surface = surface
        view.output?.terminalIsNew()
        view.colorNewTerminal()
    }

    func terminalDidDetachSurface() {}
}

/// A terminal in which ⌘ shows and opens links, also while a program has the mouse.
///
/// Ghostty finds the link under the mouse. While a program has the mouse it looks for one only if Shift is held, so
/// it is told so. The click itself stays here: the program does not get it, and it does not change the selection.
@MainActor
class LinkTerminalView: TerminalView {
    private enum Press {
        /// Stays here. Nil if there is nothing to open any more.
        case link(from: NSPoint, open: (() -> Void)?)
        /// Ghostty has it, so it also has to get the end of it.
        case terminal(at: NSPoint, NSEvent.ModifierFlags, selects: Bool)
    }

    /// The terminal of any kind of pane.
    static func of(_ slot: any SurfaceSlotHandle) -> LinkTerminalView? {
        (slot as? any TerminalLinkDelegate)?.terminalView as? LinkTerminalView
    }

    /// Something that the user has picked, as if they had pasted it. They press Return, or go on typing. False if nobody would get it.
    static func insert(_ text: String, into slot: any SurfaceSlotHandle) -> Bool {
        guard slot.takesInput, let terminal = of(slot), terminal.window != nil else { return false }
        // The picture of a pane that takes its new size may not lie over it, nor may copy mode.
        terminal.onUse?()
        terminal.onAct?()
        guard terminal.holdsPaste?(text) == true || terminal.pasteWithProtection(text: text) else { return false }
        (slot as? AxonTerminalSlot)?.endCopyMode()
        return true
    }

    static var notInserted: String { L10n.s("没有填进去：这个终端现在不接收输入", "Not inserted: this terminal takes no input now") }

    /// Tests have no real mouse.
    static var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
    static var mouseLocation: (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

    /// The link shown under the mouse.
    private(set) var hoverLink: String?
    /// While Ghostty looks again it says "none" first, and nobody has to see that.
    private var isLooking = false
    private var found: String?
    /// Whether Ghostty believes that Shift is held.
    private var hasLentShift = false
    private var press: Press?
    /// Comes after every press, also after one whose end went elsewhere.
    var onMouseUp: (() -> Void)?

    /// Whether the left button went down here and is not up yet.
    var isMouseDown: Bool { press != nil && Self.pressedMouseButtons() & 1 != 0 }

    /// Whether the user is selecting text.
    var isSelecting: Bool {
        if case .terminal(_, _, selects: true) = press { isMouseDown } else { false }
    }

    private static func isCommandAlone(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }

    /// The user does something with what the pane shows, so that has to be what is really there.
    var onUse: (() -> Void)?
    /// The user has a hand on this terminal: a key, the input method, a paste, a drop, the wheel or a button of the mouse. The left one
    /// is told by `onMouseUp`. Nothing that the terminal writes by itself comes here.
    var onAct: (() -> Void)?
    /// Takes a paste while the shell does not read yet. Ghostty does not know then whether it can tell a paste from keys.
    var holdsPaste: ((String) -> Bool)?

    private func takesPaste(from pasteboard: NSPasteboard) -> Bool {
        guard let holdsPaste, !pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
              let text = pasteboard.string(forType: .string) else { return false }
        return holdsPaste(text)
    }

    override func paste(_ sender: Any?) {
        onAct?()
        if !takesPaste(from: .general) { super.paste(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self, Self.isCommandAlone(event),
           event.charactersIgnoringModifiers?.lowercased() == "v", takesPaste(from: .general) {
            onAct?()
            return true
        }
        // Undo and Redo in the menu would keep these from the program, also while there is nothing to undo.
        if event.type == .keyDown, window?.firstResponder === self, event.charactersIgnoringModifiers?.lowercased() == "z",
           [.command, [.command, .shift]].contains(event.modifierFlags.intersection([.command, .shift, .option, .control])) {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onAct?()
        return takesPaste(from: sender.draggingPasteboard) || super.performDragOperation(sender)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        onUse?()
        onAct?()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    /// Also without a key, as with dictation.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        onAct?()
        super.insertText(string, replacementRange: replacementRange)
    }

    /// Where the candidates of the input method are shown. The cursor can be in a row that there is no room for, and they stay with what
    /// is seen.
    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let place = super.firstRect(forCharacterRange: range, actualRange: actualRange)
        guard let window, !visibleRect.isEmpty else { return place }
        let seen = window.convertToScreen(convert(visibleRect, to: nil)), width = min(place.width, seen.width), height = min(place.height, seen.height)
        return NSRect(
            x: min(max(place.minX, seen.minX), seen.maxX - width), y: min(max(place.minY, seen.minY), seen.maxY - height), width: width, height: height
        )
    }

    private var lastKey: ContinuousClock.Instant?

    override func keyDown(with event: NSEvent) {
        lastKey = .now
        onAct?()
        super.keyDown(with: event)
    }

    /// Whether a key was pressed since `start`, and something came after it.
    func hasAnswered(since start: ContinuousClock.Instant) -> Bool {
        guard let lastKey, lastKey >= start, let last = output?.lastReceived else { return false }
        return last > lastKey
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if hoverLink != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    fileprivate func show(_ link: String?) {
        if isLooking {
            found = link
            return
        }
        guard link != hoverLink else { return }
        hoverLink = link
        window?.invalidateCursorRects(for: self)
        (delegate as? any TerminalLinkDelegate)?.onHoverLinkChange?(link)
    }

    // MARK: Looking for links

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
        window.flatMap {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: $0.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
            )
        }
    }

    /// Ghostty does not look again as long as the mouse stays where it is, so it leaves and comes back.
    private func look(at point: NSPoint, _ flags: NSEvent.ModifierFlags, lendsShift: Bool = true) {
        isLooking = true
        found = nil
        let isLent = lendsShift && isMouseCaptured && flags.intersection([.command, .shift, .option, .control]) == .command
        // The program hears of the move first, as it is. After that Ghostty has nothing new to tell it.
        for flags in isLent ? [flags, flags.union(.shift)] : [flags] {
            sendMousePos(x: -1, y: -1, modifiers: TerminalInputModifiers(from: flags))
            if let event = mouseEvent(.mouseMoved, at: point, flags) { super.mouseMoved(with: event) }
        }
        hasLentShift = isLent
        isLooking = false
        show(found)
    }

    /// What comes next is for the program, and it does not know of the Shift. Ghostty also does not take back a link by itself then.
    /// Returns whether there was anything to take back.
    @discardableResult
    private func takeShiftBack(for event: NSEvent) -> Bool {
        guard hasLentShift || (hoverLink != nil && isMouseCaptured) else { return false }
        look(at: event.locationInWindow, event.modifierFlags, lendsShift: false)
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        // Drags come through here too, and those are for the program.
        guard event.type == .mouseMoved else { return super.mouseMoved(with: event) }
        // The button is up, and nobody said so.
        if press != nil, !isMouseDown { endPress() }
        if isMouseCaptured, Self.isCommandAlone(event) {
            look(at: event.locationInWindow, event.modifierFlags)
        } else if !takeShiftBack(for: event) {
            super.mouseMoved(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        // Ghostty has the keys as they are now.
        hasLentShift = false
        guard let window, Self.isCommandAlone(event), isMouseCaptured, !isMouseDown else { return }
        let point = Self.mouseLocation(window)
        // The list, another pane or a card can be there by now.
        guard let hit = window.contentView?.superview?.hitTest(point), hit.isDescendant(of: self) else { return }
        look(at: point, event.modifierFlags)
    }

    override func scrollWheel(with event: NSEvent) {
        // Not for what is left of a movement from before.
        if event.momentumPhase.isEmpty {
            onUse?()
            // Fingers that only rest there move nothing.
            if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { onAct?() }
        }
        takeShiftBack(for: event)
        super.scrollWheel(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onUse?()
        onAct?()
        takeShiftBack(for: event)
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        onAct?()
        takeShiftBack(for: event)
        super.otherMouseDown(with: event)
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        onUse?()
        endPress()
        let point = event.locationInWindow
        if Self.isCommandAlone(event) {
            look(at: point, event.modifierFlags)
            let place = convert(point, from: nil)
            let slot = delegate as? any TerminalLinkDelegate
            let open = if let hoverLink { slot?.linkAction(for: hoverLink) } else { slot?.linkAction(at: NSPoint(x: place.x, y: isFlipped ? place.y : bounds.height - place.y)) }
            if let open {
                window?.makeFirstResponder(self)
                press = .link(from: point, open: event.clickCount == 1 ? open : nil)
                return
            }
        }
        // With a link under the mouse Ghostty would keep the release from the program.
        takeShiftBack(for: event)
        press = .terminal(at: point, event.modifierFlags, selects: !isMouseCaptured || event.modifierFlags.contains(.shift))
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard case let .terminal(_, flags, selects) = press else { return }
        press = .terminal(at: event.locationInWindow, flags, selects: selects)
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let ended = press
        press = nil
        switch ended {
        case let .link(start, open):
            let end = event.locationInWindow
            if Self.isCommandAlone(event), hypot(end.x - start.x, end.y - start.y) < 5 { open?() }
        case .terminal:
            super.mouseUp(with: event)
        case nil:
            // It ended before, when the terminal lost the keyboard.
            return
        }
        onMouseUp?()
    }

    /// Without this the program, or the selection, would wait for a release that goes elsewhere.
    private func endPress() {
        guard let ended = press else { return }
        press = nil
        if case let .terminal(point, flags, _) = ended, let event = mouseEvent(.leftMouseUp, at: point, flags) { super.mouseUp(with: event) }
        onMouseUp?()
    }

    // MARK: Colours

    /// Those of its tab. Nil: Ghostty gives it the colours of all terminals.
    private(set) var ownPalette: NekoxThemePalette? {
        didSet { output?.shade?.isDark = ownPalette?.isDark }
    }
    /// What Ghostty has been told.
    private var applied: (palette: NekoxThemePalette, base: String)?

    private var isDark: Bool? { ownPalette?.isDark ?? controller.flatMap { TerminalColors.shade(of: $0).isDark } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The package has told the controller.
        if let controller { TerminalColors.shade(of: controller) }
    }

    /// A change for all terminals takes the own colours away, so this has to be called after each one.
    func setColors(_ palette: NekoxThemePalette, isOwn: Bool) {
        guard isOwn || ownPalette != nil else { return }
        ownPalette = palette
        color()
        guard !isOwn else { return }
        ownPalette = nil
        applied = nil
        appearance = nil
    }

    fileprivate func colorNewTerminal() {
        applied = nil
        color()
    }

    private func color() {
        guard let ownPalette, let base = controller?.renderedConfig, let surface else { return }
        if let applied, applied == (ownPalette, base) { return }
        guard TerminalColors.set(ownPalette, over: base, on: surface) else { return }
        applied = (ownPalette, base)
        // The package tells Ghostty light or dark by this, and would take back what was set.
        appearance = NSAppearance(named: ownPalette.isDark ? .darkAqua : .aqua)
    }

    // MARK: Getting and losing the keyboard or the window

    /// What the program writes goes through here. The cursor is there only while the user is.
    var output: TerminalOutput? {
        didSet {
            output?.showCursor(showsCursor)
            output?.isDark = { [weak self] in self?.isDark }
            output?.shade = Shade(ownPalette?.isDark, else: controller.map { TerminalColors.shade(of: $0) })
            onNewOutput?()
        }
    }

    /// `output` is another one.
    var onNewOutput: (() -> Void)?

    /// Where its text is.
    fileprivate(set) weak var surface: TerminalSurface?

    private(set) var showsCursor = false

    /// Also when a card comes or goes: the terminal below can keep the keyboard focus.
    func updateCursor() { showCursor(ifFocused: isFocused) }

    private func showCursor(ifFocused isFocused: Bool) {
        showsCursor = isFocused && window?.isKeyWindow == true && !NekoxClipboardConfirmation.isCovered(self)
        output?.showCursor(showsCursor)
    }

    @objc private func windowBecameKey(_: Notification) { updateCursor() }

    override func becomeFirstResponder() -> Bool {
        let isFocused = super.becomeFirstResponder()
        // The window does not know it yet.
        showCursor(ifFocused: isFocused)
        return isFocused
    }

    private var isFocused: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

    override func resignFirstResponder() -> Bool {
        if window?.isKeyWindow == true { NekoxClipboardConfirmation.didLeave(self) }
        endPress()
        showCursor(ifFocused: false)
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window, newWindow !== window {
            if window.isKeyWindow, isFocused { NekoxClipboardConfirmation.didLeave(self) }
            endPress()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        // This takes away all observers of the window that the view has, so ours come after it.
        super.viewDidMoveToWindow()
        if let controller { TerminalColors.shade(of: controller) }
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        updateCursor()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(leave), name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(leave), name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func leave(_ notification: Notification) {
        if notification.name == NSWindow.didResignKeyNotification, isFocused { NekoxClipboardConfirmation.didLeave(self) }
        endPress()
        updateCursor()
        // ⌘ goes up elsewhere.
        if hoverLink != nil || hasLentShift {
            sendMousePos(x: -1, y: -1)
            hasLentShift = false
            show(nil)
        }
    }
}
