import SwiftUI

/// The page of the settings with Nekox, every machine with Axon, and what there is to update.
struct UpdatesSettingsSections: View {
    let updates: Updates?
    let isAutomatic: Bool
    let palette: NekoxThemePalette
    let onAutomatic: (Bool) -> Void
    let onOpenTerminal: (HostConfig, String) -> Void

    var body: some View {
        if let updates {
            let rows = updates.rows
            Section { ForEach(rows.prefix(1)) { row($0, updates) } }
            if rows.count > 1 { Section("Axon") { ForEach(rows.dropFirst()) { row($0, updates) } } }
        }
        Section {
            Toggle(L10n.s("自动检查更新", "Check for updates automatically"), isOn: Binding(get: { isAutomatic }, set: { onAutomatic($0) }))
            if let updates { lastCheck(updates) }
        }
        .task(id: updates?.online) { await updates?.look() }
    }

    private func lastCheck(_ updates: Updates) -> some View {
        LabeledContent(L10n.s("上次检查", "Last checked")) {
            HStack(spacing: 8) {
                if updates.hasCheckFailed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(palette.readable(palette.stateWaiting).swiftUIColor)
                        .help(L10n.s("这次没有查到", "This check has failed"))
                        .accessibilityLabel(L10n.s("这次没有查到", "This check has failed"))
                }
                Text(updates.lastCheck.map(Self.text) ?? "—").foregroundStyle(palette.textSecondary.swiftUIColor)
                Button { Task { await updates.check() } } label: {
                    Group {
                        if updates.isChecking { UpdatesSpinner(size: 12, color: palette.textSecondary.swiftUIColor) } else { Image(systemName: "arrow.clockwise") }
                    }
                    .font(.system(size: 11, weight: .medium)).frame(width: 14, height: 14)
                }
                .buttonStyle(.bordered)
                .disabled(updates.isChecking)
                .help(L10n.s("检查更新", "Check for Updates"))
                .accessibilityLabel(L10n.s("检查更新", "Check for Updates"))
            }
        }
    }

    /// Today or yesterday by their names.
    static func text(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.shared.locale
        (formatter.dateStyle, formatter.timeStyle) = (.medium, .short)
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }

    private func row(_ row: Updates.Row, _ updates: Updates) -> some View {
        let isOff = row.state == .offline
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                emblem(row.host).opacity(isOff ? 0.45 : 1)
                Text(row.name).font(.system(size: 13, weight: .medium)).foregroundStyle((isOff ? palette.textSecondary : palette.textPrimary).swiftUIColor)
                    .lineLimit(1)
                if let tag = row.tag { Text(tag).font(.system(size: 11)).foregroundStyle(palette.textSecondary.swiftUIColor) }
                Spacer(minLength: 8)
                version(row)
                trailing(row, updates).frame(width: 74, alignment: .trailing)
            }
            .frame(minHeight: 24)
            if case let .failed(failure) = row.state {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    Text(failure.text(running: row.version)).font(.system(size: 11.5))
                }
                .foregroundStyle(palette.readable(palette.stateDanger).swiftUIColor)
                .padding(.leading, 31)
                .help(failure.detail)
                .accessibilityElement(children: .combine)
            }
            if case let .command(command) = row.state, let host = row.host { commandLine(command, host).padding(.leading, 31) }
        }
    }

    @ViewBuilder
    private func emblem(_ host: HostConfig?) -> some View {
        if let host {
            let style = HostIconStyle.resolve(for: host)
            RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(style.tintColor(palette: palette).opacity(0.16)).frame(width: 22, height: 22)
                .overlay(Image(systemName: style.symbolName).symbolRenderingMode(.hierarchical).font(.system(size: 11, weight: .medium)).foregroundStyle(style.tintColor(palette: palette)))
        } else {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 22, height: 22)
        }
    }

    private func version(_ row: Updates.Row) -> some View {
        HStack(spacing: 6) {
            Text(row.version).foregroundStyle(palette.textSecondary.swiftUIColor)
            if let new = row.newVersion {
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(palette.textMuted.swiftUIColor)
                Text(new).fontWeight(.semibold).foregroundStyle(palette.textPrimary.swiftUIColor)
            }
        }
        .font(.system(size: 12.5)).monospacedDigit().lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.newVersion.map { L10n.s("\(row.version)，可更新到 \($0)", "\(row.version), \($0) is available") } ?? row.version)
    }

    @ViewBuilder
    private func trailing(_ row: Updates.Row, _ updates: Updates) -> some View {
        let secondary = palette.textSecondary.swiftUIColor
        switch row.state {
        case .update:
            Button(L10n.s("更新", "Update")) { updates.update(row) }.buttonStyle(.bordered)
        case .reopen:
            Button(L10n.s("重新打开", "Reopen")) { updates.reopen() }.buttonStyle(SettingsAccentButtonStyle(palette: palette)).fixedSize()
        case .latest:
            symbol("checkmark", L10n.s("已是最新", "Up to date"), palette.readable(palette.stateDone).swiftUIColor)
        case .offline:
            symbol("wifi.slash", L10n.s("连不上", "Not reachable"), secondary)
        case .foreign, .command:
            Color.clear.frame(height: 1)
        case .waiting:
            symbol("clock", L10n.s("等待中", "Waiting"), secondary)
        case let .downloading(part) where part >= 0:
            HStack(spacing: 7) {
                Text("\(Int(part * 100))%").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(secondary)
                UpdatesRing(part: part, size: 15, palette: palette)
            }
            .padding(.trailing, 2)
        case .downloading, .installing:
            UpdatesSpinner(size: 15, color: palette.readable(palette.borderFocusSidebar).swiftUIColor).padding(.trailing, 2)
                .accessibilityLabel(L10n.s("正在更新", "Updating"))
        case .failed:
            Button { updates.update(row) } label: { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium)).frame(width: 14, height: 14) }
                .buttonStyle(.bordered)
                .disabled(row.newVersion == nil)
                .help(L10n.s("重试", "Try Again"))
                .accessibilityLabel(L10n.s("重试", "Try Again"))
        }
    }

    private func symbol(_ name: String, _ label: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 11, weight: .semibold)).foregroundStyle(color).padding(.trailing, 4).help(label).accessibilityLabel(label)
    }

    private func commandLine(_ command: String, _ host: HostConfig) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 8) {
            Text("$").foregroundStyle(palette.textMuted.swiftUIColor)
            Text(command).foregroundStyle(palette.textPrimary.swiftUIColor).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            small("doc.on.doc", L10n.s("拷贝", "Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            small("terminal", L10n.s("在终端里运行", "Run in a Terminal")) { onOpenTerminal(host, command) }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 4)
        .background(palette.bgHeader.swiftUIColor, in: shape)
        .overlay(shape.strokeBorder(palette.borderSubtle.swiftUIColor))
    }

    private func small(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.textSecondary.swiftUIColor).frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

struct UpdatesRing: View {
    let part: Double
    let size: CGFloat
    let palette: NekoxThemePalette

    var body: some View {
        Circle().stroke(palette.textMuted.swiftUIColor.opacity(0.35), lineWidth: 2)
            .overlay(Circle().trim(from: 0, to: part).stroke(palette.borderFocusSidebar.swiftUIColor, style: .init(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)))
            .frame(width: size, height: size)
    }
}

/// Eight spokes that go round once in a second.
struct UpdatesSpinner: View {
    let size: CGFloat
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: .distantPast, by: 1 / 8)) { time in
            let first = Int(time.date.timeIntervalSinceReferenceDate * 8) % 8
            ZStack {
                ForEach(0 ..< 8, id: \.self) { at in
                    Capsule().fill(color.opacity(0.25 + 0.75 * Double((at - first + 8) % 8) / 7)).frame(width: size * 0.13, height: size * 0.3)
                        .offset(y: -size * 0.35).rotationEffect(.degrees(Double(at) * 45))
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// In the foot of the sidebar, and only there when it has something to say.
struct UpdatesFoot: View {
    let updates: Updates?
    let palette: NekoxThemePalette
    let onOpen: () -> Void

    var body: some View {
        let foot = updates?.foot ?? .none
        if foot != .none {
            Button(action: onOpen) { icon(foot).frame(width: 20, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).help(label(foot)).accessibilityLabel(label(foot))
        }
    }

    @ViewBuilder
    private func icon(_ foot: Updates.Foot) -> some View {
        switch foot {
        case let .updating(part?): UpdatesRing(part: part, size: 11, palette: palette)
        case .updating: UpdatesSpinner(size: 12, color: palette.readable(palette.borderFocusSidebar).swiftUIColor)
        case .none, .available, .attention:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.readable(foot == .attention ? palette.stateWaiting : palette.borderFocusSidebar).swiftUIColor)
        }
    }

    private func label(_ foot: Updates.Foot) -> String {
        switch foot {
        case .none, .available: L10n.s("有更新", "Updates available")
        case .updating: L10n.s("正在更新", "Updating")
        case .attention: L10n.s("有更新没有装上", "An update was not installed")
        }
    }
}
