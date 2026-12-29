import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

final class HiddenTerminalTests: SplitTestCase {
    private func pause(_ milliseconds: Int = 250) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Undo in the menu does not take ⌘Z from a program that asks for all keys.
    func testAProgramGetsCommandZ() async throws {
        let pane = try await makePane("some text")
        let view = try XCTUnwrap(LinkTerminalView.of(pane.slot))
        pane.output("\u{1B}[>1u")
        try await pause()
        for (flags, code) in [(NSEvent.ModifierFlags.command, "\u{1B}[122;9u"), ([.command, .shift], "\u{1B}[122;10u")] {
            let before = pane.transport.input
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pane.window.windowNumber, context: nil,
                characters: "z", charactersIgnoringModifiers: flags.contains(.shift) ? "Z" : "z", isARepeat: false, keyCode: UInt16(kVK_ANSI_Z)
            ))
            XCTAssertTrue(view.performKeyEquivalent(with: event))
            try await wait("key") { pane.transport.input != before }
            XCTAssertEqual(String(pane.transport.input.dropFirst(before.count)), code)
        }
        pane.window.makeFirstResponder(nil)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: pane.window.windowNumber, context: nil,
            characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: UInt16(kVK_ANSI_Z)
        ))
        XCTAssertFalse(view.performKeyEquivalent(with: event), "it is for whoever has the keyboard")
    }
}
