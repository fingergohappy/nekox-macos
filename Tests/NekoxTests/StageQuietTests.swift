import AppKit
@testable import Nekox
import XCTest

/// A pane whose connection was lost.
@MainActor
private final class LostSlot: TmuxSlotHandle, ConnectionStateReporting {
    let id = UUID()
    let kind = TerminalBackendKind.remoteTmux
    let deckID: String
    private(set) var target: AgentItem
    var title: String { target.displayName }
    var workingDirectory: String? { nil }
    private(set) var isRunning = false
    let isLoading = false
    let nsView: NSView? = NSView()
    let connectionState = CCConnectionState.reconnecting

    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onExit: ((Int32) -> Void)?
    var onLoadingChange: ((Bool) -> Void)?
    var onHoverLinkChange: ((String?) -> Void)?
    var onConnectionStateChange: ((CCConnectionState) -> Void)?

    init(target: AgentItem, deckID: String) { (self.target, self.deckID) = (target, deckID) }
    func start() throws { isRunning = true }
    func setVisible(_: Bool) {}
    func fitToSize() {}
    func focus(in _: NSWindow?) {}
    func sendInput(_: Data) {}
    func terminate() { isRunning = false }
    func switchTarget(to item: AgentItem) async { target = item }
    func updateMetadata(from item: AgentItem) { target = item }
}

@MainActor
private final class LostFactory: TabSurfaceSlotFactory {
    func makeLocalSlot(workingDirectory _: String?, initialTitle _: String) -> any SurfaceSlotHandle { fatalError("not in these tests") }
    func makeTmuxSlot(item: AgentItem, deckID: String) -> any TmuxSlotHandle { LostSlot(target: item, deckID: deckID) }
}

/// The stage leaves nothing running that cannot be seen.
@MainActor
final class StageQuietTests: XCTestCase {
    private func main(theme: String = "auto") throws -> (MainWindowController, NSView) {
        var config = NekoxConfig.defaults()
        (config.hosts, config.disableNotifications, config.muteMobilePushWhenDesktopActive) = ([], true, false)
        (config.axonSocketPath, config.axonURL) = ("", "")
        let main = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil), slotFactoryOverride: LostFactory())
        let window = try XCTUnwrap(main.window)
        main.applyThemeSelection(ThemeRegistry.resolveSelection(from: theme), isPreview: false)
        window.orderFront(nil)
        addTeardownBlock { @MainActor in
            main.shutdown()
            window.orderOut(nil)
        }
        return (main, try XCTUnwrap(window.contentView))
    }

    private func all<V: NSView>(_: V.Type, in view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(V.self, in: $0) } }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0 ..< 300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    func testWithNoTabLeftNoSpinnerTurns() async throws {
        let (main, content) = try main()
        func turning() -> [ReconnectingPillView] { all(ReconnectingPillView.self, in: content).filter(\.isTurning) }
        XCTAssertEqual(turning(), [])
        let item = AgentItem(
            key: "local:%1", pane: PaneInfo(hostID: "local", hostLabel: "mac", local: true, paneID: "%1", session: "api"),
            provider: .claude, state: .idle, displayName: "api"
        )
        let tab = main.tabPool.commit(item: item)
        try await wait("it says that it connects again") { turning().contains { !$0.isHidden } }
        main.tabPool.closeTab(id: tab.id)
        XCTAssertNil(main.tabPool.activeTab)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(all(ReconnectingPillView.self, in: content).allSatisfy(\.isHidden))
        XCTAssertEqual(turning(), [], "what is hidden does not turn on")
    }
}
