import AppKit
import SwiftUI

/// The note that is being written, as the page has it.
struct DocumentNoteWriting: Decodable, Equatable {
    /// The one that is changed, or nil for a new one.
    var note: String?
    var text: String
    var anchor: DocumentNote.Anchor?
    var line, endLine: Int?
}

/// What notes.js tells the app.
enum DocumentNoteMessage {
    case placed([DocumentNotes.Place])
    case select(String)
    case writing(DocumentNoteWriting)
    /// The same, and the user is done.
    case written(DocumentNoteWriting)
    case stopped

    init?(_ body: [String: Any]) {
        func decode<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
            (body[name] as? String).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
        }
        if let id = body["select"] as? String {
            self = .select(id)
        } else if body["stopped"] != nil {
            self = .stopped
        } else if let places = decode([DocumentNotes.Place].self, "placed") {
            self = .placed(places)
        } else if let writing = decode(DocumentNoteWriting.self, "writing") {
            self = .writing(writing)
        } else if let writing = decode(DocumentNoteWriting.self, "written") {
            self = .written(writing)
        } else {
            return nil
        }
    }
}

/// The parts of the window that come with the first note.
struct DocumentNoteViews {
    static let listWidth: CGFloat = 280
    /// A narrower window has no room for the list.
    static let leastWindow: CGFloat = 640
    static let footerHeight: CGFloat = 40

    let list: NSView
    let width: NSLayoutConstraint
    let footerHeight: NSLayoutConstraint
}

extension DocumentWindowModel {
    /// The one the user has chosen, or the one that has sent the document. Nil if that is not clear: then the user has to say it.
    func agent(for tab: DocumentTab) -> DocumentAgent? {
        let all = agents.all()
        if let batch = tab.notes?.batch, let agent = all.first(where: { $0.id == batch.paneKey }) { return agent }
        if let chosen = tab.notes?.chosenPane, let agent = all.first(where: { $0.id == chosen }) { return agent }
        let senders = tab.names.union([tab.location]).reduce(into: Set<String>()) { $0.formUnion(agents.senders($1)) }
        let found = all.filter { senders.contains($0.id) }
        return found.count == 1 ? found[0] : nil
    }
}

/// The notes on a document: writing them, going through them, and sending them to the agent.
extension DocumentWindowController {
    // MARK: The page

    /// Gives the page the notes, unless it has them.
    func openNotes(of tab: DocumentTab) async {
        guard tab.hasContent, model.tabs.contains(where: { $0.id == tab.id }) else { return }
        if tab.notes?.location != tab.location {
            let key = String(describing: tab.location) as NSString
            let notes = openNotes.object(forKey: key) ?? DocumentNotes(location: tab.location, store: notesStore)
            openNotes.setObject(notes, forKey: key)
            tab.notes = notes
            tab.notesPage = nil
        }
        if tab.notesPage !== page {
            tab.notesPage = page
            if tab.notes?.isEmpty == false { await place(tab) }
            if let id = tab.notes?.currentID, tab.id == model.selectedID { page?.send("nekox.notes.select(id, false)", ["id": id]) }
        }
        updateNoteViews()
    }

    /// Gives the page the notes as they are now, and takes where they are.
    func place(_ tab: DocumentTab) async {
        guard let notes = tab.notes, let page, let data = try? JSONEncoder().encode(notes.all.map(PageNote.init)) else { return }
        let result = try? await page.call("return nekox.notes.set(id, JSON.parse(notes))", ["id": tab.id, "notes": String(decoding: data, as: UTF8.self)])
        guard !tab.isEditing, let text = result as? String, let places = try? JSONDecoder().decode([DocumentNotes.Place].self, from: Data(text.utf8)) else { return }
        notes.take(places)
    }

    /// What the page needs of a note.
    private struct PageNote: Encodable {
        let id: String
        let phase: DocumentNote.Phase
        let anchor: DocumentNote.Anchor
        let now: DocumentNote.Anchor?
        let showsChange: Bool

        init(_ note: DocumentNote) {
            id = note.id
            phase = note.phase
            anchor = note.anchor
            now = note.now
            showsChange = note.showsChange
        }
    }

    func updateNoteViews() {
        guard let window, let noteViews else { return }
        let hasNotes = model.selected?.notes?.isEmpty == false
        let width = hasNotes && model.showsNotes && window.frame.width >= DocumentNoteViews.leastWindow ? DocumentNoteViews.listWidth : 0
        if noteViews.width.constant != width { noteViews.width.constant = width }
        noteViews.list.isHidden = width == 0
        let height = hasNotes ? DocumentNoteViews.footerHeight : Self.footerHeight
        if noteViews.footerHeight.constant != height { noteViews.footerHeight.constant = height }
    }

