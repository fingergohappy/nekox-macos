import AppKit
import Carbon.HIToolbox
@testable import Nekox
import XCTest

/// The parts of desktop control by themselves. Events are made but not posted, and controls are read only in a window of the test.
final class DesktopPartsTests: XCTestCase {
    private final class Posted: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [CGEvent] = []
        var events: [CGEvent] { lock.withLock { all } }
        func add(_ event: CGEvent) { lock.withLock { all.append(event) } }
    }

    // MARK: - Mouse and keyboard

    func testEventsAreCompleteAndSayWhoHasMadeThem() async throws {
        let posted = Posted()
        let events = DesktopEvents(post: posted.add, pause: .zero)
        try await events.click(CGPoint(x: 30, y: 40), button: .left, count: 2, pass: DesktopPass())
        XCTAssertEqual(posted.events.map(\.type), [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        XCTAssertEqual(posted.events.map { $0.getIntegerValueField(.mouseEventClickState) }, [0, 1, 1, 2, 2])
        XCTAssertTrue(posted.events.allSatisfy { $0.location == CGPoint(x: 30, y: 40) })

        try await events.press(try XCTUnwrap(DesktopKey(parsing: "cmd+shift+p")), pass: DesktopPass())
        let keys = posted.events.suffix(2)
        XCTAssertEqual(keys.map(\.type), [.keyDown, .keyUp])
        XCTAssertTrue(keys.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_P) })
        XCTAssertTrue(keys.allSatisfy { $0.flags.contains([.maskCommand, .maskShift]) })

        try await events.type("你好", pass: DesktopPass())
        let texts = posted.events.suffix(2).map { event in
            var units = [UniChar](repeating: 0, count: 8), count = 0
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
            return String(decoding: units.prefix(count), as: UTF16.self)
        }
        XCTAssertEqual(texts, ["你好", "你好"])

        try await events.scroll(CGPoint(x: 1, y: 2), dx: 0, dy: 30, pass: DesktopPass())
        XCTAssertEqual(posted.events.last?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -30)
        XCTAssertEqual(posted.events.suffix(2).map(\.type), [.mouseMoved, .scrollWheel], "the system scrolls where the mouse is")
        XCTAssertTrue(posted.events.allSatisfy { $0.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) })
    }

    func testACancelledClickIsStillReleased() async throws {
        let posted = Posted()
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await DesktopEvents(post: posted.add, pause: .milliseconds(1)).click(.zero, button: .right, count: 1, pass: DesktopPass())
        }
        try await call.value
        XCTAssertEqual(posted.events.map(\.type), [.mouseMoved, .rightMouseDown, .rightMouseUp])
    }

    // MARK: - Screen

    func testPointsAreCountedFromTheOtherEnd() {
        XCTAssertEqual(DesktopGeometry.appKit(CGPoint(x: 10, y: 20), mainHeight: 900), CGPoint(x: 10, y: 880))
        // On a display above the main one.
        XCTAssertEqual(DesktopGeometry.appKit(CGPoint(x: -5, y: -100), mainHeight: 900), CGPoint(x: -5, y: 1000))
    }

    func testTheListHasWindowsAndNothingElse() {
        func info(_ id: Int, pid: Int, layer: Int, alpha: Double = 1, width: Double = 3) -> [CFString: Any] {
            [
                kCGWindowNumber: id as NSNumber, kCGWindowOwnerPID: pid as NSNumber, kCGWindowLayer: layer as NSNumber, kCGWindowAlpha: alpha as NSNumber, kCGWindowOwnerName: "App \(pid)",
                kCGWindowName: "Title", kCGWindowBounds: CGRect(x: 1, y: 2, width: width, height: 4).dictionaryRepresentation,
            ]
        }
        let list = [info(1, pid: 5, layer: 25), info(2, pid: 6, layer: 0), info(3, pid: 7, layer: 3), info(4, pid: 7, layer: 0), info(5, pid: 7, layer: 0, alpha: 0), info(6, pid: 7, layer: 0, width: 1)]
        let windows = DesktopScreenshots.windows(from: list, front: 7) { "id.\($0)" }
        XCTAssertEqual(windows.map(\.windowId), [2, 3, 4])
        XCTAssertEqual(windows.map(\.isFront), [false, true, false])
        XCTAssertEqual(windows[0], DesktopWindow(
            windowId: 2, app: "App 6", bundleId: "id.6", title: "Title", frame: .init(CGRect(x: 1, y: 2, width: 3, height: 4)), isFront: false
        ))
    }

    func testABigScreenshotGetsSmallerAndSaysItsScale() throws {
        let width = 800, height = 500
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for index in bytes.indices where index % 4 != 3 { bytes[index] = UInt8.random(in: 0 ... 255) }
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let whole = try DesktopScreenshots.encode(image, pointWidth: 400, maxBytes: .max)
        XCTAssertEqual([whole.width, whole.height], [width, height])
        XCTAssertEqual(whole.scale, 2)
        let small = try DesktopScreenshots.encode(image, pointWidth: 400, maxBytes: 200_000)
        XCTAssertLessThanOrEqual(small.data.count, 200_000)
        XCTAssertLessThan(small.width, width)
        XCTAssertEqual(small.scale, Double(small.width) / 400)
        XCTAssertEqual(NSBitmapImageRep(data: small.data)?.pixelsWide, small.width)
    }

    func testWorkThatDoesNotComeBackIsLeft() async {
        let start = ContinuousClock.now
        do {
            try await withinDesktopTime(.milliseconds(50), "late") {
                await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 2) { done.resume() } }
            }
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? DesktopError, DesktopError(.failed, "late"))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    // MARK: - Programs

    func testAScriptReturnsItsResultOrOnlyTheNumberOfItsError() async throws {
        let output = try await DesktopApps().runScript("return \"你好\" & (1 + 1)", pass: DesktopPass())
        XCTAssertEqual(output, "你好2")
        do {
            _ = try await DesktopApps().runScript("error \"secret text\" number 77", pass: DesktopPass())
            XCTFail("Expected an error")
        } catch let error as DesktopError {
            XCTAssertEqual(error.code, .failed)
            XCTAssertTrue(error.message.contains("77"), error.message)
            XCTAssertFalse(error.message.contains("secret"), error.message)
        }
        XCTAssertEqual(DesktopApps.scriptError("1:2: execution error: Not authorized to send Apple events to Mail. (-1743)\n").code, .permission)
        XCTAssertEqual(DesktopApps.scriptError("12:20: syntax error: Expected end of line. (-2741)\n").message, "The script failed at 12:20 with error -2741.")
    }

    func testAStopAlsoEndsWhatAProgramHasStarted() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-child-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let call = Task { try await DesktopProgram.run("/bin/sh", ["-c", "sleep 100 & echo $! > '\(file.path)'; wait"]) }
        var child: pid_t?
        for _ in 0 ..< 200 where child == nil {
            try await Task.sleep(for: .milliseconds(10))
            child = (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let pid = try XCTUnwrap(child)
        XCTAssertEqual(kill(pid, 0), 0)
        let start = ContinuousClock.now
        call.cancel()
        do {
            _ = try await call.value
            XCTFail("Expected it to be cancelled")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        for _ in 0 ..< 200 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kill(pid, 0), -1)
    }

    @MainActor
    func testAppsAndFilesAreLookedUp() throws {
        let apps = DesktopApps()
        XCTAssertEqual(try apps.locate(.app("TextEdit")).app.bundleID, "com.apple.TextEdit")
        XCTAssertEqual(try apps.locate(.app("com.apple.TextEdit")).app.bundleID, "com.apple.TextEdit")
        XCTAssertThrowsError(try apps.locate(.app("No Such App"))) { XCTAssertEqual(($0 as? DesktopError)?.code, .notFound) }
        XCTAssertThrowsError(try apps.locate(.url(URL(fileURLWithPath: "/no/such/file")))) { XCTAssertEqual(($0 as? DesktopError)?.code, .notFound) }

        // A link with a harmless name to something a terminal would run.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("a.command"), link = folder.appendingPathComponent("notes.txt")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        let located = try apps.locate(.url(link))
        XCTAssertTrue(DesktopRules.isSensitive(located.app), located.app.bundleID)
        XCTAssertEqual(located.link?.lastPathComponent, "a.command")
    }

    // MARK: - Controls

    @MainActor
    func testTheControlsOfAWindowOfTheTest() async throws {
        try XCTSkipIf(DesktopMac().isLocked, "While the screen is locked, no app gives out its controls.")
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Desktop test"
        final class Target: NSObject {
            var presses = 0
            var wasOnMain = true
            @objc func press() {
                presses += 1
                wasOnMain = wasOnMain && Thread.isMainThread
            }
        }
        let target = Target()
        let button = NSButton(title: "Count", target: target, action: #selector(Target.press))
        button.frame = NSRect(x: 20, y: 20, width: 100, height: 30)
        let field = NSTextField(string: "plain")
        field.frame = NSRect(x: 20, y: 80, width: 200, height: 24)
        let password = NSSecureTextField(string: "hunter2")
        password.frame = NSRect(x: 20, y: 120, width: 200, height: 24)
        for view in [button, field, password] { window.contentView?.addSubview(view) }
        window.orderFrontRegardless()
        defer { window.close() }

        let elements = DesktopAccessibility()
        let id = try XCTUnwrap(CGWindowID(exactly: window.windowNumber))
        let tree = try await elements.tree(of: ProcessInfo.processInfo.processIdentifier, window: id, depth: nil)
        func all(_ node: DesktopNode) -> [DesktopNode] { [node] + node.children.flatMap(all) }
        let nodes = all(tree.root)
        XCTAssertEqual(tree.root.title, "Desktop test")
        XCTAssertNil(tree.isTruncated)
        XCTAssertEqual(Set(nodes.map(\.id)).count, nodes.count)
        XCTAssertEqual(nodes.first { $0.value == "plain" }?.isSecure, false)
        let secure = try XCTUnwrap(nodes.first(where: \.isSecure))
        XCTAssertNil(secure.value)
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(tree), encoding: .utf8))
        XCTAssertFalse(json.contains("hunter2"))
        XCTAssertTrue(json.contains("\"value\":null"))

        let count = try XCTUnwrap(nodes.first { $0.title == "Count" })
        let countID = DesktopElementID(snapshot: tree.snapshot, id: count.id)
        let facts = try await elements.facts(of: countID)
        XCTAssertEqual(facts.windowID, id)
        XCTAssertEqual(facts.labels.first, "Count")
        try await elements.press(countID, action: nil, pass: DesktopPass())
        XCTAssertEqual(target.presses, 1)
        XCTAssertTrue(target.wasOnMain)
        let stopped = DesktopPass()
        stopped.revoke()
        do {
            try await elements.press(countID, action: nil, pass: stopped)
            XCTFail("Expected it to be stopped")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(target.presses, 1)
        XCTAssertEqual(facts.windowTitle.text, "Desktop test")

        let plain = DesktopElementID(snapshot: tree.snapshot, id: try XCTUnwrap(nodes.first { $0.value == "plain" }).id)
        try await elements.set(plain, text: "changed", pass: DesktopPass())
        XCTAssertEqual(field.stringValue, "changed")
        await code(.denied) { try await elements.set(.init(snapshot: tree.snapshot, id: secure.id), text: "x", pass: DesktopPass()) }
        XCTAssertEqual(password.stringValue, "hunter2")

        button.title = "Delete"
        await code(.stale) { try await elements.press(countID, action: nil, pass: DesktopPass()) }
        button.title = "Count"
        await code(.notFound) { try await elements.press(.init(snapshot: tree.snapshot, id: "9999"), action: nil, pass: DesktopPass()) }
        await code(.stale) { try await elements.press(.init(snapshot: "other", id: count.id), action: nil, pass: DesktopPass()) }
        XCTAssertEqual(target.presses, 1)

        let small = try await DesktopAccessibility(limits: .init(nodes: 2)).tree(of: ProcessInfo.processInfo.processIdentifier, window: id, depth: nil)
        XCTAssertEqual(small.isTruncated, true)
        XCTAssertEqual(all(small.root).count, 2)
    }

    /// What says that a button deletes can be in its description, or deep inside of it.
    @MainActor
    func testEverythingThatNamesAButtonIsRead() async throws {
        try XCTSkipIf(DesktopMac().isLocked, "While the screen is locked, no app gives out its controls.")
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func part(_ role: NSAccessibility.Role, _ title: String, y: CGFloat, height: CGFloat = 40, in parent: NSView?) -> NSView {
            let view = NSView(frame: NSRect(x: 10, y: y, width: 200, height: height))
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(role)
            if role == .staticText { view.setAccessibilityValue(title) } else { view.setAccessibilityTitle(title) }
            (parent ?? window.contentView)?.addSubview(view)
            return view
        }
        let described = part(.button, "OK", y: 20, in: nil)
        described.setAccessibilityLabel("Delete message")
        let nested = part(.button, "Three", y: 100, height: 100, in: nil)
        let inner = part(.group, "", y: 5, height: 90, in: part(.group, "", y: 5, height: 95, in: nested))
        _ = part(.staticText, "Erase", y: 60, height: 20, in: inner)
        window.orderFrontRegardless()
        defer { window.close() }

        let elements = DesktopAccessibility(), pid = ProcessInfo.processInfo.processIdentifier
        let tree = try await elements.tree(of: pid, window: CGWindowID(exactly: window.windowNumber), depth: nil)
        func all(_ node: DesktopNode) -> [DesktopNode] { [node] + node.children.flatMap(all) }
        func labels(_ title: String) async throws -> [String] {
            let node = try XCTUnwrap(all(tree.root).first { $0.title == title })
            return try await elements.facts(of: .init(snapshot: tree.snapshot, id: node.id)).labels
        }
        let ok = try await labels("OK"), three = try await labels("Three")
        XCTAssertTrue(ok.contains("Delete message"), "\(ok)")
        XCTAssertTrue(three.contains("Erase"), "\(three)")
        // The same for a click on an empty part of it.
        let group = try XCTUnwrap(all(tree.root).first { $0.title == "Three" }?.children.first?.children.first)
        let around = try await elements.facts(of: .init(snapshot: tree.snapshot, id: group.id)).labels
        XCTAssertTrue(around.contains("Erase"), "\(around)")
    }

    /// The parts of pages and menus as other apps give them, up to the verdict.
    @MainActor
    func testOnlyTheControlItselfCounts() async throws {
        try XCTSkipIf(DesktopMac().isLocked, "While the screen is locked, no app gives out its controls.")
        final class Pressable: NSView {
            override func accessibilityPerformPress() -> Bool { true }
        }
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        @discardableResult
        func part(_ role: NSAccessibility.Role, _ title: String, in parent: NSView?, isPressable: Bool = false) -> NSView {
            let view = isPressable ? Pressable() : NSView()
            view.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(role)
            view.setAccessibilityIdentifier(title)
            if role == .staticText { view.setAccessibilityValue(title) } else { view.setAccessibilityTitle(title) }
            (parent ?? window.contentView)?.addSubview(view)
            return view
        }
        // A card that can be clicked as a whole, with many things in it.
        let card = part(.group, "Card", in: nil, isPressable: true)
        part(.staticText, "Order 17", in: card)
        part(.button, "Edit", in: card)
        part(.textField, "Note", in: card)
        part(.textField, "Note", in: card)
        part(.staticText, "Trash", in: part(.button, "Bin", in: card))
        for index in 0 ..< 70 { part(.staticText, "Line \(index)", in: card) }
        let countries = part(.menu, "Countries", in: part(.popUpButton, "Country", in: nil))
        for index in 0 ..< 80 { part(.menuItem, "Land \(index)", in: countries) }
        part(.menuItem, "Delete All", in: countries)
        part(.button, "", in: nil)
        part(.checkBox, "", in: nil)
        window.orderFrontRegardless()
        defer { window.close() }

        let elements = DesktopAccessibility()
        let tree = try await elements.tree(of: ProcessInfo.processInfo.processIdentifier, window: CGWindowID(exactly: window.windowNumber), depth: nil)
        func all(_ node: DesktopNode) -> [DesktopNode] { [node] + node.children.flatMap(all) }
        let nodes = all(tree.root), safari = DesktopApp(pid: 7, bundleID: "com.apple.Safari", name: "Safari")
        func verdict(_ role: String, _ title: String, _ action: DesktopAction? = nil) async throws -> DesktopVerdict {
            let node = try XCTUnwrap(nodes.first { $0.role == role && ($0.title == title || $0.value == title) }, "\(role) \(title)")
            let id = DesktopElementID(snapshot: tree.snapshot, id: node.id)
            let facts = try await elements.facts(of: id)
            return DesktopRules.verdict(for: action ?? .press(id, action: nil), at: DesktopTarget(apps: [safari], element: facts), isGranted: true)
        }
        let ordinary: [(String, String, DesktopAction?)] = [
            ("AXGroup", "Card", nil), ("AXStaticText", "Order 17", nil), ("AXButton", "Edit", nil), ("AXTextField", "Note", .type("a b")),
            ("AXPopUpButton", "Country", nil), ("AXMenuItem", "Land 3", nil), ("AXButton", "", nil), ("AXCheckBox", "", nil),
            ("AXWindow", "", .click(.zero, button: .left, count: 1)),
        ]
        for (role, title, action) in ordinary {
            let result = try await verdict(role, title, action)
            XCTAssertEqual(result, .allow, "\(role) \(title)")
        }
        // Two controls with the same name are not the same, and one is the same each time.
        let note = try XCTUnwrap(nodes.first { $0.role == "AXTextField" && $0.title == "Note" })
        let twin = try XCTUnwrap(nodes.last { $0.role == "AXTextField" && $0.title == "Note" })
        XCTAssertNotEqual(note.id, twin.id)
        let one = try await elements.facts(of: .init(snapshot: tree.snapshot, id: note.id))
        let again = try await elements.facts(of: .init(snapshot: tree.snapshot, id: note.id))
        let other = try await elements.facts(of: .init(snapshot: tree.snapshot, id: twin.id))
        XCTAssertTrue(one.isSameText(as: again))
        XCTAssertFalse(one.isSameText(as: other))
        // What Return would take in the open menu.
        let popUp = try XCTUnwrap(nodes.first { $0.role == "AXPopUpButton" })
        for (item, chosen) in [("Land 3", ["Land 3"]), ("Delete All", ["Delete All"])] {
            countries.setAccessibilitySelectedChildren(countries.subviews.filter { $0.accessibilityTitle() == item })
            let focus = try await elements.focus(on: .init(snapshot: tree.snapshot, id: popUp.id))
            XCTAssertEqual(focus.highlighted, chosen)
            XCTAssertEqual(focus.element?.role, "AXPopUpButton")
        }
        for (role, title, label) in [("AXButton", "Bin", "Trash"), ("AXStaticText", "Trash", "Trash"), ("AXMenuItem", "Delete All", "Delete All")] {
            let result = try await verdict(role, title)
            XCTAssertEqual(result, .ask(.once(.riskyControl(label))), "\(role) \(title)")
        }
    }

    func testAClickThatIsStoppedDoesNotGoOnWithTheNextOne() async throws {
        let posted = Posted(), pass = DesktopPass()
        let call = Task { try await DesktopEvents(post: posted.add, pause: .milliseconds(20)).click(.zero, button: .left, count: 3, pass: pass) }
        while posted.events.count < 2 { try await Task.sleep(for: .milliseconds(1)) }
        pass.revoke()
        _ = try? await call.value
        XCTAssertEqual(posted.events.map(\.type), [.mouseMoved, .leftMouseDown, .leftMouseUp])
    }

    func testAStopReachesAChildThatDoesNotListen() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nekox-stubborn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        // The child ignores SIGTERM, and the one that started it does not.
        let script = "(trap '' TERM; echo $(exec sh -c 'echo $PPID') > '\(file.path)'; while :; do sleep 0.2; done) & wait"
        let call = Task { try await DesktopProgram.run("/bin/sh", ["-c", script]) }
        var child: pid_t?
        for _ in 0 ..< 200 where child == nil {
            try await Task.sleep(for: .milliseconds(10))
            child = (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let pid = try XCTUnwrap(child)
        call.cancel()
        _ = try? await call.value
        for _ in 0 ..< 250 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kill(pid, 0), -1)
        kill(pid, SIGKILL)
    }

    @MainActor
    private func code(_ code: DesktopError.Code, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("Expected an error", line: line)
        } catch { XCTAssertEqual((error as? DesktopError)?.code, code, "\(error)", line: line) }
    }
}
