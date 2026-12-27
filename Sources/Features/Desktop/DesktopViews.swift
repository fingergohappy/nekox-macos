import SwiftUI

extension DesktopCaller {
    var title: String {
        let name = name.onOneLine
        return (name.isEmpty ? provider.onOneLine : name).shortened(to: 40)
    }

    /// Others can have the same name, but not the same pane.
    var pane: String { String((id.split(separator: ":").last ?? "").prefix(10)).onOneLine }
    var icon: SidebarIconKind { SidebarIconKind(rawValue: provider) ?? .shell }
}

extension DesktopRequest {
    /// What the user reads. The parts in bold are names, the risky one is red.
    struct Sentence: Equatable {
        enum Part: Equatable {
            case plain(String)
            case name(String)
            case risk(String)
        }

        var parts: [Part]
        /// What comes at once, where the consent is for more than that.
        var step: [Part] = []
        /// The title of the window.
        var place = ""
        /// Longer things, in full: the user decides by them.
        var detail: String?
    }

    @MainActor
    var sentence: Sentence {
        var sentence = Sentence(parts: step, place: target.windowTitle.text.onOneLine.shortened(to: 80), detail: detail)
        if asking == .forAWhile {
            sentence.step = sentence.parts.map { if case let .risk(text) = $0 { .name(text) } else { $0 } }
            sentence.parts = [.plain(L10n.s("操作这台 Mac", "Control this Mac"))]
        }
        return sentence
    }

    private var detail: String? {
        switch action {
        case let .type(text), let .set(_, text), let .script(text): return text
        case let .shortcut(_, input): return input
        case let .open(opening):
            // Where it is, once that has been looked up. An app from an unusual place is named with it.
            var lines: [String] = []
            if case let .url(url) = opening, target.located?.link != nil || target.located == nil {
                let link = target.located?.link ?? url
                lines.append(link.isFileURL ? link.path : link.absoluteString)
            }
            if let app = target.located?.application, !DesktopRules.isInstalled(app) { lines.append(app.path) }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .status, .windows, .screenshot, .tree, .press, .click, .scroll, .key: return nil
        }
    }

    @MainActor
    private var step: [Sentence.Part] {
        let app = (app?.name ?? "").onOneLine.shortened(to: 40)
        let control = (control ?? "").onOneLine.shortened(to: 80)
        let isEnglish = L10n.shared.isEnglish
        func quoted(_ name: String) -> [Sentence.Part] { isEnglish ? [.plain("“"), .risk(name), .plain("”")] : [.plain("「"), .risk(name), .plain("」")] }
        func inApp(_ zh: [Sentence.Part], _ en: [Sentence.Part]) -> [Sentence.Part] {
            if app.isEmpty { return isEnglish ? en : zh }
            return isEnglish ? en + [.plain(" in "), .name(app)] : [.plain("在 "), .name(app), .plain(" ")] + zh
        }
        // The button that Return would press.
        let button: String? = if case let .once(.riskyControl(label)) = asking { label.onOneLine.shortened(to: 80) } else { nil }

        switch action {
        case let .press(_, name):
            if let name, name != "AXPress" {
                let action = quoted(name.onOneLine.shortened(to: 80))
                return control.isEmpty
                    ? inApp([.plain("执行")] + action, [.plain("Perform ")] + action)
                    : inApp([.plain("对")] + quoted(control) + [.plain("执行")] + action, [.plain("Perform ")] + action + [.plain(" on ")] + quoted(control))
            }
            let name = control.isEmpty ? L10n.s("没有名字的按钮", "a button without a name") : control
            return inApp([.plain("点")] + quoted(name), [.plain("Click ")] + quoted(name))
        case let .click(point, _, _):
            let name = control.isEmpty ? "\(Int(point.x)), \(Int(point.y))" : control
            return inApp([.plain("点")] + quoted(name), [.plain("Click ")] + quoted(name))
        case .scroll: return inApp([.plain("滚动")], [.plain("Scroll")])
        case let .key(key):
            return inApp(
                [.plain("按")] + quoted(key.text) + (button.map { [.plain("，点")] + quoted($0) } ?? []),
                [.plain("Press ")] + quoted(key.text) + (button.map { [.plain(" for ")] + quoted($0) } ?? [])
            )
        case .type:
            return inApp(
                [.plain("输入")] + (button.map { [.plain("，点")] + quoted($0) } ?? []),
                [.plain("Type")] + (button.map { [.plain(" and click ")] + quoted($0) } ?? [])
            )
        case .set:
            return inApp(
                [.plain("填写")] + (control.isEmpty ? [] : quoted(control)), [.plain("Fill in")] + (control.isEmpty ? [] : [.plain(" ")] + quoted(control))
            )
        case .open:
            if target.located?.link == nil { return isEnglish ? [.plain("Open "), .name(app)] : [.plain("打开 "), .name(app)] }
            return isEnglish ? [.plain("Open with "), .name(app)] : [.plain("用 "), .name(app), .plain(" 打开")]
        case let .shortcut(name, _):
            let name = name.onOneLine.shortened(to: 80)
            return isEnglish ? [.plain("Run the shortcut “"), .risk(name), .plain("”")] : [.plain("运行快捷指令「"), .risk(name), .plain("」")]
        case .script: return [.plain(L10n.s("运行 ", "Run ")), .risk("AppleScript")]
        case .tree: return isEnglish ? [.plain("Read what is in "), .name(app)] : [.plain("读取 "), .name(app), .plain(" 的内容")]
        case .screenshot: return isEnglish ? [.plain("Take a screenshot of "), .name(app)] : [.plain("截取 "), .name(app), .plain(" 的窗口")]
        case .status, .windows: return []
        }
    }
}

