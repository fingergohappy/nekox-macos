import SwiftUI

struct DocumentHeader: View {
    let model: DocumentWindowModel
    weak var actions: DocumentWindowController?

    var body: some View {
        let palette = model.palette
        HStack(spacing: 6) {
            // The buttons of the window.
            Color.clear.frame(width: 72)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(model.tabs) { tab in
                            DocumentChip(
                                title: model.title(of: tab), tab: tab, isSelected: tab.id == model.selectedID, palette: palette,
                                onSelect: { actions?.select(tab) }, onClose: { actions?.close(tab) }
                            )
                        }
                    }
                }
                .onChange(of: model.selectedID) { _, id in
                    // Not as an optional, which matches the ID of no tab.
                    if let id { proxy.scrollTo(id) }
                }
            }
            HStack(spacing: 0) {
                if let tab = model.selected, case .file = tab.location, tab.hasContent {
                    if tab.isEditing {
                        button("rectangle.split.2x1", L10n.s("并排预览", "Preview Beside"), isOn: model.isSplit) { actions?.toggleSplit() }
                    }
                    button("pencil", tab.isEditing ? L10n.s("完成编辑", "Stop Editing") : L10n.s("编辑", "Edit"), key: "⌘/", isOn: tab.isEditing) { actions?.toggleEditing() }
                    button("terminal", "Neovim", isOn: false) { actions?.perform(.nvim) }
                    if let program = model.program(for: tab) {
                        button("arrow.up.forward.app", L10n.s("用 \(program) 打开", "Open with \(program)"), key: "o", isOn: false) { actions?.perform(.command) }
                    }
                }
                if model.selected?.notes?.isEmpty == false {
                    button("sidebar.right", L10n.s("批注", "Notes"), isOn: model.showsNotes) { actions?.toggleNotes() }
                }
                button(model.isFloating ? "pin.fill" : "pin", L10n.s("窗口置顶", "Keep on Top"), isOn: model.isFloating) { actions?.toggleFloating() }
            }
            .padding(.trailing, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { palette.bgHeader.swiftUIColor }
        .overlay(alignment: .bottom) { palette.borderSubtle.swiftUIColor.opacity(0.6).frame(height: 0.5) }
    }

    private func button(_ icon: String, _ title: String, key: String? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle((isOn ? model.palette.borderFocusSidebar : model.palette.textSecondary).swiftUIColor)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(key.map { "\(title) \($0)" } ?? title)
        .accessibilityLabel(title)
    }
}

private struct DocumentChip: View {
    let title: String
    let tab: DocumentTab
    let isSelected: Bool
    let palette: NekoxThemePalette
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var isHovered = false

