import Foundation
@testable import Nekox
import XCTest

final class DesktopPresenceTests: XCTestCase {
    func testSnapshotActiveAndInactiveRules() {
        XCTAssertTrue(DesktopPresenceSnapshot(
            enabled: true,
            isScreenLocked: false,
            isDisplayAsleep: false,
            idleSeconds: 59.9,
            idleThresholdSec: 60
        ).isDesktopActive)

        XCTAssertFalse(DesktopPresenceSnapshot(
            enabled: true,
            isScreenLocked: false,
            isDisplayAsleep: false,
            idleSeconds: 60.0,
            idleThresholdSec: 60
        ).isDesktopActive)

        XCTAssertFalse(DesktopPresenceSnapshot(
            enabled: true,
            isScreenLocked: true,
            isDisplayAsleep: false,
            idleSeconds: 1.0,
            idleThresholdSec: 60
        ).isDesktopActive)

        XCTAssertFalse(DesktopPresenceSnapshot(
            enabled: true,
            isScreenLocked: false,
            isDisplayAsleep: true,
            idleSeconds: 1.0,
            idleThresholdSec: 60
        ).isDesktopActive)

        XCTAssertFalse(DesktopPresenceSnapshot(
            enabled: false,
            isScreenLocked: false,
            isDisplayAsleep: false,
            idleSeconds: 0.0,
            idleThresholdSec: 60
        ).isDesktopActive)
    }

    func testPresenceWireEncodingAndDecoding() throws {
        let req = AxonPresenceRequest(
            clientId: "nekox-macos-test",
            hostId: "mac",
            active: true,
            idleSec: -5,
            ttlSec: 999
        )
        XCTAssertEqual(req.idleSec, 0)
        XCTAssertEqual(req.ttlSec, 120)

        let data = try JSONEncoder().encode(req)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["clientId"] as? String, "nekox-macos-test")
        XCTAssertEqual(obj["client"] as? String, "nekox-macos")
        XCTAssertEqual(obj["hostId"] as? String, "mac")
        XCTAssertEqual(obj["active"] as? Bool, true)
        XCTAssertEqual(obj["ttlSec"] as? Int, 120)

        let respWithExpiry = try JSONDecoder().decode(
            AxonPresenceResponse.self,
            from: Data(#"{"desktopActive":true,"activeClients":2,"expiresAt":"2026-12-24T19:01:00Z"}"#.utf8)
        )
        XCTAssertTrue(respWithExpiry.desktopActive)
        XCTAssertEqual(respWithExpiry.activeClients, 2)
        XCTAssertEqual(respWithExpiry.expiresAt, "2026-12-24T19:01:00Z")

        let respWithoutExpiry = try JSONDecoder().decode(
            AxonPresenceResponse.self,
            from: Data(#"{"desktopActive":false,"activeClients":0}"#.utf8)
        )
        XCTAssertFalse(respWithoutExpiry.desktopActive)
        XCTAssertEqual(respWithoutExpiry.activeClients, 0)
        XCTAssertNil(respWithoutExpiry.expiresAt)
    }

    func testConfigStoreRoundTripsPresenceSettingsAndClampsThreshold() throws {
        var cfg = NekoxConfig.defaults(hostname: "mac")
        cfg.muteMobilePushWhenDesktopActive = false
        cfg.desktopIdleThresholdSec = 120
        let serialized = ConfigStore.serialize(cfg, hostname: "mac")
        XCTAssertTrue(serialized.contains("mute_mobile_push_when_desktop_active = false"))
        XCTAssertTrue(serialized.contains("desktop_idle_threshold_sec = 120"))

        let parsed = try ConfigStore.parse(tomlString: serialized, hostname: "mac")
        XCTAssertFalse(parsed.muteMobilePushWhenDesktopActive)
        XCTAssertEqual(parsed.desktopIdleThresholdSec, 120)

        // Default values omit redundant lines and restore defaults on parse.
        let defaultsTOML = ConfigStore.serialize(NekoxConfig.defaults(hostname: "mac"), hostname: "mac")
        XCTAssertFalse(defaultsTOML.contains("mute_mobile_push_when_desktop_active"))
        XCTAssertFalse(defaultsTOML.contains("desktop_idle_threshold_sec"))
        let defaultsParsed = try ConfigStore.parse(tomlString: defaultsTOML, hostname: "mac")
        XCTAssertTrue(defaultsParsed.muteMobilePushWhenDesktopActive)
        XCTAssertEqual(defaultsParsed.desktopIdleThresholdSec, 60)

        // Out-of-range idle threshold gets clamped cleanly.
        let clampedLow = try ConfigStore.parse(tomlString: "desktop_idle_threshold_sec = 3\n", hostname: "mac")
        XCTAssertEqual(clampedLow.desktopIdleThresholdSec, NekoxConfig.minDesktopIdleThresholdSec)
        let clampedHigh = try ConfigStore.parse(tomlString: "desktop_idle_threshold_sec = 9999\n", hostname: "mac")
        XCTAssertEqual(clampedHigh.desktopIdleThresholdSec, NekoxConfig.maxDesktopIdleThresholdSec)
    }
}
