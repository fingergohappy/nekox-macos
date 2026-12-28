import SwiftUI

struct SidebarSearchTrigger: View {
    let palette: NekoxThemePalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(isHovered ? 0.95 : 0.78))

                Text(L10n.s("搜索 Agent 或终端", "Search Agents or Terminals"))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(isHovered ? 0.92 : 0.76))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("⌘F")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textMuted.swiftUIColor.opacity(0.80))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(palette.veil(dark: 0.09, light: 0.055))
                    )
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                SidebarFrostedChromeBackground(
                    palette: palette,
                    cornerRadius: 8,
                    isHovered: isHovered
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .help(L10n.s("快速跳转 (⌘F)", "Quick Jump (⌘F)"))
    }
}

/// Opens the dispatch graph, and tells that a child nobody sees waits for an answer.
struct SidebarDispatchGraphButton: View {
    let palette: NekoxThemePalette
    let hasWaitingChild: Bool
    let onOpen: (String?) -> Void

    var body: some View {
        Button {
            onOpen(nil)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        hasWaitingChild
                            ? palette.stateDanger.swiftUIColor
                            : palette.textSecondary.swiftUIColor.opacity(0.85)
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        SidebarFrostedChromeBackground(
                            palette: palette,
                            cornerRadius: 8,
                            isHovered: false
                        )
                    )
                if hasWaitingChild {
                    Circle()
                        .fill(palette.stateDanger.swiftUIColor)
                        .frame(width: 6, height: 6)
                        .offset(x: -3, y: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .help(L10n.s("派单关系 (⌘G / d)", "Dispatch Graph (⌘G / d)"))
    }
}

/// What kind of row and which backend the list has. Seldom changed, so it takes no room of its own.
struct SidebarFilterMenu: View {
    struct BackendCounts: Equatable {
        let axon: Int
        let tmux: Int
    }

    let palette: NekoxThemePalette
    let filter: SidebarFilter
    let backendFilter: BackendFilter
    let showsBareShells: Bool
    /// Nil without a choice of backends.
    let backendCounts: BackendCounts?
    let onFilterChange: (SidebarFilter) -> Void
    let onBackendFilterChange: (BackendFilter) -> Void
    let onToggleBareShells: () -> Void

    var body: some View {
        let isShellOnly = filter == .shells
        let backendLabel: String? = switch backendFilter {
        case .all: nil
        case .axon: "AXON"
        case .tmux: "tmux"
        }
        let labels = [isShellOnly ? "Shell" : nil, backendLabel].compactMap(\.self)

        Menu {
            menuChoice(L10n.s("Agent 和 Shell", "Agents and Shells"), isOn: !isShellOnly && showsBareShells) {
                showKind(bareShells: true)
            }
            menuChoice(L10n.s("仅 Agent", "Agents Only"), isOn: !isShellOnly && !showsBareShells) {
                showKind(bareShells: false)
            }
            menuChoice(L10n.s("仅 Shell", "Shells Only"), isOn: isShellOnly) {
                onFilterChange(.shells)
            }
            if let backendCounts {
                Divider()
                menuChoice(
                    L10n.s("全部来源 (\(backendCounts.axon + backendCounts.tmux))", "All Backends (\(backendCounts.axon + backendCounts.tmux))"),
                    isOn: backendFilter == .all
                ) { onBackendFilterChange(.all) }
                menuChoice(L10n.s("仅 AXON (\(backendCounts.axon))", "AXON Only (\(backendCounts.axon))"), isOn: backendFilter == .axon) {
                    onBackendFilterChange(.axon)
                }
                menuChoice(L10n.s("仅 tmux (\(backendCounts.tmux))", "tmux Only (\(backendCounts.tmux))"), isOn: backendFilter == .tmux) {
                    onBackendFilterChange(.tmux)
                }
            }
        } label: {
            filterLabel(labels.isEmpty ? nil : labels.joined(separator: " · "))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.s("筛选", "Filter"))
    }

    private func menuChoice(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                if isOn { Image(systemName: "checkmark") }
            }
        }
    }

    private func showKind(bareShells: Bool) {
        if showsBareShells != bareShells { onToggleBareShells() }
        if filter == .shells { onFilterChange(.all) }
    }

