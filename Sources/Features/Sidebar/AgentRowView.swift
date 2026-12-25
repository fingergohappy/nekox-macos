import AppKit
import Foundation
import QuartzCore
import SwiftUI

struct AnimatedGlyphWindowVisibility {
    var isWindowVisible: Bool
    var isOcclusionVisible: Bool
    var isMiniaturized: Bool
    var isOnActiveSpace: Bool
    var isAppHidden: Bool
}

enum AnimatedGlyphVisibilityPolicy {
    static func shouldAnimate(
        hasWindow: Bool,
        isWindowVisible: Bool,
        isOcclusionVisible: Bool,
        isMiniaturized: Bool,
        isOnActiveSpace: Bool,
        isAppHidden: Bool,
        isViewHiddenOrHasHiddenAncestor: Bool,
        reduceMotion: Bool
    ) -> Bool {
        hasWindow
            && isWindowVisible
            && isOcclusionVisible
            && !isMiniaturized
            && isOnActiveSpace
            && !isAppHidden
            && !isViewHiddenOrHasHiddenAncestor
            && !reduceMotion
    }
}

class OcclusionAwareAnimatedGlyphView: NSView {
    var glyphSize: CGFloat {
        didSet {
            guard abs(oldValue - glyphSize) > 0.01 else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
            layoutGlyphLayers()
        }
    }

    var reduceMotion: Bool = false {
        didSet {
            guard oldValue != reduceMotion else { return }
            syncAnimationState()
        }
    }

    private(set) var isAnimating: Bool = false
    var windowVisibilityOverride: (() -> AnimatedGlyphWindowVisibility)?

    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var appObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var spaceObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: glyphSize, height: glyphSize)
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    init(size: CGFloat) {
        self.glyphSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        // Layer-hosting order: assign `layer` before `wantsLayer = true` so `layer` is guaranteed non-nil.
        let rootLayer = CALayer()
        rootLayer.masksToBounds = false
        self.layer = rootLayer
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let center = NotificationCenter.default
        for token in windowObservers {
            center.removeObserver(token)
        }
        for token in appObservers {
            center.removeObserver(token)
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        detachObservers()
        if newWindow == nil {
            setAnimating(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let win = window else {
            setAnimating(false)
            return
        }
        attachObservers(for: win)
        updateBackingScale(win.backingScaleFactor)
        layoutGlyphLayers()
        syncAnimationState()
    }

    override func viewDidHide() {
        super.viewDidHide()
        syncAnimationState()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncAnimationState()
    }

    override func layout() {
        super.layout()
        layoutGlyphLayers()
        syncAnimationState()
    }

    func syncAnimationState() {
        let winVis = windowVisibilityOverride?() ?? AnimatedGlyphWindowVisibility(
            isWindowVisible: window?.isVisible ?? false,
            isOcclusionVisible: window?.occlusionState.contains(.visible) ?? false,
            isMiniaturized: window?.isMiniaturized ?? false,
            isOnActiveSpace: window?.isOnActiveSpace ?? false,
            isAppHidden: NSApp?.isHidden ?? false
        )
        let shouldRun = AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: window != nil,
            isWindowVisible: winVis.isWindowVisible,
            isOcclusionVisible: winVis.isOcclusionVisible,
            isMiniaturized: winVis.isMiniaturized,
            isOnActiveSpace: winVis.isOnActiveSpace,
            isAppHidden: winVis.isAppHidden,
            isViewHiddenOrHasHiddenAncestor: isHiddenOrHasHiddenAncestor,
            reduceMotion: reduceMotion
        )
        setAnimating(shouldRun)
    }

    private func setAnimating(_ next: Bool) {
        guard next != isAnimating else { return }
        isAnimating = next
        if next {
            startLayerAnimations()
        } else {
            stopLayerAnimations()
        }
    }

    private func attachObservers(for win: NSWindow) {
        detachObservers()
        let center = NotificationCenter.default
        let handleStateChange: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncAnimationState()
            }
        }
        windowObservers = [
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main, using: handleStateChange),
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: win, queue: .main, using: handleStateChange),
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: win, queue: .main, using: handleStateChange),
            center.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: win, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let currentWin = self.window else { return }
                    self.updateBackingScale(currentWin.backingScaleFactor)
                }
            },
        ]
        if let app = NSApp {
            appObservers = [
                center.addObserver(forName: NSApplication.didHideNotification, object: app, queue: .main, using: handleStateChange),
                center.addObserver(forName: NSApplication.didUnhideNotification, object: app, queue: .main, using: handleStateChange),
            ]
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main,
            using: handleStateChange
        )
    }

    private func detachObservers() {
        let center = NotificationCenter.default
        for token in windowObservers {
            center.removeObserver(token)
        }
        windowObservers.removeAll()
        for token in appObservers {
            center.removeObserver(token)
        }
        appObservers.removeAll()
        if let token = spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            spaceObserver = nil
        }
    }

    func layoutGlyphLayers() {}
    func updateBackingScale(_: CGFloat) {}
    func startLayerAnimations() {}
    func stopLayerAnimations() {}
}

