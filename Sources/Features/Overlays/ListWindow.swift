import SwiftUI

/// Where a window with a list is: over the pane that it is about, and all of it on the screen. As large as the stage allows, whatever is in the list.
struct ListPlace: Equatable {
    /// Everything but the list.
    private static let frame = ListHeader.height + 37

    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    /// As high as the list gets.
    let list: CGFloat
    /// As wide as the list is with something beside it. Nil if there is no room for that, or nothing.
    let column: CGFloat?

    /// - Parameter side: the width from which there is room for something beside the list.
    init(over pane: CGRect, in stage: CGSize, side: CGFloat? = nil) {
        let margin = OverlayMetrics.bottom
        let wanted = side == nil ? max(560, min(stage.width * 0.7, 960)) : max(1080, min(stage.width * 0.9, 1200))
        width = max(0, min(stage.width - 2 * margin, wanted)).rounded(.down)
        column = side.flatMap { [width] in width >= $0 ? max(340, (width * 0.4).rounded()) : nil }
        list = max(0, min(stage.height - 2 * margin - Self.frame, max(PickList.height(of: 15), stage.height * 0.6)))
        x = min(max(pane.midX - width / 2, margin), max(margin, stage.width - margin - width))
        y = max(margin, min(pane.minY + OverlayMetrics.top, stage.height - margin - Self.frame - list))
        height = max(0, stage.height - margin - y)
    }
}

/// What Tab goes through. Read where it is drawn, so that nothing else follows it.
@MainActor
struct ListChoice {
    var name = L10n.s("换类别", "Next Category")
    let titles: [String]
    var icons: [String]?
    let selected: () -> Int
    let onSelect: (Int) -> Void
}

extension Array where Element: Equatable {
    /// The one so many places further, round and round.
    func next(after element: Element, by offset: Int) -> Element {
        guard let index = firstIndex(of: element) else { return first ?? element }
        return self[((index + offset) % count + count) % count]
    }
}

/// Which row is selected, in a list that also changes by itself. A key gets no row that the user has not seen selected.
struct ListSelection {
    private(set) var index = 0
    /// The one that was selected has gone from the list, and was at `index`. Nobody takes its place before the user moves or types: a key
    /// pressed just now was meant for that one.
    private(set) var gone: String?
    /// The rows are those of another search than the user has asked for by now.
    private(set) var isStale = false
    /// What the arrow keys did meanwhile. It counts in the new list.
    private var steps = 0

    /// The one that a key is for. Nil if there is none just now.
    var row: Int? { gone == nil && !isStale && index >= 0 ? index : nil }

    /// The user has seen that row, also if it is one of an old list.
    mutating func select(_ index: Int) {
        self = ListSelection()
        self.index = index
    }

    mutating func move(by offset: Int, in count: Int) {
        if isStale {
            steps += offset
        } else if count > 0 {
            // The next one is at the place of the one that has gone. With none selected they begin at either end.
            let from = gone != nil && offset > 0 ? index - 1 : max(index, offset < 0 ? 0 : -1)
            select((from + offset + count) % count)
        }
    }

    mutating func wait() { (isStale, steps) = (true, 0) }

    /// The rows that the user has asked for are there. The first one is selected, unless the user has clicked one of the old ones meanwhile.
    mutating func take(_ new: [String], after old: [String]) {
        guard isStale else { return follow(from: old, to: new) }
        select(new.isEmpty ? 0 : (steps % new.count + new.count) % new.count)
    }

    /// They will not come. The old rows are still there, but none is selected until the user does it.
    mutating func fail() {
        self = ListSelection()
        index = -1
    }

    /// The list has changed by itself.
    mutating func follow(from old: [String], to new: [String]) {
        guard let key = gone ?? (old.indices.contains(index) ? old[index] : nil) else { return }
        if let place = new.firstIndex(of: key) { select(place) } else { (gone, index) = (key, min(index, new.count)) }
    }

    @MainActor static var goneNotice: String { L10n.s("刚才选中的已经不在列表里", "What was selected is no longer in the list") }
}

