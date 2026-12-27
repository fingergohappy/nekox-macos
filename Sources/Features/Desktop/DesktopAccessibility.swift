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
        /// For the names around and in one element. An app without an answer can take a second more.
        var nameSeconds = 3.0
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
            let (error, value) = attribute(app, kAXWindowsAttribute)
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
        let app = AXUIElementCreateApplication(pid)
        var focus = DesktopFocus()
        // The first one also finds a panel of an app that is not in front.
        var focused = pid == Self.ownPID ? nil : element(everything, kAXFocusedUIElementAttribute)
        if focused == nil { focused = element(app, kAXFocusedUIElementAttribute) }
        if let focused, case let .value(raw) = read(focused) { focus.element = facts(of: focused, raw) }
        if let window = element(app, kAXFocusedWindowAttribute), let button = element(window, kAXDefaultButtonAttribute),
           case let .value(raw) = read(button)
        {
            var names = Names(limits)
            names.add(raw)
            collect(raw, &names)
            focus.defaultLabels = names.labels
            if names.isIncomplete { focus.element?.isUncertain = true }
        }
        return focus
    }

    private func facts(of element: AXUIElement, _ raw: Raw) -> DesktopElementFacts {
        var facts = DesktopElementFacts()
        facts.role = raw.role
        facts.isSecure = raw.isSecure
        facts.isTextInput = Self.textInputs.contains(raw.role)
        facts.isInMenu = raw.role.hasPrefix("AXMenu")
        facts.pids = pid(of: element).map { [$0] } ?? []

        // A button often has its title in a text of its own, and a click on that text presses the button.
        var names = Names(limits)
        names.add(raw)
        var isButton = Self.pressable.contains(raw.role)
        if isPressable(element, raw) { collect(raw, &names) }
        var parent = self.element(element, kAXParentAttribute)
        for _ in 0 ..< 10 {
            guard let current = parent, names.hasTime else { break }
            guard case let .value(around) = read(current) else {
                names.isIncomplete = true
                break
            }
            guard !Self.borders.contains(around.role) else { break }
            if around.role.hasPrefix("AXMenu") { facts.isInMenu = true }
            if isPressable(current, around) {
                isButton = isButton || Self.pressable.contains(around.role)
                names.add(around)
                collect(around, &names)
            }
            parent = self.element(current, kAXParentAttribute)
        }
        facts.labels = names.labels

        let (error, value) = attribute(element, kAXWindowAttribute)
        var window = value.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        if raw.role == kAXWindowRole { window = element }
        if let window {
            facts.windowID = Self.windowID(of: window)
            if let owner = pid(of: window), !facts.pids.contains(owner) { facts.pids.append(owner) }
            facts.windowTitle.text = clip(attribute(window, kAXTitleAttribute).1 as? String ?? "")
            facts.document = (attribute(window, kAXDocumentAttribute).1 as? String).flatMap(URL.init(string:))
        }
        // A button without a name could do anything.
        facts.isUncertain = names.isIncomplete || !names.hasTime || error == .cannotComplete || isButton && names.labels.isEmpty
        return facts
    }

    /// Pages make buttons of anything.
    private func isPressable(_ element: AXUIElement, _ raw: Raw) -> Bool {
        if Self.pressable.contains(raw.role) { return true }
        return !Self.textInputs.contains(raw.role) && !Self.borders.contains(raw.role) && actions(of: element).contains(kAXPressAction)
    }

    /// What names one element, with a limit for all the questions together.
    private struct Names {
        private(set) var labels: [String] = []
        var isIncomplete = false
        private let end: ContinuousClock.Instant
        private let clip: Int
        var count: Int

        init(_ limits: Limits) {
            end = .now + .seconds(limits.nameSeconds)
            (count, clip) = (limits.names, limits.text)
        }

        var hasTime: Bool { ContinuousClock.now < end && !Task.isCancelled }

        mutating func add(_ raw: Raw) {
            var names = raw.names
            if DesktopAccessibility.namedByValue.contains(raw.role), let value = raw.value { names.append(value) }
            for name in names where !name.isEmpty && !labels.contains(name) {
                labels.append(name.count > clip ? name.prefix(clip) + "…" : name)
            }
        }
    }

    /// The names of what is in it, level by level.
    private func collect(_ raw: Raw, _ names: inout Names) {
        var level = raw.children
        for _ in 0 ..< limits.nameDepth where !level.isEmpty {
            var next: [AXUIElement] = []
            for child in level {
                guard names.count > 0, names.hasTime else { return names.isIncomplete = true }
                names.count -= 1
                switch read(child) {
                case let .value(content):
                    names.add(content)
                    if !content.isSecure { next += content.children }
                case .gone: continue
                case .noAnswer: names.isIncomplete = true
                }
            }
            level = next
        }
        if !level.isEmpty { names.isIncomplete = true }
    }

    private static let namedByValue: Set<String> = [kAXStaticTextRole, kAXPopUpButtonRole, kAXMenuButtonRole]
    private static let textInputs: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    private static let pressable: Set<String> = [
        kAXButtonRole, "AXLink", kAXMenuItemRole, kAXMenuBarItemRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole, kAXRadioButtonRole,
    ]
    private static let borders: Set<String> = [kAXWindowRole, kAXApplicationRole, "AXWebArea", kAXScrollAreaRole, kAXSheetRole]
    private static let noAnswer = DesktopError(.failed, "The app does not answer.")

    // MARK: - Reading

    private struct Raw {
        var role = ""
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
    private nonisolated func read(_ element: AXUIElement) -> Reading {
        let (error, values) = Self.asking(element) {
            var values: CFArray?
            return (AXUIElementCopyMultipleAttributeValues($0, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(), &values), values)
        }
        guard error == .success, let all = values as? [AnyObject], all.count == Self.attributes.count else {
            return error == .cannotComplete ? .noAnswer : .gone
        }
        var raw = Raw()
        raw.role = all[0] as? String ?? ""
        // An element that is gone can still answer, with an error for each attribute.
        guard !raw.role.isEmpty else { return .gone }
        raw.isSecure = [raw.role, all[1] as? String].contains(kAXSecureTextFieldSubrole)
        let title = all[2] as? String ?? ""
        let description = all[3] as? String ?? ""
        raw.title = title.isEmpty ? description : title
        raw.names = [title, description, all[4] as? String ?? ""]
        if !raw.isSecure { raw.value = Self.text(all[5]) }
        var origin = CGPoint.zero, size = CGSize.zero
        if let value = Self.axValue(all[6]) { AXValueGetValue(value, .cgPoint, &origin) }
        if let value = Self.axValue(all[7]) { AXValueGetValue(value, .cgSize, &size) }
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

    private nonisolated func attribute(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        Self.asking(element) {
            var value: CFTypeRef?
            return (AXUIElementCopyAttributeValue($0, name as CFString, &value), value)
        }
    }

    private nonisolated func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name).1, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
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
