import Foundation

public struct HostConfig: Sendable, Equatable, Hashable, Identifiable, Codable {
    public var id: String
    public var label: String
    public var local: Bool
    public var ssh: String
    public var transport: String
    public var tmuxBin: String
    public var siligoMachineID: String
    public var controlMode: Bool?

    public init(
        id: String = "",
        label: String = "",
        local: Bool = false,
        ssh: String = "",
        transport: String = "",
        tmuxBin: String = "",
        siligoMachineID: String = "",
        controlMode: Bool? = nil
    ) {
        self.id = id
        self.label = label
        self.local = local
        self.ssh = ssh
        self.transport = transport
        self.tmuxBin = tmuxBin
        self.siligoMachineID = siligoMachineID
        self.controlMode = controlMode
    }

    public var effectiveControlMode: Bool {
        if effectiveTransport == NekoxConfig.transportMosh {
            return false
        }
        return controlMode ?? true
    }

    public var effectiveTransport: String {
        if transport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == NekoxConfig.transportMosh {
            return NekoxConfig.transportMosh
        }
        return NekoxConfig.defaultTransport
    }

    public var effectiveTmuxBin: String {
        let trimmed = tmuxBin.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? NekoxConfig.defaultTmuxBin : trimmed
    }

    public var effectiveLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }
}

public struct AgentPreset: Sendable, Equatable, Hashable, Identifiable, Codable {
    public var id: String
    public var name: String
    public var command: String
    public var cwd: String
    /// Goes with the command where the program knows it. An old version would not start with it. Only presets of the app have one,
    /// and their command is the program alone.
    public private(set) var optionalFlag: String?

    public init(id: String = UUID().uuidString, name: String, command: String, cwd: String = "", optionalFlag: String? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.cwd = cwd
        self.optionalFlag = optionalFlag
    }

    /// Nil starts the default shell. An empty command string would run and exit at once.
    public var launchCommand: String? {
        let program = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !program.isEmpty else { return nil }
        guard let optionalFlag else { return command }
        // `sh` of the host runs it there, so it asks the program that starts then.
        let start = "exec \(ShellRunner.shellQuote(program))"
        return "\(FlagCheck.script(program: program, flag: optionalFlag)); if [ \"$known\" ]; then \(start) \(ShellRunner.shellQuote(optionalFlag)); else \(start); fi"
    }

    /// For the user to read.
    public var shownCommand: String { optionalFlag.map { "\(command) \($0)" } ?? command }
}

public enum TerminalGlowPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case phosphorGreen = "phosphor-green"
    case cyan = "cyan"
    case blue = "blue"
    case amber = "amber"
    case violet = "violet"
    case pink = "pink"
    case theme = "theme"

    public var id: String { rawValue }

    @MainActor
    public var localizedTitle: String {
        switch self {
        case .phosphorGreen: L10n.s("磷绿", "Phosphor")
        case .cyan: L10n.s("电光青", "Cyan")
        case .blue: L10n.s("霓虹蓝", "Blue")
        case .amber: L10n.s("琥珀", "Amber")
        case .violet: L10n.s("赛博紫", "Violet")
        case .pink: L10n.s("激光粉", "Pink")
        case .theme: L10n.s("主题", "Theme")
        }
    }

    public func swatchHex(palette: NekoxThemePalette) -> ThemeColorHex {
        switch self {
        case .phosphorGreen: ThemeColorHex("#00DC72")
        case .cyan: ThemeColorHex("#00C8E6")
        case .blue: ThemeColorHex("#2B8BFF")
        case .amber: ThemeColorHex("#F5A623")
        case .violet: ThemeColorHex("#9366FF")
        case .pink: ThemeColorHex("#F44E9C")
        case .theme: palette.borderFocusTerminal
        }
    }

    public func glowHex(palette: NekoxThemePalette) -> ThemeColorHex {
        switch self {
        case .phosphorGreen:
            palette.isDark ? ThemeColorHex("#00FF85") : ThemeColorHex("#10C469")
        case .cyan:
            palette.isDark ? ThemeColorHex("#22E5FF") : ThemeColorHex("#00B8D9")
        case .blue:
            palette.isDark ? ThemeColorHex("#3B9EFF") : ThemeColorHex("#1D7AFC")
        case .amber:
            palette.isDark ? ThemeColorHex("#FFB82E") : ThemeColorHex("#E59400")
        case .violet:
            palette.isDark ? ThemeColorHex("#A78BFA") : ThemeColorHex("#8B5CF6")
        case .pink:
            palette.isDark ? ThemeColorHex("#FF5CA8") : ThemeColorHex("#EC4899")
        case .theme:
            palette.borderFocusTerminal
        }
    }

    public static func resolveThemeColor(for configValue: String, palette: NekoxThemePalette) -> ThemeColorHex {
        let trimmed = configValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preset = TerminalGlowPreset(rawValue: trimmed.lowercased()) {
            return preset.glowHex(palette: palette)
        }
        if let custom = ThemeColorHex(parsing: trimmed) {
            return custom
        }
        return TerminalGlowPreset.phosphorGreen.glowHex(palette: palette)
    }
}

