import Foundation

/// When a call came, as far as the user and the model are concerned.
struct VoiceMoment: Sendable, Equatable {
    /// How often the user had taken the word by then.
    let input: Int
    let connection: Int
    /// The calls to which the model had no answer yet.
    var pending: Set<String> = []
    /// The user had said nothing since something was stopped, or since something was done.
    var isAfterStop = false
    var isAfterAction = false
}

/// Tells whether it is certain that the user wants something done now. If not, it waits on the screen for the user. Nothing is
/// refused here.
struct VoiceLedger {
    private struct Entry {
        let call: String
        var input: Int
        let turn: Int
        /// The model may not know of it.
        var isLost: Bool
    }

    /// Counts how often the user has taken the word, by whatever sign of it comes first.
    private(set) var input = 0
    private(set) var connection = 0
    private(set) var turn = 0
    /// The saved conversation has all turns before this one.
    private var savedTurn = 0
    private var stoppedInput = -1
    private var actedInput = -1
    /// Words can come after the call that they have led to, and must not count as new ones.
    private var expectsWords = true
    private var entries: [String: Entry] = [:]
    private var running: Set<String> = []

    /// For a new conversation. What still runs is not forgotten.
    mutating func reset() {
        entries = [:]
        (stoppedInput, actedInput) = (-1, -1)
        expectsWords = true
    }

    /// By key, in writing, or over the model.
    mutating func userSpoke() {
        input += 1
        expectsWords = true
    }

    mutating func wordsCame() {
        if expectsWords { input += 1 }
        expectsWords = false
    }

    mutating func arrival(pending: Set<String>) -> VoiceMoment {
        expectsWords = false
        return VoiceMoment(
            input: input, connection: connection, pending: pending, isAfterStop: input <= stoppedInput, isAfterAction: input <= actedInput
        )
    }

    mutating func turnEnded() {
        turn += 1
        expectsWords = true
    }

    mutating func saved() { savedTurn = turn }
    func isSaved(_ turn: Int) -> Bool { turn < savedTurn }

    mutating func connectionChanged() {
        connection += 1
        expectsWords = true
        for (signature, entry) in entries where !isSaved(entry.turn) { entries[signature]?.isLost = true }
    }

    func isDoubtful(_ signature: String, at moment: VoiceMoment) -> Bool {
        if moment.input < input || moment.isAfterStop || running.contains(signature) { return true }
        guard let entry = entries[signature] else { return false }
        return entry.isLost || moment.isAfterAction || moment.input <= entry.input || moment.pending.contains(entry.call)
    }

    mutating func began(_ signature: String, call: String, on connection: Int) {
        running.insert(signature)
        actedInput = input
        entries[signature] = Entry(call: call, input: input, turn: turn, isLost: connection != self.connection)
    }

    /// What the user says while it runs need not be about it.
    mutating func ended(_ signature: String) {
        running.remove(signature)
        entries[signature]?.input = input
    }

    mutating func stopped(_ signature: String, call: String) {
        entries[signature] = Entry(call: call, input: input, turn: turn, isLost: false)
        stoppedInput = input
    }

    /// The server has taken these calls back, so the model thinks that they were not done.
    mutating func withdrawn(_ calls: Set<String>) {
        for (signature, entry) in entries where calls.contains(entry.call) { entries[signature]?.isLost = true }
    }
}
