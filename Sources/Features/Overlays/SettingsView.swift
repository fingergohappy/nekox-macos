import AppKit
import Foundation
import GhosttyTheme
import Observation
import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case appearance
    case general
    case shortcuts
    case presets
    case hosts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appearance: "外观"
        case .general: "通用"
        case .shortcuts: "快捷键"
        case .presets: "Agent 预设"
        case .hosts: "主机与同步"
        }
    }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .appearance: L10n.s("外观", "Appearance")
        case .general: L10n.s("通用", "General")
        case .shortcuts: L10n.s("快捷键", "Shortcuts")
        case .presets: L10n.s("Agent 预设", "Agent Presets")
        case .hosts: L10n.s("主机与同步", "Hosts & Sync")
        }
    }

    public var symbolName: String {
        switch self {
        case .appearance: "paintbrush.fill"
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .presets: "sparkles"
        case .hosts: "server.rack"
        }
    }

    public var badgeColor: Color {
        switch self {
        case .appearance: .indigo
        case .general: .gray
        case .shortcuts: .orange
        case .presets: .purple
        case .hosts: .blue
        }
    }
}

public enum CommunityThemeToneFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case light
    case dark

    public var id: String { rawValue }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .all: L10n.s("全部", "All")
        case .light: L10n.s("浅色", "Light")
        case .dark: L10n.s("深色", "Dark")
        }
    }
}

public enum ThemeAssignTarget: String, CaseIterable, Identifiable, Sendable {
    case single
    case light
    case dark

    public var id: String { rawValue }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .single: L10n.s("锁定单主题", "Single Theme")
        case .light: L10n.s("☀️ 浅色模式", "☀️ Light Mode")
        case .dark: L10n.s("🌙 深色模式", "🌙 Dark Mode")
        }
    }

    @MainActor
    public var shortTitle: String {
        switch self {
        case .single: L10n.s("单主题", "Single")
        case .light: L10n.s("☀️ 浅色用", "☀️ Light")
        case .dark: L10n.s("🌙 深色用", "🌙 Dark")
        }
    }
}

@MainActor
@Observable
public final class SettingsViewModel {
    public var selectedTab: SettingsTab
    public var config: NekoxConfig
    public var activeSelection: ThemeSelection
    public var themeAssignTarget: ThemeAssignTarget = .single
    public var themeSearchQuery: String = ""
    public var themeToneFilter: CommunityThemeToneFilter = .all
    public private(set) var filteredCommunityThemes: [GhosttyThemeDefinition]
    public var siligodURL: String
    public var siligodToken: String
    public var axonSocketPath: String
    public var axonURL: String
    public var axonToken: String
    public var axonQuicAddr: String
    public var axonPreferQuic: Bool
    public var isTestingAxon: Bool = false
    public var axonTestResult: String?
    public var notificationAuthStatus: NotificationAuthorizationSummary = .notDetermined
    public var isSendingTestNotification: Bool = false
    public var pairingURL: String
    public var pairingToken: String
    public var pairingName: String
    public var pairingQuicPort: String
    public var showPairingQRCode: Bool = false
    public var isLoadingLocalPairing: Bool = false
    public var importPairingURIInput: String = ""
    public var newPresetName: String = ""
    public var newPresetCommand: String = ""
    public var newPresetCwd: String = ""
    public var recordingAction: ShortcutActionID?
    public var configLoadError: String?
    public var statusMessage: String?
    public var errorMessage: String?
    public weak var settingsWindow: NSWindow?

    private let allCommunityThemes: [GhosttyThemeDefinition]

    public var totalCommunityThemeCount: Int {
        allCommunityThemes.count
    }

    public init(
        initialTab: SettingsTab = .appearance,
        config: NekoxConfig,
        activeSelection: ThemeSelection = .auto,
        communityThemes: [GhosttyThemeDefinition] = GhosttyThemeCatalog.allThemes
    ) {
        self.selectedTab = initialTab
        self.config = config
        self.activeSelection = activeSelection
        self.allCommunityThemes = communityThemes
        self.filteredCommunityThemes = communityThemes
        self.siligodURL = config.siligodURL
        self.siligodToken = config.siligodToken
        self.axonSocketPath = config.axonSocketPath
        self.axonURL = config.axonURL
        self.axonToken = config.axonToken
        self.axonQuicAddr = config.axonQuicAddr
        self.axonPreferQuic = config.axonPreferQuic
        let initialPairingURL = config.axonURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.siligodURL.trimmingCharacters(in: .whitespacesAndNewlines)
            : config.axonURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialPairingToken = config.axonToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.siligodToken.trimmingCharacters(in: .whitespacesAndNewlines)
            : config.axonToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let localHostLabel = config.hosts.first(where: { $0.local })?.effectiveLabel
        let fallbackHostName = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.pairingURL = initialPairingURL
        self.pairingToken = initialPairingToken
        self.pairingName = (localHostLabel?.isEmpty == false ? localHostLabel! : (fallbackHostName.isEmpty ? "Nekox" : fallbackHostName))
        self.pairingQuicPort = PairingURIHelper.extractQuicPort(from: config.axonQuicAddr).map(String.init) ?? ""
    }

    public func sync(config: NekoxConfig, activeSelection: ThemeSelection) {
        self.config = config
        self.activeSelection = activeSelection
    }

    @discardableResult
    public func applyImportedPairingURI(_ rawURI: String) -> PairingPayload? {
        guard let imported = PairingURIHelper.parse(rawURI) else {
            return nil
        }
        let quicAddr = PairingURIHelper.buildQuicAddr(fromURL: imported.url, quicPort: imported.quicPort) ?? ""
        axonURL = imported.url
        axonToken = imported.token
        axonQuicAddr = quicAddr
        pairingURL = imported.url
        pairingToken = imported.token
        pairingName = imported.name
        pairingQuicPort = imported.quicPort.map(String.init) ?? ""
        importPairingURIInput = ""
        return imported
    }

    public var activePreviewPalette: NekoxThemePalette {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return ThemeRegistry.palette(for: activeSelection, systemIsDark: isDark)
    }

    public static func isDarkTheme(_ theme: GhosttyThemeDefinition) -> Bool {
        theme.isDark
    }

    public func updateThemeSearchQuery(_ query: String) {
        themeSearchQuery = query
        recomputeFilteredCommunityThemes()
    }

    public func updateThemeToneFilter(_ filter: CommunityThemeToneFilter) {
        themeToneFilter = filter
        recomputeFilteredCommunityThemes()
    }

    private func recomputeFilteredCommunityThemes() {
        let trimmed = themeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        filteredCommunityThemes = allCommunityThemes.filter { theme in
            switch themeToneFilter {
            case .all:
                break
            case .light:
                if Self.isDarkTheme(theme) { return false }
            case .dark:
                if !Self.isDarkTheme(theme) { return false }
            }
            if !trimmed.isEmpty {
                return theme.name.lowercased().contains(trimmed)
            }
            return true
        }
    }
}

private struct SettingsVisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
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

private struct SettingsWindowDragArea: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        let view = DraggableView()
        return view
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class DraggableView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

@MainActor
private final class ShortcutCaptureMonitor {
    private nonisolated(unsafe) var monitor: Any?
    private nonisolated(unsafe) var resignObserver: NSObjectProtocol?

    func start(
        targetWindow: NSWindow?,
        onCapture: @escaping @MainActor (KeyShortcut) -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onInvalid: @escaping @MainActor () -> Void
    ) {
        stop()
        if let targetWindow {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: targetWindow,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    onCancel()
                }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak targetWindow] event in
            if let targetWindow, event.window !== targetWindow {
                return event
            }
            if event.keyCode == 53 { // kVK_Escape
                onCancel()
                return nil
            }
            if let shortcut = KeyShortcut.from(event: event) {
                onCapture(shortcut)
            } else {
                onInvalid()
            }
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }
}

