import Foundation
import Observation

/// Where a Markdown document is read from.
public enum DocumentLocation: Hashable, Sendable {
    /// The file itself, on a host in Axon.
    case file(hostID: String, path: String)
    /// What an agent sent, as it was then. The server keeps it as long as the pane.
    case copy(url: String, name: String)

    public var name: String {
        switch self {
        case let .file(_, path): (path as NSString).lastPathComponent
        case let .copy(_, name): name
        }
    }
}

/// A document that an agent sent with `axon send`.
public struct SentDocument: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The path of the copy on the Axon server.
    public let url: String
    public let date: Date
    /// The file it was made from, if the sender knew it.
    public let source: DocumentLocation?

    public init(id: String, name: String, url: String, date: Date, source: DocumentLocation? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.date = date
        self.source = source
    }

    public var copy: DocumentLocation { .copy(url: url, name: name) }
    /// The file can have changed since, and the user wants to see it as it is now.
    public var location: DocumentLocation { source ?? copy }
}

/// A document as the server has it.
public struct LoadedDocument: Sendable, Equatable {
    public var location: DocumentLocation
    public var version: String
    /// Nil if it is the version that was known already.
    public var text: String?
    /// The file is not UTF-8, so the text is not all of it.
    public var isLossy: Bool

    public init(location: DocumentLocation, version: String, text: String?, isLossy: Bool = false) {
        self.location = location
        self.version = version
        self.text = text
        self.isLossy = isLossy
    }
}

public struct ListedDocument: Sendable, Equatable {
    /// Relative to the directory.
    public let path: String
    public let date: Date

    public init(path: String, date: Date) {
        self.path = path
        self.date = date
    }
}

public enum DocumentError: Error, Equatable {
    case notFound
    case tooLarge
    case offline
    case refused
    /// The Axon on that host does not know documents yet.
    case unsupported
    /// The viewer ends whenever it shows this one.
    case unshowable
    /// The file is another one by now. This is its version.
    case conflict(String)
    case readOnly
    case notUTF8
    case diskFull
    case noEditor
    case other(String)

    @MainActor public var message: String {
        switch self {
        case .notFound: L10n.s("文件不存在", "File not found")
        case .tooLarge: L10n.s("文件超过 4 MB", "The file is larger than 4 MB")
        case .offline: L10n.s("主机离线", "The host is offline")
        case .refused: L10n.s("不允许读取这个文件", "This file may not be read")
        case .unsupported: L10n.s("这台主机的 Axon 需要更新", "Axon on this host needs an update")
        case .unshowable: L10n.s("无法显示这个文档", "This document cannot be shown")
        case .conflict: L10n.s("文件已被改过", "The file has changed")
        case .readOnly: L10n.s("文件是只读的", "The file is read-only")
        case .notUTF8: L10n.s("文件不是 UTF-8", "The file is not UTF-8")
        case .diskFull: L10n.s("磁盘已满", "The disk is full")
        case .noEditor: L10n.s("这台主机没有 nvim", "No nvim on this host")
        case let .other(text): text
        }
    }
}

public struct DocumentSource: Sendable {
    public var load: @Sendable (_ location: DocumentLocation, _ known: String?) async throws -> LoadedDocument
    public var list: @Sendable (_ hostID: String, _ directory: String) async throws -> [ListedDocument]
    /// Replaces this version of the file, and returns the new one.
    public var save: @Sendable (_ location: DocumentLocation, _ text: String, _ version: String) async throws -> String
    /// A picture that the document shows, by what the document calls it.
    public var picture: @Sendable (_ location: DocumentLocation, _ source: String) async throws -> Data

