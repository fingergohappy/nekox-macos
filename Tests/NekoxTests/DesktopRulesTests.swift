import Carbon.HIToolbox
@testable import Nekox
import XCTest

final class DesktopRulesTests: XCTestCase {
    private let everything: [DesktopAction] = [
        .windows, .screenshot(.frontWindow), .tree(windowID: nil, depth: nil), .press(.init(snapshot: "s", id: "1"), action: nil),
        .set(.init(snapshot: "s", id: "1"), text: "a"), .click(.zero, button: .left, count: 1), .scroll(.zero, dx: 0, dy: 1), .type("a"),
        .key(.tab), .open(.app("Safari")), .shortcut(name: "a", input: nil), .script("return 1"),
    ]
    private let element = DesktopElementID(snapshot: "s", id: "1")
    private let click = DesktopAction.click(.zero, button: .left, count: 1)
    private let safari = DesktopApp(pid: 7, bundleID: "com.apple.Safari", name: "Safari")

    private func conditions(on: Bool = true, locked: Bool = false, screen: Bool = true, accessibility: Bool = true) -> DesktopConditions {
        DesktopConditions(isEnabled: on, isLocked: locked, permissions: .init(screen: screen, accessibility: accessibility))
    }

    private func verdict(_ action: DesktopAction, _ target: DesktopTarget = .init(), granted: Bool = true) -> DesktopVerdict {
        DesktopRules.verdict(for: action, at: target, isGranted: granted)
    }

    /// With a text field, so that it is known where everything goes.
    private func app(_ id: String) -> DesktopTarget {
        DesktopTarget(apps: [.init(pid: 1, bundleID: id, name: "")], element: .init(role: "AXTextArea", isTextInput: true), located: located())
    }

    private func located(_ application: String = "/Applications/Any.app", id: String = "a.b", link: String? = nil) -> DesktopLocated {
        DesktopLocated(app: .init(pid: 0, bundleID: id, name: ""), application: URL(fileURLWithPath: application), link: link.flatMap(URL.init(string:)))
    }

    private func labeled(_ labels: String..., role: String = "AXButton", isInput: Bool = false) -> DesktopTarget {
        DesktopTarget(apps: [safari], element: .init(role: role, labels: labels, isTextInput: isInput))
    }

    func testOnlyTheStatusWorksWhileTheSwitchIsOffOrTheScreenIsLocked() {
        for action in everything {
            XCTAssertEqual(DesktopRules.refusal(of: action, in: conditions(on: false))?.code, .disabled)
            XCTAssertEqual(DesktopRules.refusal(of: action, in: conditions(locked: true))?.code, .denied)
            XCTAssertNil(DesktopRules.refusal(of: action, in: conditions()))
        }
        XCTAssertNil(DesktopRules.refusal(of: .status, in: conditions(on: false, locked: true, screen: false, accessibility: false)))
    }

    func testAMissingPermissionIsNamed() {
        for action in everything {
            let error = DesktopRules.refusal(of: action, in: conditions(screen: false, accessibility: false))
            switch action {
            case .windows, .screenshot: XCTAssertEqual(error, .missing(.screen))
            case .open, .shortcut, .script: XCTAssertNil(error)
            default: XCTAssertEqual(error, .missing(.accessibility))
            }
        }
        XCTAssertTrue(DesktopError.missing(.screen).message.contains("Screen Recording"))
    }

    func testLookingNeedsNoConsentAndActingNeedsItOnce() {
        for action in everything {
            if action.isReading {
                XCTAssertEqual(verdict(action, app("com.apple.Safari"), granted: false), .allow)
            } else if case .script = action {
                continue
            } else if case .shortcut = action {
                continue
            } else {
                XCTAssertEqual(verdict(action, app("com.apple.Safari"), granted: false), .ask(.forAWhile))
                XCTAssertEqual(verdict(action, app("com.apple.Safari")), .allow)
            }
        }
    }

    // MARK: - Ordinary work and what is asked for

    private func focus(_ role: String, _ labels: String..., isInput: Bool = false, app: String = "com.apple.Safari") -> DesktopTarget {
        DesktopTarget(apps: [.init(pid: 7, bundleID: app, name: "")], element: .init(role: role, labels: labels, isTextInput: isInput))
    }

    private func key(_ text: String) -> DesktopAction { .key(DesktopKey(parsing: text)!) }

