import AppKit
import SwiftUI

/// The conversation on the screen: what is heard, what is said, and what is about to be done.
struct VoiceBar: View {
    let controller: VoiceController
    let palette: NekoxThemePalette
    @Binding var draft: String
    /// Set when the field should take the keyboard.
    var focusRequest = 0
    /// Agents may click on this Mac, but not here.
    var isGuarded = false
    var onRetry: () -> Void = {}
    var onEnd: () -> Void = {}
    var onSize: (CGSize) -> Void = { _ in }

    @FocusState private var isWriting: Bool
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private var accent: Color { palette.readable(palette.borderFocusSidebar).swiftUIColor }

    var body: some View {
        let action = controller.tools.action
        let caption = action == nil ? caption : ""
        VStack(alignment: .leading, spacing: 9) {
            if let action {
                VoiceActionRow(
                    action: action, palette: palette, accent: accent, isGuarded: isGuarded,
                    onConfirm: { controller.tools.confirm(action.id, as: $0) }, onCancel: { controller.tools.callOff() }
                )
                .id(action.id)
            } else {
                HStack(spacing: 13) { row }
            }
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 14.5))
                    .lineSpacing(3)
                    .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.88))
                    .voiceTextWidth(380)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, action == nil && caption.isEmpty ? 10 : 14)
        .padding(.vertical, action == nil && caption.isEmpty ? 9 : 12)
        .background {
            let isPill = action == nil && caption.isEmpty
            let border = action == nil ? palette.veil(dark: 0.16, light: 0.12) : accent
            ZStack {
                // Two areas and no line: a line around a capsule leaves marks beside it.
                shape(isPill, radius: 20).fill(palette.bgElevated.swiftUIColor)
                shape(isPill, radius: 20).fill(border)
                shape(isPill, radius: 19).fill(palette.bgElevated.swiftUIColor).padding(1)
                VoiceDragArea()
            }
        }
        .fixedSize()
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
        .onGeometryChange(for: CGSize.self, of: \.size, action: onSize)
        .onChange(of: focusRequest, initial: true) { if focusRequest > 0 { isWriting = true } }
    }

    private func shape(_ isPill: Bool, radius: CGFloat) -> AnyShape {
        isPill ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    // MARK: - Row

    @ViewBuilder
    private var row: some View {
        if case let .failed(message) = controller.phase {
            symbol("exclamationmark", palette.readable(palette.stateDanger).swiftUIColor)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(3)
                .voiceTextWidth(300)
                .allowsHitTesting(false)
            button("arrow.clockwise", palette.textPrimary.swiftUIColor, L10n.s("重试", "Try Again"), action: onRetry)
        } else if controller.takesText {
            symbol("mic.slash", palette.readable(palette.stateWaiting).swiftUIColor)
                .help(microphoneTitle)
                .accessibilityLabel(microphoneTitle)
            field
            if isBusy { spinner } else {
                Button(action: send) { keycap("↩") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.s("发送", "Send"))
            }
        } else {
            microphone
            VoiceWave(levels: controller.levels, color: waveColor, isStill: reducesMotion, isFaint: isBusy || isSilent)
                .allowsHitTesting(false)
            if isBusy { spinner } else { time }
        }
        if !controller.hasSpeaker, controller.isActive {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.readable(palette.stateWaiting).swiftUIColor)
                .help(L10n.s("没有扬声器", "No Speaker"))
        }
        button("xmark", palette.readable(palette.stateDanger).swiftUIColor, L10n.s("结束", "End"), action: onEnd)
    }

    private var isBusy: Bool { controller.phase == .connecting || controller.phase == .thinking }
    /// The user can't be heard now.
    private var isSilent: Bool { controller.isMuted && !controller.isHeld && controller.phase != .speaking }
    private var waveColor: Color { controller.phase == .speaking ? palette.readable(palette.stateDone).swiftUIColor : accent }

    private var caption: String {
        guard controller.isActive, controller.phase == .speaking || !controller.hasSpeaker || controller.takesText else { return "" }
        return Self.end(of: controller.spoken)
    }

    /// The last sentences, so that the bar stays small.
    static func end(of text: String, limit: Int = 90) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let tail = text.suffix(limit)
        guard let stop = tail.dropLast().firstIndex(where: { "。！？.!?\n".contains($0) }) else { return "…" + tail }
        return tail[tail.index(after: stop)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var microphoneTitle: String {
        switch controller.microphone {
        case .missing: L10n.s("没有麦克风", "No Microphone")
        case .denied: L10n.s("没有麦克风权限", "Microphone Not Allowed")
        case .failed: L10n.s("麦克风打不开", "Microphone Not Working")
        case .asking, .ready: L10n.s("麦克风", "Microphone")
        }
    }

    private var microphone: some View {
        let isOn = !isSilent
        return Button { controller.setMuted(!controller.isMuted) } label: {
            Image(systemName: isOn ? "mic.fill" : "mic.slash.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle((isOn ? palette.textOnAccent : palette.textSecondary).swiftUIColor)
                .frame(width: 36, height: 36)
                .background(Circle().fill(isOn ? palette.borderFocusSidebar.swiftUIColor : palette.veil(dark: 0.09, light: 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(controller.isMuted ? L10n.s("取消静音", "Unmute") : L10n.s("静音", "Mute"))
        .accessibilityLabel(controller.isMuted ? L10n.s("取消静音", "Unmute") : L10n.s("静音", "Mute"))
    }

    private var field: some View {
        TextField("", text: $draft, prompt: nil)
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .foregroundStyle(palette.textPrimary.swiftUIColor)
            .tint(accent)
            .focused($isWriting)
            .onSubmit(send)
            .onChange(of: draft) { controller.noteActivity() }
            .accessibilityLabel(L10n.s("问题", "Question"))
            .padding(.horizontal, 15)
            .frame(width: 220, height: 36)
            .background(Capsule().fill(palette.veil(dark: 0.07, light: 0.06)))
    }

    private func send() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        controller.send(text: draft)
        draft = ""
        isWriting = true
    }

    private var time: some View {
        TimelineView(.periodic(from: controller.startedAt ?? .now, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(controller.startedAt ?? context.date)))
            Text(verbatim: "\(seconds / 60):\(seconds % 60 < 10 ? "0" : "")\(seconds % 60)")
                .font(.system(size: 14.5).monospacedDigit())
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .frame(minWidth: 34)
        }
        .allowsHitTesting(false)
    }

    private var spinner: some View {
        ProgressView()
            .controlSize(.small)
            .frame(width: 34)
            .allowsHitTesting(false)
    }

    private func symbol(_ name: String, _ color: Color) -> some View { VoiceSymbol(name: name, color: color, palette: palette) }

    private func button(_ name: String, _ color: Color, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { symbol(name, color).contentShape(Circle()) }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
    }

    private func keycap(_ text: String) -> some View { VoiceKeycap(text: text, palette: palette) }
}

private struct VoiceSymbol: View {
    let name: String
    let color: Color
    let palette: NekoxThemePalette

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 36, height: 36)
            .background(Circle().fill(palette.veil(dark: 0.09, light: 0.07)))
    }
}

private struct VoiceKeycap: View {
    let text: String
    let palette: NekoxThemePalette
    var color: Color?

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(color ?? palette.textPrimary.swiftUIColor)
            .padding(.horizontal, 7)
            .frame(minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.veil(dark: 0.11, light: 0.08)))
            .contentShape(Rectangle())
    }
}

