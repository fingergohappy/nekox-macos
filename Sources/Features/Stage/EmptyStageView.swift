import AppKit
import SwiftUI

/// The stage without a tab.
struct EmptyStageView: View {
    let axonNotice: AxonNotice?
    let palette: NekoxThemePalette

    var body: some View {
        Group {
            if let axonNotice {
                AxonNoticeView(notice: axonNotice, palette: palette)
            } else {
                VStack(spacing: 8) {
                    title(L10n.s("未打开任何终端", "No Open Terminal"))
                    Text(L10n.s("⌘F 快速跳转  ·  ⌘T 新建终端", "⌘F Quick Jump  ·  ⌘T New Terminal"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(palette.textPrimary.swiftUIColor)
    }
}

/// Says that Axon is missing, with the command that changes it. It goes by itself as soon as Axon answers.
struct AxonNoticeView: View {
    let notice: AxonNotice
    let palette: NekoxThemePalette
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        let command = notice.command()
        VStack(spacing: 14) {
            Text(notice == .notInstalled ? L10n.s("还没有 Axon", "Axon Is Not Installed") : L10n.s("Axon 没有启动", "Axon Is Not Running"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            HStack(spacing: 10) {
                Text("$")
                    .foregroundStyle(palette.textMuted.swiftUIColor)
                    .accessibilityHidden(true)
                Text(command)
                    .foregroundStyle(palette.textPrimary.swiftUIColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                copyButton(command)
            }
            .font(.system(size: 12, design: .monospaced))
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(palette.bgHeader.swiftUIColor, in: shape)
            .overlay(shape.strokeBorder(palette.borderSubtle.swiftUIColor))
            Button(L10n.s("打开说明", "Open Guide")) { NSWorkspace.shared.open(AxonNotice.guide) }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(palette.readable(palette.borderFocusSidebar).swiftUIColor)
        }
        .frame(maxWidth: 640)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

    private func copyButton(_ command: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            isCopied = true
            copies += 1
        } label: {
            // The two words differ in width, and the command must not move.
            ZStack {
                Text(L10n.s("复制", "Copy")).opacity(isCopied ? 0 : 1)
                Text(L10n.s("已复制", "Copied")).opacity(isCopied ? 1 : 0)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.textOnAccent.swiftUIColor)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(palette.borderFocusSidebar.swiftUIColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCopied ? L10n.s("已复制", "Copied") : L10n.s("复制命令", "Copy Command"))
    }
}