    /// What an agent that is allowed for half an hour does all the time.
    func testOrdinaryActionsAreNotAskedFor() {
        let press = DesktopAction.press(element, action: nil), nothing = DesktopTarget(apps: [safari])
        let page = focus("AXWebArea"), editor = focus("AXGroup", "Message body"), field = focus("AXTextField", "Name", isInput: true)
        let area = focus("AXTextArea", isInput: true)
        let actions: [(what: String, action: DesktopAction, target: DesktopTarget)] = [
            ("a link", click, focus("AXLink", "Pull requests")),
            ("edit in a card", click, focus("AXButton", "Edit")),
            ("a tab", click, focus("AXRadioButton", "Overview")),
            ("an icon button without a name", click, focus("AXButton")),
            ("the same by its element", press, focus("AXButton")),
            ("a checkbox without a name", click, focus("AXCheckBox")),
            ("a list of countries", click, focus("AXPopUpButton", "Country", "Germany")),
            ("a list whose choice is called delete", click, focus("AXPopUpButton", "After 30 days", "Delete")),
            ("a country in the list", click, focus("AXMenuItem", "Austria")),
            ("the menu Edit", click, focus("AXMenuBarItem", "Edit")),
            ("a menu called Transfer", click, focus("AXMenuBarItem", "Transfer")),
            ("Copy in a menu", press, focus("AXMenuItem", "Copy")),
            ("an empty place in a window", click, focus("AXWindow", "Inbox")),
            ("a card", click, focus("AXGroup")),
            ("a place that the app says nothing about", click, nothing),
            ("a field", click, field),
            ("a field about deleting", click, focus("AXTextField", "Type DELETE to confirm", isInput: true)),
            ("text in a field", .type("Ada Lovelace"), field),
            ("text in rich text", .type("Hello there"), editor),
            ("text in a page", .type("Hello there"), page),
            ("text in a box for sending", .type("Hello there"), focus("AXGroup", "Send a message")),
            ("lines in a text", .type("one\ntwo\n"), area),
            ("filling in", .set(element, text: "Ada"), field),
            ("backspace in a text", key("backspace"), area),
            ("backspace in rich text", key("backspace"), editor),
            ("backspace in a page", key("backspace"), page),
            ("return in a search field", key("return"), field),
            ("return in rich text", key("return"), editor),
            ("space in a page", key("space"), page),
            ("tab without a focus", key("tab"), nothing),
            ("escape without a focus", key("escape"), nothing),
            ("down without a focus", key("down"), nothing),
            ("the address", key("cmd+l"), nothing),
            ("a new tab", key("cmd+t"), nothing),
            ("copy", key("cmd+c"), page),
            ("a bookmark", key("cmd+d"), page),
            ("a letter as a command", key("j"), page),
            ("scrolling", .scroll(.zero, dx: 0, dy: 300), nothing),
            ("a page", .open(.url(URL(string: "https://example.com")!)), DesktopTarget(apps: [safari], located: located("/Applications/Safari.app", link: "https://example.com"))),
        ]
        XCTAssertGreaterThanOrEqual(actions.count, 30)
        for (what, action, target) in actions {
            XCTAssertEqual(verdict(action, target), .allow, what)
            XCTAssertEqual(verdict(action, target, granted: false), .ask(.forAWhile), what)
        }
    }

