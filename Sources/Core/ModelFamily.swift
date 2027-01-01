import Foundation

/// Who has made a model.
public enum ModelFamily: String, CaseIterable, Sendable {
    case claude, gpt, gemini, deepseek, grok, kimi, qwen

    /// How the names of its models begin.
    private var names: [String] {
        switch self {
        case .claude: ["claude", "opus", "sonnet", "haiku", "fable"]
        case .gpt: ["gpt", "chatgpt", "codex"]
        case .gemini: ["gemini"]
        case .deepseek: ["deepseek"]
        case .grok: ["grok"]
        case .kimi: ["kimi", "moonshot"]
        case .qwen: ["qwen", "qwq"]
        }
    }

    /// Nil if the name does not tell. Providers in front of it do not count: they also offer the models of others.
    public init?(model: String) {
        let name = model.lowercased().split(separator: "/", omittingEmptySubsequences: false).last ?? ""
        let words = name.split { !($0.isLetter || $0.isNumber) }
        for word in words {
            if let family = Self.allCases.first(where: { $0.names.contains { word.hasPrefix($0) } }) {
                self = family
                return
            }
            // o1, o3, o4-mini
            if word.count == 2, word.first == "o", word.last?.isNumber == true {
                self = .gpt
                return
            }
        }
        return nil
    }

    /// Of an agent that has not started yet, from its command alone. Nil if only the agent itself knows.
    public init?(command: String) {
        var words = Self.words(of: command)[...]
        var model: String?
        var isElsewhere = false
        while let word = words.first, word == "env" || word.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*=.*/#) != nil {
            if word.hasPrefix("ANTHROPIC_MODEL=") { model = String(word.dropFirst("ANTHROPIC_MODEL=".count)) }
            if word.hasPrefix("ANTHROPIC_BASE_URL=") || word.hasPrefix("OPENAI_BASE_URL=") { isElsewhere = true }
            words.removeFirst()
        }
        guard let program = words.popFirst(), let agent = Agent(program: program) else { return nil }
        while let word = words.popFirst(), word != "--" {
            switch word {
            case "--model", "-m": model = words.popFirst() ?? ""
            case "-c", "--config":
                if agent == .codex, let value = words.first, value.hasPrefix("model=") { model = String(value.dropFirst("model=".count)) }
            default: if word.hasPrefix("--model=") { model = String(word.dropFirst("--model=".count)) }
            }
        }
        let family = model.map { ModelFamily(model: $0) } ?? (isElsewhere ? nil : agent.own)
        guard let family else { return nil }
        self = family
    }

    /// Whether the command starts an agent, known model or not.
    public static func isAgent(command: String) -> Bool {
        words(of: command).first { $0 != "env" && $0.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*=.*/#) == nil }.flatMap { Agent(program: $0) } != nil
    }

    private enum Agent {
        case claude, codex, gemini, other

        /// Short names are those that users give to Claude Code and Codex, as `cl`, `cltt` or `cx`. These are other programs.
        private static let others: Set<String> = ["clj", "cls", "clip", "cloc", "clid", "clex", "cxx"]

        init?(program: String) {
            let name = (program as NSString).lastPathComponent.lowercased(), isShort = name.count <= 4 && !Self.others.contains(name)
            switch name {
            case _ where name.contains("claude") || isShort && name.hasPrefix("cl"): self = .claude
            case _ where name.hasPrefix("codex") || isShort && name.hasPrefix("cx"): self = .codex
            case "gemini": self = .gemini
            case "pi", "opencode": self = .other
            case _ where name.hasPrefix("agy") || name.hasPrefix("pi-"): self = .other
            default: return nil
            }
        }

        /// What it takes if nobody says otherwise, for one that has only models of its own.
        var own: ModelFamily? {
            switch self {
            case .claude: .claude
            case .codex: .gpt
            case .gemini: .gemini
            case .other: nil
            }
        }
    }

    /// As a shell takes them, without what it would put in.
    private static func words(of command: String) -> [String] {
        var words: [String] = [], word: String?, quote: Character?, isEscaped = false
        for character in command {
            if isEscaped {
                word = (word ?? "") + String(character)
                isEscaped = false
            } else if character == "\\", quote != "'" {
                isEscaped = true
            } else if let open = quote {
                if character == open { quote = nil } else { word = (word ?? "") + String(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                word = word ?? ""
            } else if character.isWhitespace {
                if let done = word { words.append(done) }
                word = nil
            } else {
                word = (word ?? "") + String(character)
            }
        }
        if let word { words.append(word) }
        return words
    }
}

extension ModelFamily {
    /// Axon says which model answers. Until then a program with models of its own tells it.
    init?(running item: AgentItem) {
        if item.model.isEmpty { self.init(command: item.provider.rawValue) } else { self.init(model: item.model) }
    }
}

extension Skin.Mood {
    /// As the dot in the sidebar.
    init(of item: AgentItem) {
        self = item.isWaitingForConfirmation ? .ask : item.isUnreadCompletion ? .done : item.state == .running ? .work : .awake
    }

    /// Of several together: what the user has to do comes first, then what is not over yet.
    init(ofAll items: [AgentItem]) {
        let moods = items.map { Self(of: $0) }
        self = [.ask, .work, .done].first { moods.contains($0) } ?? .awake
    }
}
