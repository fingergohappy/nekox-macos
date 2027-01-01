import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class DocumentTab: Identifiable {
    let id = UUID().uuidString
    var location: DocumentLocation {
        didSet { if oldValue != location { names.insert(oldValue) } }
    }
    /// What else it was called, such as by a link.
    @ObservationIgnored private(set) var names: Set<DocumentLocation> = []
    /// What to show if there is nothing at the location any more.
    @ObservationIgnored fileprivate var fallback: DocumentLocation?
    @ObservationIgnored var version: String?
    @ObservationIgnored fileprivate var anchor: String?
    /// Which load is on its way.
    @ObservationIgnored var load: UUID?
    /// The page has the document, though it may not be the latest any more.
    var hasContent = false
    var problem: DocumentError?

    // MARK: Editing

    var isEditing = false
    /// There is something to save, in the editor or as a draft.
    var isDirty = false
    /// The version on the disk, if it is not the one the user works on.
    var newerVersion: String?
    @ObservationIgnored var isLossy = false
    @ObservationIgnored var mode = "normal"
    @ObservationIgnored var saving: Task<DocumentError?, Never>?
    /// The editor is on its way, with the draft if there is one.
    @ObservationIgnored var opening: Task<Void, Never>?
    /// How often the user has asked to switch between reading and editing, and has not got it yet.
    @ObservationIgnored var toggles = 0

    // MARK: Notes

    var notes: DocumentNotes?
    /// The page that has them, and as of when.
    @ObservationIgnored weak var notesPage: DocumentPage?
    @ObservationIgnored var notesRevision = 0
    /// What the server calls the file, also if another tab has it by that name.
    @ObservationIgnored fileprivate(set) var canonical: DocumentLocation?
    /// Where notes of this document were looked for besides that.
    @ObservationIgnored var searchedNames: Set<DocumentLocation> = []
    var allNames: Set<DocumentLocation> { names.union([location, canonical ?? location]) }

    fileprivate init(location: DocumentLocation, fallback: DocumentLocation?) {
        self.location = location
        self.fallback = fallback
    }
}

@MainActor
@Observable
final class DocumentWindowModel {
    fileprivate(set) var tabs: [DocumentTab] = []
    fileprivate(set) var selectedID: String?
    fileprivate(set) var palette: NekoxThemePalette
    fileprivate(set) var isFloating = false
    fileprivate(set) var isFinding = false
    fileprivate(set) var query = ""
    fileprivate(set) var match: (index: Int, count: Int) = (-1, 0)
    fileprivate(set) var focusTrigger = 0
    /// Whether the preview is beside the editor.
    var isSplit = true
    /// A short word on what did not work. It goes away by itself.
    var notice: String?
    /// Whether the list is beside the document, once there are notes.
    var showsNotes = true
    /// The note in the field of the page.
    var writing: DocumentNoteWriting?
    var agents = DocumentAgents()
    /// What the user opens documents with, if it is not this window.
    var command: OpenCommand?
    @ObservationIgnored var isLocal: (String) -> Bool = { _ in false }

    fileprivate init(palette: NekoxThemePalette) {
        self.palette = palette
    }

    var selected: DocumentTab? { tabs.first { $0.id == selectedID } }

    /// The program that can open this one as well.
    func program(for tab: DocumentTab) -> String? {
        guard let command, tab.hasContent, command.takes(tab.location, isLocal: isLocal) else { return nil }
        return command.name
    }

    /// The name, with the folder as well where two have the same.
    func title(of tab: DocumentTab) -> String {
        let name = tab.location.name
        guard case let .file(_, path) = tab.location, tabs.contains(where: { $0.id != tab.id && $0.location.name == name }) else { return name }
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return folder.isEmpty || folder == "/" ? name : "\(folder)/\(name)"
    }
}

