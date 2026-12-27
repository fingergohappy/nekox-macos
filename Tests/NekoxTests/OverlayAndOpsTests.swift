import AppKit
import Foundation
import GhosttyTheme
import SwiftUI
@testable import Nekox
import XCTest

@MainActor
private final class OpsMockSlot: TmuxSlotHandle {
    let id = UUID()
    let kind: TerminalBackendKind
    let deckID: String
    private(set) var target: AgentItem
    private(set) var title: String
    private(set) var workingDirectory: String?
    private(set) var isRunning = false
    private(set) var isLoading = false
    let nsView: NSView? = nil

    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onLoadingChange: ((Bool) -> Void)?
    var onHoverLinkChange: ((String?) -> Void)?

    private(set) var terminateCount = 0

    init(kind: TerminalBackendKind, target: AgentItem, deckID: String = "") {
        self.kind = kind
        self.target = target
        self.title = target.displayName
        self.workingDirectory = target.pane.cwd
        self.deckID = deckID
    }

    func start() throws { isRunning = true }
    func setVisible(_: Bool) {}
    func fitToSize() {}
    func focus(in _: NSWindow?) {}
    func sendInput(_: Data) {}
    func terminate() {
        terminateCount += 1
        isRunning = false
    }
    func switchTarget(to item: AgentItem) async {
        target = item
        title = item.displayName
    }
    func updateMetadata(from item: AgentItem) {
        target = item
        title = item.displayName
    }
}

@MainActor
private final class OpsMockSlotFactory: TabSurfaceSlotFactory {
    var createdTmuxSlots: [OpsMockSlot] = []

    func makeLocalSlot(workingDirectory _: String?, initialTitle: String) -> any SurfaceSlotHandle {
        let placeholder = AgentItem(
            key: "local:%0",
            pane: PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%0", session: "local"),
            provider: .shell,
            state: .idle,
            displayName: initialTitle
        )
        return OpsMockSlot(kind: .localNative, target: placeholder)
    }

    func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle {
        let slot = OpsMockSlot(kind: .remoteTmux, target: item, deckID: deckID)
        createdTmuxSlots.append(slot)
        return slot
    }
}

@MainActor
final class OverlayAndOpsTests: XCTestCase {
    private func makeFixtureState(hiddenStore: HiddenStore = HiddenStore()) -> AppState {
        let localHost = HostConfig(id: "local", label: "mac", local: true)
        let remoteHost = HostConfig(id: "linux", label: "linux", ssh: "linux")
        let cfg = NekoxConfig(hosts: [localHost, remoteHost], showBareShells: true)
        let state = AppState(config: cfg, hiddenStore: hiddenStore)

        state.snapshots = [
            HostSnapshot(host: localHost, online: true, items: [
                AgentItem(
                    key: "local:%1",
                    pane: PaneInfo(
                        hostID: "local", hostLabel: "mac", local: true,
                        paneID: "%1", session: "api", windowIndex: 0, windowName: "claude",
                        paneIndex: 0, fgCommand: "claude", cwd: "/tmp/api"
                    ),
                    provider: .claude,
                    state: .waiting,
                    displayName: "鉴权链路",
                    dirName: "api",
                    summary: "等待确认迁表 SQL"
                ),
                AgentItem(
                    key: "local:%2",
                    pane: PaneInfo(
                        hostID: "local", hostLabel: "mac", local: true,
                        paneID: "%2", session: "api", windowIndex: 1, windowName: "zsh",
                        paneIndex: 0, fgCommand: "zsh", cwd: "/tmp/api"
                    ),
                    provider: .shell,
                    state: .idle,
                    displayName: "zsh · 支付旧日志",
                    dirName: "api"
                ),
            ]),
            HostSnapshot(host: remoteHost, online: true, items: [
                AgentItem(
                    key: "linux:%14",
                    pane: PaneInfo(
                        hostID: "linux", hostLabel: "linux", ssh: "linux",
                        paneID: "%14", session: "work", windowIndex: 2, windowName: "codex",
                        paneIndex: 0, fgCommand: "codex", cwd: "/tmp/work"
                    ),
                    provider: .codex,
                    state: .running,
                    displayName: "支付重构 · 鉴权",
                    dirName: "work",
                    summary: "正在跑单测 14/18"
                ),
                AgentItem(
                    key: "linux:%19",
                    pane: PaneInfo(
                        hostID: "linux", hostLabel: "linux", ssh: "linux",
                        paneID: "%19", session: "sandbox", windowIndex: 0, windowName: "opencode",
                        paneIndex: 0, fgCommand: "opencode", cwd: "/tmp/sandbox"
                    ),
                    provider: .opencode,
                    state: .idle,
                    displayName: "临时压测环境",
                    dirName: "sandbox"
                ),
            ]),
        ]
        return state
    }

    // MARK: - SearchPalette

    func testSearchMatcherChineseEnglishMultiTokenAndHiddenInclusion() {
        let state = makeFixtureState()
        let items = state.projection.allItems
        let candidates = items.map { item in
            ProjectedItem(
                item: item,
                hiddenReason: item.key == "local:%2" ? .pane : nil,
                isPinned: item.key == "linux:%14"
            )
        }

        // Chinese match excludes hidden item when includeHidden == false.
        let zhVisible = SearchMatcher.filter(items: candidates, query: "支付", includeHidden: false)
        XCTAssertEqual(zhVisible.map(\.id), ["linux:%14"])
        let firstTitle = zhVisible[0].projected.item.displayName
        XCTAssertEqual(zhVisible[0].titleMatchRanges.map { String(firstTitle[$0]) }, ["支付"])

        // Hidden item is returned when includeHidden == true.
        let zhWithHidden = SearchMatcher.filter(items: candidates, query: "支付", includeHidden: true)
        XCTAssertEqual(zhWithHidden.map(\.id), ["linux:%14", "local:%2"])

        // Host + pane ID + multi-token match.
        let paneMatch = SearchMatcher.filter(items: candidates, query: "%19", includeHidden: false)
        XCTAssertEqual(paneMatch.map(\.id), ["linux:%19"])

        let multiToken = SearchMatcher.filter(items: candidates, query: "linux 鉴权", includeHidden: false)
        XCTAssertEqual(multiToken.map(\.id), ["linux:%14"])

        let fuzzyEnglish = SearchMatcher.filter(items: candidates, query: "codex", includeHidden: false)
        XCTAssertEqual(fuzzyEnglish.map(\.id), ["linux:%14"])

        // SearchPaletteModel jumpNextAttention cycles to waiting/done entries.
        let model = SearchPaletteModel(items: candidates, includeHidden: false, showBareShells: true)
        XCTAssertEqual(model.selectedItem()?.key, "local:%1")
        model.moveDown()
        XCTAssertNotEqual(model.selectedItem()?.key, "local:%1")
        model.jumpNextAttention()
        XCTAssertEqual(model.selectedItem()?.key, "local:%1")
    }

    // MARK: - Sidebar Hide / Undo / Peek Hidden

    func testSidebarHideUndoPeekAndUnhide() {
        let state = makeFixtureState()
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        // Collapse linux host so auto-expand can be verified during peek.
        state.hiddenStore.setHostCollapsed("linux", collapsed: true)
        nav.sync(with: state.projection)

        // Hide pane local:%2 via `h`.
        _ = nav.selectRow(id: "item:local:%2")
        let hideCmd = nav.handleHideOrUnhide(appState: state, persist: false)
        XCTAssertEqual(hideCmd, .stateChanged)
        XCTAssertTrue(state.hiddenStore.isItemHidden(state.snapshots[0].items[1]).hidden)
        XCTAssertFalse(nav.rows.contains(where: { $0.agentItem?.key == "local:%2" }))

        // Undo via `u` restores visibility and selects the restored item.
        let undoCmd = nav.handleUndoHide(appState: state, persist: false)
        XCTAssertEqual(undoCmd, .stateChanged)
        XCTAssertEqual(nav.selectedItem?.key, "local:%2")

        // Hide a pane inside collapsed linux:sandbox session, then toggle `H`.
        _ = state.hiddenStore.addRule(.pane, value: "linux:%19")
        nav.sync(with: state.projection)
        XCTAssertFalse(nav.rows.contains(where: { $0.agentItem?.key == "linux:%19" }))

        let peekCmd = nav.handleTogglePeekHidden(appState: state)
        XCTAssertTrue(state.peekHidden)
        if case let .preview(item) = peekCmd {
            XCTAssertEqual(item.key, "linux:%19")
        } else {
            XCTFail("Expected peekHidden to jump and preview first hidden item, got \(peekCmd)")
        }
        XCTAssertEqual(nav.selectedItem?.key, "linux:%19")

        // In peekHidden mode, `h` unhides the selected hidden item.
        _ = nav.handleHideOrUnhide(appState: state, persist: false)
        XCTAssertFalse(state.hiddenStore.isItemHidden(state.snapshots[1].items[1]).hidden)

        // Toggle `H` off restores normal mode.
        _ = nav.handleTogglePeekHidden(appState: state)
        XCTAssertFalse(state.peekHidden)
    }

    // MARK: - HiddenManagerModel

    func testHiddenManagerQuickAddDeleteClearAndPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-m5-hidden-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let hiddenURL = tempDir.appendingPathComponent("hidden.json")
        let state = makeFixtureState(hiddenStore: HiddenStore(fileURL: hiddenURL))
        let nav = SidebarNavigationModel()
        nav.sync(with: state.projection)

        _ = nav.selectRow(id: "item:local:%2")
        let ctx = HiddenQuickAddContext.from(row: nav.selectedRow)
        let manager = HiddenManagerModel(store: state.hiddenStore, quickAddContext: ctx)

        XCTAssertTrue(manager.quickAdd(.pane, in: state, persist: true))
        XCTAssertTrue(manager.quickAdd(.session, in: state, persist: true))
        XCTAssertTrue(manager.quickAdd(.host, in: state, persist: true))
        XCTAssertTrue(manager.quickAdd(.provider, in: state, persist: true))
        XCTAssertEqual(manager.rules.count, 4)
        // `quickAdd` selects the newly added rule (provider is last -> index 3).
        XCTAssertEqual(manager.selectedIndex, 3)

        manager.moveUp()
        XCTAssertEqual(manager.selectedIndex, 2)
        manager.moveDown()
        XCTAssertEqual(manager.selectedIndex, 3)

        XCTAssertTrue(manager.deleteSelected(in: state, persist: true))
        XCTAssertEqual(manager.rules.count, 3)

        let reloaded = try HiddenStore.load(from: hiddenURL)
        XCTAssertEqual(reloaded.count, 3)

