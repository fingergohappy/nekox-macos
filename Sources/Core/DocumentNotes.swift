import CryptoKit
import Foundation
import Observation

/// What the user wrote about a part of a document.
public struct DocumentNote: Codable, Equatable, Identifiable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Only here so far.
        case draft
        /// On its way. Until there is an answer it may have arrived or not.
        case pending
        case sent
        /// Its text has changed since it was sent.
        case done
    }

    /// What finds the text again, as in align.js.
    public struct Anchor: Codable, Equatable, Sendable {
        public var quote: String
        /// The paragraphs it is in.
        public var units: [String]
        public var offset: Int
        public var length: Int
        public var before: String
        public var after: String
        public var place: Int
    }

    public var id: String
    public var text: String
    public var phase: Phase
    public var anchor: Anchor
    /// What became of its text, once that is known.
    public var now: Anchor?
    /// Its text is not in the document any more, and nothing took its place.
    public var isLost = false
    /// From the start of the document, for the order.
    public var place: Int
    /// From 1.
    public var line: Int?
    public var endLine: Int?
    /// Whether the document shows what is new. Only until the next notes are sent.
    public var showsChange = true

    public init(id: String = UUID().uuidString, text: String, phase: Phase = .draft, anchor: Anchor, line: Int? = nil, endLine: Int? = nil) {
        self.id = id
        self.text = text
        self.phase = phase
        self.anchor = anchor
        place = anchor.place
        self.line = line
        self.endLine = endLine
    }
}

/// Notes that go out as one message. It is kept from before the first attempt until there is an answer, and every attempt has
/// the same ID and the same text for the same conversation, so that the agent gets it once.
public struct DocumentNotesBatch: Codable, Equatable, Sendable {
    public var id: String
    public var paneKey: String
    public var sessionID: String
    public var notes: [String]
    public var text: String
}

public enum DocumentNotesError: Error, Equatable {
    /// It has not arrived, and will not.
    case refused(String)
    /// Nobody knows. The same message can be sent again.
    case unclear(String)
    case noAgent
    case notStored

    @MainActor public var message: String {
        switch self {
        case let .refused(text): text
        case let .unclear(text): L10n.s("未确认送达：", "Not confirmed: ") + text
        case .noAgent: L10n.s("这个窗口里没有 agent", "No agent in this window")
        case .notStored: L10n.s("批注无法存储", "The notes could not be saved")
        }
    }
}

/// One file for each document with notes, which only the user can read. Nothing of it gets into the document.
public final class DocumentNotesStore: @unchecked Sendable {
    public struct Content: Codable, Equatable, Sendable {
        public var notes: [DocumentNote] = []
        public var batch: DocumentNotesBatch?
        /// The agent that the user has chosen.
        public var paneKey: String?

        public init() {}
    }

    private let folder: URL
    /// In the order of the calls.
    private let queue = DispatchQueue(label: "nekox.document-notes", qos: .utility)

