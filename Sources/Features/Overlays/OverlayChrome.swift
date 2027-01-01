import AppKit
import SwiftUI

private struct OverlayVisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context _: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context _: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

extension NekoxThemePalette {
    /// The text on a solid fill in this colour: the end of the theme that can be read there.
    func text(on fill: ThemeColorHex) -> ThemeColorHex {
        bgTerminal.contrastRatio(against: fill) > textPrimary.contrastRatio(against: fill) ? bgTerminal : textPrimary
    }

    var textOnAccent: ThemeColorHex { text(on: borderFocusSidebar) }

    /// A state colour for text. In a light theme it gets dark enough for the hardest place: a badge of the same colour in a selected row.
    func readable(_ color: ThemeColorHex) -> ThemeColorHex {
        guard !isDark else { return color }
        let row = bgSelected.relativeLuminance < bgSidebar.relativeLuminance ? bgSelected : bgSidebar
        return color.ensuringContrast(against: row.blended(with: color, ratio: 0.13), minRatio: 4.5, preferLight: false)
    }

    /// A thin layer on whatever is below, lighter in a dark theme and darker in a light one.
    func veil(_ opacity: Double) -> Color { textPrimary.swiftUIColor.opacity(opacity) }
    func veil(dark: Double, light: Double) -> Color { veil(isDark ? dark : light) }
}

/// Measures that all overlays share.
enum OverlayMetrics {
    /// From the top of the stage to a card that hangs there.
    static let top: CGFloat = 52
    /// Kept free below it in a low window.
    static let bottom: CGFloat = 16
    static let rowRadius: CGFloat = 8
}

public struct OverlayBackdrop<Content: View>: View {
    public let palette: NekoxThemePalette
    public let alignment: Alignment
    public let onDismiss: () -> Void
    private let content: () -> Content

    public init(
        palette: NekoxThemePalette,
        alignment: Alignment = .center,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.palette = palette
        self.alignment = alignment
        self.onDismiss = onDismiss
        self.content = content
    }