    func testRecognizedRisksAreAskedForEachTime() {
        let press = DesktopAction.press(element, action: nil)
        let mail = "com.apple.mail", chat = "com.tinyspeck.slackmacgap"
        let actions: [(what: String, action: DesktopAction, target: DesktopTarget)] = [
            ("a script", .script("beep"), .init()),
            ("a shortcut", .shortcut(name: "a", input: nil), .init()),
            ("Delete", click, focus("AXButton", "Delete")),
            ("Delete in its description", click, focus("AXButton", "×", "Delete message")),
            ("Delete in a menu", press, focus("AXMenuItem", "Delete…")),
            ("a text that is a button", click, focus("AXStaticText", "删除")),
            ("a link for paying", click, focus("AXLink", "Pay now")),
            ("the action delete", .press(element, action: "AXDelete"), focus("AXRow")),
            ("space on Send", key("space"), focus("AXButton", "Send")),
            ("return on Send", key("return"), focus("AXButton", "Send")),
            ("a line on Send", .type("\n"), focus("AXButton", "Send")),
            ("return in a chat", key("return"), focus("AXTextArea", isInput: true, app: chat)),
            ("return in a mail", key("return"), focus("AXWebArea", app: mail)),
            ("a line in a chat", .type("hi\n"), focus("AXTextArea", isInput: true, app: chat)),
            ("sending a mail", key("cmd+shift+d"), focus("AXWebArea", app: mail)),
            ("to the trash", key("cmd+backspace"), focus("AXList", app: "com.apple.finder")),
            ("emptying the trash", key("cmd+shift+backspace"), focus("AXList", app: "com.apple.finder")),
            ("logging out", key("cmd+shift+q"), focus("AXList", app: "com.apple.finder")),
            ("sending", key("cmd+return"), focus("AXTextArea", isInput: true)),
            ("a terminal", .type("ls"), focus("AXTextArea", isInput: true, app: "com.apple.Terminal")),
            ("an editor", click, focus("AXButton", "Run", app: "com.microsoft.VSCode")),
            ("system settings", click, focus("AXCheckBox", app: "com.apple.systempreferences")),
            ("no app at all", click, .init()),
        ]
        for (what, action, target) in actions {
            guard case .ask(.once) = verdict(action, target) else { XCTFail(what); continue }
        }
    }

    func testAnAppThatIsNotKnownIsAskedForEachTime() {
        let press = DesktopAction.press(element, action: nil)
        for action in [click, press, .type("a"), .key(DesktopKey(parsing: "a")!), .open(.app("a"))] {
            XCTAssertEqual(verdict(action), .ask(.once(.unknown)))
        }
        XCTAssertEqual(verdict(.scroll(.zero, dx: 0, dy: 1)), .allow)
    }

    func testPasswordManagersAreNotReadWithoutAQuestion() {
        let manager = app("com.1password.1password"), risk = DesktopVerdict.ask(.once(.sensitiveApp(app("com.1password.1password").apps[0])))
        XCTAssertEqual(verdict(.tree(windowID: 4, depth: nil), manager), risk)
        XCTAssertEqual(verdict(.screenshot(.window(4)), manager), risk)
        XCTAssertEqual(verdict(.screenshot(.frontWindow), app("com.apple.keychainaccess")), .ask(.once(.sensitiveApp(app("com.apple.keychainaccess").apps[0]))))
        // The whole screen comes without their windows, and terminals may be read.
        XCTAssertEqual(verdict(.screenshot(.display(1))), .allow)
        XCTAssertEqual(verdict(.tree(windowID: 4, depth: nil), app("com.apple.Terminal")), .allow)
        XCTAssertEqual(verdict(.tree(windowID: 4, depth: nil)), .ask(.once(.unknown)))
    }

    func testAppsFromUnusualPlacesAreAskedForEachTime() {
        let open = DesktopAction.open(.app("a"))
        func verdict(_ path: String) -> DesktopVerdict { self.verdict(open, .init(apps: [safari], located: located(path))) }
        for path in ["/Applications/A.app", "/Applications/Utilities/A.app", "/System/Applications/A.app", "/System/Library/CoreServices/Finder.app"] {
            XCTAssertEqual(verdict(path), .allow, path)
        }
        for path in ["/tmp/A.app", "/Users/me/Applications/A.app", "/Volumes/Disk/A.app", "/Applications/../tmp/A.app", "/System/Volumes/Data/Users/me/A.app"] {
            XCTAssertEqual(verdict(path), .ask(.once(.unusualOpening)), path)
        }
    }

    func testScriptsAndShortcutsAreAskedForEachTime() {
        XCTAssertEqual(verdict(.script("beep")), .ask(.once(.script)))
        XCTAssertEqual(verdict(.shortcut(name: "a", input: nil)), .ask(.once(.shortcut)))
    }

