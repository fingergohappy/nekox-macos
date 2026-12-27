import Foundation

/// When something happened, as far as the model and the user are concerned.
struct VoiceMoment: Sendable, Equatable {
    /// Counts what the user has said or written. What is sent again after a break is not new.
    var input = 0
    var connection = 0
    var order = 0
}

/// What has been done in the user's name, so that nothing is done twice and nothing that the user stopped comes back.
///
/// 1. The same request again needs a new word of the user, given after the model has heard how the first one ended.
/// 2. After the user has stopped something, the model does nothing more without a new word of the user.
/// 3. A new connection can go back to before an action. The model is told about it first, and then rule 1 is that of any request.
struct VoiceLedger {
    typealias Output = [String: String]

    enum Verdict: Equatable {
        /// `after` is the input that has to be followed by another one, which is known to contain words.
        case go(after: Int?)
        case known(Output)
        case refuse(String)
    }

    private struct Entry {
        /// For the model.
        let what: String
        let output: Output
        /// Of the latest request for it.
        var moment: VoiceMoment
        var told: VoiceMoment?
        let time: TimeInterval

        /// Whether whoever asks at this moment knows the end of it.
        func isKnown(at moment: VoiceMoment) -> Bool {
            told.map { $0.connection == moment.connection && $0.order < moment.order } ?? false
        }

        func isOpen(at moment: VoiceMoment) -> Bool { !isKnown(at: moment) || moment.input <= self.moment.input }
    }

    private struct Stop {
        /// The last input before it. What the user says next is new, also if it is what stopped the action.
        let input: Int
        /// Calls that came before this go on.
        let order: Int
        let hitAction: Bool
    }

    static let calledOff: Output = ["cancelled": "true", "note": "The user stopped this. Nothing was done. Do not try again unless the user asks for it."]

    private(set) var now = VoiceMoment()
    /// The latest input that had words in it. A noise has none.
    private var heard = 0
    /// The input in which the latest call came.
    private var called = -1
    private var entries: [String: Entry] = [:]
    private var stopped: Stop?
    /// What each answer tells the model about, by the id of the call.
    private var answers: [String: [String]] = [:]
    /// The latest input that has led to an action. It is not repeated to a new connection.
    private(set) var settledInput = -1

    /// For a new conversation.
    mutating func reset() {
        entries = [:]
        stopped = nil
        answers = [:]
        settledInput = -1
    }

    mutating func userBegan() { now.input += 1 }
    mutating func userWasHeard() { heard = now.input }
    func hasHeard(after input: Int) -> Bool { heard > input }
    mutating func connectionChanged() { now.connection += 1 }

    mutating func arrival() -> VoiceMoment {
        now.order += 1
        called = now.input
        return now
    }

    /// The user speaks over what was asked for. Returns the input before these words.
    mutating func interrupted() -> Int {
        // The microphone takes it for the same sentence if there was hardly a pause, but the call came in between.
        if called == now.input { now.input += 1 }
        return now.input - 1
    }

    mutating func judge(_ signature: String, call: String, at moment: VoiceMoment, time: TimeInterval) -> Verdict {
        entries = entries.filter { time - $0.value.time < 600 }
        if let entry = entries[signature], entry.isOpen(at: moment) {
            entries[signature]?.moment = moment
            answers[call] = [signature]
            return .known(entry.output)
        }
        if let stopped, moment.input <= stopped.input, moment.order > stopped.order { return .known(Self.calledOff) }
        // A connection can go back to before an action.
        let earlier = entries.filter { $0.value.moment.connection != moment.connection && $0.value.isOpen(at: moment) }
        if !earlier.isEmpty {
            answers[call] = Array(earlier.keys)
            let list = earlier.values.sorted { $0.time < $1.time }.map(\.what).joined(separator: "; ")
            return .refuse("""
            Not done. The connection broke, and you may not know what happened before: \(list). Do none of it again. If the user \
            has asked for something else since then, call this again. Otherwise say what happened, and ask.
            """)
        }
        return .go(after: [entries[signature]?.moment.input, stopped.flatMap { $0.hitAction ? $0.input : nil }].compactMap { $0 }.max())
    }

    /// From here on it can't be taken back.
    mutating func begin(at moment: VoiceMoment) { settledInput = max(settledInput, moment.input) }

    mutating func settle(_ signature: String, call: String, what: String, output: Output, at moment: VoiceMoment, time: TimeInterval) {
        entries[signature] = Entry(what: what, output: output, moment: moment, time: time)
        answers[call] = [signature]
        settledInput = max(settledInput, moment.input)
    }

    /// The user has stopped this one. Others that were asked for together with it go on. `input` is the last one before that.
    mutating func callOff(_ signature: String, call: String, what: String, at moment: VoiceMoment, input: Int, time: TimeInterval) {
        var moment = moment
        moment.input = min(moment.input, input)
        settle(signature, call: call, what: what, output: Self.calledOff, at: moment, time: time)
        stopped = Stop(input: max(input, stopped?.input ?? 0), order: now.order, hitAction: true)
    }

    /// The user has stopped all that was asked for up to this input. `hitAction` if there was something to stop.
    mutating func stopAll(input: Int, hitAction: Bool) {
        stopped = Stop(input: max(input, stopped?.input ?? 0), order: 0, hitAction: hitAction || stopped.map { $0.hitAction && heard <= $0.input } == true)
        if hitAction { settledInput = max(settledInput, input) }
    }

    /// The answers to these calls are on their way.
    mutating func told(_ calls: [String]) {
        now.order += 1
        for signature in calls.flatMap({ answers.removeValue(forKey: $0) ?? [] }) { entries[signature]?.told = now }
    }

    /// The server has taken these calls back, so the model knows that they were not done. If one was, it does not know that.
    mutating func withdrawn(_ calls: [String]) {
        now.order += 1
        for signature in calls.flatMap({ answers.removeValue(forKey: $0) ?? [] }) where entries[signature]?.output == Self.calledOff {
            entries[signature]?.told = now
        }
    }
}
