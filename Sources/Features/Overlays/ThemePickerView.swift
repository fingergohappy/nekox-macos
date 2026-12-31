import Foundation
import GhosttyTerminal
import GhosttyTheme
import Observation
import SwiftUI

@MainActor
@Observable
public final class ThemePickerModel {
    public let presets: [NekoxThemePalette]
    public let communityThemes: [GhosttyThemeDefinition]
    public let originalSelection: ThemeSelection

    public enum Scope: Int, Sendable { case all, tab }

    /// The row above the presets, only for a tab.
    static let followsAllIndex = -1

    struct Tab {
        var id: UUID
        /// Only in a preview, where another one can come into the same tab.
        var window: String?
        var theme: ThemeSelection?
    }

    /// The tab in front, with its own theme if it has one. Nil without a tab.
    private(set) var tab: Tab?
    public private(set) var scope: Scope = .all
    private var hasMoved = false
    private let systemIsDark: Bool

    public var selectedPresetIndex: Int
    public var isSearching: Bool = false
    public var searchQuery: String = ""
    public private(set) var filteredCommunity: [GhosttyThemeDefinition]
    public var selectedCommunityIndex: Int = 0
    public var focusTrigger: Int = 0
    public var errorMessage: String?

    @ObservationIgnored
    public var onPreviewSelection: ((ThemeSelection) -> Void)?
    /// Nil: the tab looks like all others.
    @ObservationIgnored
    var onPreviewTab: ((ThemeSelection?) -> Void)?
    /// Takes back what was previewed.
    @ObservationIgnored
    var onRestore: (() -> Void)?

    public convenience init(
        originalSelection: ThemeSelection,
        systemIsDark: Bool = ThemeRegistry.detectSystemIsDark(),
        presets: [NekoxThemePalette] = ThemePresets.allPresets,
        communityThemes: [GhosttyThemeDefinition] = GhosttyThemeCatalog.allThemes
    ) {
        self.init(originalSelection: originalSelection, tab: nil, systemIsDark: systemIsDark, presets: presets, communityThemes: communityThemes)
    }

    init(
        originalSelection: ThemeSelection,
        tab: Tab?,
        systemIsDark: Bool = ThemeRegistry.detectSystemIsDark(),
        presets: [NekoxThemePalette] = ThemePresets.allPresets,
        communityThemes: [GhosttyThemeDefinition] = GhosttyThemeCatalog.allThemes
    ) {
        self.presets = presets
        self.communityThemes = communityThemes
        self.originalSelection = originalSelection
        self.tab = tab
        self.systemIsDark = systemIsDark
        self.filteredCommunity = communityThemes
        self.selectedPresetIndex = 0
        scope = tab?.theme == nil ? .all : .tab
        select(present)
        isSearching = isListed(present)
    }

    /// Whether the theme of the tab is only in the long list, so that this has to be open to show it.
    private func isListed(_ theme: ThemeSelection?) -> Bool {
        guard scope == .tab, case let .ghostty(name) = theme else { return false }
        return communityThemes.contains { $0.name == name }
    }

    /// What the scope has now. Nil: the tab follows all others.
    var present: ThemeSelection? { scope == .tab ? tab?.theme : originalSelection }

    var followsAll: Bool { scope == .tab && !isSearching && selectedPresetIndex == Self.followsAllIndex }

    var allTabsPalette: NekoxThemePalette { ThemeRegistry.palette(for: originalSelection, systemIsDark: systemIsDark) }

