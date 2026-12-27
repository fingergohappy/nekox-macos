import Foundation
import Observation
import SwiftUI

/// The documents of a pane: what its agent sent, then what is in its directory.
@MainActor
@Observable
final class DocumentPickerModel {
    struct Entry: Identifiable, Equatable {
        let id: String
        let name: String
        /// The path up to the name, as far as it helps.
        let folder: String
        let date: Date
        let location: DocumentLocation
        let fallback: DocumentLocation?
        let isSent: Bool
    }

    let paneKey: String
    private(set) var query: String
    private(set) var entries: [Entry] = []
    private(set) var results: [Entry] = []
    var selectedIndex = 0
    private(set) var isLoading = false
    private(set) var problem: DocumentError?
    @ObservationIgnored private let sent: [SentDocument]
    @ObservationIgnored private let hostID: String
    @ObservationIgnored private let directory: String

    init(paneKey: String, hostID: String, directory: String, sent: [SentDocument], query: String = "") {
        self.paneKey = paneKey
        self.hostID = hostID
        self.directory = directory
        self.sent = sent
        self.query = query
        takeFiles([])
    }

    func load(from source: DocumentSource?) async {
        guard let source, directory.hasPrefix("/") else { return }
        isLoading = true
        defer { isLoading = false }
        do { takeFiles(try await source.list(hostID, directory)) } catch {
            problem = error as? DocumentError ?? .other(error.localizedDescription)
        }
    }

    private func takeFiles(_ files: [ListedDocument]) {
        let own = sent.map { document in
            Entry(
                id: "sent:" + document.id, name: document.name, folder: folder(of: document.source), date: document.date,
                location: document.location, fallback: document.source == nil ? nil : document.copy, isSent: true
            )
        }
        let known = Set(own.map(\.location))
        entries = own + files.compactMap { file in
            guard let path = DocumentPath.resolve(file.path, in: directory) else { return nil }
            let location = DocumentLocation.file(hostID: hostID, path: path)
            guard !known.contains(location) else { return nil }
            return Entry(id: path, name: location.name, folder: folder(of: location), date: file.date, location: location, fallback: nil, isSent: false)
        }
        filter()
    }

    private func folder(of location: DocumentLocation?) -> String {
        guard case let .file(_, path) = location else { return "" }
        let folder = (path as NSString).deletingLastPathComponent
        let base = directory.hasSuffix("/") ? directory : directory + "/"
        return folder == directory ? "" : folder.hasPrefix(base) ? String(folder.dropFirst(base.count)) : folder
    }

    func updateQuery(_ text: String) {
        guard text != query else { return }
        query = text
        selectedIndex = 0
        filter()
    }

    private func filter() {
        let selected = results.indices.contains(selectedIndex) && selectedIndex > 0 ? results[selectedIndex].id : nil
        let words = query.lowercased().split(separator: " ")
        results = entries.filter { entry in
            let path = "\(entry.folder)/\(entry.name)".lowercased()
            return words.allSatisfy { path.contains($0) }
        }
        // Hits in the name first. Both halves keep their order.
        if let last = words.last {
            let isInName = { (entry: Entry) in entry.name.lowercased().contains(last) }
            results = results.filter(isInName) + results.filter { !isInName($0) }
        }
        selectedIndex = selected.flatMap { id in results.firstIndex { $0.id == id } } ?? 0
    }

    func move(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + offset + results.count) % results.count
    }

    var selected: Entry? { results.indices.contains(selectedIndex) ? results[selectedIndex] : nil }
}

struct DocumentPickerView: View {
    let model: DocumentPickerModel
    let palette: NekoxThemePalette
    let onOpen: (DocumentPickerModel.Entry) -> Void
    let onDismiss: () -> Void

    var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette) {
                VStack(spacing: 0) {
                    HStack(spacing: 9) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                        OverlayTextField(
                            text: Binding(get: { model.query }, set: { model.updateQuery($0) }),
                            placeholder: L10n.s("打开文档", "Open Document"),
                            palette: palette,
                            font: .systemFont(ofSize: 14, weight: .medium)
                        )
                        .frame(height: 22)
                        if model.isLoading { ProgressView().controlSize(.small) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    OverlayDivider(palette: palette)
                    list
                    OverlayFooter(hints: [
                        .init("↵", L10n.s("打开", "Open")),
                        .init("↑↓", L10n.s("选择", "Select")),
                    ], palette: palette)
                }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 24)
            .padding(.top, OverlayMetrics.top)
            .padding(.bottom, OverlayMetrics.bottom)
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if model.results.isEmpty {
                    OverlayEmptyText(
                        model.isLoading ? L10n.s("正在读取…", "Loading…")
                            : model.problem?.message ?? L10n.s("没有 Markdown 文档", "No Markdown Documents"),
                        palette: palette
                    )
                }
                LazyVStack(spacing: 4) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, entry in
                        row(entry, isSelected: index == model.selectedIndex)
                            .id(entry.id)
                            .onTapGesture { onOpen(entry) }
                    }
                }
                .padding(model.results.isEmpty ? 0 : 10)
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: model.results.count < 8)
            .onChange(of: model.selectedIndex) {
                // Not as an optional, which matches the ID of no row.
                if let id = model.selected?.id { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ entry: DocumentPickerModel.Entry, isSelected: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: entry.isSent ? "paperplane.fill" : "doc.text")
                .font(.system(size: 11.5))
                .foregroundStyle((entry.isSent ? palette.borderFocusSidebar : palette.textMuted).swiftUIColor)
                .frame(width: 16)
            Text(entry.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Text(entry.folder)
                .font(.system(size: 11))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(minWidth: entry.folder.isEmpty ? 0 : 48, alignment: .leading)
            Spacer(minLength: 8)
            // `Text(_:format:)` takes the locale of the system instead.
            Text(entry.date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow).locale(L10n.shared.locale)))
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .overlayRow(isSelected: isSelected, palette: palette)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
