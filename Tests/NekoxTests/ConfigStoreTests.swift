import Foundation
@testable import Nekox
import XCTest

final class ConfigStoreTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-config-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testMissingConfigReturnsNativeDefaults() throws {
        let tempDir = try makeTempDir()
        let missingURL = tempDir.appendingPathComponent("missing.toml")
        let cfg = try ConfigStore.load(from: missingURL, hostname: "studio.local")

        XCTAssertEqual(cfg.hosts.count, 1)
        XCTAssertEqual(cfg.hosts[0].id, "local")
        XCTAssertEqual(cfg.hosts[0].label, "studio")
        XCTAssertTrue(cfg.hosts[0].local)
        XCTAssertEqual(cfg.pollIntervalMs, NekoxConfig.defaultPollIntervalMs)
        XCTAssertEqual(cfg.sidebarBias, NekoxConfig.defaultSidebarBias)
        XCTAssertEqual(cfg.followDebounceMs, NekoxConfig.defaultFollowDebounceMs)
        XCTAssertEqual(cfg.sshControlDir, NekoxConfig.defaultSSHControlDir)
        XCTAssertEqual(cfg.theme, NekoxConfig.defaultTheme)
        // Native client defaults to showing bare shells alongside agents.
        XCTAssertTrue(cfg.showBareShells)
    }

    func testExplicitShowBareShellsFalseIsRespected() throws {
        let toml = """
        poll_interval_ms = 1200
        show_bare_shells = false
        """
        let cfg = try ConfigStore.parse(tomlString: toml, hostname: "mac")
        XCTAssertFalse(cfg.showBareShells)
        XCTAssertEqual(cfg.pollIntervalMs, 1200)
    }

    func testOmittedShowBareShellsDefaultsTrue() throws {
        let toml = """
        poll_interval_ms = 1200
        sidebar_bias = 30
        """
        let cfg = try ConfigStore.parse(tomlString: toml, hostname: "mac")
        XCTAssertTrue(cfg.showBareShells)
        XCTAssertEqual(cfg.sidebarBias, 30)
    }

    func testClampBoundsAndMultiHostParsing() throws {
        let toml = """
        poll_interval_ms = 100
        sidebar_bias = 90
        follow_debounce_ms = 9999
        ssh_control_dir = "/tmp/custom-ctl"
        disable_notifications = true
        siligod_url = "http://127.0.0.1:8787"
        siligod_token = "tok_example"
        theme = "tokyo-night"

        [theme_custom]
        "bg.terminal" = "#101218"
        "state.waiting" = "#FF9900"

        [[hosts]]
        id = "local"
        label = "mini"
        local = true

        [[hosts]]
        id = "linux"
        ssh = "linux-box"
        transport = "mosh"
        tmux_bin = "/usr/bin/tmux"
        siligo_machine_id = "mach-1"

        [[hosts]]
        ssh = "dev-laptop"
        """

        let cfg = try ConfigStore.parse(tomlString: toml, hostname: "fallback")
        XCTAssertEqual(cfg.pollIntervalMs, NekoxConfig.minPollIntervalMs)
        XCTAssertEqual(cfg.sidebarBias, NekoxConfig.maxSidebarBias)
        XCTAssertEqual(cfg.followDebounceMs, NekoxConfig.maxFollowDebounceMs)
        XCTAssertEqual(cfg.sshControlDir, "/tmp/custom-ctl")
        XCTAssertTrue(cfg.disableNotifications)
        XCTAssertEqual(cfg.siligodURL, "http://127.0.0.1:8787")
        XCTAssertEqual(cfg.siligodToken, "tok_example")
        XCTAssertEqual(cfg.theme, "tokyo-night")
        XCTAssertEqual(cfg.themeCustom["bg.terminal"], "#101218")
        XCTAssertEqual(cfg.themeCustom["state.waiting"], "#FF9900")
        XCTAssertTrue(cfg.showBareShells)

        XCTAssertEqual(cfg.hosts.count, 3)
        XCTAssertEqual(cfg.hosts[0].effectiveTransport, "ssh")
        XCTAssertEqual(cfg.hosts[0].effectiveLabel, "mini")
        XCTAssertEqual(cfg.hosts[0].effectiveTmuxBin, "tmux")

        XCTAssertEqual(cfg.hosts[1].effectiveTransport, "mosh")
        XCTAssertEqual(cfg.hosts[1].effectiveTmuxBin, "/usr/bin/tmux")
        XCTAssertEqual(cfg.hosts[1].effectiveLabel, "linux")
        XCTAssertEqual(cfg.hosts[1].siligoMachineID, "mach-1")

        XCTAssertEqual(cfg.hosts[2].id, "dev-laptop")
        XCTAssertEqual(cfg.hosts[2].effectiveLabel, "dev-laptop")
    }

    func testThemeTableSyntaxAndRoundTrip() throws {
        let toml = """
        show_bare_shells = false

        [theme]
        preset = "catppuccin-mocha"

        [theme.custom]
        "text.primary" = "#EEEEEE"

        [[hosts]]
        id = "local"
        local = true
        """
        let parsed = try ConfigStore.parse(tomlString: toml, hostname: "host")
        XCTAssertEqual(parsed.theme, "catppuccin-mocha")
        XCTAssertEqual(parsed.themeCustom["text.primary"], "#EEEEEE")
        XCTAssertFalse(parsed.showBareShells)

        let tempDir = try makeTempDir()
        let fileURL = tempDir.appendingPathComponent("nested/config.toml")
        try ConfigStore.save(parsed, to: fileURL, hostname: "host")
        let reloaded = try ConfigStore.load(from: fileURL, hostname: "host")
        XCTAssertEqual(reloaded, parsed)
    }

    func testDefaultConfigPathRespectsXDGConfigHome() {
        let env = ["XDG_CONFIG_HOME": "/tmp/custom-xdg"]
        let url = ConfigStore.defaultConfigPath(environment: env)
        XCTAssertEqual(url.path, "/tmp/custom-xdg/nekox/config.toml")
    }

    func testApplyHostsCSVAndLowerBounds() {
        var cfg = NekoxConfig(
            pollIntervalMs: 10,
            sidebarBias: 2,
            followDebounceMs: 5,
            sshControlDir: "   ",
            theme: ""
        )
        ConfigStore.applyHostsCSV("local, server-a , server-b", to: &cfg, hostname: "mac.local")
        XCTAssertEqual(cfg.pollIntervalMs, NekoxConfig.minPollIntervalMs)
        XCTAssertEqual(cfg.sidebarBias, NekoxConfig.minSidebarBias)
        XCTAssertEqual(cfg.followDebounceMs, NekoxConfig.minFollowDebounceMs)
        XCTAssertEqual(cfg.sshControlDir, NekoxConfig.defaultSSHControlDir)
        XCTAssertEqual(cfg.theme, NekoxConfig.defaultTheme)
        XCTAssertEqual(cfg.hosts.map(\.id), ["local", "server-a", "server-b"])
        XCTAssertTrue(cfg.hosts[0].local)
        XCTAssertEqual(cfg.hosts[0].label, "mac")
        XCTAssertEqual(cfg.hosts[1].ssh, "server-a")
    }

    func testInvalidTOMLThrows() {
        XCTAssertThrowsError(try ConfigStore.parse(tomlString: "poll_interval_ms = [unclosed"))
    }

    func testControlModeConfigDefaultsOverridesAndRoundTrip() throws {
        let toml = """
        [[hosts]]
        id = "default-host"
        ssh = "box-a"

        [[hosts]]
        id = "disabled-cc"
        ssh = "box-b"
        control_mode = false

        [[hosts]]
        id = "mosh-host"
        ssh = "box-c"
        transport = "mosh"
        control_mode = true

        [[hosts]]
        id = "explicit-on"
        ssh = "box-d"
        control_mode = true
        """
        let cfg = try ConfigStore.parse(tomlString: toml, hostname: "host")
        XCTAssertEqual(cfg.hosts.count, 4)

        XCTAssertNil(cfg.hosts[0].controlMode)
        XCTAssertTrue(cfg.hosts[0].effectiveControlMode)

        XCTAssertEqual(cfg.hosts[1].controlMode, false)
        XCTAssertFalse(cfg.hosts[1].effectiveControlMode)

        // Mosh always disables control mode even if control_mode = true.
        XCTAssertEqual(cfg.hosts[2].controlMode, true)
        XCTAssertFalse(cfg.hosts[2].effectiveControlMode)

        XCTAssertEqual(cfg.hosts[3].controlMode, true)
        XCTAssertTrue(cfg.hosts[3].effectiveControlMode)

        let serialized = ConfigStore.serialize(cfg, hostname: "host")
        XCTAssertTrue(serialized.contains("control_mode = false"))
        XCTAssertTrue(serialized.contains("control_mode = true"))

        let reparsed = try ConfigStore.parse(tomlString: serialized, hostname: "host")
        XCTAssertEqual(reparsed, cfg)
    }

    func testTerminalFocusGlowConfigRoundTripAndColorResolution() throws {
        let base = NekoxConfig.defaults(hostname: "mac")
        XCTAssertTrue(base.terminalFocusGlow)
        XCTAssertEqual(base.terminalFocusGlowColor, "phosphor-green")
        let baseTOML = ConfigStore.serialize(base, hostname: "mac")
        XCTAssertFalse(baseTOML.contains("terminal_focus_glow"))

        var custom = base
        custom.terminalFocusGlow = false
        custom.terminalFocusGlowColor = "amber"
        let customTOML = ConfigStore.serialize(custom, hostname: "mac")
        XCTAssertTrue(customTOML.contains("terminal_focus_glow = false"))
        XCTAssertTrue(customTOML.contains("terminal_focus_glow_color = \"amber\""))
        let reparsed = try ConfigStore.parse(tomlString: customTOML, hostname: "mac")
        XCTAssertFalse(reparsed.terminalFocusGlow)
        XCTAssertEqual(reparsed.terminalFocusGlowColor, "amber")

        var hexCfg = base
        hexCfg.terminalFocusGlowColor = "#00ff88"
        let hexTOML = ConfigStore.serialize(hexCfg, hostname: "mac")
        let reparsedHex = try ConfigStore.parse(tomlString: hexTOML, hostname: "mac")
        XCTAssertEqual(reparsedHex.terminalFocusGlowColor, "#00ff88")
        XCTAssertEqual(
            TerminalGlowPreset.resolveThemeColor(for: "#00ff88", palette: ThemePresets.githubLight).rawValue,
            "#00FF88"
        )
        XCTAssertEqual(
            TerminalGlowPreset.resolveThemeColor(for: "phosphor-green", palette: ThemePresets.githubLight).rawValue,
            "#10C469"
        )
        XCTAssertEqual(
            TerminalGlowPreset.resolveThemeColor(for: "phosphor-green", palette: ThemePresets.githubDark).rawValue,
            "#00FF85"
        )
    }

    func testCorruptedConfigRefusesOverwriteOnUpdateAndUpdateTheme() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-cfg-corrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("config.toml")
        let broken = "theme = \"nord\"\npoll_interval_ms = [broken\n"
        try Data(broken.utf8).write(to: url)

        var cfg = NekoxConfig.defaults(hostname: "mac")
        XCTAssertThrowsError(try ConfigStore.updateTheme("dracula", in: url, config: &cfg, hostname: "mac")) { error in
            guard case ConfigStoreError.blockedSaveDueToParseFailure = error else {
                XCTFail("expected blockedSaveDueToParseFailure, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(try ConfigStore.update(in: url, hostname: "mac") { $0.showBareShells = false }) { error in
            guard case ConfigStoreError.blockedSaveDueToParseFailure = error else {
                XCTFail("expected blockedSaveDueToParseFailure, got \(error)")
                return
            }
        }
        let after = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(after, broken, "corrupted config.toml must never be overwritten")
    }

    func testConfigUpdateReloadsDiskAndPreservesExternalEdits() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-cfg-reload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("config.toml")
        var initial = NekoxConfig.defaults(hostname: "mac")
        initial.pollIntervalMs = 2000
        try ConfigStore.save(initial, to: url, hostname: "mac")

        // Simulate an external editor adding a host and changing poll_interval_ms.
        var external = try ConfigStore.load(from: url, hostname: "mac")
        external.pollIntervalMs = 4200
        external.hosts.append(HostConfig(id: "extra", label: "extra", local: false, ssh: "extra.example"))
        try ConfigStore.save(external, to: url, hostname: "mac")

        // Updating another field must reload from disk and preserve external edits.
        let updated = try ConfigStore.update(in: url, hostname: "mac") { $0.showBareShells = false }
        XCTAssertFalse(updated.showBareShells)
        XCTAssertEqual(updated.pollIntervalMs, 4200)
        XCTAssertTrue(updated.hosts.contains(where: { $0.id == "extra" }))

        let reloaded = try ConfigStore.load(from: url, hostname: "mac")
        XCTAssertFalse(reloaded.showBareShells)
        XCTAssertEqual(reloaded.pollIntervalMs, 4200)
        XCTAssertTrue(reloaded.hosts.contains(where: { $0.id == "extra" }))
    }

    func testNormalizeDeduplicatesDuplicateHostIDs() {
        var cfg = NekoxConfig(hosts: [
            HostConfig(id: "box", label: "Box A"),
            HostConfig(id: "box", label: "Box B"),
            HostConfig(id: "box", label: "Box C"),
        ])
        cfg.normalize(hostname: "mac")
        XCTAssertEqual(cfg.hosts.map(\.id), ["box", "box-2", "box-3"])
    }

    func testConfigSaveUses0600ForNewFilesAndPreservesExistingMode() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-cfg-perm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("config.toml")
        try ConfigStore.save(.defaults(hostname: "mac"), to: url, hostname: "mac")
        let initialAttrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let initialMode = (initialAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(initialMode, 0o600, "new config.toml must be created with 0600 permissions")

        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        var updated = try ConfigStore.load(from: url, hostname: "mac")
        updated.showBareShells = false
        try ConfigStore.save(updated, to: url, hostname: "mac")
        let preservedAttrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let preservedMode = (preservedAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(preservedMode, 0o640, "existing config.toml permissions must be preserved on atomic rewrite")
    }
}
