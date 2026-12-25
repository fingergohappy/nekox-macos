import AppKit
import Carbon.HIToolbox
import Foundation

public struct TmuxKeyChord: Hashable, Sendable, CustomStringConvertible {
    public enum Key: Hashable, Sendable {
        case char(String)
        case function(Int)
        case up
        case down
        case left
        case right
        case space
        case tab
        case enter
        case escape
        case backspace
        case delete
        case home
        case end
        case pageUp
        case pageDown
    }

    public var key: Key
    public var control: Bool
    public var option: Bool
    public var shift: Bool

    public init(key: Key, control: Bool = false, option: Bool = false, shift: Bool = false) {
        self.key = key
        self.control = control
        self.option = option
        self.shift = shift
    }

    public var description: String {
        var parts: [String] = []
        if control { parts.append("C") }
        if option { parts.append("M") }
        if shift { parts.append("S") }
        switch key {
        case let .char(c): parts.append(c)
        case let .function(n): parts.append("F\(n)")
        case .up: parts.append("Up")
        case .down: parts.append("Down")
        case .left: parts.append("Left")
        case .right: parts.append("Right")
        case .space: parts.append("Space")
        case .tab: parts.append("Tab")
        case .enter: parts.append("Enter")
        case .escape: parts.append("Escape")
        case .backspace: parts.append("BSpace")
        case .delete: parts.append("DC")
        case .home: parts.append("Home")
        case .end: parts.append("End")
        case .pageUp: parts.append("PPage")
        case .pageDown: parts.append("NPage")
        }
        return parts.joined(separator: "-")
    }

    public static func parseTmuxKeyName(_ raw: String) -> TmuxKeyChord? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != "None" else { return nil }

        // Strip surrounding quotes if present (e.g. `"C-M-;"`).
        if text.count >= 2, text.first == "\"", text.last == "\"" {
            text = String(text.dropFirst().dropLast())
        }
        // Unescape leading tmux backslash (e.g. `\%`, `\"`, `\;`, `\{`, `\}`).
        if text.hasPrefix("\\"), text.count == 2 {
            text = String(text.dropFirst())
        }

        var control = false
        var option = false
        var shift = false

        while text.count > 2 {
            if text.hasPrefix("C-") {
                control = true
                text.removeFirst(2)
            } else if text.hasPrefix("M-") {
                option = true
                text.removeFirst(2)
            } else if text.hasPrefix("S-") {
                shift = true
                text.removeFirst(2)
            } else {
                break
            }
        }

        if text.hasPrefix("\\"), text.count == 2 {
            text = String(text.dropFirst())
        }

        let lower = text.lowercased()
        let key: Key
        switch lower {
        case "up": key = .up
        case "down": key = .down
        case "left": key = .left
        case "right": key = .right
        case "space": key = .space
        case "tab", "btab":
            if lower == "btab" { shift = true }
            key = .tab
        case "enter", "c-m", "return": key = .enter
        case "escape", "esc": key = .escape
        case "bspace", "backspace": key = .backspace
        case "dc", "delete": key = .delete
        case "home": key = .home
        case "end": key = .end
        case "ppage", "pageup": key = .pageUp
        case "npage", "pagedown": key = .pageDown
        default:
            if lower.hasPrefix("f"), let num = Int(lower.dropFirst()), (1...20).contains(num) {
                key = .function(num)
            } else if text.count == 1 {
                // Keep exact symbol/case so `"` vs `'`, `|` vs `\`, `v` vs `V` stay distinct.
                key = .char(text)
            } else {
                return nil
            }
        }

