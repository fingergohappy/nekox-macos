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
    private var scrollbar: TerminalScrollbar?

    private let controller: TerminalController
    private let launchConfig: PTYProcess.LaunchConfig
    /// What Ghostty last said of the view. `lastViewportSize` follows once its parser and the program have it.
    private var reportedGrid: (columns: Int, rows: Int)?
    private var lastSync = 0
    private var ptyProcess: PTYProcess?
    private var session: InMemoryTerminalSession?
    /// Only for a new shell. Any other program, as a login to another computer, gets its keys at once.
    private let isNewShell: Bool
    private var typeAhead: TypeAhead?
    /// It ends, and so many characters were typed that it has not got.
    var onUnsentInput: ((Int) -> Void)?
    private var didStart = false
    private var didTerminate = false

    public var isRunning: Bool {
        ptyProcess?.isRunning ?? false
    }

    public init(
        id: UUID = UUID(),
        controller: TerminalController,
        launchConfig: PTYProcess.LaunchConfig = .init(),
        initialTitle: String = "zsh",
        isNewShell: Bool = false
    ) {
        self.id = id
        self.controller = controller
        self.launchConfig = launchConfig
        self.isNewShell = isNewShell
        self.title = initialTitle
        self.workingDirectory = launchConfig.workingDirectory
        self.terminalView = LinkTerminalView(frame: .zero)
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
        let typeAhead = isNewShell ? TypeAhead(ask: { [weak self] text, answer in
            DispatchQueue.main.async { self.map { NekoxClipboardConfirmation.ask(aboutPaste: text, into: $0.terminalView, answer) } }
        }, send: { data, done in
            processBox.get()?.write(data)
            done(.sent)
        }) : nil
        self.typeAhead = typeAhead
        (terminalView as? LinkTerminalView)?.holdsPaste = { typeAhead?.hold(paste: $0) == true }

        let memorySession = InMemoryTerminalSession(
            write: { data in
                if typeAhead?.hold(data) != true { processBox.get()?.write(data) }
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

        let output = TerminalOutput(memorySession)
        (terminalView as? LinkTerminalView)?.output = output

        let process = PTYProcess(
            config: launchConfig,
            onOutput: {
                output.receive($0)
                typeAhead?.saw($0)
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
        typeAhead?.paneIsOpen(true)
        terminalView.fitToSize()
    }

    public func setVisible(_ visible: Bool) {
        terminalView.setSurfaceVisible(visible)
        if visible {
            terminalView.fitToSize()
            typeAhead?.askAgain()
        }
    }

    public func fitToSize() {
        terminalView.fitToSize()
    }

    /// Calls back when the pane can be seen with its new size. A later call ends this one.
    public func syncViewportNowAndWait(onSettled: (@MainActor () -> Void)? = nil) {
        guard !didTerminate else {
            onSettled?()
            return
        }
        lastSync += 1
        let number = lastSync, end = ContinuousClock.now + Repaint.limit
        Task { @MainActor [weak self] in
            defer { onSettled?() }
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(16))
            guard !self.didTerminate else { return }
            self.terminalView.fitToSize()
            await Repaint.wait(until: end, in: self.terminalView, unless: { self.didTerminate || self.lastSync != number }) { self.isDrawn }
        }
    }

    /// Ghostty and the program have the size of the view.
    var isDrawn: Bool { reportedGrid.map { $0 == lastViewportSize } ?? false }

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
            foreground: ptyProcess?.foregroundCommand ?? ""
        )
    }

    public func sendInput(_ data: Data) {
        if typeAhead?.hold(data) == true { return }
        ptyProcess?.write(data)
    }

    public func terminate() {
        guard !didTerminate else { return }
        didTerminate = true
        if let unsent = typeAhead?.unsent, unsent > 0 { onUnsentInput?(unsent) }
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
    TerminalLinkDelegate,
    TerminalSurfaceScrollbarDelegate,
    TerminalSurfaceClipboardConfirmationDelegate,
    TerminalSurfaceGridResizeDelegate
{
    public func terminalDidResize(_ size: TerminalGridMetrics) {
        reportedGrid = (Int(size.columns), Int(size.rows))
    }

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

    public func linkAction(for link: String) -> (() -> Void)? {
        NekoxURLOpener.action(for: link, allowLocalFileReveal: true)
    }

    public func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar) {
        self.scrollbar = scrollbar
    }

    public func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        NekoxClipboardConfirmation.handle(request, for: terminalView)
    }
}

@MainActor
public enum NekoxClipboardConfirmation {
    public struct PastePrompt: Sendable, Equatable {
        public let title: String
        public let message: String
        public let preview: String
        public let pasteButtonTitle: String
        public let cancelButtonTitle: String
    }

    public static let maxPreviewChars = 2000

    static var pastePresenterForTesting: ((_ contents: String, _ window: NSWindow?, _ completion: @escaping @MainActor (Bool) -> Void) -> Void)?

