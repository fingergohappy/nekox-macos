import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Borderless windows don't take the keyboard by default.
final class QuickTerminalPanel: NSPanel {
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    /// For what neither the panel nor the terminal took.
    var onOtherKeyEquivalent: ((NSEvent) -> Bool)?

    /// What an overlay in it takes before anyone else.
    var onKeyDown: ((NSEvent) -> Bool)?

    /// Off in tests: even off screen the panel would take what the user types in another app.
    var takesKeyboard = true

    override var canBecomeKey: Bool { takesKeyboard }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyEquivalent?(event) == true || super.performKeyEquivalent(with: event) || onOtherKeyEquivalent?(event) == true
    }
}

private final class QuickTerminalShade: NSView {
    var onClick: (() -> Void)?

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func mouseDown(with _: NSEvent) { onClick?() }
}

struct QuickTerminalHost: Equatable {
    let id: String
    let name: String
    /// Nil for this Mac.
    var remote: HostConfig?

    /// A login shell there. It stays open when there is no connection: otherwise the reason would be gone at once.
    @MainActor
    func launchConfig(controlDir: String) -> PTYProcess.LaunchConfig {
        guard let remote else { return .init() }
        // Without a command it is the login shell of the user there, whichever that is.
        let ssh = ["/usr/bin/ssh", "-t"]
            + ShellRunner.buildSSHControlArgs(controlDir: controlDir, role: .tty, batchMode: false, connectTimeout: 5) + [remote.ssh]
        let command = ssh.map(ShellRunner.shellQuote).joined(separator: " ")
        let note = ShellRunner.shellQuote(L10n.s("和 \(name) 的连接断了，按回车关闭", "No connection to \(name). Press Return to close."))
        return .init(
            executable: "/bin/sh",
            arguments: ["-c", "\(command); code=$?; if [ $code = 255 ]; then printf '\\n%s ' \(note); read -r _; fi; exit $code"]
        )
    }
}

/// A shell that drops down from the top of the screen over any app. It goes on running while it is hidden.
/// Each host has its own, and the one of the host where the user is comes down.
@MainActor
final class QuickTerminalController: NSObject, NSWindowDelegate {
    static let heightRatio: CGFloat = 0.5
    static let footerHeight: CGFloat = 30
    private static let duration = 0.18

    private let makeSlot: (QuickTerminalHost) -> any SurfaceSlotHandle
    private let theme: ThemeRegistry
    var shortcuts: ShortcutRegistry {
        didSet { applyTheme() }
    }
    /// Where the user is.
    var currentHost: () -> QuickTerminalHost = { QuickTerminalHost(id: "", name: "") }

    private(set) var isShown = false
    /// Also while it slides away.
    var isInFront: Bool { shade.isVisible || panel.isVisible }
    /// It covers other windows, or does not any more.
    var onCoverChange: () -> Void = {}
    private var slots: [String: any SurfaceSlotHandle] = [:]
    /// The one it shows, or showed last.
    private(set) var host = QuickTerminalHost(id: "", name: "")
    var slot: (any SurfaceSlotHandle)? { slots[host.id] }
    let panel: QuickTerminalPanel
    let shade: NSPanel
    /// Slides inside the panel, so that nothing shows on a screen above this one.
    private let card = NSView()
    private var footer: NSHostingView<QuickTerminalFooter>?
    private(set) var picker: PickModel?
    private var pickerView: NSView?
    private weak var previousKeyWindow: NSWindow?
    private var slideCount = 0
    /// The screen to use, whole and without menu bar and Dock.
    var place: () -> (frame: NSRect, visibleFrame: NSRect)? = {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        return screen.map { ($0.frame, $0.visibleFrame) }
    }

    /// The terminal area of the main window, on the screen, and whether the user sees it.
    var terminalArea: () -> (frame: NSRect, isVisible: Bool)? = { nil }

    init(theme: ThemeRegistry, shortcuts: ShortcutRegistry, makeSlot: @escaping (QuickTerminalHost) -> any SurfaceSlotHandle) {
        self.theme = theme
        self.shortcuts = shortcuts
        self.makeSlot = makeSlot
        // Without activation, the app in front stays there and gets the keyboard back afterwards.
        panel = QuickTerminalPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        shade = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()

        for window in [shade, panel] {
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.isOpaque = false
            window.hasShadow = false
            window.animationBehavior = .none
        }
        shade.level = .statusBar
        panel.level = NSWindow.Level(NSWindow.Level.statusBar.rawValue + 1)
        shade.backgroundColor = .black.withAlphaComponent(0.45)
        let shadeView = QuickTerminalShade()
        shadeView.onClick = { [weak self] in self?.hide() }
        shade.contentView = shadeView

        panel.backgroundColor = .clear
        panel.title = L10n.s("临时终端", "Quick Terminal")
        panel.delegate = self
        panel.onKeyEquivalent = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        panel.onKeyDown = { [weak self] event in self?.handleKeyInPicker(event) ?? false }
        panel.onOtherKeyEquivalent = { [weak self] event in self?.keepFromMenu(event) ?? false }
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        card.layer?.masksToBounds = true
        card.autoresizingMask = [.width, .height]
        let content = NSView()
        content.addSubview(card)
        panel.contentView = content
    }

