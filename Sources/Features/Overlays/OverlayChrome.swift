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
    public var cornerRadius: CGFloat = 14
    private let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    public init(
        palette: NekoxThemePalette,
        cornerRadius: CGFloat = 14,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.palette = palette
        self.cornerRadius = cornerRadius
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
                            Color.white.opacity(palette.isDark ? 0.10 : 0.32),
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
                            ? [Color.white.opacity(0.24), Color.white.opacity(0.08)]
                            : [Color.white.opacity(0.85), Color.black.opacity(0.12)],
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
            .scaleEffect(appeared || reduceMotion ? 1.0 : 0.96)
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
                    .fill(
                        palette.isDark
                            ? Color.white.opacity(0.10)
                            : Color.white.opacity(0.68)
                    )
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
            guard let field, let window = field.window, coordinator?.parent.isFocused != false else { return }
            let reporting = field as? FocusReportingTextField
            reporting?.isFocusedByCode = true
            defer { reporting?.isFocusedByCode = false }
            if !field.hasFocus {
                window.makeFirstResponder(field)
            }
            if selectAll && !(coordinator?.didInitialSelect ?? false) {
                coordinator?.didInitialSelect = true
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