        manager.clearAll(in: state, persist: true)
        XCTAssertEqual(manager.rules.count, 0)
        let reloadedAfterClear = try HiddenStore.load(from: hiddenURL)
        XCTAssertEqual(reloadedAfterClear.count, 0)
    }

    // MARK: - ProcessTreePreview & TabSurfacePool.closeTabs

    func testProcessTreePreviewBuildsDescendantsAndOrphans() {
        let nodes = [
            ProcNode(pid: 100, ppid: 1, stat: "Ss+", tty: "ttys004", comm: "zsh", args: "-zsh"),
            ProcNode(pid: 120, ppid: 100, stat: "S+", tty: "ttys004", comm: "node", args: "node scripts/watch.mjs"),
            ProcNode(pid: 135, ppid: 120, stat: "S+", tty: "ttys004", comm: "vitest", args: "vitest --watch"),
            ProcNode(pid: 190, ppid: 1, stat: "S", tty: "/dev/ttys004", comm: "tail", args: "tail -f app.log"),
            ProcNode(pid: 999, ppid: 1, stat: "S+", tty: "ttys099", comm: "other", args: "other"),
        ]

        let preview = ProcessTreePreview.build(panePID: 100, paneTTY: "/dev/ttys004", nodes: nodes)
        XCTAssertEqual(preview.totalCount, 4)
        XCTAssertEqual(preview.entries.map(\.pid), [100, 120, 135, 190])
        XCTAssertEqual(preview.entries.map(\.depth), [0, 1, 2, 1])
        XCTAssertFalse(preview.entries[0].isOrphan)
        XCTAssertTrue(preview.entries[3].isOrphan)

        let fallback = ProcessTreePreview.build(panePID: 555, paneTTY: "pts/2", nodes: [], fallbackCommand: "codex")
        XCTAssertEqual(fallback.totalCount, 1)
        XCTAssertEqual(fallback.entries.first?.comm, "codex")
    }

    func testKillConfirmModel() {
        let host = HostConfig(id: "linux", label: "linux", ssh: "linux")
        let item = AgentItem(
            key: "linux:%14",
            pane: PaneInfo(
                hostID: "linux", hostLabel: "linux", ssh: "linux",
                paneID: "%14", session: "work", windowIndex: 2, windowName: "codex",
                paneIndex: 1, fgCommand: "codex", cwd: "/tmp/work"
            ),
            provider: .codex,
            state: .running,
            displayName: "Codex Worker"
        )
        let model = KillConfirmModel(item: item, host: host)
        XCTAssertEqual(model.name, "Codex Worker")
        XCTAssertEqual(model.place, "linux / work")
        XCTAssertEqual(model.stateTitle, L10n.s("工作中", "Working"))
        model.toggleProcesses()
        XCTAssertFalse(model.showsProcesses, "there is nothing to show yet")

        model.preview = ProcessTreePreview.build(
            panePID: 100,
            paneTTY: "/dev/ttys004",
            nodes: [
                ProcNode(pid: 100, ppid: 1, stat: "Ss+", tty: "ttys004", comm: "zsh", args: "-zsh"),
                ProcNode(pid: 120, ppid: 100, stat: "S+", tty: "ttys004", comm: "codex", args: "codex"),
            ]
        )
        model.toggleProcesses()
        XCTAssertTrue(model.showsProcesses)
        model.toggleProcesses()
        XCTAssertFalse(model.showsProcesses)
    }

    func testTheCloseButtonCanBeReadInEveryTheme() {
        for theme in ThemePresets.allPresets {
            XCTAssertGreaterThan(theme.textOnDanger.contrastRatio(against: theme.stateDanger), 3, theme.name)
        }
    }

    func testCloseTabsMatchingItemKeyClosesCommittedAndPreview() {
        let factory = OpsMockSlotFactory()
        let pool = TabSurfacePool(slotFactory: factory)
        let state = makeFixtureState()
        let itemA = state.snapshots[0].items[0]
        let itemB = state.snapshots[1].items[0]

        _ = pool.commit(item: itemA, activate: true)
        _ = pool.preview(item: itemB)
        XCTAssertEqual(pool.tabs.count, 2)

        pool.closeTabs(matchingItemKey: itemA.key)
        XCTAssertEqual(pool.tabs.count, 1)
        XCTAssertEqual(pool.tabs.first?.itemKey, itemB.key)

        pool.closeTabs(matchingItemKey: itemB.key)
        XCTAssertTrue(pool.tabs.isEmpty)
    }

    // MARK: - NotificationEvaluator & Runtime Guard

    func testNotificationEvaluatorEdgeTriggerMuteAndActiveSuppression() {
        let basePane = PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "%14", session: "work")
        let otherPane = PaneInfo(hostID: "local", hostLabel: "mac", local: true, paneID: "%1", session: "api")

        func makeAgent(key: String, pane: PaneInfo, state: AgentState, unreadDone: Bool = false) -> AgentItem {
            AgentItem(
                key: key,
                pane: pane,
                provider: .claude,
                state: state,
                unreadDone: unreadDone,
                displayName: "task",
                summary: "summary"
            )
        }

        var evaluator = NotificationEvaluator()
        evaluator.prime(items: [
            makeAgent(key: "linux:%14", pane: basePane, state: .running),
            makeAgent(key: "local:%1", pane: otherPane, state: .idle),
        ])

        // Transition to waiting -> emits exactly one event.
        let e1 = evaluator.evaluate(
            items: [
                makeAgent(key: "linux:%14", pane: basePane, state: .waiting),
                makeAgent(key: "local:%1", pane: otherPane, state: .idle),
            ],
            isMuted: false,
            activeKey: "local:%1",
            isAppActive: true
        )
        XCTAssertEqual(e1.count, 1)
        XCTAssertEqual(e1[0].itemKey, "linux:%14")
        XCTAssertEqual(e1[0].reason, .waiting)

        // Steady-state repeated poll -> zero duplicate notifications.
        let e2 = evaluator.evaluate(
            items: [
                makeAgent(key: "linux:%14", pane: basePane, state: .waiting),
                makeAgent(key: "local:%1", pane: otherPane, state: .idle),
            ],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertTrue(e2.isEmpty)

        // Transition to unreadDone on foreground active pane -> suppressed while app is active.
        let e3 = evaluator.evaluate(
            items: [
                makeAgent(key: "linux:%14", pane: basePane, state: .running),
                makeAgent(key: "local:%1", pane: otherPane, state: .done, unreadDone: true),
            ],
            isMuted: false,
            activeKey: "local:%1",
            isAppActive: true
        )
        XCTAssertTrue(e3.isEmpty)

        // Transition to unreadDone on background pane while muted -> suppressed, AND unmuting does not replay.
        let e4 = evaluator.evaluate(
            items: [
                makeAgent(key: "linux:%14", pane: basePane, state: .done, unreadDone: true),
                makeAgent(key: "local:%1", pane: otherPane, state: .idle),
            ],
            isMuted: true,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertTrue(e4.isEmpty)

        let e5 = evaluator.evaluate(
            items: [
                makeAgent(key: "linux:%14", pane: basePane, state: .done, unreadDone: true),
                makeAgent(key: "local:%1", pane: otherPane, state: .idle),
            ],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertTrue(e5.isEmpty)

        // Reset to running then back to waiting -> triggers again!
        _ = evaluator.evaluate(
            items: [makeAgent(key: "linux:%14", pane: basePane, state: .running)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        let e6 = evaluator.evaluate(
            items: [makeAgent(key: "linux:%14", pane: basePane, state: .waiting)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertEqual(e6.count, 1)
        XCTAssertEqual(e6[0].reason, .waiting)

        // Guard rejects XCTest and non-.app bundles.
        XCTAssertFalse(NotificationManager.canUseSystemNotificationCenter(
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
            bundleIdentifier: "com.nekox.app",
            bundleURL: URL(fileURLWithPath: "/Applications/Nekox.app")
        ))
        XCTAssertFalse(NotificationManager.canUseSystemNotificationCenter(
            environment: [:],
            bundleIdentifier: nil,
            bundleURL: URL(fileURLWithPath: "/Applications/Nekox.app")
        ))
        XCTAssertFalse(NotificationManager.canUseSystemNotificationCenter(
            environment: [:],
            bundleIdentifier: "com.nekox.cli",
            bundleURL: URL(fileURLWithPath: "/usr/local/bin/nekox")
        ))
        XCTAssertTrue(NotificationManager.canUseSystemNotificationCenter(
            environment: [:],
            bundleIdentifier: "com.nekox.app",
            bundleURL: URL(fileURLWithPath: "/Applications/Nekox.app")
        ))

        // Extract target itemKey from userInfo or fall back to request identifier prefix.
        XCTAssertEqual(
            NotificationManager.extractItemKey(
                userInfo: ["itemKey": "mini:p-123"],
                identifier: "nekox.test.abc"
            ),
            "mini:p-123"
        )
        XCTAssertEqual(
            NotificationManager.extractItemKey(
                userInfo: [:],
                identifier: "nekox.waiting.linux:%42"
            ),
            "linux:%42"
        )
        XCTAssertEqual(
            NotificationManager.extractItemKey(
                userInfo: [:],
                identifier: "nekox.unreadDone.mac:p-99"
            ),
            "mac:p-99"
        )
        XCTAssertNil(
            NotificationManager.extractItemKey(
                userInfo: [:],
                identifier: "nekox.test.123"
            )
        )
    }

    func testNotificationEvaluatorOfflineFlapAndDoneRevDedup() {
        let remotePane = PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "p-10", session: "work")

        func makeAgent(state: AgentState, unreadDone: Bool, doneRev: UInt64) -> AgentItem {
            var pane = remotePane
            pane.doneRev = doneRev
            return AgentItem(
                key: "linux:p-10",
                pane: pane,
                provider: .agy,
                state: state,
                unreadDone: unreadDone,
                displayName: "worker",
                summary: "done summary"
            )
        }

        var evaluator = NotificationEvaluator()
        evaluator.prime(items: [makeAgent(state: .running, unreadDone: false, doneRev: 4)])

        // New completion (doneRev 5) -> emits once.
        let first = evaluator.evaluate(
            items: [makeAgent(state: .done, unreadDone: true, doneRev: 5)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].reason, .unreadDone)

        // Host goes offline (stale or empty) -> previous state must be preserved.
        let offlineEmpty = evaluator.evaluate(
            items: [],
            isMuted: false,
            activeKey: nil,
            isAppActive: false,
            offlineHostIDs: Set(["linux"])
        )
        XCTAssertTrue(offlineEmpty.isEmpty)

        // Host returns online with same doneRev 5 -> zero duplicate notifications.
        let afterOfflineFlap = evaluator.evaluate(
            items: [makeAgent(state: .done, unreadDone: true, doneRev: 5)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertTrue(afterOfflineFlap.isEmpty)

        // Pane briefly disappears even while host looks online, then reappears with same doneRev 5 -> zero duplicates.
        _ = evaluator.evaluate(items: [], isMuted: false, activeKey: nil, isAppActive: false)
        let afterTransientDrop = evaluator.evaluate(
            items: [makeAgent(state: .done, unreadDone: true, doneRev: 5)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertTrue(afterTransientDrop.isEmpty)

        // Genuine new turn completion (doneRev 6) -> emits once.
        let nextRev = evaluator.evaluate(
            items: [makeAgent(state: .done, unreadDone: true, doneRev: 6)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertEqual(nextRev.count, 1)
        XCTAssertEqual(nextRev[0].reason, .unreadDone)
    }

    func testNotificationEvaluatorSuppressesRunningWithStaleUnreadDone() {
        let pane = PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "p-20", session: "work")

        func makeAgent(state: AgentState, unreadDone: Bool) -> AgentItem {
            AgentItem(
                key: "linux:p-20",
                pane: pane,
                provider: .agy,
                state: state,
                unreadDone: unreadDone,
                displayName: "worker",
                summary: "running step"
            )
        }

        var evaluator = NotificationEvaluator()
        evaluator.prime(items: [makeAgent(state: .running, unreadDone: false)])

        let whileRunning = evaluator.evaluate(
            items: [makeAgent(state: .running, unreadDone: true)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertTrue(whileRunning.isEmpty)

        let whenDone = evaluator.evaluate(
            items: [makeAgent(state: .done, unreadDone: true)],
            isMuted: false,
            activeKey: nil,
            isAppActive: false
        )
        XCTAssertEqual(whenDone.count, 1)
        XCTAssertEqual(whenDone[0].reason, .unreadDone)
    }

    func testNotificationEvaluatorDedupsDoneRevAcrossFlapsOutOfOrderAndMute() {
        func makeAxonAgent(state: AgentState, unreadDone: Bool, doneRev: UInt64, summary: String = "done") -> AgentItem {
            let pane = PaneInfo(
                hostID: "linux",
                hostLabel: "linux",
                paneID: "p-30",
                session: "work",
                backendKind: .native,
                doneRev: doneRev
            )
            return AgentItem(
                key: "linux:p-30",
                pane: pane,
                provider: .agy,
                state: state,
                unreadDone: unreadDone,
                displayName: "worker",
                summary: summary
            )
        }

        // 1. running(12) -> done(13) -> running(13) -> done(13) emits exactly 1 alert.
        var eval1 = NotificationEvaluator()
        eval1.prime(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 12)])
        let e1a = eval1.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        let e1b = eval1.evaluate(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        let e1c = eval1.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(e1a.count, 1)
        XCTAssertEqual(e1a[0].reason, .unreadDone)
        XCTAssertTrue(e1b.isEmpty)
        XCTAssertTrue(e1c.isEmpty, "same doneRev after running->done flap must not re-notify")

        // 2. state arrives before doneRev (WS pane.state without doneRev, then /v1/topology with doneRev 13) -> 0 on stale rev, 1 total.
        var eval2 = NotificationEvaluator()
        eval2.prime(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 12)])
        let e2a = eval2.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 12)], isMuted: false, activeKey: nil, isAppActive: false)
        let e2b = eval2.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(e2a.count + e2b.count, 1, "state-before-doneRev must emit exactly 1 notification")

        // Brand-new axon pane (doneRev starts at 0): running(0) -> done(0) -> done(1) emits exactly 1.
        var eval2New = NotificationEvaluator()
        eval2New.prime(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 0)])
        let e2nA = eval2New.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 0)], isMuted: false, activeKey: nil, isAppActive: false)
        let e2nB = eval2New.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 1)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(e2nA.count + e2nB.count, 1, "brand-new axon pane state-before-doneRev must emit exactly 1 notification")

        // 3. doneRev arrives before state: running(12) -> running(13) -> done(13) emits exactly 1.
        var eval3 = NotificationEvaluator()
        eval3.prime(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 12)])
        let e3a = eval3.evaluate(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        let e3b = eval3.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertTrue(e3a.isEmpty)
        XCTAssertEqual(e3b.count, 1)
        XCTAssertEqual(e3b[0].reason, .unreadDone)

        // 4. Stale unreadDone not cleared: done(12) -> running(12, unreadDone: true) -> idle(12, unreadDone: true) emits 0.
        var eval4 = NotificationEvaluator()
        eval4.prime(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 12)])
        let e4a = eval4.evaluate(items: [makeAxonAgent(state: .running, unreadDone: true, doneRev: 12)], isMuted: false, activeKey: nil, isAppActive: false)
        let e4b = eval4.evaluate(items: [makeAxonAgent(state: .idle, unreadDone: true, doneRev: 12)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertTrue(e4a.isEmpty)
        XCTAssertTrue(e4b.isEmpty, "stale unreadDone on running->idle with same doneRev must not re-notify")

        // 5. done(13) occurs while muted -> unmuting with done(13) must not replay.
        var eval5 = NotificationEvaluator()
        eval5.prime(items: [makeAxonAgent(state: .running, unreadDone: false, doneRev: 12)])
        let e5a = eval5.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 13)], isMuted: true, activeKey: nil, isAppActive: false)
        let e5b = eval5.evaluate(items: [makeAxonAgent(state: .done, unreadDone: true, doneRev: 13)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertTrue(e5a.isEmpty)
        XCTAssertTrue(e5b.isEmpty, "unmuting after done(13) must not replay")

        // 6. .waiting notification on axon pane still fires normally, and non-axon tmux pane (doneRev == 0) still uses state transitions.
        let waitEvent = eval5.evaluate(items: [makeAxonAgent(state: .waiting, unreadDone: false, doneRev: 13, summary: "need approval")], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(waitEvent.count, 1)
        XCTAssertEqual(waitEvent[0].reason, .waiting)

        let tmuxPane = PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "%9", session: "work", backendKind: .tmux, doneRev: 0)
        func makeTmuxAgent(state: AgentState, unreadDone: Bool) -> AgentItem {
            AgentItem(key: "linux:%9", pane: tmuxPane, provider: .claude, state: state, unreadDone: unreadDone, displayName: "tmux-w")
        }
        var evalTmux = NotificationEvaluator()
        evalTmux.prime(items: [makeTmuxAgent(state: .running, unreadDone: false)])
        let t1 = evalTmux.evaluate(items: [makeTmuxAgent(state: .done, unreadDone: true)], isMuted: false, activeKey: nil, isAppActive: false)
        _ = evalTmux.evaluate(items: [makeTmuxAgent(state: .running, unreadDone: false)], isMuted: false, activeKey: nil, isAppActive: false)
        let t2 = evalTmux.evaluate(items: [makeTmuxAgent(state: .done, unreadDone: true)], isMuted: false, activeKey: nil, isAppActive: false)
        XCTAssertEqual(t1.count, 1)
        XCTAssertEqual(t2.count, 1)
    }

    @MainActor
    func testInlineMarkdownBecomesReadableText() {
        for (source, expected) in [
            ("**修好了** `main`，见 [PR 12](https://example.com/12)", "修好了 main，见 PR 12"),
            ("**结论：**可以。这是*重点*内容，~~旧的~~新的", "结论：可以。这是重点内容，旧的新的"),
            ("***both*** and **bold with `code`**", "both and bold with code"),
            ("## 结果 全部通过 ### 细节 没有报错", "结果 全部通过 细节 没有报错"),
            ("- 第一项", "第一项"),
            ("| 项 | 值 | |---|:---:| | a | b |", "| 项 | 值 | | a | b |"),
            // Text that only looks like Markdown stays.
            ("改了 **/*.swift 和 **/*.md", "改了 **/*.swift 和 **/*.md"),
            ("*.swift,*.md and 2 * 3 * 4", "*.swift,*.md and 2 * 3 * 4"),
            ("edit __init__.py, snake_case_name, a - b, issue #12", "edit __init__.py, snake_case_name, a - b, issue #12"),
            ("`**kept**` in code", "**kept** in code"),
            // Cut by axon in the middle of a mark.
            ("已完成 **所有的测…", "已完成 所有的测…"),
            ("run `cargo te…", "run cargo te…"),
            ("见 [文档](https://exam…", "见 文档…"),
            ("**", "**"),
        ] {
            XCTAssertEqual(InlineMarkdown.plain(source), expected, source)
        }
        XCTAssertEqual(InlineMarkdown.runs("**a `b`** c"), [
            .init(text: "a ", style: .bold), .init(text: "b", style: [.bold, .code]), .init(text: " c", style: []),
        ])
    }

    func testNotificationBodyIsPlainButCommandsToApproveStayExact() {
        let pane = PaneInfo(hostID: "linux", paneID: "%1", session: "work")
        func agent(_ state: AgentState, _ summary: String) -> AgentItem {
            AgentItem(key: "linux:%1", pane: pane, provider: .claude, state: state, unreadDone: state == .done, displayName: "task", summary: summary)
        }
        func event(_ next: AgentItem) -> NotificationEvent? {
            var evaluator = NotificationEvaluator()
            evaluator.prime(items: [agent(.running, "")])
            return evaluator.evaluate(items: [next], isMuted: false, activeKey: nil, isAppActive: false).first
        }
        let done = event(agent(.done, "**修好了** `main`"))
        XCTAssertEqual(done?.body, "修好了 main")
        XCTAssertEqual(done?.markdown, "**修好了** `main`")
        let command = "Bash: echo `date` **x** *y*"
        XCTAssertEqual(event(agent(.waiting, command))?.body, command)
        XCTAssertNil(event(agent(.waiting, command))?.markdown)
    }

    func testNotificationManagerBaselinesLateConnectingHostWithoutStaleAlerts() {
        let manager = NotificationManager()
        let hiddenStore = HiddenStore(fileURL: nil)
        let localHost = HostConfig(id: "local", label: "local", local: true, ssh: "")
        let remoteHost = HostConfig(id: "remote", label: "remote", local: false, ssh: "remote")

        let localPane = PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "p-1", session: "main")
        let remotePane = PaneInfo(hostID: "remote", hostLabel: "remote", local: false, paneID: "p-2", session: "work")

        func agent(_ key: String, pane: PaneInfo, state: AgentState, unreadDone: Bool, doneRev: UInt64 = 0) -> AgentItem {
            var updatedPane = pane
            updatedPane.doneRev = doneRev
            return AgentItem(key: key, pane: updatedPane, provider: .claude, state: state, unreadDone: unreadDone, displayName: "a", summary: "s")
        }

        // Prime with local online and remote offline (empty).
        let primed = manager.processSnapshots(
            [
                HostSnapshot(host: localHost, online: true, error: "", items: [agent("local:p-1", pane: localPane, state: .idle, unreadDone: false)]),
                HostSnapshot(host: remoteHost, online: false, error: "offline", items: []),
            ],
            hiddenStore: hiddenStore,
            isMuted: false,
            visibleKeys: [],
            isAppActive: false
        )
        XCTAssertTrue(primed.isEmpty)

        // Remote connects for the first time with an already-done pane -> zero stale notifications.
        let onConnect = manager.processSnapshots(
            [
                HostSnapshot(host: localHost, online: true, error: "", items: [agent("local:p-1", pane: localPane, state: .idle, unreadDone: false)]),
                HostSnapshot(host: remoteHost, online: true, error: "", items: [agent("remote:p-2", pane: remotePane, state: .done, unreadDone: true, doneRev: 3)]),
            ],
            hiddenStore: hiddenStore,
            isMuted: false,
            visibleKeys: [],
            isAppActive: false
        )
        XCTAssertTrue(onConnect.isEmpty)

        // Subsequent running -> done transition on remote -> emits exactly one notification.
        _ = manager.processSnapshots(
            [
                HostSnapshot(host: localHost, online: true, error: "", items: [agent("local:p-1", pane: localPane, state: .idle, unreadDone: false)]),
                HostSnapshot(host: remoteHost, online: true, error: "", items: [agent("remote:p-2", pane: remotePane, state: .running, unreadDone: false, doneRev: 3)]),
            ],
            hiddenStore: hiddenStore,
            isMuted: false,
            visibleKeys: [],
            isAppActive: false
        )
        let afterNewTurn = manager.processSnapshots(
            [
                HostSnapshot(host: localHost, online: true, error: "", items: [agent("local:p-1", pane: localPane, state: .idle, unreadDone: false)]),
                HostSnapshot(host: remoteHost, online: true, error: "", items: [agent("remote:p-2", pane: remotePane, state: .done, unreadDone: true, doneRev: 4)]),
            ],
            hiddenStore: hiddenStore,
            isMuted: false,
            visibleKeys: [],
            isAppActive: false
        )
        XCTAssertEqual(afterNewTurn.count, 1)
        XCTAssertEqual(afterNewTurn[0].itemKey, "remote:p-2")
        XCTAssertEqual(afterNewTurn[0].reason, .unreadDone)
    }

    func testAxonTopologyProjectorRejectsOlderPaneStateEvent() throws {
        var projector = AxonTopologyProjector()
        let topo = AxonTopologyResponse(
            latestSeq: 1,
            hosts: [AxonHostSummary(id: "alpha", label: "alpha", online: true, snapshotComplete: true)],
            sessions: [AxonSessionSummary(hostId: "alpha", sessionId: "s-1", name: "demo")],
            windows: [
                AxonWindowSummary(
                    hostId: "alpha",
                    sessionId: "s-1",
                    windowId: "w-1",
                    windowIndex: 0,
                    windowName: "main",
                    splitTree: AxonSplitTree(root: .leaf(paneId: "p-1"), focusedPaneId: "p-1"),
                    activePaneId: "p-1"
                ),
            ],
            panes: [
                AxonPaneSummary(
                    key: "alpha:p-1",
                    paneId: "p-1",
                    session: "demo",
                    windowId: "w-1",
                    windowName: "main",
                    provider: .agy,
                    state: .idle,
                    unreadDone: false,
                    doneRev: 1,
                    readThrough: 1
                ),
            ]
        )
        projector.replace(with: topo)

        let newerPayload = try JSONEncoder().encode(AxonPaneStateEvent(
            paneKey: "alpha:p-1",
            provider: .agy,
            state: .done,
            unreadDone: true,
            hookMsg: "latest summary",
            updatedAt: "2026-12-24T19:29:26Z",
            doneRev: 5
        ))
        projector.apply(AxonEventEnvelope(
            seq: 2,
            ts: "2026-12-24T19:29:26Z",
            type: "pane.state",
            payload: AxonJSONValue(rawData: newerPayload)
        ))

        let olderPayload = try JSONEncoder().encode(AxonPaneStateEvent(
            paneKey: "alpha:p-1",
            provider: .agy,
            state: .running,
            unreadDone: false,
            hookMsg: "stale summary",
            updatedAt: "2026-12-24T19:28:55Z",
            doneRev: 2
        ))
        projector.apply(AxonEventEnvelope(
            seq: 3,
            ts: "2026-12-24T19:29:27Z",
            type: "pane.state",
            payload: AxonJSONValue(rawData: olderPayload)
        ))

        let pane = try XCTUnwrap(projector.panesByKey["alpha:p-1"])
        XCTAssertEqual(pane.state, .done)
        XCTAssertTrue(pane.unreadDone)
        XCTAssertEqual(pane.hookMsg, "latest summary")
        XCTAssertEqual(pane.doneRev, 5)
    }

    func testAgentPresetsRoundTripAndAttentionQueueOrdering() throws {
        let toml = """
        poll_interval_ms = 1500
        show_bare_shells = true
        theme = "crisp-light"

        [[hosts]]
        id = "local"
        local = true

        [[agent_presets]]
        name = "Claude Resume"
        command = "claude --continue"

        [[agent_presets]]
        id = "team-codex"
        name = "Codex Work"
        command = "codex"
        cwd = "~/work"
        """
        let cfg = try ConfigStore.parse(tomlString: toml, hostname: "mac")
        XCTAssertEqual(cfg.agentPresets.count, 2)
        XCTAssertEqual(cfg.agentPresets[0].command, "claude --continue")
        XCTAssertEqual(cfg.agentPresets[1].id, "team-codex")
        XCTAssertEqual(cfg.agentPresets[1].cwd, "~/work")

        let serialized = ConfigStore.serialize(cfg, hostname: "mac")
        XCTAssertTrue(serialized.contains("[[agent_presets]]"))
        XCTAssertTrue(serialized.contains("id = \"team-codex\""))
        let reparsed = try ConfigStore.parse(tomlString: serialized, hostname: "mac")
        XCTAssertEqual(reparsed.agentPresets.map { $0.command }, ["claude --continue", "codex"])
        XCTAssertEqual(reparsed.agentPresets[1].id, "team-codex")
        XCTAssertEqual(reparsed.agentPresets[1].cwd, "~/work")

        // AgentLauncherModel keeps multiple user presets with the same command & different cwd
        let host = HostConfig(id: "local", label: "local", local: true)
        let launcher = AgentLauncherModel(host: host, sessionName: "s", userPresets: [
            AgentPreset(id: "a", name: "Codex A", command: "codex", cwd: "~/a"),
            AgentPreset(id: "b", name: "Codex B", command: "codex", cwd: "~/b"),
        ])
        XCTAssertEqual(launcher.presets.filter { $0.command == "codex" }.count, 2)

        // NekoxURLOpener rejects file:// and allows http/https/mailto
        XCTAssertFalse(NekoxURLOpener.isAllowedExternalURL("file:///Applications/Calculator.app"))
        XCTAssertFalse(NekoxURLOpener.isAllowedExternalURL("javascript:alert(1)"))
        XCTAssertTrue(NekoxURLOpener.isAllowedExternalURL("https://example.com"))
        XCTAssertTrue(NekoxURLOpener.isAllowedExternalURL("http://localhost:8080"))
        XCTAssertTrue(NekoxURLOpener.isAllowedExternalURL("mailto:dev@example.com"))

        // AttentionQueueModel preserves selected item by key when a new waiting item arrives
        let donePane = PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%1", session: "s")
        let waitPane = PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%2", session: "s")
        let waitPane2 = PaneInfo(hostID: "local", hostLabel: "local", local: true, paneID: "%3", session: "s")
        let doneItem = AgentItem(key: "local:%1", pane: donePane, provider: .claude, state: .done, displayName: "Done")
        let waitItem = AgentItem(key: "local:%2", pane: waitPane, provider: .codex, state: .waiting, displayName: "Wait")
        let waitItem2 = AgentItem(key: "local:%3", pane: waitPane2, provider: .agy, state: .waiting, displayName: "Wait2")
        let doneProj = ProjectedItem(item: doneItem, hiddenReason: nil, isPinned: false, isUnread: true)
        let waitProj = ProjectedItem(item: waitItem, hiddenReason: nil, isPinned: false, isUnread: true)
        let waitProj2 = ProjectedItem(item: waitItem2, hiddenReason: nil, isPinned: false, isUnread: true)

        let queue = AttentionQueueModel(items: [doneProj, waitProj])
        XCTAssertEqual(queue.items.map { $0.item.key }, ["local:%2", "local:%1"])
        XCTAssertEqual(queue.selectedItem()?.key, "local:%2")
        queue.moveDown()
        XCTAssertEqual(queue.selectedItem()?.key, "local:%1")
        queue.updateItems([waitProj2, waitProj, doneProj])
        XCTAssertEqual(queue.selectedItem()?.key, "local:%1")

        // FocusRouter routes 1-9 in attentionQueue / agentLauncher
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: 19, modifierFlags: [], charactersIgnoringModifiers: "2"), zone: .overlay(.attentionQueue)),
            .overlaySelectIndex(1)
        )
        XCTAssertEqual(
            FocusRouter.route(KeyEventSnapshot(keyCode: 18, modifierFlags: [], charactersIgnoringModifiers: "1"), zone: .overlay(.agentLauncher)),
            .overlaySelectIndex(0)
        )
    }

    func testCommunityThemeToneFilterAndLanguageRoundTrip() throws {
        let lightTheme = GhosttyThemeDefinition(
            name: "Day Light",
            background: "#FFFFFF",
            foreground: "#111111",
            cursorColor: nil,
            cursorText: nil,
            selectionBackground: nil,
            selectionForeground: nil,
            palette: [:]
        )
        let darkTheme = GhosttyThemeDefinition(
            name: "Night Dark",
            background: "#0D1117",
            foreground: "#E6EDF3",
            cursorColor: nil,
            cursorText: nil,
            selectionBackground: nil,
            selectionForeground: nil,
            palette: [:]
        )

        let midTheme = GhosttyThemeDefinition(
            name: "Mid Gray",
            background: "#808080",
            foreground: "#111111",
            cursorColor: nil,
            cursorText: nil,
            selectionBackground: nil,
            selectionForeground: nil,
            palette: [:]
        )
        XCTAssertEqual(SettingsViewModel.isDarkTheme(midTheme), midTheme.isDark)

        let vm = SettingsViewModel(
            config: .defaults(),
            communityThemes: [lightTheme, darkTheme, midTheme]
        )
        XCTAssertEqual(vm.filteredCommunityThemes.count, 3)

        vm.updateThemeToneFilter(.light)
        XCTAssertTrue(vm.filteredCommunityThemes.allSatisfy { !$0.isDark })

        vm.updateThemeToneFilter(.dark)
        XCTAssertTrue(vm.filteredCommunityThemes.allSatisfy { $0.isDark })

        vm.updateThemeToneFilter(.all)
        vm.updateThemeSearchQuery("day")
        XCTAssertEqual(vm.filteredCommunityThemes.map { $0.name }, ["Day Light"])

        var cfg = NekoxConfig.defaults()
        cfg.language = AppLanguage.en.rawValue
        let serialized = ConfigStore.serialize(cfg, hostname: "mac")
        XCTAssertTrue(serialized.contains("language = \"en\""))
        let reparsed = try ConfigStore.parse(tomlString: serialized, hostname: "mac")
        XCTAssertEqual(reparsed.language, "en")

        let l10n = L10n(language: .en)
        XCTAssertEqual(l10n.t("全部", "All"), "All")
        l10n.language = .zhHans
        XCTAssertEqual(l10n.t("全部", "All"), "全部")
    }

    func testSearchAndPullPanePreserveSelectionByKeyOnReorder() {
        let host = HostConfig(id: "linux", label: "linux", ssh: "linux")
        let itemA = AgentItem(
            key: "linux:%1",
            pane: PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "%1", session: "s", windowIndex: 0, windowName: "a"),
            provider: .claude,
            state: .idle,
            displayName: "alpha"
        )
        let itemB = AgentItem(
            key: "linux:%2",
            pane: PaneInfo(hostID: "linux", hostLabel: "linux", paneID: "%2", session: "s", windowIndex: 1, windowName: "b"),
            provider: .codex,
            state: .idle,
            displayName: "beta"
        )
        let projA = ProjectedItem(item: itemA, hiddenReason: nil)
        let projB = ProjectedItem(item: itemB, hiddenReason: nil)

        let searchModel = SearchPaletteModel(items: [projA, projB], includeHidden: false, showBareShells: true)
        searchModel.moveDown()
        XCTAssertEqual(searchModel.selectedItem()?.key, "linux:%2")
        searchModel.updateCandidates([projB, projA], includeHidden: false, showBareShells: true)
        XCTAssertEqual(searchModel.selectedItem()?.key, "linux:%2", "SearchPaletteModel must preserve selection by key after reorder")

        let pullModel = PullPaneModel(items: [projA, projB])
        pullModel.moveDown()
        XCTAssertEqual(pullModel.selectedItem()?.key, "linux:%2")
        pullModel.updateCandidates([projB, projA])
        XCTAssertEqual(pullModel.selectedItem()?.key, "linux:%2", "PullPaneModel must preserve selection by key after reorder")
        _ = host
    }

    func testHiddenQuickAddContextUsesHostColonSessionNameForSessionRow() {
        let session = SessionGroup(
            hostID: "linux",
            hostLabel: "linux",
            name: "work",
            isAxon: true,
            isCollapsed: false,
            isHidden: false,
            waitCount: 0,
            runCount: 0,
            doneCount: 0,
            items: []
        )
        XCTAssertEqual(session.id, "linux:axon:work")
        let ctx = HiddenQuickAddContext.from(row: .session(session))
        XCTAssertEqual(ctx.hostSession, "linux:work")
        XCTAssertEqual(ctx.hostID, "linux")
    }

    @MainActor
    private func makeOfflineWindowController(hiddenStore: HiddenStore = HiddenStore(fileURL: nil), showBareShells: Bool = true) -> MainWindowController {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""
        config.showBareShells = showBareShells
        return MainWindowController(config: config, hiddenStore: hiddenStore)
    }

    private func axonItem(
        _ paneID: String, session: String = "main", provider: AgentProvider = .claude, host: String = "h1", window: String = "w1"
    ) -> AgentItem {
        AgentItem(
            key: "\(host):\(paneID)",
            pane: PaneInfo(hostID: host, hostLabel: host, paneID: paneID, session: session, windowName: "win", cwd: "/tmp", backendKind: .native, windowID: window),
            provider: provider,
            state: .idle,
            displayName: paneID
        )
    }

    // A new split starts as a bare shell without a sidebar row. The row appears once an agent runs in it.
    @MainActor
    func testSidebarFollowsFocusedSplitPaneWhoseRowAppearsLater() throws {
        let wc = makeOfflineWindowController(showBareShells: false)
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let host = HostConfig(id: "h1", label: "h1")
        let window = AxonWindowSummary(
            hostId: "h1", sessionId: "s1", windowId: "w1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(
                root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p1"), second: .leaf(paneId: "p2")),
                focusedPaneId: "p1"
            ),
            activePaneId: "p1"
        )
        func update(right: AgentProvider) {
            let snap = HostSnapshot(host: host, online: true, items: [axonItem("p1"), axonItem("p2", provider: right)])
            wc.appState.applyAxonUpdate(snapshots: [snap], windows: ["h1:w1": window])
            wc.appState.onSnapshotsUpdated?(wc.appState.snapshots)
        }
        update(right: .shell)
        let tab = wc.tabPool.commit(item: axonItem("p1"), activate: true)
        update(right: .shell)
        wc.focusTerminal()
        XCTAssertEqual(tab.tmuxSplitTree?.paneCount, 2)

        wc.focusSplit(direction: .right)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p2")
        XCTAssertNotEqual(wc.sidebarNav.selectedItem?.key, "h1:p2", "the shell has no row yet")
        update(right: .claude)
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p2")

        wc.focusSplit(direction: .left)
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p1")

        // The next and previous window can be the other half of the split.
        for (forward, pane) in [(true, "p2"), (false, "p1"), (true, "p2"), (false, "p1")] {
            wc.moveToAgent(forward: forward)
            XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, pane)
            XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:\(pane)")
            XCTAssertEqual(wc.tabPool.tabs.count, 1)
        }

        // Opening one from the sidebar goes to that half, also before its preview had the time to show.
        for (from, to) in [("p2", "p1"), ("p1", "p2")] {
            wc.tabPool.focusTmuxPane(paneID: from, in: tab.id)
            wc.focusSidebar()
            _ = wc.sidebarNav.selectItem(key: "h1:\(to)")
            wc.handleFocusAction(.sidebarCommitAndFocus)
            XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, to)
            XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:\(to)")
            XCTAssertEqual(wc.focusZone, .terminal)
        }

        // Neither half needs a notification while the user works in one of them. A zoomed one covers the other.
        XCTAssertEqual(wc.tabPool.visibleItemKeys, ["h1:p1", "h1:p2"])
        tab.zoomedRemotePaneID = "p2"
        XCTAssertEqual(wc.tabPool.visibleItemKeys, ["h1:p2"])

        // Opening the other half in the background leaves what is on screen alone.
        wc.tabPool.focusTmuxPane(paneID: "p2", in: tab.id)
        tab.zoomedRemotePaneID = "p2"
        wc.tabPool.commit(item: axonItem("p1"), activate: false)
        XCTAssertEqual(tab.tmuxSplitTree?.focusedPaneID, "p2")
        XCTAssertEqual(tab.zoomedRemotePaneID, "p2")
        tab.zoomedRemotePaneID = nil

        // Only what the user really looks at counts.
        XCTAssertEqual(wc.itemKeysInView(canSeeWindow: true), ["h1:p1", "h1:p2"])
        XCTAssertEqual(wc.itemKeysInView(canSeeWindow: false), [])
        wc.focusSidebar()
        XCTAssertEqual(wc.itemKeysInView(canSeeWindow: true), [])
        wc.focusTerminal()

        // While the user moves through the sidebar, the selection is theirs.
        wc.focusSidebar()
        _ = wc.sidebarNav.selectItem(key: "h1:p2")
        update(right: .claude)
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p2")

        // A new split takes the focus without going through focusSplit.
        wc.focusTerminal()
        wc.tabPool.focusTmuxPane(paneID: "p1", in: tab.id)
        update(right: .claude)
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p1")
        wc.tabPool.focusTmuxPane(paneID: "p2", in: tab.id)
        update(right: .claude)
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p2")
    }

    @MainActor
    func testNextAndPreviousAgentWorkFromTheTerminal() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let items = [axonItem("p1", session: "a"), axonItem("p2", session: "a"), axonItem("p3", session: "b")]
        wc.appState.applyAxonUpdate(
            snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: items)], windows: [:]
        )
        wc.tabPool.commit(item: items[0], activate: true)
        wc.focusTerminal()
        func shown() -> [String?] { [wc.tabPool.activeTab?.itemKey, wc.sidebarNav.selectedItem?.key] }
        XCTAssertEqual(shown(), ["h1:p1", "h1:p1"])

        // Past the header of the next session, in one preview tab, and never out of the terminal.
        for key in ["h1:p2", "h1:p3", "h1:p3"] {
            wc.moveToAgent(forward: true)
            XCTAssertEqual(shown(), [key, key])
            XCTAssertEqual(wc.focusZone, .terminal)
            XCTAssertEqual(wc.tabPool.tabs.count, 2)
        }
        for key in ["h1:p2", "h1:p1", "h1:p1"] {
            wc.moveToAgent(forward: false)
            XCTAssertEqual(shown(), [key, key])
        }

        // In the sidebar the focus stays there.
        wc.focusSidebar()
        wc.moveToAgent(forward: true)
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p2")
        XCTAssertEqual(wc.focusZone, .sidebar)
    }

    /// What has the focus in the terminal counts as opened at the end of the turn.
    @MainActor
    private func settle() {
        let settled = expectation(description: "end of the turn")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 5)
    }

    @MainActor
    private func openFromSidebar(_ key: String, in wc: MainWindowController) {
        wc.focusSidebar()
        _ = wc.sidebarNav.selectItem(key: key)
        wc.handleFocusAction(.sidebarCommitAndFocus)
    }

    @MainActor
    func testLastAgentGoesBackAndForth() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let items = [axonItem("p1"), axonItem("p2"), axonItem("p3", provider: .shell)]
        wc.appState.applyAxonUpdate(
            snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: items)], windows: [:]
        )
        wc.sidebarNav.sync(with: wc.appState.projection)
        func shown() -> [String?] { [wc.tabPool.activeTab?.itemKey, wc.sidebarNav.selectedItem?.key] }
        func goBack(to key: String, line: UInt = #line) {
            settle()
            wc.handleFocusAction(.lastAgent)
            XCTAssertEqual(shown(), [key, key], line: line)
            XCTAssertEqual(wc.focusZone, .terminal, line: line)
        }

        wc.handleFocusAction(.lastAgent)
        XCTAssertNil(wc.tabPool.activeTab)
        XCTAssertEqual(wc.focusZone, .sidebar, "nothing was open yet")
        openFromSidebar("h1:p1", in: wc)
        goBack(to: "h1:p1")
        wc.openSearchPalette()
        wc.handleFocusAction(.lastAgent)
        XCTAssertEqual(wc.focusZone, .overlay(.search), "nowhere to go, so the list stays")
        wc.dismissOverlay()

        openFromSidebar("h1:p2", in: wc)
        for key in ["h1:p1", "h1:p2", "h1:p1"] { goBack(to: key) }
        wc.focusSidebar()
        goBack(to: "h1:p2")
        wc.handleFocusAction(.sidebarToggleHelp)
        XCTAssertEqual(wc.focusZone, .overlay(.help))
        goBack(to: "h1:p1")

        // What someone is typing stays.
        wc.focusSidebar()
        for (action, kind) in [(FocusAction.sidebarRenameDisplayName, OverlayKind.renameAgent), (.sidebarOpenSearch, .search)] {
            wc.handleFocusAction(action)
            XCTAssertEqual(wc.focusZone, .overlay(kind))
            wc.handleFocusAction(.lastAgent)
            XCTAssertEqual(wc.focusZone, .overlay(kind))
            XCTAssertEqual(shown(), ["h1:p1", "h1:p1"])
            wc.dismissOverlay()
        }

        // Passing one in the sidebar shows it, but does not open it.
        wc.focusSidebar()
        wc.appState.onPreviewDebounced?(items[2])
        XCTAssertEqual(wc.tabPool.activeTab?.itemKey, "h1:p3")
        for key in ["h1:p1", "h1:p2", "h1:p1"] { goBack(to: key) }

        // With the focus in its terminal it is open, also as a preview. Shells are in the sidebar like the agents.
        wc.focusSidebar()
        wc.appState.onPreviewDebounced?(items[2])
        wc.focusTerminal()
        for key in ["h1:p1", "h1:p3", "h1:p1"] { goBack(to: key) }
        settle()
        wc.moveToAgent(forward: true)
        for key in ["h1:p1", "h1:p2"] { goBack(to: key) }
        settle()

        // A local terminal has no row to go back to.
        wc.tabPool.newLocalTab()
        wc.focusTerminal()
        goBack(to: "h1:p2")
    }

    @MainActor
    func testLastAgentPassesOverWhatCannotBeOpened() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        func update(_ panes: [String], otherOnline: Bool = true) {
            let snapshots = [
                HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: panes.map { axonItem($0) }),
                HostSnapshot(host: HostConfig(id: "h2", label: "h2"), online: otherOnline, items: [axonItem("p2", host: "h2")]),
            ]
            wc.appState.applyAxonUpdate(snapshots: snapshots, windows: [:])
            wc.appState.onSnapshotsUpdated?(wc.appState.snapshots)
        }
        update(["p1", "p3", "p4", "p5"])
        for key in ["h1:p1", "h2:p2", "h1:p3", "h1:p4", "h1:p5"] { openFromSidebar(key, in: wc) }
        func goBack() -> String? {
            wc.handleFocusAction(.lastAgent)
            return wc.tabPool.focusedItemKey
        }

        wc.appState.hiddenStore.addRule(.pane, value: "h1:p4")
        XCTAssertEqual(goBack(), "h1:p3")
        XCTAssertEqual(goBack(), "h1:p5")
        update(["p1", "p4", "p5"])
        XCTAssertEqual(goBack(), "h2:p2", "p3 is gone")
        XCTAssertEqual(goBack(), "h1:p5")
        update(["p1", "p4", "p5"], otherOnline: false)
        XCTAssertEqual(goBack(), "h1:p1")
        XCTAssertEqual(goBack(), "h1:p5")
        wc.stageViewController.closeTabs(matchingItemKey: "h1:p1")
        XCTAssertEqual(goBack(), "h1:p5", "none is left")
        update(["p1", "p4", "p5"])
        XCTAssertEqual(goBack(), "h2:p2")
        wc.appState.hiddenStore.removeRule(.pane, value: "h1:p4")
        openFromSidebar("h1:p5", in: wc)
        wc.stageViewController.closeTabs(matchingItemKey: "h2:p2")
        XCTAssertEqual(goBack(), "h1:p4")
    }

    @MainActor
    func testLastAgentKnowsThePaneOfASplitThatHadTheFocus() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let window = AxonWindowSummary(
            hostId: "h1", sessionId: "s1", windowId: "w1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(
                root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p1"), second: .leaf(paneId: "p2")),
                focusedPaneId: "p1"
            ),
            activePaneId: "p1"
        )
        let items = [
            axonItem("p0", session: "a", window: "w0"), axonItem("p1", session: "b"), axonItem("p2", session: "b"),
            axonItem("p3", session: "c", window: "w3"),
        ]
        wc.appState.applyAxonUpdate(
            snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: items)], windows: ["h1:w1": window]
        )
        wc.sidebarNav.sync(with: wc.appState.projection)
        openFromSidebar("h1:p1", in: wc)
        XCTAssertEqual(wc.tabPool.activeTab?.tmuxSplitTree?.paneCount, 2)
        settle()
        wc.focusSplit(direction: .right)
        settle()
        for pane in ["h1:p1", "h1:p2"] {
            wc.handleFocusAction(.lastAgent)
            XCTAssertEqual(wc.tabPool.focusedItemKey, pane)
            XCTAssertEqual(wc.sidebarNav.selectedItem?.key, pane)
        }

        // Its tab comes back with the focus on the other half, which was not open in between.
        openFromSidebar("h1:p0", in: wc)
        settle()
        wc.moveToAgent(forward: true)
        settle()
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p1")
        XCTAssertEqual(wc.tabPool.openedItemKeys, ["h1:p1", "h1:p0", "h1:p2"])
        openFromSidebar("h1:p3", in: wc)
        settle()
        wc.moveToAgent(forward: false)
        settle()
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p2")
        XCTAssertEqual(wc.tabPool.openedItemKeys, ["h1:p2", "h1:p3", "h1:p1", "h1:p0"])
        wc.handleFocusAction(.lastAgent)
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p3")
    }

    @MainActor
    func testLastAgentFollowsTheFocusWithoutTheSidebar() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let window = AxonWindowSummary(
            hostId: "h1", sessionId: "s1", windowId: "w1", windowIndex: 0, windowName: "win",
            splitTree: AxonSplitTree(
                root: .split(axis: .horizontal, ratio: 0.5, first: .leaf(paneId: "p1"), second: .leaf(paneId: "p2")),
                focusedPaneId: "p1"
            ),
            activePaneId: "p1"
        )
        let items = [axonItem("p0", session: "a", window: "w0"), axonItem("p1", session: "b"), axonItem("p2", session: "b")]
        wc.appState.applyAxonUpdate(
            snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: items)], windows: ["h1:w1": window]
        )
        wc.sidebarNav.sync(with: wc.appState.projection)
        openFromSidebar("h1:p1", in: wc)
        openFromSidebar("h1:p0", in: wc)
        let split = try XCTUnwrap(wc.tabPool.tabs.first { $0.tmuxSplitTree?.paneCount == 2 })
        func opened() -> [String] {
            settle()
            return wc.tabPool.openedItemKeys
        }
        XCTAssertEqual(opened(), ["h1:p0", "h1:p1"])

        // The search leaves no row to select, and the tab changes all the same. This is what the menu calls.
        wc.appState.searchQuery = "nothing"
        wc.sidebarNav.sync(with: wc.appState.projection)
        XCTAssertNil(wc.sidebarNav.rows.first { $0.agentItem != nil })
        wc.stageViewController.selectPreviousTab()
        XCTAssertEqual(opened(), ["h1:p1", "h1:p0"])
        wc.focusSplit(direction: .right)
        XCTAssertEqual(opened(), ["h1:p2", "h1:p1", "h1:p0"])
        wc.handleFocusAction(.lastAgent)
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p1")
        settle()

        // tmux's own keys and new splits only tell the pool.
        wc.tabPool.focusTmuxPane(paneID: "p2", in: split.id)
        XCTAssertEqual(opened(), ["h1:p2", "h1:p1", "h1:p0"])

        // A click on the other half: the terminal gets the focus first, and the half that had it is not opened by that.
        wc.appState.searchQuery = ""
        wc.sidebarNav.sync(with: wc.appState.projection)
        openFromSidebar("h1:p0", in: wc)
        wc.focusSidebar()
        wc.tabPool.activateTab(id: split.id)
        wc.tabPool.focusTmuxPane(paneID: "p2", in: split.id)
        XCTAssertEqual(opened(), ["h1:p0", "h1:p2", "h1:p1"], "only looked at from the sidebar")
        wc.focusTerminal()
        wc.tabPool.focusTmuxPane(paneID: "p1", in: split.id)
        XCTAssertEqual(opened(), ["h1:p1", "h1:p0", "h1:p2"])
        wc.handleFocusAction(.lastAgent)
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p0")
    }

    @MainActor
    func testClickShowsAnAgentAtOnceAndASecondOneGoesToItsTerminal() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        wc.appState.config.followDebounceMs = 60_000
        wc.appState.applyAxonUpdate(snapshots: [
            HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: ["p1", "p2", "p3"].map { axonItem($0) }),
        ], windows: [:])
        wc.sidebarNav.sync(with: wc.appState.projection)
        openFromSidebar("h1:p1", in: wc)
        XCTAssertEqual(wc.focusZone, .terminal)

        wc.selectClickedRow("item:h1:p2")
        settle()
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p2")
        XCTAssertEqual(wc.focusZone, .sidebar, "one click only shows it")
        wc.openFromRow(axonItem("p2"), rowID: "item:h1:p2")
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p2")
        XCTAssertEqual(wc.focusZone, .terminal)

        // Finished meanwhile, and its tab is still there. The first click must not mark it as read:
        // it would leave the to-do list, and the second click would hit another row.
        openFromSidebar("h1:p1", in: wc)
        settle()
        var done = axonItem("p2")
        done.state = .done
        done.unreadDone = true
        wc.appState.applyAxonUpdate(snapshots: [
            HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: [axonItem("p1"), done, axonItem("p3")]),
        ], windows: [:])
        wc.sidebarNav.applyFilter(.todo, appState: wc.appState)
        XCTAssertEqual(wc.appState.projection.activeItems.map(\.item.key), ["h1:p2"])
        wc.selectClickedRow("active:h1:p2")
        settle()
        settle()
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p2")
        XCTAssertEqual(wc.tabPool.activeTab?.kind, .committedTmux)
        XCTAssertEqual(wc.sidebarNav.selectedRowID, "active:h1:p2")
        XCTAssertEqual(wc.appState.projection.activeItems.map(\.item.key), ["h1:p2"])
        wc.openFromRow(done, rowID: "active:h1:p2")
        settle()
        XCTAssertEqual(wc.focusZone, .terminal)
        XCTAssertTrue(wc.appState.projection.activeItems.isEmpty, "read now")

        // The cursor keys still wait.
        wc.sidebarNav.applyFilter(.all, appState: wc.appState)
        wc.sidebarNav.selectRow(id: "item:h1:p2")
        wc.focusSidebar()
        wc.handleFocusAction(.sidebarMoveDown)
        settle()
        XCTAssertEqual(wc.sidebarNav.selectedRowID, "item:h1:p3")
        XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p2")
    }

    @MainActor
    func testTabGoesToTheTerminalOfTheNextUnreadAgent() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        var items = ["p1", "p2", "p3"].map { axonItem($0) }
        for index in [1, 2] {
            items[index].state = .done
            items[index].unreadDone = true
        }
        wc.appState.applyAxonUpdate(
            snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: items)], windows: [:]
        )
        wc.sidebarNav.sync(with: wc.appState.projection)
        wc.sidebarNav.selectRow(id: "item:h1:p1")
        for (key, left) in [("h1:p2", ["h1:p3"]), ("h1:p3", [])] {
            wc.focusSidebar()
            wc.handleFocusAction(.sidebarNextAttention)
            XCTAssertEqual(wc.tabPool.focusedItemKey, key)
            XCTAssertEqual(wc.focusZone, .terminal)
            settle()
            XCTAssertEqual(wc.appState.tabItems.todo.map(\.item.key), left, "read now")
        }
        // Nothing is left to go to.
        wc.focusSidebar()
        wc.handleFocusAction(.sidebarNextAttention)
        XCTAssertEqual(wc.focusZone, .sidebar)
    }

    @MainActor
    func testTheListByStatusMovesOnlyWhatTheUserOpened() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        wc.appState.groupingMode = .byStatus
        wc.appState.applyAxonUpdate(
            snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: ["p1", "p2", "p3", "p4"].map { axonItem($0) })],
            windows: [:]
        )
        wc.sidebarNav.sync(with: wc.appState.projection)
        func rows() -> [String] {
            settle()
            return wc.sidebarNav.rows.map { String($0.id.suffix(2)) }
        }
        XCTAssertEqual(rows(), ["p1", "p2", "p3", "p4"])
        wc.focusSidebar()
        wc.selectClickedRow("sitem:h1:p3")
        XCTAssertEqual(rows(), ["p1", "p2", "p3", "p4"], "a look at it is not enough")
        openFromSidebar("h1:p3", in: wc)
        XCTAssertEqual(rows(), ["p3", "p1", "p2", "p4"])
        XCTAssertEqual(wc.sidebarNav.selectedItem?.key, "h1:p3")

        // Going through the list with the focus in the terminal gets to every one.
        for (index, key) in ["h1:p1", "h1:p2", "h1:p4"].enumerated() {
            wc.moveToAgent(forward: true)
            XCTAssertEqual(rows(), ["p3", "p1", "p2", "p4"], "\(index)")
            XCTAssertEqual(wc.tabPool.focusedItemKey, key)
        }
        wc.focusSidebar()
        XCTAssertEqual(rows(), ["p3", "p1", "p2", "p4"], "nothing moves away from the pointer")
        wc.handleFocusAction(.sidebarOpenOrToggle)
        XCTAssertEqual(rows(), ["p4", "p3", "p1", "p2"], "the same agent, but opened now")
    }

    @MainActor
    func testTheQuickTerminalOpensWhereTheUserIs() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let hosts = [
            HostConfig(id: "local", label: "Mac", local: true), HostConfig(id: "h1", label: "box", ssh: "me@box"), HostConfig(id: "h2", label: "h2"),
        ]
        wc.appState.config.hosts = hosts
        XCTAssertNil(wc.quickTerminalHost.remote, "nothing is open")
        wc.appState.applyAxonUpdate(snapshots: [
            HostSnapshot(host: HostConfig(id: "Mac", label: "Mac", local: true), online: true, items: [axonItem("p0", host: "Mac")]),
            HostSnapshot(host: hosts[1], online: true, items: [axonItem("p1")]),
            HostSnapshot(host: hosts[2], online: true, items: [axonItem("p2", host: "h2")]),
        ], windows: [:])
        wc.sidebarNav.sync(with: wc.appState.projection)
        openFromSidebar("h1:p1", in: wc)
        XCTAssertEqual(wc.focusZone, .terminal)
        XCTAssertEqual(wc.quickTerminalHost, QuickTerminalHost(id: "h1", name: "box", remote: hosts[1]))
        openFromSidebar("Mac:p0", in: wc)
        XCTAssertEqual(wc.quickTerminalHost, QuickTerminalHost(id: "", name: "Mac"))
        openFromSidebar("h2:p2", in: wc)
        XCTAssertNil(wc.quickTerminalHost.remote, "there is no way to log in there")
        // The heading of a host is enough.
        wc.focusSidebar()
        wc.sidebarNav.selectRow(id: "host:h1")
        XCTAssertEqual(wc.quickTerminalHost.id, "h1")
    }

    @MainActor
    func testTheCursorGoesOnWhenItsAgentLeavesTheTab() throws {
        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        _ = try XCTUnwrap(wc.window).contentViewController?.view
        let items = ["p1", "p2", "p3", "p4"].map { axonItem($0) }
        func set(_ state: AgentState, second: AgentState? = nil) {
            let updated = items.enumerated().map { index, item in
                var item = item
                item.state = index == 1 ? second ?? state : state
                return item
            }
            wc.appState.applyAxonUpdate(
                snapshots: [HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: updated)], windows: [:]
            )
            wc.sidebarNav.sync(with: wc.appState.projection)
        }
        set(.running)
        set(.done)

        // Space on one after the other. They leave at once, although they worked a moment ago.
        wc.sidebarNav.applyFilter(.todo, appState: wc.appState)
        wc.sidebarNav.selectRow(id: "active:h1:p1")
        for next in ["active:h1:p2", "active:h1:p3", "active:h1:p4", "active:h1:p4"] {
            wc.handleFocusAction(.sidebarMarkReadOrToggleCollapse)
            XCTAssertEqual(wc.sidebarNav.selectedRowID, next)
            settle()
        }
        XCTAssertTrue(wc.appState.tabItems.todo.isEmpty)
        XCTAssertTrue(wc.appState.tabItems.working.isEmpty)
        XCTAssertNil(wc.sidebarNav.selectedRowID)

        // One that leaves the list under the cursor. The terminal goes on from where it was, the sidebar from the row it shows.
        wc.sidebarNav.applyFilter(.working, appState: wc.appState)
        func leave(from zone: FocusZone) {
            set(.running)
            wc.sidebarNav.selectRow(id: "active:h1:p2")
            wc.handleFocusAction(.sidebarCommitAndFocus)
            if zone == .sidebar { wc.focusSidebar() }
            set(.running, second: .idle)
            XCTAssertEqual(wc.sidebarNav.selectedRowID, "active:h1:p2", "it only pauses")
            wc.appState.endPause(of: "h1:p2")
            wc.appState.onSnapshotsUpdated?(wc.appState.snapshots)
            XCTAssertEqual(wc.sidebarNav.selectedRowID, "active:h1:p3")
        }
        let ways: [(String, FocusZone, () -> Void, String)] = [
            ("stay in the terminal", .terminal, {}, "active:h1:p3"),
            ("go to the sidebar", .terminal, { wc.focusSidebar() }, "active:h1:p4"),
            ("look at the sidebar and go back", .terminal, { wc.focusSidebar(); wc.focusTerminal() }, "active:h1:p4"),
            ("open the selected row", .terminal, { wc.openFromRow(items[2], rowID: "active:h1:p3") }, "active:h1:p4"),
            ("be in the sidebar", .sidebar, {}, "active:h1:p4"),
        ]
        for (name, zone, act, next) in ways {
            leave(from: zone)
            act()
            wc.moveToAgent(forward: true)
            XCTAssertEqual(wc.sidebarNav.selectedRowID, next, name)
        }

        // Opened with the mouse, while the cursor is on another row.
        set(.running)
        for (filter, prefix) in [(SidebarFilter.working, "active"), (.all, "item")] {
            wc.sidebarNav.applyFilter(filter, appState: wc.appState)
            wc.sidebarNav.selectRow(id: "\(prefix):h1:p2")
            wc.openFromRow(items[0], rowID: "\(prefix):h1:p1")
            XCTAssertEqual(wc.sidebarNav.selectedRowID, "\(prefix):h1:p1")
            XCTAssertEqual(wc.tabPool.focusedItemKey, "h1:p1")
        }
    }

    @MainActor
    func testCreatedItemIsUnhiddenButProviderRulesStay() throws {
        var store = HiddenStore(fileURL: nil)
        store.addRule(.session, value: "h1:ibnk")
        store.addRule(.session, value: "h1:other")
        store.addRule(.provider, value: AgentProvider.codex.rawValue)
        let wc = makeOfflineWindowController(hiddenStore: store)
        defer { wc.shutdown() }
        let snap = HostSnapshot(host: HostConfig(id: "h1", label: "h1"), online: true, items: [
            axonItem("p1", session: "ibnk"),
            axonItem("p2", session: "main", provider: .codex),
        ])
        wc.appState.applyAxonUpdate(snapshots: [snap], windows: [:])
        XCTAssertEqual(wc.appState.unhideCreatedItem(key: "h1:p1", persist: false), [HiddenRule(kind: .session, value: "h1:ibnk")])
        XCTAssertFalse(wc.appState.hiddenStore.isSessionHidden("h1:ibnk"))
        XCTAssertTrue(wc.appState.hiddenStore.isSessionHidden("h1:other"))
        XCTAssertEqual(wc.appState.unhideCreatedItem(key: "h1:p2", persist: false), [])
        XCTAssertEqual(wc.appState.unhideCreatedItem(key: "h1:missing", persist: false), [])

        // Axon reports the local host by its name, the sidebar hides it by its configured ID.
        wc.appState.config.hosts = [HostConfig(id: "local", label: "h1", local: true)]
        wc.appState.hiddenStore.addRule(.host, value: "local")
        XCTAssertEqual(wc.appState.unhideCreatedItem(key: "h1:p1", persist: false), [HiddenRule(kind: .host, value: "local")])
    }

    func testNoAlertForAnyPaneOfTheWindowInView() {
        func item(_ pane: String, _ state: AgentState) -> AgentItem {
            var item = axonItem(pane)
            item.state = state
            return item
        }
        for (isAppActive, expected) in [(true, ["h1:p3"]), (false, ["h1:p1", "h1:p2", "h1:p3"])] {
            var evaluator = NotificationEvaluator()
            evaluator.baseline(items: ["p1", "p2", "p3"].map { item($0, .running) })
            let events = evaluator.evaluate(
                items: ["p1", "p2", "p3"].map { item($0, .waiting) },
                isMuted: false, visibleKeys: ["h1:p1", "h1:p2"], isAppActive: isAppActive
            )
            XCTAssertEqual(events.map(\.itemKey), expected)
        }
    }

    @MainActor
    func testForegroundEventsUseQueuedToastsInsteadOfSystemNotifications() throws {
        func event(_ key: String, _ title: String) -> NotificationEvent {
            NotificationEvent(itemKey: key, title: title, body: "b", reason: .unreadDone, paneID: key)
        }
        XCTAssertFalse(NotificationManager.shouldPostToSystem(events: [event("a", "A")], isAppActive: true))
        XCTAssertTrue(NotificationManager.shouldPostToSystem(events: [event("a", "A")], isAppActive: false))
        XCTAssertFalse(NotificationManager.shouldPostToSystem(events: [], isAppActive: false))

        let wc = makeOfflineWindowController()
        defer { wc.shutdown() }
        let stage = wc.stageViewController
        _ = stage.view
        stage.canUserSeeToasts = { true }
        stage.queueNotificationToasts([event("a", "A"), event("b", "B1"), event("c", "C")])
        stage.queueNotificationToasts([event("b", "B2")])
        var shown: [String] = []
        while let title = stage.toastTitleForTesting, shown.count < 10 {
            shown.append(title)
            stage.dismissToastForTesting()
        }
        XCTAssertEqual(shown, ["A", "C", "B2"])

        // A note that covers an alert gives it back.
        stage.queueNotificationToasts([event("a", "A")])
        stage.showNotificationToast(event("", "note"))
        XCTAssertEqual(stage.toastTitleForTesting, "note")
        stage.dismissToastForTesting()
        XCTAssertEqual(stage.toastTitleForTesting, "A")

        // Alerts still waiting when the user leaves are handed over, not shown to nobody.
        var unseen: [String] = []
        stage.onQueuedToastsUnseen = { unseen += $0.map(\.title) }
        stage.queueNotificationToasts([event("b", "B"), event("c", "C")])
        stage.canUserSeeToasts = { false }
        stage.dismissToastForTesting()
        XCTAssertNil(stage.toastTitleForTesting)
        XCTAssertEqual(unseen, ["B", "C"])

        XCTAssertTrue(MainWindowController.canUserSee(isAppActive: true, isVisible: true, isMiniaturized: false, isUncovered: true))
        XCTAssertFalse(MainWindowController.canUserSee(isAppActive: true, isVisible: true, isMiniaturized: true, isUncovered: true))
        XCTAssertFalse(MainWindowController.canUserSee(isAppActive: true, isVisible: false, isMiniaturized: false, isUncovered: false))
        XCTAssertFalse(MainWindowController.canUserSee(isAppActive: true, isVisible: true, isMiniaturized: false, isUncovered: false))
    }

    @MainActor
    func testMainWindowControllerBuildsSplitViewAndKeepsSidebarWidthOnWindowResize() throws {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        config.axonSocketPath = ""
        config.axonURL = ""

        let wc = MainWindowController(
            config: config,
            hiddenStore: HiddenStore(fileURL: nil)
        )
        defer { wc.shutdown() }

        let window = try XCTUnwrap(wc.window)
        let splitVC = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        _ = splitVC.view
        splitVC.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(splitVC.splitViewItems.count, 2)
        XCTAssertEqual(splitVC.splitView.arrangedSubviews.count, 2)

        wc.setSidebarWidth(310, persist: false)
        window.setContentSize(NSSize(width: 1700, height: 822))
        splitVC.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(splitVC.splitView.arrangedSubviews[0].frame.width, 310, accuracy: 2.0)

        window.setContentSize(NSSize(width: 900, height: 822))
        splitVC.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(splitVC.splitView.arrangedSubviews[0].frame.width, 310, accuracy: 2.0)
    }

    @MainActor
    func testAnimatedStatusGlyphsUseCoreAnimationAndPauseWhenOccludedOrReducedMotion() throws {
        // 1. Visibility policy truth table.
        XCTAssertTrue(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true,
            isWindowVisible: true,
            isOcclusionVisible: true,
            isMiniaturized: false,
            isOnActiveSpace: true,
            isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false,
            reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: false, isWindowVisible: true, isOcclusionVisible: true,
            isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: false, isOcclusionVisible: true,
            isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: true, isOcclusionVisible: false,
            isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: true, isOcclusionVisible: true,
            isMiniaturized: true, isOnActiveSpace: true, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: true, isOcclusionVisible: true,
            isMiniaturized: false, isOnActiveSpace: false, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: true, isOcclusionVisible: true,
            isMiniaturized: false, isOnActiveSpace: true, isAppHidden: true,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: true, isOcclusionVisible: true,
            isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: true, reduceMotion: false
        ))
        XCTAssertFalse(AnimatedGlyphVisibilityPolicy.shouldAnimate(
            hasWindow: true, isWindowVisible: true, isOcclusionVisible: true,
            isMiniaturized: false, isOnActiveSpace: true, isAppHidden: false,
            isViewHiddenOrHasHiddenAncestor: false, reduceMotion: true
        ))

        // 2. Real SwiftUI AgentStatusGlyph -> Core Animation layer mounting (100% offscreen NSWindow).
        let palette = ThemePresets.tokyoNight
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }

        let hostView = NSHostingView(rootView: HStack(spacing: 8) {
            AgentStatusGlyph(state: .running, palette: palette, size: 12)
            AgentStatusGlyph(state: .waiting, palette: palette, size: 12)
        })
        hostView.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        window.contentView = hostView
        hostView.layoutSubtreeIfNeeded()

        func findView<T: NSView>(of type: T.Type, in root: NSView) -> T? {
            if let match = root as? T { return match }
            for sub in root.subviews {
                if let match = findView(of: type, in: sub) { return match }
            }
            return nil
        }

        let spinner = try XCTUnwrap(findView(of: CoreAnimationChrysanthemumView.self, in: hostView))
        let pulse = try XCTUnwrap(findView(of: CoreAnimationWaitingPulseView.self, in: hostView))
        XCTAssertTrue(spinner.hasAttachedLayers)
        XCTAssertTrue(pulse.hasAttachedLayers)
        XCTAssertFalse(spinner.isAnimating, "offscreen window must not start spinner animation")
        XCTAssertFalse(spinner.hasActiveAnimation)
        XCTAssertFalse(pulse.isAnimating, "offscreen window must not start pulse animation")
        XCTAssertFalse(pulse.hasActiveAnimation)

        // 3. Notification-driven pause/resume lifecycle (100% offscreen, never ordered on screen).
        final class VisibilityBox: @unchecked Sendable {
            var state = AnimatedGlyphWindowVisibility(
                isWindowVisible: true,
                isOcclusionVisible: true,
                isMiniaturized: false,
                isOnActiveSpace: true,
                isAppHidden: false
            )
        }
        let box = VisibilityBox()
        spinner.windowVisibilityOverride = { box.state }
        pulse.windowVisibilityOverride = { box.state }

        // The views react in a task of their own, which can take a while when the first window is set up.
        func pump(until isDone: () -> Bool) {
            let deadline = Date(timeIntervalSinceNow: 2)
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            } while !isDone() && Date() < deadline
        }

        // Occlusion visible -> both animate.
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        pump(until: { spinner.isAnimating && pulse.isAnimating })
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(spinner.hasActiveAnimation)
        XCTAssertGreaterThan(spinner.activeInstanceDelay, 0)
        XCTAssertTrue(pulse.isAnimating)
        XCTAssertTrue(pulse.hasActiveAnimation)

        // Occluded -> both pause.
        box.state.isOcclusionVisible = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        pump(until: { !spinner.isAnimating && !pulse.isAnimating })
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(spinner.hasActiveAnimation)
        XCTAssertEqual(spinner.activeInstanceDelay, 0)
        XCTAssertFalse(pulse.isAnimating)
        XCTAssertFalse(pulse.hasActiveAnimation)

        // Unoccluded -> resume.
        box.state.isOcclusionVisible = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        pump(until: { spinner.isAnimating && pulse.isAnimating })
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(pulse.isAnimating)

        // Miniaturized -> pause; deminiaturized -> resume.
        box.state.isMiniaturized = true
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        pump(until: { !spinner.isAnimating && !pulse.isAnimating })
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(pulse.isAnimating)
        box.state.isMiniaturized = false
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
        pump(until: { spinner.isAnimating && pulse.isAnimating })
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(pulse.isAnimating)

        // Inactive Space -> pause; active Space -> resume.
        box.state.isOnActiveSpace = false
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        pump(until: { !spinner.isAnimating && !pulse.isAnimating })
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(pulse.isAnimating)
        box.state.isOnActiveSpace = true
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        pump(until: { spinner.isAnimating && pulse.isAnimating })
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(pulse.isAnimating)

        // App hidden -> pause; app unhidden -> resume.
        box.state.isAppHidden = true
        NotificationCenter.default.post(name: NSApplication.didHideNotification, object: NSApp)
        pump(until: { !spinner.isAnimating && !pulse.isAnimating })
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(pulse.isAnimating)
        box.state.isAppHidden = false
        NotificationCenter.default.post(name: NSApplication.didUnhideNotification, object: NSApp)
        pump(until: { spinner.isAnimating && pulse.isAnimating })
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(pulse.isAnimating)

        // Reduce Motion -> pause; off -> resume.
        spinner.reduceMotion = true
        pulse.reduceMotion = true
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(pulse.isAnimating)
        spinner.reduceMotion = false
        pulse.reduceMotion = false
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(pulse.isAnimating)

        // Hidden view -> pause; unhidden -> resume.
        spinner.isHidden = true
        pulse.isHidden = true
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(pulse.isAnimating)
        spinner.isHidden = false
        pulse.isHidden = false
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(pulse.isAnimating)

        // Detach direct views from offscreen window -> stop cleanly.
        let directSpinner = CoreAnimationChrysanthemumView(color: .systemGreen, size: 12, reduceMotion: false)
        let directPulse = CoreAnimationWaitingPulseView(color: .systemRed, isDark: true, size: 12, reduceMotion: false)
        directSpinner.windowVisibilityOverride = { box.state }
        directPulse.windowVisibilityOverride = { box.state }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        container.addSubview(directSpinner)
        container.addSubview(directPulse)
        window.contentView = container
        XCTAssertTrue(directSpinner.hasAttachedLayers)
        XCTAssertTrue(directPulse.hasAttachedLayers)
        XCTAssertTrue(directSpinner.isAnimating)
        XCTAssertTrue(directPulse.isAnimating)
        directSpinner.removeFromSuperview()
        directPulse.removeFromSuperview()
        XCTAssertFalse(directSpinner.isAnimating)
        XCTAssertFalse(directSpinner.hasActiveAnimation)
        XCTAssertFalse(directPulse.isAnimating)
        XCTAssertFalse(directPulse.hasActiveAnimation)
    }
}