final class CoreAnimationChrysanthemumView: OcclusionAwareAnimatedGlyphView {
    static let opacityAnimationKey = "nekox.chrysanthemum.opacity"
    private static let spokeCount = 8
    private static let cycleDuration: CFTimeInterval = 0.8

    private let replicatorLayer = CAReplicatorLayer()
    private let spokeLayer = CALayer()
    private var spokeColor: NSColor

    var hasActiveAnimation: Bool {
        spokeLayer.animation(forKey: Self.opacityAnimationKey) != nil
    }

    var hasAttachedLayers: Bool {
        replicatorLayer.superlayer === layer && spokeLayer.superlayer === replicatorLayer
    }

    var activeInstanceDelay: CFTimeInterval {
        replicatorLayer.instanceDelay
    }

    init(color: NSColor, size: CGFloat, reduceMotion: Bool) {
        self.spokeColor = color
        super.init(size: size)
        self.reduceMotion = reduceMotion

        replicatorLayer.instanceCount = Self.spokeCount
        replicatorLayer.instanceTransform = CATransform3DMakeRotation((2.0 * .pi) / CGFloat(Self.spokeCount), 0, 0, 1)
        replicatorLayer.instanceDelay = 0
        replicatorLayer.masksToBounds = false

        spokeLayer.backgroundColor = color.cgColor
        spokeLayer.opacity = 0.65
        replicatorLayer.addSublayer(spokeLayer)
        layer?.addSublayer(replicatorLayer)
        layoutGlyphLayers()
    }

    func update(color: NSColor, size: CGFloat, reduceMotion: Bool) {
        let colorChanged = spokeColor != color
        spokeColor = color
        if colorChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spokeLayer.backgroundColor = color.cgColor
            CATransaction.commit()
        }
        glyphSize = size
        self.reduceMotion = reduceMotion
    }

    override func updateBackingScale(_ scale: CGFloat) {
        let clamped = max(1.0, scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = clamped
        replicatorLayer.contentsScale = clamped
        spokeLayer.contentsScale = clamped
        CATransaction.commit()
    }

    override func layoutGlyphLayers() {
        let s = glyphSize
        let spokeWidth = max(1.25, s * 0.145)
        let spokeLength = max(2.6, s * 0.27)
        let innerRadius = max(1.6, s * 0.5 - spokeLength)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        replicatorLayer.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        replicatorLayer.position = center
        spokeLayer.bounds = CGRect(x: 0, y: 0, width: spokeWidth, height: spokeLength)
        spokeLayer.position = CGPoint(
            x: s * 0.5,
            y: s * 0.5 - (innerRadius + spokeLength * 0.5)
        )
        spokeLayer.cornerRadius = spokeWidth * 0.5
        CATransaction.commit()
    }

    override func startLayerAnimations() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        replicatorLayer.instanceDelay = Self.cycleDuration / Double(Self.spokeCount)
        spokeLayer.opacity = 1.0
        CATransaction.commit()

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = (0 ..< Self.spokeCount).map { idx in
            NSNumber(value: 0.18 + 0.82 * Double(Self.spokeCount - 1 - idx) / Double(Self.spokeCount - 1))
        }
        anim.keyTimes = (0 ..< Self.spokeCount).map { idx in
            NSNumber(value: Double(idx) / Double(Self.spokeCount))
        }
        anim.calculationMode = .discrete
        anim.duration = Self.cycleDuration
        anim.beginTime = CACurrentMediaTime() - Self.cycleDuration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        spokeLayer.add(anim, forKey: Self.opacityAnimationKey)
    }

    override func stopLayerAnimations() {
        spokeLayer.removeAnimation(forKey: Self.opacityAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        replicatorLayer.instanceDelay = 0
        spokeLayer.opacity = 0.65
        CATransaction.commit()
    }
}

