import AppKit
import Foundation
import GhosttyTerminal

@MainActor
public final class TmuxTerminalSlot: NSObject, TerminalBackendProtocol, TmuxSlotHandle {
    public let id: UUID
    public let kind: TerminalBackendKind = .remoteTmux
    public let deckID: String
    public private(set) var target: AgentItem
    public private(set) var title: String
    public private(set) var workingDirectory: String?
    public private(set) var isLoading: Bool = true
    public let terminalView: TerminalView
    public var nsView: NSView? { terminalView }

    public var onTitleChange: ((String) -> Void)?
    public var onWorkingDirectoryChange: ((String) -> Void)?
    public var onFocusChange: ((Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onLoadingChange: ((Bool) -> Void)?
    public var onHoverLinkChange: ((String?) -> Void)?
    private var scrollbar: TerminalScrollbar?

    private let controller: TerminalController
    private let controlDir: String
    private let scriptRunner: any ScriptRunning
    private let loadingFallbackSeconds: TimeInterval

    private final class AttachBox: @unchecked Sendable {
        private let lock = NSLock()
        private weak var process: PTYProcess?
        private var deliveredOutput = false
        private var active = true

        func set(_ process: PTYProcess?) {
            lock.withLock { self.process = process }
        }

        func get() -> PTYProcess? {
            lock.withLock { active ? process : nil }
        }

        func invalidate() {
            lock.withLock {
                active = false
                process = nil
            }
        }

        var isActive: Bool {
            lock.withLock { active }
        }

        func markFirstOutput() -> Bool {
            lock.withLock {
                guard active, !deliveredOutput else { return false }
                deliveredOutput = true
                return true
            }
        }
    }

    private var ptyProcess: PTYProcess?
    private var session: InMemoryTerminalSession?
    private var activeAttachBox: AttachBox?
    private var attachmentGeneration: UInt64 = 0
    private var loadingFallbackTask: Task<Void, Never>?
    private var didStart = false
    private var didTerminate = false
    private var lastRenderedSession: String?

    public var isRunning: Bool {
        ptyProcess?.isRunning ?? false
    }

    public var hostConfig: HostConfig {
        let pane = target.pane
        return HostConfig(
            id: pane.hostID,
            label: pane.hostLabel,
            local: pane.local,
            ssh: pane.ssh,
            transport: pane.transport,
            tmuxBin: pane.tmuxBin
        )
    }

    public init(
        id: UUID = UUID(),
        deckID: String? = nil,
        target: AgentItem,
        controller: TerminalController,
        terminalView: TerminalView? = nil,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        scriptRunner: any ScriptRunning = ShellRunner(),
        loadingFallbackSeconds: TimeInterval = 1.2
    ) {
        self.id = id
        self.deckID = deckID ?? "t_\(id.uuidString.prefix(8).lowercased())"
        self.target = target
        self.title = target.displayName.isEmpty ? target.pane.windowName : target.displayName
        self.workingDirectory = target.pane.cwd.isEmpty ? nil : target.pane.cwd
        self.controller = controller
        self.controlDir = controlDir
        self.scriptRunner = scriptRunner
        self.loadingFallbackSeconds = max(0.05, loadingFallbackSeconds)
        self.terminalView = terminalView ?? TerminalView(frame: .zero)
        super.init()

        self.terminalView.delegate = self
        self.terminalView.controller = controller
        self.terminalView.setAccessibilityIdentifier("nekox.tmux.\(id.uuidString)")
        self.terminalView.setAccessibilityLabel("Tmux Terminal \(self.title)")
    }

    public func start() throws {
        guard !didStart, !didTerminate else { return }
        didStart = true
        try startAttachment(for: target)
    }

    public func switchTarget(to item: AgentItem) async {
        guard !didTerminate else { return }
        let oldPane = target.pane
        guard oldPane.hostID == item.pane.hostID else { return }

        updateMetadata(from: item)

        let samePane = (oldPane.paneID == item.pane.paneID && oldPane.session == item.pane.session)
        if samePane && isRunning {
            return
        }

        if !didStart || !isRunning {
            await reattachToCurrentTarget()
            return
        }

        let script: String
        if oldPane.session == item.pane.session {
            script = DiscoveryScripts.buildSameSessionSelectScript(deckID: deckID, target: item.pane)
        } else {
            script = DiscoveryScripts.buildSwitchClientScript(
                deckID: deckID,
                oldTarget: oldPane,
                newTarget: item.pane
            )
        }

        let host = hostConfig
        do {
            _ = try await scriptRunner.runScript(
                host: host,
                controlDir: controlDir,
                script: script,
                timeout: 3.0
            )
            lastRenderedSession = item.pane.session
        } catch {
            guard !didTerminate else { return }
            await reattachToCurrentTarget()
        }
    }

    public func updateMetadata(from item: AgentItem) {
        let newTitle = item.displayName.isEmpty ? item.pane.windowName : item.displayName
        target = item
        if !newTitle.isEmpty && newTitle != title {
            title = newTitle
            terminalView.setAccessibilityLabel("Tmux Terminal \(newTitle)")
            onTitleChange?(newTitle)
        }
        let nextCwd = item.pane.cwd.isEmpty ? nil : item.pane.cwd
        if nextCwd != workingDirectory {
            workingDirectory = nextCwd
            if let nextCwd {
                onWorkingDirectoryChange?(nextCwd)
            }
        }
    }

    public func setVisible(_ visible: Bool) {
        terminalView.setSurfaceVisible(visible)
        if visible {
            terminalView.fitToSize()
        }
    }

    public func fitToSize() {
        terminalView.fitToSize()
    }

    public func focus(in window: NSWindow?) {
        guard let window else { return }
        terminalView.fitToSize()
        if !terminalView.acquireProgrammaticFocus() {
            window.makeFirstResponder(terminalView)
        }
    }

    public func scrollPage(up: Bool) {
        TerminalPaging.scroll(
            terminalView,
            up: up,
            scrollbar: scrollbar,
            foreground: target.provider.isAgent ? target.provider.rawValue : target.pane.fgCommand
        )
    }

    public func sendInput(_ data: Data) {
        ptyProcess?.write(data)
    }

    public func terminate() {
        guard !didTerminate else { return }
        didTerminate = true
        attachmentGeneration &+= 1
        activeAttachBox?.invalidate()
        activeAttachBox = nil
        loadingFallbackTask?.cancel()
        loadingFallbackTask = nil
        terminalView.setSurfaceVisible(false)

        let paneSnapshot = target.pane
        let hostSnapshot = hostConfig
        let deckSnapshot = deckID
        let controlDirSnapshot = controlDir
        let runnerSnapshot = scriptRunner

        ptyProcess?.terminate()
        ptyProcess = nil
        session = nil

        // Ensure remote grouped viewer and any mosh-server exit cleanly without blocking teardown.
        Task.detached(priority: .utility) {
            let detachScript = DiscoveryScripts.buildDetachViewScript(
                deckID: deckSnapshot,
                target: paneSnapshot
            )
            _ = try? await runnerSnapshot.runScript(
                host: hostSnapshot,
                controlDir: controlDirSnapshot,
                script: detachScript,
                timeout: 2.0
            )
        }
    }

    // MARK: - Private Helpers

    private func startAttachment(for item: AgentItem) throws {
        attachmentGeneration &+= 1
        let gen = attachmentGeneration
        activeAttachBox?.invalidate()
        setLoading(true)
        loadingFallbackTask?.cancel()

        let box = AttachBox()
        activeAttachBox = box
        let remoteCommand = DiscoveryScripts.buildAttachCommand(deckID: deckID, target: item.pane)
        let invocation = ShellRunner.buildAttachInvocation(
            host: hostConfig,
            controlDir: controlDir,
            remoteCommand: remoteCommand
        )
        let launchConfig = PTYProcess.LaunchConfig(
            executable: invocation.executable,
            arguments: invocation.arguments,
            environment: invocation.environment,
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path
        )

        let memorySession = InMemoryTerminalSession(
            write: { data in
                box.get()?.write(data)
            },
            resize: { viewport in
                let widthPx = UInt16(min(viewport.widthPixels, UInt32(UInt16.max)))
                let heightPx = UInt16(min(viewport.heightPixels, UInt32(UInt16.max)))
                box.get()?.resize(
                    columns: viewport.columns,
                    rows: viewport.rows,
                    widthPixels: widthPx,
                    heightPixels: heightPx
                )
            }
        )

        let process = PTYProcess(
            config: launchConfig,
            onOutput: { [weak self] data in
                guard box.isActive else { return }
                memorySession.receive(data)
                if !data.isEmpty, box.markFirstOutput() {
                    Task { @MainActor [weak self] in
                        guard let self, !self.didTerminate, self.attachmentGeneration == gen else { return }
                        self.markLoaded()
                    }
                }
            },
            onExit: { [weak self] exitCode, runtimeMs in
                guard box.isActive else { return }
                let safeExit = exitCode >= 0 ? UInt32(exitCode) : 1
                memorySession.finish(exitCode: safeExit, runtimeMilliseconds: runtimeMs)
                Task { @MainActor [weak self] in
                    guard let self, !self.didTerminate, self.attachmentGeneration == gen else { return }
                    self.markLoaded()
                    self.onExit?(exitCode)
                }
            }
        )

        box.set(process)
        self.session = memorySession
        self.ptyProcess = process
        self.lastRenderedSession = item.pane.session

        terminalView.configuration = TerminalSurfaceOptions(
            backend: .inMemory(memorySession),
            workingDirectory: nil,
            context: .split
        )

        let fallbackDelay = loadingFallbackSeconds
        loadingFallbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int(fallbackDelay * 1000)))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, !self.didTerminate else { return }
            self.markLoaded()
        }

