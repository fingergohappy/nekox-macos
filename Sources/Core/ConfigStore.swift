import Foundation
import TOMLKit

public enum ConfigStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidTOML(String)
    case invalidFieldType(key: String, expected: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidTOML(message):
            return "failed to parse config.toml: \(message)"
        case let .invalidFieldType(key, expected):
            return "invalid type for \"\(key)\": expected \(expected)"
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
            var defaults = NekoxConfig.defaults(hostname: hostname)
            defaults.normalize(hostname: hostname)
            return defaults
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
        if let siligodURL = try optionalString(table, key: "siligod_url") {
            config.siligodURL = siligodURL
        }
        if let siligodToken = try optionalString(table, key: "siligod_token") {
            config.siligodToken = siligodToken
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
        if !normalized.siligodURL.isEmpty {
            lines.append("siligod_url = \(tomlQuote(normalized.siligodURL))")
        }
        if !normalized.siligodToken.isEmpty {
            lines.append("siligod_token = \(tomlQuote(normalized.siligodToken))")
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
        try data.write(to: targetURL, options: .atomic)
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
