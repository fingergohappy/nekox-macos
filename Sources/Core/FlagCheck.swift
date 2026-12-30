import Foundation

/// Asks a program whether it knows a flag: its help names it. In plain `sh`, for hosts with macOS or Linux.
enum FlagCheck {
    /// In seconds. A program that takes longer starts without the flag. The real one took 0.2, and 0.5 after a pause.
    static let limit = 2

    /// Sets `known` to 1, or to nothing.
    ///
    /// The program runs in a session of its own, and that ends itself, with all that was started there: when the answer is known, or in
    /// time. So nobody has to outlive the question to end it, and no process is ended by a number that may be another one's by then.
    /// The program cannot read there what the user types.
    /// Some shells would write into the pane that it was killed.
    /// macOS has no `setsid`, but Perl, whose own answer is -1 when it fails, and that counts as true. Without a session nobody could
    /// end the program, and it is not asked.
    static func script(program: String, flag: String) -> String {
        let ask = #"(sleep \#(limit); kill -KILL "-$$") >/dev/null & "#
            + #""$0" --help 2>/dev/null | head -c 1000000 | LC_ALL=C tr -cs "A-Za-z0-9_-" "\n" | { grep -q -x -F -e "$1" && echo 1; kill -KILL "-$$"; }"#
        return #"own() { if command -v setsid >/dev/null 2>&1; then exec setsid "$@"; elif command -v perl >/dev/null 2>&1; then exec perl -MPOSIX -e 'POSIX::setsid() > 0 or exit 1; exec @ARGV' "$@"; fi; }; "#
            + "{ known=$(own /bin/sh -c '\(ask)' \(ShellRunner.shellQuote(program)) \(ShellRunner.shellQuote(flag)) </dev/null); } 2>/dev/null"
    }
}
