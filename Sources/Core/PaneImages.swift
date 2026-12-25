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
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored public var visiblePaneKeys: () -> Set<String> = { [] }
    @ObservationIgnored public var source: Source?
    @ObservationIgnored private var focusedKey: String?
    @ObservationIgnored private var unseen: Set<String> = []
    /// Loaded since the event stream started, and ever.
    @ObservationIgnored private var fresh: Set<String> = []
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private let bitmaps: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    public init() {}

    /// Newest first.
    public var images: [PaneImage] { paneKey.flatMap { imagesByPane[$0] } ?? [] }
    public var selectedIndex: Int { images.firstIndex { $0.id == selectedID } ?? 0 }
    public var selected: PaneImage? { images.isEmpty ? nil : images[selectedIndex] }

    /// Follows the focus. Pictures sent while the user was elsewhere open now.
    public func focus(paneKey key: String?) {
        guard key != focusedKey, !isViewing else { return }
        focusedKey = key
        present(key, open: key.map(unseen.contains) ?? false)
        if let key { load(key) }
    }

    public func toggle() {
        guard !images.isEmpty else { return }
        isOpen.toggle()
        onChange?()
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
            fresh = []
            if let focusedKey { load(focusedKey) }
        case let .sent(sessionID, images):
            guard let source else { return }
            Task { [weak self] in
                guard let key = try? await source.paneKey(sessionID) else { return }
                self?.add(images, to: key, areNew: true)
            }
        }
    }

    private func load(_ key: String) {
        guard let source, fresh.insert(key).inserted else { return }
        Task { [weak self] in
            guard let found = try? await source.images(key) else {
                self?.fresh.remove(key)
                return
            }
            guard let self else { return }
            // What was sent before the app started is there, but doesn't open by itself.
            self.add(found, to: key, areNew: !self.known.insert(key).inserted)
        }
    }

    private func add(_ images: [PaneImage], to key: String, areNew: Bool) {
        let old = imagesByPane[key] ?? []
        let oldIDs = Set(old.map(\.id))
        let added = images.filter { !oldIDs.contains($0.id) }
        guard !added.isEmpty else { return }
        imagesByPane[key] = (added + old).sorted { $0.date > $1.date }
        if areNew {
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

    /// The picture, scaled down so that neither side is longer than `maxPixels`.
    public func bitmap(of image: PaneImage, maxPixels: Int) async -> NSImage? {
        let cacheKey = "\(image.id)@\(maxPixels)" as NSString
        if let cached = bitmaps.object(forKey: cacheKey) { return cached }
        guard let data = try? await source?.data(image) else { return nil }
        guard let cgImage = await Task.detached(operation: { Self.decode(data, maxPixels: maxPixels) }).value else {
            return NSImage(data: data)
        }
        let result = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        bitmaps.setObject(result, forKey: cacheKey, cost: cgImage.bytesPerRow * cgImage.height)
        return result
    }

    private nonisolated static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    public func copySelected() async -> Bool {
        guard let selected, let data = try? await source?.data(selected), let image = NSImage(data: data) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([image])
    }
}