        try process.start()
        terminalView.fitToSize()
    }

    private func reattachToCurrentTarget() async {
        guard !didTerminate else { return }
        attachmentGeneration &+= 1
        activeAttachBox?.invalidate()
        activeAttachBox = nil
        let previousSessionName = lastRenderedSession
        let previousPane = target.pane

        ptyProcess?.terminate()
        ptyProcess = nil
        session = nil

        if let previousSessionName, previousSessionName != previousPane.session {
            var oldPane = previousPane
            oldPane.session = previousSessionName
            let detachScript = DiscoveryScripts.buildDetachViewScript(deckID: deckID, target: oldPane)
            _ = try? await scriptRunner.runScript(
                host: hostConfig,
                controlDir: controlDir,
                script: detachScript,
                timeout: 1.5
            )
        }

        guard !didTerminate else { return }
        didStart = true
        do {
            try startAttachment(for: target)
        } catch {
            markLoaded()
            NSLog("Nekox failed to attach tmux slot (%@): %@", target.key, String(describing: error))
        }
    }

    private func setLoading(_ loading: Bool) {
        guard isLoading != loading else { return }
        isLoading = loading
        onLoadingChange?(loading)
    }

    private func markLoaded() {
        loadingFallbackTask?.cancel()
        loadingFallbackTask = nil
        setLoading(false)
    }
}

