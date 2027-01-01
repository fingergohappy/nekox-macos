import CoreGraphics
import Foundation
import ImageIO

/// Characters that appear with the cat while an agent is chosen and starts. One folder with a `skin.json`, and one folder for each family of models:
/// `claude`, `gpt`, … and `default` for the others. The names of the pictures say what they are for, so nothing has to be listed.
public struct Skin: Identifiable, Equatable, Sendable {
    public struct Picture: Equatable, Sendable {
        public let file: URL
        /// Shown beside it. None for `default`, which is the cat of Nekox.
        public let author: String
        var actions: [Action] = []
    }

    /// The pictures of one family. What is missing is left out when it is played.
    public struct Character: Equatable, Sendable {
        public let awake: URL
        public let sleep: URL?
        /// Small movements now and then while it sleeps.
        public let gestures: [URL]
        /// Just woken up.
        public let half: URL?
        /// How it can end when it wakes up.
        public let wakings: [URL]
        /// In the corner of a terminal whose agent has nothing to do, works, waits for the user, or is done and nobody has looked yet.
        /// Empty: as awake.
        public let idle, work, ask, done: [URL]
        /// By what it does: `idle`, `work`, `ask` and `done` in the corner, `awake` in the launcher.
        public let actions: [String: [Action]]
        public let author: String
        /// Another one as soon as one of the files is another one, also under the same name.
        let stamp: Int
    }

    /// A small movement: a few pictures one after the other, with nothing in between, and then the still one again. All of them show the
    /// character in the same place and with the same number of pixels. One with more room around it reaches beyond the still one.
    public struct Action: Equatable, Sendable {
        public let poses: [URL]
        static let most = 4
        /// The place in `poses`, and how long it is shown.
        let steps: [Step]
        struct Step: Equatable, Sendable { let pose: Int, seconds: Double }

        init(_ state: String, _ poses: [URL]) {
            self.poses = poses
            let all = Array(poses.indices), last = poses.count - 1
            steps = switch state {
            // Left and right, and again.
            case "ask": (all + all).map { Step(pose: $0, seconds: 0.18) }
            case "done": all.map { Step(pose: $0, seconds: $0 == last ? 0.7 : 0.16) }
            case "idle": all.map { Step(pose: $0, seconds: $0 == last ? 0.45 : 0.2) }
            default: all.map { Step(pose: $0, seconds: 0.16) }
            }
        }
    }

    /// What an agent does, in the corner of its terminal.
    public enum Mood: Sendable { case awake, work, ask, done }

    static func state(of mood: Mood) -> String {
        switch mood {
        case .awake: "idle"
        case .work: "work"
        case .ask: "ask"
        case .done: "done"
        }
    }

    /// In seconds.
    public struct Rhythm: Equatable, Sendable {
        /// Between two small movements.
        public var pause: ClosedRange<Double> = 5 ... 13
        /// How long it is only half awake.
        public var half = 0.8

        static let pauses = 2.0 ... 600, halves = 0.1 ... 5
    }

    /// No more than so many of each kind.
    static let limit = 12

    /// The name of the folder.
    public let id: String
    public let folder: URL
    public let name: String
    public let author: String
    public let link: URL?
    public let license: String
    public let rhythm: Rhythm
    private let characters: [ModelFamily: Character]
    private let other: Character?

    /// For a model that is not known, or has no folder here, it is `default`, and without that the cat of Nekox.
    public func character(for family: ModelFamily?) -> Character? { family.flatMap { characters[$0] } ?? other ?? Character.cat }

    /// Awake. The next one counts if one cannot be read.
    public func pictures(for family: ModelFamily?) -> [Picture] {
        [family.flatMap { characters[$0] }, other, Character.cat].compactMap { $0 }.map { Picture(file: $0.awake, author: $0.author, actions: $0.actions["awake"] ?? []) }
    }

    /// Of Nekox itself, for every model. It is there unless the user chooses something else, and steps in where a skin has no picture.
    public static let cat = Skin()

    private init() {
        (id, name, author, link, license, rhythm) = ("", "", "", nil, "", Rhythm())
        folder = Character.catFolder
        (characters, other) = ([:], nil)
    }