    public init(folder: URL = URL.applicationSupportDirectory.appending(path: "Nekox/Notes", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    private func file(for location: DocumentLocation) -> URL {
        let name = switch location {
        case let .file(hostID, path): "\(hostID):\(path)"
        case let .copy(url, _): "copy:\(url)"
        }
        return folder.appending(path: SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    public func content(of location: DocumentLocation) -> Content {
        let file = file(for: location)
        return queue.sync {
            guard let data = try? Data(contentsOf: file) else { return Content() }
            if let content = try? JSONDecoder().decode(Content.self, from: data) { return content }
            // Not to be replaced by the next note.
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970))"))
            return Content()
        }
    }

    public func keep(_ content: Content, of location: DocumentLocation) {
        let file = file(for: location)
        queue.async { [self] in try? write(content, to: file) }
    }

    /// Returns once it is on the disk.
    public func keepNow(_ content: Content, of location: DocumentLocation) throws {
        let file = file(for: location)
        try queue.sync { try write(content, to: file) }
    }

    private func write(_ content: Content, to file: URL) throws {
        let manager = FileManager.default
        if content == Content() {
            if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
            return
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let next = folder.appending(path: UUID().uuidString + ".tmp")
        guard try manager.createFile(atPath: next.path, contents: JSONEncoder().encode(content), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(next.path, file.path) != 0 {
            try? manager.removeItem(at: next)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Waits for what is still to be written.
    public func finish() { queue.sync {} }
}

/// The notes of one document.
@MainActor
@Observable
public final class DocumentNotes {
    public let location: DocumentLocation
    @ObservationIgnored private let store: DocumentNotesStore
    private var content: DocumentNotesStore.Content
    /// In the order of the document.
    public private(set) var open: [DocumentNote] = []
    public private(set) var done: [DocumentNote] = []
    public var currentID: String?
    public var isSending = false
    public var problem: DocumentNotesError?

    public init(location: DocumentLocation, store: DocumentNotesStore) {
        self.location = location
        self.store = store
        content = store.content(of: location)
        // The app ended before the answer came.
        if content.batch != nil { problem = .unclear(L10n.s("上次发送没有完成", "the last attempt did not finish")) }
        sort()
    }

    public var all: [DocumentNote] { content.notes }
    public var batch: DocumentNotesBatch? { content.batch }
    public var drafts: [DocumentNote] { open.filter { $0.phase == .draft } }
    /// What the next message has in it.
    public var sendCount: Int { batch?.notes.count ?? open.count { $0.phase == .draft } }
    public var isEmpty: Bool { content.notes.isEmpty }
    public var current: DocumentNote? { currentID.flatMap(note) }
    public var chosenPane: String? {
        get { content.paneKey }
        set {
            content.paneKey = newValue
            store.keep(content, of: location)
        }
    }

    public func note(_ id: String) -> DocumentNote? { content.notes.first { $0.id == id } }

    private func sort() {
        open = content.notes.filter { $0.phase != .done }.sorted { $0.place < $1.place }
        done = content.notes.filter { $0.phase == .done }.sorted { $0.place < $1.place }
        if let currentID, note(currentID) == nil { self.currentID = nil }
    }

    private func changed() {
        sort()
        store.keep(content, of: location)
    }

    public func put(_ note: DocumentNote) {
        if let index = content.notes.firstIndex(where: { $0.id == note.id }) { content.notes[index] = note } else { content.notes.append(note) }
        changed()
    }

    /// Not one that is on its way.
    @discardableResult
    public func remove(_ id: String) -> Bool {
        guard let note = note(id), note.phase != .pending else { return false }
        let list = note.phase == .done ? done : open
        let index = list.firstIndex { $0.id == id } ?? 0
        content.notes.removeAll { $0.id == id }
        if currentID == id { currentID = list.indices.contains(index + 1) ? list[index + 1].id : index > 0 ? list[index - 1].id : nil }
        changed()
        return true
    }

    /// The one after the current one or before it, around the end.
    public func next(_ offset: Int) -> String? {
        let ids = (open + done).map(\.id)
        guard let currentID, let index = ids.firstIndex(of: currentID) else { return nil }
        return ids[(index + offset + ids.count) % ids.count]
    }

    // MARK: Places

    /// What align.js found.
    struct Place: Decodable {
        var id: String
        var was: DocumentNote.Phase
        var phase: DocumentNote.Phase
        var isLost: Bool
        var anchor: DocumentNote.Anchor
        var now: DocumentNote.Anchor?
        var from: Int?
        var line, endLine: Int?
    }

    func take(_ places: [Place]) {
        let byID = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var notes = content.notes
        for index in notes.indices {
            // It can have been sent or edited since.
            guard let place = byID[notes[index].id], place.was == notes[index].phase else { continue }
            notes[index].phase = place.phase
            notes[index].isLost = place.isLost
            notes[index].anchor = place.anchor
            notes[index].now = place.now
            if let from = place.from {
                notes[index].place = from
                notes[index].line = place.line
                notes[index].endLine = place.endLine
            }
        }
        guard notes != content.notes else { return }
        content.notes = notes
        changed()
    }

    // MARK: Sending

    /// Before the first attempt, and on the disk before anything goes out.
    func begin(_ batch: DocumentNotesBatch) throws(DocumentNotesError) {
        let before = content
        content.batch = batch
        setPhase(.pending, of: batch.notes)
        do { try store.keepNow(content, of: location) } catch {
            content = before
            sort()
            throw .notStored
        }
        sort()
    }

    func finishBatch(arrived: Bool) {
        guard let batch else { return }
        content.batch = nil
        if arrived {
            for index in content.notes.indices where content.notes[index].phase == .done { content.notes[index].showsChange = false }
        }
        setPhase(arrived ? .sent : .draft, of: batch.notes)
        changed()
    }

    private func setPhase(_ phase: DocumentNote.Phase, of ids: [String]) {
        let ids = Set(ids)
        for index in content.notes.indices where ids.contains(content.notes[index].id) { content.notes[index].phase = phase }
    }

    /// All that the agent needs, without a look at the window.
    static func message(for notes: [DocumentNote], in location: DocumentLocation) -> String {
        let name = switch location {
        case let .file(hostID, path): "\(hostID):\(path)"
        case let .copy(_, name): name
        }
        let count = notes.count
        let head = L10n.s(
            "我在 \(name) 里写了 \(count) 条批注，请逐条处理，直接改这个文件。行号是发送时的，以引用的原文为准。",
            "I wrote \(count) \(count == 1 ? "note" : "notes") on \(name). Please go through \(count == 1 ? "it" : "them") and change the file itself. The line numbers are from when this was sent; the quoted text is what counts."
        )
        let parts = notes.enumerated().map { index, note in
            let quote = shortened(note.anchor.quote).split(separator: "\n", omittingEmptySubsequences: true).map { "> \($0)" }.joined(separator: "\n")
            return "\(index + 1). \(lines(of: note))\n\(quote)\n\n\(note.text)"
        }
        // The terminal of the agent takes no control characters.
        return ([head] + parts).joined(separator: "\n\n").filter { $0 == "\n" || $0 == "\t" || !$0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
    }

    private static func lines(of note: DocumentNote) -> String {
        guard let line = note.line else { return L10n.s("原文已不在文件里", "The text is not in the file any more") }
        let lines = if let end = note.endLine, end > line { L10n.s("第 \(line)–\(end) 行", "Lines \(line)–\(end)") } else { L10n.s("第 \(line) 行", "Line \(line)") }
        return note.isLost ? L10n.s("原\(lines)，原文已不在文件里", "\(lines) before, the text is not in the file any more") : lines
    }

    /// The lines say where the rest is.
    private static func shortened(_ quote: String) -> String {
        quote.count <= 1200 ? quote : "\(quote.prefix(800))\n…\n\(quote.suffix(300))"
    }
}

/// An agent that notes can go to.
public struct DocumentAgent: Equatable, Identifiable, Sendable {
    /// The key of its pane.
    public var id: String
    public var name: String
    public var hostID: String
    public var icon: SidebarIconKind

    public init(id: String, name: String, hostID: String, icon: SidebarIconKind) {
        self.id = id
        self.name = name
        self.hostID = hostID
        self.icon = icon
    }
}

/// How the notes get to the agents.
@MainActor
public struct DocumentAgents {
    public var all: () -> [DocumentAgent] = { [] }
    /// The panes whose agents have sent this document.
    public var senders: (DocumentLocation) -> Set<String> = { _ in [] }
    /// The conversation in the pane.
    public var session: (_ paneKey: String) async throws(DocumentNotesError) -> String = { _ throws(DocumentNotesError) in throw .noAgent }
    /// Returns whether the agent has it already. Otherwise it gets it when it can.
    public var send: (_ sessionID: String, _ text: String, _ messageID: String) async throws(DocumentNotesError) -> Bool = { _, _, _ throws(DocumentNotesError) in throw .noAgent }

    public init() {}
}
