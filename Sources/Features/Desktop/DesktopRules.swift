import CoreGraphics
import Foundation

struct DesktopApp: Equatable, Sendable {
    var pid: pid_t
    var bundleID: String
    var name: String
}

/// Which control it is, where two can have the same name.
struct DesktopIdentity: Equatable, @unchecked Sendable {
    /// Never changes. An `AXUIElement` is equal to another one of the same control.
    let reference: CFTypeRef

    static func == (one: Self, other: Self) -> Bool { CFEqual(one.reference, other.reference) }
}

/// What the rules need to know about a control on the screen.
struct DesktopElementFacts: Equatable, Sendable {
    /// Its own process, and the one of the window when another process draws a part of it.
    var pids: [pid_t] = []
    var windowID: CGWindowID?
    var windowTitle = DesktopTitle()
    /// Menus belong to no window.
    var isInMenu = false
    var role = ""
    /// The button, link or menu item around it, when it is none itself.
    var enclosingButton: String?
    /// Its title and whatever else says what it does, also from the button around it and from the texts in that.
    var labels: [String] = []
    var isSecure = false
    var isTextInput = false
    /// Of a text input, or of all of the text that it is a paragraph of.
    var text: DesktopIdentity?
    /// The file that the window shows.
    var document: URL?

    static let buttons: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
    ]

    /// They say by themselves whether they take a password. A text for editing in a page does not.
    static let textFields: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    /// What a click would press.
    var button: String? { Self.buttons.contains(role) ? role : enclosingButton }
    /// It only opens a list or a menu, whatever that is about.
    var isOpening: Bool { button == "AXPopUpButton" || button == "AXMenuBarItem" }
    /// Return makes a new line in it.
    var hasLines: Bool { isTextInput && role != "AXTextField" && role != "AXComboBox" }

    /// Two paragraphs of one text are the same.
    func isSameText(as other: Self?) -> Bool { isTextInput && other?.isTextInput == true && text == other?.text }
}

/// The title of a window. Many have a spinner in them, which makes no difference.
struct DesktopTitle: Equatable, Sendable {
    var text = ""

    private var content: String {
        let kept = text.unicodeScalars.filter { $0.properties.generalCategory != .otherSymbol && !"·•*".unicodeScalars.contains($0) }
        return String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: " ")
    }

    static func == (one: Self, other: Self) -> Bool { one.content == other.content }
}

/// Where an action would arrive.
struct DesktopTarget: Equatable, Sendable {
    /// Empty when nobody can say, as for a part of the menu bar.
    var apps: [DesktopApp] = []
    var windowID: CGWindowID?
    var windowTitle = DesktopTitle()
    var element: DesktopElementFacts?
    /// Of the button that Return presses.
    var defaultLabels: [String] = []
    /// What is chosen in an open menu or list, for Return to take.
    var highlighted: [String] = []
    /// The buttons of the dialog in front. Only for the shortcut that does not save.
    var dialogLabels: [String] = []
    /// A password field has the keyboard, but nobody says which.
    var isSecureInputOn = false
    /// What allows or stops desktop control, or sets up what Nekox runs.
    var isOwnControl = false
    /// A shell in Nekox, which is an app like any other in the rest of its windows.
    var isOwnTerminal = false
    /// What will be opened. It is looked up once, so that nobody can put something else in its place.
    var located: DesktopLocated?

    /// The keyboard is still where it was. A title may change by what is typed.
    func isSamePlace(as other: DesktopTarget) -> Bool {
        func place(_ target: DesktopTarget) -> DesktopTarget {
            var target = target
            target.windowTitle = DesktopTitle()
            target.element?.windowTitle = DesktopTitle()
            return target
        }
        return place(self) == place(other)
    }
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

/// Why, so that the user sees just that.
enum DesktopRisk: Equatable, Sendable {
    case script
    case shortcut
    /// Nil for a shell in Nekox.
    case sensitiveApp(DesktopApp?)
    /// With the label or the name that says so.
    case riskyControl(String)
    case riskyKey
    case unusualOpening
    /// It cannot even be told which app the action would reach.
    case unknown
}

/// The rules in docs/axon-channel/desktop/protocol.md of Axon. What the user allows for half an hour is ordinary work in ordinary
/// apps. Only a risk that is recognized is asked for each time: who is asked at every step no longer reads.
enum DesktopRules {
    /// Whatever the target is, so there is no need to look at the screen first.
    static func refusal(of action: DesktopAction, in conditions: DesktopConditions) -> DesktopError? {
        if action == .status { return nil }
        guard conditions.isEnabled else { return DesktopError(.disabled, "Desktop control is turned off in Nekox.") }
        guard !conditions.isLocked else { return DesktopError(.denied, "The screen is locked.") }
        // The user has to be able to read it.
        guard action.texts.allSatisfy({ $0.utf16.count <= DesktopTyping.maxLength }) else {
            return DesktopError(.invalid, "The text is too long. The limit is \(DesktopTyping.maxLength) characters.")
        }
        if let permission = action.permission, !conditions.permissions.has(permission) { return .missing(permission) }
        return nil
    }