    func toggleNotes() {
        model.showsNotes.toggle()
        updateNoteViews()
        focusPage()
    }

    func take(_ message: DocumentNoteMessage, in tab: DocumentTab) {
        switch message {
        case let .placed(places):
            if !tab.isEditing { tab.notes?.take(places) }
        case let .select(id):
            if tab.id == model.selectedID { selectNote(id, moves: false) }
        case let .writing(writing):
            if model.writing != nil, tab.id == model.selectedID { model.writing = writing }
        case let .written(writing):
            // Not if the window has taken it already.
            guard model.writing != nil else { return }
            model.writing = nil
            keep(writing, in: tab)
        case .stopped:
            model.writing = nil
        }
    }

    // MARK: Writing

    private var tabForNotes: DocumentTab? {
        guard let tab = model.selected, tab.hasContent, !tab.isEditing, tab.notes != nil else { return nil }
        return tab
    }

    func writeNote() {
        guard tabForNotes != nil, model.writing == nil else { return }
        startWriting("return nekox.notes.write()")
    }

    func editNote() {
        guard let note = tabForNotes?.notes?.current, model.writing == nil else { return }
        guard note.phase != .pending else { return NSSound.beep() }
        startWriting("return nekox.notes.edit(note, text)", ["note": note.id, "text": note.text])
    }

    private func startWriting(_ script: String, _ arguments: [String: Any] = [:]) {
        guard heldKeys == nil, let tab = model.selected else { return }
        focusPage()
        heldKeys = []
        Task {
            let result = try? await page?.call(script, arguments) as? String
            if let result, tab.id == model.selectedID { model.writing = try? JSONDecoder().decode(DocumentNoteWriting.self, from: Data(result.utf8)) }
            if result != nil, model.writing == nil { page?.send("nekox.notes.stop()") }
            let held = heldKeys ?? []
            heldKeys = nil
            held.forEach { window?.sendEvent($0) }
        }
    }

    /// Before the document goes away. What is written so far is a note.
    func finishWriting() {
        guard let writing = model.writing else { return }
        model.writing = nil
        page?.send("nekox.notes.stop()")
        if let tab = model.selected { keep(writing, in: tab) }
    }

    /// Before the window or the app closes.
    func finishNotes() {
        finishWriting()
        notesStore.finish()
    }

    private func keep(_ writing: DocumentNoteWriting, in tab: DocumentTab) {
        let text = writing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let notes = tab.notes else { return }
        if let id = writing.note {
            guard var note = notes.note(id), note.phase != .pending, note.text != text else { return }
            note.text = text
            // The agent does not know the new words.
            note.phase = .draft
            note.anchor = writing.anchor ?? note.now ?? note.anchor
            note.now = nil
            note.showsChange = true
            note.line = writing.line ?? note.line
            note.endLine = writing.endLine ?? note.endLine
            note.place = writing.anchor?.place ?? note.place
            notes.put(note)
        } else if let anchor = writing.anchor {
            let note = DocumentNote(text: text, anchor: anchor, line: writing.line, endLine: writing.endLine)
            notes.put(note)
            notes.currentID = note.id
            page?.send("nekox.notes.select(id, false)", ["id": note.id])
        }
        updateNoteViews()
        Task { await place(tab) }
    }

    // MARK: Going through them

    func selectNote(_ id: String?, moves: Bool = true) {
        guard let notes = tabForNotes?.notes else { return }
        notes.currentID = id
        page?.send("nekox.notes.select(id, moves)", ["id": id ?? NSNull(), "moves": moves])
    }

    func stepNote(_ offset: Int) {
        guard let tab = tabForNotes, let notes = tab.notes, !notes.isEmpty else { return }
        if let next = notes.next(offset) { return selectNote(next) }
        Task {
            let near = try? await page?.call("return nekox.notes.nearest(offset)", ["offset": offset]) as? String
            guard tab.id == model.selectedID, notes.currentID == nil else { return }
            selectNote(near.flatMap(notes.note)?.id ?? (notes.open + notes.done).first?.id)
        }
    }

    func deleteNote() {
        guard let tab = tabForNotes, let notes = tab.notes, let id = notes.currentID else { return }
        guard notes.remove(id) else { return NSSound.beep() }
        updateNoteViews()
        Task {
            await place(tab)
            if tab.id == model.selectedID { selectNote(notes.currentID) }
        }
    }

