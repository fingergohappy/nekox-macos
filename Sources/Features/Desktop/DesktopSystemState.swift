import AppKit
import ApplicationServices
import Carbon.HIToolbox
import GhosttyTerminal

/// AppKit counts from the lower left corner of the main display, everything else here from the upper left.
enum DesktopGeometry {
    static func appKit(_ point: CGPoint, mainHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainHeight - point.y)
    }

    /// The first screen has the origin, wherever the keyboard is.
    @MainActor
    static func appKit(_ point: CGPoint) -> CGPoint {
        appKit(point, mainHeight: NSScreen.screens.first?.frame.height ?? 0)
    }
}

struct DesktopMac: DesktopSystem {
    var isLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey as String] as? Bool != true
    }

    var permissions: DesktopPermissions {
        DesktopPermissions(screen: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    func request(_ permission: DesktopPermission) {
        switch permission {
        case .screen: CGRequestScreenCaptureAccess()
        // `kAXTrustedCheckOptionPrompt`, which is a variable to Swift.
        case .accessibility: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    var frontApp: DesktopApp? { NSWorkspace.shared.frontmostApplication.map(Self.app) }

    func app(of pid: pid_t) -> DesktopApp? { NSRunningApplication(processIdentifier: pid).map(Self.app) }

    private static func app(_ app: NSRunningApplication) -> DesktopApp {
        DesktopApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "")
    }

    func window(at point: CGPoint) -> (id: CGWindowID, pid: pid_t)? {
        let number = NSWindow.windowNumber(at: DesktopGeometry.appKit(point), belowWindowWithWindowNumber: 0)
        guard number > 0, let id = CGWindowID(exactly: number), let pid = owner(of: id) else { return nil }
        return (id, pid)
    }

    func owner(of window: CGWindowID) -> pid_t? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]]
        return list?.first?[kCGWindowOwnerPID] as? pid_t
    }

    func title(of window: CGWindowID) -> String? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]]
        return list?.first?[kCGWindowName] as? String
    }

    func frontWindow(of pid: pid_t) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return DesktopScreenshots.windows(from: list, front: pid) { _ in "" }.first(where: \.isFront)?.windowId
    }

    func isOnDisplay(_ point: CGPoint) -> Bool {
        var count: UInt32 = 0
        return CGGetDisplaysWithPoint(point, 0, nil, &count) == .success && count > 0
    }

    var isSecureInputOn: Bool { IsSecureEventInputEnabled() }
}

@MainActor
final class DesktopNekoxWindows: DesktopOwnWindows {
    /// Where the user allows and stops, and where Nekox is told what to run.
    var protectedWindows: () -> [NSWindow] = { [] }
    /// What no agent sees.
    var hiddenWindows: () -> [NSWindow] = { [] }
    /// With these the user decides, whatever app is in front.
    var shortcuts: () -> [KeyShortcut] = { [] }

    let pid = ProcessInfo.processInfo.processIdentifier
    private(set) var appearances: [CGWindowID] = []

    var protected: Set<CGWindowID> {
        Set(protectedWindows().filter(\.isVisible).compactMap { CGWindowID(exactly: $0.windowNumber) })
    }

    var isProtectedKey: Bool { NSApp.keyWindow.map { key in protectedWindows().contains { $0 === key } } ?? false }
    var hasKeyboard: Bool { NSApp.keyWindow != nil }

    // While another app is in front, no window has the keyboard, and it is hard to say which one a menu would take.

    var isTerminalFocused: Bool {
        let windows = NSApp.keyWindow.map { [$0] } ?? NSApp.windows.filter(\.isVisible)
        return windows.contains { Self.isInTerminal($0.firstResponder as? NSView) }
    }

    var isProtectedBehindMenus: Bool {
        NSApp.keyWindow == nil ? protectedWindows().contains { $0.isVisible && $0.canBecomeKey } : isProtectedKey
    }

    func isOwnFile(_ file: URL) -> Bool { Self.isConfig(file.path) }
    func takes(_ key: DesktopKey) -> Bool { shortcuts().contains(where: key.matches) }

    /// By the path that is really used, and without a difference that the disk does not make.
    static func isConfig(_ path: String, _ config: URL = ConfigStore.defaultConfigPath()) -> Bool {
        func resolved(_ file: URL) -> String { file.resolvingSymlinksInPath().path.lowercased() }
        return resolved(URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) == resolved(config)
    }

    func isTerminal(at point: CGPoint) -> Bool {
        let place = DesktopGeometry.appKit(point)
        let number = NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number), let content = window.contentView else { return false }
        let local = window.convertPoint(fromScreen: place)
        return Self.isInTerminal(content.hitTest(content.superview?.convert(local, from: nil) ?? local))
    }

    private static func isInTerminal(_ view: NSView?) -> Bool {
        var current = view
        while let view = current {
            if view is TerminalView { return true }
            current = view.superview
        }
        return false
    }

    /// Has to be said for every window in `hiddenWindows`, right when it is there or shows something secret.
    func appeared(_ window: NSWindow) { appearances.append(CGWindowID(exactly: window.windowNumber) ?? 0) }

    var leftOutOfScreenshots: [CGWindowID] { hiddenWindows().compactMap { CGWindowID(exactly: $0.windowNumber) }.filter { $0 != 0 } }
}
