import AppKit
import Carbon.HIToolbox
import GhosttyTerminal
@testable import Nekox
import SwiftUI
import XCTest

/// Picking in real terminals. Those of tmux are in SplitTmuxTests.
final class PickPaneTests: TerminalMouseTestCase {
    private let address = "https://example.com/" + String(repeating: "abcdefghij/", count: 30) + "end?q=(1)"

    private func texts(_ model: PickModel) -> [String] { (0 ..< model.count).compactMap { model.item(at: $0)?.text } }

    private func read(_ string: String) async throws -> PickModel {
        let model = PickModel(terminal: nil)
        model.read(string)
        try await wait("read") { model.isComplete }
        return model
    }

    private func read(_ slot: any SurfaceSlotHandle) async throws -> PickModel {
        let model = try XCTUnwrap(PickModel(slot: slot))
        model.read()
        try await wait("read") { model.isComplete }
        return model
    }

    // MARK: The model

    func testTheCategories() async throws {
        let model = try await read("one https://a.dev/x\nsrc/main.rs:3 ada94f7\n")
        XCTAssertEqual(model.category, .url)
        XCTAssertEqual(texts(model), ["https://a.dev/x"])
        var all: [PickCategory: [String]] = [:]
        for _ in PickCategory.allCases {
            XCTAssertFalse(model.perform(.overlayPickCategory))
            try await wait("category") { model.isComplete }
            all[model.category] = texts(model)
        }
        XCTAssertEqual(model.category, .url)
        XCTAssertEqual(all, [
            .url: ["https://a.dev/x"], .path: ["src/main.rs:3"], .all: ["src/main.rs:3", "ada94f7", "src/main.rs:3 ada94f7", "https://a.dev/x", "one https://a.dev/x"],
            .word: ["ada94f7", "src/main.rs:3"], .line: ["src/main.rs:3 ada94f7", "one https://a.dev/x"],
        ])
    }

    func testWithoutAnAddressTheFirstCategoryWithSomethingComes() async throws {
        let paths = try await read("src/main.rs\n"), nothing = try await read(" \n\n"), words = try await read("hello there\n")
        XCTAssertEqual(paths.category, .path)
        XCTAssertEqual(words.category, .all)
        XCTAssertEqual(texts(words), ["there", "hello", "hello there"])
        XCTAssertEqual(nothing.category, .url)
        XCTAssertFalse(nothing.perform(.overlayConfirm))
        XCTAssertNil(copied)
        // The user wants to see that there is none.
        paths.show(.url)
        try await wait("addresses") { paths.isComplete }
        XCTAssertEqual(paths.category, .url)
        XCTAssertEqual(paths.count, 0)
    }

    func testTypingFiltersAndTheSelectionStartsAtTheTop() async throws {
        let model = try await read((0 ..< 5000).map { "https://a.dev/\($0)/\($0 % 2 == 0 ? "Even" : "odd")\n" }.joined())
        XCTAssertEqual(model.count, 5000)
        XCTAssertEqual(model.selected, "https://a.dev/4999/odd")
        _ = model.perform(.overlayMoveDown)
        XCTAssertEqual(model.selection, 1)
        for typed in ["e", "ev", "even", "even 499"] { model.typed = typed }
        try await wait("filtered") { model.isComplete }
        XCTAssertEqual(texts(model), [4998, 4996, 4994, 4992, 4990].map { "https://a.dev/\($0)/Even" })
        XCTAssertEqual(model.selection, 0)
        _ = model.perform(.overlayMoveUp)
        XCTAssertEqual(model.selection, 4)
        model.typed = ""
        try await wait("all") { model.isComplete }
        for _ in 0 ..< 160 { model.move(by: 1) }
        XCTAssertTrue(model.perform(.overlayConfirm))
        XCTAssertEqual(copied, "https://a.dev/4839/odd")
    }

    func testNothingIsLeft() async throws {
        let model = try await read("https://a.dev/x\n")
        model.stop()
        XCTAssertEqual(model.count, 0)
        XCTAssertNil(model.selected)
        // Nor does anything come afterwards.
        let other = PickModel(terminal: nil)
        other.read(String(repeating: "https://a.dev/x some more words\n", count: 50000))
        other.stop()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(other.count, 0)
        XCTAssertNil(other.selected)
    }

