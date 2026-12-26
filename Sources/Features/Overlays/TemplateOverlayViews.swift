import AppKit
import Observation
import SwiftUI

/// Asks for the parameters of a template before it starts.
@MainActor
@Observable
public final class TemplateStartModel {
    public let template: AgentTemplate
    public let launcher: AgentLauncherModel
    public var values: [String]
    public var focusedIndex = 0
    /// Goes up whenever the field is to take the focus, also if it is the same one as before.
    public private(set) var focusRequest = 0
    public var isSubmitting = false
    public var errorMessage: String?

    public init(template: AgentTemplate, launcher: AgentLauncherModel) {
        self.template = template
        self.launcher = launcher
        values = template.params.map { _ in "" }
    }

    /// Nil as long as one is missing.
    public var filled: [String: String]? {
        let trimmed = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !trimmed.contains("") else { return nil }
        return Dictionary(zip(template.params, trimmed)) { first, _ in first }
    }

    public func moveFocus(by offset: Int) {
        guard !values.isEmpty else { return }
        focusedIndex = (focusedIndex + offset + values.count) % values.count
        requestFocus()
    }

    public func requestFocus() { focusRequest += 1 }

    public func focusFirstMissing() {
        let missing = values.firstIndex { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let missing else { return }
        focusedIndex = missing
        requestFocus()
        errorMessage = L10n.s("还没填 \(template.params[missing])", "\(template.params[missing]) is missing")
    }

    public var placeLabel: String {
        let place = template.place?.label
            ?? "\(launcher.sessionName) · \(AgentTemplatePlace.abbreviated(launcher.cwd))"
        return "\(launcher.host.effectiveLabel) · \(place)"
    }
}

/// Creates a template on the host of the launcher, or edits one.
@MainActor
@Observable
public final class TemplateFormModel {
    public enum Field: Int, CaseIterable, Sendable { case name, command, prompt, place }

    public enum PlaceOption: Equatable, Sendable {
        case follow
        /// The place that the template already has, if the cursor is elsewhere.
        case keep(AgentTemplatePlace)
        case here(AgentTemplatePlace)

        public var place: AgentTemplatePlace? {
            switch self {
            case .follow: nil
            case let .keep(place), let .here(place): place
            }
        }

        @MainActor var title: String {
            switch self {
            case .follow: L10n.s("跟随光标", "Follow Cursor")
            case .keep: L10n.s("保持原位置", "Keep Place")
            case .here: L10n.s("固定在这里", "Always Here")
            }
        }
    }

    public let original: AgentTemplate?
    public let launcher: AgentLauncherModel
    public var name: String
    public var command: String
    public var prompt: String
    /// Nil follows the cursor.
    private var place: AgentTemplatePlace?
    public var field: Field = .name
    /// Goes up whenever the field is to take the focus, also if it is the same one as before.
    public private(set) var focusRequest = 0
    public var isSubmitting = false
    public var errorMessage: String?

    public init(editing original: AgentTemplate? = nil, launcher: AgentLauncherModel) {
        self.original = original
        self.launcher = launcher
        name = original?.name ?? ""
        command = original?.command ?? ""
        prompt = original?.prompt ?? ""
        place = original?.place
    }

    /// Not fixed at the start: the session of the cursor can become known later.
    public var placeOptions: [PlaceOption] {
        var options: [PlaceOption] = [.follow]
        if let place = original?.place, place != launcher.here { options.append(.keep(place)) }
        if let here = launcher.here { options.append(.here(here)) }
        return options
    }

    public var placeIndex: Int {
        get { placeOptions.firstIndex { $0.place == place } ?? 0 }
        set { place = placeOptions[newValue].place }
    }

    public var overlayKind: OverlayKind { field == .place ? .templateFormPlace : .templateForm }
    public var placeOption: PlaceOption { placeOptions[placeIndex] }

    public func moveFocus(by offset: Int) {
        let count = Field.allCases.count
        field = Field(rawValue: (field.rawValue + offset + count) % count) ?? .name
        requestFocus()
    }

    public func requestFocus() { focusRequest += 1 }

    public func movePlace(by offset: Int) {
        placeIndex = min(max(placeIndex + offset, 0), placeOptions.count - 1)
    }

    /// Nil, with the cursor where something is missing.
    public func checkedInput() -> AgentTemplateInput? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            field = .name
            requestFocus()
            errorMessage = L10n.s("还没写名称", "The name is missing")
            return nil
        }
        if command.isEmpty {
            field = .command
            requestFocus()
            errorMessage = L10n.s("还没写命令", "The command is missing")
            return nil
        }
        errorMessage = nil
        return AgentTemplateInput(name: name, command: command, prompt: prompt, place: placeOption.place)
    }
}

