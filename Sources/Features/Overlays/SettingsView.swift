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
    case phone
    case voice
    case desktop
    case updates

    public var id: String { rawValue }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .appearance: L10n.s("外观", "Appearance")
        case .general: L10n.s("通用", "General")
        case .shortcuts: L10n.s("快捷键", "Shortcuts")
        case .presets: L10n.s("Agent 预设", "Agent Presets")
        case .hosts: L10n.s("主机", "Hosts")
        case .phone: L10n.s("手机", "Phone")
        case .voice: L10n.s("语音", "Voice")
        case .desktop: L10n.s("桌面控制", "Desktop Control")
        case .updates: L10n.s("更新", "Updates")
        }
    }

    public var symbolName: String {
        switch self {
        case .appearance: "paintbrush.fill"
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .presets: "sparkles"
        case .hosts: "server.rack"
        case .phone: "iphone"
        case .voice: "waveform"
        case .desktop: "cursorarrow.rays"
        case .updates: "arrow.down.circle"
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

/// What is known about the Axon connection as the fields describe it now.
public enum AxonTestStatus: Equatable, Sendable {
    case untested
    case testing
    case connected(String)
    case failed(String)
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
    /// Only somebody who has the former hub in the config sees it. It stays until Nekox starts again, also when the URL is taken out.
    private(set) var showsHub: Bool
    public var axonSocketPath: String
    public var axonURL: String
    public var axonToken: String
    public var axonQuicAddr: String
    public var axonPreferQuic: Bool
    public private(set) var isTestingAxon: Bool = false
    private var axonTest: (endpoint: AxonEndpoint?, status: AxonTestStatus)?
    public var notificationAuthStatus: NotificationAuthorizationSummary = .notDetermined
    public var isSendingTestNotification: Bool = false
    public var pairingURL: String
    public var pairingToken: String
    public var pairingName: String
    public var pairingQuicPort: String
    public var showPairingQRCode: Bool = false
    public private(set) var isLoadingLocalPairing: Bool = false
    public var importPairingURIInput: String = ""
    public var newPresetName: String = ""
    public var newPresetCommand: String = ""
    public var newPresetCwd: String = ""
    public var recordingAction: ShortcutActionID?
    public var configLoadError: String?
    public var statusMessage: String?
    public var errorMessage: String?
    private var pairingError: String?
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var isPairingAskedFor = false
    /// Tests have another one.
    @ObservationIgnored var findLocalPairing: () async -> Result<PairingPayload, PairingFailure> = PairingURIHelper.discoverLocalAxonPairing
    public weak var settingsWindow: NSWindow?
    var skins = SkinFolder.standard
    var skinReader = SkinReader()
    /// Nil without Axon.
    var sleep: SleepSetting?
    var voice: VoiceCoordinator?
    let microphone = VoiceMicrophoneName()
    var desktop: DesktopControl?
    /// Its page needs desktop control also while that is off.
    var onDesktopPage: () -> Void = {}
    var updates: Updates?
    let markdown = MarkdownSettingsModel()
    /// Runs a command on a host, in a window of its own.
    var onOpenTerminal: (HostConfig, String) -> Void = { _, _ in }

    private let allCommunityThemes: [GhosttyThemeDefinition]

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
        self.showsHub = Self.hasHub(config)
        self.axonSocketPath = config.axonSocketPath
        self.axonURL = config.axonURL
        self.axonToken = config.axonToken
        self.axonQuicAddr = config.axonQuicAddr
        self.axonPreferQuic = config.axonPreferQuic
        markdown.read(from: config)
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

    /// Hosts where discovery last saw tmux panes.
    private var tmuxHostIDs: Set<String> = []

    /// A host that does not answer keeps what is known about it.
    func noteTmux(in snapshots: [HostSnapshot]) {
        var known = tmuxHostIDs
        for snapshot in snapshots where snapshot.online {
            if snapshot.items.isEmpty { known.remove(snapshot.host.id) } else { known.insert(snapshot.host.id) }
        }
        if known != tmuxHostIDs { tmuxHostIDs = known }
    }

    /// Also without tmux if it is off there, or nobody could switch it on again.
    func offersNativeSplits(for host: HostConfig) -> Bool {
        host.controlMode == false || tmuxHostIDs.contains(host.id)
    }

    public func sync(config: NekoxConfig, activeSelection: ThemeSelection) {
        // Not every time, or a change of something else would take away what the user is typing.
        let saved = [self.config, config].map { [$0.axonSocketPath, $0.axonURL, $0.axonToken, $0.axonQuicAddr, "\($0.axonPreferQuic)"] }
        if saved[0] != saved[1] { readAxon(from: config) }
        if (self.config.markdownCommand, self.config.opensMarkdownWithCommand) != (config.markdownCommand, config.opensMarkdownWithCommand) { markdown.read(from: config) }
        self.config = config
        self.activeSelection = activeSelection
        if !showsHub, Self.hasHub(config) {
            siligodURL = config.siligodURL
            siligodToken = config.siligodToken
            showsHub = true
        }
    }

    private static func hasHub(_ config: NekoxConfig) -> Bool {
        !config.siligodURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func readAxon(from config: NekoxConfig) {
        axonSocketPath = config.axonSocketPath
        axonURL = config.axonURL
        axonToken = config.axonToken
        axonQuicAddr = config.axonQuicAddr
        axonPreferQuic = config.axonPreferQuic
    }

    func writeAxon(to config: inout NekoxConfig) {
        config.axonSocketPath = axonSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
        config.axonURL = axonURL.trimmingCharacters(in: .whitespacesAndNewlines)
        config.axonToken = axonToken.trimmingCharacters(in: .whitespacesAndNewlines)
        config.axonQuicAddr = axonQuicAddr.trimmingCharacters(in: .whitespacesAndNewlines)
        config.axonPreferQuic = axonPreferQuic
    }

    private var axonDraftEndpoint: AxonEndpoint? {
        var draft = config
        writeAxon(to: &draft)
        draft.normalize()
        return AxonEndpoint.fromConfig(draft)
    }

    /// A result counts only for the endpoint it was measured on, so it goes when the fields change.
    public var axonTestStatus: AxonTestStatus {
        if isTestingAxon { return .testing }
        guard let axonTest, axonTest.endpoint == axonDraftEndpoint else { return .untested }
        return axonTest.status
    }

    public func testAxon(
        health: @MainActor (AxonEndpoint) async throws -> String = { endpoint in
            let client = AxonControlClient(endpoint: endpoint)
            let health = try await client.health()
            try await client.checkToken()
            return "v\(health.version) · seq=\(health.latestSeq)"
        }
    ) async {
        guard let endpoint = axonDraftEndpoint else {
            axonTest = (nil, .failed(L10n.s("请先填写本机 Socket 或远端地址", "Enter a local socket or remote URL first")))
            return
        }
        isTestingAxon = true
        defer { isTestingAxon = false }
        do {
            axonTest = (endpoint, .connected(try await health(endpoint)))
        } catch AxonTransportError.httpStatus(401, _) {
            axonTest = (endpoint, .failed(L10n.s("访问令牌不对", "Wrong access token")))
        } catch {
            axonTest = (endpoint, .failed(error.localizedDescription))
        }
    }

    @discardableResult
    public func applyImportedPairingURI(_ rawURI: String) -> PairingPayload? {
        guard let imported = PairingURIHelper.parse(rawURI) else {
            return nil
        }
        let quicAddr = PairingURIHelper.buildQuicAddr(fromURL: imported.url, quicPort: imported.quicPort) ?? ""
        // A socket goes before the address, and the link is for another host.
        axonSocketPath = ""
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

    /// Fills in what `axon pair` on this Mac says. With `silent` it does not tell that it did; a failure is always told.
    /// Whoever asks while it runs waits for the same answer.
    func loadLocalPairing(silent: Bool) {
        if !silent { isPairingAskedFor = true }
        guard !isLoadingLocalPairing else { return }
        isPairingAskedFor = !silent
        isLoadingLocalPairing = true
        let previous = pairingTask, find = findLocalPairing
        pairingTask = Task { [weak self] in
            // It has been stopped, but its program may need a moment to go.
            await previous?.value
            guard !Task.isCancelled else { return }
            let found = await find()
            guard !Task.isCancelled else { return }
            self?.showLocalPairing(found)
        }
    }

    /// The page is gone: the program goes, too, and so does what it said.
    func leavePhonePage() {
        pairingTask?.cancel()
        isLoadingLocalPairing = false
        forgetPairingError()
    }

    func enterPhonePage() {
        guard [pairingURL, pairingToken].contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return }
        loadLocalPairing(silent: true)
    }

    private func showLocalPairing(_ found: Result<PairingPayload, PairingFailure>) {
        isLoadingLocalPairing = false
        forgetPairingError()
        switch found {
        case let .success(payload):
            pairingURL = payload.url
            pairingToken = payload.token
            pairingName = payload.name
            pairingQuicPort = payload.quicPort.map(String.init) ?? ""
            guard isPairingAskedFor else { return }
            errorMessage = nil
            statusMessage = L10n.s("已从本机 Axon 读取配对配置", "Loaded pairing config from local Axon")
        case let .failure(failure):
            pairingError = switch failure {
            case let .said(reason): L10n.s("未能读取配对信息：\(reason)", "Could not read pairing info: \(reason)")
            case .timedOut: L10n.s("未能读取配对信息：axon pair 没有响应", "Could not read pairing info: axon pair did not respond")
            case .silent: L10n.s("未能读取配对信息，请手动填写地址与令牌", "Could not read pairing info; please fill URL and token manually")
            }
            errorMessage = pairingError
            statusMessage = nil
        }
    }

    private func forgetPairingError() {
        if let pairingError, errorMessage == pairingError { errorMessage = nil }
        pairingError = nil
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

/// `.borderedProminent` drops its fill while the window is inactive, which leaves text made for the accent colour unreadable.
struct SettingsAccentButtonStyle: ButtonStyle {
    let palette: NekoxThemePalette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.textOnAccent.swiftUIColor)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.borderFocusSidebar.swiftUIColor)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

/// After how long the agents that nobody uses go to sleep. It is a setting of each machine, and here it is one for all of them.
@MainActor
@Observable
final class SleepSetting {
    static let choices = [2 * 3600, 8 * 3600, 24 * 3600, 3 * 24 * 3600]

    /// Seconds. Nil: never.
    private(set) var after: Int?
    private(set) var isKnown = false
    @ObservationIgnored private let hosts: @MainActor () -> [String]
    @ObservationIgnored private let read: @MainActor (String) async throws -> Int?
    @ObservationIgnored private let write: @MainActor (Int?, String) async throws -> Void

    init(hosts: @escaping @MainActor () -> [String], read: @escaping @MainActor (String) async throws -> Int?, write: @escaping @MainActor (Int?, String) async throws -> Void) {
        (self.hosts, self.read, self.write) = (hosts, read, write)
    }

    func load() async {
        for host in hosts() {
            do {
                let found = try await read(host)
                isKnown = true
                // Where they are not the same, the one that lets them sleep is shown.
                if let found { after = found; return }
            } catch { continue }
        }
        after = nil
    }

    /// Returns the machines that have not taken it.
    func set(_ next: Int?) async -> [String] {
        let before = after
        after = next
        var missed: [String] = []
        let all = hosts()
        for host in all { do { try await write(next, host) } catch { missed.append(host) } }
        if missed.count == all.count { after = before }
        return missed
    }

    static func label(_ seconds: Int) -> String {
        seconds % 3600 != 0 ? L10n.s("\(seconds / 60) 分钟", "\(seconds / 60) minutes")
            : seconds < 24 * 3600 || seconds % (24 * 3600) != 0 ? L10n.s("\(seconds / 3600) 小时", "\(seconds / 3600) hours")
            : seconds == 24 * 3600 ? L10n.s("1 天", "1 day") : L10n.s("\(seconds / 24 / 3600) 天", "\(seconds / 24 / 3600) days")
    }
}

private struct SleepSettings: View {
    let model: SettingsViewModel

    var body: some View {
        if let sleep = model.sleep {
            Section(L10n.s("休眠", "Sleep")) {
                Picker(L10n.s("自动休眠不用的 Agent", "Put Unused Agents to Sleep"), selection: Binding(
                    get: { sleep.after },
                    set: { next in
                        Task {
                            let missed = await sleep.set(next)
                            model.errorMessage = missed.isEmpty ? nil : L10n.s("没能设置：", "Could not be set on: ") + missed.joined(separator: ", ")
                        }
                    }
                )) {
                    Text(L10n.s("关闭", "Off")).tag(Int?.none)
                    // Somebody can have set another one with `axon sleep --auto`.
                    ForEach(Set(SleepSetting.choices + [sleep.after].compactMap { $0 }).sorted(), id: \.self) { Text(SleepSetting.label($0)).tag(Int?.some($0)) }
                }
                .disabled(!sleep.isKnown)
            }
            .task { await sleep.load() }
        }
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
    public let onOpenHelp: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var captureMonitor = ShortcutCaptureMonitor()

    private static let debounceChoices: [(ms: Int, label: String)] = [
        (150, "150 ms"),
        (300, "300 ms"),
        (450, "450 ms"),
        (800, "800 ms"),
    ]
    private static let pollChoices = [1000, 1500, 2500, 5000]

    private var chrome: NekoxThemePalette { model.activePreviewPalette }

    public init(
        model: SettingsViewModel,
        onSelectTheme: @escaping (ThemeSelection) -> Void,
        onUpdateConfig: @escaping (@escaping (inout NekoxConfig) -> Void) -> Void,
        onOpenConfigFile: @escaping () -> Void,
        onRevealConfigFile: @escaping () -> Void = {},
        onReloadConfig: @escaping () -> Void = {},
        onFetchNotificationStatus: @escaping () async -> NotificationAuthorizationSummary = { .unavailable },
        onSendTestNotification: @escaping () async -> (Bool, NotificationAuthorizationSummary) = { (false, .unavailable) },
        onOpenHelp: @escaping () -> Void = {}
    ) {
        self.model = model
        self.onSelectTheme = onSelectTheme
        self.onUpdateConfig = onUpdateConfig
        self.onOpenConfigFile = onOpenConfigFile
        self.onRevealConfigFile = onRevealConfigFile
        self.onReloadConfig = onReloadConfig
        self.onFetchNotificationStatus = onFetchNotificationStatus
        self.onSendTestNotification = onSendTestNotification
        self.onOpenHelp = onOpenHelp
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
                    OverlayDivider(palette: chrome)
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
            } else if model.selectedTab == .phone {
                model.enterPhonePage()
            }
        }
        .onChange(of: model.selectedTab) { old, _ in
            stopRecording()
            model.showPairingQRCode = false
            if old == .phone { model.leavePhonePage() }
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
            model.leavePhonePage()
        }
        // The closed window keeps its views.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
            if $0.object as? NSWindow === model.settingsWindow { model.leavePhonePage() }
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
                if let conflict = registry.conflictingAction(for: shortcut, excluding: action, isVoiceAvailable: model.voice?.isConfigured == true) {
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

    private func settingsTabRowLabel(tab: SettingsTab, isSelected: Bool) -> some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(chrome.veil(dark: 0.09, light: 0.06))
                Image(systemName: tab.symbolName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle((isSelected ? chrome.borderFocusSidebar : chrome.textSecondary).swiftUIColor)
            }
            .frame(width: 22, height: 22)

            Text(tab.localizedTitle)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(chrome.textPrimary.swiftUIColor)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlayRow(isSelected: isSelected, palette: chrome)
    }

    // MARK: - Detail Pane

    private var detailHeader: some View {
        ZStack(alignment: .leading) {
            SettingsWindowDragArea()
            Text(model.selectedTab.localizedTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.activePreviewPalette.textPrimary.swiftUIColor)
                .padding(.leading, 20)
            if model.selectedTab == .updates, let updates = model.updates, updates.canUpdateAll {
                Button(L10n.s("全部更新", "Update All")) { updates.updateAll() }
                    .buttonStyle(SettingsAccentButtonStyle(palette: chrome)).font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 20)
            }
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
            case .phone:
                phoneSections
            case .voice:
                voiceSections
            case .desktop:
                DesktopSettingsSections(isOn: model.config.desktopControl, control: model.desktop, window: model.settingsWindow, palette: chrome) { isOn in
                    onUpdateConfig { $0.desktopControl = isOn }
                }
                .onAppear { model.onDesktopPage() }
            case .updates:
                UpdatesSettingsSections(updates: model.updates, isAutomatic: model.config.checksForUpdates, palette: chrome) { isOn in
                    onUpdateConfig { $0.checksForUpdates = isOn }
                } onOpenTerminal: { model.onOpenTerminal($0, $1) }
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
                .foregroundStyle(chrome.stateWaiting.swiftUIColor)
            Text(L10n.s(
                "config.toml 解析失败，已阻止覆盖保存：\(message)",
                "Failed to parse config.toml; saving is blocked to protect your file: \(message)"
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(chrome.textPrimary.swiftUIColor)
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
        .background(chrome.stateWaiting.swiftUIColor.opacity(0.14))
    }

    private var statusBanner: some View {
        HStack(spacing: 7) {
            if let error = model.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(chrome.stateDanger.swiftUIColor)
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(chrome.readable(chrome.stateDanger).swiftUIColor)
            } else if let message = model.statusMessage {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(chrome.stateDone.swiftUIColor)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(chrome.textSecondary.swiftUIColor)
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
                            .strokeBorder(chrome.veil(0.14), lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isTargetActive ? accent : chrome.textSecondary.swiftUIColor)
                        Text(title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isTargetActive ? accent : chrome.textSecondary.swiftUIColor)
                    }
                    Text(palette.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(chrome.textPrimary.swiftUIColor)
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
                    .fill(isTargetActive ? accent.opacity(0.10) : chrome.veil(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isTargetActive ? accent : chrome.veil(0.12),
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
                        Spacer()
                        Button(L10n.s("完成", "Done")) {
                            model.themeAssignTarget = .single
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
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
                Text(L10n.s("荧光边框", "Glow Border"))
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
                                            .strokeBorder(chrome.veil(0.85), lineWidth: 1.5)
                                            .frame(width: 28, height: 28)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(chrome.text(on: preset.swatchHex(palette: activePalette)).swiftUIColor)
                                    }
                                }
                                .frame(width: 30, height: 30)

                                Text(preset.localizedTitle)
                                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? chrome.textPrimary.swiftUIColor : chrome.textSecondary.swiftUIColor)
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

        SkinSettingsSection(
            folder: model.skins, known: model.skinReader.known(model.config.skin, in: model.skins), selected: model.config.skin, moves: model.config.skinMotion,
            isInCorner: model.config.cornerCharacter, palette: chrome, reader: model.skinReader, isOwnWindow: { $0 as? NSWindow === model.settingsWindow },
            onSelect: { id in onUpdateConfig { $0.skin = id } },
            onMove: { moves in onUpdateConfig { $0.skinMotion = moves } },
            onCorner: { isShown in onUpdateConfig { $0.cornerCharacter = isShown } }
        )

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
                    .foregroundStyle(chrome.textSecondary.swiftUIColor)
                TextField(
                    L10n.s("搜索主题", "Search Themes"),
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
                            .foregroundStyle(chrome.textSecondary.swiftUIColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(chrome.bgTerminal.swiftUIColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(chrome.borderSubtle.swiftUIColor, lineWidth: 0.75)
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
                            OverlayDivider(palette: chrome)
                                .padding(.leading, 56)
                        }
                    }

                    if model.filteredCommunityThemes.isEmpty {
                        Text(L10n.s("没有匹配项", "No Matches"))
                            .font(.system(size: 12))
                            .foregroundStyle(chrome.textSecondary.swiftUIColor)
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
        let light = ThemeRegistry.palette(for: model.activeSelection.resolvedLightSelection, systemIsDark: false)
        let dark = ThemeRegistry.palette(for: model.activeSelection.resolvedDarkSelection, systemIsDark: true)
        return Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    switch kind {
                    case .light:
                        miniSystemWindow(light)
                    case .dark:
                        miniSystemWindow(dark)
                    case .auto:
                        HStack(spacing: 0) {
                            miniSystemWindow(light)
                                .frame(width: 44, alignment: .leading)
                                .clipped()
                            miniSystemWindow(dark)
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
                            isSelected ? chrome.borderFocusSidebar.swiftUIColor : chrome.veil(0.16),
                            lineWidth: isSelected ? 2 : 0.75
                        )
                )
                .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)

                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? chrome.textPrimary.swiftUIColor : chrome.textSecondary.swiftUIColor)
            }
        }
        .buttonStyle(.plain)
    }

    private func miniSystemWindow(_ preset: NekoxThemePalette) -> some View {
        let lineColor = preset.textMuted.swiftUIColor.opacity(0.6)
        let accentLine = preset.borderFocusSidebar.swiftUIColor.opacity(0.8)

        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2.5) {
                    Circle().fill(preset.stateDanger.swiftUIColor).frame(width: 4, height: 4)
                    Circle().fill(preset.stateWaiting.swiftUIColor).frame(width: 4, height: 4)
                    Circle().fill(preset.stateDone.swiftUIColor).frame(width: 4, height: 4)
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
            .background(preset.bgSidebar.swiftUIColor)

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
            .background(preset.bgTerminal.swiftUIColor)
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
                        .fill(chrome.borderSubtle.swiftUIColor)
                        .frame(width: 0.75)
                }
            }
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isSelected ? chrome.borderFocusSidebar.swiftUIColor : chrome.borderSubtle.swiftUIColor,
                        lineWidth: isSelected ? 2 : 0.75
                    )
            )

            HStack(spacing: 4) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isSelected ? chrome.borderFocusSidebar.swiftUIColor : chrome.textSecondary.swiftUIColor)
                Text(pair.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(chrome.textPrimary.swiftUIColor)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(chrome.borderFocusSidebar.swiftUIColor)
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
                        isSelected ? accent : chrome.veil(0.12),
                        lineWidth: isSelected ? 2 : 0.75
                    )
            )

            HStack(spacing: 3) {
                Text(preset.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(chrome.textPrimary.swiftUIColor)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if isLightAssigned {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(chrome.stateWaiting.swiftUIColor)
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
                                .overlay(Circle().strokeBorder(chrome.veil(0.16), lineWidth: 0.5))
                        }
                    }
                    .frame(width: 44, alignment: .leading)

                    Text(theme.name)
                        .font(.system(size: 12.5, weight: (isSelected || isLightAssigned || isDarkAssigned) ? .medium : .regular))
                        .foregroundStyle(chrome.textPrimary.swiftUIColor)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Text(preview.isDark ? L10n.s("深色", "Dark") : L10n.s("浅色", "Light"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onAssignLight) {
                Image(systemName: isLightAssigned ? "sun.max.fill" : "sun.max")
                    .font(.system(size: 10.5, weight: isLightAssigned ? .semibold : .regular))
                    .foregroundStyle(isLightAssigned ? chrome.stateWaiting.swiftUIColor : chrome.textSecondary.swiftUIColor.opacity(0.75))
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isLightAssigned ? chrome.stateWaiting.swiftUIColor.opacity(0.14) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.s("设为浅色模式主题", "Use for Light Mode"))

            Button(action: onAssignDark) {
                Image(systemName: isDarkAssigned ? "moon.fill" : "moon")
                    .font(.system(size: 10.5, weight: isDarkAssigned ? .semibold : .regular))
                    .foregroundStyle(isDarkAssigned ? accent : chrome.textSecondary.swiftUIColor.opacity(0.75))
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
                            ? L10n.s("已开启显示普通终端", "Showing plain shells")
                            : L10n.s("已切换为仅显示 Agent", "Showing agents only")
                    }
                )
            ) {
                Text(L10n.s("显示普通终端", "Show Plain Shells"))
            }

            Picker(
                L10n.s("预览延迟", "Preview Delay"),
                selection: Binding(
                    get: { model.config.followDebounceMs },
                    set: { value in
                        onUpdateConfig { $0.followDebounceMs = value }
                        model.statusMessage = L10n.s("预览延迟已设为 \(value) ms", "Preview delay set to \(value) ms")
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
                        model.statusMessage = L10n.s("刷新间隔已设为 \(value) ms，重启后生效", "Refresh interval set to \(value) ms, applies after a restart")
                    }
                )
            ) {
                ForEach(Self.pollChoices, id: \.self) { ms in
                    let seconds = (Double(ms) / 1000).formatted()
                    Text(L10n.s("\(seconds) 秒", "\(seconds) s")).tag(ms)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.s("刷新间隔", "Refresh Interval"))
                    Text(L10n.s("重启后生效", "Applies after a restart"))
                        .font(.caption)
                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
                }
            }
            .pickerStyle(.menu)
        }

        MarkdownSettingsSection(model: model.markdown, config: model.config, palette: chrome, onUpdateConfig: onUpdateConfig)

        SleepSettings(model: model)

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
                Text(L10n.s("启用通知", "Enable Notifications"))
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
                        "待处理的 20 秒后仍会推送",
                        "Waiting agents are still pushed after 20 s"
                    ))
                    .font(.caption)
                    .foregroundStyle(chrome.textSecondary.swiftUIColor)
                }
            }

            if model.config.muteMobilePushWhenDesktopActive {
                Picker(
                    L10n.s("空闲多久算离开", "Away After"),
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
                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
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
                                "已发送测试通知",
                                "Test notification sent"
                            )
                        } else {
                            model.statusMessage = L10n.s(
                                "只有应用内横幅，系统通知没有授权",
                                "In-app banner only, macOS notifications are not allowed"
                            )
                        }
                    }
                }
                .buttonStyle(SettingsAccentButtonStyle(palette: chrome))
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
        }
    }

    private func notificationStatusLabel(_ status: NotificationAuthorizationSummary) -> String {
        switch status {
        case .authorized: L10n.s("已授权", "Authorized")
        case .denied: L10n.s("已拒绝，只有应用内横幅", "Denied, In-App Banner Only")
        case .notDetermined: L10n.s("未请求授权", "Not Requested")
        case .provisional: L10n.s("临时授权", "Provisional")
        case .unavailable: L10n.s("不可用", "Unavailable")
        }
    }

    private func notificationStatusColor(_ status: NotificationAuthorizationSummary) -> Color {
        switch status {
        case .authorized: chrome.stateDone.swiftUIColor
        case .provisional: chrome.stateRunning.swiftUIColor
        case .notDetermined: chrome.stateWaiting.swiftUIColor
        case .denied: chrome.stateDanger.swiftUIColor
        case .unavailable: chrome.textMuted.swiftUIColor
        }
    }

    // MARK: - Shortcuts Sections

    @ViewBuilder
    private var shortcutsSections: some View {
        let registry = ShortcutRegistry(configMap: model.config.shortcuts)

        ForEach(ShortcutCategory.allCases) { category in
            let actions = ShortcutActionID.allCases.filter { $0.category == category && ($0 != .voice || model.voice?.isAvailable == true) }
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

        Section {
            LabeledContent(L10n.s("全部快捷键", "All Shortcuts")) {
                Button(L10n.s("打开", "Open")) {
                    stopRecording()
                    onOpenHelp()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func shortcutRecorderRow(action: ShortcutActionID, registry: ShortcutRegistry, title: String? = nil) -> some View {
        let isRecording = model.recordingAction == action
        let isCustomized = registry.isCustomized(action)
        let currentShortcut = registry.binding(for: action)

        return HStack(spacing: 10) {
            Text(title ?? action.localizedTitle)
                .font(.system(size: 13))
                .foregroundStyle(chrome.textPrimary.swiftUIColor)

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
                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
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
                    .foregroundStyle((isRecording ? chrome.textOnAccent : chrome.textPrimary).swiftUIColor)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 88, minHeight: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? chrome.borderFocusSidebar.swiftUIColor : chrome.bgElevated.swiftUIColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording
                                    ? chrome.borderFocusSidebar.swiftUIColor
                                    : (isCustomized ? chrome.borderFocusSidebar.swiftUIColor.opacity(0.55) : chrome.borderSubtle.swiftUIColor),
                                lineWidth: isRecording ? 1.5 : 0.75
                            )
                    )
            }
            .buttonStyle(.plain)
            .help(isRecording ? L10n.s("按下组合键，Esc 取消", "Press the keys, Esc to cancel") : L10n.s("修改快捷键", "Change Shortcut"))
        }
    }

    // MARK: - Voice Sections

    private func lookAtVoice() {
        model.microphone.watch()
        model.voice?.look()
    }

    @ViewBuilder
    private var voiceSections: some View {
        let isConfigured = model.voice?.isConfigured ?? false

        Section {
            Toggle(L10n.s("语音", "Voice"), isOn: Binding(
                get: { model.config.voice },
                set: { newValue in onUpdateConfig { $0.voice = newValue } }
            ))
            if isConfigured {
                shortcutRecorderRow(
                    action: .voice, registry: ShortcutRegistry(configMap: model.config.shortcuts), title: L10n.s("快捷键", "Shortcut")
                )
            }
            LabeledContent(L10n.s("麦克风", "Microphone")) {
                if model.microphone.isDenied, model.microphone.name != nil {
                    Button(L10n.s("允许…", "Allow…")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text(model.microphone.name ?? L10n.s("没有", "None"))
                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
                }
            }
        }
        .onAppear(perform: lookAtVoice)
        .onDisappear { model.microphone.stop() }
        // The closed window keeps its views.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
            if $0.object as? NSWindow === model.settingsWindow { model.microphone.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
            if $0.object as? NSWindow === model.settingsWindow { lookAtVoice() }
        }

        // Off, nobody has asked.
        if model.config.voice {
            Section {
                LabeledContent("Gemini") {
                    let color = isConfigured ? chrome.readable(chrome.stateDone) : chrome.textSecondary
                    HStack(spacing: 6) {
                        Circle().fill(color.swiftUIColor).frame(width: 8, height: 8)
                        Text(isConfigured ? L10n.s("已配置", "Configured") : L10n.s("未配置", "Not Configured"))
                            .foregroundStyle(color.swiftUIColor)
                    }
                }
                if isConfigured {
                    LabeledContent(L10n.s("模型", "Model")) {
                        Text(verbatim: model.voice?.model ?? "")
                            .foregroundStyle(chrome.textSecondary.swiftUIColor)
                    }
                }
            }
        }
    }

    // MARK: - Hosts Sections

    /// A label with a field that ends at the right edge.
    private func fieldRow(_ label: String, text: Binding<String>, prompt: String, isSecure: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .lineLimit(1)
                .fixedSize()
                .accessibilityHidden(true)
            Group {
                if isSecure {
                    SecureField(label, text: text, prompt: Text(verbatim: prompt))
                } else {
                    TextField(label, text: text, prompt: Text(verbatim: prompt))
                }
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: .monospaced))
            .multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder
    private var hostsSections: some View {
        Section {
            ForEach(model.config.hosts) { host in
                HStack(spacing: 8) {
                    Text(host.effectiveLabel)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(host.local ? L10n.s("本机", "local") : (host.ssh.isEmpty ? host.effectiveTransport : "ssh: \(host.ssh)"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    if model.offersNativeSplits(for: host) { nativeSplitsSwitch(for: host) }
                }
            }

            LabeledContent(L10n.s("配置文件", "Config File")) {
                HStack(spacing: 8) {
                    Button(L10n.s("在访达中显示", "Show in Finder"), action: onRevealConfigFile)
                        .buttonStyle(.bordered)
                    Button(L10n.s("编辑 config.toml…", "Edit config.toml…"), action: onOpenConfigFile)
                        .buttonStyle(.bordered)
                }
            }
        }

        Section("Axon") {
            HStack(spacing: 8) {
                fieldRow(L10n.s("本机 Socket", "Local Socket"), text: $model.axonSocketPath, prompt: NekoxConfig.defaultAxonSocketPath)
                Button(L10n.s("默认", "Default")) {
                    model.axonSocketPath = NekoxConfig.defaultAxonSocketPath
                }
                .buttonStyle(.bordered)
            }
            fieldRow(L10n.s("远端地址", "Remote URL"), text: $model.axonURL, prompt: "https://node.example.ts.net:7420")
            fieldRow(L10n.s("访问令牌", "Access Token"), text: $model.axonToken, prompt: L10n.s("可选", "Optional"), isSecure: true)
            fieldRow(L10n.s("QUIC 地址", "QUIC Address"), text: $model.axonQuicAddr, prompt: "100.64.0.10:7421")
            Toggle(L10n.s("优先使用 QUIC", "Prefer QUIC"), isOn: $model.axonPreferQuic)
            HStack(spacing: 8) {
                fieldRow(L10n.s("配对链接", "Pairing Link"), text: $model.importPairingURIInput, prompt: "nekox://pair…", isSecure: true)
                Button(L10n.s("导入", "Import"), action: importPairingLink)
                    .buttonStyle(.bordered)
                    .disabled(model.importPairingURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            axonStatusRow
        }
    }

    private func nativeSplitsSwitch(for host: HostConfig) -> some View {
        let name = L10n.s("原生分屏", "Native Splits")
        // In a form the label of a switch would take all the room before it.
        return HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 12))
                .foregroundStyle(chrome.textSecondary.swiftUIColor)
                .accessibilityHidden(true)
            Toggle(
                name,
                isOn: Binding(
                    get: { host.effectiveControlMode },
                    set: { newValue in
                        let hostID = host.id
                        onUpdateConfig { cfg in
                            if let idx = cfg.hosts.firstIndex(where: { $0.id == hostID }) {
                                cfg.hosts[idx].controlMode = newValue
                            }
                        }
                        model.statusMessage = newValue
                            ? L10n.s("\(host.effectiveLabel)：原生分屏已开启并重连", "\(host.effectiveLabel): native splits on, reconnected")
                            : L10n.s("\(host.effectiveLabel)：原生分屏已关闭并重连", "\(host.effectiveLabel): native splits off, reconnected")
                    }
                )
            )
            .toggleStyle(.switch)
            .labelsHidden()
        }
        .fixedSize()
        .help(L10n.s(
            "用 tmux 的控制模式（tmux -C），把 tmux 窗口里的面板显示成 Nekox 的分屏",
            "Shows the panes of a tmux window as splits of Nekox, through the control mode of tmux (tmux -C)"
        ))
    }

    private var axonStatusRow: some View {
        let (color, title, detail): (ThemeColorHex, String, String?) = switch model.axonTestStatus {
        case .untested: (chrome.textSecondary, L10n.s("未测试", "Not Tested"), nil)
        case .testing: (chrome.stateRunning, L10n.s("测试中…", "Testing…"), nil)
        case let .connected(health): (chrome.stateDone, L10n.s("已连接", "Connected"), health)
        case let .failed(message): (chrome.stateDanger, L10n.s("连接失败", "Failed"), message)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color.swiftUIColor)
                    .frame(width: 7, height: 7)
                Text(title)
                    .foregroundStyle(chrome.readable(color).swiftUIColor)
                Spacer(minLength: 8)
                Button(L10n.s("测试连接", "Test Connection")) {
                    Task { await model.testAxon() }
                }
                .buttonStyle(.bordered)
                .disabled(model.isTestingAxon)
                Button(L10n.s("保存并重连", "Save & Reconnect"), action: saveAxon)
                    .buttonStyle(SettingsAccentButtonStyle(palette: chrome))
            }
            if let detail {
                Text(detail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(chrome.textSecondary.swiftUIColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 15)
            }
        }
    }

    private func saveAxon() {
        let isOff = [model.axonSocketPath, model.axonURL].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        onUpdateConfig { model.writeAxon(to: &$0) }
        model.statusMessage = isOff
            ? L10n.s("已关闭 Axon", "Axon turned off")
            : L10n.s("已保存并重连", "Saved and reconnected")
    }

    private func importPairingLink() {
        guard let imported = model.applyImportedPairingURI(model.importPairingURIInput) else {
            model.errorMessage = L10n.s(
                "配对链接格式无效，需为 nekox://pair?url=…&token=…",
                "Invalid pairing URI; expected nekox://pair?url=…&token=…"
            )
            model.statusMessage = nil
            return
        }
        onUpdateConfig { model.writeAxon(to: &$0) }
        model.errorMessage = nil
        model.statusMessage = L10n.s(
            "已导入「\(imported.name)」并保存到 Axon 配置",
            "Imported “\(imported.name)” and saved to Axon config"
        )
    }

    // MARK: - Phone Sections

    @ViewBuilder
    private var phoneSections: some View {
        let parsedQuicPort = Int(model.pairingQuicPort.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { (1 ... 65535).contains($0) ? $0 : nil }
        let pairingURI = PairingURIHelper.buildURI(from: PairingPayload(
            url: model.pairingURL,
            token: model.pairingToken,
            name: model.pairingName,
            quicPort: parsedQuicPort
        ))
        let qrImage = model.showPairingQRCode
            ? pairingURI.flatMap { PairingURIHelper.generateQRCodeImage(for: $0.absoluteString, dimension: 200) }
            : nil

        Section {
            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    fieldRow(L10n.s("地址", "URL"), text: $model.pairingURL, prompt: "https://node.example.ts.net:7420")
                        .frame(maxHeight: .infinity)
                    Divider()
                    fieldRow(L10n.s("访问令牌", "Access Token"), text: $model.pairingToken, prompt: L10n.s("必填", "Required"), isSecure: true)
                        .frame(maxHeight: .infinity)
                    Divider()
                    fieldRow(L10n.s("设备名", "Device Name"), text: $model.pairingName, prompt: "mini")
                        .frame(maxHeight: .infinity)
                    Divider()
                    fieldRow(L10n.s("QUIC 端口", "QUIC Port"), text: $model.pairingQuicPort, prompt: "7421")
                        .frame(maxHeight: .infinity)
                }
                pairingCode(qrImage, canShow: pairingURI != nil)
            }
            .frame(height: 176)

            HStack(spacing: 8) {
                Spacer()
                if qrImage != nil {
                    Button(L10n.s("隐藏二维码", "Hide QR Code")) {
                        model.showPairingQRCode = false
                    }
                    .buttonStyle(.bordered)
                }
                Button(
                    model.isLoadingLocalPairing
                        ? L10n.s("读取中…", "Reading…")
                        : L10n.s("从本机 Axon 读取", "Load from Axon")
                ) {
                    model.loadLocalPairing(silent: false)
                }
                .buttonStyle(.bordered)
                .disabled(model.isLoadingLocalPairing)

                if let uri = pairingURI {
                    Button(L10n.s("复制配对链接", "Copy Pairing Link")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(uri.absoluteString, forType: .string)
                        model.errorMessage = nil
                        model.statusMessage = L10n.s("已复制 nekox://pair 配对链接", "Copied nekox://pair link")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }

        if model.showsHub {
            Section("Nekox Hub") {
                fieldRow(L10n.s("地址", "URL"), text: $model.siligodURL, prompt: "http://127.0.0.1:8787")
                fieldRow(L10n.s("访问令牌", "Access Token"), text: $model.siligodToken, prompt: L10n.s("可选", "Optional"), isSecure: true)
                HStack {
                    Spacer()
                    Button(L10n.s("保存", "Save")) {
                        let url = model.siligodURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        let token = model.siligodToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        onUpdateConfig { cfg in
                            cfg.siligodURL = url
                            cfg.siligodToken = token
                        }
                        model.statusMessage = url.isEmpty
                            ? L10n.s("已关闭 Nekox 同步", "Nekox sync turned off")
                            : L10n.s("已保存，重启后生效", "Saved, applies after a restart")
                    }
                    .buttonStyle(SettingsAccentButtonStyle(palette: chrome))
                }
            }
        }
    }

    /// The place of the code, with the button that shows it until then.
    @ViewBuilder
    private func pairingCode(_ image: NSImage?, canShow: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if let image {
            Image(nsImage: image)
                .interpolation(.high)
                .resizable()
                .padding(10)
                .frame(width: 176, height: 176)
                // A code is read by a camera, so it is black on white in every theme.
                .background(shape.fill(Color.white))
                .overlay(shape.strokeBorder(chrome.borderSubtle.swiftUIColor, lineWidth: 0.75))
                .accessibilityLabel(L10n.s("配对二维码", "Pairing QR code"))
        } else {
            shape
                .strokeBorder(chrome.veil(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .frame(width: 176, height: 176)
                .overlay {
                    Button(L10n.s("显示二维码", "Show QR Code")) {
                        model.showPairingQRCode = true
                    }
                    .buttonStyle(SettingsAccentButtonStyle(palette: chrome))
                    .disabled(!canShow)
                }
        }
    }

    // MARK: - Helpers

    // MARK: - Presets Tab

    @ViewBuilder
    private var presetsSections: some View {
        Section {
            if model.config.agentPresets.isEmpty {
                Text(L10n.s("没有预设", "No Presets"))
                    .foregroundStyle(chrome.textSecondary.swiftUIColor)
            } else {
                ForEach(model.config.agentPresets) { preset in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name)
                                .font(.system(size: 12.5, weight: .semibold))
                            HStack(spacing: 6) {
                                Text(preset.command)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(chrome.textSecondary.swiftUIColor)
                                if !preset.cwd.isEmpty {
                                    Text("· \(preset.cwd)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(chrome.textSecondary.swiftUIColor)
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
        }

        Section(L10n.s("添加预设", "Add Preset")) {
            TextField(L10n.s("名称", "Name"), text: $model.newPresetName)
                .textFieldStyle(.roundedBorder)
            TextField(L10n.s("命令", "Command"), text: $model.newPresetCommand, prompt: Text(verbatim: "claude --continue"))
                .textFieldStyle(.roundedBorder)
            TextField(L10n.s("目录", "Folder"), text: $model.newPresetCwd, prompt: Text(L10n.s("当前目录", "Current folder")))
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
                .buttonStyle(SettingsAccentButtonStyle(palette: chrome))
            }
        }
    }
}

// MARK: - Standalone Native macOS Settings Window Controller

@MainActor
public final class SettingsWindowController: NSWindowController {
    private var hasPositionedOnce = false
    private let model: SettingsViewModel

    public init(
        model: SettingsViewModel,
        onSelectTheme: @escaping (ThemeSelection) -> Void,
        onUpdateConfig: @escaping (@escaping (inout NekoxConfig) -> Void) -> Void,
        onOpenConfigFile: @escaping () -> Void,
        onRevealConfigFile: @escaping () -> Void,
        onReloadConfig: @escaping () -> Void = {},
        onFetchNotificationStatus: @escaping () async -> NotificationAuthorizationSummary = { .unavailable },
        onSendTestNotification: @escaping () async -> (Bool, NotificationAuthorizationSummary) = { (false, .unavailable) },
        onOpenHelp: @escaping () -> Void = {}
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
            onSendTestNotification: onSendTestNotification,
            onOpenHelp: onOpenHelp
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        window.contentView = hosting
        model.settingsWindow = window
        self.model = model

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func present(relativeTo parentWindow: NSWindow?, appearance: NSAppearance?) {
        guard let window else { return }
        if !window.isVisible, model.selectedTab == .phone { model.enterPhonePage() }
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
