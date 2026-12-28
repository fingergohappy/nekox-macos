import AppKit
import os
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
    private var outlined: CGWindowID?
    private(set) var reading = DesktopReading()
    private var following: Task<Void, Never>?

    /// It has just come up.
    var onQuestion: (() -> Void)?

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
        // The question is about the window that it would happen in.
        let window = control.request?.target.windowID ?? control.shown?.windowID
        guard outlined != window else { return }
        outlined = window
        follow(window)
    }

    private func updateQuestion() {
        guard let request = control.request else {
            shownRequest = nil
            question.orderOut(nil)
            return
        }
        guard shownRequest != request.id, let area = place(nil) else { return }
        shownRequest = request.id
        let reading = DesktopReading(isAtEnd: request.sentence.detail?.isEmpty ?? true)
        self.reading = reading
        let size = fill(question, DesktopQuestionView(request: request, reading: reading, palette: theme.activePalette) { [control] isAllowed in
            guard !isAllowed || reading.isAtEnd else { return }
            control.answer(request.id, isAllowed: isAllowed)
        })
        show(question, at: NSPoint(x: area.midX - size.width / 2, y: area.maxY - max(80, area.height * 0.2) - size.height), size)
        onQuestion?()
    }

    private func updateNote() {
        guard shownRun != control.shown else { return }
        shownRun = control.shown
        guard let run = control.shown else { return note.orderOut(nil) }
        guard let area = place(run.windowID.flatMap(frame)) else { return }
        let shortcut = hasStopShortcut() ? DesktopControl.stopShortcut.displayString : nil
        let size = fill(note, DesktopNoteView(run: run, shortcut: shortcut, palette: theme.activePalette) { [control] in control.stop() })
        show(note, at: NSPoint(x: area.midX - size.width / 2, y: area.maxY - 12 - size.height), size)
    }

    /// The window belongs to another app, which does not say when it moves.
    private func follow(_ window: CGWindowID?) {
        following?.cancel()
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

/// Whether the end of a question has been on the screen.
@MainActor
@Observable
final class DesktopReading {
    fileprivate(set) var isAtEnd: Bool

    init(isAtEnd: Bool = true) { self.isAtEnd = isAtEnd }
}

/// The text that the user decides by. It is all there, and one can see that it goes on.
struct DesktopDetail: NSViewRepresentable {
    let text: String
    let reading: DesktopReading
    let palette: NekoxThemePalette
    var maxHeight: CGFloat = 200

    func makeNSView(context _: Context) -> DesktopDetailView {
        DesktopDetailView(text: text, color: palette.textPrimary.nsColor, signs: palette.textSecondary.nsColor, reading: reading)
    }

    func updateNSView(_: DesktopDetailView, context _: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DesktopDetailView, context _: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: min(maxHeight, nsView.height(for: width)))
    }
}

/// Drawn here, so that it is always to be seen. The system also hides it with a trackpad, but not one of another class.
private final class DesktopScroller: NSScroller {
    var color = NSColor.gray

    override func drawKnobSlot(in _: NSRect, highlight _: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        let bar = NSRect(x: knob.midX - 3, y: knob.minY + 2, width: 6, height: max(0, knob.height - 4))
        color.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
    }
}

final class DesktopDetailView: NSScrollView {
    private let reading: DesktopReading
    private let textView = NSTextView(usingTextLayoutManager: false)
    private var measured: (width: CGFloat, height: CGFloat)?

    init(text: String, color: NSColor, signs: NSColor, reading: DesktopReading) {
        self.reading = reading
        super.init(frame: .zero)
        let wrapping = NSMutableParagraphStyle()
        wrapping.lineBreakMode = .byCharWrapping
        let content = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: color, .paragraphStyle: wrapping,
        ])
        for (index, unit) in text.utf16.enumerated() where unit == 0x21B5 || unit == 0x21E5 {
            content.addAttribute(.foregroundColor, value: signs, range: NSRange(location: index, length: 1))
        }
        textView.textStorage?.setAttributedString(content)
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 5, height: 9)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.autoresizingMask = .width
        documentView = textView
        drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        let scroller = DesktopScroller()
        scroller.color = signs.withAlphaComponent(0.7)
        verticalScroller = scroller
        scrollerStyle = .legacy
        autohidesScrollers = false
        hasVerticalScroller = true
        verticalScrollElasticity = .none
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(look), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The system would hide it with a trackpad.
    override var scrollerStyle: NSScroller.Style {
        get { .legacy }
        set { super.scrollerStyle = .legacy }
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    func height(for width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        guard let container = textView.textContainer, let layout = textView.layoutManager else { return 0 }
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        textView.setFrameSize(NSSize(width: width - bar, height: textView.frame.height))
        layout.ensureLayout(for: container)
        let height = (layout.usedRect(for: container).height + 2 * textView.textContainerInset.height).rounded(.up)
        measured = (width, height)
        showBeginning()
        return height
    }

    /// Another size also moves the text.
    override func setFrameSize(_ size: NSSize) {
        let isNew = size != frame.size
        super.setFrameSize(size)
        if isNew { showBeginning() }
    }

    private func showBeginning() {
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }

    override func layout() {
        super.layout()
        look()
    }

    @objc private func look() {
        guard !reading.isAtEnd, window != nil, contentView.bounds.height > 0, let container = textView.textContainer,
              let layout = textView.layoutManager else { return }
        layout.ensureLayout(for: container)
        guard contentView.bounds.maxY >= textView.frame.height - 1 else { return }
        // Not in the middle of a layout, which would miss it.
        DispatchQueue.main.async { [reading] in reading.isAtEnd = true }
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

private struct DesktopClickArea: NSViewRepresentable {
    let label: String
    let action: () -> Void

    func makeNSView(context _: Context) -> DesktopClickView { DesktopClickView() }

    func updateNSView(_ view: DesktopClickView, context _: Context) {
        view.action = action
        view.setAccessibilityLabel(label)
    }
}

/// A button that an agent can't click. One of SwiftUI does not know where the click comes from. The accessibility interface does
/// not say either, but there desktop control keeps agents away from the whole window.
final class DesktopClickView: NSView {
    var action: (() -> Void)?
    private var isPressed = false
    private static let log = Logger(subsystem: "Nekox", category: "desktop")

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return action != nil
    }

    override func mouseDown(with event: NSEvent) { isPressed = isOfUser(event) }

    override func mouseUp(with event: NSEvent) {
        defer { isPressed = false }
        // Both halves count: an agent could add one to that of the user.
        guard isPressed, bounds.contains(convert(event.locationInWindow, from: nil)), isOfUser(event) else { return }
        action?()
    }

    private func isOfUser(_ event: NSEvent) -> Bool {
        let pid = pid_t(truncatingIfNeeded: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0)
        guard DesktopProcess.isAgent(pid) else { return true }
        Self.log.notice("ignored a click from process \(pid)")
        return false
    }
}

extension View {
    /// For whatever no agent may decide.
    func onUserClick(_ label: String, perform action: @escaping () -> Void) -> some View {
        accessibilityHidden(true).overlay(DesktopClickArea(label: label, action: action))
    }
}
