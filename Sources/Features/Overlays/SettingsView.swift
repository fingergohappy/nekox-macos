import AppKit
import Foundation
import GhosttyTheme
import Observation
import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case general
    case hosts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appearance: "外观与主题"
        case .general: "通用与通知"
        case .hosts: "主机与同步"
        }
    }

    public var symbolName: String {
        switch self {
        case .appearance: "paintpalette"
        case .general: "slider.horizontal.3"
        case .hosts: "server.rack"
        }
    }
}

@MainActor
@Observable
public final class SettingsViewModel {
    public var selectedTab: SettingsTab
    public var themeSearchQuery: String = ""
    public private(set) var filteredCommunityThemes: [GhosttyThemeDefinition]
    public var siligodURL: String
    public var siligodToken: String
    public var statusMessage: String?
    public var errorMessage: String?

    private let allCommunityThemes: [GhosttyThemeDefinition]

    public init(
        initialTab: SettingsTab = .appearance,
        config: NekoxConfig,
        communityThemes: [GhosttyThemeDefinition] = GhosttyThemeCatalog.allThemes
    ) {
        self.selectedTab = initialTab
        self.allCommunityThemes = communityThemes
        self.filteredCommunityThemes = communityThemes
        self.siligodURL = config.siligodURL
        self.siligodToken = config.siligodToken
    }

    public func updateThemeSearchQuery(_ query: String) {
        themeSearchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            filteredCommunityThemes = allCommunityThemes
        } else {
            filteredCommunityThemes = allCommunityThemes.filter {
                $0.name.lowercased().contains(trimmed)
            }
        }
    }
}

public struct SettingsView: View {
    @Bindable public var model: SettingsViewModel
    public let config: NekoxConfig
    public let activeSelection: ThemeSelection
    public let palette: NekoxThemePalette
    public let onSelectTheme: (ThemeSelection) -> Void
    public let onUpdateConfig: (@escaping (inout NekoxConfig) -> Void) -> Void
    public let onOpenConfigFile: () -> Void
    public let onDismiss: () -> Void

    private static let debounceChoices: [Int] = [150, 300, 450, 800]
    private static let pollChoices: [Int] = [1000, 1500, 2500, 5000]