final class DocumentWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?
    /// Off in tests: the window would take what the user types in another app.
    var takesKeyboard = true
    private var offered: TimeInterval = -1

    /// Like a key that nobody has asked for yet, after `onKey` did not want it.
    func deliver(_ event: NSEvent) {
        if event.modifierFlags.contains(.command), super.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { takesKeyboard && super.canBecomeKey }
    override var canBecomeMain: Bool { takesKeyboard && super.canBecomeMain }

    /// Before the main menu, whose commands are for the main window, and before the input method.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        offer(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, offer(event) { return }
        super.sendEvent(event)
    }

    private func offer(_ event: NSEvent) -> Bool {
        // Some keys come both ways.
        guard event.type == .keyDown, event.timestamp != offered || event.timestamp == 0 else { return false }
        offered = event.timestamp
        return onKey?(event) == true
    }
}

/// The window for Markdown documents. Neither it nor its web view exists while no document is open.
@MainActor
final class DocumentWindowController: NSObject, NSWindowDelegate {
    private static let headerHeight: CGFloat = 40
    static let footerHeight: CGFloat = 24

    let model: DocumentWindowModel
    private let theme: ThemeRegistry
    let source: () -> DocumentSource?
    private let autosaveName: String?
    private let refreshInterval: Duration
    private(set) var window: DocumentWindow?
    private(set) var page: DocumentPage?
    private var refresher: Task<Void, Never>?
    private var keys = DocumentKeys()
    private var zoom = 1.0
    private var searchCount = 0
    private var lastCrash: (tab: String?, time: Date)?
    var takesKeyboard = true
    /// Another document is in front now.
    var onSelect: () -> Void = {}
    var openWebAddress: (String) -> Void = { NekoxURLOpener.openIfSupported($0) }
    /// What the window must not cover.
    var mainFrame: () -> NSRect? = { nil }
    /// Opens a window with Neovim for the document.
    var openInNvim: ((DocumentLocation) async throws -> Void)?
    /// Starts the command of the user.
    var openWithCommand: ((DocumentLocation) async throws(OpenCommand.Problem) -> Void)?
    /// It did not open the document, which has no tab here any more.
    var onLateProblem: (DocumentLocation, OpenCommand.Problem) -> Void = { _, _ in }
    /// Asks the user, with a sheet on the window.
    lazy var ask: (DocumentQuestion) async -> DocumentAnswer = { [weak self] in await self?.askWithSheet($0) ?? .cancel }
    let drafts: DocumentDrafts
    let inputMethod: InputMethodSwitch
    let notesStore: DocumentNotesStore
    /// One for each document, also while its tab is closed and its notes are still on their way.
    let openNotes = NSMapTable<NSString, DocumentNotes>.strongToWeakObjects()
    var noteViews: DocumentNoteViews?
    /// What is typed until the field of a new note is there.
    var heldKeys: [NSEvent]?
    /// The writing that the window has ended by itself, and the note it became. The page may still have the last few letters.
    var finished: (id: String, tab: DocumentTab, note: String?)?
    var agents: DocumentAgents {
        get { model.agents }
        set { model.agents = newValue }
    }
    /// Lets the user choose one of them.
    lazy var askForAgent: ([DocumentAgent]) -> Void = { [weak self] in self?.showAgentMenu($0) }
    var noticeTimer: Task<Void, Never>?
    /// How long sending waits for a load that is already under way. A request to Axon ends after 15 seconds.
    var loadTimeout: TimeInterval = 20
    /// The user is being asked, or what they answered is still going on.
    var isSettling = false
    /// The last switch between reading and editing with the key. For the tests.
    var toggling: Task<Void, Never>?

    init(
        theme: ThemeRegistry,
        autosaveName: String? = "NekoxDocuments",
        refreshInterval: Duration = .seconds(2),
        drafts: DocumentDrafts = DocumentDrafts(),
        inputSources: InputSources = .system,
        notes: DocumentNotesStore = DocumentNotesStore(),
        source: @escaping () -> DocumentSource?
    ) {
        self.drafts = drafts
        notesStore = notes
        inputMethod = InputMethodSwitch(sources: inputSources)
        self.theme = theme
        self.autosaveName = autosaveName
        self.refreshInterval = refreshInterval
        self.source = source
        model = DocumentWindowModel(palette: theme.activePalette)
    }

    // MARK: Documents

