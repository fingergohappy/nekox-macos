import Foundation
import Observation
import SwiftUI

public enum TextPromptKind: Equatable, Sendable {
    case renameAgent(item: AgentItem)
    case renameSession(host: HostConfig, oldName: String)
    case renameWindow(item: AgentItem, host: HostConfig)
    case newWindow(host: HostConfig, sessionName: String, cwd: String)
    case newSession(host: HostConfig)
}

@MainActor
@Observable
public final class TextPromptModel {
    public let kind: TextPromptKind
    public var text: String
    public var isSubmitting: Bool = false
    public var errorMessage: String?
    public var focusTrigger: Int = 0

    public init(kind: TextPromptKind) {
        self.kind = kind
        switch kind {
        case let .renameAgent(item):
            self.text = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        case let .renameSession(_, oldName):
            self.text = oldName
        case let .renameWindow(item, _):
            self.text = item.pane.windowName
        case .newWindow:
            self.text = "shell"
        case .newSession:
            self.text = "work"
        }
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
        case .renameAgent: "重命名显示名"
        case .renameSession: "重命名 tmux Session"
        case .renameWindow: "重命名 tmux Window"
        case .newWindow: "新建 tmux Window"
        case .newSession: "新建 tmux Session"
        }
    }

    public var subtitle: String {
        switch kind {
        case let .renameAgent(item):
            "\(item.pane.hostLabel) · \(item.pane.session):\(item.pane.windowIndex).\(item.pane.paneIndex) \(item.pane.paneID)（留空恢复默认名）"
        case let .renameSession(host, oldName):
            "\(host.effectiveLabel) · 当前 session: \(oldName)"
        case let .renameWindow(item, host):
            "\(host.effectiveLabel) · \(item.pane.session):\(item.pane.windowIndex) \(item.pane.paneID)"
        case let .newWindow(host, sessionName, _):
            "\(host.effectiveLabel) · 目标 session: \(sessionName)"
        case let .newSession(host):
            "\(host.effectiveLabel) · 创建新 detached tmux session"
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
                            Text(model.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.textPrimary.swiftUIColor)

                            Text(model.subtitle)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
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
                        Text(L10n.s("Esc 取消 · ↵ \(model.confirmLabel)", "Esc Cancel · ↵ Confirm"))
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
