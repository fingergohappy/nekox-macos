import AppKit
import Foundation

/// Runs one program in a process group of its own, so that a stop also reaches what the program has started.
enum DesktopProgram {
    struct Result: Sendable {
        var status: Int32
        var output: String
        var error: String
    }

    static let maxOutput = 1024 * 1024

    private final class Child: @unchecked Sendable {
        private let lock = NSLock()
        private var pid: pid_t?
        private var isStopped = false

        /// False when it is to stop already.
        func started(_ pid: pid_t) -> Bool {
            lock.withLock {
                self.pid = pid
                return !isStopped
            }
        }

        /// From here on the number can belong to another process. Those that it has started and that do not listen to a stop go now.
        func ended() {
            lock.withLock {
                if isStopped, let pid { kill(-pid, SIGKILL) }
                pid = nil
            }
        }

        func signal(_ signal: Int32) {
            lock.withLock {
                isStopped = true
                if let pid { kill(-pid, signal) }
            }
        }
    }

    /// Input and output are files: nothing has to be read while it runs, and a process it leaves behind does not keep this waiting.
    static func run(_ path: String, _ arguments: [String], input: String = "") async throws -> Result {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-desktop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["in", "out", "err"].map { folder.appendingPathComponent($0) }
        try Data(input.utf8).write(to: files[0])

        let child = Child()
        let status: Int32 = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let pid = try spawn(path, arguments, files: files.map(\.path))
            if !child.started(pid) { child.signal(SIGKILL) }
            return await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    // Leaves the process in the table, so that its number is still its own while a signal can be sent.
                    var info = siginfo_t()
                    while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
                    child.ended()
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) == -1, errno == EINTR {}
                    done.resume(returning: status & 0x7F == 0 ? (status >> 8) & 0xFF : -1)
                }
            }
        } onCancel: {
            child.signal(SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { child.signal(SIGKILL) }
        }
        try Task.checkCancellation()
        return Result(status: status, output: try text(files[1]), error: try text(files[2]))
    }

    static func text(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxOutput + 1) ?? Data()
        let text = String(decoding: data.prefix(maxOutput), as: UTF8.self)
        return data.count > maxOutput ? text + "\n[truncated]" : text
    }

    private static func spawn(_ path: String, _ arguments: [String], files: [String]) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, files[0], O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, files[1], O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, files[2], O_WRONLY | O_CREAT | O_TRUNC, 0o600)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var signals = sigset_t()
        sigemptyset(&signals)
        for signal in [SIGPIPE, SIGTERM, SIGINT, SIGHUP, SIGCHLD] { sigaddset(&signals, signal) }
        posix_spawnattr_setsigdefault(&attributes, &signals)
        // The threads of Swift block most signals, and the program would inherit that.
        var blocked = sigset_t()
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, path, &actions, &attributes, &argv, environ)
        guard error == 0 else { throw DesktopError(.failed, "The program could not be started (\(error)).") }
        return pid
    }
}

struct DesktopApps: DesktopLauncher {
    @MainActor
    func locate(_ opening: DesktopOpening) throws -> DesktopLocated {
        let workspace = NSWorkspace.shared
        switch opening {
        case let .app(name):
            guard let application = Self.application(named: name) else { throw DesktopError(.notFound, "There is no such app.") }
            return Self.located(application, link: nil)
        case var .url(url):
            if url.isFileURL {
                guard ["", "localhost"].contains(url.host() ?? "") else { throw DesktopError(.invalid, "The file is not on this Mac.") }
                // What counts is what a link leads to.
                url = url.resolvingSymlinksInPath()
                guard FileManager.default.fileExists(atPath: url.path) else { throw DesktopError(.notFound, "There is no such file.") }
                if url.pathExtension.lowercased() == "app" { return Self.located(url, link: nil) }
            }
            guard let application = workspace.urlForApplication(toOpen: url) else { throw DesktopError(.notFound, "No app opens this.") }
            return Self.located(application, link: url)
        }
    }

    private static func located(_ application: URL, link: URL?) -> DesktopLocated {
        let name = FileManager.default.displayName(atPath: application.path).replacing(/\.app$/, with: "")
        return DesktopLocated(
            app: DesktopApp(pid: 0, bundleID: Bundle(url: application)?.bundleIdentifier ?? "", name: name), application: application, link: link
        )
    }

    /// By identifier, or by name in the usual folders, also by the name that Finder shows in the language of the user.
    @MainActor
    private static func application(named name: String) -> URL? {
        if name.contains("."), let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return found }
        let wanted = name.lowercased().replacing(/\.app$/, with: "")
        let files = FileManager.default
        let folders = [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            "/System/Library/CoreServices", NSHomeDirectory() + "/Applications",
        ]
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
        let installed = folders.flatMap { folder in
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: folder + "/" + $0) }
        }
        return (running + installed).first { url in
            [url.lastPathComponent, files.displayName(atPath: url.path)].contains { $0.lowercased().replacing(/\.app$/, with: "") == wanted }
        }
    }

    func open(_ located: DesktopLocated, pass: DesktopPass) async throws {
        try pass.check()
        let setup = NSWorkspace.OpenConfiguration()
        do {
            // With the app that was looked up, so that it is the one the user was asked about.
            if let link = located.link {
                _ = try await NSWorkspace.shared.open([link], withApplicationAt: located.application, configuration: setup)
            } else {
                _ = try await NSWorkspace.shared.openApplication(at: located.application, configuration: setup)
            }
        } catch {
            throw DesktopError(.failed, "macOS could not open it.")
        }
    }

    func runShortcut(_ name: String, input: String?, pass: DesktopPass) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-shortcut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("output.txt")
        var arguments = ["run", "--output-path", output.path, "--output-type", "public.utf8-plain-text"]
        if let input {
            let file = folder.appendingPathComponent("input.txt")
            try Data(input.utf8).write(to: file)
            arguments += ["--input-path", file.path]
        }
        try pass.check()
        // A name can start with a dash.
        let result = try await DesktopProgram.run("/usr/bin/shortcuts", arguments + ["--", name])
        guard result.status == 0 else {
            throw result.error.localizedCaseInsensitiveContains("find shortcut")
                ? DesktopError(.notFound, "There is no such shortcut.") : DesktopError(.failed, "The shortcut failed.")
        }
        // Without a result there is no file.
        return (try? DesktopProgram.text(output)) ?? ""
    }

    func runScript(_ source: String, pass: DesktopPass) async throws -> String {
        try pass.check()
        let result = try await DesktopProgram.run("/usr/bin/osascript", ["-"], input: source)
        guard result.status == 0 else { throw Self.scriptError(result.error) }
        return result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
    }

    /// Only place and number: the text can name what is on the screen.
    static func scriptError(_ text: String) -> DesktopError {
        let number = text.firstMatch(of: /\((-?\d+)\)\s*$/).map { String($0.1) }
        if number == "-1743" { return DesktopError(.permission, "macOS does not allow Nekox to control that app (Automation).") }
        if number == "-25211" || number == "-1719" && text.contains("assistive") { return .missing(.accessibility) }
        let place = text.firstMatch(of: #/(?:^|\s)(\d+:\d+): /#).map { " at \($0.1)" } ?? ""
        return DesktopError(.failed, "The script failed\(place)" + (number.map { " with error \($0)." } ?? "."))
    }
}
