import Foundation
import os
import TOMLKit

/// What is missing on this Mac before Axon answers.
public enum AxonNotice: Equatable, Sendable {
    case notInstalled
    /// With the path of the program that is there. `hasService` if there is a service that starts it.
    case notRunning(program: String, hasService: Bool = false)
    /// It answers, but not with the token that Nekox has, or without one.
    case refused

    static let installCommand = "curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh"

    /// What the user runs in a terminal to get on. Nil if that is of no help.
    func command(home: String = NSHomeDirectory()) -> String? {
        switch self {
        case .refused:
            return nil
        case .notInstalled:
            return Self.installCommand
        case let .notRunning(program, hasService):
            // With its path, because ~/.local/bin is not in the PATH of a new Mac. "install" would write a service anew that is only
            // stopped, and lose the config that it names.
            let arguments = hasService ? "service start" : "service install"
            let isPlain = program.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-+@".contains($0)) }
            guard isPlain else { return "'\(program.replacingOccurrences(of: "'", with: "'\\''"))' \(arguments)" }
            let shown = program.hasPrefix(home + "/") ? "~" + program.dropFirst(home.count) : program
            return "\(shown) \(arguments)"
        }
    }

    /// The section of the README about installing Axon.
    @MainActor static var guide: URL {
        URL(string: L10n.s(
            "https://github.com/fingergohappy/nekox-macos/blob/main/README.zh-CN.md#2-%E5%AE%89%E8%A3%85%E5%B9%B6%E5%90%AF%E5%8A%A8-axon-%E5%90%8E%E7%AB%AF%E6%8E%A8%E8%8D%90",
            "https://github.com/fingergohappy/nekox-macos#2-install--start-axon-recommended-backend"
        ))!
    }
}

/// Looks for Axon on this Mac without its help.
struct LocalAxon: Sendable {
    var home = NSHomeDirectory()
    var searchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    var systemFolders = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// The one that the connections ask for a token. Tests have a home of their own, and never read that of the user.
    static let own = OSAllocatedUnfairLock(initialState: LocalAxon(
        home: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? NSHomeDirectory() : "/var/empty"
    ))

    /// Nil when it lets Nekox in, and when that cannot be told.
    func notice(socket: String, token: String = "") -> AxonNotice? {
        do {
            let answer = try AxonRawFD.performUnixHTTP(
                socketPath: socket, method: "GET", pathAndQuery: AxonControlClient.tokenCheck,
                headers: headers(socket: socket, token: token), timeoutSeconds: 2
            )
            return answer.statusCode == 401 ? .refused : nil
        } catch let AxonTransportError.connectFailed(code, _) where code == ENOENT || code == ECONNREFUSED {
            if let program = serviceProgram() { return .notRunning(program: program, hasService: true) }
            return program().map { .notRunning(program: $0) } ?? .notInstalled
        } catch {
            return nil
        }
    }

    /// What goes with a request to a socket of this Mac. `token` is what the user has entered, and goes before that of Axon itself.
    /// Made anew for each request, because `axon pair` can change the token at any time. It is kept nowhere.
    func headers(socket: String, token: String) -> [String: String] {
        let token = token.isEmpty ? self.token(socket: socket) ?? "" : token
        return token.isEmpty ? [:] : ["Authorization": "Bearer \(token)"]
    }

    /// The one in the config of Axon, only for its usual socket. What is wrong with the config stays here: an error would quote it.
    private func token(socket: String) -> String? {
        let usual = "\(home)/\(AxonEndpoint.defaultSocketRelativePath)"
        guard socket == usual, isOwnSocket(usual),
              let text = try? String(contentsOfFile: configPath, encoding: .utf8), let config = try? TOMLTable(string: text),
              // With another socket it is the config of another Axon.
              config["unix_socket"].map({ $0.string.map { isSameFile(expand($0), usual) } ?? false }) ?? true,
              let token = config["auth_token"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              // It becomes a line of the request.
              !token.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return nil }
        return token
    }

    /// Not a link, which can lead to an Axon elsewhere, and not from another user.
    private func isOwnSocket(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK && info.st_uid == geteuid()
    }

    private func isSameFile(_ one: String, _ other: String) -> Bool {
        one == other || URL(filePath: one).resolvingSymlinksInPath() == URL(filePath: other).resolvingSymlinksInPath()
    }

    private func expand(_ path: String) -> String { path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path }

    /// As Axon finds it: what the service says, or the usual place.
    private var configPath: String {
        let service = service
        let arguments = (service?["ProgramArguments"] as? [String] ?? []).dropFirst()
        let named = arguments.firstIndex { $0 == "--config" || $0.hasPrefix("--config=") }.flatMap { at in
            arguments[at] == "--config" ? arguments[(at + 1)...].first : String(arguments[at].dropFirst("--config=".count))
        }
        if let named { return expand(named) }
        let ofEnvironment = (service?["EnvironmentVariables"] as? [String: String])?["AXON_CONFIG"] ?? ""
        return expand(ofEnvironment.isEmpty ? "~/.config/axon/config.toml" : ofEnvironment)
    }

    private var service: [String: Any]? {
        guard let data = try? Data(contentsOf: URL(filePath: "\(home)/Library/LaunchAgents/com.axon.daemon.plist")),
              let agent = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              agent["Label"] as? String == "com.axon.daemon"
        else { return nil }
        return agent
    }

    func program() -> String? {
        // An app does not get the PATH of the shell.
        let folders = ["\(home)/.local/bin", "\(home)/.cargo/bin"] + searchPath.split(separator: ":").map(String.init) + systemFolders
        return serviceProgram() ?? folders.map { "\($0)/axon" }.first(where: canRun)
    }

    private func canRun(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// The one that the service starts, wherever it is. The user is asked to run it, so its path has to be what it looks like.
    private func serviceProgram() -> String? {
        guard let program = (service?["ProgramArguments"] as? [String])?.first, (program as NSString).lastPathComponent == "axon",
              program.hasPrefix("/"),
              !program.unicodeScalars.contains(where: { [Unicode.GeneralCategory.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }),
              canRun(program)
        else { return nil }
        return program
    }
}