    func toggle() {
        isShown ? hide() : show()
    }

    /// The upper part of the screen, below its menu bar. As wide as the terminal area,
    /// and right above it when the user sees that on this screen.
    static func frame(in screen: NSRect, over area: (frame: NSRect, isVisible: Bool)?) -> NSRect {
        let height = (screen.height * heightRatio).rounded()
        let width = min(area?.frame.width ?? screen.width, screen.width)
        var x = (screen.midX - width / 2).rounded()
        if let area, area.isVisible, (screen.minX ..< screen.maxX).contains(area.frame.midX) {
            x = min(max(area.frame.minX, screen.minX), screen.maxX - width)
        }
        return NSRect(x: x, y: screen.maxY - height, width: width, height: height)
    }

    func show() {
        guard !isShown, let screen = place() else { return }
        isShown = true
        if NSApp.keyWindow !== panel { previousKeyWindow = NSApp.keyWindow }
        shade.setFrame(screen.frame, display: false)
        panel.setFrame(Self.frame(in: screen.visibleFrame, over: terminalArea()), display: false)

        let height = panel.frame.height
        card.frame = NSRect(x: 0, y: height, width: panel.frame.width, height: height)
        shade.alphaValue = 0
        attachSlot()
        shade.orderFrontRegardless()
        panel.orderFrontRegardless()
        if panel.takesKeyboard { panel.makeKey() }
        slot?.setVisible(true)
        slot?.focus(in: panel)
        slide(to: 0, shadeAlpha: 1) {}
        onCoverChange()
    }

    /// The window that had the keyboard gets it back, unless the user already went somewhere else.
    func hide(restoringFocus: Bool = true) {
        guard isShown else { return }
        isShown = false
        closePicker()
        // Right away: what the user types next is not for this shell.
        if restoringFocus, NSApp.isActive { previousKeyWindow?.makeKey() }
        slide(to: panel.frame.height, shadeAlpha: 0) { [weak self] in
            self?.shade.orderOut(nil)
            self?.panel.orderOut(nil)
            self?.slot?.setVisible(false)
            self?.onCoverChange()
        }
    }

    func shutdown() {
        isShown = false
        closePicker()
        shade.orderOut(nil)
        panel.orderOut(nil)
        for id in slots.keys { dropSlot(of: id) }
    }

    func applyTheme() {
        for window in [shade, panel] { window.appearance = theme.preferredNSAppearance }
        card.layer?.backgroundColor = theme.activePalette.bgTerminal.nsColor.cgColor
        if footer != nil { refreshFooter() }
        if let picker { show(picker) }
    }