public struct NekoxConfig: Sendable, Equatable, Codable {
    public static let defaultPollIntervalMs = 1500
    public static let minPollIntervalMs = 500
    public static let defaultSidebarBias = 24
    public static let minSidebarBias = 15
    public static let maxSidebarBias = 45
    public static let defaultFollowDebounceMs = 450
    public static let minFollowDebounceMs = 50
    public static let maxFollowDebounceMs = 3000
    public static let defaultDesktopIdleThresholdSec = 60
    public static let minDesktopIdleThresholdSec = 15
    public static let maxDesktopIdleThresholdSec = 600
    public static let defaultSSHControlDir = "/tmp"
    public static let defaultTmuxBin = "tmux"
    public static let defaultTransport = "ssh"
    public static let transportMosh = "mosh"
    public static let defaultTheme = "auto"
    /// Where Axon listens on this Mac. `ConfigStore` fills it in, and `defaults()` does not: tests start from that, and must
    /// not reach the Axon of the user.
    public static let defaultAxonSocketPath = "~/\(AxonEndpoint.defaultSocketRelativePath)"
    public static let defaultTerminalFocusGlowColor = TerminalGlowPreset.phosphorGreen.rawValue

    public var hosts: [HostConfig]
    public var pollIntervalMs: Int
    public var showBareShells: Bool
    public var sidebarBias: Int
    public var followDebounceMs: Int
    public var sshControlDir: String
    public var disableNotifications: Bool
    public var muteMobilePushWhenDesktopActive: Bool
    public var desktopIdleThresholdSec: Int
    public var siligodURL: String
    public var siligodToken: String
    public var axonSocketPath: String { didSet { if axonSocketPath != oldValue { isAxonSocketImplied = false } } }
    /// The socket is only the default that nobody wrote, so any other address goes before it.
    public private(set) var isAxonSocketImplied = false
    public var axonURL: String
    public var axonToken: String
    public var axonDeviceID: String
    public var axonQuicAddr: String
    public var axonPreferQuic: Bool
    public var theme: String
    public var terminalFocusGlow: Bool
    public var voice: Bool
    public var terminalFocusGlowColor: String
    public var themeCustom: [String: String]
    public var shortcuts: [String: String]
    public var agentPresets: [AgentPreset]
    public var language: String
    /// Whether agents may look at this Mac and operate it.
    public var desktopControl = false
    /// Once a day. Nothing is loaded or installed by that.
    public var checksForUpdates = true
    /// It stays when the user goes back to the window of Nekox.
    public var markdownCommand = ""
    public var opensMarkdownWithCommand = false
    /// The folder of the characters that appear with the agents. Empty: the cat of Nekox. `SkinFolder.none`: no pictures.
    public var skin = ""
    /// Whether they move.
    public var skinMotion = true
    /// Whether one in the corner of the terminal shows what its agent does.
    public var cornerCharacter = false

