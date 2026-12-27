import CoreGraphics
import Foundation

struct DesktopApp: Equatable, Sendable {
    var pid: pid_t
    var bundleID: String
    var name: String
}

/// What the rules need to know about a control on the screen.
struct DesktopElementFacts: Equatable, Sendable {
    /// Its own process, and the one of the window when another process draws a part of it.
    var pids: [pid_t] = []
    var windowID: CGWindowID?
    /// Menus belong to no window.
    var isInMenu = false
    var role = ""
    /// Its title and whatever else says what it does, also from the button around it and from the text in it.
    var labels: [String] = []
    var isSecure = false
    var isTextInput = false
}

/// Where an action would arrive.
struct DesktopTarget: Equatable, Sendable {
    var apps: [DesktopApp] = []
    var windowID: CGWindowID?
    var element: DesktopElementFacts?
    /// Of the button that Return presses.
    var defaultLabels: [String] = []
    /// A password field has the keyboard, but nobody says which.
    var isSecureInputOn = false
    /// The confirmation, the page with the permissions or the button to stop.
    var isOwnControl = false
    /// A shell in Nekox, which is an app like any other in the rest of its windows.
    var isOwnTerminal = false
    /// Opens a file or an address, not only the app.
    var hasLink = false
}

struct DesktopConditions: Equatable, Sendable {
    var isEnabled: Bool
    var isLocked: Bool
    var permissions: DesktopPermissions
}

enum DesktopVerdict: Equatable, Sendable {
    case allow
    case ask(DesktopAsking)
    case refuse(DesktopError)
}

enum DesktopAsking: Equatable, Sendable {
    /// The first time for this caller. The answer counts for a while.
    case forAWhile
    /// For this one action.
    case once(DesktopRisk)
}

enum DesktopRisk: Equatable, Sendable {
    case script
    case shortcut
    case sensitiveApp
    case riskyControl
    case unusualLink
}

/// The rules in docs/axon-channel/desktop/protocol.md of Axon.
enum DesktopRules {
    /// Whatever the target is, so there is no need to look at the screen first.
    static func refusal(of action: DesktopAction, in conditions: DesktopConditions) -> DesktopError? {
        if action == .status { return nil }
        guard conditions.isEnabled else { return DesktopError(.disabled, "Desktop control is turned off in Nekox.") }
        guard !conditions.isLocked else { return DesktopError(.denied, "The screen is locked.") }
        if let permission = action.permission, !conditions.permissions.has(permission) { return .missing(permission) }
        return nil
    }

    static func verdict(for action: DesktopAction, at target: DesktopTarget, isGranted: Bool) -> DesktopVerdict {
        if action.isReading { return .allow }
        if target.isOwnControl { return .refuse(.ownControl) }
        if entersText(action), target.element?.isSecure ?? target.isSecureInputOn {
            return .refuse(DesktopError(.denied, "Password fields are left to the user."))
        }
        if let risk = risk(of: action, at: target) { return .ask(.once(risk)) }
        return isGranted ? .allow : .ask(.forAWhile)
    }

    /// Also keys and actions: they can paste, delete or submit.
    private static func entersText(_ action: DesktopAction) -> Bool {
        switch action {
        case .type, .key, .set, .press: true
        default: false
        }
    }

    private static func risk(of action: DesktopAction, at target: DesktopTarget) -> DesktopRisk? {
        let isSensitive = target.isOwnTerminal || target.apps.contains(where: isSensitive)
        let isRisky: Bool
        switch action {
        case .script: return .script
        case .shortcut: return .shortcut
        case let .open(opening):
            if case let .url(url) = opening, !["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") { return .unusualLink }
            // The file goes to the app as input: a terminal runs it.
            return isSensitive && target.hasLink ? .sensitiveApp : nil
        case .status, .windows, .screenshot, .tree, .scroll: return nil
        case .set: isRisky = false
        case let .press(_, name): isRisky = isRiskyLabel(name ?? "") || isRiskyElement(target.element)
        case .click: isRisky = isRiskyElement(target.element)
        case let .key(key): isRisky = key.isConfirming && confirmsRisk(target)
        case let .type(text): isRisky = text.contains(where: \.isNewline) && confirmsRisk(target)
        }
        if isSensitive { return .sensitiveApp }
        return isRisky ? .riskyControl : nil
    }