    /// `loaded` spares loading what the caller has already.
    func open(_ location: DocumentLocation, fallback: DocumentLocation? = nil, anchor: String? = nil, loaded: LoadedDocument? = nil) {
        makeWindowIfNeeded()
        let location = loaded?.location ?? location
        let tab: DocumentTab
        if let known = model.tabs.first(where: { $0.location == location }) {
            tab = known
        } else {
            tab = DocumentTab(location: location, fallback: fallback)
            let place = model.tabs.firstIndex { $0.id == model.selectedID }.map { $0 + 1 } ?? model.tabs.count
            model.tabs.insert(tab, at: place)
        }
        tab.anchor = anchor
        select(tab, loaded: loaded)
        window?.makeKeyAndOrderFront(nil)
    }

    func select(_ tab: DocumentTab, loaded: LoadedDocument? = nil) {
        finishWriting()
        model.selectedID = tab.id
        onSelect()
        updateNoteViews()
        window?.title = tab.location.name
        if tab.isEditing { clearFind() }
        focusPage()
        updateInputMethod()
        Task {
            if tab.hasContent {
                _ = await display(tab, nil)
            } else {
                // The keys must not go to the document from before.
                page?.hideOthers(than: tab.id) { [model] in model.selectedID == tab.id }
            }
            // That one would only end the viewer again.
            if tab.problem == .unshowable { return }
            if let loaded, tab.load == nil, tab.saving == nil { await take(loaded, for: tab) } else { await refresh(tab) }
        }
    }

    /// Asks first if there is something to save.
    func close(_ tab: DocumentTab) {
        guard tab.isDirty || tab.saving != nil else { return remove(tab) }
        Task { if await settle(tab), !tab.isDirty { remove(tab) } }
    }

    private func remove(_ tab: DocumentTab) {
        if tab.id == model.selectedID { finishWriting() }
        guard let index = model.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        model.tabs.remove(at: index)
        guard !model.tabs.isEmpty else {
            window?.close()
            return
        }
        page?.send("nekox.editor?.drop(id); nekox.close(id)", ["id": tab.id])
        if model.selectedID == tab.id { select(model.tabs[min(index, model.tabs.count - 1)]) }
    }

    func closeSelectedTab() {
        if let tab = model.selected { close(tab) }
    }

    /// At once and without a question. What is not saved stays as a draft.
    func close() { window?.close() }

    /// Loads it again, unless it is still the same. Returns whether the page has the latest version now.
    @discardableResult
    func refresh(_ tab: DocumentTab) async -> Bool {
        guard tab.load == nil, tab.saving == nil, let source = source() else { return false }
        let version = tab.version
        let load = UUID()
        tab.load = load
        defer { if tab.load == load { tab.load = nil } }
        do {
            let document = try await source.load(tab.location, tab.hasContent ? tab.newerVersion ?? tab.version : nil)
            // While it was on its way, the user can have saved the document.
            guard tab.load == load, tab.saving == nil, tab.version == version else { return false }
            return await take(document, for: tab)
        } catch {
            let copy: LoadedDocument? = if !tab.hasContent, let fallback = tab.fallback { try? await source.load(fallback, nil) } else { nil }
            guard tab.load == load else { return false }
            guard let copy else {
                tab.problem = error as? DocumentError ?? .other(error.localizedDescription)
                return false
            }
            tab.fallback = nil
            return await take(copy, for: tab)
        }
    }

    @discardableResult
    private func take(_ document: LoadedDocument, for tab: DocumentTab) async -> Bool {
        guard model.tabs.contains(where: { $0.id == tab.id }) else { return false }
        tab.problem = nil
        tab.canonical = document.location
        // A link and the file it leads to are one document, and it is open already.
        if document.location != tab.location, !model.tabs.contains(where: { $0.location == document.location }) {
            tab.location = document.location
        }
        if tab.isEditing {
            await takeWhileEditing(document, for: tab)
            return false
        }
        if document.text != nil { tab.isLossy = document.isLossy }
        if document.text == nil {
            tab.version = document.version
        } else {
            guard await display(tab, document) else { return false }
        }
        let page = page
        await openNotes(of: tab)
        guard page === self.page else { return false }
        if document.text != nil { await restoreDraft(of: tab) }
        if tab.hasContent, tab.id == model.selectedID, let anchor = tab.anchor {
            tab.anchor = nil
            _ = try? await page?.call("nekox.jump(name)", ["name": anchor])
        }
        return true
    }

