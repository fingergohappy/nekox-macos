import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// What can be done on this Mac, whoever asks for it. Points and frames are on the screen, from the upper left corner of the
/// main display.
enum DesktopAction: Equatable, Sendable {
    case status
    case windows
    case screenshot(DesktopShot)
    case tree(windowID: CGWindowID?, depth: Int?)
    case press(DesktopElementID, action: String?)
    case set(DesktopElementID, text: String)
    case click(CGPoint, button: DesktopMouseButton, count: Int)
    case scroll(CGPoint, dx: Double, dy: Double)
    case type(String)
    case key(DesktopKey)
    case open(DesktopOpening)
    case shortcut(name: String, input: String?)
    case script(String)

    /// It only looks.
    var isReading: Bool {
        switch self {
        case .status, .windows, .screenshot, .tree: true
        case .press, .set, .click, .scroll, .type, .key, .open, .shortcut, .script: false
        }
    }

    /// What the caller has written.
    var texts: [String] {
        switch self {
        case let .press(_, action): [action ?? ""]
        case let .set(_, text), let .type(text), let .script(text), let .open(.app(text)): [text]
        case let .open(.url(url)): [url.absoluteString]
        case let .shortcut(name, input): [name, input ?? ""]
        case .status, .windows, .screenshot, .tree, .click, .scroll, .key: []
        }
    }

    var permission: DesktopPermission? {
        switch self {
        // Without it there are no titles, and nobody would notice.
        case .windows, .screenshot: .screen
        case .tree, .press, .set, .click, .scroll, .type, .key: .accessibility
        case .status, .open, .shortcut, .script: nil
        }
    }
}

enum DesktopShot: Equatable, Sendable {
    case frontWindow
    case window(CGWindowID)
    /// 1 is the main display.
    case display(Int)
}

struct DesktopElementID: Equatable, Sendable {
    var snapshot: String
    var id: String
}

enum DesktopMouseButton: String, Sendable {
    case left, right, middle
}

enum DesktopOpening: Equatable, Sendable {
    /// By its name or bundle identifier.
    case app(String)
    case url(URL)
}

/// `cmd+shift+p`. Unlike the shortcuts of Nekox it may be a key alone. The keys are those of a US keyboard.
struct DesktopKey: Hashable, Sendable {
    var code: UInt16
    var command = false
    var option = false
    var control = false
    var shift = false
    var name: String

    static let returnKey = DesktopKey(code: UInt16(kVK_Return), name: "return")
    static let tab = DesktopKey(code: UInt16(kVK_Tab), name: "tab")

    private static let others: [String: Int] = [
        "forwarddelete": kVK_ForwardDelete,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
    ]

    init(code: UInt16, command: Bool = false, option: Bool = false, control: Bool = false, shift: Bool = false, name: String) {
        (self.code, self.command, self.option, self.control, self.shift, self.name) = (code, command, option, control, shift, name)
    }

    init?(parsing text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, let code = Self.others[key].map(UInt16.init) ?? KeyShortcut.keyCode(forConfigToken: key) else { return nil }
        self.init(code: code, name: key)
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command": command = true
            case "opt", "option", "alt": option = true
            case "ctrl", "control": control = true
            case "shift": shift = true
            default: return nil
            }
        }
    }

    var text: String {
        ((control ? ["ctrl"] : []) + (option ? ["opt"] : []) + (shift ? ["shift"] : []) + (command ? ["cmd"] : []) + [name]).joined(separator: "+")
    }

    /// Presses the button that has the focus, or the default one.
    var isConfirming: Bool {
        [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space].contains(Int(code))
    }

    var isReturn: Bool { [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(code)) }
    var isDeleting: Bool { [kVK_Delete, kVK_ForwardDelete].contains(Int(code)) }

    /// Goes somewhere and changes nothing.
    var isMoving: Bool {
        [
            kVK_Tab, kVK_Escape, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
        ].contains(Int(code))
    }

    /// In many apps it deletes, empties the trash, sends, closes without saving or logs out.
    var isRisky: Bool {
        if isDeleting { return command }
        if isReturn { return command || control }
        guard command, !control else { return false }
        // Cmd-D is Don't Save in a dialog, and with Shift it sends a mail.
        return Int(code) == kVK_ANSI_D || Int(code) == kVK_ANSI_Q && shift
    }

    func matches(_ shortcut: KeyShortcut) -> Bool {
        code == shortcut.keyCode && command == shortcut.command && option == shortcut.option
            && control == shortcut.control && shift == shortcut.shift
    }
}

/// Text as the pieces a keyboard event can carry. Return and Tab are keys: as characters many apps ignore them.
enum DesktopTyping: Equatable {
    case text(String)
    case key(DesktopKey)

    /// More than that in one event is lost.
    static let limit = 20
    /// More than anybody reads before allowing it.
    static let maxLength = 20000

