import Foundation

/// The one way for every document that the user opens: to the command of the user, or to the window of Nekox.
@MainActor
final class DocumentOpener {
    struct Document {
        var location: DocumentLocation
        /// What to show if there is nothing at the location any more.
        var fallback: DocumentLocation?
        var loaded: LoadedDocument?
    }

    let config: () -> NekoxConfig
    let isLocal: (String) -> Bool
    var source: () -> DocumentSource?
    var openHere: (Document) -> Void = { _ in }
    var onProblem: (Document, OpenCommand.Problem) -> Void = { _, _ in }
    /// Tests have another one.
    var launch: (OpenCommand, _ host: String, _ path: String) async throws(OpenCommand.Problem) -> Void = { command, host, path async throws(OpenCommand.Problem) in
        try await command.open(host: host, path: path)
    }
    /// How long to ask for a file before its copy has to do.
    var patience = Duration.seconds(4)

    init(config: @escaping () -> NekoxConfig, isLocal: @escaping (String) -> Bool, source: @escaping () -> DocumentSource?) {
        self.config = config
        self.isLocal = isLocal
        self.source = source
    }

    var usesCommand: Bool { config().opensMarkdownWithCommand }

    /// Nil for the window of Nekox, and for a command that somebody has written into the file with a mistake.
    var command: OpenCommand? { usesCommand ? try? OpenCommand(config().markdownCommand) : nil }

    /// `here` is for a user who wants the window of Nekox this time.
    func open(_ document: Document, here: Bool = false) {
        guard !here, usesCommand, case .file = document.location else { return openHere(document) }
        let command: OpenCommand
        do { command = try OpenCommand(config().markdownCommand) } catch { return onProblem(document, error) }
        guard command.takes(document.location, isLocal: isLocal) else { return openHere(document) }
        Task {
            var document = document
            // The file that an agent has sent can be gone, and its host as well.
            if document.fallback != nil, document.loaded == nil {
                guard let found = await find(document.location), command.takes(found, isLocal: isLocal) else { return openHere(document) }
                document.location = found
            }
            do throws(OpenCommand.Problem) { try await start(command, with: document.location) } catch { onProblem(document, error) }
        }
    }

    /// For a document that is in the window of Nekox.
    func start(with location: DocumentLocation) async throws(OpenCommand.Problem) {
        try await start(OpenCommand(config().markdownCommand), with: location)
    }

    private func start(_ command: OpenCommand, with location: DocumentLocation) async throws(OpenCommand.Problem) {
        guard case let .file(hostID, path) = location else { return }
        try await launch(command, hostID, path)
    }

    /// Where the file is, if it can be reached.
    private func find(_ location: DocumentLocation) async -> DocumentLocation? {
        guard let source = source() else { return nil }
        let answers = AsyncStream<DocumentLocation?> { answers in
            let asking = Task {
                do { answers.yield(try await source.load(location, nil).location) } catch {
                    // Too large for Nekox only.
                    answers.yield(error as? DocumentError == .tooLarge ? location : nil)
                }
            }
            let waiting = Task { [patience] in
                try? await Task.sleep(for: patience)
                answers.yield(nil)
            }
            answers.onTermination = { _ in
                asking.cancel()
                waiting.cancel()
            }
        }
        for await answer in answers { return answer }
        return nil
    }

    /// Opens a little document of its own.
    func tryOut(_ command: OpenCommand, host: String, folder: URL = FileManager.default.temporaryDirectory) async throws(OpenCommand.Problem) {
        let file = folder.appending(path: "Nekox.md")
        do { try Data("# Nekox\n".utf8).write(to: file) } catch { throw .notStarted(command.name, reason: error.localizedDescription) }
        try await launch(command, host, file.path)
    }
}
