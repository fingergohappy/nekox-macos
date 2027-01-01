import AppKit

enum DocumentQuestion: Equatable {
    /// The document goes away with changes that are not saved.
    case save(name: String)
    /// The file is not the one the changes were made to.
    case conflict(name: String)
}

enum DocumentAnswer: Equatable {
    case save, discard
    case overwrite, reload, compare
    case cancel
}

/// The source of a document in the editor of the page, and its way back to the file.
extension DocumentWindowController {
    var hasUnsavedChanges: Bool { model.tabs.contains { $0.isDirty || $0.saving != nil } }

    // MARK: Editor

    func edit(_ tab: DocumentTab) async {
        guard !tab.isEditing, tab.saving == nil, tab.hasContent, tab.id == model.selectedID else { return }
        guard case .file = tab.location else { return notify(.readOnly, in: tab) }
        guard !tab.isLossy else { return notify(.notUTF8, in: tab) }
        finishWriting()
        await openEditor(for: tab)
    }

    /// One at a time for each document: who comes later waits for the same.
    private func openEditor(for tab: DocumentTab) async {
        let opening = tab.opening ?? Task { [page] in
            await openNow(tab)
            // A new page has nothing to do with this one.
            if page === self.page { tab.opening = nil }
        }
        tab.opening = opening
        await opening.value
    }

    /// Always with the draft, if there is one. An editor without it would take its place.
    private func openNow(_ tab: DocumentTab) async {
        guard let page, !tab.isEditing, tab.saving == nil else { return }
        let draft = drafts.draft(of: tab.location)
        // The text must not change between the page and the editor.
        let load = UUID()
        tab.load = load
        defer { if tab.load == load { tab.load = nil } }
        do {
            guard try await page.edit(tab.id, draft: draft?.text, isSplit: model.isSplit), page === self.page, isOpen(tab) else { return }
            // Its draft is being saved meanwhile, and this one would be from before.
            guard tab.load == load, tab.saving == nil else { return page.send("nekox.editor.drop(id)", ["id": tab.id]) }
            tab.isEditing = true
            // It was made from this one. If the file has changed since, saving it is a conflict.
            if let draft, draft.version != tab.version {
                tab.newerVersion = tab.version
                tab.version = draft.version
            }
            if tab.id == model.selectedID {
                clearFind()
                focusPage()
            }
            updateInputMethod()
            // The file can have come to say the same as the draft.
            guard draft != nil, await askWhetherDirty(tab) == false, page === self.page, isOpen(tab), tab.isEditing, tab.saving == nil else { return }
            tab.version = tab.newerVersion ?? tab.version
            tab.newerVersion = nil
            // The user can have gone on writing since the page answered.
            if !tab.isDirty { drafts.remove(tab.location) }
        } catch {
            if page === self.page { notify(.other(error.localizedDescription), in: tab) }
        }
    }

    /// The page itself knows it, and may not have told yet what was written just now. Nil without an editor.
    private func askWhetherDirty(_ tab: DocumentTab) async -> Bool? {
        try? await page?.call("return nekox.editor.isDirty(id)", ["id": tab.id]) as? Bool
    }

    /// Until the text is not on its way to the editor or to the file.
    private func waitForTheText(of tab: DocumentTab) async {
        while tab.saving != nil || tab.opening != nil {
            _ = await tab.saving?.value
            await tab.opening?.value
        }
    }

