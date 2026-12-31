import AppKit
import SwiftUI

/// The rows. A table draws them within the time of a key press; views of SwiftUI take a millisecond for each row.
struct PickList: NSViewRepresentable {
    static let rowHeight: CGFloat = 28, spacing: CGFloat = 2, inset: CGFloat = 8
    /// More rows than this do not make the card higher, however large the window is.
    static let limit = 50

    let model: PickModel
    let palette: NekoxThemePalette
    let onClick: () -> Void

    static func height(of count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat(count) * (rowHeight + spacing) - spacing + 2 * inset
    }

    /// Those that can be seen whole.
    static func rows(in height: CGFloat) -> Int { max(1, min(Int((height - 2 * inset + spacing) / (rowHeight + spacing)), limit)) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroller }

    func updateNSView(_: NSScrollView, context: Context) { context.coordinator.update(self) }

    /// Has only the rows that can be seen. Others would be drawn again with every key press.
    private final class Table: NSTableView {
        override func prepareContent(in _: NSRect) { super.prepareContent(in: visibleRect) }

        /// Only the rows decide how high it is. AppKit sets this again itself, and a card that grows would make the table higher than its rows.
        override var autoresizingMask: NSView.AutoresizingMask {
            get { .width }
            set {}
        }

        var onClick: ((Int) -> Void)?
        private var pressed = -1

        private func row(at event: NSEvent) -> Int { row(at: convert(event.locationInWindow, from: nil)) }

        override func mouseDown(with event: NSEvent) { pressed = row(at: event) }

        override func mouseUp(with event: NSEvent) {
            if pressed >= 0, row(at: event) == pressed { onClick?(pressed) }
            pressed = -1
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let scroller = NSScrollView()
        private let table = Table()
        private var parent: PickList
        private var style: PickCell.Style
        private var model: PickModel { parent.model }

        init(_ parent: PickList) {
            self.parent = parent
            style = PickCell.Style(parent.palette, query: parent.model.query, showsKind: parent.model.category == .all)
            super.init()
            let column = NSTableColumn()
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.headerView = nil
            table.style = .plain
            table.rowHeight = PickList.rowHeight
            table.intercellSpacing = NSSize(width: 0, height: PickList.spacing)
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .none
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            // The user goes on typing after a click.
            table.refusesFirstResponder = true
            table.dataSource = self
            table.delegate = self
            table.onClick = { [weak self] row in
                // A list that is about to go has nothing to click on.
                guard let self, model.isSettled else { return }
                model.select(row)
                parent.onClick()
            }
            scroller.documentView = table
            scroller.drawsBackground = false
            scroller.hasVerticalScroller = true
            scroller.autohidesScrollers = true
            scroller.horizontalScrollElasticity = .none
            scroller.automaticallyAdjustsContentInsets = false
            scroller.contentInsets = NSEdgeInsets(top: PickList.inset, left: 0, bottom: PickList.inset, right: 0)
            follow()
            showList()
        }

        func update(_ next: PickList) {
            let last = parent
            parent = next
            if last.model !== next.model {
                last.model.onChange = nil
                follow()
                showList()
            } else if last.palette != next.palette {
                showList()
            }
        }

        private func follow() {
            model.onChange = { [weak self] change in
                guard let self else { return }
                switch change {
                case .new: showList()
                case .longer:
                    scroller.isHidden = false
                    table.noteNumberOfRowsChanged()
                case let .selection(last):
                    for row in [last, model.selection] { cell(row)?.isSelected = row == model.selection }
                    show(model.selection)
                }
            }
        }

        private func showList() {
            // The cells wait out of sight for the next list.
            scroller.isHidden = model.results.isEmpty
            guard !model.results.isEmpty else { return }
            style = PickCell.Style(parent.palette, query: model.query, showsKind: model.category == .all)
            // The cells stay, with something else in them: a table that loads again also lays all of them out again.
            scroll(to: -PickList.inset)
            table.noteNumberOfRowsChanged()
            table.enumerateAvailableRowViews { view, row in
                guard row < self.model.results.count, let cell = view.view(atColumn: 0) as? PickCell else { return }
                self.fill(cell, row)
            }
            if model.selection > 0 { show(model.selection) }
        }

        private func cell(_ row: Int) -> PickCell? {
            row < table.numberOfRows ? table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PickCell : nil
        }

        private func show(_ row: Int) {
            guard row < table.numberOfRows else { return }
            let place = table.rect(ofRow: row).insetBy(dx: 0, dy: -PickList.inset), shown = scroller.contentView.bounds
            if place.minY < shown.minY { scroll(to: place.minY) } else if place.maxY > shown.maxY { scroll(to: place.maxY - shown.height) }
        }

        private func scroll(to y: CGFloat) {
            guard scroller.contentView.bounds.minY != y else { return }
            scroller.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroller.reflectScrolledClipView(scroller.contentView)
        }

        func numberOfRows(in _: NSTableView) -> Int { model.results.count }

        func tableView(_ table: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
            let cell = table.makeView(withIdentifier: PickCell.name, owner: nil) as? PickCell ?? PickCell()
            fill(cell, row)
            return cell
        }

        private func fill(_ cell: PickCell, _ row: Int) {
            guard let item = model.item(at: row) else { return }
            cell.show(item.text, item.kind, style, isSelected: row == model.selection)
        }
    }
}

/// Looks like every other row of an overlay.
private final class PickCell: NSView {
    static let name = NSUserInterfaceItemIdentifier("pick")

