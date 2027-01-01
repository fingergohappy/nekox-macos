import CoreGraphics
import Foundation
import ImageIO

/// Characters that appear with the cat while an agent is chosen and starts. One folder with a `skin.json` and pictures.
public struct Skin: Identifiable, Equatable, Sendable {
    public struct Picture: Equatable, Sendable {
        public let file: URL
        /// For a little light behind it.
        public let color: ThemeColorHex?
        /// Shown beside it. The cat is that of Nekox, so it has none unless the list names one.
        public let author: String
    }

    /// The name of the folder.
    public let id: String
    public let name: String
    public let author: String
    public let link: URL?
    public let license: String
    private let models: [String: Picture]
    private let cat: Picture?

    /// For a model that is not known, or has no picture here, it is the cat. Nil if there is no such file either.
    public func picture(for family: ModelFamily?) -> Picture? { pictures(for: family).first }

    /// The next one counts if one cannot be read.
    public func pictures(for family: ModelFamily?) -> [Picture] {
        [family.flatMap { models[$0.rawValue] }, cat].compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0.file.path) }
    }

    /// Nil if the folder has no list that can be read.
    public init?(folder: URL) {
        struct Entry: Decodable {
            let image: String
            let color, author: String?

            init(from decoder: any Decoder) throws {
                if let name = try? decoder.singleValueContainer().decode(String.self) {
                    (image, color, author) = (name, nil, nil)
                    return
                }
                let values = try decoder.container(keyedBy: Key.self)
                image = try values.decode(String.self, forKey: .image)
                color = try? values.decodeIfPresent(String.self, forKey: .color)
                author = try? values.decodeIfPresent(String.self, forKey: .author)
            }

            enum Key: String, CodingKey { case image, color, author }
        }
        /// One entry that is wrong does not take the others with it.
        struct Maybe: Decodable {
            let entry: Entry?
            init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }
        }
        struct List: Decodable {
            let name, author, link, license: String?
            let models: [String: Maybe]?
            let cat: Maybe?
        }
        let file = folder.appending(path: "skin.json")
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000,
              let data = try? Data(contentsOf: file), let list = try? JSONDecoder().decode(List.self, from: data)
        else { return nil }
        func picture(_ maybe: Maybe?, by author: String) -> Picture? {
            // Only files of the folder itself.
            guard let entry = maybe?.entry, !entry.image.isEmpty, !entry.image.contains("/"), !entry.image.hasPrefix(".") else { return nil }
            return Picture(file: folder.appending(path: entry.image), color: entry.color.flatMap { ThemeColorHex(parsing: $0) }, author: entry.author ?? author)
        }
        id = folder.lastPathComponent
        name = list.name.flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
        let author = list.author ?? ""
        self.author = author
        link = list.link.flatMap { URL(string: $0) }.flatMap { ["https", "http"].contains($0.scheme?.lowercased()) ? $0 : nil }
        license = list.license ?? ""
        models = (list.models ?? [:]).compactMapValues { picture($0, by: author) }
        cat = picture(list.cat, by: "")
    }
}

/// Where the skins are.
public struct SkinFolder: Sendable {
    public let url: URL

    public init(_ url: URL) { self.url = url }

    public static var standard: SkinFolder {
        SkinFolder(ConfigStore.defaultConfigPath().deletingLastPathComponent().appending(path: "skins", directoryHint: .isDirectory))
    }

    /// Reads the lists and no picture.
    public func all() -> [Skin] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.compactMap(Skin.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Nil for an empty name: no skin.
    public func skin(_ id: String) -> Skin? {
        guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return Skin(folder: url.appending(path: id, directoryHint: .isDirectory))
    }
}

enum SkinPicture {
    /// As large as it is shown, in pixels. Takes some milliseconds, so not on the main thread.
    static func read(_ file: URL, height: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Int, let full = values[kCGImagePropertyPixelHeight] as? Int,
              width > 0, full > 0, width <= 10000, full <= 10000
        else { return nil }
        let longest = height * max(width, full) / full
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longest, max(width, full)),
        ] as CFDictionary)
    }

    /// The first of them that can be read.
    static func first(of pictures: [Skin.Picture], height: Int) async -> (picture: Skin.Picture, image: CGImage)? {
        await Task.detached(priority: .userInitiated) {
            for picture in pictures {
                if let image = read(picture.file, height: height) { return (picture, image) }
            }
            return nil
        }.value
    }
}
