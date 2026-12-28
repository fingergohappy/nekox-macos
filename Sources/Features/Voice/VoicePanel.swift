import AppKit
import Observation
import SwiftUI

final class VoicePanelWindow: NSPanel {
    /// Only for typing, and for an action that waits for the user. Otherwise the keyboard stays with the app in front.
    var takesKeyboard = false
    var onReturn: () -> Void = {}
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { takesKeyboard }

    /// Comes here if there is no field. A key that is still down from writing does not count.
    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}": if !event.isARepeat { onReturn() }
        case "\u{1B}": onEscape()
        default: super.keyDown(with: event)
        }
    }

    /// The menu with these belongs to the app in front, which can be another one.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard let action = Self.editing(event) else { return false }
        return firstResponder?.tryToPerform(action, with: self) ?? false
    }

    static func editing(_ event: NSEvent) -> Selector? {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return nil }
        return switch event.charactersIgnoringModifiers?.lowercased() {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSResponder.selectAll(_:))
        default: nil
        }
    }
}

private final class VoiceHostingView: NSHostingView<AnyView> {
    /// The first click counts, as the panel is never in front.
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

/// The bar at the bottom of the screen, above all apps and in every space.
@MainActor
final class VoicePanel: NSObject, NSWindowDelegate {
    @MainActor
    @Observable
    fileprivate final class Model {
        var draft = ""
        var focusRequest = 0
    }

    private struct Content: View {
        let controller: VoiceController
        let theme: ThemeRegistry
        @Bindable var model: Model
        let isGuarded: () -> Bool
        let onRetry: () -> Void
        let onEnd: () -> Void
        let onSize: (CGSize) -> Void

        var body: some View {
            VoiceBar(
                controller: controller, palette: theme.activePalette, draft: $model.draft, focusRequest: model.focusRequest,
                isGuarded: isGuarded(),
                onRetry: onRetry, onEnd: onEnd, onSize: onSize
            )
        }
    }

    private static let positionKey = "voice.panel.position"

    let window = VoicePanelWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let model = Model()
    private let controller: VoiceController
    private let defaults: UserDefaults
    private var makeContent: () -> NSView = { NSView() }
    private var size = CGSize.zero
    private var isPlacing = false
    private var takesText = false
    /// The window of this app that had the keyboard last.
    private weak var earlierKeyWindow: NSWindow?
    private var resignObserver: (any NSObjectProtocol)?
    /// The middle of the lower edge. It stays where it is while the bar grows.
    private var anchor = NSPoint.zero
    private(set) var isShown = false
    var content: NSView? { window.contentView }
    /// The screen without menu bar and Dock.
    var screens: () -> (all: [NSRect], current: NSRect)? = {
        let current = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        return current.map { (NSScreen.screens.map(\.visibleFrame), $0.visibleFrame) }
    }

    /// `isGuarded`: agents may click on this Mac.
    init(
        controller: VoiceController, theme: ThemeRegistry, defaults: UserDefaults = .standard, isGuarded: @escaping () -> Bool = { false },
        onRetry: @escaping () -> Void, onEnd: @escaping () -> Void
    ) {
        self.controller = controller
        self.defaults = defaults
        super.init()
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.title = L10n.s("语音", "Voice")
        window.delegate = self
        window.onReturn = { [weak controller] in
            if let tools = controller?.tools, let action = tools.action { tools.confirm(action.id) }
        }
        window.onEscape = { [weak controller] in controller?.tools.callOff() }
        makeContent = { [weak self, model] in
            VoiceHostingView(rootView: AnyView(Content(
                controller: controller, theme: theme, model: model, isGuarded: isGuarded, onRetry: onRetry, onEnd: onEnd,
                onSize: { self?.resize($0) }
            )))
        }
    }

    func show() {
        guard !isShown, let screens = screens() else { return }
        isShown = true
        let saved = (defaults.array(forKey: Self.positionKey) as? [Double]).flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil }
        anchor = Self.anchor(saved: saved, screens: screens.all, current: screens.current)
        let content = makeContent()
        window.contentView = content
        size = .zero
        resize(content.fittingSize)
        window.orderFrontRegardless()
        earlierKeyWindow = NSApp.keyWindow
        // Also when the user clicks into the field.
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { [weak self] note in
            let resigned = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let resigned, resigned !== self.window else { return }
                self.earlierKeyWindow = resigned
            }
        }
    }

    /// The views go as well, so there is nothing left that could be drawn.
    func hide() {
        guard isShown else { return }
        isShown = false
        leaveScreen()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        window.contentView = nil
        model.draft = ""
        model.focusRequest = 0
    }

    /// Whether the user can click into the field, or confirm what is held. It never takes the keyboard by itself for that: a
    /// Return that is meant for another app must not confirm anything.
    func setTakesKeyboard(text takesText: Bool, held isHeld: Bool) {
        let hadText = self.takesText
        self.takesText = takesText
        window.takesKeyboard = takesText || isHeld
        guard window.isKeyWindow else { return }
        if takesText, !hadText { return focusField() }
        guard !window.takesKeyboard else { return }
        leaveScreen()
        window.orderFrontRegardless()
    }

    /// Puts the cursor into the field.
    func focusField() {
        guard isShown, takesText else { return }
        window.makeKey()
        model.focusRequest += 1
    }

    /// The app in front never stopped being that, and has the keyboard again once this is gone. In this app it goes back to
    /// the window that had it.
    private func leaveScreen() {
        let hadKeyboard = window.isKeyWindow
        window.orderOut(nil)
        if hadKeyboard, NSApp.isActive { Self.heir(of: earlierKeyWindow, main: NSApp.mainWindow)?.makeKey() }
    }

    static func heir(of earlier: NSWindow?, main: NSWindow?) -> NSWindow? {
        if let earlier, earlier.isVisible, earlier.canBecomeKey { return earlier }
        return main
    }

    // MARK: - Place

    /// Where the user has put it, as long as there is a screen.
    static func anchor(saved: NSPoint?, screens: [NSRect], current: NSRect) -> NSPoint {
        if let saved, screens.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(saved) }) { return saved }
        return NSPoint(x: current.midX, y: current.minY + 28)
    }

    static func frame(size: CGSize, anchor: NSPoint, screen: NSRect?) -> NSRect {
        var frame = NSRect(x: (anchor.x - size.width / 2).rounded(), y: anchor.y.rounded(), width: size.width.rounded(.up), height: size.height.rounded(.up))
        if let screen {
            frame.origin.x = min(max(frame.minX, screen.minX), max(screen.minX, screen.maxX - frame.width))
            frame.origin.y = min(max(frame.minY, screen.minY), max(screen.minY, screen.maxY - frame.height))
        }
        return frame
    }

    private func resize(_ size: CGSize) {
        guard size != self.size else { return }
        self.size = size
        place()
    }

    private func place() {
        guard isShown, size.width > 0 else { return }
        isPlacing = true
        let screen = screens()?.all.first { $0.insetBy(dx: -1, dy: -1).contains(anchor) }
        window.setFrame(Self.frame(size: size, anchor: anchor, screen: screen), display: true)
        window.invalidateShadow()
        isPlacing = false
    }

    func windowDidMove(_: Notification) {
        guard isShown, !isPlacing, window.frame.width > 1 else { return }
        anchor = NSPoint(x: window.frame.midX, y: window.frame.minY)
        defaults.set([anchor.x, anchor.y], forKey: Self.positionKey)
    }
}
