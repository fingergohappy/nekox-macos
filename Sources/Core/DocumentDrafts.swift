import CryptoKit
import Foundation

/// What the user wrote and has not saved, for when the app or its web process ends before they do.
///
/// Only the user can read these files. One goes away when its document is saved or its changes are dropped.
public final class DocumentDrafts: @unchecked Sendable {
    public struct Draft: Codable, Equatable, Sendable {
        /// The version of the file it was made from.
        public var version: String
        public var text: String

        public init(version: String, text: String) {
            self.version = version
            self.text = text
        }
    }

    private let folder: URL
    /// In the order of the calls, so that a late write cannot bring back what was removed.
    private let queue = DispatchQueue(label: "nekox.document-drafts", qos: .utility)

    public init(folder: URL = URL.applicationSupportDirectory.appending(path: "Nekox/Drafts", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    private func file(for location: DocumentLocation) -> URL? {
        guard case let .file(hostID, path) = location else { return nil }
        let name = SHA256.hash(data: Data("\(hostID):\(path)".utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".json")
    }

    public func keep(_ draft: Draft, of location: DocumentLocation) {
        guard let file = file(for: location) else { return }
        queue.async { [folder] in
            let manager = FileManager.default
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard let data = try? JSONEncoder().encode(draft) else { return }
            let next = folder.appending(path: UUID().uuidString + ".tmp")
            guard manager.createFile(atPath: next.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            if rename(next.path, file.path) != 0 { try? manager.removeItem(at: next) }
        }
    }

    public func remove(_ location: DocumentLocation) {
        guard let file = file(for: location) else { return }
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    public func draft(of location: DocumentLocation) -> Draft? {
        guard let file = file(for: location) else { return nil }
        return queue.sync { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) } }
    }

    /// Waits for what is still to be written.
    public func finish() { queue.sync {} }
}
