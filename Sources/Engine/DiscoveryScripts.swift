import Foundation

public enum DiscoveryScriptError: Error, LocalizedError, Sendable, Equatable {
    case invalidPaneID(String)
    case emptyName

    public var errorDescription: String? {
        switch self {
        case let .invalidPaneID(id):
            return "invalid pane id: \"\(id)\""
        case .emptyName:
            return "name must not be empty"
        }
    }
}

public enum DiscoveryScripts: Sendable {
    public static let markerPanes = "===NX_PANES==="
    public static let markerPaneInfo = "===NX_PANE_INFO==="
    public static let markerPS = "===NX_PS==="
    public static let paneFieldSep = "<|NX|>"
    public static let hookScriptVersion = 2
    public static let hookScriptMarker = "# nekox lifecycle hook:"
    public static let hookScriptVersionHeader = "# nekox-hook-version: \(hookScriptVersion)"

    /// Validates tmux pane IDs (e.g. `%42`) to prevent injection into tmux target syntax.
    public static func isValidPaneID(_ paneID: String) -> Bool {
        let bytes = Array(paneID.utf8)
        guard bytes.count >= 2, bytes[0] == UInt8(ascii: "%") else {
            return false
        }
        for byte in bytes.dropFirst() where byte < UInt8(ascii: "0") || byte > UInt8(ascii: "9") {
            return false
        }
        return true
    }

    /// Validates tmux window IDs (e.g. `@12`).
    public static func isValidWindowID(_ windowID: String) -> Bool {
        let bytes = Array(windowID.utf8)
        guard bytes.count >= 2, bytes[0] == UInt8(ascii: "@") else {
            return false
        }
        for byte in bytes.dropFirst() where byte < UInt8(ascii: "0") || byte > UInt8(ascii: "9") {
            return false
        }
        return true
    }

    /// Probes the installed tmux version on local or remote hosts.
    public static func buildTmuxVersionScript(tmuxBin: String = NekoxConfig.defaultTmuxBin) -> String {
        "\(ShellRunner.remotePathExport)\(ShellRunner.shellQuote(tmuxBin)) -V\n"
    }

    public static func sanitizeSessionComponent(_ value: String) -> String {
        var out = ""
        var prevUnderscore = false
        for scalar in value.unicodeScalars {
            let isAllowed =
                (scalar.value >= 48 && scalar.value <= 57) || // 0-9
                (scalar.value >= 65 && scalar.value <= 90) || // A-Z
                (scalar.value >= 97 && scalar.value <= 122) || // a-z
                scalar == "_" || scalar == "-"
            if isAllowed {
                out.unicodeScalars.append(scalar)
                prevUnderscore = false
            } else if !prevUnderscore {
                out.append("_")
                prevUnderscore = true
            }
        }
        while out.hasPrefix("_") { out.removeFirst() }
        while out.hasSuffix("_") { out.removeLast() }
        if out.isEmpty {
            return "default"
        }
        if out.count > 32 {
            out = String(out.prefix(32))
        }
        return out
    }

    public static func stableShortHash(_ input: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in input.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(format: "%08x", hash)
    }

    public static func viewSessionName(deckID: String, targetSession: String) -> String {
        let hash = stableShortHash("\(deckID)\u{0}\(targetSession)")
        return "_nx_\(sanitizeSessionComponent(deckID))_\(sanitizeSessionComponent(targetSession))_\(hash)"
    }

