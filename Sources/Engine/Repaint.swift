import Foundation

/// When a pane can be seen again after it got another size.
///
/// How much the program writes says nothing about that: an agent at work never falls silent. What counts is that the terminal
/// and the program have the same size, and that the program had a moment to paint for it. Until then there is still the old
/// text, cut to the new size.
@MainActor
enum Repaint {
    /// Agents and full-screen programs begin to paint within a few milliseconds, and a shell with its prompt after about 100.
    static let moment: Duration = .milliseconds(120)
    /// A slow connection does not keep a pane covered for longer. What comes later is painted where the user sees it.
    static let limit: Duration = .milliseconds(600)

    /// Waits until `hasSize` has held for a moment, but not beyond `end`, and no longer once `isOver`.
    static func wait(until end: ContinuousClock.Instant, unless isOver: () -> Bool, hasSize: () -> Bool) async {
        var start: ContinuousClock.Instant?
        while .now < end, !Task.isCancelled, !isOver() {
            start = hasSize() ? start ?? .now : nil
            if let start, start.duration(to: .now) >= moment { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
