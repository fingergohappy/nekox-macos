import AppKit
import Carbon.HIToolbox
import Observation
import os

/// Something the user has to allow.
struct DesktopRequest: Equatable, Sendable, Identifiable {
    let id = UUID()
    var caller: DesktopCaller
    var action: DesktopAction
    var asking: DesktopAsking
    var target = DesktopTarget()
    var shownAt: ContinuousClock.Instant

    /// The one that is the reason for the question, if one is.
    var app: DesktopApp? {
        switch asking {
        case let .once(.sensitiveApp(app?)): app
        case .once(.riskyKey): target.apps.first(where: DesktopRules.isForMessages) ?? target.apps.first
        default: target.apps.first
        }
    }

    /// The same for the name of what would be pressed.
    var control: String? {
        if case let .once(.riskyControl(label)) = asking { return label }
        return target.element?.labels.first
    }
}

/// Something that is being done right now.
struct DesktopRun: Equatable, Sendable, Identifiable {
    let id = UUID()
    var caller: DesktopCaller
    var action: DesktopAction
    var app: DesktopApp?
    var windowID: CGWindowID?
}

/// Where an event of the mouse or the keyboard comes from.
struct DesktopEventOrigin: Equatable, Sendable {
    /// Zero for the devices.
    var processID: Int64
    var stateID: Int64

    init(processID: Int64, stateID: Int64) {
        self.processID = processID
        self.stateID = stateID
    }

    init(_ event: CGEvent) {
        processID = event.getIntegerValueField(.eventSourceUnixProcessID)
        stateID = event.getIntegerValueField(.eventSourceStateID)
    }

    /// Made by a device and not by a program.
    var isDevice: Bool {
        processID == 0 && stateID == Int64(CGEventSourceStateID.hidSystemState.rawValue)
    }
}

/// Lets one in after the other.
@MainActor
final class DesktopQueue {
    private var isTaken = false
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, any Error>)] = []

    func enter() async throws {
        try Task.checkCancellation()
        guard isTaken else { return isTaken = true }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in
                guard let index = self.waiting.firstIndex(where: { $0.id == id }) else { return }
                self.waiting.remove(at: index).turn.resume(throwing: CancellationError())
            }
        }
    }

    func leave() {
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().turn.resume() }
    }
}

/// Carries out what an agent, or later the voice, wants done on this Mac, within the rules and with the consent of the user.
/// It knows nothing about how the wishes get here.
@MainActor
@Observable
final class DesktopControl {
    @MainActor
    struct Parts {
        var system: any DesktopSystem
        var windows: any DesktopOwnWindows
        var elements: any DesktopElements
        var screen: any DesktopScreen
        var input: any DesktopInput
        var launcher: any DesktopLauncher
        var inputSources = InputSources.system
        var now: () -> ContinuousClock.Instant = { .now }
        var confirmationTimeout: Duration = .seconds(60)
        /// How long the note stays on the screen after an action. An agent that is allowed to act usually goes on.
        var lingering: Duration = .milliseconds(1500)
        var lingeringWhileAllowed: Duration = .seconds(30)
        /// For windows and input methods to follow, before the next step relies on it.
        var settling: Duration = .milliseconds(150)
        /// The same in a text of many lines, where Return seldom goes anywhere.
        var glance: Duration = .milliseconds(20)
    }

    /// Someone who clicks where the question comes up has not read it.
    static let readingTime: Duration = .milliseconds(500)
    nonisolated static let stopShortcut = KeyShortcut(keyCode: UInt16(kVK_Escape), option: true, control: true)

    private(set) var isEnabled = false
    private(set) var permissions: DesktopPermissions
    /// What to show on the screen: the action in progress, and for a while the last one.
    private(set) var shown: DesktopRun? { didSet { if shown != oldValue { onChange?() } } }
    private(set) var request: DesktopRequest? { didSet { onChange?() } }
    private(set) var grants = DesktopGrants()

