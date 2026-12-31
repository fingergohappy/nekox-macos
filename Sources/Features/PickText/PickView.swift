import SwiftUI

extension PickCategory {
    @MainActor var title: String {
        switch self {
        case .url: L10n.s("网址", "URLs")
        case .path: L10n.s("路径", "Paths")
        case .all: L10n.s("全部", "All")
        case .word: L10n.s("词", "Words")
        case .line: L10n.s("行", "Lines")
        }
    }
}

extension PickKind {
    @MainActor var title: String {
        switch self {
        case .url: L10n.s("网址", "URL")
        case .path: L10n.s("路径", "Path")
        case .hash: L10n.s("哈希", "Hash")
        case .word: L10n.s("词", "Word")
        case .line: L10n.s("行", "Line")
        }
    }
}

/// Reads nothing of the model itself: what changes with every key is in the parts.
struct PickView: View {
    let model: PickModel
    let palette: NekoxThemePalette
    /// In the view, from its top left. Nil if the pane has gone.
    let pane: () -> CGRect?
    let onAction: (FocusAction) -> Void

    var body: some View {
        ListWindow(
            palette: palette,
            pane: pane,
            field: ListField(text: Binding { model.typed } set: { model.typed = $0 }, palette: palette),
            choice: ListChoice(titles: PickCategory.allCases.map(\.title), selected: { model.category.rawValue }) {
                if let category = PickCategory(rawValue: $0) { model.show(category) }
            },
            notes: AnyView(ListNotice(text: { model.notice }, palette: palette)),
            hints: { _ in [
                .init("↵", L10n.s("复制", "Copy"), action: { onAction(.overlayConfirm) }),
                .init("⌘↵", L10n.s("填进终端", "Insert into Terminal"), action: { onAction(.overlayAlternative) }),
            ] },
            count: { model.count },
            onAction: onAction
        ) { PickRows(model: model, palette: palette, rows: PickList.rows(in: $0.list), onAction: onAction) }
    }
}

private struct PickRows: View {
    let model: PickModel
    let palette: NekoxThemePalette
    let rows: Int
    let onAction: (FocusAction) -> Void

    var body: some View {
        ZStack {
            if model.countInCard == 0 {
                // Until everything has been read, nobody knows.
                OverlayEmptyText(model.isComplete ? L10n.s("没有匹配项", "No Matches") : " ", palette: palette)
            }
            // Stays, because a new table takes longer than a key press may.
            PickList(model: model, palette: palette) { onAction(.overlayConfirm) }
                .frame(maxHeight: PickList.height(of: min(model.countInCard, rows)))
        }
    }
}