    private static func confirmsRisk(_ target: DesktopTarget) -> Bool {
        isRiskyElement(target.element) || target.defaultLabels.contains(where: isRiskyLabel)
    }

    /// The label of a text field says what goes in, not what happens.
    private static func isRiskyElement(_ element: DesktopElementFacts?) -> Bool {
        guard let element, !element.isTextInput else { return false }
        return element.labels.contains(where: isRiskyLabel)
    }

    // MARK: Lists

    static func isSensitive(_ app: DesktopApp) -> Bool {
        let id = app.bundleID.lowercased()
        return sensitiveApps.contains { id == $0 || id.hasPrefix($0 + ".") || ($0.hasSuffix("*") && id.hasPrefix($0.dropLast())) }
    }

    /// In lower case. Each one stands for itself and what is below it, and with `*` for everything that starts so.
    private static let sensitiveApps = [
        // Terminals, and what else runs code that is typed in
        "com.apple.terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "com.mitchellh.ghostty", "org.alacritty", "io.alacritty",
        "com.github.wez.wezterm", "dev.warp", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "dev.commandline.waveterm",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
        // System settings with the processes behind their pages, and the dialogs of the system for passwords and permissions
        "com.apple.systempreferences", "com.apple.settings", "com.apple.preference*", "com.apple.securityagent",
        "com.apple.usernotificationcenter", "com.apple.accessibility.universalaccessauthwarn", "com.apple.localauthentication*",
        "com.apple.coreservices.uiagent",
        // Passwords
        "com.apple.keychainaccess", "com.apple.passwords", "com.1password", "com.agilebits.onepassword*", "com.bitwarden",
        "org.keepassxc", "org.keepassx", "com.lastpass", "com.dashlane", "in.sinew.enpass*", "com.markmcguill.strongbox",
        "me.proton.pass", "com.callpod.keepermac", "com.nordpass", "com.roboform", "io.passwordstore",
    ]

    /// A title like Delete, Send or Pay. Longer texts are content.
    static func isRiskyLabel(_ label: String) -> Bool {
        guard label.count <= 80 else { return false }
        let text = label.lowercased()
        if riskyParts.contains(where: text.contains) { return true }
        let words = text.split { !$0.isLetter }.map(String.init)
        return riskyWords.contains { phrase in
            words.indices.contains { words[$0...].starts(with: phrase) }
        }
    }

    private static let riskyWords: [[String]] = [
        "delete", "deletes", "remove", "erase", "wipe", "trash", "uninstall", "discard", "send", "publish", "pay", "buy", "purchase", "checkout",
        "check out", "place order", "order now", "subscribe", "transfer", "sign out", "signout", "log out", "logout", "log off", "logoff",
        "factory reset", "shut down", "restart",
    ].map { $0.split(separator: " ").map(String.init) }

    private static let riskyParts = [
        "删除", "移除", "抹掉", "抹除", "清空", "废纸篓", "卸载", "放弃更改", "发送", "发布", "付款", "支付", "付费", "购买", "下单", "提交订单", "订阅",
        "转账", "退出登录", "退出账", "登出", "注销", "恢复出厂", "关机", "重新启动",
        "刪除", "傳送", "發送", "發佈", "購買", "轉帳", "垃圾桶",
    ]
}

/// What the user has allowed, for each caller.
struct DesktopGrants: Equatable, Sendable {
    static let duration: Duration = .seconds(30 * 60)

    struct Grant: Equatable, Sendable {
        var caller: DesktopCaller
        /// Goes on while the Mac sleeps, and does not follow changes of the clock.
        var end: ContinuousClock.Instant
    }

    private var grants: [String: Grant] = [:]

    mutating func allow(_ caller: DesktopCaller, at now: ContinuousClock.Instant) {
        guard !caller.id.isEmpty else { return }
        grants[caller.id] = Grant(caller: caller, end: now + Self.duration)
    }

    func covers(_ caller: DesktopCaller, at now: ContinuousClock.Instant) -> Bool {
        grants[caller.id].map { now < $0.end } ?? false
    }

    func active(at now: ContinuousClock.Instant) -> [Grant] {
        grants.values.filter { now < $0.end }.sorted { $0.end < $1.end }
    }

    mutating func remove(_ id: DesktopCaller.ID) { grants[id] = nil }
    mutating func removeAll() { grants = [:] }
}
