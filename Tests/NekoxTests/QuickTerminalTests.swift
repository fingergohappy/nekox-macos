import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

@MainActor
final class QuickTerminalTests: XCTestCase {
    private final class FakeSlot: SurfaceSlotHandle {
        let id = UUID()
        let kind = TerminalBackendKind.localNative
        var title = "zsh"
        var workingDirectory: String? = "/tmp"
        var isRunning = false
        var isLoading = false
        let nsView: NSView? = NSView()
        var onTitleChange: ((String) -> Void)?
        var onWorkingDirectoryChange: ((String) -> Void)?
        var onFocusChange: ((Bool) -> Void)?
        var onExit: ((Int32) -> Void)?
        var onLoadingChange: ((Bool) -> Void)?
        var onHoverLinkChange: ((String?) -> Void)?
        var visible: Bool?
        var pages: [Bool] = []
        func start() { isRunning = true }
        func setVisible(_ visible: Bool) { self.visible = visible }
        func fitToSize() {}
        func focus(in _: NSWindow?) {}
        func sendInput(_: Data) {}
        func scrollPage(up: Bool) { pages.append(up) }
        func terminate() { isRunning = false }
    }

    private var slots: [FakeSlot] = []

    private func makeController(_ shortcuts: ShortcutRegistry = .empty) -> QuickTerminalController {
        let controller = QuickTerminalController(theme: ThemeRegistry(), shortcuts: shortcuts) { [unowned self] in
            let slot = FakeSlot()
            slots.append(slot)
            return slot
        }
        controller.panel.takesKeyboard = false
        // Far away from every screen.
        controller.place = { (NSRect(x: -30000, y: 0, width: 1000, height: 800), NSRect(x: -30000, y: 60, width: 1000, height: 715)) }
        return controller
    }

    private func press(_ code: Int, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)
        ))
    }

    func testTheShellKeepsRunningWhileHiddenAndANewOneFollowsAfterExit() async throws {
        let controller = makeController()
        defer { controller.shutdown() }
        XCTAssertTrue(slots.isEmpty, "nothing starts before the first use")
        controller.toggle()
        XCTAssertTrue(controller.isShown)
        XCTAssertEqual(slots.first?.visible, true)
        XCTAssertEqual(controller.panel.frame, NSRect(x: -30000, y: 417, width: 1000, height: 358), "upper half, below the menu bar")
        XCTAssertEqual(controller.shade.frame, NSRect(x: -30000, y: 0, width: 1000, height: 800), "the whole screen gets darker")
        controller.toggle()
        XCTAssertFalse(controller.isShown)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(controller.panel.isVisible)
        XCTAssertFalse(controller.shade.isVisible)
        XCTAssertEqual(slots.first?.isRunning, true)
        XCTAssertEqual(slots.first?.visible, false)
        controller.toggle()
        XCTAssertEqual(slots.count, 1)

        slots[0].onExit?(0)
        XCTAssertFalse(controller.isShown)
        XCTAssertFalse(slots[0].isRunning)
        XCTAssertNil(slots[0].nsView?.superview)
        // Again at once, while the old one still slides away.
        controller.toggle()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(slots.count, 2)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertEqual(slots[1].visible, true)
    }

    func testKeysOfTheMainWindowDoNotReachIt() throws {
        let controller = makeController(ShortcutRegistry(configMap: ["page_up": "cmd+i"]))
        defer { controller.shutdown() }
        controller.show()
        XCTAssertTrue(controller.handleKeyEquivalent(try press(kVK_ANSI_I, .command)))
        XCTAssertTrue(controller.handleKeyEquivalent(try press(kVK_ANSI_D, .command)))
        XCTAssertEqual(slots[0].pages, [true, false])
        XCTAssertTrue(controller.handleKeyEquivalent(try press(kVK_ANSI_T, .command)))
        XCTAssertFalse(controller.handleKeyEquivalent(try press(kVK_ANSI_V, .command)), "the Edit menu pastes")
        XCTAssertFalse(controller.handleKeyEquivalent(try press(kVK_ANSI_C, .control)))
        XCTAssertTrue(controller.isShown)
        XCTAssertTrue(controller.handleKeyEquivalent(try press(kVK_ANSI_Q, .command)))
        XCTAssertFalse(controller.isShown, "hides instead of quitting Nekox")
        controller.show()
        XCTAssertTrue(controller.handleKeyEquivalent(try press(kVK_Space, .option)))
        XCTAssertFalse(controller.isShown)
    }

    func testShortcut() {
        XCTAssertEqual(ShortcutRegistry.empty.binding(for: .quickTerminal).displayString, "⌥Space")
        XCTAssertEqual(GlobalHotKey.carbonModifiers(of: KeyShortcut(keyCode: 0, option: true)), UInt32(optionKey))
        XCTAssertEqual(
            GlobalHotKey.carbonModifiers(of: KeyShortcut(keyCode: 0, command: true, control: true, shift: true)),
            UInt32(cmdKey | controlKey | shiftKey)
        )
    }
}
