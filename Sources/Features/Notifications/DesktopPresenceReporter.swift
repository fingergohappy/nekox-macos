import AppKit
import CoreGraphics
import Foundation

public struct DesktopPresenceSnapshot: Sendable, Equatable {
    public let enabled: Bool
    public let isScreenLocked: Bool
    public let isDisplayAsleep: Bool
    public let idleSeconds: Double
    public let idleThresholdSec: Int

    public init(
        enabled: Bool,
        isScreenLocked: Bool,
        isDisplayAsleep: Bool,
        idleSeconds: Double,
        idleThresholdSec: Int
    ) {
        self.enabled = enabled
        self.isScreenLocked = isScreenLocked
        self.isDisplayAsleep = isDisplayAsleep
        self.idleSeconds = idleSeconds
        self.idleThresholdSec = idleThresholdSec
    }

    public var isDesktopActive: Bool {
        enabled
            && !isScreenLocked
            && !isDisplayAsleep
            && idleSeconds < Double(max(NekoxConfig.minDesktopIdleThresholdSec, idleThresholdSec))
    }
}

@MainActor
public final class DesktopPresenceReporter {
    private static let clientIDDefaultsKey = "nekox.desktopPresence.clientID"
    private static let heartbeatIntervalSec: UInt64 = 15
    private static let leaseTTLSec: Int = 45

    private let clientID: String
    private var axonClient: AxonControlClient?
    private var hostID: String = "mac"
    private var enabled: Bool = true
    private var idleThresholdSec: Int = NekoxConfig.defaultDesktopIdleThresholdSec

    private let screens = ScreenWatch.shared
    private var screenObserver: UUID?
    private var lastReportedActive: Bool = false
    private var isStarted: Bool = false
    private var heartbeatTask: Task<Void, Never>?

    public init(defaults: UserDefaults = .standard) {
        if let existing = defaults.string(forKey: Self.clientIDDefaultsKey), !existing.isEmpty {
            self.clientID = existing
        } else {
            let generated = "nekox-macos-\(UUID().uuidString.lowercased())"
            defaults.set(generated, forKey: Self.clientIDDefaultsKey)
            self.clientID = generated
        }
    }

    public func configure(
        enabled: Bool,
        idleThresholdSec: Int,
        hostID: String,
        axonClient: AxonControlClient?
    ) {
        let wasEnabled = self.enabled
        self.enabled = enabled
        self.idleThresholdSec = min(
            max(idleThresholdSec, NekoxConfig.minDesktopIdleThresholdSec),
            NekoxConfig.maxDesktopIdleThresholdSec
        )
        let trimmedHost = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty {
            self.hostID = trimmedHost
        }
        let clientChanged = (self.axonClient !== axonClient)
        self.axonClient = axonClient

        guard isStarted else { return }
        if !enabled && (wasEnabled || lastReportedActive) {
            Task { @MainActor [weak self] in
                await self?.sendPresenceTick(forceRevoke: true)
            }
        } else if enabled && (clientChanged || !wasEnabled) {
            Task { @MainActor [weak self] in
                await self?.sendPresenceTick(forceRevoke: false)
            }
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        screenObserver = screens.observe { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await sendPresenceTick(forceRevoke: !screens.isOn)
            }
        }

        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.sendPresenceTick(forceRevoke: false)
                do {
                    try await Task.sleep(for: .seconds(Self.heartbeatIntervalSec))
                } catch {
                    break
                }
            }
        }
    }

    public func stopAndRevoke() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        screenObserver.map(screens.stop)
        screenObserver = nil
        let wasActive = lastReportedActive
        let client = axonClient
        let cid = clientID
        let hid = hostID
        isStarted = false
        lastReportedActive = false

        if wasActive, let client {
            let req = AxonPresenceRequest(
                clientId: cid,
                hostId: hid,
                active: false,
                idleSec: 0,
                ttlSec: Self.leaseTTLSec
            )
            Task {
                _ = try? await client.updatePresence(req)
            }
        }
    }

    private func sendPresenceTick(forceRevoke: Bool) async {
        guard let axonClient else { return }
        let idleSec = Self.readSystemIdleSeconds()
        let snapshot = DesktopPresenceSnapshot(
            enabled: enabled && !forceRevoke,
            isScreenLocked: screens.isLocked,
            isDisplayAsleep: screens.isAsleep,
            idleSeconds: idleSec,
            idleThresholdSec: idleThresholdSec
        )
        let isActive = snapshot.isDesktopActive

        // Only send `active: false` when transitioning away from an active lease (no idle spam).
        if !isActive && !lastReportedActive {
            return
        }

        let req = AxonPresenceRequest(
            clientId: clientID,
            hostId: hostID,
            active: isActive,
            idleSec: Int(max(0, idleSec.rounded(.down))),
            ttlSec: Self.leaseTTLSec
        )
        lastReportedActive = isActive
        do {
            _ = try await axonClient.updatePresence(req)
        } catch {
            // Silently tolerate older daemons returning 404/405/501 or transient disconnects.
        }
    }

    private static func readSystemIdleSeconds() -> Double {
        let anyInput = CGEventType(rawValue: ~0) ?? .null
        let seconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: anyInput
        )
        if seconds.isNaN || seconds.isInfinite || seconds < 0 {
            return 0
        }
        return seconds
    }
}