    mutating func implyAxonSocket() {
        axonSocketPath = Self.defaultAxonSocketPath
        isAxonSocketImplied = true
    }

    public var isAxonConfigured: Bool {
        !axonSocketPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !axonURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        hosts: [HostConfig] = [],
        pollIntervalMs: Int = defaultPollIntervalMs,
        showBareShells: Bool = true,
        sidebarBias: Int = defaultSidebarBias,
        followDebounceMs: Int = defaultFollowDebounceMs,
        sshControlDir: String = defaultSSHControlDir,
        disableNotifications: Bool = false,
        muteMobilePushWhenDesktopActive: Bool = true,
        desktopIdleThresholdSec: Int = defaultDesktopIdleThresholdSec,
        siligodURL: String = "",
        siligodToken: String = "",
        axonSocketPath: String = "",
        axonURL: String = "",
        axonToken: String = "",
        axonDeviceID: String = "",
        axonQuicAddr: String = "",
        axonPreferQuic: Bool = true,
        theme: String = defaultTheme,
        terminalFocusGlow: Bool = true,
        voice: Bool = false,
        terminalFocusGlowColor: String = defaultTerminalFocusGlowColor,
        themeCustom: [String: String] = [:],
        shortcuts: [String: String] = [:],
        agentPresets: [AgentPreset] = [],
        language: String = AppLanguage.system.rawValue
    ) {
        self.hosts = hosts
        self.pollIntervalMs = pollIntervalMs
        self.showBareShells = showBareShells
        self.sidebarBias = sidebarBias
        self.followDebounceMs = followDebounceMs
        self.sshControlDir = sshControlDir
        self.disableNotifications = disableNotifications
        self.muteMobilePushWhenDesktopActive = muteMobilePushWhenDesktopActive
        self.desktopIdleThresholdSec = desktopIdleThresholdSec
        self.siligodURL = siligodURL
        self.siligodToken = siligodToken
        self.axonSocketPath = axonSocketPath
        self.axonURL = axonURL
        self.axonToken = axonToken
        self.axonDeviceID = axonDeviceID
        self.axonQuicAddr = axonQuicAddr
        self.axonPreferQuic = axonPreferQuic
        self.theme = theme
        self.terminalFocusGlow = terminalFocusGlow
        self.voice = voice
        self.terminalFocusGlowColor = terminalFocusGlowColor
        self.themeCustom = themeCustom
        self.shortcuts = shortcuts
        self.agentPresets = agentPresets
        self.language = language
    }

    public static func shortHostname(_ override: String? = nil) -> String {
        let raw = (override ?? ProcessInfo.processInfo.hostName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "local" }
        if let dotIndex = raw.firstIndex(of: "."), dotIndex > raw.startIndex {
            return String(raw[..<dotIndex])
        }
        return raw
    }

    public static func defaults(hostname: String? = nil) -> NekoxConfig {
        NekoxConfig(
            hosts: [
                HostConfig(
                    id: "local",
                    label: shortHostname(hostname),
                    local: true,
                    tmuxBin: defaultTmuxBin
                )
            ],
            pollIntervalMs: defaultPollIntervalMs,
            // Native client shows bare shells + agents by default unless explicitly disabled.
            showBareShells: true,
            sidebarBias: defaultSidebarBias,
            followDebounceMs: defaultFollowDebounceMs,
            sshControlDir: defaultSSHControlDir,
            disableNotifications: false,
            siligodURL: "",
            siligodToken: "",
            theme: defaultTheme,
            themeCustom: [:]
        )
    }