    /// If the user has gone on to another tab meanwhile, the page only takes the text. A document that it does not have yet is
    /// loaded once they get back.
    private func display(_ tab: DocumentTab, _ document: LoadedDocument?) async -> Bool {
        guard let page else { return false }
        let text = document?.text
        do {
            var isShown = try await page.show(tab.id, text: text) { page === self.page && tab.id == model.selectedID }
            if !isShown, let text, page === self.page, tab.hasContent, tab.id != model.selectedID {
                isShown = try await page.call("return nekox.update(id, text)", ["id": tab.id, "text": text]) as? Bool == true
            }
            guard isShown, page === self.page else { return false }
            // Not before, or the server would leave out next time what the page does not have. And not after anything else that
            // is waited for: the page can go away meanwhile, and an editor with an older draft has the version of that one.
            if let document {
                tab.hasContent = true
                tab.version = document.version
            }
            if !model.query.isEmpty { await search(moves: false) }
            return true
        } catch {
            if page === self.page { tab.problem = .other(error.localizedDescription) }
            return false
        }
    }

    // MARK: Window

    private func makeWindowIfNeeded() {
        guard window == nil else { return }
        let window = DocumentWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 1000),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = DocumentPlacement.minSize
        window.tabbingMode = .disallowed
        window.takesKeyboard = takesKeyboard
        window.delegate = self
        window.onKey = { [weak self] in self?.handle($0) ?? false }
        if let screen = NSScreen.main?.visibleFrame { window.setContentSize(NSSize(width: 900, height: min(1000, screen.height - 60))) }
        window.center()
        if let autosaveName { window.setFrameAutosaveName(autosaveName) }
        if let main = mainFrame() {
            let frame = DocumentPlacement.frame(wanted: window.frame, main: main, screens: NSScreen.screens.map(\.visibleFrame))
            if frame != window.frame { window.setFrame(frame, display: false) }
        }

