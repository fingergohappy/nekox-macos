import Carbon.HIToolbox

/// The input sources of the system, by their identifiers.
@MainActor
struct InputSources {
    var current: () -> String?
    /// The keyboard for the commands of Vim, or nil if the one in use is good for them.
    var latin: () -> String?
    var select: (String) -> Bool

    static let system = InputSources(
        current: { string(TISCopyCurrentKeyboardInputSource().takeRetainedValue(), kTISPropertyInputSourceID) },
        latin: {
            let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
            let isLayout = string(source, kTISPropertyInputSourceType) == kTISTypeKeyboardLayout as String
            if isLayout, flag(source, kTISPropertyInputSourceIsASCIICapable) { return nil }
            return TISCopyCurrentASCIICapableKeyboardLayoutInputSource().map { $0.takeRetainedValue() }.flatMap { string($0, kTISPropertyInputSourceID) }
        },
        select: { id in
            let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
            guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource], let source = sources.first else { return false }
            return TISSelectInputSource(source) == noErr
        }
    )

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        TISGetInputSourceProperty(source, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }

    private static func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
        TISGetInputSourceProperty(source, key).map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) } ?? false
    }
}

/// Commands are Latin letters. While they are expected, the input method makes way for the keyboard. It comes back for text
/// and when the user goes elsewhere.
@MainActor
final class InputMethodSwitch {
    private let sources: InputSources
    private var replaced: String?

    init(sources: InputSources) {
        self.sources = sources
    }

    func update(takesCommands: Bool) {
        if takesCommands {
            guard replaced == nil, let current = sources.current(), let latin = sources.latin(), latin != current else { return }
            if sources.select(latin) { replaced = current }
        } else if let id = replaced {
            replaced = nil
            _ = sources.select(id)
        }
    }
}