/// A field with a list below it. All windows of this kind share the size, the parts and the keys, see `OverlayKind.isSearchList`.
///
/// Reads nothing of a model itself: what changes with every key is in the parts.
struct ListWindow<Rows: View>: View {
    let palette: NekoxThemePalette
    /// In the view, from its top left. Nil: over all of it.
    var pane: () -> CGRect? = { nil }
    let field: ListField
    var choice: ListChoice?
    /// At the end of the field.
    var tools: AnyView?
    /// Between the field and the list.
    var notes: AnyView?
    /// Beside the list, in a window at least that wide.
    var side: (from: CGFloat, isShown: () -> Bool, view: AnyView)?
    var onSide: (Bool) -> Void = { _ in }
    /// The most important first. The key for the choice comes after them. With whether something is beside the list.
    let hints: (Bool) -> [OverlayFooter.Hint]
    let count: () -> Int
    let onAction: (FocusAction) -> Void
    @ViewBuilder let rows: (ListPlace) -> Rows

    var body: some View {
        OverlayBackdrop(palette: palette, alignment: .topLeading, onDismiss: { onAction(.overlayDismiss) }) {
            GeometryReader { stage in
                let place = ListPlace(over: pane() ?? CGRect(origin: .zero, size: stage.size), in: stage.size, side: side?.from)
                OverlayGlassCard(palette: palette, grows: false) {
                    VStack(spacing: 0) {
                        ListHeader {
                            field
                            if let choice { ListChoiceView(choice: choice, palette: palette).layoutValue(key: ListHeader.Part.self, value: .choice) }
                            if let tools { tools.fixedSize().layoutValue(key: ListHeader.Part.self, value: .tools) }
                        }
                        notes
                        OverlayDivider(palette: palette)
                        if let side {
                            ListColumns(place: place, side: side, palette: palette) { rows(place) }
                                .onChange(of: place.column != nil, initial: true) { onSide(place.column != nil) }
                        } else {
                            rows(place)
                        }
                        OverlayFooter(hints: hints(place.column != nil) + (choice.map { [.init("Tab", $0.name, action: { onAction(.overlayNextChoice) })] } ?? []), count: count, palette: palette)
                    }
                }
                .frame(width: place.width)
                .frame(maxHeight: place.height, alignment: .top)
                .offset(x: place.x, y: place.y)
            }
        }
    }
}

struct ListField: View {
    var icon = "magnifyingglass"
    var isBusy: () -> Bool = { false }
    let text: Binding<String>
    var placeholder = ""
    var focusTrigger: () -> Int = { 0 }
    /// A button to empty it.
    var hasClear = false
    let palette: NekoxThemePalette

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if isBusy() {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
            }
            .frame(width: 18, height: 18)
            OverlayTextField(text: text, placeholder: placeholder, palette: palette, font: .systemFont(ofSize: 14, weight: .medium), focusTrigger: focusTrigger())
                .frame(height: 22)
                .accessibilityLabel(placeholder.isEmpty ? L10n.s("筛选", "Filter") : placeholder)
            if hasClear, !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(palette.textMuted.swiftUIColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.s("清空", "Clear"))
            }
        }
    }
}

private struct ListChoiceView: View {
    let choice: ListChoice
    let palette: NekoxThemePalette

    var body: some View {
        OverlayChoice(titles: choice.titles, icons: choice.icons, selected: choice.selected(), inset: 9, palette: palette, onSelect: choice.onSelect)
    }
}

private struct ListColumns<Rows: View>: View {
    let place: ListPlace
    let side: (from: CGFloat, isShown: () -> Bool, view: AnyView)
    let palette: NekoxThemePalette
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        let column = side.isShown() ? place.column : nil
        HStack(alignment: .top, spacing: 0) {
            rows().frame(width: column)
            if column != nil {
                palette.borderSubtle.swiftUIColor.frame(width: 0.5)
                side.view.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The same for all rows, as what is beside them needs the room. Less if the parts above leave less.
        .frame(maxHeight: place.column == nil ? nil : place.list, alignment: .top)
    }
}

/// The rows of a window, as high as they are. Their place is their identity, because two hits can be alike.
struct ListRows<Element, Row: View>: View {
    let elements: [Element]
    let selected: () -> Int?
    let height: CGFloat
    /// In place of the rows.
    let empty: String
    let palette: NekoxThemePalette
    @ViewBuilder let row: (Int, Element) -> Row

