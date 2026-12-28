import AppKit
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

struct DesktopScreenshots: DesktopScreen {
    /// As Base64 it has to fit into a message of 12 MiB.
    static let maxBytes = 8 * 1024 * 1024

    func windows(front: pid_t?) async throws -> [DesktopWindow] {
        guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] else {
            throw DesktopError(.failed, "macOS returned no windows.")
        }
        return Self.windows(from: all, front: front) { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier ?? "" }
    }

    /// From front to back. The menu bar, the Dock and the panels above them are no windows here.
    static func windows(from list: [[CFString: Any]], front: pid_t?, bundleID: (pid_t) -> String) -> [DesktopWindow] {
        var hasFront = false
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber] as? CGWindowID, let pid = info[kCGWindowOwnerPID] as? pid_t,
                  let layer = info[kCGWindowLayer] as? Int, (0 ..< Int(CGWindowLevelForKey(.dockWindow))).contains(layer),
                  (info[kCGWindowAlpha] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  // Some apps keep a window of one point in front.
                  frame.width >= 2, frame.height >= 2
            else { return nil }
            let isFront = !hasFront && pid == front
            if isFront { hasFront = true }
            return DesktopWindow(
                windowId: id, app: info[kCGWindowOwnerName] as? String ?? "", bundleId: bundleID(pid),
                title: info[kCGWindowName] as? String ?? "", frame: DesktopFrame(frame), isFront: isFront
            )
        }
    }

    func capture(_ shot: DesktopShot, without hidden: [CGWindowID]) async throws -> DesktopImage {
        return try await withinDesktopTime(.seconds(15), "macOS took too long to take the screenshot.") {
            // Also those that are not on the screen: one can come there before the picture is taken.
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let filter: SCContentFilter
            if case let .window(window) = shot {
                guard let found = content.windows.first(where: { $0.windowID == window && $0.isOnScreen }) else {
                    throw DesktopError(.notFound, "There is no such window.")
                }
                filter = SCContentFilter(desktopIndependentWindow: found)
            } else {
                guard case let .display(number) = shot, number > 0, let id = Self.displays().dropFirst(number - 1).first,
                      let found = content.displays.first(where: { $0.displayID == id })
                else { throw DesktopError(.notFound, "There is no such display.") }
                filter = SCContentFilter(display: found, excludingWindows: content.windows.filter {
                    hidden.contains($0.windowID) || DesktopRules.isPrivate($0.owningApplication?.bundleIdentifier ?? "")
                })
            }
            let size = filter.contentRect.size
            let setup = SCStreamConfiguration()
            setup.width = max(1, Int((size.width * CGFloat(filter.pointPixelScale)).rounded()))
            setup.height = max(1, Int((size.height * CGFloat(filter.pointPixelScale)).rounded()))
            setup.showsCursor = false
            // Without it the image is just the frame of the window.
            setup.ignoreShadowsSingleWindow = true
            setup.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: setup)
            return try Self.encode(image, pointWidth: size.width, maxBytes: Self.maxBytes)
        }
    }

    /// The main one first.
    private static func displays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// As a PNG, smaller when it has too many bytes.
    static func encode(_ image: CGImage, pointWidth: Double, maxBytes: Int) throws -> DesktopImage {
        var image = image
        while true {
            try Task.checkCancellation()
            guard let data = png(image) else { throw DesktopError(.failed, "The screenshot could not be encoded.") }
            if data.count <= maxBytes {
                return DesktopImage(data: data, width: image.width, height: image.height, scale: Double(image.width) / max(pointWidth, 1))
            }
            let ratio = min(0.9, (Double(maxBytes) / Double(data.count)).squareRoot() * 0.95)
            guard let smaller = resized(image, by: ratio) else { throw DesktopError(.failed, "The screenshot could not be made smaller.") }
            image = smaller
        }
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func resized(_ image: CGImage, by ratio: Double) -> CGImage? {
        let width = max(1, Int(Double(image.width) * ratio)), height = max(1, Int(Double(image.height) * ratio))
        guard width < image.width, let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Gives up waiting for work that may never come back and does not notice that it is cancelled.
func withinDesktopTime<T: Sendable>(_ limit: Duration, _ message: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let (stream, results) = AsyncThrowingStream<T, any Error>.makeStream()
    let work = Task {
        do { results.yield(try await body()) } catch { results.finish(throwing: error) }
    }
    let clock = Task {
        try await Task.sleep(for: limit)
        results.finish(throwing: DesktopError(.failed, message))
    }
    defer {
        work.cancel()
        clock.cancel()
    }
    for try await value in stream { return value }
    throw CancellationError()
}