/// How loud it really is. With reduced motion only its colour changes.
private struct VoiceWave: View {
    let levels: VoiceLevels
    let color: Color
    let isStill: Bool
    let isFaint: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0 ..< VoiceLevels.count, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 4, height: 5 + 21 * (isStill || isFaint ? 0 : levels.values[index]))
            }
        }
        .frame(height: 28)
        .opacity(isFaint ? 0.4 : 1)
        .animation(isStill ? nil : .linear(duration: 0.08), value: levels.values)
        .accessibilityHidden(true)
    }
}

/// What is done, and the text that it is about.
struct VoiceActionText: View {
    static let width: CGFloat = 320

    let kind: VoiceAction.Kind
    let text: String
    var verbColor = Color.primary
    var color = Color.primary
    var lines: Int? = VoiceTools.previewLines

    private var verb: String { Self.verb(kind) }

    static func verb(_ kind: VoiceAction.Kind) -> String {
        switch kind {
        case .send: ""
        case .sendNow: L10n.s("立即发送", "Send Now")
        case .interrupt: L10n.s("打断", "Interrupt")
        case .create: L10n.s("新建", "New")
        case .resume: L10n.s("续聊", "Resume")
        case .allow: L10n.s("允许", "Allow")
        case .deny: L10n.s("拒绝", "Deny")
        }
    }

    var body: some View {
        (Text(verbatim: verb).foregroundStyle(verbColor).fontWeight(.semibold)
            + Text(verbatim: verb.isEmpty || text.isEmpty ? "" : "  ")
            + Text(verbatim: text).foregroundStyle(color))
            .font(.system(size: 14))
            .lineLimit(lines)
    }