    /// Tab goes on and Shift-Tab back, round and round.
    func testTheCategoriesGoRound() async throws {
        let model = try await read("one https://a.dev/x\nsrc/main.rs:3 ada94f7\n")
        model.typed = "a"
        var seen: [PickCategory] = []
        for action in [FocusAction.overlayPickPreviousCategory, .overlayPickPreviousCategory, .overlayPickCategory, .overlayPickCategory, .overlayPickCategory] {
            XCTAssertFalse(model.perform(action))
            try await wait("category") { model.isComplete }
            seen.append(model.category)
            XCTAssertEqual(model.typed, "a")
            XCTAssertTrue(texts(model).allSatisfy { $0.contains("a") })
        }
        XCTAssertEqual(seen, [.line, .word, .line, .url, .path])
    }

    // MARK: The card

    func testTheCardIsAsLargeAsTheWindowAllows() {
        func place(_ width: CGFloat, _ height: CGFloat, _ pane: CGRect? = nil) -> PickPlace {
            PickPlace(over: pane ?? CGRect(x: 0, y: 43, width: width, height: height - 43), in: CGSize(width: width, height: height))
        }
        XCTAssertEqual(place(990, 760).width, 693)
        XCTAssertEqual(place(700, 760).width, 560, "never narrower than it was")
        XCTAssertEqual(place(2300, 1400).width, 960)
        XCTAssertEqual(place(990, 760).rows, 15)
        XCTAssertEqual(place(2300, 1400).rows, 27)
        for width in stride(from: CGFloat(200), through: 3000, by: 140) {
            for height in stride(from: CGFloat(200), through: 2200, by: 95) {
                for pane in [nil, CGRect(x: width / 2, y: 43, width: width / 2, height: height - 43), CGRect(x: 0, y: height / 2, width: width, height: height / 2)] {
                    // As it is after the sidebar has been dragged.
                    let width = width + 0.5, place = place(width, height, pane), what = "\(width) \(height) \(place)"
                    XCTAssertGreaterThanOrEqual(place.x, 16, what)
                    XCTAssertGreaterThanOrEqual(place.y, 16, what)
                    XCTAssertLessThanOrEqual(place.x + place.width, width - 16, what)
                    XCTAssertLessThanOrEqual(place.y + ListHeader.height + 37 + PickList.height(of: place.rows), height - 16, what)
                    if height >= 600 { XCTAssertGreaterThanOrEqual(place.rows, 15, what) }
                }
            }
        }
    }

    /// Only the lower edge follows the list.
    func testTheFieldStaysWhereItIs() async throws {
        let model = try await read((0 ..< 300).map { "https://a.dev/\($0)\n" }.joined())
        let host = NSHostingView(rootView: PickView(model: model, palette: ThemePresets.crispDark, pane: { nil }, onAction: { _ in }))
        host.sizingOptions = []
        let window = show(host)
        window.setContentSize(NSSize(width: 990, height: 760))
        try await Task.sleep(for: .milliseconds(500))
        func find<T: NSView>(_: T.Type, in view: NSView) -> T? { (view as? T) ?? view.subviews.lazy.compactMap { find(T.self, in: $0) }.first }
        let field = try XCTUnwrap(find(NSTextField.self, in: host)), list = try XCTUnwrap(find(NSTableView.self, in: host)?.enclosingScrollView)
        func place(_ view: NSView) -> NSRect { host.convert(view.bounds, from: view) }
        let (first, high) = (place(field), place(list))
        XCTAssertEqual(high.height, PickList.height(of: 15), accuracy: 0.6)
        XCTAssertEqual(high.width, 693, accuracy: 0.6)
        for (typed, count) in [("a.dev/29", 11), ("a.dev/299", 1), ("nothing", 0), ("a.dev/2", 111), ("", 300)] {
            model.typed = typed
            try await wait(typed) { model.isComplete && model.count == count }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(place(field), first, typed)
            guard count > 0 else { continue }
            XCTAssertEqual(host.isFlipped ? place(list).minY : place(list).maxY, host.isFlipped ? high.minY : high.maxY, accuracy: 0.6, typed)
            XCTAssertEqual(place(list).height, PickList.height(of: min(count, 15)), accuracy: 0.6, typed)
        }
        // The window becomes small while it is open.
        window.setContentSize(NSSize(width: 456, height: 480))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(place(list).width, 424, accuracy: 0.6)
        XCTAssertTrue(host.bounds.insetBy(dx: 16, dy: 16).contains(place(list)))
        XCTAssertTrue(host.bounds.insetBy(dx: 16, dy: 16).contains(place(field)))
        // The smallest window with the widest sidebar.
        for language in [AppLanguage.en, .zhHans] {
            let old = L10n.shared.language
            defer { L10n.shared.language = old }
            L10n.shared.language = language
            window.setContentSize(NSSize(width: 360, height: 437))
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertGreaterThan(place(field).width, 200)
            XCTAssertTrue(host.bounds.insetBy(dx: 16, dy: 16).contains(place(field)))
            XCTAssertTrue(host.bounds.insetBy(dx: 16, dy: 16).contains(place(list)))
        }
    }

