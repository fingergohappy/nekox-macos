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