        return TmuxKeyChord(key: key, control: control, option: option, shift: shift)
    }

    public static func from(snapshot: KeyEventSnapshot) -> TmuxKeyChord? {
        let relevant: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let mods = snapshot.modifierFlags.intersection(relevant)
        // Command chords always belong to macOS / Nekox.
        guard !mods.contains(.command) else { return nil }

        let control = mods.contains(.control)
        let option = mods.contains(.option)
        var shift = mods.contains(.shift)
        let keyCode = Int(snapshot.keyCode)

        let key: Key
        switch keyCode {
        case kVK_F1: key = .function(1)
        case kVK_F2: key = .function(2)
        case kVK_F3: key = .function(3)
        case kVK_F4: key = .function(4)
        case kVK_F5: key = .function(5)
        case kVK_F6: key = .function(6)
        case kVK_F7: key = .function(7)
        case kVK_F8: key = .function(8)
        case kVK_F9: key = .function(9)
        case kVK_F10: key = .function(10)
        case kVK_F11: key = .function(11)
        case kVK_F12: key = .function(12)
        case kVK_UpArrow: key = .up
        case kVK_DownArrow: key = .down
        case kVK_LeftArrow: key = .left
        case kVK_RightArrow: key = .right
        case kVK_Space: key = .space
        case kVK_Tab: key = .tab
        case kVK_Return, kVK_ANSI_KeypadEnter: key = .enter
        case kVK_Escape: key = .escape
        case kVK_Delete: key = .backspace
        case kVK_ForwardDelete: key = .delete
        case kVK_Home: key = .home
        case kVK_End: key = .end
        case kVK_PageUp: key = .pageUp
        case kVK_PageDown: key = .pageDown
        default:
            if let ch = snapshot.charactersIgnoringModifiers, ch.count == 1 {
                // For shifted punctuation (e.g. `%`, `"`, `{`, `}`), tmux binds the produced character directly without `S-`.
                let isLetter = ch.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
                if !isLetter && shift {
                    shift = false
                }
                let normalized = isLetter ? ch.lowercased() : ch
                key = .char(normalized)
            } else {
                return nil
            }
        }

        // Ignore redundant shift flag when matching tmux `C-M-r` vs `C-M-S-r` letters; keep explicit shift.
        return TmuxKeyChord(key: key, control: control, option: option, shift: shift)
    }

    public func terminalInputBytes() -> Data? {
        var bytes: [UInt8] = []
        if option {
            bytes.append(0x1B)
        }
        switch key {
        case let .char(str):
            guard let scalar = str.unicodeScalars.first, str.unicodeScalars.count == 1 else {
                return nil
            }
            if control {
                let value = scalar.value
                if value >= 0x61 && value <= 0x7A { // a-z
                    bytes.append(UInt8(value - 0x60))
                } else if value >= 0x41 && value <= 0x5A { // A-Z
                    bytes.append(UInt8(value - 0x40))
                } else if value >= 0x40 && value <= 0x5F { // @ [ \ ] ^ _
                    bytes.append(UInt8(value - 0x40))
                } else if value == 0x20 { // space
                    bytes.append(0x00)
                } else if value == 0x3F { // ?
                    bytes.append(0x7F)
                } else {
                    return nil
                }
            } else {
                let s = shift ? str.uppercased() : str
                bytes.append(contentsOf: s.utf8)
            }
        case .space:
            bytes.append(control ? 0x00 : 0x20)
        case .tab:
            bytes.append(0x09)
        case .enter:
            bytes.append(0x0D)
        case .escape:
            bytes.append(0x1B)
        case .backspace:
            bytes.append(0x7F)
        default:
            return nil
        }
        return Data(bytes)
    }
}

public enum TmuxParsedAction: Sendable, Equatable {
    case sendPrefix
    case selectPane(TmuxPaneDirection)
    case lastPane
    case rawCommand(String)
}

public struct TmuxKeyBinding: Sendable, Equatable {
    public let chord: TmuxKeyChord
    public let repeatable: Bool
    public let action: TmuxParsedAction

    public init(chord: TmuxKeyChord, repeatable: Bool, action: TmuxParsedAction) {
        self.chord = chord
        self.repeatable = repeatable
        self.action = action
    }
}

public struct TmuxKeymap: Sendable, Equatable {
    private static let safeCommands: Set<String> = [
        "split-window",
        "resize-pane",
        "kill-pane",
        "swap-pane",
        "rotate-window",
        "select-layout",
        "break-pane",
        "join-pane",
        "new-window",
    ]

    public let prefix: TmuxKeyChord?
    public let prefix2: TmuxKeyChord?
    public let prefixBindings: [TmuxKeyChord: TmuxKeyBinding]
    public let rootBindings: [TmuxKeyChord: TmuxKeyBinding]

    public init(
        prefix: TmuxKeyChord? = nil,
        prefix2: TmuxKeyChord? = nil,
        prefixBindings: [TmuxKeyChord: TmuxKeyBinding] = [:],
        rootBindings: [TmuxKeyChord: TmuxKeyBinding] = [:]
    ) {
        self.prefix = prefix
        self.prefix2 = prefix2
        self.prefixBindings = prefixBindings
        self.rootBindings = rootBindings
    }

    public func isPrefix(_ chord: TmuxKeyChord) -> Bool {
        chord == prefix || (prefix2 != nil && chord == prefix2)
    }

    public static func parse(
        prefixRaw: String,
        prefix2Raw: String,
        prefixKeysRaw: String,
        rootKeysRaw: String
    ) -> TmuxKeymap {
        let prefix = TmuxKeyChord.parseTmuxKeyName(prefixRaw)
        let prefix2 = TmuxKeyChord.parseTmuxKeyName(prefix2Raw)
        let prefixBindings = parseTable(prefixKeysRaw, isRootTable: false)
        let rootBindings = parseTable(rootKeysRaw, isRootTable: true)
        return TmuxKeymap(
            prefix: prefix,
            prefix2: prefix2,
            prefixBindings: prefixBindings,
            rootBindings: rootBindings
        )
    }

