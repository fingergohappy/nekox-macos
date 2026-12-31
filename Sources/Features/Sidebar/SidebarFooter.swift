import SwiftUI

struct SidebarFooter: View {
    let palette: NekoxThemePalette
    let hostCount: Int
    let offlineHosts: [String]
    let workingCount: Int
    var updates: Updates?
    var onOpenUpdates: () -> Void = {}
    let onOpenHelp: () -> Void

    /// What the numbers stand for.
    static func hostLabel(count: Int, offline: [String]) -> String {
        guard !offline.isEmpty else {
            return L10n.s("\(count) 台主机在线", count == 1 ? "1 host online" : "\(count) hosts online")
        }
        return L10n.s(
            "\(count - offline.count)/\(count) 台主机在线，掉线：\(offline.joined(separator: "、"))",
            "\(count - offline.count) of \(count) hosts online, offline: \(offline.joined(separator: ", "))"
        )
    }

    var body: some View {
        let isComplete = offlineHosts.isEmpty
        HStack(spacing: 14) {
            entry(
                "display",
                isComplete
                    ? Text("\(hostCount)")
                    : Text("\(Text("\(hostCount - offlineHosts.count)").fontWeight(.semibold))/\(hostCount)"),
                label: Self.hostLabel(count: hostCount, offline: offlineHosts),
                color: isComplete ? palette.textSecondary : palette.readable(palette.stateWaiting)
            )
            entry("bolt", Text("\(workingCount)"), label: L10n.s("\(workingCount) 个工作中", "\(workingCount) working"), color: palette.textSecondary)

            Spacer(minLength: 4)

            UpdatesFoot(updates: updates, palette: palette, onOpen: onOpenUpdates).padding(.trailing, -10)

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

    private func entry(_ icon: String, _ number: Text, label: String, color: ThemeColorHex) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .medium))
            number
                .font(.system(size: 10.5))
                .monospacedDigit()
        }
        .foregroundStyle(color.swiftUIColor)
        .lineLimit(1)
        .fixedSize()
        .contentShape(Rectangle())
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}