final class CoreAnimationWaitingPulseView: OcclusionAwareAnimatedGlyphView {
    static let pulseAnimationKey = "nekox.waiting.pulse"

    private let pulseLayer = CALayer()
    private let coreDotLayer = CALayer()
    private var dotColor: NSColor
    private var isDark: Bool

    var hasActiveAnimation: Bool {
        pulseLayer.animation(forKey: Self.pulseAnimationKey) != nil
    }

    var hasAttachedLayers: Bool {
        pulseLayer.superlayer === layer && coreDotLayer.superlayer === layer
    }

    init(color: NSColor, isDark: Bool, size: CGFloat, reduceMotion: Bool) {
        self.dotColor = color
        self.isDark = isDark
        super.init(size: size)
        self.reduceMotion = reduceMotion

        pulseLayer.backgroundColor = color.withAlphaComponent(isDark ? 0.26 : 0.17).cgColor
        coreDotLayer.backgroundColor = color.cgColor
        layer?.addSublayer(pulseLayer)
        layer?.addSublayer(coreDotLayer)
        layoutGlyphLayers()
    }

    func update(color: NSColor, isDark: Bool, size: CGFloat, reduceMotion: Bool) {
        if dotColor != color || self.isDark != isDark {
            dotColor = color
            self.isDark = isDark
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pulseLayer.backgroundColor = color.withAlphaComponent(isDark ? 0.26 : 0.17).cgColor
            coreDotLayer.backgroundColor = color.cgColor
            CATransaction.commit()
        }
        glyphSize = size
        self.reduceMotion = reduceMotion
    }

