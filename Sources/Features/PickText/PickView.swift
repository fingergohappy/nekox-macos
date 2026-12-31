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

/// Where the card is: over the pane that it reads, and all of it on the screen. As large as the window allows, whatever is in the list.
struct PickPlace: Equatable {
    /// Everything but the list.
    private static let frame = ListHeader.height + 37

    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    /// The list can show, if it has them.
    let rows: Int

    init(over pane: CGRect, in stage: CGSize) {
        let margin = OverlayMetrics.bottom
        width = max(0, min(stage.width - 2 * margin, max(560, min(stage.width * 0.7, 960)))).rounded(.down)
        rows = min(PickList.rows(in: stage.height - 2 * margin - Self.frame), max(15, PickList.rows(in: stage.height * 0.6)))
        x = min(max(pane.midX - width / 2, margin), max(margin, stage.width - margin - width))
        y = max(margin, min(pane.minY + OverlayMetrics.top, stage.height - margin - Self.frame - PickList.height(of: rows)))
        height = max(0, stage.height - margin - y)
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
        OverlayBackdrop(palette: palette, alignment: .topLeading, onDismiss: { onAction(.overlayDismiss) }) {
            GeometryReader { stage in
                let place = PickPlace(over: pane() ?? CGRect(origin: .zero, size: stage.size), in: stage.size)
                OverlayGlassCard(palette: palette, grows: false) {
                    VStack(spacing: 0) {
                        ListHeader {
                            PickField(model: model, palette: palette)
                            PickCategories(model: model, palette: palette)
                                .layoutValue(key: ListHeader.Part.self, value: .choice)
                        }
                        PickNotice(model: model, palette: palette)
                        OverlayDivider(palette: palette)
                        PickRows(model: model, palette: palette, rows: place.rows, onAction: onAction)
                        PickFooter(model: model, palette: palette, onAction: onAction)
                    }
                }
                .frame(width: place.width)
                .frame(maxHeight: place.height, alignment: .top)
                .offset(x: place.x, y: place.y)
            }
        }
    }
}

private struct PickField: View {
    let model: PickModel
    let palette: NekoxThemePalette

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            OverlayTextField(text: Binding { model.typed } set: { model.typed = $0 }, placeholder: "", palette: palette, font: .systemFont(ofSize: 14, weight: .medium))
                .frame(height: 22)
                .accessibilityLabel(L10n.s("筛选", "Filter"))
        }
    }
}

private struct PickNotice: View {
    let model: PickModel
    let palette: NekoxThemePalette

    var body: some View {
        if let notice = model.notice { OverlayBanner(notice, palette: palette) }
    }
}

private struct PickCategories: View {
    let model: PickModel
    let palette: NekoxThemePalette

    var body: some View {
        OverlayChoice(titles: PickCategory.allCases.map(\.title), selected: model.category.rawValue, inset: 9, palette: palette) {
            if let category = PickCategory(rawValue: $0) { model.show(category) }
        }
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

private struct PickFooter: View {
    let model: PickModel
    let palette: NekoxThemePalette
    let onAction: (FocusAction) -> Void

    var body: some View {
        OverlayFooter(hints: [
            .init("↵", L10n.s("复制", "Copy"), action: { onAction(.overlayConfirm) }),
            .init("⌘↵", L10n.s("填进终端", "Insert into Terminal"), action: { onAction(.overlayPickInsert) }),
            .init("Tab", L10n.s("换类别", "Next Category"), action: { onAction(.overlayPickCategory) }),
        ], count: { model.count }, palette: palette)
    }
}