    public mutating func normalize(hostname: String? = nil) {
        if pollIntervalMs == 0 {
            pollIntervalMs = Self.defaultPollIntervalMs
        }
        if pollIntervalMs < Self.minPollIntervalMs {
            pollIntervalMs = Self.minPollIntervalMs
        }

        if sidebarBias == 0 {
            sidebarBias = Self.defaultSidebarBias
        }
        if sidebarBias < Self.minSidebarBias {
            sidebarBias = Self.minSidebarBias
        }
        if sidebarBias > Self.maxSidebarBias {
            sidebarBias = Self.maxSidebarBias
        }

        if followDebounceMs <= 0 {
            followDebounceMs = Self.defaultFollowDebounceMs
        }
        if followDebounceMs < Self.minFollowDebounceMs {
            followDebounceMs = Self.minFollowDebounceMs
        }
        if followDebounceMs > Self.maxFollowDebounceMs {
            followDebounceMs = Self.maxFollowDebounceMs
        }

        if desktopIdleThresholdSec <= 0 {
            desktopIdleThresholdSec = Self.defaultDesktopIdleThresholdSec
        }
        if desktopIdleThresholdSec < Self.minDesktopIdleThresholdSec {
            desktopIdleThresholdSec = Self.minDesktopIdleThresholdSec
        }
        if desktopIdleThresholdSec > Self.maxDesktopIdleThresholdSec {
            desktopIdleThresholdSec = Self.maxDesktopIdleThresholdSec
        }

        sshControlDir = sshControlDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if sshControlDir.isEmpty {
            sshControlDir = Self.defaultSSHControlDir
        }

        theme = theme.trimmingCharacters(in: .whitespacesAndNewlines)
        if theme.isEmpty {
            theme = Self.defaultTheme
        }

        let trimmedGlow = terminalFocusGlowColor.trimmingCharacters(in: .whitespacesAndNewlines)
        terminalFocusGlowColor = trimmedGlow.isEmpty ? Self.defaultTerminalFocusGlowColor : trimmedGlow

        let trimmedLang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        language = AppLanguage(rawValue: trimmedLang)?.rawValue ?? AppLanguage.system.rawValue

        var normalizedCustom: [String: String] = [:]
        for (key, value) in themeCustom {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                normalizedCustom[k] = v
            }
        }
        themeCustom = normalizedCustom

        var normalizedShortcuts: [String: String] = [:]
        for (key, value) in shortcuts {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                normalizedShortcuts[k] = v
            }
        }
        shortcuts = normalizedShortcuts

        var normalizedPresets: [AgentPreset] = []
        var usedPresetIDs = Set<String>()
        for (idx, preset) in agentPresets.enumerated() {
            let cmd = preset.command.trimmingCharacters(in: .whitespacesAndNewlines)
            var name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cwd = preset.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseID = preset.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { continue }
            if name.isEmpty { name = cmd }
            let candidateID = baseID.isEmpty ? "preset-\(idx + 1)" : baseID
            var uniqueID = candidateID
            var suffix = 2
            while usedPresetIDs.contains(uniqueID) {
                uniqueID = "\(candidateID)-\(suffix)"
                suffix += 1
            }
            usedPresetIDs.insert(uniqueID)
            normalizedPresets.append(AgentPreset(id: uniqueID, name: name, command: cmd, cwd: cwd))
        }
        agentPresets = normalizedPresets

        siligodURL = siligodURL.trimmingCharacters(in: .whitespacesAndNewlines)
        siligodToken = siligodToken.trimmingCharacters(in: .whitespacesAndNewlines)
        axonSocketPath = axonSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
        axonURL = axonURL.trimmingCharacters(in: .whitespacesAndNewlines)
        axonToken = axonToken.trimmingCharacters(in: .whitespacesAndNewlines)
        axonDeviceID = axonDeviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        axonQuicAddr = axonQuicAddr.trimmingCharacters(in: .whitespacesAndNewlines)
        // Otherwise the token for the other address would go to this Mac.
        if isAxonSocketImplied, !axonURL.isEmpty { axonSocketPath = "" }

        if hosts.isEmpty {
            hosts = Self.defaults(hostname: hostname).hosts
        }

        let fallbackHostLabel = Self.shortHostname(hostname)
        var usedHostIDs = Set<String>()
        for index in hosts.indices {
            var host = hosts[index]
            host.id = host.id.trimmingCharacters(in: .whitespacesAndNewlines)
            host.label = host.label.trimmingCharacters(in: .whitespacesAndNewlines)
            host.ssh = host.ssh.trimmingCharacters(in: .whitespacesAndNewlines)
            host.transport = host.transport.trimmingCharacters(in: .whitespacesAndNewlines)
            host.tmuxBin = host.tmuxBin.trimmingCharacters(in: .whitespacesAndNewlines)
            host.siligoMachineID = host.siligoMachineID.trimmingCharacters(in: .whitespacesAndNewlines)

            if host.id.isEmpty {
                if host.local {
                    host.id = "local"
                } else if !host.ssh.isEmpty {
                    host.id = host.ssh
                } else {
                    host.id = "host-\(index + 1)"
                }
            }
            let baseID = host.id
            var uniqueID = baseID
            var suffix = 2
            while usedHostIDs.contains(uniqueID) {
                uniqueID = "\(baseID)-\(suffix)"
                suffix += 1
            }
            host.id = uniqueID
            usedHostIDs.insert(uniqueID)
            if host.label.isEmpty {
                host.label = host.local ? fallbackHostLabel : host.id
            }
            if host.tmuxBin.isEmpty {
                host.tmuxBin = Self.defaultTmuxBin
            }
            hosts[index] = host
        }
    }
}