    func testInputForSensitiveAppsIsAskedForEachTime() {
        for id in [
            "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "com.apple.systempreferences",
            "com.apple.settings.PrivacySecurity.extension", "com.apple.SecurityAgent", "com.apple.UserNotificationCenter",
            "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.apple.dt.Xcode", "com.jetbrains.intellij", "com.raycast.macos",
            "com.runningwithcrayons.Alfred", "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        ] {
            for action in [click, .type("ls"), .key(.returnKey), .press(element, action: nil), .set(element, text: "a")] {
                XCTAssertEqual(verdict(action, app(id)), .ask(.once(.sensitiveApp(app(id).apps[0]))), id)
            }
            XCTAssertEqual(verdict(.scroll(.zero, dx: 0, dy: 1), app(id)), .allow)
            XCTAssertEqual(verdict(.open(.app("x")), app(id)), .allow, "only starts it")
        }
        for id in ["com.apple.Safari", "com.apple.TerminalLookalike", "com.nekox.app", ""] {
            XCTAssertEqual(verdict(.type("ls"), app(id)), .allow, id)
        }
        // The page belongs to another process than the window.
        var page = app("com.apple.Safari")
        page.apps.append(.init(pid: 2, bundleID: "com.apple.systempreferences", name: ""))
        XCTAssertEqual(verdict(click, page), .ask(.once(.sensitiveApp(page.apps[1]))), "the question names that one")
        // A shell in Nekox, but not the rest of it.
        var nekox = app("com.nekox.app")
        nekox.isOwnTerminal = true
        XCTAssertEqual(verdict(.type("ls"), nekox), .ask(.once(.sensitiveApp(nil))))
    }

    func testRiskyTitlesAreAskedForEachTime() {
        for title in [
            "Delete", "Delete…", "Move to Trash", "SEND", "Send Now", "Pay $12", "Place Order", "Sign Out…", "Log out", "Erase Mac…", "Buy",
            "删除", "删除会话", "发送", "付款", "确认支付", "抹掉", "退出登录", "移到废纸篓", "刪除", "傳送",
        ] {
            XCTAssertEqual(verdict(click, labeled(title)), .ask(.once(.riskyControl(title))), title)
            XCTAssertEqual(verdict(.press(element, action: nil), labeled("", title)), .ask(.once(.riskyControl(title))), title)
        }
        for title in ["OK", "Sender", "Payment History", "Paypal", "Buyer", "Login", "打开", "取消"] {
            XCTAssertEqual(verdict(click, labeled(title)), .allow, title)
        }
        XCTAssertEqual(verdict(click, labeled("Send feedback to", role: "AXTextField", isInput: true)), .allow, "the label of a field")
        XCTAssertEqual(verdict(click, labeled(String(repeating: "word ", count: 30) + "delete")), .allow, "a text and no title")
        XCTAssertEqual(verdict(.press(element, action: "Name: Delete"), labeled("Mail")), .ask(.once(.riskyControl("Name: Delete"))))
        XCTAssertEqual(verdict(.scroll(.zero, dx: 0, dy: 1), labeled("Delete")), .allow)
    }

    func testReturnCountsAsAClickOnTheDefaultButton() {
        var dialog = labeled("Name", role: "AXTextField", isInput: true)
        dialog.defaultLabels = ["Delete"]
        XCTAssertEqual(verdict(.key(.returnKey), dialog), .ask(.once(.riskyControl("Delete"))))
        XCTAssertEqual(verdict(.type("a\n"), dialog), .ask(.once(.riskyControl("Delete"))))
        XCTAssertEqual(verdict(.type("a"), dialog), .allow)
        XCTAssertEqual(verdict(.key(.tab), dialog), .allow)
        XCTAssertEqual(verdict(.key(DesktopKey(parsing: "space")!), labeled("Send")), .ask(.once(.riskyControl("Send"))))
    }

    func testReturnTakesWhatIsChosenInAMenu() {
        var menu = focus("AXPopUpButton", "Actions")
        menu.highlighted = ["Delete"]
        XCTAssertEqual(verdict(key("return"), menu), .ask(.once(.riskyControl("Delete"))))
        XCTAssertEqual(verdict(key("space"), menu), .ask(.once(.riskyControl("Delete"))))
        XCTAssertEqual(verdict(key("down"), menu), .allow)
        XCTAssertEqual(verdict(.press(element, action: "AXConfirm"), menu), .ask(.once(.riskyControl("Delete"))))
        menu.highlighted = ["Rename"]
        XCTAssertEqual(verdict(key("return"), menu), .allow)
        // In a field with a list below, a space is text.
        var field = focus("AXComboBox", isInput: true)
        field.highlighted = ["Remove filter"]
        XCTAssertEqual(verdict(.type("a b"), field), .allow)
        XCTAssertEqual(verdict(.type("a\n"), field), .ask(.once(.riskyControl("Remove filter"))))
    }

