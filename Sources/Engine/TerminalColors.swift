import AppKit
import GhosttyKit
import GhosttyTerminal

/// Gives a single terminal other colours than the rest. The text, the history and the place in it stay.
///
/// The package only changes all terminals of a controller together. Ghostty itself can do it for one, and for that it needs the
/// surface, which the package keeps to itself.
@MainActor
enum TerminalColors {
    /// Nil when the terminal has ended, and also if the package names it differently one day. A test looks after that.
    static func surface(of surface: TerminalSurface) -> ghostty_surface_t? {
        Mirror(reflecting: surface).children.first { $0.label == "surface" }?.value as? ghostty_surface_t
    }

    /// Ghostty tells programs "dark" (mode 2031) only if the config has one theme for light and another for dark. These two set
    /// nothing that the lines after them do not set again. The system can delete them while Nekox runs, so they are looked for each time.
    private static func themes() -> (light: URL, dark: URL)? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "nekox-themes-\(ProcessInfo.processInfo.processIdentifier)")
        let (light, dark) = (folder.appending(path: "light"), folder.appending(path: "dark"))
        do {
            for (file, color) in [(light, "ffffff"), (dark, "000000")] where !FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("background = \(color)\n".utf8).write(to: file)
            }
        } catch { return nil }
        return (light, dark)
    }

    /// Only while a tab has its own theme. Its terminal tells the controller light or dark then, which is not for all the others.
    @MainActor private static let forAll = NSMapTable<TerminalController, NSNumber>.weakToStrongObjects()

    @MainActor
    static func setIsDark(_ isDark: Bool?, for controller: TerminalController) {
        if let isDark { forAll.setObject(isDark as NSNumber, forKey: controller) } else { forAll.removeObject(forKey: controller) }
    }

    /// Of the terminals without colours of their own.
    @MainActor
    static func isDark(_ controller: TerminalController) -> Bool { forAll.object(forKey: controller)?.boolValue ?? (controller.effectiveColorScheme == .dark) }

    /// `base` is the config of all terminals. Returns whether the terminal has the colours now.
    @discardableResult
    static func set(_ palette: NekoxThemePalette, over base: String, on terminal: TerminalSurface) -> Bool {
        guard let surface = surface(of: terminal), let themes = themes(), let config = ghostty_config_new() else { return false }
        defer { ghostty_config_free(config) }
        let file = FileManager.default.temporaryDirectory.appending(path: "nekox-colors-\(UUID().uuidString).conf")
        defer { try? FileManager.default.removeItem(at: file) }
        // What comes later counts.
        let lines = [base, "theme = light:\(themes.light.path),dark:\(themes.dark.path)", palette.toGhosttyTerminalConfiguration().rendered]
        guard (try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)) != nil else { return false }
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        guard ghostty_config_diagnostics_count(config) == 0 else { return false }
        // The config is read for light or dark, so the surface has to know first which one it is.
        ghostty_surface_set_color_scheme(surface, palette.isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
        ghostty_surface_update_config(surface, config)
        return true
    }
}
