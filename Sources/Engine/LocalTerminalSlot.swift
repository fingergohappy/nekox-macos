import AppKit
import Foundation
import GhosttyTerminal

@MainActor
public final class LocalTerminalSlot: NSObject, TerminalBackendProtocol, SurfaceSlotHandle {
    public let id: UUID
    public let kind: TerminalBackendKind = .localNative
    public private(set) var title: String
    public private(set) var workingDirectory: String?
    public let terminalView: TerminalView
    public var nsView: NSView? { terminalView }
    public var isLoading: Bool { false }
    public private(set) var lastViewportSize: (columns: Int, rows: Int) = (0, 0)

    public var onTitleChange: ((String) -> Void)?
    public var onWorkingDirectoryChange: ((String) -> Void)?
    public var onFocusChange: ((Bool) -> Void)?
    public var onExit: ((Int32) -> Void)?
    public var onLoadingChange: ((Bool) -> Void)?
    public var onHoverLinkChange: ((String?) -> Void)?

    private let controller: TerminalController
    private let launchConfig: PTYProcess.LaunchConfig
    private var ptyProcess: PTYProcess?
    private var session: InMemoryTerminalSession?
    private var didStart = false
    private var didTerminate = false

    public var isRunning: Bool {
        ptyProcess?.isRunning ?? false
    }

    public init(
        id: UUID = UUID(),
        controller: TerminalController,
        launchConfig: PTYProcess.LaunchConfig = .init(),
        initialTitle: String = "zsh"
    ) {
        self.id = id
        self.controller = controller
        self.launchConfig = launchConfig
        self.title = initialTitle
        self.workingDirectory = launchConfig.workingDirectory
        self.terminalView = TerminalView(frame: .zero)
        super.init()

        terminalView.delegate = self
        terminalView.controller = controller
        terminalView.setAccessibilityIdentifier("nekox.terminal.\(id.uuidString)")
        terminalView.setAccessibilityLabel("Local Terminal")
    }

    public func start() throws {
        guard !didStart, !didTerminate else { return }
        didStart = true

        final class ProcessBox: @unchecked Sendable {
            private let lock = NSLock()
            private weak var process: PTYProcess?

            func set(_ process: PTYProcess?) {
                lock.withLock { self.process = process }
            }

            func get() -> PTYProcess? {
                lock.withLock { process }
            }
        }

        let processBox = ProcessBox()

        let memorySession = InMemoryTerminalSession(
            write: { data in
                processBox.get()?.write(data)
            },
            resize: { [weak self] viewport in
                let cols = Int(viewport.columns)
                let rows = Int(viewport.rows)
                if cols >= 2 && rows >= 2 {
                    Task { @MainActor [weak self] in
                        self?.lastViewportSize = (cols, rows)
                    }
                }
                let widthPx = UInt16(min(viewport.widthPixels, UInt32(UInt16.max)))
                let heightPx = UInt16(min(viewport.heightPixels, UInt32(UInt16.max)))
                processBox.get()?.resize(
                    columns: viewport.columns,
                    rows: viewport.rows,
                    widthPixels: widthPx,
                    heightPixels: heightPx
                )
            }
        )

        let process = PTYProcess(
            config: launchConfig,
            onOutput: { data in
                memorySession.receive(data)
            },
            onExit: { [weak self] exitCode, runtimeMs in
                let safeExit = exitCode >= 0 ? UInt32(exitCode) : 1
                memorySession.finish(exitCode: safeExit, runtimeMilliseconds: runtimeMs)
                Task { @MainActor [weak self] in
                    guard let self, !self.didTerminate else { return }
                    self.onExit?(exitCode)
                }
            }
        )
        processBox.set(process)
        self.session = memorySession
        self.ptyProcess = process

        terminalView.configuration = TerminalSurfaceOptions(
            backend: .inMemory(memorySession),
            workingDirectory: launchConfig.workingDirectory,
            context: .split
        )

        try process.start()
        terminalView.fitToSize()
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

    public func sendInput(_ data: Data) {
        ptyProcess?.write(data)
    }

    public func terminate() {
        guard !didTerminate else { return }
        didTerminate = true
        terminalView.setSurfaceVisible(false)
        ptyProcess?.terminate()
        ptyProcess = nil
    }
}

// MARK: - TerminalSurfaceViewDelegate

extension LocalTerminalSlot:
    TerminalSurfaceTitleDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceFocusDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceOpenURLDelegate,
    TerminalSurfaceHoverLinkDelegate
{
    public func terminalDidChangeTitle(_ newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != title else { return }
        title = trimmed
        onTitleChange?(trimmed)
    }

    public func terminalDidChangeWorkingDirectory(_ path: String) {
        guard path != workingDirectory else { return }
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
        NekoxURLOpener.openIfSupported(url, allowLocalFileReveal: true)
    }

    public func terminalDidUpdateHoverLink(_ url: String?) {
        onHoverLinkChange?(url)
    }
}

public enum NekoxURLOpener {
    public static func isAllowedExternalURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased()
        else { return false }
        return ["http", "https", "mailto"].contains(scheme)
    }

    @MainActor
    public static func openIfSupported(_ rawURL: String, allowLocalFileReveal: Bool = false) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased()
        else { return }
        if ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
        } else if allowLocalFileReveal && scheme == "file" {
            // Reveal in Finder instead of launching potentially executable files/scripts.
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