public struct TemplateStartView: View {
    @Bindable public var model: TemplateStartModel
    public let palette: NekoxThemePalette
    public let onStart: () -> Void
    public let onBack: () -> Void
    public let onDismiss: () -> Void

    public var body: some View {
        TemplateCard(palette: palette, width: 440, onDismiss: onDismiss) {
            ProviderIconView(kind: AgentLauncherModel.iconKind(for: model.template.command), palette: palette)
                .frame(width: 16, height: 16)
        } title: {
            TemplateCardTitle(title: model.template.name, subtitle: model.placeLabel, palette: palette)
        } content: {
            ForEach(Array(model.template.params.enumerated()), id: \.element) { index, name in
                TemplateRow(label: name, palette: palette, isCode: true) {
                    TemplateField(
                        text: $model.values[index],
                        isFocused: model.focusedIndex == index,
                        focusRequest: model.focusRequest,
                        palette: palette,
                        onFocus: { model.focusedIndex = index },
                        onTap: {
                            model.focusedIndex = index
                            model.requestFocus()
                        }
                    )
                }
            }
            TemplateRow(label: "", palette: palette) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(L10n.s("会发送", "Sends"))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                    Text(preview)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(4)
                        .modifier(TemplateChip(palette: palette))
                }
                .font(.system(size: 11))
            }
            TemplateError(message: model.errorMessage, palette: palette)
            TemplateButtons(
                hint: L10n.s("Esc 返回 · ↵ 启动", "Esc Back · ↵ Start"),
                cancel: L10n.s("返回", "Back"),
                confirm: L10n.s("启动", "Start"),
                isSubmitting: model.isSubmitting,
                palette: palette,
                onCancel: onBack,
                onConfirm: onStart
            )
        }
    }

    private var preview: AttributedString {
        var out = AttributedString()
        for piece in TemplateText.pieces(of: model.template.prompt) {
            switch piece {
            case let .text(text):
                var part = AttributedString(text)
                part.foregroundColor = palette.textSecondary.swiftUIColor
                out += part
            case let .param(name):
                let value = (model.template.params.firstIndex(of: name).map { model.values[$0] } ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                var part = AttributedString(value.isEmpty ? "{\(name)}" : value)
                part.foregroundColor = palette.borderFocusSidebar.swiftUIColor
                out += part
            }
        }
        return out
    }
}

public struct TemplateFormView: View {
    @Bindable public var model: TemplateFormModel
    public let palette: NekoxThemePalette
    /// The keys depend on whether a text field has the focus.
    public let onFieldChange: () -> Void
    public let onSave: () -> Void
    public let onBack: () -> Void
    public let onDismiss: () -> Void