public enum AgentProvider: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case agy
    case claude
    case codex
    case pi
    case opencode
    case shell

    public var short: String {
        switch self {
        case .agy:
            "agy"
        case .claude:
            "cld"
        case .codex:
            "cdx"
        case .pi:
            "pi"
        case .opencode:
            "oc"
        case .shell:
            "sh"
        }
    }

    public var isAgent: Bool {
        self != .shell
    }
}

public enum AgentState: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case waiting
    case running
    case done
    case idle

    public var priority: Int {
        switch self {
        case .waiting:
            0
        case .running:
            1
        case .done:
            2
        case .idle:
            3
        }
    }
}

public enum PaneBackendKind: String, Sendable, Equatable, Hashable, Codable {
    case tmux
    case native
    case local
}

public struct PaneInfo: Sendable, Equatable, Hashable, Codable {
    public var hostID: String
    public var hostLabel: String
    public var local: Bool
    public var ssh: String
    public var transport: String
    public var tmuxBin: String
    public var controlMode: Bool?
    public var paneID: String
    public var session: String
    public var windowIndex: Int
    public var windowName: String
    public var paneIndex: Int
    public var windowPaneCount: Int
    public var panePID: Int
    public var paneTTY: String
    public var fgCommand: String
    public var cwd: String
    public var title: String
    public var hookState: String
    public var hookStateTS: Int64
    public var hookMsg: String
    public var bgStopTS: Int64
    public var backendKind: PaneBackendKind
    public var windowID: String
    public var sessionID: String
    public var doneRev: UInt64
    public var wrappedAxonKey: String
    /// When the agent was started, or the shell while there is none.
    public var startedAt: Date?

    /// The same for all panes of a window. Nil when the window is not known.
    public var windowKey: String? {
        if !windowID.isEmpty { return "\(hostID):\(windowID)" }
        return backendKind == .tmux && windowPaneCount > 1 ? "\(hostID):\(session):\(windowIndex)" : nil
    }

