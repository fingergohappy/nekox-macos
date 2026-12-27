import AppKit
import GhosttyTerminal

/// What the slots do about links. All of them show and open links the same way.
@MainActor
public protocol TerminalLinkDelegate: TerminalSurfaceOpenURLDelegate, TerminalSurfaceHoverLinkDelegate {
    var terminalView: TerminalView { get }
    var onHoverLinkChange: ((String?) -> Void)? { get }
    /// What a ⌘-click on the link does, or nil if it is not for Nekox to open.
    func linkAction(for link: String) -> (() -> Void)?
}

public extension TerminalLinkDelegate {
    func terminalDidRequestOpenURL(_ url: String, kind _: TerminalOpenURLKind) {
        linkAction(for: url)?()
    }

    func terminalDidUpdateHoverLink(_ url: String?) {
        (terminalView as? LinkTerminalView)?.hoverLink = url
        onHoverLinkChange?(url)
    }
}

/// A terminal in which ⌘ shows and opens links, also while a program has the mouse.
///
/// Ghostty finds the link under the mouse. While a program has the mouse it looks for one only if Shift is held, so
/// it is told so. The click itself stays here: the program does not get it, and it does not change the selection.
@MainActor
class LinkTerminalView: TerminalView {
    /// The link shown under the mouse.
    fileprivate(set) var hoverLink: String? {
        didSet { if (oldValue == nil) != (hoverLink == nil) { window?.invalidateCursorRects(for: self) } }
    }

    /// Whether the left button went down here and is not up yet.
    private(set) var isMouseDown = false
    /// Where the mouse is, in the window. Nil if it is elsewhere.
    private var mouse: NSPoint?
    /// The click on a link that is going on.
    private var click: (start: NSPoint, open: (() -> Void)?)?

    private static func isCommandAlone(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if hoverLink != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    private func move(to point: NSPoint, _ flags: NSEvent.ModifierFlags) {
        guard let window, let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) else { return }
        super.mouseMoved(with: event)
    }

    /// Ghostty does not look again as long as the mouse stays where it is, so it leaves and comes back.
    private func look(at point: NSPoint, _ flags: NSEvent.ModifierFlags) {
        sendMousePos(x: -1, y: -1, modifiers: TerminalInputModifiers(from: flags))
        move(to: point, flags)
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = event.locationInWindow
        // Drags come through here too, and those are for the program.
        guard event.type == .mouseMoved, isMouseCaptured else { return super.mouseMoved(with: event) }
        if Self.isCommandAlone(event) {
            move(to: event.locationInWindow, event.modifierFlags.union(.shift))
        } else if hoverLink != nil {
            // ⌘ went up while the keyboard was elsewhere. Ghostty does not take the link back by itself.
            look(at: event.locationInWindow, event.modifierFlags)
        } else {
            super.mouseMoved(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        super.mouseExited(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let mouse, Self.isCommandAlone(event), isMouseCaptured, !isMouseDown else { return }
        look(at: mouse, event.modifierFlags.union(.shift))
    }

    override func mouseDown(with event: NSEvent) {
        isMouseDown = true
        click = nil
        mouse = event.locationInWindow
        if Self.isCommandAlone(event) {
            let isCaptured = isMouseCaptured
            look(at: event.locationInWindow, isCaptured ? event.modifierFlags.union(.shift) : event.modifierFlags)
            if let hoverLink, let open = (delegate as? any TerminalLinkDelegate)?.linkAction(for: hoverLink) {
                window?.makeFirstResponder(self)
                click = (event.locationInWindow, event.clickCount == 1 ? open : nil)
                return
            }
            // With a link under the mouse Ghostty would keep the release from the program.
            if isCaptured { look(at: event.locationInWindow, event.modifierFlags) }
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if click == nil { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        isMouseDown = false
        guard let click else { return super.mouseUp(with: event) }
        self.click = nil
        let end = event.locationInWindow
        if hypot(end.x - click.start.x, end.y - click.start.y) < 5 { click.open?() }
    }
}
