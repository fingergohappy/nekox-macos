import Foundation
import Observation
import SwiftUI

public enum SessionCreationBackend: String, Equatable, Sendable, CaseIterable {
    case axon
    case tmux

    public var label: String {
        switch self {
        case .axon: "AXON"
        case .tmux: "tmux"
        }
    }
}

public enum TextPromptKind: Equatable, Sendable {
    case renameAgent(item: AgentItem)
    case renameSession(host: HostConfig, oldName: String, isAxon: Bool = false)
    case renameWindow(item: AgentItem, host: HostConfig)
    case newWindow(host: HostConfig, sessionName: String, cwd: String, isAxon: Bool = false)
    case newSession(
        host: HostConfig,
        availableBackends: [SessionCreationBackend] = [.tmux],
        defaultBackend: SessionCreationBackend = .tmux
    )
}

@MainActor
@Observable
public final class TextPromptModel {
    public let kind: TextPromptKind
    public var text: String
    public var selectedBackend: SessionCreationBackend
    public let availableBackends: [SessionCreationBackend]
    public var isSubmitting: Bool = false
    public var errorMessage: String?
    public var focusTrigger: Int = 0

    public init(kind: TextPromptKind) {
        self.kind = kind
        switch kind {
        case let .renameAgent(item):
            self.text = item.displayName.isEmpty ? item.pane.windowName : item.displayName
            self.availableBackends = [item.isAxonBacked ? .axon : .tmux]
            self.selectedBackend = item.isAxonBacked ? .axon : .tmux
        case let .renameSession(_, oldName, isAxon):
            self.text = oldName
            self.availableBackends = [isAxon ? .axon : .tmux]
            self.selectedBackend = isAxon ? .axon : .tmux
        case let .renameWindow(item, _):
            self.text = item.pane.windowName
            self.availableBackends = [item.isAxonBacked ? .axon : .tmux]
            self.selectedBackend = item.isAxonBacked ? .axon : .tmux
        case let .newWindow(_, _, _, isAxon):
            self.text = "shell"
            self.availableBackends = [isAxon ? .axon : .tmux]
            self.selectedBackend = isAxon ? .axon : .tmux
        case let .newSession(_, availableBackends, defaultBackend):
            let normalized = availableBackends.isEmpty ? [.tmux] : availableBackends
            self.text = "work"
            self.availableBackends = normalized
            self.selectedBackend = normalized.contains(defaultBackend) ? defaultBackend : normalized[0]
        }
    }

    public func toggleBackend() {
        guard availableBackends.count > 1,
              let idx = availableBackends.firstIndex(of: selectedBackend)
        else { return }
        selectedBackend = availableBackends[(idx + 1) % availableBackends.count]
    }

    public var overlayKind: OverlayKind {
        switch kind {
        case .renameAgent, .renameSession: .renameAgent
        case .renameWindow: .renameWindow
        case .newWindow: .newWindow
        case .newSession: .newSession
        }
    }

    public var title: String {
        switch kind {
        case .renameAgent:
            L10n.s("重命名显示名", "Rename Display Name")
        case let .renameSession(_, _, isAxon):
            isAxon
                ? L10n.s("重命名 Axon Session", "Rename Axon Session")
                : L10n.s("重命名 tmux Session", "Rename tmux Session")
        case let .renameWindow(item, _):
            item.isAxonBacked
                ? L10n.s("重命名 Axon Window", "Rename Axon Window")
                : L10n.s("重命名 tmux Window", "Rename tmux Window")
        case let .newWindow(_, _, _, isAxon):
            isAxon
                ? L10n.s("新建 Axon Window", "New Axon Window")
                : L10n.s("新建 tmux Window", "New tmux Window")
        case .newSession:
            selectedBackend == .axon
                ? L10n.s("新建 Axon Session", "New Axon Session")
                : L10n.s("新建 tmux Session", "New tmux Session")
        }
    }

    public var subtitle: String {
        switch kind {
        case let .renameAgent(item):
            "\(item.pane.hostLabel) · \(item.pane.session):\(item.pane.windowIndex).\(item.pane.paneIndex) \(item.pane.paneID)（留空恢复默认名）"
        case let .renameSession(host, oldName, _):
            "\(host.effectiveLabel) · 当前 session: \(oldName)"
        case let .renameWindow(item, host):
            "\(host.effectiveLabel) · \(item.pane.session):\(item.pane.windowIndex) \(item.pane.paneID)"
        case let .newWindow(host, sessionName, _, _):
            "\(host.effectiveLabel) · 目标 session: \(sessionName)"
        case let .newSession(host, _, _):
            selectedBackend == .axon
                ? L10n.s("\(host.effectiveLabel) · 创建新原生 Axon session", "\(host.effectiveLabel) · Create native Axon session")
                : L10n.s("\(host.effectiveLabel) · 创建新 detached tmux session", "\(host.effectiveLabel) · Create detached tmux session")
        }
    }