    // MARK: Sending

    func chooseAgent() {
        guard let tab = model.selected, tab.notes?.isEmpty == false else { return }
        askForAgent(model.agents.all())
    }

    func choose(_ agent: DocumentAgent) {
        guard let notes = model.selected?.notes, notes.batch == nil else { return }
        notes.chosenPane = agent.id
        notes.problem = nil
    }

    /// The user gives up on a message that nobody has confirmed.
    func dropBatch() {
        guard let tab = model.selected, let notes = tab.notes, !notes.isSending, notes.batch != nil else { return }
        notes.finishBatch(arrived: false)
        notes.problem = nil
        Task { await place(tab) }
    }

    func sendNotes() {
        guard let tab = model.selected, !tab.isEditing, let notes = tab.notes, !notes.isSending, notes.sendCount > 0 else { return }
        // The one that is written now belongs to it.
        finishWriting()
        let agent = model.agent(for: tab)
        guard notes.batch != nil || agent != nil else { return chooseAgent() }
        notes.isSending = true
        notes.problem = nil
        Task {
            do throws(DocumentNotesError) {
                let isThere = try await send(notes, of: tab, to: agent)
                show(isThere ? L10n.s("已发送", "Sent") : L10n.s("已排队，agent 空闲后送达", "Queued until the agent is free"))
            } catch {
                notes.problem = error
            }
            notes.isSending = false
            await place(tab)
        }
    }

    private func send(_ notes: DocumentNotes, of tab: DocumentTab, to agent: DocumentAgent?) async throws(DocumentNotesError) -> Bool {
        let isRetry = notes.batch != nil
        if !isRetry {
            guard let agent else { throw .noAgent }
            // What the agent changes from here on is its answer. What it has changed before is not.
            await loadLatest(tab)
            await place(tab)
            let session = try await agents.session(agent.id)
            let drafts = notes.drafts
            guard !drafts.isEmpty else { throw .refused(L10n.s("没有要发送的批注", "There is nothing to send")) }
            try notes.begin(DocumentNotesBatch(
                id: UUID().uuidString.lowercased(), paneKey: agent.id, sessionID: session,
                notes: drafts.map(\.id), text: DocumentNotes.message(for: drafts, in: notes.location)
            ))
            await place(tab)
        }
        guard let batch = notes.batch else { throw .noAgent }
        do throws(DocumentNotesError) {
            let isThere = try await agents.send(batch.sessionID, batch.text, batch.id)
            notes.finishBatch(arrived: true)
            return isThere
        } catch {
            guard case let .refused(text) = error else { throw error }
            // A no to this attempt says nothing about the one before. Only the user can give that up.
            if isRetry { throw .unclear(text) }
            notes.finishBatch(arrived: false)
            throw error
        }
    }

    private func loadLatest(_ tab: DocumentTab) async {
        let end = Date.now + 5
        while tab.load != nil, Date.now < end { try? await Task.sleep(for: .milliseconds(50)) }
        await refresh(tab)
    }

    private func show(_ text: String) {
        model.notice = text
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.model.notice = nil }
        }
    }

    func showAgentMenu(_ agents: [DocumentAgent]) {
        guard let window, let view = window.contentView, let tab = model.selected else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = model.agent(for: tab)
        if tab.notes?.batch != nil {
            menu.addItem(DocumentMenuItem(L10n.s("放弃重试", "Stop Trying")) { [weak self] in self?.dropBatch() })
        } else {
            for host in Set(agents.map(\.hostID)).sorted() {
                menu.addItem(.sectionHeader(title: host))
                for agent in agents where agent.hostID == host {
                    let item = DocumentMenuItem(agent.name) { [weak self] in self?.choose(agent) }
                    item.state = agent == current ? .on : .off
                    if let image = ProviderIconAssets.image(for: agent.icon)?.copy() as? NSImage {
                        image.size = NSSize(width: 14, height: 14)
                        item.image = image
                    }
                    menu.addItem(item)
                }
            }
            if agents.isEmpty {
                let item = NSMenuItem(title: L10n.s("没有 agent", "No agents"), action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.maxX - 300, y: DocumentNoteViews.footerHeight + menu.size.height + 4), in: view)
        focusPage()
    }
}

private final class DocumentMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable) required init(coder _: NSCoder) { fatalError() }

    @objc private func choose() { run() }
}
