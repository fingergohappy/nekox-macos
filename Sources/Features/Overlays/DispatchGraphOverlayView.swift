import Foundation
import Observation
import SwiftUI

// MARK: - Pure Graph Model & Layout

public enum DispatchGraphEdgeKind: String, Sendable, Equatable {
    case spawned
    case dispatched
}

public struct DispatchGraphNode: Sendable, Equatable, Identifiable {
    public let id: String
    public let item: AgentItem?
    public let displayName: String
    public let hostLabel: String
    public let shortPaneID: String
    public let state: AgentState?
    public let summary: String
    public let isSpawnedChild: Bool
    public let isRootFocus: Bool
    public let column: Int
    public let row: Int
    public let frame: CGRect

    public var isLive: Bool { item != nil }
}

public struct DispatchGraphEdge: Sendable, Equatable, Identifiable {
    public let id: String
    public let fromKey: String
    public let toKey: String
    public let kind: DispatchGraphEdgeKind
    public let headline: String
    public let status: String
    public let isActive: Bool
    public let watchClosed: Bool
}

public struct DispatchGraphSnapshot: Sendable, Equatable {
    public let nodes: [DispatchGraphNode]
    public let edges: [DispatchGraphEdge]
    public let canvasSize: CGSize

    public var nodesByID: [String: DispatchGraphNode] {
        Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
    }
}

public enum DispatchGraphLayout {
    public static let nodeWidth: CGFloat = 232
    public static let nodeHeight: CGFloat = 78
    public static let colGap: CGFloat = 88
    public static let rowGap: CGFloat = 20
    public static let padding: CGFloat = 28

    public static func build(
        items: [AgentItem],
        dispatches: [AxonDispatchEdge],
        rootFocusKey: String? = nil,
        onlyActive: Bool = false
    ) -> DispatchGraphSnapshot {
        let itemsByKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        // 1. Collect deduplicated edges (spawned edges take precedence and absorb matching dispatch metadata).
        struct EdgeKey: Hashable {
            let from: String
            let to: String
        }
        var edgesByPair: [EdgeKey: DispatchGraphEdge] = [:]
        var allNodeKeys = Set<String>()

        for item in items where item.isSpawnedChildAgent {
            guard let parent = item.parentPaneKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !parent.isEmpty,
                  parent != item.key
            else { continue }
            let pair = EdgeKey(from: parent, to: item.key)
            edgesByPair[pair] = DispatchGraphEdge(
                id: "spawn:\(parent)->\(item.key)",
                fromKey: parent,
                toKey: item.key,
                kind: .spawned,
                headline: "",
                status: item.state.rawValue,
                isActive: item.state == .running || item.state == .waiting,
                watchClosed: false
            )
            allNodeKeys.insert(parent)
            allNodeKeys.insert(item.key)
        }

        for edge in dispatches where !edge.isInternalReply {
            if onlyActive && !edge.isActive { continue }
            let from = edge.senderPaneKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let to = edge.targetPaneKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !from.isEmpty, !to.isEmpty, from != to else { continue }
            let pair = EdgeKey(from: from, to: to)
            if let existing = edgesByPair[pair] {
                if existing.kind == .spawned {
                    edgesByPair[pair] = DispatchGraphEdge(
                        id: existing.id,
                        fromKey: from,
                        toKey: to,
                        kind: .spawned,
                        headline: !edge.headline.isEmpty ? edge.headline : existing.headline,
                        status: !edge.status.isEmpty ? edge.status : existing.status,
                        isActive: existing.isActive || edge.isActive,
                        watchClosed: edge.watchClosed
                    )
                } else {
                    edgesByPair[pair] = DispatchGraphEdge(
                        id: edge.dispatchId,
                        fromKey: from,
                        toKey: to,
                        kind: .dispatched,
                        headline: !edge.headline.isEmpty ? edge.headline : existing.headline,
                        status: !edge.status.isEmpty ? edge.status : existing.status,
                        isActive: existing.isActive || edge.isActive,
                        watchClosed: existing.watchClosed && edge.watchClosed
                    )
                }
            } else {
                edgesByPair[pair] = DispatchGraphEdge(
                    id: edge.dispatchId,
                    fromKey: from,
                    toKey: to,
                    kind: .dispatched,
                    headline: edge.headline,
                    status: edge.status,
                    isActive: edge.isActive,
                    watchClosed: edge.watchClosed
                )
            }
            allNodeKeys.insert(from)
            allNodeKeys.insert(to)
        }

        // 2. Scope to undirected connected component when rootFocusKey is provided.
        var scopedNodeKeys = allNodeKeys
        var scopedEdges = Array(edgesByPair.values)
        if let focus = rootFocusKey?.trimmingCharacters(in: .whitespacesAndNewlines), !focus.isEmpty {
            var adjacency: [String: Set<String>] = [:]
            for edge in scopedEdges {
                adjacency[edge.fromKey, default: []].insert(edge.toKey)
                adjacency[edge.toKey, default: []].insert(edge.fromKey)
            }
            var component = Set<String>([focus])
            var queue: [String] = [focus]
            var idx = 0
            while idx < queue.count {
                let current = queue[idx]
                idx += 1
                for next in adjacency[current] ?? [] where component.insert(next).inserted {
                    queue.append(next)
                }
            }
            scopedNodeKeys = component
            scopedEdges = scopedEdges.filter { component.contains($0.fromKey) && component.contains($0.toKey) }
        }

        scopedEdges.sort { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .spawned }
            if lhs.fromKey != rhs.fromKey { return lhs.fromKey < rhs.fromKey }
            return lhs.toKey < rhs.toKey
        }

