import Darwin
import Foundation
import TOMLKit

public enum ConfigStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidTOML(String)
    case invalidFieldType(key: String, expected: String)
    case blockedSaveDueToParseFailure(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidTOML(message):
            return "failed to parse config.toml: \(message)"
        case let .invalidFieldType(key, expected):
            return "invalid type for \"\(key)\": expected \(expected)"
        case let .blockedSaveDueToParseFailure(message):
            return "refusing to overwrite unparseable config.toml: \(message)"
        }
    }
}

public struct ConfigStore: Sendable {
    public init() {}

    public static func defaultConfigPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !xdg.isEmpty
        {
            return URL(fileURLWithPath: xdg)
                .appendingPathComponent("nekox", isDirectory: true)
                .appendingPathComponent("config.toml")
        }
        return homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("nekox", isDirectory: true)
            .appendingPathComponent("config.toml")
    }

    public static func load(
        from url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostname: String? = nil
    ) throws -> NekoxConfig {
        let targetURL = url ?? defaultConfigPath(environment: environment)
        let fm = FileManager.default
        guard fm.fileExists(atPath: targetURL.path) else {
            return try parse(tomlString: "", hostname: hostname)
        }
        let content = try String(contentsOf: targetURL, encoding: .utf8)
        return try parse(tomlString: content, hostname: hostname)
    }

    public static func parse(
        tomlString: String,
        hostname: String? = nil
    ) throws -> NekoxConfig {
        let table: TOMLTable
        do {
            table = try TOMLTable(string: tomlString)
        } catch {
            throw ConfigStoreError.invalidTOML(String(describing: error))
        }

        var config = NekoxConfig.defaults(hostname: hostname)

        if let pollInterval = try optionalInt(table, key: "poll_interval_ms") {
            config.pollIntervalMs = pollInterval
        }

        // Native client defaults show_bare_shells to true unless explicitly specified in TOML.
        if table.contains(key: "show_bare_shells") {
            guard let explicitShow = table["show_bare_shells"]?.bool else {
                throw ConfigStoreError.invalidFieldType(key: "show_bare_shells", expected: "bool")
            }
            config.showBareShells = explicitShow
        } else {
            config.showBareShells = true
        }

        if let sidebarBias = try optionalInt(table, key: "sidebar_bias") {
            config.sidebarBias = sidebarBias
        }
        if let followDebounceMs = try optionalInt(table, key: "follow_debounce_ms") {
            config.followDebounceMs = followDebounceMs
        }
        if let sshControlDir = try optionalString(table, key: "ssh_control_dir") {
            config.sshControlDir = sshControlDir
        }
        if let disableNotifications = try optionalBool(table, key: "disable_notifications") {
            config.disableNotifications = disableNotifications
        }
        if let muteMobilePush = try optionalBool(table, key: "mute_mobile_push_when_desktop_active") {
            config.muteMobilePushWhenDesktopActive = muteMobilePush
        }
        if let idleSec = try optionalInt(table, key: "desktop_idle_threshold_sec") {
            config.desktopIdleThresholdSec = idleSec
        }
        if let siligodURL = try optionalString(table, key: "siligod_url") {
            config.siligodURL = siligodURL
        }
        if let siligodToken = try optionalString(table, key: "siligod_token") {
            config.siligodToken = siligodToken
        }
        if let axonSocketPath = try optionalString(table, key: "axon_socket_path") {
            config.axonSocketPath = axonSocketPath
        } else if try (optionalString(table, key: "axon_url") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.implyAxonSocket()
        }
        if let axonURL = try optionalString(table, key: "axon_url") {
            config.axonURL = axonURL
        }
        if let axonToken = try optionalString(table, key: "axon_token") {
            config.axonToken = axonToken
        }
        if let axonDeviceID = try optionalString(table, key: "axon_device_id") {
            config.axonDeviceID = axonDeviceID
        }
        if let axonQuicAddr = try optionalString(table, key: "axon_quic_addr") {
            config.axonQuicAddr = axonQuicAddr
        }
        if let axonPreferQuic = try optionalBool(table, key: "axon_prefer_quic") {
            config.axonPreferQuic = axonPreferQuic
        }
        if let language = try optionalString(table, key: "language") {
            config.language = language
        }
        if let desktopControl = try optionalBool(table, key: "desktop_control") {
            config.desktopControl = desktopControl
        }
        if let checksForUpdates = try optionalBool(table, key: "check_for_updates") {
            config.checksForUpdates = checksForUpdates
        }
        if let markdownCommand = try optionalString(table, key: "markdown_command") {
            config.markdownCommand = markdownCommand
        }
        if let opensMarkdownWithCommand = try optionalBool(table, key: "open_markdown_with_command") {
            config.opensMarkdownWithCommand = opensMarkdownWithCommand
        }
        if let skin = try optionalString(table, key: "skin") {
            config.skin = skin
        }
        if let skinMotion = try optionalBool(table, key: "skin_motion") {
            config.skinMotion = skinMotion
        }
        if let cornerCharacter = try optionalBool(table, key: "corner_character") {
            config.cornerCharacter = cornerCharacter
        }
        if let glowEnabled = try optionalBool(table, key: "terminal_focus_glow") {
            config.terminalFocusGlow = glowEnabled
        }
        if let voice = try optionalBool(table, key: "voice") {
            config.voice = voice
        }
        if let glowColor = try optionalString(table, key: "terminal_focus_glow_color") {
            config.terminalFocusGlowColor = glowColor
        }

        // Support both `theme = "preset"` and `[theme]` table (`preset`/`name` + `[theme.custom]`),
        // as well as `[theme_custom]` alongside a top-level `theme` string.
        if table.contains(key: "theme"), let themeValue = table["theme"] {
            if let preset = themeValue.string {
                config.theme = preset
            } else if let themeTable = themeValue.table {
                if let preset = try optionalString(themeTable, key: "preset")
                    ?? optionalString(themeTable, key: "name")
                {
                    config.theme = preset
                }
                if themeTable.contains(key: "custom") {
                    guard let customTable = themeTable["custom"]?.table else {
                        throw ConfigStoreError.invalidFieldType(key: "theme.custom", expected: "table")
                    }
                    config.themeCustom = readStringMap(customTable)
                }
            } else {
                throw ConfigStoreError.invalidFieldType(key: "theme", expected: "string or table")
            }
        }
        if table.contains(key: "theme_custom") {
            guard let customTable = table["theme_custom"]?.table else {
                throw ConfigStoreError.invalidFieldType(key: "theme_custom", expected: "table")
            }
            for (k, v) in readStringMap(customTable) {
                config.themeCustom[k] = v
            }
        }

        if table.contains(key: "shortcuts") {
            guard let shortcutsTable = table["shortcuts"]?.table else {
                throw ConfigStoreError.invalidFieldType(key: "shortcuts", expected: "table")
            }
            config.shortcuts = readStringMap(shortcutsTable)
        }

        if table.contains(key: "agent_presets") {
            guard let presetsArray = table["agent_presets"]?.array else {
                throw ConfigStoreError.invalidFieldType(key: "agent_presets", expected: "array of tables")
            }
            var parsedPresets: [AgentPreset] = []
            parsedPresets.reserveCapacity(presetsArray.count)
            for (index, element) in presetsArray.enumerated() {
                guard let pTable = element.table else {
                    throw ConfigStoreError.invalidFieldType(key: "agent_presets[\(index)]", expected: "table")
                }
                let preset = AgentPreset(
                    id: try optionalString(pTable, key: "id") ?? "preset-\(index + 1)",
                    name: try optionalString(pTable, key: "name") ?? "",
                    command: try optionalString(pTable, key: "command") ?? "",
                    cwd: try optionalString(pTable, key: "cwd") ?? ""
                )
                parsedPresets.append(preset)
            }
            config.agentPresets = parsedPresets
        }

        if table.contains(key: "hosts") {
            guard let hostsArray = table["hosts"]?.array else {
                throw ConfigStoreError.invalidFieldType(key: "hosts", expected: "array of tables")
            }
            var parsedHosts: [HostConfig] = []
            parsedHosts.reserveCapacity(hostsArray.count)
            for (index, element) in hostsArray.enumerated() {
                guard let hostTable = element.table else {
                    throw ConfigStoreError.invalidFieldType(key: "hosts[\(index)]", expected: "table")
                }
                let host = HostConfig(
                    id: try optionalString(hostTable, key: "id") ?? "",
                    label: try optionalString(hostTable, key: "label") ?? "",
                    local: try optionalBool(hostTable, key: "local") ?? false,
                    ssh: try optionalString(hostTable, key: "ssh") ?? "",
                    transport: try optionalString(hostTable, key: "transport") ?? "",
                    tmuxBin: try optionalString(hostTable, key: "tmux_bin") ?? "",
                    siligoMachineID: try optionalString(hostTable, key: "siligo_machine_id") ?? "",
                    controlMode: try optionalBool(hostTable, key: "control_mode")
                )
                parsedHosts.append(host)
            }
            if !parsedHosts.isEmpty {
                config.hosts = parsedHosts
            }
        }

        config.normalize(hostname: hostname)
        return config
    }

    public static func serialize(_ config: NekoxConfig, hostname: String? = nil) -> String {
        var normalized = config
        normalized.normalize(hostname: hostname)

        var lines: [String] = [
            "# nekox configuration",
            "poll_interval_ms = \(normalized.pollIntervalMs)",
            "show_bare_shells = \(normalized.showBareShells ? "true" : "false")",
            "sidebar_bias = \(normalized.sidebarBias)",
            "follow_debounce_ms = \(normalized.followDebounceMs)",
            "ssh_control_dir = \(tomlQuote(normalized.sshControlDir))",
            "theme = \(tomlQuote(normalized.theme))",
        ]

        if normalized.disableNotifications {
            lines.append("disable_notifications = true")
        }
        if !normalized.muteMobilePushWhenDesktopActive {
            lines.append("mute_mobile_push_when_desktop_active = false")
        }
        if normalized.desktopIdleThresholdSec != NekoxConfig.defaultDesktopIdleThresholdSec {
            lines.append("desktop_idle_threshold_sec = \(normalized.desktopIdleThresholdSec)")
        }
        if !normalized.siligodURL.isEmpty {
            lines.append("siligod_url = \(tomlQuote(normalized.siligodURL))")
        }
        if !normalized.siligodToken.isEmpty {
            lines.append("siligod_token = \(tomlQuote(normalized.siligodToken))")
        }
        // Empty with no other address, it says that the user turned Axon off. Without the line it would be on again.
        if !normalized.isAxonSocketImplied, !normalized.axonSocketPath.isEmpty || normalized.axonURL.isEmpty {
            lines.append("axon_socket_path = \(tomlQuote(normalized.axonSocketPath))")
        }
        if !normalized.axonURL.isEmpty {
            lines.append("axon_url = \(tomlQuote(normalized.axonURL))")
        }
        if !normalized.axonToken.isEmpty {
            lines.append("axon_token = \(tomlQuote(normalized.axonToken))")
        }
        if !normalized.axonDeviceID.isEmpty {
            lines.append("axon_device_id = \(tomlQuote(normalized.axonDeviceID))")
        }
        if !normalized.axonQuicAddr.isEmpty {
            lines.append("axon_quic_addr = \(tomlQuote(normalized.axonQuicAddr))")
        }
        if !normalized.axonPreferQuic {
            lines.append("axon_prefer_quic = false")
        }
        if normalized.language != AppLanguage.system.rawValue {
            lines.append("language = \(tomlQuote(normalized.language))")
        }
        if normalized.desktopControl {
            lines.append("desktop_control = true")
        }
        if !normalized.checksForUpdates {
            lines.append("check_for_updates = false")
        }
        if !normalized.markdownCommand.isEmpty {
            lines.append("markdown_command = \(tomlQuote(normalized.markdownCommand))")
        }
        if normalized.opensMarkdownWithCommand {
            lines.append("open_markdown_with_command = true")
        }
        if !normalized.skin.isEmpty {
            lines.append("skin = \(tomlQuote(normalized.skin))")
        }
        if !normalized.skinMotion {
            lines.append("skin_motion = false")
        }
        if normalized.cornerCharacter {
            lines.append("corner_character = true")
        }
        if !normalized.terminalFocusGlow {
            lines.append("terminal_focus_glow = false")
        }
        if normalized.voice {
            lines.append("voice = true")
        }
        if normalized.terminalFocusGlowColor != NekoxConfig.defaultTerminalFocusGlowColor {
            lines.append("terminal_focus_glow_color = \(tomlQuote(normalized.terminalFocusGlowColor))")
        }

        if !normalized.themeCustom.isEmpty {
            lines.append("")
            lines.append("[theme_custom]")
            for key in normalized.themeCustom.keys.sorted() {
                if let value = normalized.themeCustom[key] {
                    lines.append("\(tomlKey(key)) = \(tomlQuote(value))")
                }
            }
        }

        if !normalized.shortcuts.isEmpty {
            lines.append("")
            lines.append("[shortcuts]")
            for key in normalized.shortcuts.keys.sorted() {
                if let value = normalized.shortcuts[key] {
                    lines.append("\(tomlKey(key)) = \(tomlQuote(value))")
                }
            }
        }

        for host in normalized.hosts {
            lines.append("")
            lines.append("[[hosts]]")
            lines.append("id = \(tomlQuote(host.id))")
            if !host.label.isEmpty {
                lines.append("label = \(tomlQuote(host.label))")
            }
            if host.local {
                lines.append("local = true")
            }
            if !host.ssh.isEmpty {
                lines.append("ssh = \(tomlQuote(host.ssh))")
            }
            if !host.transport.isEmpty {
                lines.append("transport = \(tomlQuote(host.transport))")
            }
            if !host.tmuxBin.isEmpty && host.tmuxBin != NekoxConfig.defaultTmuxBin {
                lines.append("tmux_bin = \(tomlQuote(host.tmuxBin))")
            }
            if !host.siligoMachineID.isEmpty {
                lines.append("siligo_machine_id = \(tomlQuote(host.siligoMachineID))")
            }
            if let controlMode = host.controlMode {
                lines.append("control_mode = \(controlMode ? "true" : "false")")
            }
        }

        for preset in normalized.agentPresets {
            lines.append("")
            lines.append("[[agent_presets]]")
            if !preset.id.isEmpty && !preset.id.hasPrefix("preset-") {
                lines.append("id = \(tomlQuote(preset.id))")
            }
            lines.append("name = \(tomlQuote(preset.name))")
            lines.append("command = \(tomlQuote(preset.command))")
            if !preset.cwd.isEmpty {
                lines.append("cwd = \(tomlQuote(preset.cwd))")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public static func save(
        _ config: NekoxConfig,
        to url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostname: String? = nil
    ) throws {
        let targetURL = url ?? defaultConfigPath(environment: environment)
        let dir = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = Data(serialize(config, hostname: hostname).utf8)
        try writeAtomicallyPreservingPermissions(data, to: targetURL)
    }

    private static func writeAtomicallyPreservingPermissions(_ data: Data, to targetURL: URL) throws {
        let path = targetURL.path
        var st = stat()
        let mode: mode_t = (stat(path, &st) == 0) ? (st.st_mode & 0o777) : 0o600
        let dirURL = targetURL.deletingLastPathComponent()
        let tmpURL = dirURL.appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)")
        let tmpPath = tmpURL.path
        let fd = open(tmpPath, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var succeeded = false
        defer {
            close(fd)
            if !succeeded {
                unlink(tmpPath)
            }
        }
        _ = fchmod(fd, mode)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                offset += written
            }
        }
        _ = fsync(fd)
        guard rename(tmpPath, path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        succeeded = true
    }

    /// Reloads the current `config.toml` from disk (refusing to overwrite an unparseable file),
    /// applies `mutate`, normalizes, and saves atomically so external edits are preserved.
    @discardableResult
    public static func update(
        in url: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostname: String? = nil,
        mutate: (inout NekoxConfig) -> Void
    ) throws -> NekoxConfig {
        let targetURL = url ?? defaultConfigPath(environment: environment)
        var diskConfig: NekoxConfig
        if FileManager.default.fileExists(atPath: targetURL.path) {
            do {
                diskConfig = try load(from: targetURL, environment: environment, hostname: hostname)
            } catch {
                throw ConfigStoreError.blockedSaveDueToParseFailure(error.localizedDescription)
            }
        } else {
            diskConfig = try parse(tomlString: "", hostname: hostname)
        }
        mutate(&diskConfig)
        diskConfig.normalize(hostname: hostname)
        try save(diskConfig, to: targetURL, environment: environment, hostname: hostname)
        return diskConfig
    }

    /// Atomically updates only the `theme` setting in `config.toml`, preserving comments,
    /// `[[hosts]]`, `[theme.custom]` / `[theme_custom]`, and all other user keys.
    public static func updateTheme(
        _ themeName: String,
        in url: URL? = nil,
        config: inout NekoxConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostname: String? = nil
    ) throws {
        let trimmed = themeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTheme = trimmed.isEmpty ? NekoxConfig.defaultTheme : trimmed

        let targetURL = url ?? defaultConfigPath(environment: environment)
        let fm = FileManager.default
        guard fm.fileExists(atPath: targetURL.path) else {
            config.theme = resolvedTheme
            try save(config, to: targetURL, environment: environment, hostname: hostname)
            return
        }

        let original = try String(contentsOf: targetURL, encoding: .utf8)
        do {
            _ = try parse(tomlString: original, hostname: hostname)
        } catch {
            throw ConfigStoreError.blockedSaveDueToParseFailure(error.localizedDescription)
        }

        let updated = rewriteThemeValue(in: original, newTheme: resolvedTheme)
        do {
            _ = try parse(tomlString: updated, hostname: hostname)
        } catch {
            throw ConfigStoreError.blockedSaveDueToParseFailure(error.localizedDescription)
        }

        config.theme = resolvedTheme
        let dir = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try writeAtomicallyPreservingPermissions(Data(updated.utf8), to: targetURL)
    }

    private static func rewriteThemeValue(in toml: String, newTheme: String) -> String {
        let hadTrailingNewline = toml.hasSuffix("\n")
        var lines = toml.components(separatedBy: "\n")
        if hadTrailingNewline && lines.last == "" {
            lines.removeLast()
        }

        let quoted = tomlQuote(newTheme)
        var currentSection: String?
        var firstTableIndex: Int?
        var themeTableHeaderIndex: Int?
        var replaced = false

        for idx in lines.indices {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if firstTableIndex == nil {
                    firstTableIndex = idx
                }
                if trimmed.hasPrefix("[["), trimmed.hasSuffix("]]") {
                    currentSection = String(trimmed.dropFirst(2).dropLast(2))
                        .trimmingCharacters(in: .whitespaces)
                } else if trimmed.hasSuffix("]") {
                    currentSection = String(trimmed.dropFirst().dropLast())
                        .trimmingCharacters(in: .whitespaces)
                    if currentSection == "theme" {
                        themeTableHeaderIndex = idx
                    }
                }
                continue
            }

            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            guard let eqIdx = lines[idx].firstIndex(of: "=") else { continue }
            let rawKey = String(lines[idx][..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let rhs = String(lines[idx][lines[idx].index(after: eqIdx)...])
            let commentSuffix = inlineCommentSuffix(in: rhs)

            if currentSection == nil && rawKey == "theme" {
                lines[idx] = "theme = \(quoted)\(commentSuffix)"
                replaced = true
                break
            }
            if currentSection == "theme" && (rawKey == "preset" || rawKey == "name") {
                lines[idx] = "\(rawKey) = \(quoted)\(commentSuffix)"
                replaced = true
                break
            }
        }

        if !replaced {
            if let themeIdx = themeTableHeaderIndex {
                lines.insert("preset = \(quoted)", at: themeIdx + 1)
            } else if let tableIdx = firstTableIndex {
                lines.insert("theme = \(quoted)", at: tableIdx)
            } else {
                lines.append("theme = \(quoted)")
            }
        }

        return lines.joined(separator: "\n") + (hadTrailingNewline || !lines.isEmpty ? "\n" : "")
    }

    private static func inlineCommentSuffix(in rhs: String) -> String {
        var inSingle = false
        var inDouble = false
        var escaped = false
        for idx in rhs.indices {
            let ch = rhs[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "#" && !inSingle && !inDouble {
                var start = idx
                while start > rhs.startIndex {
                    let prev = rhs.index(before: start)
                    if rhs[prev] == " " || rhs[prev] == "\t" {
                        start = prev
                    } else {
                        break
                    }
                }
                return String(rhs[start...])
            }
        }
        return ""
    }

    public static func defaultTOML(hostname: String? = nil) -> String {
        serialize(NekoxConfig.defaults(hostname: hostname), hostname: hostname)
    }

    public static func applyHostsCSV(
        _ csv: String,
        to config: inout NekoxConfig,
        hostname: String? = nil
    ) {
        let trimmed = csv.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let fallbackLabel = NekoxConfig.shortHostname(hostname)
        var parsed: [HostConfig] = []
        for rawPart in trimmed.split(separator: ",") {
            let token = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if token == "local" {
                parsed.append(HostConfig(
                    id: "local",
                    label: fallbackLabel,
                    local: true,
                    tmuxBin: NekoxConfig.defaultTmuxBin
                ))
            } else {
                parsed.append(HostConfig(
                    id: token,
                    label: token,
                    local: false,
                    ssh: token,
                    tmuxBin: NekoxConfig.defaultTmuxBin
                ))
            }
        }
        if !parsed.isEmpty {
            config.hosts = parsed
            config.normalize(hostname: hostname)
        }
    }

    // MARK: - TOML Helpers

    private static func optionalString(_ table: TOMLTable, key: String) throws -> String? {
        guard table.contains(key: key) else { return nil }
        guard let value = table[key]?.string else {
            throw ConfigStoreError.invalidFieldType(key: key, expected: "string")
        }
        return value
    }

    private static func optionalInt(_ table: TOMLTable, key: String) throws -> Int? {
        guard table.contains(key: key) else { return nil }
        guard let value = table[key]?.int else {
            throw ConfigStoreError.invalidFieldType(key: key, expected: "integer")
        }
        return value
    }

    private static func optionalBool(_ table: TOMLTable, key: String) throws -> Bool? {
        guard table.contains(key: key) else { return nil }
        guard let value = table[key]?.bool else {
            throw ConfigStoreError.invalidFieldType(key: key, expected: "bool")
        }
        return value
    }

    private static func readStringMap(_ table: TOMLTable) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in table {
            if let str = value.string {
                result[key] = str
            }
        }
        return result
    }

    private static func tomlKey(_ key: String) -> String {
        let isBare = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 65 && scalar.value <= 90) || // A-Z
            (scalar.value >= 97 && scalar.value <= 122) || // a-z
            (scalar.value >= 48 && scalar.value <= 57) || // 0-9
            scalar == "_" || scalar == "-"
        }
        return isBare ? key : tomlQuote(key)
    }

    private static func tomlQuote(_ value: String) -> String {
        var escaped = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case "\u{08}": escaped += "\\b"
            case "\u{0C}": escaped += "\\f"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    escaped += String(format: "\\u%04X", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        escaped += "\""
        return escaped
    }
}
