import AppKit
import SwiftUI

struct SidebarWindowDragArea: NSViewRepresentable {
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