    public init(
        load: @escaping @Sendable (DocumentLocation, String?) async throws -> LoadedDocument,
        list: @escaping @Sendable (String, String) async throws -> [ListedDocument],
        save: @escaping @Sendable (DocumentLocation, String, String) async throws -> String = { _, _, _ in throw DocumentError.unsupported },
        picture: @escaping @Sendable (DocumentLocation, String) async throws -> Data = { _, _ in throw DocumentError.unsupported }
    ) {
        self.load = load
        self.list = list
        self.save = save
        self.picture = picture
    }
}

/// What the agents sent, by pane.
@MainActor
@Observable
public final class PaneDocumentsModel {
    private var byPane: [String: [SentDocument]] = [:]
    private var unseen: Set<String> = []
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private var startedAt: Date
    /// The panes of which everything is here that their agents have sent.
    public private(set) var asked: Set<String> = []
    @ObservationIgnored private var asking: Set<String> = []
    /// When to ask those again that gave no answer.
    @ObservationIgnored private var nextTry: [String: Date] = [:]
    @ObservationIgnored private var generation = 0

    public init(startedAt: Date = .now) {
        self.startedAt = startedAt
    }

    /// Newest first, and each file once.
    public func documents(in paneKey: String?) -> [SentDocument] { paneKey.flatMap { byPane[$0] } ?? [] }
    /// The panes whose agents have sent this one.
    public func senders(of location: DocumentLocation) -> Set<String> {
        Set(byPane.filter { $0.value.contains { $0.source == location || $0.copy == location } }.keys)
    }
    public func hasNew(in paneKey: String?) -> Bool { paneKey.map(unseen.contains) ?? false }

    public func reset() {
        byPane = [:]
        unseen = []
        startedAt = .now
        forgetAsked()
        onChange?()
    }

    /// Something can have been sent that this has not heard of.
    public func forgetAsked() {
        generation += 1
        asked = []
        asking = []
        nextTry = [:]
    }

    /// Asks each of these panes once, one after the other. `prepare` is for all of them. `load` returns nil if it cannot get to
    /// the beginning.
    public func ask<Context: Sendable>(
        _ keys: Set<String>, prepare: @escaping @Sendable () async throws -> Context, load: @escaping @Sendable (Context, String) async throws -> [SentDocument]?
    ) {
        let keys = keys.subtracting(asked).subtracting(asking).filter { nextTry[$0].map { $0 < .now } ?? true }
        guard !keys.isEmpty else { return }
        asking.formUnion(keys)
        Task { [generation] in
            var context: Context?
            for key in keys.sorted() {
                let result: Result<[SentDocument]?, any Error>
                do {
                    let known: Context
                    if let context { known = context } else { known = try await prepare() }
                    context = known
                    result = try await .success(load(known, key))
                } catch {
                    result = .failure(error)
                }
                guard generation == self.generation else { return }
                asking.remove(key)
                switch result {
                case let .success(documents?):
                    add(documents, to: key)
                    asked.insert(key)
                case .success: nextTry[key] = .distantFuture
                case .failure: nextTry[key] = .now + 30
                }
            }
        }
    }

    public func add(_ documents: [SentDocument], to key: String) {
        let old = byPane[key] ?? []
        let known = Set(old.map(\.id))
        let added = documents.filter { !known.contains($0.id) }
        guard !added.isEmpty else { return }
        var locations: Set<DocumentLocation> = []
        let next = (added + old).sorted { $0.date > $1.date }.filter { locations.insert($0.location).inserted }
        // One that was sent again since is no news, and neither is what came before the app started.
        guard next != old else { return }
        byPane[key] = next
        if added.contains(where: { $0.date > startedAt }) { unseen.insert(key) }
        onChange?()
    }

    public func markSeen(_ key: String) {
        if unseen.remove(key) != nil { onChange?() }
    }
}

/// Finds the paths of Markdown documents in what a terminal shows.
public enum DocumentPath {
    /// Whether the name says Markdown, as Axon sees it.
    public static func isMarkdown(_ name: String) -> Bool {
        ["md", "markdown"].contains((name as NSString).pathExtension.lowercased())
    }