    /// Back to reading. The editor stays if there is something in it that is neither saved nor to be discarded. Returns whether
    /// the user is reading now.
    @discardableResult
    func leave(_ tab: DocumentTab, discarding: Bool = false) async -> Bool {
        // What the page shows afterwards is what was saved last.
        await waitForTheText(of: tab)
        guard tab.isEditing else { return true }
        // A newer text must not come in between, and be replaced by the old one.
        let load = UUID()
        tab.load = load
        defer { if tab.load == load { tab.load = nil } }
        let page = page
        // Not to come back if the page goes away now.
        if discarding { drafts.remove(tab.location) }
        // Until the page has answered it is still being edited, and the user can go on writing.
        let hasLeft = try? await page?.call("return nekox.editor.leave(id, discards)", ["id": tab.id, "discards": discarding]) as? Bool
        guard page === self.page, isOpen(tab) else { return true }
        if hasLeft == false {
            tab.isDirty = true
            updateEdited()
            return false
        }
        tab.isEditing = false
        tab.isDirty = false
        if discarding { drafts.remove(tab.location) }
        updateEdited()
        updateInputMethod()
        _ = try? await page?.call("await nekox.editor.drawing")
        // It can be open again.
        guard page === self.page, tab.load == load else { return true }
        tab.load = nil
        if tab.newerVersion != nil {
            tab.newerVersion = nil
            await refresh(tab)
        }
        return true
    }

    func toggleEditing() {
        guard let tab = model.selected else { return }
        // The word belongs to the note, if there is one.
        finishComposition()
        finishWriting()
        // Opening the editor takes a moment, and the key can come again meanwhile.
        tab.toggles += 1
        guard tab.toggles == 1 else { return }
        toggling = Task {
            while tab.toggles > 0 {
                // If the document stays as it is, that is also the answer to the keys that came meanwhile.
                if await toggle(tab) { tab.toggles -= 1 } else { tab.toggles = 0 }
            }
        }
    }

    /// Returns whether the user got what they asked for.
    private func toggle(_ tab: DocumentTab) async -> Bool {
        guard tab.id == model.selectedID else { return false }
        guard tab.isEditing else {
            await edit(tab)
            return tab.isEditing
        }
        guard await settleText(of: tab) else { return false }
        return await leave(tab)
    }

    /// Asks what becomes of the changes, also of those that the page has not told about yet. Returns false if they have to stay.
    private func settleText(of tab: DocumentTab) async -> Bool {
        repeat {
            await waitForTheText(of: tab)
            if await askWhetherDirty(tab) == true { tab.isDirty = true }
        } while tab.saving != nil
        // Who has gone on to another document is not brought back for the question.
        guard tab.isDirty else { return true }
        return tab.id == model.selectedID ? await settle(tab) : false
    }

    /// The letters that the input method still holds stay in the text as they are.
    private func finishComposition() {
        guard let view = page?.webView, window?.firstResponder === view else { return }
        (view as? any NSTextInputClient)?.unmarkText()
        view.inputContext?.discardMarkedText()
    }

    func toggleSplit() {
        model.isSplit.toggle()
        page?.send("nekox.editor?.setSplit(isSplit)", ["isSplit": model.isSplit])
    }

    private func isOpen(_ tab: DocumentTab) -> Bool { model.tabs.contains { $0.id == tab.id } }

    /// Whether the keyboard gives commands, for which it has to be a Latin one.
    func updateInputMethod() {
        let tab = model.selected
        let hasKeyboard = !takesKeyboard || window?.isKeyWindow == true
        inputMethod.update(takesCommands: hasKeyboard && tab?.isEditing == true && tab?.mode != "insert")
    }

    private func updateEdited() { window?.isDocumentEdited = model.tabs.contains(where: \.isDirty) }

    // MARK: Messages of the page

    func take(_ message: DocumentMessage) {
        func tab(_ id: String) -> DocumentTab? { model.tabs.first { $0.id == id } }
        switch message {
        case let .link(link):
            follow(link)
        case let .mode(mode, id):
            tab(id)?.mode = mode
            updateInputMethod()
        case let .dirty(isDirty, id):
            guard let tab = tab(id) else { return }
            tab.isDirty = isDirty
            if !isDirty { drafts.remove(tab.location) }
            updateEdited()
        case let .draft(text, id):
            guard let tab = tab(id), tab.isDirty, let version = tab.version else { return }
            drafts.keep(.init(version: version, text: text), of: tab.location)
        case let .command(name, id, force):
            if let tab = tab(id) { run(name, force: force, in: tab) }
        case let .note(message, id):
            take(message, in: tab(id))
        }
    }

