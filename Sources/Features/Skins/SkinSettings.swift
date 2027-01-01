import SwiftUI

struct SkinSettingsSection: View {
    let folder: SkinFolder
    /// The selected one, before all others have been read.
    let known: Skin?
    let selected: String
    let moves: Bool
    let isInCorner: Bool
    let palette: NekoxThemePalette
    let reader: SkinReader
    /// The closed window keeps its views.
    let isOwnWindow: (Any?) -> Bool
    let onSelect: (String) -> Void
    let onMove: (Bool) -> Void
    let onCorner: (Bool) -> Void
    @State private var found: [Skin]?
    /// Goes up each time that the user comes to the window: they may have changed the folder.
    @State private var visits = 0
    private var skins: [Skin] { found ?? [known].compactMap { $0 }.filter { !$0.id.isEmpty } }

    var body: some View {
        Section(L10n.s("角色皮肤", "Character Skin")) {
            VStack(alignment: .leading, spacing: 4) {
                Picker(L10n.s("皮肤", "Skin"), selection: Binding(get: { isOff ? SkinFolder.none : shown?.id ?? "" }, set: { onSelect($0) })) {
                    Text(L10n.s("黑猫", "Black Cat")).tag("")
                    Text(L10n.s("无", "None")).tag(SkinFolder.none)
                    ForEach(skins) { Text($0.name).tag($0.id) }
                }
                if let shown, !shown.author.isEmpty {
                    author(of: shown)
                        .font(.system(size: 11))
                }
            }
            // Without a character there is nothing for them to change.
            if !isOff {
                Toggle(L10n.s("终端右上角显示", "Show in the Corner of the Terminal"), isOn: Binding(get: { isInCorner }, set: { onCorner($0) }))
                if isInCorner { Toggle(L10n.s("动画", "Animation"), isOn: Binding(get: { moves }, set: { onMove($0) })) }
            }
            Button(L10n.s("打开文件夹", "Open Folder"), action: open)
        }
        .task(id: visits) {
            let all = await reader.all(in: folder)
            if !Task.isCancelled { found = all }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { if isOwnWindow($0.object) { visits += 1 } }
    }

    private func open() {
        try? FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        if let shown { NSWorkspace.shared.activateFileViewerSelecting([shown.folder]) } else { NSWorkspace.shared.open(folder.url) }
    }

    private var isOff: Bool { selected == SkinFolder.none }

    /// Nil for one that was taken out of the folder: then it is the cat.
    private var shown: Skin? { skins.first { $0.id == selected } }

    @ViewBuilder private func author(of skin: Skin) -> some View {
        if let link = skin.link {
            Link(skin.author, destination: link)
                .foregroundStyle(palette.readable(palette.borderFocusSidebar).swiftUIColor)
                .help(skin.license.isEmpty ? link.absoluteString : "\(link.absoluteString)\n\(skin.license)")
        } else {
            Text(skin.author)
                .foregroundStyle(palette.textSecondary.swiftUIColor)
        }
    }
}
