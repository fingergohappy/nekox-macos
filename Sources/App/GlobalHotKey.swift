import Carbon.HIToolbox
import Foundation

/// One shortcut that works in every app. Unlike an event monitor it needs no permission.
@MainActor
final class GlobalHotKey {
    /// Only used on the main thread, also by `deinit`.
    private nonisolated(unsafe) var hotKey: EventHotKeyRef?
    private nonisolated(unsafe) var handler: EventHandlerRef?
    private static let signature: OSType = 0x4E4B_4F58
    /// As many as there have been.
    private(set) static var lastID: UInt32 = 0
    /// Every handler hears about every hot key of the app.
    private let id: EventHotKeyID
    /// The latest one asked for, also when another app has it.
    private(set) var shortcut: KeyShortcut?
    /// When the key went down or up, in seconds since the start of the system.
    private(set) var eventTime: TimeInterval = 0
    private let action: () -> Void
    private let onRelease: () -> Void

    init(onRelease: @escaping () -> Void = {}, action: @escaping () -> Void) {
        Self.lastID += 1
        id = EventHotKeyID(signature: Self.signature, id: Self.lastID)
        self.onRelease = onRelease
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
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let event, let context, GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &id
            ) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            let time = GetEventTime(event)
            return MainActor.assumeIsolated { hotKey.take(id, isPress: isPress, time: time) } ? noErr : OSStatus(eventNotHandledErr)
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        guard RegisterEventHotKey(
            UInt32(shortcut.keyCode), Self.carbonModifiers(of: shortcut), id, GetEventDispatcherTarget(), 0, &hotKey
        ) == noErr else {
            unregister()
            return false
        }
        return true
    }

    /// False if the event is for another one.
    func take(_ id: EventHotKeyID, isPress: Bool, time: TimeInterval = 0) -> Bool {
        guard id.signature == self.id.signature, id.id == self.id.id else { return false }
        eventTime = time
        isPress ? action() : onRelease()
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
