import Foundation

/// The command that opens a Markdown document, as the user wrote it. No shell ever sees it: it is split into arguments first, and
/// only then do the host and the path take their places in them.
public struct OpenCommand: Equatable, Sendable {
    public enum Problem: Error, Equatable {
        case empty
        /// A quotation mark without the second one.
        case openQuote
        /// Without `{path}` the program would not know what to open.
        case noPath
        case noProgram(String)
        case notStarted(String, reason: String)
        /// Soon, and not with 0. The text is what it had to say first.
        case ended(String, code: Int32, text: String)
        case killed(String, signal: Int32)

        @MainActor public var message: String {
            switch self {
            case .empty: L10n.s("没有命令", "No command")
            case .openQuote: L10n.s("引号没有配对", "A quotation mark is missing")
            case .noPath: L10n.s("缺少 {path}", "{path} is missing")
            case let .noProgram(name): L10n.s("找不到 \(name)", "\(name) not found")
            case let .notStarted(name, reason): L10n.s("\(name) 无法启动：\(reason)", "\(name) could not start: \(reason)")
            case let .ended(name, code, ""): L10n.s("\(name) 退出，代码 \(code)", "\(name) exited with code \(code)")
            case let .ended(name, code, text): L10n.s("\(name) 退出，代码 \(code)：\(text)", "\(name) exited with code \(code): \(text)")
            case let .killed(name, signal): L10n.s("\(name) 意外退出，信号 \(signal)", "\(name) ended with signal \(signal)")
            }
        }
    }

    public static let host = "{host}"
    public static let path = "{path}"
    /// What comes with MarkPad.
    public static let markPad = "/Applications/MarkPad.app/Contents/Resources/markpad"

    public let words: [String]

    public init(_ text: String) throws(Problem) {
        words = try Self.split(text)
        guard !words.isEmpty else { throw .empty }
        guard words.dropFirst().contains(where: { $0.contains(Self.path) }) else { throw .noPath }
    }

    /// What the user knows it by. A program in an app goes by the name of the app.
    public var name: String {
        let parts = words[0].split(separator: "/").map(String.init)
        return parts.last { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } ?? parts.last ?? words[0]
    }

    /// Files of other machines need the host. A copy has no path, and neither has what is not the whole of one.
    func takes(_ location: DocumentLocation, isLocal: (String) -> Bool) -> Bool {
        guard case let .file(hostID, path) = location, path.hasPrefix("/"), !path.contains("\0") else { return false }
        guard words.dropFirst().contains(where: { $0.contains(Self.host) }) else { return isLocal(hostID) }
        // It comes from elsewhere, and must neither be an option nor end before the path begins.
        return !hostID.isEmpty && !hostID.hasPrefix("-") && !hostID.unicodeScalars.contains { ":/".unicodeScalars.contains($0) || $0.properties.generalCategory == .control }
    }

    /// What the program gets. A name that looks like a placeholder itself stays as it is.
    func arguments(host: String, path: String, home: String = NSHomeDirectory()) -> [String] {
        words.dropFirst().map { word in
            var result = "", rest = Self.expand(word, home: home)[...]
            while let next = [(Self.host, host), (Self.path, path)]
                .compactMap({ name, value in rest.range(of: name).map { (range: $0, value: value) } })
                .min(by: { $0.range.lowerBound < $1.range.lowerBound })
            {
                result += rest[..<next.range.lowerBound] + next.value
                rest = rest[next.range.upperBound...]
            }
            return result + rest
        }
    }

    private static func expand(_ word: String, home: String) -> String { word.hasPrefix("~/") ? home + word.dropFirst() : word }

    /// An app that is not started from a terminal knows few folders.
    static func folders(path: String, home: String) -> [String] {
        var folders: [String] = []
        for folder in path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"]
            where folder.hasPrefix("/") && !folders.contains(folder) { folders.append(folder) }
        return folders
    }

    static func program(_ word: String, in folders: [String], home: String) -> String? {
        let word = expand(word, home: home), files = FileManager.default
        func isFile(_ path: String) -> Bool {
            var isFolder: ObjCBool = false
            return files.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
        }
        if word.hasPrefix("/") { return isFile(word) ? word : nil }
        // There is no folder that it could be relative to.
        guard !word.contains("/") else { return nil }
        return folders.map { "\($0)/\(word)" }.first { isFile($0) && files.isExecutableFile(atPath: $0) }
    }

    /// Starts the program and returns once it has ended well, or is still there after `patience` seconds. It goes on by itself then.
    public func open(
        host: String, path: String, patience: TimeInterval = 5, environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws(Problem) {
        let home = environment["HOME"] ?? NSHomeDirectory(), folders = Self.folders(path: environment["PATH"] ?? "", home: home)
        guard let program = Self.program(words[0], in: folders, home: home) else { throw .noProgram(name) }
        var environment = ShellRunner.envWithoutTMUX(environment)
        // For what the program starts in turn.
        environment["PATH"] = folders.joined(separator: ":")
        switch await ProgramStart().run(program, arguments(host: host, path: path, home: home), environment: environment, patience: patience) {
        case .running, .ended(0, _): return
        case let .notStarted(error): throw .notStarted(name, reason: String(cString: strerror(error)))
        case let .ended(code, text): throw .ended(name, code: code, text: text)
        case let .killed(signal): throw .killed(name, signal: signal)
        }
    }

    /// Spaces separate, unless they are quoted. Nothing else means anything.
    static func split(_ text: String) throws(Problem) -> [String] {
        var words: [String] = [], word: String?, quote: Character?
        var rest = text[...]
        while let next = rest.popFirst() {
            switch (next, quote) {
            case ("\\", nil):
                if let escaped = rest.popFirst() { word = (word ?? "") + String(escaped) }
            case ("\\", "\"") where rest.first == "\"" || rest.first == "\\":
                word = (word ?? "") + String(rest.removeFirst())
            case ("'", nil), ("\"", nil):
                (quote, word) = (next, word ?? "")
            case (_, next?):
                quote = nil
            case (_, nil) where next.isWhitespace:
                if let done = word { words.append(done) }
                word = nil
            default:
                word = (word ?? "") + String(next)
            }
        }
        guard quote == nil else { throw .openQuote }
        return words + [word].compactMap(\.self)
    }
}
