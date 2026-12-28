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

private final class ReflowCurtainView: NSView {
    private var revealGeneration: UInt64 = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.zPosition = 50
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func cover(palette: NekoxThemePalette, limit: ReflowLimit) {
        revealGeneration &+= 1
        wantsLayer = true
        layer?.removeAnimation(forKey: "nekox.reflow.curtain")
        let curtainColor = palette.isDark ? palette.bgElevated.nsColor : palette.bgHeader.nsColor
        layer?.backgroundColor = curtainColor.cgColor
        layer?.zPosition = 50
        layer?.opacity = 1.0
        alphaValue = 1.0
        isHidden = false
        let gen = revealGeneration
        limit.extend()
        Task { @MainActor [weak self] in
            try? await limit.wait { self?.window }
            guard let self, self.revealGeneration == gen else { return }
            self.reveal(animated: true)
        }
    }

    func reveal(animated: Bool) {
        guard !isHidden else { return }
        revealGeneration &+= 1
        let gen = revealGeneration
        wantsLayer = true
        layer?.removeAnimation(forKey: "nekox.reflow.curtain")

        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            layer?.opacity = 0.0
            isHidden = true
            return
        }

        let currentOpacity = layer?.presentation()?.opacity ?? layer?.opacity ?? 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = currentOpacity
        fade.toValue = 0.0
        fade.duration = 0.22
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer?.add(fade, forKey: "nekox.reflow.curtain")

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(240)) { [weak self] in
            guard let self, self.revealGeneration == gen else { return }
            self.layer?.removeAnimation(forKey: "nekox.reflow.curtain")
            self.layer?.opacity = 0.0
            self.isHidden = true
        }
    }
}

private func updateNeonBorderGeometry(
    outerLayer: CALayer?,
    borderLayer: CAShapeLayer,
    bounds: CGRect,
    cornerRadius: CGFloat = 10
) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    borderLayer.frame = bounds
    let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
    if insetRect.width > 1, insetRect.height > 1 {
        let cr = max(0, cornerRadius - 0.5)
        borderLayer.path = CGPath(roundedRect: insetRect, cornerWidth: cr, cornerHeight: cr, transform: nil)
    } else {
        borderLayer.path = nil
    }
    if bounds.width > 1, bounds.height > 1 {
        outerLayer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    } else {
        outerLayer?.shadowPath = nil
    }
    CATransaction.commit()
}

private func applyNeonCardStyle(
    outerLayer: CALayer?,
    clipLayer: CALayer?,
    borderLayer: CAShapeLayer,
    isFocused: Bool,
    glowEnabled: Bool,
    isDark: Bool,
    accentColor: NSColor,
    subtleBorderColor: NSColor,
    backgroundColor: NSColor
) {
    outerLayer?.cornerRadius = 10
    outerLayer?.masksToBounds = false
    outerLayer?.backgroundColor = backgroundColor.cgColor

    clipLayer?.cornerRadius = 10
    clipLayer?.masksToBounds = true
    clipLayer?.backgroundColor = backgroundColor.cgColor

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if isFocused && glowEnabled {
        let brightCore = accentColor.blended(withFraction: isDark ? 0.30 : 0.16, of: .white) ?? accentColor
        borderLayer.lineWidth = 1.0
        borderLayer.strokeColor = brightCore.withAlphaComponent(0.95).cgColor
        borderLayer.shadowColor = accentColor.cgColor
        borderLayer.shadowOffset = .zero
        borderLayer.shadowRadius = isDark ? 5.5 : 3.8
        borderLayer.shadowOpacity = isDark ? 0.92 : 0.68

        outerLayer?.shadowColor = accentColor.cgColor
        outerLayer?.shadowOffset = .zero
        outerLayer?.shadowRadius = isDark ? 8.5 : 6.5
        outerLayer?.shadowOpacity = isDark ? 0.72 : 0.56
    } else if isFocused {
        borderLayer.lineWidth = 1.25
        borderLayer.strokeColor = accentColor.withAlphaComponent(isDark ? 0.80 : 0.72).cgColor
        borderLayer.shadowOpacity = 0

        outerLayer?.shadowOpacity = 0
    } else {
        borderLayer.lineWidth = 0.75
        borderLayer.strokeColor = subtleBorderColor.withAlphaComponent(0.65).cgColor
        borderLayer.shadowOpacity = 0

        outerLayer?.shadowOpacity = 0
    }
    CATransaction.commit()
}

private protocol ReflowCard: NSView {
    var reflowCurtain: ReflowCurtainView { get }
}

private final class SplitPaneContainerView: NSView, ReflowCard {
    let paneID: UUID
    let contentView: NSView
    private let clipView = NSView()
    private let neonBorderLayer = CAShapeLayer()
    let reflowCurtain = ReflowCurtainView()
    var onMouseDown: ((UUID) -> Void)?
    var ownsContentView: Bool { contentView.superview === clipView }

    init(paneID: UUID, contentView: NSView) {
        self.paneID = paneID
        self.contentView = contentView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = false

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = 10
        clipView.layer?.masksToBounds = true
        clipView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clipView)

        contentView.removeFromSuperview()
        contentView.wantsLayer = true
        contentView.layer?.zPosition = 0
        contentView.translatesAutoresizingMaskIntoConstraints = false
        clipView.addSubview(contentView)

        reflowCurtain.translatesAutoresizingMaskIntoConstraints = false
        clipView.addSubview(reflowCurtain)

        neonBorderLayer.fillColor = nil
        neonBorderLayer.zPosition = 50
        neonBorderLayer.masksToBounds = false
        clipView.layer?.addSublayer(neonBorderLayer)

        NSLayoutConstraint.activate([
            clipView.topAnchor.constraint(equalTo: topAnchor),
            clipView.leadingAnchor.constraint(equalTo: leadingAnchor),
            clipView.trailingAnchor.constraint(equalTo: trailingAnchor),
            clipView.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentView.topAnchor.constraint(equalTo: clipView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),

            reflowCurtain.topAnchor.constraint(equalTo: clipView.topAnchor),
            reflowCurtain.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            reflowCurtain.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            reflowCurtain.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),
        ])
    }

    override func layout() {
        super.layout()
        updateNeonBorderGeometry(outerLayer: layer, borderLayer: neonBorderLayer, bounds: bounds)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(paneID)
        super.mouseDown(with: event)
    }

    func applyStyle(
        isFocused: Bool,
        showsSplitBorder: Bool,
        isSidebarFocused: Bool,
        glowEnabled: Bool,
        isDark: Bool,
        accentColor: NSColor,
        subtleBorderColor: NSColor,
        backgroundColor: NSColor,
        animated _: Bool = false
    ) {
        contentView.alphaValue = 1.0
        let paneFocused: Bool
        if isSidebarFocused {
            paneFocused = false
        } else if showsSplitBorder {
            paneFocused = isFocused
        } else {
            paneFocused = true
        }
        applyNeonCardStyle(
            outerLayer: layer,
            clipLayer: clipView.layer,
            borderLayer: neonBorderLayer,
            isFocused: paneFocused,
            glowEnabled: glowEnabled,
            isDark: isDark,
            accentColor: accentColor,
            subtleBorderColor: subtleBorderColor,
            backgroundColor: backgroundColor
        )
        updateNeonBorderGeometry(outerLayer: layer, borderLayer: neonBorderLayer, bounds: bounds)
    }
}

private final class SinglePaneCardView: NSView, ReflowCard {
    let contentView: NSView
    private let clipView = NSView()
    private let neonBorderLayer = CAShapeLayer()
    let reflowCurtain = ReflowCurtainView()
    var ownsContentView: Bool { contentView.superview === clipView }

    init(frame: NSRect = .zero, contentView: NSView) {
        self.contentView = contentView
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = false

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = 10
        clipView.layer?.masksToBounds = true
        clipView.frame = CGRect(origin: .zero, size: frame.size)
        clipView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clipView)

        contentView.removeFromSuperview()
        contentView.wantsLayer = true
        contentView.layer?.zPosition = 0
        contentView.frame = CGRect(origin: .zero, size: frame.size)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        clipView.addSubview(contentView)

        reflowCurtain.translatesAutoresizingMaskIntoConstraints = false
        clipView.addSubview(reflowCurtain)

        neonBorderLayer.fillColor = nil
        neonBorderLayer.zPosition = 50
        neonBorderLayer.masksToBounds = false
        clipView.layer?.addSublayer(neonBorderLayer)