    func testTheList() async throws {
        let model = try await read((0 ..< 60).map { "https://a.dev/\($0) src/\($0).rs\n" }.joined())
        var actions: [FocusAction] = []
        let host = NSHostingView(rootView: PickView(model: model, palette: ThemePresets.crispDark, pane: { nil }, onAction: { actions.append($0) }))
        _ = show(host)
        try await Task.sleep(for: .milliseconds(500))
        func table(in view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first }
        let list = try XCTUnwrap(table(in: host)), place = try XCTUnwrap(list.enclosingScrollView?.contentView)
        func shown(_ row: Int) -> String? { list.view(atColumn: 0, row: row, makeIfNecessary: false)?.accessibilityValue() as? String }
        // Eight points above the first row.
        func isAtTop() -> Bool { abs(place.bounds.minY + 8) < 0.1 && abs(place.bounds.minX) < 0.1 && abs(place.bounds.width - list.frame.width) < 0.1 }
        XCTAssertTrue(isAtTop())
        XCTAssertEqual(shown(0), "https://a.dev/59")
        for (category, first) in [(PickCategory.path, "src/59.rs"), (.all, "https://a.dev/59, "), (.line, "https://a.dev/59 src/59.rs")] {
            model.show(category)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(isAtTop(), "\(category)")
            XCTAssertEqual(list.numberOfRows, model.count)
            XCTAssertEqual(shown(0)?.hasPrefix(first), true, shown(0) ?? "nothing")
            for _ in 0 ..< 30 { model.move(by: 1) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(place.bounds.insetBy(dx: 0, dy: -0.6).contains(list.rect(ofRow: 30)), "\(category)")
        }
        model.typed = "a.dev/7"
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(isAtTop())
        XCTAssertEqual(list.numberOfRows, 1)
        XCTAssertEqual(shown(0), "https://a.dev/7 src/7.rs")
        model.typed = "nothing"
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(list.isHiddenOrHasHiddenAncestor)
        model.typed = "a.dev/5"
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(list.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(shown(1), "https://a.dev/58 src/58.rs")

        let row = list.convert(list.rect(ofRow: 1), to: nil), window = try XCTUnwrap(list.window)
        // Not through the window: a first click only brings one of another app to the front.
        let target = try XCTUnwrap(host.hitTest(NSPoint(x: row.midX, y: row.midY)))
        XCTAssertTrue(target.isDescendant(of: list))
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: row.midX, y: row.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
        }
        target.mouseDown(with: try click(.leftMouseDown))
        target.mouseUp(with: try click(.leftMouseUp))
        XCTAssertEqual(actions, [.overlayConfirm])
        XCTAssertEqual(model.selected, "https://a.dev/58 src/58.rs")
        XCTAssertFalse(window.firstResponder === list)
    }

    // MARK: Terminals

    func testAxon() async throws {
        let pane = try await makePane("first\r\n\(address)\r\n中文，src/main.rs:12:5。\r\n")
        let model = try await read(pane.slot)
        XCTAssertEqual(texts(model), [address], "in one piece, however narrow the pane is")
        model.show(.line)
        try await wait("lines") { model.isComplete }
        XCTAssertEqual(texts(model).last, "old line 0", "the history too")
        // Any program, any agent: nothing has been asked for.
        XCTAssertEqual(pane.transport.input, "")
        model.show(.path)
        try await wait("paths") { model.isComplete }
        XCTAssertEqual(texts(model), ["src/main.rs:12:5"])
        XCTAssertTrue(model.perform(.overlayPickInsert))
        try await wait("inserted") { !pane.transport.input.isEmpty }
        XCTAssertEqual(pane.transport.input, "src/main.rs:12:5")

        // The program wants to know what is pasted.
        pane.output("\u{1B}[?2004h")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(model.perform(.overlayPickInsert))
        try await wait("inserted again") { pane.transport.input.count > 20 }
        XCTAssertEqual(pane.transport.input, "src/main.rs:12:5\u{1B}[200~src/main.rs:12:5\u{1B}[201~")
    }

    func testCopyModeDoesNotHideWhatIsInserted() async throws {
        let pane = try await makePane("src/main.rs\r\n")
        pane.slot.beginCopyMode(ansi: "one two") { ThemePresets.crispDark }
        XCTAssertTrue(pane.slot.isInCopyMode)
        let model = try XCTUnwrap(PickModel(slot: pane.slot))
        model.read()
        try await wait("read") { model.isComplete }
        XCTAssertTrue(model.perform(.overlayConfirm))
        XCTAssertTrue(pane.slot.isInCopyMode, "copying changes nothing")
        // Before the list is there.
        var isDone = false
        model.onDone = { isDone = true }
        model.typed = "main"
        XCTAssertFalse(model.perform(.overlayPickInsert))
        try await wait("inserted") { isDone && !pane.transport.input.isEmpty }
        XCTAssertEqual(pane.transport.input, "src/main.rs")
        XCTAssertFalse(pane.slot.isInCopyMode)
    }

    func testNothingIsLostWhileThePaneTakesNoInput() async throws {
        let pane = try await makePane("src/main.rs\r\n")
        let model = try await read(pane.slot)
        pane.slot.beginCopyMode(ansi: "one two") { ThemePresets.crispDark }
        func state(_ state: AxonStreamStatus, isMine: Bool) async throws {
            pane.transport.enqueue(AxonTermFrame(streamID: pane.stream, payload: .streamState(
                AxonStreamState(state: state, paneKey: "alpha:p-1", leaseGranted: isMine, leaseGen: isMine ? 2 : nil)
            )))
            try await wait("\(state)") { pane.slot.leaseMachine.canSendInteractive == isMine }
        }
        for status in [AxonStreamStatus.connected, .reconnecting] {
            try await state(status, isMine: false)
            XCTAssertFalse(model.perform(.overlayPickInsert), "\(status)")
            XCTAssertNotNil(model.notice)
            XCTAssertTrue(pane.slot.isInCopyMode)
            _ = model.perform(.overlayMoveDown)
            XCTAssertNil(model.notice)
            // With the mouse too.
            XCTAssertFalse(model.perform(.overlayPickInsert))
            model.show(model.category)
            XCTAssertNil(model.notice)
        }
        XCTAssertEqual(pane.transport.input, "")
        try await state(.connected, isMine: true)
        XCTAssertTrue(model.perform(.overlayPickInsert))
        XCTAssertNil(model.notice)
        XCTAssertFalse(pane.slot.isInCopyMode)
        try await wait("inserted") { pane.transport.input == "src/main.rs" }
    }

    func testAProgramThatHasEndedTakesNothing() async throws {
        let slot = ShellFactory().shell("exit 0")
        _ = show(slot.terminalView)
        addTeardownBlock { @MainActor in slot.terminate() }
        slot.setVisible(true)
        try slot.start()
        try await wait("end") { !slot.isRunning }
        try await Task.sleep(for: .milliseconds(200))
        let model = try await read(slot)
        XCTAssertNotNil(model.selected)
        XCTAssertFalse(model.perform(.overlayPickInsert))
        XCTAssertNotNil(model.notice)
    }

    /// Until the shell reads, a paste waits for it. The terminal cannot tell yet whether it has to mark it.
    func testItGoesInAsAPaste() async throws {
        let pane = try await makePane("src/main.rs\r\n"), terminal = try XCTUnwrap(LinkTerminalView.of(pane.slot))
        var held: [String] = [], acts = 0
        let onAct = terminal.onAct
        terminal.onAct = { acts += 1; onAct?() }
        terminal.holdsPaste = { held.append($0); return true }
        XCTAssertTrue(LinkTerminalView.insert("ffl:p-1", into: pane.slot))
        XCTAssertEqual(held, ["ffl:p-1"])
        XCTAssertEqual(acts, 1)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(pane.transport.input, "")
        terminal.holdsPaste = { _ in false }
        XCTAssertTrue(LinkTerminalView.insert("ffl:p-1", into: pane.slot))
        try await wait("inserted") { pane.transport.input == "ffl:p-1" }
    }

    func testAProgramThatFillsTheScreen() async throws {
        let pane = try await makePane("https://a.dev/below\r\n")
        pane.output("\u{1B}[?1049h\u{1B}[H│ https://a.dev/above │")
        try await Task.sleep(for: .milliseconds(300))
        let model = try await read(pane.slot)
        XCTAssertEqual(texts(model), ["https://a.dev/above"])
    }

    func testAShellOnThisMac() async throws {
        let slot = ShellFactory().shell("printf '%s\\n' '\(address)'; cat")
        _ = show(slot.terminalView)
        addTeardownBlock { @MainActor in slot.terminate() }
        slot.setVisible(true)
        try slot.start()
        try await Task.sleep(for: .milliseconds(700))
        let model = try await read(slot)
        XCTAssertEqual(texts(model), [address])
        model.show(.line)
        try await wait("lines") { model.isComplete }
        XCTAssertEqual(texts(model), [address, "second line", "hello wonderful world"])
        model.select(1)
        XCTAssertTrue(model.perform(.overlayPickInsert))
        func count() throws -> Int { try XCTUnwrap(LinkTerminalView.of(slot)?.surface?.readScreenText()).components(separatedBy: "second line").count }
        // What a new shell is given waits until it reads, and cat does not say that it does.
        for _ in 0 ..< 50 where try count() < 3 { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(300))
        // cat would repeat it if it had got the Return.
        XCTAssertEqual(try count(), 3)
    }

    func testTheMainWindow() async throws {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil), slotFactoryOverride: ShellFactory())
        defer { main.shutdown() }
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 700), display: true)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        main.pickText()
        XCTAssertNil(main.picker, "there is no terminal")
        main.openNewTab()
        try await Task.sleep(for: .milliseconds(900))
        let slot = try XCTUnwrap(main.tabPool.activeTab.flatMap { main.tabPool.activeSlot(for: $0) } as? LocalTerminalSlot)

        main.focusSidebar()
        main.pickText()
        var model = try XCTUnwrap(main.picker)
        XCTAssertEqual(main.focusZone, .overlay(.pickText))
        try await wait("read") { model.isComplete }
        XCTAssertEqual(texts(model), ["line", "second", "second line", "world", "wonderful", "hello", "hello wonderful world"])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.firstResponder is NSTextView, "the user types at once")
        // The Edit menu, as far as the field.
        let old = NSApp.windowsMenu
        defer { NSApp.windowsMenu = old }
        let edit = try XCTUnwrap(NekoxAppDelegate().makeMainMenu().items.compactMap(\.submenu).first { $0.items.contains { $0.action == #selector(NSText.copy(_:)) } })
        let (undo, redo) = (edit.items[0], edit.items[1])
        XCTAssertEqual([undo.keyEquivalent, redo.keyEquivalent], ["z", "z"])
        XCTAssertEqual([undo.keyEquivalentModifierMask, redo.keyEquivalentModifierMask], [.command, [.command, .shift]])
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        try field.undoStep { field.insertText("wor", replacementRange: field.selectedRange()) }
        try field.undoStep { field.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:))) }
        for (item, typed) in [(undo, "wor"), (undo, ""), (redo, "wor"), (undo, "")] {
            field.tryToPerform(try XCTUnwrap(item.action), with: item)
            XCTAssertEqual(model.typed, typed)
        }
        try await wait("all") { model.isSettled && model.count == 7 }

        // Another category takes nothing away from the field.
        try field.undoStep { field.insertText("second 行", replacementRange: field.selectedRange()) }
        field.setSelectedRange(NSRange(location: 2, length: 0))
        for (action, category) in [(FocusAction.overlayPickCategory, PickCategory.word), (.overlayPickPreviousCategory, .all), (.overlayPickPreviousCategory, .path), (.overlayPickCategory, .all)] {
            main.handleFocusAction(action)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(model.category, category)
            XCTAssertEqual(model.typed, "second 行")
            XCTAssertTrue(window.firstResponder === field)
            XCTAssertEqual(field.string, "second 行")
            XCTAssertEqual(field.selectedRange(), NSRange(location: 2, length: 0))
        }
        field.selectAll(nil)
        try field.undoStep { field.deleteBackward(nil) }
        try await wait("all again") { model.isSettled && model.count == 7 }

        main.handleFocusAction(.overlayMoveDown)
        main.handleFocusAction(.overlayConfirm)
        XCTAssertEqual(copied, "second")
        XCTAssertNil(main.picker)
        XCTAssertEqual(main.focusZone, .terminal)
        try await wait("focus") { window.firstResponder === slot.terminalView }

        weak var last: PickModel?
        for leave in [{ main.handleFocusAction(.overlayDismiss) }, { main.pickText() }] {
            main.pickText()
            model = try XCTUnwrap(main.picker)
            last = model
            leave()
            XCTAssertNil(main.picker)
            XCTAssertEqual(main.focusZone, .terminal)
        }
        model = PickModel(terminal: nil)
        try await wait("nobody keeps it") { last == nil }

        // Return is quicker than the list.
        main.pickText()
        model = try XCTUnwrap(main.picker)
        try await wait("read") { model.isComplete }
        model.typed = "wonder"
        main.handleFocusAction(.overlayConfirm)
        try await wait("closed") { main.picker == nil }
        XCTAssertEqual(copied, "wonderful")
        XCTAssertEqual(main.focusZone, .terminal)

        // The menu, while another window is in front.
        var isInFront = false
        XCTAssertFalse(window.isKeyWindow)
        main.pickTextFromMenu { isInFront = true }
        XCTAssertTrue(isInFront)
        XCTAssertNotNil(main.picker)
        main.pickText()

        main.toggleAttentionQueue()
        main.pickText()
        XCTAssertNil(main.picker, "something else is open")
    }

    func testTheQuickTerminal() async throws {
        let shells = ShellFactory()
        var slots: [LocalTerminalSlot] = []
        let controller = QuickTerminalController(theme: ThemeRegistry(), shortcuts: .empty) { _ in
            slots.append(shells.shell("printf 'https://a.dev/quick\\n'; cat"))
            return slots[slots.count - 1]
        }
        defer { controller.shutdown() }
        controller.panel.takesKeyboard = false
        controller.place = { (NSRect(x: -30000, y: 0, width: 1000, height: 800), NSRect(x: -30000, y: 60, width: 1000, height: 715)) }
        func press(_ code: Int, _ flags: NSEvent.ModifierFlags = []) throws {
            // The text field knows these by their character.
            let character = [kVK_Tab: flags == .shift ? "\u{19}" : "\t", kVK_LeftArrow: "\u{F702}", kVK_RightArrow: "\u{F703}", kVK_Delete: "\u{7F}"][code] ?? ""
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: controller.panel.windowNumber, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code)
            ))
            if !controller.panel.performKeyEquivalent(with: event) { controller.panel.sendEvent(event) }
        }
        controller.show()
        try await Task.sleep(for: .milliseconds(900))
        try press(kVK_ANSI_E, [.control, .option])
        let model = try XCTUnwrap(controller.picker)
        try await wait("read") { model.isComplete }
        XCTAssertEqual(texts(model), ["https://a.dev/quick"])
        try press(kVK_ANSI_F, .control)
        XCTAssertEqual(model.category, .path)
        try press(kVK_Tab)
        XCTAssertEqual(model.category, .all)
        try press(kVK_Tab, .shift)
        try press(kVK_Tab, .shift)
        XCTAssertEqual(model.category, .url)
        try await Task.sleep(for: .milliseconds(300))
        let typing = try XCTUnwrap(controller.panel.firstResponder as? NSTextView, "the field keeps the keyboard")
        // An input method that is picking characters keeps the key.
        typing.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        for flags in [[], .shift] as [NSEvent.ModifierFlags] {
            let tab = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: controller.panel.windowNumber, context: nil,
                characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: UInt16(kVK_Tab)
            ))
            XCTAssertEqual(controller.panel.onKeyDown?(tab), false)
        }
        XCTAssertEqual(model.category, .url)
        typing.unmarkText()
        try press(kVK_Escape)
        XCTAssertNil(controller.picker)
        XCTAssertTrue(controller.isShown, "only the overlay closes")
        XCTAssertTrue(controller.panel.firstResponder === slots[0].terminalView)

        for flags in [[], .command] as [NSEvent.ModifierFlags] {
            try press(kVK_ANSI_E, [.control, .option])
            let model = try XCTUnwrap(controller.picker)
            try await wait("read") { model.isComplete }
            try press(kVK_Return, flags)
            XCTAssertNil(controller.picker)
            XCTAssertEqual(copied, "https://a.dev/quick")
        }
        try await wait("inserted") { slots[0].terminalView.window != nil && LinkTerminalView.of(slots[0])?.surface?.readScreenText()?.components(separatedBy: "a.dev/quick").count == 3 }

        // Those keys belong to the text field, and to the overlay, not to the terminal behind it.
        try press(kVK_ANSI_E, [.control, .option])
        try await Task.sleep(for: .milliseconds(300))
        let field = try XCTUnwrap(controller.panel.firstResponder as? NSTextView)
        try field.undoStep { field.insertText("quick", replacementRange: NSRange(location: 0, length: 0)) }
        try press(kVK_LeftArrow, .command)
        XCTAssertEqual(field.selectedRange(), NSRange(location: 0, length: 0))
        try press(kVK_RightArrow, .command)
        XCTAssertEqual(field.selectedRange(), NSRange(location: 5, length: 0))
        try field.undoStep { try press(kVK_Delete, .command) }
        XCTAssertEqual(field.string, "")
        try press(kVK_ANSI_Z, .command)
        XCTAssertEqual(field.string, "quick")
        XCTAssertEqual(controller.picker?.typed, "quick")
        try press(kVK_ANSI_W, .command)
        XCTAssertNil(controller.picker)
        XCTAssertTrue(controller.isShown, "only the overlay closes")

        // The same while the keyboard is not in the field.
        for key in [kVK_ANSI_U, kVK_ANSI_D, kVK_ANSI_W] {
            if controller.picker == nil { try press(kVK_ANSI_E, [.control, .option]) }
            try await Task.sleep(for: .milliseconds(300))
            controller.panel.makeFirstResponder(nil)
            XCTAssertFalse(controller.panel.firstResponder is NSTextView)
            let command = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: controller.panel.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key)
            ))
            XCTAssertTrue(controller.handleKeyEquivalent(command))
            XCTAssertEqual(controller.picker == nil, key == kVK_ANSI_W)
            XCTAssertTrue(controller.isShown, "only the overlay closes")
        }

        // Without ⌘, ⌥ or ⌃ a key never is an equivalent.
        controller.shortcuts = ShortcutRegistry(configMap: ["pick_text": "f5"])
        let function = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 1, windowNumber: controller.panel.windowNumber, context: nil,
            characters: "\u{F708}", charactersIgnoringModifiers: "\u{F708}", isARepeat: false, keyCode: UInt16(kVK_F5)
        ))
        controller.panel.sendEvent(function)
        XCTAssertNotNil(controller.picker)
        controller.panel.sendEvent(function)
        XCTAssertNil(controller.picker)

        controller.togglePicker()
        XCTAssertNotNil(controller.picker)
        controller.hide()
        XCTAssertNil(controller.picker)
    }
}
