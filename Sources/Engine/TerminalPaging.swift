import Foundation
import GhosttyTerminal

/// Decides what paging does: the terminal scrolls its own history, and a program that draws the whole
/// screen (Claude Code, Codex, less) has none there, so it gets the Page Up / Page Down key instead.
enum TerminalPaging {
    enum Target: Equatable {
        case history
        case program
        case nothing
    }

    private static let shells: Set<String> = ["", "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "nu"]

    /// A shell without history gets nothing, because zsh prints `~` for an unbound Page Up.
    static func target(hasHistory: Bool, foreground: String) -> Target {
        if hasHistory { return .history }
        return isShell(foreground) ? .nothing : .program
    }

    /// Also when nobody knows what runs there.
    static func isShell(_ foreground: String) -> Bool {
        let name = (foreground as NSString).lastPathComponent.lowercased()
        return shells.contains(name.hasPrefix("-") ? String(name.dropFirst()) : name)
    }

    @MainActor
    static func scroll(_ view: TerminalView, up: Bool, scrollbar: TerminalScrollbar?, foreground: String) {
        switch target(hasHistory: scrollbar.map { $0.total > $0.len } ?? false, foreground: foreground) {
        case .history: view.performBindingAction(up ? "scroll_page_up" : "scroll_page_down")
        case .program: view.sendKey(up ? .pageUp : .pageDown)
        case .nothing: break
        }
    }
}
