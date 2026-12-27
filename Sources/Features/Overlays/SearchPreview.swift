import AppKit
import Foundation
import Observation

/// What the right column of the global search shows for a hit.
enum SearchPreview: Sendable, Equatable {
    case screen(ScreenExcerpt)
    case chat(ChatExcerpt)
}

struct ScreenExcerpt: Sendable, Equatable {
    var lines: [String]
    /// The number of the first line. Without it the lines have no numbers.
    var firstNumber: Int?
    /// The index of the line with the match. Without one the end is shown.
    var target: Int?
    var match: AxonSnippetParts?

    var targetNumber: Int? {
        guard let firstNumber, let target else { return nil }
        return firstNumber + target
    }
}

struct ChatExcerpt: Sendable, Equatable {
    struct Row: Sendable, Equatable, Identifiable {
        enum Kind: Sendable, Equatable {
            case user
            case assistant
            /// One thing the agent did, with its name.
            case step(String)
            /// Everything between two messages, as one line.
            case folded(Int)
        }

        var id: Int
        var kind: Kind
        /// The lines above and below the one with the match. The view scrolls to that one, as a message can be
        /// higher than the view.
        var lead = ""
        var line: AxonSnippetParts
        var trail = ""
        var isHit = false
    }

    var rows: [Row]
    var hasTarget: Bool { rows.contains(where: \.isHit) }
}

// MARK: - Finding the hit again

extension SearchPreview {
    /// Axon cuts what it returns of a line at this many characters.
    private static let snippetLimit = 240
    private static let lineLimit = 2000
    private static let messagesAround = 6
    private static let messageLimit = 1200
    private static let hitLimit = 3000
    private static let hitLineLimit = 500

    enum Material: Sendable, Equatable {
        case screen([String])
        case chat([AxonChatItem])
    }

    static func make(for hit: AxonSearchHit, from material: Material) -> SearchPreview? {
        switch material {
        case let .screen(lines): screen(lines, for: hit).map(SearchPreview.screen)
        case let .chat(items): chat(items, for: hit).map(SearchPreview.chat)
        }
    }

    /// Only with what the hit itself says.
    static func fallback(for hit: AxonSearchHit) -> SearchPreview {
        let parts = hit.snippetParts
        switch hit.kind {
        case .screen:
            return .screen(ScreenExcerpt(
                lines: hit.before + [hit.snippet] + hit.after,
                firstNumber: hit.lineNumber > hit.before.count ? hit.lineNumber - hit.before.count : nil,
                target: hit.before.count,
                match: parts
            ))
        case .meta:
            return .screen(ScreenExcerpt(lines: [hit.snippet], target: 0, match: parts))
        case .timeline:
            let kind: ChatExcerpt.Row.Kind = switch hit.itemType {
            case "user": .user
            case "assistant", "": .assistant
            default: .step("")
            }
            return .chat(ChatExcerpt(rows: [.init(id: 0, kind: kind, line: parts, isHit: true)]))
        }
    }

