import Foundation

/// Asks a program whether it knows a flag: its help names it. In plain `sh`, for hosts with macOS or Linux.
enum FlagCheck {
    /// In seconds. A program that takes longer starts without the flag. The real one took 0.2, and 0.5 after a pause.
    static let limit = 2

    /// Sets `known` to 1, or to nothing.
    ///
    /// The program runs in a session of its own. So all that it has started ends with it, and it cannot read what the user types.
    /// macOS has no `setsid`, but Perl. Without both nobody could end it, and it is not asked.
    /// What the substitution reads is held by the first job only, and the second one ends that in time.
    static func script(program: String, flag: String) -> String {
        let ask = #""$0" --help 2>/dev/null | head -c 1000000 | LC_ALL=C tr -cs "A-Za-z0-9_-" "\n" | { grep -q -x -F -e "$1" && echo yes && kill -KILL "-$$"; }"#
        let end = #"sleep \#(limit); kill -KILL "-$0" "$0""#
        return #"own() { if command -v setsid >/dev/null 2>&1; then exec setsid "$@"; elif command -v perl >/dev/null 2>&1; then exec perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' "$@"; fi; }; "#
            + "known=; for word in $(own /bin/sh -c '\(ask)' \(ShellRunner.shellQuote(program)) \(ShellRunner.shellQuote(flag)) </dev/null 2>/dev/null & echo $!; "
            + "own /bin/sh -c '\(end)' $! </dev/null >/dev/null 2>&1 & echo $!); "
            + #"do if [ "$word" = yes ]; then known=1; else kill -KILL "-$word" "$word" 2>/dev/null; fi; done"#
    }
}
