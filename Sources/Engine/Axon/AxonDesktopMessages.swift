import CoreGraphics
import Foundation

/// The messages of docs/axon-channel/desktop/protocol.md in Axon.
enum AxonDesktopMessage {
    static let capability = "desktop"

    struct Registration: Codable, Equatable {
        var adapterId = "nekox-desktop"
        var leaseGen: UInt64
        /// None: Nekox only does what it is asked for.
        var surfaces: [String] = []
        var capabilities = [AxonDesktopMessage.capability]
    }

    struct Acknowledgement: Decodable {
        var leaseGen: UInt64
        var ok: Bool
    }

    struct Caller: Decodable {
        var node: String
        var paneKey: String
        var name: String
        var provider: String

        var desktop: DesktopCaller { DesktopCaller(id: paneKey, name: name, machine: node, provider: provider) }
    }

    struct Incoming: Decodable {
        struct Invoke: Decodable {
            var id: String
            var capability: String
            var action: String
            var caller: Caller
            var timeoutMs: Int?
        }

        struct Cancel: Decodable {
            var id: String
        }

        var invoke: Invoke?
        var cancel: Cancel?
    }

    /// Read apart from the rest, so that a wrong one still gets an answer.
    private struct Parameters: Decodable {
        struct Message: Decodable {
            struct Invoke: Decodable {
                var params: Parameters?
            }

            var invoke: Invoke
        }

        var windowId: CGWindowID?
        var display: Int?
        var depth: Int?
        var snapshot: String?
        var id: String?
        var action: String?
        var text: String?
        var x: Double?
        var y: Double?
        var dx: Double?
        var dy: Double?
        var button: String?
        var count: Int?
        var keys: String?
        var app: String?
        var url: String?
        var name: String?
        var input: String?
        var source: String?
    }

    static func action(_ name: String, in message: Data) throws(DesktopError) -> DesktopAction {
        let given: Parameters
        do {
            given = try JSONDecoder().decode(Parameters.Message.self, from: message).invoke.params ?? Parameters()
        } catch {
            throw DesktopError(.invalid, "The parameters have the wrong types.")
        }
        func need<T>(_ value: T?, _ name: String) throws(DesktopError) -> T {
            guard let value else { throw DesktopError(.invalid, "The parameter \(name) is missing.") }
            return value
        }
        func element() throws(DesktopError) -> DesktopElementID {
            DesktopElementID(snapshot: try need(given.snapshot, "snapshot"), id: try need(given.id, "id"))
        }
        func point() throws(DesktopError) -> CGPoint { CGPoint(x: try need(given.x, "x"), y: try need(given.y, "y")) }

        switch name {
        case "status": return .status
        case "windows": return .windows
        case "screenshot":
            guard given.windowId == nil || given.display == nil else { throw DesktopError(.invalid, "Give windowId or display, not both.") }
            if let window = given.windowId { return .screenshot(.window(window)) }
            return .screenshot(given.display.map(DesktopShot.display) ?? .frontWindow)
        case "tree":
            guard given.depth ?? 0 >= 0 else { throw DesktopError(.invalid, "The depth cannot be negative.") }
            return .tree(windowID: given.windowId, depth: given.depth)
        case "press": return .press(try element(), action: given.action)
        case "set": return .set(try element(), text: try need(given.text, "text"))
        case "click":
            guard let button = DesktopMouseButton(rawValue: given.button ?? "left") else {
                throw DesktopError(.invalid, "The button is left, right or middle.")
            }
            let count = given.count ?? 1
            guard 1 ... 3 ~= count else { throw DesktopError(.invalid, "The count is 1, 2 or 3.") }
            return .click(try point(), button: button, count: count)
        case "scroll": return .scroll(try point(), dx: given.dx ?? 0, dy: given.dy ?? 0)
        case "type":
            let text = try need(given.text, "text")
            guard text.count <= DesktopTyping.maxLength else { throw DesktopError(.invalid, "The text is too long.") }
            guard !DesktopTyping.hasControlCharacters(text) else {
                throw DesktopError(.invalid, "The text has control characters. Use the action key for keys.")
            }
            return .type(text)
        case "key":
            guard let key = DesktopKey(parsing: try need(given.keys, "keys")) else { throw DesktopError(.invalid, "There is no such key.") }
            return .key(key)
        case "open":
            switch (given.app, given.url) {
            case let (app?, nil): return .open(.app(app))
            case let (nil, text?):
                guard let url = URL(string: text), url.scheme != nil else { throw DesktopError(.invalid, "The url is not valid.") }
                return .open(.url(url))
            default: throw DesktopError(.invalid, "Give app or url.")
            }
        case "shortcut": return .shortcut(name: try need(given.name, "name"), input: given.input)
        case "script": return .script(try need(given.source, "source"))
        default: throw DesktopError(.invalid, "There is no such action.")
        }
    }

    /// With the registration, a connection may send messages of this size.
    static let maxBytes = 12 * 1024 * 1024

    static func result(_ id: String, _ result: Result<DesktopValue, DesktopError>) -> Data {
        struct Outgoing: Encodable {
            struct Failure: Encodable {
                var code: String
                var message: String
            }

            struct Content: Encodable {
                var id: String
                var value: DesktopValue?
                var error: Failure?
            }

            var result: Content
        }
        func data(_ content: Outgoing.Content) -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return try? encoder.encode(Outgoing(result: content))
        }
        func failure(_ error: DesktopError) -> Data {
            data(.init(id: id, error: .init(code: error.code.rawValue, message: error.message))) ?? Data()
        }
        switch result {
        case let .failure(error): return failure(error)
        case let .success(value):
            guard let message = data(.init(id: id, value: value)) else { return failure(DesktopError(.failed, "The result could not be encoded.")) }
            return message.count <= maxBytes ? message : failure(DesktopError(.failed, "The result is too large."))
        }
    }
}