        let content = NSView()
        let header = NSHostingView(rootView: DocumentHeader(model: model, actions: self))
        header.safeAreaRegions = []
        let state = NSHostingView(rootView: DocumentState(model: model))
        let footer = NSHostingView(rootView: DocumentFooter(model: model, actions: self))
        footer.safeAreaRegions = []
        // Their sizes are those of the constraints.
        footer.sizingOptions = []
        let notes = NSHostingView(rootView: DocumentNotesPanel(model: model, actions: self))
        notes.safeAreaRegions = []
        notes.sizingOptions = []
        let notice = DocumentNoticeHost(rootView: DocumentNotice(model: model))
        notice.safeAreaRegions = []
        let find = DocumentFindHost(rootView: DocumentFindBar(model: model, actions: self))
        find.safeAreaRegions = []
        for view in [state, notes, header, footer, find, notice] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let noteViews = DocumentNoteViews(list: notes, width: notes.widthAnchor.constraint(equalToConstant: 0), footerHeight: footer.heightAnchor.constraint(equalToConstant: Self.footerHeight))
        self.noteViews = noteViews
        NSLayoutConstraint.activate([
            notes.topAnchor.constraint(equalTo: header.bottomAnchor),
            notes.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            notes.bottomAnchor.constraint(equalTo: footer.topAnchor),
            noteViews.width,
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            state.topAnchor.constraint(equalTo: header.bottomAnchor),
            state.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            state.trailingAnchor.constraint(equalTo: notes.leadingAnchor),
            state.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            noteViews.footerHeight,
            find.topAnchor.constraint(equalTo: header.bottomAnchor),
            find.trailingAnchor.constraint(equalTo: notes.leadingAnchor),
            notice.bottomAnchor.constraint(equalTo: footer.topAnchor),
            notice.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor),
        ])
        window.contentView = content
        self.window = window
        makePage()
        applyTheme()
        refresher = Task { [weak self, refreshInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: refreshInterval)
                guard !Task.isCancelled, let self else { return }
                await self.refreshIfVisible()
            }
        }
    }

    private func makePage() {
        guard let content = window?.contentView, let noteViews else { return }
        page?.close()
        let page = DocumentPage { [weak self] id, source in
            guard let self, let tab = model.tabs.first(where: { $0.id == id }), let documents = self.source() else { throw DocumentError.notFound }
            return try await documents.picture(tab.location, source)
        }
        page.onMessage = { [weak self] in self?.take($0) }
        page.onCrash = { [weak self] in self?.recover() }
        let view = page.webView
        view.translatesAutoresizingMaskIntoConstraints = false
        view.pageZoom = zoom
        content.addSubview(view, positioned: .below, relativeTo: content.subviews.first)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.headerHeight),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: noteViews.list.leadingAnchor),
            view.bottomAnchor.constraint(equalTo: noteViews.list.bottomAnchor),
        ])
        self.page = page
        page.start(theme: theme.activePalette.documentTheme)
    }

    private func recover() {
        finishWriting()
        heldKeys = nil
        makePage()
        for tab in model.tabs {
            tab.hasContent = false
            tab.version = nil
            tab.load = nil
            tab.opening = nil
            // What was not saved is there as a draft.
            tab.isEditing = false
            tab.newerVersion = nil
        }
        updateInputMethod()
        guard let tab = model.selected else { return }
        let isAgain = lastCrash.map { $0.tab == tab.id && $0.time.timeIntervalSinceNow > -20 } ?? false
        lastCrash = (tab.id, .now)
        if isAgain { tab.problem = .unshowable } else { select(tab) }
    }

    func applyTheme() {
        model.palette = theme.activePalette
        guard let window else { return }
        window.appearance = theme.preferredNSAppearance
        window.backgroundColor = theme.activePalette.bgTerminal.nsColor
        page?.send("await nekox.setTheme(values)", ["values": theme.activePalette.documentTheme])
    }

    private func refreshIfVisible() async {
        guard let window, window.occlusionState.contains(.visible), let tab = model.selected, tab.problem != .unsupported, tab.problem != .unshowable else { return }
        if case .copy = tab.location { return }
        await refresh(tab)
    }

    func windowDidBecomeKey(_: Notification) {
        updateInputMethod()
        Task { await refreshIfVisible() }
    }

    func windowDidResignKey(_: Notification) { updateInputMethod() }

    func windowDidResize(_: Notification) { updateNoteViews() }

    func windowShouldClose(_: NSWindow) -> Bool {
        guard hasUnsavedChanges else { return true }
        Task { if await settleAll(), !hasUnsavedChanges { close() } }
        return false
    }

    func windowWillClose(_: Notification) {
        finishNotes()
        refresher?.cancel()
        refresher = nil
        noticeTimer?.cancel()
        inputMethod.update(takesCommands: false)
        drafts.finish()
        page?.close()
        page = nil
        window?.onKey = nil
        window?.delegate = nil
        // The hosting views keep the model, and the window can outlive this call.
        window?.contentView = nil
        window = nil
        noteViews = nil
        heldKeys = nil
        model.tabs.forEach { $0.opening = nil }
        model.tabs = []
        model.selectedID = nil
        model.isFloating = false
        model.notice = nil
        clearFind()
    }

    func focusPage() {
        if let page { window?.makeFirstResponder(page.webView) }
    }

    // MARK: Keys and links

    /// Returns whether the key was for the window.
    func handle(_ event: NSEvent) -> Bool {
        if heldKeys != nil {
            heldKeys?.append(event)
            return true
        }
        let isTyping = window?.firstResponder is NSTextView
        let tab = model.selected
        let outcome = keys.read(
            KeyEventSnapshot(event: event), isTyping: isTyping, isEditing: tab?.isEditing == true,
            isWriting: model.writing != nil, hasNote: tab?.notes?.currentID != nil, time: event.timestamp
        )
        switch outcome {
        case .waiting: return true
        case .ignored: return false
        case let .command(command):
            perform(command, isRepeat: event.isARepeat)
            return true
        }
    }

    func perform(_ command: DocumentCommand, isRepeat: Bool = false) {
        switch command {
        // They leave the place of the note, so it is done.
        case .keepNote, .find, .findStep, .selectTab, .cycleTab, .closeTab, .edit, .nvim, .command: finishWriting()
        default: break
        }
        switch command {
        case let .move(name):
            page?.send("nekox.caret.move(name, isRepeat)", ["name": name, "isRepeat": isRepeat])
        case .find where model.selected?.isEditing == true:
            page?.send("nekox.editor.find()")
        case let .findStep(offset) where model.selected?.isEditing == true:
            page?.send("nekox.editor.step(offset)", ["offset": offset])
        case .find:
            model.isFinding = true
            model.focusTrigger += 1
        case let .findStep(offset) where model.query.isEmpty:
            stepNote(offset)
        case let .findStep(offset):
            Task { await stepFind(offset) }
        case .endFind where !model.isFinding && model.query.isEmpty:
            selectNote(nil)
        case .endFind:
            clearFind()
            focusPage()
            Task { await search(moves: false) }
        case .confirmFind:
            if model.query.isEmpty { clearFind() }
            focusPage()
        case let .selectTab(index):
            if model.tabs.indices.contains(index) { select(model.tabs[index]) }
        case let .cycleTab(offset):
            guard model.tabs.count > 1, let index = model.tabs.firstIndex(where: { $0.id == model.selectedID }) else { return }
            select(model.tabs[(index + offset + model.tabs.count) % model.tabs.count])
        case .closeTab:
            closeSelectedTab()
        case .refresh:
            guard let tab = model.selected else { return }
            if tab.isEditing { return reload(tab, force: false) }
            Task {
                await refresh(tab)
                page?.send("nekox.retryPictures(true)")
            }
        case .edit:
            if let tab = model.selected { Task { await edit(tab) } }
        case .toggleEditing:
            if !isRepeat { toggleEditing() }
        case .save:
            if let tab = model.selected, tab.isEditing { Task { await save(tab) } }
        case .nvim:
            if let tab = model.selected { startNvim(for: tab) }
        case .command:
            if !isRepeat, let tab = model.selected { startCommand(for: tab) }
        case .keepNote: break
        case .note: writeNote()
        case .editNote: editNote()
        case .deleteNote: deleteNote()
        case .restoreNote: restoreNote()
        case .toggleNotes: toggleNotes()
        case .sendNotes: if !isRepeat { sendNotes() }
        case .chooseAgent: chooseAgent()
        case let .zoom(step):
            zoom = step == 0 ? 1 : min(max(zoom + Double(step) * 0.1, 0.5), 3)
            page?.webView.pageZoom = zoom
        }
    }

    func follow(_ link: String) {
        guard let tab = model.selected else { return }
        switch DocumentPath.target(of: link, in: tab.location) {
        case let .document(location, anchor): open(location, anchor: anchor)
        case let .web(address): openWebAddress(address)
        case .nothing: NSSound.beep()
        }
    }

    // MARK: Find

    func clearFind() {
        // What is still on its way does not count any more.
        searchCount += 1
        model.isFinding = false
        model.query = ""
        model.match = (-1, 0)
    }

    func find(_ query: String) {
        // The text field reports the same text again when it loses the focus.
        guard query != model.query else { return }
        model.query = query
        Task { await search(moves: true) }
    }

    private func search(moves: Bool) async {
        searchCount += 1
        let count = searchCount
        let result = try? await page?.call("return nekox.search(query, moves)", ["query": model.query, "moves": moves])
        if count == searchCount { takeMatch(result ?? nil) }
    }

    private func stepFind(_ offset: Int) async {
        guard !model.query.isEmpty else { return }
        let count = searchCount
        let result = try? await page?.call("return nekox.step(offset)", ["offset": offset])
        if count == searchCount { takeMatch(result ?? nil) }
    }

    private func takeMatch(_ result: Any?) {
        guard let result = result as? [String: Any], let index = result["index"] as? Int, let count = result["count"] as? Int else { return }
        model.match = (index, count)
    }

    func toggleFloating() {
        model.isFloating.toggle()
        window?.level = model.isFloating ? .floating : .normal
    }
}
