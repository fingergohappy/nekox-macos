import Foundation
import Observation
import SwiftUI

// MARK: - Layout

/// An agent in the graph, or one that is closed and only known from the task it got.
public struct DispatchGraphNode: Sendable, Equatable, Identifiable {
    public let id: String
    public let parentID: String?
    public let item: AgentItem?
    public let title: String
    /// The task it got from its parent, or what it asks the user.
    public let detail: String
    public let column: Int
    public let frame: CGRect

    public var isLive: Bool { item != nil }
}

public struct DispatchGraphSnapshot: Sendable, Equatable {
    /// From top to bottom, each parent before its children.
    public var nodes: [DispatchGraphNode] = []
    public var canvasSize: CGSize = .zero
    /// How many closed agents belong here, whether they are shown or not.
    public var closedCount = 0
}

/// Who opened whom, as trees from left to right. As in the sidebar, a message between two windows of the user
/// makes neither a child of the other.
public enum DispatchGraphLayout {
    static let nodeSize = CGSize(width: 252, height: 52)
    static let columnGap: CGFloat = 44
    static let rowGap: CGFloat = 10
    static let treeGap: CGFloat = 24
    static let padding: CGFloat = 22

    public static func build(
        items: [AgentItem],
        dispatches: [AxonDispatchEdge],
        focusKey: String? = nil,
        showsClosed: Bool = false
    ) -> DispatchGraphSnapshot {
        let live = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let openers = AppState.openers(of: items)
        let tasks = Dictionary(grouping: dispatches.filter { !$0.isInternalReply }.sorted { $0.createdAt < $1.createdAt }, by: \.targetPaneKey)

        func host(of key: String) -> Substring { key.prefix { $0 != ":" } }
        let hosts = Set(live.keys.map(host))
        // Who opened a closed agent isn't known any more. The first one to send it a task is most likely the one.
        // Nothing is known about a window on a host that is offline.
        let closed = tasks.values.compactMap(\.first)
            .filter { live[$0.targetPaneKey] == nil && $0.senderPaneKey != $0.targetPaneKey && hosts.contains(host(of: $0.targetPaneKey)) }
            .sorted { ($0.createdAt, $0.targetPaneKey) > ($1.createdAt, $1.targetPaneKey) }

        let agents = items.filter { $0.provider.isAgent && live[$0.key] == $0 }
        let closedKeys = Set(closed.map(\.targetPaneKey))
        let parents = openers.filter { live[$0.value] != nil || closedKeys.contains($0.value) }
            .merging(closed.map { ($0.targetPaneKey, $0.senderPaneKey) }, uniquingKeysWith: { first, _ in first })
        let keys = agents.map(\.key) + closed.map(\.targetPaneKey)
        let children = Dictionary(grouping: keys.filter { parents[$0] != nil }, by: { parents[$0] ?? "" })

        var isWaiting: [String: Bool] = [:]
        func waits(_ key: String, below path: Set<String> = []) -> Bool {
            if let known = isWaiting[key] { return known }
            guard !path.contains(key) else { return false }
            let result = live[key]?.state == .waiting
                || (children[key] ?? []).contains { waits($0, below: path.union([key])) }
            isWaiting[key] = result
            return result
        }
        /// What waits for the user is on top. The rest keeps its order, so that nothing moves while the user looks.
        func sorted(_ keys: [String]) -> [String] {
            keys.filter { waits($0) } + keys.filter { !waits($0) }
        }

        /// A closed agent stays where one it opened is still there: without it that one would lose its place.
        func isShown(_ key: String, below path: Set<String> = []) -> Bool {
            guard live[key] == nil, !showsClosed else { return true }
            return !path.contains(key) && (children[key] ?? []).contains { isShown($0, below: path.union([key])) }
        }

        // Agents that opened each other in a circle have no root, so the first one is.
        var tree: [String: String] = [:]
        func claim(_ key: String, root: String) {
            guard tree[key] == nil else { return }
            tree[key] = root
            for child in children[key] ?? [] { claim(child, root: root) }
        }
        var roots: [String] = []
        for key in agents.map(\.key).filter({ parents[$0] == nil }) + agents.map(\.key) where tree[key] == nil {
            roots.append(key)
            claim(key, root: key)
        }

        let focus = focusKey.flatMap { tree[$0] }
        let shown = sorted(roots).filter { root in
            if let focus { return root == focus }
            return (children[root] ?? []).contains { isShown($0) }
        }

        var snapshot = DispatchGraphSnapshot()
        snapshot.closedCount = closed.count { edge in
            tree[edge.targetPaneKey].map { focus == nil || $0 == focus } ?? false
        }
        var placed = Set<String>()
        var y = padding
        var columns = 0

        func place(_ key: String, parent: String?, column: Int) {
            guard placed.insert(key).inserted else { return }
            columns = max(columns, column + 1)
            let item = live[key]
            let task = tasks[key]?.last { $0.senderPaneKey == parent }?.headline.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let paneID = String(key.drop { $0 != ":" }.dropFirst())
            let question = item?.state == .waiting ? item?.plainSummary ?? "" : ""
            snapshot.nodes.append(DispatchGraphNode(
                id: key,
                parentID: parent,
                item: item,
                title: item?.displayName ?? (task.isEmpty ? paneID : task),
                detail: item == nil ? "" : question.isEmpty ? task : question,
                column: column,
                frame: CGRect(
                    origin: CGPoint(x: padding + CGFloat(column) * (nodeSize.width + columnGap), y: y),
                    size: nodeSize
                )
            ))
            let top = y
            for child in sorted(children[key] ?? []) where isShown(child) {
                place(child, parent: key, column: column + 1)
            }
            // The first child is beside its parent, and the next one below everything under the first.
            if y == top { y += nodeSize.height + rowGap }
        }
        for root in shown {
            if !snapshot.nodes.isEmpty { y += treeGap - rowGap }
            place(root, parent: nil, column: 0)
        }

        if !snapshot.nodes.isEmpty {
            snapshot.canvasSize = CGSize(
                width: padding * 2 + CGFloat(columns) * nodeSize.width + CGFloat(columns - 1) * columnGap,
                height: y - rowGap + padding
            )
        }
        return snapshot
    }
}