    private func filterLabel(_ label: String?) -> some View {
        let isFiltered = label != nil
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return HStack(spacing: 3.5) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10.5, weight: isFiltered ? .semibold : .medium))
            if let label {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(
            isFiltered
                ? palette.borderFocusSidebar.swiftUIColor
                : palette.textSecondary.swiftUIColor.opacity(0.85)
        )
        .padding(.horizontal, isFiltered ? 7 : 0)
        .frame(minWidth: 28, minHeight: 28, maxHeight: 28)
        .background {
            if isFiltered {
                shape.fill(
                    palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.24 : 0.13)
                )
            } else {
                SidebarFrostedChromeBackground(
                    palette: palette,
                    cornerRadius: 8,
                    isHovered: false
                )
            }
        }
        .overlay {
            if isFiltered {
                shape.strokeBorder(
                    palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.52 : 0.34),
                    lineWidth: 0.75
                )
            }
        }
        .contentShape(shape)
    }
}

struct SidebarTabBar: View {
    let palette: NekoxThemePalette
    let filter: SidebarFilter
    let totalCount: Int
    let todoCount: Int
    let workingCount: Int
    let isWaiting: Bool
    let onFilterChange: (SidebarFilter) -> Void

    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        SidebarTabRow {
            tab(L10n.s("全部", "All"), icon: "rectangle.grid.1x2", key: "a", filter: .all, count: totalCount)
            segmentDivider
            tab(L10n.s("待办", "To Do"), icon: "bell", key: "b", filter: .todo, count: todoCount, hasDot: isWaiting)
            segmentDivider
            tab(L10n.s("工作中", "Working"), icon: "bolt", key: "w", filter: .working, count: workingCount)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.12), value: filter)
        .padding(2)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(
            trackShape.fill(
                palette.isDark
                    ? palette.veil(0.065)
                    : palette.veil(0.048)
            )
        )
        .overlay(
            trackShape.strokeBorder(
                palette.isDark
                    ? palette.veil(0.07)
                    : palette.veil(0.04),
                lineWidth: 0.5
            )
        )
    }

    private var segmentDivider: some View {
        Rectangle()
            .fill(palette.veil(dark: 0.14, light: 0.11))
            .frame(width: 0.5, height: 10)
    }

    private func tab(
        _ label: String, icon: String, key: String, filter: SidebarFilter, count: Int, hasDot: Bool = false
    ) -> some View {
        let thumbShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let active = self.filter == filter
        return Button {
            onFilterChange(filter)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .overlay(alignment: .topTrailing) {
                        if hasDot {
                            Circle()
                                .fill(palette.stateDanger.swiftUIColor)
                                .frame(width: 5.5, height: 5.5)
                                .offset(x: 2, y: -1)
                        }
                    }
                // The others tell their name to the pointer and to VoiceOver.
                if active {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.swiftUIColor)
                        .transition(.opacity)
                }
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor.opacity(0.85))
                        .contentTransition(.numericText())
                }
            }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 3)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .contentShape(thumbShape)
                .background {
                    if active {
                        thumbShape
                            .fill(
                                palette.isDark
                                    ? palette.veil(0.14)
                                    : palette.bgTerminal.swiftUIColor
                            )
                            .overlay(
                                thumbShape.strokeBorder(
                                    palette.isDark
                                        ? palette.veil(0.12)
                                        : palette.veil(0.05),
                                    lineWidth: 0.5
                                )
                            )
                            .shadow(
                                color: Color.black.opacity(palette.isDark ? 0.22 : 0.065),
                                radius: 2,
                                x: 0,
                                y: 0.75
                            )
                            .matchedGeometryEffect(id: "tabThumb", in: thumb)
                    }
                }
        }
        .buttonStyle(.plain)
        .help("\(label) (\(key))")
        .accessibilityLabel(count > 0 ? "\(label) \(count)" : label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Every tab gets the room it needs, and the same share of what is left. The lines between them get none.
private struct SidebarTabRow: Layout {
    private func widths(_ subviews: Subviews, in room: CGFloat?) -> [CGFloat] {
        let own = subviews.map { $0.sizeThatFits(.unspecified).width }
        let left = max(0, (room ?? 0) - own.reduce(0, +)) / CGFloat(max(1, own.count { $0 > 1 }))
        return own.map { $0 > 1 ? $0 + left : $0 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        CGSize(
            width: widths(subviews, in: proposal.width.map { $0.isFinite ? $0 : 0 }).reduce(0, +),
            height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(subviews, in: bounds.width)) {
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

/// Something that changes what the list has, until it is clicked.
struct SidebarFilterChip: View {
    let icon: String?
    var iconWeight = Font.Weight.medium
    let title: String
    let color: Color
    let fill: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 9.5, weight: iconWeight))
                }
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule(style: .continuous).fill(fill))
        }
        .buttonStyle(.plain)
    }
}
