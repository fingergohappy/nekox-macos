import Darwin
import Foundation

public enum SSHControlRole: String, Sendable, Equatable {
    /// Background polling and control scripts.
    case ctl
    /// Interactive stage PTY SSH session.
    case tty
    /// Dedicated tmux Control Mode (`-C`) streaming channel.
    case cc
}

public struct ShellRunResult: Sendable, Equatable {
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32

    public init(stdout: String, stderr: String, exitCode: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

public enum ShellRunnerError: Error, LocalizedError, Sendable, Equatable {
    case emptySSHTarget(hostID: String)
    case timedOut(timeout: TimeInterval)
    case launchFailed(String)
    case nonZeroExit(exitCode: Int32, stdout: String, stderr: String)

    public var errorDescription: String? {
        switch self {
        case let .emptySSHTarget(hostID):
            return "host \"\(hostID)\" has empty ssh target"
        case let .timedOut(timeout):
            return "command timed out after \(String(format: "%.2f", timeout))s"
        case let .launchFailed(message):
            return "failed to launch process: \(message)"
        case let .nonZeroExit(exitCode, _, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "command exited with status \(exitCode)"
            }
            return trimmed
        }
    }
}

public protocol ScriptRunning: Sendable {
    func runScript(
        host: HostConfig,
        controlDir: String,
        script: String,
        timeout: TimeInterval
    ) async throws -> ShellRunResult
}

public struct ShellRunner: ScriptRunning, Sendable {
    /// Ensures non-login SSH shells (especially on macOS hosts) locate tmux and use a UTF-8 locale.
    public static let remotePathExport =
        "export PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"\n" +
        "case \"${LC_ALL:-${LC_CTYPE:-${LANG:-}}}\" in *[Uu][Tt][Ff]*8*) ;; *) export LANG=C.UTF-8 LC_CTYPE=C.UTF-8 2>/dev/null || true ;; esac\n"

    public init() {}

    /// Wraps `value` in POSIX single quotes, escaping embedded single quotes.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Removes `TMUX` and `TMUX_PANE` so local tmux attach/commands do not refuse to run inside tmux.
    public static func envWithoutTMUX(_ base: [String: String]) -> [String: String] {
        var out = base
        out.removeValue(forKey: "TMUX")
        out.removeValue(forKey: "TMUX_PANE")
        return out
    }

    /// Ensures the environment advertises a UTF-8 locale for tools such as `mosh`.
    public static func ensureUTF8Env(_ base: [String: String]) -> [String: String] {
        let keys = ["LC_ALL", "LC_CTYPE", "LANG"]
        for key in keys {
            if let value = base[key]?.lowercased(),
               value.contains("utf-8") || value.contains("utf8")
            {
                return base
            }
        }
        var out = base
        out["LANG"] = "en_US.UTF-8"
        return out
    }

    /// Keeps ControlPath short (`/tmp/nekox-<role>-%C`) to avoid macOS's 104-byte Unix socket limit.
    public static func controlSocketPath(
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        role: SSHControlRole = .ctl
    ) -> String {
        let trimmed = controlDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = trimmed.isEmpty ? NekoxConfig.defaultSSHControlDir : trimmed
        return (dir as NSString).appendingPathComponent("nekox-\(role.rawValue)-%C")
    }

    /// Builds dual-channel SSH ControlMaster + latency-optimized options.
    public static func buildSSHControlArgs(
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        role: SSHControlRole = .ctl,
        batchMode: Bool? = nil,
        connectTimeout: Int? = nil
    ) -> [String] {
        let ctrlPath = controlSocketPath(controlDir: controlDir, role: role)
        var args = [
            "-o", "Compression=no",
            "-o", "Ciphers=chacha20-poly1305@openssh.com",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=300",
            "-o", "ControlPath=\(ctrlPath)",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=2",
        ]
        if batchMode ?? (role == .ctl || role == .cc) {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }
        let timeoutSeconds = connectTimeout ?? (role == .ctl ? 3 : 5)
        args.append(contentsOf: ["-o", "ConnectTimeout=\(timeoutSeconds)"])
        return args
    }

    /// Builds arguments for `mosh`, bootstrapping over the warm `ctl` SSH ControlMaster.
    public static func buildMoshArgs(
        host: HostConfig,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        remoteCommand: String
    ) -> [String] {
        let sshArgs = ["ssh"] + buildSSHControlArgs(
            controlDir: controlDir,
            role: .ctl,
            batchMode: false,
            connectTimeout: 5
        )
        let sshCommand = sshArgs.joined(separator: " ")
        let serverCommand = "PATH=$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH MOSH_SERVER_NETWORK_TMOUT=600 mosh-server"
        return [
            "--no-init",
            "--experimental-remote-ip=remote",
            "--ssh=\(sshCommand)",
            "--server=\(serverCommand)",
            host.ssh,
            "--",
            "sh", "-c", remoteCommand,
        ]
    }

    /// Resolves the executable, arguments, and environment for an interactive stage attachment.
    public static func buildAttachInvocation(
        host: HostConfig,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        remoteCommand: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        moshExecutable: String? = nil
    ) -> (executable: String, arguments: [String], environment: [String: String]) {
        if host.local {
            return ("/bin/sh", ["-c", remoteCommand], envWithoutTMUX(environment))
        }
        if host.effectiveTransport == NekoxConfig.transportMosh,
           let moshPath = moshExecutable ?? findExecutable(named: "mosh", environment: environment)
        {
            return (
                moshPath,
                buildMoshArgs(host: host, controlDir: controlDir, remoteCommand: remoteCommand),
                ensureUTF8Env(environment)
            )
        }
        var args = ["-t"]
        args.append(contentsOf: buildSSHControlArgs(
            controlDir: controlDir,
            role: .tty,
            batchMode: false,
            connectTimeout: 5
        ))
        args.append(host.ssh)
        args.append(remoteCommand)
        return ("/usr/bin/ssh", args, environment)
    }

    /// Builds executable, arguments, and environment for a tmux Control Mode (`-C`) session.
    /// Note: uses single `-C` (not `-CC`) because `-CC` calls `tcgetattr` on stdin and fails
    /// immediately over non-PTY pipes / `ssh -T` sessions.
    public static func buildControlModeInvocation(
        host: HostConfig,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        tmuxBin: String? = nil,
        session: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (executable: String, arguments: [String], environment: [String: String]) {
        let trimmedBin = tmuxBin?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bin = trimmedBin.isEmpty ? host.effectiveTmuxBin : trimmedBin
        let cmd = "\(remotePathExport)exec \(shellQuote(bin)) -C attach-session -t \(shellQuote(session))"
        if host.local {
            return ("/bin/sh", ["-c", cmd], envWithoutTMUX(environment))
        }
        var args = ["-T"]
        args.append(contentsOf: buildSSHControlArgs(
            controlDir: controlDir,
            role: .cc,
            batchMode: true,
            connectTimeout: 5
        ))
        args.append(host.ssh)
        args.append(cmd)
        return ("/usr/bin/ssh", args, environment)
    }

    /// Parses `tmux -V` output (e.g. `tmux 3.4`, `tmux 3.2a`, `tmux next-3.6`, `tmux 3.0a`, `tmux 2.9`).
    public static func parseTmuxVersion(_ raw: String) -> (major: Int, minor: Int)? {
        guard let firstLine = raw
            .split(whereSeparator: { $0.isNewline })
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        else {
            return nil
        }

        let pattern = #"^(?:tmux\s+)?(?:[a-z]+-)?(\d+)\.(\d+)(?:[a-z0-9._+-]*)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(firstLine.startIndex..<firstLine.endIndex, in: firstLine)
        guard let match = regex.firstMatch(in: firstLine, options: [], range: range),
              let majorRange = Range(match.range(at: 1), in: firstLine),
              let minorRange = Range(match.range(at: 2), in: firstLine),
              let major = Int(firstLine[majorRange]),
              let minor = Int(firstLine[minorRange])
        else {
            return nil
        }
        return (major, minor)
    }

    /// Control Mode with independent per-window sizing (`refresh-client -C @win:colsxrows`) requires tmux >= 3.1.
    public static func supportsControlMode(version: (major: Int, minor: Int)?) -> Bool {
        guard let version else { return false }
        return version.major > 3 || (version.major == 3 && version.minor >= 1)
    }

    public static func findExecutable(
        named name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let fm = FileManager.default
        if name.contains("/") {
            return fm.isExecutableFile(atPath: name) ? name : nil
        }
        var searchPaths = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        for fallback in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] where !searchPaths.contains(fallback) {
            searchPaths.append(fallback)
        }
        for dir in searchPaths where !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public func runScript(
        host: HostConfig,
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        script: String,
        timeout: TimeInterval = 3.0
    ) async throws -> ShellRunResult {
        let executable: String
        let arguments: [String]
        let environment: [String: String]

        if host.local {
            executable = "/bin/sh"
            arguments = ["-s"]
            environment = Self.envWithoutTMUX(ProcessInfo.processInfo.environment)
        } else {
            let target = host.ssh.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else {
                throw ShellRunnerError.emptySSHTarget(hostID: host.id)
            }
            executable = "/usr/bin/ssh"
            var args = Self.buildSSHControlArgs(
                controlDir: controlDir,
                role: .ctl,
                batchMode: true,
                connectTimeout: 3
            )
            args.append(contentsOf: [target, "sh", "-s"])
            arguments = args
            environment = ProcessInfo.processInfo.environment
        }

        let state = ProcessSession()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.start(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    script: script,
                    timeout: timeout,
                    continuation: continuation
                )
            }
        } onCancel: {
            state.cancelWithError(CancellationError())
        }
    }
}

private final class ProcessSession: @unchecked Sendable {
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.nekox.shellrunner.io", qos: .utility)
    private let stdinQueue = DispatchQueue(label: "com.nekox.shellrunner.stdin", qos: .utility)