    private func select(_ selection: ThemeSelection?) {
        guard let selection else {
            selectedPresetIndex = Self.followsAllIndex
            return
        }
        let index: Int = {
            switch selection {
            case let .preset(id):
                return presets.firstIndex { $0.id == id } ?? 0
            case .auto:
                let autoID = systemIsDark ? ThemePresets.crispDark.id : ThemePresets.crispLight.id
                return presets.firstIndex { $0.id == autoID } ?? 0
            case let .adaptive(id):
                let resolved = ThemeRegistry.palette(for: .adaptive(id), systemIsDark: systemIsDark)
                return presets.firstIndex { $0.id == resolved.id } ?? 0
            case .customAdaptive:
                let resolved = ThemeRegistry.palette(for: selection, systemIsDark: systemIsDark)
                return presets.firstIndex { $0.id == resolved.id } ?? 0
            case let .ghostty(name):
                if let idx = communityThemes.firstIndex(where: { $0.name == name }) {
                    return min(idx, 0)
                }
                return 0
            }
        }()
        selectedPresetIndex = presets.isEmpty ? 0 : min(max(index, 0), presets.count - 1)

        if case let .ghostty(name) = selection,
           let idx = communityThemes.firstIndex(where: { $0.name == name })
        {
            selectedCommunityIndex = idx
        }
    }

    /// A theme that the user has picked meanwhile goes along to the other scope.
    func switchScope() {
        guard tab != nil else { return }
        let keepsTheme = hasMoved && !followsAll
        onRestore?()
        scope = scope == .all ? .tab : .all
        if keepsTheme { emitPreview() } else { showPresent() }
    }

    /// Another tab has come to the front, or none. What was tried for all tabs stays, because it is there as well.
    func follow(_ next: Tab?) {
        tab = next
        guard scope == .tab else { return }
        if hasMoved { onRestore?() }
        if next == nil { scope = .all }
        showPresent()
    }

    private func showPresent() {
        hasMoved = false
        // The list may be only a part of all themes.
        searchQuery = ""
        recomputeCommunityFilter()
        select(present)
        isSearching = isListed(present)
    }

    public var currentSelection: ThemeSelection {
        if isSearching {
            guard selectedCommunityIndex >= 0, selectedCommunityIndex < filteredCommunity.count else {
                return originalSelection
            }
            return .ghostty(filteredCommunity[selectedCommunityIndex].name)
        }
        guard selectedPresetIndex >= 0, selectedPresetIndex < presets.count else {
            return originalSelection
        }
        return .preset(presets[selectedPresetIndex].id)
    }

    // MARK: - 2-Column Grid & List Navigation

    public func moveLeft() {
        if isSearching { return }
        guard !presets.isEmpty, selectedPresetIndex != Self.followsAllIndex else { return }
        if selectedPresetIndex % 2 == 1 {
            selectedPresetIndex -= 1
            emitPreview()
        } else if selectedPresetIndex > 0 {
            selectedPresetIndex -= 1
            emitPreview()
        }
    }

    public func moveRight() {
        if isSearching { return }
        guard !presets.isEmpty else { return }
        if selectedPresetIndex + 1 < presets.count {
            selectedPresetIndex += 1
            emitPreview()
        }
    }

    public func moveDown() {
        if isSearching {
            guard !filteredCommunity.isEmpty else { return }
            selectedCommunityIndex = (selectedCommunityIndex + 1) % filteredCommunity.count
            emitPreview()
            return
        }
        guard !presets.isEmpty else { return }
        if selectedPresetIndex == Self.followsAllIndex {
            selectedPresetIndex = 0
        } else if selectedPresetIndex + 2 < presets.count {
            selectedPresetIndex += 2
        } else if scope == .tab {
            selectedPresetIndex = Self.followsAllIndex
        } else {
            selectedPresetIndex = selectedPresetIndex % 2
        }
        emitPreview()
    }

    public func moveUp() {
        if isSearching {
            guard !filteredCommunity.isEmpty else { return }
            selectedCommunityIndex = (selectedCommunityIndex - 1 + filteredCommunity.count) % filteredCommunity.count
            emitPreview()
            return
        }
        guard !presets.isEmpty else { return }
        if selectedPresetIndex - 2 >= 0 {
            selectedPresetIndex -= 2
        } else if scope == .tab, selectedPresetIndex != Self.followsAllIndex {
            selectedPresetIndex = Self.followsAllIndex
        } else {
            let column = max(0, selectedPresetIndex) % 2
            let lastRowSameColumn = (presets.count - 1) - ((presets.count - 1 - column) % 2)
            selectedPresetIndex = max(0, min(lastRowSameColumn, presets.count - 1))
        }
        emitPreview()
    }

