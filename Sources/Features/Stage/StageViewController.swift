import AppKit
import Foundation
import QuartzCore
import SwiftUI

private final class WindowDragHeaderContainer: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2, let window {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.performMiniaturize(nil)
            case "None":
                break
            default:
                window.performZoom(nil)
            }
            return
        }
        super.mouseUp(with: event)
    }
}

/// Nothing stays covered for longer, nor keeps its old size, whatever becomes of the one who began. The time starts again with
/// each sign that the size still changes, so it does not run out in the middle of a drag, and no release of the button is needed.
@MainActor
private final class ReflowLimit {
    private var end = ContinuousClock.now

    func extend() { end = .now + .milliseconds(1500) }

    /// The user can also hold the edge of the window without moving it.
    func wait(in window: () -> NSWindow?) async throws {
        while true {
            if window()?.inLiveResize == true { extend() }
            guard end > .now else { return }
            try await Task.sleep(until: end)
        }
    }
}

private final class LoadingOverlayView: NSView {
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private let stack: NSStackView
    private var dismissTask: Task<Void, Never>?

    override init(frame frameRect: NSRect) {
        self.stack = NSStackView(views: [spinner, label])
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.zPosition = 60
        layer?.borderWidth = 0.75

        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.wantsLayer = true
        stack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var visibilityGeneration: UInt64 = 0

    func configure(text: String, palette: NekoxThemePalette, visible: Bool) {
        layer?.backgroundColor = palette.bgTerminal.nsColor.cgColor
        layer?.borderColor = palette.borderSubtle.nsColor.withAlphaComponent(0.65).cgColor
        label.stringValue = text
        label.textColor = palette.textSecondary.nsColor

        if visible {
            let wasDismissing = (dismissTask != nil)
            dismissTask?.cancel()
            dismissTask = nil
            guard isHidden || wasDismissing else { return }
            visibilityGeneration &+= 1
            let gen = visibilityGeneration
            layer?.removeAnimation(forKey: "nekox.loading.fade")
            stack.layer?.removeAnimation(forKey: "nekox.loading.stack")
            stack.layer?.opacity = 1.0
            stack.layer?.transform = CATransform3DIdentity
            alphaValue = 1.0

            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                layer?.opacity = 1.0
                isHidden = false
                spinner.startAnimation(nil)
                return
            }

            let startOpacity: Float = wasDismissing ? (layer?.presentation()?.opacity ?? layer?.opacity ?? 0.0) : 0.0
            layer?.opacity = 1.0
            isHidden = false
            spinner.startAnimation(nil)
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = startOpacity
            fadeIn.toValue = 1.0
            fadeIn.duration = 0.18
            fadeIn.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
            layer?.add(fadeIn, forKey: "nekox.loading.fade")
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
                guard let self, self.visibilityGeneration == gen else { return }
                self.layer?.removeAnimation(forKey: "nekox.loading.fade")
                self.layer?.opacity = 1.0
            }
        } else {
            dismissSmoothly(onRevealStart: nil)
        }
    }

    func hideImmediately() {
        dismissTask?.cancel()
        dismissTask = nil
        visibilityGeneration &+= 1
        layer?.removeAnimation(forKey: "nekox.loading.fade")
        stack.layer?.removeAnimation(forKey: "nekox.loading.stack")
        alphaValue = 1.0
        layer?.opacity = 1.0
        stack.layer?.opacity = 1.0
        stack.layer?.transform = CATransform3DIdentity
        spinner.stopAnimation(nil)
        isHidden = true
    }

    func dismissSmoothly(onRevealStart: (@MainActor () -> Void)? = nil) {
        guard !isHidden else { return }
        guard dismissTask == nil else { return }
        visibilityGeneration &+= 1
        let gen = visibilityGeneration

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hideImmediately()
            onRevealStart?()
            return
        }

        dismissTask = Task { @MainActor [weak self] in
            // Allow Ghostty Metal surface to finish rasterizing the hydrated terminal frame underneath.
            try? await Task.sleep(for: .milliseconds(48))
            guard !Task.isCancelled,
                  let self,
                  self.visibilityGeneration == gen,
                  !self.isHidden
            else { return }
            self.dismissTask = nil

            onRevealStart?()

            let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
            let duration: CFTimeInterval = 0.26

            let currentOpacity = self.layer?.presentation()?.opacity ?? self.layer?.opacity ?? 1.0
            let overlayFade = CABasicAnimation(keyPath: "opacity")
            overlayFade.fromValue = currentOpacity
            overlayFade.toValue = 0.0
            overlayFade.duration = duration
            overlayFade.timingFunction = timing
            overlayFade.fillMode = .forwards
            overlayFade.isRemovedOnCompletion = false
            self.layer?.add(overlayFade, forKey: "nekox.loading.fade")

            if let stackLayer = self.stack.layer {
                let size = self.stack.bounds.size
                let anchor = stackLayer.anchorPoint
                let cx = (0.5 - anchor.x) * size.width
                let cy = (0.5 - anchor.y) * size.height
                var scaled = CATransform3DMakeTranslation(cx, cy, 0)
                scaled = CATransform3DScale(scaled, 0.96, 0.96, 1)
                scaled = CATransform3DTranslate(scaled, -cx, -cy, 0)

                let stackFade = CABasicAnimation(keyPath: "opacity")
                stackFade.fromValue = 1.0
                stackFade.toValue = 0.0

                let stackScale = CABasicAnimation(keyPath: "transform")
                stackScale.fromValue = CATransform3DIdentity
                stackScale.toValue = scaled

                let group = CAAnimationGroup()
                group.animations = [stackFade, stackScale]
                group.duration = duration
                group.timingFunction = timing
                group.fillMode = .forwards
                group.isRemovedOnCompletion = false
                stackLayer.add(group, forKey: "nekox.loading.stack")
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(280)) { [weak self] in
                guard let self, self.visibilityGeneration == gen else { return }
                self.layer?.removeAnimation(forKey: "nekox.loading.fade")
                self.stack.layer?.removeAnimation(forKey: "nekox.loading.stack")
                self.alphaValue = 1.0
                self.layer?.opacity = 1.0
                self.stack.layer?.opacity = 1.0
                self.stack.layer?.transform = CATransform3DIdentity
                self.spinner.stopAnimation(nil)
                self.isHidden = true
            }
        }
    }
}

final class ReconnectingPillView: NSView {
    /// It came or went.
    var onShow: (() -> Void)?
    override var isHidden: Bool { didSet { if isHidden != oldValue { onShow?() } } }
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private(set) var isTurning = false {
        didSet { isTurning ? spinner.startAnimation(nil) : spinner.stopAnimation(nil) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1

        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [spinner, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    private var visibilityGeneration: UInt64 = 0

    /// At once. Only to hide it would leave the spinner turning.
    func hideImmediately() {
        visibilityGeneration &+= 1
        isHidden = true
        alphaValue = 1.0
        isTurning = false
    }

    func configure(palette: NekoxThemePalette, visible: Bool) {
        let accent = palette.stateWaiting.nsColor
        layer?.backgroundColor = palette.bgHeader.nsColor.withAlphaComponent(0.92).cgColor
        layer?.borderColor = accent.withAlphaComponent(0.42).cgColor
        label.textColor = palette.readable(palette.stateWaiting).nsColor
        label.stringValue = L10n.s("正在重连…", "Reconnecting…")
        let targetChanged = (visible && isHidden) || (!visible && !isHidden)
        if !targetChanged {
            return
        }
        visibilityGeneration &+= 1
        let gen = visibilityGeneration
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isHidden = !visible
            alphaValue = 1.0
            isTurning = visible
            return
        }
        if visible {
            alphaValue = 0.0
            isHidden = false
            isTurning = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1.0
            }
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.visibilityGeneration == gen else { return }
                    self.isHidden = true
                    self.alphaValue = 1.0
                    self.isTurning = false
                }
            })
        }
    }
}

extension InlineMarkdown {
    static func attributed(_ text: String, fontSize: CGFloat, color: NSColor, emphasis: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let out = NSMutableAttributedString()
        for run in runs(text) {
            var font = run.style.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: fontSize - 0.5, weight: .regular)
                : NSFont.systemFont(ofSize: fontSize, weight: run.style.contains(.bold) ? .semibold : .regular)
            if run.style.contains(.italic) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                // Chinese system fonts have no italic, so color marks it too.
                .foregroundColor: run.style.isDisjoint(with: [.bold, .italic, .code]) ? color : emphasis,
                .paragraphStyle: paragraph,
            ]
            if run.style.contains(.code) {
                attributes[.backgroundColor] = emphasis.withAlphaComponent(0.08)
            }
            if run.style.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if run.style.contains(.link) {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return out
    }
}

private final class NotificationToastView: NSView {
    /// It came or went.
    var onShow: (() -> Void)?
    override var isHidden: Bool { didSet { if isHidden != oldValue { onShow?() } } }
    private let effectView = NSVisualEffectView()
    private let tintView = NSView()
    private let statusDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let closeButton = NSButton()
    private let actionButton = NSButton()
    private var action: (() -> Void)?
    private var dismissTask: Task<Void, Never>?
    private var animationGeneration: UInt64 = 0
    private var currentEvent: NotificationEvent?
    var onDismissed: (() -> Void)?
    var onClick: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = false
        layer?.zPosition = 70
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        layer?.shadowRadius = 14
        layer?.shadowOpacity = 0.24

        effectView.material = .hudWindow
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.75
        effectView.translatesAutoresizingMaskIntoConstraints = false

        tintView.wantsLayer = true
        tintView.translatesAutoresizingMaskIntoConstraints = false

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.isSelectable = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        bodyLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        bodyLabel.maximumNumberOfLines = 2
        bodyLabel.cell?.truncatesLastVisibleLine = true
        // With .byTruncatingTail the label ignores the two-line limit for styled text.
        bodyLabel.lineBreakMode = .byWordWrapping
        bodyLabel.isSelectable = false
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.bezelStyle = .rounded
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        actionButton.target = self
        actionButton.action = #selector(handleAction)
        actionButton.isHidden = true

