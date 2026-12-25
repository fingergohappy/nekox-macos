import Carbon.HIToolbox

/// One shortcut that works in every app. Unlike an event monitor it needs no permission.
@MainActor
final class GlobalHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    /// Replaces the shortcut. False when another app has it already.
    func register(_ shortcut: KeyShortcut) -> Bool {
        unregister()
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        let id = EventHotKeyID(signature: 0x4E4B_4F58, id: 1)
        guard RegisterEventHotKey(
            UInt32(shortcut.keyCode), Self.carbonModifiers(of: shortcut), id, GetEventDispatcherTarget(), 0, &hotKey
        ) == noErr else {
            unregister()
            return false
        }
        return true
    }

    /// Must be called before the object goes away.
    func unregister() {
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
