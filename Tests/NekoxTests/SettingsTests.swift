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
        let tabs = SettingsTab.allCases.filter { [.hosts, .phone].contains($0) }
        XCTAssertEqual(tabs, [.hosts, .phone])
        L10n.shared.language = .zhHans
        XCTAssertEqual(tabs.map(\.localizedTitle), ["主机", "手机"])
        L10n.shared.language = .en
        XCTAssertEqual(tabs.map(\.localizedTitle), ["Hosts", "Phone"])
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
}