    public static func formattedPreview(_ contents: String, maxChars: Int = maxPreviewChars) -> String {
        guard maxChars > 0, contents.count > maxChars else { return contents }
        let omitted = contents.count - maxChars
        let prefix = String(contents.prefix(maxChars))
        let suffix = L10n.s("\n…（已省略 \(omitted) 个字符）", "\n… (\(omitted) characters omitted)")
        return prefix + suffix
    }

    public static func localizedPastePrompt(for contents: String) -> PastePrompt {
        let preview = formattedPreview(contents)
        return PastePrompt(
            title: L10n.s("确认多行粘贴", "Confirm Multi-Line Paste"),
            message: L10n.s(
                "当前终端程序未启用粘贴保护（Bracketed Paste），粘贴以下内容可能会直接执行其中的换行命令。是否继续粘贴？",
                "The active terminal program does not have bracketed paste enabled. Pasting the text below may immediately execute lines as commands. Paste anyway?"
            ),
            preview: preview,
            pasteButtonTitle: L10n.s("粘贴", "Paste"),
            cancelButtonTitle: L10n.s("取消", "Cancel")
        )
    }

    /// A program may set the clipboard (OSC 52) only while the user is in its pane. Agents that take the mouse copy that way.
    static func mayWriteClipboard(_ terminal: NSView) -> Bool {
        if let window = terminal.window, window.isKeyWindow, let focused = window.firstResponder as? NSView, focused.isDescendant(of: terminal) {
            return !isCovered(terminal)
        }
        guard let left, left.terminal === terminal else { return false }
        return left.at.duration(to: .now) < graceAfterLeaving && left.changeCount == NSPasteboard.general.changeCount
    }

    /// A card over the terminals can leave them the keyboard focus, but the user is not in them.
    static func isCovered(_ terminal: NSView) -> Bool {
        (terminal.window?.windowController as? MainWindowController)?.isShowingOverlay == true
    }

    /// What the user copied just before they went on to another pane or app is still under way from the other host.
    /// It must not replace anything that was copied since.
    private struct Left {
        weak var terminal: NSView?
        let at = ContinuousClock.now
        var changeCount = NSPasteboard.general.changeCount
    }

    private static var left: Left?
    static let graceAfterLeaving: Duration = .milliseconds(500)

    /// The terminal had the keyboard until now.
    static func didLeave(_ terminal: NSView) {
        left = isCovered(terminal) ? nil : Left(terminal: terminal)
    }

    static func handle(_ request: TerminalClipboardConfirmationRequest, for terminal: NSView) {
        switch request.kind {
        case .paste:
            break
        case .osc52Write:
            let isAllowed = mayWriteClipboard(terminal)
            request.respond(allow: isAllowed)
            // One that came late is no reason to refuse the next one from there.
            if isAllowed, left?.terminal === terminal { left?.changeCount = NSPasteboard.general.changeCount }
            return
        // No program reads the clipboard.
        case .osc52Read:
            request.respond(allow: false)
            return
        }
        confirmPaste(request.contents, in: terminal.window) { request.respond(allow: $0) }
    }

    /// For a paste that did not go through Ghostty. Nil if the user does not see the terminal now.
    static func ask(aboutPaste contents: String, into terminal: NSView, _ answer: @escaping @Sendable (Bool?) -> Void) {
        guard let window = terminal.window, !terminal.isHiddenOrHasHiddenAncestor else { return answer(nil) }
        confirmPaste(contents, in: window) { answer($0) }
    }

    private static func confirmPaste(_ contents: String, in window: NSWindow?, _ answer: @escaping @MainActor (Bool) -> Void) {
        if let presenter = pastePresenterForTesting { return presenter(contents, window, answer) }
        let prompt = localizedPastePrompt(for: contents)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: prompt.pasteButtonTitle)
        alert.addButton(withTitle: prompt.cancelButtonTitle)

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .bezelBorder

        let textView = NSTextView(frame: scrollView.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.string = prompt.preview
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        alert.accessoryView = scrollView

        if let window {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { answer(response == .alertFirstButtonReturn) }
            }
        } else {
            answer(alert.runModal() == .alertFirstButtonReturn)
        }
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

    /// Tests put their own here.
    @MainActor static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// What opens the address, or nil if it is of a kind that is not opened.
    @MainActor
    static func action(for rawURL: String, allowLocalFileReveal: Bool = false) -> (() -> Void)? {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        if isAllowedExternalURL(rawURL) { return { open(url) } }
        // Reveal in Finder instead of launching potentially executable files/scripts.
        guard allowLocalFileReveal, url.scheme?.lowercased() == "file" else { return nil }
        return { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @MainActor
    public static func openIfSupported(_ rawURL: String, allowLocalFileReveal: Bool = false) {
        action(for: rawURL, allowLocalFileReveal: allowLocalFileReveal)?()
    }
}
