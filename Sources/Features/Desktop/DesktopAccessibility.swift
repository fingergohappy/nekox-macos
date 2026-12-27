import ApplicationServices
import Foundation

/// The controls on the screen, by way of the accessibility interface. Each question waits for the app that is asked, so all of
/// this has its own queue, and an app without an answer costs a second at most.
actor DesktopAccessibility: DesktopElements {
    struct Limits: Sendable {
        var nodes = 1500
        var depth = 60
        var seconds = 5.0
        var text = 1000
        /// For everything about one element. An app without an answer can take a second more.
        var factSeconds = 3.0
        var names = 60
        var nameDepth = 6
        var snapshots = 8
    }

    private struct Entry {
        let element: AXUIElement
        let role: String
        let title: String
        let app: pid_t
    }

    private nonisolated let queue = DispatchSerialQueue(label: "com.nekox.desktop.accessibility", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let limits: Limits
    private let everything = AXUIElementCreateSystemWide()
    private var snapshots: [(id: String, entries: [String: Entry])] = []

    init(limits: Limits = Limits()) {
        self.limits = limits
        // For this whole process.
        AXUIElementSetMessagingTimeout(everything, 1)
    }

    func forget() { snapshots = [] }

    // MARK: - Tree

    /// Level by level, so that a long list does not leave the rest of the window out.
    func tree(of pid: pid_t, window: CGWindowID?, depth: Int?) throws -> DesktopTree {
        let deadline = ContinuousClock.now + .seconds(limits.seconds)
        let start = try root(of: pid, window: window)
        guard case let .value(first) = read(start) else { throw Self.noAnswer }

        var nodes: [DesktopNode] = []
        var entries: [String: Entry] = [:]
        var parents: [Int] = []
        var queued: [(element: AXUIElement, parent: Int, level: Int)] = []
        var isTruncated = false
        var failures = 0

        func add(_ element: AXUIElement, _ raw: Raw, parent: Int, level: Int) {
            let id = String(nodes.count + 1)
            nodes.append(DesktopNode(
                id: id, role: raw.role, title: clip(raw.title), value: raw.isSecure ? nil : raw.value.map(clip), isSecure: raw.isSecure,
                frame: DesktopFrame(raw.frame), isEnabled: raw.isEnabled, actions: actions(of: element)
            ))
            parents.append(parent)
            entries[id] = Entry(element: element, role: raw.role, title: raw.title, app: pid)
            // What is in a password field can say what was typed.
            guard !raw.isSecure, !raw.children.isEmpty else { return }
            guard level < limits.depth else { return isTruncated = true }
            guard level < depth ?? .max else { return }
            let index = nodes.count - 1
            queued += raw.children.map { ($0, index, level + 1) }
        }

        add(start, first, parent: -1, level: 0)
        var next = 0
        while next < queued.count {
            try Task.checkCancellation()
            guard nodes.count < limits.nodes, ContinuousClock.now < deadline, failures < 3 else {
                isTruncated = true
                break
            }
            let (element, parent, level) = queued[next]
            next += 1
            switch read(element) {
            case let .value(raw): add(element, raw, parent: parent, level: level)
            case .gone: continue
            case .noAnswer:
                failures += 1
                isTruncated = true
            }
        }

        // Children come after their parents, so from the end each one is complete when it is moved.
        for index in nodes.indices.dropFirst().reversed() {
            nodes[parents[index]].children.append(nodes[index])
        }
        func inOrder(_ node: DesktopNode) -> DesktopNode {
            var node = node
            node.children = node.children.reversed().map(inOrder)
            return node
        }
        let snapshot = UUID().uuidString.lowercased()
        snapshots.append((snapshot, entries))
        if snapshots.count > limits.snapshots { snapshots.removeFirst() }
        return DesktopTree(snapshot: snapshot, root: inOrder(nodes[0]), isTruncated: isTruncated ? true : nil)
    }

    private func root(of pid: pid_t, window: CGWindowID?) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        if let window {
            let (error, value) = Self.attribute(app, kAXWindowsAttribute)
            guard error != .cannotComplete else { throw Self.noAnswer }
            let all = value as? [AXUIElement] ?? []
            guard let found = all.first(where: { Self.windowID(of: $0) == window }) else {
                throw DesktopError(.notFound, "The window has no accessible controls.")
            }
            return found
        }
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = element(app, name) { return window }
        }
        return app
    }

    private func clip(_ text: String) -> String {
        text.count > limits.text ? text.prefix(limits.text) + "…" : text
    }

    // MARK: - Elements of a tree

    private func entry(_ id: DesktopElementID) throws -> (entry: Entry, raw: Raw) {
        guard let snapshot = snapshots.first(where: { $0.id == id.snapshot }) else {
            throw DesktopError(.stale, "The snapshot is not kept any more.")
        }
        guard let entry = snapshot.entries[id.id] else { throw DesktopError(.notFound, "The snapshot has no such element.") }
        switch read(entry.element) {
        case let .value(raw):
            guard raw.role == entry.role, raw.title == entry.title else { throw DesktopError(.stale, "The element is not the same any more.") }
            return (entry, raw)
        case .gone: throw DesktopError(.stale, "The element does not exist any more.")
        case .noAnswer: throw Self.noAnswer
        }
    }

    func facts(of id: DesktopElementID) throws -> DesktopElementFacts {
        let (entry, raw) = try entry(id)
        var facts = facts(of: entry.element, raw)
        if !facts.pids.contains(entry.app) { facts.pids.append(entry.app) }
        return facts
    }

    func press(_ id: DesktopElementID, action: String?, pass: DesktopPass) throws {
        let (entry, raw) = try entry(id)
        guard !raw.isSecure else { throw DesktopError(.denied, "Password fields are left to the user.") }
        let name = action ?? kAXPressAction
        guard actions(of: entry.element).contains(name) else { throw DesktopError(.invalid, "The element has no such action.") }
        try pass.check()
        try check(Self.perform(name, on: entry.element, pass))
    }

    func set(_ id: DesktopElementID, text: String, pass: DesktopPass) throws {
        let (entry, raw) = try entry(id)
        guard !raw.isSecure else { throw DesktopError(.denied, "Password fields are left to the user.") }
        let isSettable = Self.asking(entry.element) {
            var isSettable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable($0, kAXValueAttribute as CFString, &isSettable) == .success && isSettable.boolValue
        }
        guard isSettable else {
            throw DesktopError(.invalid, "The value of the element cannot be set.")
        }
        try check(Self.asking(entry.element) {
            // Right before, for Nekox itself on the main thread, where a stop comes from.
            guard (try? pass.check()) != nil else { return nil }
            return AXUIElementSetAttributeValue($0, kAXValueAttribute as CFString, text as CFString)
        })
    }

    /// Nil when it was stopped before.
    private func check(_ error: AXError?) throws {
        guard let error else { throw CancellationError() }
        switch error {
        case .success: return
        case .invalidUIElement: throw DesktopError(.stale, "The element does not exist any more.")
        // An app that opens a dialog in answer to a press comes back only when it is closed.
        case .cannotComplete: throw DesktopError(.failed, "The app has not confirmed the action, which may still have worked.")
        default: throw DesktopError(.failed, "The app refused the action (\(error.rawValue)).")
        }
    }

    // MARK: - Elements by place

    /// Asks the app that has the window there. All apps together could also find a window that lets clicks through.
    func element(at point: CGPoint, in pid: pid_t) -> DesktopElementFacts? {
        let found = Self.asking(AXUIElementCreateApplication(pid)) {
            var found: AXUIElement?
            return AXUIElementCopyElementAtPosition($0, Float(point.x), Float(point.y), &found) == .success ? found : nil
        }
        guard let found, case let .value(raw) = read(found) else { return nil }
        return facts(of: found, raw)
    }

    func focus(in pid: pid_t) -> DesktopFocus {
        let app = AXUIElementCreateApplication(pid), patience = Patience(limits.factSeconds)
        // The first one also finds a panel of an app that is not in front.
        let focused = (pid == Self.ownPID ? nil : element(everything, kAXFocusedUIElementAttribute)) ?? patience.element(app, kAXFocusedUIElementAttribute)
        return focus(on: focused, of: app, patience)
    }

    func focus(on id: DesktopElementID) throws -> DesktopFocus {
        let entry = try entry(id).entry
        return focus(on: entry.element, of: AXUIElementCreateApplication(entry.app), Patience(limits.factSeconds))
    }

    private func focus(on focused: AXUIElement?, of app: AXUIElement, _ patience: Patience) -> DesktopFocus {
        var focus = DesktopFocus()
        if let focused, case let .value(raw) = patience.read(focused) {
            focus.element = facts(of: focused, raw, patience)
            focus.highlighted = highlighted(in: focused, raw, patience)
        }
        if focus.highlighted.isEmpty, let bar = patience.element(app, kAXMenuBarAttribute) { focus.highlighted = chosen(in: bar, patience) }
        focus.defaultLabels = defaultLabels(around: focused, in: app, patience)
        return focus
    }

    /// Of the dialog that the element is in, or else of its window. The one in front can be another.
    private func defaultLabels(around element: AXUIElement?, in app: AXUIElement, _ patience: Patience) -> [String] {
        for (start, name) in [(element, kAXTopLevelUIElementAttribute), (element, kAXWindowAttribute), (app, kAXFocusedWindowAttribute)] {
            if let start, let window = patience.element(start, name), let button = patience.element(window, kAXDefaultButtonAttribute),
               case let .value(raw) = patience.read(button) { return names(of: raw, patience) }
        }
        return []
    }

    /// What Return would take, while the focus is on what has opened the list.
    private func highlighted(in focused: AXUIElement, _ raw: Raw, _ patience: Patience) -> [String] {
        // The way of the web to say it.
        if let active = patience.element(focused, "AXActiveElement"), !CFEqual(active, focused), case let .value(raw) = patience.read(active) {
            return names(of: raw, patience)
        }
        if raw.role == kAXMenuRole { return chosen(in: focused, patience) }
        if raw.role == kAXListRole { return chosen(in: focused, patience, only: kAXStaticTextRole) }
        if let menu = patience.element(focused, kAXShownMenuUIElementAttribute) { return chosen(in: menu, patience) }
        guard [kAXPopUpButtonRole, kAXMenuButtonRole].contains(raw.role) else { return [] }
        for child in raw.children.prefix(3) {
            if case let .value(menu) = patience.read(child), menu.role == kAXMenuRole { return chosen(in: child, patience) }
        }
        return []
    }

    /// Down through the menus that are open.
    private func chosen(in menu: AXUIElement, _ patience: Patience, only role: String? = nil) -> [String] {
        var menu = menu, labels: [String] = []
        for _ in 0 ..< 8 {
            guard let item = (patience.value(menu, kAXSelectedChildrenAttribute) as? [AXUIElement])?.first,
                  case let .value(raw) = patience.read(item), role == nil || raw.role == role else { break }
            // The name of an open menu says nothing: only the last one counts.
            labels = raw.role == kAXMenuBarItemRole ? [] : names(of: raw, patience)
            guard let next = raw.children.first else { break }
            menu = next
        }
        return labels
    }

    func dialogButtons(in pid: pid_t) -> [String] {
        let patience = Patience(limits.factSeconds)
        guard let window = patience.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
              case let .value(raw) = patience.read(window) else { return [] }
        var count = limits.names
        func buttons(in level: [AXUIElement], isDialog: Bool, depth: Int) -> [String] {
            level.flatMap { element -> [String] in
                guard count > 0, case let .value(raw) = patience.read(element) else { return [] }
                count -= 1
                if raw.role == kAXSheetRole { return buttons(in: raw.children, isDialog: true, depth: 0) }
                guard isDialog else { return [] }
                if raw.role == kAXButtonRole { return raw.names }
                return depth < 3 ? buttons(in: raw.children, isDialog: true, depth: depth + 1) : []
            }
        }
        let isDialog = raw.role == kAXSheetRole || [kAXDialogSubrole, kAXSystemDialogSubrole].contains(raw.subrole)
        return buttons(in: raw.children, isDialog: isDialog, depth: 0).filter { !$0.isEmpty }
    }

    private func facts(of element: AXUIElement, _ raw: Raw, _ patience: Patience? = nil) -> DesktopElementFacts {
        let patience = patience ?? Patience(limits.factSeconds)
        var facts = DesktopElementFacts()
        facts.role = raw.role
        facts.isSecure = raw.isSecure
        facts.isInMenu = Self.menus.contains(raw.role)
        facts.pids = pid(of: element).map { [$0] } ?? []
        // First, because the windows of Nekox are told apart by it.
        if let window = raw.role == kAXWindowRole ? element : patience.element(element, kAXWindowAttribute) {
            facts.windowID = Self.windowID(of: window)
            if let owner = pid(of: window), !facts.pids.contains(owner) { facts.pids.append(owner) }
            facts.windowTitle.text = clip(patience.value(window, kAXTitleAttribute) as? String ?? "")
            facts.document = (patience.value(window, kAXDocumentAttribute) as? String).flatMap(URL.init(string:))
        }
        facts.labels = names(of: raw, patience)
        guard !DesktopElementFacts.buttons.contains(raw.role) else { return facts }
        // In a page, a text for editing can have any role.
        let text = patience.element(element, "AXHighestEditableAncestor") ?? (DesktopElementFacts.textFields.contains(raw.role) ? element : nil)
        if let text {
            facts.isTextInput = true
            facts.text = DesktopIdentity(reference: text)
            return facts
        }

        // A click on the text in a button presses the button. Only the nearest one counts, and not what else can be clicked around it.
        var parent = patience.element(element, kAXParentAttribute)
        for _ in 0 ..< 10 {
            guard let current = parent, case let .value(around) = patience.read(current), !Self.borders.contains(around.role) else { break }
            if Self.menus.contains(around.role) { facts.isInMenu = true }
            if DesktopElementFacts.buttons.contains(around.role) {
                facts.enclosingButton = around.role
                for name in names(of: around, patience) where !facts.labels.contains(name) { facts.labels.append(name) }
                break
            }
            parent = patience.element(current, kAXParentAttribute)
        }
        return facts
    }

    /// One limit for all the questions about something. It ends with the first one that the app does not answer.
    private final class Patience {
        private let end: ContinuousClock.Instant
        private var isOver = false

        init(_ seconds: Double) { end = .now + .seconds(seconds) }

        private var hasTime: Bool { !isOver && ContinuousClock.now < end && !Task.isCancelled }

        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            guard hasTime else { return nil }
            let (error, value) = DesktopAccessibility.attribute(element, name)
            if error == .cannotComplete { isOver = true }
            return value
        }

        func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
            guard let value = value(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }

        func read(_ element: AXUIElement) -> Reading {
            guard hasTime else { return .noAnswer }
            let reading = DesktopAccessibility.read(element)
            if case .noAnswer = reading { isOver = true }
            return reading
        }
    }

    /// What names it. A button also has the texts in it, but not the buttons and menus in it: those are something else.
    private func names(of raw: Raw, _ patience: Patience) -> [String] {
        // The title of a window or a page is not that of a place in it.
        guard !Self.borders.contains(raw.role) else { return [] }
        var labels: [String] = []
        func add(_ raw: Raw) {
            for name in raw.names + (raw.role == kAXStaticTextRole ? [raw.value ?? ""] : []) where !name.isEmpty && !labels.contains(name) {
                labels.append(clip(name))
            }
        }
        add(raw)
        guard DesktopElementFacts.buttons.contains(raw.role) else { return labels }
        var level = raw.children, count = limits.names
        for _ in 0 ..< limits.nameDepth {
            var next: [AXUIElement] = []
            for child in level.prefix(max(0, count)) {
                guard case let .value(content) = patience.read(child), !content.isSecure, !Self.menus.contains(content.role),
                      !DesktopElementFacts.buttons.contains(content.role) else { continue }
                add(content)
                next += content.children
            }
            count -= level.count
            level = next
        }
        return labels
    }

    private static let menus: Set<String> = [kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole, kAXMenuBarItemRole]
    private static let borders: Set<String> = [kAXWindowRole, kAXApplicationRole, "AXWebArea", kAXScrollAreaRole, kAXSheetRole]
    private static let noAnswer = DesktopError(.failed, "The app does not answer.")

    // MARK: - Reading

    private struct Raw {
        var role = ""
        var subrole = ""
        var isSecure = false
        /// The title, or else the description.
        var title = ""
        var names: [String] = []
        var value: String?
        var frame = CGRect.zero
        var isEnabled = true
        var children: [AXUIElement] = []
    }

    private enum Reading {
        case value(Raw)
        case gone
        case noAnswer
    }

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]

    /// All at once: every question goes to the other app and back.
    private static func read(_ element: AXUIElement) -> Reading {
        let (error, values) = asking(element) {
            var values: CFArray?
            return (AXUIElementCopyMultipleAttributeValues($0, attributes as CFArray, AXCopyMultipleAttributeOptions(), &values), values)
        }
        guard error == .success, let all = values as? [AnyObject], all.count == attributes.count else {
            return error == .cannotComplete ? .noAnswer : .gone
        }
        var raw = Raw()
        raw.role = all[0] as? String ?? ""
        // An element that is gone can still answer, with an error for each attribute.
        guard !raw.role.isEmpty else { return .gone }
        raw.subrole = all[1] as? String ?? ""
        raw.isSecure = [raw.role, raw.subrole].contains(kAXSecureTextFieldSubrole)
        let title = all[2] as? String ?? ""
        let description = all[3] as? String ?? ""
        raw.title = title.isEmpty ? description : title
        raw.names = [title, description, all[4] as? String ?? ""]
        if !raw.isSecure { raw.value = text(all[5]) }
        var origin = CGPoint.zero, size = CGSize.zero
        if let value = axValue(all[6]) { AXValueGetValue(value, .cgPoint, &origin) }
        if let value = axValue(all[7]) { AXValueGetValue(value, .cgSize, &size) }
        raw.frame = CGRect(origin: origin, size: size)
        raw.isEnabled = all[8] as? Bool ?? true
        raw.children = all[9] as? [AXUIElement] ?? []
        return .value(raw)
    }

    private static func axValue(_ value: AnyObject) -> AXValue? {
        CFGetTypeID(value) == AXValueGetTypeID() ? (value as! AXValue) : nil
    }

    private static func text(_ value: AnyObject) -> String? {
        if let text = value as? String { return text }
        guard let number = value as? NSNumber else { return nil }
        return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
    }

    private func read(_ element: AXUIElement) -> Reading { Self.read(element) }

    private static func attribute(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        asking(element) {
            var value: CFTypeRef?
            return (AXUIElementCopyAttributeValue($0, name as CFString, &value), value)
        }
    }

    private nonisolated func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = Self.attribute(element, name).1, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private nonisolated func actions(of element: AXUIElement) -> [String] {
        Self.asking(element) {
            var names: CFArray?
            guard AXUIElementCopyActionNames($0, &names) == .success else { return [] }
            return names as? [String] ?? []
        }
    }

    private func pid(of element: AXUIElement) -> pid_t? { Self.pid(of: element) }

    private static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    // MARK: - Nekox itself

    private static let ownPID = ProcessInfo.processInfo.processIdentifier

    /// Questions about Nekox do not go to another process: AppKit answers them on the thread that asks, so that has to be the
    /// main thread. It never waits for the queue of this actor.
    private static func asking<T>(_ element: AXUIElement, _ body: (AXUIElement) -> T) -> T {
        guard pid(of: element) == ownPID, !Thread.isMainThread else { return body(element) }
        return onMain { body(element) }
    }

    private static func onMain<T>(_ body: () -> T) -> T {
        withoutActuallyEscaping(body) { body in
            // Safe, because this thread waits until the other one is done with them.
            nonisolated(unsafe) let body = body
            nonisolated(unsafe) var result: T?
            DispatchQueue.main.sync { result = body() }
            return result!
        }
    }

    private static func perform(_ action: String, on element: AXUIElement, _ pass: DesktopPass) -> AXError? {
        guard pid(of: element) == ownPID, !Thread.isMainThread else { return AXUIElementPerformAction(element, action as CFString) }
        final class Call: @unchecked Sendable {
            let element: AXUIElement
            var error: AXError?
            let done = DispatchSemaphore(value: 0)
            init(_ element: AXUIElement) { self.element = element }
        }
        // A press that opens a menu comes back when it is closed. For other apps the time limit of the messages sees to that.
        let call = Call(element)
        DispatchQueue.main.async {
            if (try? pass.check()) != nil { call.error = AXUIElementPerformAction(call.element, action as CFString) }
            call.done.signal()
        }
        return call.done.wait(timeout: .now() + 1) == .success ? call.error : .cannotComplete
    }

    // MARK: - Windows

    /// There is no public way from an element to the number of its window. Without this one a tree has no `windowId`, and a control
    /// in Nekox counts as protected.
    private static let getWindow: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    }()

    private static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let getWindow else { return nil }
        return asking(element) {
            var id: CGWindowID = 0
            return getWindow($0, &id) == .success && id != 0 ? id : nil
        }
    }
}
