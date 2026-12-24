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

    public var selectedPresetIndex: Int
    public var isSearching: Bool = false
    public var searchQuery: String = ""
    public private(set) var filteredCommunity: [GhosttyThemeDefinition]
    public var selectedCommunityIndex: Int = 0
    public var focusTrigger: Int = 0
    public var errorMessage: String?

    @ObservationIgnored
    public var onPreviewSelection: ((ThemeSelection) -> Void)?

    public init(
        originalSelection: ThemeSelection,
        systemIsDark: Bool = ThemeRegistry.detectSystemIsDark(),
        presets: [NekoxThemePalette] = ThemePresets.allPresets,
        communityThemes: [GhosttyThemeDefinition] = GhosttyThemeCatalog.allThemes
    ) {
        self.presets = presets
        self.communityThemes = communityThemes
        self.originalSelection = originalSelection
        self.filteredCommunity = communityThemes

        let initialIndex: Int = {
            switch originalSelection {
            case let .preset(id):
                return presets.firstIndex { $0.id == id } ?? 0
            case .auto:
                let autoID = systemIsDark ? ThemePresets.crispDark.id : ThemePresets.crispLight.id
                return presets.firstIndex { $0.id == autoID } ?? 0
            case let .adaptive(id):
                let resolved = ThemeRegistry.palette(for: .adaptive(id), systemIsDark: systemIsDark)
                return presets.firstIndex { $0.id == resolved.id } ?? 0
            case .customAdaptive:
                let resolved = ThemeRegistry.palette(for: originalSelection, systemIsDark: systemIsDark)
                return presets.firstIndex { $0.id == resolved.id } ?? 0
            case let .ghostty(name):
                if let idx = communityThemes.firstIndex(where: { $0.name == name }) {
                    return min(idx, 0)
                }
                return 0
            }
        }()
        self.selectedPresetIndex = presets.isEmpty ? 0 : min(max(initialIndex, 0), presets.count - 1)

        if case let .ghostty(name) = originalSelection,
           let idx = communityThemes.firstIndex(where: { $0.name == name })
        {
            self.selectedCommunityIndex = idx
        }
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
        guard !presets.isEmpty else { return }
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
        if selectedPresetIndex + 2 < presets.count {
            selectedPresetIndex += 2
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
        } else {
            let column = selectedPresetIndex % 2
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
        onPreviewSelection?(currentSelection)
    }

    // MARK: - Apply & Cancel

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
        registry.setSelection(originalSelection, isPreview: false, applyingTo: controller)
    }
}

public struct ThemePickerView: View {
    @Bindable public var model: ThemePickerModel
    public let palette: NekoxThemePalette
    public let onSelectPreset: (Int) -> Void
    public let onSelectCommunity: (Int) -> Void
    public let onToggleSearch: () -> Void
    public let onApply: () -> Void
    public let onCancel: () -> Void

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    public init(
        model: ThemePickerModel,
        palette: NekoxThemePalette,
        onSelectPreset: @escaping (Int) -> Void,
        onSelectCommunity: @escaping (Int) -> Void,
        onToggleSearch: @escaping () -> Void,
        onApply: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onSelectPreset = onSelectPreset
        self.onSelectCommunity = onSelectCommunity
        self.onToggleSearch = onToggleSearch
        self.onApply = onApply
        self.onCancel = onCancel
    }