    /// Zero-dependency POSIX sh lifecycle hook script installed as `~/.local/bin/nekox-hook`.
    /// Updates tmux pane user options (`@nx_state`, `@nx_state_ts`, `@nx_state_msg`, `@nx_bg_stop_ts`)
    /// for `$TMUX_PANE` and always prints `{}` and exits 0 so agents are never blocked.
    public static func buildHookScript() -> String {
        #"""
        #!/bin/sh
        # nekox lifecycle hook: writes @nx_state / @nx_state_ts / @nx_state_msg / @nx_bg_stop_ts on $TMUX_PANE.
        # nekox-hook-version: \#(hookScriptVersion)
        # Always drains stdin, outputs {}, and exits 0 so agents are never blocked.

        PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        export PATH

        finish() {
          printf '{}\n'
          exit 0
        }

        is_fully_idle_false() {
          printf '%s' "$1" | awk '
            { buf = buf $0 }
            END {
              gsub(/\\\\/, "", buf)
              gsub(/\\"/, "", buf)
              if (buf ~ /"fullyIdle"[[:space:]]*:[[:space:]]*false([[:space:]]*[,}])/) exit 0
              exit 1
            }
          '
        }

        PROVIDER=""
        STATE=""
        MSG=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --provider) PROVIDER="${2:-}"; shift 2 2>/dev/null || shift ;;
            --state) STATE="${2:-}"; shift 2 2>/dev/null || shift ;;
            --msg) MSG="${2:-}"; shift 2 2>/dev/null || shift ;;
            *) shift ;;
          esac
        done

        RAW="$(cat 2>/dev/null || true)"

        case "$STATE" in
          tool)
            case "$RAW" in
              *'"AskUserQuestion"'*|*'"ask_question"'*)
                STATE="waiting"
                [ -n "$MSG" ] || MSG="等待回答"
                ;;
              *)
                STATE="running"
                ;;
            esac
            ;;
          notify)
            case "$RAW" in
              *'"idle_prompt"'*)
                STATE="idle"
                ;;
              *)
                STATE="waiting"
                [ -n "$MSG" ] || MSG="等待确认"
                ;;
            esac
            ;;
        esac

        if [ -n "$MSG" ]; then
          MSG="$(printf '%s' "$MSG" | tr '\r\n\t' '   ' | awk '{ gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print substr($0, 1, 80) }')"
        fi

        [ -n "${TMUX_PANE:-}" ] || finish
        command -v tmux >/dev/null 2>&1 || finish
        [ -n "$STATE" ] || finish

        if [ "$STATE" = "clear" ]; then
          tmux set-option -p -u -t "$TMUX_PANE" @nx_state >/dev/null 2>&1 || true
          tmux set-option -p -u -t "$TMUX_PANE" @nx_state_ts >/dev/null 2>&1 || true
          tmux set-option -p -u -t "$TMUX_PANE" @nx_state_msg >/dev/null 2>&1 || true
          tmux set-option -p -u -t "$TMUX_PANE" @nx_bg_stop_ts >/dev/null 2>&1 || true
          tmux set-option -p -u -t "$TMUX_PANE" @ad_state >/dev/null 2>&1 || true
          tmux set-option -p -u -t "$TMUX_PANE" @ad_state_ts >/dev/null 2>&1 || true
          tmux set-option -p -u -t "$TMUX_PANE" @ad_state_msg >/dev/null 2>&1 || true
          finish
        fi

        TS="$(date +%s 2>/dev/null || printf '0')"
        BG_STOP_TS=""
        if [ "$PROVIDER" = "agy" ] && [ "$STATE" = "idle" ] && is_fully_idle_false "$RAW" 2>/dev/null; then
          STATE="running"
          BG_STOP_TS="$TS"
        fi

        tmux set-option -p -t "$TMUX_PANE" @nx_state "$STATE" >/dev/null 2>&1 || true
        tmux set-option -p -t "$TMUX_PANE" @nx_state_ts "$TS" >/dev/null 2>&1 || true
        if [ -n "$BG_STOP_TS" ]; then
          tmux set-option -p -t "$TMUX_PANE" @nx_bg_stop_ts "$BG_STOP_TS" >/dev/null 2>&1 || true
        else
          tmux set-option -p -u -t "$TMUX_PANE" @nx_bg_stop_ts >/dev/null 2>&1 || true
        fi
        if [ -n "$MSG" ]; then
          tmux set-option -p -t "$TMUX_PANE" @nx_state_msg "$MSG" >/dev/null 2>&1 || true
        else
          tmux set-option -p -u -t "$TMUX_PANE" @nx_state_msg >/dev/null 2>&1 || true
        fi

        finish

        """#
    }

    /// Updates `<homeDirectory>/.local/bin/nekox-hook` atomically only if it already exists as a
    /// regular file carrying Nekox's hook marker and differs from the bundled script.
    @discardableResult
    public static func syncLocalHookScriptIfInstalled(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let fm = FileManager.default
        let binDir = homeDirectory.appendingPathComponent(".local/bin", isDirectory: true)
        let targetURL = binDir.appendingPathComponent("nekox-hook", isDirectory: false)

        guard let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular
        else {
            return false
        }
        guard let existingData = try? Data(contentsOf: targetURL),
              let existing = String(data: existingData, encoding: .utf8),
              existing.contains(hookScriptMarker)
        else {
            return false
        }
        let desired = buildHookScript()
        guard existing != desired else {
            return false
        }

        let tmpURL = binDir.appendingPathComponent(".nekox-hook.tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)")
        do {
            try Data(desired.utf8).write(to: tmpURL, options: [.atomic])
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: tmpURL.path)
            _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL)
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: targetURL.path)
            return true
        } catch {
            try? fm.removeItem(at: tmpURL)
            return false
        }
    }

    /// POSIX sh script for remote SSH hosts that atomically updates `$HOME/.local/bin/nekox-hook`
    /// only if it already exists as a regular file containing Nekox's hook marker and is outdated.
    public static func buildUpdateInstalledHookScript() -> String {
        let desired = buildHookScript()
        let marker = "__NEKOX_HOOK_EOF__"
        return """
        TARGET="$HOME/.local/bin/nekox-hook"
        [ -f "$TARGET" ] && [ ! -L "$TARGET" ] || exit 0
        grep -qF \(ShellRunner.shellQuote(hookScriptMarker)) "$TARGET" 2>/dev/null || exit 0
        grep -qF \(ShellRunner.shellQuote(hookScriptVersionHeader)) "$TARGET" 2>/dev/null && exit 0
        TMP="$HOME/.local/bin/.nekox-hook.tmp.$$"
        cat <<'\(marker)' > "$TMP" || { rm -f "$TMP"; exit 0; }
        \(desired)\(marker)
        chmod 755 "$TMP" 2>/dev/null && mv -f "$TMP" "$TARGET" 2>/dev/null || rm -f "$TMP"
        exit 0
        """
    }

    /// Single-round-trip zero-capture-pane discovery script using `<|NX|>` delimiters.
    /// The processes only tell which agent is in a pane of tmux. Without one nobody asks for them, as that is most of the work.
    public static func buildCollectScript(tmuxBin: String = NekoxConfig.defaultTmuxBin) -> String {
        let tb = ShellRunner.shellQuote(tmuxBin)
        let paneFmt = [
            "#{pane_id}",
            "#{session_name}",
            "#{window_index}",
            "#{window_name}",
            "#{pane_index}",
            "#{pane_pid}",
            "#{pane_tty}",
            "#{pane_current_command}",
            "#{pane_current_path}",
            "#{pane_title}",
            "#{@nx_state}",
            "#{@nx_state_ts}",
            "#{@nx_state_msg}",
            "#{@axon_pane}",
            "#{@nx_bg_stop_ts}",
        ].joined(separator: paneFieldSep)
        let fmtQ = ShellRunner.shellQuote(paneFmt)

        return """
        \(ShellRunner.remotePathExport)TMUX_BIN=\(tb)
        PANES=$("$TMUX_BIN" -u list-panes -a -F \(fmtQ) 2>/dev/null) || true
        printf '%s\\n' '\(markerPanes)'
        [ -z "$PANES" ] || printf '%s\\n' "$PANES"
        printf '%s\\n' '\(markerPS)'
        [ -z "$PANES" ] || ps -eo pid=,ppid=,stat=,tty=,args= 2>/dev/null | awk '$4 != "?" && $4 != "??" { print substr($0, 1, 512) }' || true
        """
    }

    /// Reads live PID/TTY metadata and process list for a pane so `K` can preview the process tree.
    public static func buildPaneProcessPreviewScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        paneID: String
    ) throws -> String {
        guard isValidPaneID(paneID) else {
            throw DiscoveryScriptError.invalidPaneID(paneID)
        }
        let tb = ShellRunner.shellQuote(tmuxBin)
        let paneQ = ShellRunner.shellQuote(paneID)
        let fmtQ = ShellRunner.shellQuote("#{pane_pid}\(paneFieldSep)#{pane_tty}")
        return """
        \(ShellRunner.remotePathExport)TMUX_BIN=\(tb)
        printf '%s\\n' '\(markerPaneInfo)'
        "$TMUX_BIN" display-message -p -t \(paneQ) \(fmtQ) 2>/dev/null || true
        printf '%s\\n' '\(markerPS)'
        ps -eo pid=,ppid=,stat=,tty=,args= 2>/dev/null | awk '$4 != "?" && $4 != "??" { print substr($0, 1, 512) }' || true
        """
    }

    /// Builds a portable POSIX shell script that snapshots all descendants (deepest first)
    /// and same-TTY orphans with start-time verification, kills the tmux pane, then reaps
    /// surviving victims (`SIGTERM` -> 600ms grace -> `SIGKILL`).
    /// Helper functions stay at top level to avoid the macOS bash 3.2 `$(...)` `case...esac` bug.
    public static func buildKillPaneScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        paneID: String
    ) throws -> String {
        guard isValidPaneID(paneID) else {
            throw DiscoveryScriptError.invalidPaneID(paneID)
        }
        let tb = ShellRunner.shellQuote(tmuxBin)
        let paneQ = ShellRunner.shellQuote(paneID)

        return """
        \(ShellRunner.remotePathExport)TMUX_BIN=\(tb)
        PANE=\(paneQ)

        PANE_PID=""
        PANE_TTY=""
        INFO=$("$TMUX_BIN" display-message -p -t "$PANE" '#{pane_pid} #{pane_tty}' 2>/dev/null || true)
        if [ -n "$INFO" ]; then
        \tset -- $INFO
        \tPANE_PID="${1:-}"
        \tPANE_TTY="${2:-}"
        \tcase "$PANE_TTY" in
        \t\t""|\\?|\\?\\?) PANE_TTY="" ;;
        \t\t*) PANE_TTY="${PANE_TTY#/dev/}" ;;
        \tesac
        fi
        case "$PANE_PID" in
        \t""|*[!0-9]*) PANE_PID=0 ;;
        esac

        is_uint() {
        \tcase "$1" in
        \t\t""|*[!0-9]*) return 1 ;;
        \t\t*) return 0 ;;
        \tesac
        }

        read_start() {
        \t_pid="$1"
        \tif [ -r "/proc/$_pid/stat" ]; then
        \t\tawk '{ s=$0; sub(/^.*\\)[[:space:]]+/, "", s); n=split(s, f, /[[:space:]]+/); if (n >= 20) print f[20] }' "/proc/$_pid/stat" 2>/dev/null || true
        \telse
        \t\tps -o lstart= -p "$_pid" 2>/dev/null | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true
        \tfi
        }

        snapshot_pairs() {
        \tprintf '%s\\n' "$1" | while IFS= read -r _p || [ -n "$_p" ]; do
        \t\tis_uint "$_p" || continue
        \t\t_st=$(read_start "$_p")
        \t\tprintf '%s|%s\\n' "$_p" "$_st"
        \tdone
        }

        alive_pairs() {
        \tprintf '%s\\n' "$1" | while IFS='|' read -r _p _orig || [ -n "$_p" ]; do
        \t\tis_uint "$_p" || continue
        \t\t[ "$_p" -gt 1 ] 2>/dev/null || continue
        \t\tkill -0 "$_p" 2>/dev/null || continue
        \t\tif [ -n "$_orig" ]; then
        \t\t\t_cur=$(read_start "$_p")
        \t\t\t[ -n "$_cur" ] && [ "$_cur" = "$_orig" ] || continue
        \t\tfi
        \t\tprintf '%s|%s\\n' "$_p" "$_orig"
        \tdone
        }

        VICTIM_PIDS=$(ps -eo pid=,ppid=,tty= 2>/dev/null | awk -v root="$PANE_PID" -v target_tty="$PANE_TTY" -v self="$$" '
        {
        \tp = $1
        \tpp = $2
        \ttty = $3
        \tsub(/^\\/dev\\//, "", tty)
        \tif (tty == "?" || tty == "??") tty = ""
        \tif (p == "" || p !~ /^[0-9]+$/) next
        \tpids[++n_all] = p
        \tppid_of[p] = pp
        \ttty_of[p] = tty
        \tkids[pp] = (pp in kids) ? kids[pp] " " p : p
        }
        END {
        \tprot["0"] = 1
        \tprot["1"] = 1
        \tprot[self] = 1
        \tcur = self
        \tfor (i = 0; i < 64 && cur != "" && cur != "0" && cur != "1"; i++) {
        \t\tanc = ppid_of[cur]
        \t\tif (anc == "" || anc == "0" || anc == "1" || (anc in prot)) break
        \t\tprot[anc] = 1
        \t\tcur = anc
        \t}
        \tif (root + 0 > 1) {
        \t\tq[0] = root
        \t\thead = 0
        \t\ttail = 1
        \t\tvis[root] = 1
        \t\twhile (head < tail && tail < 256) {
        \t\t\tcur = q[head++]
        \t\t\tif (cur in kids) {
        \t\t\t\tnk = split(kids[cur], arr, " ")
        \t\t\t\tfor (j = 1; j <= nk && tail < 256; j++) {
        \t\t\t\t\tch = arr[j]
        \t\t\t\t\tif (!(ch in vis)) {
        \t\t\t\t\t\tvis[ch] = 1
        \t\t\t\t\t\tq[tail++] = ch
        \t\t\t\t\t}
        \t\t\t\t}
        \t\t\t}
        \t\t}
        \t\tfor (i = tail - 1; i >= 0; i--) {
        \t\t\tp = q[i]
        \t\t\tif (!(p in prot) && !(p in seen)) {
        \t\t\t\tseen[p] = 1
        \t\t\t\tprint p
        \t\t\t}
        \t\t}
        \t}
        \tif (target_tty != "") {
        \t\tfor (i = 1; i <= n_all; i++) {
        \t\t\tp = pids[i]
        \t\t\tif (!(p in prot) && !(p in seen) && tty_of[p] == target_tty) {
        \t\t\t\tseen[p] = 1
        \t\t\t\tprint p
        \t\t\t}
        \t\t}
        \t}
        }' || true)

        VICTIM_PAIRS=""
        if [ -n "$VICTIM_PIDS" ]; then
        \tVICTIM_PAIRS=$(snapshot_pairs "$VICTIM_PIDS")
        fi

        "$TMUX_BIN" kill-pane -t "$PANE" || exit $?

        if [ -n "$VICTIM_PAIRS" ]; then
        \tALIVE=$(alive_pairs "$VICTIM_PAIRS")
        \tif [ -n "$ALIVE" ]; then
        \t\tprintf '%s\\n' "$ALIVE" | while IFS='|' read -r _p _orig || [ -n "$_p" ]; do
        \t\t\t[ -n "$_p" ] || continue
        \t\t\tkill -TERM "$_p" 2>/dev/null || true
        \t\tdone
        \t\t_i=0
        \t\twhile [ -n "$ALIVE" ] && [ "$_i" -lt 12 ]; do
        \t\t\tsleep 0.05 2>/dev/null || sleep 1
        \t\t\tALIVE=$(alive_pairs "$ALIVE")
        \t\t\t_i=$((_i + 1))
        \t\tdone
        \t\tif [ -n "$ALIVE" ]; then
        \t\t\tprintf '%s\\n' "$ALIVE" | while IFS='|' read -r _p _orig || [ -n "$_p" ]; do
        \t\t\t\t[ -n "$_p" ] || continue
        \t\t\t\tkill -KILL "$_p" 2>/dev/null || true
        \t\t\tdone
        \t\tfi
        \tfi
        fi
        """
    }

    public static func buildRenameWindowScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        paneID: String,
        newName: String
    ) throws -> String {
        guard isValidPaneID(paneID) else {
            throw DiscoveryScriptError.invalidPaneID(paneID)
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DiscoveryScriptError.emptyName
        }
        return "\(ShellRunner.remotePathExport)\(ShellRunner.shellQuote(tmuxBin)) rename-window -t \(ShellRunner.shellQuote(paneID)) \(ShellRunner.shellQuote(trimmed))\n"
    }

    public static func buildRenameSessionScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        oldName: String,
        newName: String
    ) throws -> String {
        let trimmedOld = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOld.isEmpty, !trimmedNew.isEmpty else {
            throw DiscoveryScriptError.emptyName
        }
        return "\(ShellRunner.remotePathExport)\(ShellRunner.shellQuote(tmuxBin)) rename-session -t \(ShellRunner.shellQuote(trimmedOld)) \(ShellRunner.shellQuote(trimmedNew))\n"
    }

    public static func buildSendKeysScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        paneID: String,
        keys: [String]
    ) throws -> String {
        guard isValidPaneID(paneID) else {
            throw DiscoveryScriptError.invalidPaneID(paneID)
        }
        guard !keys.isEmpty else {
            return ""
        }
        let quotedKeys = keys.map(ShellRunner.shellQuote).joined(separator: " ")
        return "\(ShellRunner.remotePathExport)\(ShellRunner.shellQuote(tmuxBin)) send-keys -t \(ShellRunner.shellQuote(paneID)) \(quotedKeys)\n"
    }

    public static func buildSendEscapeScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        paneID: String
    ) throws -> String {
        try buildSendKeysScript(tmuxBin: tmuxBin, paneID: paneID, keys: ["Escape"])
    }

    public static func buildNewSessionScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        sessionName: String,
        windowName: String,
        cwd: String = "~",
        command: String = ""
    ) -> String {
        let trimmedSession = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSession = trimmedSession.isEmpty ? "agents" : trimmedSession
        let trimmedWindow = windowName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalWindow = trimmedWindow.isEmpty ? "agent" : trimmedWindow

        return """
        \(ShellRunner.remotePathExport)TMUX_BIN=\(ShellRunner.shellQuote(tmuxBin))
        SESS=\(ShellRunner.shellQuote(finalSession))
        WIN=\(ShellRunner.shellQuote(finalWindow))
        CWD=\(shellCwdExpr(cwd))
        FMT=\(ShellRunner.shellQuote(basicPaneFormat()))
        if "$TMUX_BIN" -u has-session -t "=$SESS" 2>/dev/null; then
          printf 'session already exists: %s\\n' "$SESS" >&2
          exit 1
        fi
        OUT="$("$TMUX_BIN" -u new-session -d -P -F "$FMT" -s "$SESS" -n "$WIN" -c "$CWD")"
        \(sendStartCommandSnippet(command))printf '%s\\n' "$OUT"
        """
    }

    public static func buildNewWindowScript(
        tmuxBin: String = NekoxConfig.defaultTmuxBin,
        sessionName: String,
        windowName: String,
        cwd: String = "~",
        command: String = "",
        optionalFlag: String? = nil
    ) -> String {
        let trimmedSession = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSession = trimmedSession.isEmpty ? "agents" : trimmedSession
        let trimmedWindow = windowName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalWindow = trimmedWindow.isEmpty ? "agent" : trimmedWindow

        return """
        \(ShellRunner.remotePathExport)TMUX_BIN=\(ShellRunner.shellQuote(tmuxBin))
        SESS=\(ShellRunner.shellQuote(finalSession))
        WIN=\(ShellRunner.shellQuote(finalWindow))
        CWD=\(shellCwdExpr(cwd))
        FMT=\(ShellRunner.shellQuote(basicPaneFormat()))
        \(optionalFlag.map { startWithFlagSnippet(command, flag: $0) } ?? "")if "$TMUX_BIN" -u has-session -t "=$SESS" 2>/dev/null; then
          OUT="$("$TMUX_BIN" -u new-window -d -P -F "$FMT" -t "$SESS:" -n "$WIN" -c "$CWD")"
        else
          OUT="$("$TMUX_BIN" -u new-session -d -P -F "$FMT" -s "$SESS" -n "$WIN" -c "$CWD")"
        fi
        \(sendStartCommandSnippet(command, isChosen: optionalFlag != nil))printf '%s\\n' "$OUT"
        """
    }

    public static func buildAttachCommand(deckID: String, target: PaneInfo) -> String {
        let tb = ShellRunner.shellQuote(effectiveTmuxBin(for: target))
        let viewRaw = viewSessionName(deckID: deckID, targetSession: target.session)
        let viewExact = ShellRunner.shellQuote("=\(viewRaw)")
        let viewPaneTarget = ShellRunner.shellQuote("=\(viewRaw):")
        let viewSess = ShellRunner.shellQuote(viewRaw)
        let targetExact = ShellRunner.shellQuote("=\(target.session)")
        let winTarget = ShellRunner.shellQuote("=\(viewRaw):\(target.windowIndex)")
        let paneID = ShellRunner.shellQuote(target.paneID)

        return "\(ShellRunner.remotePathExport)" +
            "\(tb) has-session -t \(viewExact) 2>/dev/null || \(tb) new-session -d -t \(targetExact) -s \(viewSess); " +
            "\(tb) set-option -t \(viewPaneTarget) status off >/dev/null 2>&1 || true; " +
            "\(tb) set-hook -t \(viewPaneTarget) client-attached 'set-option destroy-unattached on' >/dev/null 2>&1 || true; " +
            "\(tb) select-window -t \(winTarget) >/dev/null 2>&1 || true; " +
            "\(tb) select-pane -t \(paneID) >/dev/null 2>&1 || true; " +
            "exec \(tb) -u attach-session -t \(viewExact)"
    }

    public static func buildSameSessionSelectScript(deckID: String, target: PaneInfo) -> String {
        let tb = ShellRunner.shellQuote(effectiveTmuxBin(for: target))
        let viewRaw = viewSessionName(deckID: deckID, targetSession: target.session)
        let viewExact = ShellRunner.shellQuote("=\(viewRaw)")
        let winTarget = ShellRunner.shellQuote("=\(viewRaw):\(target.windowIndex)")
        let paneID = ShellRunner.shellQuote(target.paneID)

        return """
        \(ShellRunner.remotePathExport)client_tty=$(\(tb) list-clients -t \(viewExact) -F '#{client_tty}' | head -n1)
        [ -n "$client_tty" ] || exit 42
        \(tb) switch-client -c "$client_tty" -t \(winTarget)
        \(tb) select-pane -t \(paneID)
        """
    }

    public static func buildSwitchClientScript(
        deckID: String,
        oldTarget: PaneInfo,
        newTarget: PaneInfo
    ) -> String {
        let tb = ShellRunner.shellQuote(effectiveTmuxBin(for: newTarget))
        let oldViewRaw = viewSessionName(deckID: deckID, targetSession: oldTarget.session)
        let oldViewExact = ShellRunner.shellQuote("=\(oldViewRaw)")
        let newViewRaw = viewSessionName(deckID: deckID, targetSession: newTarget.session)
        let newViewExact = ShellRunner.shellQuote("=\(newViewRaw)")
        let newViewPaneTarget = ShellRunner.shellQuote("=\(newViewRaw):")
        let newView = ShellRunner.shellQuote(newViewRaw)
        let targetExact = ShellRunner.shellQuote("=\(newTarget.session)")
        let winTarget = ShellRunner.shellQuote("=\(newViewRaw):\(newTarget.windowIndex)")
        let paneID = ShellRunner.shellQuote(newTarget.paneID)

        return """
        \(ShellRunner.remotePathExport)client_tty=$(\(tb) list-clients -t \(oldViewExact) -F '#{client_tty}' | head -n1)
        [ -n "$client_tty" ] || exit 42
        \(tb) has-session -t \(newViewExact) 2>/dev/null || \(tb) new-session -d -t \(targetExact) -s \(newView)
        \(tb) set-option -t \(newViewPaneTarget) status off >/dev/null 2>&1 || true
        \(tb) switch-client -c "$client_tty" -t \(winTarget)
        \(tb) select-pane -t \(paneID) >/dev/null 2>&1 || true
        \(tb) set-option -t \(newViewPaneTarget) destroy-unattached on >/dev/null 2>&1 || true
        """
    }

    public static func buildDetachViewScript(deckID: String, target: PaneInfo) -> String {
        let tb = ShellRunner.shellQuote(effectiveTmuxBin(for: target))
        let viewExact = ShellRunner.shellQuote("=\(viewSessionName(deckID: deckID, targetSession: target.session))")
        return "\(ShellRunner.remotePathExport)\(tb) detach-client -s \(viewExact) 2>/dev/null || true\n"
    }

    public static func buildRefreshClientScript(deckID: String, target: PaneInfo) -> String {
        let tb = ShellRunner.shellQuote(effectiveTmuxBin(for: target))
        let viewExact = ShellRunner.shellQuote("=\(viewSessionName(deckID: deckID, targetSession: target.session))")
        return """
        \(ShellRunner.remotePathExport)client_tty=$(\(tb) list-clients -t \(viewExact) -F '#{client_tty}' | head -n1)
        [ -n "$client_tty" ] || exit 42
        \(tb) refresh-client -t "$client_tty"
        """
    }

    // MARK: - Helpers

    private static func effectiveTmuxBin(for target: PaneInfo) -> String {
        let trimmed = target.tmuxBin.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? NekoxConfig.defaultTmuxBin : trimmed
    }

    private static func basicPaneFormat() -> String {
        [
            "#{pane_id}",
            "#{session_name}",
            "#{window_index}",
            "#{window_name}",
            "#{pane_index}",
            "#{pane_pid}",
            "#{pane_tty}",
            "#{pane_current_command}",
            "#{pane_current_path}",
            "#{pane_title}",
        ].joined(separator: paneFieldSep)
    }

    private static func shellCwdExpr(_ cwd: String) -> String {
        let trimmed = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? "~" : trimmed
        if effective == "~" || effective.hasPrefix("~/") {
            let rest = String(effective.dropFirst())
            return "\"$HOME\"" + ShellRunner.shellQuote(rest)
        }
        return ShellRunner.shellQuote(effective)
    }

    /// Chooses what is typed, before there is a window: whatever the program does, no empty one is left behind.
    ///
    /// With the flag it is the very program that was asked, by its path. The user's shell can find another version by the name,
    /// and an alias there can bring the same flag, which the program does not take twice.
    private static func startWithFlagSnippet(_ command: String, flag: String) -> String {
        let program = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !program.isEmpty else { return "" }
        return """
        START=\(ShellRunner.shellQuote(shellWord(program)))
        FOUND="$(command -v \(ShellRunner.shellQuote(program)))"
        case "$FOUND" in /*)
          if [ "$(cd "$CWD" 2>/dev/null; \(FlagCheck.script(program: program, flag: flag)); echo "$known")" ]; then
            case "$FOUND" in *[!A-Za-z0-9_./+-]*) FOUND="'$(printf '%s' "$FOUND" | sed "s/'/'\\\\\\\\''/g")'" ;; esac
            START="$FOUND "\(ShellRunner.shellQuote(shellWord(flag)))
          fi ;;
        esac

        """
    }

    /// Quoted only if it has to be, as the user sees it.
    private static func shellWord(_ text: String) -> String {
        text.range(of: "^[A-Za-z0-9_./+-]+$", options: .regularExpression) == nil ? ShellRunner.shellQuote(text) : text
    }

    /// `isChosen`: `startWithFlagSnippet` has chosen the line.
    private static func sendStartCommandSnippet(_ command: String, isChosen: Bool = false) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let line = isChosen ? "\"$START\"" : ShellRunner.shellQuote(trimmed)
        return """
        NEW_PANE="${OUT%%\(paneFieldSep)*}"
        if [ -n "$NEW_PANE" ]; then
          sleep 0.08
          "$TMUX_BIN" -u send-keys -t "$NEW_PANE" -l \(line)
          "$TMUX_BIN" -u send-keys -t "$NEW_PANE" C-m
        fi

        """
    }
}
