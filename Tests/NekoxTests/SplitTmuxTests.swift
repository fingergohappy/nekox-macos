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
        override func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle { makeControlModePaneSlot(item: item, deckID: deckID)! }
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

    private func start(_ command: String) async throws -> (Rig, tmux: String) {
        let own = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/tmux").path
        guard let binary = ShellRunner.findExecutable(named: "tmux") ?? (FileManager.default.isExecutableFile(atPath: own) ? own : nil) else { throw XCTSkip("no tmux") }
        let folder = URL(filePath: "/tmp/nx-split-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmux = folder.appending(path: "tmux").path
        try Data("#!/bin/sh\nexec \(ShellRunner.shellQuote(binary)) -S \(folder.path)/socket -f /dev/null \"$@\"\n".utf8).write(to: URL(filePath: tmux))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmux)
        _ = try run(tmux, "new-session", "-d", "-s", "work", "-n", "main", command)
        _ = try run(tmux, "set-option", "-g", "default-command", command)
        let ids = try run(tmux, "list-panes", "-t", "work", "-F", "#{pane_id} #{window_id}").split(whereSeparator: \.isWhitespace).map(String.init)
        let host = HostConfig(id: "local", label: "split", local: true, tmuxBin: tmux)
        let factory = TmuxFactory(host: host, folder: folder.path)
        let item = AgentItem(
            key: "local:\(ids[0])",
            pane: PaneInfo(hostID: "local", hostLabel: "split", local: true, tmuxBin: tmux, paneID: ids[0], session: "work", windowIndex: 0, windowName: "main", paneIndex: 0, cwd: "/tmp", windowID: ids[1]),
            provider: .shell, state: .idle, displayName: "main"
        )
        let rig = try Rig(factory: factory, item: item)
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
            for step in [Step.split, .close] {
                found[step, default: []].append(try await follow(rig) { try? take(step, rig, tmux) })
                try await wait("tmux has the size") { rig.check().isEmpty }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        return found
    }

    func testQuiet() async throws { try check(await reveals("cat")) }
    func testSteadyOutput() async throws {
        try check(await reveals("while :; do echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; sleep 0.01; done"))
    }

    private func check(_ found: [Step: [Reveal]]) throws {
        for (step, all) in found {
            XCTAssertTrue(all.allSatisfy { (0 ..< 900).contains($0.start) }, "\(step): \(all.map(\.start))")
            XCTAssertEqual(all.flatMap(\.unfinished), [], "\(step)")
        }
    }
}
