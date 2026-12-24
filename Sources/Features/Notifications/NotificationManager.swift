import Foundation
import UserNotifications

public enum NotificationTriggerReason: String, Sendable, Equatable {
    case waiting
    case unreadDone
}

public struct NotificationEvent: Sendable, Equatable {
    public let itemKey: String
    public let title: String
    public let body: String
    public let reason: NotificationTriggerReason
    public let paneID: String

    public init(
        itemKey: String,
        title: String,
        body: String,
        reason: NotificationTriggerReason,
        paneID: String
    ) {
        self.itemKey = itemKey
        self.title = title
        self.body = body
        self.reason = reason
        self.paneID = paneID
    }
}

/// Pure, testable edge-triggered notification evaluator.
/// Emits events only on state transitions into `.waiting` or newly `unreadDone`,
/// never spamming on steady-state repeated polls.
public struct NotificationEvaluator: Sendable {
    private struct SnapshotState: Sendable {
        var state: AgentState
        var unreadDone: Bool
    }

    private var previousStates: [String: SnapshotState] = [:]

    public init() {}

    /// Records the initial state baseline without emitting notifications.
    public mutating func prime(items: [AgentItem]) {
        previousStates.removeAll(keepingCapacity: true)
        for item in items {
            previousStates[item.key] = SnapshotState(state: item.state, unreadDone: item.unreadDone)
        }
    }

    public mutating func evaluate(
        items: [AgentItem],
        isMuted: Bool,
        activeKey: String?,
        isAppActive: Bool,
        hiddenKeys: Set<String> = [],
        suppressedUnreadKeys: Set<String> = []
    ) -> [NotificationEvent] {
        var events: [NotificationEvent] = []
        var liveKeys = Set<String>()
        liveKeys.reserveCapacity(items.count)

        for item in items {
            liveKeys.insert(item.key)
            let prev = previousStates[item.key]
            let current = SnapshotState(state: item.state, unreadDone: item.unreadDone)
            // Always update tracked state even when muted/focused so unmuting never replays stale alerts.
            previousStates[item.key] = current

            guard item.provider.isAgent else { continue }
            guard !hiddenKeys.contains(item.key) else { continue }
            guard !isMuted else { continue }
            if isAppActive && activeKey == item.key {
                continue
            }

            let wasWaiting = prev?.state == .waiting
            let wasDone = (prev?.unreadDone ?? false) || prev?.state == .done
            let isDoneNow = item.unreadDone || item.state == .done

            if item.state == .waiting && !wasWaiting {
                // Always surface confirmation alerts, even for folded child agents.
                let hostLabel = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
                let summary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                events.append(NotificationEvent(
                    itemKey: item.key,
                    title: "\(item.provider.rawValue) @ \(hostLabel) / \(item.pane.session)",
                    body: summary.isEmpty ? "\(item.displayName) 等待你的确认 (\(item.pane.paneID))" : summary,
                    reason: .waiting,
                    paneID: item.pane.paneID
                ))
            } else if isDoneNow && !wasDone && !suppressedUnreadKeys.contains(item.key) {
                let hostLabel = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
                let summary = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                events.append(NotificationEvent(
                    itemKey: item.key,
                    title: "\(item.provider.rawValue) @ \(hostLabel) / \(item.pane.session)",
                    body: summary.isEmpty ? "\(item.displayName) 已完成 (\(item.pane.paneID))" : summary,
                    reason: .unreadDone,
                    paneID: item.pane.paneID
                ))
            }
        }

        previousStates = previousStates.filter { liveKeys.contains($0.key) }
        return events
    }
}

private final class NotificationDelegateProxy: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let onSelectItemKey: @Sendable (String, @escaping @Sendable () -> Void) -> Void
    private let isMutedProvider: @Sendable () -> Bool

    init(
        onSelectItemKey: @escaping @Sendable (String, @escaping @Sendable () -> Void) -> Void,
        isMutedProvider: @escaping @Sendable () -> Bool
    ) {
        self.onSelectItemKey = onSelectItemKey
        self.isMutedProvider = isMutedProvider
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if isMutedProvider() {
            completionHandler([])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else {
            completionHandler()
            return
        }
        guard let itemKey = NotificationManager.extractItemKey(
            userInfo: response.notification.request.content.userInfo,
            identifier: response.notification.request.identifier
        ) else {
            completionHandler()
            return
        }
        final class CompletionBox: @unchecked Sendable {
            let handler: () -> Void
            init(_ handler: @escaping () -> Void) { self.handler = handler }
        }
        let box = CompletionBox(completionHandler)
        onSelectItemKey(itemKey) {
            box.handler()
        }
    }
}

public enum NotificationAuthorizationSummary: String, Sendable, Equatable {
    case authorized
    case denied
    case notDetermined
    case provisional
    case unavailable
}

@MainActor
public final class NotificationManager {
    public var onSelectItemKey: (@MainActor (String) -> Void)?

