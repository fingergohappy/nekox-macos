import Foundation

/// Where a template always opens, wherever the cursor is.
public struct AgentTemplatePlace: Codable, Sendable, Equatable {
    public var sessionId: String
    public var sessionName: String
    public var cwd: String

    public init(sessionId: String, sessionName: String, cwd: String) {
        self.sessionId = sessionId
        self.sessionName = sessionName
        self.cwd = cwd
    }

    public var label: String { "\(sessionName) · \(Self.abbreviated(cwd))" }

    /// Only the last part of the directory.
    public var shortLabel: String {
        let last = (cwd as NSString).lastPathComponent
        return "\(sessionName) · \(last.isEmpty ? cwd : last)"
    }

    /// The home directory of another host is not known here, only what it looks like.
    public static func abbreviated(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard path.hasPrefix("/"), parts.count >= 2, parts[0] == "home" || parts[0] == "Users" else { return path }
        return (["~"] + parts.dropFirst(2).map(String.init)).joined(separator: "/")
    }
}

/// A command with a first prompt, kept by the Axon of the host that runs it.
public struct AgentTemplate: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var command: String
    public var prompt: String
    public var params: [String]
    public var place: AgentTemplatePlace?

    public init(
        id: String,
        name: String,
        command: String,
        prompt: String = "",
        params: [String] = [],
        place: AgentTemplatePlace? = nil
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.prompt = prompt
        self.params = params
        self.place = place
    }
}

public struct AgentTemplateInput: Codable, Sendable, Equatable {
    public var name: String
    public var command: String
    public var prompt: String
    public var place: AgentTemplatePlace?
}

/// `{name}` in a prompt is a parameter. The rule is the one in Axon.
public enum TemplateText {
    public enum Piece: Equatable, Sendable {
        case text(String)
        case param(String)
    }

    public static func pieces(of prompt: String) -> [Piece] {
        let param = #/\{([\p{Alphabetic}_][\p{Alphabetic}\p{N}_\-]*)\}/#
        var found: [Piece] = []
        var start = prompt.startIndex
        for match in prompt.matches(of: param) {
            if start < match.range.lowerBound { found.append(.text(String(prompt[start ..< match.range.lowerBound]))) }
            found.append(.param(String(match.1)))
            start = match.range.upperBound
        }
        if start < prompt.endIndex { found.append(.text(String(prompt[start...]))) }
        return found
    }

    /// Each one once, in order.
    public static func params(in prompt: String) -> [String] {
        var names: [String] = []
        for case let .param(name) in pieces(of: prompt) where !names.contains(name) { names.append(name) }
        return names
    }
}
