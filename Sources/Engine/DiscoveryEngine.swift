import Foundation

private struct SendableRegex: @unchecked Sendable {
    private let regex: NSRegularExpression

    init(_ pattern: String, caseInsensitive: Bool = false) {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        // Static patterns are verified at development time.
        self.regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    func matches(_ input: String) -> Bool {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.firstMatch(in: input, options: [], range: range) != nil
    }
}

private struct AgentSignature: Sendable {
    let provider: AgentProvider
    let comm: SendableRegex
    let args: SendableRegex
}

private struct TrackedPaneState: Sendable {
    var prevState: AgentState = .idle
    var unreadDone: Bool = false
    var lastHookState: AgentState = .idle
    var lastHookTS: Int64 = 0
    var dismissedWaitingHookTS: Int64?
}

public enum DiscoveryError: Error, LocalizedError, Sendable, Equatable {
    case unexpectedCreateOutput(String)

    public var errorDescription: String? {
        switch self {
        case let .unexpectedCreateOutput(raw):
            return "unexpected create output: \(raw)"
        }
    }
}

public actor DiscoveryEngine {
    public static let backgroundStopFallbackSeconds: TimeInterval = 600
    private static let commBaseScore = 0.95
    private static let argsBaseScore = 0.92
    private static let depthPenalty = 0.05
    private static let minClaimScore = 0.55

    private static let wrapperCommRegex = SendableRegex(
        #"^(?:node|nodejs|bun|deno|python3?|bash|sh|\d+\.\d+\.\d+(?:[-+.\w]*)?)$"#
    )

    private static let agentSignatures: [AgentSignature] = [
        AgentSignature(
            provider: .agy,
            comm: SendableRegex(#"^(?:agy|antigravity)$"#, caseInsensitive: true),
            args: SendableRegex(#"(?:^|[/\s])(?:agy|antigravity)(?:\s|$)|antigravity-cli"#, caseInsensitive: true)
        ),
        AgentSignature(
            provider: .claude,
            comm: SendableRegex(#"^claude$"#, caseInsensitive: true),
            args: SendableRegex(#"(?:^|[/\s])claude(?:\s|$)|@anthropic-ai/claude-code"#, caseInsensitive: true)
        ),
        AgentSignature(
            provider: .codex,
            comm: SendableRegex(#"^codex(?:-(?:linux|darwin|aarch64|x86_64|arm64|macos|cli).*)?$"#, caseInsensitive: true),
            args: SendableRegex(#"(?:^|[/\s])codex(?:\.js)?(?:\s|$)|@openai/codex"#, caseInsensitive: true)
        ),
        AgentSignature(
            provider: .pi,
            comm: SendableRegex(#"^pi$"#, caseInsensitive: true),
            args: SendableRegex(#"(?:^|[/\s])pi(?:\s|$)|pi-coding-agent"#, caseInsensitive: true)
        ),
        AgentSignature(
            provider: .opencode,
            comm: SendableRegex(#"^opencode$"#, caseInsensitive: true),
            args: SendableRegex(#"(?:^|[/\s])opencode(?:\s|$)"#, caseInsensitive: true)
        ),
    ]

    private let controlDir: String
    private let runner: any ScriptRunning
    private let perHostTimeout: TimeInterval

    private var trackedStates: [String: TrackedPaneState] = [:]
    private var inFlight = false
    private var lastSnapshots: [HostSnapshot] = []
    /// What each host said last, and when it last had panes.
    private var lastAnswers: [String: (snapshot: HostSnapshot, time: Date, hadPanes: Date)] = [:]

    public init(
        controlDir: String = NekoxConfig.defaultSSHControlDir,
        runner: any ScriptRunning = ShellRunner(),
        perHostTimeout: TimeInterval = 3.0
    ) {
        self.controlDir = controlDir
        self.runner = runner
        self.perHostTimeout = perHostTimeout
    }

    // MARK: - Pure Static Parsing & Detection

    /// Strips `/dev/` prefix and returns empty string for `"?"` / `"??"`.
    public nonisolated static func normalizeTTY(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "?" || trimmed == "??" {
            return ""
        }
        if trimmed.hasPrefix("/dev/") {
            return String(trimmed.dropFirst(5))
        }
        return trimmed
    }

    /// Parses `ps -eo pid=,ppid=,stat=,tty=,args=` output into process nodes.
    public nonisolated static func parseProcessTree(_ raw: String) -> [ProcNode] {
        var nodes: [ProcNode] = []
        raw.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let fields = splitNFields(trimmed, maxFields: 5)
            guard fields.count >= 5,
                  let pid = Int(fields[0]),
                  let ppid = Int(fields[1])
            else {
                return
            }
            let args = fields[4]
            let firstToken: String
            if let spaceIndex = args.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                firstToken = String(args[..<spaceIndex])
            } else {
                firstToken = args
            }
            var comm = (firstToken as NSString).lastPathComponent
            if comm.hasPrefix("-") {
                comm.removeFirst()
            }
            nodes.append(ProcNode(
                pid: pid,
                ppid: ppid,
                stat: fields[2],
                tty: fields[3],
                comm: comm,
                args: args
            ))
        }
        return nodes
    }

    /// Parses the combined marker output produced by `DiscoveryScripts.buildCollectScript`.
    public nonisolated static func parseHostOutput(
        host: HostConfig,
        raw: String
    ) -> (panes: [PaneInfo], processTree: [ProcNode]) {
        var section = ""
        var paneLines: [String] = []
        var psLines: [String] = []

        for rawLine in raw.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line == DiscoveryScripts.markerPanes {
                section = "panes"
                continue
            }
            if line == DiscoveryScripts.markerPS {
                section = "ps"
                continue
            }
            if section == "panes" {
                if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    paneLines.append(line)
                }
            } else if section == "ps" {
                psLines.append(line)
            }
        }

        var panes: [PaneInfo] = []
        var seenPaneIDs = Set<String>()
        for line in paneLines {
            let cols = splitMax(line, separator: DiscoveryScripts.paneFieldSep, maxParts: 15)
            guard cols.count >= 9 else { continue }
            let paneID = cols[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let session = cols[1]
            if paneID.isEmpty || session.hasPrefix("_nx_") || session.hasPrefix("_ad_") {
                continue
            }
            if !seenPaneIDs.insert(paneID).inserted {
                continue
            }
            let winIdx = Int(cols[2]) ?? 0
            let paneIdx = Int(cols[4]) ?? 0
            let panePID = Int(cols[5]) ?? 0
            let title = cols.count >= 10 ? cols[9] : ""
            let hookState = cols.count >= 11 ? cols[10].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let hookTS = cols.count >= 12 ? (Int64(cols[11].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) : 0
            let hookMsg = cols.count >= 13 ? cols[12].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let wrappedAxonKey = cols.count >= 14 ? cols[13].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let bgStopTS = cols.count >= 15 ? (Int64(cols[14].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) : 0

            panes.append(PaneInfo(
                hostID: host.id,
                hostLabel: host.effectiveLabel,
                local: host.local,
                ssh: host.ssh,
                transport: host.effectiveTransport,
                tmuxBin: host.effectiveTmuxBin,
                controlMode: host.controlMode,
                paneID: paneID,
                session: session,
                windowIndex: winIdx,
                windowName: cols[3],
                paneIndex: paneIdx,
                panePID: panePID,
                paneTTY: cols[6],
                fgCommand: cols[7],
                cwd: cols[8],
                title: title,
                hookState: hookState,
                hookStateTS: hookTS,
                hookMsg: hookMsg,
                bgStopTS: bgStopTS,
                wrappedAxonKey: wrappedAxonKey
            ))
        }

        var windowCounts: [String: Int] = [:]
        for pane in panes {
            let winKey = "\(pane.session)\u{0}\(pane.windowIndex)"
            windowCounts[winKey, default: 0] += 1
        }
        for i in panes.indices {
            let winKey = "\(panes[i].session)\u{0}\(panes[i].windowIndex)"
            panes[i].windowPaneCount = windowCounts[winKey] ?? 1
        }

        let tree = parseProcessTree(psLines.joined(separator: "\n"))
        return (panes, tree)
    }

    /// Identifies the foreground coding agent using the three-gate rule:
    /// 1. not stopped (`T`/`t`), 2. matching normalized pane TTY, 3. foreground process group (`+`).
    public nonisolated static func detectProvider(
        pane: PaneInfo,
        tree: [ProcNode]
    ) -> (provider: AgentProvider, isAgent: Bool) {
        if tree.isEmpty {
            let fg = pane.fgCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            for sig in agentSignatures where sig.comm.matches(fg) {
                return (sig.provider, true)
            }
            return (.shell, false)
        }

        var byPID: [Int: ProcNode] = [:]
        byPID.reserveCapacity(tree.count)
        for node in tree {
            byPID[node.pid] = node
        }

        var bestScore = 0.0
        var bestProvider: AgentProvider = .shell
        var found = false

        for proc in tree {
            if isStopped(proc.stat) { continue }
            if !onPaneTTY(procTTY: proc.tty, paneTTY: pane.paneTTY) { continue }
            if !inForegroundGroup(proc.stat) { continue }

            for sig in agentSignatures {
                let commHit = sig.comm.matches(proc.comm)
                let argsHit = !commHit && wrapperCommRegex.matches(proc.comm) && sig.args.matches(proc.args)
                guard commHit || argsHit else { continue }

                let base = commHit ? commBaseScore : argsBaseScore
                let depth = depthOf(byPID: byPID, pid: proc.pid, panePID: pane.panePID)
                let score = max(minClaimScore, base - Double(depth) * depthPenalty)
                if !found || score > bestScore {
                    found = true
                    bestScore = score
                    bestProvider = sig.provider
                }
            }
        }

        return found ? (bestProvider, true) : (.shell, false)
    }

    public nonisolated static func stateFromHook(_ raw: String) -> AgentState {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "waiting":
            .waiting
        case "running":
            .running
        default:
            .idle
        }
    }

    public nonisolated static func dirBasename(_ cwd: String) -> String {
        var trimmed = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty || trimmed == "/" || trimmed == "~" {
            return ""
        }
        let base = (trimmed as NSString).lastPathComponent
        if base.isEmpty || base == "." || base == "/" || base == "~" {
            return ""
        }
        return base
    }

    public nonisolated static func computeDisplayName(pane: PaneInfo, provider _: AgentProvider) -> String {
        let winName = pane.windowName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !winName.isEmpty {
            return winName
        }
        let dir = dirBasename(pane.cwd)
        if !dir.isEmpty {
            return dir
        }
        if !pane.session.isEmpty {
            return pane.session
        }
        return pane.paneID
    }

    public nonisolated static func formatHubTitle(base: String, dirName: String) -> (primary: String, contextSuffix: String) {
        let cleanBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDir = dirName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanDir.isEmpty || cleanBase.caseInsensitiveCompare(cleanDir) == .orderedSame {
            return (cleanBase, "")
        }
        return (cleanBase, "(\(cleanDir))")
    }

    public nonisolated static func parseSinglePaneOutput(host: HostConfig, stdout: String) throws -> PaneInfo {
        var line = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newlineIndex = line.lastIndex(of: "\n") {
            line = String(line[line.index(after: newlineIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cols = splitMax(line, separator: DiscoveryScripts.paneFieldSep, maxParts: 10)
        guard cols.count >= 9 else {
            throw DiscoveryError.unexpectedCreateOutput(stdout)
        }
        return PaneInfo(
            hostID: host.id,
            hostLabel: host.effectiveLabel,
            local: host.local,
            ssh: host.ssh,
            transport: host.effectiveTransport,
            tmuxBin: host.effectiveTmuxBin,
            controlMode: host.controlMode,
            paneID: cols[0],
            session: cols[1],
            windowIndex: Int(cols[2]) ?? 0,
            windowName: cols[3],
            paneIndex: Int(cols[4]) ?? 0,
            panePID: Int(cols[5]) ?? 0,
            paneTTY: cols[6],
            fgCommand: cols[7],
            cwd: cols[8],
            title: cols.count >= 10 ? cols[9] : ""
        )
    }

    // MARK: - Stateful Tracking & Polling

    public func markRead(key: String) {
        if var tracked = trackedStates[key] {
            tracked.unreadDone = false
            if tracked.lastHookState == .waiting || tracked.prevState == .waiting {
                tracked.dismissedWaitingHookTS = tracked.lastHookTS
            }
            trackedStates[key] = tracked
        }
    }

    public func buildItems(
        host: HostConfig,
        raw: String,
        activeKey: String = "",
        now: Date = Date()
    ) -> [AgentItem] {
        let (panes, tree) = Self.parseHostOutput(host: host, raw: raw)
        var items: [AgentItem] = []
        items.reserveCapacity(panes.count)

        var liveKeys = Set<String>()
        for pane in panes {
            let key = "\(host.id):\(pane.paneID)"
            liveKeys.insert(key)
            let (provider, _) = Self.detectProvider(pane: pane, tree: tree)

            var tracked = trackedStates[key] ?? TrackedPaneState()
            let rawHookState = provider.isAgent ? Self.stateFromHook(pane.hookState) : .idle
            if rawHookState != .waiting {
                tracked.dismissedWaitingHookTS = nil
            }
            var state = rawHookState
            if provider.isAgent,
               rawHookState == .running,
               pane.bgStopTS > 0,
               now.timeIntervalSince1970 - Double(pane.bgStopTS) >= Self.backgroundStopFallbackSeconds
            {
                state = .idle
            }
            if state == .waiting && tracked.dismissedWaitingHookTS == pane.hookStateTS {
                state = .idle
            }

            if tracked.prevState == .running && state == .idle && key != activeKey && provider.isAgent {
                tracked.unreadDone = true
            }
            if key == activeKey {
                tracked.unreadDone = false
            }
            tracked.lastHookState = rawHookState
            tracked.lastHookTS = pane.hookStateTS
            tracked.prevState = state
            trackedStates[key] = tracked

            if tracked.unreadDone && state == .idle {
                state = .done
            }

            items.append(AgentItem(
                key: key,
                pane: pane,
                provider: provider,
                state: state,
                unreadDone: tracked.unreadDone,
                displayName: Self.computeDisplayName(pane: pane, provider: provider),
                dirName: Self.dirBasename(pane.cwd),
                summary: pane.hookMsg.trimmingCharacters(in: .whitespacesAndNewlines),
                ctxPct: -1,
                screenHash: ""
            ))
        }

        // Prune vanished panes for this host.
        let prefix = "\(host.id):"
        trackedStates = trackedStates.filter { key, _ in
            !key.hasPrefix(prefix) || liveKeys.contains(key)
        }

        return items
    }

    public func pollHost(_ host: HostConfig, activeKey: String = "") async -> HostSnapshot {
        let script = DiscoveryScripts.buildCollectScript(tmuxBin: host.effectiveTmuxBin)
        let outcome = await Self.executeHostScript(
            runner: runner,
            host: host,
            controlDir: controlDir,
            script: script,
            timeout: perHostTimeout
        )
        return finalizeHostOutcome(host: host, outcome: outcome, activeKey: activeKey)
    }

    /// Concurrently polls all hosts with an `inFlight` re-entrancy guard and per-host timeout isolation.
    /// A host in `resting` that has had no tmux panes for that many seconds is asked only that often.
    public func pollAll(
        hosts: [HostConfig],
        activeKey: String = "",
        resting: [String: TimeInterval] = [:],
        now: Date = Date()
    ) async -> [HostSnapshot] {
        guard !inFlight else {
            return lastSnapshots
        }
        inFlight = true
        defer { inFlight = false }

        let runner = self.runner
        let controlDir = self.controlDir
        let perHostTimeout = self.perHostTimeout

        var kept: [Int: HostSnapshot] = [:]
        for (index, host) in hosts.enumerated() {
            guard let rest = resting[host.id], let last = lastAnswers[host.id], last.snapshot.host == host,
                  last.snapshot.online, last.snapshot.items.isEmpty,
                  (0 ..< rest).contains(now.timeIntervalSince(last.time)), now.timeIntervalSince(last.hadPanes) >= rest
            else { continue }
            kept[index] = last.snapshot
        }

        var outcomes: [Int: Result<ShellRunResult, Error>] = [:]
        outcomes.reserveCapacity(hosts.count)

        await withTaskGroup(of: (Int, Result<ShellRunResult, Error>).self) { group in
            for (index, host) in hosts.enumerated() where kept[index] == nil {
                let script = DiscoveryScripts.buildCollectScript(tmuxBin: host.effectiveTmuxBin)
                group.addTask {
                    let result = await Self.executeHostScript(
                        runner: runner,
                        host: host,
                        controlDir: controlDir,
                        script: script,
                        timeout: perHostTimeout
                    )
                    return (index, result)
                }
            }
            for await (index, result) in group {
                outcomes[index] = result
            }
        }

        var snapshots: [HostSnapshot] = []
        snapshots.reserveCapacity(hosts.count)
        for (index, host) in hosts.enumerated() {
            if let snapshot = kept[index] {
                snapshots.append(snapshot)
                continue
            }
            let outcome = outcomes[index] ?? .failure(CancellationError())
            let snapshot = finalizeHostOutcome(host: host, outcome: outcome, activeKey: activeKey)
            let hadPanes = snapshot.items.isEmpty ? lastAnswers[host.id]?.hadPanes ?? .distantPast : now
            lastAnswers[host.id] = (snapshot, now, hadPanes)
            snapshots.append(snapshot)
        }
        lastSnapshots = snapshots
        return snapshots
    }

    // MARK: - Control Actions

    public func fetchPaneProcessSnapshot(
        host: HostConfig,
        paneID: String,
        timeout: TimeInterval = 2.5
    ) async throws -> (panePID: Int, paneTTY: String, processTree: [ProcNode]) {
        let script = try DiscoveryScripts.buildPaneProcessPreviewScript(
            tmuxBin: host.effectiveTmuxBin,
            paneID: paneID
        )
        let result = try await runner.runScript(
            host: host,
            controlDir: controlDir,
            script: script,
            timeout: timeout
        )

        var section = ""
        var infoLines: [String] = []
        var psLines: [String] = []
        for rawLine in result.stdout.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line == DiscoveryScripts.markerPaneInfo {
                section = "info"
                continue
            }
            if line == DiscoveryScripts.markerPS {
                section = "ps"
                continue
            }
            if section == "info" {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { infoLines.append(trimmed) }
            } else if section == "ps" {
                psLines.append(line)
            }
        }

        var panePID = 0
        var paneTTY = ""
        if let first = infoLines.first {
            let parts = Self.splitMax(first, separator: DiscoveryScripts.paneFieldSep, maxParts: 2)
            panePID = Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            if parts.count >= 2 {
                paneTTY = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (panePID, paneTTY, Self.parseProcessTree(psLines.joined(separator: "\n")))
    }

    public func killPane(host: HostConfig, paneID: String, timeout: TimeInterval = 5.0) async throws {
        let script = try DiscoveryScripts.buildKillPaneScript(tmuxBin: host.effectiveTmuxBin, paneID: paneID)
        _ = try await runner.runScript(host: host, controlDir: controlDir, script: script, timeout: timeout)
    }

    public func renameWindow(host: HostConfig, paneID: String, newName: String, timeout: TimeInterval = 3.0) async throws {
        let script = try DiscoveryScripts.buildRenameWindowScript(
            tmuxBin: host.effectiveTmuxBin,
            paneID: paneID,
            newName: newName
        )
        _ = try await runner.runScript(host: host, controlDir: controlDir, script: script, timeout: timeout)
    }

    public func renameSession(host: HostConfig, oldName: String, newName: String, timeout: TimeInterval = 3.0) async throws {
        let script = try DiscoveryScripts.buildRenameSessionScript(
            tmuxBin: host.effectiveTmuxBin,
            oldName: oldName,
            newName: newName
        )
        _ = try await runner.runScript(host: host, controlDir: controlDir, script: script, timeout: timeout)
    }

    public func sendEscape(host: HostConfig, paneID: String, timeout: TimeInterval = 3.0) async throws {
        let script = try DiscoveryScripts.buildSendEscapeScript(tmuxBin: host.effectiveTmuxBin, paneID: paneID)
        _ = try await runner.runScript(host: host, controlDir: controlDir, script: script, timeout: timeout)
    }

    public func createSession(
        host: HostConfig,
        sessionName: String,
        windowName: String,
        cwd: String = "~",
        command: String = "",
        timeout: TimeInterval = 5.0
    ) async throws -> PaneInfo {
        let script = DiscoveryScripts.buildNewSessionScript(
            tmuxBin: host.effectiveTmuxBin,
            sessionName: sessionName,
            windowName: windowName,
            cwd: cwd,
            command: command
        )
        let result = try await runner.runScript(host: host, controlDir: controlDir, script: script, timeout: timeout)
        return try Self.parseSinglePaneOutput(host: host, stdout: result.stdout)
    }

    public func createWindow(
        host: HostConfig,
        sessionName: String,
        windowName: String,
        cwd: String = "~",
        command: String = "",
        optionalFlag: String? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> PaneInfo {
        let script = DiscoveryScripts.buildNewWindowScript(
            tmuxBin: host.effectiveTmuxBin,
            sessionName: sessionName,
            windowName: windowName,
            cwd: cwd,
            command: command,
            optionalFlag: optionalFlag
        )
        // The program is asked first, and that takes none of the time that the window has.
        let timeout = optionalFlag == nil ? timeout : timeout + TimeInterval(FlagCheck.limit + 1)
        let result = try await runner.runScript(host: host, controlDir: controlDir, script: script, timeout: timeout)
        return try Self.parseSinglePaneOutput(host: host, stdout: result.stdout)
    }

    // MARK: - Private Helpers

    private nonisolated static func executeHostScript(
        runner: any ScriptRunning,
        host: HostConfig,
        controlDir: String,
        script: String,
        timeout: TimeInterval
    ) async -> Result<ShellRunResult, Error> {
        do {
            let result = try await runner.runScript(
                host: host,
                controlDir: controlDir,
                script: script,
                timeout: timeout
            )
            return .success(result)
        } catch {
            return .failure(error)
        }
    }

    private func finalizeHostOutcome(
        host: HostConfig,
        outcome: Result<ShellRunResult, Error>,
        activeKey: String
    ) -> HostSnapshot {
        let now = Date()
        switch outcome {
        case let .success(result):
            let items = buildItems(host: host, raw: result.stdout, activeKey: activeKey, now: now)
            return HostSnapshot(host: host, online: true, error: "", items: items, updatedAt: now)
        case let .failure(error):
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return HostSnapshot(
                host: host,
                online: false,
                error: message.isEmpty ? "unreachable" : message,
                items: [],
                updatedAt: now
            )
        }
    }

    private nonisolated static func isStopped(_ stat: String) -> Bool {
        guard let first = stat.utf8.first else { return false }
        return first == UInt8(ascii: "T") || first == UInt8(ascii: "t")
    }

    private nonisolated static func inForegroundGroup(_ stat: String) -> Bool {
        stat.isEmpty || stat.contains("+")
    }

    private nonisolated static func onPaneTTY(procTTY: String, paneTTY: String) -> Bool {
        let pt = normalizeTTY(procTTY)
        let pn = normalizeTTY(paneTTY)
        if pt.isEmpty || pn.isEmpty {
            return pt.isEmpty && pn.isEmpty
        }
        return pt == pn
    }

    private nonisolated static func depthOf(byPID: [Int: ProcNode], pid: Int, panePID: Int) -> Int {
        var depth = 0
        var current = pid
        while current != panePID && depth < 50 {
            guard let node = byPID[current], node.ppid != current else {
                break
            }
            current = node.ppid
            depth += 1
        }
        return depth
    }

    private nonisolated static func splitNFields(_ input: String, maxFields: Int) -> [String] {
        guard maxFields > 0 else { return [] }
        var out: [String] = []
        out.reserveCapacity(maxFields)

        let bytes = Array(input.utf8)
        var i = 0
        while out.count < maxFields - 1 {
            while i < bytes.count && (bytes[i] == UInt8(ascii: " ") || bytes[i] == UInt8(ascii: "\t")) {
                i += 1
            }
            if i >= bytes.count {
                return out
            }
            let start = i
            while i < bytes.count && bytes[i] != UInt8(ascii: " ") && bytes[i] != UInt8(ascii: "\t") {
                i += 1
            }
            out.append(String(decoding: bytes[start..<i], as: UTF8.self))
        }
        while i < bytes.count && (bytes[i] == UInt8(ascii: " ") || bytes[i] == UInt8(ascii: "\t")) {
            i += 1
        }
        if i < bytes.count {
            out.append(String(decoding: bytes[i..<bytes.count], as: UTF8.self))
        }
        return out
    }

    private nonisolated static func splitMax(_ input: String, separator: String, maxParts: Int) -> [String] {
        guard maxParts > 1 else { return [input] }
        var result: [String] = []
        result.reserveCapacity(maxParts)
        var start = input.startIndex
        while result.count < maxParts - 1,
              let range = input.range(of: separator, range: start..<input.endIndex)
        {
            result.append(String(input[start..<range.lowerBound]))
            start = range.upperBound
        }
        result.append(String(input[start..<input.endIndex]))
        return result
    }
}
