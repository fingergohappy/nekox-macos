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

    private var isScreenLocked: Bool = false
    private var isDisplayAsleep: Bool = false
    private var lastReportedActive: Bool = false
    private var isStarted: Bool = false
    private var heartbeatTask: Task<Void, Never>?
    private var distributedObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    public init(defaults: UserDefaults = .standard) {
        if let existing = defaults.string(forKey: Self.clientIDDefaultsKey), !existing.isEmpty {
            self.clientID = existing
        } else {
            let generated = "nekox-macos-\(UUID().uuidString.lowercased())"
            defaults.set(generated, forKey: Self.clientIDDefaultsKey)
            self.clientID = generated
        }
        self.isScreenLocked = Self.readSystemScreenLocked()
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
        installObservers()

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
        removeObservers()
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

    private func installObservers() {
        let distCenter = DistributedNotificationCenter.default()
        distributedObservers.append(
            distCenter.addObserver(
                forName: NSNotification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenLocked = true
                    await self?.sendPresenceTick(forceRevoke: true)
                }
            }
        )
        distributedObservers.append(
            distCenter.addObserver(
                forName: NSNotification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenLocked = false
                    await self?.sendPresenceTick(forceRevoke: false)
                }
            }
        )

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isDisplayAsleep = true
                    await self?.sendPresenceTick(forceRevoke: true)
                }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isDisplayAsleep = false
                    await self?.sendPresenceTick(forceRevoke: false)
                }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isDisplayAsleep = true
                    await self?.sendPresenceTick(forceRevoke: true)
                }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isDisplayAsleep = false
                    await self?.sendPresenceTick(forceRevoke: false)
                }
            }
        )
    }

    private func removeObservers() {
        let distCenter = DistributedNotificationCenter.default()
        for obs in distributedObservers {
            distCenter.removeObserver(obs)
        }
        distributedObservers.removeAll()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func sendPresenceTick(forceRevoke: Bool) async {
        guard let axonClient else { return }
        let idleSec = Self.readSystemIdleSeconds()
        let locked = isScreenLocked || Self.readSystemScreenLocked()
        let snapshot = DesktopPresenceSnapshot(
            enabled: enabled && !forceRevoke,
            isScreenLocked: locked,
            isDisplayAsleep: isDisplayAsleep,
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

    private static func readSystemScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }
}