    public init(
        model: SettingsViewModel,
        config: NekoxConfig,
        activeSelection: ThemeSelection,
        palette: NekoxThemePalette,
        onSelectTheme: @escaping (ThemeSelection) -> Void,
        onUpdateConfig: @escaping (@escaping (inout NekoxConfig) -> Void) -> Void,
        onOpenConfigFile: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.config = config
        self.activeSelection = activeSelection
        self.palette = palette
        self.onSelectTheme = onSelectTheme
        self.onUpdateConfig = onUpdateConfig
        self.onOpenConfigFile = onOpenConfigFile
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(spacing: 0) {
                    header
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    tabStrip
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    contentArea
                    if model.statusMessage != nil || model.errorMessage != nil {
                        Divider().overlay(palette.borderSubtle.swiftUIColor)
                        statusBar
                    }
                }
            }
            .frame(maxWidth: 720, maxHeight: 540)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
    }

    // MARK: - Header & Tabs

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
            Text("Nekox 设置")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Spacer()
            OverlayKeycap("⌘,", palette: palette)
            OverlayKeycap("Esc", palette: palette)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.bgElevated.swiftUIColor)
                    )
            }
            .buttonStyle(.plain)
            .help("关闭设置 (Esc)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var tabStrip: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let isActive = model.selectedTab == tab
                Button {
                    model.selectedTab = tab
                    model.statusMessage = nil
                    model.errorMessage = nil
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                        Text(tab.title)
                            .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    }
                    .foregroundStyle(
                        isActive
                            ? palette.borderFocusSidebar.swiftUIColor
                            : palette.textSecondary.swiftUIColor
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                isActive
                                    ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10)
                                    : Color.clear
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isActive
                                    ? palette.borderFocusSidebar.swiftUIColor.opacity(0.35)
                                    : Color.clear,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(palette.bgHeader.swiftUIColor.opacity(0.45))
    }

    @ViewBuilder
    private var contentArea: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                switch model.selectedTab {
                case .appearance:
                    appearanceContent
                case .general:
                    generalContent
                case .hosts:
                    hostsContent
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if let error = model.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.stateDanger.swiftUIColor)
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.stateDanger.swiftUIColor)
            } else if let message = model.statusMessage {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.stateDone.swiftUIColor)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(palette.bgHeader.swiftUIColor.opacity(0.5))
    }

    // MARK: - Appearance Tab

    private var appearanceContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Auto theme toggle row
            let isAuto = activeSelection == .auto
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("跟随系统浅深色（Auto）")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                    Text("自动在 Crisp Light 与 Crisp Dark 之间切换")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                Spacer()
                Button {
                    onSelectTheme(.auto)
                    model.statusMessage = "已设为跟随系统浅深色（Auto）"
                } label: {
                    HStack(spacing: 5) {
                        if isAuto {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(isAuto ? "当前启用" : "启用 Auto")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(
                        isAuto
                            ? palette.borderFocusSidebar.swiftUIColor
                            : palette.textPrimary.swiftUIColor
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                isAuto
                                    ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11)
                                    : palette.bgElevated.swiftUIColor
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                isAuto
                                    ? palette.borderFocusSidebar.swiftUIColor.opacity(0.45)
                                    : palette.borderSubtle.swiftUIColor,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
            )

            // 12 Curated Presets
            sectionLabel("精选主题预设（12 套 · 点击立即生效并保存）")
            let columns = [
                GridItem(.flexible(minimum: 0), spacing: 10),
                GridItem(.flexible(minimum: 0), spacing: 10),
            ]
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(ThemePresets.allPresets, id: \.id) { preset in
                    let isSelected: Bool = {
                        if case let .preset(id) = activeSelection {
                            return id == preset.id
                        }
                        return false
                    }()
                    Button {
                        onSelectTheme(.preset(preset.id))
                        model.statusMessage = "已切换并保存主题：\(preset.name)"
                    } label: {
                        presetCard(preset, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                }
            }

            // 485 Ghostty Community Themes
            sectionLabel("Ghostty 社区主题（\(model.filteredCommunityThemes.count) 套）")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                TextField(
                    "搜索社区主题（如 Catppuccin、Tokyo、Everforest、Kanagawa…）",
                    text: Binding(
                        get: { model.themeSearchQuery },
                        set: { model.updateThemeSearchQuery($0) }
                    )
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

                if !model.themeSearchQuery.isEmpty {
                    Button {
                        model.updateThemeSearchQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
            )

            VStack(spacing: 4) {
                ForEach(model.filteredCommunityThemes.prefix(60), id: \.name) { theme in
                    let isSelected: Bool = {
                        if case let .ghostty(name) = activeSelection {
                            return name == theme.name
                        }
                        return false
                    }()
                    Button {
                        onSelectTheme(.ghostty(theme.name))
                        model.statusMessage = "已切换并保存主题：\(theme.name)"
                    } label: {
                        communityThemeRow(theme, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                }
                if model.filteredCommunityThemes.count > 60 {
                    Text("还有 \(model.filteredCommunityThemes.count - 60) 套主题，请输入关键词进一步筛选")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .padding(.top, 4)
                }
                if model.filteredCommunityThemes.isEmpty {
                    Text("没有匹配的社区主题")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private func presetCard(_ preset: NekoxThemePalette, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(preset.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                }
            }

            Text(preset.subtitle)
                .font(.system(size: 10))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)

            HStack(spacing: 5) {
                ForEach(Array(preset.swatches.enumerated()), id: \.offset) { _, hex in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(hex.swiftUIColor)
                        .frame(height: 12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        )
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    isSelected
                        ? palette.bgSelected.swiftUIColor
                        : palette.bgElevated.swiftUIColor.opacity(0.6)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.borderFocusSidebar.swiftUIColor
                        : palette.borderSubtle.swiftUIColor,
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
    }

    private func communityThemeRow(_ theme: GhosttyThemeDefinition, isSelected: Bool) -> some View {
        let preview = NekoxThemePalette.fromGhosttyTheme(theme)
        return HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(Array(preview.swatches.prefix(4).enumerated()), id: \.offset) { _, hex in
                    Circle()
                        .fill(hex.swiftUIColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                }
            }
            Text(theme.name)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
            } else {
                Text(preview.isDark ? "Dark" : "Light")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isSelected
                        ? palette.bgSelected.swiftUIColor
                        : palette.bgElevated.swiftUIColor.opacity(0.35)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isSelected ? palette.borderFocusSidebar.swiftUIColor.opacity(0.55) : Color.clear,
                    lineWidth: 1
                )
        )
    }

    // MARK: - General Tab

    private var generalContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsCard {
                Toggle(
                    isOn: Binding(
                        get: { config.showBareShells },
                        set: { newValue in
                            onUpdateConfig { $0.showBareShells = newValue }
                            model.statusMessage = newValue ? "已开启显示普通终端" : "已切换为仅显示 Agent"
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示普通终端")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                        Text("开启后侧边栏同时列出 zsh / nvim 等非 Agent tmux 窗格（快捷键 s）")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                    }
                }
                .toggleStyle(.switch)
            }

            settingsCard {
                Toggle(
                    isOn: Binding(
                        get: { !config.disableNotifications },
                        set: { enabled in
                            onUpdateConfig { $0.disableNotifications = !enabled }
                            model.statusMessage = enabled ? "已启用桌面通知" : "已关闭桌面通知"
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用桌面通知")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                        Text("当 Agent 完成或进入 waiting 状态时发送 macOS 原生通知")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                    }
                }
                .toggleStyle(.switch)
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("预览防抖延迟")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                    Text("侧栏 j/k 移动时停顿多久再切换预览窗格（follow_debounce_ms）")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                    choiceChips(
                        values: Self.debounceChoices,
                        selected: config.followDebounceMs,
                        label: { "\($0)ms" }
                    ) { value in
                        onUpdateConfig { $0.followDebounceMs = value }
                        model.statusMessage = "预览防抖已设为 \(value)ms"
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("轮询刷新间隔")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                    Text("发现与同步主机 tmux 状态的间隔（poll_interval_ms，重启后生效）")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                    choiceChips(
                        values: Self.pollChoices,
                        selected: config.pollIntervalMs,
                        label: { "\($0)ms" }
                    ) { value in
                        onUpdateConfig { $0.pollIntervalMs = value }
                        model.statusMessage = "轮询间隔已设为 \(value)ms"
                    }
                }
            }
        }
    }

    // MARK: - Hosts & Sync Tab

    private var hostsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                sectionLabel("主机 tmux -C 流式模式（新打开 Tab 生效）")
                Spacer()
                Button(action: onOpenConfigFile) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10.5))
                        Text("编辑 config.toml")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.09))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.borderFocusSidebar.swiftUIColor.opacity(0.32), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 8) {
                ForEach(config.hosts) { host in
                    settingsCard {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(host.effectiveLabel)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                                    Text(host.local ? "local" : host.effectiveTransport)
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(palette.textMuted.swiftUIColor)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(palette.bgHeader.swiftUIColor)
                                        )
                                }
                                if !host.ssh.isEmpty {
                                    Text("ssh: \(host.ssh)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(palette.textMuted.swiftUIColor)
                                }
                            }
                            Spacer()
                            Toggle(
                                "tmux -C",
                                isOn: Binding(
                                    get: { host.effectiveControlMode },
                                    set: { newValue in
                                        let hostID = host.id
                                        onUpdateConfig { cfg in
                                            if let idx = cfg.hosts.firstIndex(where: { $0.id == hostID }) {
                                                cfg.hosts[idx].controlMode = newValue
                                            }
                                        }
                                        model.statusMessage = "\(host.effectiveLabel) 的 tmux -C 已\(newValue ? "开启" : "关闭")（新 Tab 生效）"
                                    }
                                )
                            )
                            .toggleStyle(.switch)
                            .labelsHidden()
                            Text(host.effectiveControlMode ? "tmux -C 开" : "PTY 兼容")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                                .frame(width: 72, alignment: .trailing)
                        }
                    }
                }
            }

            sectionLabel("SiliGo Hub 同步（可选，留空完全静默）")
            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("siligod_url")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                        TextField("http://127.0.0.1:8787（留空不启用）", text: $model.siligodURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("siligod_token")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                        SecureField("可选（也可通过环境变量 SILIGOD_TOKEN 提供）", text: $model.siligodToken)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    HStack {
                        Spacer()
                        Button {
                            let url = model.siligodURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            let token = model.siligodToken.trimmingCharacters(in: .whitespacesAndNewlines)
                            onUpdateConfig { cfg in
                                cfg.siligodURL = url
                                cfg.siligodToken = token
                            }
                            model.statusMessage = url.isEmpty ? "已清空并关闭 SiliGo 同步" : "已保存 SiliGo 配置（重启后重新建链）"
                        } label: {
                            Text("保存 SiliGo 配置")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(palette.borderFocusSidebar.swiftUIColor)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Small UI Helpers

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(palette.textSecondary.swiftUIColor)
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
            )
    }

    private func choiceChips(
        values: [Int],
        selected: Int,
        label: @escaping (Int) -> String,
        onSelect: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            ForEach(values, id: \.self) { value in
                let isSelected = (value == selected)
                Button {
                    onSelect(value)
                } label: {
                    Text(label(value))
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .monospaced))
                        .foregroundStyle(
                            isSelected
                                ? palette.borderFocusSidebar.swiftUIColor
                                : palette.textSecondary.swiftUIColor
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    isSelected
                                        ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10)
                                        : palette.bgHeader.swiftUIColor.opacity(0.6)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    isSelected
                                        ? palette.borderFocusSidebar.swiftUIColor.opacity(0.45)
                                        : palette.borderSubtle.swiftUIColor,
                                    lineWidth: 1
                                )
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}
