import AppKit
import ImageIO
import Observation

/// A picture that an agent sent with `axon send`.
public struct PaneImage: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The path on the Axon server.
    public let url: String
    public let date: Date

    public init(id: String, name: String, url: String, date: Date) {
        self.id = id
        self.name = name
        self.url = url
        self.date = date
    }
}

public enum AxonImageEvent: Sendable {
    /// The event stream started, maybe again. Pictures can have been sent in the meantime.
    case connected
    case sent(sessionID: String, images: [PaneImage])
    case sentDocuments(sessionID: String, [SentDocument])
}

/// The view that shows a picture in full size.
@MainActor
public protocol PictureViewer: AnyObject {
    /// Larger above zero, smaller below, and back to the start with zero.
    func zoom(_ step: Int)
    /// Down above zero. Returns false when the whole height is in view.
    func scroll(_ direction: Int) -> Bool
}

/// The pictures of the agent in view, and whether their panel is open.
@MainActor
@Observable
public final class PaneImagesModel {
    public struct Source: Sendable {
        public var images: @Sendable (_ paneKey: String) async throws -> [PaneImage]
        public var paneKey: @Sendable (_ sessionID: String) async throws -> String?
        public var data: @Sendable (PaneImage) async throws -> Data

        public init(
            images: @escaping @Sendable (String) async throws -> [PaneImage],
            paneKey: @escaping @Sendable (String) async throws -> String?,
            data: @escaping @Sendable (PaneImage) async throws -> Data
        ) {
            self.images = images
            self.paneKey = paneKey
            self.data = data
        }
    }

    public private(set) var paneKey: String?
    public private(set) var isOpen = false
    public private(set) var selectedID: String?
    private var imagesByPane: [String: [PaneImage]] = [:]

    /// The user looks at a picture in full size. A new one must not take its place.
    @ObservationIgnored public var isViewing = false
    @ObservationIgnored public weak var viewer: (any PictureViewer)?
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored public var visiblePaneKeys: () -> Set<String> = { [] }
    @ObservationIgnored public private(set) var source: Source?
    @ObservationIgnored private var startedAt: Date
    /// Answers for an earlier source are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var downloads: [String: Task<Data, any Error>] = [:]
    @ObservationIgnored private var focusedKey: String?
    @ObservationIgnored private var unseen: Set<String> = []
    /// Panes loaded since the event stream started, each with the number of its request.
    @ObservationIgnored private var requests: [String: Int] = [:]
    @ObservationIgnored private var requestCount = 0
    @ObservationIgnored private let bitmaps: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    public init(startedAt: Date = .now) {
        self.startedAt = startedAt
    }

    /// Starts over with another server, or with none.
    public func connect(to source: Source?) {
        let hadImages = !images.isEmpty
        self.source = source
        generation += 1
        if generation > 1 { startedAt = .now }
        imagesByPane = [:]
        unseen = []
        requests = [:]
        downloads = [:]
        bitmaps.removeAllObjects()
        present(focusedKey, open: false)
        if let focusedKey { load(focusedKey) }
        if hadImages { onChange?() }
    }

    /// Newest first.
    public var images: [PaneImage] { paneKey.flatMap { imagesByPane[$0] } ?? [] }
    public var selectedIndex: Int { images.firstIndex { $0.id == selectedID } ?? 0 }
    public var selected: PaneImage? { images.isEmpty ? nil : images[selectedIndex] }

    /// The one in view and those beside it.
    public var nearImages: [PaneImage] {
        let images = images
        return images.isEmpty ? [] : Array(images[max(selectedIndex - 1, 0) ... min(selectedIndex + 1, images.count - 1)])
    }

    /// Follows the focus. Pictures sent while the user was elsewhere open now.
    public func focus(paneKey key: String?) {
        guard !isViewing else { return }
        guard key != focusedKey else {
            showFocusedPaneIfNeeded()
            return
        }
        focusedKey = key
        present(key, open: key.map(unseen.contains) ?? false)
        if let key { load(key) }
    }

    public func toggle() {
        guard !images.isEmpty else { return }
        isOpen.toggle()
        showFocusedPaneIfNeeded()
        onChange?()
    }

    /// A picture from the other half of a split takes over the panel, but only while that is open and in view.
    private func showFocusedPaneIfNeeded() {
        guard paneKey != focusedKey, !isOpen || !(paneKey.map(visiblePaneKeys().contains) ?? false) else { return }
        present(focusedKey, open: false)
    }

    public func select(_ id: String) {
        selectedID = id
    }

    public func move(by offset: Int) {
        let images = images
        guard !images.isEmpty else { return }
        selectedID = images[min(max(selectedIndex + offset, 0), images.count - 1)].id
    }