    static func pieces(of text: String) -> [DesktopTyping] {
        var pieces: [DesktopTyping] = []
        var run = ""
        func flush() {
            if !run.isEmpty { pieces.append(.text(run)) }
            run = ""
        }
        for character in text {
            if character.isNewline || character == "\t" {
                flush()
                pieces.append(.key(character == "\t" ? .tab : .returnKey))
                continue
            }
            if run.utf16.count + character.utf16.count > limit { flush() }
            run.append(character)
        }
        flush()
        return pieces
    }

    /// Escape and the like are keys, and a terminal takes them for commands.
    static func hasControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control && !"\n\r\t".unicodeScalars.contains($0) }
    }
}

/// Who asks. A permission to act belongs to `id`.
struct DesktopCaller: Equatable, Sendable, Identifiable {
    /// Empty when the caller cannot be told from others. Then every action is asked for.
    var id: String
    var name: String
    var machine: String
    var provider: String
}

enum DesktopPermission: String, CaseIterable, Sendable {
    case screen
    case accessibility
}

struct DesktopError: Error, Equatable, Sendable {
    enum Code: String, Sendable {
        case disabled, denied, permission, stale, cancelled, invalid, failed
        case notConfirmed = "not_confirmed"
        case notFound = "not_found"
    }

    var code: Code
    /// For the agent. One sentence in English, without anything that is on the screen.
    var message: String

    init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    static let cancelled = DesktopError(.cancelled, "The call was cancelled.")
    static let ownControl = DesktopError(.denied, "Only the user can operate the controls that allow or stop desktop control.")

    static func missing(_ permission: DesktopPermission) -> DesktopError {
        switch permission {
        case .screen: DesktopError(.permission, "Nekox lacks the Screen Recording permission of macOS.")
        case .accessibility: DesktopError(.permission, "Nekox lacks the Accessibility permission of macOS.")
        }
    }
}

// MARK: - Results

struct DesktopFrame: Codable, Equatable, Sendable {
    var x, y, width, height: Double

    init(_ rect: CGRect) {
        (x, y, width, height) = (rect.minX, rect.minY, rect.width, rect.height)
    }
}

struct DesktopPermissions: Codable, Equatable, Sendable {
    var screen = false
    var accessibility = false

    func has(_ permission: DesktopPermission) -> Bool {
        switch permission {
        case .screen: screen
        case .accessibility: accessibility
        }
    }
}

struct DesktopStatus: Codable, Equatable, Sendable {
    var enabled: Bool
    var permissions: DesktopPermissions
    var isLocked: Bool
    var frontApp: String
}

struct DesktopWindow: Encodable, Equatable, Sendable {
    var windowId: CGWindowID
    var app: String
    var bundleId: String
    var title: String
    var frame: DesktopFrame
    var isFront: Bool
}

struct DesktopImage: Encodable, Equatable, Sendable {
    var mimeType = "image/png"
    var data: Data
    var width: Int
    var height: Int
    /// Pixels per point, of this image.
    var scale: Double
}

struct DesktopNode: Encodable, Equatable, Sendable {
    var id: String
    var role: String
    var title: String
    /// Never of a password field.
    var value: String?
    var isSecure = false
    var frame: DesktopFrame
    var isEnabled: Bool
    var actions: [String]
    var children: [DesktopNode] = []

    private enum CodingKeys: String, CodingKey {
        case id, role, title, value, isSecure, frame, isEnabled, actions, children
    }

    func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(role, forKey: .role)
        try box.encode(title, forKey: .title)
        if isSecure {
            try box.encodeNil(forKey: .value)
            try box.encode(true, forKey: .isSecure)
        } else {
            try box.encodeIfPresent(value, forKey: .value)
        }
        try box.encode(frame, forKey: .frame)
        try box.encode(isEnabled, forKey: .isEnabled)
        try box.encode(actions, forKey: .actions)
        try box.encode(children, forKey: .children)
    }
}

struct DesktopTree: Encodable, Equatable, Sendable {
    var snapshot: String
    var root: DesktopNode
    /// True when there was more than the limits allow, nil otherwise.
    var isTruncated: Bool?
}

enum DesktopValue: Encodable, Equatable, Sendable {
    case status(DesktopStatus)
    case windows([DesktopWindow])
    case image(DesktopImage)
    case tree(DesktopTree)
    case output(String)
    case done

    func encode(to encoder: any Encoder) throws {
        switch self {
        case let .status(value): try value.encode(to: encoder)
        case let .windows(value): try value.encode(to: encoder)
        case let .image(value): try value.encode(to: encoder)
        case let .tree(value): try value.encode(to: encoder)
        case let .output(value): try ["output": value].encode(to: encoder)
        case .done: try [String: String]().encode(to: encoder)
        }
    }
}