    static func verdict(for action: DesktopAction, at target: DesktopTarget, isGranted: Bool) -> DesktopVerdict {
        if target.isOwnControl { return .refuse(.ownControl) }
        if entersText(action), isSecure(target) { return .refuse(DesktopError(.denied, "Password fields are left to the user.")) }
        if let risk = risk(of: action, at: target) { return .ask(.once(risk)) }
        return isGranted || action.isReading ? .allow : .ask(.forAWhile)
    }

    /// Also keys and actions: they can paste, delete or submit.
    private static func entersText(_ action: DesktopAction) -> Bool {
        switch action {
        case .type, .key, .set, .press: true
        default: false
        }
    }

    /// Some apps name only what is around the password field. Then the system still says that there is one.
    private static func isSecure(_ target: DesktopTarget) -> Bool {
        guard let element = target.element else { return target.isSecureInputOn }
        return element.isSecure || target.isSecureInputOn && !DesktopElementFacts.textFields.contains(element.role)
    }

    private static func risk(of action: DesktopAction, at target: DesktopTarget) -> DesktopRisk? {
        switch action {
        case .script: return .script
        case .shortcut: return .shortcut
        case let .open(opening): return risk(of: opening, target.located)
        // A picture of the whole screen comes without the windows of these apps.
        case .status, .windows, .screenshot(.display): return nil
        case .screenshot, .tree: return target.apps.isEmpty ? .unknown : target.apps.first(where: isPrivate).map { .sensitiveApp($0) }
        case .scroll: return nil
        case .press, .set, .click, .type, .key: break
        }
        if target.apps.isEmpty { return .unknown }
        if let app = target.apps.first(where: isSensitive) { return .sensitiveApp(app) }
        if target.isOwnTerminal { return .sensitiveApp(nil) }
        if let label = riskyLabel(of: action, at: target) { return .riskyControl(label) }
        return isRiskyKey(action, at: target) ? .riskyKey : nil
    }

    private static func risk(of opening: DesktopOpening, _ located: DesktopLocated?) -> DesktopRisk? {
        guard let located else { return .unknown }
        if case let .url(url) = opening, !["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") { return .unusualOpening }
        guard isInstalled(located.application) else { return .unusualOpening }
        guard let link = located.link else { return nil }
        // The file goes to the app as input: a terminal runs it.
        if isSensitive(located.app) { return .sensitiveApp(located.app) }
        return link.isFileURL && programFiles.contains(link.pathExtension.lowercased()) ? .unusualOpening : nil
    }

    /// Elsewhere anybody can put an app, with a script in it.
    static func isInstalled(_ application: URL) -> Bool {
        let path = application.resolvingSymlinksInPath().path
        return systemFolders.contains(where: path.hasPrefix)
    }

    /// The name of what would be pressed, if it says that it deletes, sends or pays.
    private static func riskyLabel(of action: DesktopAction, at target: DesktopTarget) -> String? {
        let element = target.element
        // The label of a text field says what goes in, not what happens.
        let own = element.map { $0.isTextInput || $0.isOpening ? [] : $0.labels } ?? []
        // The keyboard presses only buttons.
        let focused = (element?.button == nil ? [] : own) + (element?.isTextInput == true ? [] : target.highlighted)
        let onReturn = focused + target.highlighted + target.defaultLabels
        let named: [String] = switch action {
        case let .press(_, name): [name ?? ""] + own + (name == "AXConfirm" ? target.highlighted + target.defaultLabels : [])
        case .click: own
        case let .key(key): key.isWithoutSaving ? target.dialogLabels : key.isReturn ? onReturn : key.isConfirming ? focused : []
        case let .type(text): text.contains(where: \.isNewline) ? onReturn : text.contains(" ") ? focused : []
        default: []
        }
        return named.first(where: isRiskyLabel)
    }

    private static func isRiskyKey(_ action: DesktopAction, at target: DesktopTarget) -> Bool {
        let sends = target.apps.contains(where: isForMessages)
        return switch action {
        case let .key(key): key.isRisky || sends && (key.isReturn || key.isSendingMail)
        case let .type(text): sends && text.contains(where: \.isNewline)
        // The same as Return.
        case let .press(_, name): sends && name == "AXConfirm"
        default: false
        }
    }

    // MARK: Lists

    /// Only an administrator can put something there. Safari is in the last two.
    private static let systemFolders = [
        "/Applications/", "/System/Applications/", "/System/Library/", "/System/Cryptexes/", "/System/Volumes/Preboot/Cryptexes/",
    ]

    /// Files that run something, or lead somewhere else.
    private static let programFiles: Set<String> = [
        "command", "tool", "sh", "bash", "zsh", "fish", "py", "rb", "pl", "js", "jar", "scpt", "scptd", "applescript", "workflow", "action",
        "shortcut", "terminal", "pkg", "mpkg", "dmg", "mobileconfig", "prefpane", "webloc", "inetloc", "fileloc", "afploc", "url",
    ]

    static func isSensitive(_ app: DesktopApp) -> Bool { isListed(app, in: sensitiveApps) || isPrivate(app) }