public struct SettingsView: View {
    @Bindable public var model: SettingsViewModel
    public let onSelectTheme: (ThemeSelection) -> Void
    public let onUpdateConfig: (@escaping (inout NekoxConfig) -> Void) -> Void
    public let onOpenConfigFile: () -> Void
    public let onRevealConfigFile: () -> Void
    public let onReloadConfig: () -> Void
    public let onFetchNotificationStatus: () async -> NotificationAuthorizationSummary
    public let onSendTestNotification: () async -> (Bool, NotificationAuthorizationSummary)

    @Environment(\.colorScheme) private var colorScheme
    @State private var captureMonitor = ShortcutCaptureMonitor()

    private static let debounceChoices: [(ms: Int, label: String)] = [
        (150, "150 ms"),
        (300, "300 ms"),
        (450, "450 ms"),
        (800, "800 ms"),
    ]
    private static let pollChoices: [(ms: Int, label: String)] = [
        (1000, "1.0 秒"),
        (1500, "1.5 秒"),
        (2500, "2.5 秒"),
        (5000, "5.0 秒"),
    ]

    public init(
        model: SettingsViewModel,
        onSelectTheme: @escaping (ThemeSelection) -> Void,
        onUpdateConfig: @escaping (@escaping (inout NekoxConfig) -> Void) -> Void,
        onOpenConfigFile: @escaping () -> Void,
        onRevealConfigFile: @escaping () -> Void = {},
        onReloadConfig: @escaping () -> Void = {},
        onFetchNotificationStatus: @escaping () async -> NotificationAuthorizationSummary = { .unavailable },
        onSendTestNotification: @escaping () async -> (Bool, NotificationAuthorizationSummary) = { (false, .unavailable) }
    ) {
        self.model = model
        self.onSelectTheme = onSelectTheme
        self.onUpdateConfig = onUpdateConfig
        self.onOpenConfigFile = onOpenConfigFile
        self.onRevealConfigFile = onRevealConfigFile
        self.onReloadConfig = onReloadConfig
        self.onFetchNotificationStatus = onFetchNotificationStatus
        self.onSendTestNotification = onSendTestNotification
    }