// MARK: - Model

@MainActor
@Observable
public final class DispatchGraphModel {
    /// The agent the user comes from. Nil when that is a shell or closed, and then there is only the whole graph.
    public private(set) var focusKey: String?
    public private(set) var snapshot = DispatchGraphSnapshot()
    public var selectedNodeKey: String?
    public var isLoading = false
    public var errorMessage: String?

    public var scopeToFocus: Bool {
        didSet { rebuild() }
    }

    public var showsClosed = false {
        didSet { rebuild() }
    }

    @ObservationIgnored private let origin: String?
    @ObservationIgnored private var items: [AgentItem]
    @ObservationIgnored private var dispatches: [AxonDispatchEdge]

    public init(
        allItems: [AgentItem] = [],
        dispatches: [AxonDispatchEdge] = [],
        focusKey: String? = nil,
        scopeToFocus: Bool = false
    ) {
        origin = focusKey
        items = allItems
        self.dispatches = dispatches
        self.scopeToFocus = scopeToFocus
        selectedNodeKey = focusKey
        rebuild()
    }

    public var selectedNode: DispatchGraphNode? {
        snapshot.nodes.first { $0.id == selectedNodeKey }
    }

    public func update(items: [AgentItem], dispatches: [AxonDispatchEdge]) {
        self.items = items
        self.dispatches = dispatches
        rebuild()
    }

    private func rebuild() {
        let focus = items.first { $0.key == origin && $0.provider.isAgent }?.key
        if focus != focusKey { focusKey = focus }
        let next = DispatchGraphLayout.build(
            items: items, dispatches: dispatches, focusKey: scopeToFocus ? focusKey : nil, showsClosed: showsClosed
        )
        if next != snapshot { snapshot = next }
        guard selectedNode == nil else { return }
        selectedNodeKey = (next.nodes.first { $0.id == focusKey } ?? next.nodes.first)?.id
    }

    /// Left is the agent that opened this one, right the first one it opened.
    /// Up and down stay in the column, and go on further left where it ends.
    public func moveSelection(dx: Int, dy: Int) {
        guard let current = selectedNode else {
            selectedNodeKey = snapshot.nodes.first?.id
            return
        }
        let next: DispatchGraphNode? = if dx < 0 {
            snapshot.nodes.first { $0.id == current.parentID }
        } else if dx > 0 {
            snapshot.nodes.first { $0.parentID == current.id }
        } else {
            snapshot.nodes
                .filter { $0.column <= current.column && ($0.frame.minY - current.frame.minY) * CGFloat(dy) > 0 }
                .min { a, b in
                    if (a.column == current.column) != (b.column == current.column) { return a.column == current.column }
                    let first = abs(a.frame.minY - current.frame.minY), second = abs(b.frame.minY - current.frame.minY)
                    return first == second ? a.column > b.column : first < second
                }
        }
        if let next { selectedNodeKey = next.id }
    }
}

