import Foundation

/// One start of a program that belongs to the user from then on, such as an editor. It is never stopped, and it does not matter how
/// long it stays. Only its first seconds are watched.
///
/// Not with `Process`, which gives the letters of its arguments another form, and the file has the name that it has.
final class ProgramStart: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case running
        case notStarted(Int32)
        case ended(Int32, text: String)
        case killed(Int32)
    }

    /// Everything happens on it.
    private let queue = DispatchQueue(label: "com.nekox.start", qos: .userInitiated)
    private static let starting = NSLock()
    private static let limit = 4 << 10
    private var said = Data()
    private var isSilent = false
    private var status: Int32?
    private var source: (any DispatchSourceProcess)?
    private var continuation: CheckedContinuation<Outcome, Never>?
    /// How long the last words of a program that has ended may take.
    private let grace: TimeInterval

    init(grace: TimeInterval = 0.25) { self.grace = grace }

    func run(_ program: String, _ arguments: [String], environment: [String: String], patience: TimeInterval) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                var ends: [Int32] = [0, 0], pid: pid_t = 0
                guard pipe(&ends) == 0 else { return continuation.resume(returning: .notStarted(errno)) }
                // Other programs that start meanwhile must not keep it open.
                for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
                let error = Self.spawn(&pid, program, arguments, environment, output: ends[1])
                close(ends[1])
                guard error == 0 else {
                    close(ends[0])
                    return continuation.resume(returning: .notStarted(error))
                }
                self.continuation = continuation
                read(ends[0])
                watch(pid)
                queue.asyncAfter(deadline: .now() + patience) {
                    // Otherwise it has just ended, and its last words are on their way.
                    if self.status == nil { self.finish(.running) }
                }
            }
        }
    }

    private static func spawn(_ pid: inout pid_t, _ program: String, _ arguments: [String], _ environment: [String: String], output: Int32) -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        for stream in [STDOUT_FILENO, STDERR_FILENO] { posix_spawn_file_actions_adddup2(&actions, output, stream) }
        // `host:/path` is no file here, so nobody takes it for one.
        posix_spawn_file_actions_addchdir_np(&actions, "/")

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var signals = sigset_t(), blocked = sigset_t()
        sigemptyset(&signals)
        for signal in [SIGTERM, SIGINT, SIGHUP, SIGCHLD] { sigaddset(&signals, signal) }
        posix_spawnattr_setsigdefault(&attributes, &signals)
        // The threads of Swift block most signals, and the program would inherit that.
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)

        var words = ([program] + arguments).map { strdup($0) } + [nil]
        var values = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (words + values).forEach { free($0) } }
        // Once Nekox has quit nobody reads what an editor says. That must not end it, with what the user has written in it.
        // It can only inherit that.
        return starting.withLock {
            let before = signal(SIGPIPE, SIG_IGN)
            defer { signal(SIGPIPE, before) }
            return posix_spawn(&pid, program, &actions, &attributes, &words, &values)
        }
    }

    /// To the end, or the program would have to wait at some time. Only the start of it is kept.
    private func read(_ file: Int32) {
        let channel = DispatchIO(type: .stream, fileDescriptor: file, queue: queue) { _ in close(file) }
        channel.setLimit(lowWater: 1)
        channel.setLimit(highWater: 64 << 10)
        channel.read(offset: 0, length: .max, queue: queue) { [self] isDone, data, _ in
            if let data, said.count < Self.limit { said.append(contentsOf: data.prefix(Self.limit - said.count)) }
            guard isDone else { return }
            channel.close()
            isSilent = true
            if status != nil { finishEnded() }
        }
    }

    private func watch(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        self.source = source
        source.setEventHandler { self.look(for: pid) }
        source.activate()
        // It can have been faster.
        look(for: pid)
    }

    private func look(for pid: pid_t) {
        var status: Int32 = 0
        guard self.status == nil, waitpid(pid, &status, WNOHANG) == pid else { return }
        self.status = status
        source?.cancel()
        source = nil
        // What it has left behind can keep the output open.
        if isSilent { finishEnded() } else { queue.asyncAfter(deadline: .now() + grace) { self.finishEnded() } }
    }

    private func finishEnded() {
        guard let status else { return }
        finish(status & 0x7F == 0 ? .ended((status >> 8) & 0xFF, text: Self.firstLine(of: said)) : .killed(status & 0x7F))
    }

    private func finish(_ outcome: Outcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    private static func firstLine(of data: Data) -> String {
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map { line in
            String(String.UnicodeScalarView(line.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })).trimmingCharacters(in: .whitespaces)
        }
        return String((lines.first { !$0.isEmpty } ?? "").prefix(300))
    }
}