    var body: some View {
        ScrollViewReader { proxy in
            OverlayListHeight(limit: height) {
                ScrollView(.vertical, showsIndicators: true) {
                    if elements.isEmpty {
                        OverlayEmptyText(empty, palette: palette)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(elements.enumerated()), id: \.offset) { index, element in
                                row(index, element).id(index)
                            }
                        }
                        .padding(10)
                    }
                }
            }
            .background(ListFollower(selected: selected) { row in
                guard elements.indices.contains(row) else { return }
                withAnimation(.easeOut(duration: 0.10)) { proxy.scrollTo(row) }
            })
        }
    }
}

/// Apart from the rows, so that a key does not make them all again.
private struct ListFollower: View {
    let selected: () -> Int?
    let onChange: (Int) -> Void

    var body: some View {
        let row = selected()
        Color.clear.onChange(of: row) { if let row { onChange(row) } }
    }
}

private struct ListRowMark: ViewModifier {
    let palette: NekoxThemePalette
    let isSelected: () -> Bool

    func body(content: Content) -> some View {
        let isSelected = self.isSelected()
        content.overlayRow(isSelected: isSelected, palette: palette).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension View {
    /// A row of the list. Only its frame follows the selection, so what is in it is not made again with every key.
    func listRow(palette: NekoxThemePalette, isSelected: @escaping () -> Bool) -> some View {
        modifier(ListRowMark(palette: palette, isSelected: isSelected))
    }
}

/// Which machine the list is about.
struct ListHostMenu: View {
    let hosts: [GlobalSearchHostOption]
    let selected: String?
    let palette: NekoxThemePalette
    let onSelect: (String?) -> Void

    var body: some View {
        Menu {
            item(L10n.s("全部节点", "All Nodes"), id: nil)
            if !hosts.isEmpty {
                Divider()
                ForEach(hosts) { host in
                    item(host.online ? host.label : "\(host.label) (\(L10n.s("离线", "offline")))", id: host.id)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(dot)
                    .frame(width: 6, height: 6)
                Text(Self.short(selected.map { id in hosts.first { $0.id == id }?.label ?? id } ?? L10n.s("全部节点", "All Nodes")))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.65 : 0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(palette.borderSubtle.swiftUIColor.opacity(0.6), lineWidth: 0.75)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// The field needs the room. The menu itself has the whole name.
    static func short(_ name: String) -> String { name.count > 16 ? "\(name.prefix(7))…\(name.suffix(8))" : name }

    private func item(_ title: String, id: String?) -> some View {
        Button { onSelect(id) } label: {
            HStack {
                Text(title)
                if selected == id { Image(systemName: "checkmark") }
            }
        }
    }

    private var dot: Color {
        guard let selected else { return palette.borderFocusSidebar.swiftUIColor }
        return (hosts.first { $0.id == selected }?.online == true ? palette.stateRunning : palette.stateWaiting).swiftUIColor
    }
}

/// What the user has to know until they do something else.
struct ListNotice: View {
    let text: () -> String?
    let palette: NekoxThemePalette

    var body: some View {
        if let text = text() { OverlayBanner(text, palette: palette) }
    }
}

/// What went wrong, and which machines did not answer.
struct ListNotes: View {
    let isAxonAvailable: Bool
    let error: String?
    let notice: String?
    let offline: [String]
    /// Nil if all of it is there.
    let truncated: String?
    let palette: NekoxThemePalette

    var body: some View {
        VStack(spacing: 0) {
            if !isAxonAvailable {
                OverlayBanner(L10n.s("未连接 Axon", "Axon Is Not Connected"), icon: "exclamationmark.triangle.fill", tint: palette.stateWaiting, palette: palette)
            } else if let error, !error.isEmpty {
                OverlayBanner(error, icon: "xmark.octagon.fill", tint: palette.stateDanger, palette: palette)
            } else if let notice, !notice.isEmpty {
                OverlayBanner(notice, palette: palette)
            }
            if !offline.isEmpty || truncated != nil {
                HStack(spacing: 10) {
                    if !offline.isEmpty {
                        let names = offline.joined(separator: ", ")
                        fact("wifi.slash", L10n.s("离线节点：\(names)", "Offline: \(names)"), palette.readable(palette.stateWaiting))
                    }
                    if let truncated { fact("scissors", truncated, palette.textSecondary) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.12 : 0.08))
            }
        }
    }

    private func fact(_ icon: String, _ text: String, _ color: ThemeColorHex) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            Text(text).font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(color.swiftUIColor)
    }
}
