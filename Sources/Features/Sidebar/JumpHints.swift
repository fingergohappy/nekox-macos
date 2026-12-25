import AppKit
import Carbon.HIToolbox

/// Two-letter labels on the sidebar rows, like vim-sneak: Option shows them, typing one opens that agent.
/// Labels belong to the rows that were there when Option was pressed, so they never change while typing.
public struct JumpHints: Equatable, Sendable {
    public enum Key: Equatable {
        case letter(Character)
        case cancel
        case other
    }

    public enum Outcome: Equatable {
        /// Wait for the second letter.
        case typed
        case jump(rowID: String)
        case cancelled
    }

    /// Easy keys first. H and L are left out: Option+H and Option+L move the focus.
    private static let letters = Array("asdfgjkeruionmcvwtypbqxz")
    private static let keyCodes: [Int: Character] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
    ]

    private let labels: [String: String]
    private var first: Character?

    public init?(rowIDs: [String]) {
        guard !rowIDs.isEmpty else { return nil }
        // As few different letters as possible, so that labels stay on the home row.
        let count = Self.letters.indices.first { ($0 + 1) * ($0 + 1) >= rowIDs.count && $0 >= 6 }.map { $0 + 1 } ?? Self.letters.count
        var labels: [String: String] = [:]
        for (index, id) in rowIDs.prefix(count * count).enumerated() {
            labels[id] = String([Self.letters[index / count], Self.letters[index % count]])
        }
        self.labels = labels
    }

    /// The letters still to type for a row. Nil when it has no label or the first letter ruled it out.
    public func label(for rowID: String) -> String? {
        guard let label = labels[rowID] else { return nil }
        guard let first else { return label }
        return label.first == first ? String(label.dropFirst()) : nil
    }

    /// Goes by key position, so an input method or the Option key does not change the letter.
    public static func key(for snapshot: KeyEventSnapshot) -> Key {
        let mods = snapshot.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods.isSubset(of: .option) else { return .other }
        if Int(snapshot.keyCode) == kVK_Escape { return .cancel }
        return keyCodes[Int(snapshot.keyCode)].map(Key.letter) ?? .other
    }

    public mutating func type(_ letter: Character) -> Outcome {
        guard let first else {
            guard labels.values.contains(where: { $0.first == letter }) else { return .cancelled }
            self.first = letter
            return .typed
        }
        let label = String([first, letter])
        return labels.first { $0.value == label }.map { .jump(rowID: $0.key) } ?? .cancelled
    }
}
