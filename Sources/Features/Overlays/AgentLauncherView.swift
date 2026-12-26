import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
public final class AgentLauncherModel {
    public enum Templates: Equatable {
        /// Without Axon there are none.
        case unavailable
        case loading
        case loaded([AgentTemplate])
        case failed(String)
    }

    public enum Entry: Identifiable, Equatable {
        case template(AgentTemplate)
        case preset(AgentPreset)

        public var id: String {
            switch self {
            case let .template(template): "template-\(template.id)"
            case let .preset(preset): "preset-\(preset.id)"
            }
        }
    }

    public let host: HostConfig
    public let sessionName: String
    public let isAxon: Bool
    public var cwd: String
    public let presets: [AgentPreset]
    public var selectedIndex: Int = 0
    public var isSubmitting: Bool = false
    public var errorMessage: String?
    /// The host in Axon, for the templates. On a host with both, the first session can still be one of tmux.
    public let axonHostID: String?
    /// The cursor is on a window or session, not only on a host.
    public let hasPlace: Bool
    public let isOnline: Bool
    /// The session in Axon, once known.
    public var sessionID: String?
    public private(set) var templates: Templates
    /// The template that another `d` deletes.
    public var deletingID: String?
    private var hasMoved = false
    /// Where the mouse was when the list came up or last chose a row.
    private var restingMouse = NSEvent.mouseLocation

    public init(
        host: HostConfig,
        sessionName: String,
        cwd: String = "~",
        isAxon: Bool = false,
        axonHostID: String? = nil,
        hasPlace: Bool = true,
        isOnline: Bool = true,
        userPresets: [AgentPreset] = []
    ) {
        self.host = host
        self.sessionName = sessionName.isEmpty ? "agents" : sessionName
        self.isAxon = isAxon
        self.cwd = cwd.isEmpty ? "~" : cwd
        self.axonHostID = axonHostID
        self.hasPlace = hasPlace
        self.isOnline = isOnline
        templates = axonHostID != nil && isOnline ? .loading : .unavailable

        var merged: [AgentPreset] = []
        var userCommands = Set<String>()
        for preset in userPresets {
            let cmd = preset.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { continue }
            userCommands.insert(cmd)
            merged.append(preset)
        }

        let builtIns: [AgentPreset] = [
            AgentPreset(id: "builtin-claude", name: "Claude", command: "claude"),
            AgentPreset(id: "builtin-codex", name: "Codex", command: "codex"),
            AgentPreset(id: "builtin-agy", name: "Agy", command: "agy"),
        ]
        for builtin in builtIns where !userCommands.contains(builtin.command) {
            merged.append(builtin)
        }
        merged.append(AgentPreset(id: "builtin-shell", name: "Shell", command: ""))
        self.presets = merged
    }

    /// Templates first. The number keys count through both.
    public var entries: [Entry] {
        guard case let .loaded(templates) = templates else { return presets.map(Entry.preset) }
        return templates.map(Entry.template) + presets.map(Entry.preset)
    }

    /// Where the cursor is, for a template that always opens there.
    public var here: AgentTemplatePlace? {
        guard hasPlace, let sessionID else { return nil }
        return AgentTemplatePlace(sessionId: sessionID, sessionName: sessionName, cwd: cwd)
    }

    public func isEnabled(_ entry: Entry) -> Bool {
        guard isOnline else { return false }
        if case let .template(template) = entry { return template.place != nil || hasPlace }
        return true
    }

    /// Keeps the selection, or takes the first entry if the user has not moved yet.
    public func setTemplates(_ new: Templates) {
        let selected = entries.indices.contains(selectedIndex) ? entries[selectedIndex].id : nil
        templates = new
        let entries = entries
        if hasMoved, let index = entries.firstIndex(where: { $0.id == selected }) {
            selectedIndex = index
        } else if hasMoved {
            selectedIndex = min(selectedIndex, max(entries.count - 1, 0))
        } else {
            selectedIndex = entries.firstIndex(where: isEnabled) ?? 0
        }
        if case let .loaded(templates) = new, !templates.contains(where: { $0.id == deletingID }) {
            deletingID = nil
        }
    }