    private var continuation: CheckedContinuation<ShellRunResult, Error>?
    private var process: Process?
    private var timeoutTimer: DispatchSourceTimer?
    private var drainTimer: DispatchSourceTimer?
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?

    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var stdoutEOF = false
    private var stderrEOF = false
    private var processExited = false
    private var exitStatus: Int32 = 0
    private var didFinish = false
    private var didCancel = false

    func start(
        executable: String,
        arguments: [String],
        environment: [String: String],
        script: String,
        timeout: TimeInterval,
        continuation: CheckedContinuation<ShellRunResult, Error>
    ) {
        let alreadyCancelled = lock.withLock { () -> Bool in
            self.continuation = continuation
            return didCancel
        }
        if alreadyCancelled {
            finish(.failure(CancellationError()))
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let outRead = stdoutPipe.fileHandleForReading
        let errRead = stderrPipe.fileHandleForReading

        proc.terminationHandler = { [weak self] terminated in
            guard let runner = self else { return }
            let status = terminated.terminationStatus
            runner.ioQueue.async {
                runner.handleProcessExit(status: status)
            }
        }

        lock.withLock {
            self.process = proc
            self.stdoutHandle = outRead
            self.stderrHandle = errRead
        }

        do {
            try proc.run()
        } catch {
            try? stdinPipe.fileHandleForWriting.close()
            try? stdinPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? outRead.close()
            try? errRead.close()
            lock.withLock {
                self.stdoutHandle = nil
                self.stderrHandle = nil
                self.process = nil
            }
            finish(.failure(ShellRunnerError.launchFailed(error.localizedDescription)))
            return
        }

        // Close parent copies of child-facing ends immediately so EOF is delivered promptly on exit.
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        // Install non-blocking DispatchSource readers on the serial ioQueue.
        installReader(handle: outRead, isStdout: true)
        installReader(handle: errRead, isStdout: false)

        // Write script to stdin and close on a separate queue so large inputs never block ioQueue.
        let scriptData = Data(script.utf8)
        let stdinWriter = stdinPipe.fileHandleForWriting
        stdinQueue.async {
            if !scriptData.isEmpty {
                try? stdinWriter.write(contentsOf: scriptData)
            }
            try? stdinWriter.close()
        }

        // Schedule overall execution timeout watchdog.
        if timeout > 0 {
            let timer = DispatchSource.makeTimerSource(queue: ioQueue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { [weak self] in
                self?.cancelWithError(ShellRunnerError.timedOut(timeout: timeout))
            }
            let shouldResume = lock.withLock { () -> Bool in
                if didFinish || didCancel { return false }
                timeoutTimer = timer
                return true
            }
            if shouldResume {
                timer.resume()
            } else {
                timer.cancel()
            }
        }
    }

    func cancelWithError(_ error: Error) {
        let (proc, resources) = lock.withLock { () -> (Process?, [DispatchSourceProtocol]) in
            if didFinish {
                return (nil, [])
            }
            didCancel = true
            let sources: [DispatchSourceProtocol] = [
                timeoutTimer,
                drainTimer,
                stdoutSource,
                stderrSource,
            ].compactMap { $0 }
            timeoutTimer = nil
            drainTimer = nil
            stdoutSource = nil
            stderrSource = nil
            return (process, sources)
        }

        for source in resources {
            source.cancel()
        }
        if let proc, proc.isRunning {
            terminateProcess(proc)
        }
        // Always resume continuation immediately even if the process already exited.
        finish(.failure(error))
    }

    // MARK: - Serial ioQueue Handlers

    private func installReader(handle: FileHandle, isStdout: Bool) {
        let fd = handle.fileDescriptor
        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.drainStream(fd: fd, isStdout: isStdout)
        }
        source.setCancelHandler { [weak self] in
            try? handle.close()
            self?.lock.withLock {
                if isStdout {
                    self?.stdoutHandle = nil
                } else {
                    self?.stderrHandle = nil
                }
            }
        }

        let shouldResume = lock.withLock { () -> Bool in
            if didFinish || didCancel { return false }
            if isStdout {
                stdoutSource = source
            } else {
                stderrSource = source
            }
            return true
        }
        if shouldResume {
            source.resume()
        } else {
            source.cancel()
        }
    }

    private func drainStream(fd: Int32, isStdout: Bool) {
        let bufferSize = 16 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var reachedEOF = false

        while true {
            let count = Darwin.read(fd, &buffer, bufferSize)
            if count > 0 {
                let chunk = Data(buffer[..<count])
                lock.withLock {
                    if isStdout {
                        stdoutBuffer.append(chunk)
                    } else {
                        stderrBuffer.append(chunk)
                    }
                }
            } else if count == 0 {
                reachedEOF = true
                break
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                reachedEOF = true
                break
            }
        }

        if reachedEOF {
            let (source, shouldFinalize) = lock.withLock { () -> (DispatchSourceRead?, Bool) in
                let src: DispatchSourceRead?
                if isStdout {
                    stdoutEOF = true
                    src = stdoutSource
                    stdoutSource = nil
                } else {
                    stderrEOF = true
                    src = stderrSource
                    stderrSource = nil
                }
                return (src, !didFinish && !didCancel && processExited && stdoutEOF && stderrEOF)
            }
            source?.cancel()
            if shouldFinalize {
                finalizeExitedProcess()
            }
        }
    }

    private func handleProcessExit(status: Int32) {
        let (shouldFinalizeNow, shouldScheduleDrain) = lock.withLock { () -> (Bool, Bool) in
            if didFinish || didCancel {
                return (false, false)
            }
            processExited = true
            exitStatus = status
            if stdoutEOF && stderrEOF {
                return (true, false)
            }
            return (false, drainTimer == nil)
        }

        if shouldFinalizeNow {
            finalizeExitedProcess()
            return
        }

        if shouldScheduleDrain {
            // If a detached child (e.g. cold-start tmux server) inherited stdout/stderr,
            // wait briefly for trailing bytes, then cancel the read sources and return.
            let timer = DispatchSource.makeTimerSource(queue: ioQueue)
            timer.schedule(deadline: .now() + 0.25)
            timer.setEventHandler { [weak self] in
                self?.forceDrainAndFinalize()
            }
            let shouldResume = lock.withLock { () -> Bool in
                if didFinish || didCancel || (stdoutEOF && stderrEOF) {
                    return false
                }
                drainTimer = timer
                return true
            }
            if shouldResume {
                timer.resume()
            } else {
                timer.cancel()
            }
        }
    }

    private func forceDrainAndFinalize() {
        let (outHandle, errHandle) = lock.withLock { () -> (FileHandle?, FileHandle?) in
            guard !didFinish, !didCancel else { return (nil, nil) }
            return (stdoutEOF ? nil : stdoutHandle, stderrEOF ? nil : stderrHandle)
        }
        if let outHandle {
            drainStream(fd: outHandle.fileDescriptor, isStdout: true)
        }
        if let errHandle {
            drainStream(fd: errHandle.fileDescriptor, isStdout: false)
        }
        finalizeExitedProcess()
    }

    private func finalizeExitedProcess() {
        let payload = lock.withLock { () -> (stdout: Data, stderr: Data, status: Int32, sources: [DispatchSourceProtocol])? in
            guard !didFinish, !didCancel else { return nil }
            let sources: [DispatchSourceProtocol] = [
                timeoutTimer,
                drainTimer,
                stdoutSource,
                stderrSource,
            ].compactMap { $0 }
            timeoutTimer = nil
            drainTimer = nil
            stdoutSource = nil
            stderrSource = nil
            return (stdoutBuffer, stderrBuffer, exitStatus, sources)
        }
        guard let payload else { return }

        for source in payload.sources {
            source.cancel()
        }

        let stdout = String(decoding: payload.stdout, as: UTF8.self)
        let stderr = String(decoding: payload.stderr, as: UTF8.self)
        if payload.status == 0 {
            finish(.success(ShellRunResult(stdout: stdout, stderr: stderr, exitCode: payload.status)))
        } else {
            finish(.failure(ShellRunnerError.nonZeroExit(
                exitCode: payload.status,
                stdout: stdout,
                stderr: stderr
            )))
        }
    }

    private func finish(_ result: Result<ShellRunResult, Error>) {
        let (cont, sources) = lock.withLock { () -> (CheckedContinuation<ShellRunResult, Error>?, [DispatchSourceProtocol]) in
            guard !didFinish else { return (nil, []) }
            didFinish = true
            let pending: [DispatchSourceProtocol] = [
                timeoutTimer,
                drainTimer,
                stdoutSource,
                stderrSource,
            ].compactMap { $0 }
            timeoutTimer = nil
            drainTimer = nil
            stdoutSource = nil
            stderrSource = nil
            let c = continuation
            continuation = nil
            return (c, pending)
        }
        for source in sources {
            source.cancel()
        }
        cont?.resume(with: result)
    }

    private func terminateProcess(_ proc: Process) {
        let pid = proc.processIdentifier
        proc.terminate()
        if pid > 1 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) {
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
    }
}