// MARK: - View

public struct DispatchGraphOverlayView: View {
    public let model: DispatchGraphModel
    public let palette: NekoxThemePalette
    public let onJump: (String) -> Void
    public let onPullSplit: (String) -> Void
    public let onRefresh: () -> Void
    public let onDismiss: () -> Void

    /// Header, footer and the lines between them and the graph.
    private static let chromeHeight: CGFloat = 86
    /// Below this the names are too small to read, so a wider graph scrolls.
    private static let minScale: CGFloat = 0.75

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
        GeometryReader { proxy in
            let canvas = model.snapshot.canvasSize
            let room = CGSize(width: max(320, proxy.size.width - 48), height: max(120, proxy.size.height - 48 - Self.chromeHeight))
            let scale = canvas.width > 0 ? min(1, max(Self.minScale, room.width / canvas.width)) : 1
            let width = min(room.width, max(600, canvas.width * scale))
            OverlayBackdrop(palette: palette, alignment: .center, onDismiss: onDismiss) {
                OverlayGlassCard(palette: palette) {
                    VStack(spacing: 0) {
                        header
                        OverlayDivider(palette: palette)
                        if model.snapshot.nodes.isEmpty {
                            OverlayEmptyText(L10n.s("还没有派单", "No Dispatches Yet"), palette: palette)
                                .frame(maxWidth: .infinity)
                                .frame(height: min(room.height, 200))
                        } else {
                            graph(scale: scale, width: width)
                                .frame(height: min(room.height, canvas.height * scale))
                        }
                        footer
                    }
                }
                .frame(width: width)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            OverlayIconTile(systemName: "point.3.connected.trianglepath.dotted", palette: palette)
            Text(L10n.s("派单关系", "Dispatch Graph"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
            if model.isLoading {
                ProgressView().controlSize(.mini)
            } else if let error = model.errorMessage, !error.isEmpty {
                Button(action: onRefresh) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.stateDanger.swiftUIColor)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(error)
                .accessibilityLabel(error)
            }
            Spacer(minLength: 0)
            if model.focusKey != nil {
                OverlayChoice(
                    titles: [L10n.s("当前", "Current"), L10n.s("全部", "All")],
                    selected: model.scopeToFocus ? 0 : 1,
                    palette: palette
                ) { model.scopeToFocus = $0 == 0 }
                    .frame(width: 124)
            }
            if model.snapshot.closedCount > 0 {
                OverlayChoice(
                    titles: [L10n.s("已关闭", "Closed") + " \(model.snapshot.closedCount)"],
                    selected: model.showsClosed ? 0 : -1,
                    palette: palette
                ) { _ in model.showsClosed.toggle() }
                    .frame(width: 92)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private func graph(scale: CGFloat, width: CGFloat) -> some View {
        let snapshot = model.snapshot
        let size = CGSize(width: snapshot.canvasSize.width * scale, height: snapshot.canvasSize.height * scale)
        return ScrollViewReader { reader in
            ScrollView(size.width > width ? [.horizontal, .vertical] : .vertical) {
                ZStack(alignment: .topLeading) {
                    DispatchGraphLines(snapshot: snapshot, scale: scale, color: palette.textMuted.swiftUIColor.opacity(0.55))
                        .equatable()
                    ForEach(snapshot.nodes) { node in
                        DispatchGraphCard(node: node, scale: scale, isSelected: node.id == model.selectedNodeKey, palette: palette) {
                            model.selectedNodeKey = node.id
                            if node.isLive { onJump(node.id) }
                        }
                        .equatable()
                        .frame(width: node.frame.width * scale, height: node.frame.height * scale)
                        // Not by padding: that would belong to the card, and scrolling to it would lead nowhere.
                        .alignmentGuide(.leading) { _ in -node.frame.minX * scale }
                        .alignmentGuide(.top) { _ in -node.frame.minY * scale }
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .frame(minWidth: width)
            }
            .task { if let key = model.selectedNodeKey { reader.scrollTo(key) } }
            .onChange(of: model.selectedNodeKey) { _, key in
                if let key { reader.scrollTo(key) }
            }
        }
    }

    private var footer: some View {
        OverlayFooter(hints: [
            .init("↵", L10n.s("打开", "Open")),
            .init("h j k l", L10n.s("移动", "Move")),
            .init("v", L10n.s("拉入当前窗口", "Pull into This Window")),
        ], palette: palette)
    }
}

/// The lines from each agent to those it opened. Nothing in them depends on what is selected.
private struct DispatchGraphLines: View, Equatable {
    /// A single picture of a long graph would be larger than the graphics card can hold.
    private static let partHeight: CGFloat = 2000

    let snapshot: DispatchGraphSnapshot
    let scale: CGFloat
    let color: Color

    var body: some View {
        let path = path
        let height = snapshot.canvasSize.height * scale
        VStack(spacing: 0) {
            ForEach(0 ..< Int((height / Self.partHeight).rounded(.up)), id: \.self) { part in
                let top = CGFloat(part) * Self.partHeight
                Canvas { context, _ in
                    context.translateBy(x: 0, y: -top)
                    context.stroke(path, with: .color(color), lineWidth: 1.25)
                }
                .frame(height: min(Self.partHeight, height - top))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var path: Path {
        let frames = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.id, $0.frame) })
        var path = Path()
        for node in snapshot.nodes {
            guard let parent = node.parentID.flatMap({ frames[$0] }) else { continue }
            let start = CGPoint(x: parent.maxX, y: parent.midY), end = CGPoint(x: node.frame.minX, y: node.frame.midY)
            path.move(to: start)
            if end.y > start.y {
                let corner = CGPoint(x: (start.x + end.x) / 2, y: end.y)
                path.addLine(to: CGPoint(x: corner.x, y: start.y))
                path.addArc(tangent1End: corner, tangent2End: end, radius: 8)
            }
            path.addLine(to: end)
        }
        return path.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

/// Only the cards whose content changed are drawn again when the selection moves.
private struct DispatchGraphCard: View, Equatable {
    let node: DispatchGraphNode
    let scale: CGFloat
    let isSelected: Bool
    let palette: NekoxThemePalette
    let onTap: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.node == b.node && a.scale == b.scale && a.isSelected == b.isSelected && a.palette == b.palette
    }

    var body: some View {
        let isWaiting = node.item?.state == .waiting
        let shape = RoundedRectangle(cornerRadius: 10 * scale, style: .continuous)
        return HStack(spacing: 9 * scale) {
            Group {
                if let item = node.item {
                    ProviderIconView(kind: SidebarIconKind.resolve(for: item), palette: palette, status: AgentStatus(item))
                        .ring(of: AgentStatus(item), palette, cornerRadius: 5.5, isWorker: item.isWorker)
                } else {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.textMuted.swiftUIColor)
                        .frame(width: 20, height: 20)
                }
            }
            .scaleEffect(scale)
            .frame(width: 20 * scale)

            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(node.title)
                    .font(.system(size: 12.5 * scale, weight: node.isLive ? .semibold : .regular))
                    .foregroundStyle((node.isLive ? palette.textPrimary : palette.textSecondary).swiftUIColor)
                if !node.detail.isEmpty {
                    Text(node.detail)
                        .font(.system(size: 11 * scale))
                        .foregroundStyle((isWaiting ? palette.readable(palette.stateDanger) : palette.textSecondary).swiftUIColor)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let item = node.item {
                VStack(alignment: .trailing, spacing: 4 * scale) {
                    AgentStatusCat(status: AgentStatus(item), palette: palette, size: 14 * scale)
                    if let started = item.pane.startedAt {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            Text(AgentRowView.openFor(since: started, now: context.date))
                                .font(.system(size: 10 * scale, design: .monospaced))
                                .foregroundStyle(palette.textSecondary.swiftUIColor)
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, 11 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill((isSelected ? palette.bgSelected : palette.isDark ? palette.bgElevated : palette.bgTerminal).swiftUIColor))
        .overlay(shape.strokeBorder(
            (isSelected ? palette.borderFocusSidebar : isWaiting ? palette.stateDanger : palette.borderSubtle).swiftUIColor
                .opacity(isSelected || !isWaiting ? 1 : 0.6),
            lineWidth: isSelected ? 1.5 : 1
        ))
        .opacity(node.isLive ? 1 : 0.7)
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        .help([node.title, node.detail].filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
