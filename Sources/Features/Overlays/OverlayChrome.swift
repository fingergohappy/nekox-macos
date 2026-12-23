import AppKit
import SwiftUI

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
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(palette.isDark ? 0.50 : 0.62)
                .overlay(
                    Color.black.opacity(palette.isDark ? 0.36 : 0.14)
                )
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
        Group {
            if #available(macOS 26.0, *) {
                content()
                    .clipShape(shape)
                    .glassEffect(
                        .regular.tint(
                            palette.isDark
                                ? Color.black.opacity(0.18)
                                : Color.white.opacity(0.22)
                        ),
                        in: .rect(cornerRadius: cornerRadius)
                    )
                    .shadow(
                        color: Color.black.opacity(palette.isDark ? 0.42 : 0.14),
                        radius: 26,
                        x: 0,
                        y: 12
                    )
            } else {
                content()
                    .background(
                        ZStack {
                            shape.fill(.regularMaterial)
                            shape.fill(
                                palette.isDark
                                    ? palette.bgSidebar.swiftUIColor.opacity(0.88)
                                    : Color.white.opacity(0.88)
                            )
                        }
                    )
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(
                            palette.isDark
                                ? Color.white.opacity(0.11)
                                : Color.black.opacity(0.09),
                            lineWidth: 0.5
                        )
                    )
                    .shadow(
                        color: Color.black.opacity(palette.isDark ? 0.46 : 0.14),
                        radius: 26,
                        x: 0,
                        y: 12
                    )
            }
        }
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
                            ? Color.white.opacity(0.08)
                            : Color.white.opacity(0.95)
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

/// AppKit-backed single-line text field with reliable auto-focus and safe Chinese IME marked-text handling.
public struct OverlayTextField: NSViewRepresentable {
    @Binding public var text: String
    public let placeholder: String
    public let palette: NekoxThemePalette
    public var font: NSFont = .systemFont(ofSize: 15, weight: .medium)
    public var selectAllOnAppear: Bool = false
    public var focusTrigger: Int = 0
    public var onTextChange: ((String) -> Void)?

    public init(
        text: Binding<String>,
        placeholder: String,
        palette: NekoxThemePalette,
        font: NSFont = .systemFont(ofSize: 15, weight: .medium),
        selectAllOnAppear: Bool = false,
        focusTrigger: Int = 0,
        onTextChange: ((String) -> Void)? = nil
    ) {
        self._text = text
        self.placeholder = placeholder
        self.palette = palette
        self.font = font
        self.selectAllOnAppear = selectAllOnAppear
        self.focusTrigger = focusTrigger
        self.onTextChange = onTextChange
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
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

        scheduleFocus(on: field, coordinator: context.coordinator, selectAll: selectAllOnAppear)
        return field
    }

    public func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self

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
            guard let field, let window = field.window else { return }
            if window.firstResponder !== field && window.firstResponder !== field.currentEditor() {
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
