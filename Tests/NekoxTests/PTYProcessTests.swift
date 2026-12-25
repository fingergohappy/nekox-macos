import Darwin
import Foundation
@testable import Nekox
import XCTest

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var matched = false

    func append(_ chunk: Data, matching needle: String) -> Bool {
        lock.withLock {
            data.append(chunk)
            if !matched,
               let text = String(data: data, encoding: .utf8),
               text.contains(needle)
            {
                matched = true
                return true
            }
            return false
        }
    }

    func append(_ chunk: Data, matchingAny needles: [String]) -> Bool {
        lock.withLock {
            data.append(chunk)
            if !matched,
               let text = String(data: data, encoding: .utf8),
               needles.contains(where: { text.contains($0) })
            {
                matched = true
                return true
            }
            return false
        }
    }
}

private final class ExitCodeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32 = -999

    func set(_ newValue: Int32) {
        lock.withLock { value = newValue }
    }

    func get() -> Int32 {
        lock.withLock { value }
    }
}

final class PTYProcessTests: XCTestCase {
    func testShellEchoRoundTripAndCleanReap() throws {
        let collector = OutputCollector()
        let echoExpectation = expectation(description: "Receive echo marker from PTY shell")
        let marker = "NEKOX_M1_ECHO_OK_9482"

        let exitExpectation = expectation(description: "Shell exits cleanly")
        let exitCodeBox = ExitCodeBox()

        let pty = PTYProcess(
            config: .init(
                executable: "/bin/sh",
                arguments: ["-i"],
                workingDirectory: NSTemporaryDirectory(),
                initialColumns: 80,
                initialRows: 24
            ),
            onOutput: { data in
                if collector.append(data, matching: "RESULT=\(marker)") {
                    echoExpectation.fulfill()
                }
            },
            onExit: { code, _ in
                exitCodeBox.set(code)
                exitExpectation.fulfill()
            }
        )

        try pty.start()
        let childPID = pty.pid
        XCTAssertGreaterThan(childPID, 0)
        XCTAssertTrue(pty.isRunning)

        // Verify resize succeeds without error or killing the shell.
        pty.resize(columns: 120, rows: 36, widthPixels: 1200, heightPixels: 720)

        let command = "printf 'RESULT=%s\\n' '\(marker)'\n"
        pty.write(Data(command.utf8))
        wait(for: [echoExpectation], timeout: 5.0)

        // Check `stty size` reflects the resize call.
        let sizeExpectation = expectation(description: "Receive stty size output")
        let sizeCollector = OutputCollector()
        let pty2 = PTYProcess(
            config: .init(
                executable: "/bin/sh",
                arguments: ["-c", "sleep 0.1; stty size"],
                workingDirectory: NSTemporaryDirectory(),
                initialColumns: 100,
                initialRows: 30
            ),
            onOutput: { data in
                if sizeCollector.append(data, matchingAny: ["30 100", "42 132"]) {
                    sizeExpectation.fulfill()
                }
            }
        )
        try pty2.start()
        let pid2 = pty2.pid
        pty2.resize(columns: 132, rows: 42)
        wait(for: [sizeExpectation], timeout: 5.0)
        pty2.terminate(gracePeriod: 0.3)

        // Terminate first shell and confirm neither leaves a zombie.
        pty.terminate(gracePeriod: 0.3)
        wait(for: [exitExpectation], timeout: 3.0)
        XCTAssertNotEqual(exitCodeBox.get(), -999)
        XCTAssertFalse(pty.isRunning)

        // Verify both PIDs are fully reaped (ESRCH).
        for pid in [childPID, pid2] {
            let killResult = Darwin.kill(pid, 0)
            let err = errno
            XCTAssertEqual(killResult, -1, "Expected pid \(pid) to be reaped")
            XCTAssertEqual(err, ESRCH, "Expected ESRCH for reaped pid \(pid), got \(err)")
        }
    }

    func testNormalizedEnvironmentEnsuresUTF8AndTruecolor() {
        let env = PTYProcess.normalizedEnvironment([:])
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertEqual(env["COLORTERM"], "truecolor")
        XCTAssertEqual(env["LANG"], "en_US.UTF-8")

        let customEnv = PTYProcess.normalizedEnvironment(["LC_CTYPE": "zh_CN.UTF-8"])
        XCTAssertEqual(customEnv["LC_CTYPE"], "zh_CN.UTF-8")
        XCTAssertNil(customEnv["LANG"])
    }

    /// Without a controlling terminal the tty echoes ^C but interrupts nothing.
    /// Not with sh: it gets itself one.
    func testControlCInterruptsAndArgumentsArriveUnchanged() throws {
        let ready = expectation(description: "The program runs")
        let ended = expectation(description: "Ctrl+C ends it")
        let output = OutputCollector()
        let exitCode = ExitCodeBox()
        let pty = PTYProcess(
            config: .init(
                executable: "/bin/zsh",
                arguments: ["-f", "-c", "trap 'exit 7' INT; echo \"<$1|$2>\"; while :; do sleep 0.05; done", "name", "a  b", "$HOME '\""],
                workingDirectory: NSTemporaryDirectory()
            ),
            onOutput: { if output.append($0, matching: "<a  b|$HOME '\">") { ready.fulfill() } },
            onExit: { code, _ in
                exitCode.set(code)
                ended.fulfill()
            }
        )
        defer { pty.terminate(gracePeriod: 0.1) }
        try pty.start()
        wait(for: [ready], timeout: 5)
        pty.write(Data([3]))
        wait(for: [ended], timeout: 3)
        XCTAssertEqual(exitCode.get(), 7)
    }

    func testAMissingProgramFailsToStart() {
        let pty = PTYProcess(config: .init(executable: "/nowhere/shell"), onOutput: { _ in })
        XCTAssertThrowsError(try pty.start())
        XCTAssertFalse(pty.isRunning)
    }

    func testTerminateStopsStubbornProcessWithoutZombie() throws {
        let pty = PTYProcess(
            config: .init(
                executable: "/bin/sh",
                arguments: ["-c", "trap '' TERM; sleep 30"],
                workingDirectory: NSTemporaryDirectory()
            ),
            onOutput: { _ in }
        )

        try pty.start()
        let pid = pty.pid
        XCTAssertGreaterThan(pid, 0)

        pty.terminate(gracePeriod: 0.1)
        XCTAssertFalse(pty.isRunning)
        XCTAssertEqual(Darwin.kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }
}