    @MainActor
    struct Style {
        let query: PickQuery
        let match, selected, border: NSColor
        let text: [NSAttributedString.Key: Any]
        /// Where something is left out.
        let more: CTLine
        /// From the top of a row. The same for all, also for those with characters of another font.
        let baseline: CGFloat
        /// Nil if all rows have the same.
        let kinds: [PickKind: CTLine]?
        let kindBaseline: CGFloat

        init(_ palette: NekoxThemePalette, query: PickQuery, showsKind: Bool) {
            self.query = query
            match = palette.borderFocusSidebar.nsColor
            selected = palette.bgSelected.nsColor
            border = match.withAlphaComponent(0.42)
            let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular), small = NSFont.systemFont(ofSize: 11)
            text = [.font: font, .foregroundColor: palette.textPrimary.nsColor]
            more = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: text))
            let kind: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: palette.textSecondary.nsColor]
            kinds = showsKind ? Dictionary(uniqueKeysWithValues: PickKind.allCases.map {
                ($0, CTLineCreateWithAttributedString(NSAttributedString(string: $0.title, attributes: kind)))
            }) : nil
            func place(_ font: NSFont) -> CGFloat { ((PickList.rowHeight + font.ascender + font.descender) / 2).rounded() }
            (baseline, kindBaseline) = (place(font), place(small))
        }
    }

    private var line: CTLine?
    private var kind: CTLine?
    /// The end of an address or a path says as much as its start.
    private var cut = CTLineTruncationType.end
    private var style: Style?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            setAccessibilitySelected(isSelected)
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.name
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ string: String, _ kind: PickKind, _ style: Style, isSelected: Bool) {
        let text = NSMutableAttributedString(string: string, attributes: style.text)
        for range in style.query.ranges(in: string) { text.addAttribute(.foregroundColor, value: style.match, range: NSRange(range, in: string)) }
        line = CTLineCreateWithAttributedString(text)
        self.kind = style.kinds?[kind]
        cut = kind.isKnownByItsEnd ? .middle : .end
        self.style = style
        self.isSelected = isSelected
        setAccessibilityValue(style.kinds == nil ? string : "\(string), \(kind.title)")
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let style, let line, let context = NSGraphicsContext.current?.cgContext else { return }
        let row = bounds.insetBy(dx: PickList.inset, dy: 0)
        if isSelected {
            style.selected.setFill()
            NSBezierPath(roundedRect: row, xRadius: OverlayMetrics.rowRadius, yRadius: OverlayMetrics.rowRadius).fill()
            style.border.setStroke()
            NSBezierPath(roundedRect: row.insetBy(dx: 0.5, dy: 0.5), xRadius: OverlayMetrics.rowRadius - 0.5, yRadius: OverlayMetrics.rowRadius - 0.5).stroke()
        }
        var place = row.insetBy(dx: 9, dy: 0)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        func width(_ line: CTLine) -> CGFloat { CTLineGetTypographicBounds(line, nil, nil, nil) }
        if let kind {
            let width = width(kind)
            context.textPosition = CGPoint(x: place.maxX - width, y: style.kindBaseline)
            CTLineDraw(kind, context)
            place.size.width -= width + 12
        }
        context.textPosition = CGPoint(x: place.minX, y: style.baseline)
        let isLong = width(line) > place.width
        CTLineDraw(isLong ? CTLineCreateTruncatedLine(line, place.width, cut, style.more) ?? line : line, context)
    }
}
