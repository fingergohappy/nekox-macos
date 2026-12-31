import AppKit
import Foundation
import GhosttyTerminal

public enum TerminalBackendKind: String, Sendable, Equatable {
    case localNative
    case remoteTmux
    case axonNative
}

@MainActor
public protocol SurfaceSlotHandle: AnyObject {
    var id: UUID { get }
    var kind: TerminalBackendKind { get }
    var title: String { get }
    var workingDirectory: String? { get }
    var isRunning: Bool { get }
    /// Whether what is typed now gets to the program, at once or as soon as that reads.
    var takesInput: Bool { get }
    var isLoading: Bool { get }
    var nsView: NSView? { get }

    var onTitleChange: ((String) -> Void)? { get set }
    var onWorkingDirectoryChange: ((String) -> Void)? { get set }
    var onFocusChange: ((Bool) -> Void)? { get set }
    var onExit: ((Int32) -> Void)? { get set }
    var onLoadingChange: ((Bool) -> Void)? { get set }
    var onHoverLinkChange: ((String?) -> Void)? { get set }

    func start() throws
    func setVisible(_ visible: Bool)
    func fitToSize()
    func focus(in window: NSWindow?)
    func sendInput(_ data: Data)
    func scrollPage(up: Bool)
    func terminate()
}

public extension SurfaceSlotHandle {
    var takesInput: Bool { isRunning }
    func scrollPage(up _: Bool) {}
}

@MainActor
public protocol TmuxSlotHandle: SurfaceSlotHandle {
    var deckID: String { get }
    var target: AgentItem { get }

    func switchTarget(to item: AgentItem) async
    func updateMetadata(from item: AgentItem)
}

@MainActor
public protocol ConnectionStateReporting: AnyObject {
    var connectionState: CCConnectionState { get }
    var onConnectionStateChange: ((CCConnectionState) -> Void)? { get set }
}

@MainActor
public protocol TerminalBackendProtocol: AnyObject {
    var id: UUID { get }
    var kind: TerminalBackendKind { get }
    var title: String { get }
    var workingDirectory: String? { get }
    var isRunning: Bool { get }
    var terminalView: TerminalView { get }

    var onTitleChange: ((String) -> Void)? { get set }
    var onWorkingDirectoryChange: ((String) -> Void)? { get set }
    var onFocusChange: ((Bool) -> Void)? { get set }
    var onExit: ((Int32) -> Void)? { get set }

    func start() throws
    func setVisible(_ visible: Bool)
    func fitToSize()
    func focus(in window: NSWindow?)
    func sendInput(_ data: Data)
    func terminate()
}
