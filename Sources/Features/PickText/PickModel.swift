import AppKit
import Observation

/// What the user can pick from one terminal. All of it is gone when the overlay is.
@MainActor
@Observable
final class PickModel {
    private nonisolated static let firstPart = 32 * 1024, nextPart = 256 * 1024

    private(set) var category = PickCategory.url
    @ObservationIgnored private(set) var query = PickQuery("")
    /// Only the text field changes it, and no view has to follow.
    @ObservationIgnored var typed = "" {
        didSet {
            let query = PickQuery(typed)
            if query != self.query {
                self.query = query
                waiting = nil
                forgetNotice()
                // The letter is on the screen first. Both in one turn of the main thread take too long.
                start(after: .milliseconds(5))
            }
        }
    }

    /// The places of what fits, the newest first.
    @ObservationIgnored private(set) var results: [UInt32] = []
    @ObservationIgnored private(set) var selection = 0
    private(set) var count = 0
    /// Of the rows that make the card higher.
    private(set) var countInCard = 0
    /// The table follows by itself: a turn through SwiftUI takes longer than all of its rows.
    @ObservationIgnored var onChange: ((Change) -> Void)?
    enum Change { case new, longer, selection(from: Int) }
    /// Whether everything has been read and looked through.
    private(set) var isComplete = false

    /// Return or Tab that came before the list was there. It gets what the user has asked for, not what is still on the screen.
    @ObservationIgnored private var waiting: FocusAction?
    /// The same for the arrow keys.
    @ObservationIgnored private var steps = 0
    /// What was waiting is done, and the overlay can close.
    @ObservationIgnored var onDone: (() -> Void)?

    @ObservationIgnored private(set) weak var terminal: LinkTerminalView?
    /// Where something can be put in.
    @ObservationIgnored private weak var slot: (any SurfaceSlotHandle)?
    /// What the user has to know, until they do something else.
    private(set) var notice: String?
    @ObservationIgnored private var text: PickText?
    @ObservationIgnored private var items: [PickItem] = []
    @ObservationIgnored private var filled: Set<PickCategory> = []
    @ObservationIgnored private var isRead = false
    /// The user has not said what they want to see.
    @ObservationIgnored private var isCategoryOpen = true
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var filtering: Task<Void, Never>?
    @ObservationIgnored private var filteredCount = 0
    @ObservationIgnored private var isStale = true
    @ObservationIgnored private var generation = 0

    init(terminal: LinkTerminalView?) { self.terminal = terminal }

    convenience init?(slot: any SurfaceSlotHandle) {
        guard let terminal = LinkTerminalView.of(slot) else { return nil }
        self.init(terminal: terminal)
        self.slot = slot
        // The picture that is there while a pane takes its new size is not what it shows.
        terminal.onUse?()
    }

    /// Without it the tasks would go on reading for nobody.
    func stop() {
        reading?.cancel()
        filtering?.cancel()
        generation += 1
        (onChange, onDone, waiting) = (nil, nil, nil)
        (text, items, results, count) = (nil, [], [], 0)
    }

    // MARK: Reading

    /// Before the overlay is there, so that its first picture has rows already.
    func read() { read(terminal?.surface?.readScreenText() ?? "") }

    /// The first part comes at once, the rest as it is found.
    func read(_ string: String) {
        reading?.cancel()
        reading = Task.detached(priority: .userInitiated) { [weak self] in
            let text = PickText(string)
            var parser = PickParser(text), size = Self.firstPart
            repeat {
                let found = parser.next(size)
                let filled = Set(PickCategory.allCases.filter { category in found.contains { $0.belongs(to: category) } })
                guard !Task.isCancelled, await self?.add(found, filled, of: text, isLast: parser.isDone) != nil else { return }
                size = Self.nextPart
            } while !parser.isDone
        }
    }

    private func add(_ found: [PickItem], _ filled: Set<PickCategory>, of text: PickText, isLast: Bool) {
        guard !Task.isCancelled else { return }
        self.text = text
        items += found
        self.filled.formUnion(filled)
        isRead = isLast
        filter()
    }

    // MARK: Looking through it