    func testTitlesAreTheSameButForTheirSpinner() {
        for (one, other) in [("⠋ build", "⠙ build"), ("✳ Claude", "✻  Claude"), ("· a", "a")] { XCTAssertEqual(DesktopTitle(text: one), .init(text: other)) }
        for (one, other) in [("Pay $10", "Pay $10000"), ("10.0.0.1", "192.168.1.1"), ("Order #1", "Order #9"), ("$5", "€5")] {
            XCTAssertNotEqual(DesktopTitle(text: one), .init(text: other))
        }
    }

    func testDangerousShortcutsAreAskedForEachTime() {
        var text = DesktopTarget(apps: [safari], element: .init(role: "AXTextArea", isTextInput: true))
        for keys in [
            "cmd+backspace", "cmd+shift+backspace", "cmd+shift+opt+backspace", "cmd+forwarddelete", "cmd+return",
            "ctrl+enter", "cmd+shift+q", "cmd+shift+opt+q",
        ] {
            guard let key = DesktopKey(parsing: keys) else { XCTFail(keys); continue }
            guard case .ask(.once) = verdict(.key(key), text) else { XCTFail(keys); continue }
        }
        for keys in ["backspace", "return", "cmd+c", "cmd+v", "cmd+s", "a", "shift+return", "opt+backspace"] {
            XCTAssertEqual(verdict(.key(DesktopKey(parsing: keys)!), text), .allow, keys)
        }
        // Don't Save is a button of a dialog. Elsewhere the same keys make a bookmark.
        let withoutSaving = key("cmd+d")
        XCTAssertEqual(verdict(withoutSaving, text), .allow)
        text.dialogLabels = ["Save", "Cancel", "Don’t Save"]
        XCTAssertEqual(verdict(withoutSaving, text), .ask(.once(.riskyControl("Don’t Save"))))
        text.dialogLabels = ["OK", "Cancel"]
        XCTAssertEqual(verdict(withoutSaving, text), .allow)
        XCTAssertEqual(verdict(key("cmd+shift+d"), text), .allow, "only for mail")

        for id in ["com.apple.MobileSMS", "com.tencent.xinWeChat", "com.tinyspeck.slackmacgap", "com.apple.mail"] {
            text.apps = [.init(pid: 3, bundleID: id, name: "")]
            for action in [.key(.returnKey), .key(DesktopKey(parsing: "shift+return")!), .type("hi\n")] as [DesktopAction] {
                guard case .ask(.once) = verdict(action, text) else { XCTFail("\(id) \(action)"); continue }
            }
            XCTAssertEqual(verdict(.type("hi"), text), .allow)
        }
    }

    func testAddressesOfOtherKindsAndFilesForATerminalAreAskedForEachTime() throws {
        func open(_ text: String, _ id: String) throws -> DesktopVerdict {
            var target = app(id)
            target.located = located(id: id, link: text)
            return verdict(.open(.url(try XCTUnwrap(URL(string: text)))), target)
        }
        for url in ["https://example.com", "HTTP://example.com", "file:///tmp/a.txt"] { XCTAssertEqual(try open(url, "com.apple.Safari"), .allow) }
        for url in ["x-apple.systempreferences:com.apple.Passwords", "shortcuts://run-shortcut?name=a", "mailto:a@example.com", "javascript:1"] {
            XCTAssertEqual(try open(url, "com.apple.Safari"), .ask(.once(.unusualOpening)), url)
        }
        for id in ["com.apple.Terminal", "com.microsoft.VSCode"] {
            guard case let .ask(.once(.sensitiveApp(app?))) = try open("file:///tmp/a.txt", id) else { return XCTFail(id) }
            XCTAssertEqual(app.bundleID, id)
        }
        XCTAssertEqual(try open("file:///tmp/a.command", "com.apple.Safari"), .ask(.once(.unusualOpening)))
    }

