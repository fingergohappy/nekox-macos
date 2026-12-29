import Foundation

/// What is missing on this Mac before Axon answers.
public enum AxonNotice: Equatable, Sendable {
    case notInstalled
    /// With the path of the program that is there.
    case notRunning(program: String)

    static let installCommand = "curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh"

    /// What the user runs in a terminal to get on.
    func command(home: String = NSHomeDirectory()) -> String {
        switch self {
        case .notInstalled:
            return Self.installCommand
        case let .notRunning(program):
            // With its path, because ~/.local/bin is not in the PATH of a new Mac. "install" also starts a service that is only stopped.
            let isPlain = program.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-+@".contains($0)) }
            guard isPlain else { return "'\(program.replacingOccurrences(of: "'", with: "'\\''"))' service install" }
            let shown = program.hasPrefix(home + "/") ? "~" + program.dropFirst(home.count) : program
            return "\(shown) service install"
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
            return program().map { .notRunning(program: $0) } ?? .notInstalled
        } catch {
            return nil
        }
    }

    func program() -> String? {
        // An app does not get the PATH of the shell.
        let folders = ["\(home)/.local/bin", "\(home)/.cargo/bin"] + searchPath.split(separator: ":").map(String.init) + systemFolders
        return ([serviceProgram()].compactMap { $0 } + folders.map { "\($0)/axon" }).first {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    /// The one that the service starts, wherever it is.
    private func serviceProgram() -> String? {
        let file = URL(filePath: "\(home)/Library/LaunchAgents/com.axon.daemon.plist")
        guard let data = try? Data(contentsOf: file),
              let agent = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = (agent["ProgramArguments"] as? [String])?.first, (program as NSString).lastPathComponent == "axon"
        else { return nil }
        return program
    }
}
