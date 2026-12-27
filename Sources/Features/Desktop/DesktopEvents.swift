import CoreGraphics
import Foundation

/// Mouse and keyboard, as events that say which process they come from. What is pressed is always released again, also when the
/// call is cancelled meanwhile.
struct DesktopEvents: DesktopInput {
    var post: @Sendable (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    var pause: Duration = .milliseconds(12)

    /// Keys that the user holds down at the same time do not count.
    private var source: CGEventSource? { CGEventSource(stateID: .privateState) }

    func click(_ point: CGPoint, button: DesktopMouseButton, count: Int, pass: DesktopPass) async throws {
        let (down, up, number): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        try await mouse(.mouseMoved, point, number, clicks: 0, pass)
        for click in 1 ... max(count, 1) {
            try await mouse(down, point, number, clicks: click, pass)
            try await mouse(up, point, number, clicks: click)
        }
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton, clicks: Int, _ pass: DesktopPass? = nil) async throws {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        try await send(event, pass)
    }

    /// `dy` goes down and `dx` to the right, in points.
    func scroll(_ point: CGPoint, dx: Double, dy: Double, pass: DesktopPass) async throws {
        // The system gives the event to the window where the mouse is.
        try await mouse(.mouseMoved, point, .left, clicks: 0, pass)
        let event = CGEvent(
            scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Self.wheel(dy), wheel2: Self.wheel(dx), wheel3: 0
        )
        event?.location = point
        try await send(event, pass)
    }

    private static func wheel(_ distance: Double) -> Int32 { Int32(max(-10000, min(10000, -distance)).rounded()) }

    func type(_ text: String, pass: DesktopPass) async throws {
        let units = Array(text.utf16)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            try await send(event, isDown ? pass : nil)
        }
    }

    func press(_ key: DesktopKey, pass: DesktopPass) async throws {
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: isDown)
            // Arrows and function keys bring flags of their own.
            event?.flags.formUnion(key.flags)
            try await send(event, isDown ? pass : nil)
        }
    }

    /// Without a pass for what releases a key or a button, which must not stay down.
    private func send(_ event: CGEvent?, _ pass: DesktopPass?) async throws {
        guard let event else { throw DesktopError(.failed, "macOS could not make the event.") }
        if let pass { try pass.run { post(event) } } else { post(event) }
        // In a task of its own, because a cancelled one does not wait.
        await Task { [pause] in try? await Task.sleep(for: pause) }.value
    }
}

extension DesktopKey {
    var flags: CGEventFlags {
        var flags: CGEventFlags = []
        if command { flags.insert(.maskCommand) }
        if option { flags.insert(.maskAlternate) }
        if control { flags.insert(.maskControl) }
        if shift { flags.insert(.maskShift) }
        return flags
    }
}
