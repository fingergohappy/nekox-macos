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

    private func app(_ id: String) -> DesktopTarget { DesktopTarget(apps: [.init(pid: 1, bundleID: id, name: "")]) }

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
                XCTAssertEqual(verdict(action, granted: false), .allow)
            } else if case .script = action {
                continue
            } else if case .shortcut = action {
                continue
            } else {
                XCTAssertEqual(verdict(action, .init(apps: [safari]), granted: false), .ask(.forAWhile))
                XCTAssertEqual(verdict(action, .init(apps: [safari])), .allow)
            }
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
            "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        ] {
            for action in [click, .type("ls"), .key(.returnKey), .press(element, action: nil), .set(element, text: "a")] {
                XCTAssertEqual(verdict(action, app(id)), .ask(.once(.sensitiveApp)), id)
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
        XCTAssertEqual(verdict(click, page), .ask(.once(.sensitiveApp)))
        // A shell in Nekox, but not the rest of it.
        var nekox = app("com.nekox.app")
        nekox.isOwnTerminal = true
        XCTAssertEqual(verdict(.type("ls"), nekox), .ask(.once(.sensitiveApp)))
    }

    func testRiskyTitlesAreAskedForEachTime() {
        for title in [
            "Delete", "Delete…", "Move to Trash", "SEND", "Send Now", "Pay $12", "Place Order", "Sign Out…", "Log out", "Erase Mac…", "Buy",
            "删除", "删除会话", "发送", "付款", "确认支付", "抹掉", "退出登录", "移到废纸篓", "刪除", "傳送",
        ] {
            XCTAssertEqual(verdict(click, labeled(title)), .ask(.once(.riskyControl)), title)
            XCTAssertEqual(verdict(.press(element, action: nil), labeled("", title)), .ask(.once(.riskyControl)), title)
        }
        for title in ["OK", "Sender", "Payment History", "Paypal", "Buyer", "Login", "打开", "取消"] {
            XCTAssertEqual(verdict(click, labeled(title)), .allow, title)
        }
        XCTAssertEqual(verdict(click, labeled("Send feedback to", role: "AXTextField", isInput: true)), .allow, "the label of a field")
        XCTAssertEqual(verdict(click, labeled(String(repeating: "word ", count: 30) + "delete")), .allow, "a text and no title")
        XCTAssertEqual(verdict(.press(element, action: "Name: Delete"), labeled("Mail")), .ask(.once(.riskyControl)))
        XCTAssertEqual(verdict(.scroll(.zero, dx: 0, dy: 1), labeled("Delete")), .allow)
    }

    func testReturnCountsAsAClickOnTheDefaultButton() {
        var dialog = labeled("Name", role: "AXTextField", isInput: true)
        dialog.defaultLabels = ["Delete"]
        XCTAssertEqual(verdict(.key(.returnKey), dialog), .ask(.once(.riskyControl)))
        XCTAssertEqual(verdict(.type("a\n"), dialog), .ask(.once(.riskyControl)))
        XCTAssertEqual(verdict(.type("a"), dialog), .allow)
        XCTAssertEqual(verdict(.key(.tab), dialog), .allow)
        XCTAssertEqual(verdict(.key(DesktopKey(parsing: "space")!), labeled("Send")), .ask(.once(.riskyControl)))
    }

    func testAddressesOfOtherKindsAndFilesForATerminalAreAskedForEachTime() throws {
        func open(_ text: String, _ id: String) throws -> DesktopVerdict {
            var target = app(id)
            target.hasLink = true
            return verdict(.open(.url(try XCTUnwrap(URL(string: text)))), target)
        }
        for url in ["https://example.com", "HTTP://example.com", "file:///tmp/a.txt"] { XCTAssertEqual(try open(url, "com.apple.Safari"), .allow) }
        for url in ["x-apple.systempreferences:com.apple.Passwords", "shortcuts://run-shortcut?name=a", "mailto:a@example.com", "javascript:1"] {
            XCTAssertEqual(try open(url, "com.apple.Safari"), .ask(.once(.unusualLink)), url)
        }
        XCTAssertEqual(try open("file:///tmp/a.command", "com.apple.Terminal"), .ask(.once(.sensitiveApp)))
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
        XCTAssertEqual(verdict(.type("a"), .init(apps: [safari], element: .init(role: "AXTextArea"), isSecureInputOn: true)), .allow)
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