extension String {
    /// Text from elsewhere must not look like a part of the question: without line breaks and characters that turn the direction.
    var onOneLine: String { replacing(allowed: "") { $0 == .format ? "\u{FFFD}" : " " }.trimmingCharacters(in: .whitespaces) }

    /// The same for text with lines. Hidden characters are shown as a sign, and so are the ends of the lines.
    var withoutHiddenCharacters: String {
        let text = replacing(allowed: "\n\r\t") { _ in "\u{FFFD}" }.map { $0.isNewline ? "↵\n" : $0 == "\t" ? "⇥\t" : String($0) }.joined()
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    func shortened(to count: Int) -> String {
        self.count > count ? prefix(count / 2) + "…" + suffix(count / 2 - 1) : self
    }

    private func replacing(allowed: String, _ sign: (Unicode.GeneralCategory) -> Unicode.Scalar) -> String {
        String(String.UnicodeScalarView(unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                allowed.unicodeScalars.contains(scalar) ? scalar : sign(scalar.properties.generalCategory)
            default: scalar
            }
        }))
    }
}

/// Icon, name and machine of an agent.
private struct DesktopCallerLabel: View {
    let caller: DesktopCaller
    let palette: NekoxThemePalette
    var size: CGFloat = 13
    var weight = Font.Weight.semibold

    var body: some View {
        HStack(spacing: 7) {
            ProviderIconView(kind: caller.icon, palette: palette, compact: true)
            Text(verbatim: caller.title)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .truncationMode(.middle)
            Text(verbatim: caller.pane)
                .font(.system(size: size - 2.5, design: .monospaced))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .layoutPriority(2)
            Text(verbatim: caller.machine.onOneLine)
                .font(.system(size: size))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .layoutPriority(1)
        }
        .lineLimit(1)
    }
}

/// Above everything: it does not know what is below, so it brings its own ground.
private extension View {
    func desktopCard(_ palette: NekoxThemePalette, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(palette.bgSidebar.swiftUIColor))
            .overlay(shape.strokeBorder(palette.veil(dark: 0.15, light: 0.12), lineWidth: 1))
    }
}

struct DesktopQuestionView: View {
    let request: DesktopRequest
    let reading: DesktopReading
    let palette: NekoxThemePalette
    let onAnswer: (_ isAllowed: Bool) -> Void

    private var isRisky: Bool { request.asking != .forAWhile }