// MARK: - TerminalSurfaceViewDelegate

extension TmuxTerminalSlot:
    TerminalSurfaceTitleDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceFocusDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceOpenURLDelegate,
    TerminalSurfaceHoverLinkDelegate,
    TerminalSurfaceScrollbarDelegate,
    TerminalSurfaceClipboardConfirmationDelegate
{
    public func terminalDidChangeTitle(_ newTitle: String) {
        // Keep tmux/custom sidebar name authoritative when non-empty; only backfill empty titles.
        guard title.isEmpty else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        title = trimmed
        onTitleChange?(trimmed)
    }

    public func terminalDidChangeWorkingDirectory(_ path: String) {
        guard !path.isEmpty, path != workingDirectory else { return }
        workingDirectory = path
        onWorkingDirectoryChange?(path)
    }

    public func terminalDidChangeFocus(_ focused: Bool) {
        onFocusChange?(focused)
    }

    public func terminalDidClose(processAlive _: Bool) {
        guard !didTerminate else { return }
        onExit?(0)
    }

    public func terminalDidRequestOpenURL(_ url: String, kind _: TerminalOpenURLKind) {
        NekoxURLOpener.openIfSupported(url)
    }

    public func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar) {
        self.scrollbar = scrollbar
    }

    public func terminalDidUpdateHoverLink(_ url: String?) {
        onHoverLinkChange?(url)
    }

    public func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        NekoxClipboardConfirmation.handle(request, in: terminalView.window)
    }
}
