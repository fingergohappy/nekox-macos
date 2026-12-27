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
    var app: DesktopApp?
    /// What the control is called that would be pressed.
    var control: String?
    var shownAt: ContinuousClock.Instant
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
    @ObservationIgnored private var tasks: [UUID: (caller: DesktopCaller.ID, task: Task<DesktopValue, any Error>)] = [:]
    @ObservationIgnored private var runs: [DesktopRun] = []
    @ObservationIgnored private var hiding: Task<Void, any Error>?
    @ObservationIgnored private var answer: CheckedContinuation<Answer, Never>?
    /// There is one mouse and one keyboard. Who waits for the user does not keep the others from them.
    @ObservationIgnored private let acting = DesktopQueue()
    @ObservationIgnored private let questions = DesktopQueue()
    private static let log = Logger(subsystem: "Nekox", category: "desktop")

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

    /// Cancels everything, and whoever goes on has to be allowed again.
    func stop() {
        grants.removeAll()
        for call in tasks.values { call.task.cancel() }
        finish(.cancelled)
        hiding?.cancel()
        shown = nil
        Task { [parts] in await parts.elements.forget() }
    }

    func revoke(_ caller: DesktopCaller.ID) {
        grants.remove(caller)
        for call in tasks.values where call.caller == caller { call.task.cancel() }
        if shown?.caller.id == caller { shown = runs.last }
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

    /// Cancelling the task that waits for it stops the action.
    func perform(_ action: DesktopAction, for caller: DesktopCaller) async throws(DesktopError) -> DesktopValue {
        if action == .status { return .status(status) }
        if let error = refusal(of: action) { throw error }
        let id = UUID()
        let task = Task { try await carryOut(action, for: caller) }
        tasks[id] = (caller.id, task)
        defer { tasks[id] = nil }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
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

    private func carryOut(_ action: DesktopAction, for caller: DesktopCaller) async throws -> DesktopValue {
        if action.isReading { return try await read(action, for: caller) }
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
            try await askInTurn(asking, action, caller, target)
            try await acting.enter()
            isInside = true
            if let error = refusal(of: action) { throw error }
            guard try await self.target(of: action) == target else {
                throw DesktopError(.stale, "The target changed while the user was asked.")
            }
        }
        try Task.checkCancellation()
        return try await showing(DesktopRun(caller: caller, action: action, app: target.apps.first, windowID: target.windowID)) {
            try await act(action, at: target)
        }
    }

    private func showing<T>(_ run: DesktopRun, _ body: () async throws -> T) async throws -> T {
        hiding?.cancel()
        runs.append(run)
        shown = run
        defer {
            runs.removeAll { $0.id == run.id }
            if let other = runs.last { shown = other } else if shown?.id == run.id { hideLater(run) }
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
    private func askInTurn(_ asking: DesktopAsking, _ action: DesktopAction, _ caller: DesktopCaller, _ target: DesktopTarget) async throws {
        try await questions.enter()
        defer { questions.leave() }
        if let error = refusal(of: action) { throw error }
        // The answer to the question before may have been for this one too.
        if asking == .forAWhile, grants.covers(caller, at: parts.now()) { return }
        try await ask(asking, action, caller, target)
    }

    private func ask(_ asking: DesktopAsking, _ action: DesktopAction, _ caller: DesktopCaller, _ target: DesktopTarget) async throws {
        try Task.checkCancellation()
        let request = DesktopRequest(
            caller: caller, action: action, asking: asking, app: target.apps.first,
            control: target.element?.labels.first, shownAt: parts.now()
        )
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
        case .allowed: if asking == .forAWhile { grants.allow(caller, at: parts.now()) }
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
            target.element = element
            target.windowID = element.windowID
            target.apps = apps(element.pids)
            if element.pids.contains(windows.pid) {
                target.isOwnControl = element.windowID.map(windows.protected.contains) ?? (!element.isInMenu && !windows.protected.isEmpty)
            }
        case let .click(point, _, _), let .scroll(point, _, _):
            guard system.isOnDisplay(point) else { throw DesktopError(.invalid, "The point is on no display.") }
            let window = system.window(at: point)
            if let window { target.element = await parts.elements.element(at: point, in: window.pid) }
            target.windowID = window?.id
            target.apps = apps((window.map { [$0.pid] } ?? []) + (target.element?.pids ?? []))
            target.isOwnControl = window.map { windows.protected.contains($0.id) } ?? false
            target.isOwnTerminal = window?.pid == windows.pid && windows.isTerminal(at: point)
        case .type, .key:
            target = try await keyboardTarget()
            if case let .key(key) = action, key.matches(Self.stopShortcut) { target.isOwnControl = true }
        case let .open(opening):
            let located = try parts.launcher.locate(opening)
            target.apps = [located.app]
            target.hasLink = located.link != nil
        case .status, .windows, .screenshot, .tree, .shortcut, .script: break
        }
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
        target.isSecureInputOn = parts.system.isSecureInputOn
        target.isOwnControl = windows.isProtectedKey
        target.isOwnTerminal = windows.hasKeyboard && windows.isTerminalFocused
        return target
    }

    private func apps(_ pids: [pid_t]) -> [DesktopApp] {
        var seen: Set<pid_t> = []
        return pids.filter { seen.insert($0).inserted }.compactMap(parts.system.app(of:))
    }

    // MARK: - Doing it

    private func read(_ action: DesktopAction, for caller: DesktopCaller) async throws -> DesktopValue {
        let system = parts.system
        let front = system.frontApp?.pid
        var run = DesktopRun(caller: caller, action: action)
        switch action {
        case let .tree(window?, _), let .screenshot(.window(window)):
            guard let pid = system.owner(of: window) else { throw DesktopError(.notFound, "There is no such window.") }
            (run.app, run.windowID) = (system.app(of: pid), window)
        case .tree, .screenshot(.frontWindow):
            guard let front else { throw DesktopError(.notFound, "No app is in front.") }
            (run.app, run.windowID) = (system.app(of: front), system.frontWindow(of: front))
        default: break
        }
        return try await showing(run) {
            switch action {
            case .windows: return .windows(try await parts.screen.windows(front: front))
            case let .screenshot(shot):
                return .image(try await parts.screen.capture(shot, front: front, without: parts.windows.leftOutOfScreenshots))
            case let .tree(window, depth):
                guard let pid = run.app?.pid else { throw DesktopError(.notFound, "The app is gone.") }
                return .tree(try await parts.elements.tree(of: pid, window: window, depth: depth))
            default: return .status(status)
            }
        }
    }

    private func act(_ action: DesktopAction, at target: DesktopTarget) async throws -> DesktopValue {
        switch action {
        case let .press(id, name): try await parts.elements.press(id, action: name)
        case let .set(id, text): try await parts.elements.set(id, text: text)
        case let .click(point, button, count):
            try checkWindow(at: point, is: target)
            try await parts.input.click(point, button: button, count: count)
        case let .scroll(point, dx, dy):
            try checkWindow(at: point, is: target)
            try await parts.input.scroll(point, dx: dx, dy: dy)
        case let .type(text): try await type(text, into: target)
        case let .key(key):
            // An input method would take plain letters. It leaves shortcuts alone.
            try await withLatinKeyboard(unless: key.command || key.control) { try await parts.input.press(key) }
        case let .open(opening): try await parts.launcher.open(parts.launcher.locate(opening))
        case let .shortcut(name, input): return .output(try await parts.launcher.runShortcut(name, input: input))
        case let .script(source): return .output(try await parts.launcher.runScript(source))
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
    private func type(_ text: String, into target: DesktopTarget) async throws {
        let consent = DesktopRules.verdict(for: .type(text), at: target, isGranted: true)
        try await withLatinKeyboard {
            for (index, piece) in DesktopTyping.pieces(of: text).enumerated() {
                try Task.checkCancellation()
                let step: DesktopAction = switch piece {
                case let .text(part): .type(part)
                case let .key(key): .key(key)
                }
                if index > 0 {
                    let current = try await keyboardTarget()
                    // Return and Tab may go on to the next field of the same app, but not to a button that needs its own consent.
                    let verdict = DesktopRules.verdict(for: step, at: current, isGranted: true)
                    guard current.apps == target.apps, verdict == .allow || verdict == consent else {
                        throw DesktopError(.stale, "The keyboard focus moved, so only a part of the text was typed.")
                    }
                }
                switch piece {
                case let .text(part): try await parts.input.type(part)
                case let .key(key): try await parts.input.press(key)
                }
            }
        }
    }

    private func withLatinKeyboard(unless isOff: Bool = false, _ body: () async throws -> Void) async throws {
        let sources = parts.inputSources
        guard !isOff, let current = sources.current(), let latin = sources.latin(), latin != current, sources.select(latin) else {
            return try await body()
        }
        try? await Task.sleep(for: parts.settling)
        // The app may still have some of it to read.
        func restore() async {
            await Task { [parts] in try? await Task.sleep(for: parts.settling) }.value
            _ = sources.select(current)
        }
        do { try await body() } catch {
            await restore()
            throw error
        }
        await restore()
    }
}
