import AppKit

/// Puts desktop control together, and keeps it as the config says: with the switch off there is no connection to Axon, no
/// shortcut and nothing on the screen.
@MainActor
final class DesktopCenter {
    let control: DesktopControl
    let windows: DesktopNekoxWindows
    private let panels: DesktopPanels
    private let adapter: AxonDesktopAdapter
    private let stopKey: GlobalHotKey
    private var socket: AxonDesktopSocket?

    /// `protected` has the windows where the user tells Nekox what to run, and `secret` those that no agent may see either.
    /// `shortcuts` has the keys that Nekox takes from all apps to ask the user.
    init(
        theme: ThemeRegistry, protected: @escaping () -> [NSWindow], secret: @escaping () -> [NSWindow],
        shortcuts: @escaping () -> [KeyShortcut]
    ) {
        let windows = DesktopNekoxWindows()
        windows.shortcuts = shortcuts
        let control = DesktopControl(parts: .init(
            system: DesktopMac(), windows: windows, elements: DesktopAccessibility(), screen: DesktopScreenshots(),
            input: DesktopEvents(), launcher: DesktopApps()
        ))
        let panels = DesktopPanels(control: control, theme: theme)
        let stopKey = GlobalHotKey { [weak control] in control?.stop() }
        panels.hasStopShortcut = { [weak stopKey] in stopKey?.isRegistered == true }
        windows.protectedWindows = { [weak panels] in [panels?.question, panels?.note].compactMap { $0 } + protected() }
        windows.hiddenWindows = { [weak panels] in [panels?.question, panels?.note, panels?.outline].compactMap { $0 } + secret() }
        panels.onQuestion = { [weak windows, weak panels] in if let panels { windows?.appeared(panels.question) } }
        adapter = AxonDesktopAdapter { [weak control] action, caller, limit throws(DesktopError) in
            guard let control else { throw .cancelled }
            return try await control.perform(action, for: caller, within: limit)
        }
        (self.control, self.windows, self.panels, self.stopKey) = (control, windows, panels, stopKey)
    }

    /// One of the `secret` windows is there, or shows a secret from now on. A picture that is being taken is thrown away.
    func secretAppeared(in window: NSWindow) { windows.appeared(window) }

    func apply(_ config: NekoxConfig) {
        control.setEnabled(config.desktopControl)
        guard config.desktopControl else {
            stopKey.unregister()
            adapter.stop()
            socket = nil
            return
        }
        if !stopKey.isRegistered { _ = stopKey.register(DesktopControl.stopShortcut) }
        let socket = AxonDesktopSocket(config: config)
        // Every change of the settings gets here.
        guard socket != self.socket else { return }
        self.socket = socket
        adapter.start(socket)
    }

    func shutdown() {
        control.setEnabled(false)
        adapter.stop()
        stopKey.unregister()
        panels.close()
    }
}
