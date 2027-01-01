import SwiftUI

/// What an agent without a window has done so far.
@MainActor
@Observable
final class WorkerStepsModel {
    var item: AgentItem
    private(set) var steps: [String] = []
    private(set) var errorMessage: String?
    private(set) var isLoading = true
    /// The step at the bottom of the list. It is the last one until the user scrolls up with the keys.
    private(set) var position = 0
    /// The mouse can leave it without the keys.
    @ObservationIgnored var showsEnd = true
    /// As many lines as are asked for. With so many the first ones are missing.
    nonisolated static let limit = 1000

    @ObservationIgnored private var task: Task<Void, Never>?

    init(item: AgentItem, load: @escaping @Sendable () async throws -> String) {
        self.item = item
        task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let text = try await load()
                    self?.show(text)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.fail(AxonControlClient.extractServerErrorMessage(from: error))
                }
                guard let self else { return }
                let pause: Duration = self.item.state == .running ? .seconds(2) : .seconds(8)
                guard (try? await Task.sleep(for: pause)) != nil else { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func move(by lines: Int) {
        position = min(max(position + lines, 0), max(steps.count - 1, 0))
    }

    /// By mouse too: from here on it follows the last step again.
    func reachedEnd() {
        showsEnd = true
        if position != max(steps.count - 1, 0) { position = max(steps.count - 1, 0) }
    }

    func show(_ text: String) {
        let next = Self.steps(in: text)
        let isAtEnd = showsEnd && position >= steps.count - 1
        isLoading = false
        if errorMessage != nil { errorMessage = nil }
        guard next != steps else { return }
        steps = next
        position = isAtEnd ? max(next.count - 1, 0) : min(position, max(next.count - 1, 0))
    }

    private func fail(_ message: String) {
        isLoading = false
        errorMessage = message
    }

    /// Without the lines about the agent itself, which end with an empty one: the title has that.
    nonisolated static func steps(in text: String) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let head = lines.count >= limit ? nil : lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        let body = head.map { Array(lines[($0 + 1)...]) } ?? lines
        return Array(body.reversed().drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }.reversed())
    }
}

struct WorkerStepsOverlay: View {
    let model: WorkerStepsModel
    let palette: NekoxThemePalette
    let onDismiss: () -> Void

    var body: some View {
        OverlayBackdrop(palette: palette, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette) {
                VStack(spacing: 0) {
                    header
                    OverlayDivider(palette: palette)
                    list
                    OverlayFooter(hints: [.init("j/k", L10n.s("滚动", "Scroll"))], palette: palette)
                }
            }
            .frame(maxWidth: 860, maxHeight: 620)
            .padding(28)
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            ProviderIconView(kind: SidebarIconKind.resolve(for: model.item), palette: palette, status: AgentStatus(model.item))
                .ring(of: AgentStatus(model.item), palette, cornerRadius: 5.5, isWorker: model.item.isWorker)
            Text(model.item.displayName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
            Text("\(model.item.pane.hostLabel) · \(model.item.dirName)")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
            Spacer()
            AgentStatusCat(status: AgentStatus(model.item), palette: palette, size: 15)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.steps.enumerated()), id: \.offset) { index, step in
                        Text(step)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(color(of: step))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                    Color.clear.frame(height: 1)
                        .onAppear { model.reachedEnd() }
                        .onDisappear { model.showsEnd = false }
                    if !model.item.summary.isEmpty {
                        message(model.item.summary)
                    }
                    if let error = model.errorMessage {
                        message(error)
                    } else if model.steps.isEmpty {
                        OverlayEmptyText(
                            model.isLoading ? L10n.s("正在读取…", "Loading…") : L10n.s("还没有步骤", "No Steps Yet"), palette: palette
                        )
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: model.position, initial: true) { proxy.scrollTo(model.position, anchor: .bottom) }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(of step: String) -> Color {
        if step.contains("▶") { return palette.borderFocusSidebar.swiftUIColor }
        if step.contains("✗") { return palette.readable(palette.stateDanger).swiftUIColor }
        return palette.textPrimary.swiftUIColor
    }
}