    public var body: some View {
        TemplateCard(palette: palette, width: 480, onDismiss: onDismiss) {
            Image(systemName: model.original == nil ? "plus" : "pencil")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
        } title: {
            let host = model.launcher.host.effectiveLabel
            TemplateCardTitle(
                title: model.original == nil ? L10n.s("新建模板", "New Template") : L10n.s("编辑模板", "Edit Template"),
                subtitle: L10n.s("保存在 \(host)，只在 \(host) 上显示", "Saved on \(host), only shown there"),
                palette: palette
            )
        } content: {
            TemplateRow(label: L10n.s("名称", "Name"), palette: palette) {
                field(.name, text: $model.name, placeholder: "Review PR")
            }
            TemplateRow(label: L10n.s("命令", "Command"), palette: palette) {
                field(.command, text: $model.command, placeholder: "claude", isCode: true)
            }
            TemplateRow(label: L10n.s("第一句话", "First Prompt"), palette: palette) {
                VStack(alignment: .leading, spacing: 5) {
                    field(.prompt, text: $model.prompt, placeholder: "/review-pr {pr}", isCode: true)
                    promptHint
                }
            }
            TemplateRow(label: L10n.s("位置", "Place"), palette: palette) {
                VStack(alignment: .leading, spacing: 5) {
                    placePicker
                    Text(placeHint)
                        .font(.system(size: 10.5, design: model.placeOption == .follow ? .default : .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            TemplateError(message: model.errorMessage, palette: palette)
            TemplateButtons(
                hint: model.field == .place
                    ? L10n.s("←/→ 选择 · Esc 取消 · ↵ 保存", "←/→ Choose · Esc Cancel · ↵ Save")
                    : L10n.s("Tab 下一项 · Esc 取消 · ↵ 保存", "Tab Next · Esc Cancel · ↵ Save"),
                cancel: L10n.s("取消", "Cancel"),
                confirm: L10n.s("保存", "Save"),
                isSubmitting: model.isSubmitting,
                palette: palette,
                onCancel: onBack,
                onConfirm: onSave
            )
        }
        .onChange(of: model.field) { onFieldChange() }
    }

    private func field(
        _ field: TemplateFormModel.Field,
        text: Binding<String>,
        placeholder: String,
        isCode: Bool = false
    ) -> some View {
        TemplateField(
            text: text,
            placeholder: placeholder,
            isFocused: model.field == field,
            focusRequest: model.focusRequest,
            isCode: isCode,
            palette: palette,
            onFocus: {
                model.field = field
                onFieldChange()
            },
            onTap: {
                model.field = field
                model.requestFocus()
                onFieldChange()
            }
        )
    }

    @ViewBuilder private var promptHint: some View {
        let params = TemplateText.params(in: model.prompt)
        HStack(spacing: 4) {
            if params.isEmpty {
                Text(L10n.s("写 {pr} 这样的花括号，启动时会先问；不写就直接启动", "Braces such as {pr} are asked for at the start"))
            } else {
                Text(L10n.s("启动时会先问", "Asks for"))
                ForEach(params, id: \.self) { name in
                    Text(name)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        .modifier(TemplateChip(palette: palette))
                }
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(palette.textSecondary.swiftUIColor)
        .lineLimit(1)
    }

    private var placeHint: String {
        if let place = model.placeOption.place { return place.label }
        return model.launcher.here == nil
            ? L10n.s("想固定位置，先把光标移到那个窗口再打开这里", "To fix the place, open this with the cursor on a window")
            : L10n.s("开在光标所在窗口的 session 和目录", "Opens in the session and directory of the cursor")
    }

    private var placePicker: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.placeOptions.enumerated()), id: \.offset) { index, option in
                let isActive = model.placeIndex == index
                Button {
                    model.placeIndex = index
                    model.field = .place
                    onFieldChange()
                } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(
                            isActive ? palette.borderFocusSidebar.swiftUIColor : palette.textSecondary.swiftUIColor
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(isActive ? Color.white.opacity(palette.isDark ? 0.14 : 0.95) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(
                    palette.borderFocusSidebar.swiftUIColor.opacity(model.field == .place ? 0.5 : 0),
                    lineWidth: 1
                )
        )
    }
}

// MARK: - Parts

private struct TemplateCard<Icon: View, Title: View, Content: View>: View {
    let palette: NekoxThemePalette
    let width: CGFloat
    let onDismiss: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let title: () -> Title
    @ViewBuilder let content: () -> Content

    var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        icon()
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                            )
                        title()
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    Divider()
                        .opacity(palette.isDark ? 0.25 : 0.45)
                    VStack(alignment: .leading, spacing: 12) { content() }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                }
            }
            .frame(maxWidth: width)
            .padding(.horizontal, 24)
            .padding(.top, 78)
        }
    }
}

private struct TemplateCardTitle: View {
    let title: String
    let subtitle: String
    let palette: NekoxThemePalette

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct TemplateRow<Content: View>: View {
    let label: String
    let palette: NekoxThemePalette
    var isCode = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(.system(size: 12, design: isCode ? .monospaced : .default))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .frame(width: 72, alignment: .leading)
                .padding(.top, 8)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct TemplateField: View {
    @Binding var text: String
    var placeholder = ""
    let isFocused: Bool
    let focusRequest: Int
    var isCode = false
    let palette: NekoxThemePalette
    let onFocus: () -> Void
    /// A click beside the text.
    let onTap: () -> Void

    var body: some View {
        OverlayTextField(
            text: $text,
            placeholder: placeholder,
            palette: palette,
            font: isCode ? .monospacedSystemFont(ofSize: 12.5, weight: .regular) : .systemFont(ofSize: 13, weight: .medium),
            focusTrigger: focusRequest,
            isFocused: isFocused,
            onFocus: onFocus
        )
        .padding(.horizontal, 11)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(
                    isFocused && !palette.isDark
                        ? Color.white
                        : Color.primary.opacity(palette.isDark ? 0.09 : 0.05)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(palette.borderFocusSidebar.swiftUIColor.opacity(isFocused ? 0.5 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

private struct TemplateChip: ViewModifier {
    let palette: NekoxThemePalette

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.055))
            )
    }
}

private struct TemplateError: View {
    let message: String?
    let palette: NekoxThemePalette

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(palette.stateDanger.swiftUIColor)
                .lineLimit(3)
        }
    }
}

private struct TemplateButtons: View {
    let hint: String
    let cancel: String
    let confirm: String
    let isSubmitting: Bool
    let palette: NekoxThemePalette
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(hint)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Text(cancel)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.11 : 0.065))
                    )
            }
            Button(action: onConfirm) {
                HStack(spacing: 5) {
                    if isSubmitting { ProgressView().controlSize(.mini) }
                    Text(confirm)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(palette.borderFocusSidebar.relativeLuminance > 0.30 ? Color.black : Color.white)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.borderFocusSidebar.swiftUIColor)
                )
            }
        }
        .buttonStyle(.plain)
        .disabled(isSubmitting)
    }
}