        NSLayoutConstraint.activate([
            clipView.topAnchor.constraint(equalTo: topAnchor),
            clipView.leadingAnchor.constraint(equalTo: leadingAnchor),
            clipView.trailingAnchor.constraint(equalTo: trailingAnchor),
            clipView.bottomAnchor.constraint(equalTo: bottomAnchor),

            contentView.topAnchor.constraint(equalTo: clipView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),

            reflowCurtain.topAnchor.constraint(equalTo: clipView.topAnchor),
            reflowCurtain.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            reflowCurtain.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            reflowCurtain.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),
        ])
    }

    override func layout() {
        super.layout()
        updateNeonBorderGeometry(outerLayer: layer, borderLayer: neonBorderLayer, bounds: bounds)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyStyle(
        palette: NekoxThemePalette,
        isTerminalFocused: Bool,
        isSidebarFocused _: Bool,
        glowEnabled: Bool,
        accentColor: NSColor,
        animated _: Bool = false
    ) {
        contentView.alphaValue = 1.0
        applyNeonCardStyle(
            outerLayer: layer,
            clipLayer: clipView.layer,
            borderLayer: neonBorderLayer,
            isFocused: isTerminalFocused,
            glowEnabled: glowEnabled,
            isDark: palette.isDark,
            accentColor: accentColor,
            subtleBorderColor: palette.borderSubtle.nsColor,
            backgroundColor: palette.bgTerminal.nsColor
        )
        updateNeonBorderGeometry(outerLayer: layer, borderLayer: neonBorderLayer, bounds: bounds)
    }
}

private final class ProportionalSplitView: NSSplitView {
    var targetRatio: CGFloat = 0.5
    var dividerColorOverride: NSColor = .clear {
        didSet { needsDisplay = true }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        wantsLayer = true
        layer?.masksToBounds = false
    }

    override var dividerColor: NSColor {
        .clear
    }

