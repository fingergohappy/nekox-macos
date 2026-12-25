import Darwin
import Foundation

public enum PTYProcessError: Error, CustomStringConvertible, Sendable {
    case openPTYFailed(Int32)
    case fcntlFailed(Int32)
    case spawnFailed(Int32)
    case alreadyStarted

    public var description: String {
        switch self {
        case let .openPTYFailed(code):
            "openpty failed: \(String(cString: strerror(code))) (\(code))"
        case let .fcntlFailed(code):
            "fcntl failed: \(String(cString: strerror(code))) (\(code))"
        case let .spawnFailed(code):
            "posix_spawn failed: \(String(cString: strerror(code))) (\(code))"
        case .alreadyStarted:
            "PTY process has already been started"
        }
    }
}

public final class PTYProcess: @unchecked Sendable {
    public struct LaunchConfig: Sendable {
        public var executable: String
        public var arguments: [String]
        public var environment: [String: String]
        public var workingDirectory: String
        public var initialColumns: UInt16
        public var initialRows: UInt16

        public init(
            executable: String = PTYProcess.defaultShell(),
            arguments: [String] = ["-l"],
            environment: [String: String] = ProcessInfo.processInfo.environment,
            workingDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
            initialColumns: UInt16 = 80,
            initialRows: UInt16 = 24
        ) {
            self.executable = executable
            self.arguments = arguments
            self.environment = environment
            self.workingDirectory = workingDirectory
            self.initialColumns = max(1, initialColumns)
            self.initialRows = max(1, initialRows)
        }
    }

    public typealias OutputHandler = @Sendable (Data) -> Void
    public typealias ExitHandler = @Sendable (_ exitCode: Int32, _ runtimeMilliseconds: UInt64) -> Void

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.nekox.pty.io", qos: .userInteractive)
    private let config: LaunchConfig
    private let onOutput: OutputHandler
    private let onExit: ExitHandler

    private var masterFD: Int32 = -1
    private var childPID: pid_t = -1
    private var startUptime: TimeInterval = 0
    private var readSource: DispatchSourceRead?
    private var processSource: DispatchSourceProcess?
    private var isStarted = false
    private var isClosed = false
    private var didReportExit = false
    private var pendingWriteChunks: [Data] = []
    private var writeScheduled = false

    public var pid: pid_t {
        lock.withLock { childPID }
    }

    public var isRunning: Bool {
        lock.withLock { isStarted && !didReportExit && !isClosed && childPID > 0 }
    }

    public init(
        config: LaunchConfig = .init(),
        onOutput: @escaping OutputHandler,
        onExit: @escaping ExitHandler = { _, _ in }
    ) {
        self.config = config
        self.onOutput = onOutput
        self.onExit = onExit
    }

    deinit {
        terminate(gracePeriod: 0.15)
    }

    /// Name of the program that owns the terminal now.
    var foregroundCommand: String? {
        let group = lock.withLock { masterFD >= 0 ? tcgetpgrp(masterFD) : -1 }
        guard group > 0 else { return nil }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(group, &name, UInt32(name.count)) > 0 else { return nil }
        return String(cString: name)
    }

    public static func defaultShell(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let shell = environment["SHELL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !shell.isEmpty,
           FileManager.default.isExecutableFile(atPath: shell)
        {
            return shell
        }
        return "/bin/zsh"
    }

    public static func normalizedEnvironment(_ base: [String: String]) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env.removeValue(forKey: "TERM_PROGRAM")
        env.removeValue(forKey: "TERM_PROGRAM_VERSION")
        env["TERM_PROGRAM"] = "Nekox"

        let hasUTF8Locale = [env["LC_ALL"], env["LC_CTYPE"], env["LANG"]]
            .compactMap { $0?.uppercased() }
            .contains { $0.contains("UTF-8") || $0.contains("UTF8") }
        if !hasUTF8Locale {
            env["LANG"] = "en_US.UTF-8"
        }
        return env
    }