    public func selectPreset(at index: Int) {
        guard index >= 0, index < presets.count else { return }
        isSearching = false
        selectedPresetIndex = index
        emitPreview()
    }

    func selectFollowsAll() {
        guard scope == .tab else { return }
        isSearching = false
        selectedPresetIndex = Self.followsAllIndex
        emitPreview()
    }

    public func selectCommunity(at index: Int) {
        guard index >= 0, index < filteredCommunity.count else { return }
        isSearching = true
        selectedCommunityIndex = index
        emitPreview()
    }

    // MARK: - Search Mode

    public func enterSearchMode() {
        isSearching = true
        focusTrigger &+= 1
        recomputeCommunityFilter()
        emitPreview()
    }

    public func exitSearchMode() {
        isSearching = false
        emitPreview()
    }

    public func updateSearchQuery(_ newQuery: String) {
        // The field also tells its text when it loses the focus.
        guard newQuery != searchQuery else { return }
        searchQuery = newQuery
        selectedCommunityIndex = 0
        recomputeCommunityFilter()
        emitPreview()
    }

    private func recomputeCommunityFilter() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            filteredCommunity = communityThemes
        } else {
            filteredCommunity = communityThemes.filter { $0.name.lowercased().contains(trimmed) }
        }
        if filteredCommunity.isEmpty {
            selectedCommunityIndex = 0
        } else if selectedCommunityIndex >= filteredCommunity.count {
            selectedCommunityIndex = filteredCommunity.count - 1
        }
    }

    private func emitPreview() {
        hasMoved = true
        switch scope {
        case .all: onPreviewSelection?(currentSelection)
        case .tab: onPreviewTab?(followsAll ? nil : currentSelection)
        }
    }

    // MARK: - Apply & Cancel

    /// The picker has gone. Its field can still tell what an input method has left in it, and nothing may be previewed by that.
    func stop() { (onPreviewSelection, onPreviewTab, onRestore) = (nil, nil, nil) }

    @discardableResult
    public func apply(
        to registry: ThemeRegistry,
        config: inout NekoxConfig,
        configURL: URL? = nil,
        controller: TerminalController? = nil,
        persist: Bool = true
    ) throws -> ThemeSelection {
        let target = currentSelection
        errorMessage = nil
        if persist {
            try ConfigStore.updateTheme(target.configValue, in: configURL, config: &config)
        } else {
            config.theme = target.configValue
        }
        registry.setSelection(target, isPreview: false, applyingTo: controller)
        return target
    }

    public func cancel(
        restoring registry: ThemeRegistry,
        controller: TerminalController? = nil
    ) {
        registry.tabThemes.endPreview()
        registry.setSelection(originalSelection, isPreview: false, applyingTo: controller)
    }
}

public struct ThemePickerView: View {
    @Bindable public var model: ThemePickerModel
    public let palette: NekoxThemePalette
    public let onSwitchScope: () -> Void
    public let onSelectFollowsAll: () -> Void
    public let onSelectPreset: (Int) -> Void
    public let onSelectCommunity: (Int) -> Void
    public let onToggleSearch: () -> Void
    public let onApply: () -> Void
    public let onCancel: () -> Void

