import AppKit
import Carbon.HIToolbox
import GhosttyTerminal
@testable import Nekox
import XCTest

@MainActor
final class QuickTerminalTests: XCTestCase {
    private final class KeyView: NSView {
        var log: [String] = []
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { log.append("key \(event.keyCode)") }
        @objc func copy(_: Any?) { log.append("copy") }
        @objc func paste(_: Any?) { log.append("paste") }
    }

    private struct StartError: Error {}

    private final class FakeSlot: SurfaceSlotHandle {
        let id = UUID()
        let kind = TerminalBackendKind.localNative
        var title = "zsh"
        var workingDirectory: String? = "/tmp"
        var isRunning = false
        var isLoading = false
        let keys = KeyView()
        var nsView: NSView? { keys }
        var fails = false
        var onTitleChange: ((String) -> Void)?
        var onWorkingDirectoryChange: ((String) -> Void)?
        var onFocusChange: ((Bool) -> Void)?
        var onExit: ((Int32) -> Void)?
        var onLoadingChange: ((Bool) -> Void)?
        var onHoverLinkChange: ((String?) -> Void)?
        var visible: Bool?
        var pages: [Bool] = []
        func start() throws {
            if fails { throw StartError() }
            isRunning = true
        }
        func setVisible(_ visible: Bool) { self.visible = visible }
        func fitToSize() {}
        func focus(in window: NSWindow?) { window?.makeFirstResponder(keys) }
        func sendInput(_: Data) {}
        func scrollPage(up: Bool) { pages.append(up) }
        func terminate() { isRunning = false }
    }

    private var slots: [FakeSlot] = []
    private var hosts: [String] = []
    private var nextStartFails = false
    private let theme = ThemeRegistry()

