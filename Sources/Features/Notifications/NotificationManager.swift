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
    /// Source of `body`, for views that can show styles. System banners show plain text only.
    public let markdown: String?

    public init(
        itemKey: String,
        title: String,
        body: String,
        reason: NotificationTriggerReason,
        paneID: String,
        markdown: String? = nil
    ) {
        self.markdown = markdown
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
        var doneRev: UInt64 = 0
    }

    private var previousStates: [String: SnapshotState] = [:]
    private var lastNotifiedDoneRev: [String: UInt64] = [:]

    public init() {}

    /// Records the initial state baseline without emitting notifications.
    public mutating func prime(items: [AgentItem]) {
        previousStates.removeAll(keepingCapacity: true)
        lastNotifiedDoneRev.removeAll(keepingCapacity: true)
        baseline(items: items)
    }

    /// Merges newly-connected host items into the tracked baseline without clearing other hosts.
    public mutating func baseline(items: [AgentItem]) {
        for item in items {
            previousStates[item.key] = SnapshotState(
                state: item.state,
                unreadDone: item.unreadDone,
                doneRev: item.pane.doneRev
            )
            if item.pane.doneRev > 0 {
                lastNotifiedDoneRev[item.key] = max(lastNotifiedDoneRev[item.key] ?? 0, item.pane.doneRev)
            }
        }
    }

    @MainActor
    public mutating func evaluate(
        items: [AgentItem],
        isMuted: Bool,
        activeKey: String? = nil,
        visibleKeys: Set<String> = [],
        isAppActive: Bool,
        hiddenKeys: Set<String> = [],
        suppressedUnreadKeys: Set<String> = [],
        preservedKeys: Set<String> = [],
        offlineHostIDs: Set<String> = []
    ) -> [NotificationEvent] {
        var events: [NotificationEvent] = []
        var liveKeys = Set<String>()
        liveKeys.reserveCapacity(items.count)

        for item in items {
            liveKeys.insert(item.key)
            let prev = previousStates[item.key]
            let current = SnapshotState(
                state: item.state,
                unreadDone: item.unreadDone,
                doneRev: item.pane.doneRev
            )
            // Always update tracked state even when muted/focused so unmuting never replays stale alerts.
            previousStates[item.key] = current

            let prevNotifiedRev = lastNotifiedDoneRev[item.key] ?? 0
            let wasWaiting = prev?.state == .waiting
            let wasDone = (prev?.state != .running) && ((prev?.unreadDone ?? false) || prev?.state == .done)
            let isDoneNow = (item.state != .running) && (item.unreadDone || item.state == .done)
            let tracksDoneRev = item.isAxonBacked
                || item.pane.doneRev > 0
                || prevNotifiedRev > 0
                || (prev?.doneRev ?? 0) > 0
            let hasNewDoneRev = item.pane.doneRev > 0 && item.pane.doneRev > prevNotifiedRev
            let shouldNotifyDone = isDoneNow && (tracksDoneRev ? hasNewDoneRev : !wasDone)

            // Record doneRev before early-continues so muted/focused/hidden turns never replay after flaps.
            if isDoneNow && item.pane.doneRev > 0 {
                lastNotifiedDoneRev[item.key] = max(prevNotifiedRev, item.pane.doneRev)
            }

            guard item.provider.isAgent else { continue }
            guard !hiddenKeys.contains(item.key) else { continue }
            guard !isMuted else { continue }
            if isAppActive && (activeKey == item.key || visibleKeys.contains(item.key)) {
                continue
            }

            if item.state == .waiting && !wasWaiting {
                // Always surface confirmation alerts, even for folded child agents.
                let hostLabel = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
                let summary = item.plainSummary
                events.append(NotificationEvent(
                    itemKey: item.key,
                    title: "\(item.provider.rawValue) @ \(hostLabel) / \(item.pane.session)",
                    body: summary.isEmpty ? L10n.s("\(item.displayName) 等待你的确认", "\(item.displayName) is waiting for you") + " (\(item.pane.paneID))" : summary,
                    reason: .waiting,
                    paneID: item.pane.paneID
                ))
            } else if shouldNotifyDone && !suppressedUnreadKeys.contains(item.key) {
                let hostLabel = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
                let summary = item.plainSummary
                events.append(NotificationEvent(
                    itemKey: item.key,
                    title: "\(item.provider.rawValue) @ \(hostLabel) / \(item.pane.session)",
                    body: summary.isEmpty ? L10n.s("\(item.displayName) 已完成", "\(item.displayName) is done") + " (\(item.pane.paneID))" : summary,
                    reason: .unreadDone,
                    paneID: item.pane.paneID,
                    markdown: summary.isEmpty ? nil : item.summary
                ))
            }
        }

        previousStates = previousStates.filter { key, _ in
            if liveKeys.contains(key) || preservedKeys.contains(key) {
                return true
            }
            if !offlineHostIDs.isEmpty,
               let colon = key.firstIndex(of: ":"),
               offlineHostIDs.contains(String(key[..<colon]))
            {
                return true
            }
            return false
        }
        return events
    }
}

