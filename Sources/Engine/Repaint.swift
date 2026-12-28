import Foundation
import GhosttyTerminal

/// When a pane can be seen again after it got another size.
///
/// How much the program writes says nothing about that: an agent at work never falls silent. What counts is that the terminal
/// and the program have the same size, and that the program had a moment to paint for it. Until then there is still the old
/// text, cut to the new size, and the user sees the picture from before.
@MainActor
enum Repaint {
    /// Agents and full-screen programs begin to paint within a few milliseconds, and a shell with its prompt after about 100.
    static let moment: Duration = .milliseconds(120)
    /// A slow connection does not keep a pane covered for longer. What comes later is painted where the user sees it.
    static let limit: Duration = .milliseconds(600)

    /// Waits until `hasSize` has held for a moment, but not beyond `end`, and no longer once `isOver`. What the user types into
    /// `terminal` meanwhile is shown with the first answer to it.
    static func wait(until end: ContinuousClock.Instant, in terminal: TerminalView, unless isOver: () -> Bool, hasSize: () -> Bool) async {
        let begin = ContinuousClock.now
        var start: ContinuousClock.Instant?
        while .now < end, !Task.isCancelled, !isOver() {
            start = hasSize() ? start ?? .now : nil
            if let start, start.duration(to: .now) >= moment || (terminal as? LinkTerminalView)?.hasAnswered(since: begin) == true { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