    /// Counts lines like Axon does, whose numbers have to fit.
    static func lines(of text: String) -> [String] {
        var lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            singleLine(String(line.last == "\r" ? line.dropLast() : line))
        }
        while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
        return lines
    }

    private static func screen(_ lines: [String], for hit: AxonSearchHit) -> ScreenExcerpt? {
        guard !lines.isEmpty else { return nil }
        let shown = lines.map { $0.utf8.count > lineLimit ? String($0.prefix(lineLimit)) : $0 }
        guard hit.kind == .screen else { return ScreenExcerpt(lines: shown, firstNumber: 1) }
        guard let index = lineIndex(of: hit, in: lines) else { return nil }
        var excerpt = ScreenExcerpt(lines: shown, firstNumber: 1, target: index)
        excerpt.match = matchRange(of: hit, in: lines[index]).map { clip(lines[index], around: $0, limit: lineLimit / 2) }
        return excerpt
    }

    /// The screen may have moved on since the search. Then it is the nearest line that reads the same.
    static func lineIndex(of hit: AxonSearchHit, in lines: [String]) -> Int? {
        let isWholeLine = hit.snippet.unicodeScalars.count < snippetLimit
        let expected = hit.lineNumber - 1
        func fits(_ index: Int) -> Bool {
            guard lines.indices.contains(index) else { return false }
            return isWholeLine ? lines[index] == hit.snippet : matchRange(of: hit, in: lines[index]) != nil
        }
        for distance in 0 ... max(expected, lines.count - expected, 0) {
            // Up first, as output pushes lines up.
            if fits(expected - distance) { return expected - distance }
            if fits(expected + distance) { return expected + distance }
        }
        return nil
    }

    private static func chat(_ items: [AxonChatItem], for hit: AxonSearchHit) -> ChatExcerpt? {
        // Without an item it is the title of the conversation that matched.
        let target = hit.itemId.isEmpty ? nil : items.lastIndex { $0.id == hit.itemId }
        guard !items.isEmpty, hit.itemId.isEmpty || target != nil else { return nil }

        var first = target ?? items.count
        var found = 0
        for index in (0 ..< first).reversed() where items[index].isMessage {
            first = index
            found += 1
            if found == messagesAround { break }
        }
        var last = target ?? items.count - 1
        if let target {
            found = 0
            for index in items.indices.dropFirst(target + 1) where items[index].isMessage {
                last = index
                found += 1
                if found == messagesAround { break }
            }
        }
        guard first <= last else { return nil }

        var rows: [ChatExcerpt.Row] = []
        var folded: [Int] = []
        func fold() {
            guard let id = folded.first else { return }
            let labels = folded.flatMap { items[$0].labels }.prefix(8).joined(separator: " · ")
            rows.append(.init(id: id, kind: .folded(folded.count), line: clip(singleLine(labels), limit: 200)))
            folded = []
        }
        for index in first ... last {
            let item = items[index]
            if index == target {
                fold()
                rows.append(row(of: item, id: index, for: hit))
            } else if item.isMessage {
                fold()
                rows.append(.init(id: index, kind: item.type == "user" ? .user : .assistant, line: clip(item.message, limit: messageLimit)))
            } else if !item.labels.isEmpty {
                folded.append(index)
            }
        }
        fold()
        return rows.isEmpty ? nil : ChatExcerpt(rows: rows)
    }

    private static func row(of item: AxonChatItem, id: Int, for hit: AxonSearchHit) -> ChatExcerpt.Row {
        let kind: (String) -> ChatExcerpt.Row.Kind = { title in
            switch item.type {
            case "user": .user
            case "assistant": .assistant
            default: .step(title)
            }
        }
        for passage in item.passages {
            guard let match = matchRange(of: hit, in: passage.text) else { continue }
            let text = passage.text
            let start = text[..<match.lowerBound].lastIndex(where: \.isNewline).map(text.index(after:)) ?? text.startIndex
            let end = text[match.upperBound...].firstIndex(where: \.isNewline) ?? text.endIndex
            let lead = text[..<start].dropLast()
            let trail = text[end...].dropFirst()
            return .init(
                id: id, kind: kind(passage.title),
                lead: lead.count > hitLimit ? "…" + lead.suffix(hitLimit) : String(lead),
                line: clip(text[start ..< end], around: match, limit: hitLineLimit),
                trail: trail.count > hitLimit ? trail.prefix(hitLimit) + "…" : String(trail),
                isHit: true
            )
        }
        return .init(id: id, kind: kind(""), line: hit.snippetParts, isHit: true)
    }

    // MARK: - Text

    /// As Axon writes a snippet: a space for every control character.
    static func singleLine(_ text: String) -> String {
        func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value) }
        guard text.unicodeScalars.contains(where: isControl) else { return text }
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { out.append(isControl(scalar) ? " " : scalar) }
        return String(out)
    }

    /// Where the match of the hit is in the text that its snippet was cut from.
    static func matchRange(of hit: AxonSearchHit, in text: String) -> Range<String.Index>? {
        let haystack = Data(singleLine(text).utf8)
        let needle = Data(hit.snippet.utf8)
        guard hit.matchStart >= 0, hit.matchStart < hit.matchEnd, hit.matchEnd <= needle.count,
              let found = haystack.range(of: needle)
        else { return nil }
        // In characters, as a control character can have more bytes than the space for it.
        func scalars(_ range: Range<Int>) -> Int { haystack[range].count { $0 & 0xC0 != 0x80 } }
        let view = text.unicodeScalars
        let start = view.index(view.startIndex, offsetBy: scalars(0 ..< found.lowerBound + hit.matchStart))
        let end = view.index(start, offsetBy: scalars(found.lowerBound + hit.matchStart ..< found.lowerBound + hit.matchEnd))
        return start ..< end
    }

    /// At most `limit` characters on each side of the match, or from the start.
    private static func clip(_ text: some StringProtocol, around match: Range<String.Index>? = nil, limit: Int) -> AxonSnippetParts {
        guard let match else {
            let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
            return AxonSnippetParts(prefix: text[..<end] + (end < text.endIndex ? "…" : ""), match: "", suffix: "")
        }
        let start = text.index(match.lowerBound, offsetBy: -limit, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        return AxonSnippetParts(
            prefix: (start > text.startIndex ? "…" : "") + text[start ..< match.lowerBound],
            match: String(text[match].prefix(limit)),
            suffix: text[match.upperBound ..< end] + (end < text.endIndex ? "…" : "")
        )
    }
}

extension AxonSearchHit {
    var snippetParts: AxonSnippetParts {
        AxonSearchHighlighter.splitUTF8ByteRange(in: snippet, matchStart: matchStart, matchEnd: matchEnd)
    }
}