    private func run(_ command: String, force: Bool, in tab: DocumentTab) {
        switch command {
        case "save":
            Task { await save(tab) }
        case "saveAndLeave":
            Task { if await save(tab), !tab.isDirty { await leave(tab) } }
        case "leave":
            Task {
                while let saving = tab.saving { _ = await saving.value }
                if tab.isDirty, !force { return refuse(in: tab) }
                if !(await leave(tab, discarding: force)) { refuse(in: tab) }
            }
        case "reload":
            reload(tab, force: force)
        case "nextTab":
            perform(.cycleTab(1))
        case "previousTab":
            perform(.cycleTab(-1))
        default:
            break
        }
    }

    /// As Vim says it.
    private func refuse(in tab: DocumentTab) {
        notify(.other(L10n.s("有未存储的修改（加 ! 强制执行）", "No write since last change (add ! to override)")), in: tab)
    }

    func notify(_ problem: DocumentError, in tab: DocumentTab, for time: Duration = .seconds(3)) {
        if tab.isEditing, tab.id == model.selectedID {
            page?.send("nekox.editor.notice(id, text, true)", ["id": tab.id, "text": problem.message])
            return
        }
        model.notice = problem.message
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled { self?.model.notice = nil }
        }
    }

    // MARK: Saving

    /// Returns whether the file has the text now.
    @discardableResult
    func save(_ tab: DocumentTab) async -> Bool {
        var version: String?
        while true {
            guard let problem = await write(tab, over: version) else { return true }
            guard case let .conflict(found) = problem else {
                notify(problem, in: tab)
                return false
            }
            tab.newerVersion = found
            switch await ask(.conflict(name: tab.location.name)) {
            case .overwrite:
                version = found
            case .reload:
                await loadAgain(tab, .replacing)
                return false
            case .compare:
                await loadAgain(tab, .comparing)
                return false
            default:
                return false
            }
        }
    }

    /// One after the other: each needs the version that the one before made.
    private func write(_ tab: DocumentTab, over version: String?) async -> DocumentError? {
        while let saving = tab.saving { _ = await saving.value }
        let task = Task {
            defer { tab.saving = nil }
            return await writeNow(tab, over: version)
        }
        tab.saving = task
        return await task.value
    }

    /// `version` is the one that the user wants to replace, if it is not the one they started from.
    private func writeNow(_ tab: DocumentTab, over version: String?) async -> DocumentError? {
        guard let source = source() else { return .offline }
        let wasEditing = tab.isEditing, startPage = page
        let id = ["id": tab.id]
        // Before the text: a newer version with an older text would replace what nobody has seen.
        let base = version ?? tab.version
        // Without an editor there is the draft, after the web process ended.
        let draft = wasEditing ? nil : drafts.draft(of: tab.location)
        let taken = wasEditing ? try? await page?.call("return nekox.editor.take(id)", id) as? String : nil
        // The editor has closed before, and it does so only without changes.
        if wasEditing, taken == nil, !tab.isEditing, !tab.isDirty { return nil }
        guard let text = taken ?? draft?.text, let version = wasEditing ? base : version ?? draft?.version else {
            return .other(L10n.s("无法存储", "Could not save"))
        }
        // The limit of Axon, which would say so only after it got everything.
        guard text.utf8.count <= 4 << 20 else { return .tooLarge }
        do {
            let saved = try await source.save(tab.location, text, version)
            tab.newerVersion = nil
            tab.problem = nil
            var isDirty: Bool?
            if wasEditing, tab.isEditing, page === startPage {
                tab.version = saved
                _ = try? await page?.call("nekox.editor.saved(id)", id)
                isDirty = try? await page?.call("return nekox.editor.isDirty(id)", id) as? Bool
            }
            // What was written during the save goes on from the new version.
            if isDirty != false, let later = drafts.draft(of: tab.location), later.text != text {
                drafts.keep(.init(version: saved, text: later.text), of: tab.location)
                tab.isDirty = true
            } else {
                tab.isDirty = isDirty ?? false
                drafts.remove(tab.location)
            }
            if !tab.isEditing { showAgain(tab) }
            updateEdited()
            return nil
        } catch {
            return error as? DocumentError ?? .other(error.localizedDescription)
        }
    }

    /// The page may have the document as it was before.
    private func showAgain(_ tab: DocumentTab) {
        tab.version = nil
        tab.load = nil
        Task {
            while let saving = tab.saving { _ = await saving.value }
            if isOpen(tab), tab.id == model.selectedID { await refresh(tab) }
        }
    }

    // MARK: Changes on the disk

    func reload(_ tab: DocumentTab, force: Bool) {
        if tab.isDirty, !force { return refuse(in: tab) }
        Task { await loadAgain(tab, force ? .replacing : .following) }
    }

    private enum Reload {
        /// The user's text goes.
        case replacing
        /// Only if there is still none.
        case following
        case comparing
    }

    /// Takes the file as it is now, in place of the user's text or beside it.
    private func loadAgain(_ tab: DocumentTab, _ kind: Reload) async {
        while let saving = tab.saving { _ = await saving.value }
        guard let source = source() else { return }
        if !tab.isEditing {
            // After the web process ended there is only the draft.
            if kind == .replacing {
                drafts.remove(tab.location)
                tab.isDirty = false
                updateEdited()
            }
            tab.version = nil
            tab.load = nil
            await refresh(tab)
            guard kind == .comparing, tab.isEditing else { return }
        }
        let load = UUID()
        tab.load = load
        defer { if tab.load == load { tab.load = nil } }
        do {
            let document = try await source.load(tab.location, nil)
            // Saving or leaving came first.
            guard tab.load == load, tab.saving == nil, isOpen(tab), tab.isEditing, let text = document.text else { return }
            guard !document.isLossy else { return notify(.notUTF8, in: tab) }
            let function = switch kind {
            case .replacing: "reload"
            case .following: "reloadIfClean"
            case .comparing: "compare"
            }
            // The version goes with the text: nothing may be saved in between.
            let previous = tab.version
            tab.version = document.version
            let result: Any?
            do {
                result = try await page?.call("return nekox.editor.\(function)(id, text)", ["id": tab.id, "text": text])
            } catch {
                if tab.version == document.version { tab.version = previous }
                throw error
            }
            if result as? Bool == false {
                tab.version = previous
                return refuse(in: tab)
            }
            tab.newerVersion = nil
            tab.problem = nil
        } catch {
            notify(error as? DocumentError ?? .other(error.localizedDescription), in: tab)
        }
    }

    /// The file changed under the editor. It follows as long as the user has written nothing.
    func takeWhileEditing(_ document: LoadedDocument, for tab: DocumentTab) async {
        if document.version == tab.version {
            tab.newerVersion = nil
            return
        }
        guard let text = document.text else { return }
        if !document.isLossy, !tab.isDirty,
           let isTaken = try? await page?.call("return nekox.editor.reloadIfClean(id, text)", ["id": tab.id, "text": text]) as? Bool, isTaken
        {
            tab.version = document.version
            tab.newerVersion = nil
        } else {
            tab.newerVersion = document.version
        }
    }

    /// Goes on with what was written before the app or the web process ended.
    func restoreDraft(of tab: DocumentTab) async {
        guard tab.saving == nil else { return }
        guard tab.hasContent, !tab.isEditing, !tab.isLossy, drafts.draft(of: tab.location) != nil else {
            if !tab.isEditing, tab.isDirty {
                tab.isDirty = false
                updateEdited()
            }
            return
        }
        await openEditor(for: tab)
    }

    // MARK: Going away

    /// Asks what becomes of the changes. Returns false if the document has to stay.
    func settle(_ tab: DocumentTab) async -> Bool {
        guard !isSettling else { return false }
        isSettling = true
        defer { isSettling = false }
        return await settleNow(tab)
    }

    /// For the window and for the app.
    func settleAll() async -> Bool {
        guard !isSettling else { return false }
        isSettling = true
        defer { isSettling = false }
        if hasUnsavedChanges, takesKeyboard { window?.makeKeyAndOrderFront(nil) }
        // One more can be opened or changed while the user answers.
        while let tab = model.tabs.first(where: { $0.isDirty || $0.saving != nil }) {
            guard await settleNow(tab) else { return false }
        }
        drafts.finish()
        finishNotes()
        return true
    }

    private func settleNow(_ tab: DocumentTab) async -> Bool {
        while let saving = tab.saving { _ = await saving.value }
        guard tab.isDirty else { return true }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if tab.id != model.selectedID { select(tab) }
        switch await ask(.save(name: tab.location.name)) {
        case .save:
            return await save(tab) && !tab.isDirty
        case .discard:
            tab.isDirty = false
            drafts.remove(tab.location)
            await leave(tab, discarding: true)
            updateEdited()
            return true
        default:
            return false
        }
    }

    func askWithSheet(_ question: DocumentQuestion) async -> DocumentAnswer {
        guard let window, window.attachedSheet == nil else { return .cancel }
        let alert = NSAlert()
        let answers: [DocumentAnswer]
        switch question {
        case let .save(name):
            alert.messageText = L10n.s("要存储对“\(name)”所做的更改吗？", "Do you want to save the changes made to “\(name)”?")
            alert.addButton(withTitle: L10n.s("存储", "Save"))
            alert.addButton(withTitle: L10n.s("取消", "Cancel"))
            alert.addButton(withTitle: L10n.s("不存储", "Don’t Save"))
            alert.buttons[1].keyEquivalent = "\u{1b}"
            alert.buttons[2].hasDestructiveAction = true
            alert.buttons[2].keyEquivalent = "d"
            alert.buttons[2].keyEquivalentModifierMask = .command
            answers = [.save, .cancel, .discard]
        case let .conflict(name):
            alert.alertStyle = .warning
            alert.messageText = L10n.s("“\(name)”已被其他程序更改", "“\(name)” has been changed by another application")
            alert.addButton(withTitle: L10n.s("查看差异", "Show Differences"))
            alert.addButton(withTitle: L10n.s("重新载入", "Reload"))
            alert.addButton(withTitle: L10n.s("覆盖", "Overwrite"))
            alert.addButton(withTitle: L10n.s("取消", "Cancel"))
            alert.buttons[2].hasDestructiveAction = true
            alert.buttons[3].keyEquivalent = "\u{1b}"
            answers = [.compare, .reload, .overwrite, .cancel]
        }
        let response = await alert.beginSheetModal(for: window)
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return answers.indices.contains(index) ? answers[index] : .cancel
    }

    // MARK: Neovim

    func startNvim(for tab: DocumentTab) {
        guard case .file = tab.location, let openInNvim else { return notify(.noEditor, in: tab) }
        if tab.isDirty { return refuse(in: tab) }
        Task {
            do { try await openInNvim(tab.location) } catch {
                notify(error as? DocumentError ?? .other(error.localizedDescription), in: tab)
            }
        }
    }

    // MARK: The command of the user

    func startCommand(for tab: DocumentTab) {
        guard model.program(for: tab) != nil, let openWithCommand else { return }
        finishComposition()
        Task {
            // It reads the file, so that has to have everything.
            guard await settleText(of: tab) else { return }
            // The user can have changed the settings before the answer.
            guard model.program(for: tab) != nil else { return }
            let location = tab.location
            do throws(OpenCommand.Problem) { try await openWithCommand(location) } catch {
                if isOpen(tab) { notify(.other(error.message), in: tab, for: .seconds(8)) } else { onLateProblem(location, error) }
            }
        }
    }
}
