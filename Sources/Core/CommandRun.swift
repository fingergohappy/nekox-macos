import Foundation

/// One short run of a program.
///
/// It keeps only the start of what the program writes and holds no thread while it waits. It returns when the program
/// is gone, also after a timeout or in a canceled task, so whoever waits for it can start the next one safely.
enum CommandRun {
    struct Output: Equatable, Sendable {
        var status: Int32
        var text: String
        var errors: String
    }

    enum Failure: Error, Equatable {
        case notStarted(String)
        case timedOut
    }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, limit: Int = 64 << 10) async throws -> Output {
        let session = Session(limit: limit)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { session.start(path, arguments, timeout: timeout, continuation: $0) }
        } onCancel: {
            session.stop(CancellationError())
        }
    }

    /// Everything happens on its queue.
    private final class Session: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.nekox.command", qos: .userInitiated)
        private let limit: Int
        private let process = Process()
        private var channels: [DispatchIO] = []
        private var kept = [Data(), Data()]
        private var openChannels = 2
        private var status: Int32?
        private var stopped: (any Error)?
        private var continuation: CheckedContinuation<Output, any Error>?

        init(limit: Int) { self.limit = limit }

        func start(_ path: String, _ arguments: [String], timeout: TimeInterval, continuation: CheckedContinuation<Output, any Error>) {
            queue.async { [self] in
                if let stopped { return continuation.resume(throwing: stopped) }
                let pipes = [Pipe(), Pipe()]
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipes[0]
                process.standardError = pipes[1]
                process.terminationHandler = { [self] ended in
                    let status = ended.terminationStatus
                    queue.async { self.exited(status) }
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    return continuation.resume(throwing: Failure.notStarted(error.localizedDescription))
                }
                self.continuation = continuation
                for (index, pipe) in pipes.enumerated() {
                    try? pipe.fileHandleForWriting.close()
                    read(pipe.fileHandleForReading, index)
                }
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.end(Failure.timedOut) }
            }
        }

        func stop(_ reason: any Error) { queue.async { self.end(reason) } }

        private func read(_ handle: FileHandle, _ index: Int) {
            let channel = DispatchIO(type: .stream, fileDescriptor: handle.fileDescriptor, queue: queue) { _ in try? handle.close() }
            channel.setLimit(lowWater: 1)
            channels.append(channel)
            channel.read(offset: 0, length: .max, queue: queue) { [weak self] done, data, _ in
                guard let self else { return }
                // The rest is read, too, so that the program does not get stuck, but nobody needs it.
                if let data { kept[index].append(contentsOf: data.prefix(max(0, limit - kept[index].count))) }
                guard done else { return }
                openChannels -= 1
                if openChannels == 0, status != nil { finish() }
            }
        }

        private func end(_ reason: any Error) {
            guard stopped == nil, status == nil else { return }
            stopped = reason
            // It has not started yet, and will not.
            guard continuation != nil else { return }
            process.terminate()
            queue.asyncAfter(deadline: .now() + 0.3) { [self] in
                if status == nil, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }

        private func exited(_ status: Int32) {
            self.status = status
            // A program it left behind may keep the pipes open.
            if openChannels == 0 || stopped != nil { finish() } else { queue.asyncAfter(deadline: .now() + 0.25) { self.finish() } }
        }

        private func finish() {
            guard let continuation else { return }
            self.continuation = nil
            process.terminationHandler = nil
            for channel in channels { channel.close(flags: .stop) }
            if let stopped { return continuation.resume(throwing: stopped) }
            let texts = kept.map { String(decoding: $0, as: UTF8.self) }
            continuation.resume(returning: Output(status: status ?? -1, text: texts[0], errors: texts[1]))
        }
    }
}
