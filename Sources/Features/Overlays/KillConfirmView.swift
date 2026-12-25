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

    public init(item: AgentItem, host: HostConfig) {
        self.item = item
        self.host = host
    }

    private var location: String {
        if item.isWorker { return item.pane.paneID }
        return "\(item.pane.session):\(item.pane.windowIndex).\(item.pane.paneIndex) \(item.pane.paneID)"
    }

    public var targetSubtitle: String {
        let hostLabel = item.pane.hostLabel.isEmpty ? host.effectiveLabel : item.pane.hostLabel
        return "\(hostLabel) · \(location) (\(item.provider.rawValue))"
    }

    public var targetLocation: String {
        let hostLabel = item.pane.hostLabel.isEmpty ? host.effectiveLabel : item.pane.hostLabel
        return "\(hostLabel) · \(location)"
    }

    public var confirmButtonTitle: String {
        let count = preview?.totalCount ?? 0
        if count > 0 {
            return L10n.s("关闭 (\(count) 进程)", "Kill (\(count))")
        }
        return L10n.s("确认关闭", "Close Pane")
    }
}

public struct KillConfirmView: View {
    private enum HoverTarget {
        case cancel
        case confirm
    }

    @Bindable public var model: KillConfirmModel
    public let palette: NekoxThemePalette
    public let onConfirm: () -> Void
    public let onCancel: () -> Void

    @State private var hoveredButton: HoverTarget?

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
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onCancel) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider()
                        .opacity(palette.isDark ? 0.25 : 0.45)
                    bodySection
                    Divider()
                        .opacity(palette.isDark ? 0.22 : 0.40)
                    footer
                }
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.top, 84)
        }
    }

    private var header: some View {
        let titleName = model.item.displayName.isEmpty ? model.item.pane.windowName : model.item.displayName
        let isAxon = model.item.isAxonBacked
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                    .frame(width: 28, height: 28)
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.stateDanger.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    ProviderIconView(kind: SidebarIconKind.resolve(for: model.item), palette: palette)
                        .frame(width: 14, height: 14)
                    Text(L10n.s("关闭「\(titleName)」", "Close “\(titleName)”"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 5) {
                    Text(model.targetLocation)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(isAxon ? "AXON" : "tmux")
                        .font(.system(size: 8.5, weight: isAxon ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(
                            isAxon
                                ? palette.borderFocusSidebar.swiftUIColor
                                : palette.textMuted.swiftUIColor
                        )
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isAxon
                                        ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.12)
                                        : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                                )
                        )
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            consequenceRow
            processTreeSection
            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                errorBanner(errorMessage)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var consequenceRow: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.stateDanger.swiftUIColor.opacity(0.85))
                .padding(.top, 1.5)
            Text(
                model.item.isAxonBacked
                    ? L10n.s("将终止该 Axon pane 及其进程树，未保存的终端状态会丢失。", "Terminates this Axon pane and its process tree. Unsaved terminal state will be lost.")
                    : L10n.s("将关闭该 tmux pane 并终止其子进程，未保存的终端状态会丢失。", "Closes this tmux pane and terminates its child processes. Unsaved terminal state will be lost.")
            )
            .font(.system(size: 12))
            .foregroundStyle(palette.textSecondary.swiftUIColor)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var processTreeSection: some View {
        let count = model.preview?.totalCount ?? 0
        let rawTTY = model.preview?.tty.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let shortTTY = rawTTY.hasPrefix("/dev/") ? String(rawTTY.dropFirst(5)) : rawTTY

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.s("进程树", "Process Tree"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)

                if !model.isLoadingPreview {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(count > 0 ? palette.stateDanger.swiftUIColor : palette.textMuted.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    count > 0
                                        ? palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12)
                                        : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                                )
                        )
                }

                Spacer(minLength: 8)

                if !shortTTY.isEmpty {
                    Text(shortTTY)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .lineLimit(1)
                }
            }

            processTreeBox
        }
    }

    private var processTreeBox: some View {
        Group {
            if model.isLoadingPreview {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.s("正在读取进程树…", "Inspecting process tree…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            } else if let preview = model.preview, !preview.entries.isEmpty {
                ScrollView(.vertical, showsIndicators: preview.entries.count > 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(preview.entries) { entry in
                            processRow(entry)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                .frame(maxHeight: 168)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                    Text(L10n.s("未检测到活动子进程", "No active child processes detected"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(palette.isDark ? 0.065 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(palette.isDark ? 0.10 : 0.07), lineWidth: 0.5)
        )
    }

    private func processRow(_ entry: ProcessTreeEntry) -> some View {
        let isRoot = entry.depth == 0
        return HStack(spacing: 6) {
            if entry.depth > 0 {
                Text("└")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.55))
                    .padding(.leading, CGFloat(min(entry.depth - 1, 5)) * 12)
            }

            Circle()
                .fill(
                    entry.isOrphan
                        ? palette.stateWaiting.swiftUIColor
                        : (isRoot ? palette.stateDanger.swiftUIColor : palette.textMuted.swiftUIColor.opacity(0.55))
                )
                .frame(width: isRoot ? 6 : 4.5, height: isRoot ? 6 : 4.5)

            Text(entry.displayCommand)
                .font(.system(size: 11, weight: isRoot ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isRoot ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            if entry.isOrphan {
                Text("orphan")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.stateWaiting.swiftUIColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.stateWaiting.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12))
                    )
                    .fixedSize()
            }

            Text("\(entry.pid)")
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isRoot ? palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.10 : 0.055) : Color.clear)
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(palette.stateDanger.swiftUIColor)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(palette.stateDanger.swiftUIColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.stateDanger.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.stateDanger.swiftUIColor.opacity(0.30), lineWidth: 0.5)
        )
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    OverlayKeycap("↵", palette: palette, tint: palette.stateDanger.swiftUIColor)
                    Text(L10n.s("确认", "Confirm"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                HStack(spacing: 4) {
                    OverlayKeycap("Esc", palette: palette)
                    Text(L10n.s("取消", "Cancel"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
            }
            .fixedSize()

            Spacer(minLength: 8)

            Button(action: onCancel) {
                Text(L10n.s("取消", "Cancel"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                Color.primary.opacity(
                                    hoveredButton == .cancel
                                        ? (palette.isDark ? 0.16 : 0.10)
                                        : (palette.isDark ? 0.10 : 0.06)
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(palette.isDark ? 0.14 : 0.10), lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .disabled(model.isExecuting)
            .onHover { hovering in
                hoveredButton = hovering ? .cancel : (hoveredButton == .cancel ? nil : hoveredButton)
            }

            Button(action: onConfirm) {
                HStack(spacing: 5) {
                    if model.isExecuting {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(model.isExecuting ? L10n.s("正在关闭…", "Closing…") : model.confirmButtonTitle)
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(palette.stateDanger.relativeLuminance > 0.30 ? Color.black : Color.white)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.stateDanger.swiftUIColor.opacity(hoveredButton == .confirm ? 0.88 : 1.0))
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isExecuting)
            .onHover { hovering in
                hoveredButton = hovering ? .confirm : (hoveredButton == .confirm ? nil : hoveredButton)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.bgHeader.swiftUIColor.opacity(palette.isDark ? 0.35 : 0.45))
    }
}
