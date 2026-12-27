import AppKit
import SwiftUI

/// Shows above all apps what `DesktopControl` has to say: the question whether something is allowed, who is at work, and in
/// which window. None of these takes the keyboard. Their content is in `DesktopViews`.
@MainActor
final class DesktopPanels {
    let question = DesktopPanel(level: 4)
    let note = DesktopPanel(level: 3)
    let outline = DesktopPanel(level: 2)
    private let control: DesktopControl
    private let theme: ThemeRegistry
    /// The part of a screen without menu bar and Dock: that of the window, or the one where the mouse is.
    var place: (_ window: NSRect?) -> NSRect? = { window in
        let point = window.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
    }
    /// Where the window is now, in the coordinates of AppKit. Nil when it is not on the screen.
    var frame: @MainActor (CGWindowID) -> NSRect? = DesktopPanels.frame(of:)
    /// Without it, the note shows only the button.
    var hasStopShortcut: () -> Bool = { true }
    private var shownRequest: DesktopRequest.ID?
    private var shownRun: DesktopRun?
    private var following: Task<Void, Never>?

    init(control: DesktopControl, theme: ThemeRegistry) {
        self.control = control
        self.theme = theme
        // The system draws it outside of the window, where it does not take the clicks for what is below.
        question.hasShadow = true
        note.hasShadow = true
        outline.ignoresMouseEvents = true
        outline.setAccessibilityElement(false)
        control.onChange = { [weak self] in self?.update() }
    }

    func close() {
        control.onChange = nil
        following?.cancel()
        for panel in [question, note, outline] { panel.orderOut(nil) }
    }

    private func update() {
        updateQuestion()
        updateNote()
    }

    private func updateQuestion() {
        guard let request = control.request else {
            shownRequest = nil
            question.orderOut(nil)
            return
        }
        guard shownRequest != request.id, let area = place(nil) else { return }
        shownRequest = request.id
        let size = fill(question, DesktopQuestionView(request: request, palette: theme.activePalette) { [control] isAllowed, origin in
            control.answer(request.id, isAllowed: isAllowed, from: origin)
        })
        show(question, at: NSPoint(x: area.midX - size.width / 2, y: area.maxY - max(80, area.height * 0.2) - size.height), size)
    }

    private func updateNote() {
        guard shownRun != control.shown else { return }
        shownRun = control.shown
        following?.cancel()
        guard let run = control.shown else {
            note.orderOut(nil)
            outline.orderOut(nil)
            return
        }
        guard let area = place(run.windowID.flatMap(frame)) else { return }
        let shortcut = hasStopShortcut() ? DesktopControl.stopShortcut.displayString : nil
        let size = fill(note, DesktopNoteView(run: run, shortcut: shortcut, palette: theme.activePalette) { [control] in control.stop() })
        show(note, at: NSPoint(x: area.midX - size.width / 2, y: area.maxY - 12 - size.height), size)
        follow(run.windowID)
    }

    /// The window belongs to another app, which does not say when it moves.
    private func follow(_ window: CGWindowID?) {
        guard let window else { return outline.orderOut(nil) }
        let width = DesktopOutlineView.lineWidth
        _ = fill(outline, DesktopOutlineView(palette: theme.activePalette))
        following = Task { [weak self] in
            while !Task.isCancelled, let self {
                if let frame = self.frame(window) {
                    let around = frame.insetBy(dx: -width, dy: -width)
                    if self.outline.frame != around { self.outline.setFrame(around, display: true) }
                    if !self.outline.isVisible { self.outline.orderFrontRegardless() }
                } else {
                    self.outline.orderOut(nil)
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    static func frame(of window: CGWindowID) -> NSRect? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]])?.first,
              info[kCGWindowIsOnscreen] as? Bool == true,
              let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return NSRect(origin: DesktopGeometry.appKit(CGPoint(x: frame.minX, y: frame.maxY)), size: frame.size)
    }

    private func fill(_ panel: NSPanel, _ view: some View) -> NSSize {
        let content = DesktopHostingView(rootView: view)
        panel.appearance = theme.preferredNSAppearance
        panel.contentView = content
        return content.fittingSize
    }

    private func show(_ panel: NSPanel, at origin: NSPoint, _ size: NSSize) {
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }
}

/// On every desktop, and above apps in full screen.
final class DesktopPanel: NSPanel {
    init(level: Int) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.level = .init(NSWindow.Level.statusBar.rawValue + level)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The panels are never key, so every click is a first one.
private final class DesktopHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

/// Takes a click together with where it came from. A button would also react to other programs, by way of the accessibility
/// interface, and could not tell.
private struct DesktopClickArea: NSViewRepresentable {
    let label: String
    let action: (DesktopEventOrigin?) -> Void

    func makeNSView(context _: Context) -> DesktopClickView { DesktopClickView() }

    func updateNSView(_ view: DesktopClickView, context _: Context) {
        view.action = action
        view.setAccessibilityLabel(label)
    }
}

final class DesktopClickView: NSView {
    var action: ((DesktopEventOrigin?) -> Void)?
    private var start: DesktopEventOrigin?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    /// It can be found, but not pressed.
    override func accessibilityPerformPress() -> Bool { false }

    override func mouseDown(with event: NSEvent) { start = event.cgEvent.map(DesktopEventOrigin.init) }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        guard let start, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        // Both halves count: a program could add one to that of a person.
        action?(start.isDevice ? event.cgEvent.map(DesktopEventOrigin.init) : start)
    }
}

extension View {
    /// For whatever only a person may press.
    func onDeviceClick(_ label: String, perform action: @escaping (DesktopEventOrigin?) -> Void) -> some View {
        accessibilityHidden(true).overlay(DesktopClickArea(label: label, action: action))
    }
}