    @State private var gridWidth: CGFloat = 740

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    public init(
        model: ThemePickerModel,
        palette: NekoxThemePalette,
        onSwitchScope: @escaping () -> Void = {},
        onSelectFollowsAll: @escaping () -> Void = {},
        onSelectPreset: @escaping (Int) -> Void,
        onSelectCommunity: @escaping (Int) -> Void,
        onToggleSearch: @escaping () -> Void,
        onApply: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onSwitchScope = onSwitchScope
        self.onSelectFollowsAll = onSelectFollowsAll
        self.onSelectPreset = onSelectPreset
        self.onSelectCommunity = onSelectCommunity
        self.onToggleSearch = onToggleSearch
        self.onApply = onApply
        self.onCancel = onCancel
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onCancel) {
            OverlayGlassCard(palette: palette) {
                VStack(spacing: 0) {
                    headerBar
                    OverlayDivider(palette: palette)

                    if model.isSearching {
                        searchBar
                        OverlayDivider(palette: palette)
                        communityList
                    } else {
                        presetGrid
                    }

                    if let errorMessage = model.errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 8)
                    }

                    footerBar
                }
            }
            .frame(maxWidth: 740)
            .padding(24)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            OverlayIconTile(systemName: "paintpalette", palette: palette)

            Text(L10n.s("切换主题", "Change Theme"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            Spacer(minLength: 0)

            if model.tab != nil {
                OverlayChoice(
                    titles: [L10n.s("全部标签页", "All Tabs"), L10n.s("仅此标签页", "This Tab")],
                    selected: model.scope.rawValue, inset: 10, palette: palette
                ) { if $0 != model.scope.rawValue { onSwitchScope() } }
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    /// Scrolls only where the window is too low for all of them.
    private var presetGrid: some View {
        ViewThatFits(in: .vertical) {
            presetCards
            ScrollViewReader { proxy in
                ScrollView(.vertical) { presetCards }
                    .onChange(of: model.selectedPresetIndex, initial: true) {
                        if model.presets.indices.contains(model.selectedPresetIndex) {
                            proxy.scrollTo(model.presets[model.selectedPresetIndex].id)
                        } else {
                            proxy.scrollTo(ThemePickerModel.followsAllIndex)
                        }
                    }
            }
        }
    }

    private var presetCards: some View {
        VStack(spacing: 10) {
            if model.scope == .tab { followsAllCard.id(ThemePickerModel.followsAllIndex) }
            presetRows
        }
        .padding(14)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
    }

    private var followsAllCard: some View {
        let isSelected = model.followsAll, theme = model.allTabsPalette
        return HStack(spacing: 5) {
            if model.present == nil { checkmark(isSelected: isSelected) }
            Text(L10n.s("跟随全局", "Same as All Tabs"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Text(theme.name)
                .font(.system(size: 10.5))
                .foregroundStyle((isSelected ? palette.borderFocusSidebar : palette.textSecondary).swiftUIColor)
                .padding(.leading, 4)
            Spacer(minLength: 12)
            swatchStrip(theme.swatches)
        }
        .lineLimit(1)
        .modifier(ThemeCardFrame(isSelected: isSelected, palette: palette))
        .onTapGesture { if isSelected { onApply() } else { onSelectFollowsAll() } }
    }

    /// Only for the theme that is in use. The one that is looked at has the frame.
    private func checkmark(isSelected: Bool) -> some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle((isSelected ? palette.borderFocusSidebar : palette.textSecondary).swiftUIColor)
    }

    private var presetRows: some View {
        LazyVGrid(columns: gridColumns, spacing: 10) {
            ForEach(Array(model.presets.enumerated()), id: \.element.id) { index, preset in
                let isSelected = index == model.selectedPresetIndex
                let isOriginal = model.present == .preset(preset.id)
                presetCard(
                    preset: preset,
                    isSelected: isSelected,
                    isOriginal: isOriginal,
                    onTap: {
                        if isSelected {
                            onApply()
                        } else {
                            onSelectPreset(index)
                        }
                    }
                )
            }
        }
    }

    private func presetCard(
        preset: NekoxThemePalette,
        isSelected: Bool,
        isOriginal: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        let isNarrow = gridWidth < 560
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: isNarrow ? 7 : 3) {
                HStack(spacing: 5) {
                    if isOriginal { checkmark(isSelected: isSelected) }
                    Text(preset.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                }

                if isNarrow {
                    swatchStrip(preset.swatches)
                } else {
                    Text(preset.localizedSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(
                            isSelected
                                ? palette.borderFocusSidebar.swiftUIColor
                                : palette.textSecondary.swiftUIColor
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isNarrow { swatchStrip(preset.swatches) }
        }
        .modifier(ThemeCardFrame(isSelected: isSelected, palette: palette))
        .onTapGesture(perform: onTap)
    }

    private var searchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textMuted.swiftUIColor)

            OverlayTextField(
                text: Binding(
                    get: { model.searchQuery },
                    set: { model.updateSearchQuery($0) }
                ),
                placeholder: L10n.s("搜索主题", "Search Themes"),
                palette: palette,
                font: .systemFont(ofSize: 14, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateSearchQuery($0) }
            )
            .frame(height: 22)

            OverlayBadge("\(model.filteredCommunity.count)", palette: palette)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var communityList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.filteredCommunity.isEmpty {
                    OverlayEmptyText(L10n.s("没有匹配项", "No Matches"), palette: palette)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.filteredCommunity.enumerated()), id: \.element.id) { index, definition in
                            let derived = NekoxThemePalette.fromGhosttyTheme(definition)
                            let isSelected = index == model.selectedCommunityIndex
                            let isOriginal = model.present == .ghostty(definition.name)
                            communityRow(
                                definition: definition,
                                derived: derived,
                                isSelected: isSelected,
                                isOriginal: isOriginal,
                                onTap: {
                                    if isSelected {
                                        onApply()
                                    } else {
                                        onSelectCommunity(index)
                                    }
                                }
                            )
                            .id(index)
                        }
                    }
                    .padding(10)
                }
            }
            .frame(minHeight: 120, maxHeight: 360)
            .onChange(of: model.selectedCommunityIndex, initial: true) {
                guard model.selectedCommunityIndex >= 0,
                      model.selectedCommunityIndex < model.filteredCommunity.count
                else { return }
                withAnimation(.easeOut(duration: 0.10)) {
                    proxy.scrollTo(model.selectedCommunityIndex)
                }
            }
        }
    }

    private func communityRow(
        definition: GhosttyThemeDefinition,
        derived: NekoxThemePalette,
        isSelected: Bool,
        isOriginal: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            if isOriginal {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(
                        isSelected
                            ? palette.borderFocusSidebar.swiftUIColor
                            : palette.textSecondary.swiftUIColor
                    )
                    .frame(width: 12)
            } else {
                Color.clear.frame(width: 12, height: 12)
            }

            Text(definition.name)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            OverlayBadge(definition.isDark ? L10n.s("深色", "Dark") : L10n.s("浅色", "Light"), palette: palette)

            Spacer(minLength: 8)

            swatchStrip(derived.swatches)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlayRow(isSelected: isSelected, palette: palette)
        .onTapGesture(perform: onTap)
    }

    private func swatchStrip(_ swatches: [ThemeColorHex]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(swatches.enumerated()), id: \.offset) { _, hex in
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(hex.swiftUIColor)
                    .frame(width: 13, height: 13)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .strokeBorder(palette.veil(0.18), lineWidth: 0.75)
                    )
            }
        }
        .fixedSize()
    }

    private var footerBar: some View {
        OverlayFooter(hints: model.isSearching ? [
            .init("↵", L10n.s("应用", "Apply")),
            .init("↑↓", L10n.s("预览", "Preview")),
            .init("Tab", L10n.s("返回精选", "Back to Presets"), action: onToggleSearch),
        ] : [
            .init("↵", L10n.s("应用", "Apply")),
            .init("h/j/k/l", L10n.s("预览", "Preview")),
            .init("/", L10n.s("搜索更多主题", "Search More Themes"), action: onToggleSearch),
        ] + (model.tab == nil ? [] : [
            .init("s", model.scope == .all ? L10n.s("仅此标签页", "This Tab") : L10n.s("全部标签页", "All Tabs"), action: onSwitchScope),
        ]), palette: palette)
    }
}

private struct ThemeCardFrame: ViewModifier {
    let isSelected: Bool
    let palette: NekoxThemePalette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                shape.fill(
                    isSelected
                        ? palette.bgSelected.swiftUIColor
                        : palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.36 : 0.48)
                )
            )
            .overlay(
                shape.strokeBorder(
                    isSelected
                        ? palette.borderFocusSidebar.swiftUIColor
                        : palette.borderSubtle.swiftUIColor,
                    lineWidth: isSelected ? 1.5 : 1
                )
            )
            .contentShape(shape)
    }
}
