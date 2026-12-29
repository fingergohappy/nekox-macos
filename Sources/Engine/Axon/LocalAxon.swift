import Foundation

/// What is missing on this Mac before Axon answers.
public enum AxonNotice: Equatable, Sendable {
    case notInstalled
    /// With the path of the program that is there. `hasService` if there is a service that starts it.
    case notRunning(program: String, hasService: Bool = false)

    static let installCommand = "curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh"

    /// What the user runs in a terminal to get on.
    func command(home: String = NSHomeDirectory()) -> String {
        switch self {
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

    /// Nil when it answers, and when that cannot be told.
    func notice(socket: String) -> AxonNotice? {
        do {
            try AxonRawFD.connectUnix(path: socket).close()
            return nil
        } catch let AxonTransportError.connectFailed(code, _) where code == ENOENT || code == ECONNREFUSED {
            if let program = serviceProgram() { return .notRunning(program: program, hasService: true) }
            return program().map { .notRunning(program: $0) } ?? .notInstalled
        } catch {
            return nil
        }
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
        let file = URL(filePath: "\(home)/Library/LaunchAgents/com.axon.daemon.plist")
        guard let data = try? Data(contentsOf: file),
              let agent = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              agent["Label"] as? String == "com.axon.daemon",
              let program = (agent["ProgramArguments"] as? [String])?.first, (program as NSString).lastPathComponent == "axon",
              program.hasPrefix("/"),
              !program.unicodeScalars.contains(where: { [Unicode.GeneralCategory.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }),
              canRun(program)
        else { return nil }
        return program
    }
}