    public var body: some View {
        let palette = model.activePreviewPalette

        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)
                .background(
                    LinearGradient(
                        colors: [
                            palette.bgSidebar.swiftUIColor.opacity(palette.isDark ? 0.64 : 0.56),
                            palette.bgSidebar.blended(with: palette.bgElevated, ratio: 0.25).swiftUIColor.opacity(palette.isDark ? 0.58 : 0.48),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            Rectangle()
                .fill(palette.borderSubtle.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.65))
                .frame(width: 1)

            VStack(spacing: 0) {
                detailHeader
                if let loadError = model.configLoadError {
                    configLoadErrorBanner(loadError)
                }
                detailForm
                if model.statusMessage != nil || model.errorMessage != nil {
                    Divider()
                    statusBanner
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                LinearGradient(
                    colors: [
                        palette.bgHeader.swiftUIColor.opacity(palette.isDark ? 0.52 : 0.46),
                        palette.bgHeader.blended(with: palette.bgSidebar, ratio: 0.35).swiftUIColor.opacity(palette.isDark ? 0.46 : 0.40),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .background(SettingsVisualEffectView(material: .hudWindow, blendingMode: .behindWindow, state: .active))
        .tint(palette.borderFocusSidebar.swiftUIColor)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 640, minHeight: 460)
        .task(id: model.selectedTab) {
            if model.selectedTab == .general {
                model.notificationAuthStatus = await onFetchNotificationStatus()
            } else if model.selectedTab == .hosts {
                let urlEmpty = model.pairingURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let tokenEmpty = model.pairingToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if urlEmpty || tokenEmpty {
                    await loadLocalAxonPairing(silent: true)
                }
            }
        }
        .onChange(of: model.selectedTab) { _, _ in
            stopRecording()
            model.showPairingQRCode = false
        }
        .onChange(of: model.recordingAction) { _, newValue in
            if let action = newValue {
                beginCapture(for: action)
            } else {
                captureMonitor.stop()
            }
        }
        .onDisappear {
            stopRecording()
            model.showPairingQRCode = false
        }
    }

    private func stopRecording() {
        captureMonitor.stop()
        if model.recordingAction != nil {
            model.recordingAction = nil
        }
    }

    private func beginCapture(for action: ShortcutActionID) {
        model.errorMessage = nil
        model.statusMessage = L10n.s("请按下「\(action.localizedTitle)」的新快捷键（Esc 取消）", "Press a new shortcut for “\(action.localizedTitle)” (Esc to cancel)")
        captureMonitor.start(
            targetWindow: model.settingsWindow,
            onCapture: { shortcut in
                let registry = ShortcutRegistry(configMap: model.config.shortcuts)
                if let conflict = registry.conflictingAction(for: shortcut, excluding: action) {
                    model.errorMessage = L10n.s(
                        "快捷键 \(shortcut.displayString) 已被「\(conflict.localizedTitle)」占用",
                        "\(shortcut.displayString) is already used by “\(conflict.localizedTitle)”"
                    )
                    model.statusMessage = nil
                    stopRecording()
                    return
                }
                onUpdateConfig { cfg in
                    if shortcut == action.defaultBinding {
                        cfg.shortcuts.removeValue(forKey: action.rawValue)
                    } else {
                        cfg.shortcuts[action.rawValue] = shortcut.configString
                    }
                }
                model.errorMessage = nil
                model.statusMessage = L10n.s(
                    "已更新「\(action.localizedTitle)」为 \(shortcut.displayString)",
                    "Updated “\(action.localizedTitle)” to \(shortcut.displayString)"
                )
                stopRecording()
            },
            onCancel: {
                model.statusMessage = nil
                stopRecording()
            },
            onInvalid: {
                model.errorMessage = L10n.s(
                    "全局快捷键需包含 ⌘ / ⌥ / ⌃ 修饰键（或 F1–F12）",
                    "Global shortcuts require ⌘ / ⌥ / ⌃ (or F1–F12)"
                )
                model.statusMessage = nil
                stopRecording()
            }
        )
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsWindowDragArea()
                .frame(height: 38)

            ForEach(SettingsTab.allCases) { tab in
                let isSelected = model.selectedTab == tab
                Button {
                    model.selectedTab = tab
                    model.statusMessage = nil
                    model.errorMessage = nil
                } label: {
                    settingsTabRowLabel(tab: tab, isSelected: isSelected)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func settingsTabRowLabel(tab: SettingsTab, isSelected: Bool) -> some View {
        let rowContent = HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(tab.badgeColor)
                Image(systemName: tab.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)

            Text(tab.localizedTitle)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(settingsTabTextColor(isSelected: isSelected))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

        if isSelected {
            let palette = model.activePreviewPalette
            let accent = palette.borderFocusSidebar.swiftUIColor
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            if #available(macOS 26.0, *) {
                rowContent
                    .glassEffect(.clear, in: shape)
                    .overlay(
                        shape.strokeBorder(accent.opacity(0.45), lineWidth: 0.75)
                    )
                    .shadow(
                        color: Color.black.opacity(palette.isDark ? 0.32 : 0.10),
                        radius: 5,
                        x: 0,
                        y: 2
                    )
            } else {
                rowContent
                    .background(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(accent)
                    )
            }
        } else {
            rowContent
        }
    }

    private func settingsTabTextColor(isSelected: Bool) -> Color {
        guard isSelected else { return .primary }
        if #available(macOS 26.0, *) {
            return .primary
        }
        return .white
    }

    // MARK: - Detail Pane

    private var detailHeader: some View {
        ZStack(alignment: .leading) {
            SettingsWindowDragArea()
            Text(model.selectedTab.localizedTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.activePreviewPalette.textPrimary.swiftUIColor)
                .padding(.leading, 20)
        }
        .frame(height: 38)
    }

    @ViewBuilder
    private var detailForm: some View {
        Form {
            switch model.selectedTab {
            case .appearance:
                appearanceSections
            case .general:
                generalSections
            case .shortcuts:
                shortcutsSections
            case .presets:
                presetsSections
            case .hosts:
                hostsSections
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
    }

    private func configLoadErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text(L10n.s(
                "config.toml 解析失败，已阻止覆盖保存：\(message)",
                "Failed to parse config.toml; saving is blocked to protect your file: \(message)"
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(.primary)
            .lineLimit(2)
            Spacer(minLength: 4)
            Button(L10n.s("重新加载", "Reload")) {
                onReloadConfig()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button(L10n.s("编辑文件", "Edit")) {
                onOpenConfigFile()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
    }

    private var statusBanner: some View {
        HStack(spacing: 7) {
            if let error = model.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            } else if let message = model.statusMessage {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    // MARK: - Appearance Sections

    private func applyPickedTheme(_ picked: ThemeSelection, displayName: String) {
        switch model.themeAssignTarget {
        case .single:
            onSelectTheme(picked)
            model.statusMessage = L10n.s("已应用固定主题：\(displayName)", "Applied fixed theme: \(displayName)")
        case .light:
            let next = model.activeSelection.settingLight(picked)
            onSelectTheme(next)
            model.statusMessage = L10n.s(
                "已将浅色模式设为：\(displayName)（跟随系统浅深色自动切换）",
                "Set Light Mode theme to \(displayName) (follows system appearance)"
            )
        case .dark:
            let next = model.activeSelection.settingDark(picked)
            onSelectTheme(next)
            model.statusMessage = L10n.s(
                "已将深色模式设为：\(displayName)（跟随系统浅深色自动切换）",
                "Set Dark Mode theme to \(displayName) (follows system appearance)"
            )
        }
    }

    private func assignThemeToLight(_ picked: ThemeSelection, displayName: String) {
        let next = model.activeSelection.settingLight(picked)
        onSelectTheme(next)
        model.statusMessage = L10n.s(
            "已将浅色模式设为：\(displayName)（跟随系统浅深色自动切换）",
            "Set Light Mode theme to \(displayName) (follows system appearance)"
        )
    }

    private func assignThemeToDark(_ picked: ThemeSelection, displayName: String) {
        let next = model.activeSelection.settingDark(picked)
        onSelectTheme(next)
        model.statusMessage = L10n.s(
            "已将深色模式设为：\(displayName)（跟随系统浅深色自动切换）",
            "Set Dark Mode theme to \(displayName) (follows system appearance)"
        )
    }

    private func adaptivePairSlotCard(
        title: String,
        symbol: String,
        palette: NekoxThemePalette,
        isTargetActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let accent = model.activePreviewPalette.borderFocusSidebar.swiftUIColor
        return Button(action: action) {
            HStack(spacing: 8) {
                miniHalfPalettePreview(palette)
                    .frame(width: 44, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isTargetActive ? accent : .secondary)
                        Text(title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isTargetActive ? accent : .secondary)
                    }
                    Text(palette.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if isTargetActive {
                    Image(systemName: "hand.point.down.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isTargetActive ? accent.opacity(0.10) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isTargetActive ? accent : Color.primary.opacity(0.12),
                        lineWidth: isTargetActive ? 1.5 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var appearanceSections: some View {
        let lightSelection = model.activeSelection.resolvedLightSelection
        let darkSelection = model.activeSelection.resolvedDarkSelection
        let lightPalette = ThemeRegistry.palette(for: lightSelection, systemIsDark: false)
        let darkPalette = ThemeRegistry.palette(for: darkSelection, systemIsDark: true)

        Section(L10n.s("外观模式", "Appearance Mode")) {
            HStack(spacing: 14) {
                appearanceModeCard(
                    title: L10n.s("自动", "Auto"),
                    kind: .auto,
                    isSelected: model.activeSelection.isAdaptive
                ) {
                    let isDefaultCrisp = lightSelection == .preset(ThemePresets.crispLight.id)
                        && darkSelection == .preset(ThemePresets.crispDark.id)
                    let next: ThemeSelection = isDefaultCrisp
                        ? .auto
                        : .customAdaptive(light: lightSelection.configValue, dark: darkSelection.configValue)
                    onSelectTheme(next)
                    model.statusMessage = L10n.s(
                        "已设为跟随系统自动切换浅色 / 深色主题",
                        "Following system Light / Dark appearance"
                    )
                }

                appearanceModeCard(
                    title: L10n.s("浅色", "Light"),
                    kind: .light,
                    isSelected: !model.activeSelection.isAdaptive && !model.activePreviewPalette.isDark
                ) {
                    model.themeAssignTarget = .single
                    onSelectTheme(lightSelection)
                    model.statusMessage = L10n.s("已锁定浅色主题：\(lightPalette.name)", "Locked Light theme: \(lightPalette.name)")
                }

                appearanceModeCard(
                    title: L10n.s("深色", "Dark"),
                    kind: .dark,
                    isSelected: !model.activeSelection.isAdaptive && model.activePreviewPalette.isDark
                ) {
                    model.themeAssignTarget = .single
                    onSelectTheme(darkSelection)
                    model.statusMessage = L10n.s("已锁定深色主题：\(darkPalette.name)", "Locked Dark theme: \(darkPalette.name)")
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    adaptivePairSlotCard(
                        title: L10n.s("浅色模式使用", "Light Mode"),
                        symbol: "sun.max.fill",
                        palette: lightPalette,
                        isTargetActive: model.themeAssignTarget == .light
                    ) {
                        if model.themeAssignTarget == .light {
                            model.themeAssignTarget = .single
                        } else {
                            model.themeAssignTarget = .light
                            model.updateThemeToneFilter(.light)
                        }
                    }

                    adaptivePairSlotCard(
                        title: L10n.s("深色模式使用", "Dark Mode"),
                        symbol: "moon.fill",
                        palette: darkPalette,
                        isTargetActive: model.themeAssignTarget == .dark
                    ) {
                        if model.themeAssignTarget == .dark {
                            model.themeAssignTarget = .single
                        } else {
                            model.themeAssignTarget = .dark
                            model.updateThemeToneFilter(.dark)
                        }
                    }
                }

                if model.themeAssignTarget == .light || model.themeAssignTarget == .dark {
                    HStack(spacing: 6) {
                        Text(
                            model.themeAssignTarget == .light
                                ? L10n.s("点下方任意主题即可替换「浅色模式」", "Click any theme below to set Light Mode")
                                : L10n.s("点下方任意主题即可替换「深色模式」", "Click any theme below to set Dark Mode")
                        )
                        .font(.caption)
                        .foregroundStyle(model.activePreviewPalette.borderFocusSidebar.swiftUIColor)
                        Spacer()
                        Button(L10n.s("完成", "Done")) {
                            model.themeAssignTarget = .single
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                } else {
                    Text(L10n.s(
                        "点击上方「浅色 / 深色」槽位，即可把任意精选或内置主题自由配对。",
                        "Click either slot above to freely pair any curated or built-in theme for Light and Dark mode."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
        }

        Section(L10n.s("终端聚焦荧光", "Terminal Focus Glow")) {
            Toggle(
                isOn: Binding(
                    get: { model.config.terminalFocusGlow },
                    set: { newValue in
                        onUpdateConfig { $0.terminalFocusGlow = newValue }
                        model.statusMessage = newValue
                            ? L10n.s("已开启终端聚焦荧光边框", "Terminal focus glow enabled")
                            : L10n.s("已关闭荧光效果（保留细边框）", "Terminal focus glow disabled")
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("开启荧光边框", "Enable Fluorescent Focus Border"))
                    Text(L10n.s("聚焦终端或分屏时显示细荧光描边与柔和光晕", "Show a thin glowing halo around the focused terminal or split pane"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if model.config.terminalFocusGlow {
                let activePalette = model.activePreviewPalette
                let currentGlowValue = model.config.terminalFocusGlowColor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                HStack(spacing: 10) {
                    ForEach(TerminalGlowPreset.allCases) { preset in
                        let isSelected = currentGlowValue == preset.rawValue
                        let swatchColor = preset.swatchHex(palette: activePalette).swiftUIColor
                        Button {
                            onUpdateConfig { $0.terminalFocusGlowColor = preset.rawValue }
                            model.statusMessage = L10n.s("荧光色已切换为：\(preset.localizedTitle)", "Glow color set to \(preset.localizedTitle)")
                        } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    Circle()
                                        .fill(swatchColor)
                                        .frame(width: 22, height: 22)
                                        .shadow(
                                            color: swatchColor.opacity(isSelected ? 0.85 : 0.35),
                                            radius: isSelected ? 6 : 2.5,
                                            x: 0,
                                            y: 0
                                        )
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.85), lineWidth: 1.5)
                                            .frame(width: 28, height: 28)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .frame(width: 30, height: 30)

                                Text(preset.localizedTitle)
                                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                ColorPicker(
                    L10n.s("自定义荧光色", "Custom Glow Color"),
                    selection: Binding(
                        get: {
                            TerminalGlowPreset.resolveThemeColor(
                                for: model.config.terminalFocusGlowColor,
                                palette: activePalette
                            ).swiftUIColor
                        },
                        set: { newColor in
                            guard let srgb = NSColor(newColor).usingColorSpace(.sRGB) else { return }
                            let r = Int(round(max(0, min(1, srgb.redComponent)) * 255))
                            let g = Int(round(max(0, min(1, srgb.greenComponent)) * 255))
                            let b = Int(round(max(0, min(1, srgb.blueComponent)) * 255))
                            let hex = String(format: "#%02X%02X%02X", r, g, b)
                            onUpdateConfig { $0.terminalFocusGlowColor = hex }
                            model.statusMessage = L10n.s("自定义荧光色：\(hex)", "Custom glow color: \(hex)")
                        }
                    ),
                    supportsOpacity: false
                )
            }
        }

        Section(L10n.s("推荐自动适配搭配", "Recommended Adaptive Pairs")) {
            let columns = [
                GridItem(.flexible(minimum: 0), spacing: 10),
                GridItem(.flexible(minimum: 0), spacing: 10),
                GridItem(.flexible(minimum: 0), spacing: 10),
            ]
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(AdaptiveThemePair.allPairs) { pair in
                    let isSelected = model.activeSelection == pair.selection
                    Button {
                        onSelectTheme(pair.selection)
                        model.statusMessage = L10n.s(
                            "已应用自动适配主题：\(pair.name)（随系统浅色 / 深色切换）",
                            "Applied adaptive theme: \(pair.name) (follows system Light / Dark)"
                        )
                    } label: {
                        adaptiveThemePreviewCard(pair, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }

        Section(L10n.s("固定精选主题", "Curated Themes")) {
            let columns = [
                GridItem(.flexible(minimum: 0), spacing: 10),
                GridItem(.flexible(minimum: 0), spacing: 10),
                GridItem(.flexible(minimum: 0), spacing: 10),
            ]
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(ThemePresets.allPresets, id: \.id) { preset in
                    let candidate = ThemeSelection.preset(preset.id)
                    let isLightAssigned = model.activeSelection.isAdaptive && lightSelection == candidate
                    let isDarkAssigned = model.activeSelection.isAdaptive && darkSelection == candidate
                    let isSelected: Bool = switch model.themeAssignTarget {
                    case .single:
                        model.activeSelection == candidate
                    case .light:
                        lightSelection == candidate
                    case .dark:
                        darkSelection == candidate
                    }
                    Button {
                        applyPickedTheme(candidate, displayName: preset.name)
                    } label: {
                        miniThemePreviewCard(
                            preset,
                            isSelected: isSelected,
                            isLightAssigned: isLightAssigned,
                            isDarkAssigned: isDarkAssigned
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }

        Section(L10n.s("更多内置主题（\(model.filteredCommunityThemes.count)）", "More Built-in Themes (\(model.filteredCommunityThemes.count))")) {
            Text(L10n.s(
                "共 \(model.totalCommunityThemeCount) 套 Ghostty 配色均已内置在本地，无需下载。可直接点击行应用，或用右侧 ☀️ / 🌙 单独指定浅色与深色主题。",
                "All \(model.totalCommunityThemeCount) Ghostty themes are bundled locally — no download required. Click a row to apply, or use ☀️ / 🌙 to pair Light and Dark independently."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            Picker(
                L10n.s("点击应用到", "Apply click to"),
                selection: $model.themeAssignTarget
            ) {
                ForEach(ThemeAssignTarget.allCases) { target in
                    Text(target.shortTitle).tag(target)
                }
            }
            .pickerStyle(.segmented)

            Picker(
                L10n.s("色系筛选", "Theme Tone"),
                selection: Binding(
                    get: { model.themeToneFilter },
                    set: { model.updateThemeToneFilter($0) }
                )
            ) {
                ForEach(CommunityThemeToneFilter.allCases) { tone in
                    Text(tone.localizedTitle).tag(tone)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField(
                    L10n.s("搜索主题…", "Search themes…"),
                    text: Binding(
                        get: { model.themeSearchQuery },
                        set: { model.updateThemeSearchQuery($0) }
                    )
                )
                .textFieldStyle(.plain)
                if !model.themeSearchQuery.isEmpty {
                    Button {
                        model.updateThemeSearchQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.75)
            )

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.filteredCommunityThemes.enumerated()), id: \.element.name) { idx, theme in
                        let candidate = ThemeSelection.ghostty(theme.name)
                        let isLightAssigned = lightSelection == candidate
                        let isDarkAssigned = darkSelection == candidate
                        let isSelected: Bool = switch model.themeAssignTarget {
                        case .single:
                            model.activeSelection == candidate
                        case .light:
                            isLightAssigned
                        case .dark:
                            isDarkAssigned
                        }
                        communityThemeRow(
                            theme,
                            isSelected: isSelected,
                            isLightAssigned: isLightAssigned,
                            isDarkAssigned: isDarkAssigned,
                            onTapRow: {
                                applyPickedTheme(candidate, displayName: theme.name)
                            },
                            onAssignLight: {
                                assignThemeToLight(candidate, displayName: theme.name)
                            },
                            onAssignDark: {
                                assignThemeToDark(candidate, displayName: theme.name)
                            }
                        )

                        if idx < model.filteredCommunityThemes.count - 1 {
                            Divider()
                                .padding(.leading, 56)
                        }
                    }

                    if model.filteredCommunityThemes.isEmpty {
                        Text(L10n.s("没有匹配的内置主题", "No matching built-in themes"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 16)
                    }
                }
            }
            .frame(height: 320)
        }
    }

    private enum AppearanceThumbKind {
        case auto
        case light
        case dark
    }

    private func appearanceModeCard(
        title: String,
        kind: AppearanceThumbKind,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    switch kind {
                    case .light:
                        miniSystemWindow(isDark: false)
                    case .dark:
                        miniSystemWindow(isDark: true)
                    case .auto:
                        HStack(spacing: 0) {
                            miniSystemWindow(isDark: false)
                                .frame(width: 44, alignment: .leading)
                                .clipped()
                            miniSystemWindow(isDark: true)
                                .frame(width: 44, alignment: .trailing)
                                .clipped()
                        }
                    }
                }
                .frame(width: 88, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.primary.opacity(0.16),
                            lineWidth: isSelected ? 2 : 0.75
                        )
                )
                .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)

                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func miniSystemWindow(isDark: Bool) -> some View {
        let sidebarColor = isDark ? Color(red: 0.14, green: 0.15, blue: 0.18) : Color(red: 0.93, green: 0.94, blue: 0.96)
        let canvasColor = isDark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color.white
        let lineColor = isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)
        let accentLine = isDark ? Color.cyan.opacity(0.75) : Color.blue.opacity(0.65)

        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2.5) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 4, height: 4)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 4, height: 4)
                    Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 4, height: 4)
                }
                .padding(.top, 5)
                RoundedRectangle(cornerRadius: 1).fill(lineColor).frame(width: 16, height: 2.5)
                RoundedRectangle(cornerRadius: 1).fill(accentLine).frame(width: 18, height: 2.5)
                RoundedRectangle(cornerRadius: 1).fill(lineColor.opacity(0.65)).frame(width: 13, height: 2.5)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            .background(sidebarColor)

            VStack(alignment: .leading, spacing: 5) {
                Spacer().frame(height: 8)
                RoundedRectangle(cornerRadius: 1).fill(accentLine).frame(width: 28, height: 3)
                RoundedRectangle(cornerRadius: 1).fill(lineColor).frame(width: 40, height: 2.5)
                RoundedRectangle(cornerRadius: 1).fill(lineColor.opacity(0.7)).frame(width: 34, height: 2.5)
                RoundedRectangle(cornerRadius: 1).fill(lineColor.opacity(0.45)).frame(width: 22, height: 2.5)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(width: 60, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(canvasColor)
        }
        .frame(width: 88, height: 56)
    }

    private func adaptiveThemePreviewCard(_ pair: AdaptiveThemePair, isSelected: Bool) -> some View {
        let light = ThemeRegistry.palette(for: pair.lightSelection, systemIsDark: false)
        let dark = ThemeRegistry.palette(for: pair.darkSelection, systemIsDark: true)

        return VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                let half = geo.size.width / 2
                HStack(spacing: 0) {
                    miniHalfPalettePreview(light)
                        .frame(width: half, height: geo.size.height)
                    miniHalfPalettePreview(dark)
                        .frame(width: half, height: geo.size.height)
                }
                .overlay {
                    Rectangle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 0.75)
                }
            }
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.65),
                        lineWidth: isSelected ? 2 : 0.75
                    )
            )

            HStack(spacing: 4) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                Text(pair.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func miniHalfPalettePreview(_ palette: NekoxThemePalette) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(0.9))
                    .frame(height: 3)
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.textMuted.swiftUIColor.opacity(0.55))
                    .frame(height: 2.5)
                Spacer()
            }
            .padding(4)
            .frame(width: 18)
            .background(palette.bgSidebar.swiftUIColor)

            VStack(alignment: .leading, spacing: 3.5) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.textPrimary.swiftUIColor.opacity(0.85))
                    .frame(height: 3)
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.ansiPalette[2].swiftUIColor.opacity(0.9))
                    .frame(width: 24, height: 2.5)
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.borderFocusTerminal.swiftUIColor.opacity(0.85))
                    .frame(width: 18, height: 2.5)
                Spacer()
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.bgTerminal.swiftUIColor)
        }
    }

    private func miniThemePreviewCard(
        _ preset: NekoxThemePalette,
        isSelected: Bool,
        isLightAssigned: Bool = false,
        isDarkAssigned: Bool = false
    ) -> some View {
        let accent = model.activePreviewPalette.borderFocusSidebar.swiftUIColor
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 3) {
                    Circle().fill(preset.stateDanger.swiftUIColor.opacity(0.85)).frame(width: 4.5, height: 4.5)
                    Circle().fill(preset.stateWaiting.swiftUIColor.opacity(0.85)).frame(width: 4.5, height: 4.5)
                    Circle().fill(preset.stateDone.swiftUIColor.opacity(0.85)).frame(width: 4.5, height: 4.5)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 2)

                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(preset.stateDone.swiftUIColor).frame(width: 14, height: 2.5)
                    RoundedRectangle(cornerRadius: 1).fill(preset.textPrimary.swiftUIColor.opacity(0.75)).frame(width: 38, height: 2.5)
                }
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(preset.borderFocusSidebar.swiftUIColor).frame(width: 22, height: 2.5)
                    RoundedRectangle(cornerRadius: 1).fill(preset.stateWaiting.swiftUIColor).frame(width: 20, height: 2.5)
                }
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(preset.stateRunning.swiftUIColor).frame(width: 12, height: 2.5)
                    RoundedRectangle(cornerRadius: 1).fill(preset.textMuted.swiftUIColor.opacity(0.7)).frame(width: 46, height: 2.5)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(preset.bgTerminal.swiftUIColor)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent : Color.primary.opacity(0.12),
                        lineWidth: isSelected ? 2 : 0.75
                    )
            )

            HStack(spacing: 3) {
                Text(preset.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if isLightAssigned {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                if isDarkAssigned {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(accent)
                }
                if isSelected && !isLightAssigned && !isDarkAssigned {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(accent)
                }
            }
        }
    }

    private func communityThemeRow(
        _ theme: GhosttyThemeDefinition,
        isSelected: Bool,
        isLightAssigned: Bool,
        isDarkAssigned: Bool,
        onTapRow: @escaping () -> Void,
        onAssignLight: @escaping () -> Void,
        onAssignDark: @escaping () -> Void
    ) -> some View {
        let preview = NekoxThemePalette.fromGhosttyTheme(theme)
        let accent = model.activePreviewPalette.borderFocusSidebar.swiftUIColor
        return HStack(spacing: 8) {
            Button(action: onTapRow) {
                HStack(spacing: 10) {
                    HStack(spacing: 2.5) {
                        ForEach(Array(preview.swatches.prefix(4).enumerated()), id: \.offset) { _, hex in
                            Circle()
                                .fill(hex.swiftUIColor)
                                .frame(width: 9, height: 9)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5))
                        }
                    }
                    .frame(width: 44, alignment: .leading)

                    Text(theme.name)
                        .font(.system(size: 12.5, weight: (isSelected || isLightAssigned || isDarkAssigned) ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Text(preview.isDark ? L10n.s("深色", "Dark") : L10n.s("浅色", "Light"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onAssignLight) {
                Image(systemName: isLightAssigned ? "sun.max.fill" : "sun.max")
                    .font(.system(size: 10.5, weight: isLightAssigned ? .semibold : .regular))
                    .foregroundStyle(isLightAssigned ? Color.orange : Color.secondary.opacity(0.75))
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isLightAssigned ? Color.orange.opacity(0.14) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.s("设为浅色模式主题", "Use for Light Mode"))

            Button(action: onAssignDark) {
                Image(systemName: isDarkAssigned ? "moon.fill" : "moon")
                    .font(.system(size: 10.5, weight: isDarkAssigned ? .semibold : .regular))
                    .foregroundStyle(isDarkAssigned ? accent : Color.secondary.opacity(0.75))
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isDarkAssigned ? accent.opacity(0.14) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.s("设为深色模式主题", "Use for Dark Mode"))

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 14)
            } else {
                Spacer().frame(width: 14)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    // MARK: - General Sections

    @ViewBuilder
    private var generalSections: some View {
        Section(L10n.s("语言", "Language")) {
            Picker(
                L10n.s("界面语言", "Interface Language"),
                selection: Binding(
                    get: { AppLanguage(rawValue: model.config.language) ?? .system },
                    set: { newLang in
                        onUpdateConfig { $0.language = newLang.rawValue }
                        model.statusMessage = L10n.s("已切换界面语言", "Language updated")
                    }
                )
            ) {
                ForEach(AppLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
        }

        Section(L10n.s("侧边栏", "Sidebar")) {
            Toggle(
                isOn: Binding(
                    get: { model.config.showBareShells },
                    set: { newValue in
                        onUpdateConfig { $0.showBareShells = newValue }
                        model.statusMessage = newValue
                            ? L10n.s("已开启显示普通终端", "Showing standard terminals")
                            : L10n.s("已切换为仅显示 Agent", "Showing agents only")
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("显示普通终端", "Show Standard Terminals"))
                    Text(L10n.s("在侧边栏中同时列出 zsh / nvim 等非 Agent 窗格（快捷键 s）", "Also list non-agent panes such as zsh / nvim (shortcut: s)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Picker(
                "预览防抖延迟",
                selection: Binding(
                    get: { model.config.followDebounceMs },
                    set: { value in
                        onUpdateConfig { $0.followDebounceMs = value }
                        model.statusMessage = "预览防抖已设为 \(value) ms"
                    }
                )
            ) {
                ForEach(Self.debounceChoices, id: \.ms) { choice in
                    Text(choice.label).tag(choice.ms)
                }
            }
            .pickerStyle(.menu)

            Picker(
                selection: Binding(
                    get: { model.config.pollIntervalMs },
                    set: { value in
                        onUpdateConfig { $0.pollIntervalMs = value }
                        model.statusMessage = "轮询刷新间隔已设为 \(value) ms（重启后生效）"
                    }
                )
            ) {
                ForEach(Self.pollChoices, id: \.ms) { choice in
                    Text(choice.label).tag(choice.ms)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("轮询刷新间隔")
                    Text("重启后生效")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .pickerStyle(.menu)
        }

        Section {
            Toggle(
                isOn: Binding(
                    get: { !model.config.disableNotifications },
                    set: { enabled in
                        onUpdateConfig { $0.disableNotifications = !enabled }
                        model.statusMessage = enabled
                            ? L10n.s("已启用桌面与应用内通知", "Notifications enabled")
                            : L10n.s("已关闭通知提醒", "Notifications disabled")
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("启用通知提醒", "Enable Notifications"))
                    Text(L10n.s(
                        "当后台 Agent 完成任务或等待确认时，同时弹出应用内毛玻璃横幅与 macOS 系统通知",
                        "Shows an in-app frosted banner and macOS notification when a background agent finishes or waits"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Toggle(
                isOn: Binding(
                    get: { model.config.muteMobilePushWhenDesktopActive },
                    set: { enabled in
                        onUpdateConfig { $0.muteMobilePushWhenDesktopActive = enabled }
                        model.statusMessage = enabled
                            ? L10n.s("已开启电脑活跃时自动暂停手机推送", "Mobile push auto-pause enabled")
                            : L10n.s("已关闭电脑活跃时暂停手机推送", "Mobile push auto-pause disabled")
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("在电脑旁自动暂停手机推送", "Pause Mobile Push While Using This Mac"))
                    Text(L10n.s(
                        "键鼠活跃时向 Axon 续约在座状态，跳过普通完成推送；待确认（waiting）延迟 20 秒未处理再补推",
                        "Reports HID activity to Axon to suppress routine mobile done pushes; waiting confirmations fall back after 20s"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if model.config.muteMobilePushWhenDesktopActive {
                Picker(
                    L10n.s("判定离开空闲阈值", "Idle Timeout"),
                    selection: Binding(
                        get: { model.config.desktopIdleThresholdSec },
                        set: { value in
                            onUpdateConfig { $0.desktopIdleThresholdSec = value }
                        }
                    )
                ) {
                    Text(L10n.s("30 秒", "30s")).tag(30)
                    Text(L10n.s("1 分钟", "1 min")).tag(60)
                    Text(L10n.s("2 分钟", "2 min")).tag(120)
                    Text(L10n.s("5 分钟", "5 min")).tag(300)
                }
                .pickerStyle(.menu)
            }

            LabeledContent(L10n.s("系统通知权限", "macOS Permission")) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(notificationStatusColor(model.notificationAuthStatus))
                        .frame(width: 7, height: 7)
                    Text(notificationStatusLabel(model.notificationAuthStatus))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button(
                    model.isSendingTestNotification
                        ? L10n.s("发送中…", "Sending…")
                        : L10n.s("发送测试通知", "Send Test Notification")
                ) {
                    model.isSendingTestNotification = true
                    model.errorMessage = nil
                    Task { @MainActor in
                        let (systemDelivered, status) = await onSendTestNotification()
                        model.notificationAuthStatus = status
                        model.isSendingTestNotification = false
                        if systemDelivered {
                            model.statusMessage = L10n.s(
                                "已发送测试通知（应用内横幅 + 系统通知）",
                                "Test notification sent (in-app banner + macOS alert)"
                            )
                        } else {
                            model.statusMessage = L10n.s(
                                "已弹出应用内毛玻璃横幅（系统通知当前未启用或受限于权限）",
                                "In-app frosted banner shown (macOS alert disabled or unauthorized)"
                            )
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isSendingTestNotification)

                Button(L10n.s("打开系统通知设置", "Open System Notification Settings")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
            }
        } header: {
            Text(L10n.s("通知", "Notifications"))
        } footer: {
            Text(L10n.s(
                "本地自签构建重装后可能需要在系统设置里重新开启横幅通知；应用内毛玻璃悬浮横幅不受系统权限影响，随时可用。",
                "Ad-hoc local rebuilds may require re-enabling macOS banner alerts in System Settings; in-app frosted banners always work."
            ))
        }
    }

    private func notificationStatusLabel(_ status: NotificationAuthorizationSummary) -> String {
        switch status {
        case .authorized: L10n.s("已授权", "Authorized")
        case .denied: L10n.s("已拒绝（仅应用内横幅生效）", "Denied (in-app banner only)")
        case .notDetermined: L10n.s("未请求授权", "Not Requested")
        case .provisional: L10n.s("临时授权", "Provisional")
        case .unavailable: L10n.s("不可用", "Unavailable")
        }
    }

    private func notificationStatusColor(_ status: NotificationAuthorizationSummary) -> Color {
        switch status {
        case .authorized: .green
        case .provisional: .blue
        case .notDetermined: .orange
        case .denied: .red
        case .unavailable: .gray
        }
    }

    // MARK: - Shortcuts Sections

    @ViewBuilder
    private var shortcutsSections: some View {
        let registry = ShortcutRegistry(configMap: model.config.shortcuts)

        ForEach(ShortcutCategory.allCases) { category in
            let actions = ShortcutActionID.allCases.filter { $0.category == category }
            Section(category.localizedTitle) {
                ForEach(actions) { action in
                    shortcutRecorderRow(action: action, registry: registry)
                }

                if category == .app {
                    HStack {
                        Spacer()
                        Button(L10n.s("恢复全部默认快捷键", "Reset All Shortcuts")) {
                            stopRecording()
                            onUpdateConfig { cfg in
                                cfg.shortcuts.removeAll()
                            }
                            model.errorMessage = nil
                            model.statusMessage = L10n.s("已恢复全部默认快捷键", "Restored all default shortcuts")
                        }
                        .buttonStyle(.bordered)
                        .disabled(registry.overrides.isEmpty)
                    }
                }
            }
        }

        Section("侧边栏与 tmux 快捷键参考") {
            LabeledContent("上下移动") {
                Text("j / k  ·  ↑ / ↓")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("打开 / 进入终端") {
                Text("↵ / l")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("搜索 / 置顶 / 持久化 / 复制 ID / 结束进程") {
                Text("/  ·  p  ·  P  ·  y  ·  K")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("侧边栏按主机分组 / 按状态平铺") {
                Text("o")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("循环切换主机过滤") {
                Text("f")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("标签页：全部 / 工作区 / 活动 / 空闲，s 显示 Shell") {
                Text("a  ·  w  ·  b  ·  i  ·  s")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("快捷键帮助") {
                Text("?")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text("tmux 的分屏与关闭快捷键（如 F8 q、Ctrl+Option+Q）会直接从本机/远端 tmux 配置动态读取。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func shortcutRecorderRow(action: ShortcutActionID, registry: ShortcutRegistry) -> some View {
        let isRecording = model.recordingAction == action
        let isCustomized = registry.isCustomized(action)
        let currentShortcut = registry.binding(for: action)

        return HStack(spacing: 10) {
            Text(action.localizedTitle)
                .font(.system(size: 13))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if isCustomized && !isRecording {
                Button {
                    stopRecording()
                    onUpdateConfig { cfg in
                        cfg.shortcuts.removeValue(forKey: action.rawValue)
                    }
                    model.errorMessage = nil
                    model.statusMessage = L10n.s(
                        "已恢复「\(action.localizedTitle)」为默认快捷键 \(action.defaultBinding.displayString)",
                        "Restored “\(action.localizedTitle)” to \(action.defaultBinding.displayString)"
                    )
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.s("恢复默认（\(action.defaultBinding.displayString)）", "Restore default (\(action.defaultBinding.displayString))"))
            }

            Button {
                if isRecording {
                    model.statusMessage = nil
                    stopRecording()
                } else {
                    model.recordingAction = action
                }
            } label: {
                Text(isRecording ? L10n.s("按下快捷键…", "Press shortcut…") : currentShortcut.displayString)
                    .font(.system(size: 11.5, weight: .medium, design: isRecording ? .default : .monospaced))
                    .foregroundStyle(isRecording ? Color.white : Color.primary)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 88, minHeight: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording
                                    ? Color.accentColor
                                    : (isCustomized ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor)),
                                lineWidth: isRecording ? 1.5 : 0.75
                            )
                    )
            }
            .buttonStyle(.plain)
            .help(isRecording ? "按下组合键录制，Esc 取消" : "点击修改快捷键")
        }
    }

    // MARK: - Hosts & Sync Sections

    @ViewBuilder
    private var hostsSections: some View {
        Section("主机连接") {
            ForEach(model.config.hosts) { host in
                HStack(spacing: 10) {
                    Image(systemName: host.local ? "desktopcomputer" : "network")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(host.effectiveLabel)
                            .font(.system(size: 13, weight: .medium))
                        Text(host.local ? "local" : (host.ssh.isEmpty ? host.effectiveTransport : "ssh: \(host.ssh)"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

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
                                model.statusMessage = "\(host.effectiveLabel) 的 tmux -C 已\(newValue ? "开启" : "关闭")（已重连）"
                            }
                        )
                    )
                    .toggleStyle(.switch)
                }
            }

            LabeledContent("配置文件") {
                HStack(spacing: 8) {
                    Button("在访达中显示", action: onRevealConfigFile)
                        .buttonStyle(.bordered)
                    Button("编辑 config.toml…", action: onOpenConfigFile)
                        .buttonStyle(.bordered)
                }
            }
        }

        Section {
            TextField(
                L10n.s("本机 Unix Socket", "Local Unix Socket"),
                text: $model.axonSocketPath,
                prompt: Text("~/.local/state/axon/axon.sock")
            )
            HStack {
                Spacer()
                Button(L10n.s("填入默认 Socket", "Use Default Socket")) {
                    model.axonSocketPath = "~/.local/state/axon/axon.sock"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            TextField(
                L10n.s("远端服务地址 (HTTPS)", "Remote URL (HTTPS)"),
                text: $model.axonURL,
                prompt: Text("https://node.example.ts.net:7420")
            )
            SecureField(
                L10n.s("远端 Bearer Token", "Remote Bearer Token"),
                text: $model.axonToken,
                prompt: Text(L10n.s("可选，或通过 AXON_TOKEN 提供", "Optional, or set AXON_TOKEN"))
            )
            TextField(
                L10n.s("QUIC UDP 地址", "QUIC UDP Address"),
                text: $model.axonQuicAddr,
                prompt: Text("100.64.0.10:7421")
            )
            Toggle(
                L10n.s("优先使用 QUIC (900ms 自动回退 WSS)", "Prefer QUIC (900ms fallback to WSS)"),
                isOn: $model.axonPreferQuic
            )
            if let result = model.axonTestResult {
                Text(result)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button(model.isTestingAxon ? L10n.s("测试中…", "Testing…") : L10n.s("测试连接", "Test Connection")) {
                    var draft = model.config
                    draft.axonSocketPath = model.axonSocketPath
                    draft.axonURL = model.axonURL
                    draft.axonToken = model.axonToken
                    draft.axonQuicAddr = model.axonQuicAddr
                    draft.axonPreferQuic = model.axonPreferQuic
                    draft.normalize()
                    guard let endpoint = AxonEndpoint.fromConfig(draft) else {
                        model.axonTestResult = L10n.s("请先填写 Unix Socket 或远端地址", "Enter a Unix socket or remote URL first")
                        return
                    }
                    model.isTestingAxon = true
                    model.axonTestResult = nil
                    Task { @MainActor in
                        let client = AxonControlClient(endpoint: endpoint)
                        do {
                            let health = try await client.health()
                            model.axonTestResult = "OK · v\(health.version) · seq=\(health.latestSeq)"
                        } catch {
                            model.axonTestResult = "FAIL · \(error.localizedDescription)"
                        }
                        model.isTestingAxon = false
                    }
                }
                .buttonStyle(.bordered)
                .disabled(model.isTestingAxon)
                Spacer()
                Button(L10n.s("保存并热重连", "Save & Reconnect")) {
                    let sock = model.axonSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let url = model.axonURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let token = model.axonToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    let quic = model.axonQuicAddr.trimmingCharacters(in: .whitespacesAndNewlines)
                    let prefer = model.axonPreferQuic
                    onUpdateConfig { cfg in
                        cfg.axonSocketPath = sock
                        cfg.axonURL = url
                        cfg.axonToken = token
                        cfg.axonQuicAddr = quic
                        cfg.axonPreferQuic = prefer
                    }
                    model.statusMessage = (sock.isEmpty && url.isEmpty)
                        ? L10n.s("已清空并关闭 Axon 后端", "Cleared and disabled Axon backend")
                        : L10n.s("已保存 Axon / QUIC 配置并热重连", "Saved Axon / QUIC config and reconnected")
                }
                .buttonStyle(.borderedProminent)
            }
        } header: {
            Text(L10n.s("Axon 统一后端 (UDS / WSS / QUIC)", "Axon Unified Backend (UDS / WSS / QUIC)"))
        } footer: {
            Text(L10n.s(
                "本机优先使用 Unix Socket；远端启用 QUIC 地址后按 900ms 超时自动回退到 TLS WSS。未配置的主机仍走 SSH/tmux。",
                "Uses Unix socket locally. Remote QUIC falls back to TLS WSS after 900ms. Unconfigured hosts stay on SSH/tmux."
            ))
        }

        Section {
            TextField(
                L10n.s("手机可访问地址", "Reachable Hub URL"),
                text: $model.pairingURL,
                prompt: Text("https://node.example.ts.net:7420")
            )
            SecureField(
                L10n.s("访问令牌", "Access Token"),
                text: $model.pairingToken,
                prompt: Text(L10n.s("必填，需与后端 token 一致", "Required, must match server token"))
            )
            TextField(
                L10n.s("设备显示名", "Device Name"),
                text: $model.pairingName,
                prompt: Text("mini")
            )
            TextField(
                L10n.s("QUIC 端口（可选）", "QUIC Port (Optional)"),
                text: $model.pairingQuicPort,
                prompt: Text("7421")
            )

            let parsedQuicPort = Int(model.pairingQuicPort.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { (1 ... 65535).contains($0) ? $0 : nil }
            let pairingPayload = PairingPayload(
                url: model.pairingURL,
                token: model.pairingToken,
                name: model.pairingName,
                quicPort: parsedQuicPort
            )
            let pairingURI = PairingURIHelper.buildURI(from: pairingPayload)

            HStack(spacing: 8) {
                Button(
                    model.showPairingQRCode
                        ? L10n.s("隐藏二维码", "Hide QR Code")
                        : L10n.s("显示配对二维码", "Show Pairing QR Code")
                ) {
                    model.showPairingQRCode.toggle()
                }
                .buttonStyle(.borderedProminent)
                .disabled(pairingURI == nil)

                Button(
                    model.isLoadingLocalPairing
                        ? L10n.s("读取中…", "Reading…")
                        : L10n.s("从本机 Axon 读取", "Load from Local Axon")
                ) {
                    Task { @MainActor in
                        await loadLocalAxonPairing(silent: false)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(model.isLoadingLocalPairing)

                if let uri = pairingURI {
                    Button(L10n.s("复制配对链接", "Copy Pairing Link")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(uri.absoluteString, forType: .string)
                        model.errorMessage = nil
                        model.statusMessage = L10n.s("已复制 siligo://pair 配对链接", "Copied siligo://pair link")
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()
            }

            if pairingURI == nil {
                Text(L10n.s(
                    "请先填写以 http:// 或 https:// 开头的「手机可访问地址」与「访问令牌」，或点击「从本机 Axon 读取」。",
                    "Enter an http:// or https:// reachable Hub URL and access token, or click “Load from Local Axon”."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if model.showPairingQRCode,
               let uri = pairingURI,
               let qrImage = PairingURIHelper.generateQRCodeImage(for: uri.absoluteString, dimension: 200)
            {
                VStack(spacing: 8) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 184, height: 184)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.white)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                        )
                    Text(L10n.s(
                        "在 SiliGo iOS 中扫描此二维码，即可自动导入连接配置",
                        "Scan this QR code in SiliGo iOS to import this connection automatically"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }

            Divider()

            HStack(spacing: 8) {
                SecureField(
                    L10n.s("导入配对链接 (siligo://pair…)", "Import Pairing URI (siligo://pair…)"),
                    text: $model.importPairingURIInput
                )
                Button(L10n.s("导入并保存", "Import & Save")) {
                    guard let imported = model.applyImportedPairingURI(model.importPairingURIInput) else {
                        model.errorMessage = L10n.s(
                            "配对链接格式无效，需为 siligo://pair?url=…&token=…",
                            "Invalid pairing URI; expected siligo://pair?url=…&token=…"
                        )
                        model.statusMessage = nil
                        return
                    }
                    let quicAddr = model.axonQuicAddr
                    onUpdateConfig { cfg in
                        cfg.axonURL = imported.url
                        cfg.axonToken = imported.token
                        cfg.axonQuicAddr = quicAddr
                    }
                    model.errorMessage = nil
                    model.statusMessage = L10n.s(
                        "已导入「\(imported.name)」并保存到 Axon 配置",
                        "Imported “\(imported.name)” and saved to Axon config"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(model.importPairingURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text(L10n.s("配对 SiliGo iOS（扫码连接）", "Pair SiliGo iOS (QR Code)"))
        } footer: {
            Text(L10n.s(
                "二维码默认隐藏以免录屏泄露令牌。也可直接粘贴 `axon pair` 生成的 siligo://pair 链接导入到 Nekox。",
                "QR code stays hidden by default to protect credentials during screen sharing. You can also paste a siligo://pair URI from `axon pair`."
            ))
        }

        Section("SiliGo Hub 同步") {
            TextField(
                "服务地址",
                text: $model.siligodURL,
                prompt: Text("http://127.0.0.1:8787（留空不启用）")
            )
            SecureField(
                "访问令牌",
                text: $model.siligodToken,
                prompt: Text("可选，或通过 SILIGOD_TOKEN 提供")
            )
            HStack {
                Spacer()
                Button("保存") {
                    let url = model.siligodURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let token = model.siligodToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    onUpdateConfig { cfg in
                        cfg.siligodURL = url
                        cfg.siligodToken = token
                    }
                    model.statusMessage = url.isEmpty ? "已清空并关闭 SiliGo 同步" : "已保存 SiliGo 配置（重启后重新建链）"
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
    }

    // MARK: - Helpers

    private func loadLocalAxonPairing(silent: Bool) async {
        model.isLoadingLocalPairing = true
        let payload = await PairingURIHelper.discoverLocalAxonPairing()
        model.isLoadingLocalPairing = false
        guard let payload else {
            if !silent {
                model.errorMessage = L10n.s(
                    "未能从本机 axon pair 读取配对信息，请手动填写地址与令牌",
                    "Could not read pairing info from local `axon pair`; please fill URL and token manually"
                )
                model.statusMessage = nil
            }
            return
        }
        model.pairingURL = payload.url
        model.pairingToken = payload.token
        model.pairingName = payload.name
        if let port = payload.quicPort {
            model.pairingQuicPort = String(port)
        }
        if !silent {
            model.errorMessage = nil
            model.statusMessage = L10n.s(
                "已从本机 Axon 读取配对配置，可点击「显示配对二维码」",
                "Loaded pairing config from local Axon"
            )
        }
    }

    // MARK: - Presets Tab

    @ViewBuilder
    private var presetsSections: some View {
        Section {
            if model.config.agentPresets.isEmpty {
                Text(L10n.s(
                    "还没有自定义预设，可在下方添加常用启动命令（如 claude --continue、codex）。",
                    "No custom presets yet. Add launch commands below (e.g. claude --continue, codex)."
                ))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(model.config.agentPresets) { preset in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name)
                                .font(.system(size: 12.5, weight: .semibold))
                            HStack(spacing: 6) {
                                Text(preset.command)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if !preset.cwd.isEmpty {
                                    Text("· \(preset.cwd)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) {
                            onUpdateConfig { cfg in
                                cfg.agentPresets.removeAll { $0.id == preset.id }
                            }
                            model.statusMessage = L10n.s("已删除预设「\(preset.name)」", "Removed preset “\(preset.name)”")
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text(L10n.s("已注册命令预设", "Saved Command Presets"))
        } footer: {
            Text(L10n.s(
                "在侧边栏按 ⇧A 或点击 Session 的 + 即可通过 1–9 一键启动这些命令，退出命令后 shell 仍保留。",
                "Press ⇧A in the sidebar or click + on a session to launch with keys 1–9. The shell stays open after exit."
            ))
        }

        Section(L10n.s("添加预设", "Add Preset")) {
            TextField(L10n.s("名称（如 Claude 续聊）", "Name (e.g. Claude Resume)"), text: $model.newPresetName)
                .textFieldStyle(.roundedBorder)
            TextField(L10n.s("命令（如 claude --continue、codex）", "Command (e.g. claude --continue, codex)"), text: $model.newPresetCommand)
                .textFieldStyle(.roundedBorder)
            TextField(L10n.s("默认目录（可选，留空继承当前目录）", "Default directory (optional)"), text: $model.newPresetCwd)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L10n.s("添加预设", "Add Preset")) {
                    let cmd = model.newPresetCommand.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cmd.isEmpty else {
                        model.errorMessage = L10n.s("启动命令不能为空", "Command cannot be empty")
                        return
                    }
                    let name = model.newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cwd = model.newPresetCwd.trimmingCharacters(in: .whitespacesAndNewlines)
                    let preset = AgentPreset(name: name.isEmpty ? cmd : name, command: cmd, cwd: cwd)
                    onUpdateConfig { cfg in
                        cfg.agentPresets.append(preset)
                    }
                    model.newPresetName = ""
                    model.newPresetCommand = ""
                    model.newPresetCwd = ""
                    model.errorMessage = nil
                    model.statusMessage = L10n.s("已添加预设「\(preset.name)」", "Added preset “\(preset.name)”")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

// MARK: - Standalone Native macOS Settings Window Controller

@MainActor
public final class SettingsWindowController: NSWindowController {
    private var hasPositionedOnce = false

    public init(
        model: SettingsViewModel,
        onSelectTheme: @escaping (ThemeSelection) -> Void,
        onUpdateConfig: @escaping (@escaping (inout NekoxConfig) -> Void) -> Void,
        onOpenConfigFile: @escaping () -> Void,
        onRevealConfigFile: @escaping () -> Void,
        onReloadConfig: @escaping () -> Void = {},
        onFetchNotificationStatus: @escaping () async -> NotificationAuthorizationSummary = { .unavailable },
        onSendTestNotification: @escaping () async -> (Bool, NotificationAuthorizationSummary) = { (false, .unavailable) }
    ) {
        let initialSize = NSSize(width: 740, height: 540)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.s("Nekox 设置", "Nekox Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 460)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.setContentSize(initialSize)

        let rootView = SettingsView(
            model: model,
            onSelectTheme: onSelectTheme,
            onUpdateConfig: onUpdateConfig,
            onOpenConfigFile: onOpenConfigFile,
            onRevealConfigFile: onRevealConfigFile,
            onReloadConfig: onReloadConfig,
            onFetchNotificationStatus: onFetchNotificationStatus,
            onSendTestNotification: onSendTestNotification
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        window.contentView = hosting
        model.settingsWindow = window

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func present(relativeTo parentWindow: NSWindow?, appearance: NSAppearance?) {
        guard let window else { return }
        window.title = L10n.s("Nekox 设置", "Nekox Settings")
        window.appearance = appearance
        if !hasPositionedOnce {
            hasPositionedOnce = true
            if let parentFrame = parentWindow?.frame {
                let x = parentFrame.midX - window.frame.width * 0.5
                let y = parentFrame.midY - window.frame.height * 0.5
                window.setFrameOrigin(NSPoint(x: x, y: y))
            } else {
                window.center()
            }
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
}