    /// Nil if the folder has no list that can be read. Reads no picture.
    public init?(folder: URL) {
        /// A value that is wrong does not take the others with it.
        struct Maybe<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(Value.self) }
        }
        struct Times: Decodable { let shortest, longest, half: Maybe<Double>? }
        struct List: Decodable {
            let name, author, link, license: Maybe<String>?
            let rhythm: Maybe<Times>?
        }
        let root = folder.resolvingSymlinksInPath()
        guard let file = SkinFile.find("skin.json", in: root, root: root), let data = SkinFile.read(file, limit: 1_000_000),
              let list = try? JSONDecoder().decode(List.self, from: data)
        else { return nil }
        (id, self.folder) = (folder.lastPathComponent, folder)
        name = list.name?.value.flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
        let author = list.author?.value ?? ""
        self.author = author
        link = (list.link?.value).flatMap { URL(string: $0) }.flatMap { ["https", "http"].contains($0.scheme?.lowercased()) ? $0 : nil }
        license = list.license?.value ?? ""
        rhythm = {
            var rhythm = Rhythm()
            let times = list.rhythm?.value
            func within(_ range: ClosedRange<Double>, _ value: Double) -> Double { min(max(value, range.lowerBound), range.upperBound) }
            let shortest = within(Rhythm.pauses, times?.shortest?.value ?? rhythm.pause.lowerBound)
            rhythm.pause = shortest ... max(shortest, within(Rhythm.pauses, times?.longest?.value ?? rhythm.pause.upperBound))
            rhythm.half = within(Rhythm.halves, times?.half?.value ?? rhythm.half)
            return rhythm
        }()
        characters = Dictionary(uniqueKeysWithValues: ModelFamily.allCases.compactMap { family in
            Character(folder: root.appending(path: family.rawValue), root: root, author: author).map { (family, $0) }
        })
        other = Character(folder: root.appending(path: "default"), root: root, author: "")
    }
}

extension Skin.Character {
    fileprivate static let catFolder = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appending(path: "Cat", directoryHint: .isDirectory).resolvingSymlinksInPath()
    static let cat = Skin.Character(folder: catFolder, root: catFolder, author: "")

    func pictures(for mood: Skin.Mood) -> [URL] {
        let own = switch mood {
        case .awake: idle
        case .work: work
        case .ask: ask
        case .done: done
        }
        return own.isEmpty ? [awake] : own
    }

    /// Nil if it has no picture of it awake.
    init?(folder: URL, root: URL, author: String) {
        let found = SkinFile.pictures(in: folder, root: root)
        guard let awake = found["awake"] else { return nil }
        func all(_ kind: String) -> [URL] {
            let numbers = found.keys.compactMap { name -> (Int, String)? in
                guard name.hasPrefix(kind + "-"), let number = Int(name.dropFirst(kind.count + 1)), number > 0 else { return nil }
                return (number, name)
            }
            return numbers.sorted { $0 < $1 }.prefix(Skin.limit).compactMap { found[$0.1] }
        }
        /// `work-type-1`, `work-type-2`: whatever is between the two says only which pictures belong together.
        func actions(_ state: String) -> [Skin.Action] {
            guard found[state] != nil else { return [] }
            var poses: [Substring: [Int: URL]] = [:]
            for (name, file) in found {
                let parts = name.split(separator: "-", omittingEmptySubsequences: false)
                guard parts.count == 3, parts[0] == state, !parts[1].isEmpty, Int(parts[1]) == nil, let number = Int(parts[2]), (1 ... Skin.Action.most).contains(number), parts[2] == String(number) else { continue }
                poses[parts[1], default: [:]][number] = file
            }
            return poses.sorted { $0.key < $1.key }.prefix(Skin.limit).map { entry in Skin.Action(state, entry.value.sorted { $0.key < $1.key }.map(\.value)) }
        }
        /// The one without a number is one of them.
        func any(_ kind: String) -> [URL] { Array(([found[kind]].compactMap { $0 } + all(kind)).prefix(Skin.limit)) }
        self.init(
            awake: awake, sleep: found["sleep"], gestures: all("sleep"), half: found["half"], wakings: all("wake"),
            idle: any("idle"), work: any("work"), ask: any("ask"), done: any("done"),
            actions: Dictionary(uniqueKeysWithValues: ["idle", "work", "ask", "done", "awake"].map { ($0, actions($0)) }), author: author, stamp: SkinFile.stamp(of: found)
        )
    }
}

/// Skins come from anywhere, so only ordinary files in the folder of the skin itself are opened.
enum SkinFile {
    /// Of several with one name the first counts.
    static let kinds = ["webp", "png", "gif", "jpg", "jpeg"]
    static let largest = 20_000_000
    /// A folder can have any number of files in it. No more than so many names are looked at.
    static let mostNames = 10000
    private static let uses: Set<Substring> = ["awake", "idle", "work", "ask", "done", "sleep", "half", "wake"]

    /// Those that are not hidden, in any order.
    static func names(in folder: URL, most: Int = mostNames) -> [String] {
        guard let stream = opendir(folder.path) else { return [] }
        defer { closedir(stream) }
        var names: [String] = []
        for _ in 0 ..< most {
            guard let entry = readdir(stream) else { break }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            if !name.hasPrefix(".") { names.append(name) }
        }
        return names
    }

