import SwiftUI

struct SidebarFooter: View {
    let palette: NekoxThemePalette
    let onlineHostCount: Int
    let paneCount: Int
    let runCount: Int
    let onOpenHelp: () -> Void

    var body: some View {
        let hosts = L10n.s("\(onlineHostCount) 台主机", onlineHostCount == 1 ? "1 host" : "\(onlineHostCount) hosts")
        let detail = runCount > 0
            ? L10n.s("\(runCount) 个工作中", "\(runCount) working")
            : L10n.s("\(paneCount) 个 Pane", paneCount == 1 ? "1 pane" : "\(paneCount) panes")

        HStack(spacing: 6) {
            Circle()
                .fill(onlineHostCount > 0 ? palette.stateDone.swiftUIColor : palette.textMuted.swiftUIColor)
                .frame(width: 5.5, height: 5.5)

            Text("\(hosts) · \(detail)")
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(action: onOpenHelp) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.s("快捷键帮助 (?)", "Keyboard shortcuts (?)"))
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }
}
