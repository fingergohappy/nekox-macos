import SwiftUI

extension DesktopCaller {
    var title: String { (name.isEmpty ? provider : name).onOneLine.shortened(to: 40) }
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
        /// Longer things, in full: the user decides by them.
        var detail: String?
    }

    @MainActor
    var sentence: Sentence {
        guard case .once = asking else { return Sentence(parts: [.plain(L10n.s("操作这台 Mac", "Control this Mac"))]) }
        let app = (app?.name ?? "").onOneLine
        let control = (control ?? "").onOneLine
        func inApp(_ zh: String, _ en: String, _ object: String? = nil) -> [Sentence.Part] {
            let hasApp = !app.isEmpty
            if L10n.shared.isEnglish {
                return [.plain(en)] + (object.map { [.plain(" “"), .risk($0), .plain("”")] } ?? []) + (hasApp ? [.plain(" in "), .name(app)] : [])
            }
            return (hasApp ? [.plain("在 "), .name(app), .plain(" ")] : []) + [.plain(zh)]
                + (object.map { [.plain("「"), .risk($0), .plain("」")] } ?? [])
        }
        switch action {
        case let .press(_, name):
            return Sentence(parts: inApp("点", "Click", control.isEmpty ? name?.onOneLine ?? L10n.s("按钮", "button") : control))
        case .click:
            return control.isEmpty ? Sentence(parts: inApp("点击", "Click")) : Sentence(parts: inApp("点", "Click", control))
        case let .key(key): return Sentence(parts: inApp("按", "Press", key.text))
        case let .type(text): return Sentence(parts: inApp("输入", "Type"), detail: text)
        case let .set(_, text): return Sentence(parts: inApp("填写", "Fill in"), detail: text)
        case let .open(.url(url)):
            let link = url.absoluteString
            return Sentence(parts: app.isEmpty ? [.plain(L10n.s("打开", "Open"))] : [.plain(L10n.s("用 ", "Open with ")), .name(app), .plain(L10n.s(" 打开", ""))], detail: link)
        case let .shortcut(name, input):
            return Sentence(parts: [.plain(L10n.s("运行快捷指令「", "Run the shortcut “")), .risk(name.onOneLine), .plain(L10n.s("」", "”"))], detail: input)
        case let .script(source): return Sentence(parts: [.plain(L10n.s("运行 ", "Run ")), .risk("AppleScript")], detail: source)
        case .status, .windows, .screenshot, .tree, .scroll, .open(.app): return Sentence(parts: inApp("操作", "Act"))
        }
    }
}

extension String {
    /// Text from elsewhere must not look like a part of the question: without line breaks and characters that turn the direction.
    var onOneLine: String { replacing(allowed: "") { $0 == .format ? nil : " " }.trimmingCharacters(in: .whitespaces) }

    /// The same for text with lines. Hidden characters are shown as a sign.
    var withoutHiddenCharacters: String { replacing(allowed: "\n\r\t") { _ in "\u{FFFD}" } }

    func shortened(to count: Int) -> String {
        self.count > count ? prefix(count / 2) + "…" + suffix(count / 2 - 1) : self
    }

    private func replacing(allowed: String, _ sign: (Unicode.GeneralCategory) -> Unicode.Scalar?) -> String {
        String(String.UnicodeScalarView(unicodeScalars.compactMap { scalar in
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
    let palette: NekoxThemePalette
    let onAnswer: (_ isAllowed: Bool, DesktopEventOrigin?) -> Void

    private var isRisky: Bool { request.asking != .forAWhile }

    var body: some View {
        let sentence = request.sentence
        VStack(alignment: .leading, spacing: 0) {
            DesktopCallerLabel(caller: request.caller, palette: palette, size: 14)
            text(of: sentence)
                .font(.system(size: 17))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            if let detail = sentence.detail?.withoutHiddenCharacters, !detail.isEmpty {
                OverlayListHeight(limit: 200) {
                    ScrollView {
                        Text(verbatim: detail)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(palette.textPrimary.swiftUIColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                }
                .overlayField(isFocused: false, palette: palette)
                .padding(.top, 10)
            }
            HStack(spacing: 10) {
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

    private func text(of sentence: DesktopRequest.Sentence) -> Text {
        sentence.parts.reduce(Text(verbatim: "")) { text, part in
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
            .onDeviceClick(title) { onAnswer(isAllowed, $0) }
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
    let control: DesktopControl?
    let palette: NekoxThemePalette
    let onToggle: (Bool) -> Void
    /// The time that is left goes down without a change anywhere else.
    @State private var refreshes = 0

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
            .task {
                // The system does not say when they change.
                while !Task.isCancelled {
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
