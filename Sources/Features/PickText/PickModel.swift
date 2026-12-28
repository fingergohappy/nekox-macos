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

    @ObservationIgnored private(set) weak var terminal: LinkTerminalView?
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

    /// Without it the tasks would go on reading for nobody.
    func stop() {
        reading?.cancel()
        filtering?.cancel()
        generation += 1
        onChange = nil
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
        if isStale {
            (results, selection, isStale) = (found, 0, false)
            changed(.new)
        } else if !found.isEmpty {
            results += found
            changed(.longer)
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
        if isCategoryOpen, query.isEmpty, results.isEmpty, let first = PickCategory.allCases.first(where: filled.contains) {
            isCategoryOpen = false
            category = first
            return start()
        }
        isComplete = true
    }

    // MARK: What the user does

    func show(_ category: PickCategory) {
        isCategoryOpen = false
        guard category != self.category else { return }
        self.category = category
        start()
    }

    func showNextCategory() {
        show(PickCategory(rawValue: category.rawValue + 1) ?? .url)
    }

    func move(by offset: Int) {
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
        return (text.start(of: item), item.kind)
    }

    /// All of it, also what is too long for the row.
    var selected: String? {
        guard let text, results.indices.contains(selection) else { return nil }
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
        guard let selected, let terminal, terminal.window != nil else { return false }
        return terminal.pasteWithProtection(text: selected)
    }

    /// What a key does in the overlay. Returns whether it closes.
    func perform(_ action: FocusAction) -> Bool {
        switch action {
        case .overlayDismiss, .pickText: return true
        case .overlayConfirm: return copy()
        case .overlayPickInsert: return insert()
        case .overlayPickCategory: showNextCategory()
        case .overlayMoveDown: move(by: 1)
        case .overlayMoveUp: move(by: -1)
        default: break
        }
        return false
    }
}