    func testPasswordFieldsNeverGetInput() {
        let field = DesktopTarget(apps: [safari], element: .init(role: "AXTextField", isSecure: true, isTextInput: true))
        for action in [.type("a"), .key(.tab), .key(DesktopKey(parsing: "cmd+v")!), .set(element, text: "a"), .press(element, action: "AXConfirm")] as [DesktopAction] {
            guard case let .refuse(error) = verdict(action, field) else { return XCTFail("\(action)") }
            XCTAssertEqual(error.code, .denied)
        }
        XCTAssertEqual(verdict(click, field), .allow)
        // Nobody can say where the keyboard is, but some password field has it.
        guard case .refuse = verdict(.type("a"), .init(apps: [safari], isSecureInputOn: true)) else { return XCTFail() }
        // The app names only what is around the field.
        guard case .refuse = verdict(.type("a"), .init(apps: [safari], element: .init(role: "AXGroup"), isSecureInputOn: true)) else { return XCTFail() }
        // A text for editing in a page does not say whether it takes a password.
        guard case .refuse = verdict(.type("a"), .init(apps: [safari], element: .init(role: "AXGroup", isTextInput: true), isSecureInputOn: true)) else { return XCTFail() }
        XCTAssertEqual(verdict(.type("a"), .init(apps: [safari], element: .init(role: "AXTextArea", isTextInput: true), isSecureInputOn: true)), .allow)
    }

    func testOwnControlsAreNeverOperated() {
        for action in everything where !action.isReading {
            var target = labeled("Allow")
            target.isOwnControl = true
            XCTAssertEqual(verdict(action, target), .refuse(.ownControl))
        }
    }

    func testAGrantIsForOneCallerAndHalfAnHour() {
        let now = ContinuousClock.now
        let agent = DesktopCaller(id: "ffl:p-1", name: "a", machine: "ffl", provider: "claude")
        var other = agent
        other.id = "ffl:p-2"
        var nobody = agent
        nobody.id = ""
        var grants = DesktopGrants()
        grants.allow(agent, at: now)
        grants.allow(nobody, at: now)
        XCTAssertTrue(grants.covers(agent, at: now + .seconds(1799)))
        XCTAssertFalse(grants.covers(agent, at: now + .seconds(1800)))
        XCTAssertFalse(grants.covers(other, at: now))
        XCTAssertFalse(grants.covers(nobody, at: now), "who cannot be told from others is asked for each time")
        XCTAssertEqual(grants.active(at: now).map(\.caller), [agent])
        grants.remove(agent.id)
        XCTAssertFalse(grants.covers(agent, at: now))
    }

    // MARK: - Keys and text

    func testKeys() throws {
        let key = try XCTUnwrap(DesktopKey(parsing: "Cmd+Shift+P"))
        XCTAssertEqual(key, DesktopKey(code: UInt16(kVK_ANSI_P), command: true, shift: true, name: "p"))
        XCTAssertEqual(key.text, "shift+cmd+p")
        XCTAssertEqual(key.flags, [.maskCommand, .maskShift])
        XCTAssertEqual(DesktopKey(parsing: "a")?.code, UInt16(kVK_ANSI_A))
        XCTAssertEqual(DesktopKey(parsing: "enter")?.code, UInt16(kVK_Return))
        XCTAssertEqual(DesktopKey(parsing: "pagedown")?.code, UInt16(kVK_PageDown))
        XCTAssertEqual(DesktopKey(parsing: "ctrl+opt+esc")?.matches(DesktopControl.stopShortcut), true)
        XCTAssertEqual(DesktopKey(parsing: "esc")?.matches(DesktopControl.stopShortcut), false)
        XCTAssertEqual(DesktopControl.stopShortcut.displayString, "⌃⌥Esc")
        for text in ["", "+", "cmd+", "hyper+a", "cmd+nokey"] { XCTAssertNil(DesktopKey(parsing: text), text) }
    }

    func testTextIsCutIntoPiecesThatAnEventCanCarry() {
        XCTAssertEqual(DesktopTyping.pieces(of: "a\tb\r\nc"), [.text("a"), .key(.tab), .text("b"), .key(.returnKey), .text("c")])
        XCTAssertEqual(DesktopTyping.pieces(of: ""), [])
        let text = String(repeating: "你好👨‍👩‍👧‍👦x", count: 30)
        let parts = DesktopTyping.pieces(of: text).map { piece -> String in
            guard case let .text(part) = piece else { return "" }
            XCTAssertLessThanOrEqual(part.utf16.count, DesktopTyping.limit)
            return part
        }
        XCTAssertEqual(parts.joined(), text)
        XCTAssertTrue(DesktopTyping.hasControlCharacters("a\u{1b}[A"))
        XCTAssertFalse(DesktopTyping.hasControlCharacters("a\n\tb 你好"))
    }
}