        guard !scopedNodeKeys.isEmpty else {
            return DispatchGraphSnapshot(nodes: [], edges: [], canvasSize: CGSize(width: 480, height: 240))
        }

        // 3. Cycle-safe topological column assignment.
        var inDegree: [String: Int] = Dictionary(uniqueKeysWithValues: scopedNodeKeys.map { ($0, 0) })
        var outgoing: [String: [String]] = [:]
        for edge in scopedEdges {
            outgoing[edge.fromKey, default: []].append(edge.toKey)
            inDegree[edge.toKey, default: 0] += 1
        }

        var depthByKey: [String: Int] = [:]
        let maxDepth = max(1, min(scopedNodeKeys.count, 16))
        var seeds = scopedNodeKeys.filter { (inDegree[$0] ?? 0) == 0 }.sorted()
        if seeds.isEmpty {
            if let focus = rootFocusKey, scopedNodeKeys.contains(focus) {
                seeds = [focus]
            } else {
                seeds = scopedNodeKeys.sorted()
            }
        }
        var bfsQueue: [(String, Int)] = seeds.map { ($0, 0) }
        for s in seeds { depthByKey[s] = 0 }

        var qIdx = 0
        var relaxCounts: [String: Int] = [:]
        while qIdx < bfsQueue.count {
            let (nodeKey, depth) = bfsQueue[qIdx]
            qIdx += 1
            guard depth < maxDepth else { continue }
            for target in outgoing[nodeKey] ?? [] {
                let candidate = depth + 1
                let count = relaxCounts[target, default: 0]
                if count >= maxDepth { continue }
                if let current = depthByKey[target], current >= candidate { continue }
                depthByKey[target] = candidate
                relaxCounts[target] = count + 1
                bfsQueue.append((target, candidate))
            }
        }
        for key in scopedNodeKeys where depthByKey[key] == nil {
            depthByKey[key] = 0
        }

        // 4. Bucket by column and sort deterministically.
        var columns: [Int: [String]] = [:]
        for key in scopedNodeKeys {
            columns[depthByKey[key] ?? 0, default: []].append(key)
        }
        let sortedColKeys = columns.keys.sorted()
        var nodes: [DispatchGraphNode] = []
        var maxRows = 1

        func metadata(for key: String) -> (name: String, host: String, pane: String, state: AgentState?, summary: String, isChild: Bool) {
            if let item = itemsByKey[key] {
                let name = item.displayName.isEmpty
                    ? (item.pane.windowName.isEmpty ? AgentRowView.displayPaneID(for: item.pane.paneID) : item.pane.windowName)
                    : item.displayName
                let host = item.pane.hostLabel.isEmpty ? item.pane.hostID : item.pane.hostLabel
                let summary = item.summary.isEmpty ? item.pane.hookMsg : item.plainSummary
                return (name, host, AgentRowView.displayPaneID(for: item.pane.paneID), item.state, summary, item.isSpawnedChildAgent)
            }
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            let host = parts.first ?? ""
            let rawPane = parts.count > 1 ? parts[1] : key
            let short = AgentRowView.displayPaneID(for: rawPane)
            return (short, host, short, nil, "", false)
        }