    private func makeController(_ shortcuts: ShortcutRegistry = .empty) -> QuickTerminalController {
        let controller = QuickTerminalController(theme: theme, shortcuts: shortcuts) { [unowned self] host in
            hosts.append(host.id)
            let slot = FakeSlot()
            slot.fails = nextStartFails
            nextStartFails = false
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
        // True also for keys it only swallows: anything else goes on to the menu.
        func take(_ code: Int, _ flags: NSEvent.ModifierFlags) throws -> Bool {
            controller.panel.performKeyEquivalent(with: try press(code, flags))
        }
        controller.show()
        XCTAssertTrue(try take(kVK_ANSI_I, .command))
        XCTAssertTrue(try take(kVK_ANSI_D, .command))
        XCTAssertEqual(slots[0].pages, [true, false])
        XCTAssertTrue(try take(kVK_ANSI_T, .command))
        XCTAssertTrue(try take(kVK_ANSI_V, [.command, .shift]))
        XCTAssertEqual(slots[0].keys.log, [])
        XCTAssertTrue(try take(kVK_ANSI_C, .command))
        XCTAssertTrue(try take(kVK_ANSI_V, .command))
        XCTAssertEqual(slots[0].keys.log, ["copy", "paste"], "without the Edit menu")
        slots[0].keys.log = []
        XCTAssertTrue(try take(kVK_ANSI_L, .option))
        XCTAssertTrue(try take(kVK_ANSI_V, [.control, .option]))
        XCTAssertTrue(try take(kVK_ANSI_C, .control))
        XCTAssertEqual(slots[0].keys.log, ["key \(kVK_ANSI_L)", "key \(kVK_ANSI_V)", "key \(kVK_ANSI_C)"])
        XCTAssertFalse(try take(kVK_ANSI_L, []), "typing takes the usual way")
        XCTAssertTrue(controller.isShown)
        XCTAssertTrue(try take(kVK_ANSI_Q, .command))
        XCTAssertFalse(controller.isShown, "hides instead of quitting Nekox")
        controller.show()
        XCTAssertTrue(try take(kVK_Space, .option))
        XCTAssertFalse(controller.isShown)
    }

    func testEachHostHasItsOwnShell() {
        let controller = makeController()
        defer { controller.shutdown() }
        var host = "a"
        controller.currentHost = { QuickTerminalHost(id: host, name: host) }
        controller.show()
        host = "b"
        XCTAssertEqual(controller.host.id, "a", "it stays while it is open")
        // Again before it is gone from the screen.
        controller.hide()
        controller.show()
        XCTAssertEqual(hosts, ["a", "b"])
        XCTAssertTrue(controller.slot === slots[1])
        XCTAssertEqual([slots[0].visible, slots[1].visible], [false, true])
        XCTAssertEqual([slots[0].keys.isHidden, slots[1].keys.isHidden], [true, false])
        XCTAssertTrue(slots[0].isRunning)

        slots[0].onExit?(0)
        XCTAssertTrue(controller.isShown, "that was the other one")
        XCTAssertNil(slots[0].keys.superview)
        controller.hide()
        host = "a"
        controller.show()
        host = "b"
        controller.hide()
        controller.show()
        XCTAssertEqual(hosts, ["a", "b", "a"], "b goes on where it was")
        XCTAssertEqual([slots[2].keys.isHidden, slots[1].keys.isHidden], [true, false])
    }

    func testTheCommandThatLogsIn() throws {
        XCTAssertEqual(QuickTerminalHost(id: "", name: "Mac").launchConfig(controlDir: "/tmp").arguments, ["-l"])
        let remote = HostConfig(id: "h", label: "it's", ssh: "me@box")
        let config = QuickTerminalHost(id: "h", name: "it's", remote: remote).launchConfig(controlDir: "/tmp")
        XCTAssertEqual(config.executable, "/bin/sh")
        // With another ssh, which only says what it was asked for.
        func run(exit code: Int) throws -> (String, Int32) {
            let fake = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try "#!/bin/sh\nfor last; do :; done\necho \"$last\"\nexit \(code)\n".write(to: fake, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            defer { try? FileManager.default.removeItem(at: fake) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: config.executable)
            process.arguments = config.arguments.map { $0.replacingOccurrences(of: "/usr/bin/ssh", with: fake.path) }
            let output = Pipe()
            process.standardOutput = output
            process.standardInput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return (String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), process.terminationStatus)
        }
        let login = "me@box\n"
        XCTAssertTrue(try run(exit: 3) == (login, 3))
        let lost = try run(exit: 255)
        XCTAssertTrue(lost.0.hasPrefix(login + "\n") && lost.0.contains("it's"), lost.0)
        XCTAssertEqual(lost.1, 255)
    }

    func testAShellThatDoesNotStartIsTriedAgain() {
        let controller = makeController()
        defer { controller.shutdown() }
        nextStartFails = true
        controller.show()
        XCTAssertNil(controller.slot)
        XCTAssertNil(slots[0].keys.superview)
        controller.hide()
        controller.show()
        XCTAssertEqual(slots.count, 2)
        XCTAssertTrue(slots[1].isRunning)
    }

    func testTheThemeChangesWhileItIsOpen() throws {
        let controller = makeController()
        defer { controller.shutdown() }
        let terminal = TerminalController(configuration: ThemePresets.baseGhosttyConfiguration, theme: theme.terminalTheme)
        for preset in [ThemePresets.crispDark, ThemePresets.crispLight] {
            theme.setSelection(.preset(preset.id), isPreview: false, applyingTo: terminal)
            controller.isShown ? controller.applyTheme() : controller.show()
            let card = try XCTUnwrap(controller.panel.contentView?.subviews.first)
            XCTAssertEqual(card.layer?.backgroundColor, theme.activePalette.bgTerminal.nsColor.cgColor)
            XCTAssertEqual(controller.panel.appearance?.name, theme.preferredNSAppearance?.name)
        }
        XCTAssertGreaterThan(controller.panel.level.rawValue, controller.shade.level.rawValue)
    }

    func testItIsAsWideAsTheTerminalArea() {
        let screen = NSRect(x: 0, y: 64, width: 1920, height: 986)
        func frame(_ area: NSRect?, visible: Bool = true) -> NSRect {
            QuickTerminalController.frame(in: screen, over: area.map { ($0, visible) })
        }
        let right = NSRect(x: 260, y: 64, width: 1660, height: 986)
        XCTAssertEqual(frame(right), NSRect(x: 260, y: 557, width: 1660, height: 493), "leaves the sidebar free")
        XCTAssertEqual(frame(right, visible: false).minX, 130, "centred over another app")
        XCTAssertEqual(frame(right.offsetBy(dx: 1920, dy: 0)).minX, 130, "the main window is on another screen")
        XCTAssertEqual(frame(right.offsetBy(dx: 1650, dy: 0)).minX, 130, "only its edge is on this screen")
        XCTAssertEqual(frame(NSRect(x: 1500, y: 100, width: 800, height: 600)).maxX, 1920, "stays on the screen")
        XCTAssertEqual(frame(NSRect(x: -100, y: 0, width: 2500, height: 1000)).width, 1920)
        XCTAssertEqual(frame(nil).width, 1920)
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