    public var body: some View {
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onCancel) {
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(spacing: 0) {
                    headerBar
                    Divider().overlay(palette.borderSubtle.swiftUIColor)

                    if model.isSearching {
                        searchBar
                        Divider().overlay(palette.borderSubtle.swiftUIColor)
                        communityList
                    } else {
                        presetGrid
                    }

                    if let errorMessage = model.errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.stateDanger.swiftUIColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 8)
                    }

                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footerBar
                }
            }
            .frame(maxWidth: 740)
            .padding(.horizontal, 24)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            OverlayKeycap("T", palette: palette)

            Text("切换配色主题")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            Text("（含 \(model.presets.count) 个精选预设 + GhosttyTheme \(model.communityThemes.count) 套扩展）")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Text("实时预览")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.borderFocusSidebar.swiftUIColor.opacity(0.35), lineWidth: 1)
                )
                .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var presetGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 10) {
            ForEach(Array(model.presets.enumerated()), id: \.element.id) { index, preset in
                let isSelected = index == model.selectedPresetIndex
                let isOriginal = model.originalSelection == .preset(preset.id)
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
        .padding(14)
    }

    private func presetCard(
        preset: NekoxThemePalette,
        isSelected: Bool,
        isOriginal: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if isSelected || isOriginal {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(
                                isSelected
                                    ? palette.borderFocusSidebar.swiftUIColor
                                    : palette.textSecondary.swiftUIColor
                            )
                    }
                    Text(preset.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .lineLimit(1)
                }

                Text(isSelected ? "当前预览 · \(preset.subtitle)" : preset.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(
                        isSelected
                            ? palette.borderFocusSidebar.swiftUIColor.opacity(0.92)
                            : palette.textMuted.swiftUIColor
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            swatchStrip(preset.swatches)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isSelected
                        ? palette.bgSelected.swiftUIColor
                        : palette.bgElevated.swiftUIColor.opacity(palette.isDark ? 0.36 : 0.48)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.borderFocusSidebar.swiftUIColor
                        : palette.borderSubtle.swiftUIColor,
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onTap)
    }

    private var searchBar: some View {
        HStack(spacing: 9) {
            Text("/")
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)

            OverlayTextField(
                text: Binding(
                    get: { model.searchQuery },
                    set: { model.updateSearchQuery($0) }
                ),
                placeholder: "检索全部 \(model.communityThemes.count) 套 GhosttyTheme 社区配色…",
                palette: palette,
                font: .systemFont(ofSize: 13.5, weight: .medium),
                focusTrigger: model.focusTrigger,
                onTextChange: { model.updateSearchQuery($0) }
            )
            .frame(height: 20)

            Text("\(model.filteredCommunity.count) / \(model.communityThemes.count)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var communityList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                if model.filteredCommunity.isEmpty {
                    Text("没有匹配的 GhosttyTheme 主题")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    LazyVStack(spacing: 5) {
                        ForEach(Array(model.filteredCommunity.enumerated()), id: \.element.id) { index, definition in
                            let derived = NekoxThemePalette.fromGhosttyTheme(definition)
                            let isSelected = index == model.selectedCommunityIndex
                            let isOriginal = model.originalSelection == .ghostty(definition.name)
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
                    .padding(12)
                }
            }
            .frame(height: 360)
            .onChange(of: model.selectedCommunityIndex) {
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
            if isSelected || isOriginal {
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

            Text(definition.isDark ? "深" : "浅")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.bgElevated.swiftUIColor)
                )
                .fixedSize()

            Spacer(minLength: 8)

            swatchStrip(derived.swatches)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? palette.bgSelected.swiftUIColor : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? palette.borderFocusSidebar.swiftUIColor
                        : Color.clear,
                    lineWidth: 1.2
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                            .strokeBorder(
                                palette.isDark
                                    ? Color.white.opacity(0.18)
                                    : Color.black.opacity(0.14),
                                lineWidth: 0.75
                            )
                    )
            }
        }
        .fixedSize()
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if model.isSearching {
                HStack(spacing: 4) {
                    OverlayKeycap("↑/↓", palette: palette)
                    Text("实时预览")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                HStack(spacing: 4) {
                    OverlayKeycap("↵", palette: palette)
                    Text("写入 config.toml")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                Button(action: onToggleSearch) {
                    HStack(spacing: 4) {
                        OverlayKeycap("Tab", palette: palette)
                        Text("返回 \(model.presets.count) 预设")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                    }
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 4) {
                    OverlayKeycap("h/j/k/l", palette: palette)
                    Text("实时预览")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                HStack(spacing: 4) {
                    OverlayKeycap("↵", palette: palette)
                    Text("写入 config.toml")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
                Button(action: onToggleSearch) {
                    HStack(spacing: 4) {
                        OverlayKeycap("/", palette: palette)
                        Text("搜 \(model.communityThemes.count) 套 GhosttyTheme")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                OverlayKeycap("Esc", palette: palette)
                Text("取消还原")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }
}
