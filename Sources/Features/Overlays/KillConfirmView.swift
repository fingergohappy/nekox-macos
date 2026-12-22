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
        if trimmed.count > 44 {
            return String(trimmed.prefix(43)) + "…"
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

    public init(item: AgentItem, host: HostConfig) {
        self.item = item
        self.host = host
    }

    public var targetSubtitle: String {
        let hostLabel = item.pane.hostLabel.isEmpty ? host.effectiveLabel : item.pane.hostLabel
        return "\(hostLabel) · \(item.pane.session):\(item.pane.windowIndex).\(item.pane.paneIndex) \(item.pane.paneID) (\(item.provider.rawValue))"
    }

    public var confirmButtonTitle: String {
        let count = preview?.totalCount ?? 0
        if count > 0 {
            return "确认清理 \(count) 进程"
        }
        return "确认清理进程树"
    }
}

public struct KillConfirmView: View {
    @Bindable public var model: KillConfirmModel
    public let palette: NekoxThemePalette
    public let onConfirm: () -> Void
    public let onCancel: () -> Void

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
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onCancel) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    processTreeBox
                    captionLine
                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.stateDanger.swiftUIColor)
                            .lineLimit(2)
                    }
                    actionButtons
                }
                .padding(18)
            }
            .frame(maxWidth: 380)
            .padding(.horizontal, 24)
        }
    }

    private var header: some View {
        let titleName = model.item.displayName.isEmpty ? model.item.pane.windowName : model.item.displayName
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                    .frame(width: 36, height: 36)
                Image(systemName: "trash.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.stateDanger.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.s("关闭「\(titleName)」？", "Close “\(titleName)”?"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(model.targetSubtitle)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.08 : 0.055))
                    )
            }
            Spacer(minLength: 0)
        }
    }

    private var processTreeBox: some View {
        Group {
            if model.isLoadingPreview {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.s("正在读取进程列表…", "Loading process tree…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
            } else if let preview = model.preview, !preview.entries.isEmpty {
                ScrollView(.vertical, showsIndicators: preview.entries.count > 5) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(preview.entries) { entry in
                            processRow(entry)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 120)
            } else {
                Text(L10n.s("无活动子进程", "No active child processes"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(palette.isDark ? 0.07 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(palette.isDark ? 0.08 : 0.06), lineWidth: 0.5)
        )
    }

    private func processRow(_ entry: ProcessTreeEntry) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(
                    entry.isOrphan
                        ? palette.stateWaiting.swiftUIColor
                        : (entry.depth == 0 ? palette.stateDanger.swiftUIColor : palette.textMuted.swiftUIColor.opacity(0.6))
                )
                .frame(width: 5, height: 5)
                .padding(.leading, CGFloat(min(entry.depth, 5)) * 12)

            Text(entry.displayCommand)
                .font(.system(size: 11, weight: entry.depth == 0 ? .medium : .regular, design: .monospaced))
                .foregroundStyle(entry.depth == 0 ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            if entry.isOrphan {
                Text("orphan")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
            }

            Text("\(entry.pid)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .fixedSize()
        }
    }

    private var captionLine: some View {
        Text(L10n.s("将关闭该 tmux pane 并终止其子进程", "This closes the tmux pane and terminates its child processes."))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textSecondary.swiftUIColor)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Text(L10n.s("Esc 取消 · ↵ 确认", "Esc Cancel · ↵ Confirm"))
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)

            Spacer(minLength: 0)

            Button(action: onCancel) {
                Text(L10n.s("取消", "Cancel"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.11 : 0.065))
                    )
            }
            .buttonStyle(.plain)
            .disabled(model.isExecuting)

            Button(action: onConfirm) {
                HStack(spacing: 5) {
                    if model.isExecuting {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(model.isExecuting ? L10n.s("正在关闭…", "Closing…") : model.confirmButtonTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(palette.stateDanger.relativeLuminance > 0.30 ? Color.black : Color.white)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.stateDanger.swiftUIColor)
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isExecuting)
        }
    }
}