    static func stamp(of files: [String: URL]) -> Int {
        var hasher = Hasher()
        for (name, file) in files.sorted(by: { $0.key < $1.key }) {
            var about = stat()
            hasher.combine(name)
            guard stat(file.path, &about) == 0 else { continue }
            add(about, to: &hasher)
        }
        return hasher.finalize()
    }

    /// As they come: the number of a file can be too large for an `Int`.
    static func add(_ about: stat, to hasher: inout Hasher) {
        hasher.combine(about.st_ino)
        hasher.combine(about.st_size)
        hasher.combine(about.st_mtimespec.tv_sec)
        hasher.combine(about.st_mtimespec.tv_nsec)
    }

    /// Where the file really is. Nil if that is outside of `root`, or if it is no ordinary file.
    static func find(_ name: String, in folder: URL, root: URL) -> URL? {
        let file = folder.appending(path: name).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.path + "/"), let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= largest
        else { return nil }
        return file
    }

    /// By their names without the ending.
    static func pictures(in folder: URL, root: URL) -> [String: URL] {
        // A folder that is somewhere else is not even opened.
        guard (folder.resolvingSymlinksInPath().path + "/").hasPrefix(root.path + "/") else { return [:] }
        var found: [String: (rank: Int, file: URL)] = [:]
        for name in names(in: folder).sorted() {
            let path = name.lowercased() as NSString, key = path.deletingPathExtension
            guard uses.contains(key.prefix { $0 != "-" }), let rank = kinds.firstIndex(of: path.pathExtension), found[key].map({ rank < $0.rank }) ?? true,
                  let file = find(name, in: folder, root: root) else { continue }
            found[key] = (rank, file)
        }
        return found.mapValues(\.file)
    }

    /// It may have become something else since it was found.
    static func read(_ file: URL, limit: Int = largest) -> Data? {
        let number = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard number >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: number, closeOnDealloc: true)
        var about = stat()
        guard fstat(number, &about) == 0, about.st_mode & S_IFMT == S_IFREG, about.st_size > 0, about.st_size <= limit else { return nil }
        return try? handle.read(upToCount: Int(about.st_size))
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
        let folders = SkinFile.names(in: url, most: 200).map { url.appending(path: $0, directoryHint: .isDirectory) }
        return folders.compactMap(Skin.init).filter { $0.id != Self.none }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// In the config, for no pictures at all.
    public static let none = "none"

    /// What the config names. The cat for an empty name, and for a skin that is gone. Nil: no pictures.
    public func chosen(_ id: String) -> Skin? { id == Self.none ? nil : skin(id) ?? .cat }

    public func skin(_ id: String) -> Skin? {
        guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        return Skin(folder: url.appending(path: id, directoryHint: .isDirectory))
    }
}

/// A picture that is open. One that moves is read one frame after the other, and never as a whole.
final class SkinPicture {
    /// One that goes beyond this shows its first frame only.
    static let mostFrames = 300, mostSeconds = 20.0, mostPerSecond = 31.0, largestMoving = 2048
    static let largest = 4096

    let width, height: Int
    /// Seconds for each frame. Empty: it does not move.
    let delays: [Double]
    private let source: CGImageSource

    /// Takes some milliseconds, so not on the main thread.
    init?(_ file: URL) {
        let kinds = ["org.webmproject.webp", "public.png", "com.compuserve.gif", "public.jpeg"]
        guard let data = SkinFile.read(file),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let kind = CGImageSourceGetType(source) as String?, kinds.contains(kind),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Int, let height = values[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= Self.largest, height <= Self.largest
        else { return nil }
        (self.source, self.width, self.height) = (source, width, height)
        let count = CGImageSourceGetCount(source)
        guard count > 1, count <= Self.mostFrames, max(width, height) <= Self.largestMoving else {
            delays = []
            return
        }
        let all = (0 ..< count).map { Self.delay(of: source, at: $0) }, seconds = all.reduce(0, +)
        delays = seconds <= Self.mostSeconds && Double(count) / seconds <= Self.mostPerSecond ? all : []
    }

    /// Over in a moment, so it can be played where somebody works.
    var isShort: Bool { !delays.isEmpty && delays.reduce(0, +) <= 1.05 }

    /// As browsers do it: what claims to be faster than can be shown takes a tenth of a second.
    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        let values = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        for (kind, exact, other) in [
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
        ] {
            guard let times = values?[kind] as? [CFString: Any], let time = (times[exact] ?? times[other]) as? Double else { continue }
            return time.isFinite && time > 0.0105 ? time : 0.1
        }
        return 0.1
    }