// MARK: - Loading

public struct SearchPreviewLoader: Sendable {
    public var screen: @Sendable (_ paneKey: String) async throws -> String
    public var chat: @Sendable (_ sessionID: String) async throws -> [AxonChatItem]

    public init(
        screen: @escaping @Sendable (_ paneKey: String) async throws -> String,
        chat: @escaping @Sendable (_ sessionID: String) async throws -> [AxonChatItem]
    ) {
        self.screen = screen
        self.chat = chat
    }
}

@MainActor
@Observable
public final class SearchPreviewModel {
    struct Content: Identifiable {
        /// New for every one, so that the view starts at the new match.
        let id: Int
        let hit: AxonSearchHit
        let preview: SearchPreview
    }

    private enum Source: Hashable {
        case pane(String)
        case session(String)

        init?(_ hit: AxonSearchHit) {
            if hit.kind == .timeline {
                guard !hit.sessionId.isEmpty else { return nil }
                self = .session(hit.sessionId)
            } else {
                guard let key = hit.paneKey, !key.isEmpty else { return nil }
                self = .pane(key)
            }
        }
    }

    /// Stays until that of the next hit is there, or `patience` is over.
    private(set) var content: Content?
    private(set) var isSlow = false
    @ObservationIgnored let scroller = SearchPreviewScroller()

    @ObservationIgnored private let loader: SearchPreviewLoader?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var isVisible = true
    @ObservationIgnored private var hit: AxonSearchHit?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var fetch: (source: Source, task: Task<SearchPreview.Material, any Error>)?
    @ObservationIgnored private var cache: [Source: SearchPreview.Material] = [:]

    init(loader: SearchPreviewLoader?, debounce: Duration = .milliseconds(80), patience: Duration = .milliseconds(400)) {
        self.loader = loader
        self.debounce = debounce
        self.patience = patience
    }

    func select(_ hit: AxonSearchHit?) {
        if let hit, hit == self.hit { return }
        self.hit = hit
        load()
    }

    /// Nothing is loaded for a column that is not there.
    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        load()
    }

    /// There are new results, and what was loaded for the old ones may be out of date.
    func reset() {
        stop()
        cache = [:]
        hit = nil
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        dropFetch()
        isSlow = false
    }

    private func dropFetch() {
        fetch?.task.cancel()
        fetch = nil
    }

    private func load() {
        generation += 1
        task?.cancel()
        task = nil
        isSlow = false
        guard isVisible, let hit else {
            dropFetch()
            content = nil
            return
        }
        let source = Source(hit)
        if fetch?.source != source { dropFetch() }
        let generation = generation
        task = Task { [weak self] in await self?.load(hit, from: source, generation: generation) }
    }

    private func load(_ hit: AxonSearchHit, from source: Source?, generation: Int) async {
        let timer = Task { [weak self, patience] in
            guard (try? await Task.sleep(for: patience)) != nil, let self, self.generation == generation else { return }
            isSlow = true
            if content?.hit != hit { show(.fallback(for: hit), for: hit) }
        }
        defer { timer.cancel() }

        var preview: SearchPreview?
        if let source, let material = await material(of: source, generation: generation) {
            preview = await Task.detached(priority: .userInitiated) { SearchPreview.make(for: hit, from: material) }.value
        }
        guard self.generation == generation else { return }
        isSlow = false
        let next = preview ?? .fallback(for: hit)
        if content?.hit != hit || content?.preview != next { show(next, for: hit) }
    }

    private func material(of source: Source, generation: Int) async -> SearchPreview.Material? {
        if let known = cache[source] { return known }
        guard let loader else { return nil }
        if fetch == nil {
            try? await Task.sleep(for: debounce)
            guard self.generation == generation else { return nil }
            fetch = (source, Task.detached(priority: .userInitiated) {
                switch source {
                case let .pane(key): .screen(SearchPreview.lines(of: try await loader.screen(key)))
                case let .session(id): .chat(try await loader.chat(id))
                }
            })
        }
        guard let fetch else { return nil }
        let material = try? await fetch.task.value
        // A later selection of the same source waits for the same request, and takes it from here.
        guard self.generation == generation else { return nil }
        self.fetch = nil
        cache[source] = material
        return material
    }

    private func show(_ preview: SearchPreview, for hit: AxonSearchHit) {
        content = Content(id: (content?.id ?? 0) + 1, hit: hit, preview: preview)
    }
}

/// Moves the right column by half its height. SwiftUI can only scroll to a view, and a message can be higher than that.
@MainActor
final class SearchPreviewScroller {
    weak var scrollView: NSScrollView?

    func moveHalfPage(_ direction: Int) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y += CGFloat(document.isFlipped ? direction : -direction) * bounds.height / 2
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }
}
