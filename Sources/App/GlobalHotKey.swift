import Carbon.HIToolbox

/// One shortcut that works in every app. Unlike an event monitor it needs no permission.
@MainActor
final class GlobalHotKey {
    /// Only used on the main thread, also by `deinit`.
    private nonisolated(unsafe) var hotKey: EventHotKeyRef?
    private nonisolated(unsafe) var handler: EventHandlerRef?
    private let id: EventHotKeyID
    /// The latest one asked for, also when another app has it.
    private(set) var shortcut: KeyShortcut?
    private let action: () -> Void

    /// Each one in the app has its own `id`.
    init(id: UInt32 = 1, action: @escaping () -> Void) {
        self.id = EventHotKeyID(signature: 0x4E4B_4F58, id: id)
        self.action = action
    }

    deinit {
        unregister()
    }

    var isRegistered: Bool { hotKey != nil }

    /// Replaces the shortcut. False when another app has it already.
    func register(_ shortcut: KeyShortcut) -> Bool {
        unregister()
        self.shortcut = shortcut
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            guard GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &id
            ) == noErr, id.signature == hotKey.id.signature, id.id == hotKey.id.id else {
                return OSStatus(eventNotHandledErr)
            }
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        guard RegisterEventHotKey(
            UInt32(shortcut.keyCode), Self.carbonModifiers(of: shortcut), id, GetEventDispatcherTarget(), 0, &hotKey
        ) == noErr else {
            unregister()
            return false
        }
        return true
    }

    nonisolated func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    static func carbonModifiers(of shortcut: KeyShortcut) -> UInt32 {
        var flags = 0
        if shortcut.command { flags |= cmdKey }
        if shortcut.option { flags |= optionKey }
        if shortcut.control { flags |= controlKey }
        if shortcut.shift { flags |= shiftKey }
        return UInt32(flags)
    }
}
