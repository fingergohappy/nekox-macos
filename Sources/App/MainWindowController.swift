import AppKit
import Foundation
import GhosttyTerminal

@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
    public let terminalController: TerminalController
    public let themeRegistry: ThemeRegistry
    public let stageViewController: StageViewController
    public let focusRouter: FocusRouter
    public var onAppearanceModeDidChange: ((ThemeAppearanceMode) -> Void)?

    private var appearanceObservation: NSKeyValueObservation?

    public init() {
        let registry = ThemeRegistry(mode: .auto)
        let controller = TerminalController(
            configuration: ThemePresets.baseGhosttyConfiguration,
            theme: registry.terminalTheme
        )
        registry.apply(to: controller)

        let stage = StageViewController(controller: controller, themeRegistry: registry)

        let defaultSize = NSSize(width: 1340, height: 822)
        let minSize = NSSize(width: 720, height: 480)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Nekox"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.isOpaque = true
        window.backgroundColor = registry.activePalette.bgTerminal.nsColor
        window.contentMinSize = minSize
        window.contentViewController = stage
        window.setContentSize(defaultSize)
        window.center()

        var routerRef: FocusRouter?
        let router = FocusRouter { [weak stage] action in
            guard let stage else { return }
            switch action {
            case .newLocalTab:
                stage.newLocalTab()
            case .closeCurrentPaneOrTab:
                stage.closeFocusedPaneOrTab()
            case .previousTab:
                stage.selectPreviousTab()
            case .nextTab:
                stage.selectNextTab()
            case let .selectTab(index):
                stage.selectTab(at: index)
            case .splitHorizontal:
                stage.splitFocused(axis: .horizontal)
            case .splitVertical:
                stage.splitFocused(axis: .vertical)
            case .quitApp:
                NSApp.terminate(nil)
            }
        }
        routerRef = router

        self.terminalController = controller
        self.themeRegistry = registry
        self.stageViewController = stage
        self.focusRouter = routerRef!

        super.init(window: window)
        window.delegate = self

        stage.onCycleAppearance = { [weak self] in
            self?.cycleAppearanceMode()
        }

        observeEffectiveAppearance(on: window)
        applyAppearanceMode(registry.mode)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showMainWindow() {
        showWindow(nil)
        stageViewController.ensureInitialTab()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        focusRouter.start()
    }

    public func applyAppearanceMode(_ mode: ThemeAppearanceMode) {
        themeRegistry.setMode(mode, applyingTo: terminalController)
        window?.appearance = themeRegistry.preferredNSAppearance
        window?.backgroundColor = themeRegistry.activePalette.bgTerminal.nsColor
        // Re-sync after setting window.appearance so AppTerminalView's
        // viewDidChangeEffectiveAppearance does not lag behind.
        terminalController.setTheme(themeRegistry.terminalTheme)
        terminalController.setColorScheme(themeRegistry.effectiveColorScheme)
        stageViewController.applyTheme()
        onAppearanceModeDidChange?(mode)
    }

    public func cycleAppearanceMode() {
        let modes = ThemeAppearanceMode.allCases
        guard let idx = modes.firstIndex(of: themeRegistry.mode) else {
            applyAppearanceMode(.auto)
            return
        }
        applyAppearanceMode(modes[(idx + 1) % modes.count])
    }

    public func shutdown() {
        focusRouter.stop()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        stageViewController.terminateAll()
    }

    private func observeEffectiveAppearance(on window: NSWindow) {
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self, weak window] _, _ in
            Task { @MainActor [weak self, weak window] in
                guard let self, self.themeRegistry.mode == .auto else { return }
                let appearance = window?.effectiveAppearance ?? NSApp.effectiveAppearance
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                self.themeRegistry.updateSystemIsDark(isDark, applyingTo: self.terminalController)
                window?.backgroundColor = self.themeRegistry.activePalette.bgTerminal.nsColor
                self.stageViewController.applyTheme()
            }
        }
    }
}
