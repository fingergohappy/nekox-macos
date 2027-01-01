import AppKit
@testable import Nekox
import XCTest

/// Splits of tmux itself, with a tmux of their own.
final class SplitTmuxTests: SplitTestCase {
    private final class TmuxFactory: Factory {
        let manager: TmuxCCSessionManager
        let host: HostConfig
        let folder: String
        init(host: HostConfig, folder: String) {
            self.host = host
            self.folder = folder
            manager = TmuxCCSessionManager(controlDir: folder)
        }
        override func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
            item.pane.backendKind == .native ? super.makeTmuxSlot(item: item, deckID: deckID) : makeControlModePaneSlot(item: item, deckID: deckID)!
        }
        override func makeControlModePaneSlot(item: AgentItem, deckID: String) -> TmuxCCSlot? {
            TmuxCCSlot(deckID: deckID, target: item, controller: shells.controller, sessionManager: manager, hostConfig: host, controlDir: folder)
        }
    }

    private func run(_ path: String, _ arguments: String...) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = Pipe()
        process.environment = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// What the app has said to tmux.
    private var said: () -> [String] = { [] }

    /// `prepare` runs before the app knows of the window.
    private func start(_ command: String, hasTheme: Bool = false, _ prepare: (_ tmux: String) throws -> Void = { _ in }) async throws -> (Rig, tmux: String) {
        let installed = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/tmux").path
        guard let binary = ShellRunner.findExecutable(named: "tmux") ?? (FileManager.default.isExecutableFile(atPath: installed) ? installed : nil) else { throw XCTSkip("no tmux") }
        let folder = URL(filePath: "/tmp/nx-split-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmux = folder.appending(path: "tmux").path
        let own = "\(ShellRunner.shellQuote(binary)) -S \(folder.path)/socket -f /dev/null \"$@\"", log = folder.appending(path: "said")
        try Data("#!/bin/sh\ncase \" $* \" in *\" -C\"*) tee -a \(log.path) | \(own);; *) exec \(own);; esac\n".utf8).write(to: URL(filePath: tmux))
        said = { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmux)
        _ = try run(tmux, "new-session", "-d", "-s", "work", "-n", "main", command)
        _ = try run(tmux, "set-option", "-g", "default-command", command)
        let ids = try run(tmux, "list-panes", "-t", "work", "-F", "#{pane_id} #{window_id}").split(whereSeparator: \.isWhitespace).map(String.init)
        try prepare(tmux)
        let host = HostConfig(id: "local", label: "split", local: true, tmuxBin: tmux)
        let factory = TmuxFactory(host: host, folder: folder.path)
        let item = AgentItem(
            key: "local:\(ids[0])",
            pane: PaneInfo(hostID: "local", hostLabel: "split", local: true, tmuxBin: tmux, paneID: ids[0], session: "work", windowIndex: 0, windowName: "main", paneIndex: 0, cwd: "/tmp", windowID: ids[1]),
            provider: .shell, state: .idle, displayName: "main"
        )
        let rig = try Rig(factory: factory, item: item, hasTheme: hasTheme)
        addTeardownBlock { @MainActor in
            rig.end()
            await factory.manager.shutdown()
            _ = try? self.run(tmux, "kill-server")
            try? FileManager.default.removeItem(at: folder)
        }
        rig.check = { [weak rig] in
            guard let rig else { return [] }
            let lines = ((try? self.run(tmux, "list-panes", "-t", "work", "-F", "#{pane_id} #{pane_width}x#{pane_height}")) ?? "").split(separator: "\n")
            return rig.main.tabPool.activeSurfaceSlots().compactMap { $0 as? TmuxCCSlot }.filter { $0.nsView?.window != nil }.compactMap { slot in
                let size = slot.lastViewportSize, wanted = "\(slot.target.pane.paneID) \(size.columns)x\(size.rows)"
                return lines.contains(Substring(wanted)) ? nil : "\(wanted), tmux has \(lines)"
            }
        }
        try await wait("tmux is there") { rig.main.tabPool.activeSurfaceSlots().contains { !$0.isLoading } }
        try await Task.sleep(for: .milliseconds(1000))
        return (rig, tmux)
    }

    private func take(_ step: Step, _ rig: Rig, _ tmux: String) throws {
        switch step {
        case .split: rig.main.performSplit(axis: .horizontal)
        case .close: _ = try run(tmux, "kill-pane", "-t", "work:main.1")
        case .zoom, .unzoom: rig.main.toggleActiveSplitZoom()
        }
    }

    private func reveals(_ command: String) async throws -> [Step: [Reveal]] {
        let (rig, tmux) = try await start(command)
        var found: [Step: [Reveal]] = [:]
        for _ in 0 ..< 3 {
            for step in Step.allCases {
                found[step, default: []].append(try await follow(rig) { try? take(step, rig, tmux) })
                try await wait("tmux has the size") { rig.check().isEmpty }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        return found
    }

    func testClosedPanesAreReleased() async throws {
        final class Weak {
            weak var it: TmuxCCSlot?
            weak var view: NSView?
            init(_ it: TmuxCCSlot, view: NSView) { (self.it, self.view) = (it, view) }
        }
        let (rig, tmux) = try await start("cat")
        try take(.split, rig, tmux)
        func open() -> [Weak] { rig.main.tabPool.activeSurfaceSlots().compactMap { $0 as? TmuxCCSlot }.map { Weak($0, view: $0.terminalView) } }
        try await wait("there are two") { open().count == 2 }
        try await Task.sleep(for: .milliseconds(500))
        let all = open()
        try take(.close, rig, tmux)
        try await wait("one is closed") { open().count == 1 }
        XCTAssertEqual(open().first?.it?.isRunning, true)
        for id in rig.main.tabPool.tabs.map(\.id) { rig.main.tabPool.closeTab(id: id) }
        try await wait("both are gone") { all.allSatisfy { $0.it == nil && $0.view == nil } }
    }

    func testTextCanBePicked() async throws {
        let address = "https://example.com/" + String(repeating: "abcdefghij/", count: 30) + "end"
        let (rig, tmux) = try await start("cat")
        _ = try run(tmux, "send-keys", "-t", "work", "-l", "see \(address) in src/main.rs:3")
        _ = try run(tmux, "send-keys", "-t", "work", "Enter")
        try await Task.sleep(for: .milliseconds(500))
        rig.main.pickText()
        let model = try XCTUnwrap(rig.main.picker)
        try await wait("read") { model.isComplete }
        XCTAssertEqual(model.selected, address)
        rig.main.handleFocusAction(.overlayNextChoice)
        try await wait("paths") { model.isComplete }
        rig.main.handleFocusAction(.overlayAlternative)
        XCTAssertNil(rig.main.picker)
        try await wait("inserted") { ((try? self.run(tmux, "capture-pane", "-p", "-t", "work")) ?? "").contains("\nsrc/main.rs:3") }
    }

    // MARK: Light and dark

    /// Windows whose programs write down what they get. One terminal shows them all, one after the other.
    @MainActor
    private struct Notes {
        let rig: Rig, tmux: String, run: (String, [String]) throws -> String
        var folder: String { URL(filePath: tmux).deletingLastPathComponent().path }

        func open(_ name: String) throws -> AgentItem {
            let ids = try run(tmux, ["new-window", "-d", "-t", "work", "-n", name, "-P", "-F", "#{pane_id} #{window_id}",
                                     "stty raw -echo; exec cat > \(folder)/\(name)"]).split(whereSeparator: \.isWhitespace).map(String.init)
            return AgentItem(
                key: "local:\(ids[0])",
                pane: PaneInfo(hostID: "local", hostLabel: "split", local: true, tmuxBin: tmux, paneID: ids[0], session: "work", windowIndex: 1, windowName: name, paneIndex: 0, fgCommand: "cat", cwd: "/tmp", windowID: ids[1]),
                provider: .shell, state: .idle, displayName: name
            )
        }

        func got(_ item: AgentItem) -> String { (try? String(contentsOfFile: "\(folder)/\(item.displayName)", encoding: .utf8)) ?? "" }

        /// As if the program had written it.
        func write(_ text: String, in item: AgentItem) throws {
            let tty = try run(tmux, ["display-message", "-p", "-t", item.pane.paneID, "#{pane_tty}"]).trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try run("/bin/sh", ["-c", "printf '\(text)' > \(tty)"])
        }

        func turn(_ isDark: Bool) { rig.factory.shells.controller.setColorScheme(isDark ? .dark : .light) }
    }

    private func notes(hasTheme: Bool = false) async throws -> Notes {
        let (rig, tmux) = try await start("cat", hasTheme: hasTheme)
        return Notes(rig: rig, tmux: tmux) { path, arguments in
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = pipe
            process.environment = ShellRunner.envWithoutTMUX(ProcessInfo.processInfo.environment)
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
    }

    @discardableResult
    private func show(_ item: AgentItem, in notes: Notes) async throws -> TmuxCCSlot {
        notes.rig.stage.previewTmuxItem(item)
        let slot = try XCTUnwrap(notes.rig.main.tabPool.previewSlotsByHost["local"] as? TmuxCCSlot)
        try await wait("\(item.displayName) is there") { slot.target.key == item.key && !slot.isLoading }
        try await Task.sleep(for: .milliseconds(500))
        return slot
    }

    func testTheNextPaneIsNotToldOfColoursThatItDidNotAskFor() async throws {
        let notes = try await notes(), first = try notes.open("first"), second = try notes.open("second")
        notes.turn(false)
        let slot = try await show(first, in: notes)
        try notes.write("\\033[?2031h", in: first)
        try await Task.sleep(for: .milliseconds(500))
        notes.turn(true)
        try await wait("the first is told") { notes.got(first).contains("\u{1B}[?997;") }
        let same = try await show(second, in: notes)
        XCTAssertTrue(same === slot)
        notes.turn(false)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(notes.got(second), "")

        try await show(first, in: notes)
        let before = notes.got(first).count
        notes.turn(true)
        try await wait("the first is told again") { notes.got(first).count > before }
        XCTAssertEqual(notes.got(second), "")
    }

    /// The program of the first pane asks while the terminal is leaving, and what it writes comes in pieces.
    func testAPaneThatStillWritesDoesNotAskForTheNext() async throws {
        let notes = try await notes(), first = try notes.open("first"), second = try notes.open("second")
        for _ in 0 ..< 3 {
            notes.turn(false)
            let slot = try await show(first, in: notes)
            // Output that was on its way already when the terminal began to leave.
            let output = try XCTUnwrap((slot.terminalView as? LinkTerminalView)?.output)
            output.leavePane()
            output.receive(Data("\u{1B}[?20".utf8))
            output.receive(Data("31h".utf8))
            try await show(second, in: notes)
            notes.turn(true)
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(notes.got(second), "")
    }

    /// The terminal still has megabytes of the first one to read, and all colours change meanwhile.
    func testAChangeForAllOnTheWayToTheNextPane() async throws {
        let notes = try await notes(), first = try notes.open("first"), second = try notes.open("second")
        // In small pieces, so that the change gets its turn between them.
        let slot = try await show(first, in: notes), some = Data(String(repeating: "x\r\n", count: 100).utf8)
        try notes.write("\\033[?2031h", in: first)
        try await Task.sleep(for: .milliseconds(500))
        let output = try XCTUnwrap((slot.terminalView as? LinkTerminalView)?.output)
        for _ in 0 ..< 60000 { output.receive(some) }
        notes.rig.stage.previewTmuxItem(second)
        for step in 0 ..< 100 {
            notes.turn(step.isMultiple(of: 2))
            try await Task.sleep(for: .milliseconds(10))
        }
        try await wait("all is read") { output.session.pendingOutputByteCount == 0 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(slot.target.key, second.key)
        XCTAssertEqual(notes.got(second), "")
    }

    /// The first pane is dark, all others are light.
    func testAPaneThatIsThereAgainHearsNothingWrong() async throws {
        let notes = try await notes(hasTheme: true), main = notes.rig.main, first = try notes.open("first"), second = try notes.open("second")
        main.applyThemeSelection(.preset("github-light"), isPreview: false)
        try await show(first, in: notes)
        try notes.write("\\033[?2031h", in: first)
        try await Task.sleep(for: .milliseconds(500))
        main.themeRegistry.tabThemes.set(.preset("github-dark"), for: try XCTUnwrap(main.tabPool.activeTab), among: main.tabPool.tabs)
        main.applyThemeSelection(.preset("github-light"), isPreview: false)
        try await wait("dark") { notes.got(first).hasSuffix("\u{1B}[?997;1n") }
        for _ in 0 ..< 3 {
            try await show(second, in: notes)
            let before = notes.got(first).count
            try await show(first, in: notes)
            XCTAssertFalse(notes.got(first).dropFirst(before).contains("997;2n"))
        }
        XCTAssertEqual(notes.got(second), "")
    }

    func testQuiet() async throws { try check(await reveals("cat")) }
    func testSteadyOutput() async throws {
        try check(await reveals("while :; do echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; sleep 0.01; done"))
    }

    private func isZoomed(_ tmux: String) throws -> Bool { try run(tmux, "display-message", "-p", "-t", "work", "#{window_zoomed_flag}").hasPrefix("1") }

    /// No pane has an old picture, tmux has the sizes of the views, and it is not told anything any more.
    private func settles(_ rig: Rig, _ what: String, panes: Int) async throws {
        try await wait("\(what): \(panes) panes") { rig.main.tabPool.activeSurfaceSlots().count == panes && rig.held.isEmpty && rig.check().isEmpty }
        try await Task.sleep(for: .milliseconds(700))
        let count = said().count { $0.contains("resize-window") }
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertEqual(said().count { $0.contains("resize-window") }, count, what)
        XCTAssertEqual(rig.main.tabPool.activeSurfaceSlots().count, panes, what)
        XCTAssertEqual(rig.check(), [], what)
        XCTAssertTrue(rig.held.isEmpty, what)
    }

    private func splitAndZoom(_ tmux: String, _ pane: String) throws {
        _ = try run(tmux, "split-window", "-h", "-t", "work:main", "cat")
        _ = try run(tmux, "select-pane", "-t", "work:main.\(pane)")
        _ = try run(tmux, "resize-pane", "-t", "work:main.\(pane)", "-Z")
    }

    func testAWindowThatIsZoomedAlready() async throws {
        let (rig, tmux) = try await start("cat") { try splitAndZoom($0, "0") }
        try await settles(rig, "opened", panes: 1)
        XCTAssertTrue(try isZoomed(tmux))
        rig.nudge()
        try await settles(rig, "another size", panes: 1)
        XCTAssertTrue(try isZoomed(tmux))
        rig.main.toggleActiveSplitZoom()
        try await settles(rig, "unzoomed", panes: 2)
        XCTAssertFalse(try isZoomed(tmux))
    }

    func testAPaneBehindAZoomedOne() async throws {
        let (rig, tmux) = try await start("cat") { try splitAndZoom($0, "1") }
        try await settles(rig, "opened", panes: 2)
        XCTAssertFalse(try isZoomed(tmux))
    }

    func testAZoomThatIsKeptByThePreviewAndTheTabAndGivenUpWithThem() async throws {
        let (rig, tmux) = try await start("cat") { try splitAndZoom($0, "0") }
        let pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab), item = try XCTUnwrap(tab.item)
        try await settles(rig, "opened", panes: 1)
        // More tabs than are kept alive.
        for number in 10 ..< 23 { rig.stage.commitTmuxItem(rig.item("p-\(number)")) }
        XCTAssertNil(tab.tmuxSlot)
        XCTAssertFalse(tab.isTmuxZoomed)
        rig.stage.activateTab(id: tab.id, focusTerminal: false)
        try await settles(rig, "alive again", panes: 1)
        XCTAssertTrue(tab.isTmuxZoomed)
        pool.closeTab(id: tab.id)
        rig.stage.previewTmuxItem(item)
        try await settles(rig, "preview", panes: 1)
        rig.stage.commitTmuxItem(item)
        rig.nudge()
        try await settles(rig, "kept", panes: 1)
        XCTAssertTrue(try isZoomed(tmux))
    }

    /// The app is busy when tmux answers what the layout is, and by the time it listens for changes there has been one.
    func testAPaneThatComesWhileTheTabOpens() async throws {
        let (rig, tmux) = try await start("cat")
        for round in 0 ..< 5 {
            let ids = try run(tmux, "new-window", "-d", "-P", "-F", "#{pane_id} #{window_id}", "-t", "work", "-n", "w\(round)", "cat").split(whereSeparator: \.isWhitespace).map(String.init)
            var item = try XCTUnwrap(rig.main.tabPool.tabs.first?.item)
            item.key = "local:\(ids[0])"
            item.pane.paneID = ids[0]
            item.pane.windowID = ids[1]
            item.pane.windowName = "w\(round)"
            let log = URL(filePath: tmux).deletingLastPathComponent().appending(path: "said"), pane = ids[0]
            let split = Task.detached {
                let file = try FileHandle(forReadingFrom: log)
                _ = try file.seekToEnd()
                var text = ""
                for _ in 0 ..< 5000 {
                    text += try String(decoding: file.readToEnd() ?? Data(), as: UTF8.self)
                    if text.split(separator: "\n").contains(where: { $0.contains("-t \(pane) ") && $0.contains("#{window_layout}") }) { break }
                    usleep(500)
                }
                let process = Process()
                process.executableURL = URL(filePath: tmux)
                process.arguments = ["split-window", "-h", "-t", pane, "cat"]
                process.standardOutput = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
            }
            rig.stage.commitTmuxItem(item)
            for _ in 0 ..< 40 {
                usleep(40_000)
                try await Task.sleep(for: .milliseconds(1))
            }
            try await split.value
            try await Task.sleep(for: .milliseconds(1200))
            XCTAssertEqual(rig.main.tabPool.activeTab?.paneCount, 2, "round \(round)")
        }
    }

    /// The pane that gets the room gets the focus, also in tmux, and whether it is closed here or there.
    func testFocusAfterClosing() async throws {
        let (rig, tmux) = try await start("cat")
        func panes(_ format: String) throws -> [String] { try run(tmux, "list-panes", "-t", "work:main", "-F", format).split(separator: "\n").map(String.init) }
        // Where to split and how, the closed one, those before it in the order of use, and the one that gets the focus. By the index.
        let cases: [(name: String, splits: [(Int, String)], closings: [(closed: Int, before: Int, heir: Int)])] = [
            ("2 x 2", [(0, "-h"), (0, "-v"), (2, "-v")], [(0, 2, 1), (1, 2, 0), (2, 0, 3), (3, 0, 2)]),
            ("three columns", [(0, "-h"), (1, "-h")], [(0, 2, 1), (1, 0, 2), (2, 0, 1)]),
            ("one left, two right", [(0, "-h"), (1, "-v")], [(0, 1, 1), (0, 2, 2), (1, 0, 2), (2, 0, 1)]),
            ("two left, one right", [(0, "-h"), (0, "-v")], [(0, 2, 1), (1, 2, 0), (2, 0, 0), (2, 1, 1)]),
        ]
        for (name, splits, closings) in cases {
            for (number, (closed, before, heir)) in closings.enumerated() {
                let isHere = number % 2 == 0, note = "\(name): closing \(closed) \(isHere ? "here" : "in tmux")"
                for (at, way) in splits { _ = try run(tmux, "split-window", way, "-t", "work:main.\(at)", "cat") }
                let count = splits.count + 1, ids = try panes("#{pane_id}"), pool = rig.main.tabPool
                try await wait("\(note): \(count) panes") { pool.activeTab?.paneCount == count }
                let tab = try XCTUnwrap(pool.activeTab)
                for pane in [before, closed] {
                    pool.focusTmuxPane(paneID: ids[pane], in: tab.id)
                    try await Task.sleep(for: .milliseconds(60))
                }
                var focus: [String] = []
                if isHere { rig.main.closeActiveSplitPane() } else { _ = try run(tmux, "kill-pane", "-t", ids[closed]) }
                for _ in 0 ..< 60 {
                    if let now = tab.tmuxSplitTree?.focusedPaneID ?? tab.tmuxSlot?.target.pane.paneID, focus.last != now { focus.append(now) }
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(focus.filter { $0 != ids[closed] }, [ids[heir]], note)
                XCTAssertEqual(tab.paneCount, count - 1, note)
                XCTAssertEqual(try panes("#{pane_active} #{pane_id}").filter { $0.hasPrefix("1") }, ["1 " + ids[heir]], "\(note), in tmux")
                _ = try run(tmux, "kill-pane", "-a", "-t", ids[heir])
                try await wait("\(note): one pane") { pool.activeTab?.paneCount == 1 }
            }
        }
    }

    /// Behind a zoomed pane are others. They stay when it is closed here, or when its program ends.
    func testClosingAZoomedPane() async throws {
        let (rig, tmux) = try await start("cat")
        func panes(_ format: String) throws -> [String] { try run(tmux, "list-panes", "-t", "work:main", "-F", format).split(separator: "\n").map(String.init) }
        let pool = rig.main.tabPool, tabID = try XCTUnwrap(pool.activeTabID)
        // One beside two that are one above the other. The first one was used last before.
        for (count, closed, heir) in [(2, 0, 1), (2, 1, 0), (3, 1, 2), (3, 0, 2)] {
            for isHere in [true, false] {
                let note = "\(closed) of \(count), \(isHere ? "here" : "in tmux")"
                _ = try run(tmux, "split-window", "-h", "-t", "work:main.0", "cat")
                if count == 3 { _ = try run(tmux, "split-window", "-v", "-t", "work:main.1", "cat") }
                try await wait("\(note): \(count) panes") { pool.activeTab?.paneCount == count }
                let ids = try panes("#{pane_id}"), tab = try XCTUnwrap(pool.activeTab)
                for pane in [heir, closed] {
                    pool.focusTmuxPane(paneID: ids[pane], in: tab.id)
                    try await Task.sleep(for: .milliseconds(80))
                }
                rig.main.toggleActiveSplitZoom()
                try await wait("\(note): zoomed") { (try? self.isZoomed(tmux)) == true && pool.activeSurfaceSlots().count == 1 }
                try await Task.sleep(for: .milliseconds(300))
                if isHere { rig.main.closeActiveSplitPane() } else { _ = try run(tmux, "send-keys", "-t", ids[closed], "C-d") }
                try await wait("\(note): it is gone") { (try? panes("#{pane_id}").count) == count - 1 }
                try await settles(rig, note, panes: count - 1)
                XCTAssertEqual(pool.activeTabID, tabID, note)
                XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID ?? pool.activeSlot(for: tab).flatMap { $0 as? TmuxCCSlot }?.target.pane.paneID, ids[heir], note)
                XCTAssertEqual(try panes("#{pane_active} #{pane_id}").filter { $0.hasPrefix("1") }, ["1 " + ids[heir]], "\(note), in tmux")
                XCTAssertFalse(try isZoomed(tmux), note)
                _ = try run(tmux, "kill-pane", "-a", "-t", ids[heir])
                try await wait("\(note): one pane") { pool.activeTab?.paneCount == 1 }
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// tmux does not close it, so it is there again.
    func testAPaneThatTmuxDoesNotClose() async throws {
        let (rig, tmux) = try await start("cat"), pool = rig.main.tabPool
        _ = try run(tmux, "split-window", "-h", "-t", "work:main", "cat")
        try await settles(rig, "split", panes: 2)
        _ = try run(tmux, "set-option", "-s", "command-alias[100]", "kill-pane=display-message -t nosuch x")
        rig.main.closeActiveSplitPane()
        XCTAssertEqual(pool.activeTab?.paneCount, 1, "at once")
        try await wait("it comes back") { pool.activeTab?.paneCount == 2 }
        try await settles(rig, "back", panes: 2)
        _ = try run(tmux, "set-option", "-su", "command-alias[100]")
        rig.main.closeActiveSplitPane()
        try await settles(rig, "closed", panes: 1)
    }

    /// What is on the screen, what gets the keys, and what would be closed are the same pane, and tmux has it too.
    /// The pane can be narrower than the word (-J).
    private func agrees(_ rig: Rig, _ tmux: String, _ note: String, line: UInt = #line) async throws {
        let pool = rig.main.tabPool, tab = try XCTUnwrap(pool.activeTab)
        let slot = try XCTUnwrap(pool.activeSlot(for: tab) as? TmuxCCSlot), pane = slot.target.pane.paneID
        XCTAssertEqual(tab.split.wholeTree?.focusedPaneID ?? pane, pane, "\(note): the one to be closed", line: line)
        XCTAssertEqual(tab.itemKey.map { key in pool.activeSurfaceSlots().contains { ($0 as? TmuxCCSlot)?.target.key == key } }, true, "\(note): the tab goes by one that is seen", line: line)
        if try isZoomed(tmux) {
            XCTAssertEqual(try run(tmux, "display-message", "-p", "-t", "work:main", "#{pane_id}").trimmingCharacters(in: .whitespacesAndNewlines), pane, "\(note): the zoomed one", line: line)
        }
        XCTAssertTrue(slot.nsView?.window != nil && slot.nsView?.isHiddenOrHasHiddenAncestor == false, "\(note): on the screen", line: line)
        let word = "w\(UUID().uuidString.prefix(6))"
        slot.sendInput(Data("\(word)\r".utf8))
        try await wait("\(note): the keys") { (try? self.run(tmux, "capture-pane", "-p", "-J", "-t", pane).contains(word)) == true }
    }

    /// tmux does not close the zoomed pane, so it is there again, and all of Nekox knows it.
    func testAZoomedPaneThatTmuxDoesNotClose() async throws {
        for count in [2, 3] {
            let (rig, tmux) = try await start("cat"), pool = rig.main.tabPool
            for number in 2 ... count {
                _ = try run(tmux, "split-window", "-h", "-t", "work:main", "cat")
                try await settles(rig, "split", panes: number)
            }
            rig.main.toggleActiveSplitZoom()
            try await settles(rig, "zoomed", panes: 1)
            try await agrees(rig, tmux, "\(count), zoomed")
            _ = try run(tmux, "set-option", "-s", "command-alias[100]", "kill-pane=display-message -t nosuch x")
            rig.main.closeActiveSplitPane()
            try await sleep(1500)
            try await agrees(rig, tmux, "\(count), refused")
            _ = try run(tmux, "set-option", "-su", "command-alias[100]")
            let closed = try XCTUnwrap(pool.activeTab.flatMap { pool.activeSlot(for: $0) } as? TmuxCCSlot).target.pane.paneID
            rig.main.closeActiveSplitPane()
            try await settles(rig, "closed", panes: count - 1)
            XCTAssertFalse(try run(tmux, "list-panes", "-t", "work:main", "-F", "#{pane_id}").split(separator: "\n").contains(Substring(closed)))
            try await agrees(rig, tmux, "\(count), closed")
        }
    }

    /// Somebody at another device zooms another pane of the window.
    func testAnotherPaneIsZoomed() async throws {
        let (rig, tmux) = try await start("cat")
        _ = try run(tmux, "split-window", "-h", "-t", "work:main", "cat")
        try await settles(rig, "split", panes: 2)
        rig.main.toggleActiveSplitZoom()
        try await settles(rig, "zoomed", panes: 1)
        for round in 0 ..< 3 {
            let before = try run(tmux, "display-message", "-p", "-t", "work:main", "#{pane_id}")
            _ = try run(tmux, "select-pane", "-Z", "-t", "work:main.+")
            XCTAssertNotEqual(try run(tmux, "display-message", "-p", "-t", "work:main", "#{pane_id}"), before)
            XCTAssertTrue(try isZoomed(tmux))
            try await settles(rig, "round \(round)", panes: 1)
            try await agrees(rig, tmux, "round \(round)")
        }
        rig.main.toggleActiveSplitZoom()
        try await settles(rig, "unzoomed", panes: 2)
        try await agrees(rig, tmux, "unzoomed")
    }

    private func sleep(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    func testTmuxIsNotAskedAgainAndAgain() async throws {
        let (rig, _) = try await start("cat")
        let slot = try XCTUnwrap(rig.main.tabPool.activeSurfaceSlots().first as? TmuxCCSlot)
        func count(_ part: String) -> Int { said().count { $0.contains(part) } }
        let asked = count("#{pane_width}x"), painted = count("capture-pane")
        slot.syncViewportNowAndRehydrate()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertLessThanOrEqual(count("#{pane_width}x") - asked, 2)
        let once = count("capture-pane") - painted
        for _ in 0 ..< 5 {
            slot.syncViewportNowAndRehydrate()
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(count("capture-pane") - painted, once * 2, "only for the last")
    }

    func testADragThatBeginsBeforeTheAnswerSendsNothingOnTheWay() async throws {
        let (rig, _) = try await start("cat")
        func sizes() -> [String] { said().filter { $0.contains("resize-window") } }
        let window = try XCTUnwrap(rig.main.window)
        rig.nudge()
        try await Task.sleep(for: .milliseconds(30))
        let before = sizes()
        for step in 0 ..< 25 {
            rig.stage.beginInteractiveStageReflow(debounceMs: 90)
            window.setContentSize(NSSize(width: 1000 - step * 12, height: 650))
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(sizes(), before)
        try await settles(rig, "after it", panes: 1)
        XCTAssertGreaterThan(sizes().count, before.count)
    }

    private func check(_ found: [Step: [Reveal]]) throws {
        for (step, all) in found {
            XCTAssertTrue(all.allSatisfy { (0 ..< 900).contains($0.start) }, "\(step): \(all.map(\.start))")
            XCTAssertEqual(all.flatMap(\.unfinished), [], "\(step)")
        }
    }
}