    public init(
        hostID: String = "",
        hostLabel: String = "",
        local: Bool = false,
        ssh: String = "",
        transport: String = NekoxConfig.defaultTransport,
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        controlMode: Bool? = nil,
        paneID: String = "",
        session: String = "",
        windowIndex: Int = 0,
        windowName: String = "",
        paneIndex: Int = 0,
        windowPaneCount: Int = 1,
        panePID: Int = 0,
        paneTTY: String = "",
        fgCommand: String = "",
        cwd: String = "",
        title: String = "",
        hookState: String = "",
        hookStateTS: Int64 = 0,
        hookMsg: String = "",
        bgStopTS: Int64 = 0,
        backendKind: PaneBackendKind = .tmux,
        windowID: String = "",
        sessionID: String = "",
        doneRev: UInt64 = 0,
        wrappedAxonKey: String = "",
        startedAt: Date? = nil
    ) {
        self.hostID = hostID
        self.hostLabel = hostLabel
        self.local = local
        self.ssh = ssh
        self.transport = transport
        self.tmuxBin = tmuxBin
        self.controlMode = controlMode
        self.paneID = paneID
        self.session = session
        self.windowIndex = windowIndex
        self.windowName = windowName
        self.paneIndex = paneIndex
        self.windowPaneCount = max(1, windowPaneCount)
        self.panePID = panePID
        self.paneTTY = paneTTY
        self.fgCommand = fgCommand
        self.cwd = cwd
        self.title = title
        self.hookState = hookState
        self.hookStateTS = hookStateTS
        self.hookMsg = hookMsg
        self.bgStopTS = bgStopTS
        self.backendKind = backendKind
        self.windowID = windowID
        self.sessionID = sessionID
        self.doneRev = doneRev
        self.wrappedAxonKey = wrappedAxonKey
        self.startedAt = startedAt
    }

    public var hostConfig: HostConfig {
        HostConfig(
            id: hostID,
            label: hostLabel,
            local: local,
            ssh: ssh,
            transport: transport,
            tmuxBin: tmuxBin,
            controlMode: controlMode
        )
    }
}

public struct ProcNode: Sendable, Equatable, Hashable {
    public var pid: Int
    public var ppid: Int
    public var stat: String
    public var tty: String
    public var comm: String
    public var args: String

    public init(
        pid: Int,
        ppid: Int,
        stat: String,
        tty: String,
        comm: String,
        args: String
    ) {
        self.pid = pid
        self.ppid = ppid
        self.stat = stat
        self.tty = tty
        self.comm = comm
        self.args = args
    }
}