    private var evaluator = NotificationEvaluator()
    private var didPrime = false
    private var didStart = false
    private var delegateProxy: NotificationDelegateProxy?
    private let mutedLock = NSLock()
    private nonisolated(unsafe) var currentMuted = false

    public init() {}

    /// Extracts the target pane key from notification userInfo, falling back to the request identifier prefix.
    public nonisolated static func extractItemKey(
        userInfo: [AnyHashable: Any],
        identifier: String
    ) -> String? {
        if let raw = userInfo["itemKey"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        for prefix in ["nekox.waiting.", "nekox.unreadDone."] where identifier.hasPrefix(prefix) {
            let candidate = String(identifier.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty { return candidate }
        }
        return nil
    }

    /// Guard against calling `UNUserNotificationCenter.current()` under `xctest` or non-`.app` binaries.
    public nonisolated static func canUseSystemNotificationCenter(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        bundleURL: URL = Bundle.main.bundleURL
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        guard let bundleIdentifier, !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return bundleURL.pathExtension == "app"
    }

    public func setMuted(_ muted: Bool) {
        mutedLock.withLock {
            currentMuted = muted
        }
    }

    public func start() {
        guard !didStart else { return }
        didStart = true
        guard Self.canUseSystemNotificationCenter() else { return }

        let proxy = NotificationDelegateProxy(
            onSelectItemKey: { [weak self] itemKey, done in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.onSelectItemKey?(itemKey)
                        done()
                    }
                }
            },
            isMutedProvider: { [weak self] in
                guard let self else { return true }
                return self.mutedLock.withLock { self.currentMuted }
            }
        )
        self.delegateProxy = proxy

        let center = UNUserNotificationCenter.current()
        center.delegate = proxy
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public func fetchAuthorizationStatus() async -> NotificationAuthorizationSummary {
        guard Self.canUseSystemNotificationCenter() else {
            return .unavailable
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        case .provisional:
            return .provisional
        @unknown default:
            return .unavailable
        }
    }

    public func postSystemNotification(
        for event: NotificationEvent,
        identifier: String? = nil
    ) async -> Bool {
        guard Self.canUseSystemNotificationCenter() else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = .default
        content.userInfo = ["itemKey": event.itemKey]

        let requestID = identifier ?? "nekox.\(event.reason.rawValue).\(event.itemKey)"
        let request = UNNotificationRequest(
            identifier: requestID,
            content: content,
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    public func sendTestNotification(
        targetItemKey: String = "",
        targetPaneID: String = ""
    ) async -> (
        event: NotificationEvent,
        systemDelivered: Bool,
        status: NotificationAuthorizationSummary
    ) {
        let event = NotificationEvent(
            itemKey: targetItemKey,
            title: L10n.s("Nekox 测试通知", "Nekox Test Notification"),
            body: L10n.s(
                "当后台 Agent 完成任务或等待确认时，这里会弹出提醒。",
                "Alerts appear here when a background agent finishes or waits for input."
            ),
            reason: .unreadDone,
            paneID: targetPaneID
        )
        var status = await fetchAuthorizationStatus()
        guard status != .unavailable else {
            return (event, false, .unavailable)
        }
        if status == .notDetermined {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            status = await fetchAuthorizationStatus()
        }
        let delivered = await postSystemNotification(
            for: event,
            identifier: "nekox.test.\(UUID().uuidString)"
        )
        return (event, delivered, status)
    }

    @discardableResult
    public func processSnapshots(
        _ snapshots: [HostSnapshot],
        hiddenStore: HiddenStore,
        isMuted: Bool,
        activeKey: String?,
        isAppActive: Bool,
        hideChildUnread: Bool = true
    ) -> [NotificationEvent] {
        setMuted(isMuted)

        var items: [AgentItem] = []
        var hiddenKeys = Set<String>()
        var suppressedUnreadKeys = Set<String>()
        for snap in snapshots {
            for var item in snap.items {
                if !item.isAxonBacked, let custom = hiddenStore.customName(for: item.key) {
                    item.displayName = custom
                }
                items.append(item)
                if hiddenStore.isItemHidden(item).hidden {
                    hiddenKeys.insert(item.key)
                }
                if hideChildUnread && item.isSpawnedChildAgent {
                    suppressedUnreadKeys.insert(item.key)
                }
            }
        }

        if !didPrime {
            didPrime = true
            evaluator.prime(items: items)
            return []
        }

        let events = evaluator.evaluate(
            items: items,
            isMuted: isMuted,
            activeKey: activeKey,
            isAppActive: isAppActive,
            hiddenKeys: hiddenKeys,
            suppressedUnreadKeys: suppressedUnreadKeys
        )

        guard Self.canUseSystemNotificationCenter(), !events.isEmpty else {
            return events
        }

        let center = UNUserNotificationCenter.current()
        for event in events {
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default
            content.userInfo = ["itemKey": event.itemKey]

            let request = UNNotificationRequest(
                identifier: "nekox.\(event.reason.rawValue).\(event.itemKey)",
                content: content,
                trigger: nil
            )
            center.add(request)
        }
        return events
    }
}
