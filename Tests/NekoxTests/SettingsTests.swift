import XCTest
@testable import Nekox

@MainActor
final class SettingsTests: XCTestCase {
    private struct Refused: LocalizedError {
        var errorDescription: String? { "refused" }
    }

    private func model() -> SettingsViewModel {
        var config = NekoxConfig.defaults()
        config.axonSocketPath = ""
        config.axonURL = "https://axon.example:7070"
        config.axonToken = "fake"
        return SettingsViewModel(initialTab: .hosts, config: config)
    }

    func testHostsAndPhoneAreTwoPages() {
        let language = L10n.shared.language
        defer { L10n.shared.language = language }
        let pages = Array(SettingsTab.allCases.drop { $0 != .hosts }.prefix(2))
        XCTAssertEqual(pages, [.hosts, .phone])
        L10n.shared.language = .zhHans
        XCTAssertEqual(pages.map(\.localizedTitle), ["主机", "手机"])
        L10n.shared.language = .en
        XCTAssertEqual(pages.map(\.localizedTitle), ["Hosts", "Phone"])
    }

    func testOnlyWhoHasTheFormerHubSeesIt() {
        var config = NekoxConfig.defaults()
        let model = SettingsViewModel(config: config)
        XCTAssertFalse(model.showsHub)
        config.siligodURL = "  "
        config.siligodToken = "fake"
        model.sync(config: config, activeSelection: .auto)
        XCTAssertFalse(model.showsHub)
        XCTAssertFalse(SettingsViewModel(config: config).showsHub)

        // Written into the file while Nekox runs: the fields have it, so that saving them does not take it out.
        config.siligodURL = "http://hub.example:8787"
        model.sync(config: config, activeSelection: .auto)
        XCTAssertTrue(model.showsHub)
        XCTAssertEqual([model.siligodURL, model.siligodToken], ["http://hub.example:8787", "fake"])
        XCTAssertTrue(SettingsViewModel(config: config).showsHub)

        // It does not go away under the hands of whoever empties the field and saves.
        model.siligodURL = ""
        config.siligodURL = ""
        model.sync(config: config, activeSelection: .auto)
        XCTAssertTrue(model.showsHub)
    }

    func testAxonIsConnectedOnlyAfterATestOfTheSameEndpoint() async {
        let model = model()
        XCTAssertEqual(model.axonTestStatus, .untested)

        await model.testAxon { _ in
            XCTAssertEqual(model.axonTestStatus, .testing)
            return "v1"
        }
        XCTAssertEqual(model.axonTestStatus, .connected("v1"))

        model.axonURL = "https://other.example:7070"
        XCTAssertEqual(model.axonTestStatus, .untested)
        model.axonURL = "https://axon.example:7070"
        XCTAssertEqual(model.axonTestStatus, .connected("v1"))

        await model.testAxon { _ in throw Refused() }
        XCTAssertEqual(model.axonTestStatus, .failed("refused"))
    }

    func testFieldsThatChangeDuringATestLeaveItWithoutAResult() async {
        let model = model()
        await model.testAxon { _ in
            model.axonToken = "another"
            return "v1"
        }
        XCTAssertEqual(model.axonTestStatus, .untested)
    }

    func testWithoutAnEndpointTheTestSaysWhatIsMissing() async {
        let model = model()
        model.axonURL = " "
        await model.testAxon { _ in
            XCTFail("There is nothing to ask")
            return ""
        }
        guard case .failed = model.axonTestStatus else { return XCTFail("Expected the reason") }
    }

    // MARK: Hosts with tmux

    private func host(_ id: String, controlMode: Bool? = nil) -> HostConfig {
        HostConfig(id: id, label: id, ssh: id, controlMode: controlMode)
    }

    private func found(_ host: HostConfig, panes: Int, online: Bool = true) -> HostSnapshot {
        let items = (0 ..< panes).map { index in
            let pane = PaneInfo(hostID: host.id, hostLabel: host.id, paneID: "%\(index)", session: "work")
            return AgentItem(key: "\(host.id):%\(index)", pane: pane, provider: .shell, state: .idle, displayName: "zsh")
        }
        return HostSnapshot(host: host, online: online, items: items)
    }

    func testNativeSplitsAreOfferedWhereThereIsTmux() {
        let model = model()
        let (with, without, off, on) = (host("with"), host("without"), host("off", controlMode: false), host("on", controlMode: true))
        func offered() -> [String] { [with, without, off, on].filter { model.offersNativeSplits(for: $0) }.map(\.id) }
        XCTAssertEqual(offered(), ["off"], "who switched it off has to be able to switch it on")

        model.noteTmux(in: [found(with, panes: 2), found(without, panes: 0), found(off, panes: 0), found(on, panes: 0)])
        XCTAssertEqual(offered(), ["with", "off"])

        model.noteTmux(in: [found(with, panes: 0, online: false), found(without, panes: 1)])
        XCTAssertEqual(offered(), ["with", "without", "off"], "a host that does not answer says nothing about its tmux")

        model.noteTmux(in: [found(with, panes: 0), found(without, panes: 1)])
        XCTAssertEqual(offered(), ["without", "off"])
    }

    /// The switches of the page from top to bottom, as places in the window.
    private func switches(in window: NSWindow) -> [NSRect] {
        func all(_ view: NSView) -> [NSView] { view is NSSwitch ? [view] : view.subviews.flatMap(all) }
        return all(window.contentView!).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0 ..< 5 {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func testTheSwitchComesAndGoesWhileTheSettingsAreOpen() async throws {
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        (config.axonSocketPath, config.axonURL) = ("", "")
        let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { controller.shutdown() }
        let (first, second) = (host("first"), host("second"))
        controller.appState.config.hosts = [first, second]
        controller.loadSettings(initialTab: .hosts)
        let window = try XCTUnwrap(controller.windowsWithSecrets.first)
        window.orderFrontRegardless()
        defer { window.close() }

        await settle(window)
        let before = switches(in: window)
        XCTAssertEqual(before.count, 1, "only that of QUIC")

        controller.appState.applyTmuxSnapshotsForTesting([found(first, panes: 0), found(second, panes: 1)])
        await settle(window)
        let after = switches(in: window)
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after.last, before.last, "the rows below stay where they are")

        controller.appState.applyTmuxSnapshotsForTesting([found(first, panes: 0), found(second, panes: 0)])
        await settle(window)
        XCTAssertEqual(switches(in: window), before)
    }
}
