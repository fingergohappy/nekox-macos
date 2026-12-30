import Foundation

/// The tabs that have a theme of their own. All others have that of the app.
///
/// Nekox does not open its tabs again after a start. So the theme is written down for the panes of the tab, and a tab that opens
/// with one of them has it again.
@MainActor
public final class TabThemes {
    private struct State {
        var theme: ThemeSelection?
        /// Also those of the window that its host has not told of lately.
        var panes: Set<String>
        /// Those that the user has put side by side here. They are of this tab only as long as they are in it.
        var docked: Set<String> = []
    }

    /// Of the shells of Nekox itself. No host is named like this, while the tmux of this machine is "local".
    private static let local = "/shell:"

    private let fileURL: URL?
    /// By the key of the pane.
    private(set) var saved: [String: String] = [:]
    private var states: [UUID: State] = [:]
    /// What the user looks at in the theme picker. Without a theme: that of the app.
    private(set) var preview: (tabID: UUID, theme: ThemeSelection?)?
    /// The keys of all panes in the window of this one, also of those that have no terminal here yet.
    var panesOfWindow: (AgentItem) -> [String] = { [$0.key] }
    /// Whether its host says that this pane is in another window than the item. A host that is offline does not say so.
    var isInAnotherWindow: (_ pane: String, _ item: AgentItem) -> Bool = { _, _ in false }

    /// A missing or damaged file means that no tab has its own theme.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        saved = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var isInUse: Bool { preview != nil || !saved.isEmpty || states.values.contains { $0.theme != nil } }

    /// What the tab has, whatever the picker shows.
    func theme(of tab: ManagedTab) -> ThemeSelection? { states[tab.id]?.theme }

    func shownTheme(of tab: ManagedTab) -> ThemeSelection? {
        if let preview, preview.tabID == tab.id { return preview.theme }
        return theme(of: tab)
    }

    func set(_ theme: ThemeSelection?, for tab: ManagedTab, among tabs: [ManagedTab]) {
        preview = nil
        follow(tabs)
        let panes = states[tab.id]?.panes ?? []
        states[tab.id, default: State(panes: panes)].theme = theme
        var next = saved
        for pane in panes { next[pane] = theme?.configValue }
        save(next)
    }

    func showPreview(_ theme: ThemeSelection?, for tab: ManagedTab) { preview = (tab.id, theme) }
    func endPreview() { preview = nil }

    /// Panes come and go. One that comes into a tab gets the theme of the tab, and one that leaves it for another does not take it along.
    func follow(_ tabs: [ManagedTab]) {
        let shown = tabs.map { Set(terminals(of: $0)) }
        // The rest of the window can be in another tab.
        let elsewhere = shown.indices.map { index in shown.indices.reduce(into: Set<String>()) { if $1 != index { $0.formUnion(shown[$1]) } } }
        let panes = tabs.indices.map { index in keys(of: tabs[index]).filter { shown[index].contains($0) || !elsewhere[index].contains($0) } }
        var next = saved
        for (id, state) in states where !tabs.contains(where: { $0.id == id }) {
            for pane in state.panes where pane.hasPrefix(Self.local) { next[pane] = nil }
            states[id] = nil
        }
        // Those that left go first, because another tab may have them now. The others that are missing only have a host that is away.
        for (index, tab) in tabs.enumerated() {
            guard let state = states[tab.id], isSame(state, as: panes[index]) else { continue }
            for pane in state.panes.subtracting(panes[index]) {
                guard pane.hasPrefix(Self.local) || state.docked.contains(pane) || elsewhere[index].contains(pane) || tab.item.map({ isInAnotherWindow(pane, $0) }) == true else { continue }
                next[pane] = nil
                states[tab.id]?.panes.remove(pane)
            }
        }
        for (index, tab) in tabs.enumerated() where !panes[index].isEmpty {
            let state = states[tab.id].flatMap { isSame($0, as: panes[index]) ? $0 : nil }
            let theme = if let state { state.theme } else { panes[index].lazy.compactMap { next[$0] }.first.map(ThemeRegistry.resolveSelection) }
            for pane in panes[index] where state?.panes.contains(pane) != true { next[pane] = theme?.configValue }
            states[tab.id] = State(theme: theme, panes: (state?.panes ?? []).union(panes[index]), docked: tab.isDockedComposite ? shown[index] : [])
        }
        save(next)
    }

    /// Takes out the panes that are closed. `isGone` has to be sure of it: a host that is offline says nothing. One that is in a tab
    /// stays, because a new pane is there before its host tells of it.
    func forget(where isGone: (_ pane: String) -> Bool) {
        guard !saved.isEmpty else { return }
        let open = states.values.reduce(into: Set<String>()) { $0.formUnion($1.panes) }
        save(saved.filter { open.contains($0.key) || !isGone($0.key) })
    }

    /// The preview shows one window after another in the same tab.
    private func isSame(_ state: State, as panes: [String]) -> Bool {
        state.panes.isEmpty ? state.theme != nil : !state.panes.isDisjoint(with: panes)
    }

    /// The one that the tab is named after comes first.
    private func keys(of tab: ManagedTab) -> [String] {
        guard !tab.isDockedComposite, tab.kind != .localNative else { return terminals(of: tab) }
        var keys = tab.item.map { [$0.key] + panesOfWindow($0) } ?? []
        keys += terminals(of: tab)
        var seen: Set<String> = []
        return keys.filter { seen.insert($0).inserted }
    }

    private func terminals(of tab: ManagedTab) -> [String] {
        let slots = tab.themedSlots.compactMap { slot in
            guard let slot = slot as? any TmuxSlotHandle else { return Self.local + slot.id.uuidString }
            // It has no name yet.
            return (slot as? AxonTerminalSlot)?.isAwaitingPane == true ? nil : slot.target.key
        }
        return slots.isEmpty ? tab.item.map { [$0.key] } ?? [] : slots
    }

    private func save(_ next: [String: String]) {
        guard next != saved else { return }
        let before = saved
        saved = next
        func remote(_ themes: [String: String]) -> [String: String] { themes.filter { !$0.key.hasPrefix(Self.local) } }
        guard let fileURL, remote(before) != remote(next) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(remote(next)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension ManagedTab {
    /// The terminals that belong to the tab alone. The one of a preview is the pool's.
    var themedSlots: [any SurfaceSlotHandle] {
        if isDockedComposite { return Array(dockedSlots.values) }
        if kind == .localNative { return Array(localSlots.values) }
        return tmuxPaneSlots.isEmpty ? tmuxSlot.map { [$0] } ?? [] : Array(tmuxPaneSlots.values)
    }
}

extension ThemeRegistry {
    func palette(for tab: ManagedTab?) -> NekoxThemePalette {
        guard let tab, let theme = tabThemes.shownTheme(of: tab) else { return activePalette }
        return palette(theme)
    }

    /// The own one of a pane that is in no tab. Nil: it looks like all others.
    func ownPalette(ofPane key: String) -> NekoxThemePalette? { tabThemes.saved[key].map { palette(Self.resolveSelection(from: $0)) } }

    private func palette(_ theme: ThemeSelection) -> NekoxThemePalette {
        Self.palette(for: theme, systemIsDark: systemIsDark).applyingOverrides(customOverrides)
    }
}