    public var body: some View {
        ZStack(alignment: alignment) {
            Color.black.opacity(palette.isDark ? 0.32 : 0.16)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

public struct OverlayGlassCard<Content: View>: View {
    public let palette: NekoxThemePalette
    public var cornerRadius: CGFloat = 16
    /// A scroll view of AppKit that is scaled ends beside its place.
    private let grows: Bool
    private let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    public init(
        palette: NekoxThemePalette,
        cornerRadius: CGFloat = 16,
        grows: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.palette = palette
        self.cornerRadius = cornerRadius
        self.grows = grows
        self.content = content
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .background {
                ZStack {
                    OverlayVisualEffectBackground(material: .hudWindow, blendingMode: .withinWindow, state: .active)
                    palette.bgSidebar.swiftUIColor.opacity(palette.isDark ? 0.56 : 0.50)
                    LinearGradient(
                        colors: [
                            palette.isDark ? palette.veil(0.08) : palette.bgTerminal.swiftUIColor.opacity(0.32),
                            .clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )
                }
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: palette.isDark
                            ? [palette.veil(0.22), palette.veil(0.08)]
                            : [palette.veil(0.08), palette.veil(0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.48 : 0.18),
                radius: 26,
                x: 0,
                y: 12
            )
            .scaleEffect(appeared || reduceMotion || !grows ? 1.0 : 0.96)
            .offset(y: appeared || reduceMotion ? 0 : -6)
            .opacity(appeared || reduceMotion ? 1.0 : 0.0)
            .onAppear {
                guard !reduceMotion else {
                    appeared = true
                    return
                }
                withAnimation(.spring(duration: 0.24, bounce: 0.12)) {
                    appeared = true
                }
            }
    }
}

public struct OverlayKeycap: View {
    public let text: String
    public let palette: NekoxThemePalette
    public var tint: Color? = nil

    public init(_ text: String, palette: NekoxThemePalette, tint: Color? = nil) {
        self.text = text
        self.palette = palette
        self.tint = tint
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(tint ?? palette.textPrimary.swiftUIColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.isDark ? palette.veil(0.10) : palette.bgTerminal.swiftUIColor.opacity(0.68))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        (tint ?? palette.borderSubtle.swiftUIColor).opacity(tint == nil ? 1.0 : 0.35),
                        lineWidth: 1
                    )
            )
            .fixedSize()
    }
}

extension AxonSnippetParts {
    @MainActor
    func highlighted(_ palette: NekoxThemePalette, text: ThemeColorHex, matchFont: Font) -> AttributedString {
        var before = AttributedString(prefix)
        before.foregroundColor = text.swiftUIColor
        var found = AttributedString(match)
        found.foregroundColor = palette.textPrimary.swiftUIColor
        found.backgroundColor = palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.36 : 0.24)
        found.font = matchFont
        var after = AttributedString(suffix)
        after.foregroundColor = text.swiftUIColor
        return before + found + after
    }
}

enum OverlayTimestamp {
    static func short(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let date else { return nil }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt.string(from: date)
    }
}

struct OverlayDivider: View {
    let palette: NekoxThemePalette

    var body: some View {
        palette.borderSubtle.swiftUIColor.frame(height: 0.5)
    }
}

/// A key and what it does.
struct OverlayHint: View {
    let key: String
    let label: String
    let palette: NekoxThemePalette

    init(_ key: String, _ label: String, palette: NekoxThemePalette) {
        self.key = key
        self.label = label
        self.palette = palette
    }

    var body: some View {
        HStack(spacing: 4) {
            OverlayKeycap(key, palette: palette)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// The keys at the bottom of an overlay, with Esc or a number at the end. The last ones go when there is no room.
struct OverlayFooter: View {
    struct Hint {
        let key: String
        let label: String
        var action: (() -> Void)?

        init(_ key: String, _ label: String, action: (() -> Void)? = nil) {
            self.key = key
            self.label = label
            self.action = action
        }
    }

    let hints: [Hint]
    var count: (() -> Int)?
    let palette: NekoxThemePalette

    static let height: CGFloat = 36

    var body: some View {
        VStack(spacing: 0) {
            OverlayDivider(palette: palette)
            HStack(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    ForEach((0 ... hints.count).reversed(), id: \.self) { count in
                        HStack(spacing: 10) {
                            ForEach(0 ..< count, id: \.self) { view(of: hints[$0]) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let count {
                    Count(count: count, palette: palette)
                } else {
                    OverlayHint("Esc", L10n.s("关闭", "Close"), palette: palette)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: Self.height)
            .background(palette.bgHeader.swiftUIColor.opacity(0.65))
        }
    }

    /// Can change with every key press, and nothing around it has to be laid out again.
    private struct Count: View {
        let count: () -> Int
        let palette: NekoxThemePalette

        var body: some View {
            Text("\(count())")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .fixedSize()
                .frame(width: 48, alignment: .trailing)
        }
    }

    @ViewBuilder private func view(of hint: Hint) -> some View {
        if let action = hint.action {
            Button(action: action) {
                OverlayHint(hint.key, hint.label, palette: palette)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            OverlayHint(hint.key, hint.label, palette: palette)
        }
    }
}

/// As high as the content of the scroll view in it, up to a limit, and lower where the window is low.
struct OverlayListHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        // Without a height a scroll view answers with the height of its content.
        guard let content = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) else { return .zero }
        return CGSize(width: proposal.width ?? content.width, height: min(content.height, limit, proposal.height ?? limit))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// In place of a list without rows.
struct OverlayEmptyText: View {
    let text: String
    let palette: NekoxThemePalette

    init(_ text: String, palette: NekoxThemePalette) {
        self.text = text
        self.palette = palette
    }

    var body: some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(palette.textSecondary.swiftUIColor)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 32)
    }
}

/// In front of the title of an overlay.
struct OverlayIconTile: View {
    let systemName: String
    let palette: NekoxThemePalette

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
            )
    }
}

/// A few choices side by side.
struct OverlayChoice: View {
    let titles: [String]
    var icons: [String]?
    let selected: Int
    var isFocused = false
    /// Beside each title, for one that is only as wide as it has to be.
    var inset: CGFloat = 0
    let palette: NekoxThemePalette
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let isSelected = index == selected
                Button { onSelect(index) } label: {
                    HStack(spacing: 5) {
                        if let icons {
                            Image(systemName: icons[index])
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle((isSelected ? palette.textPrimary : palette.textSecondary).swiftUIColor)
                    .padding(.horizontal, inset)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .overlayRow(isSelected: isSelected, palette: palette)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .overlayField(isFocused: isFocused, palette: palette)
    }
}

/// What the user has to know just now, in the card itself.
struct OverlayBanner: View {
    let text: String
    var icon: String
    var tint: ThemeColorHex?
    let palette: NekoxThemePalette

    init(_ text: String, icon: String = "info.circle.fill", tint: ThemeColorHex? = nil, palette: NekoxThemePalette) {
        self.text = text
        self.icon = icon
        self.tint = tint
        self.palette = palette
    }

    var body: some View {
        let color = (tint ?? palette.borderFocusSidebar).swiftUIColor
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(color.opacity(palette.isDark ? 0.14 : 0.09))
    }
}

/// A short fact beside a title, such as how many there are.
struct OverlayBadge: View {
    let text: String
    let palette: NekoxThemePalette
    var tint: ThemeColorHex?

    init(_ text: String, palette: NekoxThemePalette, tint: ThemeColorHex? = nil) {
        self.text = text
        self.palette = palette
        self.tint = tint
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle((tint.map(palette.readable) ?? palette.textSecondary).swiftUIColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.map { $0.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12) } ?? palette.veil(dark: 0.10, light: 0.06))
            )
    }
}

extension View {
    /// The row of a list in an overlay.
    func overlayRow(isSelected: Bool, palette: NekoxThemePalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: OverlayMetrics.rowRadius, style: .continuous)
        return background(shape.fill(isSelected ? palette.bgSelected.swiftUIColor : .clear))
            .overlay(shape.strokeBorder(isSelected ? palette.borderFocusSidebar.swiftUIColor.opacity(0.42) : .clear, lineWidth: 1))
            .contentShape(shape)
    }

    /// The frame of a text field, or of a group of choices.
    func overlayField(isFocused: Bool, palette: NekoxThemePalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: OverlayMetrics.rowRadius, style: .continuous)
        return background(shape.fill(palette.bgTerminal.swiftUIColor.opacity(0.7)))
            .overlay(shape.strokeBorder((isFocused ? palette.borderFocusSidebar : palette.borderSubtle).swiftUIColor.opacity(isFocused ? 0.6 : 1), lineWidth: 1))
    }
}

/// A button with the key that does the same.
struct OverlayButton: View {
    let title: String
    let key: String
    var isPrimary = false
    var isBusy = false
    let palette: NekoxThemePalette
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let accent = palette.borderFocusSidebar
        let text = isPrimary ? palette.textOnAccent : palette.textPrimary
        let fill = isPrimary
            ? (isHovered ? accent.blended(with: text, ratio: 0.12) : accent)
            : (isHovered ? palette.bgSelected : palette.bgElevated)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                // The width stays when it gets busy.
                Text(key)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .opacity(isBusy ? 0 : 0.7)
                    .overlay { if isBusy { ProgressView().controlSize(.mini) } }
            }
            .foregroundStyle(text.swiftUIColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(shape.fill(fill.swiftUIColor))
            .overlay(shape.strokeBorder((isPrimary ? accent : palette.borderSubtle).swiftUIColor, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled || isBusy ? 1 : 0.45)
        .accessibilityLabel(title)
        .onHover { isHovered = $0 }
    }
}

private extension NSTextField {
    var hasFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder === self || responder === currentEditor()
    }
}

/// Says that a click has given it the focus.
private final class FocusReportingTextField: NSTextField {
    var onFocus: (() -> Void)?
    /// Whoever gives it the focus by code knows about it, and may be one field further already.
    var isFocusedByCode = false
    /// What had to wait because it was in no window yet.
    var onWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let onWindow else { return }
        self.onWindow = nil
        onWindow()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, !isFocusedByCode, onFocus != nil {
            DispatchQueue.main.async { [weak self] in
                // The focus can have gone on to the next field by now.
                guard let self, self.hasFocus else { return }
                self.onFocus?()
            }
        }
        return accepted
    }
}

/// Where an overlay is. It fades out when it closes, and is still in the window then.
final class OverlayHostView: NSView {
    /// Nothing in it may take the focus any more: that is with the terminal already, and would be nowhere once the overlay is gone.
    var isLeaving = false
    /// It comes or goes.
    var onShow: (() -> Void)?
    override var isHidden: Bool { didSet { if isHidden != oldValue { onShow?() } } }

