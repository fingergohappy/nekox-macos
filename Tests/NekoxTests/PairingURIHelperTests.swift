import AppKit
import XCTest
@testable import Nekox

final class PairingURIHelperTests: XCTestCase {
    func testBuildAndRoundTripWithQuicPort() {
        let payload = PairingPayload(
            url: "https://hub.example.ts.net:7420/",
            token: "tok_abc+123/=?&xyz",
            name: "Work Mac Mini",
            quicPort: 7421
        )
        guard let uri = PairingURIHelper.buildURI(from: payload) else {
            return XCTFail("Expected valid pairing URI")
        }
        XCTAssertEqual(uri.scheme, "nekox")
        XCTAssertEqual(uri.host, "pair")

        let parsed = PairingURIHelper.parse(uri.absoluteString)
        XCTAssertEqual(
            parsed,
            PairingPayload(
                url: "https://hub.example.ts.net:7420",
                token: "tok_abc+123/=?&xyz",
                name: "Work Mac Mini",
                quicPort: 7421
            )
        )
    }

    func testBuildWithoutQuicPortAndDefaultNameFallback() {
        let payload = PairingPayload(
            url: "http://100.64.0.10:8787",
            token: "secret-token",
            name: "   ",
            quicPort: nil
        )
        guard let uri = PairingURIHelper.buildURI(from: payload) else {
            return XCTFail("Expected valid pairing URI")
        }
        XCTAssertFalse(uri.absoluteString.contains("quicPort"))
        let parsed = PairingURIHelper.parse(uri)
        XCTAssertEqual(parsed?.name, "100.64.0.10")
        XCTAssertNil(parsed?.quicPort)
    }

    func testParseRejectsInvalidURIsAndIgnoresOutOfRangePort() {
        XCTAssertNil(PairingURIHelper.parse("https://example.com/pair?url=http://a&token=b"))
        XCTAssertNil(PairingURIHelper.parse("nekox://pair?url=http://a.local:7420"))
        XCTAssertNil(PairingURIHelper.parse("nekox://pair?token=only-token"))
        XCTAssertNil(PairingURIHelper.buildURI(from: PairingPayload(url: "ftp://host:21", token: "tok", name: "bad")))

        let parsedBadPort = PairingURIHelper.parse("nekox://pair?url=https%3A%2F%2Fnode.local%3A7420&token=abc&quicPort=99999")
        XCTAssertEqual(parsedBadPort?.url, "https://node.local:7420")
        XCTAssertEqual(parsedBadPort?.token, "abc")
        XCTAssertEqual(parsedBadPort?.name, "node.local")
        XCTAssertNil(parsedBadPort?.quicPort)
    }

    /// Axon and older versions of Nekox make links with the former name.
    @MainActor
    func testReadsTheFormerSchemeAndMakesTheNewOne() throws {
        let query = "url=https%3A%2F%2Fnode.example.ts.net%3A7420&token=tok123&name=mini&quicPort=7421"
        let expected = PairingPayload(url: "https://node.example.ts.net:7420", token: "tok123", name: "mini", quicPort: 7421)

        for scheme in ["nekox", "siligo", "NEKOX", "SiliGo"] {
            let link = "\(scheme)://pair?\(query)"
            XCTAssertEqual(PairingURIHelper.parse(link), expected, link)
            XCTAssertEqual(PairingURIHelper.parseFirstPairingURI(in: "Scan it:\n\(link)\n"), expected, link)
            XCTAssertEqual(PairingURIHelper.parseFirstPairingURI(in: "Pair with \"\(link)\""), expected, link)

            let model = SettingsViewModel(config: .defaults())
            XCTAssertNotNil(model.applyImportedPairingURI(link), link)
            XCTAssertEqual(model.axonURL, expected.url, link)
        }
        for link in ["other://pair?\(query)", "nekox://session?\(query)", "siligo://session?\(query)"] {
            XCTAssertNil(PairingURIHelper.parse(link), link)
            XCTAssertNil(PairingURIHelper.parseFirstPairingURI(in: link), link)
        }

        let read = try XCTUnwrap(PairingURIHelper.parse("siligo://pair?\(query)"))
        let made = try XCTUnwrap(PairingURIHelper.buildURI(from: read))
        XCTAssertTrue(made.absoluteString.hasPrefix("nekox://pair?"), made.absoluteString)
    }

    func testQuicPortHelpersSupportIPv4HostnameAndIPv6() {
        XCTAssertEqual(PairingURIHelper.extractQuicPort(from: "100.64.0.10:7421"), 7421)
        XCTAssertEqual(PairingURIHelper.extractQuicPort(from: "[::1]:7421"), 7421)
        XCTAssertNil(PairingURIHelper.extractQuicPort(from: "100.64.0.10:0"))
        XCTAssertNil(PairingURIHelper.extractQuicPort(from: "no-port"))

        XCTAssertEqual(PairingURIHelper.buildQuicAddr(fromURL: "https://hub.example.ts.net:7420", quicPort: 7421), "hub.example.ts.net:7421")
        XCTAssertEqual(PairingURIHelper.buildQuicAddr(fromURL: "http://100.64.0.10:7420", quicPort: 7421), "100.64.0.10:7421")
        XCTAssertEqual(PairingURIHelper.buildQuicAddr(fromURL: "http://[::1]:7420", quicPort: 7421), "[::1]:7421")
        XCTAssertNil(PairingURIHelper.buildQuicAddr(fromURL: "https://hub.example.ts.net:7420", quicPort: nil))
    }

    func testGenerateQRCodeImageProducesExpectedSize() {
        let image = PairingURIHelper.generateQRCodeImage(
            for: "nekox://pair?url=https%3A%2F%2Fnode.local%3A7420&token=abc&name=mini",
            dimension: 200
        )
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.size, NSSize(width: 200, height: 200))
        XCTAssertEqual(image?.isTemplate, false)
        XCTAssertNotNil(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    func testParseFirstPairingURIFromCLIOutput() {
        let output = """
        Warning: keep this URI private
        nekox://pair?url=https%3A%2F%2Fnode.example.ts.net%3A7420&token=tok123&name=mini&quicPort=7421
        Done.
        """
        let parsed = PairingURIHelper.parseFirstPairingURI(in: output)
        XCTAssertEqual(
            parsed,
            PairingPayload(
                url: "https://node.example.ts.net:7420",
                token: "tok123",
                name: "mini",
                quicPort: 7421
            )
        )
        XCTAssertNil(PairingURIHelper.parseFirstPairingURI(in: "no pairing uri here"))
    }

    @MainActor
    func testApplyImportedPairingURIClearsQuicAddrWhenMissing() {
        var cfg = NekoxConfig.defaults()
        cfg.axonQuicAddr = "old.example.ts.net:7421"
        let model = SettingsViewModel(config: cfg)
        XCTAssertEqual(model.axonQuicAddr, "old.example.ts.net:7421")

        let noQuic = model.applyImportedPairingURI("nekox://pair?url=https%3A%2F%2Fnew.example.ts.net%3A7420&token=tok1&name=hub")
        XCTAssertNotNil(noQuic)
        XCTAssertEqual(model.axonURL, "https://new.example.ts.net:7420")
        XCTAssertEqual(model.axonQuicAddr, "", "importing a URI without quicPort must clear stale axonQuicAddr")

        let withQuic = model.applyImportedPairingURI("nekox://pair?url=https%3A%2F%2Fnew.example.ts.net%3A7420&token=tok2&name=hub&quicPort=7422")
        XCTAssertNotNil(withQuic)
        XCTAssertEqual(model.axonQuicAddr, "new.example.ts.net:7422")
    }
}
