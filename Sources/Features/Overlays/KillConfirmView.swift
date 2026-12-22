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
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    processTreeBox
                    explanationText
                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.stateDanger.swiftUIColor)
                            .lineLimit(2)
                    }
                    actionButtons
                }
                .padding(20)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 24)
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.11))
                    .frame(width: 32, height: 32)
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.stateDanger.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("关闭 Pane 并清理整个进程树？")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)

                Text(model.targetSubtitle)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
                    Text("正在读取目标 pane 实时进程树…")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            } else if let preview = model.preview, !preview.entries.isEmpty {
                ScrollView(.vertical, showsIndicators: preview.entries.count > 6) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(preview.entries) { entry in
                            processRow(entry, ttyFallback: preview.tty)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(maxHeight: 150)
            } else {
                Text("未检测到活动子进程，仍将执行 tmux kill-pane 回收该 pane。")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.bgTerminal.swiftUIColor.opacity(palette.isDark ? 0.72 : 0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
        )
    }

    private func processRow(_ entry: ProcessTreeEntry, ttyFallback: String) -> some View {
        HStack(spacing: 6) {
            if entry.depth == 0 && !entry.isOrphan {
                Circle()
                    .fill(palette.stateDanger.swiftUIColor)
                    .frame(width: 5.5, height: 5.5)
            } else {
                Text(String(repeating: "  ", count: max(0, entry.depth - 1)) + "└─")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }

            Text(entry.displayCommand)
                .font(.system(size: 11.2, weight: entry.depth == 0 ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(entry.depth == 0 ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            let meta: String = {
                if entry.isOrphan {
                    return "(pid \(entry.pid) · orphan guard)"
                }
                if entry.depth == 0 {
                    let tty = entry.tty.isEmpty ? ttyFallback : entry.tty
                    return tty.isEmpty ? "(pid \(entry.pid))" : "(pid \(entry.pid) · \(tty))"
                }
                return "(pid \(entry.pid))"
            }()
            Text(meta)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .fixedSize()
        }
    }

    private var explanationText: some View {
        (
            Text("区别于 ")
                .foregroundColor(palette.textSecondary.swiftUIColor)
            + Text("⌘W")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(palette.textPrimary.swiftUIColor)
            + Text("（仅关 Tab 不杀远端进程），")
                .foregroundColor(palette.textSecondary.swiftUIColor)
            + Text("K")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(palette.textPrimary.swiftUIColor)
            + Text(" 会快照 PID 与启动时间防复用，执行 ")
                .foregroundColor(palette.textSecondary.swiftUIColor)
            + Text("tmux kill-pane")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(palette.textPrimary.swiftUIColor)
            + Text(" 并对残留进程按 ")
                .foregroundColor(palette.textSecondary.swiftUIColor)
            + Text("SIGTERM → 600ms → SIGKILL")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.stateDanger.swiftUIColor)
            + Text(" 回收。")
                .foregroundColor(palette.textSecondary.swiftUIColor)
        )
        .font(.system(size: 11.2))
        .lineSpacing(3)
    }

    private var actionButtons: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)

            Button(action: onCancel) {
                HStack(spacing: 6) {
                    OverlayKeycap("Esc", palette: palette)
                    Text("取消")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isExecuting)

            Button(action: onConfirm) {
                HStack(spacing: 6) {
                    if model.isExecuting {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text("y / ↵")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.black.opacity(0.18))
                            )
                    }
                    Text(model.isExecuting ? "正在清理…" : model.confirmButtonTitle)
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 13)
                .frame(height: 30)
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