    public func select(_ index: Int) {
        hasMoved = true
        guard index != selectedIndex else { return }
        selectedIndex = index
        deletingID = nil
    }

    /// Only a mouse that moves chooses. The list can also come up, or scroll, under one that rests.
    public func hover(_ index: Int, mouse: CGPoint) {
        guard mouse != restingMouse else { return }
        restingMouse = mouse
        select(index)
    }

    public func restMouse(at mouse: CGPoint = NSEvent.mouseLocation) {
        restingMouse = mouse
    }

    public func select(templateID: String) {
        if let index = entries.firstIndex(where: { $0.id == "template-\(templateID)" }) { select(index) }
    }

    public func moveUp() {
        guard !entries.isEmpty else { return }
        select(max(0, selectedIndex - 1))
    }

    public func moveDown() {
        guard !entries.isEmpty else { return }
        select(min(entries.count - 1, selectedIndex + 1))
    }

    /// The entry that a key starts. None while the templates load: their numbers are not known yet.
    public func entry(at index: Int) -> Entry? {
        guard templates != .loading, entries.indices.contains(index), isEnabled(entries[index]) else { return nil }
        return entries[index]
    }

    public var selectedTemplate: AgentTemplate? {
        guard entries.indices.contains(selectedIndex), case let .template(template) = entries[selectedIndex] else {
            return nil
        }
        return template
    }

    /// Without templates, there is nothing to add one to.
    public var canEditTemplates: Bool {
        if case .loaded = templates { return true }
        return false
    }

    public static func iconKind(for command: String) -> SidebarIconKind {
        let first = command
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first
            .map { String($0).lowercased() } ?? ""
        if first.hasPrefix("cl") || first.contains("claude") {
            return .claude
        }
        if first.hasPrefix("codex") || first.hasPrefix("cx") {
            return .codex
        }
        if first.hasPrefix("agy") {
            return .agy
        }
        if first == "pi" || first.hasPrefix("pi-") {
            return .pi
        }
        return .shell
    }
}

