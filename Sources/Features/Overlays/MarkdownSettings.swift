import SwiftUI

/// What the user is writing in the settings, and what came of trying it.
@MainActor
@Observable
final class MarkdownSettingsModel {
    enum Test: Equatable {
        case running
        /// Whether it has opened is for the program to say.
        case handedOver(String)
        case failed(String)
    }

    /// Also while the command is not saved yet, or cannot be.
    var usesCommand = false
    var command = "" { didSet { if command != oldValue { test = nil } } }
    var test: Test?
    /// Tests have another one.
    @ObservationIgnored var hasMarkPad = { FileManager.default.isExecutableFile(atPath: OpenCommand.markPad) }

    /// Opens a little document with it.
    @ObservationIgnored var tryOut: (OpenCommand) async throws(OpenCommand.Problem) -> Void = { _ in }

    func read(from config: NekoxConfig) {
        usesCommand = config.opensMarkdownWithCommand
        command = config.markdownCommand
    }

    /// An empty field says enough by itself.
    var problem: OpenCommand.Problem? {
        do {
            _ = try OpenCommand(command)
            return nil
        } catch { return error }
    }

    func runTest() async {
        let text = self.command
        guard let command = try? OpenCommand(text), test != .running else { return }
        test = .running
        let result: Test
        do {
            try await tryOut(command)
            result = .handedOver(command.name)
        } catch { result = .failed(error.message) }
        // The user can have written another one meanwhile.
        if text == self.command, test == .running { test = result }
    }
}

struct MarkdownSettingsSection: View {
    @Bindable var model: MarkdownSettingsModel
    let config: NekoxConfig
    let palette: NekoxThemePalette
    let onUpdateConfig: (@escaping (inout NekoxConfig) -> Void) -> Void

    var body: some View {
        Section("Markdown") {
            Picker(L10n.s("打开方式", "Open With"), selection: Binding(get: { model.usesCommand }, set: choose)) {
                Text(L10n.s("内置", "Built-In")).tag(false)
                Text(L10n.s("命令", "Command")).tag(true)
            }
            .pickerStyle(.menu)
            if model.usesCommand { command }
        }
    }

    private func choose(_ usesCommand: Bool) {
        model.usesCommand = usesCommand
        // The command comes into use only once it is saved.
        if !usesCommand || model.command == config.markdownCommand && model.problem == nil {
            onUpdateConfig { $0.opensMarkdownWithCommand = usesCommand }
        }
    }

    private var isSaved: Bool { config.opensMarkdownWithCommand && config.markdownCommand == model.command }

    private var command: some View {
        let problem = model.problem, shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let isWrong = problem != nil && problem != .empty
        return VStack(alignment: .leading, spacing: 9) {
            // Long enough for most, and a path in an app needs two lines.
            TextField(L10n.s("命令", "Command"), text: $model.command, prompt: Text(verbatim: "markpad {host}:{path}"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .lineLimit(1 ... 4)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(palette.textPrimary.swiftUIColor)
                .autocorrectionDisabled()
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(palette.bgHeader.swiftUIColor, in: shape)
                .overlay(shape.strokeBorder((isWrong ? palette.stateDanger : palette.borderSubtle).swiftUIColor))
            HStack(spacing: 8) {
                result(isWrong ? problem : nil)
                Spacer(minLength: 8)
                if model.hasMarkPad(), model.command != Self.markPad {
                    Button("MarkPad") { model.command = Self.markPad }
                        .buttonStyle(.bordered)
                }
                Button(L10n.s("测试", "Test")) { Task { await model.runTest() } }
                    .buttonStyle(.bordered)
                    .disabled(problem != nil || model.test == .running)
                Button(L10n.s("保存", "Save")) {
                    let command = model.command
                    onUpdateConfig { ($0.markdownCommand, $0.opensMarkdownWithCommand) = (command, true) }
                }
                .buttonStyle(SettingsAccentButtonStyle(palette: palette))
                .disabled(problem != nil || isSaved)
            }
        }
        .padding(.vertical, 2)
    }

    private static let markPad = "\(OpenCommand.markPad) \(OpenCommand.host):\(OpenCommand.path)"

    @ViewBuilder
    private func result(_ problem: OpenCommand.Problem?) -> some View {
        if let problem {
            line("exclamationmark.triangle.fill", problem.message, palette.stateDanger)
        } else {
            switch model.test {
            case nil: EmptyView()
            case .running: UpdatesSpinner(size: 13, color: palette.textSecondary.swiftUIColor)
            case let .handedOver(name): line("checkmark", L10n.s("已交给 \(name)", "Handed to \(name)"), palette.stateDone)
            case let .failed(reason): line("exclamationmark.triangle.fill", reason, palette.stateDanger)
            }
        }
    }

    private func line(_ icon: String, _ text: String, _ color: ThemeColorHex) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 11.5)).lineLimit(2).textSelection(.enabled)
        }
        .foregroundStyle(palette.readable(color).swiftUIColor)
        .help(text)
        .accessibilityElement(children: .combine)
    }
}