    override func updateBackingScale(_ scale: CGFloat) {
        let clamped = max(1.0, scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = clamped
        pulseLayer.contentsScale = clamped
        coreDotLayer.contentsScale = clamped
        CATransaction.commit()
    }

    override func layoutGlyphLayers() {
        let s = glyphSize
        let coreSize = max(5.5, s * 0.58)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pulseLayer.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        pulseLayer.position = center
        pulseLayer.cornerRadius = s * 0.5
        coreDotLayer.bounds = CGRect(x: 0, y: 0, width: coreSize, height: coreSize)
        coreDotLayer.position = center
        coreDotLayer.cornerRadius = coreSize * 0.5
        CATransaction.commit()
    }

    override func startLayerAnimations() {
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.92
        scale.toValue = 1.28

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.95
        opacity.toValue = 0.35

        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 1.4
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.isRemovedOnCompletion = false
        pulseLayer.add(group, forKey: Self.pulseAnimationKey)
    }

    override func stopLayerAnimations() {
        pulseLayer.removeAnimation(forKey: Self.pulseAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pulseLayer.transform = CATransform3DIdentity
        pulseLayer.opacity = 1.0
        CATransaction.commit()
    }
}

private struct ChrysanthemumSpinnerView: NSViewRepresentable {
    let color: NSColor
    let size: CGFloat
    let reduceMotion: Bool

    func makeNSView(context _: Context) -> CoreAnimationChrysanthemumView {
        CoreAnimationChrysanthemumView(color: color, size: size, reduceMotion: reduceMotion)
    }

    func updateNSView(_ nsView: CoreAnimationChrysanthemumView, context _: Context) {
        nsView.update(color: color, size: size, reduceMotion: reduceMotion)
    }
}

private struct WaitingPulseGlyphView: NSViewRepresentable {
    let color: NSColor
    let isDark: Bool
    let size: CGFloat
    let reduceMotion: Bool

    func makeNSView(context _: Context) -> CoreAnimationWaitingPulseView {
        CoreAnimationWaitingPulseView(color: color, isDark: isDark, size: size, reduceMotion: reduceMotion)
    }

    func updateNSView(_ nsView: CoreAnimationWaitingPulseView, context _: Context) {
        nsView.update(color: color, isDark: isDark, size: size, reduceMotion: reduceMotion)
    }
}

public struct AgentStatusGlyph: View {
    public let state: AgentState
    public let palette: NekoxThemePalette
    public var size: CGFloat = 13

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: AgentState, palette: NekoxThemePalette, size: CGFloat = 13) {
        self.state = state
        self.palette = palette
        self.size = size
    }

    public var body: some View {
        ZStack {
            switch state {
            case .waiting:
                WaitingPulseGlyphView(
                    color: palette.stateDanger.nsColor,
                    isDark: palette.isDark,
                    size: size,
                    reduceMotion: reduceMotion
                )
                .frame(width: size, height: size)
            case .running:
                ChrysanthemumSpinnerView(
                    color: palette.stateRunning.nsColor,
                    size: size,
                    reduceMotion: reduceMotion
                )
                .frame(width: size, height: size)
            case .done:
                Circle()
                    .fill(palette.stateDone.swiftUIColor)
                    .frame(width: min(6.5, max(5, size * 0.54)), height: min(6.5, max(5, size * 0.54)))
            case .idle:
                Circle()
                    .stroke(palette.textMuted.swiftUIColor, lineWidth: 1.25)
                    .frame(width: max(4.5, size * 0.42), height: max(4.5, size * 0.42))
            }
        }
        .frame(width: size, height: size)
    }
}

public struct AgentRowView: View {
    public let projected: ProjectedItem
    public let palette: NekoxThemePalette
    public let isSelected: Bool
    public let isSidebarFocused: Bool
    public let sidebarWidth: CGFloat
    public let jumpLabel: String?
    public let includeHost: Bool
    public let indented: Bool
    public let showSubtitle: Bool
    public let childSummary: ChildAgentSummary?
    public let isExpanded: Bool
    public let onToggleChildren: (() -> Void)?
    public let onSelect: () -> Void
    public let onCommit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(
        projected: ProjectedItem,
        palette: NekoxThemePalette,
        isSelected: Bool,
        isSidebarFocused: Bool,
        sidebarWidth: CGFloat,
        jumpLabel: String? = nil,
        includeHost: Bool,
        indented: Bool = false,
        showSubtitle: Bool = true,
        childSummary: ChildAgentSummary? = nil,
        isExpanded: Bool = false,
        onToggleChildren: (() -> Void)? = nil,
        onSelect: @escaping () -> Void,
        onCommit: @escaping () -> Void
    ) {
        self.projected = projected
        self.palette = palette
        self.isSelected = isSelected
        self.isSidebarFocused = isSidebarFocused
        self.sidebarWidth = sidebarWidth
        self.jumpLabel = jumpLabel
        self.includeHost = includeHost
        self.indented = indented
        self.showSubtitle = showSubtitle
        self.childSummary = projected.isClosed ? nil : childSummary
        self.isExpanded = isExpanded
        self.onToggleChildren = onToggleChildren
        self.onSelect = onSelect
        self.onCommit = projected.isClosed ? {} : onCommit
    }

    /// How long ago a child ended, short enough for a nested row.
    static func age(since date: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if minutes < 1 { return L10n.s("刚刚", "now") }
        if minutes < 60 { return L10n.s("\(minutes) 分钟前", "\(minutes)m ago") }
        return L10n.s("\(minutes / 60) 小时前", "\(minutes / 60)h ago")
    }

