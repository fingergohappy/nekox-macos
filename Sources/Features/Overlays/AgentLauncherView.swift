import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
public final class AgentLauncherModel {
    public let host: HostConfig
    public let sessionName: String
    public let isAxon: Bool
    public var cwd: String
    public let presets: [AgentPreset]
    public var selectedIndex: Int = 0
    public var isSubmitting: Bool = false
    public var errorMessage: String?

    public init(
        host: HostConfig,
        sessionName: String,
        cwd: String = "~",
        isAxon: Bool = false,
        userPresets: [AgentPreset] = []
    ) {
        self.host = host
        self.sessionName = sessionName.isEmpty ? "agents" : sessionName
        self.isAxon = isAxon
        self.cwd = cwd.isEmpty ? "~" : cwd

        var merged: [AgentPreset] = []
        var userCommands = Set<String>()
        for preset in userPresets {
            let cmd = preset.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { continue }
            userCommands.insert(cmd)
            merged.append(preset)
        }

        let builtIns: [AgentPreset] = [
            AgentPreset(id: "builtin-claude", name: "Claude", command: "claude"),
            AgentPreset(id: "builtin-codex", name: "Codex", command: "codex"),
            AgentPreset(id: "builtin-agy", name: "Agy", command: "agy"),
        ]
        for builtin in builtIns where !userCommands.contains(builtin.command) {
            merged.append(builtin)
        }
        merged.append(AgentPreset(id: "builtin-shell", name: "Shell", command: ""))
        self.presets = merged
    }

    public func moveUp() {
        guard !presets.isEmpty else { return }
        selectedIndex = max(0, selectedIndex - 1)
    }

    public func moveDown() {
        guard !presets.isEmpty else { return }
        selectedIndex = min(presets.count - 1, selectedIndex + 1)
    }

    public func selectedPreset() -> AgentPreset? {
        preset(at: selectedIndex)
    }

    public func preset(at index: Int) -> AgentPreset? {
        guard index >= 0, index < presets.count else { return nil }
        return presets[index]
    }

    public static func iconKind(for command: String) -> SidebarIconKind {
        let first = command
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first
            .map { String($0).lowercased() } ?? ""
        if first.hasPrefix("cl") || first.contains("claude") {
            return .claude
        }
        if first.hasPrefix("codex") || first.hasPrefix("cx") {
            return .codex
        }
        if first.hasPrefix("agy") {
            return .agy
        }
        if first == "pi" || first.hasPrefix("pi-") {
            return .pi
        }
        return .shell
    }
}

public struct AgentLauncherView: View {
    @Bindable public var model: AgentLauncherModel
    public let palette: NekoxThemePalette
    public let onLaunchPreset: (AgentPreset) -> Void
    public let onOpenPresetSettings: () -> Void
    public let onDismiss: () -> Void

    public init(
        model: AgentLauncherModel,
        palette: NekoxThemePalette,
        onLaunchPreset: @escaping (AgentPreset) -> Void,
        onOpenPresetSettings: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onLaunchPreset = onLaunchPreset
        self.onOpenPresetSettings = onOpenPresetSettings
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider()
                        .opacity(palette.isDark ? 0.25 : 0.45)

                    ScrollView(.vertical, showsIndicators: model.presets.count > 8) {
                        VStack(spacing: 3) {
                            ForEach(Array(model.presets.enumerated()), id: \.element.id) { index, preset in
                                presetRow(index: index, preset: preset)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 340)

                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.stateDanger.swiftUIColor)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 8)
                    }

                    Divider()
                        .opacity(palette.isDark ? 0.22 : 0.4)
                    footer
                }
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.top, 78)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                    .frame(width: 28, height: 28)
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L10n.s("新建 Agent 窗口", "New Agent Window"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                HStack(spacing: 5) {
                    Text("\(model.host.effectiveLabel) · \(model.sessionName)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                    Text(model.isAxon ? "AXON" : "tmux")
                        .font(.system(size: 8.5, weight: model.isAxon ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(
                            model.isAxon
                                ? palette.borderFocusSidebar.swiftUIColor
                                : palette.textMuted.swiftUIColor
                        )
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    model.isAxon
                                        ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12)
                                        : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                                )
                        )
                }
            }

            Spacer(minLength: 8)

            Button(action: onOpenPresetSettings) {
                Text(L10n.s("管理预设", "Manage"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.10))
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func presetRow(index: Int, preset: AgentPreset) -> some View {
        let isSelected = index == model.selectedIndex
        let cmdLabel = preset.command.isEmpty ? L10n.s("默认 shell", "default shell") : preset.command
        return Button {
            model.selectedIndex = index
            onLaunchPreset(preset)
        } label: {
            HStack(spacing: 10) {
                if index < 9 {
                    Text("\(index + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? palette.borderFocusSidebar.swiftUIColor : palette.textMuted.swiftUIColor)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.06))
                        )
                }

                ProviderIconView(kind: AgentLauncherModel.iconKind(for: preset.command), palette: palette)
                    .frame(width: 16, height: 16)

                Text(preset.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)

                Text(cmdLabel)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.055))
                    )
                    .lineLimit(1)

                Spacer(minLength: 4)

                if !preset.cwd.isEmpty {
                    Text(preset.cwd)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.26 : 0.14)
                            : Color.clear
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.isSubmitting)
        .onHover { hovering in
            if hovering {
                model.selectedIndex = index
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(L10n.s("1–9 秒建 · j/k 选择 · ↵ 创建 · Esc 取消", "1–9 Launch · j/k Select · ↵ Create · Esc Cancel"))
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            Spacer()
            if model.isSubmitting {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
