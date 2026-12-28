import Foundation
import os

/// The right of one call to do something on this Mac. A stop takes it back, and so does the end of its time. Whatever leaves
/// this process on behalf of an agent goes through `run` or `check` right before.
final class DesktopPass: Sendable {
    private let revoked = OSAllocatedUnfairLock(initialState: false)
    private let end: ContinuousClock.Instant?

    /// The time also runs while the Mac sleeps.
    init(within limit: Duration? = nil) { end = limit.map { .now + $0 } }

    var isRevoked: Bool { revoked.withLock { $0 } }

    /// Once this is back, no `run` is under way and none begins.
    func revoke() { revoked.withLock { $0 = true } }

    func check() throws { try run {} }

    func run(_ body: () -> Void) throws {
        try revoked.withLockUnchecked { isRevoked in
            if isRevoked { throw CancellationError() }
            if let end, ContinuousClock.now >= end { throw CancellationError() }
            body()
        }
    }
}
