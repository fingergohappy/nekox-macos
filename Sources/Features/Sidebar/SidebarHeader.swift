import AppKit
import SwiftUI

/// As high as the tab bar next to it, with room for the buttons of the window.
struct SidebarHeader: View {
    let chromeState: SidebarChromeState
    let isMuted: Bool
    let onToggleMute: () -> Void

    var body: some View {
        let palette = chromeState.palette
        ZStack {
            SidebarWindowDragArea()

            HStack(spacing: 0) {
                // Traffic-light safe area inside the full-bleed frosted sidebar.
                Color.clear
                    .frame(width: 78, height: 42)

                Text("Nekox")
                    .font(.system(size: 12.5, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(palette.textPrimary.swiftUIColor.opacity(0.90))
                    .fixedSize()

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if isMuted {
                        Button(action: onToggleMute) {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.s("通知已静音（按 M 恢复）", "Notifications muted (press M to unmute)"))
                    }

                    if [.overlay(.themePicker), .overlay(.themePickerSearch)].contains(chromeState.focusZone) {
                        Text(L10n.s("主题", "Theme"))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .tracking(0.45)
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.18 : 0.11))
                            )
                            .fixedSize()
                    }
                }
            }
            .padding(.trailing, 10)
        }
        .frame(height: 42)
    }
}

private struct SidebarWindowDragArea: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        DraggableView()
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class DraggableView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2, let window {
                performSystemTitlebarDoubleClick(on: window)
                return
            }
            super.mouseUp(with: event)
        }

        private func performSystemTitlebarDoubleClick(on window: NSWindow) {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.performMiniaturize(nil)
            case "None":
                break
            default:
                window.performZoom(nil)
            }
        }
    }
}