    public func start() throws {
        let shouldStart = lock.withLock { () -> Bool in
            if isStarted { return false }
            isStarted = true
            return true
        }
        guard shouldStart else {
            throw PTYProcessError.alreadyStarted
        }

        guard access(config.executable, X_OK) == 0 else {
            let err = errno
            lock.withLock { isClosed = true }
            throw PTYProcessError.spawnFailed(err)
        }

        var winSize = winsize(
            ws_row: config.initialRows,
            ws_col: config.initialColumns,
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        var master: Int32 = -1
        var slave: Int32 = -1
        var slaveNameBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))

        guard openpty(&master, &slave, &slaveNameBuffer, nil, &winSize) == 0 else {
            let err = errno
            lock.withLock { isClosed = true }
            throw PTYProcessError.openPTYFailed(err)
        }

        do {
            try setCloseOnExec(master)
            try setNonBlocking(master)
            try setCloseOnExec(slave)
        } catch {
            Darwin.close(master)
            Darwin.close(slave)
            lock.withLock { isClosed = true }
            throw error
        }

        let slavePath = slaveNameBuffer.withUnsafeBufferPointer { buffer -> String in
            guard let base = buffer.baseAddress else { return "" }
            return String(cString: base)
        }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        var spawnAttrs: posix_spawnattr_t?
        posix_spawnattr_init(&spawnAttrs)
        defer { posix_spawnattr_destroy(&spawnAttrs) }

