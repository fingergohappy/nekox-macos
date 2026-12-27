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
            "\(item.pane.hostLabel) · \(item.pane.session):\(item.pane.windowIndex).\(item.pane.paneIndex) \(item.pane.paneID)"
        case let .renameSession(host, oldName, _):
            "\(host.effectiveLabel) · \(oldName)"
        case let .renameWindow(item, host):
            "\(host.effectiveLabel) · \(item.pane.session):\(item.pane.windowIndex) \(item.pane.paneID)"
        case let .newWindow(host, sessionName, _, _):
            "\(host.effectiveLabel) · \(sessionName)"
        case let .newSession(host, _, _):
            host.effectiveLabel
        }
    }

    public var placeholder: String {
        switch kind {
        case .renameAgent: L10n.s("留空用默认名", "Empty for the Default Name")
        case .renameSession: L10n.s("名称", "Name")
        case .renameWindow: L10n.s("名称", "Name")
        case .newWindow: "shell"
        case .newSession: "work"
        }
    }

    public var confirmLabel: String {
        switch kind {
        case .renameAgent, .renameSession, .renameWindow: L10n.s("保存", "Save")
        case .newWindow, .newSession: L10n.s("创建", "Create")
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
            OverlayGlassCard(palette: palette) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        OverlayIconTile(systemName: iconSymbol, palette: palette)
                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 6) {
                                Text(model.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary.swiftUIColor)

                                if isNewSessionSingleBackend {
                                    OverlayBadge(model.selectedBackend.label, palette: palette)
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
                        OverlayChoice(
                            titles: model.availableBackends.map(\.label),
                            icons: model.availableBackends.map { $0 == .axon ? "bolt.horizontal.fill" : "terminal" },
                            selected: model.availableBackends.firstIndex(of: model.selectedBackend) ?? 0,
                            palette: palette
                        ) { model.selectedBackend = model.availableBackends[$0] }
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
                    .overlayField(isFocused: true, palette: palette)

                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 9) {
                        if showsBackendPicker {
                            OverlayHint("Tab", L10n.s("切换", "Switch"), palette: palette)
                        }
                        Spacer(minLength: 0)
                        OverlayButton(title: L10n.s("取消", "Cancel"), key: "Esc", palette: palette, action: onCancel)
                        OverlayButton(title: model.confirmLabel, key: "↵", isPrimary: true, isBusy: model.isSubmitting, palette: palette) {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            onConfirm()
                        }
                    }
                    .disabled(model.isSubmitting)
                }
                .padding(18)
            }
            .frame(maxWidth: 400)
            .padding(.horizontal, 24)
            .padding(.top, OverlayMetrics.top)
            .padding(.bottom, OverlayMetrics.bottom)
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