    /// When the child finished or closed. Nil while it still works.
    private var ending: (date: Date, isFinished: Bool)? {
        guard let record = projected.record, let date = record.endedAt else { return nil }
        let isBusy = projected.item.state == .running || projected.item.state == .waiting
        return isBusy && !projected.isClosed ? nil : (date, record.finishedAt != nil)
    }

    private func endingLabel(_ ending: (date: Date, isFinished: Bool)) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            HStack(spacing: 3) {
                Image(systemName: ending.isFinished ? "checkmark" : "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle((ending.isFinished ? palette.stateDone : palette.textSecondary).swiftUIColor)
                Text(Self.age(since: ending.date, now: context.date))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
        }
        .fixedSize()
        .help(ending.isFinished ? L10n.s("派的活已完成", "The dispatched task is done") : L10n.s("窗口已关闭，没有收到完成回报", "Closed without reporting back"))
    }

    /// The task, and that a closed row can't be opened.
    private var tooltip: String {
        let task = projected.record?.headline ?? ""
        guard projected.isClosed else { return task }
        let closed = L10n.s("窗口已关闭", "The window is closed")
        return task.isEmpty ? closed : "\(task)\n\(closed)"
    }

    /// 3-tier width-adaptive right tag ensuring `%paneID` stays legible alongside CJK titles.
    public static func rightTag(
        for item: AgentItem,
        sidebarWidth: CGFloat,
        includeHost: Bool
    ) -> String {
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
        let paneID = item.pane.paneID
        let winPane = "\(item.pane.windowIndex).\(item.pane.paneIndex)"

        if sidebarWidth < 260 {
            return includeHost ? "\(host)·\(paneID)" : paneID
        }
        if sidebarWidth < 320 {
            return includeHost ? "\(host)·\(winPane) \(paneID)" : "\(winPane) \(paneID)"
        }
        return includeHost
            ? "\(host)·\(item.pane.session):\(winPane) \(paneID)"
            : "\(winPane) \(paneID)"
    }

    public nonisolated static func displayPaneID(for paneID: String) -> String {
        let trimmed = paneID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("p-") && trimmed.count > 2 {
            let body = String(trimmed.dropFirst(2))
            return body.count > 6 ? String(body.prefix(6)) : body
        }
        if trimmed.count <= 10 {
            return trimmed
        }
        return String(trimmed.prefix(8))
    }

    public static func copyablePaneID(for item: AgentItem) -> String {
        let trimmed = item.pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? item.key : trimmed
    }

    public static func compactPaneTag(for item: AgentItem, includeHost: Bool) -> String {
        let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
        let shortID = Self.displayPaneID(for: item.pane.paneID)
        if shortID.isEmpty {
            return includeHost ? host : ""
        }
        return includeHost ? "\(host) · \(shortID)" : shortID
    }

    private var isRaisedGlass: Bool {
        isSelected && isSidebarFocused && !projected.isHidden
    }