    private var place: String {
        switch tab.location {
        case let .file(host, path): "\(host):\(path)"
        case let .copy(_, name): name
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            if let problem = tab.problem ?? tab.newerVersion.map(DocumentError.conflict), tab.hasContent {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
                    .help(problem.message)
            }
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle((isSelected ? palette.textPrimary : palette.textSecondary).swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 240)
                .fixedSize()
            Button(action: onClose) {
                // The dot is that of the system for what is not saved.
                Image(systemName: tab.isDirty && !isHovered ? "circle.fill" : "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle((tab.isDirty && !isHovered ? palette.textSecondary : palette.textMuted).swiftUIColor)
                    .frame(width: 15, height: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected || tab.isDirty ? 1 : 0)
            .accessibilityLabel(L10n.s("关闭", "Close"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? palette.bgSelected.swiftUIColor : isHovered ? palette.bgElevated.swiftUIColor : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .help(place)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Where the document is. A click copies the path.
struct DocumentFooter: View {
    let model: DocumentWindowModel
    weak var actions: DocumentWindowController?
    @State private var copied: String?
    @State private var isHovered = false

    /// The folder ends with a slash.
    static func parts(of path: String) -> (folder: String, name: String) {
        let short = AgentTemplatePlace.abbreviated(path)
        let name = (short as NSString).lastPathComponent
        return (String(short.dropLast(name.count)), name)
    }

    var body: some View {
        let palette = model.palette
        HStack(spacing: 0) {
            if case let .file(host, path)? = model.selected?.location {
                let parts = Self.parts(of: path)
                Button { copy(path) } label: {
                    HStack(spacing: 0) {
                        Text(host)
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                            .fixedSize()
                            .padding(.trailing, 7)
                        Text(parts.folder)
                            .truncationMode(.middle)
                        Text(parts.name)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        Image(systemName: copied == path ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .medium))
                            .opacity(copied == path || isHovered ? 1 : 0)
                            .padding(.leading, 6)
                    }
                    .lineLimit(1)
                    .font(.system(size: 11))
                    .foregroundStyle((isHovered ? palette.textPrimary : palette.textSecondary).swiftUIColor)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .help("\(host):\(path)")
                .accessibilityLabel(L10n.s("复制路径 ", "Copy path ") + path)
            }
            Spacer(minLength: 0)
            if let tab = model.selected, let notes = tab.notes, !notes.isEmpty || notes.problem != nil {
                DocumentNotesSender(model: model, tab: tab, notes: notes, actions: actions)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { palette.bgHeader.swiftUIColor }
        .overlay(alignment: .top) { palette.borderSubtle.swiftUIColor.opacity(0.6).frame(height: 0.5) }
        .task(id: copied) {
            guard copied != nil, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            copied = nil
        }
    }

    private func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copied = path
    }
}

/// In place of a document that is not there.
struct DocumentState: View {
    let model: DocumentWindowModel

    var body: some View {
        ZStack {
            if let tab = model.selected, !tab.hasContent {
                model.palette.bgTerminal.swiftUIColor
                if let problem = tab.problem {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.questionmark")
                            .font(.system(size: 26, weight: .light))
                        Text(problem.message)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                    }
                    .foregroundStyle(model.palette.textSecondary.swiftUIColor)
                    .padding(30)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(model.selected?.hasContent == false)
    }
}

/// Never in the way of the mouse.
final class DocumentNoticeHost: NSHostingView<DocumentNotice> {
    override func hitTest(_: NSPoint) -> NSView? { nil }
}

struct DocumentNotice: View {
    let model: DocumentWindowModel

    var body: some View {
        if let notice = model.notice {
            Text(notice)
                .lineLimit(1)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(model.palette.textPrimary.swiftUIColor)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Capsule().fill(model.palette.bgElevated.swiftUIColor))
                .overlay(Capsule().strokeBorder(model.palette.borderSubtle.swiftUIColor))
                .padding(18)
        }
    }
}

/// Lets clicks beside the bar through.
final class DocumentFindHost: NSHostingView<DocumentFindBar> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        rootView.model.isFinding ? super.hitTest(point) : nil
    }
}

struct DocumentFindBar: View {
    let model: DocumentWindowModel
    weak var actions: DocumentWindowController?

    var body: some View {
        let palette = model.palette
        if model.isFinding {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                OverlayTextField(
                    text: Binding(get: { model.query }, set: { actions?.find($0) }),
                    placeholder: "",
                    palette: palette,
                    font: .systemFont(ofSize: 13),
                    focusTrigger: model.focusTrigger
                )
                .frame(width: 190, height: 20)
                Text(model.query.isEmpty ? "" : "\(model.match.index + 1)/\(model.match.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle((model.match.count == 0 ? palette.readable(palette.stateDanger) : palette.textSecondary).swiftUIColor)
                    .frame(minWidth: 34, alignment: .trailing)
                step("chevron.up", -1)
                step("chevron.down", 1)
            }
            .padding(.horizontal, 11)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.bgElevated.swiftUIColor))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.borderSubtle.swiftUIColor))
            .shadow(color: .black.opacity(palette.isDark ? 0.4 : 0.15), radius: 10, y: 4)
            .padding(12)
        }
    }

    private func step(_ icon: String, _ offset: Int) -> some View {
        Button { actions?.perform(.findStep(offset)) } label: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(model.palette.textSecondary.swiftUIColor)
                .frame(width: 18, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.match.count == 0)
    }
}