    /// Whether nothing is cut off. Laid out by the same view, and never wider than it is on the screen.
    @MainActor
    static func fits(_ kind: VoiceAction.Kind, _ text: String) -> Bool {
        // More than there is room for, and slow to lay out.
        guard text.utf8.count < 4000 else { return false }
        func height(_ lines: Int?) -> CGFloat {
            NSHostingController(rootView: VoiceActionText(kind: kind, text: text, lines: lines).voiceTextWidth(width))
                .sizeThatFits(in: CGSize(width: 2000, height: 100_000)).height
        }
        return height(nil) <= height(VoiceTools.previewLines)
    }
}

/// What will be done unless the user stops it, or only once the user says so.
private struct VoiceActionRow: View {
    let action: VoiceAction
    let palette: NekoxThemePalette
    let accent: Color
    let isGuarded: Bool
    let onConfirm: (VoiceAction.Kind?) -> Void
    let onCancel: () -> Void
    @State private var isRunningOut = false

    var body: some View {
        HStack(spacing: 13) {
            if action.failure == nil {
                ProviderIconView(kind: SidebarIconKind(rawValue: action.provider) ?? .shell, palette: palette, compact: true)
                    .scaleEffect(1.3)
                    .frame(width: 18)
                    .allowsHitTesting(false)
            } else {
                VoiceSymbol(name: "exclamationmark", color: palette.readable(palette.stateDanger).swiftUIColor, palette: palette)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(verbatim: action.target)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: action.host)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .fixedSize()
                }
                VoiceActionText(kind: isAsking ? .send : action.kind, text: action.text, verbColor: color(of: action.kind), color: palette.textSecondary.swiftUIColor)
                if let failure = action.failure {
                    Text(verbatim: failure)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(3)
                }
            }
            .voiceTextWidth(VoiceActionText.width, least: 180)
            .allowsHitTesting(false)
            switch action.stage {
            case .waiting:
                ring
                cancel
            case .held:
                HStack(spacing: 7) {
                    if isAsking {
                        ForEach(action.choices, id: \.self) { kind in
                            button(VoiceKeycap(text: VoiceActionText.verb(kind), palette: palette, color: color(of: kind)), VoiceActionText.verb(kind)) {
                                onConfirm(kind)
                            }
                        }
                    } else {
                        button(VoiceKeycap(text: "↩", palette: palette), L10n.s("确认", "Confirm")) { onConfirm(nil) }
                    }
                    cancel
                }
            case .running:
                ProgressView().controlSize(.small).frame(width: 24)
            }
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder
    private func button(_ keycap: VoiceKeycap, _ label: String, action: @escaping () -> Void) -> some View {
        if isGuarded {
            keycap.onUserClick(label, perform: action)
        } else {
            Button(action: action) { keycap }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
        }
    }

    /// The user is the one who answers.
    private var isAsking: Bool { action.stage == .held && !action.choices.isEmpty }

    private var cancel: some View {
        Button(action: onCancel) { VoiceKeycap(text: "Esc", palette: palette) }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.s("取消", "Cancel"))
    }

    private func color(of kind: VoiceAction.Kind) -> Color {
        let color = switch kind {
        case .allow: palette.stateDone
        case .deny, .interrupt: palette.stateDanger
        default: palette.borderFocusSidebar
        }
        return palette.readable(color).swiftUIColor
    }

    /// It shows time, so it runs also with reduced motion.
    private var ring: some View {
        ZStack {
            Circle().stroke(palette.veil(dark: 0.13, light: 0.10), lineWidth: 4)
            Circle()
                .trim(from: 0, to: isRunningOut ? 0 : 1)
                .stroke(accent, lineWidth: 4)
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: VoiceTools.previewSeconds), value: isRunningOut)
        }
        .frame(width: 20, height: 20)
        .padding(2)
        .onAppear { isRunningOut = true }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// As wide as the text needs, up to a limit, and then as high. In a view of its ideal size a plain frame would leave the
/// height at one line.
private struct VoiceTextWidth: Layout {
    let limit: CGFloat
    let least: CGFloat

    private func size(_ subviews: Subviews) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let width = min(limit, text.sizeThatFits(.unspecified).width.rounded(.up))
        let size = text.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: max(least, size.width), height: size.height)
    }

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize { size(subviews) }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private extension View {
    func voiceTextWidth(_ limit: CGFloat, least: CGFloat = 0) -> some View {
        VoiceTextWidth(limit: limit, least: least) { self }
    }
}

/// Moves the panel. What the user can click is above it.
private struct VoiceDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            // Only if it takes the keyboard now.
            if window?.canBecomeKey == true { window?.makeKey() }
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context _: Context) -> DragView { DragView() }
    func updateNSView(_: DragView, context _: Context) {}
}
