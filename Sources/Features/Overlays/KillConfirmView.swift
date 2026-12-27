import Foundation
import Observation
import SwiftUI

public struct ProcessTreeEntry: Identifiable, Sendable, Equatable {
    public var id: Int { pid }
    public let pid: Int
    public let depth: Int
    public let comm: String
    public let args: String
    public let tty: String
    public let isOrphan: Bool

    public init(
        pid: Int,
        depth: Int,
        comm: String,
        args: String,
        tty: String,
        isOrphan: Bool = false
    ) {
        self.pid = pid
        self.depth = depth
        self.comm = comm
        self.args = args
        self.tty = tty
        self.isOrphan = isOrphan
    }

    public var displayCommand: String {
        let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return comm }
        if trimmed.count > 72 {
            return String(trimmed.prefix(71)) + "…"
        }
        return trimmed
    }
}

public struct ProcessTreePreview: Sendable, Equatable {
    public let rootPID: Int
    public let tty: String
    public let entries: [ProcessTreeEntry]

    public var totalCount: Int {
        entries.count
    }

    public init(rootPID: Int, tty: String, entries: [ProcessTreeEntry]) {
        self.rootPID = rootPID
        self.tty = tty
        self.entries = entries
    }

    public static func build(
        panePID: Int,
        paneTTY: String,
        nodes: [ProcNode],
        fallbackCommand: String = ""
    ) -> ProcessTreePreview {
        let normalizedTTY = DiscoveryEngine.normalizeTTY(paneTTY)
        var byPID: [Int: ProcNode] = [:]
        var childrenByPPID: [Int: [ProcNode]] = [:]
        byPID.reserveCapacity(nodes.count)

        for node in nodes {
            byPID[node.pid] = node
            childrenByPPID[node.ppid, default: []].append(node)
        }
        for key in childrenByPPID.keys {
            childrenByPPID[key]?.sort { $0.pid < $1.pid }
        }

        var entries: [ProcessTreeEntry] = []
        var visited = Set<Int>()
        let maxEntries = 32
        let maxDepth = 12

        func walk(pid: Int, depth: Int) {
            guard entries.count < maxEntries, depth <= maxDepth else { return }
            guard !visited.contains(pid), let node = byPID[pid] else { return }
            visited.insert(pid)
            entries.append(ProcessTreeEntry(
                pid: node.pid,
                depth: depth,
                comm: node.comm,
                args: node.args,
                tty: node.tty,
                isOrphan: false
            ))
            for child in childrenByPPID[pid] ?? [] {
                walk(pid: child.pid, depth: depth + 1)
            }
        }

        if panePID > 1 && byPID[panePID] != nil {
            walk(pid: panePID, depth: 0)
        }

        // Same-TTY orphan candidates not reachable from panePID.
        if !normalizedTTY.isEmpty {
            let orphans = nodes
                .filter { node in
                    node.pid > 1
                        && !visited.contains(node.pid)
                        && DiscoveryEngine.normalizeTTY(node.tty) == normalizedTTY
                }
                .sorted { $0.pid < $1.pid }
            for orphan in orphans where entries.count < maxEntries {
                visited.insert(orphan.pid)
                entries.append(ProcessTreeEntry(
                    pid: orphan.pid,
                    depth: entries.isEmpty ? 0 : 1,
                    comm: orphan.comm,
                    args: orphan.args,
                    tty: orphan.tty,
                    isOrphan: true
                ))
            }
        }

        if entries.isEmpty && panePID > 0 {
            let cmd = fallbackCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            entries.append(ProcessTreeEntry(
                pid: panePID,
                depth: 0,
                comm: cmd.isEmpty ? "pane" : cmd,
                args: cmd,
                tty: paneTTY,
                isOrphan: false
            ))
        }

        return ProcessTreePreview(rootPID: panePID, tty: paneTTY, entries: entries)
    }
}

@MainActor
@Observable
public final class KillConfirmModel {
    public let item: AgentItem
    public let host: HostConfig
    public var isLoadingPreview: Bool = true
    public var preview: ProcessTreePreview?
    public var isExecuting: Bool = false
    public var errorMessage: String?
    public private(set) var showsProcesses = false

    public init(item: AgentItem, host: HostConfig) {
        self.item = item
        self.host = host
    }

    public var name: String { item.displayName.isEmpty ? item.pane.windowName : item.displayName }

    /// A headless worker is in no session.
    public var place: String {
        let hostLabel = item.pane.hostLabel.isEmpty ? host.effectiveLabel : item.pane.hostLabel
        return ([hostLabel] + (item.isWorker ? [] : [item.pane.session])).filter { !$0.isEmpty }.joined(separator: " / ")
    }

    public var stateTitle: String? {
        guard item.provider.isAgent else { return nil }
        return switch item.state {
        case .waiting: L10n.s("待处理", "Waiting")
        case .running: L10n.s("工作中", "Working")
        case .done: L10n.s("未读", "Unread")
        case .idle: L10n.s("空闲", "Idle")
        }
    }