    /// A new list. The old one stays on the screen until there is something else to show.
    private func start(after pause: Duration = .zero) {
        steps = 0
        filtering?.cancel()
        filtering = nil
        generation += 1
        (filteredCount, isStale, isComplete) = (0, true, false)
        filter(after: pause)
    }

    private func filter(after pause: Duration = .zero) {
        guard filtering == nil, let text else { return }
        guard isStale || filteredCount < items.count else { return settle() }
        let (part, query, category, generation) = (items[filteredCount...], query, category, generation)
        filtering = Task.detached(priority: .userInitiated) { [weak self] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let found = query.filter(part, of: category, in: text) else { return }
            await self?.show(found, upTo: part.endIndex, generation)
        }
    }

    private func show(_ found: [UInt32], upTo end: Int, _ generation: Int) {
        guard generation == self.generation else { return }
        filtering = nil
        filteredCount = end
        if isStale || results.isEmpty && !found.isEmpty {
            // Nothing of the last list may stay, also if this one had been empty until now.
            (results, isStale) = (found, false)
            selection = results.isEmpty ? 0 : (steps % results.count + results.count) % results.count
            changed(.new)
            if !results.isEmpty { steps = 0 }
        } else if !found.isEmpty {
            results += found
            changed(.longer)
        }
        if !results.isEmpty, let action = waiting {
            waiting = nil
            if perform(action) {
                onDone?()
                return
            }
        }
        filter()
    }

    private func changed(_ change: Change) {
        if count != results.count { count = results.count }
        let inCard = min(count, PickList.limit)
        if countInCard != inCard { countInCard = inCard }
        onChange?(change)
    }

    private func settle() {
        guard isRead else { return }
        // Only now it is certain that there is no address.
        if isCategoryOpen, !filled.contains(category), let first = PickCategory.allCases.first(where: filled.contains) {
            isCategoryOpen = false
            category = first
            return start()
        }
        isComplete = true
        waiting = nil
    }

    // MARK: What the user does

    private func forgetNotice() {
        if notice != nil { notice = nil }
    }

    func show(_ category: PickCategory) {
        isCategoryOpen = false
        forgetNotice()
        guard category != self.category else { return }
        self.category = category
        waiting = nil
        start()
    }

    /// Goes round.
    func moveCategory(by offset: Int) {
        let all = PickCategory.allCases
        show(all[(category.rawValue + offset + all.count) % all.count])
    }

    func move(by offset: Int) {
        guard isSettled else { return steps += offset }
        guard !results.isEmpty else { return }
        select((selection + offset + results.count) % results.count)
    }

    func select(_ row: Int) {
        guard results.indices.contains(row), row != selection else { return }
        let last = selection
        selection = row
        onChange?(.selection(from: last))
    }

    func item(at row: Int) -> (text: String, kind: PickKind)? {
        guard let text, results.indices.contains(row) else { return nil }
        let item = items[Int(results[row])]
        return (text.short(item), item.kind)
    }

    /// Whether the list is the one that the user has asked for.
    var isSettled: Bool { !isStale && (!results.isEmpty || isComplete) }

    /// All of it, also what is too long for the row.
    var selected: String? {
        guard !isStale, let text, results.indices.contains(selection) else { return nil }
        return text[items[Int(results[selection])]]
    }

    /// Whether the overlay has done what it is for.
    func copy() -> Bool {
        guard let selected else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected, forType: .string)
        return true
    }

    /// The user presses Return, or goes on typing. What is picked never has a line break.
    func insert() -> Bool {
        guard let selected else { return false }
        if let slot, LinkTerminalView.insert(selected, into: slot) { return true }
        notice = LinkTerminalView.notInserted
        return false
    }

    /// What a key does in the overlay. Returns whether it closes.
    func perform(_ action: FocusAction) -> Bool {
        waiting = nil
        forgetNotice()
        if [.overlayConfirm, .overlayPickInsert].contains(action), !isSettled {
            waiting = action
            return false
        }
        switch action {
        case .overlayDismiss, .pickText: return true
        case .overlayConfirm: return copy()
        case .overlayPickInsert: return insert()
        case .overlayPickCategory: moveCategory(by: 1)
        case .overlayPickPreviousCategory: moveCategory(by: -1)
        case .overlayMoveDown: move(by: 1)
        case .overlayMoveUp: move(by: -1)
        default: break
        }
        return false
    }
}