public struct AgentLauncherView: View {
    @Bindable public var model: AgentLauncherModel
    public let palette: NekoxThemePalette
    public let onLaunch: (AgentLauncherModel.Entry) -> Void
    public let onNewTemplate: () -> Void
    public let onEditTemplate: (AgentTemplate) -> Void
    public let onDeleteTemplate: (AgentTemplate) -> Void
    public let onOpenPresetSettings: () -> Void
    public let onDismiss: () -> Void

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .top, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Divider()
                        .opacity(palette.isDark ? 0.25 : 0.45)

                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: model.entries.count > 10) {
                            VStack(alignment: .leading, spacing: 3) { rows }
                                .padding(8)
                        }
                        .frame(maxHeight: 420)
                        .fixedSize(horizontal: false, vertical: true)
                        .onChange(of: model.selectedIndex) {
                            if model.entries.indices.contains(model.selectedIndex) {
                                proxy.scrollTo(model.entries[model.selectedIndex].id)
                            }
                        }
                    }

                    if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.stateDanger.swiftUIColor)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 8)
                    }

                    Divider()
                        .opacity(palette.isDark ? 0.22 : 0.4)
                    footer
                }
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 24)
            .padding(.top, 78)
        }
    }

    @ViewBuilder private var rows: some View {
        let host = model.host.effectiveLabel
        let entries = Array(model.entries.enumerated())
        if !model.isOnline {
            note(L10n.s("\(host) 离线，现在不能启动", "\(host) is offline, nothing can start"))
        } else if model.templates != .unavailable {
            sectionTitle(L10n.s("\(host) 的模板", "Templates on \(host)"))
            switch model.templates {
            case .loading: note(L10n.s("正在读取…", "Loading…"))
            case let .failed(message): note(message)
            case .loaded([]): note(L10n.s("还没有模板，按 n 新建", "None yet, press n for a new one"))
            case .loaded, .unavailable: EmptyView()
            }
        }
        ForEach(entries, id: \.element.id) { index, entry in
            if case .preset = entry, index == entries.count - model.presets.count, model.axonHostID != nil {
                sectionTitle(L10n.s("直接打开", "Open Directly"))
            }
            row(index: index, entry: entry)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(palette.textMuted.swiftUIColor)
            .padding(.horizontal, 10)
            .padding(.top, 5)
            .padding(.bottom, 1)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textSecondary.swiftUIColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13))
                    .frame(width: 28, height: 28)
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L10n.s("在 \(model.host.effectiveLabel) 新开窗口", "New Window on \(model.host.effectiveLabel)"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                HStack(spacing: 5) {
                    Text("\(model.sessionName) · \(AgentTemplatePlace.abbreviated(model.cwd))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !model.isAxon {
                        Text("tmux")
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(palette.isDark ? 0.08 : 0.05))
                            )
                    }
                }
            }

            Spacer(minLength: 8)

            if model.canEditTemplates {
                headerButton(L10n.s("新建模板", "New Template"), action: onNewTemplate)
            } else if !model.isAxon {
                headerButton(L10n.s("管理预设", "Manage"), action: onOpenPresetSettings)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func headerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.10))
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func row(index: Int, entry: AgentLauncherModel.Entry) -> some View {
        let button = rowButton(index: index, entry: entry)
        if case let .template(template) = entry {
            button.contextMenu {
                Button(L10n.s("编辑…", "Edit…")) { onEditTemplate(template) }
                Button(L10n.s("删除", "Delete"), role: .destructive) { onDeleteTemplate(template) }
            }
        } else {
            button
        }
    }

    private func rowButton(index: Int, entry: AgentLauncherModel.Entry) -> some View {
        let isSelected = index == model.selectedIndex
        let isEnabled = model.isEnabled(entry)
        let (name, command): (String, String) = switch entry {
        case let .template(template): (template.name, template.command)
        case let .preset(preset): (preset.name, preset.command)
        }
        return Button {
            model.select(index)
            onLaunch(entry)
        } label: {
            HStack(spacing: 10) {
                if index < 9 {
                    Text(model.templates == .loading ? "·" : "\(index + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? palette.borderFocusSidebar.swiftUIColor : palette.textMuted.swiftUIColor)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.06))
                        )
                }

                ProviderIconView(kind: AgentLauncherModel.iconKind(for: command), palette: palette)
                    .frame(width: 16, height: 16)

                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .lineLimit(1)
                    .layoutPriority(1)

                Text(command.isEmpty ? L10n.s("默认 shell", "default shell") : command)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.055))
                    )
                    .lineLimit(1)

                Spacer(minLength: 4)

                trailing(entry, isEnabled: isEnabled)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.26 : 0.14)
                            : Color.clear
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.isSubmitting || !isEnabled)
        .onContinuousHover { phase in
            if case .active = phase { model.hover(index, mouse: NSEvent.mouseLocation) }
        }
    }

    @ViewBuilder private func trailing(_ entry: AgentLauncherModel.Entry, isEnabled: Bool) -> some View {
        switch entry {
        case let .template(template) where template.id == model.deletingID:
            Text(L10n.s("再按 d 删除", "Press d again to delete"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.stateDanger.swiftUIColor)
        case let .template(template):
            if let place = template.place {
                HStack(spacing: 4) {
                    Image(systemName: "pin")
                        .font(.system(size: 9))
                    Text(place.shortLabel)
                        .font(.system(size: 10, design: .monospaced))
                        .truncationMode(.middle)
                }
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .help(place.label)
            } else if !isEnabled, model.isOnline {
                Text(L10n.s("先选一个窗口", "Choose a window first"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
            }
        case let .preset(preset):
            if !preset.cwd.isEmpty {
                Text(preset.cwd)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            hint("1–9", L10n.s("启动", "Start"))
            if model.canEditTemplates {
                hint("n", L10n.s("新建", "New"))
                hint("e", L10n.s("编辑", "Edit"))
                hint("d", L10n.s("删除", "Delete"))
            } else {
                hint("j/k", L10n.s("选择", "Select"))
                hint("↵", L10n.s("启动", "Start"))
            }
            hint("Esc", L10n.s("取消", "Cancel"))
            Spacer()
            if model.isSubmitting {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            OverlayKeycap(key, palette: palette)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textMuted.swiftUIColor)
        }
    }
}
