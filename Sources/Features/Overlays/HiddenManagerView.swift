import Foundation
import Observation
import SwiftUI

public struct HiddenQuickAddContext: Sendable, Equatable {
    public let paneKey: String?
    public let hostSession: String?
    public let hostID: String?
    public let provider: AgentProvider?

    public init(
        paneKey: String? = nil,
        hostSession: String? = nil,
        hostID: String? = nil,
        provider: AgentProvider? = nil
    ) {
        self.paneKey = paneKey
        self.hostSession = hostSession
        self.hostID = hostID
        self.provider = provider
    }

    public static func from(row: SidebarRow?) -> HiddenQuickAddContext {
        guard let row else { return HiddenQuickAddContext() }
        switch row {
        case let .pinnedItem(p),
             let .activeItem(p),
             let .treeItem(p, _, _),
             let .statusItem(p):
            return HiddenQuickAddContext(
                paneKey: p.item.key,
                hostSession: "\(p.item.pane.hostID):\(p.item.pane.session)",
                hostID: p.item.pane.hostID,
                provider: p.item.provider
            )
        case let .session(session):
            return HiddenQuickAddContext(
                paneKey: nil,
                hostSession: "\(session.hostID):\(session.name)",
                hostID: session.hostID,
                provider: nil
            )
        case let .host(host):
            return HiddenQuickAddContext(
                paneKey: nil,
                hostSession: nil,
                hostID: host.id,
                provider: nil
            )
        }
    }

    public func value(for kind: HiddenRuleKind) -> String? {
        switch kind {
        case .pane: paneKey
        case .session: hostSession
        case .host: hostID
        case .provider: provider?.rawValue
        }
    }
}

@MainActor
@Observable
public final class HiddenManagerModel {
    public private(set) var rules: [HiddenRule] = []
    public var selectedIndex: Int = 0
    public var quickAddContext: HiddenQuickAddContext

    public init(store: HiddenStore, quickAddContext: HiddenQuickAddContext = HiddenQuickAddContext()) {
        self.quickAddContext = quickAddContext
        sync(from: store)
    }

    public func sync(from store: HiddenStore) {
        rules = store.listRules()
        if rules.isEmpty {
            selectedIndex = 0
        } else if selectedIndex >= rules.count {
            selectedIndex = rules.count - 1
        }
    }

    public func moveDown() {
        guard !rules.isEmpty else { return }
        selectedIndex = min(selectedIndex + 1, rules.count - 1)
    }

    public func moveUp() {
        guard !rules.isEmpty else { return }
        selectedIndex = max(selectedIndex - 1, 0)
    }

    @discardableResult
    public func deleteSelected(in appState: AppState, persist: Bool = true) -> Bool {
        guard selectedIndex >= 0, selectedIndex < rules.count else { return false }
        let rule = rules[selectedIndex]
        let removed = (try? appState.removeHiddenRule(rule, persist: persist)) ?? false
        sync(from: appState.hiddenStore)
        return removed
    }

    @discardableResult
    public func delete(rule: HiddenRule, in appState: AppState, persist: Bool = true) -> Bool {
        let removed = (try? appState.removeHiddenRule(rule, persist: persist)) ?? false
        sync(from: appState.hiddenStore)
        return removed
    }

    @discardableResult
    public func quickAdd(_ kind: HiddenRuleKind, in appState: AppState, persist: Bool = true) -> Bool {
        guard let value = quickAddContext.value(for: kind), !value.isEmpty else { return false }
        let added = appState.hiddenStore.addRule(kind, value: value)
        if added && persist {
            try? appState.hiddenStore.save()
        }
        sync(from: appState.hiddenStore)
        if let idx = rules.firstIndex(of: HiddenRule(kind: kind, value: value)) {
            selectedIndex = idx
        }
        return added
    }

    public func clearAll(in appState: AppState, persist: Bool = true) {
        try? appState.clearAllHiddenRules(persist: persist)
        sync(from: appState.hiddenStore)
    }
}

public struct HiddenManagerView: View {
    @Bindable public var model: HiddenManagerModel
    public let palette: NekoxThemePalette
    public let onQuickAdd: (HiddenRuleKind) -> Void
    public let onDeleteRule: (HiddenRule) -> Void
    public let onClearAll: () -> Void
    public let onDismiss: () -> Void