    static func isLeaving(with view: NSView) -> Bool {
        var view: NSView? = view
        while let next = view {
            if let host = next as? OverlayHostView { return host.isLeaving }
            view = next.superview
        }
        return false
    }
}

/// AppKit-backed single-line text field with reliable auto-focus and safe Chinese IME marked-text handling.
public struct OverlayTextField: NSViewRepresentable {
    @Binding public var text: String
    public let placeholder: String
    public let palette: NekoxThemePalette
    public var font: NSFont = .systemFont(ofSize: 15, weight: .medium)
    public var selectAllOnAppear: Bool = false
    public var focusTrigger: Int = 0
    /// With several fields, the one that has the focus. Without it, the field takes the focus as it appears.
    public var isFocused: Bool?
    public var onFocus: (() -> Void)?
    public var onTextChange: ((String) -> Void)?

    public init(
        text: Binding<String>,
        placeholder: String,
        palette: NekoxThemePalette,
        font: NSFont = .systemFont(ofSize: 15, weight: .medium),
        selectAllOnAppear: Bool = false,
        focusTrigger: Int = 0,
        isFocused: Bool? = nil,
        onFocus: (() -> Void)? = nil,
        onTextChange: ((String) -> Void)? = nil
    ) {
        self._text = text
        self.placeholder = placeholder
        self.palette = palette
        self.font = font
        self.selectAllOnAppear = selectAllOnAppear
        self.focusTrigger = focusTrigger
        self.isFocused = isFocused
        self.onFocus = onFocus
        self.onTextChange = onTextChange
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingTextField(string: text)
        field.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus?() }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = palette.textPrimary.nsColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: palette.textMuted.nsColor,
                .font: font,
            ]
        )
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        context.coordinator.followUndo(in: field)

        if isFocused != false {
            scheduleFocus(on: field, coordinator: context.coordinator, selectAll: selectAllOnAppear)
        }
        return field
    }

    public func updateNSView(_ nsView: NSTextField, context: Context) {
        let gainsFocus = isFocused == true && context.coordinator.parent.isFocused == false
        context.coordinator.parent = self
        if gainsFocus {
            scheduleFocus(on: nsView, coordinator: context.coordinator, selectAll: false)
        }

        let editor = nsView.currentEditor() as? NSTextView
        let hasMarkedText = editor?.hasMarkedText() ?? false

        if !hasMarkedText && nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.font = font
        nsView.textColor = palette.textPrimary.nsColor
        nsView.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: palette.textMuted.nsColor,
                .font: font,
            ]
        )

        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            scheduleFocus(on: nsView, coordinator: context.coordinator, selectAll: selectAllOnAppear)
        }
    }

    private func scheduleFocus(on field: NSTextField, coordinator: Coordinator, selectAll: Bool) {
        DispatchQueue.main.async { [weak field, weak coordinator] in
            guard let field, let coordinator, coordinator.parent.isFocused != false, !OverlayHostView.isLeaving(with: field) else { return }
            let reporting = field as? FocusReportingTextField
            // SwiftUI can take longer than this turn to put a new field into the window.
            guard let window = field.window else {
                reporting?.onWindow = { [weak field, weak coordinator] in
                    guard let field, let coordinator else { return }
                    scheduleFocus(on: field, coordinator: coordinator, selectAll: selectAll)
                }
                return
            }
            reporting?.isFocusedByCode = true
            defer { reporting?.isFocusedByCode = false }
            if !field.hasFocus {
                window.makeFirstResponder(field)
            }
            if selectAll && !coordinator.didInitialSelect {
                coordinator.didInitialSelect = true
                field.selectText(nil)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OverlayTextField
        var lastFocusTrigger: Int
        var didInitialSelect = false

        init(parent: OverlayTextField) {
            self.parent = parent
            self.lastFocusTrigger = parent.focusTrigger
        }

        private weak var field: NSTextField?

        /// AppKit changes the text then without a word to the delegate.
        func followUndo(in field: NSTextField) {
            self.field = field
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(didUndo), name: name, object: nil)
            }
        }

        @objc private func didUndo(_ notification: Notification) {
            guard let field, let manager = field.currentEditor()?.undoManager, manager === notification.object as? UndoManager else { return }
            controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let editor = field.currentEditor() as? NSTextView
            // While IME composition is active, let the field editor keep marked text undisturbed.
            if editor?.hasMarkedText() == true {
                return
            }
            let updated = field.stringValue
            if parent.text != updated {
                parent.text = updated
            }
            parent.onTextChange?(updated)
        }

        public func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let updated = field.stringValue
            if parent.text != updated {
                parent.text = updated
            }
            parent.onTextChange?(updated)
        }
    }
}