private final class NotificationDelegateProxy: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let onSelectItemKey: @Sendable (String, @escaping @Sendable () -> Void) -> Void
    /// Answers whether the system shows it.
    private let mayPresent: @Sendable (NotificationEvent, @escaping @Sendable (Bool) -> Void) -> Void
    private let isMutedProvider: @Sendable () -> Bool

    init(
        onSelectItemKey: @escaping @Sendable (String, @escaping @Sendable () -> Void) -> Void,
        mayPresent: @escaping @Sendable (NotificationEvent, @escaping @Sendable (Bool) -> Void) -> Void,
        isMutedProvider: @escaping @Sendable () -> Bool
    ) {
        self.onSelectItemKey = onSelectItemKey
        self.mayPresent = mayPresent
        self.isMutedProvider = isMutedProvider
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if isMutedProvider() { return completionHandler([]) }
        // A test shows what the system does.
        guard let event = NotificationManager.event(from: notification.request) else { return completionHandler([.banner, .sound]) }
        final class CompletionBox: @unchecked Sendable {
            let handler: (UNNotificationPresentationOptions) -> Void
            init(_ handler: @escaping (UNNotificationPresentationOptions) -> Void) { self.handler = handler }
        }
        let box = CompletionBox(completionHandler)
        mayPresent(event) { box.handler($0 ? [.banner, .sound] : []) }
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
    /// Asked just before the system shows one while Nekox is the active app.
    var mayPresent: @MainActor (NotificationEvent) -> Bool = { _ in true }

    private var evaluator = NotificationEvaluator()
    private var didPrime = false
    private var primedOnlineHostIDs: Set<String> = []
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
            mayPresent: { [weak self] event, answer in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { answer(self?.mayPresent(event) ?? true) }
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

    /// A newer one with the same identifier takes the place of the older one.
    nonisolated static func identifier(_ reason: NotificationTriggerReason, _ itemKey: String) -> String { "nekox.\(reason.rawValue).\(itemKey)" }

    nonisolated static func request(for event: NotificationEvent, identifier: String? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = .default
        // With the pane and the source the app can show it itself, if the user is back by then.
        content.userInfo = ["itemKey": event.itemKey, "paneID": event.paneID].merging(event.markdown.map { ["markdown": $0] } ?? [:]) { $1 }
        return UNNotificationRequest(identifier: identifier ?? Self.identifier(event.reason, event.itemKey), content: content, trigger: nil)
    }

    /// Nil for a test.
    nonisolated static func event(from request: UNNotificationRequest) -> NotificationEvent? {
        let content = request.content, info = content.userInfo
        guard let key = info["itemKey"] as? String,
              let reason = [NotificationTriggerReason.waiting, .unreadDone].first(where: { identifier($0, key) == request.identifier })
        else { return nil }
        return NotificationEvent(
            itemKey: key, title: content.title, body: content.body, reason: reason, paneID: info["paneID"] as? String ?? "", markdown: info["markdown"] as? String
        )
    }

    private func post(_ event: NotificationEvent, identifier: String? = nil) async -> Bool {
        guard Self.canUseSystemNotificationCenter() else {
            return false
        }
        let request = Self.request(for: event, identifier: identifier)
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
        let delivered = await post(
            event,
            identifier: "nekox.test.\(UUID().uuidString)"
        )
        return (event, delivered, status)
    }

    /// What the user has to hear of. `NoticeRouter` decides where.
    public func processSnapshots(
        _ snapshots: [HostSnapshot],
        hiddenStore: HiddenStore,
        isMuted: Bool,
        visibleKeys: Set<String>,
        isAppActive: Bool,
        hideChildUnread: Bool = true
    ) -> [NotificationEvent] {
        setMuted(isMuted)

        var allItems: [AgentItem] = []
        var onlineItemsByHost: [(hostID: String, items: [AgentItem])] = []
        var preservedKeys = Set<String>()
        var offlineHostIDs = Set<String>()
        var hiddenKeys = Set<String>()
        var suppressedUnreadKeys = Set<String>()
        let parents = AppState.openers(of: snapshots.flatMap(\.items))
        for snap in snapshots {
            var hostItems: [AgentItem] = []
            hostItems.reserveCapacity(snap.items.count)
            for var item in snap.items {
                if !item.isAxonBacked, let custom = hiddenStore.customName(for: item.key) {
                    item.displayName = custom
                }
                allItems.append(item)
                hostItems.append(item)
                if hiddenStore.isItemHidden(item).hidden {
                    hiddenKeys.insert(item.key)
                }
                if hideChildUnread && item.isChild(in: parents) {
                    suppressedUnreadKeys.insert(item.key)
                }
            }
            if snap.online {
                onlineItemsByHost.append((hostID: snap.host.id, items: hostItems))
            } else {
                offlineHostIDs.insert(snap.host.id)
                for item in hostItems {
                    preservedKeys.insert(item.key)
                }
            }
        }

        if !didPrime {
            didPrime = true
            evaluator.prime(items: allItems)
            primedOnlineHostIDs.formUnion(onlineItemsByHost.map(\.hostID))
            return []
        }

        var itemsToEvaluate: [AgentItem] = []
        for entry in onlineItemsByHost {
            if !primedOnlineHostIDs.contains(entry.hostID) {
                evaluator.baseline(items: entry.items)
                primedOnlineHostIDs.insert(entry.hostID)
                for item in entry.items {
                    preservedKeys.insert(item.key)
                }
            } else {
                itemsToEvaluate.append(contentsOf: entry.items)
            }
        }

        return evaluator.evaluate(
            items: itemsToEvaluate,
            isMuted: isMuted,
            visibleKeys: visibleKeys,
            isAppActive: isAppActive,
            hiddenKeys: hiddenKeys,
            suppressedUnreadKeys: suppressedUnreadKeys,
            preservedKeys: preservedKeys,
            offlineHostIDs: offlineHostIDs
        )
    }
}

extension NotificationManager: SystemNotices {
    func isUsable() async -> Bool {
        guard Self.canUseSystemNotificationCenter() else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return Self.isUsable(
            isAllowed: [.authorized, .provisional].contains(settings.authorizationStatus),
            hasBanners: settings.alertSetting == .enabled && settings.alertStyle != .none,
            hasCenter: settings.notificationCenterSetting == .enabled
        )
    }

    /// Without banners they are still in Notification Center, unless the user has switched that off as well.
    nonisolated static func isUsable(isAllowed: Bool, hasBanners: Bool, hasCenter: Bool) -> Bool { isAllowed && (hasBanners || hasCenter) }

    func add(_ event: NotificationEvent) async -> Bool { await post(event) }

    func withdraw(itemKeys: Set<String>) {
        guard Self.canUseSystemNotificationCenter() else { return }
        let ids = itemKeys.flatMap { [Self.identifier(.waiting, $0), Self.identifier(.unreadDone, $0)] }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}