    /// The path in a link, or nil if the link leads elsewhere. A web address stays one, whatever it ends with.
    public static func markdown(inLink link: String) -> String? {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("file:") {
            guard let path = URL(string: text)?.path(percentEncoded: false), !path.isEmpty else { return nil }
            text = path
        } else if let scheme = text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression),
                  !isMarkdown(String(text[scheme].dropLast()))
        {
            // "README.md:12" looks like one as well.
            return nil
        }
        return prefix(of: text)
    }

    /// Up to the first ".md" that ends there, so without line numbers and what comes after them.
    private static func prefix(of text: String) -> String? {
        guard let end = text.range(of: #"\.(md|markdown)(?![A-Za-z0-9_/-])"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let path = String(text[..<end.upperBound])
        let name = (path as NSString).lastPathComponent
        return (name as NSString).deletingPathExtension.isEmpty || name.hasPrefix(".md") ? nil : path
    }

    /// The document named at this cell, for names the terminal does not take for a link, such as "README.md".
    static func markdown(in rows: [CopyRow], row: Int, column: Int) -> String? {
        guard rows.indices.contains(row), column >= 0, column < rows[row].width else { return nil }
        var first = row
        while first > 0, rows[first - 1].wraps { first -= 1 }
        var last = row
        while last < rows.count - 1, rows[last].wraps { last += 1 }
        var cells: [String] = []
        var clicked = 0
        for index in first ... last {
            if index == row { clicked = cells.count + rows[index].index(atColumn: column) }
            cells += rows[index].cells.map(\.text)
        }
        guard cells.indices.contains(clicked), !isEnd(cells[clicked]) else { return nil }
        var start = clicked
        while start > 0, !isEnd(cells[start - 1]) { start -= 1 }
        var end = clicked
        while end < cells.count - 1, !isEnd(cells[end + 1]) { end += 1 }
        let text = cells[start ... end].joined()
        guard !text.contains("://"), let path = markdown(inLink: text) else { return nil }
        // Not when the click was on the text behind it.
        return clicked - start <= path.count ? path : nil
    }

    private static func isEnd(_ cell: String) -> Bool {
        cell.allSatisfy { $0.isWhitespace || "\"'`<>()[]{}|│┃,;*，。；：、（）「」『』“”‘’【】《》！？".contains($0) }
    }

    /// Absolute, or below the home directory of the host. The second is for a path right after Chinese text.
    public static func candidates(for path: String, in directory: String) -> [String] {
        var names = [path]
        if let tail = path.range(of: #"[\x21-\x7E]+$"#, options: .regularExpression), tail.lowerBound > path.startIndex {
            let ascii = String(path[tail])
            if prefix(of: ascii) != nil { names.append(ascii) }
        }
        return names.compactMap { resolve($0, in: directory) }
    }

    public static func resolve(_ path: String, in directory: String) -> String? {
        if path.hasPrefix("~/") { return path }
        guard path.hasPrefix("/") || directory.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for part in (path.hasPrefix("/") ? path : directory + "/" + path).split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Where a link in a document leads.
    public enum Target: Equatable {
        case document(DocumentLocation, anchor: String?)
        case web(String)
        case nothing
    }

    public static func target(of link: String, in document: DocumentLocation) -> Target {
        if NekoxURLOpener.isAllowedExternalURL(link) { return .web(link) }
        guard case let .file(hostID, path) = document, link.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:|^//"#, options: .regularExpression) == nil else { return .nothing }
        let parts = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let file = parts[0].split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        let name = file.removingPercentEncoding ?? file
        guard isMarkdown(name),
              let resolved = resolve(name, in: (path as NSString).deletingLastPathComponent)
        else { return .nothing }
        return .document(.file(hostID: hostID, path: resolved), anchor: parts.count > 1 ? parts[1].removingPercentEncoding ?? parts[1] : nil)
    }
}
