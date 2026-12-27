import Foundation

/// Where the document window goes, so that it does not cover the main window.
enum DocumentPlacement {
    static let size = NSSize(width: 900, height: 1000)
    static let minSize = NSSize(width: 420, height: 300)
    private static let margin: CGFloat = 12

    /// `wanted` is where the window would be otherwise. It stays there if it covers nothing, or if there is no better place.
    static func frame(wanted: NSRect, main: NSRect, screens: [NSRect]) -> NSRect {
        guard covers(wanted, main) else { return wanted }
        let area = { (rect: NSRect) in rect.width * rect.height }
        let free = screens.filter { !covers($0, main) && $0.width >= minSize.width && $0.height >= minSize.height }
        if let screen = free.max(by: { area($0) < area($1) }) {
            let width = min(size.width, screen.width - 2 * margin), height = min(size.height, screen.height - 60)
            return NSRect(x: screen.midX - width / 2, y: screen.midY - height / 2, width: width, height: height).integral
        }
        guard let screen = screens.max(by: { area($0.intersection(main)) < area($1.intersection(main)) }) else { return wanted }
        let right = screen.maxX - main.maxX - 2 * margin, left = main.minX - screen.minX - 2 * margin
        guard max(left, right) >= minSize.width else { return wanted }
        let width = min(size.width, max(left, right)), height = min(size.height, screen.height - 2 * margin)
        let y = min(max(main.maxY - height, screen.minY + margin), screen.maxY - margin - height)
        return NSRect(x: right >= left ? main.maxX + margin : main.minX - margin - width, y: y, width: width, height: height).integral
    }

    /// A few points at the edge do not count.
    private static func covers(_ rect: NSRect, _ main: NSRect) -> Bool {
        let shared = rect.intersection(main)
        return shared.width > 24 && shared.height > 24
    }
}
