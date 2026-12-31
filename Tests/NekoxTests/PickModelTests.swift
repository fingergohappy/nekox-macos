import AppKit
@testable import Nekox
import SwiftUI
import XCTest

/// Picking while the terminal is still being read and looked through.
@MainActor
final class PickModelTests: XCTestCase {
    private var done = 0

    override func setUp() async throws { NSPasteboard.general.clearContents() }

    private var copied: String? { NSPasteboard.general.string(forType: .string) }

    private func wait(_ what: String, until isThere: () -> Bool) async throws {
        for _ in 0 ..< 2000 where !isThere() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isThere(), what)
    }

    private func model(_ string: String) -> PickModel {
        let model = PickModel(terminal: nil)
        model.onDone = { self.done += 1 }
        model.read(string)
        return model
    }

    /// As the controllers do it.
    private func press(_ action: FocusAction, _ model: PickModel) { if model.perform(action) { done += 1 } }

    private let mixed = (0 ..< 3000).map { "https://a.dev/\($0)/\($0 % 2 == 0 ? "even" : "odd") src/\($0).rs\n" }.joined()

    // MARK: Return before the list is there

    func testReturnGetsWhatHasBeenTyped() async throws {
        let model = model(mixed)
        try await wait("read") { model.isComplete }
        model.typed = "2990"
        press(.overlayConfirm, model)
        XCTAssertNil(copied, "not the last one of the old list")
        try await wait("copied") { self.done == 1 }
        XCTAssertEqual(copied, "https://a.dev/2990/even")
    }

    func testReturnGetsWhatIsInTheCategory() async throws {
        let model = model(mixed)
        try await wait("read") { model.isComplete }
        press(.overlayPickCategory, model)
        press(.overlayConfirm, model)
        try await wait("copied") { self.done == 1 }
        XCTAssertEqual(copied, "src/2999.rs")
    }

    func testReturnBeforeAnythingHasBeenRead() async throws {
        let model = model(mixed)
        press(.overlayConfirm, model)
        try await wait("copied") { self.done == 1 }
        XCTAssertEqual(copied, "https://a.dev/2999/odd")
    }

    func testTheArrowKeysCountForTheNewList() async throws {
        let model = model(mixed)
        try await wait("read") { model.isComplete }
        model.typed = "even"
        press(.overlayMoveDown, model)
        press(.overlayMoveDown, model)
        press(.overlayConfirm, model)
        try await wait("copied") { self.done == 1 }
        XCTAssertEqual(copied, "https://a.dev/2994/even")
    }

    func testReturnIsForgottenWhenNothingFitsOrTheUserGoesOn() async throws {
        let model = model(mixed)
        try await wait("read") { model.isComplete }
        model.typed = "nothing"
        press(.overlayConfirm, model)
        try await wait("filtered") { model.isComplete }
        model.typed = "299"
        try await wait("filtered again") { model.isComplete }
        model.typed = "2"
        press(.overlayConfirm, model)
        model.typed = "29"
        try await wait("filtered once more") { model.isComplete }
        XCTAssertEqual(done, 0)
        XCTAssertNil(copied)
        model.typed = "299"
        press(.overlayConfirm, model)
        press(.overlayDismiss, model)
        model.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(done, 1, "only the overlay has been closed")
        XCTAssertNil(copied)
    }

    // MARK: A long history

    private let long = (0 ..< 40000).map { "https://old.dev/\($0) needle/\($0).rs\n" }.joined() + (0 ..< 4000).map { "https://new.dev/\($0) src/\($0).rs\n" }.joined()

    func testTheFirstRowsDoNotWaitForTheRest() async throws {
        let model = model(long)
        while model.count == 0 { await Task.yield() }
        XCTAssertFalse(model.isComplete)
        XCTAssertEqual(model.selected, "https://new.dev/3999")
        try await wait("all") { model.isComplete }
        XCTAssertEqual(model.count, 44000)
    }

    func testTheRowsAreThoseOfTheNewListWhenItStartsEmpty() async throws {
        let model = model(long), host = NSHostingView(rootView: PickView(model: model, palette: ThemePresets.crispDark, pane: { nil }, onAction: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: -30000, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        while model.count == 0 { await Task.yield() }
        host.layoutSubtreeIfNeeded()
        func table(in view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first }
        let list = try XCTUnwrap(table(in: host))
        for _ in 0 ..< 30 { model.move(by: 1) }
        list.layoutSubtreeIfNeeded()
        XCTAssertFalse(model.isComplete, "the test is too slow")
        // Only what has not been read yet has this.
        model.typed = "old.dev/39"
        try await wait("all") { model.isComplete }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(list.numberOfRows, model.count)
        XCTAssertEqual(list.enclosingScrollView?.contentView.bounds.minY, -8)
        for row in 0 ..< 8 {
            XCTAssertEqual(list.view(atColumn: 0, row: row, makeIfNecessary: false)?.accessibilityValue() as? String, model.item(at: row)?.text, "\(row)")
        }
    }

    func testWithoutAnAddressTheCategoryChangesAlsoWhileTheUserTypes() async throws {
        let model = model((0 ..< 40000).map { "see src/\($0).rs\n" }.joined())
        model.typed = "src/39"
        try await wait("read") { model.isComplete }
        XCTAssertEqual(model.category, .path)
        XCTAssertEqual(model.selected, "src/39999.rs")
    }

    // MARK: The list

    /// The card gets higher only after the rows are there.
    func testEveryRowOfAListThatGrows() async throws {
        let model = model((0 ..< 4).map { "https://a.dev/\($0)\n" }.joined() + (0 ..< 8).map { "src/\($0).rs\n" }.joined())
        defer { model.stop() }
        let host = NSHostingView(rootView: PickView(model: model, palette: ThemePresets.crispDark, pane: { nil }, onAction: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        // As in the app: with constraints, in a window that is there already. Else the table is laid out another way.
        let content = NSView(), overlay = NSView()
        content.wantsLayer = true
        overlay.wantsLayer = true
        window.contentView = content
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.safeAreaRegions = []
        for (view, parent) in [(overlay, content), (host, overlay)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: parent.topAnchor), view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: parent.leadingAnchor), view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            ])
        }
        func table(in view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first }
        for (category, count) in [(PickCategory.url, 4), (.path, 8), (.all, 12), (.url, 4), (.line, 12)] {
            model.show(category)
            try await wait("list") { model.isComplete && model.count == count }
            try await Task.sleep(for: .milliseconds(400))
            let list = try XCTUnwrap(table(in: host))
            XCTAssertEqual(list.numberOfRows, count)
            XCTAssertEqual(list.frame.height, list.rect(ofRow: count - 1).maxY, accuracy: 17, "\(category): nothing below the last row")
            for row in 0 ..< count {
                let layer = try XCTUnwrap(list.view(atColumn: 0, row: row, makeIfNecessary: false)?.layer, "\(category) \(row)")
                XCTAssertGreaterThan(ink(layer), 50, "\(category) \(row) is empty")
            }
        }
    }

    /// AppKit tells nobody that an undo has changed a text field.
    func testTheListFollowsAnUndo() async throws {
        let model = model("https://a.dev/quick https://a.dev/slow\n")
        defer { model.stop() }
        let host = NSHostingView(rootView: PickView(model: model, palette: ThemePresets.crispDark, pane: { nil }, onAction: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await wait("field") { window.firstResponder is NSTextView }
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        try field.undoStep { field.insertText("quick", replacementRange: field.selectedRange()) }
        try await wait("one") { model.isSettled && model.count == 1 }
        try field.undoStep { field.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:))) }
        try await wait("all") { model.isSettled && model.count == 2 }
        for (action, typed, count) in [("undo:", "quick", 1), ("redo:", "", 2), ("undo:", "quick", 1)] {
            field.tryToPerform(Selector((action)), with: nil)
            XCTAssertEqual(field.string, typed)
            XCTAssertEqual(model.typed, typed, action)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(model.count, count, action)
        }
    }

    /// The field is in no window yet when it asks for the focus, about every fourth time. So once says nothing.
    func testTheFieldGetsTheFocusEachTime() async throws {
        for turn in 0 ..< 30 {
            let model = model("https://a.dev/quick\n")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.contentView = NSHostingView(rootView: PickView(model: model, palette: ThemePresets.crispDark, pane: { nil }, onAction: { _ in }))
            window.orderFrontRegardless()
            for _ in 0 ..< 200 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(5)) }
            let isThere = window.firstResponder is NSTextView
            window.orderOut(nil)
            model.stop()
            guard isThere else { return XCTFail("not the \(turn + 1)th time") }
        }
    }

    /// How many points of it are not clear.
    private func ink(_ layer: CALayer) -> Int {
        let width = Int(layer.bounds.width), height = Int(layer.bounds.height)
        var points = [UInt8](repeating: 0, count: width * height * 4)
        points.withUnsafeMutableBytes {
            guard let context = CGContext(
                data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            layer.render(in: context)
        }
        return stride(from: 3, to: points.count, by: 4).filter { points[$0] > 60 }.count
    }
}

extension NSTextView {
    /// The app's event loop makes one step of every key. While a test runs in the app its steps stay open and become one.
    func undoStep(_ change: () throws -> Void) throws {
        let manager = try XCTUnwrap(undoManager)
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        defer { manager.endUndoGrouping() }
        try change()
    }
}