        let textStack = NSStackView(views: [titleLabel, bodyLabel, actionButton])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setCustomSpacing(8, after: bodyLabel)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.s("关闭", "Dismiss"))
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        closeButton.target = self
        closeButton.action = #selector(handleClose)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(effectView)
        effectView.addSubview(tintView)
        for view in [statusDot, textStack, closeButton] { effectView.addSubview(view) }

        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),

            tintView.topAnchor.constraint(equalTo: effectView.topAnchor),
            tintView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            tintView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),

            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
            statusDot.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),
            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            statusDot.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 12),
            textStack.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 8),
            textStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -10),
            closeButton.leadingAnchor.constraint(equalTo: textStack.trailingAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -10),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        if bounds.width > 1, bounds.height > 1 {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        }
    }

    func applyTheme(palette: NekoxThemePalette) {
        effectView.layer?.borderColor = palette.textPrimary.nsColor.withAlphaComponent(palette.isDark ? 0.18 : 0.12).cgColor
        tintView.layer?.backgroundColor = palette.bgElevated.nsColor.withAlphaComponent(palette.isDark ? 0.32 : 0.28).cgColor
        titleLabel.textColor = palette.textPrimary.nsColor
        bodyLabel.textColor = palette.textSecondary.nsColor
        if let markdown = currentEvent?.markdown {
            bodyLabel.attributedStringValue = InlineMarkdown.attributed(
                markdown,
                fontSize: 11.5,
                color: palette.textSecondary.nsColor,
                emphasis: palette.textPrimary.nsColor
            )
        }
        closeButton.contentTintColor = palette.textSecondary.nsColor
        if let reason = currentEvent?.reason {
            let dotColor = reason == .waiting ? palette.stateDanger.nsColor : palette.stateDone.nsColor
            statusDot.layer?.backgroundColor = dotColor.cgColor
        }
    }

    func present(event: NotificationEvent, palette: NekoxThemePalette, durationMs: Int = 5500, action: (title: String, run: () -> Void)? = nil) {
        currentEvent = event
        self.action = action?.run
        actionButton.title = action?.title ?? ""
        actionButton.isHidden = action == nil
        titleLabel.stringValue = event.title
        bodyLabel.stringValue = event.body
        applyTheme(palette: palette)

        dismissTask?.cancel()
        animationGeneration &+= 1
        let gen = animationGeneration

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.removeAllAnimations()
            alphaValue = 1.0
            layer?.opacity = 1.0
            layer?.transform = CATransform3DIdentity
            isHidden = false
        } else {
            let wasHidden = isHidden
            isHidden = false
            alphaValue = 1.0
            layer?.opacity = 1.0
            layer?.transform = CATransform3DIdentity
            if wasHidden {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.0
                fade.toValue = 1.0
                fade.duration = 0.20
                fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                layer?.add(fade, forKey: "nekox.toast.opacity")

                let slide = CABasicAnimation(keyPath: "transform.translation.y")
                slide.fromValue = 10.0
                slide.toValue = 0.0
                slide.duration = 0.24
                slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                layer?.add(slide, forKey: "nekox.toast.slide")
            }
        }

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(durationMs))
            guard !Task.isCancelled, let self, self.animationGeneration == gen else { return }
            self.dismiss(animated: true)
        }
    }

    func dismiss(animated: Bool) {
        dismissTask?.cancel()
        dismissTask = nil
        animationGeneration &+= 1
        let gen = animationGeneration

        guard !isHidden else { return }
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.removeAllAnimations()
            isHidden = true
            alphaValue = 1.0
            layer?.opacity = 1.0
            onDismissed?()
            return
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.animationGeneration == gen else { return }
                self.isHidden = true
                self.alphaValue = 1.0
                self.layer?.opacity = 1.0
                self.onDismissed?()
            }
        })
    }

    var titleForTesting: String { titleLabel.stringValue }

    var visibleEvent: NotificationEvent? { isHidden ? nil : currentEvent }

    @objc private func handleClose() {
        dismiss(animated: true)
    }

    override func mouseUp(with event: NSEvent) {
        let pointInSelf = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pointInSelf) else {
            super.mouseUp(with: event)
            return
        }
        let pointInClose = closeButton.convert(event.locationInWindow, from: nil)
        if !closeButton.isHidden, closeButton.bounds.contains(pointInClose) {
            return
        }
        handleCardClick()
    }

    @objc private func handleAction() {
        let action = action
        dismiss(animated: true)
        action?()
    }

    @objc private func handleCardClick() {
        let key = currentEvent?.itemKey ?? ""
        dismiss(animated: true)
        if !key.isEmpty {
            onClick?(key)
        }
    }
}

private final class HoverLinkPillView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 0.5

        label.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    private var visibilityGeneration: UInt64 = 0

    func configure(url: String?, palette: NekoxThemePalette) {
        guard let url, !url.isEmpty else {
            guard !isHidden else { return }
            visibilityGeneration &+= 1
            let gen = visibilityGeneration
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                isHidden = true
                alphaValue = 1.0
                return
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.visibilityGeneration == gen else { return }
                    self.isHidden = true
                    self.alphaValue = 1.0
                }
            })
            return
        }
        label.stringValue = url
        label.textColor = palette.textSecondary.nsColor
        layer?.backgroundColor = palette.bgHeader.nsColor.withAlphaComponent(0.94).cgColor
        layer?.borderColor = palette.borderSubtle.nsColor.cgColor
        if isHidden {
            visibilityGeneration &+= 1
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                isHidden = false
                alphaValue = 1.0
            } else {
                alphaValue = 0.0
                isHidden = false
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    animator().alphaValue = 1.0
                }
            }
        }
    }
}

private final class EmptyStagePlaceholderView: NSView {
    var axonNotice: AxonNotice? { didSet { if axonNotice != oldValue { render() } } }
    var onOpenAxonSettings: (() -> Void)?
    private var palette: NekoxThemePalette?
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyPalette(_ palette: NekoxThemePalette) {
        self.palette = palette
        layer?.backgroundColor = palette.bgTerminal.nsColor.cgColor
        render()
    }

    private func render() {
        guard let palette else { return }
        host.rootView = AnyView(EmptyStageView(axonNotice: axonNotice, palette: palette) { [weak self] in self?.onOpenAxonSettings?() })
    }
}

/// How a split, a zoom, a new place for a divider and the end of a pane are shown. Panes that keep their size show nothing in any case.
enum PaneMotion {
    case none
    /// New panes fade in within 100 ms, and keys work meanwhile. The others change at once.
    case brief

    var seconds: TimeInterval { self == .none ? 0 : 0.1 }
}

@MainActor
public final class StageViewController: NSViewController {
    public let pool: TabSurfacePool
    public let themeRegistry: ThemeRegistry
    /// By slot, for the tabs that have their own theme.
    private var ownPalettes: [UUID: NekoxThemePalette] = [:]
    private var willNoteOpenedItem = false
    /// With nil when the focus leaves the terminal, or goes to a local one.
    var onItemOpened: ((String?) -> Void)?

    public var focusZone: FocusZone = .terminal {
        didSet {
            if oldValue != focusZone {
                // Leaving the terminal: the end of the turn is too late to see what was open in it.
                if oldValue == .terminal {
                    noteOpenedItem()
                    onItemOpened?(nil)
                }
                noteOpenedItemSoon()
                refreshTabBar()
                updateActivePaneStyles()
            }
        }
    }
    public var isZenMode: Bool = false {
        didSet {
            if oldValue != isZenMode {
                refreshTabBar()
            }
        }
    }
    public var attentionCount: Int = 0 {
        didSet {
            if oldValue != attentionCount {
                refreshTabBar()
            }
        }
    }

    public var onFocusSidebar: (() -> Void)?
    public var onFocusTerminal: (() -> Void)?
    public var onOpenSearch: (() -> Void)?
    public var onCycleAppearance: (() -> Void)?
    public var onOpenThemePicker: (() -> Void)?
    public var onActiveTabChanged: ((ManagedTab?) -> Void)?
    /// Before anything of the tab is shown, also when it is the same one with another pane.
    var onTabInFront: (() -> Void)?
    public var onNewTab: (() -> Void)?
    public var onNotificationToastClicked: ((String) -> Void)?

    private let headerContainer = WindowDragHeaderContainer()
    private var tabBarHost: NSHostingView<TabBarView>?
    private let stageHost = NSView()
    private let loadingOverlay = LoadingOverlayView()
    private lazy var loadingOverlayEdges = [
        loadingOverlay.topAnchor.constraint(equalTo: stageHost.topAnchor),
        loadingOverlay.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
        loadingOverlay.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
        loadingOverlay.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
    ]
    private let reconnectingPill = ReconnectingPillView()
    private let notificationToast = NotificationToastView()
    private var queuedToasts: [NotificationEvent] = []
    /// An alert that a short note has covered. The user has seen it, so it is never sent to the system.
    private var coveredToast: NotificationEvent?
    /// On screen, or under a note, but not yet for long enough to be read.
    private var unreadToast: NotificationEvent?
    private var toastReading: Task<Void, Never>?
    var toastReadingTime = Duration.milliseconds(1500)
    /// Asked before each queued toast. When it says no, `onToastsUnseen` gets those that the user has not seen.
    var canUserSeeToasts: () -> Bool = { true }
    var onToastsUnseen: (([NotificationEvent]) -> Void)?
    private let hoverLinkPill = HoverLinkPillView()
    private var imagesPanelHost: PaneImagesPanelHost?
    var paneDocuments: PaneDocumentsModel? {
        didSet { paneDocuments?.onChange = { [weak self] in self?.refreshTabBar() } }
    }
    var onOpenDocuments: (() -> Void)?
    var itemInFocusedSplit: () -> AgentItem? = { nil }
    var sleepShortcut: () -> KeyShortcut = { ShortcutActionID.toggleSleep.defaultBinding }
    var onSleepOrWake: (() -> Void)?
    public var paneImages: PaneImagesModel? {
        didSet {
            paneImages?.visiblePaneKeys = { [weak self] in self?.pool.visibleItemKeys ?? [] }
            paneImages?.onChange = { [weak self] in self?.refreshTabBar() }
        }
    }
    public var onEnlargeImage: (() -> Void)?
    private let emptyPlaceholder = EmptyStagePlaceholderView()
    /// Shown in place of the hint about new terminals.
    var axonNotice: AxonNotice? {
        get { emptyPlaceholder.axonNotice }
        set { emptyPlaceholder.axonNotice = newValue }
    }
    var onOpenAxonSettings: (() -> Void)? {
        get { emptyPlaceholder.onOpenAxonSettings }
        set { emptyPlaceholder.onOpenAxonSettings = newValue }
    }
    private let overlayHostView = OverlayHostView()
    private var overlayHostingView: NSHostingView<AnyView>?
    private var overlayAnimationGeneration: UInt64 = 0

    /// By the slot. The one of a single pane lies in `stageHost`, also while its tab is not open, and the others in `panesView`.
    private var cards: [UUID: PaneCard] = [:]
    private var panesView: SplitPanesView?
    private var fadingOutSplitView: NSView?
    private var transitioningOutView: NSView?
    private var currentActiveStageView: NSView?
    private var transitionGeneration: UInt64 = 0
    private var lastActiveTabIndex: Int?
    private var pendingRevealView: NSView?
    private var pendingRevealPreviousView: NSView?
    private var pendingRevealPreviousWasSplit: Bool = false
    private var pendingRevealDirection: Int = 0
    private var pendingRevealSlotID: UUID?
    private var pendingRevealTask: Task<Void, Never>?
    private var isSettlingPendingReveal: Bool = false
    private var mountedSlotID: UUID?
    private var mountedTabID: UUID?
    private var mountedItemKey: String?
    private var mountedPanes: (root: SplitNode<UUID>, zoomed: UUID?)?
    private var pendingColdEntranceAfterLoading = false
    private var wasLoadingOverlayVisible = false
    private var loadingDelayTask: Task<Void, Never>?
    private var reconnectingDelayTask: Task<Void, Never>?
    private var lastFittedStageSize: CGSize = .zero
    private var currentHoverURL: String?
    private nonisolated(unsafe) var clickMonitor: Any?
    private nonisolated(unsafe) var flagsMonitor: Any?
    private nonisolated(unsafe) var resignActiveObserver: NSObjectProtocol?
    private var isCommandBadgesVisible: Bool = false
    private var commandHoldDelayTask: Task<Void, Never>?
    private var isHoldingStageReflow: Bool = false
    /// Those that have a new size and still show the picture from before it.
    let heldCards = NSHashTable<PaneCard>.weakObjects()
    private var willSettle = false
    var paneMotion = PaneMotion.brief
    private let reflowLimit = ReflowLimit()
    private nonisolated(unsafe) var stageReflowDeadline: Task<Void, Never>?
    private nonisolated(unsafe) var interactiveReflowEndTask: Task<Void, Never>?
    public private(set) var terminalFocusGlowEnabled: Bool = true
    public private(set) var terminalFocusGlowColor: String = NekoxConfig.defaultTerminalFocusGlowColor

    public func applyTerminalGlowConfig(enabled: Bool, color: String) {
        terminalFocusGlowEnabled = enabled
        terminalFocusGlowColor = color
        updateActivePaneStyles()
    }

    private func resolvedTerminalFocusAccent(for palette: NekoxThemePalette) -> NSColor {
        if terminalFocusGlowEnabled {
            return TerminalGlowPreset.resolveThemeColor(for: terminalFocusGlowColor, palette: palette).nsColor
        }
        return palette.borderFocusTerminal.nsColor
    }