    override var dividerThickness: CGFloat {
        6.0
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

private final class ReconnectingPillView: NSView {
    private let spinner = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")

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
            visible ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
            return
        }
        if visible {
            alphaValue = 0.0
            isHidden = false
            spinner.startAnimation(nil)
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
                    self.spinner.stopAnimation(nil)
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
    private let effectView = NSVisualEffectView()
    private let tintView = NSView()
    private let statusDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let closeButton = NSButton()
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

        let textStack = NSStackView(views: [titleLabel, bodyLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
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

    func present(event: NotificationEvent, palette: NekoxThemePalette, durationMs: Int = 5500) {
        currentEvent = event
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
    private let titleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        hintLabel.font = .systemFont(ofSize: 12)
        refreshCopy()

        let stack = NSStackView(views: [titleLabel, hintLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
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

    func refreshCopy() {
        titleLabel.stringValue = L10n.s("未打开任何终端", "No Open Terminal")
        hintLabel.stringValue = L10n.s(
            "⌘F 快速跳转  ·  ⌘T 新建终端",
            "⌘F Quick Jump  ·  ⌘T New Terminal"
        )
    }

    func applyPalette(_ palette: NekoxThemePalette) {
        refreshCopy()
        layer?.backgroundColor = palette.bgTerminal.nsColor.cgColor
        titleLabel.textColor = palette.textPrimary.nsColor
        hintLabel.textColor = palette.textSecondary.nsColor
    }
}

@MainActor
public final class StageViewController: NSViewController, NSSplitViewDelegate {
    public let pool: TabSurfacePool
    public let themeRegistry: ThemeRegistry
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
                updateActivePaneStyles(animated: false)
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
    public var onNewTab: (() -> Void)?
    public var onNotificationToastClicked: ((String) -> Void)?

    private let headerContainer = WindowDragHeaderContainer()
    private var tabBarHost: NSHostingView<TabBarView>?
    private let stageHost = NSView()
    private let loadingOverlay = LoadingOverlayView()
    private let reconnectingPill = ReconnectingPillView()
    private let notificationToast = NotificationToastView()
    private var queuedToasts: [NotificationEvent] = []
    /// Asked before each queued toast. When it says no, `onQueuedToastsUnseen` gets the ones still waiting.
    var canUserSeeToasts: () -> Bool = { true }
    var onQueuedToastsUnseen: (([NotificationEvent]) -> Void)?
    private let hoverLinkPill = HoverLinkPillView()
    private var imagesPanelHost: PaneImagesPanelHost?
    var paneDocuments: PaneDocumentsModel? {
        didSet { paneDocuments?.onChange = { [weak self] in self?.refreshTabBar() } }
    }
    var onOpenDocuments: (() -> Void)?
    public var paneImages: PaneImagesModel? {
        didSet {
            paneImages?.visiblePaneKeys = { [weak self] in self?.pool.visibleItemKeys ?? [] }
            paneImages?.onChange = { [weak self] in self?.refreshTabBar() }
        }
    }
    public var onEnlargeImage: (() -> Void)?
    private let emptyPlaceholder = EmptyStagePlaceholderView()
    private let overlayHostView = NSView()
    private var overlayHostingView: NSHostingView<AnyView>?
    private var overlayAnimationGeneration: UInt64 = 0

    private var paneContainers: [UUID: SplitPaneContainerView] = [:]
    private var tmuxPaneContainers: [String: SplitPaneContainerView] = [:]
    private var dockedPaneContainers: [UUID: SplitPaneContainerView] = [:]
    private var singlePaneCards: [UUID: SinglePaneCardView] = [:]
    private var activeSplitRootView: NSView?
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
    private var mountedLocalRoot: SplitNode<UUID>?
    private var mountedTmuxRoot: SplitNode<String>?
    private var mountedDockedRoot: SplitNode<UUID>?
    private var pendingColdEntranceAfterLoading = false
    private var wasLoadingOverlayVisible = false
    private var loadingDelayTask: Task<Void, Never>?
    private var reconnectingDelayTask: Task<Void, Never>?
    private var isHandlingSplitResize = false
    private var lastFittedStageSize: CGSize = .zero
    private var currentHoverURL: String?
    private nonisolated(unsafe) var clickMonitor: Any?
    private nonisolated(unsafe) var flagsMonitor: Any?
    private nonisolated(unsafe) var resignActiveObserver: NSObjectProtocol?
    private var isCommandBadgesVisible: Bool = false
    private var commandHoldDelayTask: Task<Void, Never>?
    /// The curtains belong to the last change that began. What an earlier one still planned uncovers nothing.
    private var curtainOwner = 0
    private var isHoldingStageReflow: Bool = false
    /// Everything that was covered and not uncovered yet. The user can be at another tab by then.
    private let coveredCards = NSHashTable<NSView>.weakObjects()
    /// The panes that wait for their new size after a split, a zoom or the end of one.
    private var splitCurtains: [UUID: any ReflowCard] = [:]
    /// Until when they slide to their place, and how long they may be covered.
    private var slide = (end: ContinuousClock.now, limit: ContinuousClock.now)
    private let reflowLimit = ReflowLimit()
    private nonisolated(unsafe) var stageReflowDeadline: Task<Void, Never>?
    private nonisolated(unsafe) var interactiveReflowEndTask: Task<Void, Never>?
    public private(set) var terminalFocusGlowEnabled: Bool = true
    public private(set) var terminalFocusGlowColor: String = NekoxConfig.defaultTerminalFocusGlowColor

    public func applyTerminalGlowConfig(enabled: Bool, color: String) {
        terminalFocusGlowEnabled = enabled
        terminalFocusGlowColor = color
        updateActivePaneStyles(animated: false)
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
        let size = stageHost.bounds.size
        guard size.width > 10, size.height > 10, size != lastFittedStageSize else { return }
        if isHoldingStageReflow || view.window?.inLiveResize == true {
            if !isHoldingStageReflow {
                beginStageReflowTransition(holdFitToSize: true)
            }
            return
        }
        if lastFittedStageSize != .zero,
           abs(size.width - lastFittedStageSize.width) >= 6 || abs(size.height - lastFittedStageSize.height) >= 6
        {
            beginInteractiveStageReflow(debounceMs: 90, settleMs: 95)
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

    public func setOverlayView(_ overlay: AnyView?) {
        guard isViewLoaded else { return }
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
        currentActiveStageView = nil
        pool.terminateAll()
        activeSplitRootView?.removeFromSuperview()
        activeSplitRootView = nil
        for card in singlePaneCards.values {
            card.removeFromSuperview()
        }
        singlePaneCards.removeAll()
        paneContainers.removeAll()
        tmuxPaneContainers.removeAll()
        mountedSlotID = nil
        mountedTabID = nil
        mountedLocalRoot = nil
        mountedTmuxRoot = nil
    }

    public func applyTheme() {
        colorTerminals()
        let palette = themeRegistry.activePalette
        view.layer?.backgroundColor = palette.bgHeader.nsColor.cgColor
        headerContainer.layer?.backgroundColor = palette.bgHeader.nsColor.cgColor
        stageHost.layer?.backgroundColor = NSColor.clear.cgColor
        emptyPlaceholder.applyPalette(palette)
        updateDividerColors(in: stageHost, color: .clear)
        hoverLinkPill.configure(url: currentHoverURL, palette: tabPalette)
        notificationToast.applyTheme(palette: palette)
        for case let slot as AxonTerminalSlot in pool.activeSurfaceSlots() {
            slot.copyModeView?.refreshTheme()
        }
        updateActivePaneStyles(animated: false)
        updateLoadingOverlay()
        refreshTabBar()
    }

    /// Shows the events one after another. A newer event replaces a waiting one of the same pane.
    public func queueNotificationToasts(_ events: [NotificationEvent]) {
        guard isViewLoaded else { return }
        for event in events {
            queuedToasts.removeAll { $0.itemKey == event.itemKey }
            queuedToasts.append(event)
        }
        showNextQueuedToastIfIdle()
    }

    private func showNextQueuedToastIfIdle() {
        guard notificationToast.isHidden, !queuedToasts.isEmpty else { return }
        guard canUserSeeToasts() else {
            let unseen = queuedToasts
            queuedToasts = []
            onQueuedToastsUnseen?(unseen)
            return
        }
        let event = queuedToasts.removeFirst()
        showNotificationToast(event, durationMs: queuedToasts.isEmpty ? 5500 : 3000)
    }

    var toastTitleForTesting: String? {
        notificationToast.isHidden ? nil : notificationToast.titleForTesting
    }

    func dismissToastForTesting() {
        notificationToast.dismiss(animated: false)
    }

    public func showNotificationToast(_ event: NotificationEvent, durationMs: Int = 5500) {
        guard isViewLoaded else { return }
        // A short note must not swallow an alert. Show the alert again afterwards.
        if event.itemKey.isEmpty, let covered = notificationToast.visibleEvent, !covered.itemKey.isEmpty {
            queuedToasts.insert(covered, at: 0)
        }
        notificationToast.onDismissed = { [weak self] in
            self?.showNextQueuedToastIfIdle()
        }
        notificationToast.onClick = { [weak self] itemKey in
            self?.onNotificationToastClicked?(itemKey)
        }
        notificationToast.present(event: event, palette: themeRegistry.activePalette, durationMs: durationMs)
    }

    public func beginStageReflowTransition(holdFitToSize: Bool = true) {
        interactiveReflowEndTask?.cancel()
        interactiveReflowEndTask = nil
        guard isViewLoaded else { return }
        isHoldingStageReflow = holdFitToSize
        // Not every beginning has an end: going to full screen can fail, for one.
        stageReflowDeadline?.cancel()
        reflowLimit.extend()
        stageReflowDeadline = Task { @MainActor [weak self, reflowLimit] in
            guard (try? await reflowLimit.wait { self?.view.window }) != nil else { return }
            self?.endStageReflowTransition()
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        curtainOwner += 1
        splitCurtains = [:]
        for slot in pool.activeSurfaceSlots() {
            (slot as? AxonTerminalSlot)?.endSync()
            (slot as? TmuxCCSlot)?.endSync()
        }
        for card in collectVisibleCards(in: stageHost) {
            card.reflowCurtain.cover(palette: tabPalette, limit: reflowLimit)
            coveredCards.add(card)
        }
    }

    private func uncoverCards(animated: Bool) {
        for case let card as any ReflowCard in coveredCards.allObjects {
            card.reflowCurtain.reveal(animated: animated && !card.isHiddenOrHasHiddenAncestor)
        }
        coveredCards.removeAllObjects()
    }

    public func beginInteractiveStageReflow(debounceMs: Int = 140, settleMs: Int = 95) {
        guard isViewLoaded else { return }
        if !isHoldingStageReflow {
            beginStageReflowTransition(holdFitToSize: true)
        }
        reflowLimit.extend()
        interactiveReflowEndTask?.cancel()
        interactiveReflowEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(debounceMs))
            guard !Task.isCancelled, let self else { return }
            self.endStageReflowTransition(settleMs: settleMs)
        }
    }

    public func endStageReflowTransition(settleMs: Int = 95) {
        interactiveReflowEndTask?.cancel()
        interactiveReflowEndTask = nil
        stageReflowDeadline?.cancel()
        stageReflowDeadline = nil
        // The terminals settle first, and then all of them are uncovered at once.
        reflowLimit.extend()
        isHoldingStageReflow = false
        guard isViewLoaded else { return }
        lastFittedStageSize = stageHost.bounds.size
        let activeSlots = pool.activeSurfaceSlots()
        activeSlots.forEach { $0.fitToSize() }
        curtainOwner += 1
        splitCurtains = [:]
        let owner = curtainOwner
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            uncoverCards(animated: false)
            return
        }

        let revealAll: @MainActor () -> Void = { [weak self] in
            guard let self, self.curtainOwner == owner else { return }
            self.uncoverCards(animated: true)
        }

        // A split can have begun just before.
        let now = ContinuousClock.now
        let earliest = max(now + .milliseconds(settleMs), slide.end)
        let latest = max(now + .milliseconds(max(settleMs + 140, 240)), slide.limit)
        if activeSlots.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(until: earliest)
                revealAll()
            }
            return
        }

        var remaining = activeSlots.count
        var minElapsed = false
        var didReveal = false
        let tryReveal: @MainActor () -> Void = {
            guard !didReveal, minElapsed, remaining <= 0 else { return }
            didReveal = true
            revealAll()
        }

        for slot in activeSlots {
            let onSettled: @MainActor () -> Void = {
                remaining -= 1
                tryReveal()
            }
            if let ccSlot = slot as? TmuxCCSlot {
                ccSlot.syncViewportNowAndRehydrate(isEntering: false, onSettled: onSettled)
            } else if let axonSlot = slot as? AxonTerminalSlot {
                axonSlot.syncViewportNowAndWait(onSettled: onSettled)
            } else if let localSlot = slot as? LocalTerminalSlot {
                localSlot.syncViewportNowAndWait(onSettled: onSettled)
            } else {
                remaining -= 1
            }
        }

        Task { @MainActor in
            try? await Task.sleep(until: earliest)
            minElapsed = true
            tryReveal()
        }
        Task { @MainActor in
            try? await Task.sleep(until: latest)
            guard !didReveal else { return }
            didReveal = true
            revealAll()
        }
    }

    private func collectVisibleCards(in root: NSView) -> [any ReflowCard] {
        root.subviews.filter { !$0.isHidden }.flatMap { view in
            (view as? any ReflowCard).map { [$0] } ?? collectVisibleCards(in: view)
        }
    }

    /// Takes the view of an earlier layout away. A single pane is the whole layout, and by now it can be a part of the new one.
    private func discard(_ view: NSView?) {
        guard let view else { return }
        if let root = activeSplitRootView, view.isDescendant(of: root) { return }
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

    /// The colours of what is in the tab. The tabs themselves and what is around them have those of the app.
    private var tabPalette: NekoxThemePalette { themeRegistry.palette(for: pool.activeTab) }

    /// Also in tabs that are not in front: programs there can ask for the colours at any time.
    private func colorTerminals() {
        guard themeRegistry.tabThemes != nil else { return }
        func color(_ view: NSView, _ palette: NekoxThemePalette) {
            if let terminal = view as? LinkTerminalView {
                terminal.palette = palette
                terminal.applyPalette()
            }
            view.subviews.forEach { color($0, palette) }
        }
        for tab in pool.tabs {
            let palette = themeRegistry.palette(for: tab)
            for slot in tab.slots + [pool.activeSlot(for: tab)].compactMap(\.self) { if let view = slot.nsView { color(view, palette) } }
        }
    }

    public func refreshUI() {
        guard isViewLoaded else { return }
        let shouldRefocus: Bool = {
            guard focusZone == .terminal,
                  let tab = pool.activeTab,
                  let activeView = pool.activeSlot(for: tab)?.nsView
            else { return false }
            return view.window?.firstResponder !== activeView
        }()
        renderActiveTab(focusTerminal: shouldRefocus)
        refreshTabBar()
        updateLoadingOverlay()
    }

    private func refreshImagesPanel() {
        guard let model = paneImages, model.isOpen, !model.isViewing, !model.images.isEmpty else {
            imagesPanelHost?.removeFromSuperview()
            imagesPanelHost = nil
            return
        }
        let panel = PaneImagesPanel(model: model, palette: tabPalette) { [weak self] in self?.onEnlargeImage?() }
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
                state: item?.state,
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
            activePaneDisplayID: paneInfo.map { AgentRowView.displayPaneID(for: $0.fullID) },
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

        tabBar.imageCount = paneImages?.images.count ?? 0
        tabBar.isImagesPanelOpen = paneImages?.isOpen ?? false
        tabBar.onToggleImages = { [weak self] in self?.paneImages?.toggle() }
        let documentKey = paneInfo?.isAxon == true ? pool.focusedItemKey : nil
        tabBar.documentCount = paneDocuments?.documents(in: documentKey).count ?? 0
        tabBar.hasNewDocuments = paneDocuments?.hasNew(in: documentKey) ?? false
        tabBar.onOpenDocuments = { [weak self] in self?.onOpenDocuments?() }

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

        view.addSubview(headerContainer)
        view.addSubview(stageHost)
        view.addSubview(emptyPlaceholder)
        view.addSubview(loadingOverlay)
        view.addSubview(reconnectingPill)
        view.addSubview(hoverLinkPill)
        view.addSubview(overlayHostView)
        // Overlays report through toasts too.
        view.addSubview(notificationToast)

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

            loadingOverlay.topAnchor.constraint(equalTo: stageHost.topAnchor),
            loadingOverlay.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
            loadingOverlay.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
            loadingOverlay.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),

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

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        colorTerminals()
        defer {
            // A split or another tab can have brought new terminals.
            colorTerminals()
            if themeRegistry.tabThemes != nil { updateActivePaneStyles() }
        }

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
            activeSplitRootView?.removeFromSuperview()
            activeSplitRootView = nil
            currentActiveStageView = nil
            for card in singlePaneCards.values {
                card.isHidden = true
            }
            pruneOrphanSinglePaneCards()
            mountedTabID = nil
            mountedItemKey = nil
            mountedSlotID = nil
            mountedLocalRoot = nil
            mountedTmuxRoot = nil
            mountedDockedRoot = nil
            pendingColdEntranceAfterLoading = false
            emptyPlaceholder.isHidden = false
            loadingOverlay.hideImmediately()
            reconnectingPill.isHidden = true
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
        let previousSplitView = activeSplitRootView
        let previousSlotFrames = didChangeTab ? [:] : captureVisibleSlotFrames()
        var didChangeSameTabLayout = false
        var incomingStageView: NSView?
        var detachedSplitForFade: NSView?

        if let dockedTree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            for card in singlePaneCards.values where card !== transitioningOutView && card !== pendingRevealPreviousView {
                card.isHidden = true
            }
            let effectiveRoot: SplitNode<UUID> = {
                if let zoomed = tab.zoomedDockedPaneID,
                   dockedTree.paneCount > 1,
                   dockedTree.root.contains(zoomed)
                {
                    return .leaf(zoomed)
                }
                return dockedTree.root
            }()
            if mountedTabID != tab.id || mountedDockedRoot != effectiveRoot || activeSplitRootView == nil {
                if !didChangeTab {
                    didChangeSameTabLayout = true
                }
                if let oldSplit = activeSplitRootView {
                    detachedSplitForFade = oldSplit
                    activeSplitRootView = nil
                }
                for slotID in tab.dockedSlots.keys {
                    if let stale = singlePaneCards.removeValue(forKey: slotID) {
                        stale.removeFromSuperview()
                    }
                }
                pruneOrphanDockedPaneContainers()
                if let rootView = buildDockedSplitView(from: effectiveRoot, in: tab) {
                    rootView.wantsLayer = true
                    rootView.translatesAutoresizingMaskIntoConstraints = false
                    stageHost.addSubview(rootView)
                    rootView.frame = stageHost.bounds
                    NSLayoutConstraint.activate([
                        rootView.topAnchor.constraint(equalTo: stageHost.topAnchor),
                        rootView.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
                        rootView.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
                        rootView.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
                    ])
                    activeSplitRootView = rootView
                    stageHost.layoutSubtreeIfNeeded()
                    if stageHost.bounds.width > 10 {
                        applySplitDividerPositions(in: rootView)
                    }
                    let skipExtraFit = didChangeSameTabLayout
                    DispatchQueue.main.async { [weak self, weak rootView] in
                        guard let self, let rootView, rootView.superview === self.stageHost else { return }
                        self.applySplitDividerPositions(in: rootView)
                        self.pool.syncVisibility()
                        if !skipExtraFit {
                            for slot in self.pool.activeSurfaceSlots() {
                                slot.fitToSize()
                            }
                        }
                        if self.focusZone == .terminal {
                            self.focusActiveTerminal()
                        } else {
                            self.syncSplitSurfaceCursors()
                        }
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(50))
                            guard let self else { return }
                            self.syncSplitSurfaceCursors()
                        }
                    }
                }
                mountedTabID = tab.id
                mountedSlotID = nil
                mountedLocalRoot = nil
                mountedTmuxRoot = nil
                mountedDockedRoot = effectiveRoot
            }
            incomingStageView = activeSplitRootView
            updateActivePaneStyles()
        } else {
        switch tab.kind {
        case .localNative:
            for card in singlePaneCards.values where card !== transitioningOutView && card !== pendingRevealPreviousView {
                card.isHidden = true
            }
            if let root = tab.splitTree?.root {
                let effectiveRoot: SplitNode<UUID> = {
                    if let zoomed = tab.zoomedLocalPaneID,
                       (tab.splitTree?.paneCount ?? 0) > 1,
                       root.contains(zoomed)
                    {
                        return .leaf(zoomed)
                    }
                    return root
                }()
                if mountedTabID != tab.id || mountedLocalRoot != effectiveRoot {
                    if !didChangeTab {
                        didChangeSameTabLayout = true
                    }
                    if let oldSplit = activeSplitRootView {
                        detachedSplitForFade = oldSplit
                        activeSplitRootView = nil
                    }
                    for slotID in tab.localSlots.keys {
                        if let stale = singlePaneCards.removeValue(forKey: slotID) {
                            stale.removeFromSuperview()
                        }
                    }
                    pruneOrphanPaneContainers()
                    if let rootView = buildSplitView(from: effectiveRoot, in: tab) {
                        rootView.wantsLayer = true
                        rootView.translatesAutoresizingMaskIntoConstraints = false
                        stageHost.addSubview(rootView)
                        rootView.frame = stageHost.bounds
                        NSLayoutConstraint.activate([
                            rootView.topAnchor.constraint(equalTo: stageHost.topAnchor),
                            rootView.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
                            rootView.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
                            rootView.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
                        ])
                        activeSplitRootView = rootView
                        stageHost.layoutSubtreeIfNeeded()
                        if stageHost.bounds.width > 10 {
                            applySplitDividerPositions(in: rootView)
                        }
                        let skipExtraFit = didChangeSameTabLayout
                        DispatchQueue.main.async { [weak self, weak rootView] in
                            guard let self, let rootView, rootView.superview === self.stageHost else { return }
                            self.applySplitDividerPositions(in: rootView)
                            self.pool.syncVisibility()
                            if !skipExtraFit {
                                self.pool.activeSurfaceSlots().forEach { $0.fitToSize() }
                            }
                            if self.focusZone == .terminal {
                                self.focusActiveTerminal()
                            } else {
                                self.syncSplitSurfaceCursors()
                            }
                            Task { @MainActor [weak self] in
                                try? await Task.sleep(for: .milliseconds(50))
                                guard let self else { return }
                                self.syncSplitSurfaceCursors()
                            }
                        }
                    }
                    mountedTabID = tab.id
                    mountedSlotID = nil
                    mountedLocalRoot = effectiveRoot
                    mountedTmuxRoot = nil
                    mountedDockedRoot = nil
                }
                incomingStageView = activeSplitRootView
                updateActivePaneStyles()
            }

        case .committedTmux, .preview:
            if let tmuxTree = tab.tmuxSplitTree, !tab.tmuxPaneSlots.isEmpty, tmuxTree.paneCount > 1 {
                for card in singlePaneCards.values where card !== transitioningOutView && card !== pendingRevealPreviousView {
                    card.isHidden = true
                }
                let effectiveRoot: SplitNode<String> = {
                    if let zoomed = tab.zoomedRemotePaneID, tmuxTree.root.contains(zoomed) {
                        return .leaf(zoomed)
                    }
                    return tmuxTree.root
                }()
                let sameStructure = mountedTabID == tab.id
                    && (mountedTmuxRoot?.hasSameStructure(as: effectiveRoot) ?? false)
                    && activeSplitRootView != nil
                if !sameStructure {
                    if !didChangeTab {
                        didChangeSameTabLayout = true
                    }
                    if let oldSplit = activeSplitRootView {
                        detachedSplitForFade = oldSplit
                        activeSplitRootView = nil
                    }
                    for slot in tab.tmuxPaneSlots.values {
                        if let stale = singlePaneCards.removeValue(forKey: slot.id) {
                            stale.removeFromSuperview()
                        }
                    }
                    pruneOrphanTmuxPaneContainers()
                    if let rootView = buildTmuxSplitView(from: effectiveRoot, in: tab) {
                        rootView.wantsLayer = true
                        rootView.translatesAutoresizingMaskIntoConstraints = false
                        stageHost.addSubview(rootView)
                        rootView.frame = stageHost.bounds
                        NSLayoutConstraint.activate([
                            rootView.topAnchor.constraint(equalTo: stageHost.topAnchor),
                            rootView.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
                            rootView.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
                            rootView.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
                        ])
                        activeSplitRootView = rootView
                        stageHost.layoutSubtreeIfNeeded()
                        if stageHost.bounds.width > 10 {
                            applySplitDividerPositions(in: rootView)
                        }
                        let skipExtraFit = didChangeSameTabLayout
                        DispatchQueue.main.async { [weak self, weak rootView] in
                            guard let self, let rootView, rootView.superview === self.stageHost else { return }
                            self.applySplitDividerPositions(in: rootView)
                            self.pool.syncVisibility()
                            if !skipExtraFit {
                                self.pool.activeSurfaceSlots().forEach { $0.fitToSize() }
                            }
                            if self.focusZone == .terminal {
                                self.focusActiveTerminal()
                            } else {
                                self.syncSplitSurfaceCursors()
                            }
                            Task { @MainActor [weak self] in
                                try? await Task.sleep(for: .milliseconds(50))
                                guard let self else { return }
                                self.syncSplitSurfaceCursors()
                            }
                        }
                    }
                    mountedTabID = tab.id
                    mountedSlotID = nil
                    mountedLocalRoot = nil
                    mountedTmuxRoot = effectiveRoot
                    mountedDockedRoot = nil
                } else if view.window?.inLiveResize != true,
                          case .split = effectiveRoot,
                          let existingRoot = activeSplitRootView,
                          (mountedTmuxRoot?.hasMateriallyDifferentRatios(from: effectiveRoot, tolerance: 0.035) ?? false)
                {
                    updateSplitDividerRatios(in: existingRoot, from: effectiveRoot)
                    mountedTmuxRoot = effectiveRoot
                }
                incomingStageView = activeSplitRootView
                updateActivePaneStyles()
            } else {
                if let oldSplit = activeSplitRootView {
                    if !didChangeTab {
                        didChangeSameTabLayout = true
                    }
                    detachedSplitForFade = oldSplit
                    activeSplitRootView = nil
                }
                guard let slot = pool.activeSlot(for: tab), let contentView = slot.nsView else {
                    detachedSplitForFade?.removeFromSuperview()
                    for card in singlePaneCards.values {
                        card.isHidden = true
                    }
                    pruneOrphanSinglePaneCards()
                    currentActiveStageView = nil
                    mountedTabID = tab.id
                    mountedSlotID = nil
                    mountedLocalRoot = nil
                    mountedTmuxRoot = nil
                    mountedDockedRoot = nil
                    updateLoadingOverlay()
                    return
                }
                let keyPrefix = "\(tab.id.uuidString):"
                tmuxPaneContainers = tmuxPaneContainers.filter { !$0.key.hasPrefix(keyPrefix) }

                for (cardSlotID, card) in singlePaneCards
                    where cardSlotID != slot.id && card !== transitioningOutView && card !== pendingRevealPreviousView
                {
                    card.isHidden = true
                }

                let card: SinglePaneCardView
                if let existing = singlePaneCards[slot.id],
                   existing.contentView === contentView,
                   existing.ownsContentView
                {
                    // Keep the live Metal surface mounted across tab switches & preview promotion (zero flash).
                    card = existing
                    card.applyStyle(
                        palette: tabPalette,
                        isTerminalFocused: focusZone == .terminal,
                        isSidebarFocused: focusZone == .sidebar,
                        glowEnabled: terminalFocusGlowEnabled,
                        accentColor: resolvedTerminalFocusAccent(for: tabPalette),
                        animated: false
                    )
                    card.isHidden = false
                    if card.bounds.size != stageHost.bounds.size {
                        card.layoutSubtreeIfNeeded()
                    }
                } else {
                    if let stale = singlePaneCards.removeValue(forKey: slot.id) {
                        stale.removeFromSuperview()
                    }
                    let created = SinglePaneCardView(frame: stageHost.bounds, contentView: contentView)
                    created.applyStyle(
                        palette: tabPalette,
                        isTerminalFocused: focusZone == .terminal,
                        isSidebarFocused: focusZone == .sidebar,
                        glowEnabled: terminalFocusGlowEnabled,
                        accentColor: resolvedTerminalFocusAccent(for: tabPalette),
                        animated: false
                    )
                    created.translatesAutoresizingMaskIntoConstraints = false
                    stageHost.addSubview(created)
                    NSLayoutConstraint.activate([
                        created.topAnchor.constraint(equalTo: stageHost.topAnchor),
                        created.leadingAnchor.constraint(equalTo: stageHost.leadingAnchor),
                        created.trailingAnchor.constraint(equalTo: stageHost.trailingAnchor),
                        created.bottomAnchor.constraint(equalTo: stageHost.bottomAnchor),
                    ])
                    singlePaneCards[slot.id] = created
                    created.frame = stageHost.bounds
                    stageHost.layoutSubtreeIfNeeded()
                    card = created
                }
                card.isHidden = false
                incomingStageView = card
                pruneOrphanSinglePaneCards()
                let wasAnySplit = (mountedTmuxRoot != nil || mountedDockedRoot != nil)
                let skipExtraFit = didChangeSameTabLayout
                mountedTabID = tab.id
                mountedSlotID = slot.id
                mountedLocalRoot = nil
                mountedTmuxRoot = nil
                mountedDockedRoot = nil
                if wasAnySplit {
                    card.frame = stageHost.bounds
                    stageHost.layoutSubtreeIfNeeded()
                    DispatchQueue.main.async { [weak self, weak slot] in
                        guard let self else { return }
                        self.pool.syncVisibility()
                        if !skipExtraFit, let slot {
                            slot.fitToSize()
                            if let ccSlot = slot as? TmuxCCSlot {
                                ccSlot.syncViewportNowAndRehydrate()
                            }
                        }
                        if self.focusZone == .terminal {
                            self.focusActiveTerminal()
                        } else {
                            self.syncSplitSurfaceCursors()
                        }
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(50))
                            guard let self else { return }
                            self.syncSplitSurfaceCursors()
                        }
                    }
                }
            }
        }
        }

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
            transitioningOutView = nil
            currentActiveStageView = incomingStageView
            stageHost.layoutSubtreeIfNeeded()
            animateSameTabSplitTransition(
                previousFrames: previousSlotFrames,
                currentViews: currentVisibleSlotViews(for: tab),
                tab: tab
            )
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
            if let prevOut = transitioningOutView {
                prevOut.layer?.removeAnimation(forKey: "nekox.stage.transition")
                prevOut.layer?.opacity = 1.0
                prevOut.layer?.transform = CATransform3DIdentity
                prevOut.layer?.zPosition = 0
                if prevOut !== fadingOutSplitView {
                    prevOut.isHidden = true
                }
                transitioningOutView = nil
            }
            if let prevFade = fadingOutSplitView {
                discard(prevFade)
                fadingOutSplitView = nil
            }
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

    private func captureVisibleSlotFrames() -> [UUID: CGRect] {
        var frames: [UUID: CGRect] = [:]
        guard isViewLoaded, stageHost.bounds.width > 10 else { return frames }

        for (slotID, container) in dockedPaneContainers where container.superview != nil && !container.isHidden {
            frames[slotID] = container.convert(container.bounds, to: stageHost)
        }
        for (slotID, container) in paneContainers where container.superview != nil && !container.isHidden {
            frames[slotID] = container.convert(container.bounds, to: stageHost)
        }
        for container in tmuxPaneContainers.values where container.superview != nil && !container.isHidden {
            frames[container.paneID] = container.convert(container.bounds, to: stageHost)
        }
        for (slotID, card) in singlePaneCards where card.superview === stageHost && !card.isHidden {
            frames[slotID] = card.convert(card.bounds, to: stageHost)
        }
        return frames
    }

    private func currentVisibleSlotViews(for tab: ManagedTab) -> [UUID: NSView] {
        var views: [UUID: NSView] = [:]
        if tab.isDockedComposite {
            for slotID in tab.dockedSlots.keys {
                if let container = dockedPaneContainers[slotID], container.superview != nil && !container.isHidden {
                    views[slotID] = container
                }
            }
            return views
        }
        if tab.kind == .localNative {
            for slotID in tab.localSlots.keys {
                if let container = paneContainers[slotID], container.superview != nil && !container.isHidden {
                    views[slotID] = container
                }
            }
            return views
        }
        if let tmuxTree = tab.tmuxSplitTree, !tab.tmuxPaneSlots.isEmpty, tmuxTree.paneCount > 1 {
            for (paneID, slot) in tab.tmuxPaneSlots {
                if let container = tmuxPaneContainers["\(tab.id.uuidString):\(paneID)"],
                   container.superview != nil && !container.isHidden
                {
                    views[slot.id] = container
                }
            }
            return views
        }
        if let slot = pool.activeSlot(for: tab),
           let card = singlePaneCards[slot.id],
           card.superview === stageHost && !card.isHidden
        {
            views[slot.id] = card
        }
        return views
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

    private func resolveSlot(id: UUID, in tab: ManagedTab) -> (any SurfaceSlotHandle)? {
        if let docked = tab.dockedSlots[id] {
            return docked
        }
        if let local = tab.localSlots[id] {
            return local
        }
        if let tmux = tab.tmuxPaneSlots.values.first(where: { $0.id == id }) {
            return tmux
        }
        if let active = pool.activeSlot(for: tab), active.id == id {
            return active
        }
        return nil
    }

    private func triggerSlotReflowSettle(
        slot: (any SurfaceSlotHandle)?,
        isEntering: Bool,
        onSettled: @escaping @MainActor () -> Void
    ) {
        if let ccSlot = slot as? TmuxCCSlot {
            ccSlot.syncViewportNowAndRehydrate(isEntering: isEntering) {
                onSettled()
            }
        } else if let axonSlot = slot as? AxonTerminalSlot {
            axonSlot.syncViewportNowAndWait {
                onSettled()
            }
        } else if let localSlot = slot as? LocalTerminalSlot {
            localSlot.syncViewportNowAndWait {
                onSettled()
            }
        } else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(240))
                onSettled()
            }
        }
    }

    private func animateSameTabSplitTransition(
        previousFrames: [UUID: CGRect],
        currentViews: [UUID: NSView],
        tab: ManagedTab
    ) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              stageHost.bounds.width > 10,
              !previousFrames.isEmpty
        else {
            pool.activeSurfaceSlots().forEach { $0.fitToSize() }
            return
        }

        stageHost.wantsLayer = true
        let stageBounds = stageHost.bounds
        let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
        let palette = tabPalette

        // All panes are covered at once, and none of them is seen before it is where it stays. Then each is uncovered when it is
        // painted for its new size. One on a slow host does not keep the others.
        let curtains = currentViews.compactMapValues { $0 as? any ReflowCard }
        curtainOwner += 1
        let owner = curtainOwner
        slide = (.now + .milliseconds(260), .now + Repaint.limit)
        curtains.values.forEach { card in
            card.reflowCurtain.cover(palette: palette, limit: reflowLimit)
            coveredCards.add(card)
        }
        // While the sidebar, a divider or the edge of the window moves, all of them wait for the end of that.
        splitCurtains = isHoldingStageReflow ? [:] : curtains
        if !isHoldingStageReflow {
            for case let card as any ReflowCard in coveredCards.allObjects where !curtains.values.contains(where: { $0 === card }) {
                card.reflowCurtain.reveal(animated: false)
                coveredCards.remove(card)
            }
        }

        var isInPlace = false
        var painted: Set<UUID> = []
        let uncover: @MainActor (UUID) -> Void = { [weak self] id in
            guard let self, curtainOwner == owner, let card = splitCurtains.removeValue(forKey: id) else { return }
            card.reflowCurtain.reveal(animated: true)
            coveredCards.remove(card)
        }
        Task { @MainActor [weak self, slide] in
            try? await Task.sleep(until: slide.end)
            guard let self else { return }
            if focusZone == .terminal { syncSplitSurfaceCursors() }
            guard curtainOwner == owner else { return }
            isInPlace = true
            painted.forEach(uncover)
        }
        Task { @MainActor [slide] in
            try? await Task.sleep(until: slide.limit)
            curtains.keys.forEach(uncover)
        }

        // A. Entering panes & B. Surviving/reflowing panes
        for (slotID, view) in currentViews {
            // The end of the drag gives all of them their size.
            if !isHoldingStageReflow {
                triggerSlotReflowSettle(
                    slot: resolveSlot(id: slotID, in: tab),
                    isEntering: previousFrames[slotID] == nil,
                    onSettled: {
                        painted.insert(slotID)
                        if isInPlace { uncover(slotID) }
                    }
                )
            }

            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            layer.removeAnimation(forKey: "nekox.split.transition")
            layer.removeAnimation(forKey: "nekox.stage.transition")

            let newFrame = view.convert(view.bounds, to: stageHost)
            if let oldFrame = previousFrames[slotID] {
                let changed = abs(oldFrame.width - newFrame.width) > 2
                    || abs(oldFrame.height - newFrame.height) > 2
                    || abs(oldFrame.minX - newFrame.minX) > 2
                    || abs(oldFrame.minY - newFrame.minY) > 2
                guard changed else { continue }

                let dx = (oldFrame.midX - newFrame.midX) * 0.45
                let dy = (oldFrame.midY - newFrame.midY) * 0.45
                let sx = min(max(oldFrame.width / max(newFrame.width, 1), 0.92), 1.08)
                let sy = min(max(oldFrame.height / max(newFrame.height, 1), 0.92), 1.08)
                let fromTransform = Self.centeredTransform(
                    size: newFrame.size,
                    anchorPoint: layer.anchorPoint,
                    dx: dx,
                    dy: dy,
                    sx: sx,
                    sy: sy
                )

                let moveAnim = CABasicAnimation(keyPath: "transform")
                moveAnim.fromValue = fromTransform
                moveAnim.toValue = CATransform3DIdentity

                let fadeAnim = CABasicAnimation(keyPath: "opacity")
                fadeAnim.fromValue = 0.82
                fadeAnim.toValue = 1.0

                let group = CAAnimationGroup()
                group.animations = [moveAnim, fadeAnim]
                group.duration = 0.26
                group.timingFunction = timing
                layer.opacity = 1.0
                layer.transform = CATransform3DIdentity
                layer.add(group, forKey: "nekox.split.transition")
            } else {
                let dx: CGFloat
                let dy: CGFloat
                if newFrame.width < stageBounds.width * 0.85 {
                    dx = (newFrame.midX >= stageBounds.midX) ? 34.0 : -34.0
                    dy = 0
                } else if newFrame.height < stageBounds.height * 0.85 {
                    dx = 0
                    dy = (newFrame.midY >= stageBounds.midY) ? 28.0 : -28.0
                } else {
                    dx = 0
                    dy = -12.0
                }

                let fromTransform = Self.centeredTransform(
                    size: newFrame.size,
                    anchorPoint: layer.anchorPoint,
                    dx: dx,
                    dy: dy,
                    sx: 0.95,
                    sy: 0.95
                )

                let moveAnim = CABasicAnimation(keyPath: "transform")
                moveAnim.fromValue = fromTransform
                moveAnim.toValue = CATransform3DIdentity

                let fadeAnim = CABasicAnimation(keyPath: "opacity")
                fadeAnim.fromValue = 0.0
                fadeAnim.toValue = 1.0

                let group = CAAnimationGroup()
                group.animations = [moveAnim, fadeAnim]
                group.duration = 0.28
                group.timingFunction = timing
                layer.opacity = 1.0
                layer.transform = CATransform3DIdentity
                layer.add(group, forKey: "nekox.split.transition")
            }
        }

        // C. Departing panes (lightweight GPU ghost card)
        if let hostLayer = stageHost.layer {
            let exitTiming = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
            for (slotID, oldFrame) in previousFrames where currentViews[slotID] == nil {
                let ghost = CALayer()
                ghost.frame = oldFrame
                ghost.backgroundColor = palette.bgTerminal.nsColor.cgColor
                ghost.cornerRadius = 10
                ghost.borderWidth = 1.0
                ghost.borderColor = palette.borderSubtle.nsColor.cgColor
                ghost.zPosition = 3
                ghost.opacity = 0.0
                hostLayer.addSublayer(ghost)

                let outDX: CGFloat
                let outDY: CGFloat
                if oldFrame.width < stageBounds.width * 0.85 {
                    outDX = (oldFrame.midX >= stageBounds.midX) ? 28.0 : -28.0
                    outDY = 0
                } else if oldFrame.height < stageBounds.height * 0.85 {
                    outDX = 0
                    outDY = (oldFrame.midY >= stageBounds.midY) ? 24.0 : -24.0
                } else {
                    outDX = 0
                    outDY = -10.0
                }

                let toTransform = Self.centeredTransform(
                    size: oldFrame.size,
                    anchorPoint: ghost.anchorPoint,
                    dx: outDX,
                    dy: outDY,
                    sx: 0.95,
                    sy: 0.95
                )

                let moveAnim = CABasicAnimation(keyPath: "transform")
                moveAnim.fromValue = CATransform3DIdentity
                moveAnim.toValue = toTransform

                let fadeAnim = CABasicAnimation(keyPath: "opacity")
                fadeAnim.fromValue = 0.78
                fadeAnim.toValue = 0.0

                let group = CAAnimationGroup()
                group.animations = [moveAnim, fadeAnim]
                group.duration = 0.22
                group.timingFunction = exitTiming
                group.fillMode = .forwards
                group.isRemovedOnCompletion = false
                ghost.add(group, forKey: "nekox.split.exit")

                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(240)) { [weak ghost] in
                    ghost?.removeFromSuperlayer()
                }
            }
        }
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
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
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

    private func buildDockedSplitView(from node: SplitNode<UUID>, in tab: ManagedTab) -> NSView? {
        switch node {
        case let .leaf(paneID):
            guard let slot = tab.dockedSlots[paneID], let contentView = slot.nsView else { return nil }
            let container: SplitPaneContainerView
            if let existing = dockedPaneContainers[paneID],
               existing.contentView === contentView,
               existing.ownsContentView
            {
                container = existing
            } else {
                let created = SplitPaneContainerView(paneID: paneID, contentView: contentView)
                created.onMouseDown = { [weak self, weak tab] clickedPaneID in
                    guard let self, let tab else { return }
                    self.pool.focusDockedPane(paneID: clickedPaneID, in: tab.id)
                    self.onFocusTerminal?()
                    self.updateActivePaneStyles()
                    self.refreshTabBar()
                }
                dockedPaneContainers[paneID] = created
                container = created
            }
            container.removeFromSuperview()
            container.translatesAutoresizingMaskIntoConstraints = true
            return container

        case let .split(axis, ratio, first, second):
            guard let firstView = buildDockedSplitView(from: first, in: tab),
                  let secondView = buildDockedSplitView(from: second, in: tab)
            else {
                return buildDockedSplitView(from: first, in: tab) ?? buildDockedSplitView(from: second, in: tab)
            }
            let splitView = ProportionalSplitView()
            splitView.delegate = self
            splitView.isVertical = (axis == .horizontal)
            splitView.dividerStyle = .thin
            splitView.targetRatio = CGFloat(ratio)
            splitView.dividerColorOverride = tabPalette.borderSubtle.nsColor.withAlphaComponent(0.75)
            splitView.addArrangedSubview(firstView)
            splitView.addArrangedSubview(secondView)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)
            return splitView
        }
    }

    private func buildSplitView(from node: SplitNode<UUID>, in tab: ManagedTab) -> NSView? {
        switch node {
        case let .leaf(paneID):
            guard let slot = tab.localSlots[paneID], let contentView = slot.nsView else { return nil }
            let container: SplitPaneContainerView
            if let existing = paneContainers[paneID],
               existing.contentView === contentView,
               existing.ownsContentView
            {
                container = existing
            } else {
                let created = SplitPaneContainerView(paneID: paneID, contentView: contentView)
                created.onMouseDown = { [weak self, weak tab] clickedPaneID in
                    guard let self, let tab else { return }
                    self.pool.focusLocalPane(paneID: clickedPaneID, in: tab.id)
                    self.onFocusTerminal?()
                    self.updateActivePaneStyles()
                }
                paneContainers[paneID] = created
                container = created
            }
            container.removeFromSuperview()
            container.translatesAutoresizingMaskIntoConstraints = true
            return container

        case let .split(axis, ratio, first, second):
            guard let firstView = buildSplitView(from: first, in: tab),
                  let secondView = buildSplitView(from: second, in: tab)
            else {
                return buildSplitView(from: first, in: tab) ?? buildSplitView(from: second, in: tab)
            }
            let splitView = ProportionalSplitView()
            splitView.delegate = self
            splitView.isVertical = (axis == .horizontal)
            splitView.dividerStyle = .thin
            splitView.targetRatio = CGFloat(ratio)
            splitView.dividerColorOverride = tabPalette.borderSubtle.nsColor.withAlphaComponent(0.75)
            splitView.addArrangedSubview(firstView)
            splitView.addArrangedSubview(secondView)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)
            return splitView
        }
    }

    private func buildTmuxSplitView(from node: SplitNode<String>, in tab: ManagedTab) -> NSView? {
        switch node {
        case let .leaf(paneID):
            guard let slot = tab.tmuxPaneSlots[paneID], let contentView = slot.nsView else { return nil }
            let containerKey = "\(tab.id.uuidString):\(paneID)"
            let container: SplitPaneContainerView
            if let existing = tmuxPaneContainers[containerKey],
               existing.contentView === contentView,
               existing.ownsContentView
            {
                container = existing
            } else {
                let created = SplitPaneContainerView(paneID: slot.id, contentView: contentView)
                created.onMouseDown = { [weak self, weak tab] _ in
                    guard let self, let tab else { return }
                    self.pool.focusTmuxPane(paneID: paneID, in: tab.id)
                    self.onFocusTerminal?()
                    self.updateActivePaneStyles()
                    self.refreshTabBar()
                }
                tmuxPaneContainers[containerKey] = created
                container = created
            }
            container.removeFromSuperview()
            container.translatesAutoresizingMaskIntoConstraints = true
            return container

        case let .split(axis, ratio, first, second):
            guard let firstView = buildTmuxSplitView(from: first, in: tab),
                  let secondView = buildTmuxSplitView(from: second, in: tab)
            else {
                return buildTmuxSplitView(from: first, in: tab) ?? buildTmuxSplitView(from: second, in: tab)
            }
            let splitView = ProportionalSplitView()
            splitView.delegate = self
            splitView.isVertical = (axis == .horizontal)
            splitView.dividerStyle = .thin
            splitView.targetRatio = CGFloat(ratio)
            splitView.dividerColorOverride = tabPalette.borderSubtle.nsColor.withAlphaComponent(0.75)
            splitView.addArrangedSubview(firstView)
            splitView.addArrangedSubview(secondView)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
            splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)
            return splitView
        }
    }

    public func splitViewDidResizeSubviews(_: Notification) {
        guard !isHandlingSplitResize else { return }
        isHandlingSplitResize = true
        defer { isHandlingSplitResize = false }
        if isHoldingStageReflow || view.window?.inLiveResize == true {
            return
        }
        if NSApp.currentEvent?.type == .leftMouseDragged {
            beginInteractiveStageReflow(debounceMs: 140, settleMs: 95)
            return
        }
        pool.activeSurfaceSlots().forEach { $0.fitToSize() }
    }

    private func applySplitDividerPositions(in view: NSView) {
        if let splitView = view as? ProportionalSplitView {
            splitView.adjustSubviews()
            let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
            if total > 10 {
                let maxPos = max(1.0, total - splitView.dividerThickness - 1.0)
                let clamped = min(max(total * splitView.targetRatio, 1.0), maxPos)
                splitView.setPosition(clamped, ofDividerAt: 0)
            }
            splitView.layoutSubtreeIfNeeded()
            for subview in splitView.arrangedSubviews {
                applySplitDividerPositions(in: subview)
            }
            return
        }
        for subview in view.subviews {
            applySplitDividerPositions(in: subview)
        }
    }

    private func updateSplitDividerRatios(in view: NSView, from node: SplitNode<String>) {
        guard let splitView = view as? ProportionalSplitView,
              case let .split(_, ratio, first, second) = node,
              splitView.arrangedSubviews.count == 2
        else { return }

        splitView.targetRatio = CGFloat(ratio)
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        let currentFirst = splitView.isVertical
            ? splitView.arrangedSubviews[0].frame.width
            : splitView.arrangedSubviews[0].frame.height
        if total > 10 && abs((currentFirst / total) - CGFloat(ratio)) > 0.035 {
            let maxPos = max(1.0, total - splitView.dividerThickness - 1.0)
            let clamped = min(max(total * CGFloat(ratio), 1.0), maxPos)
            splitView.setPosition(clamped, ofDividerAt: 0)
        }
        updateSplitDividerRatios(in: splitView.arrangedSubviews[0], from: first)
        updateSplitDividerRatios(in: splitView.arrangedSubviews[1], from: second)
    }

    private func pruneOrphanDockedPaneContainers() {
        var livePaneIDs = Set<UUID>()
        for tab in pool.tabs where tab.isDockedComposite {
            livePaneIDs.formUnion(tab.dockedSlots.keys)
        }
        dockedPaneContainers = dockedPaneContainers.filter { livePaneIDs.contains($0.key) }
    }

    private func pruneOrphanPaneContainers() {
        var livePaneIDs = Set<UUID>()
        for tab in pool.tabs where tab.kind == .localNative {
            livePaneIDs.formUnion(tab.localSlots.keys)
        }
        paneContainers = paneContainers.filter { livePaneIDs.contains($0.key) }
    }

    private func pruneOrphanTmuxPaneContainers() {
        var liveKeys = Set<String>()
        for tab in pool.tabs where tab.kind != .localNative {
            for paneID in tab.tmuxPaneSlots.keys {
                liveKeys.insert("\(tab.id.uuidString):\(paneID)")
            }
        }
        tmuxPaneContainers = tmuxPaneContainers.filter { liveKeys.contains($0.key) }
    }

    private func pruneOrphanSinglePaneCards() {
        var liveSlotIDs = Set<UUID>()
        for tab in pool.tabs {
            for slot in tab.localSlots.values { liveSlotIDs.insert(slot.id) }
            for slot in tab.dockedSlots.values { liveSlotIDs.insert(slot.id) }
            if let slot = tab.tmuxSlot { liveSlotIDs.insert(slot.id) }
            for slot in tab.tmuxPaneSlots.values { liveSlotIDs.insert(slot.id) }
        }
        for slot in pool.previewSlotsByHost.values {
            liveSlotIDs.insert(slot.id)
        }
        var deadIDs: [UUID] = []
        for (slotID, card) in singlePaneCards {
            if !liveSlotIDs.contains(slotID) || !card.ownsContentView {
                card.removeFromSuperview()
                deadIDs.append(slotID)
            }
        }
        for id in deadIDs {
            singlePaneCards.removeValue(forKey: id)
        }
    }

    private func updateActivePaneStyles(animated: Bool = false) {
        let palette = tabPalette
        let isTerminalFocused = (focusZone == .terminal)
        let isSidebarFocused = (focusZone == .sidebar)
        let accentColor = resolvedTerminalFocusAccent(for: palette)

        for card in singlePaneCards.values {
            card.applyStyle(
                palette: palette,
                isTerminalFocused: isTerminalFocused,
                isSidebarFocused: isSidebarFocused,
                glowEnabled: terminalFocusGlowEnabled,
                accentColor: accentColor,
                animated: animated
            )
        }

        guard let tab = pool.activeTab else { return }
        if let tree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty {
            let showsSplitBorder = tree.paneCount > 1 && tab.zoomedDockedPaneID == nil
            let focusedID = tree.focusedPaneID
            for paneID in tab.dockedSlots.keys {
                dockedPaneContainers[paneID]?.applyStyle(
                    isFocused: paneID == focusedID,
                    showsSplitBorder: showsSplitBorder,
                    isSidebarFocused: isSidebarFocused,
                    glowEnabled: terminalFocusGlowEnabled,
                    isDark: palette.isDark,
                    accentColor: accentColor,
                    subtleBorderColor: palette.borderSubtle.nsColor,
                    backgroundColor: palette.bgTerminal.nsColor,
                    animated: animated
                )
            }
        } else if tab.kind == .localNative, let tree = tab.splitTree {
            let showsSplitBorder = tree.paneCount > 1 && tab.zoomedLocalPaneID == nil
            let focusedID = tree.focusedPaneID
            for paneID in tab.localSlots.keys {
                paneContainers[paneID]?.applyStyle(
                    isFocused: paneID == focusedID,
                    showsSplitBorder: showsSplitBorder,
                    isSidebarFocused: isSidebarFocused,
                    glowEnabled: terminalFocusGlowEnabled,
                    isDark: palette.isDark,
                    accentColor: accentColor,
                    subtleBorderColor: palette.borderSubtle.nsColor,
                    backgroundColor: palette.bgTerminal.nsColor,
                    animated: animated
                )
            }
        } else if let tree = tab.tmuxSplitTree, !tab.tmuxPaneSlots.isEmpty {
            let showsSplitBorder = tree.paneCount > 1 && tab.zoomedRemotePaneID == nil
            let focusedID = tree.focusedPaneID
            for paneID in tab.tmuxPaneSlots.keys {
                tmuxPaneContainers["\(tab.id.uuidString):\(paneID)"]?.applyStyle(
                    isFocused: paneID == focusedID,
                    showsSplitBorder: showsSplitBorder,
                    isSidebarFocused: isSidebarFocused,
                    glowEnabled: terminalFocusGlowEnabled,
                    isDark: palette.isDark,
                    accentColor: accentColor,
                    subtleBorderColor: palette.borderSubtle.nsColor,
                    backgroundColor: palette.bgTerminal.nsColor,
                    animated: animated
                )
            }
        }
        syncSplitSurfaceCursors()
    }

    private func updateDividerColors(in view: NSView, color: NSColor) {
        if let split = view as? ProportionalSplitView {
            split.dividerColorOverride = color
        }
        for subview in view.subviews {
            updateDividerColors(in: subview, color: color)
        }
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
            let pointInStage = self.stageHost.convert(location, from: nil)
            guard self.stageHost.bounds.contains(pointInStage) else {
                return event
            }

            if self.focusZone != .terminal {
                self.onFocusTerminal?()
            }

            if let tab = self.pool.activeTab {
                if let dockedTree = tab.dockedSplitTree, !tab.dockedSlots.isEmpty, dockedTree.paneCount > 0 {
                    for (paneID, container) in self.dockedPaneContainers where tab.dockedSlots[paneID] != nil {
                        guard Self.isContainerHitTestable(container, in: event.window) else { continue }
                        let point = container.convert(location, from: nil)
                        if container.bounds.contains(point) {
                            self.pool.focusDockedPane(paneID: paneID, in: tab.id)
                            self.updateActivePaneStyles()
                            self.refreshTabBar()
                            self.onActiveTabChanged?(tab)
                            break
                        }
                    }
                } else if tab.kind == .localNative {
                    for (paneID, container) in self.paneContainers where tab.localSlots[paneID] != nil {
                        guard Self.isContainerHitTestable(container, in: event.window) else { continue }
                        let point = container.convert(location, from: nil)
                        if container.bounds.contains(point) {
                            self.pool.focusLocalPane(paneID: paneID, in: tab.id)
                            self.updateActivePaneStyles()
                            break
                        }
                    }
                } else if !tab.tmuxPaneSlots.isEmpty {
                    let prefix = "\(tab.id.uuidString):"
                    for (key, container) in self.tmuxPaneContainers where key.hasPrefix(prefix) {
                        let paneID = String(key.dropFirst(prefix.count))
                        guard tab.tmuxPaneSlots[paneID] != nil else { continue }
                        guard Self.isContainerHitTestable(container, in: event.window) else { continue }
                        let point = container.convert(location, from: nil)
                        if container.bounds.contains(point) {
                            self.pool.focusTmuxPane(paneID: paneID, in: tab.id)
                            self.updateActivePaneStyles()
                            self.refreshTabBar()
                            self.onActiveTabChanged?(tab)
                            break
                        }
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
