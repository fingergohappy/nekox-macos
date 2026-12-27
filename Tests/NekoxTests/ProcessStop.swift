import Foundation
import XCTest

extension Process {
    /// Ends the process and waits for it, but not for ever.
    ///
    /// `waitUntilExit` can miss the end when another thread started the process, and it never returns then.
    /// After an `await` a test is often on another thread.
    func stop(within seconds: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        if isRunning { terminate() }
        if hasEnded(within: seconds) { return }
        XCTFail("still running \(seconds) s after SIGTERM: \(executableURL?.path ?? "?"), pid \(processIdentifier)", file: file, line: line)
        kill(processIdentifier, SIGKILL)
        _ = hasEnded(within: seconds)
    }

    private func hasEnded(within seconds: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while isRunning, Date() < end { usleep(5000) }
        return !isRunning
    }
}