    var body: some View {
        let sentence = request.sentence
        VStack(alignment: .leading, spacing: 0) {
            DesktopCallerLabel(caller: request.caller, palette: palette, size: 14)
            text(of: sentence.parts)
                .font(.system(size: 17))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            if !sentence.step.isEmpty {
                text(of: sentence.step)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            if !sentence.place.isEmpty {
                Label {
                    Text(verbatim: sentence.place).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "macwindow")
                }
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .padding(.top, 6)
            }
            if let detail = sentence.detail, !detail.isEmpty {
                DesktopDetail(text: detail.withoutHiddenCharacters, reading: reading, palette: palette)
                    .overlayField(isFocused: false, palette: palette)
                    .padding(.top, 10)
            }
            HStack(spacing: 10) {
                if let detail = sentence.detail, detail.count > 100 || detail.contains(where: \.isNewline) {
                    let lines = detail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count - (detail.last?.isNewline == true ? 1 : 0)
                    Text(L10n.s("\(lines) 行 · \(detail.count) 个字符", "\(lines) line\(lines == 1 ? "" : "s") · \(detail.count) characters"))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                Spacer(minLength: 0)
                button(L10n.s("拒绝", "Deny"), isAllowed: false, fill: palette.bgElevated, text: palette.textPrimary)
                if isRisky {
                    button(L10n.s("允许一次", "Allow Once"), isAllowed: true, fill: palette.stateDanger, text: palette.textOnDanger)
                } else {
                    button(L10n.s("允许 30 分钟", "Allow for 30 Minutes"), isAllowed: true, fill: palette.borderFocusSidebar, text: palette.textOnAccent)
                }
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 380)
        .desktopCard(palette, radius: 16)
    }

    private func text(of parts: [DesktopRequest.Sentence.Part]) -> Text {
        parts.reduce(Text(verbatim: "")) { text, part in
            let next: Text = switch part {
            case let .plain(value): Text(verbatim: value)
            case let .name(value): Text(verbatim: value).fontWeight(.semibold)
            case let .risk(value): Text(verbatim: value).fontWeight(.semibold).foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
            }
            return Text("\(text)\(next)")
        }
    }

    private func button(_ title: String, isAllowed: Bool, fill: ThemeColorHex, text: ThemeColorHex) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(text.swiftUIColor)
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(fill.swiftUIColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(isAllowed && !reading.isAtEnd ? 0.4 : 1)
            .onUserClick(title) { onAnswer(isAllowed) }
    }
}

struct DesktopNoteView: View {
    let run: DesktopRun
    /// Nil when another app has it.
    let shortcut: String?
    let palette: NekoxThemePalette
    let onStop: () -> Void

    private var place: String? {
        switch run.action {
        case .script: "AppleScript"
        case let .shortcut(name, _): name.onOneLine.shortened(to: 30)
        default: run.app?.name.onOneLine.shortened(to: 30)
        }
    }

    var body: some View {
        let danger = palette.stateDanger
        HStack(spacing: 10) {
            Circle()
                .fill(danger.swiftUIColor)
                .frame(width: 9, height: 9)
                .background(Circle().fill(danger.swiftUIColor.opacity(0.2)).padding(-4))
            DesktopCallerLabel(caller: run.caller, palette: palette, size: 14)
            if let place, !place.isEmpty {
                palette.veil(dark: 0.15, light: 0.14).frame(width: 1, height: 18)
                Text(verbatim: place)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
            }
            Button(action: onStop) {
                HStack(spacing: 8) {
                    Text(L10n.s("停止", "Stop")).font(.system(size: 13, weight: .semibold))
                    if let shortcut {
                        Text(verbatim: shortcut)
                            .font(.system(size: 11.5, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.textOnDanger.swiftUIColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .foregroundStyle(palette.textOnDanger.swiftUIColor)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(danger.swiftUIColor, in: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 8))
        .fixedSize()
        .desktopCard(palette, radius: 22)
    }
}

/// Around the window that an agent works in.
struct DesktopOutlineView: View {
    static let lineWidth: CGFloat = 3
    let palette: NekoxThemePalette

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(palette.stateDanger.swiftUIColor, lineWidth: Self.lineWidth)
    }
}

/// The page of the settings.
struct DesktopSettingsSections: View {
    let isOn: Bool
    /// Nil until the page has asked for it.
    let control: DesktopControl?
    let window: NSWindow?
    let palette: NekoxThemePalette
    let onToggle: (Bool) -> Void
    /// The time that is left goes down without a change anywhere else.
    @State private var refreshes = 0
    /// The closed window keeps its views.
    @State private var isClosed = false

    var body: some View {
        Section {
            Toggle(L10n.s("桌面控制", "Desktop Control"), isOn: Binding(get: { isOn }, set: onToggle))
            LabeledContent(L10n.s("停止快捷键", "Stop Shortcut")) {
                OverlayKeycap(DesktopControl.stopShortcut.displayString, palette: palette)
            }
        }
        if let control {
            Section(L10n.s("系统授权", "macOS Permissions")) {
                permission(.screen, L10n.s("屏幕录制", "Screen Recording"), control)
                permission(.accessibility, L10n.s("辅助功能", "Accessibility"), control)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
                if $0.object as? NSWindow === window { isClosed = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
                if $0.object as? NSWindow === window { isClosed = false }
            }
            .task(id: isClosed) {
                // The system does not say when they change.
                while !isClosed, !Task.isCancelled {
                    control.refreshPermissions()
                    refreshes += 1
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            agents(control, refreshes)
        }
    }

    @ViewBuilder
    private func agents(_ control: DesktopControl, _: Int) -> some View {
        let grants = control.activeGrants
        if !grants.isEmpty {
            Section(L10n.s("允许操作的 agent", "Allowed Agents")) {
                ForEach(grants, id: \.caller.id) { grant in
                    HStack(spacing: 9) {
                        DesktopCallerLabel(caller: grant.caller, palette: palette, weight: .regular)
                        Spacer(minLength: 8)
                        let minutes = control.minutesLeft(of: grant)
                        Text(L10n.s("还剩 \(minutes) 分钟", "\(minutes) min left"))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                            .monospacedDigit()
                            .fixedSize()
                        Button(L10n.s("撤销", "Revoke")) { control.revoke(grant.caller.id) }
                    }
                }
            }
        }
    }

    private func permission(_ permission: DesktopPermission, _ title: String, _ control: DesktopControl) -> some View {
        LabeledContent(title) {
            if control.permissions.has(permission) {
                HStack(spacing: 6) {
                    Circle().frame(width: 8, height: 8)
                    Text(L10n.s("已允许", "Allowed"))
                }
                .foregroundStyle(palette.readable(palette.stateDone).swiftUIColor)
            } else {
                Button(L10n.s("允许…", "Allow…")) { control.requestPermission(permission) }
            }
        }
    }
}
