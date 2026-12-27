import SwiftUI

struct SearchPreviewPane: View {
    let model: SearchPreviewModel
    let palette: NekoxThemePalette

    /// The row or line to scroll to.
    private static let target = "target"

    var body: some View {
        VStack(spacing: 0) {
            if let content = model.content {
                header(content)
                Divider().overlay(palette.borderSubtle.swiftUIColor.opacity(0.6))
                Group {
                    switch content.preview {
                    case let .screen(excerpt): screen(excerpt)
                    case let .chat(excerpt): chat(excerpt)
                    }
                }
                .id(content.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.55 : 0.72))
    }

    private func header(_ content: SearchPreviewModel.Content) -> some View {
        HStack(spacing: 8) {
            Text(content.hit.primaryTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
                .layoutPriority(1)
            Text(details(of: content))
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if model.isSlow {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func details(of content: SearchPreviewModel.Content) -> String {
        var parts = [content.hit.location]
        if case let .screen(excerpt) = content.preview, let number = excerpt.targetNumber {
            parts.append(L10n.s("第 \(number) 行", "Line \(number)"))
        } else if let time = OverlayTimestamp.short(content.hit.timestamp) {
            parts.append(time)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func scrolling(to anchor: UnitPoint, @ViewBuilder _ rows: @escaping () -> some View) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                rows().background(ScrollViewFinder(scroller: model.scroller))
            }
            .onAppear { proxy.scrollTo(Self.target, anchor: anchor) }
        }
    }

    // MARK: - Screen

    private func screen(_ excerpt: ScreenExcerpt) -> some View {
        let digits = excerpt.firstNumber.map { String($0 + excerpt.lines.count).count } ?? 0
        return scrolling(to: excerpt.target == nil ? .bottom : .center) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(excerpt.lines.indices, id: \.self) { index in
                    let row = screenLine(excerpt, index, digits: digits)
                    if index == excerpt.target { row.id(Self.target) } else { row }
                }
                let end = Color.clear.frame(height: 8)
                if excerpt.target == nil { end.id(Self.target) } else { end }
            }
            .padding(.top, 8)
        }
    }

    private func screenLine(_ excerpt: ScreenExcerpt, _ index: Int, digits: Int) -> some View {
        let isMatch = index == excerpt.target
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let first = excerpt.firstNumber {
                Text(String(first + index))
                    .foregroundStyle((isMatch ? palette.textSecondary : palette.textMuted).swiftUIColor)
                    .frame(width: CGFloat(digits) * 7, alignment: .trailing)
            }
            Group {
                if isMatch, let match = excerpt.match {
                    Text(match.highlighted(palette, text: palette.textPrimary, matchFont: .system(size: 11.2, weight: .bold, design: .monospaced)))
                } else {
                    Text(excerpt.lines[index])
                }
            }
            .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.92))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11.2, design: .monospaced))
        .padding(.horizontal, 14)
        .padding(.vertical, 1.5)
        .background(isMatch ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.14 : 0.10) : .clear)
    }

    // MARK: - Conversation

    private func chat(_ excerpt: ChatExcerpt) -> some View {
        scrolling(to: excerpt.hasTarget ? .center : .bottom) {
            VStack(spacing: 8) {
                // Not lazy: there are few rows, and their heights differ too much to scroll to one before it is laid out.
                ForEach(excerpt.rows) { row in
                    switch row.kind {
                    case .user:
                        HStack(spacing: 0) {
                            Spacer(minLength: 48)
                            bubble(row, fill: palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.24 : 0.14))
                        }
                    case .assistant:
                        HStack(spacing: 0) {
                            bubble(row, fill: palette.bgElevated.swiftUIColor)
                            Spacer(minLength: 48)
                        }
                    case let .step(title):
                        step(row, title: title)
                    case let .folded(count):
                        folded(row, count: count)
                    }
                }
                let end = Color.clear.frame(height: 4)
                if excerpt.hasTarget { end } else { end.id(Self.target) }
            }
            .padding([.horizontal, .top], 12)
        }
    }

    private func bubble(_ row: ChatExcerpt.Row, fill: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return passage(row, matchFont: .system(size: 12, weight: .bold))
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(row.isHit ? palette.borderFocusSidebar.swiftUIColor : .clear, lineWidth: 1))
    }

    private func step(_ row: ChatExcerpt.Row, title: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            if !title.isEmpty {
                Text(title)
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .lineLimit(2)
            }
            passage(row, matchFont: .system(size: 11, weight: .bold, design: .monospaced))
        }
        .font(.system(size: 11, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay(shape.strokeBorder(palette.borderFocusSidebar.swiftUIColor, lineWidth: 1))
    }

    private func passage(_ row: ChatExcerpt.Row, matchFont: Font) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !row.lead.isEmpty { Text(row.lead) }
            let line = Text(row.line.highlighted(palette, text: palette.textPrimary, matchFont: matchFont))
            if row.isHit { line.id(Self.target) } else { line }
            if !row.trail.isEmpty { Text(row.trail) }
        }
        .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.92))
    }

    private func folded(_ row: ChatExcerpt.Row, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 9))
            Text(String(count))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
            Text(row.line.prefix)
                .font(.system(size: 10.5))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.textMuted.swiftUIColor)
        .padding(.horizontal, 10)
    }
}

private struct ScrollViewFinder: NSViewRepresentable {
    let scroller: SearchPreviewScroller

    final class Finder: NSView {
        var scroller: SearchPreviewScroller?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { scroller?.scrollView = enclosingScrollView }
        }
    }

    func makeNSView(context _: Context) -> Finder {
        let view = Finder()
        view.scroller = scroller
        return view
    }

    func updateNSView(_: Finder, context _: Context) {}
}