    public func toggleProcesses() {
        guard preview?.entries.isEmpty == false else { return }
        showsProcesses.toggle()
    }
}

extension NekoxThemePalette {
    /// The text on a button in the danger colour: the end of the theme that can be read there.
    var textOnDanger: ThemeColorHex {
        bgTerminal.contrastRatio(against: stateDanger) > textPrimary.contrastRatio(against: stateDanger) ? bgTerminal : textPrimary
    }
}

public struct KillConfirmView: View {
    private enum HoverTarget {
        case processes
        case cancel
        case confirm
    }

    public let model: KillConfirmModel
    public let palette: NekoxThemePalette
    public let onConfirm: () -> Void
    public let onCancel: () -> Void

    @State private var hovered: HoverTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        model: KillConfirmModel,
        palette: NekoxThemePalette,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, onDismiss: onCancel) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(spacing: 0) {
                    ProviderIconView(kind: SidebarIconKind.resolve(for: model.item), palette: palette)
                        .frame(width: 26, height: 26)
                    Text(L10n.s("关闭「\(model.name)」？", "Close “\(model.name)”?"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 9)
                    status
                        .padding(.top, 5)
                    processes
                        .padding(.top, 12)
                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        errorBanner(errorMessage)
                            .padding(.top, 10)
                    }
                    buttons
                        .padding(.top, 16)
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 16)
            }
            .frame(maxWidth: 320)
            .padding(24)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.showsProcesses)
        }
    }

    private var status: some View {
        HStack(spacing: 5) {
            if let title = model.stateTitle {
                Circle()
                    .fill(stateColor)
                    .frame(width: 6, height: 6)
                Text(title)
                    .fixedSize()
                Text("·")
            }
            Text(model.place)
                .truncationMode(.middle)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(palette.textSecondary.swiftUIColor)
        .lineLimit(1)
    }

    private var stateColor: Color {
        switch model.item.state {
        case .waiting: palette.stateDanger.swiftUIColor
        case .running: palette.stateRunning.swiftUIColor
        case .done: palette.stateDone.swiftUIColor
        case .idle: palette.textMuted.swiftUIColor
        }
    }

    private var processes: some View {
        let entries = model.preview?.entries ?? []
        return VStack(spacing: 8) {
            Button(action: model.toggleProcesses) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(model.showsProcesses ? 90 : 0))
                    // The place is kept while they are being counted.
                    Text(model.isLoadingPreview ? "…" : L10n.s("\(entries.count) 个进程", entries.count == 1 ? "1 process" : "\(entries.count) processes"))
                        .font(.system(size: 11.5).monospacedDigit())
                }
                .foregroundStyle((hovered == .processes ? palette.textPrimary : palette.textSecondary).swiftUIColor)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(entries.isEmpty)
            .onHover { hover(.processes, $0) }

            if model.showsProcesses, !entries.isEmpty {
                ScrollView(.vertical) {
                    VStack(spacing: 5) {
                        ForEach(entries) { processRow($0) }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 168)
                .fixedSize(horizontal: false, vertical: entries.count <= 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.bgTerminal.swiftUIColor))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 0.5))
            }
        }
    }

    private func processRow(_ entry: ProcessTreeEntry) -> some View {
        HStack(spacing: 8) {
            Text(entry.displayCommand)
                .foregroundStyle((entry.isOrphan ? palette.stateWaiting : palette.textSecondary).swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, CGFloat(min(entry.depth, 5)) * 11)
            Spacer(minLength: 0)
            Text(String(entry.pid))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .fixedSize()
        }
        .font(.system(size: 10.5, design: .monospaced))
        .help(entry.args)
    }

    private func errorBanner(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 11.5))
            .foregroundStyle(palette.stateDanger.swiftUIColor)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var buttons: some View {
        HStack(spacing: 9) {
            button(
                L10n.s("取消", "Cancel"), key: "Esc", target: .cancel,
                text: palette.textPrimary, fill: hovered == .cancel ? palette.bgSelected : palette.bgElevated, border: palette.borderSubtle,
                action: onCancel
            )
            button(
                L10n.s("关闭", "Close"), key: "↵", target: .confirm, isBusy: model.isExecuting,
                text: palette.textOnDanger,
                fill: hovered == .confirm ? palette.stateDanger.blended(with: palette.textOnDanger, ratio: 0.12) : palette.stateDanger,
                border: palette.stateDanger,
                action: onConfirm
            )
        }
        .disabled(model.isExecuting)
    }

    private func button(
        _ title: String, key: String, target: HoverTarget, isBusy: Bool = false,
        text: ThemeColorHex, fill: ThemeColorHex, border: ThemeColorHex, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                if isBusy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(key)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .opacity(0.7)
                }
            }
            .foregroundStyle(text.swiftUIColor)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill.swiftUIColor))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border.swiftUIColor, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .onHover { hover(target, $0) }
    }

    private func hover(_ target: HoverTarget, _ isInside: Bool) {
        if isInside { hovered = target } else if hovered == target { hovered = nil }
    }
}