    public init(
        model: HiddenManagerModel,
        palette: NekoxThemePalette,
        onQuickAdd: @escaping (HiddenRuleKind) -> Void,
        onDeleteRule: @escaping (HiddenRule) -> Void,
        onClearAll: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onQuickAdd = onQuickAdd
        self.onDeleteRule = onDeleteRule
        self.onClearAll = onClearAll
        self.onDismiss = onDismiss
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette) {
                VStack(spacing: 0) {
                    header
                    OverlayDivider(palette: palette)
                    quickAddStrip
                    OverlayDivider(palette: palette)
                    rulesList
                    footer
                }
            }
            .frame(maxWidth: 500)
            .padding(.horizontal, 24)
        }
    }

    private var header: some View {
        HStack {
            Text(L10n.s("隐藏规则", "Hidden Rules"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            if !model.rules.isEmpty {
                OverlayBadge("\(model.rules.count)", palette: palette)
            }

            Spacer()

            Button(action: onClearAll) {
                HStack(spacing: 4) {
                    OverlayKeycap("C", palette: palette, tint: palette.readable(palette.stateDanger).swiftUIColor)
                    Text(L10n.s("清空", "Clear"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
                }
            }
            .buttonStyle(.plain)
            .disabled(model.rules.isEmpty)
            .opacity(model.rules.isEmpty ? 0 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var quickAddStrip: some View {
        HStack(spacing: 6) {
            Text(L10n.s("隐藏当前的", "Hide This"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .fixedSize()

            quickAddChip(key: "1", kind: .pane)
            quickAddChip(key: "2", kind: .session)
            quickAddChip(key: "3", kind: .host)
            quickAddChip(key: "4", kind: .provider)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.bgHeader.swiftUIColor.opacity(0.45))
    }

    private func quickAddChip(key: String, kind: HiddenRuleKind) -> some View {
        let enabled = model.quickAddContext.value(for: kind) != nil
        return Button {
            onQuickAdd(kind)
        } label: {
            HStack(spacing: 4) {
                OverlayKeycap(key, palette: palette)
                Text(title(of: kind))
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(enabled ? palette.textPrimary.swiftUIColor : palette.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.bgElevated.swiftUIColor.opacity(enabled ? 0.85 : 0.35))
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.45)
    }

    private var rulesList: some View {
        ScrollViewReader { proxy in
            OverlayListHeight(limit: 280) {
                ScrollView(.vertical, showsIndicators: true) {
                    if model.rules.isEmpty {
                        OverlayEmptyText(L10n.s("没有隐藏规则", "No Hidden Rules"), palette: palette)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(Array(model.rules.enumerated()), id: \.element) { index, rule in
                                let isSelected = index == model.selectedIndex
                                HStack(spacing: 8) {
                                    Text(title(of: rule.kind))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                                        .frame(width: 64, alignment: .leading)

                                    Text(rule.value)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                                        .lineLimit(1)
                                        .truncationMode(.middle)

                                    Spacer(minLength: 4)

                                    Button {
                                        onDeleteRule(rule)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                                            .padding(4)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.s("删除", "Delete"))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .overlayRow(isSelected: isSelected, palette: palette)
                                .onTapGesture {
                                    model.selectedIndex = index
                                }
                                .id(index)
                            }
                        }
                        .padding(10)
                    }
                }
            }
            .onChange(of: model.selectedIndex) {
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(model.selectedIndex)
                }
            }
        }
    }

    private func title(of kind: HiddenRuleKind) -> String {
        switch kind {
        case .pane: "Pane"
        case .session: "Session"
        case .host: L10n.s("主机", "Host")
        case .provider: L10n.s("类型", "Kind")
        }
    }

    private var footer: some View {
        OverlayFooter(hints: (model.rules.isEmpty ? [] : [
            .init("j/k", L10n.s("移动", "Move")),
            .init("d/↵", L10n.s("删除", "Delete")),
        ]) + [.init("1–4", L10n.s("添加", "Add"))], palette: palette)
    }
}
