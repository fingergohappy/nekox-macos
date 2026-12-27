import AppKit

/// Puts desktop control together, and keeps it as the config says: with the switch off there is no connection to Axon, no
/// shortcut and nothing on the screen.
@MainActor
final class DesktopCenter {
    let control: DesktopControl
    private let panels: DesktopPanels
    private let adapter: AxonDesktopAdapter
    private let stopKey: GlobalHotKey
    private var socket: AxonDesktopSocket?

    /// `settings` is the window of the settings while it shows the page for desktop control.
    init(theme: ThemeRegistry, settings: @escaping () -> NSWindow?) {
        let windows = DesktopNekoxWindows()
        let control = DesktopControl(parts: .init(
            system: DesktopMac(), windows: windows, elements: DesktopAccessibility(), screen: DesktopScreenshots(),
            input: DesktopEvents(), launcher: DesktopApps()
        ))
        let panels = DesktopPanels(control: control, theme: theme)
        let stopKey = GlobalHotKey(id: 2) { [weak control] in control?.stop() }
        panels.hasStopShortcut = { [weak stopKey] in stopKey?.isRegistered == true }
        windows.protectedWindows = { [weak panels] in [panels?.question, panels?.note, settings()].compactMap { $0 } }
        windows.outline = { [weak panels] in panels?.outline }
        adapter = AxonDesktopAdapter { [weak control] action, caller throws(DesktopError) in
            guard let control else { throw .cancelled }
            return try await control.perform(action, for: caller)
        }
        (self.control, self.panels, self.stopKey) = (control, panels, stopKey)
    }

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