    public var body: some View {
        let item = projected.item
        let iconKind = SidebarIconKind.resolve(for: item)
        let isAgent = item.provider.isAgent
        let subtitle = showSubtitle && isAgent ? item.plainSummary : ""
        // A nested row is narrow: keep the room for the name. The pane ID is in the tooltip.
        let tag = projected.depth > 0
            ? (item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel)
            : Self.compactPaneTag(for: item, includeHost: includeHost)
        let raised = isRaisedGlass
        // A window that Nekox never saw has no name, only its task.
        let title = [item.displayName, item.pane.windowName, projected.record?.headline ?? "", item.pane.paneID].first { !$0.isEmpty } ?? ""

        HStack(spacing: 8.5) {
            if projected.depth > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(0.7))
                    .padding(.leading, CGFloat(min(projected.depth, 4) - 1) * 14 + 6)
                    .fixedSize()
            }
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        palette.isDark
                            ? Color.white.opacity(isSelected ? 0.14 : 0.08)
                            : Color.white.opacity(isSelected ? 0.96 : 0.84)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                palette.isDark
                                    ? Color.white.opacity(0.10)
                                    : Color.black.opacity(0.06),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(
                        color: palette.isDark ? .clear : Color.black.opacity(0.04),
                        radius: 1.5,
                        x: 0,
                        y: 0.5
                    )
                ProviderIconView(kind: iconKind, palette: palette)
                    .frame(width: 14, height: 14)
            }
            .frame(width: 22, height: 22)
            .overlay {
                if let jumpLabel {
                    Text(jumpLabel.uppercased())
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.isDark ? Color.black : Color.white)
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor)
                        )
                }
            }
            .fixedSize()

            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: (isSelected || projected.isUnread) ? .semibold : (isAgent ? .medium : .regular)))
                    .foregroundStyle(isAgent || isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(
                            item.state == .waiting
                                ? palette.stateDanger.swiftUIColor
                                : palette.textSecondary.swiftUIColor
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(0)

            HStack(spacing: 5) {
                if indented && projected.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor.opacity(0.82))
                        .fixedSize()
                }

                if projected.isPersisted {
                    HStack(spacing: 2.5) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 7.5, weight: .bold))
                        Text(L10n.s("持久", "PERSIST"))
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(palette.stateDone.swiftUIColor)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.stateDone.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.13))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                palette.stateDone.swiftUIColor.opacity(palette.isDark ? 0.42 : 0.32),
                                lineWidth: 0.5
                            )
                    )
                    .fixedSize()
                    .help(L10n.s("已开启持久化：重启后自动恢复此 Agent 对话", "Persisted: auto-restores this agent session after reboot"))
                }

                if let summary = childSummary, summary.totalCount > 0 {
                    let badgeTint: Color = summary.hasWaiting
                        ? palette.stateDanger.swiftUIColor
                        : (summary.runningCount > 0
                            ? palette.stateRunning.swiftUIColor
                            : palette.textSecondary.swiftUIColor)
                    Button {
                        onToggleChildren?()
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 7.5, weight: .bold))
                                .frame(width: 8)
                            Text(L10n.s("子 \(summary.totalCount)", "Sub \(summary.totalCount)"))
                                .font(.system(size: 9.5, weight: .semibold))
                            if summary.waitingCount > 0 {
                                Circle()
                                    .fill(palette.stateDanger.swiftUIColor)
                                    .frame(width: 4, height: 4)
                                Text("!\(summary.waitingCount)")
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            }
                        }
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(badgeTint.opacity(palette.isDark ? 0.18 : 0.11))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(badgeTint.opacity(palette.isDark ? 0.42 : 0.30), lineWidth: 0.5)
                        )
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(
                        summary.hasWaiting
                            ? L10n.s(
                                "已派生 \(summary.totalCount) 个子 Agent（\(summary.waitingCount) 个待确认），点击展开或收起 (c)",
                                "\(summary.totalCount) spawned child agents (\(summary.waitingCount) waiting), click to show or hide (c)"
                            )
                            : L10n.s(
                                "已派生 \(summary.totalCount) 个子 Agent，点击展开或收起 (c)",
                                "\(summary.totalCount) spawned child agents, click to show or hide (c)"
                            )
                    )
                }

                if item.state != .idle || item.unreadDone {
                    let glyphState: AgentState = (item.state == .idle && item.unreadDone) ? .done : item.state
                    AgentStatusGlyph(state: glyphState, palette: palette, size: 12)
                        .fixedSize()
                }

                if projected.isHidden {
                    HiddenBadgeView(palette: palette)
                        .fixedSize()
                } else {
                    if !indented && item.isAxonBacked {
                        Image(systemName: "bolt.horizontal.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor.opacity(0.82))
                            .fixedSize()
                    }
                    if let ending {
                        endingLabel(ending)
                    }
                    if !tag.isEmpty, !projected.isClosed {
                        Text(tag)
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(raised ? 0.90 : 0.78))
                            .lineLimit(1)
                            .fixedSize()
                            .help(item.pane.paneID.isEmpty ? tag : item.pane.paneID)
                    }
                }
            }
            .layoutPriority(1)
        }
        .opacity(projected.isClosed ? 0.6 : projected.isHidden && !isSelected ? 0.72 : 1.0)
        .help(tooltip)
        .padding(.leading, indented ? 10 : 8)
        .padding(.trailing, 8)
        .padding(.vertical, subtitle.isEmpty ? 5 : 6)
        .frame(minHeight: subtitle.isEmpty ? 32 : 42)
        .modifier(
            LiquidGlassSelectionModifier(
                isRaisedGlass: raised,
                isSelected: isSelected,
                isHidden: projected.isHidden,
                isHovered: isHovered,
                palette: palette,
                cornerRadius: 10,
                reduceMotion: reduceMotion
            )
        )
        .zIndex(raised ? 2 : 0)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSidebarFocused)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture(count: 2, perform: onCommit)
        .onTapGesture(count: 1, perform: onSelect)
    }
}