    /// As large as it is shown, in pixels.
    func frame(_ index: Int = 0, height shown: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(shown * max(width, height) / height, max(width, height))),
        ] as CFDictionary)
    }

    struct Still: @unchecked Sendable {
        let picture: Skin.Picture
        let image: CGImage
        let color: ThemeColorHex?
        /// Of the file.
        let pixels: Int
    }

    /// The first of them that can be read.
    static func first(of pictures: [Skin.Picture], height: Int) async -> Still? { await SkinDecoder.windows.first(of: pictures, height: height) }

    /// The colour that it is known by, for a little light behind it. Nil if it is grey.
    static func color(of image: CGImage) -> ThemeColorHex? {
        let side = 32
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isDrawn else { return nil }
        // Strong colours count most, and each hue by itself: orange and blue together are not grey.
        var hues = [(weight: Double, red: Double, green: Double, blue: Double)](repeating: (0, 0, 0, 0), count: 12)
        for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 127 {
            let alpha = Double(bytes[i + 3]), red = Double(bytes[i]) / alpha, green = Double(bytes[i + 1]) / alpha, blue = Double(bytes[i + 2]) / alpha
            let most = max(red, green, blue), range = most - min(red, green, blue)
            guard range > 0.08 else { continue }
            let turn = most == red ? (green - blue) / range + 6 : most == green ? (blue - red) / range + 2 : (red - green) / range + 4
            let place = Int(turn * 2) % hues.count, weight = range * range
            hues[place].weight += weight
            hues[place].red += weight * red
            hues[place].green += weight * green
            hues[place].blue += weight * blue
        }
        guard let best = hues.max(by: { $0.weight < $1.weight }), best.weight > 0.5 else { return nil }
        // As bright as a light.
        let scale = 0.9 / max(best.red, best.green, best.blue)
        let parts = [best.red, best.green, best.blue].map { Int((min(1, $0 * scale) * 255).rounded()) }
        return ThemeColorHex(parsing: String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2]))
    }
}

/// Opens pictures one after the other: each takes a core and some memory for a moment. Whoever goes through a list quickly has left most of
/// them before it is their turn, and then they are not opened.
actor SkinDecoder {
    static let windows = SkinDecoder(), corner = SkinDecoder()

    /// How many have been opened.
    private(set) var count = 0

    func first(of pictures: [Skin.Picture], height: Int) -> SkinPicture.Still? {
        for picture in pictures {
            guard let opened = open(picture.file), let image = opened.frame(height: height) else { continue }
            return .init(picture: picture, image: image, color: SkinPicture.color(of: image), pixels: opened.height)
        }
        return nil
    }

    func open(_ file: URL) -> SkinPicture? {
        guard !Task.isCancelled else { return nil }
        count += 1
        return SkinPicture(file)
    }
}

/// Reads the folders where nobody waits for it: they can be large, or on a disk that is slow.
@MainActor
final class SkinReader {
    private var skins: [URL: Turns<Skin?>] = [:], folders: [URL: Turns<[Skin]>] = [:]
    /// How often a folder has been read.
    private(set) var reads = 0
    private var last: (place: URL, skin: Skin?)?

    private static func place(_ id: String, in folder: SkinFolder) -> URL { folder.url.appending(path: id) }

    /// What the config names, if that is known already. Nil: not yet, or no pictures.
    func known(_ id: String, in folder: SkinFolder) -> Skin? {
        if id.isEmpty { return .cat }
        guard id != SkinFolder.none, let last, last.place == Self.place(id, in: folder) else { return nil }
        return last.skin
    }

    /// As it is now. Nil: no pictures.
    func read(_ id: String, in folder: SkinFolder) async -> Skin? {
        guard !id.isEmpty, id != SkinFolder.none else { return folder.chosen(id) }
        let place = Self.place(id, in: folder)
        let turns = skins[place] ?? Turns()
        skins[place] = turns
        let skin = await turns.next(begins: { self.reads += 1 }) { folder.chosen(id) }
        last = (place, skin)
        return skin
    }

    func all(in folder: SkinFolder) async -> [Skin] {
        let turns = folders[folder.url] ?? Turns()
        folders[folder.url] = turns
        return await turns.next(begins: { self.reads += 1 }) { folder.all() }
    }

    /// One reads, and no more than one waits to read after it. So whoever asks gets what was there after they had asked, and nothing piles
    /// up however often they do.
    @MainActor
    private final class Turns<Value: Sendable> {
        private var running: Task<Value, Never>?, waiting: Task<Value, Never>?

        func next(begins: @escaping @MainActor () -> Void, _ work: @escaping @Sendable () -> Value) async -> Value {
            if let waiting { return await waiting.value }
            let before = running
            let task = Task {
                if let before {
                    _ = await before.value
                    (running, waiting) = (waiting, nil)
                }
                begins()
                let value = await withCheckedContinuation { done in SkinReader.queue.async { done.resume(returning: work()) } }
                if waiting == nil { running = nil }
                return value
            }
            if before == nil { running = task } else { waiting = task }
            return await task.value
        }
    }

    private nonisolated static let queue = DispatchQueue(label: "nekox.skins", qos: .userInitiated, attributes: .concurrent)
}
