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
                .onChange(of: model.selectedID) { proxy.scrollTo(model.selectedID) }
            }
            Button { actions?.toggleFloating() } label: {
                Image(systemName: model.isFloating ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle((model.isFloating ? palette.borderFocusSidebar : palette.textSecondary).swiftUIColor)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.s("窗口置顶", "Keep on Top"))
            .accessibilityLabel(L10n.s("窗口置顶", "Keep on Top"))
            .padding(.trailing, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { palette.bgHeader.swiftUIColor }
        .overlay(alignment: .bottom) { palette.borderSubtle.swiftUIColor.opacity(0.6).frame(height: 0.5) }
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
            if let problem = tab.problem, tab.hasContent {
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
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .frame(width: 15, height: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1 : 0)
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
                    .foregroundStyle((model.match.count == 0 ? palette.stateDanger : palette.textSecondary).swiftUIColor)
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
