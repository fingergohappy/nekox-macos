import AppKit
import SwiftUI

/// The note that is being written, as the page has it.
struct DocumentNoteWriting: Decodable, Equatable {
    /// Another one each time the field opens.
    var id: String
    /// Where it was opened. Not from the page.
    var tab: String?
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
    /// The writing with this ID.
    case stopped(String)

    init?(_ body: [String: Any]) {
        func decode<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
            (body[name] as? String).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
        }
        if let id = body["select"] as? String {
            self = .select(id)
        } else if let id = body["stopped"] as? String {
            self = .stopped(id)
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
    /// Whether the list is there when there are notes.
    var hasRoom = true
    let width: NSLayoutConstraint
    let footerHeight: NSLayoutConstraint
}

extension DocumentWindowModel {
    /// The one the user has chosen, or the one that has sent the document. Nil if that is not clear: then the user has to say it.
    func agent(for tab: DocumentTab) -> DocumentAgent? {
        let all = agents.all()
        // That message goes nowhere else, even if its pane is closed.
        if let batch = tab.notes?.batch {
            return all.first { $0.id == batch.paneKey } ?? batch.agent
                ?? DocumentAgent(id: batch.paneKey, name: batch.paneKey, hostID: String(batch.paneKey.prefix { $0 != ":" }), icon: .shell)
        }
        if let chosen = tab.notes?.chosenPane, let agent = all.first(where: { $0.id == chosen }) { return agent }
        // One that has not been asked may have sent it as well.
        guard unasked(all).isEmpty else { return nil }
        let senders = tab.allNames.reduce(into: Set<String>()) { $0.formUnion(agents.senders($1)) }
        let found = all.filter { senders.contains($0.id) }
        return found.count == 1 ? found[0] : nil
    }

    private func unasked(_ all: [DocumentAgent]) -> Set<String> { Set(all.map(\.id)).subtracting(agents.asked()) }

    /// Only for a document with notes to send, and only as long as nobody has said who gets them.
    func askForSenders(of tab: DocumentTab) {
        guard let notes = tab.notes, notes.batch == nil, !notes.drafts.isEmpty else { return }
        let all = agents.all()
        guard !all.contains(where: { $0.id == notes.chosenPane }) else { return }
        let missing = unasked(all)
        if !missing.isEmpty { agents.ask(missing) }
    }
}

/// The notes on a document: writing them, going through them, and sending them to the agent.
extension DocumentWindowController {
    // MARK: The page

    /// Gives the page the notes, unless it has them.
    func openNotes(of tab: DocumentTab) async {
        guard tab.hasContent, model.tabs.contains(where: { $0.id == tab.id }) else { return }
        // By the name that the server has for it, so that there is one set of notes whatever the user calls the file.
        let location = tab.canonical ?? tab.location
        if tab.notes?.location != location {
            let key = String(describing: location) as NSString
            let notes = openNotes.object(forKey: key) ?? DocumentNotes(location: location, store: notesStore)
            openNotes.setObject(notes, forKey: key)
            tab.notes = notes
            tab.notesPage = nil
            tab.searchedNames = []
        }
        guard let notes = tab.notes else { return }
        notes.saveAgain()
        if case let .file(host, _) = location {
            for name in tab.allNames.subtracting(tab.searchedNames) {
                // The copy that an agent has sent is a document of its own.
                if case .file(host, _) = name, !notes.takeOver(from: name) { continue }
                tab.searchedNames.insert(name)
            }
        }
        if tab.notesPage !== page || tab.notesRevision != notes.revision {
            let isNew = tab.notesPage !== page
            tab.notesPage = page
            await place(tab)
            if isNew, let id = notes.currentID, tab.id == model.selectedID { page?.send("nekox.notes.select(id, false)", ["id": id]) }
        }
        updateNoteViews()
        model.askForSenders(of: tab)
    }

    /// Gives the page the notes as they are now, and takes where they are. Returns whether that worked.
    @discardableResult
    func place(_ tab: DocumentTab) async -> Bool {
        guard let notes = tab.notes, let page, let data = try? JSONEncoder().encode(notes.all.map(PageNote.init)) else { return false }
        tab.notesRevision = notes.revision
        let result = try? await page.call("return nekox.notes.set(id, JSON.parse(notes))", ["id": tab.id, "notes": String(decoding: data, as: UTF8.self)])
        guard !tab.isEditing, let text = result as? String, let places = try? JSONDecoder().decode([DocumentNotes.Place].self, from: Data(text.utf8)) else { return false }
        notes.take(places)
        return true
    }

    /// What the page needs of a note.
    private struct PageNote: Encodable {
        let id: String
        let phase: DocumentNote.Phase
        let isLost: Bool
        let anchor: DocumentNote.Anchor
        let now: DocumentNote.Anchor?
        let showsChange: Bool

        init(_ note: DocumentNote) {
            id = note.id
            phase = note.phase
            isLost = note.isLost
            anchor = note.anchor
            now = note.now
            showsChange = note.showsChange
        }
    }

    func updateNoteViews() {
        guard let window, let noteViews else { return }
        let hasNotes = model.selected?.notes?.isEmpty == false
        let hasRoom = model.showsNotes && window.frame.width >= DocumentNoteViews.leastWindow
        if noteViews.hasRoom, !hasRoom { selectNone() }
        self.noteViews?.hasRoom = hasRoom
        let width = hasNotes && hasRoom ? DocumentNoteViews.listWidth : 0
        if noteViews.width.constant != width { noteViews.width.constant = width }
        noteViews.list.isHidden = width == 0
        let height = hasNotes || model.selected?.notes?.problem != nil ? DocumentNoteViews.footerHeight : Self.footerHeight
        if noteViews.footerHeight.constant != height { noteViews.footerHeight.constant = height }
    }