        // The new session gets its controlling terminal below.
        let flags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF)
        posix_spawnattr_setflags(&spawnAttrs, flags)

        var defaultSignals = sigset_t()
        sigemptyset(&defaultSignals)
        sigaddset(&defaultSignals, SIGPIPE)
        sigaddset(&defaultSignals, SIGTERM)
        sigaddset(&defaultSignals, SIGINT)
        sigaddset(&defaultSignals, SIGHUP)
        sigaddset(&defaultSignals, SIGCHLD)
        posix_spawnattr_setsigdefault(&spawnAttrs, &defaultSignals)

        slavePath.withCString { cPath in
            _ = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, cPath, O_RDWR, 0)
        }
        posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, master)
        posix_spawn_file_actions_addclose(&fileActions, slave)

        if !config.workingDirectory.isEmpty,
           FileManager.default.fileExists(atPath: config.workingDirectory)
        {
            config.workingDirectory.withCString { cwd in
                if #available(macOS 26.0, *) {
                    _ = posix_spawn_file_actions_addchdir(&fileActions, cwd)
                } else {
                    _ = posix_spawn_file_actions_addchdir_np(&fileActions, cwd)
                }
            }
        }

        // Opening the terminal gives it to the session only after posix_spawn is done, not in its file actions.
        // Without that Ctrl+C interrupts nothing, so sh opens it once more and then becomes the program.
        let launcher = "/bin/sh"
        let argvStrings = [launcher, "-c", ": <>\"$0\"; exec \"$@\"", slavePath, config.executable] + config.arguments
        let envStrings = Self.normalizedEnvironment(config.environment)
            .sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\($0.value)" }

        let cArgv = makeCStringArray(argvStrings)
        let cEnvp = makeCStringArray(envStrings)
        defer {
            freeCStringArray(cArgv)
            freeCStringArray(cEnvp)
        }

        var spawnedPID: pid_t = -1
        let spawnStatus = launcher.withCString { execPath in
            posix_spawn(&spawnedPID, execPath, &fileActions, &spawnAttrs, cArgv, cEnvp)
        }

        // Parent no longer needs the slave fd.
        Darwin.close(slave)

        guard spawnStatus == 0, spawnedPID > 0 else {
            Darwin.close(master)
            lock.withLock { isClosed = true }
            throw PTYProcessError.spawnFailed(spawnStatus)
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            self.masterFD = master
            self.childPID = spawnedPID
            self.startUptime = startedAt
        }

        installReadSource(fd: master)
        installProcessSource(pid: spawnedPID)
    }

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        let shouldSchedule = lock.withLock { () -> Bool in
            guard !isClosed, masterFD >= 0 else { return false }
            pendingWriteChunks.append(data)
            if writeScheduled { return false }
            writeScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        ioQueue.async { [weak self] in
            self?.drainWrites()
        }
    }

    public func resize(
        columns: UInt16,
        rows: UInt16,
        widthPixels: UInt16 = 0,
        heightPixels: UInt16 = 0
    ) {
        let fd = lock.withLock { isClosed ? Int32(-1) : masterFD }
        guard fd >= 0 else { return }

        var winSize = winsize(
            ws_row: max(1, rows),
            ws_col: max(1, columns),
            ws_xpixel: widthPixels,
            ws_ypixel: heightPixels
        )
        _ = ioctl(fd, TIOCSWINSZ, &winSize)
    }

    public func terminate(gracePeriod: TimeInterval = 0.3) {
        let state = lock.withLock { () -> (pid: pid_t, fd: Int32, readSrc: DispatchSourceRead?, procSrc: DispatchSourceProcess?, alreadyClosed: Bool) in
            if isClosed {
                return (-1, -1, nil, nil, true)
            }
            isClosed = true
            let pid = childPID
            let fd = masterFD
            masterFD = -1
            let readSrc = readSource
            readSource = nil
            let procSrc = processSource
            processSource = nil
            pendingWriteChunks.removeAll()
            writeScheduled = false
            return (pid, fd, readSrc, procSrc, false)
        }

        guard !state.alreadyClosed else { return }

        state.readSrc?.cancel()
        state.procSrc?.cancel()

        if state.fd >= 0 {
            Darwin.close(state.fd)
        }

        guard state.pid > 0 else { return }

        var exitCode: Int32 = -1
        var reaped = false

        if let reapedStatus = tryWaitPIDNonBlocking(state.pid) {
            exitCode = decodeExitCode(reapedStatus)
            reaped = true
        } else {
            // Signal both the process group (created by POSIX_SPAWN_SETSID) and the pid directly.
            kill(-state.pid, SIGTERM)
            kill(state.pid, SIGTERM)

            let deadline = ProcessInfo.processInfo.systemUptime + max(0.0, gracePeriod)
            while ProcessInfo.processInfo.systemUptime < deadline {
                if let reapedStatus = tryWaitPIDNonBlocking(state.pid) {
                    exitCode = decodeExitCode(reapedStatus)
                    reaped = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.01)
            }

            if !reaped {
                kill(-state.pid, SIGKILL)
                kill(state.pid, SIGKILL)
                if let reapedStatus = waitPIDBlocking(state.pid) {
                    exitCode = decodeExitCode(reapedStatus)
                }
                reaped = true
            }
        }

        if reaped {
            lock.withLock { childPID = -1 }
            reportExitIfNeeded(exitCode)
        }
    }

    // MARK: - Private I/O

    private func installReadSource(fd: Int32) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.drainReads(fd: fd)
        }
        lock.withLock { readSource = source }
        source.resume()
    }

    private func installProcessSource(pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.handleProcessExitEvent(pid: pid)
        }
        lock.withLock { processSource = source }
        source.resume()
    }

    private func drainReads(fd: Int32) {
        let bufferSize = 16 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)

        while true {
            let activeFD = lock.withLock { isClosed ? Int32(-1) : masterFD }
            guard activeFD == fd else { return }

            let count = Darwin.read(fd, &buffer, bufferSize)
            if count > 0 {
                let data = Data(buffer[..<count])
                onOutput(data)
            } else if count == 0 {
                handleEOF()
                return
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    return
                }
                // On macOS, reading a PTY master after the slave closes returns EIO.
                handleEOF()
                return
            }
        }
    }

    private func drainWrites() {
        while true {
            let next = lock.withLock { () -> (Int32, Data)? in
                guard !isClosed, masterFD >= 0 else {
                    pendingWriteChunks.removeAll()
                    writeScheduled = false
                    return nil
                }
                guard !pendingWriteChunks.isEmpty else {
                    writeScheduled = false
                    return nil
                }
                return (masterFD, pendingWriteChunks.removeFirst())
            }
            guard let (fd, chunk) = next else { return }

            let unwritten = writeChunkNonBlocking(fd: fd, data: chunk)
            if let remainder = unwritten, !remainder.isEmpty {
                let shouldRetry = lock.withLock { () -> Bool in
                    guard !isClosed, masterFD == fd else {
                        pendingWriteChunks.removeAll()
                        writeScheduled = false
                        return false
                    }
                    pendingWriteChunks.insert(remainder, at: 0)
                    return true
                }
                if shouldRetry {
                    ioQueue.asyncAfter(deadline: .now() + .milliseconds(4)) { [weak self] in
                        self?.drainWrites()
                    }
                }
                return
            }
        }
    }

    private func writeChunkNonBlocking(fd: Int32, data: Data) -> Data? {
        var offset = 0
        let total = data.count
        return data.withUnsafeBytes { rawBuffer -> Data? in
            guard let base = rawBuffer.baseAddress else { return nil }
            while offset < total {
                let written = Darwin.write(fd, base.advanced(by: offset), total - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return data.subdata(in: offset..<total)
                    }
                    return nil
                } else {
                    return nil
                }
            }
            return nil
        }
    }

    private func handleEOF() {
        let readSrc = lock.withLock { () -> DispatchSourceRead? in
            let src = readSource
            readSource = nil
            return src
        }
        readSrc?.cancel()

        let pid = lock.withLock { childPID }
        if pid > 0, let status = tryWaitPIDNonBlocking(pid) {
            lock.withLock { childPID = -1 }
            reportExitIfNeeded(decodeExitCode(status))
        }
    }

    private func handleProcessExitEvent(pid: pid_t) {
        guard let status = waitPIDBlocking(pid) else { return }
        let procSrc = lock.withLock { () -> DispatchSourceProcess? in
            if childPID == pid {
                childPID = -1
            }
            let src = processSource
            processSource = nil
            return src
        }
        procSrc?.cancel()

        // Briefly drain any remaining buffered output from masterFD before closing it.
        let fd = lock.withLock { isClosed ? Int32(-1) : masterFD }
        if fd >= 0 {
            drainReads(fd: fd)
        }
        reportExitIfNeeded(decodeExitCode(status))
    }

    private func reportExitIfNeeded(_ exitCode: Int32) {
        let info = lock.withLock { () -> (shouldReport: Bool, runtimeMs: UInt64) in
            guard !didReportExit else { return (false, 0) }
            didReportExit = true
            let elapsed = max(0.0, ProcessInfo.processInfo.systemUptime - startUptime)
            return (true, UInt64(elapsed * 1000.0))
        }
        if info.shouldReport {
            onExit(exitCode, info.runtimeMs)
        }
    }

    // MARK: - POSIX Helpers

    private func setCloseOnExec(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFD)
        guard flags >= 0 else {
            throw PTYProcessError.fcntlFailed(errno)
        }
        guard fcntl(fd, F_SETFD, flags | FD_CLOEXEC) == 0 else {
            throw PTYProcessError.fcntlFailed(errno)
        }
    }

    private func setNonBlocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else {
            throw PTYProcessError.fcntlFailed(errno)
        }
        guard fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw PTYProcessError.fcntlFailed(errno)
        }
    }

    private func tryWaitPIDNonBlocking(_ pid: pid_t) -> Int32? {
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                return status
            }
            if result == -1 && errno == EINTR {
                continue
            }
            return nil
        }
    }

    private func waitPIDBlocking(_ pid: pid_t) -> Int32? {
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, 0)
            if result == pid {
                return status
            }
            if result == -1 && errno == EINTR {
                continue
            }
            return nil
        }
    }

    private func decodeExitCode(_ status: Int32) -> Int32 {
        // WIFEXITED: (status & 0x7f) == 0; WEXITSTATUS: (status >> 8) & 0xff
        if (status & 0x7f) == 0 {
            return (status >> 8) & 0xff
        }
        // WTERMSIG: status & 0x7f
        return 128 + (status & 0x7f)
    }

    private func makeCStringArray(_ strings: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        let array = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: strings.count + 1)
        for (index, string) in strings.enumerated() {
            array[index] = strdup(string)
        }
        array[strings.count] = nil
        return array
    }

    private func freeCStringArray(_ array: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        var index = 0
        while let entry = array[index] {
            free(entry)
            index += 1
        }
        array.deallocate()
    }
}