    public func handle(_ event: AxonImageEvent) {
        switch event {
        case .connected:
            requests = [:]
            if let focusedKey { load(focusedKey) }
        case let .sent(sessionID, images):
            guard let source else { return }
            Task { [weak self, generation] in
                guard let key = try? await source.paneKey(sessionID), let self, self.generation == generation else { return }
                self.add(images, to: key, areNew: true)
            }
        case .sentDocuments:
            break
        }
    }

    private func load(_ key: String) {
        guard let source, requests[key] == nil else { return }
        requestCount += 1
        requests[key] = requestCount
        Task { [weak self, requestCount, generation] in
            let found = try? await source.images(key)
            guard let self, self.generation == generation else { return }
            if let found {
                self.add(found, to: key, areNew: false)
            } else if self.requests[key] == requestCount {
                self.requests[key] = nil
            }
        }
    }

    private func add(_ images: [PaneImage], to key: String, areNew: Bool) {
        let old = imagesByPane[key] ?? []
        let oldIDs = Set(old.map(\.id))
        let added = images.filter { !oldIDs.contains($0.id) }
        guard !added.isEmpty else { return }
        imagesByPane[key] = (added + old).sorted { $0.date > $1.date }
        // What was sent before the app started is there, but doesn't open by itself.
        if areNew || added.contains(where: { $0.date > startedAt }) {
            if key != focusedKey, !visiblePaneKeys().contains(key) {
                unseen.insert(key)
            } else if !isViewing {
                present(key, open: true)
            }
        } else if key == paneKey, selectedID == nil {
            selectedID = self.images.first?.id
        }
        onChange?()
    }

    private func present(_ key: String?, open: Bool) {
        paneKey = key
        selectedID = images.first?.id
        isOpen = open
        if open, let key { unseen.remove(key) }
    }

    /// The same if it is there already.
    public func loadedBitmap(of image: PaneImage, maxPixels: Int) -> NSImage? {
        bitmaps.object(forKey: "\(image.id)@\(maxPixels)" as NSString)
    }

    /// The picture, scaled down so that neither side is longer than `maxPixels`.
    public func bitmap(of image: PaneImage, maxPixels: Int) async -> NSImage? {
        if let cached = loadedBitmap(of: image, maxPixels: maxPixels) { return cached }
        guard let data = try? await data(of: image) else { return nil }
        guard let cgImage = await Task.detached(operation: { Self.decode(data, maxPixels: maxPixels) }).value else {
            return NSImage(data: data)
        }
        let result = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        bitmaps.setObject(result, forKey: "\(image.id)@\(maxPixels)" as NSString, cost: cgImage.bytesPerRow * cgImage.height)
        return result
    }

    /// The file itself. Views that ask for the same one at the same time share the download.
    public func data(of image: PaneImage) async throws -> Data {
        if let running = downloads[image.id] { return try await running.value }
        guard let source else { throw URLError(.notConnectedToInternet) }
        let task = Task { try await source.data(image) }
        downloads[image.id] = task
        defer { if downloads[image.id] == task { downloads[image.id] = nil } }
        return try await task.value
    }

    /// 160 MB once it is decoded.
    nonisolated static let maxArea = 40_000_000.0

    /// The size it has when it is decoded with these limits.
    nonisolated static func size(of data: Data, maxPixels: Int, maxArea: Double = maxArea) -> CGSize? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { size(of: $0, maxPixels: maxPixels, maxArea: maxArea) }
    }

    private nonisolated static func size(of source: CGImageSource, maxPixels: Int, maxArea: Double) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0
        else { return nil }
        let scale = min(1, Double(maxPixels) / max(width, height), (maxArea / (width * height)).squareRoot())
        // From 5 on it lies on its side.
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let size = CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
        return isTurned ? CGSize(width: size.height, height: size.width) : size
    }

    nonisolated static func decode(_ data: Data, maxPixels: Int, maxArea: Double = maxArea) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var maxPixels = maxPixels
        if let size = size(of: source, maxPixels: maxPixels, maxArea: maxArea) { maxPixels = Int(max(size.width, size.height)) }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    public func copySelected() async -> Bool {
        guard let selected, let data = try? await data(of: selected), let image = NSImage(data: data) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([image])
    }
}

extension PaneImage {
    /// The name comes from the agent, so it can hold anything.
    public var fileName: String {
        let allowed = name.unicodeScalars.filter { !"/:\\".unicodeScalars.contains($0) && !CharacterSet.controlCharacters.contains($0) }
        let cleaned = String(String.UnicodeScalarView(allowed)).drop { $0 == "." || $0 == " " }
        return cleaned.isEmpty ? "image.png" : String(cleaned)
    }
}