    public init(pool: TabSurfacePool, themeRegistry: ThemeRegistry) {
        self.pool = pool
        self.themeRegistry = themeRegistry
        super.init(nibName: nil, bundle: nil)

        pool.onChange = { [weak self] in
            self?.noteOpenedItemSoon()
            self?.refreshUI()
        }
        pool.onTitleChange = { [weak self] in self?.refreshTabBar() }
        pool.onPaneShown = { [weak self] in self?.colorTerminals() }
        pool.onHoverLinkChange = { [weak self] url in
            guard let self else { return }
            self.currentHoverURL = url
            guard self.isViewLoaded else { return }
            self.hoverLinkPill.configure(url: url, palette: self.tabPalette)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        interactiveReflowEndTask?.cancel()
        stageReflowDeadline?.cancel()
    }

    override public func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1022, height: 822))
        root.wantsLayer = true
        self.view = root
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        setupLayout()
        installClickFocusMonitor()
        installCommandHoldMonitor()
        applyTheme()
        refreshUI()
    }

    override public func viewDidLayout() {
        super.viewDidLayout()
        moveLoadingOverlay()
        placeCorner()
        let size = stageHost.bounds.size
        guard size.width > 10, size.height > 10, size != lastFittedStageSize else { return }
        if isHoldingStageReflow || view.window?.inLiveResize == true {
            if !isHoldingStageReflow {
                beginStageReflowTransition()
            }
            return
        }
        if lastFittedStageSize != .zero,
           abs(size.width - lastFittedStageSize.width) >= 6 || abs(size.height - lastFittedStageSize.height) >= 6
        {
            beginInteractiveStageReflow(debounceMs: 90)
            return
        }
        lastFittedStageSize = size
        pool.activeSurfaceSlots().forEach { $0.fitToSize() }
    }

    // MARK: - Public Actions

    @discardableResult
    public func newLocalTab() -> ManagedTab {
        let tab = pool.newLocalTab(activate: true)
        renderActiveTab(focusTerminal: true)
        return tab
    }

    @discardableResult
    public func commitTmuxItem(
        _ item: AgentItem,
        activate: Bool = true,
        focusTerminal: Bool = true
    ) -> ManagedTab {
        let tab = pool.commit(item: item, activate: activate)
        if activate {
            renderActiveTab(focusTerminal: focusTerminal)
        }
        return tab
    }

    @discardableResult
    public func previewTmuxItem(_ item: AgentItem) -> ManagedTab {
        let tab = pool.preview(item: item)
        renderActiveTab(focusTerminal: false)
        return tab
    }

    /// In the pane that was just made for it, if that is in front.
    func show(_ start: AgentStart, in item: AgentItem) {
        guard let tab = pool.activeTab, let slot = pool.activeSlot(for: tab) as? any TmuxSlotHandle, slot.target.key == item.key else { return }
        cards[slot.id]?.show(start, palette: tabPalette)
        updateCorner()
    }

    // MARK: The character in the corner

    /// Nil: there is none.
    struct CornerLook {
        let skin: Skin
        let moves: Bool
    }

    var cornerLook: CornerLook? { didSet { updateCorner() } }
    private(set) var corner: CornerCharacter?

    /// Tests have their own.
    var cornerDefaults = UserDefaults.standard
    /// Who stands for a tab: the one that was started first, whatever pane the user is in.
    private var tabAgents: [UUID: (key: String, provider: AgentProvider, started: Date?, family: ModelFamily?)] = [:]

    func updateCorner() {
        guard let cornerLook else {
            corner?.end()
            corner = nil
            tabAgents = [:]
            return
        }
        guard isViewLoaded else { return }
        let corner = corner ?? CornerCharacter(defaults: cornerDefaults)
        self.corner = corner
        corner.onDrop = { [weak self] in self?.placeCorner() }
        corner.show(
            pool.activeTab.flatMap { cornerAgent(of: $0, skin: cornerLook.skin) }.flatMap { isCatInCorner ? nil : $0 },
            over: pool.activeSurfaceSlots().compactMap { cards[$0.id] }, in: stageHost,
            mayMove: cornerLook.moves && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            isTaken: { [weak self] in self?.isCornerTaken($0) ?? false }
        )
    }

    /// The cat of an agent that sleeps is where the character would be. That does not wait behind it, it goes.
    private var isCatInCorner: Bool {
        let cats = pool.activeSurfaceSlots().compactMap { cards[$0.id] }.filter { $0.isUnderCat && $0.window != nil }
        guard !cats.isEmpty else { return false }
        let place = CornerSpot.read(cornerDefaults).frame(in: stageHost.frame)
        return cats.contains { $0.convert($0.bounds, to: view).intersects(place) }
    }

    /// After the panes, the window or the character have moved.
    private func placeCorner() {
        guard let corner else { return }
        corner.place()
        // It may have to go, or can come back.
        if pool.activeSurfaceSlots().contains(where: { cards[$0.id]?.isUnderCat == true }) { updateCorner() }
    }

    private func cornerAgent(of tab: ManagedTab, skin: Skin) -> CornerCharacter.Agent? {
        let all = pool.items(of: tab).filter(\.provider.isAgent), known = tabAgents[tab.id]
        let covered = Set(pool.activeSurfaceSlots().compactMap { $0 as? AxonTerminalSlot }.filter(\.isUnderCat).map(\.target.key))
        // Whoever sleeps or wakes up has a cat of its own.
        let agents = all.filter { $0.sleep == nil && !covered.contains($0.key) }
        // What is known of it still counts when it is back.
        if agents.isEmpty, !all.isEmpty { return nil }
        let oldest = agents.min { $0.pane.startedAt ?? .distantFuture < $1.pane.startedAt ?? .distantFuture }
        // Nobody takes its place who was started in the same moment, or as long as it is not told when.
        let same = agents.first { $0.key == known?.key }.flatMap { same in
            same.pane.startedAt.flatMap { mine in oldest?.pane.startedAt.map { mine <= $0 } } ?? true ? same : nil
        }
        guard let first = same ?? oldest else {
            tabAgents[tab.id] = nil
            return nil
        }
        var family = ModelFamily(running: first)
        // Its model is not told for a moment. Another agent in the same pane has its own.
        if first.model.isEmpty, let known, known.key == first.key, known.provider == first.provider,
           known.started == nil || first.pane.startedAt == nil || known.started == first.pane.startedAt { family = known.family }
        if known == nil { tabAgents = tabAgents.filter { entry in pool.tabs.contains { $0.id == entry.key } } }
        tabAgents[tab.id] = (first.key, first.provider, first.pane.startedAt ?? (known?.key == first.key ? known?.started : nil), family)
        guard let character = skin.character(for: family) else { return nil }
        return .init(
            tab: tab.id, key: first.key, mood: Skin.Mood(ofAll: agents),
            turns: Dictionary(agents.map { ($0.key, $0.pane.doneRev) }, uniquingKeysWith: max), character: character
        )
    }

    /// Whether something else needs the place of the character. All of that is here. `place` is one of `view`.
    private func isCornerTaken(_ place: NSRect) -> Bool {
        // What the user has opened over the terminals has them all behind it.
        if !overlayHostView.isHidden { return true }
        // Those of the tab before are still seen for a moment.
        let shown = pool.activeSurfaceSlots().compactMap { cards[$0.id] }
        if shown.contains(where: { $0.isTerminalCovered && $0.window != nil && $0.convert($0.bounds, to: view).intersects(place) }) { return true }
        // The pictures, the notices and the word of a lost connection come to the top right.
        let panel = imagesPanelHost.map { $0.convert($0.cardArea, to: view) }
        let notices = [reconnectingPill, notificationToast].filter { !$0.isHidden }.map { $0.convert($0.bounds, to: view) }
        return ([panel].compactMap { $0 } + notices).contains { area in
            // It can still grow, and that always from the corner.
            area.union(NSRect(x: stageHost.frame.maxX - 1, y: stageHost.frame.maxY - 1, width: 1, height: 1)).intersects(place)
        }
    }

    public func activateTab(id: UUID, focusTerminal: Bool = true) {
        pool.activateTab(id: id)
        renderActiveTab(focusTerminal: focusTerminal)
    }

    public func selectTab(at index: Int, focusTerminal: Bool = true) {
        guard index >= 0, index < pool.tabs.count else { return }
        activateTab(id: pool.tabs[index].id, focusTerminal: focusTerminal)
    }

    public func selectPreviousTab() {
        pool.selectPreviousTab()
        renderActiveTab(focusTerminal: focusZone == .terminal)
    }

    public func selectNextTab() {
        pool.selectNextTab()
        renderActiveTab(focusTerminal: focusZone == .terminal)
    }

    public func splitFocused(axis: SplitAxis) {
        guard pool.splitFocusedLocal(axis: axis) != nil else { return }
        renderActiveTab(focusTerminal: true)
    }

    public func closeFocusedPaneOrTab() {
        pool.closeFocusedPaneOrTab()
        renderActiveTab(focusTerminal: focusZone == .terminal)
    }

    public func closeTab(id: UUID) {
        pool.closeTab(id: id)
        renderActiveTab(focusTerminal: focusZone == .terminal)
    }

    public func closeTabs(matchingItemKey key: String) {
        pool.closeTabs(matchingItemKey: key)
        renderActiveTab(focusTerminal: focusZone == .terminal)
        refreshTabBar()
    }

    /// From the top left of the overlay. Nil for a view that is not on the screen.
    func placeInOverlay(of view: NSView) -> CGRect? {
        guard isViewLoaded, view.window != nil, view.window === overlayHostView.window else { return nil }
        let frame = overlayHostView.convert(view.bounds, from: view)
        return overlayHostView.isFlipped ? frame : CGRect(x: frame.minX, y: overlayHostView.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    public func setOverlayView(_ overlay: AnyView?) {
        guard isViewLoaded else { return }
        let wasLeaving = overlayHostView.isLeaving
        overlayHostView.isLeaving = overlay == nil
        guard let overlay else {
            guard !overlayHostView.isHidden else {
                overlayHostingView?.removeFromSuperview()
                overlayHostingView = nil
                return
            }
            overlayAnimationGeneration &+= 1
            let gen = overlayAnimationGeneration
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                overlayHostView.isHidden = true
                overlayHostView.alphaValue = 1.0
                overlayHostingView?.removeFromSuperview()
                overlayHostingView = nil
                return
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                overlayHostView.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.overlayAnimationGeneration == gen else { return }
                    self.overlayHostView.isHidden = true
                    self.overlayHostView.alphaValue = 1.0
                    self.overlayHostingView?.removeFromSuperview()
                    self.overlayHostingView = nil
                }
            })
            return
        }

        let wasHidden = overlayHostView.isHidden
        overlayAnimationGeneration &+= 1
        if wasLeaving {
            // One of the same kind would get the old field, which does not ask for the focus again. What is typed would go to the terminal.
            overlayHostingView?.removeFromSuperview()
            overlayHostingView = nil
            // It would go on fading out.
            overlayHostView.layer?.removeAllAnimations()
        }
        if let hosting = overlayHostingView {
            hosting.rootView = overlay
        } else {
            let hosting = NSHostingView(rootView: overlay)
            hosting.safeAreaRegions = []
            hosting.translatesAutoresizingMaskIntoConstraints = false
            overlayHostView.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.topAnchor.constraint(equalTo: overlayHostView.topAnchor),
                hosting.leadingAnchor.constraint(equalTo: overlayHostView.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: overlayHostView.trailingAnchor),
                hosting.bottomAnchor.constraint(equalTo: overlayHostView.bottomAnchor),
            ])
            overlayHostingView = hosting
        }

        if wasHidden {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                overlayHostView.alphaValue = 1.0
                overlayHostView.isHidden = false
            } else {
                overlayHostView.alphaValue = 0.0
                overlayHostView.isHidden = false
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    overlayHostView.animator().alphaValue = 1.0
                }
            }
        } else {
            overlayHostView.alphaValue = 1.0
        }
    }

    public func focusActiveTerminal() {
        guard let tab = pool.activeTab, let slot = pool.activeSlot(for: tab) else { return }
        slot.fitToSize()
        slot.focus(in: view.window)
        syncSplitSurfaceCursors()
    }

    private func syncSplitSurfaceCursors() {
        let slots = pool.activeSurfaceSlots()
        guard focusZone == .terminal,
              let tab = pool.activeTab,
              let activeSlot = pool.activeSlot(for: tab)
        else {
            for slot in slots {
                if let fr = view.window?.firstResponder as? NSView,
                   let slotView = slot.nsView,
                   fr === slotView || fr.isDescendant(of: slotView)
                {
                    _ = fr.resignFirstResponder()
                } else {
                    _ = slot.nsView?.resignFirstResponder()
                }
            }
            return
        }
        for slot in slots where slot.id != activeSlot.id {
            if let fr = view.window?.firstResponder as? NSView,
               let slotView = slot.nsView,
               fr === slotView || fr.isDescendant(of: slotView)
            {
                _ = fr.resignFirstResponder()
            } else {
                _ = slot.nsView?.resignFirstResponder()
            }
        }
        if let activeView = activeSlot.nsView, let window = view.window, activeView.window === window {
            let isAlreadyFocused: Bool = {
                guard let fr = window.firstResponder as? NSView else { return false }
                return fr === activeView || fr.isDescendant(of: activeView)
            }()
            if !isAlreadyFocused {
                activeSlot.focus(in: window)
            } else if let fr = window.firstResponder as? NSView {
                _ = fr.becomeFirstResponder()
            } else {
                _ = activeView.becomeFirstResponder()
            }
        }
    }

    public func terminateAll() {
        corner?.end()
        loadingDelayTask?.cancel()
        loadingDelayTask = nil
        reconnectingDelayTask?.cancel()
        reconnectingDelayTask = nil
        cancelPendingReveal()
        endToastReading()
        (queuedToasts, coveredToast) = ([], nil)
        notificationToast.dismiss(animated: false)
        transitionGeneration &+= 1
        fadingOutSplitView?.removeFromSuperview()
        fadingOutSplitView = nil
        transitioningOutView = nil
        lastActiveTabIndex = nil
        currentActiveStageView = nil
        pool.terminateAll()
        panesView?.removeFromSuperview()
        panesView = nil
        for card in cards.values {
            card.removeFromSuperview()
        }
        cards.removeAll()
        mountedSlotID = nil
        mountedTabID = nil
        mountedPanes = nil
    }

    public func applyTheme() {
        colorTerminals()
        let palette = themeRegistry.activePalette
        view.layer?.backgroundColor = palette.bgHeader.nsColor.cgColor
        headerContainer.layer?.backgroundColor = palette.bgHeader.nsColor.cgColor
        stageHost.layer?.backgroundColor = NSColor.clear.cgColor
        emptyPlaceholder.applyPalette(palette)
        hoverLinkPill.configure(url: currentHoverURL, palette: tabPalette)
        notificationToast.applyTheme(palette: palette)
        for case let slot as AxonTerminalSlot in pool.activeSurfaceSlots() {
            slot.copyModeView?.refreshTheme()
        }
        updateActivePaneStyles()
        updateLoadingOverlay()
        refreshTabBar()
    }

    /// Shows the events one after another. A newer event replaces a waiting one of the same pane.
    public func queueNotificationToasts(_ events: [NotificationEvent]) {
        guard isViewLoaded else { return }
        for event in events {
            queuedToasts.removeAll { $0.itemKey == event.itemKey }
            queuedToasts.append(event)
            if coveredToast?.itemKey == event.itemKey { coveredToast = nil }
        }
        showNextQueuedToastIfIdle()
    }

    /// Those that the user had no time to read, or never saw. They are the task of somebody else now.
    func takeUnseenToasts() -> [NotificationEvent] {
        let unseen = [unreadToast].compactMap(\.self) + queuedToasts, unread = unreadToast
        queuedToasts = []
        endToastReading()
        if let unread {
            if coveredToast == unread { coveredToast = nil }
            if notificationToast.visibleEvent == unread { notificationToast.dismiss(animated: false) }
        }
        return unseen
    }

    /// The user has seen what they are about.
    func dropToasts(of keys: Set<String>) {
        queuedToasts.removeAll { keys.contains($0.itemKey) }
        if let coveredToast, keys.contains(coveredToast.itemKey) { self.coveredToast = nil }
        if let unreadToast, keys.contains(unreadToast.itemKey) { endToastReading() }
    }

    private func endToastReading() {
        toastReading?.cancel()
        toastReading = nil
        unreadToast = nil
    }

    private func startToastReading() {
        toastReading?.cancel()
        toastReading = Task { [weak self, toastReadingTime] in
            guard (try? await Task.sleep(for: toastReadingTime)) != nil, let self else { return }
            // The system can be late to say that the window is out of view.
            if canUserSeeToasts() { endToastReading() } else { onToastsUnseen?(takeUnseenToasts()) }
        }
    }

    private func showNextQueuedToastIfIdle() {
        guard notificationToast.isHidden, coveredToast != nil || !queuedToasts.isEmpty else { return }
        guard canUserSeeToasts() else {
            let unseen = takeUnseenToasts()
            coveredToast = nil
            if !unseen.isEmpty { onToastsUnseen?(unseen) }
            return
        }
        // One from under a note can have been read already.
        let event: NotificationEvent
        if let coveredToast {
            event = coveredToast
            self.coveredToast = nil
        } else {
            event = queuedToasts.removeFirst()
            unreadToast = event
        }
        showNotificationToast(event, durationMs: queuedToasts.isEmpty ? 5500 : 3000)
        if unreadToast != nil { startToastReading() }
    }

    /// Where the panes are on the screen, all of them.
    var stageArea: NSRect? { isViewLoaded ? areaOnScreen(of: stageHost) : nil }

    /// Where the toasts are there, at their largest.
    var toastArea: NSRect? {
        stageArea.map { NSRect(x: $0.maxX - 12 - 330, y: $0.maxY - 12 - 64, width: 330, height: 64) }
    }

    /// Where that pane is. While it has no place yet, it can be anywhere among them.
    func area(ofPane key: String) -> NSRect? {
        guard isViewLoaded else { return nil }
        let slot = pool.activeSurfaceSlots().first { ($0 as? any TmuxSlotHandle)?.target.key == key }
        return slot?.nsView.flatMap { $0.window === view.window && !$0.bounds.isEmpty ? areaOnScreen(of: $0) : nil } ?? stageArea
    }

    private func areaOnScreen(of view: NSView) -> NSRect? { view.window?.convertToScreen(view.convert(view.bounds, to: nil)) }

    var toastTitleForTesting: String? {
        notificationToast.isHidden ? nil : notificationToast.titleForTesting
    }

    var toastFrameForTesting: NSRect? { view.window?.convertToScreen(notificationToast.convert(notificationToast.bounds, to: nil)) }

    func dismissToastForTesting() {
        notificationToast.dismiss(animated: false)
    }

    public func showNotificationToast(_ event: NotificationEvent, durationMs: Int = 5500, action: (title: String, run: () -> Void)? = nil) {
        guard isViewLoaded else { return }
        // A short note must not swallow an alert. Show the alert again afterwards.
        if event.itemKey.isEmpty, let covered = notificationToast.visibleEvent, !covered.itemKey.isEmpty {
            coveredToast = covered
            toastReading?.cancel()
        }
        notificationToast.onDismissed = { [weak self] in
            guard let self else { return }
            if coveredToast == nil { endToastReading() }
            showNextQueuedToastIfIdle()
        }
        notificationToast.onClick = { [weak self] itemKey in
            self?.onNotificationToastClicked?(itemKey)
        }
        notificationToast.present(event: event, palette: themeRegistry.activePalette, durationMs: durationMs, action: action)
    }

    /// Until the end of it, the panes keep their sizes for themselves.
    public func beginStageReflowTransition() {
        interactiveReflowEndTask?.cancel()
        interactiveReflowEndTask = nil
        guard isViewLoaded else { return }
        isHoldingStageReflow = true
        // Not every beginning has an end: going to full screen can fail, for one.
        stageReflowDeadline?.cancel()
        reflowLimit.extend()
        stageReflowDeadline = Task { @MainActor [weak self, reflowLimit] in
            guard (try? await reflowLimit.wait { self?.view.window }) != nil else { return }
            self?.endStageReflowTransition()
        }
        for slot in pool.activeSurfaceSlots() {
            (slot as? AxonTerminalSlot)?.endSync()
            (slot as? TmuxCCSlot)?.endSync()
        }
        heldCards.allObjects.forEach { $0.awaitsSize() }
    }

    public func beginInteractiveStageReflow(debounceMs: Int = 140) {
        guard isViewLoaded else { return }
        if !isHoldingStageReflow {
            beginStageReflowTransition()
        }
        reflowLimit.extend()
        interactiveReflowEndTask?.cancel()
        interactiveReflowEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(debounceMs))
            guard !Task.isCancelled, let self else { return }
            self.endStageReflowTransition()
        }
    }

    public func endStageReflowTransition() {
        interactiveReflowEndTask?.cancel()
        interactiveReflowEndTask = nil
        stageReflowDeadline?.cancel()
        stageReflowDeadline = nil
        isHoldingStageReflow = false
        guard isViewLoaded else { return }
        lastFittedStageSize = stageHost.bounds.size
        for slot in pool.activeSurfaceSlots() {
            slot.fitToSize()
            // The user has done something here, so the size is theirs again, also where it is the same as before.
            if cards[slot.id].map(heldCards.contains) != true { sync(slot) {} }
        }
        settle()
    }

    /// A card is about to get another size. The user sees the picture from before, until the terminal is painted for the new one.
    private func hold(_ card: PaneCard) {
        guard !card.isHiddenOrHasHiddenAncestor else { return }
        card.holdPicture(background: tabPalette.bgTerminal.nsColor)
        card.awaitsSize()
        heldCards.add(card)
        guard !willSettle else { return }
        willSettle = true
        // All of the change comes first.
        DispatchQueue.main.async { [weak self] in
            self?.willSettle = false
            self?.settle()
        }
    }

    private func settle() {
        guard !isHoldingStageReflow else { return }
        for card in heldCards.allObjects where card.isAwaitingSize {
            let turn = card.getsSize()
            let show: @MainActor () -> Void = { [weak self, weak card] in
                guard let self, let card, card.turn == turn, heldCards.contains(card) else { return }
                heldCards.remove(card)
                card.picture.release()
            }
            sync(card.slot, then: show)
            // Whatever becomes of the terminal, the picture does not stay.
            Task { @MainActor in
                try? await Task.sleep(for: Repaint.limit * 2)
                show()
            }
        }
    }

    private var motionSeconds: TimeInterval {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : paneMotion.seconds
    }

    /// Gives the program the size of the view, and calls back when it has painted for it.
    private func sync(_ slot: any SurfaceSlotHandle, isNew: Bool = false, then done: @escaping @MainActor () -> Void) {
        switch slot {
        case let slot as TmuxCCSlot: slot.syncViewportNowAndRehydrate(isEntering: isNew, onSettled: done)
        case let slot as AxonTerminalSlot: slot.syncViewportNowAndWait(onSettled: done)
        case let slot as LocalTerminalSlot: slot.syncViewportNowAndWait(onSettled: done)
        default:
            slot.fitToSize()
            Task { @MainActor in
                try? await Task.sleep(for: Repaint.moment * 2)
                done()
            }
        }
    }

    /// Takes the view of an earlier layout away. A single pane is the whole layout, and by now it can be a part of the new one.
    private func discard(_ view: NSView?) {
        guard let view else { return }
        if let panesView, view.isDescendant(of: panesView) { return }
        view.removeFromSuperview()
    }

    /// Every way to another terminal changes the pool or the focus zone, so this is the one place that keeps the history.
    /// It waits for the end of the turn: a pane that has the focus on the way to another one was not opened.
    private func noteOpenedItemSoon() {
        guard !willNoteOpenedItem else { return }
        willNoteOpenedItem = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.willNoteOpenedItem = false
            if self.focusZone == .terminal { self.noteOpenedItem() }
        }
    }

    /// Puts what has the focus in the terminal on top of the history.
    func noteOpenedItem() {
        let key = pool.focusedItemKey
        if let key { pool.noteOpened(key: key) }
        onItemOpened?(key)
    }

    public func refreshUI() {
        guard isViewLoaded else { return }
        let shouldRefocus: Bool = {
            guard focusZone == .terminal,
                  let tab = pool.activeTab,
                  let activeView = pool.activeSlot(for: tab)?.nsView
            else { return false }
            // In Axon's the terminal is inside of it. This runs again and again, so nothing may come back to where it is.
            return (view.window?.firstResponder as? NSView)?.isDescendant(of: activeView) != true
        }()
        renderActiveTab(focusTerminal: shouldRefocus)
        refreshTabBar()
        updateLoadingOverlay()
    }

    /// The colours of what is in the tab. The tabs themselves and what is around them have those of the app.
    private var tabPalette: NekoxThemePalette { themeRegistry.palette(for: pool.activeTab) }

    /// Also in tabs that are not in front: programs there can ask for the colours at any time.
    private func colorTerminals() {
        for tab in pool.tabs { for slot in tab.themedSlots { (slot as? AxonTerminalSlot)?.palette = themeRegistry.palette(for: tab) } }
        for slot in pool.activeSurfaceSlots() { (slot as? AxonTerminalSlot)?.palette = tabPalette }
        let themes = themeRegistry.tabThemes
        guard themes.isInUse || !ownPalettes.isEmpty else { return }
        themes.follow(pool.tabs)
        ownPalettes.removeAll()
        func terminals(in view: NSView) -> [LinkTerminalView] { (view as? LinkTerminalView).map { [$0] } ?? view.subviews.flatMap { terminals(in: $0) } }
        func color(_ slot: any SurfaceSlotHandle, _ own: NekoxThemePalette?) {
            ownPalettes[slot.id] = own
            slot.nsView.map { terminals(in: $0) }?.forEach { $0.setColors(own ?? themeRegistry.activePalette, isOwn: own != nil) }
            (slot as? AxonTerminalSlot)?.copyModeView?.refreshTheme()
        }
        var colored: Set<UUID> = []
        for tab in pool.tabs {
            let own = themes.shownTheme(of: tab).map { _ in themeRegistry.palette(for: tab) }
            for slot in tab.themedSlots {
                color(slot, own)
                colored.insert(slot.id)
            }
        }
        // The terminals of the preview, also those that wait for the next one. Until such a terminal has left a pane, it has the
        // colours of that one: the program there would be told of others.
        let preview = pool.tabs.first { $0.kind == .preview }
        for slot in pool.previewSlotsByHost.values where !colored.contains(slot.id) {
            let pane = slot.nsView.map { terminals(in: $0) }?.first?.output?.pane ?? slot.target.key
            if let preview, pane == preview.itemKey {
                color(slot, themes.shownTheme(of: preview).map { _ in themeRegistry.palette(for: preview) })
            } else {
                color(slot, themeRegistry.ownPalette(ofPane: pane))
            }
        }
    }

    private func refreshImagesPanel() {
        defer { updateCorner() }
        guard let model = paneImages, model.isOpen, !model.isViewing, !model.images.isEmpty else {
            imagesPanelHost?.removeFromSuperview()
            imagesPanelHost = nil
            return
        }
        let swipe = imagesPanelHost?.rootView.swipe ?? PictureSwipe(model)
        let panel = PaneImagesPanel(model: model, palette: tabPalette, swipe: swipe) { [weak self] in self?.onEnlargeImage?() }
        if let host = imagesPanelHost {
            if host.rootView.palette != panel.palette { host.rootView = panel }
            return
        }
        let host = PaneImagesPanelHost(rootView: panel)
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host, positioned: .below, relativeTo: overlayHostView)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: stageHost.topAnchor),
            host.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            host.leadingAnchor.constraint(greaterThanOrEqualTo: stageHost.leadingAnchor),
        ])
        imagesPanelHost = host
    }

    public func refreshTabBar() {
        guard isViewLoaded else { return }
        if cornerLook != nil { updateCorner() }
        let palette = themeRegistry.activePalette
        let models = pool.tabs.map { tab -> TabBarItemModel in
            let item = tab.item
            let activeSlot = pool.activeSlot(for: tab)
            return TabBarItemModel(
                id: tab.id,
                kind: tab.kind,
                title: tab.title,
                subtitleHost: tab.hostLabel,
                isActive: tab.id == pool.activeTabID,
                paneCount: tab.paneCount,
                iconKind: item.map { SidebarIconKind.resolve(for: $0) },
                status: item.flatMap { AgentStatus($0) },
                isLoading: tab.kind != .localNative && (activeSlot?.isLoading ?? false),
                backendKind: item?.pane.backendKind ?? .tmux,
                isPersisted: item?.persisted ?? false
            )
        }

        let paneInfo = pool.activeTab?.activePaneIDInfo
        // Only Axon passes pictures on.
        paneImages?.focus(paneKey: paneInfo?.isAxon == true ? pool.focusedItemKey : nil)
        refreshImagesPanel()
        var tabBar = TabBarView(
            tabs: models,
            palette: palette,
            appearanceMode: themeRegistry.mode,
            themeBadgeText: themeRegistry.badgeLabel,
            isThemePreviewing: themeRegistry.isPreviewing,
            focusZone: focusZone,
            isZenMode: isZenMode,
            attentionCount: attentionCount,
            showCommandBadges: isCommandBadgesVisible,
            activePaneFullID: paneInfo?.fullID,
            activePaneDisplayID: paneInfo.map { AgentRowView.displayPaneID(for: $0.id) },
            activePaneIsAxon: paneInfo?.isAxon ?? false,
            onCopyPaneID: { [weak self] fullID in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fullID, forType: .string)
                self?.showNotificationToast(
                    NotificationEvent(
                        itemKey: "",
                        title: L10n.s("已复制 Pane ID", "Copied Pane ID"),
                        body: fullID,
                        reason: .unreadDone,
                        paneID: fullID
                    ),
                    durationMs: 2000
                )
            },
            onSelectTab: { [weak self] id in
                guard let self else { return }
                self.activateTab(id: id, focusTerminal: true)
                self.onFocusTerminal?()
            },
            onCloseTab: { [weak self] id in
                self?.closeTab(id: id)
            },
            onNewTab: { [weak self] in
                guard let self else { return }
                if let onNewTab = self.onNewTab {
                    onNewTab()
                } else {
                    self.newLocalTab()
                    self.onFocusTerminal?()
                }
            },
            onFocusSidebar: { [weak self] in
                self?.onFocusSidebar?()
            },
            onFocusTerminal: { [weak self] in
                self?.onFocusTerminal?()
            },
            onOpenSearch: { [weak self] in
                self?.onOpenSearch?()
            },
            onCycleAppearance: { [weak self] in
                self?.onCycleAppearance?()
            },
            onOpenThemePicker: { [weak self] in
                self?.onOpenThemePicker?()
            }
        )

        tabBar.previewedTabTheme = themeRegistry.tabThemes.preview.flatMap { $0.tabID == pool.activeTab?.id ? tabPalette.name : nil }
        tabBar.imageCount = paneImages?.images.count ?? 0
        tabBar.isImagesPanelOpen = paneImages?.isOpen ?? false
        tabBar.onToggleImages = { [weak self] in self?.paneImages?.toggle() }
        let documentKey = paneInfo?.isAxon == true ? pool.focusedItemKey : nil
        tabBar.documentCount = paneDocuments?.documents(in: documentKey).count ?? 0
        tabBar.hasNewDocuments = paneDocuments?.hasNew(in: documentKey) ?? false
        tabBar.onOpenDocuments = { [weak self] in self?.onOpenDocuments?() }

        tabBar.sleepSwitch = itemInFocusedSplit().flatMap(SleepSwitch.init)
        tabBar.sleepShortcut = sleepShortcut()
        tabBar.onSleepOrWake = { [weak self] in self?.onSleepOrWake?() }

        if let host = tabBarHost {
            // Every poll lands here; replacing the root view forces a SwiftUI layout pass.
            if !host.rootView.hasSameContent(as: tabBar) {
                host.rootView = tabBar
            }
        } else {
            let host = NSHostingView(rootView: tabBar)
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.translatesAutoresizingMaskIntoConstraints = false
            headerContainer.addSubview(host)
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: headerContainer.topAnchor),
                host.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
                host.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            ])
            tabBarHost = host
        }
    }

    // MARK: - Private Setup & Rendering

    private func setupLayout() {
        headerContainer.wantsLayer = true
        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        stageHost.wantsLayer = true
        stageHost.layer?.masksToBounds = false
        stageHost.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.layer?.cornerRadius = 10
        loadingOverlay.layer?.masksToBounds = true
        loadingOverlay.isHidden = true
        reconnectingPill.translatesAutoresizingMaskIntoConstraints = false
        reconnectingPill.isHidden = true
        reconnectingPill.onShow = { [weak self] in self?.updateCorner() }
        notificationToast.onShow = { [weak self] in self?.updateCorner() }
        notificationToast.translatesAutoresizingMaskIntoConstraints = false
        notificationToast.isHidden = true
        hoverLinkPill.translatesAutoresizingMaskIntoConstraints = false
        hoverLinkPill.isHidden = true
        emptyPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        emptyPlaceholder.layer?.cornerRadius = 10
        emptyPlaceholder.layer?.masksToBounds = true
        emptyPlaceholder.isHidden = true
        overlayHostView.wantsLayer = true
        overlayHostView.translatesAutoresizingMaskIntoConstraints = false
        overlayHostView.isHidden = true
        overlayHostView.onShow = { [weak self] in self?.corner?.place() }

        view.addSubview(headerContainer)
        view.addSubview(stageHost)
        view.addSubview(emptyPlaceholder)
        view.addSubview(loadingOverlay)
        view.addSubview(reconnectingPill)
        view.addSubview(hoverLinkPill)
        view.addSubview(overlayHostView)
        // Overlays report through toasts too.
        view.addSubview(notificationToast)

        NSLayoutConstraint.activate(loadingOverlayEdges)
        NSLayoutConstraint.activate([
            headerContainer.topAnchor.constraint(equalTo: view.topAnchor),
            headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerContainer.heightAnchor.constraint(equalToConstant: 42),

            stageHost.topAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: 2),
            stageHost.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            stageHost.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            stageHost.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),

            emptyPlaceholder.topAnchor.constraint(equalTo: stageHost.topAnchor),
            emptyPlaceholder.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            emptyPlaceholder.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            emptyPlaceholder.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),

            reconnectingPill.topAnchor.constraint(equalTo: stageHost.topAnchor, constant: 10),
            reconnectingPill.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor, constant: -12),

            notificationToast.topAnchor.constraint(equalTo: stageHost.topAnchor, constant: 12),
            notificationToast.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor, constant: -12),
            notificationToast.widthAnchor.constraint(greaterThanOrEqualToConstant: 230),
            notificationToast.widthAnchor.constraint(lessThanOrEqualToConstant: 330),

            hoverLinkPill.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor, constant: 10),
            hoverLinkPill.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor, constant: -10),

            overlayHostView.topAnchor.constraint(equalTo: stageHost.topAnchor),
            overlayHostView.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            overlayHostView.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            overlayHostView.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
        ])
    }

    private func renderActiveTab(focusTerminal: Bool) {
        guard isViewLoaded else { return }
        onTabInFront?()
        colorTerminals()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let tab = pool.activeTab else {
            loadingDelayTask?.cancel()
            loadingDelayTask = nil
            reconnectingDelayTask?.cancel()
            reconnectingDelayTask = nil
            cancelPendingReveal()
            transitionGeneration &+= 1
            fadingOutSplitView?.removeFromSuperview()
            fadingOutSplitView = nil
            transitioningOutView = nil
            lastActiveTabIndex = nil
            panesView?.removeFromSuperview()
            panesView = nil
            currentActiveStageView = nil
            hideCards()
            pruneCards()
            mountedTabID = nil
            mountedItemKey = nil
            mountedSlotID = nil
            mountedPanes = nil
            pendingColdEntranceAfterLoading = false
            emptyPlaceholder.isHidden = false
            loadingOverlay.hideImmediately()
            reconnectingPill.hideImmediately()
            currentHoverURL = nil
            hoverLinkPill.configure(url: nil, palette: tabPalette)
            return
        }

        let didChangeTab = (mountedTabID != tab.id)
        let didChangeItemKey = (mountedItemKey != tab.itemKey)
        if didChangeTab {
            lastFittedStageSize = .zero
            currentHoverURL = nil
            hoverLinkPill.configure(url: nil, palette: tabPalette)
        }

        emptyPlaceholder.isHidden = true

        let previousTabIndex = lastActiveTabIndex
        let newTabIndex = pool.tabs.firstIndex(where: { $0.id == tab.id })
        let transitionDirection: Int = {
            guard didChangeTab, let prev = previousTabIndex, let next = newTabIndex, prev != next else {
                return 0
            }
            return next > prev ? 1 : -1
        }()
        lastActiveTabIndex = newTabIndex

        let previousStageView = currentActiveStageView
        let previousSplitView = panesView
        var didChangeSameTabLayout = false
        var incomingStageView: NSView?
        var detachedSplitForFade: NSView?

        if let layout = paneLayout(of: tab) {
            let isNew = didChangeTab || panesView == nil
            // tmux rounds its ratios to whole characters.
            let isSame = mountedPanes.map {
                $0.zoomed == layout.zoomed && !$0.root.hasMateriallyDifferentRatios(from: layout.root, tolerance: 0.035)
            } ?? false
            if isNew || !isSame {
                if !didChangeTab {
                    didChangeSameTabLayout = true
                } else {
                    detachedSplitForFade = panesView
                }
                mount(layout, in: tab, isNew: isNew)
                mountedTabID = tab.id
                mountedSlotID = nil
                mountedPanes = (layout.root, layout.zoomed)
            }
            hideCards()
            pruneCards()
            incomingStageView = panesView
        } else {
            if let oldSplit = panesView {
                if !didChangeTab {
                    didChangeSameTabLayout = true
                }
                detachedSplitForFade = oldSplit
                panesView = nil
            }
            mountedTabID = tab.id
            mountedPanes = nil
            guard let slot = pool.activeSlot(for: tab), let card = card(for: slot, in: tab) else {
                detachedSplitForFade?.removeFromSuperview()
                hideCards()
                pruneCards()
                currentActiveStageView = nil
                mountedSlotID = nil
                updateLoadingOverlay()
                return
            }
            if card.superview !== stageHost {
                endTabTransition(of: card)
                card.isHidden = false
                stageHost.addSubview(card)
                card.translatesAutoresizingMaskIntoConstraints = false
                card.stageEdges = fillStage(with: card)
                card.frame = stageHost.bounds
                stageHost.layoutSubtreeIfNeeded()
            } else if card.bounds.size != stageHost.bounds.size {
                card.layoutSubtreeIfNeeded()
            }
            hideCards(except: card)
            card.isHidden = false
            mountedSlotID = slot.id
            incomingStageView = card
            pruneCards()
        }
        updateActivePaneStyles()

        mountedItemKey = tab.itemKey

        let isIncomingLoading: Bool = {
            if tab.kind != .localNative, let mountedSlotID,
               let activeSlot = pool.activeSlot(for: tab), activeSlot.id == mountedSlotID
            {
                return activeSlot.isLoading
            }
            return false
        }()

        if didChangeSameTabLayout {
            discard(detachedSplitForFade)
            cancelPendingReveal()
            pendingColdEntranceAfterLoading = false
            endTransitionOut(to: incomingStageView)
            currentActiveStageView = incomingStageView
            stageHost.layoutSubtreeIfNeeded()
            pool.syncVisibility()
            if focusZone == .terminal { focusActiveTerminal() }
        } else {
            applyStageTransition(
                from: previousStageView,
                to: incomingStageView,
                previousWasSplit: previousStageView != nil && previousStageView === previousSplitView,
                detachedSplit: detachedSplitForFade,
                isIncomingLoading: isIncomingLoading,
                incomingSlotID: mountedSlotID,
                direction: transitionDirection,
                itemKeyChanged: didChangeItemKey
            )
        }

        if !didChangeSameTabLayout {
            pool.activeSurfaceSlots().forEach { $0.fitToSize() }
        }
        updateLoadingOverlay()

        if didChangeTab {
            onActiveTabChanged?(tab)
        }

        if focusTerminal {
            focusActiveTerminal()
        }
        guard didChangeTab, panesView != nil || previousSplitView != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, mountedTabID == tab.id else { return }
            pool.syncVisibility()
            if focusZone == .terminal { focusActiveTerminal() } else { syncSplitSurfaceCursors() }
        }
    }

    /// The tab before this one is gone at once. Its view would lie over what comes now.
    private func endTransitionOut(to incoming: NSView?) {
        guard transitioningOutView != nil || fadingOutSplitView != nil else { return }
        transitionGeneration &+= 1
        for view in [transitioningOutView, incoming] {
            view?.layer?.removeAnimation(forKey: "nekox.stage.transition")
            view?.layer?.opacity = 1
            view?.layer?.transform = CATransform3DIdentity
            view?.layer?.zPosition = 0
        }
        if let out = transitioningOutView, out !== fadingOutSplitView, out !== incoming, out.superview === stageHost { out.isHidden = true }
        discard(fadingOutSplitView)
        transitioningOutView = nil
        fadingOutSplitView = nil
    }

    private func cancelPendingReveal() {
        pendingRevealTask?.cancel()
        pendingRevealTask = nil
        if let pending = pendingRevealView {
            pending.layer?.removeAnimation(forKey: "nekox.stage.transition")
            pending.layer?.opacity = 1.0
            pending.layer?.zPosition = 0
        }
        pendingRevealView = nil
        pendingRevealPreviousView = nil
        pendingRevealPreviousWasSplit = false
        pendingRevealDirection = 0
        pendingRevealSlotID = nil
        isSettlingPendingReveal = false
    }

    private func applyStageTransition(
        from previousView: NSView?,
        to incomingView: NSView?,
        previousWasSplit: Bool,
        detachedSplit: NSView?,
        isIncomingLoading: Bool,
        incomingSlotID: UUID?,
        direction: Int,
        itemKeyChanged: Bool
    ) {
        currentActiveStageView = incomingView

        guard let incomingView else {
            cancelPendingReveal()
            pendingColdEntranceAfterLoading = false
            endTransitionOut(to: nil)
            discard(detachedSplit)
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Same view reused (e.g. redundant pool.onChange OR same-host warm preview slot switching panes).
        if incomingView === previousView && incomingView !== pendingRevealView {
            if itemKeyChanged && !reduceMotion {
                if isIncomingLoading {
                    pendingColdEntranceAfterLoading = true
                } else {
                    runEntranceAnimation(on: incomingView, direction: 0, fromOpacity: 0.15, offset: -8.0, duration: 0.20)
                }
            }
            return
        }

        // If this incoming view is already waiting for its first hydrated frame, keep holding it invisibly.
        if incomingView === pendingRevealView {
            if isIncomingLoading {
                incomingView.isHidden = false
                incomingView.layer?.opacity = 0.0
                incomingView.layer?.zPosition = 2
                return
            }
            return
        }

        // If the previous view was a cold tab still hidden at opacity=0, keep the originally visible view underneath.
        let replacingUnrevealed = (previousView != nil && previousView === pendingRevealView)
        let effectivePreviousView = replacingUnrevealed ? pendingRevealPreviousView : previousView
        let effectivePreviousWasSplit = replacingUnrevealed ? pendingRevealPreviousWasSplit : previousWasSplit
        let previousHiddenCold = replacingUnrevealed ? pendingRevealView : nil

        pendingRevealTask?.cancel()
        pendingRevealTask = nil
        pendingRevealView = nil
        pendingRevealPreviousView = nil
        pendingRevealPreviousWasSplit = false
        pendingRevealDirection = 0
        pendingRevealSlotID = nil
        isSettlingPendingReveal = false
        pendingColdEntranceAfterLoading = false

        if let hiddenCold = previousHiddenCold, hiddenCold !== incomingView {
            hiddenCold.layer?.removeAnimation(forKey: "nekox.stage.transition")
            hiddenCold.layer?.opacity = 1.0
            hiddenCold.layer?.transform = CATransform3DIdentity
            hiddenCold.layer?.zPosition = 0
            hiddenCold.isHidden = true
        }

        if let prevOut = transitioningOutView,
           prevOut !== incomingView,
           prevOut !== effectivePreviousView
        {
            prevOut.layer?.removeAnimation(forKey: "nekox.stage.transition")
            prevOut.layer?.opacity = 1.0
            prevOut.layer?.transform = CATransform3DIdentity
            prevOut.layer?.zPosition = 0
            if prevOut !== fadingOutSplitView {
                prevOut.isHidden = true
            }
            transitioningOutView = nil
        }

        if let prevFade = fadingOutSplitView,
           prevFade !== detachedSplit,
           prevFade !== effectivePreviousView
        {
            discard(prevFade)
            fadingOutSplitView = nil
        }

        incomingView.wantsLayer = true
        guard !reduceMotion else {
            discard(detachedSplit)
            transitionGeneration &+= 1
            transitioningOutView = nil
            incomingView.layer?.removeAnimation(forKey: "nekox.stage.transition")
            incomingView.layer?.opacity = 1.0
            incomingView.layer?.transform = CATransform3DIdentity
            incomingView.layer?.zPosition = 1
            return
        }

        // First tab opened from empty stage: animate entrance cleanly instead of snapping in.
        guard let effectivePreviousView,
              effectivePreviousView !== incomingView,
              effectivePreviousView.superview === stageHost
        else {
            discard(detachedSplit)
            if isIncomingLoading {
                transitionGeneration &+= 1
                let gen = transitionGeneration
                incomingView.isHidden = false
                incomingView.layer?.removeAnimation(forKey: "nekox.stage.transition")
                incomingView.layer?.transform = CATransform3DIdentity
                incomingView.layer?.zPosition = 2
                incomingView.layer?.opacity = 0.0

                pendingRevealView = incomingView
                pendingRevealPreviousView = nil
                pendingRevealPreviousWasSplit = false
                pendingRevealDirection = direction
                pendingRevealSlotID = incomingSlotID
                pendingColdEntranceAfterLoading = true

                pendingRevealTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let self, self.transitionGeneration == gen else { return }
                    self.pendingRevealTask = nil
                    self.revealPendingIncomingView(animated: false)
                }
            } else {
                runEntranceAnimation(on: incomingView, direction: direction)
            }
            return
        }

        if isIncomingLoading {
            // Hold cold card mounted & unhidden at opacity=0 so Metal renders hydration bytes off-screen before fading in.
            transitionGeneration &+= 1
            let gen = transitionGeneration

            effectivePreviousView.wantsLayer = true
            effectivePreviousView.isHidden = false
            effectivePreviousView.layer?.removeAnimation(forKey: "nekox.stage.transition")
            effectivePreviousView.layer?.opacity = 1.0
            effectivePreviousView.layer?.transform = CATransform3DIdentity
            effectivePreviousView.layer?.zPosition = 1

            if effectivePreviousWasSplit {
                fadingOutSplitView = detachedSplit ?? effectivePreviousView
            } else {
                discard(detachedSplit)
            }

            incomingView.isHidden = false
            incomingView.layer?.removeAnimation(forKey: "nekox.stage.transition")
            incomingView.layer?.transform = CATransform3DIdentity
            incomingView.layer?.zPosition = 2
            incomingView.layer?.opacity = 0.0

            pendingRevealView = incomingView
            pendingRevealPreviousView = effectivePreviousView
            pendingRevealPreviousWasSplit = effectivePreviousWasSplit
            pendingRevealDirection = direction
            pendingRevealSlotID = incomingSlotID

            // Safety fallback: if cold handshake exceeds 300ms, show the loading overlay immediately
            // and play the entrance animation once the real hydrated terminal frame arrives.
            pendingRevealTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, self.transitionGeneration == gen else { return }
                self.pendingRevealTask = nil
                self.pendingColdEntranceAfterLoading = true
                self.revealPendingIncomingView(animated: false)
            }
            return
        }

        runCrossfade(
            from: effectivePreviousView,
            to: incomingView,
            previousWasSplit: effectivePreviousWasSplit,
            detachedSplit: detachedSplit,
            direction: direction
        )
    }

    private func completePendingRevealIfReady() {
        guard !isSettlingPendingReveal,
              pendingRevealView != nil,
              let slotID = pendingRevealSlotID,
              let tab = pool.activeTab,
              let slot = pool.activeSlot(for: tab),
              slot.id == slotID,
              !slot.isLoading
        else { return }

        isSettlingPendingReveal = true
        pendingRevealTask?.cancel()
        transitionGeneration &+= 1
        let gen = transitionGeneration
        // Wait 2 vsync frames (~32ms) so Ghostty draws the hydrated frame behind opacity=0 before fading in.
        pendingRevealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(32))
            guard !Task.isCancelled, let self, self.transitionGeneration == gen else { return }
            self.pendingRevealTask = nil
            self.revealPendingIncomingView(animated: true)
        }
    }

    private func revealPendingIncomingView(animated: Bool) {
        guard let incomingView = pendingRevealView else { return }
        let previousView = pendingRevealPreviousView
        let previousWasSplit = pendingRevealPreviousWasSplit
        let direction = pendingRevealDirection
        let detached = previousWasSplit ? fadingOutSplitView : nil

        pendingRevealTask?.cancel()
        pendingRevealTask = nil
        pendingRevealView = nil
        pendingRevealPreviousView = nil
        pendingRevealPreviousWasSplit = false
        pendingRevealDirection = 0
        pendingRevealSlotID = nil
        isSettlingPendingReveal = false

        guard animated else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            incomingView.layer?.opacity = 1.0
            incomingView.layer?.transform = CATransform3DIdentity
            incomingView.layer?.zPosition = 1
            if let previousView {
                previousView.layer?.zPosition = 0
                previousView.layer?.opacity = 1.0
                previousView.layer?.transform = CATransform3DIdentity
                if previousWasSplit {
                    discard(previousView)
                    if fadingOutSplitView === previousView {
                        fadingOutSplitView = nil
                    }
                } else if previousView !== currentActiveStageView {
                    previousView.isHidden = true
                }
            }
            transitioningOutView = nil
            CATransaction.commit()
            return
        }

        if previousView == nil {
            pendingColdEntranceAfterLoading = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            runEntranceAnimation(on: incomingView, direction: direction)
            CATransaction.commit()
            return
        }

        guard let previousView,
              previousView !== incomingView,
              previousView.superview === stageHost
        else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            incomingView.layer?.opacity = 1.0
            incomingView.layer?.transform = CATransform3DIdentity
            incomingView.layer?.zPosition = 1
            transitioningOutView = nil
            CATransaction.commit()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        runCrossfade(
            from: previousView,
            to: incomingView,
            previousWasSplit: previousWasSplit,
            detachedSplit: detached,
            direction: direction
        )
        CATransaction.commit()
    }

    // MARK: - Panes

    private struct PaneLayout {
        var root: SplitNode<UUID>
        var focused: UUID
        var zoomed: UUID?
        var slots: [UUID: any SurfaceSlotHandle]
    }

    /// Nil for a single terminal of another host, whose card stays where it is while its tab is not open.
    private func paneLayout(of tab: ManagedTab) -> PaneLayout? {
        func layout(_ tree: SplitTree<UUID>, zoomed: UUID?, _ slots: [UUID: any SurfaceSlotHandle]) -> PaneLayout? {
            guard let root = tree.root.map({ slots[$0]?.nsView == nil ? nil : $0 }) else { return nil }
            return PaneLayout(root: root, focused: tree.focusedPaneID, zoomed: zoomed.flatMap { root.paneIDs.count > 1 && root.contains($0) ? $0 : nil }, slots: slots)
        }
        if let tree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            return layout(tree, zoomed: tab.zoomedDockedPaneID, tab.dockedSlots)
        }
        if tab.kind == .localNative {
            return tab.splitTree.flatMap { layout($0, zoomed: tab.zoomedLocalPaneID, tab.localSlots) }
        }
        guard let tree = tab.tmuxSplitTree, tree.paneCount > 1, let root = tree.root.map({ tab.tmuxPaneSlots[$0]?.id }) else { return nil }
        let focused = tab.tmuxPaneSlots[tree.focusedPaneID]?.id ?? root.paneIDs[0]
        let slots = Dictionary(uniqueKeysWithValues: tab.tmuxPaneSlots.values.map { ($0.id, $0 as any SurfaceSlotHandle) })
        return layout(SplitTree(root: root, focusedPaneID: focused), zoomed: tab.zoomedRemotePaneID.flatMap { tab.tmuxPaneSlots[$0]?.id }, slots)
    }

    private func mount(_ layout: PaneLayout, in tab: ManagedTab, isNew: Bool) {
        let panes = isNew ? SplitPanesView(tree: layout.root) : panesView!
        if isNew {
            panes.onDrag = { [weak self] in self?.beginInteractiveStageReflow() }
            panes.onDrop = { [weak self] in
                guard let self, isHoldingStageReflow else { return }
                endStageReflowTransition()
            }
            panes.onPlaced = { [weak self] in
                self?.moveLoadingOverlay()
                self?.placeCorner()
            }
            panes.translatesAutoresizingMaskIntoConstraints = false
            stageHost.addSubview(panes)
            panes.frame = stageHost.bounds
            fillStage(with: panes)
            panesView = panes
        }
        let shown = layout.root.paneIDs.compactMap { id in layout.slots[id].flatMap { card(for: $0, in: tab) } }
        let new = shown.filter { $0.superview == nil }, hidden = shown.filter { $0.superview === panes && $0.isHidden }
        panes.show(layout.root, zoomed: layout.zoomed, cards: Dictionary(uniqueKeysWithValues: shown.map { ($0.slot.id, $0) }))
        stageHost.layoutSubtreeIfNeeded()
        // A pane that comes back with the size it had takes that again if a phone has it by now, or if that is only just heard.
        for card in hidden where !card.isHidden && !card.isAwaitingSize {
            guard let slot = card.slot as? AxonTerminalSlot else { continue }
            if slot.isTakenOver { hold(card) } else { slot.takeSizeBackIfNewsComes() }
        }
        // The whole tab has its own transition.
        guard mountedTabID == tab.id else { return }
        shown.forEach(endTabTransition)
        for card in new {
            sync(card.slot, isNew: true) {}
            guard motionSeconds > 0 else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = motionSeconds
            card.layer?.add(fade, forKey: "nekox.pane.new")
        }
    }

    private func card(for slot: any SurfaceSlotHandle, in tab: ManagedTab) -> PaneCard? {
        guard let contentView = slot.nsView else { return nil }
        if let card = cards[slot.id], card.contentView === contentView, card.ownsContentView { return card }
        cards.removeValue(forKey: slot.id)?.removeFromSuperview()
        let card = PaneCard(slot: slot, contentView: contentView)
        card.willResize = { [weak self] in self?.hold($0) }
        card.onCoverChange = { [weak self] in self?.updateCorner() }
        card.onNewOutput = { [weak self] in self?.corner?.place() }
        let id = slot.id
        card.onMouseDown = { [weak self] in
            guard let self, let tab = pool.activeTab else { return }
            focusPane(id, in: tab)
            onFocusTerminal?()
            updateActivePaneStyles()
            refreshTabBar()
        }
        cards[slot.id] = card
        return card
    }

    /// A card can become a part of a split while its tab still comes in.
    private func endTabTransition(of card: PaneCard) {
        card.layer?.removeAnimation(forKey: "nekox.stage.transition")
        card.layer?.opacity = 1
        card.layer?.transform = CATransform3DIdentity
        card.layer?.zPosition = 0
    }

    @discardableResult
    private func fillStage(with view: NSView) -> [NSLayoutConstraint] {
        let edges = [
            view.topAnchor.constraint(equalTo: stageHost.topAnchor),
            view.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
        ]
        NSLayoutConstraint.activate(edges)
        return edges
    }

    /// Of the single terminals. Those that are still on their way out stay for that.
    private func hideCards(except shown: PaneCard? = nil) {
        for card in cards.values where card.superview === stageHost && card !== shown && card !== transitioningOutView && card !== pendingRevealPreviousView {
            card.isHidden = true
        }
    }

    private func focusPane(_ id: UUID, in tab: ManagedTab) {
        if tab.isDockedComposite {
            pool.focusDockedPane(paneID: id, in: tab.id)
        } else if tab.kind == .localNative {
            pool.focusLocalPane(paneID: id, in: tab.id)
        } else if let paneID = tab.tmuxPaneSlots.first(where: { $0.value.id == id })?.key {
            pool.focusTmuxPane(paneID: paneID, in: tab.id)
        }
    }

    private static func centeredTransform(
        size: CGSize,
        anchorPoint: CGPoint,
        dx: CGFloat,
        dy: CGFloat,
        sx: CGFloat,
        sy: CGFloat
    ) -> CATransform3D {
        let cx = (0.5 - anchorPoint.x) * size.width
        let cy = (0.5 - anchorPoint.y) * size.height
        var t = CATransform3DMakeTranslation(dx + cx, dy + cy, 0)
        t = CATransform3DScale(t, sx, sy, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    private func runEntranceAnimation(
        on incomingView: NSView,
        direction: Int,
        fromOpacity: Float = 0.0,
        offset: CGFloat = -12.0,
        duration: CFTimeInterval = 0.24
    ) {
        transitionGeneration &+= 1
        let gen = transitionGeneration
        transitioningOutView = nil

        incomingView.wantsLayer = true
        incomingView.isHidden = false
        incomingView.layer?.removeAnimation(forKey: "nekox.stage.transition")
        incomingView.layer?.transform = CATransform3DIdentity
        incomingView.layer?.zPosition = 2
        incomingView.layer?.opacity = 1.0

        let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)

        let inFade = CABasicAnimation(keyPath: "opacity")
        inFade.fromValue = fromOpacity
        inFade.toValue = 1.0

        let inMove: CABasicAnimation = {
            if direction != 0 {
                let anim = CABasicAnimation(keyPath: "transform.translation.x")
                anim.fromValue = direction > 0 ? 24.0 : -24.0
                anim.toValue = 0.0
                return anim
            } else {
                let anim = CABasicAnimation(keyPath: "transform.translation.y")
                anim.fromValue = offset
                anim.toValue = 0.0
                return anim
            }
        }()

        let inGroup = CAAnimationGroup()
        inGroup.animations = [inFade, inMove]
        inGroup.duration = duration
        inGroup.timingFunction = timing
        incomingView.layer?.add(inGroup, forKey: "nekox.stage.transition")

        let cleanupMs = Int((duration * 1000.0).rounded()) + 16
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(cleanupMs)) { [weak self, weak incomingView] in
            guard let self, self.transitionGeneration == gen else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            incomingView?.layer?.removeAnimation(forKey: "nekox.stage.transition")
            incomingView?.layer?.opacity = 1.0
            incomingView?.layer?.transform = CATransform3DIdentity
            incomingView?.layer?.zPosition = 1
            CATransaction.commit()
        }
    }

    private func runCrossfade(
        from previousView: NSView,
        to incomingView: NSView,
        previousWasSplit: Bool,
        detachedSplit: NSView?,
        direction: Int
    ) {
        transitionGeneration &+= 1
        let gen = transitionGeneration
        transitioningOutView = previousView

        // Keep previous view visible underneath during directional glide + crossfade (GPU-only, zero Metal redraw).
        previousView.wantsLayer = true
        previousView.isHidden = false
        previousView.layer?.removeAnimation(forKey: "nekox.stage.transition")
        previousView.layer?.opacity = 1.0
        previousView.layer?.transform = CATransform3DIdentity
        previousView.layer?.zPosition = 1

        if previousWasSplit {
            fadingOutSplitView = detachedSplit ?? previousView
        } else {
            discard(detachedSplit)
        }

        incomingView.isHidden = false
        incomingView.layer?.removeAnimation(forKey: "nekox.stage.transition")
        incomingView.layer?.transform = CATransform3DIdentity
        incomingView.layer?.zPosition = 2
        incomingView.layer?.opacity = 1.0

        let duration: CFTimeInterval = 0.24
        let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)

        let inFade = CABasicAnimation(keyPath: "opacity")
        inFade.fromValue = 0.0
        inFade.toValue = 1.0

        let inMove: CABasicAnimation = {
            if direction != 0 {
                let anim = CABasicAnimation(keyPath: "transform.translation.x")
                anim.fromValue = direction > 0 ? 24.0 : -24.0
                anim.toValue = 0.0
                return anim
            } else {
                let anim = CABasicAnimation(keyPath: "transform.translation.y")
                anim.fromValue = -12.0
                anim.toValue = 0.0
                return anim
            }
        }()

        let inGroup = CAAnimationGroup()
        inGroup.animations = [inFade, inMove]
        inGroup.duration = duration
        inGroup.timingFunction = timing
        incomingView.layer?.add(inGroup, forKey: "nekox.stage.transition")

        let outFade = CABasicAnimation(keyPath: "opacity")
        outFade.fromValue = 1.0
        outFade.toValue = 0.72

        let outMove: CABasicAnimation = {
            if direction != 0 {
                let anim = CABasicAnimation(keyPath: "transform.translation.x")
                anim.fromValue = 0.0
                anim.toValue = direction > 0 ? -12.0 : 12.0
                return anim
            } else {
                let anim = CABasicAnimation(keyPath: "transform.translation.y")
                anim.fromValue = 0.0
                anim.toValue = 6.0
                return anim
            }
        }()

        let outGroup = CAAnimationGroup()
        outGroup.animations = [outFade, outMove]
        outGroup.duration = duration
        outGroup.timingFunction = timing
        previousView.layer?.add(outGroup, forKey: "nekox.stage.transition")

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self, weak previousView, weak incomingView] in
            guard let self, self.transitionGeneration == gen else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            incomingView?.layer?.removeAnimation(forKey: "nekox.stage.transition")
            incomingView?.layer?.opacity = 1.0
            incomingView?.layer?.transform = CATransform3DIdentity
            incomingView?.layer?.zPosition = 1
            if let previousView {
                previousView.layer?.removeAnimation(forKey: "nekox.stage.transition")
                previousView.layer?.zPosition = 0
                previousView.layer?.opacity = 1.0
                previousView.layer?.transform = CATransform3DIdentity
                if previousWasSplit {
                    self.discard(previousView)
                    if self.fadingOutSplitView === previousView {
                        self.fadingOutSplitView = nil
                    }
                } else if previousView !== self.currentActiveStageView {
                    previousView.isHidden = true
                }
                if self.transitioningOutView === previousView {
                    self.transitioningOutView = nil
                }
            }
            CATransaction.commit()
        }
    }

    private func runSettleGlide(on view: NSView) {
        transitionGeneration &+= 1
        let gen = transitionGeneration
        transitioningOutView = nil

        view.wantsLayer = true
        view.isHidden = false
        guard let layer = view.layer else { return }
        layer.removeAnimation(forKey: "nekox.stage.transition")
        layer.opacity = 1.0
        layer.zPosition = 1

        let fromTransform = Self.centeredTransform(
            size: view.bounds.size,
            anchorPoint: layer.anchorPoint,
            dx: 0,
            dy: -6.0,
            sx: 0.985,
            sy: 0.985
        )
        let settle = CABasicAnimation(keyPath: "transform")
        settle.fromValue = fromTransform
        settle.toValue = CATransform3DIdentity
        settle.duration = 0.26
        settle.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
        layer.transform = CATransform3DIdentity
        layer.add(settle, forKey: "nekox.stage.transition")

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(280)) { [weak self, weak view] in
            guard let self, self.transitionGeneration == gen else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view?.layer?.removeAnimation(forKey: "nekox.stage.transition")
            view?.layer?.opacity = 1.0
            view?.layer?.transform = CATransform3DIdentity
            view?.layer?.zPosition = 1
            CATransaction.commit()
        }
    }

    private func moveLoadingOverlay() {
        guard !loadingOverlay.isHidden, let tab = pool.activeTab else { return }
        placeLoadingOverlay(over: pool.activeSlot(for: tab).flatMap { cards[$0.id] })
    }

    /// Only over the pane that loads.
    private func placeLoadingOverlay(over card: PaneCard?) {
        let stage = stageHost.bounds
        let frame = card.flatMap { $0.superview == nil ? nil : $0.convert($0.bounds, to: stageHost) } ?? stage
        let insets = [stage.maxY - frame.maxY, frame.minX, frame.maxX - stage.maxX, stage.minY - frame.minY]
        for (edge, inset) in zip(loadingOverlayEdges, insets) where edge.constant != inset { edge.constant = inset }
    }

    private func updateLoadingOverlay() {
        guard isViewLoaded else { return }
        completePendingRevealIfReady()
        let palette = tabPalette
        guard let tab = pool.activeTab, (tab.kind != .localNative || tab.isDockedComposite) else {
            loadingDelayTask?.cancel()
            loadingDelayTask = nil
            reconnectingDelayTask?.cancel()
            reconnectingDelayTask = nil
            wasLoadingOverlayVisible = false
            loadingOverlay.hideImmediately()
            reconnectingPill.configure(palette: palette, visible: false)
            return
        }
        let slot = pool.activeSlot(for: tab)
        let isReconnecting = (slot as? any ConnectionStateReporting)?.connectionState == .reconnecting
        let isLoading = (slot?.isLoading ?? false) && !isReconnecting
        let finishedLoading = wasLoadingOverlayVisible && !isLoading
        wasLoadingOverlayVisible = isLoading
        let hostLabel = tab.hostLabel.isEmpty ? "tmux" : tab.hostLabel
        let overlayWasShown = !loadingOverlay.isHidden

        if isLoading {
            placeLoadingOverlay(over: slot.flatMap { cards[$0.id] })
            if loadingOverlay.isHidden && loadingDelayTask == nil {
                loadingDelayTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let self else { return }
                    self.loadingDelayTask = nil
                    guard let activeTab = self.pool.activeTab, (activeTab.kind != .localNative || activeTab.isDockedComposite) else { return }
                    let activeSlot = self.pool.activeSlot(for: activeTab)
                    let stillReconnecting = (activeSlot as? any ConnectionStateReporting)?.connectionState == .reconnecting
                    guard (activeSlot?.isLoading ?? false) && !stillReconnecting else { return }
                    let label = activeTab.hostLabel.isEmpty ? "tmux" : activeTab.hostLabel
                    self.loadingOverlay.configure(
                        text: L10n.s("正在连接 \(label)…", "Connecting to \(label)…"),
                        palette: self.tabPalette,
                        visible: true
                    )
                }
            } else if !loadingOverlay.isHidden {
                loadingOverlay.configure(text: L10n.s("正在连接 \(hostLabel)…", "Connecting to \(hostLabel)…"), palette: palette, visible: true)
            }
        } else {
            loadingDelayTask?.cancel()
            loadingDelayTask = nil
            if overlayWasShown {
                pendingColdEntranceAfterLoading = false
                let activeTabID = tab.id
                loadingOverlay.dismissSmoothly { [weak self] in
                    guard let self,
                          !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                          self.panesView == nil,
                          self.pool.activeTab?.id == activeTabID,
                          self.pendingRevealView == nil,
                          let view = self.currentActiveStageView
                    else { return }
                    self.runSettleGlide(on: view)
                }
            }
        }

        if isReconnecting {
            if reconnectingPill.isHidden && reconnectingDelayTask == nil {
                reconnectingDelayTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, let self else { return }
                    self.reconnectingDelayTask = nil
                    guard let activeTab = self.pool.activeTab, (activeTab.kind != .localNative || activeTab.isDockedComposite) else { return }
                    let activeSlot = self.pool.activeSlot(for: activeTab)
                    guard (activeSlot as? any ConnectionStateReporting)?.connectionState == .reconnecting else { return }
                    self.reconnectingPill.configure(palette: self.tabPalette, visible: true)
                }
            } else if !reconnectingPill.isHidden {
                reconnectingPill.configure(palette: palette, visible: true)
            }
        } else {
            reconnectingDelayTask?.cancel()
            reconnectingDelayTask = nil
            reconnectingPill.configure(palette: palette, visible: false)
        }

        if !overlayWasShown && (finishedLoading || pendingColdEntranceAfterLoading) && !isLoading {
            pendingColdEntranceAfterLoading = false
            // In a split, the other panes have nothing to do with it.
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               panesView == nil,
               let activeTabID = pool.activeTab?.id,
               pendingRevealView == nil
            {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(32))
                    guard let self,
                          self.pool.activeTab?.id == activeTabID,
                          self.pendingRevealView == nil,
                          let view = self.currentActiveStageView
                    else { return }
                    self.runEntranceAnimation(on: view, direction: 0)
                }
            }
        }

        if finishedLoading && focusZone == .terminal {
            focusActiveTerminal()
        }
    }

    private func pruneCards() {
        var live = Set(pool.previewSlotsByHost.values.map(\.id))
        for tab in pool.tabs {
            live.formUnion(tab.localSlots.keys)
            live.formUnion(tab.dockedSlots.keys)
            live.formUnion(tab.tmuxPaneSlots.values.map(\.id))
            if let slot = tab.tmuxSlot { live.insert(slot.id) }
        }
        for (id, card) in cards where !live.contains(id) || !card.ownsContentView {
            card.removeFromSuperview()
            cards.removeValue(forKey: id)
        }
    }

    private func updateActivePaneStyles() {
        let layout = pool.activeTab.flatMap(paneLayout)
        let showsOne = layout.map { $0.zoomed != nil || $0.root.paneIDs.count == 1 } ?? true
        for (id, card) in cards {
            let isFocused = if let layout, layout.slots[id] != nil {
                focusZone != .sidebar && (showsOne || id == layout.focused)
            } else {
                focusZone == .terminal
            }
            let palette = ownPalettes[id] ?? themeRegistry.activePalette
            card.applyStyle(isFocused: isFocused, glowEnabled: terminalFocusGlowEnabled, accentColor: resolvedTerminalFocusAccent(for: palette), palette: palette)
        }
        syncSplitSurfaceCursors()
        updateCorner()
    }

    private func setCommandBadgesVisible(_ visible: Bool) {
        if !visible {
            commandHoldDelayTask?.cancel()
            commandHoldDelayTask = nil
        }
        guard isCommandBadgesVisible != visible else { return }
        isCommandBadgesVisible = visible
        refreshTabBar()
    }

    private func installCommandHoldMonitor() {
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self else { return event }
            if TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: event.modifierFlags) {
                if !self.isCommandBadgesVisible && self.commandHoldDelayTask == nil {
                    self.commandHoldDelayTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled, let self else { return }
                        self.commandHoldDelayTask = nil
                        guard TabShortcutBadgePolicy.shouldShowBadges(modifierFlags: NSEvent.modifierFlags) else {
                            return
                        }
                        self.setCommandBadgesVisible(true)
                    }
                }
            } else {
                self.setCommandBadgesVisible(false)
            }
            return event
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.setCommandBadgesVisible(false)
            }
        }
    }

    private func installClickFocusMonitor() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self,
                  let window = self.view.window,
                  event.window === window
            else { return event }

            // Never steal focus from an active overlay when clicking inside the stage scrim/card.
            if case .overlay = self.focusZone {
                return event
            }

            let location = event.locationInWindow
            if !self.notificationToast.isHidden {
                let pointInToast = self.notificationToast.convert(location, from: nil)
                if self.notificationToast.bounds.contains(pointInToast) {
                    return event
                }
            }
            if let panel = self.imagesPanelHost, panel.isOnCard(panel.convert(location, from: nil)) {
                return event
            }
            if let character = self.corner?.view, character.superview != nil, character.isDrawn(at: character.convert(location, from: nil)) {
                return event
            }
            let pointInStage = self.stageHost.convert(location, from: nil)
            guard self.stageHost.bounds.contains(pointInStage) else {
                return event
            }

            if self.focusZone != .terminal {
                self.onFocusTerminal?()
            }

            if let tab = self.pool.activeTab {
                let hit = self.paneLayout(of: tab)?.slots.keys.first { id in
                    guard let card = self.cards[id], Self.isContainerHitTestable(card, in: event.window) else { return false }
                    return card.bounds.contains(card.convert(location, from: nil))
                }
                if let hit {
                    self.focusPane(hit, in: tab)
                    self.updateActivePaneStyles()
                    if tab.kind != .localNative || tab.isDockedComposite {
                        self.refreshTabBar()
                        self.onActiveTabChanged?(tab)
                    }
                }
            }
            return event
        }
    }

    static func isContainerHitTestable(_ container: NSView, in window: NSWindow?) -> Bool {
        guard let window, container.window === window, !container.isHiddenOrHasHiddenAncestor else {
            return false
        }
        return true
    }
}