    /// Only the latest slide calls its completion.
    private func slide(to y: CGFloat, shadeAlpha: CGFloat, completion: @escaping @MainActor () -> Void) {
        slideCount += 1
        let count = slideCount
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.animator().setFrameOrigin(NSPoint(x: 0, y: y))
            shade.animator().alphaValue = shadeAlpha
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.slideCount == count { completion() }
            }
        }
    }

    private func attachSlot() {
        let next = currentHost()
        if next.id != host.id {
            // It may still be on its way up.
            slot?.setVisible(false)
            slot?.nsView?.isHidden = true
        }
        host = next
        slot?.nsView?.isHidden = false
        if slot == nil {
            let slot = makeSlot(next)
            slots[next.id] = slot
            slot.onExit = { [weak self] _ in
                guard let self else { return }
                if self.host.id == next.id { self.hide() }
                self.dropSlot(of: next.id)
            }
            if let view = slot.nsView {
                view.frame = NSRect(x: 0, y: Self.footerHeight, width: card.bounds.width, height: card.bounds.height - Self.footerHeight)
                view.autoresizingMask = [.width, .height]
                card.addSubview(view)
            }
            do {
                try slot.start()
            } catch {
                // The next use tries again.
                dropSlot(of: next.id)
            }
        }
        refreshFooter()
        applyTheme()
    }

    private func dropSlot(of hostID: String) {
        let slot = slots.removeValue(forKey: hostID)
        slot?.terminate()
        slot?.nsView?.removeFromSuperview()
    }

    private func refreshFooter() {
        let root = QuickTerminalFooter(
            palette: theme.activePalette,
            host: host.name,
            shortcut: shortcuts.binding(for: .quickTerminal).displayString,
            onHide: { [weak self] in self?.hide() }
        )
        if let footer {
            footer.rootView = root
            return
        }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: card.bounds.width, height: Self.footerHeight)
        host.autoresizingMask = [.width, .maxYMargin]
        card.addSubview(host)
        footer = host
    }

    // MARK: Picking text

    func togglePicker() {
        guard picker == nil else { return performInPicker(.overlayDismiss) }
        guard isShown, let slot, let model = PickModel(slot: slot) else { return }
        picker = model
        model.onDone = { [weak self, weak model] in
            guard let model, self?.picker === model else { return }
            self?.leavePicker()
        }
        model.read()
        show(model)
    }

    private func show(_ model: PickModel) {
        let root = PickView(model: model, palette: theme.activePalette, pane: { nil }, onAction: { [weak self] in self?.performInPicker($0) })
        if let view = pickerView as? NSHostingView<PickView> {
            view.rootView = root
            return
        }
        let view = NSHostingView(rootView: root)
        view.sizingOptions = []
        view.safeAreaRegions = []
        view.frame = NSRect(x: 0, y: Self.footerHeight, width: card.bounds.width, height: card.bounds.height - Self.footerHeight)
        view.autoresizingMask = [.width, .height]
        card.addSubview(view)
        pickerView = view
    }

    private func performInPicker(_ action: FocusAction) {
        if picker?.perform(action) == true { leavePicker() }
    }

    private func leavePicker() {
        closePicker()
        slot?.focus(in: panel)
    }

    private func closePicker() {
        picker?.stop()
        picker = nil
        pickerView?.removeFromSuperview()
        pickerView = nil
    }

    private func handleKeyInPicker(_ event: NSEvent) -> Bool {
        let pressed = KeyShortcut.from(event: event)
        // One without ⌘, ⌥ or ⌃, such as F5, only comes this way.
        if let pressed, pressed == shortcuts.binding(for: .pickText) {
            togglePicker()
            return true
        }
        guard picker != nil else { return false }
        if let action = FocusRouter.matchOverlayAction(KeyEventSnapshot(event: event), kind: .pickText) {
            performInPicker(action)
            return true
        }
        // Those are for the overlay also while the keyboard is not in its field.
        guard let pressed else { return false }
        if [shortcuts.binding(for: .pageUp), shortcuts.binding(for: .pageDown)].contains(pressed) { return true }
        if pressed.command, Int(event.keyCode) == kVK_ANSI_W {
            performInPicker(.overlayDismiss)
            return true
        }
        guard pressed.command, let editor = panel.firstResponder as? NSTextView else { return false }
        switch Int(event.keyCode) {
        case kVK_ANSI_Z: editor.tryToPerform(Selector((event.modifierFlags.contains(.shift) ? "redo:" : "undo:")), with: nil)
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Delete, kVK_ForwardDelete: editor.keyDown(with: event)
        default: return false
        }
        return true
    }

    /// What the panel does itself, before the terminal gets the key.
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        if handleKeyInPicker(event) { return true }
        guard let pressed = KeyShortcut.from(event: event) else { return false }
        if pressed == shortcuts.binding(for: .quickTerminal) {
            hide()
        } else if pressed == shortcuts.binding(for: .pickText) {
            togglePicker()
        } else if pressed == shortcuts.binding(for: .pageUp) {
            slot?.scrollPage(up: true)
        } else if pressed == shortcuts.binding(for: .pageDown) {
            slot?.scrollPage(up: false)
        } else if pressed.modifierFlags == .command, let action = Self.editing[Int(pressed.keyCode)] {
            // Not through the Edit menu, which another app may have in place of ours.
            panel.firstResponder?.tryToPerform(action, with: nil)
        } else if pressed.command, [kVK_ANSI_W, kVK_ANSI_Q].contains(Int(pressed.keyCode)) {
            // Quitting from here would take the main window along.
            hide()
        } else {
            return false
        }
        return true
    }

    private static let editing: [Int: Selector] = [
        kVK_ANSI_C: #selector(NSText.copy(_:)),
        kVK_ANSI_V: #selector(NSText.paste(_:)),
        kVK_ANSI_X: #selector(NSText.cut(_:)),
        kVK_ANSI_A: #selector(NSText.selectAll(_:)),
    ]

    /// The menu belongs to the main window, so no key gets through to it. The shell takes those without ⌘.
    private func keepFromMenu(_ event: NSEvent) -> Bool {
        guard let pressed = KeyShortcut.from(event: event) else { return false }
        if !pressed.command, let view = panel.firstResponder as? NSView, view.isDescendant(of: card) {
            view.keyDown(with: event)
        }
        return true
    }

    func windowDidResignKey(_: Notification) {
        // The question about pasting several lines is a sheet of the panel.
        guard panel.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        hide(restoringFocus: false)
    }
}

struct QuickTerminalFooter: View {
    let palette: NekoxThemePalette
    let host: String
    let shortcut: String
    let onHide: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Text(L10n.s("临时终端", "Quick Terminal"))
                .fontWeight(.semibold)
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Text(host)
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button(action: onHide) {
                Text(shortcut + " " + L10n.s("收起", "Hide"))
                    .fontWeight(.medium)
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(palette.textPrimary.swiftUIColor.opacity(0.08)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bgHeader.swiftUIColor)
        .overlay(alignment: .top) { Rectangle().fill(palette.borderSubtle.swiftUIColor).frame(height: 1) }
    }
}
