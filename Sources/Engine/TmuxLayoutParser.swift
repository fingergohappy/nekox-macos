import Foundation

public enum TmuxPaneDirection: String, Sendable, Equatable, Hashable {
    case left
    case right
    case up
    case down
}

public struct TmuxLayoutRect: Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct TmuxParsedLayout: Sendable, Equatable {
    public let root: SplitNode<String>
    public let paneRects: [String: TmuxLayoutRect]
    public let activePaneID: String?
    public let windowWidth: Int
    public let windowHeight: Int

    public init(
        root: SplitNode<String>,
        paneRects: [String: TmuxLayoutRect],
        activePaneID: String?,
        windowWidth: Int,
        windowHeight: Int
    ) {
        self.root = root
        self.paneRects = paneRects
        self.activePaneID = activePaneID
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
    }

    public var paneIDs: [String] {
        root.paneIDs
    }

    /// Nil if nothing else is left.
    func removing(_ paneID: String) -> TmuxParsedLayout? {
        root.removing(paneID).node.map {
            TmuxParsedLayout(
                root: $0, paneRects: paneRects.filter { $0.key != paneID }, activePaneID: activePaneID, windowWidth: windowWidth, windowHeight: windowHeight
            )
        }
    }
}

/// Parses both tmux JSON v2 `window_layout` (`{"V":2,"L":{...}}`) and classic compact
/// tmux layout strings (`<checksum>,<WxH>,<X>,<Y>{...|[...]|,id}`).
public enum TmuxLayoutParser: Sendable {
    public static func parse(_ raw: String) -> TmuxParsedLayout? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") {
            return parseJSONv2(trimmed)
        }
        return parseClassic(trimmed)
    }

    /// Computes the nearest neighbor pane in `direction` using layout geometry.
    public static func neighborPane(
        from paneID: String,
        direction: TmuxPaneDirection,
        in layout: TmuxParsedLayout
    ) -> String? {
        guard let origin = layout.paneRects[paneID] else { return nil }
        let originCenterX = Double(origin.x) + Double(origin.width) * 0.5
        let originCenterY = Double(origin.y) + Double(origin.height) * 0.5

        var bestCandidate: (id: String, gap: Int, negOverlap: Int, centerDist: Double)?

        for (candidateID, rect) in layout.paneRects where candidateID != paneID {
            let gap: Int
            let overlap: Int
            let centerDist: Double

            switch direction {
            case .left:
                guard rect.x + rect.width <= origin.x + 1 else { continue }
                gap = max(0, origin.x - (rect.x + rect.width))
                overlap = min(origin.y + origin.height, rect.y + rect.height) - max(origin.y, rect.y)
                centerDist = abs((Double(rect.y) + Double(rect.height) * 0.5) - originCenterY)
            case .right:
                guard rect.x >= origin.x + origin.width - 1 else { continue }
                gap = max(0, rect.x - (origin.x + origin.width))
                overlap = min(origin.y + origin.height, rect.y + rect.height) - max(origin.y, rect.y)
                centerDist = abs((Double(rect.y) + Double(rect.height) * 0.5) - originCenterY)
            case .up:
                guard rect.y + rect.height <= origin.y + 1 else { continue }
                gap = max(0, origin.y - (rect.y + rect.height))
                overlap = min(origin.x + origin.width, rect.x + rect.width) - max(origin.x, rect.x)
                centerDist = abs((Double(rect.x) + Double(rect.width) * 0.5) - originCenterX)
            case .down:
                guard rect.y >= origin.y + origin.height - 1 else { continue }
                gap = max(0, rect.y - (origin.y + origin.height))
                overlap = min(origin.x + origin.width, rect.x + rect.width) - max(origin.x, rect.x)
                centerDist = abs((Double(rect.x) + Double(rect.width) * 0.5) - originCenterX)
            }

            let negOverlap = -max(0, overlap)
            let candidate = (id: candidateID, gap: gap, negOverlap: negOverlap, centerDist: centerDist)
            if let current = bestCandidate {
                if candidate.gap < current.gap
                    || (candidate.gap == current.gap && candidate.negOverlap < current.negOverlap)
                    || (candidate.gap == current.gap && candidate.negOverlap == current.negOverlap && candidate.centerDist < current.centerDist)
                {
                    bestCandidate = candidate
                }
            } else {
                bestCandidate = candidate
            }
        }

        return bestCandidate?.id
    }

    /// Aggregates leaf viewport `(columns, rows)` across the split tree, accounting for 1-cell tmux dividers.
    public static func aggregateWindowSize(
        root: SplitNode<String>,
        leafSizes: [String: (columns: Int, rows: Int)]
    ) -> (columns: Int, rows: Int)? {
        switch root {
        case let .leaf(paneID):
            guard let size = leafSizes[paneID], size.columns > 0, size.rows > 0 else {
                return nil
            }
            return size

        case let .split(axis, _, first, second):
            guard let a = aggregateWindowSize(root: first, leafSizes: leafSizes),
                  let b = aggregateWindowSize(root: second, leafSizes: leafSizes)
            else {
                return nil
            }
            switch axis {
            case .horizontal:
                return (a.columns + b.columns + 1, max(a.rows, b.rows))
            case .vertical:
                return (max(a.columns, b.columns), a.rows + b.rows + 1)
            }
        }
    }

    /// Computes tmux `resize-pane` commands so every split divider matches Ghostty's exact pane sizes.
    public static func paneResizeCommands(
        root: SplitNode<String>,
        leafSizes: [String: (columns: Int, rows: Int)]
    ) -> [String] {
        guard aggregateWindowSize(root: root, leafSizes: leafSizes) != nil else {
            return []
        }
        var commands: [String] = []
        collectPaneResizeCommands(node: root, leafSizes: leafSizes, into: &commands)
        return commands
    }

    private static func collectPaneResizeCommands(
        node: SplitNode<String>,
        leafSizes: [String: (columns: Int, rows: Int)],
        into commands: inout [String]
    ) {
        guard case let .split(axis, _, first, second) = node else { return }
        if let firstSize = aggregateWindowSize(root: first, leafSizes: leafSizes),
           aggregateWindowSize(root: second, leafSizes: leafSizes) != nil,
           let firstPane = first.paneIDs.first,
           DiscoveryScripts.isValidPaneID(firstPane)
        {
            switch axis {
            case .horizontal:
                commands.append("resize-pane -t \(firstPane) -x \(firstSize.columns)")
            case .vertical:
                commands.append("resize-pane -t \(firstPane) -y \(firstSize.rows)")
            }
        }
        collectPaneResizeCommands(node: first, leafSizes: leafSizes, into: &commands)
        collectPaneResizeCommands(node: second, leafSizes: leafSizes, into: &commands)
    }

    // MARK: - JSON v2 Layout

    private struct JSONv2Envelope: Decodable {
        let V: Int?
        let L: JSONv2Node
    }

    private struct JSONv2Node: Decodable {
        let t: String
        let w: Int
        let h: Int
        let x: Int
        let y: Int
        let a: Bool?
        let i: Int?
        let I: String?
        let c: [JSONv2Node]?
    }

    private static func parseJSONv2(_ text: String) -> TmuxParsedLayout? {
        guard let data = text.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(JSONv2Envelope.self, from: data)
        else {
            return nil
        }
        var rects: [String: TmuxLayoutRect] = [:]
        var activePaneID: String?
        guard let root = buildNode(from: envelope.L, rects: &rects, activePaneID: &activePaneID) else {
            return nil
        }
        return TmuxParsedLayout(
            root: root,
            paneRects: rects,
            activePaneID: activePaneID,
            windowWidth: envelope.L.w,
            windowHeight: envelope.L.h
        )
    }

    private static func buildNode(
        from json: JSONv2Node,
        rects: inout [String: TmuxLayoutRect],
        activePaneID: inout String?
    ) -> SplitNode<String>? {
        switch json.t {
        case "p":
            let paneID: String
            if let explicit = json.I, DiscoveryScripts.isValidPaneID(explicit) {
                paneID = explicit
            } else if let numeric = json.i {
                paneID = "%\(numeric)"
            } else {
                return nil
            }
            rects[paneID] = TmuxLayoutRect(x: json.x, y: json.y, width: json.w, height: json.h)
            if json.a == true {
                activePaneID = paneID
            }
            return .leaf(paneID)

        case "h", "v":
            let axis: SplitAxis = (json.t == "h") ? .horizontal : .vertical
            guard let children = json.c, !children.isEmpty else { return nil }
            var built: [(node: SplitNode<String>, weight: Double)] = []
            built.reserveCapacity(children.count)
            for child in children {
                if let node = buildNode(from: child, rects: &rects, activePaneID: &activePaneID) {
                    let weight = Double(max(1, axis == .horizontal ? child.w : child.h))
                    built.append((node, weight))
                }
            }
            return foldSplitNodes(built, axis: axis)

        default:
            return nil
        }
    }

    // MARK: - Classic Compact Layout

    private static func parseClassic(_ text: String) -> TmuxParsedLayout? {
        var slice = Substring(text)
        // Strip leading `<hex-checksum>,` when present.
        if let firstComma = slice.firstIndex(of: ",") {
            let prefix = slice[..<firstComma]
            let isHex = !prefix.isEmpty && prefix.allSatisfy { ch in
                ch.isNumber || ("a"..."f").contains(ch) || ("A"..."F").contains(ch)
            }
            if isHex {
                slice = slice[slice.index(after: firstComma)...]
            }
        }

        var scanner = ClassicScanner(slice)
        var rects: [String: TmuxLayoutRect] = [:]
        guard let parsed = scanner.parseNode(rects: &rects) else {
            return nil
        }
        return TmuxParsedLayout(
            root: parsed.node,
            paneRects: rects,
            activePaneID: nil,
            windowWidth: parsed.width,
            windowHeight: parsed.height
        )
    }

    private struct ClassicScanner {
        private let chars: [Character]
        private var idx: Int = 0

        init(_ substring: Substring) {
            self.chars = Array(substring)
        }

        private var current: Character? {
            idx < chars.count ? chars[idx] : nil
        }

        private mutating func readInt() -> Int? {
            let start = idx
            while let ch = current, ch.isNumber {
                idx += 1
            }
            guard idx > start else { return nil }
            return Int(String(chars[start..<idx]))
        }

        private mutating func consume(_ expected: Character) -> Bool {
            guard current == expected else { return false }
            idx += 1
            return true
        }

        mutating func parseNode(rects: inout [String: TmuxLayoutRect]) -> (node: SplitNode<String>, width: Int, height: Int)? {
            guard let width = readInt(),
                  consume("x"),
                  let height = readInt(),
                  consume(","),
                  let x = readInt(),
                  consume(","),
                  let y = readInt(),
                  let sep = current
            else {
                return nil
            }

            if sep == "," {
                idx += 1
                guard let numericPane = readInt() else { return nil }
                let paneID = "%\(numericPane)"
                rects[paneID] = TmuxLayoutRect(x: x, y: y, width: width, height: height)
                return (.leaf(paneID), width, height)
            }

            if sep == "{" || sep == "[" {
                let closing: Character = (sep == "{") ? "}" : "]"
                let axis: SplitAxis = (sep == "{") ? .horizontal : .vertical
                idx += 1
                var children: [(node: SplitNode<String>, weight: Double)] = []
                while let ch = current, ch != closing {
                    guard let child = parseNode(rects: &rects) else { return nil }
                    let weight = Double(max(1, axis == .horizontal ? child.width : child.height))
                    children.append((child.node, weight))
                    if current == "," {
                        idx += 1
                    } else {
                        break
                    }
                }
                guard consume(closing), let folded = foldSplitNodes(children, axis: axis) else {
                    return nil
                }
                return (folded, width, height)
            }

            return nil
        }
    }

    // MARK: - Shared Helpers

    private static func foldSplitNodes(
        _ items: [(node: SplitNode<String>, weight: Double)],
        axis: SplitAxis
    ) -> SplitNode<String>? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 {
            return items[0].node
        }
        if items.count == 2 {
            let total = max(1.0, items[0].weight + items[1].weight)
            let ratio = min(max(items[0].weight / total, 0.1), 0.9)
            return .split(axis: axis, ratio: ratio, first: items[0].node, second: items[1].node)
        }
        let head = items[0]
        let tail = Array(items.dropFirst())
        guard let tailNode = foldSplitNodes(tail, axis: axis) else {
            return head.node
        }
        let tailWeight = tail.reduce(0.0) { $0 + $1.weight }
        let total = max(1.0, head.weight + tailWeight)
        let ratio = min(max(head.weight / total, 0.1), 0.9)
        return .split(axis: axis, ratio: ratio, first: head.node, second: tailNode)
    }
}