    public var placeholder: String {
        switch kind {
        case .renameAgent: "输入自定义显示名（支持中文，留空清除）"
        case .renameSession: "输入新 session 名称"
        case .renameWindow: "输入新 window 名称"
        case .newWindow: "窗口名（默认 shell）"
        case .newSession: "会话名（默认 work）"
        }
    }

    public var confirmLabel: String {
        switch kind {
        case .renameAgent, .renameSession, .renameWindow: "保存"
        case .newWindow, .newSession: "创建"
        }
    }

    public var shouldSelectAllOnAppear: Bool {
        true
    }
}

public struct TextPromptOverlayView: View {
    @Bindable public var model: TextPromptModel
    public let palette: NekoxThemePalette
    public let onConfirm: () -> Void
    public let onCancel: () -> Void

    @Namespace private var backendPickerNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        model: TextPromptModel,
        palette: NekoxThemePalette,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    private var showsBackendPicker: Bool {
        if case .newSession = model.kind {
            return model.availableBackends.count > 1
        }
        return false
    }

    private var isNewSessionSingleBackend: Bool {
        if case .newSession = model.kind {
            return model.availableBackends.count == 1
        }
        return false
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onCancel) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                                .frame(width: 34, height: 34)
                            Image(systemName: iconSymbol)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(model.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary.swiftUIColor)

                                if isNewSessionSingleBackend {
                                    Text(model.selectedBackend.label)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(
                                            model.selectedBackend == .axon
                                                ? palette.borderFocusSidebar.swiftUIColor
                                                : palette.textMuted.swiftUIColor
                                        )
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(
                                                    model.selectedBackend == .axon
                                                        ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12)
                                                        : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                                                )
                                        )
                                }
                            }

                            Text(model.subtitle)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }

                    if showsBackendPicker {
                        HStack(spacing: 4) {
                            ForEach(model.availableBackends, id: \.self) { backend in
                                let isActive = model.selectedBackend == backend
                                let isAxon = backend == .axon
                                Button {
                                    model.selectedBackend = backend
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: isAxon ? "bolt.horizontal.fill" : "terminal")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(backend.label)
                                            .font(.system(size: 11.5, weight: isActive ? .bold : .medium, design: .monospaced))
                                    }
                                    .foregroundStyle(
                                        isActive
                                            ? (isAxon ? palette.borderFocusSidebar.swiftUIColor : palette.textPrimary.swiftUIColor)
                                            : palette.textSecondary.swiftUIColor
                                    )
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background(
                                        Group {
                                            if isActive {
                                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                                    .fill(
                                                        isAxon
                                                            ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.24 : 0.14)
                                                            : (palette.isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.95))
                                                    )
                                                    .matchedGeometryEffect(id: "sessionBackendPill", in: backendPickerNS)
                                            } else {
                                                Color.clear
                                            }
                                        }
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.14), value: model.selectedBackend)
                        .padding(3)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.primary.opacity(palette.isDark ? 0.08 : 0.05), lineWidth: 0.5)
                        )
                    }

                    OverlayTextField(
                        text: $model.text,
                        placeholder: model.placeholder,
                        palette: palette,
                        font: .systemFont(ofSize: 13.5, weight: .medium),
                        selectAllOnAppear: model.shouldSelectAllOnAppear,
                        focusTrigger: model.focusTrigger
                    )
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(palette.borderFocusSidebar.swiftUIColor.opacity(0.45), lineWidth: 1)
                    )

                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.stateDanger.swiftUIColor)
                            .lineLimit(2)
                    }

                    HStack(spacing: 8) {
                        Text(
                            showsBackendPicker
                                ? L10n.s("Tab 切换类型 · Esc 取消 · ↵ \(model.confirmLabel)", "Tab Switch · Esc Cancel · ↵ Confirm")
                                : L10n.s("Esc 取消 · ↵ \(model.confirmLabel)", "Esc Cancel · ↵ Confirm")
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)

                        Spacer(minLength: 0)

                        Button(action: onCancel) {
                            Text(L10n.s("取消", "Cancel"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.textPrimary.swiftUIColor)
                                .padding(.horizontal, 14)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.primary.opacity(palette.isDark ? 0.11 : 0.065))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isSubmitting)

                        Button(action: {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            onConfirm()
                        }) {
                            HStack(spacing: 5) {
                                if model.isSubmitting {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(model.isSubmitting ? L10n.s("处理中…", "Working…") : model.confirmLabel)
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
                        .buttonStyle(.plain)
                        .disabled(model.isSubmitting)
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: 400)
            .padding(.horizontal, 24)
            .padding(.top, 96)
        }
    }

    private var iconSymbol: String {
        switch model.kind {
        case .renameAgent, .renameSession, .renameWindow: "pencil"
        case .newWindow: "plus.rectangle.on.rectangle"
        case .newSession: "folder.badge.plus"
        }
    }
}