public struct AgentItem: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { key }

    public var isAxonBacked: Bool {
        pane.backendKind != .tmux
    }

    /// What is copied or put into a terminal. With the machine for a pane of Axon, as its commands take it on every one of them. Those of tmux have none.
    public var fullPaneID: String {
        let own = pane.paneID.trimmingCharacters(in: .whitespacesAndNewlines)
        return isAxonBacked || own.isEmpty ? key : own
    }

    /// True when the agent is explicitly blocked waiting for user confirmation/input (Yes/No, permission, selection).
    public var isWaitingForConfirmation: Bool {
        state == .waiting
    }

    /// True when the agent finished work with an unread completion (excluding `.waiting` and `.running`).
    public var isUnreadCompletion: Bool {
        switch state {
        case .done:
            true
        case .idle:
            unreadDone
        case .running, .waiting:
            false
        }
    }

    /// True when the agent requires user attention (waiting, done, or unread completion while idle).
    /// A currently running agent is always classified as Working, never Pending.
    public var needsAttention: Bool {
        isWaitingForConfirmation || isUnreadCompletion
    }

    public var key: String
    public var pane: PaneInfo
    public var provider: AgentProvider
    public var state: AgentState
    public var unreadDone: Bool
    public var displayName: String
    public var dirName: String
    public var summary: String
    public var ctxPct: Int
    public var screenHash: String
    public var pinned: Bool
    public var persisted: Bool
    public var parentPaneKey: String?
    /// The last turn of a headless agent ended without a result, and it has nothing new to do yet.
    public var hasFailed = false
    /// The one that answers, as Axon names it. Empty: not known.
    public var model = ""
    /// Its process is not there, or is only just starting. Nil: it is awake.
    public var sleep: AxonPaneSleep?

    /// Whether Axon can end its process and start it again with its conversation. It has the last word.
    var canSleep: Bool {
        isAxonBacked && !isWorker && [.claude, .codex, .agy, .pi].contains(provider)
    }

    public var canPersist: Bool {
        isAxonBacked && provider.isAgent && !isWorker
    }

    /// An agent without a window. There is no terminal to open, only its steps to read.
    public var isWorker: Bool {
        isAxonBacked && pane.paneID.hasPrefix("w-")
    }

    /// `parentPaneKey` without blanks. Nil when it is empty or names the item itself.
    public var parentKey: String? {
        guard let parent = parentPaneKey?.trimmingCharacters(in: .whitespacesAndNewlines), !parent.isEmpty, parent != key else { return nil }
        return parent
    }

    /// Whether it works for another agent, with `parents` from `AppState.openers`. An agent the user opened
    /// from a shell of their own does not, and a shell counts when anything opened it.
    public func isChild(in parents: [String: String]) -> Bool {
        provider.isAgent ? parents[key] != nil : isSpawnedChildAgent
    }

    /// True when another pane opened this one, a shell included (`parentPaneKey != nil`).
    public var isSpawnedChildAgent: Bool {
        guard let parentPaneKey else { return false }
        return !parentPaneKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        key: String,
        pane: PaneInfo,
        provider: AgentProvider,
        state: AgentState,
        unreadDone: Bool = false,
        displayName: String = "",
        dirName: String = "",
        summary: String = "",
        ctxPct: Int = -1,
        screenHash: String = "",
        pinned: Bool = false,
        persisted: Bool = false,
        parentPaneKey: String? = nil
    ) {
        self.key = key
        self.pane = pane
        self.provider = provider
        self.state = state
        self.unreadDone = unreadDone
        self.displayName = displayName
        self.dirName = dirName
        self.summary = summary
        self.ctxPct = ctxPct
        self.screenHash = screenHash
        self.pinned = pinned
        self.persisted = persisted
        self.parentPaneKey = parentPaneKey
    }
}

extension AgentItem {
    /// `summary` without Markdown marks. A waiting agent often shows the command to approve,
    /// so that text stays exactly as it is.
    public var plainSummary: String {
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return state == .waiting ? text : InlineMarkdown.plain(text)
    }
}