    /// Also not to be looked at without a question.
    static func isPrivate(_ app: DesktopApp) -> Bool { isPrivate(app.bundleID) }
    static func isPrivate(_ bundleID: String) -> Bool { isListed(bundleID, in: privateApps) }

    /// Return sends there.
    static func isForMessages(_ app: DesktopApp) -> Bool { isListed(app, in: messageApps) }

    private static func isListed(_ app: DesktopApp, in list: [String]) -> Bool { isListed(app.bundleID, in: list) }

    private static func isListed(_ bundleID: String, in list: [String]) -> Bool {
        let id = bundleID.lowercased()
        return list.contains { id == $0 || id.hasPrefix($0 + ".") || ($0.hasSuffix("*") && id.hasPrefix($0.dropLast())) }
    }

    // In lower case. Each one stands for itself and what is below it, and with `*` for everything that starts so.

    private static let sensitiveApps = [
        // Terminals, and what else runs code that is typed in
        "com.apple.terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "com.mitchellh.ghostty", "org.alacritty", "io.alacritty",
        "com.github.wez.wezterm", "dev.warp", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "dev.commandline.waveterm",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
        // Editors with a terminal in them
        "com.microsoft.vscode*", "com.vscodium*", "com.visualstudio.code*", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf*",
        "com.trae*", "dev.kiro*", "com.google.antigravity*", "dev.zed*", "com.apple.dt", "com.jetbrains", "com.google.android.studio*",
        "com.panic.nova*", "org.gnu.emacs*", "org.vim.macvim*", "com.neovide*", "com.qvacua.vimr*",
        // What starts scripts and commands
        "com.raycast*", "com.runningwithcrayons.alfred*", "at.obdev.launchbar*", "com.apple.spotlight", "org.hammerspoon*",
        "com.stairways.keyboardmaestro*", "com.hegenberg.bettertouchtool*", "com.apple.installer",
        // System settings with the processes behind their pages, and the dialogs of the system for passwords and permissions
        "com.apple.systempreferences", "com.apple.settings", "com.apple.preference*", "com.apple.securityagent",
        "com.apple.usernotificationcenter", "com.apple.accessibility.universalaccessauthwarn", "com.apple.localauthentication*",
        "com.apple.coreservices.uiagent",
    ]

    private static let privateApps = [
        "com.apple.keychainaccess", "com.apple.passwords*", "com.1password", "com.agilebits.onepassword*", "com.bitwarden",
        "org.keepassxc", "org.keepassx", "com.lastpass", "com.dashlane", "in.sinew.enpass*", "com.markmcguill.strongbox",
        "me.proton.pass", "com.callpod.keepermac", "com.nordpass", "com.roboform", "io.passwordstore",
    ]

    private static let messageApps = [
        "com.apple.mobilesms", "com.apple.mail", "com.tencent.xinwechat", "com.tencent.qq", "com.tencent.wework*", "com.tencent.meeting*",
        "com.tinyspeck.slackmacgap", "ru.keepcoder.telegram", "org.telegram*", "com.tdesktop*", "net.whatsapp*", "com.hnc.discord*",
        "com.microsoft.teams*", "com.microsoft.outlook", "com.electron.lark*", "com.larksuite*", "com.bytedance.macos.feishu*",
        "com.bytedance.lark*", "com.alibaba.dingtalk*", "org.whispersystems.signal*", "jp.naver.line*", "com.facebook.archon*",
        "org.mozilla.thunderbird*", "com.readdle.smartemail*", "com.readdle.sparkdesktop*", "it.bloop.airmail*", "com.superhuman*",
        "com.skype*", "us.zoom*", "com.mimestream*", "im.riot*", "com.kakao*", "com.viber*",
    ]

    /// A title like Delete, Send or Pay. Longer texts are content.
    static func isRiskyLabel(_ label: String) -> Bool {
        guard label.count <= 80 else { return false }
        // Hidden characters or other forms of the letters must not hide a word.
        let visible = String(String.UnicodeScalarView(label.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        let text = visible.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        if riskyParts.contains(where: text.contains) { return true }
        let words = text.split { !$0.isLetter }.map(String.init)
        return riskyWords.contains { phrase in
            words.indices.contains { words[$0...].starts(with: phrase) }
        }
    }

    private static let riskyWords: [[String]] = [
        "delete", "deletes", "remove", "erase", "wipe", "trash", "uninstall", "discard", "send", "publish", "pay", "buy", "purchase", "checkout",
        "check out", "place order", "order now", "subscribe", "transfer", "sign out", "signout", "log out", "logout", "log off", "logoff",
        "factory reset", "shut down", "restart", "don t save", "axdelete",
    ].map { $0.split(separator: " ").map(String.init) }

    private static let riskyParts = [
        "删除", "移除", "抹掉", "抹除", "清空", "废纸篓", "卸载", "放弃更改", "发送", "发布", "付款", "支付", "付费", "购买", "下单", "提交订单", "订阅",
        "转账", "退出登录", "退出账", "登出", "注销", "恢复出厂", "关机", "重新启动", "不保存", "不存储",
        "刪除", "傳送", "發送", "發佈", "購買", "轉帳", "垃圾桶", "不儲存",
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