    /// For the panels.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let parts: Parts
    @ObservationIgnored private var calls: [UUID: Call] = [:]
    @ObservationIgnored private var runs: [DesktopRun] = []
    @ObservationIgnored private var hiding: Task<Void, any Error>?
    @ObservationIgnored private var answer: CheckedContinuation<Answer, Never>?
    /// There is one mouse and one keyboard. Who waits for the user does not keep the others from them.
    @ObservationIgnored private let acting = DesktopQueue()
    @ObservationIgnored private let questions = DesktopQueue()
    private static let log = Logger(subsystem: "Nekox", category: "desktop")

    private struct Call {
        let caller: DesktopCaller.ID
        let pass: DesktopPass
        let task: Task<DesktopValue, any Error>

        func cancel() {
            pass.revoke()
            task.cancel()
        }
    }

    private enum Answer { case allowed, denied, timeout, cancelled }

    init(parts: Parts) {
        self.parts = parts
        permissions = parts.system.permissions
    }

    // MARK: - For the user

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled { stop() }
        refreshPermissions()
    }

    /// Cancels everything, and whoever goes on has to be allowed again. When this is back, nothing more happens.
    func stop() {
        for call in calls.values { call.cancel() }
        grants.removeAll()
        finish(.cancelled)
        hiding?.cancel()
        runs = []
        shown = nil
        Task { [parts] in await parts.elements.forget() }
    }

    func revoke(_ caller: DesktopCaller.ID) {
        for call in calls.values where call.caller == caller { call.cancel() }
        grants.remove(caller)
        if let request, request.caller.id == caller { finish(.cancelled, of: request.id) }
        runs.removeAll { $0.caller.id == caller }
        if shown?.caller.id == caller {
            hiding?.cancel()
            shown = runs.last
        }
    }

    var activeGrants: [DesktopGrants.Grant] { grants.active(at: parts.now()) }

    func minutesLeft(of grant: DesktopGrants.Grant) -> Int {
        max(1, Int((Double((grant.end - parts.now()).components.seconds) / 60).rounded(.up)))
    }

    func refreshPermissions() { permissions = parts.system.permissions }

    func requestPermission(_ permission: DesktopPermission) {
        parts.system.request(permission)
        refreshPermissions()
    }

    /// Counts only when a person did it. False when it did not.
    @discardableResult
    func answer(_ id: DesktopRequest.ID, isAllowed: Bool, from origin: DesktopEventOrigin?) -> Bool {
        guard let request, request.id == id else { return false }
        guard let origin, origin.isDevice else {
            Self.log.notice("ignored an answer from process \(origin?.processID ?? -1), state \(origin?.stateID ?? -1)")
            return false
        }
        guard !isAllowed || parts.now() - request.shownAt >= Self.readingTime else { return false }
        finish(isAllowed ? .allowed : .denied)
        return true
    }

    // MARK: - For callers

    /// Cancelling the task that waits for it stops the action, and so does the end of the time, when nobody waits any more.
    func perform(_ action: DesktopAction, for caller: DesktopCaller, within limit: Duration? = nil) async throws(DesktopError) -> DesktopValue {
        if action == .status { return .status(status) }
        if let error = refusal(of: action) { throw error }
        let id = UUID(), pass = DesktopPass(within: limit)
        let call = Call(caller: caller.id, pass: pass, task: Task { try await carryOut(action, for: caller, pass) })
        calls[id] = call
        let end = limit.map { limit in
            Task {
                try await Task.sleep(for: limit)
                call.cancel()
            }
        }
        defer {
            end?.cancel()
            // Nothing that is still on its way counts any more.
            pass.revoke()
            calls[id] = nil
        }
        do {
            return try await withTaskCancellationHandler { try await call.task.value } onCancel: { call.cancel() }
        } catch let error as DesktopError {
            throw error
        } catch is CancellationError {
            throw .cancelled
        } catch {
            Self.log.error("failed: \(error.localizedDescription)")
            throw DesktopError(.failed, "The action failed.")
        }
    }

    private var status: DesktopStatus {
        refreshPermissions()
        return DesktopStatus(
            enabled: isEnabled, permissions: permissions, isLocked: parts.system.isLocked, frontApp: parts.system.frontApp?.name ?? ""
        )
    }

    private func refusal(of action: DesktopAction) -> DesktopError? {
        let current = parts.system.permissions
        if current != permissions { permissions = current }
        return DesktopRules.refusal(of: action, in: DesktopConditions(isEnabled: isEnabled, isLocked: parts.system.isLocked, permissions: current))
    }

    private func carryOut(_ action: DesktopAction, for caller: DesktopCaller, _ pass: DesktopPass) async throws -> DesktopValue {
        if action.isReading { return try await read(action, for: caller, pass) }
        try await acting.enter()
        var isInside = true
        defer { if isInside { acting.leave() } }

        let target = try await target(of: action)
        switch DesktopRules.verdict(for: action, at: target, isGranted: grants.covers(caller, at: parts.now())) {
        case .allow: break
        case let .refuse(error): throw error
        case let .ask(asking):
            acting.leave()
            isInside = false
            try await askInTurn(asking, action, caller, target, pass)
            try await acting.enter()
            isInside = true
            if let error = refusal(of: action) { throw error }
            guard try await self.target(of: action) == target else { throw Self.changed }
        }
        return try await showing(DesktopRun(caller: caller, action: action, app: target.apps.first, windowID: target.windowID), pass) {
            try await act(action, at: target, pass)
        }
    }

    private static let changed = DesktopError(.stale, "The target changed while the user was asked.")

    private func showing<T>(_ run: DesktopRun, _ pass: DesktopPass, _ body: () async throws -> T) async throws -> T {
        try pass.check()
        hiding?.cancel()
        runs.append(run)
        shown = run
        defer {
            // After a stop it is not there, and nothing comes back.
            let isShown = runs.contains { $0.id == run.id }
            runs.removeAll { $0.id == run.id }
            if !isShown {} else if let other = runs.last { shown = other } else if shown?.id == run.id { hideLater(run) }
        }
        return try await body()
    }

    private func hideLater(_ run: DesktopRun) {
        let isAllowed = !run.action.isReading && grants.covers(run.caller, at: parts.now())
        hiding = Task { [weak self, parts] in
            try await Task.sleep(for: isAllowed ? parts.lingeringWhileAllowed : parts.lingering)
            self?.shown = nil
        }
    }

    // MARK: - Asking

    /// One question at a time.
    private func askInTurn(
        _ asking: DesktopAsking, _ action: DesktopAction, _ caller: DesktopCaller, _ target: DesktopTarget, _ pass: DesktopPass
    ) async throws {
        try await questions.enter()
        defer { questions.leave() }
        if let error = refusal(of: action) { throw error }
        // The answer to the question before may have been for this one too.
        if asking == .forAWhile, grants.covers(caller, at: parts.now()) { return }
        try await ask(asking, action, caller, target, pass)
    }

    private func ask(
        _ asking: DesktopAsking, _ action: DesktopAction, _ caller: DesktopCaller, _ target: DesktopTarget, _ pass: DesktopPass
    ) async throws {
        try pass.check()
        let request = DesktopRequest(caller: caller, action: action, asking: asking, target: target, shownAt: parts.now())
        let timeout = Task { [parts] in
            try await Task.sleep(for: parts.confirmationTimeout)
            finish(.timeout, of: request.id)
        }
        defer { timeout.cancel() }
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation {
                answer = $0
                self.request = request
            }
        } onCancel: {
            Task { @MainActor in self.finish(.cancelled, of: request.id) }
        }
        switch answer {
        // A stop can come between the click and this.
        case .allowed: try pass.run { if asking == .forAWhile { grants.allow(caller, at: parts.now()) } }
        case .denied: throw DesktopError(.denied, "The user did not allow it.")
        case .timeout: throw DesktopError(.notConfirmed, "The user did not answer in time.")
        case .cancelled: throw CancellationError()
        }
    }

    private func finish(_ result: Answer, of id: DesktopRequest.ID? = nil) {
        guard let request, id == nil || id == request.id else { return }
        self.request = nil
        answer?.resume(returning: result)
        answer = nil
    }

    // MARK: - Targets

    private func target(of action: DesktopAction) async throws -> DesktopTarget {
        let system = parts.system, windows = parts.windows
        var target = DesktopTarget()
        switch action {
        case let .press(id, _), let .set(id, _):
            let element = try await parts.elements.facts(of: id)
            if case .press(_, "AXConfirm") = action {
                // It does what Return does there.
                let focus = try await parts.elements.focus(on: id)
                (target.defaultLabels, target.highlighted) = (focus.defaultLabels, focus.highlighted)
            }
            target.element = element
            target.windowID = element.windowID
            target.apps = apps(element.pids)
            if element.pids.contains(windows.pid) {
                target.isOwnControl = element.windowID.map(windows.protected.contains) ?? (!element.isInMenu && !windows.protected.isEmpty)
            }
        case let .click(point, _, _), let .scroll(point, _, _):
            guard system.isOnDisplay(point) else { throw DesktopError(.invalid, "The point is on no display.") }
            let window = system.window(at: point)
            target.windowID = window?.id
            if let window, system.app(of: window.pid) != nil {
                target.element = await parts.elements.element(at: point, in: window.pid)
                target.apps = apps([window.pid] + (target.element?.pids ?? []))
            } else if let front = system.frontApp?.pid, let element = await parts.elements.element(at: point, in: front), element.isInMenu {
                // The menu bar belongs to the window server. What is in it belongs to the app in front.
                target.element = element
                target.apps = apps([front] + element.pids)
            }
            target.isOwnControl = window.map { windows.protected.contains($0.id) } ?? false
            target.isOwnTerminal = window?.pid == windows.pid && windows.isTerminal(at: point)
        case .type, .key:
            target = try await keyboardTarget()
            if case let .key(key) = action {
                if key.matches(Self.stopShortcut) || windows.takes(key) { target.isOwnControl = true }
                if key.isWithoutSaving, let front = target.apps.first?.pid { target.dialogLabels = await parts.elements.dialogButtons(in: front) }
            }
        case let .open(opening):
            let located = try parts.launcher.locate(opening)
            target.apps = [located.app]
            target.located = located
        case .status, .windows, .screenshot, .tree, .shortcut, .script: break
        }
        complete(&target)
        return target
    }

    private func keyboardTarget() async throws -> DesktopTarget {
        let windows = parts.windows
        guard let front = windows.hasKeyboard ? windows.pid : parts.system.frontApp?.pid else {
            throw DesktopError(.notFound, "No app is in front.")
        }
        let focus = await parts.elements.focus(in: front)
        var target = DesktopTarget(apps: apps([front] + (focus.element?.pids ?? [])))
        target.windowID = focus.element?.windowID ?? parts.system.frontWindow(of: front)
        target.element = focus.element
        target.defaultLabels = focus.defaultLabels
        target.highlighted = focus.highlighted
        target.isSecureInputOn = parts.system.isSecureInputOn
        target.isOwnControl = windows.isProtectedKey
        target.isOwnTerminal = windows.hasKeyboard && windows.isTerminalFocused
        complete(&target)
        return target
    }

    private func complete(_ target: inout DesktopTarget) {
        let windows = parts.windows
        if let element = target.element, element.isInMenu, element.pids.contains(windows.pid) {
            // The menus of Nekox act on the window that has the keyboard.
            if windows.isProtectedBehindMenus { target.isOwnControl = true }
            if windows.isTerminalFocused { target.isOwnTerminal = true }
        }
        if let file = target.element?.document ?? target.located?.link, file.isFileURL, windows.isOwnFile(file) { target.isOwnControl = true }
        if let title = target.element?.windowTitle, !title.text.isEmpty {
            target.windowTitle = title
        } else if let window = target.windowID {
            target.windowTitle = DesktopTitle(text: parts.system.title(of: window) ?? "")
        }
    }

    private func apps(_ pids: [pid_t]) -> [DesktopApp] {
        var seen: Set<pid_t> = []
        return pids.filter { seen.insert($0).inserted }.compactMap(parts.system.app(of:))
    }

    // MARK: - Doing it

    private func read(_ action: DesktopAction, for caller: DesktopCaller, _ pass: DesktopPass) async throws -> DesktopValue {
        var before = parts.windows.appearances.count
        let (target, owner) = try readingTarget(of: action)
        switch DesktopRules.verdict(for: action, at: target, isGranted: false) {
        case .allow: break
        case let .refuse(error): throw error
        case let .ask(asking):
            try await askInTurn(asking, action, caller, target, pass)
            if let error = refusal(of: action) { throw error }
            before = parts.windows.appearances.count
            guard try readingTarget(of: action).target == target else { throw Self.changed }
        }
        let run = DesktopRun(caller: caller, action: action, app: target.apps.first, windowID: target.windowID)
        return try await showing(run, pass) {
            let hidden = parts.windows.leftOutOfScreenshots
            let value: DesktopValue
            switch action {
            case .windows: value = .windows(try await parts.screen.windows(front: parts.system.frontApp?.pid))
            case let .screenshot(shot):
                // The window that has been looked at above, also when another one has come to the front.
                let shot = target.windowID.map(DesktopShot.window) ?? shot
                value = .image(try await parts.screen.capture(shot, without: hidden))
            case let .tree(window, depth):
                guard let owner else { throw DesktopError(.notFound, "The app is gone.") }
                // In Nekox the window that has the focus can be another one, which is not for agents.
                let window = owner == parts.windows.pid ? target.windowID : window
                value = .tree(try await parts.elements.tree(of: owner, window: window, depth: depth))
            default: value = .status(status)
            }
            try pass.check()
            // A secret can have come up while that was going on, and even be gone again.
            let new = parts.windows.appearances.dropFirst(before) + parts.windows.leftOutOfScreenshots.filter { !hidden.contains($0) }
            let isSpoiled = switch action {
            case .screenshot(.display): !new.isEmpty
            case .screenshot, .tree: target.windowID.map(new.contains) ?? false
            default: false
            }
            if isSpoiled { throw DesktopError(.stale, "A window that is only for the user came up meanwhile. Try again.") }
            return value
        }
    }

    private func readingTarget(of action: DesktopAction) throws -> (target: DesktopTarget, owner: pid_t?) {
        let system = parts.system
        var target = DesktopTarget()
        let owner: pid_t
        let isTree = if case .tree = action { true } else { false }
        switch action {
        case let .tree(window?, _), let .screenshot(.window(window)):
            guard let pid = system.owner(of: window) else { throw DesktopError(.notFound, "There is no such window.") }
            (owner, target.windowID) = (pid, window)
        case .tree, .screenshot(.frontWindow):
            guard let front = system.frontApp?.pid else { throw DesktopError(.notFound, "No app is in front.") }
            (owner, target.windowID) = (front, system.frontWindow(of: front))
            if target.windowID == nil, front == parts.windows.pid || !isTree { throw DesktopError(.notFound, "The app in front has no window.") }
        default: return (target, nil)
        }
        target.apps = apps([owner])
        target.isOwnControl = target.windowID.map(parts.windows.leftOutOfScreenshots.contains) ?? false
        complete(&target)
        return (target, owner)
    }

    private func act(_ action: DesktopAction, at target: DesktopTarget, _ pass: DesktopPass) async throws -> DesktopValue {
        switch action {
        case let .press(id, name): try await parts.elements.press(id, action: name, pass: pass)
        case let .set(id, text): try await parts.elements.set(id, text: text, pass: pass)
        case let .click(point, button, count):
            try checkWindow(at: point, is: target)
            try await parts.input.click(point, button: button, count: count, pass: pass)
        case let .scroll(point, dx, dy):
            try checkWindow(at: point, is: target)
            try await parts.input.scroll(point, dx: dx, dy: dy, pass: pass)
        case let .type(text): try await type(text, into: target, pass)
        case let .key(key):
            func press() async throws {
                // Nekox can have taken it since.
                guard !parts.windows.takes(key) else { throw DesktopError.ownControl }
                try await parts.input.press(key, pass: pass)
            }
            // An input method would take plain letters. It leaves shortcuts alone.
            if key.command || key.control { try await press() } else {
                try await withLatinKeyboard(pass) {
                    guard isStill(try await keyboardTarget(), for: action, since: target, in: target.element) else {
                        throw DesktopError(.stale, "The keyboard focus moved, so the key was not pressed.")
                    }
                    try await press()
                }
            }
        case .open:
            guard let located = target.located else { throw DesktopError(.notFound, "There is nothing to open.") }
            try await parts.launcher.open(located, pass: pass)
        case let .shortcut(name, input): return .output(try await parts.launcher.runShortcut(name, input: input, pass: pass))
        case let .script(source): return .output(try await parts.launcher.runScript(source, pass: pass))
        case .status, .windows, .screenshot, .tree: break
        }
        return .done
    }

    /// Looking at the target took a moment, and a window can have come in between.
    private func checkWindow(at point: CGPoint, is target: DesktopTarget) throws {
        let window = parts.system.window(at: point)?.id
        guard window == target.windowID else { throw DesktopError(.stale, "Another window has come to that point.") }
    }

    /// Stops when the keyboard goes somewhere else, and so before a password field gets any of it.
    private func type(_ text: String, into target: DesktopTarget, _ pass: DesktopPass) async throws {
        try await withLatinKeyboard(pass) {
            var last: (key: DesktopKey, target: DesktopTarget)?
            var place = target.element
            var typed = 0
            for piece in DesktopTyping.pieces(of: text) {
                let current = if let last { try await steadyKeyboardTarget(after: last.key, at: last.target) } else { try await keyboardTarget() }
                // Only a Tab of the text itself leads to another field.
                if last?.key == .tab, place?.isTextInput == true, let next = current?.element, next.isTextInput { place = next }
                let step: DesktopAction = switch piece {
                case let .text(part): .type(part)
                case let .key(key): .key(key)
                }
                guard let current, isStill(current, for: step, since: target, in: place) else {
                    throw DesktopError(.stale, "The keyboard focus moved, so only the first \(typed) of \(text.count) characters were typed.")
                }
                switch piece {
                case let .text(part):
                    try await parts.input.type(part, pass: pass)
                    (last, typed) = (nil, typed + part.count)
                case let .key(key):
                    try await parts.input.press(key, pass: pass)
                    (last, typed) = ((key, current), typed + 1)
                }
            }
        }
    }

    /// Tab and Return can move the focus, and the app takes a while for that. Nil when it does not come to rest.
    private func steadyKeyboardTarget(after key: DesktopKey, at before: DesktopTarget) async throws -> DesktopTarget? {
        if key.isReturn, let element = before.element, element.hasLines {
            try await Task.sleep(for: parts.glance)
            let current = try await keyboardTarget()
            // Should the focus leave later, the check before the next piece finds that.
            if current.windowID == before.windowID, element.isSameText(as: current.element) { return current }
        }
        var last: DesktopTarget?
        for _ in 0 ..< 10 {
            try await Task.sleep(for: parts.settling)
            let current = try await keyboardTarget()
            if let last, current.isSamePlace(as: last) { return current }
            last = current
        }
        return nil
    }

    /// The consent was for one place. What began in a text field stays there. In others of the same window only what needs no
    /// consent of its own may go on.
    private func isStill(_ current: DesktopTarget, for step: DesktopAction, since target: DesktopTarget, in place: DesktopElementFacts?) -> Bool {
        guard current.apps == target.apps, current.windowID == target.windowID else { return false }
        if let place, place.isTextInput, !place.isSameText(as: current.element) { return false }
        return switch DesktopRules.verdict(for: step, at: current, isGranted: true) {
        case .allow: true
        case .ask: current.isSamePlace(as: target)
        case .refuse: false
        }
    }

    private func withLatinKeyboard(_ pass: DesktopPass, _ body: () async throws -> Void) async throws {
        let sources = parts.inputSources
        try pass.check()
        guard let current = sources.current(), let latin = sources.latin(), latin != current, sources.select(latin) else {
            return try await body()
        }
        // The app may still have some of it to read.
        func restore() async {
            await Task { [parts] in try? await Task.sleep(for: parts.settling) }.value
            _ = sources.select(current)
        }
        do {
            try await Task.sleep(for: parts.settling)
            try pass.check()
            try await body()
        } catch {
            await restore()
            throw error
        }
        await restore()
    }
}