/// Inline Markdown in the one-line reply previews that axon sends. Foundation's parser follows CommonMark,
/// which leaves the marks in Chinese text such as `**结论：**可以`, so this one is more lenient.
public enum InlineMarkdown {
    public struct Style: OptionSet, Sendable, Equatable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let code = Style(rawValue: 4)
        public static let strikethrough = Style(rawValue: 8)
        public static let link = Style(rawValue: 16)
    }

    public struct Run: Sendable, Equatable {
        public var text: String
        public var style: Style
    }

    // File globs such as `**/*.swift` and `*.md` must not open an emphasis.
    private static let token = try! NSRegularExpression(pattern: [
        #"(`+)(.+?)\1(?!`)"#,
        #"!?\[([^\]]*)\]\([^)\s]*(?:\s+"[^"]*")?\)"#,
        #"\*\*\*(?=[^\s*/.])(.+?)(?<=[^\s*])\*\*\*"#,
        #"\*\*(?=[^\s*/.])(.+?)(?<=\S)\*\*"#,
        #"~~(?=\S)(.+?)(?<=\S)~~"#,
        #"(?<![A-Za-z0-9*])\*(?=[^\s*/.])(.+?)(?<=[^\s*])\*(?![A-Za-z0-9*])"#,
    ].joined(separator: "|"), options: [.dotMatchesLineSeparators])

    private static let tokenStyles: [(group: Int, style: Style)] = [
        (2, .code), (3, .link), (4, [.bold, .italic]), (5, .bold), (6, .strikethrough), (7, .italic),
    ]

    public static func plain(_ text: String) -> String {
        guard text.contains(where: { "*`#[~>|-+".contains($0) }) else { return text }
        let result = runs(text).map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? text : result
    }

    public static func runs(_ text: String) -> [Run] {
        parse(closingCutMarks(removingBlockMarks(text)), style: [])
    }

    private static func parse(_ text: String, style: Style) -> [Run] {
        let source = text as NSString
        var out: [Run] = []
        var position = 0
        for match in token.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let (group, added) = tokenStyles.first(where: { match.range(at: $0.group).location != NSNotFound })
            else { continue }
            if match.range.location > position {
                out.append(Run(text: source.substring(with: NSRange(location: position, length: match.range.location - position)), style: style))
            }
            let inner = source.substring(with: match.range(at: group))
            if added == .code {
                out.append(Run(text: inner.trimmingCharacters(in: .whitespaces), style: style.union(.code)))
            } else {
                out += parse(inner, style: style.union(added))
            }
            position = NSMaxRange(match.range)
        }
        if position < source.length {
            out.append(Run(text: source.substring(from: position), style: style))
        }
        return out
    }

    /// Line breaks are already gone, so only marks that are clear without them are removed.
    private static func removingBlockMarks(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"^\s*(?:(?:#{1,6}|>|[-*+])\s+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\s)#{2,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\|(?:\s*:?-{3,}:?\s*\|)+\s*"#, with: "", options: .regularExpression)
    }

    /// Axon cuts long previews, which can leave the last mark open.
    private static func closingCutMarks(_ text: String) -> String {
        let ellipsis = text.hasSuffix("…")
        guard ellipsis || text.count >= 100 else { return text }
        var body = (ellipsis ? String(text.dropLast()) : text)
            .replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)\s]*$"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for mark in ["`", "**"] where (body.components(separatedBy: mark).count - 1) % 2 == 1 {
            body = body.hasSuffix(mark) ? String(body.dropLast(mark.count)) : body + mark
            break
        }
        return ellipsis ? body + "…" : body
    }
}

public struct HostSnapshot: Sendable, Equatable {
    public var host: HostConfig
    public var online: Bool
    public var error: String
    public var items: [AgentItem]

    public init(
        host: HostConfig,
        online: Bool,
        error: String = "",
        items: [AgentItem] = []
    ) {
        self.host = host
        self.online = online
        self.error = error
        self.items = items
    }
}

public enum BackendFilter: String, Sendable, Equatable, Hashable, CaseIterable {
    case all
    case axon
    case tmux

    public func matches(_ item: AgentItem) -> Bool {
        switch self {
        case .all:
            true
        case .axon:
            item.isAxonBacked
        case .tmux:
            !item.isAxonBacked
        }
    }
}

public enum SidebarFilter: String, Sendable, Equatable, Hashable, CaseIterable {
    case all
    case shells
    /// What the user has to look at.
    case todo
    case working
    case attention
    case waiting
    case unread
    case running

    public func matches(_ state: AgentState, unreadDone: Bool = false) -> Bool {
        switch self {
        case .all, .shells:
            true
        case .todo:
            state == .waiting || state == .done || unreadDone
        case .attention:
            state == .waiting || state == .done || (state == .idle && unreadDone)
        case .waiting:
            state == .waiting
        case .unread:
            state == .done || (state == .idle && unreadDone)
        case .working, .running:
            state == .running
        }
    }

    public func matches(_ item: AgentItem) -> Bool {
        switch self {
        case .shells:
            !item.provider.isAgent
        case .todo, .working, .attention, .unread, .running:
            // The result of a headless one goes to the agent that started it. The user finds it below that one.
            !item.isWorker && matches(item.state, unreadDone: item.unreadDone)
        default:
            matches(item.state, unreadDone: item.unreadDone)
        }
    }
}

public enum GroupingMode: String, Sendable, Equatable, Hashable, CaseIterable {
    case byHost = "host"
    case byStatus = "status"
}