        for col in sortedColKeys {
            let keys = (columns[col] ?? []).sorted { a, b in
                if a == rootFocusKey { return true }
                if b == rootFocusKey { return false }
                let ma = metadata(for: a)
                let mb = metadata(for: b)
                let pa = ma.state?.priority ?? 9
                let pb = mb.state?.priority ?? 9
                if pa != pb { return pa < pb }
                return ma.name < mb.name
            }
            maxRows = max(maxRows, keys.count)
            for (rowIdx, key) in keys.enumerated() {
                let m = metadata(for: key)
                let x = padding + CGFloat(col) * (nodeWidth + colGap)
                let y = padding + CGFloat(rowIdx) * (nodeHeight + rowGap)
                nodes.append(DispatchGraphNode(
                    id: key,
                    item: itemsByKey[key],
                    displayName: m.name,
                    hostLabel: m.host,
                    shortPaneID: m.pane,
                    state: m.state,
                    summary: m.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                    isSpawnedChild: m.isChild,
                    isRootFocus: key == rootFocusKey,
                    column: col,
                    row: rowIdx,
                    frame: CGRect(x: x, y: y, width: nodeWidth, height: nodeHeight)
                ))
            }
        }

        let colCount = max(1, (sortedColKeys.last ?? 0) + 1)
        let canvasWidth = padding * 2 + CGFloat(colCount) * nodeWidth + CGFloat(max(0, colCount - 1)) * colGap
        let canvasHeight = padding * 2 + CGFloat(maxRows) * nodeHeight + CGFloat(max(0, maxRows - 1)) * rowGap
        return DispatchGraphSnapshot(
            nodes: nodes,
            edges: scopedEdges,
            canvasSize: CGSize(width: max(560, canvasWidth), height: max(260, canvasHeight))
        )
    }
}

// MARK: - Observable Model

@MainActor
@Observable
public final class DispatchGraphModel {
    public var allItems: [AgentItem]
    public var dispatches: [AxonDispatchEdge]
    public var rootFocusKey: String?
    public var scopeToFocus: Bool
    public var onlyActive: Bool = false
    public var selectedNodeKey: String?
    public var isLoading: Bool = false
    public var errorMessage: String?

    public init(
        allItems: [AgentItem] = [],
        dispatches: [AxonDispatchEdge] = [],
        rootFocusKey: String? = nil
    ) {
        self.allItems = allItems
        self.dispatches = dispatches
        self.rootFocusKey = rootFocusKey
        self.scopeToFocus = rootFocusKey != nil
        self.selectedNodeKey = rootFocusKey
        ensureValidSelection()
    }

    public var snapshot: DispatchGraphSnapshot {
        DispatchGraphLayout.build(
            items: allItems,
            dispatches: dispatches,
            rootFocusKey: scopeToFocus ? rootFocusKey : nil,
            onlyActive: onlyActive
        )
    }

    public var selectedNode: DispatchGraphNode? {
        let snap = snapshot
        if let selectedNodeKey, let hit = snap.nodes.first(where: { $0.id == selectedNodeKey }) {
            return hit
        }
        return snap.nodes.first
    }

    public func update(items: [AgentItem], dispatches: [AxonDispatchEdge]) {
        self.allItems = items
        self.dispatches = dispatches
        ensureValidSelection()
    }

    public func ensureValidSelection() {
        let snap = snapshot
        if let selectedNodeKey, snap.nodes.contains(where: { $0.id == selectedNodeKey }) {
            return
        }
        selectedNodeKey = snap.nodes.first?.id
    }

    public func moveSelection(dx: Int, dy: Int) {
        let snap = snapshot
        guard !snap.nodes.isEmpty else {
            selectedNodeKey = nil
            return
        }
        guard let current = selectedNode else {
            selectedNodeKey = snap.nodes.first?.id
            return
        }
        if dx != 0 {
            let cols = Array(Set(snap.nodes.map(\.column))).sorted()
            guard let colIdx = cols.firstIndex(of: current.column) else { return }
            let nextColIdx = min(max(colIdx + dx, 0), cols.count - 1)
            let targetCol = cols[nextColIdx]
            let candidates = snap.nodes.filter { $0.column == targetCol }.sorted { $0.row < $1.row }
            if let closest = candidates.min(by: { abs($0.row - current.row) < abs($1.row - current.row) }) {
                selectedNodeKey = closest.id
            }
        } else if dy != 0 {
            let candidates = snap.nodes.filter { $0.column == current.column }.sorted { $0.row < $1.row }
            guard let rowIdx = candidates.firstIndex(where: { $0.id == current.id }) else { return }
            let nextIdx = min(max(rowIdx + dy, 0), candidates.count - 1)
            selectedNodeKey = candidates[nextIdx].id
        }
    }
}