    func toggleNotes() {
        model.showsNotes.toggle()
        updateNoteViews()
        // Also in a narrow window, where the list was not there before.
        if noteViews?.hasRoom == false { selectNone() }
        focusPage()
    }

    /// Nobody sees which note the keys would be for, so they are for the document again.
    private func selectNone() {
        for tab in model.tabs { tab.notes?.currentID = nil }
        page?.send("nekox.notes.select(null, false)")
    }

    /// The tab is nil if it is closed by now.
    func take(_ message: DocumentNoteMessage, in tab: DocumentTab?) {
        switch message {
        case let .placed(places):
            if let tab, !tab.isEditing { tab.notes?.take(places) }
        case let .select(id):
            if let tab, tab.id == model.selectedID { selectNote(id, moves: false) }
        case let .writing(writing):
            guard var known = model.writing, known.id == writing.id else { return }
            known = writing
            known.tab = tab?.id
            model.writing = known
        case let .written(writing):
            if model.writing?.id == writing.id {
                model.writing = nil
                if let tab { keep(writing, in: tab) }
            } else if let finished, finished.id == writing.id {
                // The window has taken it already, but this has all of it.
                self.finished = nil
                var writing = writing
                writing.note = finished.note ?? writing.note
                keep(writing, in: finished.tab)
            }
        case let .stopped(id):
            if model.writing?.id == id { model.writing = nil }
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
            if let result, tab.id == model.selectedID {
                model.writing = try? JSONDecoder().decode(DocumentNoteWriting.self, from: Data(result.utf8))
                model.writing?.tab = tab.id
            }
            if result != nil, model.writing == nil { page?.send("nekox.notes.stop()") }
            let held = heldKeys ?? []
            heldKeys = nil
            for event in held {
                // They were meant for the field. If there is none, or not any more, they must not become commands.
                guard model.writing != nil || event.modifierFlags.contains(.command) else { continue }
                if !handle(event) { window?.deliver(event) }
            }
        }
    }

    /// Before the document goes away. What is written so far is a note.
    func finishWriting() {
        guard let writing = model.writing else { return }
        model.writing = nil
        page?.send("nekox.notes.finish(id)", ["id": writing.id])
        guard let tab = model.tabs.first(where: { $0.id == writing.tab }) else { return }
        finished = (writing.id, tab, keep(writing, in: tab))
    }

    /// Before the window or the app closes.
    func finishNotes() {
        finishWriting()
        notesStore.finish()
    }

    /// Returns the ID of the note.
    @discardableResult
    private func keep(_ writing: DocumentNoteWriting, in tab: DocumentTab) -> String? {
        let text = writing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let notes = tab.notes else { return writing.note }
        var id = writing.note
        if let id {
            guard var note = notes.note(id), note.phase != .pending, note.text != text else { return id }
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
            id = note.id
            if tab.id == model.selectedID { page?.send("nekox.notes.select(id, false)", ["id": note.id]) }
        }
        updateNoteViews()
        Task {
            await place(tab)
            model.askForSenders(of: tab)
        }
        return id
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
        // Its field goes with it.
        if model.writing?.note == id {
            model.writing = nil
            page?.send("nekox.notes.stop()")
        }
        updateNoteViews()
        Task {
            await place(tab)
            if tab.id == model.selectedID { selectNote(notes.currentID) }
        }
    }

    /// Brings back the one that was deleted last, since the document was opened.
    func restoreNote() {
        guard let tab = tabForNotes, let notes = tab.notes, model.writing == nil else { return }
        guard notes.restore() else { return NSSound.beep() }
        updateNoteViews()
        Task {
            await place(tab)
            if tab.id == model.selectedID { selectNote(notes.currentID) }
        }
    }

    // MARK: Sending

    func chooseAgent() {
        guard let tab = model.selected, let notes = tab.notes, !notes.isEmpty, !notes.isSending else { return }
        askForAgent(model.agents.all())
    }

    func choose(_ agent: DocumentAgent) {
        guard let notes = model.selected?.notes, notes.batch == nil, !notes.isSending else { return }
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
        guard let agent else { return chooseAgent() }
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

    private func send(_ notes: DocumentNotes, of tab: DocumentTab, to agent: DocumentAgent) async throws(DocumentNotesError) -> Bool {
        let isRetry = notes.batch != nil
        if !isRetry {
            let session = try await agents.session(agent.id)
            // What the agent changes from here on is its answer. What it has changed before is not.
            try await loadLatest(tab)
            let drafts = notes.drafts
            guard !drafts.isEmpty || notes.batch != nil else { throw .refused(L10n.s("没有要发送的批注", "There is nothing to send")) }
            try notes.begin(DocumentNotesBatch(
                id: UUID().uuidString.lowercased(), paneKey: agent.id, sessionID: session,
                notes: drafts.map(\.id), text: DocumentNotes.message(for: drafts, in: notes.location), agent: agent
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

    /// The page has the file as it is now, with the notes in their places, or this throws. Also if the user goes on to another
    /// tab meanwhile.
    private func loadLatest(_ tab: DocumentTab) async throws(DocumentNotesError) {
        // Once more if something came in between, such as another load or the user going back and forth.
        for _ in 0 ..< 2 {
            let end = Date.now + loadTimeout
            while tab.load != nil || tab.saving != nil {
                guard Date.now < end else { throw .notLatest(L10n.s("超时", "timed out")) }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if tab.isEditing { throw .notLatest(L10n.s("正在编辑", "it is being edited")) }
            if await refresh(tab), await place(tab) { return }
            if let problem = tab.problem { throw .notLatest(problem.message) }
        }
        throw .notLatest(source() == nil ? DocumentError.offline.message : L10n.s("文档没有打开", "the document is not open"))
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