struct LiquidGlassSelectionModifier: ViewModifier {
    let isRaisedGlass: Bool
    let isSelected: Bool
    let isHidden: Bool
    let isHovered: Bool
    let palette: NekoxThemePalette
    let cornerRadius: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if isHidden {
            content
                .background {
                    if isSelected {
                        shape.fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.065))
                    } else if isHovered {
                        shape.fill(Color.primary.opacity(palette.isDark ? 0.06 : 0.04))
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        isSelected
                            ? palette.stateWaiting.swiftUIColor.opacity(0.55)
                            : palette.borderSubtle.swiftUIColor,
                        style: StrokeStyle(lineWidth: 1, dash: [3.5, 2.5])
                    )
                )
        } else if isRaisedGlass {
            raisedGlassContent(content, shape: shape)
        } else if isSelected {
            content
                .background(
                    shape.fill(Color.primary.opacity(palette.isDark ? 0.11 : 0.075))
                )
                .overlay(
                    shape.strokeBorder(
                        Color.primary.opacity(palette.isDark ? 0.14 : 0.08),
                        lineWidth: 0.5
                    )
                )
        } else if isHovered {
            content
                .background(
                    shape.fill(Color.white.opacity(palette.isDark ? 0.08 : 0.42))
                )
        } else {
            content
        }
    }

    @ViewBuilder
    private func raisedGlassContent(_ content: Content, shape: RoundedRectangle) -> some View {
        let glassFill = LinearGradient(
            stops: palette.isDark
                ? [
                    .init(color: Color.white.opacity(0.16), location: 0.0),
                    .init(color: Color.white.opacity(0.095), location: 0.52),
                    .init(color: Color.white.opacity(0.06), location: 1.0),
                ]
                : [
                    .init(color: palette.textPrimary.swiftUIColor.opacity(0.055), location: 0.0),
                    .init(color: palette.textPrimary.swiftUIColor.opacity(0.095), location: 0.52),
                    .init(color: palette.textPrimary.swiftUIColor.opacity(0.065), location: 1.0),
                ],
            startPoint: .top,
            endPoint: .bottom
        )

        let bevelStroke = shape.strokeBorder(
            LinearGradient(
                colors: palette.isDark
                    ? [Color.white.opacity(0.42), Color.white.opacity(0.14), Color.black.opacity(0.46)]
                    : [
                        Color.white.opacity(0.88),
                        palette.textPrimary.swiftUIColor.opacity(0.11),
                        palette.textPrimary.swiftUIColor.opacity(0.22),
                    ],
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: 1.0
        )

        content
            .background(shape.fill(glassFill))
            .overlay(bevelStroke)
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.44 : 0.11),
                radius: 2,
                x: 0,
                y: 1
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.34 : 0.14),
                radius: 8,
                x: 0,
                y: 4
            )
            .scaleEffect(reduceMotion ? 1.0 : 1.016)
            .offset(y: reduceMotion ? 0 : -1.5)
    }
}

public struct HiddenBadgeView: View {
    public let palette: NekoxThemePalette

    public init(palette: NekoxThemePalette) {
        self.palette = palette
    }

    public var body: some View {
        Text("hidden")
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(palette.stateWaiting.swiftUIColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        palette.stateWaiting.swiftUIColor.opacity(0.55),
                        style: StrokeStyle(lineWidth: 0.9, dash: [2.5, 2.0])
                    )
            )
    }
}
