import SwiftUI

/// The notes beside the document: the current one in full, the others in a line each.
struct DocumentNotesPanel: View {
    let model: DocumentWindowModel
    weak var actions: DocumentWindowController?

    var body: some View {
        let palette = model.palette
        ZStack {
            if let notes = model.selected?.notes, !notes.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            title(L10n.s("批注", "Notes"), notes.open.count)
                            ForEach(notes.open) { row($0, in: notes) }
                            if !notes.done.isEmpty {
                                title(L10n.s("已处理", "Done"), notes.done.count)
                                    .padding(.top, 10)
                                ForEach(notes.done) { row($0, in: notes) }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                    }
                    .onChange(of: notes.currentID) { _, id in
                        if let id { proxy.scrollTo(Self.row(id, isDone: notes.current?.phase == .done)) }
                    }
                }
                .id(ObjectIdentifier(notes))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { palette.bgSidebar.swiftUIColor }
        .overlay(alignment: .leading) { palette.borderSubtle.swiftUIColor.opacity(0.6).frame(width: 0.5) }
    }

    private func title(_ text: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(text).fontWeight(.semibold)
            Text("\(count)").monospacedDigit()
        }
        .font(.system(size: 11.5))
        .foregroundStyle(model.palette.textSecondary.swiftUIColor)
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private func row(_ note: DocumentNote, in notes: DocumentNotes) -> some View {
        DocumentNoteRow(note: note, isCurrent: note.id == notes.currentID, palette: model.palette, actions: actions)
            .equatable()
            .id(Self.row(note.id, isDone: note.phase == .done))
    }

    /// Another one below "Done". A lazy stack would go on showing the old row there.
    private static func row(_ id: String, isDone: Bool) -> String { isDone ? "done-\(id)" : id }
}

private struct DocumentNoteRow: View, @preconcurrency Equatable {
    let note: DocumentNote
    let isCurrent: Bool
    let palette: NekoxThemePalette
    weak var actions: DocumentWindowController?
    @State private var isHovered = false

    static func == (a: Self, b: Self) -> Bool { a.note == b.note && a.isCurrent == b.isCurrent && a.palette == b.palette }

    var body: some View {
        if isCurrent {
            // Not a button: it has two of its own.
            card
                .onTapGesture { actions?.selectNote(note.id) }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(status)\(note.text)")
                .accessibilityAddTraits(.isSelected)
        } else {
            Button { actions?.selectNote(note.id) } label: { line }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .accessibilityLabel("\(status)\(note.text)")
        }
    }

    private var status: String {
        if note.isLost { return L10n.s("找不到原文，", "Text not found, ") }
        return switch note.phase {
        case .draft: ""
        case .pending: L10n.s("未确认，", "Not confirmed, ")
        case .sent: L10n.s("已发送，", "Sent, ")
        case .done: L10n.s("已处理，", "Done, ")
        }
    }

    @ViewBuilder private var mark: some View {
        let amber = palette.stateWaiting.swiftUIColor
        Group {
            if note.phase == .done {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(palette.readable(palette.stateDone).swiftUIColor)
            } else if note.isLost {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.readable(palette.stateWaiting).swiftUIColor)
            } else if note.phase == .draft {
                Circle().fill(amber).frame(width: 6, height: 6)
            } else {
                // Sent, but nothing has come of it yet.
                Circle().strokeBorder(amber, lineWidth: 1.2).frame(width: 7, height: 7)
            }
        }
        .frame(width: 12)
    }

    private var line: some View {
        HStack(spacing: 8) {
            mark
            Text(note.text.split(separator: "\n").first.map(String.init) ?? "")
                .font(.system(size: 12.5))
                .foregroundStyle((note.phase == .done ? palette.textSecondary : palette.textPrimary).swiftUIColor)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: OverlayMetrics.rowRadius, style: .continuous).fill(isHovered ? palette.veil(0.06) : .clear))
        .contentShape(Rectangle())
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill((note.phase == .done ? palette.stateDone : palette.stateWaiting).swiftUIColor).frame(width: 2)
                Text(note.anchor.quote.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(4)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if note.phase != .draft || note.isLost { mark }
                Text(note.text)
                    .font(.system(size: 12.5))
                    .lineSpacing(2.5)
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if note.phase != .pending {
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    key("e", L10n.s("修改", "Edit")) { actions?.editNote() }
                    key("x", L10n.s("删除", "Delete")) { actions?.deleteNote() }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.veil(dark: 0.055, light: 0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder((note.phase == .done ? palette.stateDone : palette.stateWaiting).swiftUIColor.opacity(0.45), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func key(_ key: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { OverlayKeycap(key, palette: palette).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
    }
}

/// Who gets the notes, and how many there are to send.
struct DocumentNotesSender: View {
    let model: DocumentWindowModel
    let tab: DocumentTab
    let notes: DocumentNotes
    weak var actions: DocumentWindowController?

    var body: some View {
        let palette = model.palette
        let agent = model.agent(for: tab)
        let count = notes.sendCount
        HStack(spacing: 10) {
            if let problem = notes.problem {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    Text(problem.message).lineLimit(1).truncationMode(.tail)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
                .frame(maxWidth: 260, alignment: .trailing)
                .help(problem.message)
            }
            if !notes.isEmpty {
                target(agent)
                OverlayButton(
                    title: notes.batch == nil ? L10n.s("发送 \(count)", "Send \(count)") : L10n.s("重试 \(count)", "Retry \(count)"),
                    key: "⌘↵", isPrimary: count > 0, isBusy: notes.isSending, palette: palette
                ) { actions?.sendNotes() }
                    .disabled(count == 0 || notes.isSending || tab.isEditing)
            }
        }
    }

    private func target(_ agent: DocumentAgent?) -> some View {
        let palette = model.palette
        return Button { actions?.chooseAgent() } label: {
            HStack(spacing: 5) {
                if let agent {
                    ProviderIconView(kind: agent.icon, palette: palette, compact: true)
                    Text(agent.name).truncationMode(.middle)
                } else {
                    Text(L10n.s("选择 agent", "Choose Agent"))
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 12))
            .foregroundStyle((agent == nil ? palette.readable(palette.stateWaiting) : palette.textPrimary).swiftUIColor)
            .lineLimit(1)
            .frame(maxWidth: 190)
            .fixedSize()
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(notes.isSending)
        .help(agent.map { "\($0.hostID) · \($0.name)" } ?? L10n.s("选择 agent", "Choose Agent"))
    }
}
