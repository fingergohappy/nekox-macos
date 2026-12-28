import CoreGraphics
import Foundation

// What `DesktopControl` works with. The tests put others in their place, so that nothing on the screen is touched.

@MainActor
protocol DesktopSystem {
    /// Also true while another user has the screen.
    var isLocked: Bool { get }
    /// Asks nobody: a query must not open a dialog of the system.
    var permissions: DesktopPermissions { get }
    /// Opens the dialog of the system. Only for a button in the settings.
    func request(_ permission: DesktopPermission)
    var frontApp: DesktopApp? { get }
    func app(of pid: pid_t) -> DesktopApp?
    /// The window that a click there would reach.
    func window(at point: CGPoint) -> (id: CGWindowID, pid: pid_t)?
    func owner(of window: CGWindowID) -> pid_t?
    func title(of window: CGWindowID) -> String?
    /// The one of the app that is in front of its others.
    func frontWindow(of pid: pid_t) -> CGWindowID?
    func isOnDisplay(_ point: CGPoint) -> Bool
    var isSecureInputOn: Bool { get }
}

/// The windows of Nekox.
@MainActor
protocol DesktopOwnWindows {
    var pid: pid_t { get }
    /// Those that no agent may operate.
    var protected: Set<CGWindowID> { get }
    /// A menu would act on one of these.
    var isProtectedBehindMenus: Bool { get }
    /// Nekox takes this key from all apps right now, so it would never get to where it is meant to go.
    func takes(_ key: DesktopKey) -> Bool
    /// The settings of Nekox.
    func isOwnFile(_ file: URL) -> Bool
    /// One of these has the keyboard.
    var isProtectedKey: Bool { get }
    /// A window of Nekox has the keyboard. A panel can, while another app is in front.
    var hasKeyboard: Bool { get }
    /// Also when a menu would act on it.
    var isTerminalFocused: Bool { get }
    func isTerminal(at point: CGPoint) -> Bool
    /// What desktop control itself shows, and windows with secrets. Not for the eyes of an agent.
    var leftOutOfScreenshots: [CGWindowID] { get }
    /// Every time that one of these came up, also when it is gone again.
    var appearances: [CGWindowID] { get }
}

struct DesktopFocus: Equatable, Sendable {
    var element: DesktopElementFacts?
    var defaultLabels: [String] = []
    var highlighted: [String] = []
}

/// The controls on the screen.
protocol DesktopElements: Sendable {
    func tree(of pid: pid_t, window: CGWindowID?, depth: Int?) async throws -> DesktopTree
    /// Throws `stale` when the element is gone or is not the same any more.
    func facts(of element: DesktopElementID) async throws -> DesktopElementFacts
    func press(_ element: DesktopElementID, action: String?, pass: DesktopPass) async throws
    func set(_ element: DesktopElementID, text: String, pass: DesktopPass) async throws
    func element(at point: CGPoint, in pid: pid_t) async -> DesktopElementFacts?
    func focus(in pid: pid_t) async -> DesktopFocus
    /// As if that element had the keyboard.
    func focus(on element: DesktopElementID) async throws -> DesktopFocus
    /// Empty when no dialog is in front.
    func dialogButtons(in pid: pid_t) async -> [String]
    func forget() async
}

protocol DesktopScreen: Sendable {
    func windows(front: pid_t?) async throws -> [DesktopWindow]
    func capture(_ shot: DesktopShot, without hidden: [CGWindowID]) async throws -> DesktopImage
}

/// Mouse and keyboard. Every event that begins something needs the pass.
protocol DesktopInput: Sendable {
    func click(_ point: CGPoint, button: DesktopMouseButton, count: Int, pass: DesktopPass) async throws
    func scroll(_ point: CGPoint, dx: Double, dy: Double, pass: DesktopPass) async throws
    func type(_ text: String, pass: DesktopPass) async throws
    func press(_ key: DesktopKey, pass: DesktopPass) async throws
}

struct DesktopLocated: Equatable, Sendable {
    /// Its process may not exist yet.
    var app: DesktopApp
    var application: URL
    var link: URL?
}

protocol DesktopLauncher: Sendable {
    @MainActor func locate(_ opening: DesktopOpening) throws -> DesktopLocated
    func open(_ located: DesktopLocated, pass: DesktopPass) async throws
    func runShortcut(_ name: String, input: String?, pass: DesktopPass) async throws -> String
    func runScript(_ source: String, pass: DesktopPass) async throws -> String
}