    /// Injects the pane as the target, right after the tmux subcommand, unless the command already names one.
    public static func commandWithTarget(_ command: String, paneID: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, DiscoveryScripts.isValidPaneID(paneID) else { return trimmed }
        if trimmed.hasPrefix("if-shell") || trimmed.hasPrefix("run-shell") || trimmed.hasPrefix("display-") || trimmed.hasPrefix("command-prompt") {
            return trimmed
        }
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let subcommand = parts.first else { return trimmed }
        let rest = parts.count > 1 ? String(parts[1]) : ""
        // `break-pane` names the pane with `-s`; its `-t` is the destination window.
        let flag = subcommand == "break-pane" || subcommand == "breakp" ? "-s" : "-t"
        let paddedRest = " \(rest) "
        if paddedRest.contains(" \(flag) ") {
            return trimmed
        }
        if rest.isEmpty {
            return "\(subcommand) \(flag) \(paneID)"
        }
        return "\(subcommand) \(flag) \(paneID) \(rest)"
    }

    /// Moves a pane beside another one, or into a new window. `-d` leaves other attached clients where they are.
    public static func movePaneCommand(paneID: String, besidePaneID destination: String?) -> String? {
        guard DiscoveryScripts.isValidPaneID(paneID) else { return nil }
        guard let destination else { return "break-pane -d -s \(paneID)" }
        guard DiscoveryScripts.isValidPaneID(destination) else { return nil }
        return "join-pane -d -h -s \(paneID) -t \(destination)"
    }

    // MARK: - Bind-key Parsing

    private static func parseTable(_ raw: String, isRootTable: Bool) -> [TmuxKeyChord: TmuxKeyBinding] {
        var result: [TmuxKeyChord: TmuxKeyBinding] = [:]

        raw.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("bind-key ") else { return }

            guard let parsed = parseBindKeyLine(trimmed) else { return }
            let keyToken = parsed.keyToken
            if isRootTable {
                let lowerKey = keyToken.lowercased()
                if lowerKey.contains("mouse")
                    || lowerKey.contains("wheel")
                    || lowerKey.contains("border")
                    || lowerKey.contains("status")
                {
                    return
                }
            }

            guard let chord = TmuxKeyChord.parseTmuxKeyName(keyToken) else { return }
            // Never hijack plain Option+<key> in `-T root` so shell word motion and Nekox Opt+H/L stay intact.
            if isRootTable && chord.option && !chord.control {
                return
            }

            guard let action = parseAction(parsed.command, isRootTable: isRootTable) else { return }
            result[chord] = TmuxKeyBinding(chord: chord, repeatable: parsed.repeatable, action: action)
        }

        return result
    }

    private static func parseBindKeyLine(_ line: String) -> (repeatable: Bool, keyToken: String, command: String)? {
        var rest = Substring(line.dropFirst("bind-key".count))
        var repeatable = false

        func skipSpaces() {
            while let first = rest.first, first == " " || first == "\t" {
                rest.removeFirst()
            }
        }

        func readToken() -> String? {
            skipSpaces()
            guard !rest.isEmpty else { return nil }
            if rest.first == "\"" {
                rest.removeFirst()
                var token = ""
                var escaped = false
                while let ch = rest.first {
                    rest.removeFirst()
                    if escaped {
                        token.append(ch)
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == "\"" {
                        return token
                    } else {
                        token.append(ch)
                    }
                }
                return token
            }
            var token = ""
            while let ch = rest.first, ch != " ", ch != "\t" {
                token.append(ch)
                rest.removeFirst()
            }
            return token.isEmpty ? nil : token
        }

        while true {
            skipSpaces()
            if rest.hasPrefix("-r ") {
                repeatable = true
                rest.removeFirst(2)
            } else if rest.hasPrefix("-T ") {
                rest.removeFirst(2)
                _ = readToken() // table name
            } else if rest.hasPrefix("-N ") {
                rest.removeFirst(2)
                _ = readToken() // note string
            } else {
                break
            }
        }

        guard let keyToken = readToken() else { return nil }
        skipSpaces()
        let command = String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        return (repeatable, keyToken, command)
    }

    private static func parseAction(_ command: String, isRootTable: Bool) -> TmuxParsedAction? {
        // Ignore interactive menus / prompts / popups / shell toggles that don't translate over Control Mode directly.
        if command.hasPrefix("display-menu")
            || command.hasPrefix("display-popup")
            || command.hasPrefix("command-prompt")
            || command.hasPrefix("run-shell")
            || command.hasPrefix("switch-client")
            || command.hasPrefix("choose-tree")
            || command.hasPrefix("clock-mode")
            || command.hasPrefix("copy-mode")
        {
            return nil
        }

        let tokens = command.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let sub = tokens.first else { return nil }

        if sub == "send-prefix" && !isRootTable {
            return .sendPrefix
        }
        if sub == "last-pane" {
            return .lastPane
        }
        if sub == "select-pane" {
            if tokens.contains("-L") { return .selectPane(.left) }
            if tokens.contains("-R") { return .selectPane(.right) }
            if tokens.contains("-U") { return .selectPane(.up) }
            if tokens.contains("-D") { return .selectPane(.down) }
            return nil
        }
        if sub == "if-shell" && (command.contains("resize-pane") || command.contains("split-window")) {
            return .rawCommand(command)
        }
        if safeCommands.contains(sub) {
            return .rawCommand(command)
        }
        return nil
    }
}