// MARK: - Frosted-Glass Graph Overlay View

public struct DispatchGraphOverlayView: View {
    public let model: DispatchGraphModel
    public let palette: NekoxThemePalette
    public let onJump: (String) -> Void
    public let onPullSplit: (String) -> Void
    public let onRefresh: () -> Void
    public let onDismiss: () -> Void

    public init(
        model: DispatchGraphModel,
        palette: NekoxThemePalette,
        onJump: @escaping (String) -> Void,
        onPullSplit: @escaping (String) -> Void,
        onRefresh: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.model = model
        self.palette = palette
        self.onJump = onJump
        self.onPullSplit = onPullSplit
        self.onRefresh = onRefresh
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let snap = model.snapshot
        OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onDismiss) {
            OverlayGlassCard(palette: palette, cornerRadius: 14) {
                VStack(spacing: 0) {
                    header(nodeCount: snap.nodes.count, edgeCount: snap.edges.count)
                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    legendBar
                    Divider().overlay(palette.borderSubtle.swiftUIColor.opacity(0.6))

                    if snap.nodes.isEmpty {
                        emptyState
                    } else if snap.edges.isEmpty && snap.nodes.count == 1, let sole = snap.nodes.first {
                        isolatedFocusView(node: sole)
                    } else {
                        graphCanvas(snapshot: snap)
                    }

                    Divider().overlay(palette.borderSubtle.swiftUIColor)
                    footer
                }
            }
            .frame(maxWidth: 960, maxHeight: 620)
            .padding(24)
        }
    }

    private func header(nodeCount: Int, edgeCount: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)

            Text(L10n.s("Agent 派单关系画板", "Agent Dispatch Graph"))
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)

            Text("\(nodeCount) · \(edgeCount)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.textMuted.swiftUIColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(palette.isDark ? 0.10 : 0.06))
                )

            Spacer()

            if model.rootFocusKey != nil {
                togglePill(
                    label: model.scopeToFocus
                        ? L10n.s("当前相关", "Focused")
                        : L10n.s("全局图谱", "All"),
                    active: model.scopeToFocus
                ) {
                    model.scopeToFocus.toggle()
                    model.ensureValidSelection()
                }
            }

            togglePill(
                label: model.onlyActive
                    ? L10n.s("仅进行中", "Active Only")
                    : L10n.s("全部记录", "All Edges"),
                active: model.onlyActive
            ) {
                model.onlyActive.toggle()
                model.ensureValidSelection()
            }

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(palette.isDark ? 0.09 : 0.05))
                    )
            }
            .buttonStyle(.plain)
            .help(L10n.s("刷新派单关系 (r)", "Refresh Dispatches (r)"))

            Button(action: onDismiss) {
                OverlayKeycap("Esc", palette: palette)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func togglePill(label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(
                    active
                        ? palette.borderFocusSidebar.swiftUIColor
                        : palette.textSecondary.swiftUIColor
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            active
                                ? palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.22 : 0.13)
                                : Color.primary.opacity(palette.isDark ? 0.08 : 0.05)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private var legendBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Rectangle()
                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(0.85))
                    .frame(width: 18, height: 1.5)
                Text(L10n.s("派生子 Agent", "Spawned Child"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            HStack(spacing: 5) {
                Rectangle()
                    .stroke(
                        palette.textSecondary.swiftUIColor.opacity(0.85),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
                    .frame(width: 18, height: 1)
                Text(L10n.s("跨窗口派单", "Peer Dispatch"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textSecondary.swiftUIColor)
            }
            Spacer()
            statusLegendDot(color: palette.stateDanger.swiftUIColor, label: L10n.s("待确认", "Confirm"))
            statusLegendDot(color: palette.stateRunning.swiftUIColor, label: L10n.s("运行", "Working"))
            statusLegendDot(color: palette.stateDone.swiftUIColor, label: L10n.s("未读", "Unread"))
            if model.isLoading {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private func statusLegendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
    }

    private func graphCanvas(snapshot: DispatchGraphSnapshot) -> some View {
        let map = snapshot.nodesByID
        return ScrollView([.horizontal, .vertical], showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                dotGrid(size: snapshot.canvasSize)

                Canvas { context, _ in
                    for edge in snapshot.edges {
                        guard let fromNode = map[edge.fromKey], let toNode = map[edge.toKey] else { continue }
                        let start = CGPoint(x: fromNode.frame.maxX, y: fromNode.frame.midY)
                        let end = CGPoint(x: toNode.frame.minX, y: toNode.frame.midY)
                        let sameOrBack = end.x <= start.x
                        let dx = sameOrBack ? 56 : max(36, (end.x - start.x) * 0.5)
                        let c1 = CGPoint(x: start.x + dx, y: start.y)
                        let c2 = CGPoint(x: end.x - dx, y: end.y)

                        var path = Path()
                        path.move(to: start)
                        path.addCurve(to: end, control1: c1, control2: c2)

                        let strokeColor: Color = {
                            if toNode.state == .waiting { return palette.stateDanger.swiftUIColor.opacity(0.90) }
                            if toNode.state == .running { return palette.stateRunning.swiftUIColor.opacity(0.85) }
                            if toNode.state == .done { return palette.stateDone.swiftUIColor.opacity(0.82) }
                            return edge.kind == .spawned
                                ? palette.borderFocusSidebar.swiftUIColor.opacity(0.72)
                                : palette.textSecondary.swiftUIColor.opacity(0.55)
                        }()

                        let style: StrokeStyle = edge.kind == .spawned
                            ? StrokeStyle(lineWidth: 1.75, lineCap: .round)
                            : StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 4])
                        context.stroke(path, with: .color(strokeColor), style: style)

                        // Arrowhead
                        let arrowLen: CGFloat = 6.5
                        var arrow = Path()
                        arrow.move(to: end)
                        arrow.addLine(to: CGPoint(x: end.x - arrowLen, y: end.y - 3.6))
                        arrow.addLine(to: CGPoint(x: end.x - arrowLen, y: end.y + 3.6))
                        arrow.closeSubpath()
                        context.fill(arrow, with: .color(strokeColor))
                    }
                }
                .frame(width: snapshot.canvasSize.width, height: snapshot.canvasSize.height)
                .allowsHitTesting(false)

                ForEach(snapshot.edges) { edge in
                    if !edge.headline.isEmpty,
                       let fromNode = map[edge.fromKey],
                       let toNode = map[edge.toKey]
                    {
                        let midX = (fromNode.frame.maxX + toNode.frame.minX) * 0.5
                        let midY = (fromNode.frame.midY + toNode.frame.midY) * 0.5
                        Text(edge.headline)
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                            .foregroundStyle(palette.textSecondary.swiftUIColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.bgSidebar.swiftUIColor.opacity(palette.isDark ? 0.90 : 0.92))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(palette.borderSubtle.swiftUIColor, lineWidth: 0.5)
                            )
                            .frame(maxWidth: 132)
                            .position(x: midX, y: midY)
                            .allowsHitTesting(false)
                    }
                }

                ForEach(snapshot.nodes) { node in
                    nodeCard(node, isSelected: node.id == model.selectedNode?.id)
                        .frame(width: node.frame.width, height: node.frame.height)
                        .position(x: node.frame.midX, y: node.frame.midY)
                }
            }
            .frame(width: snapshot.canvasSize.width, height: snapshot.canvasSize.height)
        }
        .frame(maxWidth: .infinity, minHeight: 280, maxHeight: 460)
    }

    private func dotGrid(size: CGSize) -> some View {
        Canvas { context, _ in
            let step: CGFloat = 20
            let dotColor = palette.textMuted.swiftUIColor.opacity(palette.isDark ? 0.16 : 0.14)
            var y: CGFloat = 10
            while y < size.height {
                var x: CGFloat = 10
                while x < size.width {
                    context.fill(
                        Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                        with: .color(dotColor)
                    )
                    x += step
                }
                y += step
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func nodeCard(_ node: DispatchGraphNode, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let accent: Color = {
            if node.state == .waiting { return palette.stateDanger.swiftUIColor }
            if node.state == .running { return palette.stateRunning.swiftUIColor }
            if node.state == .done { return palette.stateDone.swiftUIColor }
            if isSelected { return palette.borderFocusSidebar.swiftUIColor }
            return palette.borderSubtle.swiftUIColor
        }()

        return HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.82))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(palette.isDark ? 0.12 : 0.06), lineWidth: 0.5)
                    )
                if let item = node.item {
                    ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette)
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                }
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Text(node.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(node.isLive ? palette.textPrimary.swiftUIColor : palette.textMuted.swiftUIColor)
                        .lineLimit(1)
                    if node.isSpawnedChild {
                        Text(L10n.s("子", "child"))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(palette.borderFocusSidebar.swiftUIColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.borderFocusSidebar.swiftUIColor.opacity(palette.isDark ? 0.20 : 0.12))
                            )
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 5) {
                    if let state = node.state {
                        AgentStatusGlyph(state: state, palette: palette, size: 10)
                    }
                    Text("\(node.hostLabel)·\(node.shortPaneID)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .lineLimit(1)
                    if !node.isLive {
                        Text(L10n.s("已关闭", "closed"))
                            .font(.system(size: 9))
                            .foregroundStyle(palette.textMuted.swiftUIColor)
                    }
                }

                if !node.summary.isEmpty {
                    Text(node.summary)
                        .font(.system(size: 9.5))
                        .foregroundStyle(
                            node.state == .waiting
                                ? palette.stateDanger.swiftUIColor
                                : palette.textMuted.swiftUIColor
                        )
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if node.isLive, node.item?.isWorker != true {
                Button {
                    onPullSplit(node.id)
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.textSecondary.swiftUIColor)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(palette.isDark ? 0.08 : 0.05))
                        )
                }
                .buttonStyle(.plain)
                .help(L10n.s("拉入当前分屏并排 (v)", "Pull into Split (v)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            shape.fill(
                palette.isDark
                    ? Color.white.opacity(isSelected ? 0.14 : 0.075)
                    : Color.white.opacity(isSelected ? 0.90 : 0.72)
            )
        )
        .overlay(
            shape.strokeBorder(
                accent.opacity(isSelected ? 0.95 : (node.state == .waiting ? 0.72 : 0.42)),
                lineWidth: isSelected ? 1.6 : (node.state == .waiting ? 1.25 : 0.75)
            )
        )
        .shadow(
            color: Color.black.opacity(palette.isDark ? 0.34 : (isSelected ? 0.14 : 0.07)),
            radius: isSelected ? 8 : 4,
            x: 0,
            y: isSelected ? 3 : 1.5
        )
        .contentShape(shape)
        .onTapGesture {
            model.selectedNodeKey = node.id
            if node.isLive {
                onJump(node.id)
            }
        }
    }

    private func isolatedFocusView(node: DispatchGraphNode) -> some View {
        VStack(spacing: 14) {
            nodeCard(node, isSelected: true)
                .frame(width: DispatchGraphLayout.nodeWidth, height: DispatchGraphLayout.nodeHeight)
            Text(L10n.s("该 Agent 暂无派生子 Agent 或派单记录", "No spawned children or dispatch edges for this agent yet"))
                .font(.system(size: 12))
                .foregroundStyle(palette.textMuted.swiftUIColor)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding(24)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(palette.textMuted.swiftUIColor)
            Text(L10n.s("暂无 Agent 派单关系", "No Agent Dispatch Edges Yet"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
            Text(L10n.s(
                "通过 Axon 子 Agent 派生（axon new/run）或跨窗口派单（axon dispatch）发起协作后，关系图会在此实时展示。",
                "Spawn child agents or send cross-pane dispatches via Axon to see the live graph here."
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.textMuted.swiftUIColor)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.stateDanger.swiftUIColor)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding(28)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            hint("h/j/k/l", L10n.s("移动", "Move"))
            hint("↵", L10n.s("跳转", "Jump"))
            hint("v", L10n.s("拉入分屏", "Pull Split"))
            hint("r", L10n.s("刷新", "Refresh"))
            Spacer()
            hint("Esc", L10n.s("关闭", "Close"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.bgHeader.swiftUIColor.opacity(0.65))
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            OverlayKeycap(key, palette: palette)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
    }
}
